import AppKit
import Combine
import SwiftUI
import WebKit

/// A one-shot declarative load intent for `ArticleWebView`.
///
/// The coordinator loads `url` once when it first sees a request `id`. Mint a new request for
/// model-initiated navigation only (sidebar selection, history, Home, search results); link clicks
/// are already navigated by WebKit and reported through `ArticleWebSession.onLinkActivated`.
public struct ArticleWebRequest: Equatable, Sendable {
    public let id: UUID
    public let url: URL

    public init(url: URL, id: UUID = UUID()) {
        self.id = id
        self.url = url
    }
}

/// Lifecycle of the article loaded in an `ArticleWebView`.
public enum ArticleWebLoadState: Equatable, Sendable {
    case idle
    case loading(URL)
    case loaded(URL)
    case failed(URL?, message: String)
}

/// Configuration and callbacks for one `ArticleWebView`.
///
/// The web layer owns the `WKWebViewConfiguration`, the nonpersistent data store, the `"chim"`
/// scheme handler registration and the content rule list. The document layer supplies only a
/// resolver and the async resource provider. Callbacks are invoked on the main actor.
public struct ArticleWebSession {
    public let resolver: CHMURLResolver
    public let provider: CHMSchemeProvider
    /// Every link activation: same-book member (already navigated), external HTTP(S) link (already
    /// handed to `openExternalURL`), or a blocked destination.
    public var onLinkActivated: @MainActor (CHMDestination) -> Void
    /// Any navigation cancelled by the coordinator (including blocked link clicks).
    public var onNavigationBlocked: @MainActor (URL?, CHMURLBlockReason) -> Void
    public var onLoadStateChanged: @MainActor (ArticleWebLoadState) -> Void
    public var onTitleChanged: @MainActor (String) -> Void
    /// Scroll offset in points from the top-left of the document (y grows downward).
    public var onScrollOffsetChanged: @MainActor (CGPoint) -> Void
    /// Called only for a deliberate `.linkActivated` click on an http(s) link.
    public var openExternalURL: @MainActor (URL) -> Void
    /// Lifecycle of a deliberate same-book attachment download (save panel → write → finish).
    public var onDownloadEvent: @MainActor (ArticleWebDownloadEvent) -> Void
    /// Overrides the native `NSSavePanel` destination chooser (tests or custom UI). `nil` uses
    /// `ArticleWebDownload.chooseDestination(for:window:)`.
    public var chooseDownloadDestination: ArticleWebDownload.DestinationChooser?

    public init(
        resolver: CHMURLResolver,
        provider: @escaping CHMSchemeProvider,
        onLinkActivated: @escaping @MainActor (CHMDestination) -> Void = { _ in },
        onNavigationBlocked: @escaping @MainActor (URL?, CHMURLBlockReason) -> Void = { _, _ in },
        onLoadStateChanged: @escaping @MainActor (ArticleWebLoadState) -> Void = { _ in },
        onTitleChanged: @escaping @MainActor (String) -> Void = { _ in },
        onScrollOffsetChanged: @escaping @MainActor (CGPoint) -> Void = { _ in },
        openExternalURL: @escaping @MainActor (URL) -> Void = { url in
            _ = NSWorkspace.shared.open(url)
        },
        onDownloadEvent: @escaping @MainActor (ArticleWebDownloadEvent) -> Void = { _ in },
        chooseDownloadDestination: ArticleWebDownload.DestinationChooser? = nil
    ) {
        self.resolver = resolver
        self.provider = provider
        self.onLinkActivated = onLinkActivated
        self.onNavigationBlocked = onNavigationBlocked
        self.onLoadStateChanged = onLoadStateChanged
        self.onTitleChanged = onTitleChanged
        self.onScrollOffsetChanged = onScrollOffsetChanged
        self.openExternalURL = openExternalURL
        self.onDownloadEvent = onDownloadEvent
        self.chooseDownloadDestination = chooseDownloadDestination
    }
}

/// SwiftUI wrapper around a hardened `WKWebView` that renders one CHM archive through `chim://`.
///
/// Give the view a stable identity per document (`.id(session.resolver.documentID)`): the scheme
/// handler and resolver are bound when the `WKWebView` is created.
public struct ArticleWebView: NSViewRepresentable {
    public typealias NSViewType = WKWebView

    private let session: ArticleWebSession
    private let controller: ArticleWebController
    private let request: ArticleWebRequest?

    /// - Parameters:
    ///   - session: Resolver, provider and callbacks. Callbacks are refreshed on every update.
    ///   - controller: Imperative handle used for load, zoom, scroll and find actions.
    ///   - request: Optional declarative load request; a change of `request.id` triggers a load.
    public init(session: ArticleWebSession, controller: ArticleWebController, request: ArticleWebRequest? = nil) {
        self.session = session
        self.controller = controller
        self.request = request
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(session: session)
    }

    public func makeNSView(context: Context) -> WKWebView {
        let coordinator = context.coordinator

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // Content JavaScript is disabled per navigation. The deprecated global `javaScriptEnabled`
        // and `plugInsEnabled` switches are gone: WebKit removed plug-ins and the legacy JavaScript
        // switch would also suppress the app-injected scroll bridge and native find.
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isElementFullscreenEnabled = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let userContentController = WKUserContentController()
        configuration.userContentController = userContentController
        configuration.setURLSchemeHandler(coordinator.handler, forURLScheme: CHMURLResolver.scheme)
        coordinator.installScrollBridge(on: userContentController)

        let webView = ArticleContextMenuWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        webView.allowsLinkPreview = false
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsMagnification = false
        webView.onDownloadLinkedFile = { [weak coordinator] point in
            coordinator?.downloadLinkedFileFromContextMenu(atWindowPoint: point)
        }
        coordinator.attach(webView: webView, controller: controller)
        return webView
    }

    public func updateNSView(_ nsView: WKWebView, context: Context) {
        context.coordinator.update(session: session, request: request, controller: controller)
    }

    /// Stops pending work and detaches delegates when SwiftUI tears the web view down.
    public static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        coordinator.tearDown()
    }

    // MARK: - Coordinator

    /// Navigation, download, UI and scheme-handler delegate for one `ArticleWebView`.
    @MainActor
    public final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var session: ArticleWebSession
        let boundResolver: CHMURLResolver
        let handler: CHMSchemeHandler

        private weak var webView: WKWebView?
        private weak var controller: ArticleWebController?

        private var rulesState: RulesState = .preparing
        private var pendingLoad: LoadIntent?
        private var lastHandledRequestID: UUID?
        private var inFlightURL: URL?
        private var currentMember: String?

        private var titleObservation: NSKeyValueObservation?
        private var lastTitle = ""
        private weak var contentScrollView: NSScrollView?
        private weak var observedClipView: NSClipView?
        private var lastReportedScrollOffset = CGPoint.zero
        private var suppressScrollReports = false
        private var pendingRestore: (offset: CGPoint, remainingAttempts: Int)?
        private var restoreScheduled = false
        private var restoreAttemptGeneration: UInt64 = 0
        private var scrollMessageProxy: ScrollMessageProxy?

        private struct SaveOperation {
            let proposal: ArticleDownloadProposal
            let task: Task<Void, Never>
        }

        private struct SaveWriteError: Error, Sendable {
            let message: String
        }

        /// In-flight attachment saves keyed by operation id. WebKit's WKDownload pipeline cannot
        /// fetch custom `chim://` URLs ("unsupported URL"), so approved bytes are fetched from the
        /// injected provider and written only to the location the user confirmed.
        private var saveOperations: [UUID: SaveOperation] = [:]

        private enum RulesState {
            case preparing
            case ready
            case failed(String)
        }

        private enum NavigationResolution {
            case member(CHMMemberReference)
            case missing(String)
            case external(URL)
            case blocked(CHMURLBlockReason)
        }

        private enum LoadIntent {
            case url(URL)
            case member(String, String?, String?)

            func resolvedURL(using resolver: CHMURLResolver) -> URL? {
                switch self {
                case let .url(url):
                    return url
                case let .member(member, fragment, query):
                    return resolver.url(forMember: member, fragment: fragment, query: query)
                }
            }
        }

        init(session: ArticleWebSession) {
            self.session = session
            self.boundResolver = session.resolver
            self.handler = CHMSchemeHandler(resolver: session.resolver, provider: session.provider)
            super.init()
        }

        /// Weak relay so the user content controller never retains the coordinator.
        @MainActor
        fileprivate final class ScrollMessageProxy: NSObject, WKScriptMessageHandler {
            weak var coordinator: Coordinator?

            init(coordinator: Coordinator) {
                self.coordinator = coordinator
                super.init()
            }

            func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
                guard message.name == Coordinator.scrollMessageName else { return }
                coordinator?.handleScrollMessage(message.body)
            }
        }

        // MARK: Wiring

        func attach(webView: WKWebView, controller: ArticleWebController) {
            self.webView = webView
            self.controller = controller
            controller.bind(to: self)
            observeTitle(of: webView)
            _ = locateScrollView()
            applyZoom()
            installRules()
        }

        func tearDown() {
            pendingLoad = nil
            pendingRestore = nil
            restoreAttemptGeneration &+= 1
            restoreScheduled = false
            suppressScrollReports = true
            let saves = saveOperations.values
            saveOperations.removeAll()
            for operation in saves {
                operation.task.cancel()
            }
            handler.invalidate()
            webView?.stopLoading()
            webView?.navigationDelegate = nil
            webView?.uiDelegate = nil
            webView?.configuration.userContentController.removeScriptMessageHandler(forName: Self.scrollMessageName)
            titleObservation?.invalidate()
            titleObservation = nil
            if let observedClipView {
                NotificationCenter.default.removeObserver(
                    self,
                    name: NSView.boundsDidChangeNotification,
                    object: observedClipView
                )
            }
            controller?.detach(from: self)
        }

        func update(session: ArticleWebSession, request: ArticleWebRequest?, controller: ArticleWebController) {
            self.session = session
            if self.controller !== controller {
                self.controller?.detach(from: self)
                self.controller = controller
                controller.bind(to: self)
            }
            applyZoom()
            if let request, request.id != lastHandledRequestID {
                lastHandledRequestID = request.id
                requestLoad(url: request.url)
            }
        }

        // MARK: Content security rules

        private static let ruleListIdentifier = "ChimWebSecurityRules.v1"

        /// Every network-capable scheme is blocked before WebKit issues a request. `chim:` is the
        /// only scheme allowed through; `data:` has no `://` and is constrained by the CSP.
        private static let contentRuleListJSON = """
        [
          {"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^wss?://"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^ftp://"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^ftps://"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^file://"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^filesystem:"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^blob:"},"action":{"type":"block"}}
        ]
        """

        private func installRules() {
            let identifier = Self.ruleListIdentifier
            let encoded = Self.contentRuleListJSON
            WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: identifier,
                encodedContentRuleList: encoded
            ) { [weak self] list, error in
                // WebKit invokes this completion on the main thread.
                MainActor.assumeIsolated {
                    self?.finishRuleInstallation(list: list, error: error)
                }
            }
        }

        private func finishRuleInstallation(list: WKContentRuleList?, error: (any Error)?) {
            guard case .preparing = rulesState else { return }
            if let list, error == nil, let webView {
                webView.configuration.userContentController.add(list)
                rulesState = .ready
                if let pending = pendingLoad {
                    pendingLoad = nil
                    perform(pending)
                }
            } else {
                let message = error?.localizedDescription ?? "Content security rules could not be compiled."
                rulesState = .failed(message)
                if let pending = pendingLoad {
                    pendingLoad = nil
                    let url = pending.resolvedURL(using: boundResolver)
                    controller?.noteFailed(url, message: message)
                    session.onNavigationBlocked(url, .securityRulesUnavailable)
                    session.onLoadStateChanged(.failed(url, message: message))
                }
            }
        }

        // MARK: Loading

        func requestLoad(url: URL) {
            request(LoadIntent.url(url))
        }

        func requestLoad(member: String, fragment: String?, query: String?) {
            request(LoadIntent.member(member, fragment, query))
        }

        private func request(_ intent: LoadIntent) {
            switch rulesState {
            case .preparing:
                pendingLoad = intent
            case let .failed(message):
                let url = intent.resolvedURL(using: boundResolver)
                controller?.noteFailed(url, message: message)
                session.onNavigationBlocked(url, .securityRulesUnavailable)
                session.onLoadStateChanged(.failed(url, message: message))
            case .ready:
                perform(intent)
            }
        }

        private func perform(_ intent: LoadIntent) {
            guard let url = intent.resolvedURL(using: boundResolver) else {
                let member: String
                switch intent {
                case let .member(name, _, _): member = name
                case let .url(url): member = url.path
                }
                session.onNavigationBlocked(nil, .memberNotFound(member))
                return
            }
            startLoad(url)
        }

        private func startLoad(_ url: URL) {
            switch rulesState {
            case .preparing:
                pendingLoad = .url(url)
                return
            case let .failed(message):
                controller?.noteFailed(url, message: message)
                session.onNavigationBlocked(url, .securityRulesUnavailable)
                session.onLoadStateChanged(.failed(url, message: message))
                return
            case .ready:
                break
            }
            guard let webView else {
                pendingLoad = .url(url)
                return
            }
            inFlightURL = url
            let request = URLRequest(
                url: url,
                cachePolicy: .reloadIgnoringLocalCacheData,
                timeoutInterval: 60
            )
            webView.load(request)
        }

        /// Re-fetches the current member, bypassing WebKit's cache. Use after a re-encoding.
        ///
        /// A fragment is dropped first: loading the same document URL with only a different
        /// fragment is a same-document scroll, not a reload.
        func reload() {
            guard case .ready = rulesState, let current = webView?.url ?? controller?.currentURL else { return }
            var components = URLComponents(url: current, resolvingAgainstBaseURL: false)
            components?.fragment = nil
            guard let target = components?.url else { return }
            startLoad(target)
        }

        func stop() {
            pendingLoad = nil
            inFlightURL = nil
            webView?.stopLoading()
        }

        /// Scrolls to an anchor by loading the current member URL with a fragment. WebKit handles
        /// same-document fragment navigation natively; JavaScript stays disabled.
        func scrollToFragment(_ fragment: String) {
            guard case .ready = rulesState,
                  let current = webView?.url ?? controller?.currentURL,
                  let member = boundResolver.memberPath(forRequestURL: current),
                  let target = boundResolver.url(forMember: member, fragment: fragment.isEmpty ? nil : fragment) else {
                return
            }
            startLoad(target)
        }

        // MARK: Zoom, scroll and find

        func applyZoom() {
            guard let webView, let controller else { return }
            if abs(webView.pageZoom - controller.zoom) > 0.0001 {
                webView.pageZoom = controller.zoom
            }
        }

        func focus() {
            guard let webView, let window = webView.window else { return }
            window.makeFirstResponder(webView)
        }

        var currentScrollOffset: CGPoint {
            if let clipView = locateScrollView()?.contentView {
                let origin = clipView.bounds.origin
                return CGPoint(x: origin.x, y: origin.y)
            }
            // Current WebKit on macOS keeps the page scroller inside the web process, so the offset
            // comes from the app-injected scroll bridge (page JavaScript stays disabled).
            return lastReportedScrollOffset
        }

        func restoreScrollOffset(_ offset: CGPoint) {
            guard offset.x.isFinite, offset.y.isFinite else { return }
            let clamped = CGPoint(x: max(0, offset.x), y: max(0, offset.y))
            pendingRestore = (clamped, 3)
            if case .loaded = controller?.loadState {
                scheduleRestoreAttempt(delayMilliseconds: 0)
            }
        }

        private func scheduleRestoreAttempt(delayMilliseconds: Int) {
            guard pendingRestore != nil, !restoreScheduled else { return }
            restoreScheduled = true
            Task { @MainActor [weak self] in
                if delayMilliseconds > 0 {
                    try? await Task.sleep(for: .milliseconds(delayMilliseconds))
                }
                self?.applyPendingRestoreAttempt()
            }
        }

        private func applyPendingRestoreAttempt() {
            restoreScheduled = false
            guard let pending = pendingRestore else { return }
            restoreAttemptGeneration &+= 1
            let generation = restoreAttemptGeneration
            suppressScrollReports = true

            if let scrollView = locateScrollView() {
                let clipView = scrollView.contentView
                clipView.scroll(to: pending.offset)
                scrollView.reflectScrolledClipView(clipView)
                let applied = clipView.bounds.origin
                lastReportedScrollOffset = CGPoint(x: applied.x, y: applied.y)
            } else if let webView {
                // App-initiated evaluation; page content JavaScript remains disabled.
                let y = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), Double(pending.offset.y))
                webView.evaluateJavaScript("window.scrollTo(0, \(y));") { _, _ in }
            } else {
                pendingRestore = nil
                suppressScrollReports = false
                return
            }

            let remaining = pending.remainingAttempts - 1
            if remaining > 0 {
                pendingRestore = (pending.offset, remaining)
                scheduleRestoreAttempt(delayMilliseconds: 90)
            } else {
                pendingRestore = nil
                scheduleSuppressionRelease(generation: generation)
            }
        }

        private func scheduleSuppressionRelease(generation: UInt64) {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(140))
                guard let self, self.restoreAttemptGeneration == generation, self.pendingRestore == nil else { return }
                self.suppressScrollReports = false
            }
        }

        // MARK: Scroll bridge

        /// Injects an app-owned script that reports `window.scrollY` through a script message.
        ///
        /// Current WebKit builds on macOS scroll the page inside the web process and expose no
        /// NSScrollView, so the old clip-view path cannot be used there. The bridge is our own
        /// static code: page content scripts remain disabled, the page can only send a number, and
        /// no page data is ever evaluated. If an NSScrollView is present (older WebKit), it is used
        /// for reading/restoring and its bounds notifications report the same offsets.
        private static let scrollBridgeSource = """
        (function () {
          if (window.__chimScrollBridgeInstalled) { return; }
          window.__chimScrollBridgeInstalled = true;
          var last = -1;
          function report() {
            var y = window.scrollY || window.pageYOffset || document.documentElement.scrollTop || document.body.scrollTop || 0;
            y = Math.round(y * 100) / 100;
            if (y !== last) {
              last = y;
              try { window.webkit.messageHandlers.chimScroll.postMessage(y); } catch (e) {}
            }
          }
          window.addEventListener('scroll', report, { passive: true });
          window.addEventListener('resize', report, { passive: true });
          document.addEventListener('DOMContentLoaded', report, { passive: true });
          report();
        })();
        """

        func installScrollBridge(on userContentController: WKUserContentController) {
            let proxy = ScrollMessageProxy(coordinator: self)
            scrollMessageProxy = proxy
            userContentController.add(proxy, name: Self.scrollMessageName)
            userContentController.addUserScript(
                WKUserScript(
                    source: Self.scrollBridgeSource,
                    injectionTime: .atDocumentEnd,
                    forMainFrameOnly: true
                )
            )
        }

        private static let scrollMessageName = "chimScroll"

        fileprivate func handleScrollMessage(_ body: Any) {
            let y: Double
            if let number = body as? NSNumber {
                y = number.doubleValue
            } else if let value = body as? Double {
                y = value
            } else if let text = body as? String, let value = Double(text) {
                y = value
            } else {
                return
            }
            guard y.isFinite else { return }
            handleReportedScrollOffset(CGPoint(x: 0, y: max(0, y)))
        }

        private func handleReportedScrollOffset(_ offset: CGPoint) {
            if suppressScrollReports || pendingRestore != nil {
                // Programmatic restore in flight: remember the value without reporting it as a
                // user scroll.
                lastReportedScrollOffset = offset
                return
            }
            if offset == lastReportedScrollOffset { return }
            lastReportedScrollOffset = offset
            session.onScrollOffsetChanged(offset)
        }

        private func locateScrollView() -> NSScrollView? {
            if let contentScrollView {
                return contentScrollView
            }
            guard let webView, let found = Self.firstScrollView(in: webView) else { return nil }
            installScrollObservation(on: found)
            return found
        }

        private static func firstScrollView(in view: NSView) -> NSScrollView? {
            for subview in view.subviews {
                if let scrollView = subview as? NSScrollView, scrollView.contentView.documentView != nil {
                    return scrollView
                }
                if let nested = firstScrollView(in: subview) {
                    return nested
                }
            }
            return nil
        }

        private func installScrollObservation(on scrollView: NSScrollView) {
            if let previous = observedClipView {
                previous.postsBoundsChangedNotifications = false
                NotificationCenter.default.removeObserver(
                    self,
                    name: NSView.boundsDidChangeNotification,
                    object: previous
                )
            }
            let clipView = scrollView.contentView
            contentScrollView = scrollView
            observedClipView = clipView
            clipView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(scrollBoundsDidChange(_:)),
                name: NSView.boundsDidChangeNotification,
                object: clipView
            )
            let origin = clipView.bounds.origin
            lastReportedScrollOffset = CGPoint(x: origin.x, y: origin.y)
        }

        @objc private func scrollBoundsDidChange(_ notification: Notification) {
            guard let clipView = observedClipView else { return }
            let origin = clipView.bounds.origin
            handleReportedScrollOffset(CGPoint(x: origin.x, y: origin.y))
        }

        func find(_ query: String, forward: Bool, completion: (@MainActor (Bool) -> Void)?) {
            guard let webView,
                  !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                completion?(false)
                return
            }
            let configuration = WKFindConfiguration()
            configuration.backwards = !forward
            configuration.caseSensitive = false
            configuration.wraps = true
            webView.find(query, configuration: configuration) { result in
                completion?(result.matchFound)
            }
        }

        // MARK: Title observation

        private func observeTitle(of webView: WKWebView) {
            titleObservation?.invalidate()
            titleObservation = webView.observe(\.title, options: [.new]) { [weak self] webView, _ in
                MainActor.assumeIsolated {
                    self?.publishTitle(webView.title ?? "")
                }
            }
        }

        private func publishTitle(_ value: String) {
            if controller?.title != value {
                controller?.noteTitle(value)
            }
            if lastTitle != value {
                lastTitle = value
                session.onTitleChanged(value)
            }
        }

        // MARK: WKNavigationDelegate

        public func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            let isLink = navigationAction.navigationType == .linkActivated
            guard let url = navigationAction.request.url else {
                reportBlocked(nil, .malformedReference, isLink: isLink)
                decisionHandler(.cancel)
                return
            }
            let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? false
            let destination = resolveNavigationURL(url)

            if navigationAction.navigationType == .formSubmitted {
                // CSP form-action 'none' is the first line; fail closed here as well.
                reportBlocked(url, .formSubmissionBlocked, isLink: false)
                decisionHandler(.cancel)
                return
            }

            if navigationAction.shouldPerformDownload {
                // Explicit download intent: context menu "Download Linked File", an `<a download>`
                // link, or WebKit asking to save a response. Only validated members of this archive
                // are saved; external downloads stay offline and blocked paths are denied.
                // The navigation is always cancelled: WKDownload cannot fetch chim:// URLs, so the
                // coordinator saves through the provider after the native NSSavePanel.
                switch destination {
                case let .member(reference):
                    // WebKit sets shouldPerformDownload for <a download> and for the context-menu
                    // "Download Linked File" item (whose navigation action may have no target
                    // frame and navigationType .other), so every validated member qualifies here.
                    decisionHandler(.cancel)
                    startAttachmentSave(member: reference.member)
                case let .missing(candidate):
                    reportBlocked(url, .memberNotFound(candidate), isLink: isLink)
                    decisionHandler(.cancel)
                case .external:
                    reportBlocked(url, .externalDownloadBlocked, isLink: isLink)
                    decisionHandler(.cancel)
                case let .blocked(reason):
                    reportBlocked(url, reason, isLink: isLink)
                    decisionHandler(.cancel)
                }
                return
            }

            if isMainFrame {
                switch destination {
                case let .member(reference):
                    if url.scheme?.lowercased() != CHMURLResolver.scheme {
                        // ms-its:/mk:@MSITStore: link. WebKit has no handler for that scheme.
                        guard isLink else {
                            reportBlocked(url, .unsupportedScheme(url.scheme?.lowercased() ?? ""), isLink: false)
                            decisionHandler(.cancel)
                            return
                        }
                        if CHMMIMEType.isAttachment(reference.member) {
                            // Archive link to an attachment: save it; no member activation/history.
                            decisionHandler(.cancel)
                            startAttachmentSave(member: reference.member)
                            return
                        }
                        guard let canonical = session.resolver.url(
                            forMember: reference.member,
                            fragment: reference.fragment,
                            query: reference.query
                        ) else {
                            reportBlocked(url, .memberNotFound(reference.member), isLink: true)
                            decisionHandler(.cancel)
                            return
                        }
                        session.onLinkActivated(.member(reference))
                        decisionHandler(.cancel)
                        Task { @MainActor [weak self] in
                            self?.startLoad(canonical)
                        }
                        return
                    }

                    let disposition = CHMMIMEType.mainFrameDisposition(
                        forMemberPath: reference.member,
                        shouldPerformDownload: false
                    )
                    switch disposition {
                    case .download:
                        if isLink {
                            // Plain click on an attachment: cancel the navigation and save it
                            // after the user chooses a location. The article stays on screen and
                            // onLinkActivated is not fired, so history/selection do not move.
                            decisionHandler(.cancel)
                            startAttachmentSave(member: reference.member)
                        } else {
                            // Never render raw binary and never download without a user gesture.
                            reportBlocked(url, .downloadBlocked, isLink: false)
                            decisionHandler(.cancel)
                        }
                    case .render:
                        inFlightURL = url
                        currentMember = reference.member
                        if isLink {
                            // Same-document fragment navigations do not fire didFinish; reflect the URL now.
                            controller?.noteURL(url)
                            session.onLinkActivated(.member(reference))
                        }
                        decisionHandler(.allow)
                    }
                case let .missing(candidate):
                    if isLink {
                        // The UI model turns this into a navigation request, which then reaches
                        // the provider as a `.missing` URL and renders its inline error page.
                        reportBlocked(url, .memberNotFound(candidate), isLink: true)
                        decisionHandler(.cancel)
                    } else {
                        // Model-initiated load of a missing topic: forward to the provider so the
                        // document layer can return its localized inline error page.
                        inFlightURL = url
                        decisionHandler(.allow)
                    }
                case let .external(externalURL):
                    if isLink {
                        openExternal(externalURL)
                        session.onLinkActivated(.external(externalURL))
                    } else {
                        reportBlocked(url, .automaticNetworkLoadBlocked, isLink: false)
                    }
                    decisionHandler(.cancel)
                case let .blocked(reason):
                    reportBlocked(url, reason, isLink: isLink)
                    decisionHandler(.cancel)
                }
                return
            }

            // New windows and subframes. Popups are never created; a deliberate same-book
            // new-window link is loaded in this single WebView (attachments are saved instead).
            if isLink {
                switch destination {
                case let .member(reference):
                    if url.scheme?.lowercased() != CHMURLResolver.scheme {
                        if CHMMIMEType.isAttachment(reference.member) {
                            decisionHandler(.cancel)
                            startAttachmentSave(member: reference.member)
                            return
                        }
                        guard let canonical = session.resolver.url(
                            forMember: reference.member,
                            fragment: reference.fragment,
                            query: reference.query
                        ) else {
                            reportBlocked(url, .memberNotFound(reference.member), isLink: true)
                            decisionHandler(.cancel)
                            return
                        }
                        session.onLinkActivated(.member(reference))
                        decisionHandler(.cancel)
                        Task { @MainActor [weak self] in
                            self?.startLoad(canonical)
                        }
                        return
                    }
                    if CHMMIMEType.isAttachment(reference.member) {
                        decisionHandler(.cancel)
                        startAttachmentSave(member: reference.member)
                        return
                    }
                    guard let canonical = session.resolver.url(
                        forMember: reference.member,
                        fragment: reference.fragment,
                        query: reference.query
                    ) else {
                        reportBlocked(url, .memberNotFound(reference.member), isLink: true)
                        decisionHandler(.cancel)
                        return
                    }
                    session.onLinkActivated(.member(reference))
                    decisionHandler(.cancel)
                    Task { @MainActor [weak self] in
                        self?.startLoad(canonical)
                    }
                case let .missing(candidate):
                    reportBlocked(url, .memberNotFound(candidate), isLink: true)
                    decisionHandler(.cancel)
                case let .external(externalURL):
                    openExternal(externalURL)
                    session.onLinkActivated(.external(externalURL))
                    decisionHandler(.cancel)
                case let .blocked(reason):
                    reportBlocked(url, reason, isLink: true)
                    decisionHandler(.cancel)
                }
                return
            }

            let reason: CHMURLBlockReason = navigationAction.targetFrame == nil ? .popupBlocked : .subframeBlocked
            reportBlocked(url, reason, isLink: false)
            decisionHandler(.cancel)
        }

        public func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
        ) {
            let url = navigationResponse.response.url
            guard navigationResponse.isForMainFrame else {
                reportBlocked(url, .subframeBlocked, isLink: false)
                decisionHandler(.cancel)
                return
            }
            guard let url else {
                reportBlocked(nil, .responseBlocked, isLink: false)
                decisionHandler(.cancel)
                return
            }
            switch session.resolver.resolveRequestURL(url) {
            case .member, .missing:
                decisionHandler(.allow)
            case .blocked:
                reportBlocked(url, .responseBlocked, isLink: false)
                decisionHandler(.cancel)
            }
        }

        public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            _ = locateScrollView()
            lastReportedScrollOffset = .zero
            guard let url = inFlightURL ?? webView.url else { return }
            controller?.noteLoading(url)
            session.onLoadStateChanged(.loading(url))
        }

        public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            _ = locateScrollView()
            guard let url = inFlightURL ?? webView.url else { return }
            controller?.noteURL(url)
            if let member = session.resolver.memberPath(forRequestURL: url) {
                currentMember = member
            }
        }

        public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            _ = locateScrollView()
            let url = webView.url ?? inFlightURL ?? controller?.currentURL
            inFlightURL = nil
            if let url {
                controller?.noteLoaded(url)
                if let member = session.resolver.memberPath(forRequestURL: url) {
                    currentMember = member
                }
                session.onLoadStateChanged(.loaded(url))
            }
            publishTitle(webView.title ?? "")
            applyZoom()
            if pendingRestore != nil {
                scheduleRestoreAttempt(delayMilliseconds: 0)
            }
        }

        public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
            handleFailure(error)
        }

        public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            handleFailure(error)
        }

        public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            let url = inFlightURL ?? webView.url ?? controller?.currentURL
            let message = "The web content process terminated."
            inFlightURL = nil
            controller?.noteFailed(url, message: message)
            session.onLoadStateChanged(.failed(url, message: message))
        }

        /// Custom-scheme responses never redirect. If WebKit reports a redirect to anything that is
        /// not a validated member URL, stop the load and report it.
        public func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
            guard let url = webView.url else {
                webView.stopLoading()
                reportBlocked(nil, .responseBlocked, isLink: false)
                return
            }
            switch session.resolver.resolveRequestURL(url) {
            case .member, .missing:
                return
            case .blocked:
                reportBlocked(url, .responseBlocked, isLink: false)
                webView.stopLoading()
            }
        }

        private func handleFailure(_ error: any Error) {
            let nsError = error as NSError
            // Cancelled and policy-interrupted navigations are intentional; the policy callbacks
            // already reported the destination or block reason.
            if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return }
            if nsError.domain == "WebKitErrorDomain", nsError.code == 102 { return }
            let url = inFlightURL ?? webView?.url ?? controller?.currentURL
            inFlightURL = nil
            pendingRestore = nil
            suppressScrollReports = false
            let message = nsError.localizedDescription
            controller?.noteFailed(url, message: message)
            session.onLoadStateChanged(.failed(url, message: message))
        }

        private func resolveNavigationURL(_ url: URL) -> NavigationResolution {
            if url.scheme?.lowercased() == CHMURLResolver.scheme {
                switch session.resolver.resolveRequestURL(url) {
                case let .member(member):
                    if case let .member(reference) = session.resolver.resolve(
                        href: url.absoluteString,
                        from: currentMember ?? "/"
                    ) {
                        return .member(reference)
                    }
                    return .member(CHMMemberReference(member: member))
                case let .missing(candidate):
                    return .missing(candidate)
                case let .blocked(reason):
                    return .blocked(reason)
                }
            }
            switch session.resolver.resolve(href: url.absoluteString, from: currentMember ?? "/") {
            case let .member(reference):
                return .member(reference)
            case let .external(external):
                return .external(external)
            case let .blocked(reason):
                return .blocked(reason)
            }
        }

        private func openExternal(_ url: URL) {
            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }
            session.openExternalURL(url)
        }

        private func reportBlocked(_ url: URL?, _ reason: CHMURLBlockReason, isLink: Bool) {
            session.onNavigationBlocked(url, reason)
            if isLink {
                session.onLinkActivated(.blocked(reason))
            }
        }

        // MARK: - Attachment saving

        /// Starts a user-approved save of one existing archive member.
        ///
        /// The native save panel is shown first; only after the user confirms a destination are
        /// the member bytes requested from the injected provider and written unmodified. Nothing
        /// is ever executed or opened. Cancellation writes no file and leaves the page untouched.
        private func startAttachmentSave(member: String) {
            guard let canonicalURL = session.resolver.url(forMember: member) else {
                session.onNavigationBlocked(nil, .memberNotFound(member))
                return
            }
            let proposal = ArticleDownloadProposal(
                member: member,
                suggestedFilename: CHMMIMEType.suggestedFilename(forMemberPath: member),
                sourceURL: canonicalURL
            )
            let id = UUID()
            session.onDownloadEvent(.started(proposal))
            let task = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.runAttachmentSave(id: id, proposal: proposal, canonicalURL: canonicalURL)
            }
            saveOperations[id] = SaveOperation(proposal: proposal, task: task)
        }

        private func runAttachmentSave(
            id: UUID,
            proposal: ArticleDownloadProposal,
            canonicalURL: URL
        ) async {
            let chooser = session.chooseDownloadDestination
            let hostWindow = webView?.window
            let chosen: URL?
            if let chooser {
                chosen = await chooser(proposal, hostWindow)
            } else {
                chosen = await ArticleWebDownload.chooseDestination(for: proposal, window: hostWindow)
            }
            guard saveOperations[id] != nil, !Task.isCancelled else { return }
            guard let chosen, chosen.isFileURL else {
                // User cancelled: nothing was fetched or written.
                finishAttachmentSave(id, .cancelled(proposal))
                return
            }

            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: chosen.path, isDirectory: &isDirectory),
               isDirectory.boolValue {
                finishAttachmentSave(id, .failed(proposal, message: "The chosen destination is a folder."))
                return
            }

            // Fetch first: a provider failure must not delete an existing file at the destination.
            let resource: SchemeResource
            do {
                resource = try await session.provider(canonicalURL)
            } catch {
                guard saveOperations[id] != nil, !Task.isCancelled else { return }
                let nsError = error as NSError
                finishAttachmentSave(id, .failed(proposal, message: nsError.localizedDescription))
                return
            }
            guard saveOperations[id] != nil, !Task.isCancelled else { return }
            guard (200...299).contains(resource.statusCode) else {
                finishAttachmentSave(
                    id,
                    .failed(proposal, message: "The attachment could not be read (status \(resource.statusCode)).")
                )
                return
            }

            let data = resource.data
            let destination = chosen
            let result: Result<Void, SaveWriteError> = await Task.detached(priority: .userInitiated) {
                do {
                    try data.write(to: destination, options: .atomic)
                    return .success(())
                } catch {
                    return .failure(SaveWriteError(message: error.localizedDescription))
                }
            }.value
            guard saveOperations[id] != nil, !Task.isCancelled else { return }
            switch result {
            case .success:
                finishAttachmentSave(id, .finished(proposal, destination: destination))
            case let .failure(failure):
                finishAttachmentSave(id, .failed(proposal, message: failure.message))
            }
        }

        private func finishAttachmentSave(_ id: UUID, _ event: ArticleWebDownloadEvent) {
            saveOperations.removeValue(forKey: id)
            session.onDownloadEvent(event)
        }

        // MARK: - Native context-menu download

        /// Handles the native web-view context-menu item "Download Linked File".
        ///
        /// WebKit builds that menu itself and invokes a WKDownload directly, bypassing
        /// `decidePolicyForNavigationAction`; WKDownload cannot fetch `chim://` URLs. The
        /// `ArticleContextMenuWebView` subclass retargets the menu item here, and this method
        /// resolves the anchor under the right-click point to a validated member (saved through the
        /// provider after the save panel), or reports an external/blocked destination.
        func downloadLinkedFileFromContextMenu(atWindowPoint point: NSPoint?) {
            guard let webView else { return }
            let script: String
            if let point {
                let local = webView.convert(point, from: nil)
                let zoom = webView.pageZoom > 0 ? Double(webView.pageZoom) : 1.0
                let topDownY = webView.isFlipped ? Double(local.y) : Double(webView.bounds.height - local.y)
                let cssX = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), Double(local.x) / zoom)
                let cssY = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), topDownY / zoom)
                script = """
                (function () {
                  var e = document.elementFromPoint(\(cssX), \(cssY));
                  var a = e && e.closest ? e.closest('a[href]') : null;
                  return a ? a.href : '';
                })()
                """
            } else {
                // Keyboard-invoked context menu: use the focused element or the selection anchor.
                script = """
                (function () {
                  var active = document.activeElement;
                  var a = active && active.closest ? active.closest('a[href]') : null;
                  if (!a) {
                    var sel = window.getSelection();
                    var node = sel && sel.anchorNode;
                    if (node && node.nodeType !== 1) { node = node.parentElement; }
                    if (node && node.closest) { a = node.closest('a[href]'); }
                  }
                  return a ? a.href : '';
                })()
                """
            }
            webView.evaluateJavaScript(script) { [weak self] value, _ in
                guard let self, let href = value as? String, !href.isEmpty else { return }
                self.handleContextMenuDownloadHref(href)
            }
        }

        private func handleContextMenuDownloadHref(_ href: String) {
            switch session.resolver.resolve(href: href, from: currentMember ?? "/") {
            case let .member(reference):
                startAttachmentSave(member: reference.member)
            case let .external(url):
                reportBlocked(url, .externalDownloadBlocked, isLink: true)
            case let .blocked(reason):
                reportBlocked(URL(string: href), reason, isLink: true)
            }
        }

        // MARK: WKUIDelegate

        public func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            // Popups and window.open are always blocked.
            session.onNavigationBlocked(navigationAction.request.url, .popupBlocked)
            return nil
        }
    }
}

// MARK: - Context-menu web view

/// `WKWebView` subclass that redirects the native context-menu "Download Linked File" item.
///
/// On macOS WebKit presents its link context menu from `rightMouseDown` and builds the items
/// itself (`menu(for:)` is never consulted). `willOpenMenu(_:with:)` is the public NSView hook
/// that receives the populated menu. The download item is identified by WebKit's stable
/// `WKMenuItemIdentifierDownloadLinkedFile` identifier (with action/tag/title fallbacks) and
/// retargeted to this subclass; all other items are left untouched. The right-click location is
/// captured so the coordinator can resolve the hovered anchor to a validated `chim://` member.
@MainActor
final class ArticleContextMenuWebView: WKWebView {
    /// Called when the user selects the native "Download Linked File" item.
    var onDownloadLinkedFile: ((NSPoint?) -> Void)?

    /// Window-space location of the right-click / control-click that opened the menu.
    private var contextClickLocation: NSPoint?

    /// Last menu presented by WebKit. Internal so runtime tests can exercise the retargeted item.
    private(set) var lastOpenedMenu: NSMenu?

    override func rightMouseDown(with event: NSEvent) {
        contextClickLocation = event.locationInWindow
        super.rightMouseDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            contextClickLocation = event.locationInWindow
        }
        super.mouseDown(with: event)
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        lastOpenedMenu = menu
        if let index = menu.items.firstIndex(where: Self.isDownloadLinkedFileItem) {
            menu.items[index].target = self
            menu.items[index].action = #selector(downloadLinkedFileFromMenu(_:))
        }
        super.willOpenMenu(menu, with: event)
    }

    override func didCloseMenu(_ menu: NSMenu, with event: NSEvent?) {
        super.didCloseMenu(menu, with: event)
        lastOpenedMenu = nil
    }

    private static func isDownloadLinkedFileItem(_ item: NSMenuItem) -> Bool {
        let identifier = (item.identifier?.rawValue ?? "").lowercased()
        if identifier.contains("downloadlinkedfile") {
            return true
        }
        let action = item.action.map { NSStringFromSelector($0) } ?? ""
        guard action == "forwardContextMenuAction:" else { return false }
        if item.tag == 2 {
            return true
        }
        let title = item.title.lowercased()
        return title.contains("download linked") || title.contains("загрузить файл по ссылке")
    }

    @objc private func downloadLinkedFileFromMenu(_ sender: Any?) {
        let location = contextClickLocation
        contextClickLocation = nil
        onDownloadLinkedFile?(location)
    }
}

// MARK: - Controller

/// Imperative handle for load, zoom, scroll and find actions on an `ArticleWebView`.
///
/// The controller holds no WebKit objects itself; it forwards to the coordinator bound by the
/// representable. Calls made before binding (a load, a scroll restore or a zoom) are queued.
@MainActor
public final class ArticleWebController: ObservableObject {
    public private(set) var currentURL: URL?
    public private(set) var loadState: ArticleWebLoadState = .idle
    public private(set) var title = ""
    /// Desired page zoom in 0.5...3.0; default 1.0.
    public private(set) var zoom: CGFloat

    fileprivate weak var coordinator: ArticleWebView.Coordinator?

    private enum PendingLoad {
        case url(URL)
        case member(String, String?, String?)
    }

    private var pendingLoad: PendingLoad?
    private var pendingScrollOffset: CGPoint?

    public init(initialZoom: CGFloat = 1.0) {
        self.zoom = Self.clampedZoom(initialZoom.isFinite ? initialZoom : 1.0)
    }

    /// Current scroll offset in points from the top-left of the document.
    public var scrollOffset: CGPoint {
        coordinator?.currentScrollOffset ?? .zero
    }

    /// Loads a `chim://` member URL. Queues until the content security rules are installed.
    public func load(_ url: URL) {
        if let coordinator {
            coordinator.requestLoad(url: url)
        } else {
            pendingLoad = .url(url)
        }
    }

    /// Loads a root-relative archive member (exact, then unique case-insensitive).
    public func load(member: String, fragment: String? = nil, query: String? = nil) {
        if let coordinator {
            coordinator.requestLoad(member: member, fragment: fragment, query: query)
        } else {
            pendingLoad = .member(member, fragment, query)
        }
    }

    /// Re-fetches the current member from the provider, bypassing WebKit's cache.
    public func reload() {
        coordinator?.reload()
    }

    public func stopLoading() {
        pendingLoad = nil
        coordinator?.stop()
    }

    /// Sets `WKWebView.pageZoom`, clamped to 0.5...3.0. Non-finite values are ignored.
    public func setZoom(_ zoom: CGFloat) {
        guard zoom.isFinite else { return }
        let clamped = Self.clampedZoom(zoom)
        self.zoom = clamped
        coordinator?.applyZoom()
    }

    /// Restores a saved scroll offset (points, top-left origin). Applied after page layout; if the
    /// page is loaded already it is applied immediately with a short retry for late layout.
    public func restoreScrollOffset(_ offset: CGPoint) {
        guard offset.x.isFinite, offset.y.isFinite else { return }
        if let coordinator {
            coordinator.restoreScrollOffset(offset)
        } else {
            pendingScrollOffset = CGPoint(x: max(0, offset.x), y: max(0, offset.y))
        }
    }

    /// Scrolls to an anchor on the current page without JavaScript.
    public func scrollToFragment(_ fragment: String) {
        coordinator?.scrollToFragment(fragment)
    }

    /// Native page find (case-insensitive, wrapping). The completion receives `matchFound`;
    /// repeated calls with the same query advance to the next/previous match.
    public func find(_ query: String, forward: Bool = true, completion: (@MainActor (Bool) -> Void)? = nil) {
        guard let coordinator else {
            completion?(false)
            return
        }
        coordinator.find(query, forward: forward, completion: completion)
    }

    /// Returns keyboard focus to the article web view.
    public func focus() {
        coordinator?.focus()
    }

    // MARK: Coordinator plumbing

    fileprivate func bind(to coordinator: ArticleWebView.Coordinator) {
        self.coordinator = coordinator
        if let pending = pendingLoad {
            pendingLoad = nil
            switch pending {
            case let .url(url):
                coordinator.requestLoad(url: url)
            case let .member(member, fragment, query):
                coordinator.requestLoad(member: member, fragment: fragment, query: query)
            }
        }
        if let offset = pendingScrollOffset {
            pendingScrollOffset = nil
            coordinator.restoreScrollOffset(offset)
        }
        coordinator.applyZoom()
    }

    fileprivate func detach(from coordinator: ArticleWebView.Coordinator) {
        if self.coordinator === coordinator {
            self.coordinator = nil
        }
    }

    fileprivate func noteLoading(_ url: URL) {
        currentURL = url
        loadState = .loading(url)
    }

    fileprivate func noteLoaded(_ url: URL) {
        currentURL = url
        loadState = .loaded(url)
    }

    fileprivate func noteFailed(_ url: URL?, message: String) {
        if let url { currentURL = url }
        loadState = .failed(url, message: message)
    }

    fileprivate func noteURL(_ url: URL) {
        currentURL = url
    }

    fileprivate func noteTitle(_ value: String) {
        title = value
    }

    private static func clampedZoom(_ value: CGFloat) -> CGFloat {
        min(max(value, 0.5), 3.0)
    }
}
