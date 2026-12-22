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
        var launches: [DocumentLaunch] = []
    }

    private final class FakePresenter: ReaderWindowPresenting {
        var presentedPath: String?
        var isPristineWelcome: Bool
        var isWindowAttached = true
        var attachedWindow: NSWindow? { nil }
        var presentedURLs: [URL] = []
        var presentedLaunches: [DocumentLaunch] = []
        var focusCount = 0

        init(presentedPath: String? = nil) {
            self.presentedPath = presentedPath
            self.isPristineWelcome = presentedPath == nil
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
        router.installOpenWindowHandler { launch in recorder.launches.append(launch) }
        let welcome = FakePresenter()
        router.register(welcome)

        let book = URL(fileURLWithPath: "/tmp/chim-router/Guide.chm")
        router.route(urls: [book])

        XCTAssertEqual(welcome.presentedURLs.map(\.lastPathComponent), ["Guide.chm"])
        XCTAssertTrue(recorder.launches.isEmpty)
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
        router.installOpenWindowHandler { launch in recorder.launches.append(launch) }
        let book = URL(fileURLWithPath: "/tmp/chim-router/Guide.chm")
        let existing = FakePresenter(presentedPath: RecentDocumentsStore.canonicalPath(for: book))
        existing.isPristineWelcome = false
        router.register(existing)

        router.route(urls: [book])

        XCTAssertEqual(existing.focusCount, 1)
        XCTAssertTrue(existing.presentedURLs.isEmpty)
        XCTAssertTrue(recorder.launches.isEmpty)
        XCTAssertNil(router.takeSessionOpen(forPath: RecentDocumentsStore.canonicalPath(for: book)))
    }

    func testRouteWithoutWindowsOpensOneWindowPerNewFileAndDeduplicatesPending() {
        let defaults = makeDefaults()
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let router = ReaderWindowRouter(recents: recents)
        let recorder = LaunchRecorder()
        router.installOpenWindowHandler { launch in recorder.launches.append(launch) }

        let first = URL(fileURLWithPath: "/tmp/chim-router/First.chm")
        let second = URL(fileURLWithPath: "/tmp/chim-router/Second.chm")
        router.route(urls: [first, second, first, first])

        XCTAssertEqual(recorder.launches.map(\.fileName), ["First.chm", "Second.chm"])
        XCTAssertEqual(recorder.launches.map(\.kind), [.file, .file])

        // A repeated request while the windows are still appearing must not
        // schedule duplicates.
        router.route(urls: [first, second])
        XCTAssertEqual(recorder.launches.count, 2)
    }

    func testRouteDeliversRejectedFilesToErrorWindows() {
        let defaults = makeDefaults()
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let router = ReaderWindowRouter(recents: recents)
        let recorder = LaunchRecorder()
        router.installOpenWindowHandler { launch in recorder.launches.append(launch) }

        router.route(urls: [URL(fileURLWithPath: "/tmp/chim-router/readme.txt"), URL(string: "https://example.com")!])

        XCTAssertEqual(recorder.launches.count, 1)
        XCTAssertEqual(recorder.launches.first?.kind, .unsupportedFile)
        XCTAssertEqual(recorder.launches.first?.fileName, "readme.txt")
    }

    func testRejectedFileReusesPristineWelcomeWindow() {
        let defaults = makeDefaults()
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let router = ReaderWindowRouter(recents: recents)
        let recorder = LaunchRecorder()
        router.installOpenWindowHandler { launch in recorder.launches.append(launch) }
        let welcome = FakePresenter()
        router.register(welcome)

        router.route(urls: [URL(fileURLWithPath: "/tmp/chim-router/readme.txt")])

        XCTAssertEqual(welcome.presentedLaunches.count, 1)
        XCTAssertEqual(welcome.presentedLaunches.first?.kind, .unsupportedFile)
        XCTAssertTrue(recorder.launches.isEmpty)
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
        router.installOpenWindowHandler { launch in recorder.launches.append(launch) }
        let welcome = FakePresenter()
        router.register(welcome)

        router.openRecent(entry)

        XCTAssertEqual(welcome.presentedURLs.count, 1)
        XCTAssertEqual(RecentDocumentsStore.canonicalPath(for: welcome.presentedURLs[0]), RecentDocumentsStore.canonicalPath(for: book))
        XCTAssertTrue(recorder.launches.isEmpty)
        let grant = router.takeSessionOpen(forPath: RecentDocumentsStore.canonicalPath(for: book))
        XCTAssertEqual(grant?.url.path, welcome.presentedURLs[0].path)
        if let grant, grant.ownsSecurityScope { grant.url.stopAccessingSecurityScopedResource() }
    }

    func testOpenRecentWithBrokenBookmarkShowsUnavailableLaunch() {
        let defaults = makeDefaults()
        let recents = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let router = ReaderWindowRouter(recents: recents)
        let recorder = LaunchRecorder()
        router.installOpenWindowHandler { launch in recorder.launches.append(launch) }
        let broken = RecentDocument(
            filePath: "/tmp/chim-router/Gone.chm",
            fileName: "Gone.chm",
            bookmark: Data([0x01, 0x02, 0x03]),
            usesSecurityScope: false,
            lastOpened: Date())

        router.openRecent(broken)

        XCTAssertEqual(recorder.launches.count, 1)
        XCTAssertEqual(recorder.launches.first?.kind, .unavailableRecent)
        XCTAssertEqual(recorder.launches.first?.fileName, "Gone.chm")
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
