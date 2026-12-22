import CryptoKit
import XCTest
@testable import Chim

// MARK: - Shared fixture support

enum EngineTestSupport {
    static let referenceSize = 44_870
    static let referenceDigest = "f084418262a7048812c442fd2773c760c90e5473334cb3d7973664a728f5d5a3"

    static var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static var syntheticDirectory: URL {
        repositoryRoot.appendingPathComponent("Tests/Fixtures/Synthetic", isDirectory: true)
    }

    static func fixtureURL(_ file: String) throws -> URL {
        let url = syntheticDirectory.appendingPathComponent(file)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("Synthetic fixture \(file) is not available under Tests/Fixtures/Synthetic")
        }
        return url
    }

    static func loadManifest() throws -> FixtureManifest {
        let url = syntheticDirectory.appendingPathComponent("manifest.json")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("Synthetic fixture manifest is not available under Tests/Fixtures/Synthetic")
        }
        return try JSONDecoder().decode(FixtureManifest.self, from: Data(contentsOf: url))
    }

    static func fixture(id: String) throws -> FixtureDescription {
        let manifest = try loadManifest()
        guard let fixture = manifest.fixtures.first(where: { $0.id == id }) else {
            throw XCTSkip("Fixture \(id) is not listed in manifest.json")
        }
        _ = try fixtureURL(fixture.file)
        return fixture
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func useEnglish() {
        if LanguageStore.shared.language != .english {
            LanguageStore.shared.setLanguage(.english)
        }
    }

    static func makeTempDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chim-engine-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    static func flattened(_ nodes: [ReaderNode]) -> [ReaderNode] {
        nodes.flatMap(\.flattened)
    }

    static func flattened(_ nodes: [ManifestNode]) -> [ManifestNode] {
        var result: [ManifestNode] = []
        func visit(_ list: [ManifestNode]) {
            for node in list {
                result.append(node)
                visit(node.children ?? [])
            }
        }
        visit(nodes)
        return result
    }

    /// Manifest keyword targets in source order, flattening one entry per target.
    static func expectedIndexPairs(_ keywords: [FixtureKeyword]?) -> [(String, String)] {
        var result: [(String, String)] = []
        for keyword in keywords ?? [] {
            for target in keyword.targets ?? [] {
                result.append((keyword.label, expectedTarget(target)))
            }
        }
        return result
    }

    /// broken-links keeps authored Locals in the manifest; missing targets gain a leading slash.
    static func expectedTarget(_ raw: String) -> String {
        if raw.hasPrefix("/") || raw.contains(":") { return raw }
        return "/" + raw
    }

    static func resourceText(_ resource: SchemeResource) -> String {
        String(decoding: resource.data, as: UTF8.self)
    }

    static func containsMojibake(_ text: String) -> Bool {
        text.contains("\u{FFFD}") || text.contains("Ð") || text.contains("Ââ") || text.contains("Îáç")
    }
}

struct FixtureManifest: Decodable {
    let fixtures: [FixtureDescription]
}

struct FixtureDescription: Decodable {
    let id: String
    let file: String
    let title: String?
    let default_topic: String?
    let page_encoding: String?
    let tree: [ManifestNode]?
    let keywords: [FixtureKeyword]?
    let articles: [FixtureArticle]?
    let expected_fallback_articles: [FixtureFallbackArticle]?
    let expected_missing: [String]?
    let expected_blocked_cross_book: [String]?
    let encoding_pages: [FixtureEncodingPage]?
    let attachments: FixtureAttachments?
}

struct ManifestNode: Decodable {
    let label: String
    let target: String?
    let children: [ManifestNode]?
    let raw_local: String?
    let resolved: String?
    let status: String?
    let fragment: String?
}

struct FixtureKeyword: Decodable {
    let label: String
    let targets: [String]?
}

struct FixtureArticle: Decodable {
    let path: String
    let title: String?
    let encoding: String?
}

struct FixtureFallbackArticle: Decodable {
    let path: String
    let title: String
    let title_source: String?
}

struct FixtureEncodingPage: Decodable {
    let path: String
    let encoding: String
    let title: String
    let marker: String
}

struct FixtureAttachments: Decodable {
    let page: String?
    let binary_members: [FixtureBinaryMember]?
}

struct FixtureBinaryMember: Decodable {
    let path: String
    let size: Int
    let sha256: String
    let expected_mime_type: String?
    let magic_hex: String?
    let must_serve_bytes_untouched: Bool?
}

@MainActor
struct EngineTestEnvironment {
    let defaults: UserDefaults
    let suiteName: String
    let settings: AppSettings

    static func make(configure: (AppSettings) -> Void = { _ in }) -> EngineTestEnvironment {
        let suite = "chim.engine.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let settings = AppSettings(defaults: defaults, languageSync: { _ in })
        configure(settings)
        return EngineTestEnvironment(defaults: defaults, suiteName: suite, settings: settings)
    }

    func cleanUp() {
        defaults.removePersistentDomain(forName: suiteName)
    }
}

@MainActor
func openEngineModel(
    _ url: URL,
    settings: AppSettings,
    cacheLimit: Int = 128 * 1024 * 1024
) async -> ReaderDocumentModel {
    EngineTestSupport.useEnglish()
    let model = ReaderDocumentModel(fileURL: url, settings: settings, resourceCacheByteLimit: cacheLimit)
    await model.load()
    return model
}

@MainActor
func waitForMainActorCondition(_ label: String, _ condition: @escaping @MainActor () -> Bool) async {
    for _ in 0..<20_000 {
        if condition() { return }
        await Task.yield()
    }
    XCTFail("Timed out waiting for \(label)")
}

@MainActor
func assertTree(
    _ model: ReaderDocumentModel,
    matches manifestNodes: [ManifestNode],
    file: StaticString = #filePath,
    line: UInt = #line
) {
    let expected = EngineTestSupport.flattened(manifestNodes)
    let actual = EngineTestSupport.flattened(model.contents)
    XCTAssertEqual(actual.map(\.title), expected.map(\.label), "tree labels differ in source order", file: file, line: line)
    XCTAssertEqual(actual.map(\.target), expected.map(\.target), "tree targets differ in source order", file: file, line: line)
}

@MainActor
func assertIndex(
    _ model: ReaderDocumentModel,
    matches keywords: [FixtureKeyword]?,
    file: StaticString = #filePath,
    line: UInt = #line
) {
    let expected = EngineTestSupport.expectedIndexPairs(keywords)
    let actual = model.indexEntries.map { ($0.keyword, $0.target) }
    XCTAssertEqual(actual.map(\.0), expected.map(\.0), "index keywords differ in source order", file: file, line: line)
    XCTAssertEqual(actual.map(\.1), expected.map(\.1), "index targets differ in source order", file: file, line: line)
}

// MARK: - Document engine tests

@MainActor
final class DocumentEngineTests: XCTestCase {
    // MARK: Automatic detection and mixed fixtures

    func testAutomaticDetectionDecodesUTF8PagesAndCP1251Navigation() async throws {
        let manifest = try EngineTestSupport.fixture(id: "mixed-utf8-pages-cp1251-nav")
        let env = EngineTestEnvironment.make()
        defer { env.cleanUp() }
        let model = await openEngineModel(try EngineTestSupport.fixtureURL(manifest.file), settings: env.settings)

        XCTAssertTrue(model.isReady, "load failed: \(String(describing: model.loadError))")
        assertTree(model, matches: manifest.tree ?? [])
        assertIndex(model, matches: manifest.keywords)
        XCTAssertTrue(model.isIndexVisible)

        XCTAssertEqual(model.currentTarget, "/intro.html")
        XCTAssertEqual(model.currentPageTitle, "Введение")
        XCTAssertEqual(model.currentHeading, "Введение")
        XCTAssertEqual(model.currentPageActualEncoding, .utf8)
        XCTAssertEqual(model.documentEncoding, .automatic)
        XCTAssertEqual(model.navigationEncoding, .automatic)
        XCTAssertEqual(model.encodingState.documentResolved, .utf8)
        XCTAssertEqual(model.encodingState.navigationResolved, .windows1251)
        XCTAssertFalse(model.encodingState.isNavigationMixed)
        XCTAssertEqual(model.encodingState.documentEffectiveText, "Automatic (UTF-8)")
        XCTAssertEqual(model.encodingState.navigationEffectiveText, "Automatic (Windows-1251)")
        XCTAssertEqual(model.selectedNodeID, model.nodeID(forTarget: "/intro.html"))
        XCTAssertEqual(model.selectedNodeID, model.contents.first?.children.first?.id)
        XCTAssertFalse(model.isShowingFallbackContents)
        XCTAssertEqual(model.homeTarget, "/intro.html")

        await model.close()
    }

    func testManualOverridesReverseMixedFixtures() async throws {
        let cases: [(fixtureID: String, document: TextEncodingID, navigation: TextEncodingID)] = [
            ("mixed-utf8-pages-cp1251-nav", .utf8, .windows1251),
            ("mixed-cp1251-pages-utf8-nav", .windows1251, .utf8),
        ]
        for entry in cases {
            let manifest = try EngineTestSupport.fixture(id: entry.fixtureID)
            let env = EngineTestEnvironment.make()
            defer { env.cleanUp() }
            let model = await openEngineModel(try EngineTestSupport.fixtureURL(manifest.file), settings: env.settings)
            XCTAssertTrue(model.isReady, "\(entry.fixtureID): load failed: \(String(describing: model.loadError))")

            // The automatic detector already resolves these fixtures; explicit overrides must produce
            // the same exact structure and page.
            XCTAssertEqual(model.encodingState.documentResolved, entry.document, entry.fixtureID)
            XCTAssertEqual(model.encodingState.navigationResolved, entry.navigation, entry.fixtureID)
            assertTree(model, matches: manifest.tree ?? [])

            await model.setDocumentEncoding(entry.document)
            await model.setNavigationEncoding(entry.navigation)
            XCTAssertEqual(model.documentEncoding, entry.document)
            XCTAssertEqual(model.navigationEncoding, entry.navigation)
            XCTAssertEqual(model.currentPageActualEncoding, entry.document)
            assertTree(model, matches: manifest.tree ?? [])
            assertIndex(model, matches: manifest.keywords)
            XCTAssertEqual(model.currentPageTitle, "Введение")
            XCTAssertEqual(model.currentHeading, "Введение")
            XCTAssertEqual(model.currentTarget, "/intro.html")
            XCTAssertEqual(model.selectedNodeID, model.nodeID(forTarget: "/intro.html"))
            XCTAssertEqual(model.encodingState.documentEffectiveText, entry.document.englishDisplayName)
            XCTAssertEqual(model.encodingState.navigationEffectiveText, entry.navigation.englishDisplayName)

            let request = try XCTUnwrap(model.renderRequest)
            let resource = try await model.schemeResource(for: request.url)
            XCTAssertEqual(resource.statusCode, 200)
            XCTAssertEqual(resource.mimeType, "text/html; charset=utf-8")
            let text = EngineTestSupport.resourceText(resource)
            XCTAssertTrue(text.contains("просмотрщик"), "\(entry.fixtureID): decoded intro is missing its text")
            XCTAssertTrue(text.contains("Введение"))
            XCTAssertFalse(EngineTestSupport.containsMojibake(text), "\(entry.fixtureID): mojibake in rendered intro")
            await model.close()
        }
    }

    // MARK: Persistence and identity

    func testEncodingOverridesPersistPerFileAndIsolateSameNamedBooks() async throws {
        let first = try EngineTestSupport.fixture(id: "mixed-utf8-pages-cp1251-nav")
        let second = try EngineTestSupport.fixture(id: "mixed-cp1251-pages-utf8-nav")
        let directory = try EngineTestSupport.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let folderA = directory.appendingPathComponent("a", isDirectory: true)
        let folderB = directory.appendingPathComponent("b", isDirectory: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)
        let bookA = folderA.appendingPathComponent("Book.chm")
        let bookB = folderB.appendingPathComponent("Book.chm")
        try FileManager.default.copyItem(at: try EngineTestSupport.fixtureURL(first.file), to: bookA)
        try FileManager.default.copyItem(at: try EngineTestSupport.fixtureURL(second.file), to: bookB)

        let env = EngineTestEnvironment.make()
        defer { env.cleanUp() }

        let modelA = await openEngineModel(bookA, settings: env.settings)
        XCTAssertTrue(modelA.isReady)
        let identityA = try XCTUnwrap(modelA.identity)
        await modelA.setDocumentEncoding(.utf8)
        await modelA.setNavigationEncoding(.windows1251)
        XCTAssertEqual(modelA.documentEncoding, .utf8)
        XCTAssertEqual(modelA.navigationEncoding, .windows1251)

        // A different file with the same file name keeps its own automatic selections.
        let modelB = await openEngineModel(bookB, settings: env.settings)
        XCTAssertTrue(modelB.isReady)
        let identityB = try XCTUnwrap(modelB.identity)
        XCTAssertNotEqual(identityA, identityB)
        XCTAssertEqual(modelB.documentEncoding, .automatic, "book A's override leaked into book B")
        XCTAssertEqual(modelB.navigationEncoding, .automatic)
        XCTAssertEqual(modelB.currentPageActualEncoding, .windows1251)
        assertTree(modelB, matches: second.tree ?? [])
        XCTAssertEqual(modelB.currentPageTitle, "Введение")

        await modelB.setDocumentEncoding(.windows1251)
        await modelB.setNavigationEncoding(.utf8)
        await modelA.close()
        await modelB.close()

        let reopenedAOrNil = await openEngineModel(bookA, settings: env.settings)
        let reopenedA = try XCTUnwrap(reopenedAOrNil)
        XCTAssertEqual(reopenedA.documentEncoding, .utf8)
        XCTAssertEqual(reopenedA.navigationEncoding, .windows1251)
        XCTAssertEqual(reopenedA.currentPageActualEncoding, .utf8)
        assertTree(reopenedA, matches: first.tree ?? [])
        XCTAssertEqual(reopenedA.currentPageTitle, "Введение")
        await reopenedA.close()

        let reopenedBOrNil = await openEngineModel(bookB, settings: env.settings)
        let reopenedB = try XCTUnwrap(reopenedBOrNil)
        XCTAssertEqual(reopenedB.documentEncoding, .windows1251)
        XCTAssertEqual(reopenedB.navigationEncoding, .utf8)
        XCTAssertEqual(reopenedB.currentPageActualEncoding, .windows1251)
        assertTree(reopenedB, matches: second.tree ?? [])
        XCTAssertEqual(reopenedB.currentPageTitle, "Введение")
        await reopenedB.close()

        XCTAssertEqual(env.settings.documentState.storedDocumentCount, 2)
        XCTAssertEqual(env.settings.documentState.state(for: identityA)?.documentEncodingID, "utf-8")
        XCTAssertEqual(env.settings.documentState.state(for: identityB)?.documentEncodingID, "windows-1251")
    }

    func testChangedRevisionInvalidatesStaleOverridesAndPosition() async throws {
        let first = try EngineTestSupport.fixture(id: "mixed-utf8-pages-cp1251-nav")
        let second = try EngineTestSupport.fixture(id: "mixed-cp1251-pages-utf8-nav")
        let directory = try EngineTestSupport.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = directory.appendingPathComponent("Book.chm")
        try FileManager.default.copyItem(at: try EngineTestSupport.fixtureURL(first.file), to: book)

        let env = EngineTestEnvironment.make()
        defer { env.cleanUp() }

        let model = await openEngineModel(book, settings: env.settings)
        XCTAssertTrue(model.isReady)
        let identityA = try XCTUnwrap(model.identity)
        await model.setDocumentEncoding(.windows1251) // deliberately wrong for the UTF-8 pages
        await model.setNavigationEncoding(.windows1251)
        await model.navigate(to: "/help.html")
        XCTAssertEqual(model.currentTarget, "/help.html")
        model.updateScrollOffset(77)
        if let group = EngineTestSupport.flattened(model.contents).first(where: { $0.title == "Дополнительно" }) {
            model.setExpanded(group.id, true)
            XCTAssertTrue(model.isExpanded(group.id))
        }
        await model.close()

        let saved = try XCTUnwrap(env.settings.documentState.state(for: identityA))
        XCTAssertEqual(saved.documentEncodingID, "windows-1251")
        XCTAssertEqual(saved.lastTopicTarget, "/help.html")
        XCTAssertEqual(saved.lastScrollOffset ?? 0, 77, accuracy: 0.01)

        // Same path, same declared size, different bytes: the content revision must change.
        try FileManager.default.removeItem(at: book)
        try FileManager.default.copyItem(at: try EngineTestSupport.fixtureURL(second.file), to: book)
        XCTAssertEqual(try Data(contentsOf: book).count, try Data(contentsOf: try EngineTestSupport.fixtureURL(first.file)).count)

        let reopened = await openEngineModel(book, settings: env.settings)
        XCTAssertTrue(reopened.isReady, "load failed: \(String(describing: reopened.loadError))")
        let identityB = try XCTUnwrap(reopened.identity)
        XCTAssertNotEqual(identityB, identityA)
        XCTAssertEqual(reopened.documentEncoding, .automatic, "stale override survived a content change")
        XCTAssertEqual(reopened.navigationEncoding, .automatic)
        XCTAssertEqual(reopened.currentTarget, "/intro.html", "stale position survived a content change")
        XCTAssertEqual(reopened.currentScrollOffset, 0, accuracy: 0.001)
        XCTAssertTrue(reopened.isShowingFallbackContents == false)
        assertTree(reopened, matches: second.tree ?? [])
        XCTAssertEqual(reopened.currentPageTitle, "Введение")
        XCTAssertEqual(reopened.currentPageActualEncoding, .windows1251)
        XCTAssertNil(env.settings.documentState.state(for: identityA), "old revision record was not invalidated")
        let expandedTitles = EngineTestSupport.flattened(reopened.contents)
            .filter { reopened.expandedNodeIDs.contains($0.id) }
            .map(\.title)
        XCTAssertFalse(expandedTitles.contains("Дополнительно"), "stale expansion state survived a content change")

        await reopened.setNavigationEncoding(.utf8)
        await reopened.close()
        XCTAssertEqual(env.settings.documentState.state(for: identityB)?.navigationEncodingID, "utf-8")
    }

    // MARK: Encoding changes, generations and cancellation

    func testRapidDocumentAndNavigationEncodingChangesDiscardStaleWork() async throws {
        let manifest = try EngineTestSupport.fixture(id: "mixed-utf8-pages-cp1251-nav")
        let env = EngineTestEnvironment.make()
        defer { env.cleanUp() }
        let model = await openEngineModel(try EngineTestSupport.fixtureURL(manifest.file), settings: env.settings)
        XCTAssertTrue(model.isReady)
        // Pin navigation manually so Document overrides cannot disturb the tree through inheritance.
        await model.setNavigationEncoding(.windows1251)
        let initialGeneration = model.pageLoadGeneration

        // Overlap two document-override rebuilds and finish with a third change. The first
        // two complete later and must not publish their stale page/tree results.
        let first = Task { await model.setDocumentEncoding(.windows1251) }
        await waitForMainActorCondition("first document change started") { model.documentEncoding == .windows1251 }
        let second = Task { await model.setDocumentEncoding(.koi8R) }
        await waitForMainActorCondition("second document change started") { model.documentEncoding == .koi8R }
        await model.setDocumentEncoding(.utf8)
        await first.value
        await second.value

        XCTAssertEqual(model.documentEncoding, .utf8)
        XCTAssertEqual(model.currentPageActualEncoding, .utf8)
        XCTAssertEqual(model.currentPageTitle, "Введение", "stale wrong-encoding result won")
        XCTAssertEqual(model.currentHeading, "Введение")
        XCTAssertEqual(model.currentTarget, "/intro.html")
        XCTAssertGreaterThanOrEqual(model.pageLoadGeneration, initialGeneration + 1)
        XCTAssertLessThanOrEqual(model.pageLoadGeneration, initialGeneration + 3,
                                 "stale encoding changes must not each publish a page reload")
        let request = try XCTUnwrap(model.renderRequest)
        XCTAssertEqual(request.generation, model.pageLoadGeneration)
        XCTAssertEqual(model.encodingState.documentResolved, .utf8)
        XCTAssertEqual(model.encodingState.navigationResolved, .windows1251)
        assertTree(model, matches: manifest.tree ?? [])
        let resource = try await model.schemeResource(for: request.url)
        let html = EngineTestSupport.resourceText(resource)
        XCTAssertTrue(html.contains("Введение"))
        XCTAssertTrue(html.contains("просмотрщик"))
        XCTAssertFalse(EngineTestSupport.containsMojibake(html))

        // Rapid navigation-only corrections: pages must not reload and the final labels win.
        let pageGeneration = model.pageLoadGeneration
        let stableRequest = model.renderRequest
        let third = Task { await model.setNavigationEncoding(.utf8) }
        await waitForMainActorCondition("first navigation change started") { model.navigationEncoding == .utf8 }
        let fourth = Task { await model.setNavigationEncoding(.koi8R) }
        await waitForMainActorCondition("second navigation change started") { model.navigationEncoding == .koi8R }
        await model.setNavigationEncoding(.windows1251)
        await third.value
        await fourth.value

        XCTAssertEqual(model.navigationEncoding, .windows1251)
        XCTAssertEqual(model.pageLoadGeneration, pageGeneration, "navigation-only changes reloaded the article")
        XCTAssertEqual(model.renderRequest, stableRequest)
        XCTAssertEqual(model.currentPageActualEncoding, .utf8)
        XCTAssertEqual(model.currentPageTitle, "Введение")
        assertTree(model, matches: manifest.tree ?? [])
        XCTAssertEqual(model.encodingState.navigationResolved, .windows1251)
        await model.close()
    }

    func testOverlappingDocumentAndNavigationChangesReloadPageForAppliedDocumentSelection() async throws {
        let manifest = try EngineTestSupport.fixture(id: "mixed-utf8-pages-cp1251-nav")
        let fixture = try EngineTestSupport.fixtureURL(manifest.file)
        let env = EngineTestEnvironment.make()
        defer { env.cleanUp() }
        let model = await openEngineModel(fixture, settings: env.settings)
        XCTAssertTrue(model.isReady)
        XCTAssertEqual(model.currentPageActualEncoding, .utf8)
        XCTAssertEqual(model.currentPageTitle, "Введение")
        let initialGeneration = model.pageLoadGeneration
        let initialRequest = try XCTUnwrap(model.renderRequest)

        // The Document control changes first and suspends while the snapshot builds.
        let documentTask = Task { await model.setDocumentEncoding(.utf8) }
        await waitForMainActorCondition("document change started") { model.documentEncoding == .utf8 }
        // The Navigation control changes while the document rebuild is still suspended.
        let navigationTask = Task { await model.setNavigationEncoding(.windows1252) }
        await waitForMainActorCondition("navigation change started") { model.navigationEncoding == .windows1252 }
        await documentTask.value
        await navigationTask.value

        XCTAssertEqual(model.documentEncoding, .utf8)
        XCTAssertEqual(model.navigationEncoding, .windows1252)
        // The applied Document selection changed from Automatic to manual UTF-8: the page
        // must reload even though the winning rebuild was triggered by Navigation.
        XCTAssertGreaterThan(model.pageLoadGeneration, initialGeneration,
                             "page was not reloaded for the applied Document selection")
        let request = try XCTUnwrap(model.renderRequest)
        XCTAssertNotEqual(request, initialRequest)
        XCTAssertEqual(request.generation, model.pageLoadGeneration)
        XCTAssertEqual(request.target, "/intro.html")
        XCTAssertTrue(request.url.absoluteString.contains("?g=\(model.pageLoadGeneration)"))
        XCTAssertEqual(model.currentPageActualEncoding, .utf8)
        XCTAssertEqual(model.currentPageTitle, "Введение")
        XCTAssertEqual(model.currentHeading, "Введение")
        XCTAssertEqual(model.selectedNodeID, model.nodeID(forTarget: "/intro.html"))
        let resource = try await model.schemeResource(for: request.url)
        XCTAssertEqual(resource.statusCode, 200)
        XCTAssertTrue(EngineTestSupport.resourceText(resource).contains("Введение"))

        // Second overlap: the applied Document selection changes to a wrong manual encoding;
        // the winning Navigation rebuild must still reload and decode with that selection.
        let generationBeforeSecond = model.pageLoadGeneration
        let secondDocument = Task { await model.setDocumentEncoding(.windows1251) }
        await waitForMainActorCondition("second document change started") { model.documentEncoding == .windows1251 }
        let secondNavigation = Task { await model.setNavigationEncoding(.windows1251) }
        await waitForMainActorCondition("second navigation change started") { model.navigationEncoding == .windows1251 }
        await secondDocument.value
        await secondNavigation.value

        XCTAssertEqual(model.documentEncoding, .windows1251)
        XCTAssertEqual(model.navigationEncoding, .windows1251)
        XCTAssertGreaterThan(model.pageLoadGeneration, generationBeforeSecond,
                             "page was not reloaded for the second applied Document selection")
        XCTAssertEqual(model.renderRequest?.generation, model.pageLoadGeneration)
        XCTAssertEqual(model.currentPageActualEncoding, .windows1251)
        XCTAssertNotEqual(model.currentPageTitle, "Введение",
                          "page must be decoded with the applied manual Document selection")
        let reloaded = try await model.schemeResource(for: try XCTUnwrap(model.renderRequest).url)
        XCTAssertFalse(EngineTestSupport.resourceText(reloaded).contains("просмотрщик"),
                       "stale UTF-8 page bytes were still served")
        await model.close()
    }

    func testSearchEditsAndClearDuringEncodingRebuildAreNotOverwritten() async throws {
        let manifest = try EngineTestSupport.fixture(id: "mixed-utf8-pages-cp1251-nav")
        let fixture = try EngineTestSupport.fixtureURL(manifest.file)

        // Clearing the search while an encoding rebuild is suspended must stick.
        // Each subcase uses fresh defaults so persisted overrides never leak between them.
        do {
            let env = EngineTestEnvironment.make()
            defer { env.cleanUp() }
            let model = await openEngineModel(fixture, settings: env.settings)
            await model.startSearch("просмотрщик")
            guard case .finished(let hits) = model.searchState else {
                XCTFail("initial search should finish, got \(model.searchState)")
                await model.close()
                return
            }
            XCTAssertFalse(hits.isEmpty)
            let change = Task { await model.setDocumentEncoding(.windows1251) }
            await waitForMainActorCondition("encoding rebuild suspended (clear case)") { model.documentEncoding == .windows1251 }
            XCTAssertTrue(model.isSearchIndexing, "rebuild should have paused the active search")
            model.clearSearch()
            XCTAssertEqual(model.searchQuery, "")
            XCTAssertFalse(model.isSearchActive)
            XCTAssertEqual(model.searchState, .idle)
            await change.value
            XCTAssertEqual(model.searchQuery, "", "cleared search was resurrected after the encoding rebuild")
            XCTAssertFalse(model.isSearchActive)
            XCTAssertEqual(model.searchState, .idle)
            XCTAssertTrue(model.searchHits.isEmpty)
            await model.close()
        }

        // A new query started while the rebuild is suspended must win over the old query.
        do {
            let env = EngineTestEnvironment.make()
            defer { env.cleanUp() }
            let model = await openEngineModel(fixture, settings: env.settings)
            await model.startSearch("просмотрщик")
            XCTAssertFalse(model.searchHits.isEmpty)
            let change = Task { await model.setDocumentEncoding(.windows1251) }
            await waitForMainActorCondition("encoding rebuild suspended (edit case)") { model.documentEncoding == .windows1251 }
            await model.startSearch("Справка")
            let stateAfterNewQuery = model.searchState
            XCTAssertEqual(model.searchQuery, "Справка")
            XCTAssertFalse(model.searchHits.contains(where: { $0.matchedText.lowercased() == "просмотрщик" }))
            await change.value
            XCTAssertEqual(model.searchQuery, "Справка", "old search query was resurrected after the encoding rebuild")
            XCTAssertEqual(model.searchState, stateAfterNewQuery, "newer search state was overwritten by the encoding rebuild")
            XCTAssertTrue(model.isSearchActive)
            XCTAssertFalse(model.searchHits.contains(where: { $0.matchedText.lowercased() == "просмотрщик" }))
            await model.close()
        }

        // Cancelling the search while suspended must keep it cancelled.
        do {
            let env = EngineTestEnvironment.make()
            defer { env.cleanUp() }
            let model = await openEngineModel(fixture, settings: env.settings)
            await model.startSearch("просмотрщик")
            let change = Task { await model.setDocumentEncoding(.windows1251) }
            await waitForMainActorCondition("encoding rebuild suspended (cancel case)") { model.documentEncoding == .windows1251 }
            model.cancelSearch()
            await change.value
            XCTAssertFalse(model.isSearchActive, "cancelled search was restarted by the encoding rebuild")
            XCTAssertFalse(model.isSearchIndexing)
            guard case .cancelled = model.searchState else {
                XCTFail("expected cancelled state after rebuild, got \(model.searchState)")
                await model.close()
                return
            }
            XCTAssertEqual(model.searchQuery, "просмотрщик")
            await model.close()
        }
    }

    func testNavigationOnlyCorrectionDoesNotReloadPageButRebuildsLabelsAndHistory() async throws {
        let manifest = try EngineTestSupport.fixture(id: "mixed-cp1251-pages-utf8-nav")
        let env = EngineTestEnvironment.make()
        defer { env.cleanUp() }
        let model = await openEngineModel(try EngineTestSupport.fixtureURL(manifest.file), settings: env.settings)
        XCTAssertTrue(model.isReady, "load failed: \(String(describing: model.loadError))")
        XCTAssertEqual(model.documentEncoding, .automatic)
        XCTAssertEqual(model.navigationEncoding, .automatic)
        XCTAssertEqual(model.currentPageActualEncoding, .windows1251)
        XCTAssertEqual(model.currentPageTitle, "Введение")
        XCTAssertEqual(model.currentHeading, "Введение")

        // Build history with correctly decoded titles first.
        await model.navigate(to: "/features.html")
        XCTAssertEqual(model.currentPageTitle, "Обзор возможностей")
        await model.goBack()
        XCTAssertEqual(model.currentTarget, "/intro.html")
        XCTAssertEqual(model.forwardStack.last?.title, "Обзор возможностей")
        XCTAssertEqual(model.backStack.count, 0)
        // Baseline for the navigation-only correction: captured after history navigation,
        // which legitimately advanced the page generation.
        let pageGeneration = model.pageLoadGeneration
        let stableRequest = try XCTUnwrap(model.renderRequest)
        let stableActual = model.currentPageActualEncoding
        let stableHeading = model.currentHeading
        let navigationGeneration = model.navigationGeneration
        let expandedBefore = model.expandedNodeIDs

        // The sitemap is raw UTF-8; decoding it as Windows-1252 changes only labels/history titles.
        await model.setNavigationEncoding(.windows1252)
        XCTAssertEqual(model.navigationEncoding, .windows1252)
        XCTAssertGreaterThan(model.navigationGeneration, navigationGeneration)
        XCTAssertEqual(model.pageLoadGeneration, pageGeneration, "navigation-only correction reloaded the page")
        XCTAssertEqual(model.renderRequest, stableRequest, "navigation-only correction changed the render request")
        XCTAssertEqual(model.currentPageActualEncoding, stableActual)
        XCTAssertEqual(model.currentPageTitle, "Введение")
        XCTAssertEqual(model.currentHeading, stableHeading)
        XCTAssertEqual(model.currentTarget, "/intro.html")
        XCTAssertEqual(model.selectedNodeID, model.nodeID(forTarget: "/intro.html"))
        XCTAssertEqual(model.expandedNodeIDs, expandedBefore)
        XCTAssertFalse(
            EngineTestSupport.flattened(model.contents).contains(where: { $0.title == "Обзор книги" }),
            "wrong navigation encoding should change decoded labels"
        )
        XCTAssertEqual(model.forwardStack.last?.target, "/features.html")
        XCTAssertNotEqual(model.forwardStack.last?.title, "Обзор возможностей",
                          "history title was not rebuilt with the new navigation labels")

        // Correcting navigation restores labels/history and still never reloads the article.
        await model.setNavigationEncoding(.utf8)
        XCTAssertEqual(model.pageLoadGeneration, pageGeneration)
        XCTAssertEqual(model.renderRequest, stableRequest)
        XCTAssertEqual(model.currentPageActualEncoding, .windows1251)
        XCTAssertEqual(model.currentPageTitle, "Введение")
        XCTAssertEqual(model.forwardStack.last?.title, "Обзор возможностей")
        assertTree(model, matches: manifest.tree ?? [])
        XCTAssertEqual(model.selectedNodeID, model.nodeID(forTarget: "/intro.html"))

        // Same-target fragment links never reload either.
        let stacksBefore = (model.backStack, model.forwardStack)
        await model.navigate(to: "/intro.html", fragment: "section")
        XCTAssertEqual(model.pageLoadGeneration, pageGeneration)
        XCTAssertEqual(model.renderRequest, stableRequest)
        XCTAssertEqual(model.currentFragment, "section")
        XCTAssertEqual(model.scrollRequest?.fragment, "section")
        XCTAssertEqual(model.scrollRequest?.generation, pageGeneration)
        XCTAssertEqual(model.backStack.map(\.id), stacksBefore.0.map(\.id))
        XCTAssertEqual(model.forwardStack.map(\.id), stacksBefore.1.map(\.id))
        await model.close()
    }

    func testResetEncodingsRestoresDetectionAndClearsOverrides() async throws {
        let manifest = try EngineTestSupport.fixture(id: "legacy-entities")
        let env = EngineTestEnvironment.make()
        defer { env.cleanUp() }
        let model = await openEngineModel(try EngineTestSupport.fixtureURL(manifest.file), settings: env.settings)
        XCTAssertTrue(model.isReady, "load failed: \(String(describing: model.loadError))")
        let identity = try XCTUnwrap(model.identity)
        XCTAssertEqual(model.currentPageActualEncoding, .windows1251)
        XCTAssertEqual(model.currentPageTitle, "Введение")

        // A manual Document choice wins even though the pages declare Windows-1251.
        await model.setDocumentEncoding(.windows1252)
        XCTAssertEqual(model.documentEncoding, .windows1252)
        XCTAssertEqual(model.currentPageActualEncoding, .windows1252, "manual selection must win over declarations")
        XCTAssertNotEqual(model.currentPageTitle, "Введение")
        XCTAssertEqual(model.encodingState.documentEffectiveText, "Windows-1252")
        await model.navigate(to: "/pro.html")
        model.updateScrollOffset(25)
        XCTAssertEqual(model.currentPageActualEncoding, .windows1252)
        XCTAssertNotEqual(model.currentPageTitle, "Отличия Pro-версии")
        let generationBeforeReset = model.pageLoadGeneration

        await model.resetEncodings()
        XCTAssertEqual(model.documentEncoding, .automatic)
        XCTAssertEqual(model.navigationEncoding, .automatic)
        XCTAssertEqual(model.pageLoadGeneration, generationBeforeReset + 1, "reset with a Document override must refresh the page")
        XCTAssertEqual(model.currentPageActualEncoding, .windows1251)
        XCTAssertEqual(model.currentPageTitle, "Отличия Pro-версии")
        XCTAssertEqual(model.currentHeading, "Отличия Pro-версии")
        XCTAssertEqual(model.currentTarget, "/pro.html", "target was not preserved across reset")
        XCTAssertEqual(model.currentScrollOffset, 25, accuracy: 0.001, "scroll was not preserved across reset")
        XCTAssertEqual(model.scrollRequest?.offset ?? 0, 25, accuracy: 0.001)
        XCTAssertEqual(model.scrollRequest?.generation, model.pageLoadGeneration)
        XCTAssertEqual(model.selectedNodeID, model.nodeID(forTarget: "/pro.html"))
        assertTree(model, matches: manifest.tree ?? [])

        let recordAfterReset = env.settings.documentState.state(for: identity)
        XCTAssertNil(recordAfterReset?.documentEncodingID)
        XCTAssertNil(recordAfterReset?.navigationEncodingID)

        // Reset when the Document control was already Automatic is navigation-only.
        await model.resetEncodings()
        let generationAfterFirstReset = model.pageLoadGeneration
        let requestAfterFirstReset = model.renderRequest
        await model.setNavigationEncoding(.windows1252)
        let generationBeforeNavReset = model.pageLoadGeneration
        let requestBeforeNavReset = model.renderRequest
        let navGeneration = model.navigationGeneration
        XCTAssertEqual(generationBeforeNavReset, generationAfterFirstReset)
        XCTAssertEqual(requestBeforeNavReset, requestAfterFirstReset)
        XCTAssertFalse(EngineTestSupport.flattened(model.contents).contains(where: { $0.title == "Введение" }))
        await model.resetEncodings()
        XCTAssertEqual(model.navigationEncoding, .automatic)
        XCTAssertEqual(model.documentEncoding, .automatic)
        XCTAssertEqual(model.pageLoadGeneration, generationBeforeNavReset, "navigation-only reset reloaded the page")
        XCTAssertEqual(model.renderRequest, requestBeforeNavReset)
        XCTAssertGreaterThan(model.navigationGeneration, navGeneration)
        assertTree(model, matches: manifest.tree ?? [])
        XCTAssertEqual(model.currentPageTitle, "Отличия Pro-версии")
        XCTAssertEqual(model.currentPageActualEncoding, .windows1251)
        await model.close()
    }

    func testMisdeclaredBookManualOverridePersistsAndResetRestoresAutomaticState() async throws {
        let manifest = try EngineTestSupport.fixture(id: "misdeclared-cp1251")
        let env = EngineTestEnvironment.make()
        defer { env.cleanUp() }
        let model = await openEngineModel(try EngineTestSupport.fixtureURL(manifest.file), settings: env.settings)
        XCTAssertTrue(model.isReady, "load failed: \(String(describing: model.loadError))")
        let identity = try XCTUnwrap(model.identity)
        assertTree(model, matches: manifest.tree ?? [])
        let autoActual = try XCTUnwrap(model.currentPageActualEncoding)
        let autoTitle = model.currentPageTitle
        let autoHeading = model.currentHeading
        XCTAssertTrue(autoActual == .windows1251 || autoActual == .windows1252,
                      "automatic detection must resolve a concrete encoding, got \(autoActual)")
        if autoActual == .windows1252 {
            XCTAssertNotEqual(autoTitle, "Введение", "honoring the wrong declaration should garble the page")
        } else {
            XCTAssertEqual(autoTitle, "Введение", "reconsidering the wrong declaration should decode the page")
        }

        // A manual choice always wins, even when metadata disagrees.
        await model.setDocumentEncoding(.windows1252)
        XCTAssertEqual(model.documentEncoding, .windows1252)
        XCTAssertEqual(model.currentPageActualEncoding, .windows1252, "manual choice must be honored")
        XCTAssertNotEqual(model.currentPageTitle, "Введение", "manual windows-1252 must garble CP1251 bytes")
        XCTAssertEqual(model.encodingState.documentEffectiveText, "Windows-1252")
        await model.navigate(to: "/details.html")
        XCTAssertNotEqual(model.currentPageTitle, "Подробности")
        await model.close()

        let reopened = await openEngineModel(try EngineTestSupport.fixtureURL(manifest.file), settings: env.settings)
        XCTAssertTrue(reopened.isReady)
        XCTAssertEqual(reopened.documentEncoding, .windows1252, "override was not retained across reopen")
        XCTAssertEqual(reopened.currentPageActualEncoding, .windows1252)
        XCTAssertEqual(reopened.currentTarget, "/details.html")
        XCTAssertNotEqual(reopened.currentPageTitle, "Подробности")

        await reopened.resetEncodings()
        XCTAssertEqual(reopened.documentEncoding, .automatic)
        XCTAssertEqual(reopened.navigationEncoding, .automatic)
        XCTAssertEqual(reopened.currentPageActualEncoding, autoActual, "reset must rerun detection from the original bytes")
        await reopened.navigate(to: "/intro.html")
        XCTAssertEqual(reopened.currentPageActualEncoding, autoActual)
        XCTAssertEqual(reopened.currentPageTitle, autoTitle)
        XCTAssertEqual(reopened.currentHeading, autoHeading)
        assertTree(reopened, matches: manifest.tree ?? [])
        let record = env.settings.documentState.state(for: identity)
        XCTAssertNil(record?.documentEncodingID)
        XCTAssertNil(record?.navigationEncodingID)
        await reopened.close()
    }

    func testRememberEncodingOverridesOffKeepsActiveChoicesButStopsPersisting() async throws {
        let manifest = try EngineTestSupport.fixture(id: "mixed-utf8-pages-cp1251-nav")
        let env = EngineTestEnvironment.make()
        defer { env.cleanUp() }
        let model = await openEngineModel(try EngineTestSupport.fixtureURL(manifest.file), settings: env.settings)
        XCTAssertTrue(model.isReady)
        let identity = try XCTUnwrap(model.identity)
        await model.setDocumentEncoding(.utf8)
        await model.setNavigationEncoding(.windows1251)
        XCTAssertEqual(env.settings.documentState.state(for: identity)?.documentEncodingID, "utf-8")

        env.settings.rememberEncodingOverrides = false
        // Saved overrides are cleared immediately; the active window keeps its choices.
        XCTAssertEqual(model.documentEncoding, .utf8)
        XCTAssertEqual(model.navigationEncoding, .windows1251)
        XCTAssertEqual(model.encodingState.documentResolved, .utf8)
        XCTAssertNil(env.settings.documentState.state(for: identity)?.documentEncodingID)

        // Further reading activity stores positions only, never the overrides.
        await model.navigate(to: "/help.html")
        model.updateScrollOffset(12)
        let record = env.settings.documentState.state(for: identity)
        XCTAssertEqual(record?.lastTopicTarget, "/help.html")
        XCTAssertNil(record?.documentEncodingID)
        XCTAssertNil(record?.navigationEncodingID)
        await model.close()

        let reopened = await openEngineModel(try EngineTestSupport.fixtureURL(manifest.file), settings: env.settings)
        XCTAssertTrue(reopened.isReady)
        XCTAssertEqual(reopened.documentEncoding, .automatic)
        XCTAssertEqual(reopened.navigationEncoding, .automatic)
        XCTAssertEqual(reopened.currentTarget, "/help.html", "position should still be restored")
        XCTAssertEqual(reopened.currentPageTitle, "Справка")
        await reopened.close()
    }

    func testClearingSavedDocumentStateStopsOpenWindowFromRePersisting() async throws {
        let manifest = try EngineTestSupport.fixture(id: "mixed-utf8-pages-cp1251-nav")
        let env = EngineTestEnvironment.make()
        defer { env.cleanUp() }
        let model = await openEngineModel(try EngineTestSupport.fixtureURL(manifest.file), settings: env.settings)
        XCTAssertTrue(model.isReady)
        await model.setNavigationEncoding(.windows1251)
        await model.navigate(to: "/help.html")
        XCTAssertTrue(env.settings.documentState.hasSavedState)

        env.settings.clearSavedDocumentState()
        await waitForMainActorCondition("clear-state notification handled") { model.identity == nil }
        XCTAssertFalse(env.settings.documentState.hasSavedState)

        // The open window stays usable and keeps its active choices, but no longer writes
        // records for the cleared document until it is reopened.
        XCTAssertEqual(model.navigationEncoding, .windows1251)
        await model.navigate(to: "/features.html")
        model.updateScrollOffset(15)
        await Task.yield()
        XCTAssertEqual(model.currentTarget, "/features.html")
        XCTAssertFalse(env.settings.documentState.hasSavedState, "open window re-created cleared state")
        await model.close()
        XCTAssertFalse(env.settings.documentState.hasSavedState)
    }

    // MARK: Navigation, history and contents

    func testHistorySidebarSyncExpansionAndHome() async throws {
        let manifest = try EngineTestSupport.fixture(id: "mixed-utf8-pages-cp1251-nav")
        let env = EngineTestEnvironment.make()
        defer { env.cleanUp() }
        let model = await openEngineModel(try EngineTestSupport.fixtureURL(manifest.file), settings: env.settings)
        XCTAssertTrue(model.isReady)
        let flat = EngineTestSupport.flattened(model.contents)
        let introNode = try XCTUnwrap(flat.first(where: { $0.target == "/intro.html" }))
        let helpNode = try XCTUnwrap(flat.first(where: { $0.target == "/help.html" }))
        let featuresNode = try XCTUnwrap(flat.first(where: { $0.target == "/features.html" }))
        let overviewGroup = try XCTUnwrap(model.contents.first(where: { $0.title == "Обзор книги" }))
        let moreGroup = try XCTUnwrap(model.contents.first(where: { $0.title == "Дополнительно" }))

        XCTAssertEqual(model.selectedNodeID, introNode.id)
        XCTAssertTrue(model.isExpanded(overviewGroup.id), "revealCurrentTopic should expand the selected topic's ancestor")
        XCTAssertFalse(model.isExpanded(moreGroup.id))

        model.toggleExpansion(overviewGroup.id)
        XCTAssertFalse(model.isExpanded(overviewGroup.id))
        XCTAssertEqual(model.selectedNodeID, introNode.id, "collapsing a group changed the selection")
        model.toggleExpansion(overviewGroup.id)
        XCTAssertTrue(model.isExpanded(overviewGroup.id))

        // Intro is scrolled to 10; that offset belongs to the intro history entry.
        model.updateScrollOffset(10)
        await model.openNode(helpNode.id)
        XCTAssertEqual(model.currentTarget, "/help.html")
        XCTAssertEqual(model.currentPageTitle, "Справка")
        XCTAssertEqual(model.selectedNodeID, helpNode.id)
        XCTAssertTrue(model.isExpanded(moreGroup.id), "link navigation should reveal its ancestors")
        XCTAssertEqual(model.backStack.map(\.target), ["/intro.html"])
        XCTAssertEqual(model.backStack.last?.title, "Введение")
        XCTAssertEqual(model.backStack.last?.scrollOffset ?? -1, 10, accuracy: 0.001)
        XCTAssertTrue(model.canGoBack)
        XCTAssertFalse(model.canGoForward)

        // Help is scrolled to 50; it stays on the help entry pushed to the forward stack.
        model.updateScrollOffset(50)
        // Collapse the intro's ancestor group so Back must reveal it again.
        model.toggleExpansion(overviewGroup.id)
        XCTAssertFalse(model.isExpanded(overviewGroup.id))
        await model.goBack()
        XCTAssertEqual(model.currentTarget, "/intro.html")
        XCTAssertEqual(model.currentPageTitle, "Введение")
        XCTAssertEqual(model.currentHeading, "Введение")
        XCTAssertEqual(model.selectedNodeID, introNode.id)
        XCTAssertTrue(model.isExpanded(overviewGroup.id), "Back must reveal the restored selection's ancestors")
        XCTAssertFalse(model.canGoBack)
        XCTAssertTrue(model.canGoForward)
        XCTAssertEqual(model.forwardStack.last?.target, "/help.html")
        XCTAssertEqual(model.forwardStack.last?.title, "Справка")
        XCTAssertEqual(model.forwardStack.last?.scrollOffset ?? -1, 50, accuracy: 0.001)
        XCTAssertEqual(model.currentScrollOffset, 10, accuracy: 0.001, "Back must restore the intro entry's own scroll offset")
        XCTAssertEqual(model.scrollRequest?.offset ?? 0, 10, accuracy: 0.001)
        XCTAssertEqual(model.scrollRequest?.generation, model.pageLoadGeneration)

        await model.goForward()
        XCTAssertEqual(model.currentTarget, "/help.html")
        XCTAssertEqual(model.selectedNodeID, helpNode.id)
        XCTAssertEqual(model.backStack.last?.target, "/intro.html")
        XCTAssertEqual(model.backStack.last?.scrollOffset ?? -1, 10, accuracy: 0.001)
        XCTAssertEqual(model.currentScrollOffset, 50, accuracy: 0.001, "Forward must restore the help entry's own scroll offset")
        XCTAssertEqual(model.scrollRequest?.offset ?? 0, 50, accuracy: 0.001)
        XCTAssertFalse(model.canGoForward)

        await model.goHome()
        XCTAssertEqual(model.currentTarget, "/intro.html", "Home must return to the declared default topic")
        XCTAssertEqual(model.selectedNodeID, introNode.id)
        XCTAssertEqual(model.backStack.last?.target, "/help.html")

        await model.openNode(featuresNode.id)
        XCTAssertEqual(model.currentTarget, "/features.html")
        XCTAssertEqual(model.currentPageTitle, "Обзор возможностей")
        XCTAssertEqual(model.selectedNodeID, featuresNode.id)
        await model.close()
    }

    func testExpandedAndScrollStatePersistAndRestoreRespectsSettings() async throws {
        let manifest = try EngineTestSupport.fixture(id: "mixed-utf8-pages-cp1251-nav")
        let fixture = try EngineTestSupport.fixtureURL(manifest.file)
        let env = EngineTestEnvironment.make()
        defer { env.cleanUp() }

        let model = await openEngineModel(fixture, settings: env.settings)
        XCTAssertTrue(model.isReady)
        let overviewGroup = try XCTUnwrap(model.contents.first(where: { $0.title == "Обзор книги" }))
        let moreGroup = try XCTUnwrap(model.contents.first(where: { $0.title == "Дополнительно" }))
        XCTAssertTrue(model.isExpanded(overviewGroup.id))
        XCTAssertFalse(model.isExpanded(moreGroup.id))
        model.setExpanded(moreGroup.id, true)
        XCTAssertTrue(model.isExpanded(moreGroup.id))
        await model.navigate(to: "/help.html", fragment: "bottom")
        model.updateScrollOffset(88)
        await model.close()

        let reopened = await openEngineModel(fixture, settings: env.settings)
        XCTAssertTrue(reopened.isReady)
        XCTAssertEqual(reopened.currentTarget, "/help.html")
        XCTAssertEqual(reopened.currentFragment, "bottom")
        XCTAssertEqual(reopened.currentScrollOffset, 88, accuracy: 0.001)
        XCTAssertEqual(reopened.scrollRequest?.offset ?? 0, 88, accuracy: 0.001)
        XCTAssertEqual(reopened.scrollRequest?.generation, reopened.pageLoadGeneration)
        XCTAssertEqual(reopened.currentPageTitle, "Справка")
        XCTAssertTrue(reopened.isExpanded(moreGroup.id), "expanded group was not restored")
        XCTAssertTrue(reopened.isExpanded(overviewGroup.id))
        XCTAssertEqual(reopened.selectedNodeID, reopened.nodeID(forTarget: "/help.html"))
        XCTAssertTrue(reopened.backStack.isEmpty, "history must not be restored across launches")

        env.settings.restoreLastTopicAndScroll = false
        await reopened.close()
        let fresh = await openEngineModel(fixture, settings: env.settings)
        XCTAssertTrue(fresh.isReady)
        XCTAssertEqual(fresh.currentTarget, "/intro.html", "restore setting off must start at the default topic")
        XCTAssertNil(fresh.currentFragment)
        XCTAssertEqual(fresh.currentScrollOffset, 0, accuracy: 0.001)
        XCTAssertFalse(fresh.isExpanded(moreGroup.id), "expansion was restored while the setting was off")
        XCTAssertEqual(fresh.selectedNodeID, fresh.nodeID(forTarget: "/intro.html"))
        await fresh.close()
    }

    func testRevealCurrentTopicFalseStillSelectsButLeavesExpansionAlone() async throws {
        let manifest = try EngineTestSupport.fixture(id: "mixed-utf8-pages-cp1251-nav")
        let env = EngineTestEnvironment.make { settings in
            settings.revealCurrentTopic = false
            settings.restoreLastTopicAndScroll = false
        }
        defer { env.cleanUp() }
        let model = await openEngineModel(try EngineTestSupport.fixtureURL(manifest.file), settings: env.settings)
        XCTAssertTrue(model.isReady)
        let flat = EngineTestSupport.flattened(model.contents)
        let introNode = try XCTUnwrap(flat.first(where: { $0.target == "/intro.html" }))
        let helpNode = try XCTUnwrap(flat.first(where: { $0.target == "/help.html" }))
        let overviewGroup = try XCTUnwrap(model.contents.first(where: { $0.title == "Обзор книги" }))
        let moreGroup = try XCTUnwrap(model.contents.first(where: { $0.title == "Дополнительно" }))

        XCTAssertEqual(model.selectedNodeID, introNode.id)
        XCTAssertTrue(model.expandedNodeIDs.isEmpty, "reveal off should not auto-expand on open")

        await model.openNode(helpNode.id)
        XCTAssertEqual(model.selectedNodeID, helpNode.id)
        XCTAssertTrue(model.expandedNodeIDs.isEmpty, "reveal off should not expand ancestors on link navigation")

        model.toggleExpansion(overviewGroup.id)
        model.toggleExpansion(moreGroup.id)
        let expanded = model.expandedNodeIDs
        await model.openNode(introNode.id)
        XCTAssertEqual(model.selectedNodeID, introNode.id)
        XCTAssertEqual(model.expandedNodeIDs, expanded, "reveal off must retain user expansion state")
        await model.close()
    }

    func testBrokenLinksResolveSpacesCyrillicSameBookLinksAndRejectTraversal() async throws {
        let manifest = try EngineTestSupport.fixture(id: "broken-links")
        let env = EngineTestEnvironment.make()
        defer { env.cleanUp() }
        let model = await openEngineModel(try EngineTestSupport.fixtureURL(manifest.file), settings: env.settings)
        XCTAssertTrue(model.isReady, "load failed: \(String(describing: model.loadError))")
        let flat = EngineTestSupport.flattened(model.contents)
        XCTAssertEqual(flat.map(\.title), (manifest.tree ?? []).map(\.label))

        func node(_ label: String) throws -> ReaderNode {
            try XCTUnwrap(flat.first(where: { $0.title == label }), "missing node \(label)")
        }

        let spacedPercent = try node("Пробелы в пути (%20)")
        XCTAssertEqual(spacedPercent.target, "/folder with spaces/страница.html")
        await model.openNode(spacedPercent.id)
        XCTAssertEqual(model.currentTarget, "/folder with spaces/страница.html")
        XCTAssertEqual(model.currentPageTitle, "Страница с кириллицей в имени")
        let spacedHTML = EngineTestSupport.resourceText(try await model.schemeResource(for: try XCTUnwrap(model.renderRequest).url))
        XCTAssertTrue(spacedHTML.contains("Страница с кириллицей в имени"))

        let cyrillic = try node("Кириллица в пути (percent)")
        XCTAssertEqual(cyrillic.target, "/статьи/обзор.html")
        await model.openNode(cyrillic.id)
        XCTAssertEqual(model.currentTarget, "/статьи/обзор.html")
        XCTAssertEqual(model.currentPageTitle, "Обзор в кириллической папке")

        let backslash = try node("Обратные слэши")
        XCTAssertEqual(backslash.target, "/folder with spaces/page one.html")
        await model.openNode(backslash.id)
        XCTAssertEqual(model.currentTarget, "/folder with spaces/page one.html")
        XCTAssertEqual(model.currentPageTitle, "Страница в папке с пробелами")

        let archiveLink = try node("ms-its ссылка")
        XCTAssertEqual(archiveLink.target, "/guide.html")
        await model.openNode(archiveLink.id)
        XCTAssertEqual(model.currentTarget, "/guide.html")
        XCTAssertEqual(model.currentPageTitle, "Руководство")

        let caseInsensitive = try node("Регистр букв")
        XCTAssertEqual(caseInsensitive.target, "/guide.html")

        let anchorNode = try node("Якорь на главной")
        XCTAssertEqual(anchorNode.target, "/index.html")
        XCTAssertEqual(anchorNode.fragment, "section-two")
        await model.openNode(anchorNode.id)
        XCTAssertEqual(model.currentTarget, "/index.html")
        XCTAssertEqual(model.currentFragment, "section-two")
        XCTAssertEqual(model.scrollRequest?.fragment, "section-two")
        XCTAssertNil(model.missingTopic)

        let missingAnchor = try node("Отсутствующий якорь")
        XCTAssertEqual(missingAnchor.target, "/guide.html")
        XCTAssertEqual(missingAnchor.fragment, "missing-anchor")
        await model.openNode(missingAnchor.id)
        XCTAssertEqual(model.currentTarget, "/guide.html")
        XCTAssertEqual(model.currentFragment, "missing-anchor")
        XCTAssertNil(model.missingTopic, "a missing anchor must not replace a readable page")

        assertIndex(model, matches: manifest.keywords)

        // Blocked links never navigate away from the current page.
        let currentBefore = model.currentTarget
        let historyCount = model.backStack.count
        let generationBefore = model.pageLoadGeneration
        for label in ["Выход из архива", "Выход из архива (кодированный)", "Другая книга"] {
            let blocked = try node(label)
            model.clearNavigationError()
            await model.openNode(blocked.id)
            XCTAssertNotNil(model.navigationError, "\(label) should be blocked")
            XCTAssertEqual(model.currentTarget, currentBefore, "\(label) navigated to another page")
            XCTAssertEqual(model.backStack.count, historyCount)
            XCTAssertEqual(model.pageLoadGeneration, generationBefore)
        }
        model.clearNavigationError()
        XCTAssertNil(model.navigationError)
        await model.close()
    }

    // MARK: Fallbacks, binary TOC and legacy labels

    func testFallbackContentsWhenNoSitemapExists() async throws {
        let manifest = try EngineTestSupport.fixture(id: "no-sitemap")
        let expected = try XCTUnwrap(manifest.expected_fallback_articles)
        let env = EngineTestEnvironment.make()
        defer { env.cleanUp() }
        let model = await openEngineModel(try EngineTestSupport.fixtureURL(manifest.file), settings: env.settings)
        XCTAssertTrue(model.isReady, "load failed: \(String(describing: model.loadError))")
        XCTAssertTrue(model.isShowingFallbackContents)
        XCTAssertEqual(
            model.fallbackContentsNotice,
            L10n.string("The book's contents could not be read. Showing a list of topics instead."))
        XCTAssertFalse(model.isIndexVisible)
        XCTAssertTrue(model.indexEntries.isEmpty)

        let flat = EngineTestSupport.flattened(model.contents)
        XCTAssertEqual(Set(flat.map(\.target)), Set(expected.map(\.path)), "fallback list must contain the readable articles only")
        XCTAssertEqual(flat.count, expected.count, "assets must not be listed as articles")
        for item in expected {
            let node = try XCTUnwrap(flat.first(where: { $0.target == item.path }), "missing fallback node \(item.path)")
            XCTAssertEqual(node.title, item.title, "fallback label for \(item.path)")
            XCTAssertTrue(node.children.isEmpty)
            XCTAssertFalse(node.isGroup)
        }
        XCTAssertEqual(flat.map(\.title), expected.sorted { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }.map(\.title))

        XCTAssertEqual(model.currentTarget, "/index.html", "Home must use the declared default topic")
        XCTAssertEqual(model.currentPageTitle, "Главная страница")
        XCTAssertEqual(model.currentHeading, "Главная страница")
        XCTAssertEqual(model.currentPageActualEncoding, .utf8)
        XCTAssertEqual(model.selectedNodeID, model.nodeID(forTarget: "/index.html"))

        let noTitleNode = try XCTUnwrap(flat.first(where: { $0.target == "/no-title.html" }))
        await model.openNode(noTitleNode.id)
        XCTAssertEqual(model.currentTarget, "/no-title.html")
        XCTAssertEqual(model.selectedNodeID, noTitleNode.id)
        let html = EngineTestSupport.resourceText(try await model.schemeResource(for: try XCTUnwrap(model.renderRequest).url))
        XCTAssertTrue(html.contains("Без заголовка"))
        await model.close()
    }

    func testBinaryContentsWithNestedTOCDecodesAllLabels() async throws {
        let manifest = try EngineTestSupport.fixture(id: "binary-contents")
        let env = EngineTestEnvironment.make()
        defer { env.cleanUp() }
        let model = await openEngineModel(try EngineTestSupport.fixtureURL(manifest.file), settings: env.settings)
        XCTAssertTrue(model.isReady, "load failed: \(String(describing: model.loadError))")
        XCTAssertFalse(model.isShowingFallbackContents, "binary #TOCIDX should be a usable contents source")
        XCTAssertFalse(model.isIndexVisible, "binary keyword index is not supported; Index must be hidden")
        assertTree(model, matches: manifest.tree ?? [])

        let flat = EngineTestSupport.flattened(model.contents)
        XCTAssertEqual(flat.count, 9)
        XCTAssertEqual(flat.filter(\.isGroup).map(\.title), ["Содержание", "Дополнительно"])
        XCTAssertEqual(flat.filter { !$0.isGroup }.count, 7)
        let proWithChild = try XCTUnwrap(flat.first(where: { $0.title == "Отличия Pro-версии" }))
        XCTAssertEqual(proWithChild.target, "/pro.html")
        XCTAssertEqual(proWithChild.children.map(\.title), ["Основы"])
        XCTAssertEqual(model.currentTarget, "/intro.html")
        XCTAssertEqual(model.currentPageTitle, "Введение")
        XCTAssertEqual(model.currentHeading, "Введение")
        XCTAssertEqual(model.currentPageActualEncoding, .windows1251)
        XCTAssertEqual(model.encodingState.documentResolved, .windows1251)
        XCTAssertEqual(model.encodingState.navigationResolved, .windows1251)
        XCTAssertEqual(model.encodingState.navigationEffectiveText, "Automatic (Windows-1251)")

        // Nested children of the binary TOC must be navigable.
        let basics = try XCTUnwrap(flat.first(where: { $0.title == "Основы" }))
        XCTAssertEqual(basics.target, "/basics.html")
        await model.openNode(basics.id)
        XCTAssertEqual(model.currentTarget, "/basics.html")
        XCTAssertEqual(model.currentPageTitle, "Основы")
        XCTAssertEqual(model.selectedNodeID, basics.id)

        let duplicated = flat.filter { $0.title == "Введение" && $0.target == "/intro.html" }
        XCTAssertEqual(duplicated.count, 2, "duplicate binary TOC labels must be preserved")
        XCTAssertNotEqual(duplicated[0].id, duplicated[1].id, "duplicate entries need distinct stable IDs")
        await model.openNode(duplicated[1].id)
        XCTAssertEqual(model.currentTarget, "/intro.html")
        XCTAssertEqual(model.selectedNodeID, duplicated[1].id)
        await model.close()
    }

    func testLegacyEntityFixtureDecodesEveryLabelAndKeyword() async throws {
        let manifest = try EngineTestSupport.fixture(id: "legacy-entities")
        let env = EngineTestEnvironment.make()
        defer { env.cleanUp() }
        let model = await openEngineModel(try EngineTestSupport.fixtureURL(manifest.file), settings: env.settings)
        XCTAssertTrue(model.isReady, "load failed: \(String(describing: model.loadError))")
        assertTree(model, matches: manifest.tree ?? [])
        assertIndex(model, matches: manifest.keywords)
        let labels = EngineTestSupport.flattened(model.contents).map(\.title)
        for expected in [
            "Обзор", "Введение", "Отличия Pro-версии", "«Testing»", "Обзор — decimal",
            "Обзор – hex", "Обзор Unicode", "Café", "Français", "A & B", "Plain <ASCII>",
        ] {
            XCTAssertTrue(labels.contains(expected), "missing decoded label \(expected)")
        }
        XCTAssertFalse(labels.contains("Îáçîð"))
        XCTAssertEqual(model.currentTarget, "/intro.html")
        XCTAssertEqual(model.currentPageTitle, "Введение")
        XCTAssertEqual(model.currentHeading, "Введение")
        XCTAssertEqual(model.currentPageActualEncoding, .windows1251)
        XCTAssertEqual(model.encodingState.navigationResolved, .windows1251)
        XCTAssertFalse(model.encodingState.isNavigationMixed)
        await model.close()
    }

    func testPerPageAutomaticEncodingDetectionAndDecodedMarkers() async throws {
        let manifest = try EngineTestSupport.fixture(id: "encodings")
        let pages = try XCTUnwrap(manifest.encoding_pages)
        XCTAssertEqual(pages.count, 23)
        let env = EngineTestEnvironment.make()
        defer { env.cleanUp() }
        let model = await openEngineModel(try EngineTestSupport.fixtureURL(manifest.file), settings: env.settings)
        XCTAssertTrue(model.isReady, "load failed: \(String(describing: model.loadError))")
        assertTree(model, matches: manifest.tree ?? [])
        XCTAssertEqual(model.currentTarget, "/index.html")
        XCTAssertEqual(model.currentPageTitle, "Encoding pages")
        XCTAssertEqual(model.currentPageActualEncoding, .utf8)

        for page in pages {
            await model.navigate(to: page.path)
            XCTAssertEqual(model.currentTarget, page.path)
            XCTAssertEqual(model.currentPageActualEncoding?.rawValue, page.encoding, "actual encoding for \(page.path)")
            XCTAssertEqual(model.currentPageTitle, page.title, "title for \(page.path)")
            let request = try XCTUnwrap(model.renderRequest)
            let resource = try await model.schemeResource(for: request.url)
            XCTAssertEqual(resource.statusCode, 200, "status for \(page.path)")
            XCTAssertEqual(resource.mimeType, "text/html; charset=utf-8")
            let decoded = try XCTUnwrap(String(data: resource.data, encoding: .utf8), "response for \(page.path) is not UTF-8")
            XCTAssertTrue(decoded.contains(page.marker), "decoded marker missing for \(page.path) (\(page.encoding))")
            XCTAssertTrue(decoded.contains(page.title))
            XCTAssertFalse(decoded.contains("\u{FFFD}"), "replacement character in \(page.path)")
        }
        await model.close()
    }

    // MARK: Errors and inline missing topics

    func testMissingTopicInlineErrorBackAndBlockedLinks() async throws {
        let manifest = try EngineTestSupport.fixture(id: "broken-links")
        let env = EngineTestEnvironment.make()
        defer { env.cleanUp() }
        let model = await openEngineModel(try EngineTestSupport.fixtureURL(manifest.file), settings: env.settings)
        XCTAssertTrue(model.isReady)
        let flat = EngineTestSupport.flattened(model.contents)
        let homeNode = try XCTUnwrap(flat.first(where: { $0.target == "/index.html" }))
        let missingNode = try XCTUnwrap(flat.first(where: { $0.title == "Отсутствующая страница" }))
        XCTAssertEqual(missingNode.target, "/missing.html")
        XCTAssertEqual(model.selectedNodeID, homeNode.id)
        let initialGeneration = model.pageLoadGeneration

        await model.openNode(missingNode.id)
        XCTAssertEqual(model.currentTarget, "/missing.html")
        XCTAssertEqual(model.selectedNodeID, missingNode.id)
        XCTAssertEqual(model.pageLoadGeneration, initialGeneration + 1)
        let missing = try XCTUnwrap(model.missingTopic)
        XCTAssertEqual(missing.target, "/missing.html")
        XCTAssertEqual(missing.message, L10n.string("This topic could not be found in the book."))
        XCTAssertEqual(model.backStack.last?.target, "/index.html")
        XCTAssertEqual(model.backStack.last?.title, "Главная")
        let errorRequest = try XCTUnwrap(model.renderRequest)
        XCTAssertEqual(errorRequest.generation, model.pageLoadGeneration)
        XCTAssertEqual(model.scrollRequest?.generation, errorRequest.generation)
        let errorResource = try await model.schemeResource(for: errorRequest.url)
        XCTAssertEqual(errorResource.statusCode, 404)
        XCTAssertEqual(errorResource.mimeType, "text/html; charset=utf-8")
        let errorHTML = try XCTUnwrap(String(data: errorResource.data, encoding: .utf8))
        XCTAssertTrue(errorHTML.contains(L10n.string("This topic could not be found in the book.")))
        XCTAssertTrue(errorHTML.contains("/missing.html"))
        XCTAssertFalse(errorHTML.contains("<script"))
        XCTAssertTrue(errorHTML.contains("Content-Security-Policy"), "inline error page should carry the web policy")

        // Back restores the readable introduction and selection.
        await model.goBack()
        XCTAssertEqual(model.currentTarget, "/index.html")
        XCTAssertEqual(model.currentPageTitle, "Главная")
        XCTAssertEqual(model.selectedNodeID, homeNode.id)
        XCTAssertNil(model.missingTopic)
        XCTAssertTrue(model.canGoForward)
        XCTAssertEqual(model.pageLoadGeneration, initialGeneration + 2)
        let restoredResource = try await model.schemeResource(for: try XCTUnwrap(model.renderRequest).url)
        XCTAssertEqual(restoredResource.statusCode, 200)
        XCTAssertTrue(EngineTestSupport.resourceText(restoredResource).contains("Главная"))
        XCTAssertEqual(model.encodingState.currentPageActualEncoding, .utf8)

        // A direct navigate to a missing target also renders the inline error.
        await model.navigate(to: "/does-not-exist.html")
        XCTAssertEqual(model.currentTarget, "/does-not-exist.html")
        XCTAssertNotNil(model.missingTopic)
        let missingResource = try await model.schemeResource(for: try XCTUnwrap(model.renderRequest).url)
        XCTAssertEqual(missingResource.statusCode, 404)
        XCTAssertTrue(EngineTestSupport.resourceText(missingResource).contains(L10n.string("This topic could not be found in the book.")))

        // Inline error text follows the in-app language.
        LanguageStore.shared.setLanguage(.russian)
        defer { LanguageStore.shared.setLanguage(.english) }
        await model.navigate(to: "/index.html")
        await model.navigate(to: "/another-missing.html")
        let russianResource = try await model.schemeResource(for: try XCTUnwrap(model.renderRequest).url)
        let russianHTML = try XCTUnwrap(String(data: russianResource.data, encoding: .utf8))
        XCTAssertTrue(russianHTML.contains("Этой темы нет в книге."), "inline error page was not localized")
        XCTAssertTrue(russianHTML.contains("lang=\"ru\""))
        LanguageStore.shared.setLanguage(.english)

        // Traversal and missing-resource probes through the provider never leak host or special data.
        let documentID = model.documentID
        let traversal = try XCTUnwrap(URL(string: "chim://\(documentID)/%2e%2e/outside.html"))
        let traversalResource = try await model.schemeResource(for: traversal)
        XCTAssertEqual(traversalResource.statusCode, 403)
        XCTAssertFalse(EngineTestSupport.resourceText(traversalResource).contains("<h1>Outside"))
        let systemProbe = try XCTUnwrap(URL(string: "chim://\(documentID)/%23SYSTEM"))
        do {
            let systemResource = try await model.schemeResource(for: systemProbe)
            let systemText = EngineTestSupport.resourceText(systemResource)
            XCTAssertFalse(systemText.contains("HHA Version"), "special /#SYSTEM was served as a normal resource")
        } catch {
            // Rejecting the special resource outright is also correct.
        }
        await model.close()
    }

    func testFailedOpensAreContainedAndRetryDoesNotBreakOtherInstances() async throws {
        let env = EngineTestEnvironment.make()
        defer { env.cleanUp() }

        let missingURL = FileManager.default.temporaryDirectory.appendingPathComponent("chim-missing-\(UUID().uuidString).chm")
        let missingModel = await openEngineModel(missingURL, settings: env.settings)
        guard case .failed(let missingError) = missingModel.loadState else {
            XCTFail("missing file should fail to load")
            return
        }
        XCTAssertEqual(missingError, .fileNotFound)
        XCTAssertNotNil(missingModel.loadErrorMessage)
        XCTAssertFalse(missingModel.isReady)
        await missingModel.retryLoad()
        guard case .failed = missingModel.loadState else {
            XCTFail("retry of a missing file should fail again")
            return
        }

        let corrupt = await openEngineModel(try EngineTestSupport.fixtureURL("corrupt-not-chm.chm"), settings: env.settings)
        guard case .failed(let corruptError) = corrupt.loadState else {
            XCTFail("corrupt archive should fail to load")
            return
        }
        XCTAssertFalse(corruptError.message.isEmpty)
        let empty = await openEngineModel(try EngineTestSupport.fixtureURL("empty.chm"), settings: env.settings)
        guard case .failed = empty.loadState else {
            XCTFail("empty file should fail to load")
            return
        }
        let truncated = await openEngineModel(try EngineTestSupport.fixtureURL("truncated.chm"), settings: env.settings)
        if case .failed = truncated.loadState {
            // Expected for a truncated directory, but opening must never crash the process.
        } else {
            XCTAssertTrue(truncated.isReady || truncated.loadState == .idle)
        }

        let valid = await openEngineModel(try EngineTestSupport.fixtureURL("mixed-utf8-pages-cp1251-nav.chm"), settings: env.settings)
        XCTAssertTrue(valid.isReady, "a failed open must not affect other documents")
        assertTree(valid, matches: try EngineTestSupport.fixture(id: "mixed-utf8-pages-cp1251-nav").tree ?? [])
        await valid.close()
        await missingModel.close()
        await corrupt.close()
        await empty.close()
        await truncated.close()
    }

    // MARK: Resource provider and cache

    func testResourceProviderTranscodesDecodesCachesAndRejectsStaleTokens() async throws {
        let fixtureURL = try EngineTestSupport.fixtureURL("mixed-cp1251-pages-utf8-nav.chm")
        let env = EngineTestEnvironment.make()
        defer { env.cleanUp() }
        let model = await openEngineModel(fixtureURL, settings: env.settings, cacheLimit: 2048)
        XCTAssertTrue(model.isReady)

        let request = try XCTUnwrap(model.renderRequest)
        let page = try await model.schemeResource(for: request.url)
        XCTAssertEqual(page.statusCode, 200)
        XCTAssertEqual(page.mimeType, "text/html; charset=utf-8")
        let html = try XCTUnwrap(String(data: page.data, encoding: .utf8), "response bytes must be valid UTF-8")
        XCTAssertTrue(html.contains("Введение"))
        XCTAssertTrue(html.contains("просмотрщик"))
        XCTAssertFalse(EngineTestSupport.containsMojibake(html), "transcoded page contains mojibake")
        let declarations = HTMLCharsetSniffer.declarations(in: page.data, limit: 64 * 1024)
        XCTAssertTrue(
            declarations.allSatisfy { $0.resolvedEncoding == nil || $0.resolvedEncoding == .utf8 },
            "conflicting charset declaration left in transcoded HTML: \(declarations.map(\.rawLabel))"
        )
        XCTAssertFalse(html.lowercased().contains("http-equiv=\"content-type\""))
        XCTAssertTrue(html.contains("Content-Security-Policy"), "served HTML should carry the restrictive policy")
        XCTAssertFalse(html.contains("<script"), "policy must not allow scripts")
        XCTAssertFalse(html.contains("src=\"http"))

        let cachedCount = model.resourceCacheEntryCount
        let cachedBytes = model.resourceCacheByteCount
        XCTAssertEqual(cachedCount, 1)
        XCTAssertGreaterThan(cachedBytes, 0)
        XCTAssertLessThanOrEqual(cachedBytes, 2048)
        let second = try await model.schemeResource(for: request.url)
        XCTAssertEqual(second, page)
        XCTAssertEqual(model.resourceCacheEntryCount, 1, "second request should reuse the cached entry")

        let cssURL = try XCTUnwrap(URL(string: "chim://\(model.documentID)/assets/style.css"))
        let css = try await model.schemeResource(for: cssURL)
        XCTAssertEqual(css.statusCode, 200)
        XCTAssertEqual(css.mimeType, "text/css; charset=utf-8")
        let cssText = EngineTestSupport.resourceText(css)
        XCTAssertTrue(cssText.hasPrefix("@charset \"UTF-8\";"), "CSS charset rule was not normalized")
        XCTAssertTrue(cssText.contains("font-family"))

        let pngURL = try XCTUnwrap(URL(string: "chim://\(model.documentID)/assets/pixel.png"))
        let png = try await model.schemeResource(for: pngURL)
        XCTAssertEqual(png.mimeType, "image/png")
        let rawArchive = try CHMArchive(url: fixtureURL)
        let rawPNG = try await rawArchive.read("/assets/pixel.png")
        await rawArchive.close()
        XCTAssertEqual(png.data, rawPNG, "binary asset bytes must be untouched")

        XCTAssertLessThanOrEqual(model.resourceCacheByteCount, 2048)
        XCTAssertEqual(model.resourceCacheEntryCount, 3)

        // Stale page-generation token is rejected after navigation.
        let staleURL = request.url
        await model.navigate(to: "/help.html")
        do {
            _ = try await model.schemeResource(for: staleURL)
            XCTFail("stale page generation was served")
        } catch let error as ReaderDocumentError {
            XCTAssertEqual(error, .cancelled)
        }

        // Wrong document host, missing assets and missing pages behave differently.
        let foreign = try XCTUnwrap(URL(string: "chim://someone-else/\(request.target.dropFirst())?g=\(model.pageLoadGeneration)"))
        do {
            _ = try await model.schemeResource(for: foreign)
            XCTFail("foreign document host was served")
        } catch {
            // expected
        }
        let missingAsset = try XCTUnwrap(URL(string: "chim://\(model.documentID)/assets/nope.png"))
        do {
            _ = try await model.schemeResource(for: missingAsset)
            XCTFail("missing binary asset should throw")
        } catch let error as ReaderDocumentError {
            XCTAssertEqual(error.code, "missingTopic")
        }
        let missingPage = try XCTUnwrap(URL(string: "chim://\(model.documentID)/nope.html?g=\(model.pageLoadGeneration)"))
        let missingPageResource = try await model.schemeResource(for: missingPage)
        XCTAssertEqual(missingPageResource.statusCode, 404)
        XCTAssertTrue(EngineTestSupport.resourceText(missingPageResource).contains(L10n.string("This topic could not be found in the book.")))

        await model.close()
    }

    func testResourceCacheIsBoundedAndEvictsLeastRecentlyUsed() {
        var cache = ReaderResourceCache(limit: 10)
        let a = SchemeResource(data: Data(repeating: 1, count: 4), mimeType: "application/octet-stream")
        let b = SchemeResource(data: Data(repeating: 2, count: 4), mimeType: "application/octet-stream")
        let c = SchemeResource(data: Data(repeating: 3, count: 4), mimeType: "application/octet-stream")
        let d = SchemeResource(data: Data(repeating: 4, count: 4), mimeType: "application/octet-stream")
        let keyA = ReaderResourceCacheKey(documentGeneration: 1, path: "/a")
        let keyB = ReaderResourceCacheKey(documentGeneration: 1, path: "/b")
        let keyC = ReaderResourceCacheKey(documentGeneration: 1, path: "/c")
        let keyD = ReaderResourceCacheKey(documentGeneration: 1, path: "/d")

        cache.insert(a, for: keyA)
        cache.insert(b, for: keyB)
        cache.insert(c, for: keyC)
        XCTAssertEqual(cache.count, 2)
        XCTAssertEqual(cache.totalBytes, 8)
        XCTAssertNil(cache.resource(for: keyA), "least recently used entry should be evicted")

        // Touching B (without touching C) makes C the least recently used entry.
        XCTAssertNotNil(cache.resource(for: keyB))
        cache.insert(d, for: keyD)
        XCTAssertLessThanOrEqual(cache.totalBytes, 10)
        XCTAssertNotNil(cache.resource(for: keyB))
        XCTAssertNil(cache.resource(for: keyC), "LRU order was not respected")
        XCTAssertNotNil(cache.resource(for: keyD))

        // A resource larger than the whole budget is never cached and never evicts for nothing.
        let oversized = SchemeResource(data: Data(repeating: 5, count: 11), mimeType: "application/octet-stream")
        cache.insert(oversized, for: ReaderResourceCacheKey(documentGeneration: 1, path: "/big"))
        XCTAssertEqual(cache.count, 2)
        XCTAssertEqual(cache.totalBytes, 8)
        cache.removeAll()
        XCTAssertEqual(cache.count, 0)
        XCTAssertEqual(cache.totalBytes, 0)

        // Cache identity includes the document generation.
        let otherGeneration = ReaderResourceCacheKey(documentGeneration: 2, path: "/b")
        XCTAssertNil(cache.resource(for: otherGeneration))
    }

    func testPageLikeClassificationCoversExtensionlessAndSHTML() {
        for path in ["/Welcome", "/topic.shtml", "/dir/PAGE.HTML", "/Page.xhtml"] {
            XCTAssertTrue(ArchivePath.isPageLike(path), "\(path) should be page-like")
            XCTAssertTrue(ReaderDocumentModel.isPageLike(path: path), "provider classification should match for \(path)")
        }
        for path in ["/assets/logo.png", "/style.css", "/data/blob.bin", "/script.js", "/font.woff2"] {
            XCTAssertFalse(ArchivePath.isPageLike(path), "\(path) is a binary/non-page asset")
            XCTAssertFalse(ReaderDocumentModel.isPageLike(path: path), "provider classification should match for \(path)")
        }
        XCTAssertTrue(ArchivePath.isHTML("/topic.shtml"))
        XCTAssertFalse(ArchivePath.isHTML("/Welcome"))
    }

    func testAttachmentFixtureServesBinaryMembersByteIdentical() async throws {
        let manifest = try EngineTestSupport.fixture(id: "attachments")
        let fixtureURL = try EngineTestSupport.fixtureURL(manifest.file)
        let env = EngineTestEnvironment.make()
        defer { env.cleanUp() }
        let model = await openEngineModel(fixtureURL, settings: env.settings)
        XCTAssertTrue(model.isReady, "load failed: \(String(describing: model.loadError))")
        assertTree(model, matches: manifest.tree ?? [])
        assertIndex(model, matches: manifest.keywords)
        XCTAssertEqual(model.currentTarget, "/index.html")
        XCTAssertEqual(model.currentPageTitle, "Вложения")
        XCTAssertEqual(model.currentHeading, "Вложения")
        XCTAssertEqual(model.currentPageActualEncoding, .utf8)

        let pageResource = try await model.schemeResource(for: try XCTUnwrap(model.renderRequest).url)
        XCTAssertEqual(pageResource.statusCode, 200)
        XCTAssertEqual(pageResource.mimeType, "text/html; charset=utf-8")
        let pageHTML = try XCTUnwrap(String(data: pageResource.data, encoding: .utf8))
        XCTAssertTrue(pageHTML.contains("Вложения"))
        XCTAssertTrue(pageHTML.contains("files/sample.7z"))
        XCTAssertTrue(pageHTML.contains("files/archive.zip"))

        let attachments = try XCTUnwrap(manifest.attachments)
        let binaries = try XCTUnwrap(attachments.binary_members)
        XCTAssertEqual(binaries.count, 2)
        let archive = try CHMArchive(url: fixtureURL)
        for member in binaries {
            let raw = try await archive.read(member.path)
            XCTAssertEqual(raw.count, member.size)
            XCTAssertEqual(EngineTestSupport.sha256Hex(raw), member.sha256,
                           "fixture precondition failed for \(member.path)")

            // Plain canonical URL without a generation token, exactly like the attachment
            // download pipeline calls the provider.
            let plainURL = try XCTUnwrap(model.webResolver?.url(forMember: member.path))
            let resource = try await model.schemeResource(for: plainURL)
            XCTAssertEqual(resource.statusCode, 200, "attachment status for \(member.path)")
            XCTAssertEqual(resource.mimeType, member.expected_mime_type ?? "application/octet-stream",
                           "attachment must use a binary MIME type")
            XCTAssertNotEqual(resource.mimeType, "text/html; charset=utf-8")
            XCTAssertEqual(resource.data, raw, "attachment bytes were modified for \(member.path)")
            XCTAssertEqual(EngineTestSupport.sha256Hex(resource.data), member.sha256)
            let hex = resource.data.map { String(format: "%02x", $0) }.joined()
            XCTAssertTrue(hex.hasPrefix(member.magic_hex ?? ""), "attachment magic changed for \(member.path)")
            XCTAssertFalse(String(decoding: resource.data, as: UTF8.self).contains("Content-Security-Policy"),
                           "binary attachment was transcoded as HTML")

            // A second request through the cache must still return the untouched bytes.
            let cached = try await model.schemeResource(for: plainURL)
            XCTAssertEqual(cached.data, raw, "cached attachment bytes differ for \(member.path)")
        }
        await archive.close()
        await model.close()
    }

    // MARK: Zoom

    func testZoomStartsFromDefaultAndStaysIndependentPerWindow() {
        let envOne = EngineTestEnvironment.make { $0.defaultZoom = 1.4 }
        let envTwo = EngineTestEnvironment.make { $0.defaultZoom = 2.0 }
        defer { envOne.cleanUp(); envTwo.cleanUp() }
        let dummy = URL(fileURLWithPath: "/tmp/none.chm")
        let first = ReaderDocumentModel(fileURL: dummy, settings: envOne.settings)
        let second = ReaderDocumentModel(fileURL: dummy, settings: envTwo.settings)
        XCTAssertEqual(first.zoom, 1.4, accuracy: 1e-9)
        XCTAssertEqual(second.zoom, 2.0, accuracy: 1e-9)

        envOne.settings.defaultZoom = 3.0
        XCTAssertEqual(first.zoom, 1.4, accuracy: 1e-9, "open window zoom must not follow the default change")
        first.zoomIn()
        XCTAssertEqual(first.zoom, 1.5, accuracy: 1e-9)
        first.zoomOut()
        XCTAssertEqual(first.zoom, 1.4, accuracy: 1e-9)
        XCTAssertEqual(second.zoom, 2.0, accuracy: 1e-9, "windows must keep independent zoom")
        second.setZoom(0.1)
        XCTAssertEqual(second.zoom, 0.5, accuracy: 1e-9)
        second.setZoom(9)
        XCTAssertEqual(second.zoom, 3.0, accuracy: 1e-9)
        second.setZoom(1.26)
        XCTAssertEqual(second.zoom, 1.3, accuracy: 1e-9)
        second.resetZoom()
        XCTAssertEqual(second.zoom, 1.0, accuracy: 1e-9)
        second.setZoom(Double.nan)
        XCTAssertEqual(second.zoom, 1.0, accuracy: 1e-9)
    }
}
