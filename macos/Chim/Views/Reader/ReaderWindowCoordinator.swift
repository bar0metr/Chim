import AppKit
import Observation
import SwiftUI

/// A failed or refused open, shown inside its own window.
struct OpenFailure: Equatable {
    enum Reason: Equatable {
        case notCHM(fileName: String)
        case missingFile(fileName: String)
        case recentUnavailable(fileName: String)
        case unreadable(fileName: String, error: ReaderDocumentError?)
    }

    var reason: Reason
    /// Set while the document model reports a load failure.
    var error: ReaderDocumentError?

    var fileName: String {
        switch reason {
        case .notCHM(let name), .missingFile(let name), .recentUnavailable(let name), .unreadable(let name, _):
            return name
        }
    }

    var title: String {
        L10n.string("Couldn't Open “%@”", fileName)
    }

    /// Resolved on every read so a language change re-localizes the window.
    var message: String {
        switch reason {
        case .notCHM(let name):
            return L10n.string("“%@” isn’t a CHM file. Choose a file with the .chm extension.", name)
        case .missingFile(let name), .recentUnavailable(let name):
            return L10n.string("“%@” couldn’t be found. It may have been moved or deleted.", name)
        case .unreadable(_, let error):
            return error?.message ?? L10n.string("The book could not be opened.")
        }
    }

    var canRetry: Bool {
        switch reason {
        case .missingFile, .unreadable: return true
        case .notCHM, .recentUnavailable: return false
        }
    }
}

/// Which content the sidebar column shows.
enum ReaderSidebarMode: Equatable {
    /// The native outline with the Contents section and, when usable, Index.
    case outline
    /// Full-book search field, progress and results.
    case search
}

/// Everything one reader window owns: the document model, its web view
/// controller, sidebar/search/find state and the transient open-failure view.
///
/// The coordinator is the only object the SwiftUI views and menu commands
/// talk to; it translates their intents into `ReaderDocumentModel` calls and
/// keeps per-window state independent from every other window.
@MainActor
@Observable
final class ReaderWindowCoordinator: ReaderWindowPresenting {
    enum Phase: Equatable {
        case welcome
        case opening
        case ready
        case failed
    }

    // MARK: Identity and lifecycle

    let settings: AppSettings
    private(set) var launch: DocumentLaunch
    private(set) var phase: Phase
    private(set) var document: ReaderDocumentModel?
    private(set) var openFailure: OpenFailure?

    /// Canonical path of the file this window presents; nil for a pristine
    /// welcome window and for non-CHM rejections.
    private(set) var activePath: String?

    @ObservationIgnored private let router: ReaderWindowRouter
    @ObservationIgnored private let recents: RecentDocumentsStore
    @ObservationIgnored private(set) weak var attachedWindow: NSWindow?
    @ObservationIgnored private var fileAccess: FileAccess?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var closeObserver: NSObjectProtocol?
    @ObservationIgnored private var isClosed = false

    private struct FileAccess {
        let url: URL
        let didStartSecurityScope: Bool
    }

    // MARK: Web boundary

    private(set) var webSession: ArticleWebSession?
    private(set) var webController: ArticleWebController?
    @ObservationIgnored private var requestIDsByGeneration: [Int: UUID] = [:]
    @ObservationIgnored private var appliedScrollRequestID: Int?
    /// Last request handed to the web view; kept stable while WKWebView loads
    /// a clicked link natively so the page is not fetched twice.
    @ObservationIgnored private var currentWebRequest: ArticleWebRequest?
    /// Archive target of a link click the web view is loading by itself.
    @ObservationIgnored private var nativeNavigationTarget: String?
    /// Render generation whose load was already performed natively by the web
    /// view. Repeated SwiftUI updates for that generation must not mint a new
    /// request id, or the page would be fetched a second time later.
    @ObservationIgnored private var suppressedRenderGeneration: Int?
    @ObservationIgnored private var suppressedRenderTarget: String?
    @ObservationIgnored private var escapeMonitor: Any?
    @ObservationIgnored private var toolbarObserver: NSObjectProtocol?
    @ObservationIgnored private var languageObserver: NSObjectProtocol?
    @ObservationIgnored private var toolbarCleanupTask: Task<Void, Never>?

    // MARK: Sidebar

    /// Persisted-by-window visibility; new windows start from the setting.
    private(set) var sidebarVisible: Bool
    private(set) var sidebarMode: ReaderSidebarMode = .outline
    private(set) var searchFieldText: String = ""
    private(set) var searchFocusToken = 0
    /// Live vertical clip-view offset reported by the native outline.
    @ObservationIgnored var outlineScrollOffset: Double = 0
    /// One-shot scroll restoration request for the outline.
    private(set) var outlineRestoreOffset: Double = 0
    private(set) var outlineRestoreToken = 0
    @ObservationIgnored private var sidebarWasVisibleBeforeSearch = true
    @ObservationIgnored private var outlineOffsetBeforeSearch: Double = 0
    @ObservationIgnored private var searchTask: Task<Void, Never>?

    // MARK: Page find

    private(set) var isFindBarVisible = false
    private(set) var findQuery = ""
    /// nil while there is no query, true when the last find reported a match.
    private(set) var findHasMatch: Bool?
    private(set) var findFocusToken = 0
    @ObservationIgnored private var findRequestCounter = 0

    // MARK: Transient notice

    /// English source key of a navigation or page-load notice, localized when
    /// displayed. Nil when no notice is shown.
    private(set) var articleNoticeKey: String?

    // MARK: - Initialization

    init(
        launch: DocumentLaunch,
        settings: AppSettings = .shared,
        router: ReaderWindowRouter = .shared,
        recents: RecentDocumentsStore? = nil
    ) {
        self.launch = launch
        self.settings = settings
        self.router = router
        self.recents = recents ?? RecentDocumentsStore.shared
        self.sidebarVisible = settings.showSidebarInNewWindows
        self.phase = .welcome

        switch launch.kind {
        case .welcome:
            phase = .welcome
            activePath = nil
        case .file:
            activePath = launch.filePath.map { Self.canonical($0) }
            phase = .opening
        case .missingFile:
            activePath = launch.filePath.map { Self.canonical($0) }
            phase = .failed
            openFailure = OpenFailure(reason: .missingFile(fileName: launch.fileName))
        case .unavailableRecent:
            activePath = launch.filePath.map { Self.canonical($0) }
            phase = .failed
            openFailure = OpenFailure(reason: .recentUnavailable(fileName: launch.fileName))
        case .unsupportedFile:
            activePath = nil
            phase = .failed
            openFailure = OpenFailure(reason: .notCHM(fileName: launch.fileName))
        }
    }

    private static func canonical(_ path: String) -> String {
        RecentDocumentsStore.canonicalPath(for: URL(fileURLWithPath: path))
    }

    // MARK: - ReaderWindowPresenting

    var presentedPath: String? { activePath }

    var isPristineWelcome: Bool { phase == .welcome && activePath == nil }

    var isWindowAttached: Bool { attachedWindow != nil }

    var isReady: Bool { phase == .ready && document?.isReady == true }

    var activeDocument: ReaderDocumentModel? { isReady ? document : nil }

    func focusWindow() {
        NSApp.activate()
        attachedWindow?.makeKeyAndOrderFront(nil)
    }

    /// A pristine window created beyond the router's request: close it so the
    /// user never sees an extra empty window next to the one they opened.
    func dismissUnrequestedWelcome() {
        guard !isClosed else { return }
        close()
        attachedWindow?.close()
    }

    /// Router hands a file to a pristine welcome window.
    func presentFile(at url: URL) {
        discardFailedDocumentForReplacement()
        let canonicalPath = RecentDocumentsStore.canonicalPath(for: url)
        launch = DocumentLaunch(
            kind: .file,
            filePath: canonicalPath,
            displayName: URL(fileURLWithPath: canonicalPath).lastPathComponent)
        activePath = canonicalPath
        openFailure = nil
        phase = .opening
        start()
    }

    /// Router hands a failure launch (unsupported or unresolvable file) to a
    /// pristine welcome window.
    func present(_ launch: DocumentLaunch) {
        self.launch = launch
        switch launch.kind {
        case .welcome:
            activePath = nil
            phase = .welcome
            openFailure = nil
        case .file:
            discardFailedDocumentForReplacement()
            activePath = launch.filePath.map { Self.canonical($0) }
            openFailure = nil
            phase = .opening
            start()
        case .missingFile:
            activePath = launch.filePath.map { Self.canonical($0) }
            phase = .failed
            openFailure = OpenFailure(reason: .missingFile(fileName: launch.fileName))
        case .unavailableRecent:
            activePath = launch.filePath.map { Self.canonical($0) }
            phase = .failed
            openFailure = OpenFailure(reason: .recentUnavailable(fileName: launch.fileName))
        case .unsupportedFile:
            activePath = nil
            phase = .failed
            openFailure = OpenFailure(reason: .notCHM(fileName: launch.fileName))
        }
        MenuBarRelay.shared.documentStateDidChange()
    }

    /// A failed window reused for another file must let go of the previous
    /// model and its access before the new file starts loading.
    private func discardFailedDocumentForReplacement() {
        guard document != nil || fileAccess != nil else { return }
        loadTask?.cancel()
        loadTask = nil
        searchTask?.cancel()
        searchTask = nil
        let oldModel = document
        let oldAccess = fileAccess
        document = nil
        fileAccess = nil
        webSession = nil
        webController = nil
        appliedScrollRequestID = nil
        requestIDsByGeneration = [:]
        currentWebRequest = nil
        nativeNavigationTarget = nil
        suppressedRenderGeneration = nil
        suppressedRenderTarget = nil
        if let oldModel {
            Task { @MainActor in
                await oldModel.close()
                if let oldAccess, oldAccess.didStartSecurityScope {
                    oldAccess.url.stopAccessingSecurityScopedResource()
                }
            }
        } else if let oldAccess, oldAccess.didStartSecurityScope {
            oldAccess.url.stopAccessingSecurityScopedResource()
        }
    }

    // MARK: - Window attachment and loading

    /// Called by the window probe once the SwiftUI content is in a window.
    func attach(window: NSWindow) {
        guard attachedWindow !== window else { return }
        attachedWindow = window
        // Reader windows are opened explicitly from Finder, File → Open or
        // Open Recent; a restored window would only return as an empty
        // welcome, so opt it out of state restoration.
        window.isRestorable = false
        if closeObserver == nil {
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.close() }
            }
        }
        if launch.kind == .file || launch.kind == .missingFile, let path = launch.filePath {
            window.representedURL = URL(fileURLWithPath: path)
        }
        installEscapeMonitorIfNeeded()
        installToolbarObserversIfNeeded(in: window)
        Task { @MainActor [weak self] in
            guard let self, !self.isClosed else { return }
            self.router.register(self)
            // The router closes unrequested stray windows during register.
            guard !self.isClosed else { return }
            self.router.presenterDidAttach(self)
            guard !self.isClosed else { return }
            self.start()
        }
    }

    /// Starts the first load once per window.
    func start() {
        guard phase == .opening, document == nil, loadTask == nil, let path = activePath ?? launch.filePath.map({ Self.canonical($0) }) else {
            return
        }
        guard let access = acquireFileAccess(forPath: path) else {
            let name = launch.fileName.isEmpty ? (path as NSString).lastPathComponent : launch.fileName
            activePath = path
            phase = .failed
            openFailure = OpenFailure(reason: .missingFile(fileName: name))
            MenuBarRelay.shared.documentStateDidChange()
            return
        }

        let model = ReaderDocumentModel(fileURL: access.url, settings: settings)
        document = model
        requestIDsByGeneration = [:]
        appliedScrollRequestID = nil
        loadTask = Task { @MainActor [weak self, weak model] in
            guard let model else { return }
            await model.load()
            guard !Task.isCancelled, let self, self.document === model else { return }
            self.finishLoad(model)
        }
    }

    /// Resolves a usable URL and starts security-scoped access when needed.
    /// A session grant handed over by the router is consumed first; a recent
    /// bookmark is the fallback for restored windows.
    private func acquireFileAccess(forPath path: String) -> FileAccess? {
        if let existing = fileAccess, existing.url.path == path {
            return existing
        }
        releaseFileAccess()

        let url: URL
        let didStart: Bool
        if let session = router.takeSessionOpen(forPath: path) {
            url = session.url
            didStart = session.ownsSecurityScope ? true : url.startAccessingSecurityScopedResource()
        } else if let entry = recents.entry(forPath: path), let resolved = recents.resolve(entry) {
            url = resolved.url
            didStart = resolved.didStartSecurityScope
        } else {
            url = URL(fileURLWithPath: path)
            didStart = url.startAccessingSecurityScopedResource()
        }

        guard FileManager.default.fileExists(atPath: url.path) else {
            if didStart { url.stopAccessingSecurityScopedResource() }
            return nil
        }
        let access = FileAccess(url: url, didStartSecurityScope: didStart)
        fileAccess = access
        return access
    }

    private func releaseFileAccess() {
        if let access = fileAccess {
            if access.didStartSecurityScope { access.url.stopAccessingSecurityScopedResource() }
            fileAccess = nil
        }
    }

    /// Escape closes the page find bar first and otherwise leaves book search,
    /// even when keyboard focus is inside the web view or a result row.
    private func installEscapeMonitorIfNeeded() {
        guard escapeMonitor == nil else { return }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53, !event.modifierFlags.contains(.command) else {
                return event
            }
            // Pass only Sendable values into the main-actor check; the event
            // itself stays in this (main-thread) monitor callback.
            let eventWindowID = event.window.map(ObjectIdentifier.init)
            let consumed = MainActor.assumeIsolated { [weak self] () -> Bool in
                guard let self, let eventWindowID, let attached = self.attachedWindow,
                      ObjectIdentifier(attached) == eventWindowID,
                      NSApp.keyWindow === attached else {
                    return false
                }
                if self.isFindBarVisible {
                    self.hideFindBar()
                    return true
                }
                if self.sidebarMode == .search {
                    self.endBookSearch()
                    return true
                }
                return false
            }
            return consumed ? nil : event
        }
    }

    private func removeEscapeMonitor() {
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
            self.escapeMonitor = nil
        }
    }

    /// SwiftUI's automatic sidebar toggle survived `.toolbar(removing:)` on
    /// macOS 27. Removing that system item with AppKit keeps the toolbar at
    /// exactly the five specified controls while the custom toggle stays
    /// intact and the sidebar keeps its 260pt width.
    private func installToolbarObserversIfNeeded(in window: NSWindow) {
        if toolbarObserver == nil {
            toolbarObserver = NotificationCenter.default.addObserver(
                forName: Notification.Name("NSToolbarWillAddItemNotification"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.scheduleToolbarCleanup()
                }
            }
        }
        if languageObserver == nil {
            languageObserver = NotificationCenter.default.addObserver(
                forName: .chimLanguageDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.scheduleToolbarCleanup()
                }
            }
        }
        scheduleToolbarCleanup()
    }

    private func scheduleToolbarCleanup() {
        toolbarCleanupTask?.cancel()
        toolbarCleanupTask = Task { @MainActor [weak self] in
            // The automatic item is inserted right after the toolbar reports
            // it; let AppKit finish before pruning.
            try? await Task.sleep(nanoseconds: 40_000_000)
            guard !Task.isCancelled else { return }
            self?.stripAutomaticSidebarToggle()
        }
    }

    private func stripAutomaticSidebarToggle() {
        guard let window = attachedWindow, let toolbar = window.toolbar else { return }
        for item in toolbar.items {
            let identifier = item.itemIdentifier.rawValue
            let lowered = identifier.lowercased()
            let isAutomatic = lowered == "com.apple.swiftui.navigationsplitview.togglesidebar"
                || (lowered.contains("navigationsplitview") && lowered.contains("toggle"))
                || lowered.hasSuffix(".togglesidebar")
            guard isAutomatic, let index = toolbar.items.firstIndex(where: { $0 === item }) else { continue }
            toolbar.removeItem(at: index)
        }
    }

    private func finishLoad(_ model: ReaderDocumentModel) {
        loadTask = nil
        guard document === model else { return }
        if model.isReady {
            phase = .ready
            openFailure = nil
            createWebBoundary(for: model)
            router.noteOpened(url: model.fileURL)
            scheduleToolbarCleanup()
        } else {
            let error = model.loadError
            phase = .failed
            openFailure = OpenFailure(
                reason: .unreadable(fileName: model.fileURL.lastPathComponent, error: error),
                error: error)
        }
        MenuBarRelay.shared.documentStateDidChange()
    }

    /// Retry after a failure: reloads the same document or re-resolves a
    /// missing file, which may have appeared since the failed attempt.
    func retryOpen() {
        guard phase == .failed else { return }
        if let model = document {
            openFailure = nil
            phase = .opening
            MenuBarRelay.shared.documentStateDidChange()
            loadTask = Task { @MainActor [weak self, weak model] in
                guard let model else { return }
                await model.retryLoad()
                guard !Task.isCancelled, let self, self.document === model else { return }
                self.finishLoad(model)
            }
        } else {
            openFailure = nil
            phase = .opening
            loadTask = nil
            MenuBarRelay.shared.documentStateDidChange()
            start()
        }
    }

    /// Open CHM from the welcome or failed window, replacing its content.
    func openFromThisWindow() {
        router.chooseFilesToOpen(replacing: self)
    }

    /// Closing the window cancels loading, closes the archive and releases
    /// any security-scoped access. Idempotent.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        loadTask?.cancel()
        loadTask = nil
        searchTask?.cancel()
        searchTask = nil
        if let observer = closeObserver {
            NotificationCenter.default.removeObserver(observer)
            closeObserver = nil
        }
        if let toolbarObserver {
            NotificationCenter.default.removeObserver(toolbarObserver)
            self.toolbarObserver = nil
        }
        if let languageObserver {
            NotificationCenter.default.removeObserver(languageObserver)
            self.languageObserver = nil
        }
        toolbarCleanupTask?.cancel()
        toolbarCleanupTask = nil
        removeEscapeMonitor()
        let access = fileAccess
        fileAccess = nil
        if let model = document {
            // Keep security-scoped access until the model finished closing
            // pending reads and flushing saved state.
            Task { @MainActor in
                await model.close()
                if let access, access.didStartSecurityScope {
                    access.url.stopAccessingSecurityScopedResource()
                }
            }
        } else if let access, access.didStartSecurityScope {
            access.url.stopAccessingSecurityScopedResource()
        }
        document = nil
        webSession = nil
        webController = nil
        router.presenterDidClose(self)
    }

    // MARK: - Window title and subtitle

    var windowTitle: String {
        switch phase {
        case .welcome:
            return "Chim"
        case .failed:
            return openFailure?.title ?? "Chim"
        case .opening:
            let name = launch.fileName
            return name.isEmpty ? "Chim" : name
        case .ready:
            guard let model = document else { return "Chim" }
            let page = model.currentPageTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !page.isEmpty { return page }
            let display = model.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !display.isEmpty { return display }
            return model.fileURL.lastPathComponent
        }
    }

    var windowSubtitle: String {
        guard phase == .ready, let model = document else { return "" }
        let title = windowTitle
        let book = model.bookTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = model.fileURL.lastPathComponent
        var subtitle = (!book.isEmpty && book != title) ? book : fileName
        // Two open books with the same file name from different folders stay
        // distinguishable in the title bar.
        _ = router.windowRevision
        if router.hasOtherWindow(sharingFileName: fileName, excluding: self) {
            let folder = model.fileURL.deletingLastPathComponent().lastPathComponent
            if !folder.isEmpty { subtitle += " — \(folder)" }
        }
        return subtitle
    }

    // MARK: - Web boundary wiring

    private func createWebBoundary(for model: ReaderDocumentModel) {
        guard let resolver = model.webResolver else { return }
        let session = ArticleWebSession(
            resolver: resolver,
            provider: { [weak model] url in
                guard let model else { throw ReaderDocumentError.notReady }
                return try await model.schemeResource(for: url)
            },
            onLinkActivated: { [weak self] destination in
                self?.handleLinkActivated(destination)
            },
            onNavigationBlocked: { [weak self] _, reason in
                self?.handleNavigationBlocked(reason)
            },
            onLoadStateChanged: { [weak self] state in
                self?.handleWebLoadState(state)
            },
            onTitleChanged: { _ in },
            onScrollOffsetChanged: { [weak self] point in
                self?.handleScrollReport(point)
            }
        )
        webSession = session
        webController = ArticleWebController(initialZoom: CGFloat(model.zoom))
        appliedScrollRequestID = nil
        currentWebRequest = nil
        nativeNavigationTarget = nil
        suppressedRenderGeneration = nil
        suppressedRenderTarget = nil
    }

    /// Stable one-shot load request for the model's current render generation.
    func webRequest(for render: ArticleRenderRequest?) -> ArticleWebRequest? {
        guard let render else { return nil }
        // A clicked same-book link is already loading natively in WKWebView.
        // The model bumps its render generation for history and persistence,
        // but minting a new request here would fetch the page a second time
        // and lose the native fragment scroll. Keep the previous request id
        // for exactly that generation.
        if let generation = suppressedRenderGeneration,
           generation == render.generation,
           suppressedRenderTarget == render.target,
           let currentWebRequest {
            return currentWebRequest
        }
        if let nativeTarget = nativeNavigationTarget,
           render.target == nativeTarget,
           let currentWebRequest {
            self.nativeNavigationTarget = nil
            suppressedRenderGeneration = render.generation
            suppressedRenderTarget = render.target
            return currentWebRequest
        }
        let id: UUID
        if let existing = requestIDsByGeneration[render.generation] {
            id = existing
        } else {
            id = UUID()
            requestIDsByGeneration[render.generation] = id
        }
        let request = ArticleWebRequest(url: render.url, id: id)
        currentWebRequest = request
        return request
    }

    private func handleLinkActivated(_ destination: CHMDestination) {
        guard let model = document else { return }
        switch destination {
        case .member(let reference):
            nativeNavigationTarget = reference.member
            Task { @MainActor [weak self] in
                let generationBefore = model.pageLoadGeneration
                await model.navigate(to: reference.member, fragment: reference.fragment, fromUserLink: true)
                if model.pageLoadGeneration == generationBefore,
                   self?.nativeNavigationTarget == reference.member {
                    // No render change to absorb: the native navigation needs
                    // no suppression on a later, unrelated generation.
                    self?.nativeNavigationTarget = nil
                }
                self?.signalMenus()
            }
        case .blocked(.memberNotFound(let path)):
            // Show the document's own localized inline missing-topic page.
            Task { @MainActor [weak self] in
                await model.navigate(to: path, fromUserLink: true)
                self?.signalMenus()
            }
        case .blocked(let reason):
            articleNoticeKey = Self.noticeKey(for: reason)
        case .external:
            // External URLs are opened by the web layer; blocked destinations
            // arrive through onNavigationBlocked.
            break
        }
    }

    private func handleNavigationBlocked(_ reason: CHMURLBlockReason) {
        articleNoticeKey = Self.noticeKey(for: reason)
    }

    private static func noticeKey(for reason: CHMURLBlockReason) -> String {
        switch reason {
        case .memberNotFound:
            return "This topic couldn’t be found in the book."
        case .ambiguousMember:
            return "This link is ambiguous in this book."
        case .traversalAboveRoot, .encodedSeparator, .controlCharacter,
             .invalidPercentEscape, .invalidUTF8, .malformedReference:
            return "This link points outside the book."
        case .crossBookArchive, .malformedArchiveLink:
            return "Links to other books aren’t opened."
        case .automaticNetworkLoadBlocked, .invalidExternalURL:
            return "Automatic network access is blocked."
        case .popupBlocked, .subframeBlocked:
            return "Pop-ups are blocked."
        default:
            return "This link can’t be opened."
        }
    }

    func dismissArticleNotice() {
        articleNoticeKey = nil
    }

    private func handleWebLoadState(_ state: ArticleWebLoadState) {
        switch state {
        case .idle:
            break
        case .loading:
            if isFindBarVisible { findHasMatch = nil }
        case .loaded:
            articleNoticeKey = nil
            applyScrollRequestIfNeeded()
            if isFindBarVisible, !findQuery.isEmpty {
                performFind(forward: true, query: findQuery)
            }
        case .failed:
            articleNoticeKey = "The page couldn’t be displayed."
        }
    }

    private func handleScrollReport(_ point: CGPoint) {
        document?.updateScrollOffset(Double(point.y))
    }

    /// Applies the model's pending scroll/fragment/anchor request once the
    /// page for its generation has finished loading, then clears it.
    func applyScrollRequestIfNeeded() {
        guard let model = document, let request = model.scrollRequest else { return }
        guard request.id != appliedScrollRequestID else { return }
        guard request.generation == model.pageLoadGeneration else { return }
        guard let controller = webController else { return }
        if case .loaded = controller.loadState {} else { return }
        appliedScrollRequestID = request.id
        if let offset = request.offset, offset > 0 {
            controller.restoreScrollOffset(CGPoint(x: 0, y: CGFloat(offset)))
        } else if let fragment = request.fragment, !fragment.isEmpty {
            controller.scrollToFragment(fragment)
        } else {
            controller.restoreScrollOffset(.zero)
        }
        model.clearScrollRequest(id: request.id)
    }

    /// Keeps the web layer's page zoom in step with the model's window zoom.
    func applyZoomToWeb() {
        guard let model = document, let controller = webController else { return }
        controller.setZoom(CGFloat(model.zoom))
    }

    // MARK: - Navigation, history, zoom

    func goBack() {
        guard let model = document, model.canGoBack else { return }
        articleNoticeKey = nil
        Task { @MainActor [weak self] in
            await model.goBack()
            self?.signalMenus()
        }
    }

    func goForward() {
        guard let model = document, model.canGoForward else { return }
        articleNoticeKey = nil
        Task { @MainActor [weak self] in
            await model.goForward()
            self?.signalMenus()
        }
    }

    func goHome() {
        guard let model = document else { return }
        articleNoticeKey = nil
        Task { @MainActor [weak self] in
            await model.goHome()
            self?.signalMenus()
        }
    }

    func openContentsNode(_ id: String) {
        guard let model = document else { return }
        Task { @MainActor [weak self] in
            await model.openNode(id)
            self?.signalMenus()
        }
    }

    func openIndexEntry(_ entry: ReaderIndexEntry) {
        guard let model = document else { return }
        Task { @MainActor [weak self] in
            await model.openIndexEntry(entry)
            self?.signalMenus()
        }
    }

    /// User expanded or collapsed a contents group in the outline.
    func setNodeExpanded(_ id: String, _ expanded: Bool) {
        document?.setExpanded(id, expanded)
    }

    func zoomIn() {
        guard let model = activeDocument else { return }
        model.zoomIn()
        applyZoomToWeb()
    }

    func zoomOut() {
        guard let model = activeDocument else { return }
        model.zoomOut()
        applyZoomToWeb()
    }

    func actualSize() {
        guard let model = activeDocument else { return }
        model.resetZoom()
        applyZoomToWeb()
    }

    // MARK: - Encoding

    func selectDocumentEncoding(_ encoding: TextEncodingID) {
        guard let model = document else { return }
        Task { @MainActor [weak self] in
            await model.setDocumentEncoding(encoding)
            self?.signalMenus()
        }
    }

    func selectNavigationEncoding(_ encoding: TextEncodingID) {
        guard let model = document else { return }
        Task { @MainActor [weak self] in
            await model.setNavigationEncoding(encoding)
            self?.signalMenus()
        }
    }

    func resetEncodings() {
        guard let model = document else { return }
        Task { @MainActor [weak self] in
            await model.resetEncodings()
            self?.signalMenus()
        }
    }

    /// Localized effective value of the Document control, derived from the
    /// structured state so a language change re-localizes it immediately.
    static func effectiveDocumentText(_ state: ReaderEncodingState) -> String {
        if state.documentSelection == .automatic {
            if let resolved = state.documentResolved {
                return L10n.string("Automatic (%@)", L10n.string(resolved.localizationKey))
            }
            return L10n.string("Automatic")
        }
        return L10n.string(state.documentSelection.localizationKey)
    }

    /// Localized effective value of the Contents & Index control.
    static func effectiveNavigationText(_ state: ReaderEncodingState) -> String {
        if state.navigationSelection == .automatic {
            if state.isNavigationMixed { return L10n.string("Mixed") }
            if let resolved = state.navigationResolved {
                return L10n.string("Automatic (%@)", L10n.string(resolved.localizationKey))
            }
            return L10n.string("Automatic")
        }
        return L10n.string(state.navigationSelection.localizationKey)
    }

    static func actualPageText(_ state: ReaderEncodingState) -> String? {
        guard let actual = state.currentPageActualEncoding else { return nil }
        return L10n.string(actual.localizationKey)
    }

    // MARK: - Sidebar

    func toggleSidebar() {
        guard isReady else { return }
        sidebarVisible.toggle()
        MenuBarRelay.shared.documentStateDidChange()
    }

    func setSidebarVisible(_ visible: Bool) {
        guard sidebarVisible != visible else { return }
        sidebarVisible = visible
        MenuBarRelay.shared.documentStateDidChange()
    }

    /// Native outline reports its vertical scroll offset.
    func reportOutlineScrollOffset(_ offset: Double) {
        outlineScrollOffset = offset
    }

    // MARK: - Full-book search

    func beginBookSearch() {
        guard isReady else { return }
        if sidebarMode == .search {
            sidebarVisible = true
            searchFocusToken += 1
            return
        }
        sidebarWasVisibleBeforeSearch = sidebarVisible
        outlineOffsetBeforeSearch = outlineScrollOffset
        sidebarMode = .search
        sidebarVisible = true
        searchFocusToken += 1
        MenuBarRelay.shared.documentStateDidChange()
    }

    func toggleBookSearch() {
        guard isReady else { return }
        if sidebarMode == .search {
            endBookSearch()
        } else {
            beginBookSearch()
        }
    }

    /// Escape: cancel indexing, clear results and return to the sidebar state
    /// (visibility, Contents/Index outline and its scroll position) from
    /// before the search. Focus returns to the article.
    func endBookSearch() {
        guard sidebarMode == .search else { return }
        searchTask?.cancel()
        searchTask = nil
        document?.cancelSearch()
        document?.clearSearch()
        searchFieldText = ""
        sidebarMode = .outline
        sidebarVisible = sidebarWasVisibleBeforeSearch
        outlineRestoreOffset = outlineOffsetBeforeSearch
        outlineRestoreToken += 1
        webController?.focus()
        MenuBarRelay.shared.documentStateDidChange()
    }

    func searchQueryChanged(_ text: String) {
        searchFieldText = text
        searchTask?.cancel()
        searchTask = nil
        guard let model = document else { return }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            model.clearSearch()
            return
        }
        searchTask = Task { @MainActor [weak model] in
            guard let model else { return }
            await model.updateSearchQuery(text)
        }
        MenuBarRelay.shared.documentStateDidChange()
    }

    func openSearchHit(_ hit: BookSearchHit) {
        guard let model = document else { return }
        articleNoticeKey = nil
        Task { @MainActor [weak self] in
            await model.openSearchHit(hit)
            self?.signalMenus()
        }
    }

    // MARK: - Page find

    func showFindBar() {
        guard isReady else { return }
        isFindBarVisible = true
        findFocusToken += 1
        MenuBarRelay.shared.documentStateDidChange()
    }

    /// Closes the find bar, clears highlights and returns focus to the page.
    func hideFindBar() {
        guard isFindBarVisible else { return }
        isFindBarVisible = false
        findQuery = ""
        findHasMatch = nil
        findRequestCounter += 1
        _ = webController?.find("")
        webController?.focus()
        MenuBarRelay.shared.documentStateDidChange()
    }

    func findQueryChanged(_ text: String) {
        findQuery = text
        findRequestCounter += 1
        if text.isEmpty {
            findHasMatch = nil
            _ = webController?.find("")
            return
        }
        performFind(forward: true, query: text)
    }

    func findNext() {
        guard isFindBarVisible, !findQuery.isEmpty else { return }
        performFind(forward: true, query: findQuery)
    }

    func findPrevious() {
        guard isFindBarVisible, !findQuery.isEmpty else { return }
        performFind(forward: false, query: findQuery)
    }

    private func performFind(forward: Bool, query: String) {
        guard let controller = webController else { return }
        let counter = findRequestCounter
        controller.find(query, forward: forward) { [weak self] found in
            guard let self, self.isFindBarVisible, self.findRequestCounter == counter, self.findQuery == query else { return }
            self.findHasMatch = found
        }
    }

    /// Whether Edit → Find Next / Find Previous currently have something to do.
    var canStepFind: Bool { isFindBarVisible && !findQuery.isEmpty }

    // MARK: - Menu relay

    private func signalMenus() {
        MenuBarRelay.shared.documentStateDidChange()
    }
}
