import AppKit
import Combine
import XCTest
@testable import Chim

/// Pure app-layer logic: launch classification, window routing and the
/// non-rendering state of reader window coordinators.
@MainActor
final class AppStateTests: XCTestCase {
    // MARK: - Fixtures

    private func makeDefaults() -> UserDefaults {
        let suite = "chim.tests.appstate.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suite)
        }
        return defaults
    }

    private func makeSettings(defaults: UserDefaults) -> AppSettings {
        let store = SavedDocumentStateStore(defaults: defaults)
        return AppSettings(defaults: defaults, documentState: store, languageSync: { _ in })
    }

    private func makeTempDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chim-appstate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
        }
        return directory
    }

    private func makeCoordinator(
        launch: DocumentLaunch,
        settings: AppSettings,
        router: ReaderWindowRouter,
        recents: RecentDocumentsStore
    ) -> ReaderWindowCoordinator {
        ReaderWindowCoordinator(launch: launch, settings: settings, router: router, recents: recents)
    }

    private final class LaunchRecorder {
        /// Number of fresh windows the router asked SwiftUI to open.
        var openWindowCalls = 0
    }

    private final class FakePresenter: ReaderWindowPresenting {
        var presentedPath: String?
        var isPristineWelcome: Bool
        var isWindowAttached = true
        var attachedWindow: NSWindow? { nil }
        var presentedURLs: [URL] = []
        var presentedLaunches: [DocumentLaunch] = []
        var focusCount = 0
        var dismissCount = 0

        init(presentedPath: String? = nil, attached: Bool = true) {
            self.presentedPath = presentedPath
            self.isPristineWelcome = presentedPath == nil
            self.isWindowAttached = attached
        }

        func presentFile(at url: URL) {
            presentedURLs.append(url)
            presentedPath = RecentDocumentsStore.canonicalPath(for: url)
            isPristineWelcome = false
        }

        func present(_ launch: DocumentLaunch) {
            presentedLaunches.append(launch)
            if let path = launch.filePath {
                presentedPath = RecentDocumentsStore.canonicalPath(for: URL(fileURLWithPath: path))
            }
            isPristineWelcome = false
        }

        func focusWindow() {
            focusCount += 1
        }

        func dismissUnrequestedWelcome() {
            dismissCount += 1
        }
    }

    // MARK: - DocumentLaunch and planning

    func testDocumentLaunchValuesRoundTripThroughCodable() throws {
        let file = DocumentLaunch.file(URL(fileURLWithPath: "/Books/Guide.chm"))
        let missing = DocumentLaunch.missingFile(path: "/Books/Missing.chm", name: "Missing.chm")
        let unsupported = DocumentLaunch.unsupportedFile(name: "notes.txt")
        let unavailable = DocumentLaunch.unavailableRecent(name: "Old.chm", path: "/Books/Old.chm")

        for launch in [DocumentLaunch.welcome, file, missing, unsupported, unavailable] {
            let data = try JSONEncoder().encode(launch)
            let decoded = try JSONDecoder().decode(DocumentLaunch.self, from: data)
            XCTAssertEqual(decoded, launch)
        }
        XCTAssertEqual(file.kind, .file)
        XCTAssertEqual(file.fileName, "Guide.chm")
        XCTAssertNil(DocumentLaunch.welcome.fileName.isEmpty ? nil : DocumentLaunch.welcome.fileName)
    }

    func testPlannerIgnoresNonFileURLsAndRejectsNonCHMFiles() {
        let urls = [
            URL(string: "https://example.com/book.chm")!,
            URL(fileURLWithPath: "/tmp/chim-plan/readme.txt"),
            URL(fileURLWithPath: "/tmp/chim-plan/Guide.CHM"),
        ]
        let plan = FileOpenPlanner.plan(for: urls)

        XCTAssertEqual(plan.files.map(\.lastPathComponent), ["Guide.CHM"])
        XCTAssertEqual(plan.failures.count, 1)
        guard case .unsupportedFile = plan.failures[0].kind else {
            return XCTFail("non-CHM file should become an unsupported launch")
        }
        XCTAssertEqual(plan.failures[0].fileName, "readme.txt")
    }

    func testPlannerDeduplicatesCanonicalPathsAndPreservesOrder() throws {
        let directory = try makeTempDirectory()
        let first = directory.appendingPathComponent("First.chm")
        let second = directory.appendingPathComponent("Second.chm")
        try Data("a".utf8).write(to: first)
        try Data("b".utf8).write(to: second)
        let alias = directory.appendingPathComponent("Alias.chm")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: first)

        let plan = FileOpenPlanner.plan(for: [second, first, alias, first, second])

        XCTAssertEqual(plan.files.count, 2)
        XCTAssertEqual(plan.files[0].lastPathComponent, "Second.chm")
        XCTAssertEqual(plan.files[1].path, RecentDocumentsStore.canonicalPath(for: first))
        XCTAssertTrue(plan.failures.isEmpty)
    }

    func testPlannerKeepsEveryRejectedFileAsItsOwnFailure() {
        let urls = [
            URL(fileURLWithPath: "/tmp/chim-plan/one.pdf"),
            URL(fileURLWithPath: "/tmp/chim-plan/two.pdf"),
            URL(fileURLWithPath: "/tmp/chim-plan/three.pdf"),
        ]
        let plan = FileOpenPlanner.plan(for: urls)
        XCTAssertTrue(plan.files.isEmpty)
        XCTAssertEqual(plan.failures.map(\.fileName), ["one.pdf", "two.pdf", "three.pdf"])
    }

    // MARK: - Coordinator state mapping

    func testWelcomeLaunchStartsPristineWithChimTitle() {
        let defaults = makeDefaults()
        let settings = makeSettings(defaults: defaults)
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let coordinator = makeCoordinator(
            launch: .welcome, settings: settings, router: ReaderWindowRouter(recents: recents), recents: recents)

        XCTAssertEqual(coordinator.phase, .welcome)
        XCTAssertTrue(coordinator.isPristineWelcome)
        XCTAssertFalse(coordinator.isReady)
        XCTAssertNil(coordinator.document)
        XCTAssertNil(coordinator.presentedPath)
        XCTAssertNil(coordinator.openFailure)
        XCTAssertEqual(coordinator.windowTitle, "Chim")
        XCTAssertEqual(coordinator.windowSubtitle, "")
        XCTAssertEqual(coordinator.sidebarMode, .outline)
        XCTAssertFalse(coordinator.isFindBarVisible)
        XCTAssertTrue(coordinator.sidebarVisible)
    }

    func testSidebarVisibilityForNewWindowsFollowsSetting() {
        let defaults = makeDefaults()
        let settings = makeSettings(defaults: defaults)
        settings.showSidebarInNewWindows = false
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let coordinator = makeCoordinator(
            launch: .welcome, settings: settings, router: ReaderWindowRouter(recents: recents), recents: recents)

        XCTAssertFalse(coordinator.sidebarVisible)
        // Toggling is only meaningful in a loaded document; a welcome window
        // keeps its pristine state.
        coordinator.toggleSidebar()
        XCTAssertFalse(coordinator.sidebarVisible)
        XCTAssertTrue(coordinator.isPristineWelcome)
    }

    func testUnsupportedLaunchShowsLocalizedFailureWithoutAPath() {
        let defaults = makeDefaults()
        let settings = makeSettings(defaults: defaults)
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let coordinator = makeCoordinator(
            launch: .unsupportedFile(name: "notes.txt"),
            settings: settings,
            router: ReaderWindowRouter(recents: recents),
            recents: recents)

        XCTAssertEqual(coordinator.phase, .failed)
        XCTAssertFalse(coordinator.isPristineWelcome)
        XCTAssertNil(coordinator.presentedPath)
        XCTAssertNil(coordinator.document)
        XCTAssertEqual(coordinator.openFailure?.reason, .notCHM(fileName: "notes.txt"))
        XCTAssertEqual(coordinator.openFailure?.canRetry, false)
        XCTAssertEqual(coordinator.windowTitle, coordinator.openFailure?.title)
        XCTAssertTrue(coordinator.windowTitle.contains("notes.txt"))
        XCTAssertTrue(coordinator.openFailure?.message.contains("notes.txt") == true)
    }

    func testMissingFileLaunchIsCanonicalAndCanRetry() {
        let defaults = makeDefaults()
        let settings = makeSettings(defaults: defaults)
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let rawPath = "/tmp/chim-state-\(UUID().uuidString)/../chim-missing/Guide.chm"
        let coordinator = makeCoordinator(
            launch: .missingFile(path: rawPath, name: "Guide.chm"),
            settings: settings,
            router: ReaderWindowRouter(recents: recents),
            recents: recents)

        XCTAssertEqual(coordinator.phase, .failed)
        XCTAssertEqual(coordinator.openFailure?.canRetry, true)
        XCTAssertNotNil(coordinator.presentedPath)
        XCTAssertEqual(coordinator.presentedPath, RecentDocumentsStore.canonicalPath(for: URL(fileURLWithPath: rawPath)))
        XCTAssertTrue(coordinator.presentedPath?.hasSuffix("Guide.chm") == true)
    }

    func testUnavailableRecentLaunchCannotRetry() {
        let defaults = makeDefaults()
        let settings = makeSettings(defaults: defaults)
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let coordinator = makeCoordinator(
            launch: .unavailableRecent(name: "Gone.chm", path: "/tmp/chim-gone/Gone.chm"),
            settings: settings,
            router: ReaderWindowRouter(recents: recents),
            recents: recents)

        XCTAssertEqual(coordinator.phase, .failed)
        XCTAssertEqual(coordinator.openFailure?.reason, .recentUnavailable(fileName: "Gone.chm"))
        XCTAssertEqual(coordinator.openFailure?.canRetry, false)
        XCTAssertNotNil(coordinator.presentedPath)
    }

    func testFileLaunchStartsInOpeningPhaseWithCanonicalPath() {
        let defaults = makeDefaults()
        let settings = makeSettings(defaults: defaults)
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let url = URL(fileURLWithPath: "/tmp/chim-open/Guide.chm")
        let coordinator = makeCoordinator(
            launch: .file(url), settings: settings, router: ReaderWindowRouter(recents: recents), recents: recents)

        XCTAssertEqual(coordinator.phase, .opening)
        XCTAssertEqual(coordinator.presentedPath, RecentDocumentsStore.canonicalPath(for: url))
        XCTAssertFalse(coordinator.isPristineWelcome)
        XCTAssertEqual(coordinator.windowTitle, "Guide.chm")
        XCTAssertNotNil(coordinator.windowTitle)
    }

    func testPresentReplacesWelcomeWithFailureAndBack() {
        let defaults = makeDefaults()
        let settings = makeSettings(defaults: defaults)
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let coordinator = makeCoordinator(
            launch: .welcome, settings: settings, router: ReaderWindowRouter(recents: recents), recents: recents)

        coordinator.present(.unsupportedFile(name: "photo.png"))
        XCTAssertEqual(coordinator.phase, .failed)
        XCTAssertEqual(coordinator.openFailure?.reason, .notCHM(fileName: "photo.png"))
        XCTAssertFalse(coordinator.isPristineWelcome)

        coordinator.present(.welcome)
        XCTAssertEqual(coordinator.phase, .welcome)
        XCTAssertNil(coordinator.openFailure)
        XCTAssertTrue(coordinator.isPristineWelcome)
        XCTAssertEqual(coordinator.windowTitle, "Chim")
    }

    // MARK: - File-access hand-off

    func testSessionOpenIsTransferredOnceByCanonicalPath() {
        let router = ReaderWindowRouter(recents: RecentDocumentsStore())
        let url = URL(fileURLWithPath: "/tmp/chim-session/Guide.chm")
        router.rememberSessionOpen(SessionOpen(url: url, ownsSecurityScope: true))
        let path = RecentDocumentsStore.canonicalPath(for: url)

        let first = router.takeSessionOpen(forPath: path)
        XCTAssertEqual(first?.url.path, path)
        XCTAssertEqual(first?.ownsSecurityScope, true)
        XCTAssertNil(router.takeSessionOpen(forPath: path))
    }

    // MARK: - Router

    func testRouteConsumesPristineWelcomeWindowForFirstFile() throws {
        let defaults = makeDefaults()
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let router = ReaderWindowRouter(recents: recents)
        let recorder = LaunchRecorder()
        router.installOpenWindowHandler { recorder.openWindowCalls += 1 }
        let welcome = FakePresenter()
        router.register(welcome)

        let book = URL(fileURLWithPath: "/tmp/chim-router/Guide.chm")
        router.route(urls: [book])

        XCTAssertEqual(welcome.presentedURLs.map(\.lastPathComponent), ["Guide.chm"])
        XCTAssertEqual(recorder.openWindowCalls, 0)
        XCTAssertFalse(welcome.isPristineWelcome)

        // The session grant is queued for the receiving window.
        let grant = router.takeSessionOpen(forPath: RecentDocumentsStore.canonicalPath(for: book))
        XCTAssertNotNil(grant)
        if let grant, grant.ownsSecurityScope { grant.url.stopAccessingSecurityScopedResource() }
    }

    func testRouteFocusesExistingWindowInsteadOfOpeningTheSameFileAgain() {
        let defaults = makeDefaults()
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let router = ReaderWindowRouter(recents: recents)
        let recorder = LaunchRecorder()
        router.installOpenWindowHandler { recorder.openWindowCalls += 1 }
        let book = URL(fileURLWithPath: "/tmp/chim-router/Guide.chm")
        let existing = FakePresenter(presentedPath: RecentDocumentsStore.canonicalPath(for: book))
        existing.isPristineWelcome = false
        router.register(existing)

        router.route(urls: [book])

        XCTAssertEqual(existing.focusCount, 1)
        XCTAssertTrue(existing.presentedURLs.isEmpty)
        XCTAssertEqual(recorder.openWindowCalls, 0)
        XCTAssertNil(router.takeSessionOpen(forPath: RecentDocumentsStore.canonicalPath(for: book)))
    }

    func testRunningAppWithNoWindowsRequestsOneWindowPerNewFileAndDeduplicatesPending() {
        let defaults = makeDefaults()
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let router = ReaderWindowRouter(recents: recents)
        let recorder = LaunchRecorder()
        router.installOpenWindowHandler { recorder.openWindowCalls += 1 }
        // The app ran before and all its windows were closed: startup queueing
        // no longer applies, but each launch still gets one fresh window.
        let earlierWindow = FakePresenter()
        router.register(earlierWindow)
        router.unregister(earlierWindow)

        let first = URL(fileURLWithPath: "/tmp/chim-router/First.chm")
        let second = URL(fileURLWithPath: "/tmp/chim-router/Second.chm")
        router.route(urls: [first, second, first, first])

        XCTAssertEqual(recorder.openWindowCalls, 2)

        // Repeated requests while the requested windows are still appearing
        // must not ask SwiftUI for more windows.
        router.route(urls: [first, second])
        XCTAssertEqual(recorder.openWindowCalls, 2)

        // The two requested plain windows, once they register, receive the two
        // files in FIFO order and nothing else is requested.
        let firstWindow = FakePresenter()
        router.register(firstWindow)
        let secondWindow = FakePresenter()
        router.register(secondWindow)
        XCTAssertEqual(firstWindow.presentedLaunches.map(\.fileName), ["First.chm"])
        XCTAssertEqual(secondWindow.presentedLaunches.map(\.fileName), ["Second.chm"])
        XCTAssertEqual(recorder.openWindowCalls, 2)

        // Each request also emits a stray extra welcome on macOS 27; both are
        // dismissed without touching the requested windows.
        let strayA = FakePresenter()
        router.register(strayA)
        let strayB = FakePresenter()
        router.register(strayB)
        XCTAssertEqual(strayA.dismissCount, 1)
        XCTAssertEqual(strayB.dismissCount, 1)
        XCTAssertTrue(strayA.presentedLaunches.isEmpty)
        XCTAssertTrue(strayB.presentedLaunches.isEmpty)
        XCTAssertEqual(recorder.openWindowCalls, 2)

        // Only the two kept windows are live: reopening either file focuses
        // its window instead of requesting another one.
        router.route(urls: [first, second])
        XCTAssertEqual(firstWindow.focusCount, 1)
        XCTAssertEqual(secondWindow.focusCount, 1)
        XCTAssertEqual(recorder.openWindowCalls, 2)
    }

    // MARK: - Cold launch (Finder / Open With) routing

    func testColdLaunchFileEventBeforeHandlerQuarantinesLaunchUntilFirstWindowRegisters() {
        let defaults = makeDefaults()
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let router = ReaderWindowRouter(recents: recents)
        let recorder = LaunchRecorder()
        let book = URL(fileURLWithPath: "/tmp/chim-router/Cold.chm")

        // The open event arrives before SwiftUI created its initial window.
        router.route(urls: [book])
        XCTAssertEqual(recorder.openWindowCalls, 0)

        // Ordering A: the first window's onAppear installs the openWindow
        // action before its window probe registers the presenter. Installing
        // the handler must not spawn a second window for the queued file.
        router.installOpenWindowHandler { recorder.openWindowCalls += 1 }
        XCTAssertEqual(recorder.openWindowCalls, 0)

        let welcome = FakePresenter()
        router.register(welcome)
        router.presenterDidAttach(welcome)

        XCTAssertEqual(welcome.presentedLaunches.map(\.kind), [.file])
        XCTAssertEqual(welcome.presentedLaunches.map(\.fileName), ["Cold.chm"])
        XCTAssertEqual(welcome.presentedPath, RecentDocumentsStore.canonicalPath(for: book))
        XCTAssertTrue(welcome.presentedURLs.isEmpty)
        XCTAssertFalse(welcome.isPristineWelcome)
        XCTAssertEqual(recorder.openWindowCalls, 0, "the initial welcome window must receive the file")

        // The queued path is no longer pending: a duplicate open event only
        // focuses the window that now shows the file.
        router.route(urls: [book])
        XCTAssertEqual(welcome.focusCount, 1)
        XCTAssertEqual(recorder.openWindowCalls, 0)
        XCTAssertTrue(welcome.presentedLaunches.count == 1)
    }

    func testColdLaunchFileEventBeforeHandlerInstallsFlushesWhenFirstWindowRegisters() {
        let defaults = makeDefaults()
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let router = ReaderWindowRouter(recents: recents)
        let recorder = LaunchRecorder()
        let book = URL(fileURLWithPath: "/tmp/chim-router/Late.chm")

        router.route(urls: [book])

        // Ordering B: the window registers and attaches before onAppear
        // installs the openWindow handler.
        let welcome = FakePresenter()
        router.register(welcome)
        router.presenterDidAttach(welcome)
        XCTAssertTrue(welcome.presentedLaunches.isEmpty)
        XCTAssertEqual(recorder.openWindowCalls, 0)

        router.installOpenWindowHandler { recorder.openWindowCalls += 1 }

        XCTAssertEqual(welcome.presentedLaunches.map(\.kind), [.file])
        XCTAssertEqual(welcome.presentedLaunches.map(\.fileName), ["Late.chm"])
        XCTAssertEqual(welcome.presentedPath, RecentDocumentsStore.canonicalPath(for: book))
        XCTAssertFalse(welcome.isPristineWelcome)
        XCTAssertEqual(recorder.openWindowCalls, 0)
    }

    func testColdLaunchTwoFilesReuseWelcomeForFirstAndRequestOneNewWindowForSecond() {
        let defaults = makeDefaults()
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let router = ReaderWindowRouter(recents: recents)
        let recorder = LaunchRecorder()
        let first = URL(fileURLWithPath: "/tmp/chim-router/First.chm")
        let second = URL(fileURLWithPath: "/tmp/chim-router/Second.chm")

        router.route(urls: [first, second, first])
        router.installOpenWindowHandler { recorder.openWindowCalls += 1 }
        let welcome = FakePresenter()
        router.register(welcome)
        router.presenterDidAttach(welcome)

        XCTAssertEqual(welcome.presentedLaunches.map(\.fileName), ["First.chm"])
        XCTAssertEqual(welcome.presentedPath, RecentDocumentsStore.canonicalPath(for: first))
        XCTAssertEqual(recorder.openWindowCalls, 1, "only the second file needs a fresh window")
        XCTAssertEqual(welcome.presentedLaunches.count, 1)

        // The requested plain window is paired with the second queued file.
        let secondWindow = FakePresenter()
        router.register(secondWindow)
        router.presenterDidAttach(secondWindow)
        XCTAssertEqual(secondWindow.presentedLaunches.map(\.kind), [.file])
        XCTAssertEqual(secondWindow.presentedLaunches.map(\.fileName), ["Second.chm"])
        XCTAssertEqual(secondWindow.presentedPath, RecentDocumentsStore.canonicalPath(for: second))
        XCTAssertEqual(recorder.openWindowCalls, 1)

        // macOS 27 also emits a stray pristine welcome for that request; it is
        // dismissed immediately and never becomes a live window.
        let strayWelcome = FakePresenter()
        router.register(strayWelcome)
        XCTAssertEqual(strayWelcome.dismissCount, 1)
        XCTAssertTrue(strayWelcome.presentedLaunches.isEmpty)
        XCTAssertEqual(recorder.openWindowCalls, 1)

        // Only the first two windows are live: reopening the second file
        // focuses the window that received it.
        router.route(urls: [second])
        XCTAssertEqual(secondWindow.focusCount, 1)
        XCTAssertEqual(strayWelcome.focusCount, 0)
        XCTAssertEqual(recorder.openWindowCalls, 1)
    }

    func testSecondOpenEventBeforeInitialWindowRegistersStillQueuesBehindFirst() {
        let defaults = makeDefaults()
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let router = ReaderWindowRouter(recents: recents)
        let recorder = LaunchRecorder()
        let first = URL(fileURLWithPath: "/tmp/chim-router/One.chm")
        let second = URL(fileURLWithPath: "/tmp/chim-router/Two.chm")

        router.route(urls: [first])
        // The handler is installed, but the initial window has not registered
        // yet: a second open event must still queue instead of opening a
        // window of its own.
        router.installOpenWindowHandler { recorder.openWindowCalls += 1 }
        router.route(urls: [second])
        XCTAssertEqual(recorder.openWindowCalls, 0)

        let welcome = FakePresenter()
        router.register(welcome)
        router.presenterDidAttach(welcome)

        XCTAssertEqual(welcome.presentedLaunches.map(\.fileName), ["One.chm"])
        XCTAssertEqual(recorder.openWindowCalls, 1)
        XCTAssertTrue(welcome.presentedURLs.isEmpty)

        let secondWindow = FakePresenter()
        router.register(secondWindow)
        XCTAssertEqual(secondWindow.presentedLaunches.map(\.fileName), ["Two.chm"])
        let strayWelcome = FakePresenter()
        router.register(strayWelcome)
        XCTAssertEqual(strayWelcome.dismissCount, 1)
        XCTAssertEqual(recorder.openWindowCalls, 1)
    }

    func testColdLaunchRejectedFileReusesInitialWelcomeWindow() {
        let defaults = makeDefaults()
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let router = ReaderWindowRouter(recents: recents)
        let recorder = LaunchRecorder()

        router.route(urls: [URL(fileURLWithPath: "/tmp/chim-router/notes.txt")])
        router.installOpenWindowHandler { recorder.openWindowCalls += 1 }
        let welcome = FakePresenter()
        router.register(welcome)
        router.presenterDidAttach(welcome)

        XCTAssertEqual(welcome.presentedLaunches.map(\.kind), [.unsupportedFile])
        XCTAssertEqual(welcome.presentedLaunches.map(\.fileName), ["notes.txt"])
        XCTAssertEqual(recorder.openWindowCalls, 0)
    }

    func testNormalLaunchShowsOnlyTheDefaultWelcomeWindow() {
        let defaults = makeDefaults()
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let router = ReaderWindowRouter(recents: recents)
        let recorder = LaunchRecorder()

        router.installOpenWindowHandler { recorder.openWindowCalls += 1 }
        let welcome = FakePresenter()
        router.register(welcome)
        router.presenterDidAttach(welcome)

        XCTAssertEqual(recorder.openWindowCalls, 0)
        XCTAssertTrue(welcome.presentedLaunches.isEmpty)
        XCTAssertTrue(welcome.presentedURLs.isEmpty)
        XCTAssertTrue(welcome.isPristineWelcome)
        XCTAssertEqual(welcome.dismissCount, 0, "the automatic initial window is legitimate")

        // Any further unrequested welcome registration at startup is stray.
        let strayWelcome = FakePresenter()
        router.register(strayWelcome)
        XCTAssertEqual(strayWelcome.dismissCount, 1)
        XCTAssertEqual(recorder.openWindowCalls, 0)
    }

    func testQueuedNewWindowRequestDuringStartupDoesNotDuplicateInitialWelcome() {
        let defaults = makeDefaults()
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let router = ReaderWindowRouter(recents: recents)
        let recorder = LaunchRecorder()

        router.newWindow()
        router.installOpenWindowHandler { recorder.openWindowCalls += 1 }
        let welcome = FakePresenter()
        router.register(welcome)
        router.presenterDidAttach(welcome)

        XCTAssertEqual(recorder.openWindowCalls, 0)
        XCTAssertTrue(welcome.isPristineWelcome)
    }

    // MARK: - Later opens and explicit New Window

    func testLaterOpenWhileReaderWindowIsOpenRequestsOneWindowAndPairsItWithSecondFile() {
        let defaults = makeDefaults()
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let router = ReaderWindowRouter(recents: recents)
        let recorder = LaunchRecorder()
        router.installOpenWindowHandler { recorder.openWindowCalls += 1 }
        let attached = FakePresenter()
        router.register(attached)
        router.presenterDidAttach(attached)

        let first = URL(fileURLWithPath: "/tmp/chim-router/First.chm")
        let second = URL(fileURLWithPath: "/tmp/chim-router/Second.chm")
        router.route(urls: [first])
        XCTAssertEqual(attached.presentedURLs.map(\.lastPathComponent), ["First.chm"])
        XCTAssertFalse(attached.isPristineWelcome)
        XCTAssertEqual(recorder.openWindowCalls, 0)

        router.route(urls: [second])
        XCTAssertEqual(recorder.openWindowCalls, 1, "one later open asks for exactly one fresh window")
        XCTAssertEqual(attached.presentedURLs.map(\.lastPathComponent), ["First.chm"], "existing reader window is untouched")

        // While the requested window is still being created, installing the
        // new window's handler and attaching must not request another window.
        router.installOpenWindowHandler { recorder.openWindowCalls += 1 }
        XCTAssertEqual(recorder.openWindowCalls, 1)

        let secondWindow = FakePresenter()
        router.register(secondWindow)
        router.presenterDidAttach(secondWindow)

        XCTAssertEqual(secondWindow.presentedLaunches.map(\.kind), [.file])
        XCTAssertEqual(secondWindow.presentedLaunches.map(\.fileName), ["Second.chm"])
        XCTAssertEqual(secondWindow.presentedLaunches.first?.filePath, RecentDocumentsStore.canonicalPath(for: second))
        XCTAssertEqual(recorder.openWindowCalls, 1, "registration must not request another window")
        XCTAssertFalse(secondWindow.isPristineWelcome)

        // One request, two welcome registrations: the extra pristine window
        // SwiftUI adds is closed, and the requested file stays in one window.
        let strayWelcome = FakePresenter()
        router.register(strayWelcome)
        XCTAssertEqual(strayWelcome.dismissCount, 1)
        XCTAssertTrue(strayWelcome.presentedLaunches.isEmpty)
        XCTAssertEqual(recorder.openWindowCalls, 1)

        // A duplicate open focuses the kept window and creates nothing.
        router.route(urls: [second])
        XCTAssertEqual(secondWindow.focusCount, 1)
        XCTAssertEqual(attached.focusCount, 0)
        XCTAssertEqual(recorder.openWindowCalls, 1)
    }

    func testAfterAllWindowsClosedLaterOpenRequestsOneWindowAndPresentsFileOnRegister() {
        let defaults = makeDefaults()
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let router = ReaderWindowRouter(recents: recents)
        let recorder = LaunchRecorder()
        router.installOpenWindowHandler { recorder.openWindowCalls += 1 }
        let welcome = FakePresenter()
        router.register(welcome)
        router.presenterDidAttach(welcome)
        router.unregister(welcome)

        let book = URL(fileURLWithPath: "/tmp/chim-router/Later.chm")
        router.route(urls: [book])
        XCTAssertEqual(recorder.openWindowCalls, 1)

        let later = FakePresenter()
        router.register(later)

        XCTAssertEqual(later.presentedLaunches.map(\.kind), [.file])
        XCTAssertEqual(later.presentedLaunches.map(\.fileName), ["Later.chm"])
        XCTAssertEqual(recorder.openWindowCalls, 1)

        let strayWelcome = FakePresenter()
        router.register(strayWelcome)
        XCTAssertEqual(strayWelcome.dismissCount, 1)
        XCTAssertEqual(later.dismissCount, 0)
        XCTAssertEqual(recorder.openWindowCalls, 1)
    }

    func testExplicitNewWindowWhileRunningRequestsOnePlainWelcomeWindow() {
        let defaults = makeDefaults()
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let router = ReaderWindowRouter(recents: recents)
        let recorder = LaunchRecorder()
        router.installOpenWindowHandler { recorder.openWindowCalls += 1 }
        let attached = FakePresenter()
        router.register(attached)
        router.presenterDidAttach(attached)
        router.route(urls: [URL(fileURLWithPath: "/tmp/chim-router/First.chm")])
        XCTAssertFalse(attached.isPristineWelcome)

        router.newWindow()
        XCTAssertEqual(recorder.openWindowCalls, 1)

        let newEmpty = FakePresenter()
        router.register(newEmpty)
        router.presenterDidAttach(newEmpty)

        XCTAssertEqual(recorder.openWindowCalls, 1)
        XCTAssertTrue(newEmpty.presentedLaunches.isEmpty)
        XCTAssertTrue(newEmpty.isPristineWelcome)
        XCTAssertEqual(newEmpty.dismissCount, 0, "the first window answers New Window")
        XCTAssertEqual(attached.presentedURLs.map(\.lastPathComponent), ["First.chm"])

        // The stray companion window of the same request is dismissed, so the
        // explicit New Window command leaves exactly one empty window.
        let strayWelcome = FakePresenter()
        router.register(strayWelcome)
        XCTAssertEqual(strayWelcome.dismissCount, 1)
        XCTAssertTrue(strayWelcome.presentedLaunches.isEmpty)
        XCTAssertEqual(recorder.openWindowCalls, 1)
        XCTAssertTrue(newEmpty.isPristineWelcome)
    }

    // MARK: - Rejections, recents

    func testRouteDeliversRejectedFilesToErrorWindows() {
        let defaults = makeDefaults()
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let router = ReaderWindowRouter(recents: recents)
        let recorder = LaunchRecorder()
        router.installOpenWindowHandler { recorder.openWindowCalls += 1 }
        // The app is already running with zero windows.
        let earlierWindow = FakePresenter()
        router.register(earlierWindow)
        router.unregister(earlierWindow)

        router.route(urls: [URL(fileURLWithPath: "/tmp/chim-router/readme.txt"), URL(string: "https://example.com")!])
        XCTAssertEqual(recorder.openWindowCalls, 1)

        let errorWindow = FakePresenter()
        router.register(errorWindow)
        XCTAssertEqual(errorWindow.presentedLaunches.count, 1)
        XCTAssertEqual(errorWindow.presentedLaunches.first?.kind, .unsupportedFile)
        XCTAssertEqual(errorWindow.presentedLaunches.first?.fileName, "readme.txt")
        XCTAssertEqual(recorder.openWindowCalls, 1)

        let strayWelcome = FakePresenter()
        router.register(strayWelcome)
        XCTAssertEqual(strayWelcome.dismissCount, 1)
        XCTAssertEqual(recorder.openWindowCalls, 1)
    }

    func testRejectedFileReusesPristineWelcomeWindow() {
        let defaults = makeDefaults()
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let router = ReaderWindowRouter(recents: recents)
        let recorder = LaunchRecorder()
        router.installOpenWindowHandler { recorder.openWindowCalls += 1 }
        let welcome = FakePresenter()
        router.register(welcome)

        router.route(urls: [URL(fileURLWithPath: "/tmp/chim-router/readme.txt")])

        XCTAssertEqual(welcome.presentedLaunches.count, 1)
        XCTAssertEqual(welcome.presentedLaunches.first?.kind, .unsupportedFile)
        XCTAssertEqual(recorder.openWindowCalls, 0)
    }

    func testOpenRecentTransfersResolvedGrantToWindow() throws {
        let defaults = makeDefaults()
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let directory = try makeTempDirectory()
        let book = directory.appendingPathComponent("Recent.chm")
        try Data("recent".utf8).write(to: book)
        XCTAssertTrue(recents.record(url: book))
        let entry = try XCTUnwrap(recents.entries.first)

        let router = ReaderWindowRouter(recents: recents)
        let recorder = LaunchRecorder()
        router.installOpenWindowHandler { recorder.openWindowCalls += 1 }
        let welcome = FakePresenter()
        router.register(welcome)

        router.openRecent(entry)

        XCTAssertEqual(welcome.presentedURLs.count, 1)
        XCTAssertEqual(RecentDocumentsStore.canonicalPath(for: welcome.presentedURLs[0]), RecentDocumentsStore.canonicalPath(for: book))
        XCTAssertEqual(recorder.openWindowCalls, 0)
        let grant = router.takeSessionOpen(forPath: RecentDocumentsStore.canonicalPath(for: book))
        XCTAssertEqual(grant?.url.path, welcome.presentedURLs[0].path)
        if let grant, grant.ownsSecurityScope { grant.url.stopAccessingSecurityScopedResource() }
    }

    func testOpenRecentWithBrokenBookmarkShowsUnavailableLaunch() {
        let defaults = makeDefaults()
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let router = ReaderWindowRouter(recents: recents)
        let recorder = LaunchRecorder()
        router.installOpenWindowHandler { recorder.openWindowCalls += 1 }
        // The app is already running with zero windows.
        let earlierWindow = FakePresenter()
        router.register(earlierWindow)
        router.unregister(earlierWindow)
        let broken = RecentDocument(
            filePath: "/tmp/chim-router/Gone.chm",
            fileName: "Gone.chm",
            bookmark: Data([0x01, 0x02, 0x03]),
            usesSecurityScope: false,
            lastOpened: Date())

        router.openRecent(broken)
        XCTAssertEqual(recorder.openWindowCalls, 1)

        let errorWindow = FakePresenter()
        router.register(errorWindow)
        XCTAssertEqual(errorWindow.presentedLaunches.count, 1)
        XCTAssertEqual(errorWindow.presentedLaunches.first?.kind, .unavailableRecent)
        XCTAssertEqual(errorWindow.presentedLaunches.first?.fileName, "Gone.chm")
        XCTAssertEqual(recorder.openWindowCalls, 1)

        let strayWelcome = FakePresenter()
        router.register(strayWelcome)
        XCTAssertEqual(strayWelcome.dismissCount, 1)
        XCTAssertEqual(recorder.openWindowCalls, 1)
    }

    func testOpenRecentAtStartupIsPresentedIntoInitialWelcomeWindow() throws {
        let defaults = makeDefaults()
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let directory = try makeTempDirectory()
        let book = directory.appendingPathComponent("Startup.chm")
        try Data("startup".utf8).write(to: book)
        XCTAssertTrue(recents.record(url: book))
        let entry = try XCTUnwrap(recents.entries.first)

        let router = ReaderWindowRouter(recents: recents)
        let recorder = LaunchRecorder()
        router.installOpenWindowHandler { recorder.openWindowCalls += 1 }
        router.openRecent(entry)
        XCTAssertEqual(recorder.openWindowCalls, 0)

        let welcome = FakePresenter()
        router.register(welcome)
        router.presenterDidAttach(welcome)

        XCTAssertEqual(welcome.presentedLaunches.map(\.kind), [.file])
        XCTAssertEqual(welcome.presentedLaunches.map(\.fileName), ["Startup.chm"])
        XCTAssertEqual(welcome.presentedPath, RecentDocumentsStore.canonicalPath(for: book))
        XCTAssertEqual(recorder.openWindowCalls, 0)

        let grant = router.takeSessionOpen(forPath: RecentDocumentsStore.canonicalPath(for: book))
        XCTAssertNotNil(grant)
        XCTAssertEqual(
            grant.map { RecentDocumentsStore.canonicalPath(for: $0.url) },
            RecentDocumentsStore.canonicalPath(for: book))
        if let grant, grant.ownsSecurityScope { grant.url.stopAccessingSecurityScopedResource() }
    }

    func testMenuBarRelaySignalsDocumentStateChanges() {
        let relay = MenuBarRelay.shared
        let expectation = expectation(description: "objectWillChange")
        var cancellable: AnyCancellable?
        cancellable = relay.objectWillChange.sink {
            expectation.fulfill()
        }
        defer { cancellable?.cancel() }
        relay.documentStateDidChange()
        wait(for: [expectation], timeout: 1)
    }

    // MARK: - Encoding menu wording

    private func encodingState(
        documentSelection: TextEncodingID,
        navigationSelection: TextEncodingID,
        documentResolved: TextEncodingID?,
        actual: TextEncodingID?,
        navigationResolved: TextEncodingID?,
        mixed: Bool
    ) -> ReaderEncodingState {
        ReaderEncodingState(
            documentSelection: documentSelection,
            navigationSelection: navigationSelection,
            documentResolved: documentResolved,
            currentPageActualEncoding: actual,
            navigationResolved: navigationResolved,
            isNavigationMixed: mixed,
            documentEffectiveText: "unused",
            navigationEffectiveText: "unused",
            currentPageActualText: nil)
    }

    func testEffectiveEncodingWordingIsDerivedFromStructuredState() {
        let autoWindows = encodingState(
            documentSelection: .automatic,
            navigationSelection: .automatic,
            documentResolved: .windows1251,
            actual: .windows1251,
            navigationResolved: .windows1251,
            mixed: false)
        XCTAssertEqual(
            ReaderWindowCoordinator.effectiveDocumentText(autoWindows),
            L10n.string("Automatic (%@)", L10n.string(TextEncodingID.windows1251.localizationKey)))
        XCTAssertEqual(
            ReaderWindowCoordinator.effectiveNavigationText(autoWindows),
            L10n.string("Automatic (%@)", L10n.string(TextEncodingID.windows1251.localizationKey)))
        XCTAssertEqual(
            ReaderWindowCoordinator.actualPageText(autoWindows),
            L10n.string(TextEncodingID.windows1251.localizationKey))

        let mixedNavigation = encodingState(
            documentSelection: .utf8,
            navigationSelection: .automatic,
            documentResolved: .utf8,
            actual: .utf8,
            navigationResolved: nil,
            mixed: true)
        XCTAssertEqual(ReaderWindowCoordinator.effectiveDocumentText(mixedNavigation), L10n.string("encoding.utf8"))
        XCTAssertEqual(ReaderWindowCoordinator.effectiveNavigationText(mixedNavigation), L10n.string("Mixed"))

        let manual = encodingState(
            documentSelection: .automatic,
            navigationSelection: .windows1251,
            documentResolved: nil,
            actual: nil,
            navigationResolved: nil,
            mixed: false)
        XCTAssertEqual(ReaderWindowCoordinator.effectiveNavigationText(manual), L10n.string("encoding.windows1251"))
        XCTAssertNil(ReaderWindowCoordinator.actualPageText(manual))
    }
}
