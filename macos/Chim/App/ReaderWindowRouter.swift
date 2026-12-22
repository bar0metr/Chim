import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// A window whose file access was granted for this process.
struct SessionOpen {
    let url: URL
    /// True when the caller already started security-scoped access and the
    /// receiving window now owns stopping it.
    let ownsSecurityScope: Bool
}

/// The window-facing surface used by ``ReaderWindowRouter``.
@MainActor
protocol ReaderWindowPresenting: AnyObject {
    /// Canonical path of the file this window is showing, opening or failing
    /// to open. Nil for a pristine welcome window.
    var presentedPath: String? { get }
    /// True while the window only offers the initial Open CHM action.
    var isPristineWelcome: Bool { get }
    /// True once the window is attached and usable.
    var isWindowAttached: Bool { get }
    var attachedWindow: NSWindow? { get }
    func presentFile(at url: URL)
    func present(_ launch: DocumentLaunch)
    func focusWindow()
    /// Closes a pristine window SwiftUI created beyond what the router asked
    /// for (a stray extra welcome window on macOS 27).
    func dismissUnrequestedWelcome()
}

/// Routes every file-open source to exactly one native document window.
///
/// Every SwiftUI window starts as a plain welcome window owned by the router.
/// A launch that arrives while a pristine welcome window is attached is
/// presented into that window. Launches that arrive earlier (Finder cold
/// launch) wait until the initial window registers, and later launches are
/// paired one-to-one with newly requested plain windows. This avoids relying
/// on `openWindow(id:value:)`, which on macOS 27 can create both a default
/// welcome window and a value window for a single request.
@MainActor
@Observable
final class ReaderWindowRouter {
    static let shared = ReaderWindowRouter()
    static let windowGroupID = "reader"

    private struct WeakPresenter {
        weak var value: (any ReaderWindowPresenting)?
    }

    private let recents: RecentDocumentsStore
    private var presenters: [WeakPresenter] = []
    /// Launches waiting for a pristine welcome window. One launch is consumed
    /// per window that registers.
    private var pendingLaunches: [DocumentLaunch] = []
    private var sessionOpens: [String: SessionOpen] = [:]
    private var pendingPaths: Set<String> = []
    /// True once a window of this process registered for the first time.
    /// Launches that arrive earlier (Finder cold launch) belong to the
    /// initial SwiftUI window, which may not have reported itself yet.
    @ObservationIgnored private var hasRegisteredFirstPresenter = false
    /// Number of fresh windows requested through ``openWindowHandler`` that
    /// have not registered yet. Keeps repeated flushes from requesting more
    /// than one window for the same queued launch.
    @ObservationIgnored private var pendingWindowRequests = 0
    /// Bumped when the set of live reader windows changes, so title-bar
    /// disambiguation re-evaluates in the other windows.
    private(set) var windowRevision = 0

    /// Installed by every reader root's `onAppear`. Opens one additional plain
    /// welcome window; the closure stays valid for the lifetime of the
    /// process, including after every window was closed.
    @ObservationIgnored private var openWindowHandler: (() -> Void)?

    init(recents: RecentDocumentsStore = .shared) {
        self.recents = recents
    }

    // MARK: - Window registry

    func installOpenWindowHandler(_ handler: @escaping @MainActor () -> Void) {
        openWindowHandler = { handler() }
        processPendingLaunches()
    }

    func register(_ presenter: any ReaderWindowPresenting) {
        let isFirstRegistration = !hasRegisteredFirstPresenter
        if !isFirstRegistration, pendingWindowRequests == 0, pendingLaunches.isEmpty,
           presenter.isPristineWelcome {
            // Programmatic window creation on macOS 27 also emits an extra
            // pristine welcome window. Nothing is waiting for it: close it
            // instead of keeping an empty stray window around.
            presenter.dismissUnrequestedWelcome()
            return
        }
        presenters.removeAll { $0.value == nil || $0.value === presenter }
        presenters.append(WeakPresenter(value: presenter))
        hasRegisteredFirstPresenter = true
        if pendingWindowRequests > 0 {
            pendingWindowRequests -= 1
        }
        windowRevision += 1
        processPendingLaunches()
    }

    func unregister(_ presenter: any ReaderWindowPresenting) {
        presenters.removeAll { $0.value == nil || $0.value === presenter }
        windowRevision += 1
    }

    /// True when another live window shows a file with the same name.
    func hasOtherWindow(sharingFileName fileName: String, excluding presenter: any ReaderWindowPresenting) -> Bool {
        livePresenters.contains { other in
            guard other !== presenter, let path = other.presentedPath else { return false }
            return (path as NSString).lastPathComponent == fileName
        }
    }

    /// Live windows, oldest registration first.
    private var livePresenters: [any ReaderWindowPresenting] {
        presenters.compactMap(\.value)
    }

    // MARK: - File access hand-off

    func rememberSessionOpen(_ open: SessionOpen) {
        let path = RecentDocumentsStore.canonicalPath(for: open.url)
        sessionOpens[path] = open
    }

    /// Transfers the session's grant for `path` to the calling window, if any.
    func takeSessionOpen(forPath path: String) -> SessionOpen? {
        sessionOpens.removeValue(forKey: path)
    }

    private func releaseSessionOpen(forPath path: String) {
        if let open = sessionOpens.removeValue(forKey: path), open.ownsSecurityScope {
            open.url.stopAccessingSecurityScopedResource()
        }
    }

    // MARK: - Opening

    /// Handles Finder, Open With, panel, drag and drop URLs.
    func route(urls: [URL]) {
        let plan = FileOpenPlanner.plan(for: urls)
        for file in plan.files {
            rememberSessionOpen(SessionOpen(url: file, ownsSecurityScope: false))
            openFile(at: file)
        }
        for failure in plan.failures {
            presentLaunch(failure)
        }
    }

    func openRecent(_ entry: RecentDocument) {
        let canonicalPath = entry.filePath
        if let existing = livePresenters.first(where: { $0.presentedPath == canonicalPath }) {
            existing.focusWindow()
            return
        }
        guard let resolved = recents.resolve(entry) else {
            presentLaunch(.unavailableRecent(name: entry.fileName, path: canonicalPath))
            return
        }
        let resolvedPath = RecentDocumentsStore.canonicalPath(for: resolved.url)
        if let existing = livePresenters.first(where: { $0.presentedPath == resolvedPath }) {
            resolved.stopAccessing()
            existing.focusWindow()
            return
        }
        rememberSessionOpen(SessionOpen(url: resolved.url, ownsSecurityScope: resolved.didStartSecurityScope))
        openFile(at: resolved.url)
    }

    /// Called by a window only after the document loaded successfully.
    func noteOpened(url: URL) {
        recents.record(url: url)
    }

    /// Focuses an attached window that already presents `path`.
    private func focusIfOpen(path: String) -> Bool {
        guard let existing = livePresenters.first(where: { $0.presentedPath == path && $0.isWindowAttached }) else {
            return false
        }
        releaseSessionOpen(forPath: path)
        existing.focusWindow()
        return true
    }

    private func openFile(at url: URL) {
        let path = RecentDocumentsStore.canonicalPath(for: url)
        if focusIfOpen(path: path) { return }
        // A window created earlier in this turn has not appeared yet; let it
        // receive the file instead of opening a duplicate.
        if pendingPaths.contains(path) || livePresenters.contains(where: { $0.presentedPath == path }) {
            return
        }
        if let welcome = welcomePresenter() {
            welcome.presentFile(at: url)
            return
        }
        pendingPaths.insert(path)
        enqueueOrOpen(.file(url))
    }

    private func presentLaunch(_ launch: DocumentLaunch) {
        switch launch.kind {
        case .file, .missingFile, .unavailableRecent:
            if let path = launch.filePath {
                let canonical = RecentDocumentsStore.canonicalPath(for: URL(fileURLWithPath: path))
                if focusIfOpen(path: canonical) { return }
                if pendingPaths.contains(canonical) { return }
                if let welcome = welcomePresenter() {
                    welcome.present(launch)
                    return
                }
                pendingPaths.insert(canonical)
            }
            enqueueOrOpen(launch)
        case .unsupportedFile:
            if let welcome = welcomePresenter() {
                welcome.present(launch)
                return
            }
            enqueueOrOpen(launch)
        case .welcome:
            enqueueOrOpen(launch)
        }
    }

    /// Queues a launch for the next pristine window and makes sure windows are
    /// requested for launches that cannot be paired yet.
    private func enqueueOrOpen(_ launch: DocumentLaunch) {
        pendingLaunches.append(launch)
        processPendingLaunches()
    }

    /// Pairs queued launches with pristine attached welcome windows, then
    /// requests one fresh window for each launch still waiting. Called whenever
    /// a window registers/attaches, a handler is installed or a launch queues.
    private func processPendingLaunches() {
        guard let openWindowHandler, hasRegisteredFirstPresenter else { return }

        while !pendingLaunches.isEmpty, let welcome = welcomePresenter() {
            let launch = pendingLaunches.removeFirst()
            switch launch.kind {
            case .welcome:
                // An attached pristine window already satisfies a new-window
                // request made before startup finished.
                continue
            case .file, .missingFile, .unavailableRecent:
                if let path = launch.filePath {
                    let canonical = RecentDocumentsStore.canonicalPath(for: URL(fileURLWithPath: path))
                    if focusIfOpen(path: canonical) { continue }
                    pendingPaths.remove(canonical)
                }
                welcome.present(launch)
            case .unsupportedFile:
                welcome.present(launch)
            }
        }

        // Every remaining launch needs its own fresh, plain window. A requested
        // window is a welcome window like any other; when it registers, the
        // head of this queue is presented into it. Requesting once per pending
        // launch keeps repeated flushes from over-requesting.
        while pendingLaunches.count > pendingWindowRequests {
            pendingWindowRequests += 1
            openWindowHandler()
        }
    }

    private func welcomePresenter() -> (any ReaderWindowPresenting)? {
        let candidates = livePresenters.filter { $0.isPristineWelcome && $0.isWindowAttached }
        guard !candidates.isEmpty else { return nil }
        if let key = NSApp.keyWindow,
           let keyCandidate = candidates.first(where: { $0.attachedWindow === key }) {
            return keyCandidate
        }
        return candidates.first
    }

    // MARK: - Window lifecycle hooks

    /// Called when a coordinator attached its NSWindow.
    func presenterDidAttach(_ presenter: any ReaderWindowPresenting) {
        windowRevision += 1
        if let path = presenter.presentedPath {
            pendingPaths.remove(path)
        }
        processPendingLaunches()
    }

    /// Called when a coordinator's window closed; any unconsumed grant for a
    /// file that never reached a window is released here.
    func presenterDidClose(_ presenter: any ReaderWindowPresenting) {
        presenters.removeAll { $0.value == nil || $0.value === presenter }
        windowRevision += 1
        if let path = presenter.presentedPath,
           !livePresenters.contains(where: { $0.presentedPath == path }) {
            pendingPaths.remove(path)
            releaseSessionOpen(forPath: path)
        }
    }

    // MARK: - Menu actions

    /// File → New Window: one explicit empty window.
    func newWindow() {
        if hasRegisteredFirstPresenter, let openWindowHandler {
            // Count the request so its first window is kept although it stays
            // pristine; any additional window SwiftUI creates is dismissed.
            pendingWindowRequests += 1
            openWindowHandler()
            return
        }
        // Before the first window registers, that initial window is the new
        // empty window this request asks for.
        pendingLaunches.append(.welcome)
    }

    /// Cmd+O: choose one or more CHM files, then route each to its window.
    ///
    /// - Parameter replacing: A welcome or failed window that should show the
    ///   first chosen file itself instead of spawning yet another window.
    func chooseFilesToOpen(replacing presenter: (any ReaderWindowPresenting)? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.resolvesAliases = true
        panel.title = L10n.string("Open CHM…")
        panel.prompt = L10n.string("Open")
        panel.message = L10n.string("Choose a CHM file to read.")
        var types: [UTType] = []
        if let chm = UTType("com.microsoft.chm") { types.append(chm) }
        if let byExtension = UTType(filenameExtension: "chm"), !types.contains(byExtension) {
            types.append(byExtension)
        }
        panel.allowedContentTypes = types.isEmpty ? [.data] : types
        let handler: @MainActor (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK else { return }
            guard let self else { return }
            let plan = FileOpenPlanner.plan(for: panel.urls)
            var files = plan.files
            var failures = plan.failures
            if let presenter {
                if let first = files.first {
                    files.removeFirst()
                    self.rememberSessionOpen(SessionOpen(url: first, ownsSecurityScope: false))
                    presenter.presentFile(at: first)
                } else if let first = failures.first {
                    failures.removeFirst()
                    presenter.present(first)
                }
            }
            for file in files {
                self.rememberSessionOpen(SessionOpen(url: file, ownsSecurityScope: false))
                self.openFile(at: file)
            }
            for failure in failures {
                self.presentLaunch(failure)
            }
        }
        if let window = NSApp.keyWindow ?? livePresenters.compactMap({ $0.attachedWindow }).first {
            panel.beginSheetModal(for: window, completionHandler: handler)
        } else {
            handler(panel.runModal())
        }
    }

    /// Reopen action when no window is visible.
    func showWelcomeWindowIfNeeded() {
        guard !livePresenters.contains(where: { $0.isWindowAttached }) else { return }
        enqueueOrOpen(.welcome)
    }
}
