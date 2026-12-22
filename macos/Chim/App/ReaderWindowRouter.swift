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
}

/// Routes every file-open source to exactly one native document window.
///
/// SwiftUI creates windows through `WindowGroup(for: DocumentLaunch.self)`;
/// this router captures the `openWindow` action and keeps a weak registry of
/// live windows so that a file that is already open is focused instead of
/// duplicated, and a pristine welcome window is reused for the first open.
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
    private var pendingLaunches: [DocumentLaunch] = []
    private var sessionOpens: [String: SessionOpen] = [:]
    private var pendingPaths: Set<String> = []
    /// Bumped when the set of live reader windows changes, so title-bar
    /// disambiguation re-evaluates in the other windows.
    private(set) var windowRevision = 0

    /// Installed by the first reader root that appears. The closure stays
    /// valid for the lifetime of the process, so it also opens windows after
    /// every window was closed.
    @ObservationIgnored private var openWindowHandler: ((DocumentLaunch) -> Void)?

    init(recents: RecentDocumentsStore = .shared) {
        self.recents = recents
    }

    // MARK: - Window registry

    func installOpenWindowHandler(_ handler: @escaping @MainActor (DocumentLaunch) -> Void) {
        openWindowHandler = { launch in handler(launch) }
        flushPendingLaunches()
    }

    func register(_ presenter: any ReaderWindowPresenting) {
        presenters.removeAll { $0.value == nil || $0.value === presenter }
        presenters.append(WeakPresenter(value: presenter))
        windowRevision += 1
        flushPendingLaunches()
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

    private func openFile(at url: URL) {
        let path = RecentDocumentsStore.canonicalPath(for: url)
        if let existing = livePresenters.first(where: { $0.presentedPath == path && $0.isWindowAttached }) {
            sessionOpens.removeValue(forKey: path)
            existing.focusWindow()
            return
        }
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
                if let existing = livePresenters.first(where: { $0.presentedPath == canonical && $0.isWindowAttached }) {
                    sessionOpens.removeValue(forKey: canonical)
                    existing.focusWindow()
                    return
                }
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

    private func enqueueOrOpen(_ launch: DocumentLaunch) {
        guard let openWindowHandler else {
            pendingLaunches.append(launch)
            return
        }
        openWindowHandler(launch)
    }

    private func flushPendingLaunches() {
        guard openWindowHandler != nil, !pendingLaunches.isEmpty else { return }
        let queued = pendingLaunches
        pendingLaunches.removeAll()
        for launch in queued {
            if let path = launch.filePath {
                if livePresenters.contains(where: { $0.presentedPath == path && $0.isWindowAttached }) {
                    pendingPaths.remove(path)
                    continue
                }
                if let welcome = welcomePresenter() {
                    pendingPaths.remove(path)
                    welcome.present(launch)
                    continue
                }
            } else if launch.kind == .unsupportedFile, let welcome = welcomePresenter() {
                welcome.present(launch)
                continue
            }
            enqueueOrOpen(launch)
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
        flushPendingLaunches()
    }

    /// Called when a coordinator's window closed; any unconsumed grant for a
    /// file that never reached a window is released here.
    func presenterDidClose(_ presenter: any ReaderWindowPresenting) {
        presenters.removeAll { $0.value == nil || $0.value === presenter }
        windowRevision += 1
        if let path = presenter.presentedPath,
           !livePresenters.contains(where: { $0.presentedPath == path }) {
            pendingPaths.remove(path)
            if let open = sessionOpens.removeValue(forKey: path), open.ownsSecurityScope {
                open.url.stopAccessingSecurityScopedResource()
            }
        }
    }

    // MARK: - Menu actions

    func newWindow() {
        enqueueOrOpen(.welcome)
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
