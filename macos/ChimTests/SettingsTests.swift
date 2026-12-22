import XCTest
@testable import Chim

@MainActor
final class SettingsTests: XCTestCase {
    // MARK: - AppSettings defaults and persistence

    func testFreshInstallUsesDocumentedDefaultsEvenWhenMacOSPrefersRussian() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["ru"], forKey: "AppleLanguages")
        defaults.set("ru_RU", forKey: "AppleLocale")

        var applied: [AppLanguage] = []
        let settings = AppSettings(defaults: defaults, languageSync: { applied.append($0) })

        XCTAssertEqual(settings.interfaceLanguage, .english)
        XCTAssertTrue(settings.restoreLastTopicAndScroll)
        XCTAssertTrue(settings.rememberEncodingOverrides)
        XCTAssertEqual(settings.defaultZoom, 1.0, accuracy: 1e-9)
        XCTAssertTrue(settings.revealCurrentTopic)
        XCTAssertTrue(settings.showSidebarInNewWindows)
        XCTAssertFalse(settings.isConfirmingClearSavedDocumentState)
        XCTAssertFalse(settings.documentState.hasSavedState)
        XCTAssertEqual(applied, [.english])
    }

    func testSettingsPersistAndStoredLanguageIsAppliedOnRelaunch() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        var applied: [AppLanguage] = []
        do {
            let settings = AppSettings(defaults: defaults, languageSync: { applied.append($0) })
            XCTAssertEqual(applied, [.english])
            settings.interfaceLanguage = .russian
            settings.restoreLastTopicAndScroll = false
            settings.rememberEncodingOverrides = false
            settings.defaultZoom = 1.7
            settings.revealCurrentTopic = false
            settings.showSidebarInNewWindows = false
            XCTAssertEqual(applied, [.english, .russian])
        }

        XCTAssertEqual(defaults.string(forKey: AppSettings.DefaultsKey.interfaceLanguage), "ru")
        XCTAssertFalse(defaults.bool(forKey: AppSettings.DefaultsKey.restoreLastTopicAndScroll))
        XCTAssertFalse(defaults.bool(forKey: AppSettings.DefaultsKey.rememberEncodingOverrides))
        XCTAssertEqual(defaults.double(forKey: AppSettings.DefaultsKey.defaultZoom), 1.7, accuracy: 1e-9)
        XCTAssertFalse(defaults.bool(forKey: AppSettings.DefaultsKey.revealCurrentTopic))
        XCTAssertFalse(defaults.bool(forKey: AppSettings.DefaultsKey.showSidebarInNewWindows))

        applied.removeAll()
        let relaunched = AppSettings(defaults: defaults, languageSync: { applied.append($0) })
        // The persisted selection is applied while the store initialises,
        // before any window or menu is created.
        XCTAssertEqual(applied, [.russian])
        XCTAssertEqual(relaunched.interfaceLanguage, .russian)
        XCTAssertFalse(relaunched.restoreLastTopicAndScroll)
        XCTAssertFalse(relaunched.rememberEncodingOverrides)
        XCTAssertEqual(relaunched.defaultZoom, 1.7, accuracy: 1e-9)
        XCTAssertFalse(relaunched.revealCurrentTopic)
        XCTAssertFalse(relaunched.showSidebarInNewWindows)

        relaunched.interfaceLanguage = .english
        XCTAssertEqual(applied, [.russian, .english])
        XCTAssertEqual(defaults.string(forKey: AppSettings.DefaultsKey.interfaceLanguage), "en")
    }

    func testSeparatePreferenceDomainsDoNotLeakIntoEachOther() {
        let (defaultsA, suiteA) = makeDefaults()
        let (defaultsB, suiteB) = makeDefaults()
        defer {
            defaultsA.removePersistentDomain(forName: suiteA)
            defaultsB.removePersistentDomain(forName: suiteB)
        }

        let first = AppSettings(defaults: defaultsA, languageSync: { _ in })
        let second = AppSettings(defaults: defaultsB, languageSync: { _ in })
        first.interfaceLanguage = .russian
        first.defaultZoom = 2.0
        first.revealCurrentTopic = false

        XCTAssertEqual(second.interfaceLanguage, .english)
        XCTAssertEqual(second.defaultZoom, 1.0, accuracy: 1e-9)
        XCTAssertTrue(second.revealCurrentTopic)
        XCTAssertNil(defaultsB.string(forKey: AppSettings.DefaultsKey.interfaceLanguage))
    }

    func testDefaultZoomIsClampedTo50Through300PercentAndSteppedBy10() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults, languageSync: { _ in })

        settings.defaultZoom = 0.1
        XCTAssertEqual(settings.defaultZoom, 0.5, accuracy: 1e-9)
        XCTAssertEqual(defaults.double(forKey: AppSettings.DefaultsKey.defaultZoom), 0.5, accuracy: 1e-9)

        settings.defaultZoom = 9.0
        XCTAssertEqual(settings.defaultZoom, 3.0, accuracy: 1e-9)
        XCTAssertEqual(defaults.double(forKey: AppSettings.DefaultsKey.defaultZoom), 3.0, accuracy: 1e-9)

        settings.defaultZoom = 1.24
        XCTAssertEqual(settings.defaultZoom, 1.2, accuracy: 1e-9)
        settings.defaultZoom = 1.25
        XCTAssertEqual(settings.defaultZoom, 1.3, accuracy: 1e-9)
        settings.defaultZoom = 2.36
        XCTAssertEqual(settings.defaultZoom, 2.4, accuracy: 1e-9)

        settings.defaultZoom = .nan
        XCTAssertEqual(settings.defaultZoom, 1.0, accuracy: 1e-9)
        XCTAssertEqual(defaults.double(forKey: AppSettings.DefaultsKey.defaultZoom), 1.0, accuracy: 1e-9)

        XCTAssertEqual(AppSettings.normalizedZoom(0.49), 0.5, accuracy: 1e-9)
        XCTAssertEqual(AppSettings.normalizedZoom(0.94), 0.9, accuracy: 1e-9)
        XCTAssertEqual(AppSettings.normalizedZoom(1.04), 1.0, accuracy: 1e-9)
        XCTAssertEqual(AppSettings.normalizedZoom(1.06), 1.1, accuracy: 1e-9)
        XCTAssertEqual(AppSettings.normalizedZoom(2.96), 3.0, accuracy: 1e-9)
        XCTAssertEqual(AppSettings.normalizedZoom(5.0), 3.0, accuracy: 1e-9)
        XCTAssertEqual(AppSettings.normalizedZoom(-1.0), 0.5, accuracy: 1e-9)
        XCTAssertEqual(AppSettings.normalizedZoom(.infinity), 3.0, accuracy: 1e-9)
        XCTAssertEqual(AppSettings.normalizedZoom(-.infinity), 0.5, accuracy: 1e-9)
        XCTAssertEqual(AppSettings.normalizedZoom(.nan), 1.0, accuracy: 1e-9)
    }

    func testOutOfRangePersistedZoomIsNormalisedWhenLoaded() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(12.5, forKey: AppSettings.DefaultsKey.defaultZoom)

        let settings = AppSettings(defaults: defaults, languageSync: { _ in })
        XCTAssertEqual(settings.defaultZoom, 3.0, accuracy: 1e-9)
        settings.defaultZoom = 1.0
        XCTAssertEqual(settings.defaultZoom, 1.0, accuracy: 1e-9)
        XCTAssertEqual(defaults.double(forKey: AppSettings.DefaultsKey.defaultZoom), 1.0, accuracy: 1e-9)
    }

    // MARK: - Saved document state

    func testSavedDocumentStateRoundTripsAndIsolatesSameNamedFilesInDifferentFolders() throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SavedDocumentStateStore(defaults: defaults)

        let urlA = URL(fileURLWithPath: "/Users/example/Books/One/Guide.chm")
        let urlB = URL(fileURLWithPath: "/Users/example/Books/Two/Guide.chm")
        XCTAssertEqual(urlA.lastPathComponent, urlB.lastPathComponent, "the test needs identical file names")

        let identityA = DocumentIdentity(fileURL: urlA, revision: "rev-1")
        let identityB = DocumentIdentity(fileURL: urlB, revision: "rev-1")
        XCTAssertNotEqual(identityA, identityB)
        XCTAssertEqual(
            identityA,
            DocumentIdentity(fileURL: URL(fileURLWithPath: "/Users/example/Books/One/./Sub/../Guide.chm"), revision: "rev-1")
        )
        XCTAssertNotEqual(identityA, DocumentIdentity(fileURL: urlA, revision: "rev-2"))

        let stateA = SavedDocumentState(
            documentEncodingID: "windows-1251",
            navigationEncodingID: "koi8-r",
            lastTopicTarget: "/Introduction.html",
            lastFragment: "start",
            lastScrollOffset: 240.5,
            expandedNodeIDs: ["node-1", "node-3"]
        )
        let stateB = SavedDocumentState(
            lastTopicTarget: "/Other.html",
            lastScrollOffset: 12,
            expandedNodeIDs: ["node-9"]
        )

        store.save(stateA, for: identityA)
        store.save(stateB, for: identityB)
        XCTAssertEqual(store.state(for: identityA), stateA)
        XCTAssertEqual(store.state(for: identityB), stateB)
        XCTAssertEqual(store.storedDocumentCount, 2)

        // A fresh store in the same domain (relaunch) restores both records.
        let reloaded = SavedDocumentStateStore(defaults: defaults)
        XCTAssertEqual(reloaded.state(for: identityA), stateA)
        XCTAssertEqual(reloaded.state(for: identityB), stateB)

        // Updating one book leaves the same-named book in the other folder alone.
        reloaded.update(identityB) { state in
            state.lastTopicTarget = "/Changed.html"
            state.lastScrollOffset = 77
        }
        XCTAssertEqual(reloaded.state(for: identityA), stateA)
        XCTAssertEqual(reloaded.state(for: identityB)?.lastTopicTarget, "/Changed.html")
        XCTAssertEqual(reloaded.state(for: identityB)?.lastScrollOffset, 77)
        XCTAssertEqual(SavedDocumentStateStore(defaults: defaults).state(for: identityA), stateA)

        // Encoding overrides are stored per document too.
        reloaded.setEncoding(documentID: "utf-8", navigationID: nil, for: identityA)
        XCTAssertEqual(reloaded.state(for: identityA)?.documentEncodingID, "utf-8")
        XCTAssertNil(reloaded.state(for: identityA)?.navigationEncodingID)
        XCTAssertEqual(reloaded.state(for: identityA)?.lastTopicTarget, "/Introduction.html")
        XCTAssertEqual(reloaded.state(for: identityB)?.lastTopicTarget, "/Changed.html")
    }

    func testInfiniteValuesAndEmptyStatesAreHandledSafely() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SavedDocumentStateStore(defaults: defaults)
        let identity = DocumentIdentity(stableID: "/books/Guide.chm", revision: "rev-1")

        store.save(SavedDocumentState(), for: identity)
        XCTAssertNil(store.state(for: identity))
        XCTAssertFalse(store.hasSavedState)
        XCTAssertNil(defaults.data(forKey: SavedDocumentStateStore.storageKey))

        store.save(SavedDocumentState(lastTopicTarget: "/Intro.html"), for: identity)
        XCTAssertTrue(store.hasSavedState(for: identity))
        store.update(identity) { $0.lastTopicTarget = nil }
        XCTAssertNil(store.state(for: identity), "a state with nothing left is removed")
        XCTAssertFalse(store.hasSavedState)
    }

    func testRevisionChangeInvalidatesOldStateAndSavePrunesStaleRevisions() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SavedDocumentStateStore(defaults: defaults)

        let identityA1 = DocumentIdentity(stableID: "/books/One/Guide.chm", revision: "rev-1")
        let identityB1 = DocumentIdentity(stableID: "/books/Two/Guide.chm", revision: "rev-1")
        let identityA2 = DocumentIdentity(stableID: "/books/One/Guide.chm", revision: "rev-2")

        store.save(
            SavedDocumentState(documentEncodingID: "windows-1251", lastTopicTarget: "/Old.html", expandedNodeIDs: ["n1"]),
            for: identityA1
        )
        let stateB = SavedDocumentState(lastTopicTarget: "/B.html", expandedNodeIDs: ["b1"])
        store.save(stateB, for: identityB1)

        // The file changed: decisions saved for the old revision must not apply.
        XCTAssertNil(store.state(for: identityA2))
        XCTAssertTrue(store.hasSavedState(for: identityA1))

        // Saving under the new revision drops the stale revision of that file only.
        store.save(SavedDocumentState(lastTopicTarget: "/New.html"), for: identityA2)
        XCTAssertNil(store.state(for: identityA1))
        XCTAssertEqual(store.state(for: identityA2)?.lastTopicTarget, "/New.html")
        XCTAssertEqual(store.state(for: identityB1), stateB)

        // Explicit invalidation removes one exact identity.
        store.invalidate(identityA2)
        XCTAssertNil(store.state(for: identityA2))
        XCTAssertEqual(store.state(for: identityB1), stateB)
        store.invalidate(DocumentIdentity(stableID: "/books/One/Guide.chm", revision: "missing"))
        XCTAssertEqual(store.state(for: identityB1), stateB)

        // Reloading reflects the invalidation.
        XCTAssertEqual(SavedDocumentStateStore(defaults: defaults).storedDocumentCount, 1)
    }

    func testInvalidateStaleRevisionsDropsOldRevisionsOfOneFileOnly() throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        // Seed two revisions for one file and an unrelated same-named file to
        // simulate a domain written before the revision changed.
        let seeded: [[String: Any]] = [
            [
                "stableID": "/books/Guide.chm", "revision": "old",
                "state": ["lastTopicTarget": "/Old.html", "expandedNodeIDs": ["n1"]]
            ],
            [
                "stableID": "/books/Guide.chm", "revision": "new",
                "state": ["lastTopicTarget": "/New.html", "expandedNodeIDs": [] as [String]]
            ],
            [
                "stableID": "/other/Guide.chm", "revision": "old",
                "state": ["lastTopicTarget": "/Other.html", "expandedNodeIDs": ["n9"]]
            ]
        ]
        defaults.set(
            try JSONSerialization.data(withJSONObject: seeded),
            forKey: SavedDocumentStateStore.storageKey
        )

        let store = SavedDocumentStateStore(defaults: defaults)
        XCTAssertEqual(store.storedDocumentCount, 3)
        let current = DocumentIdentity(stableID: "/books/Guide.chm", revision: "new")
        XCTAssertEqual(store.state(for: current)?.lastTopicTarget, "/New.html")

        store.invalidateStaleRevisions(for: current)
        XCTAssertEqual(store.storedDocumentCount, 2)
        XCTAssertNil(store.state(for: DocumentIdentity(stableID: "/books/Guide.chm", revision: "old")))
        XCTAssertEqual(
            store.state(for: DocumentIdentity(stableID: "/other/Guide.chm", revision: "old"))?.lastTopicTarget,
            "/Other.html"
        )
        XCTAssertEqual(SavedDocumentStateStore(defaults: defaults).storedDocumentCount, 2)
    }

    // MARK: - Clear saved document state confirmation flow

    func testClearSavedDocumentStateRequiresConfirmationAndPreservesPreferencesAndFiles() throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let fileURL = directory.appendingPathComponent("Guide.chm")
        let originalBytes = Data([0x49, 0x54, 0x53, 0x46, 0x03, 0x00, 0x7F, 0x10, 0x42])
        try originalBytes.write(to: fileURL)
        let identity = DocumentIdentity(fileURL: fileURL, revision: "rev-1")

        let store = SavedDocumentStateStore(defaults: defaults)
        store.save(
            SavedDocumentState(
                documentEncodingID: "windows-1251",
                navigationEncodingID: "koi8-r",
                lastTopicTarget: "/Introduction.html",
                lastFragment: "details",
                lastScrollOffset: 320,
                expandedNodeIDs: ["node-1", "node-2"]
            ),
            for: identity
        )

        let settings = AppSettings(defaults: defaults, documentState: store, languageSync: { _ in })
        settings.interfaceLanguage = .russian
        settings.restoreLastTopicAndScroll = false
        settings.revealCurrentTopic = false
        settings.showSidebarInNewWindows = false
        settings.defaultZoom = 1.4
        XCTAssertTrue(store.hasSavedState)

        // Requesting only shows the confirmation; nothing is removed yet.
        settings.requestClearSavedDocumentState()
        XCTAssertTrue(settings.isConfirmingClearSavedDocumentState)
        XCTAssertTrue(store.hasSavedState)
        XCTAssertNotNil(store.state(for: identity))

        // Cancel keeps all saved document state.
        settings.cancelClearSavedDocumentState()
        XCTAssertFalse(settings.isConfirmingClearSavedDocumentState)
        XCTAssertNotNil(store.state(for: identity))
        XCTAssertEqual(store.state(for: identity)?.lastTopicTarget, "/Introduction.html")
        XCTAssertEqual(store.state(for: identity)?.documentEncodingID, "windows-1251")

        // Confirm removes positions, expansion state and overrides.
        settings.requestClearSavedDocumentState()
        let cleared = expectation(forNotification: .chimSavedDocumentStateDidClear, object: store)
        settings.confirmClearSavedDocumentState()
        wait(for: [cleared], timeout: 1.0)

        XCTAssertFalse(settings.isConfirmingClearSavedDocumentState)
        XCTAssertFalse(store.hasSavedState)
        XCTAssertNil(store.state(for: identity))
        XCTAssertNil(defaults.data(forKey: SavedDocumentStateStore.storageKey))
        XCTAssertEqual(SavedDocumentStateStore(defaults: defaults).storedDocumentCount, 0)

        // Global preferences are intact, on disk and after relaunch.
        XCTAssertEqual(settings.interfaceLanguage, .russian)
        XCTAssertFalse(settings.restoreLastTopicAndScroll)
        XCTAssertTrue(settings.rememberEncodingOverrides)
        XCTAssertEqual(settings.defaultZoom, 1.4, accuracy: 1e-9)
        XCTAssertFalse(settings.revealCurrentTopic)
        XCTAssertFalse(settings.showSidebarInNewWindows)
        XCTAssertEqual(defaults.string(forKey: AppSettings.DefaultsKey.interfaceLanguage), "ru")
        XCTAssertEqual(defaults.double(forKey: AppSettings.DefaultsKey.defaultZoom), 1.4, accuracy: 1e-9)

        let relaunched = AppSettings(defaults: defaults, languageSync: { _ in })
        XCTAssertEqual(relaunched.interfaceLanguage, .russian)
        XCTAssertFalse(relaunched.restoreLastTopicAndScroll)
        XCTAssertEqual(relaunched.defaultZoom, 1.4, accuracy: 1e-9)
        XCTAssertFalse(relaunched.documentState.hasSavedState)

        // Source files are never touched.
        XCTAssertEqual(try Data(contentsOf: fileURL), originalBytes)
    }

    // MARK: - Encoding override persistence toggle

    func testTurningOffRememberEncodingOverridesClearsOnlySavedOverridesImmediately() throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SavedDocumentStateStore(defaults: defaults)
        let identityA = DocumentIdentity(stableID: "/books/One/Guide.chm", revision: "rev-1")
        let identityB = DocumentIdentity(stableID: "/books/Two/Guide.chm", revision: "rev-1")
        store.save(
            SavedDocumentState(
                documentEncodingID: "windows-1251",
                navigationEncodingID: "koi8-r",
                lastTopicTarget: "/Introduction.html",
                lastFragment: "start",
                lastScrollOffset: 88,
                expandedNodeIDs: ["node-1"]
            ),
            for: identityA
        )
        // This record holds nothing but overrides, so it disappears entirely.
        store.save(SavedDocumentState(documentEncodingID: "utf-8"), for: identityB)

        let settings = AppSettings(defaults: defaults, documentState: store, languageSync: { _ in })
        XCTAssertTrue(settings.rememberEncodingOverrides)

        let cleared = expectation(forNotification: .chimEncodingOverridesDidClear, object: store)
        settings.rememberEncodingOverrides = false
        wait(for: [cleared], timeout: 1.0)

        let stateA = try XCTUnwrap(store.state(for: identityA))
        XCTAssertNil(stateA.documentEncodingID)
        XCTAssertNil(stateA.navigationEncodingID)
        XCTAssertEqual(stateA.lastTopicTarget, "/Introduction.html")
        XCTAssertEqual(stateA.lastFragment, "start")
        XCTAssertEqual(stateA.lastScrollOffset, 88)
        XCTAssertEqual(stateA.expandedNodeIDs, ["node-1"])
        XCTAssertNil(store.state(for: identityB))

        // Persisted toggle and the reduced state survive a relaunch.
        XCTAssertFalse(defaults.bool(forKey: AppSettings.DefaultsKey.rememberEncodingOverrides))
        let reloadedStore = SavedDocumentStateStore(defaults: defaults)
        XCTAssertEqual(reloadedStore.state(for: identityA), stateA)
        XCTAssertNil(reloadedStore.state(for: identityB))

        let relaunched = AppSettings(defaults: defaults, languageSync: { _ in })
        XCTAssertFalse(relaunched.rememberEncodingOverrides)
        XCTAssertTrue(relaunched.restoreLastTopicAndScroll)

        // Turning the setting back on does not resurrect cleared overrides.
        relaunched.rememberEncodingOverrides = true
        XCTAssertNil(reloadedStore.state(for: identityA)?.documentEncodingID)
        XCTAssertNil(reloadedStore.state(for: identityA)?.navigationEncodingID)
    }

    func testClearEncodingOverridesWithNoOverridesDoesNotPostOrDropPositions() throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SavedDocumentStateStore(defaults: defaults)
        let identity = DocumentIdentity(stableID: "/books/Guide.chm", revision: "rev-1")
        let state = SavedDocumentState(lastTopicTarget: "/Intro.html", expandedNodeIDs: ["n1"])
        store.save(state, for: identity)

        let unexpected = expectation(forNotification: .chimEncodingOverridesDidClear, object: store)
        unexpected.isInverted = true
        store.clearEncodingOverrides()
        wait(for: [unexpected], timeout: 0.2)
        XCTAssertEqual(store.state(for: identity), state)
    }

    // MARK: - Settings navigation and About content

    func testSettingsNavigationSelectsTabAndInvokesInstalledWindowOpener() {
        let navigation = SettingsNavigation()
        XCTAssertEqual(navigation.selectedTab, .general)
        XCTAssertEqual(SettingsTab.allCases, [.general, .reading, .about])
        XCTAssertEqual(SettingsTab.allCases.map(\.titleKey), ["General", "Reading", "About"])

        var opens = 0
        navigation.installOpenWindowHandler { opens += 1 }

        navigation.open(.about)
        XCTAssertEqual(navigation.selectedTab, .about)
        XCTAssertEqual(opens, 1)

        navigation.open(.reading)
        XCTAssertEqual(navigation.selectedTab, .reading)
        XCTAssertEqual(opens, 2)
    }

    func testOpenAboutSettingsRoutesSharedNavigationToAboutAndOpensWindow() {
        let navigation = SettingsNavigation.shared
        let originalTab = navigation.selectedTab
        let originalHandler = navigation.openWindowHandler
        defer {
            navigation.selectedTab = originalTab
            navigation.openWindowHandler = originalHandler
        }

        var opens = 0
        navigation.installOpenWindowHandler { opens += 1 }

        openAboutSettings()
        XCTAssertEqual(navigation.selectedTab, .about)
        XCTAssertEqual(opens, 1)

        openSettings(tab: .reading)
        XCTAssertEqual(navigation.selectedTab, .reading)
        XCTAssertEqual(opens, 2)
    }

    func testReadingZoomPercentText() {
        XCTAssertEqual(AppSettings.zoomPercentText(1.0), "100%")
        XCTAssertEqual(AppSettings.zoomPercentText(0.5), "50%")
        XCTAssertEqual(AppSettings.zoomPercentText(3.0), "300%")
        XCTAssertEqual(AppSettings.zoomPercentText(1.2), "120%")
        XCTAssertEqual(AppSettings.zoomPercentText(0.7), "70%")
    }

    func testAboutContentKeepsContactInOneConfigurableConstant() {
        XCTAssertEqual(AboutContent.contactEmail, "bar0metr.crazy@yandex.com")
        XCTAssertEqual(AboutContent.shared.contactEmail, AboutContent.contactEmail)
        XCTAssertEqual(AboutContent.shared.emailURL?.absoluteString, "mailto:bar0metr.crazy@yandex.com")
        XCTAssertEqual(AboutContent.shared.projectURL.absoluteString, "https://github.com/bar0metr/Chim")
        XCTAssertEqual(AboutContent.shared.appName, "Chim")
        XCTAssertEqual(AboutContent.shared.authorName, "Nikita Parfenovich")
        XCTAssertEqual(AboutContent.shared.handle, "bar0metr")
        XCTAssertEqual(AboutContent.shared.copyrightYear, "2026")

        let custom = AboutContent(
            appName: "Chim",
            authorName: "Author",
            handle: "handle",
            copyrightYear: "2026",
            contactEmail: "author@example.com",
            projectURL: AboutContent.projectURL
        )
        XCTAssertEqual(custom.emailURL?.absoluteString, "mailto:author@example.com")
    }

    func testAboutVersionReadsBundleShortVersionAndBuild() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let bundleURL = directory.appendingPathComponent("Versioned.bundle")
        let contents = bundleURL.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info: [String: Any] = [
            "CFBundlePackageType": "BNDL",
            "CFBundleShortVersionString": "2.3.4",
            "CFBundleVersion": "77"
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))

        let bundle = try XCTUnwrap(Bundle(url: bundleURL))
        let version = AboutVersion(bundle: bundle)
        XCTAssertEqual(version.shortVersion, "2.3.4")
        XCTAssertEqual(version.build, "77")

        // The hosted app bundle exposes the Info.plist values without fallback.
        let hosted = AboutVersion(bundle: .main)
        XCTAssertEqual(hosted.shortVersion, Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0")
        XCTAssertEqual(hosted.build, Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1")
        XCTAssertFalse(hosted.shortVersion.isEmpty)
        XCTAssertFalse(hosted.build.isEmpty)

        // Missing keys fall back to the release baseline instead of empty text.
        let emptyURL = directory.appendingPathComponent("Empty.bundle")
        let emptyContents = emptyURL.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: emptyContents, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundlePackageType": "BNDL"], format: .xml, options: 0)
            .write(to: emptyContents.appendingPathComponent("Info.plist"))
        let emptyBundle = try XCTUnwrap(Bundle(url: emptyURL))
        XCTAssertEqual(AboutVersion(bundle: emptyBundle), AboutVersion(shortVersion: "0.1.0", build: "1"))
    }

    func testBundledLicenseAndThirdPartyTextsAreComplete() throws {
        let resources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // ChimTests
            .deletingLastPathComponent() // macos
            .appendingPathComponent("Chim/Resources/Licenses")

        let license = try String(contentsOf: resources.appendingPathComponent("LICENSE.txt"), encoding: .utf8)
        XCTAssertTrue(license.contains("MIT License"))
        XCTAssertTrue(license.contains("Copyright (c) 2026 Nikita Parfenovich"))
        XCTAssertTrue(license.contains("Permission is hereby granted, free of charge"))
        XCTAssertTrue(license.contains("THE SOFTWARE IS PROVIDED \"AS IS\""))

        let notices = try String(contentsOf: resources.appendingPathComponent("THIRD_PARTY_NOTICES.txt"), encoding: .utf8)
        XCTAssertTrue(notices.contains("CHMLib 0.40a"))
        XCTAssertTrue(notices.contains("https://github.com/jedwing/CHMLib"))
        XCTAssertTrue(notices.contains("2bef8d063ec7d88a8de6fd9f0513ea42ac0fa21f"))
        XCTAssertTrue(notices.contains("GNU LESSER GENERAL PUBLIC LICENSE"))
        XCTAssertTrue(notices.contains("Version 2.1, February 1999"))
        XCTAssertTrue(notices.contains("free software"))

        XCTAssertEqual(LicenseInfo.chim.name, "MIT License")
        XCTAssertEqual(LicenseInfo.chim.documents.map(\.id), ["license", "notices"])
        XCTAssertEqual(LicenseInfo.chim.documents.map(\.resourceName), ["LICENSE", "THIRD_PARTY_NOTICES"])
    }

    func testLicenseDocumentLoaderFindsSubdirectoryAndFlatResourcesAndAppBundleShipsThem() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let bundleURL = directory.appendingPathComponent("Licensed.bundle")
        let contents = bundleURL.appendingPathComponent("Contents")
        let resources = contents.appendingPathComponent("Resources")
        try FileManager.default.createDirectory(
            at: resources.appendingPathComponent("Licenses"), withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundlePackageType": "BNDL", "CFBundleIdentifier": "test.licensed"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        try "MIT License text".write(
            to: resources.appendingPathComponent("Licenses/LICENSE.txt"), atomically: true, encoding: .utf8)
        try "Notices text".write(
            to: resources.appendingPathComponent("THIRD_PARTY_NOTICES.txt"), atomically: true, encoding: .utf8)

        let bundle = try XCTUnwrap(Bundle(url: bundleURL))
        let documents = LicenseInfo.chim.documents
        XCTAssertEqual(LicenseDocumentLoader.text(for: documents[0], in: bundle), "MIT License text")
        XCTAssertEqual(LicenseDocumentLoader.text(for: documents[1], in: bundle), "Notices text")

        let missing = LicenseInfo.Document(id: "missing", titleKey: "Chim license", resourceName: "MISSING")
        XCTAssertNil(LicenseDocumentLoader.url(for: missing, in: bundle))
        XCTAssertNil(LicenseDocumentLoader.text(for: missing, in: bundle))

        // When hosted by Chim.app, the app bundle must ship both offline texts.
        if Bundle.main.bundleURL.pathExtension == "app" {
            for document in documents {
                let text = try XCTUnwrap(
                    LicenseDocumentLoader.text(for: document, in: .main),
                    "\(document.resourceName).txt is missing from the app bundle"
                )
                XCTAssertFalse(text.isEmpty)
            }
        }
    }

    // MARK: - Helpers

    private func makeDefaults() -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "ChimTests.Settings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChimSettingsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
