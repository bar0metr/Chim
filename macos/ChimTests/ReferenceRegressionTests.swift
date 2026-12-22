import XCTest
@testable import Chim

/// Regression tests for the pinned Universal Viewer Russian help book.
///
/// Offline `make test` leaves `CHIM_REFERENCE_FIXTURE` unset, so every test here
/// skips with an explicit message. `make test-reference` validates the local
/// `build/fixtures/Viewer.Russian.chm` size and SHA-256 before setting the
/// environment variables that run these tests.
@MainActor
final class ReferenceRegressionTests: XCTestCase {
    private struct FixtureProblem: Error, CustomStringConvertible {
        let description: String
    }

    private struct ExpectedNode {
        let title: String
        let target: String?
    }

    /// Exact decoded tree in sitemap source order (depth-first).
    private static let expectedNodes: [ExpectedNode] = [
        ExpectedNode(title: "Обзор", target: nil),
        ExpectedNode(title: "Введение", target: "/Introduction.html"),
        ExpectedNode(title: "Отличия Pro-версии", target: "/FreePro.html"),
        ExpectedNode(title: "Дополнение NavPanel", target: "/IntroNav.html"),
        ExpectedNode(title: "Лицензия и регистрация", target: nil),
        ExpectedNode(title: "Лицензия: Universal Viewer Free", target: "/LicenseFree.html"),
        ExpectedNode(title: "Дополнительная информация", target: nil),
        ExpectedNode(title: "Часто задаваемые вопросы (FAQ)", target: "/FAQ.html"),
        ExpectedNode(title: "Использование плагинов", target: "/Plugins.html"),
        ExpectedNode(title: "Параметры командной строки", target: "/CmdLine.html"),
        ExpectedNode(title: "Файлы настроек", target: "/ConfigFiles.html"),
        ExpectedNode(title: "Синтаксис регулярных выражений (англ.)", target: "/RegEx.html"),
        ExpectedNode(title: "Дополнительные иконки", target: "/Icons.html"),
        ExpectedNode(title: "Скрытые опции", target: "/HiddenOptions.html"),
        ExpectedNode(title: "Прочее", target: nil),
        ExpectedNode(title: "Благодарности", target: "/Credits.html"),
        ExpectedNode(title: "Контакты", target: "/Contacts.html"),
    ]

    private func validatedReferenceFixture() throws -> URL {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["CHIM_REFERENCE_FIXTURE"], !path.isEmpty else {
            throw XCTSkip(
                "Reference fixture not configured (CHIM_REFERENCE_FIXTURE unset); offline test skipped. "
                    + "Run make test-reference with build/fixtures/Viewer.Russian.chm present.")
        }
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw FixtureProblem(description: "Reference fixture not found at \(url.path)")
        }
        let data = try Data(contentsOf: url)
        let digest = EngineTestSupport.sha256Hex(data)
        let expectedSize = environment["CHIM_REFERENCE_SIZE"].flatMap(Int.init) ?? EngineTestSupport.referenceSize
        let expectedDigest = environment["CHIM_REFERENCE_SHA256"].flatMap { $0.isEmpty ? nil : $0 }
            ?? EngineTestSupport.referenceDigest
        guard data.count == expectedSize, expectedSize == EngineTestSupport.referenceSize else {
            throw FixtureProblem(
                description: "Reference fixture size mismatch: \(data.count) bytes, expected "
                    + "\(EngineTestSupport.referenceSize) (environment expected \(expectedSize))")
        }
        guard digest == expectedDigest, digest == EngineTestSupport.referenceDigest else {
            throw FixtureProblem(
                description: "Reference fixture SHA-256 mismatch: \(digest), expected "
                    + "\(EngineTestSupport.referenceDigest)")
        }
        return url
    }

    private func openReferenceModel() async throws -> (model: ReaderDocumentModel, env: EngineTestEnvironment, url: URL) {
        let url = try validatedReferenceFixture()
        let env = EngineTestEnvironment.make()
        let model = await openEngineModel(url, settings: env.settings)
        XCTAssertTrue(model.isReady, "reference book failed to load: \(String(describing: model.loadError))")
        return (model, env, url)
    }

    private func flattened(_ model: ReaderDocumentModel) -> [ReaderNode] {
        EngineTestSupport.flattened(model.contents)
    }

    // MARK: - Tree

    func testReferenceTreeDecodesExactUnicodeLabelsCountsAndTargets() async throws {
        let (model, env, _) = try await openReferenceModel()
        defer { env.cleanUp() }

        let flat = flattened(model)
        XCTAssertEqual(flat.count, 17, "tree must contain 17 nodes")
        XCTAssertEqual(flat.filter(\.isGroup).count, 4, "tree must contain four groups")
        XCTAssertEqual(flat.filter { !$0.isGroup }.count, 13, "tree must contain 13 linked topics")
        XCTAssertEqual(flat.first?.title, "Обзор")
        XCTAssertEqual(flat.first?.isGroup, true)
        XCTAssertEqual(flat.map(\.title), Self.expectedNodes.map(\.title), "decoded labels differ in source order")
        XCTAssertEqual(flat.map(\.target), Self.expectedNodes.map(\.target), "archive targets differ in source order")
        XCTAssertEqual(model.contents.map(\.title), ["Обзор", "Лицензия и регистрация", "Дополнительная информация", "Прочее"])

        // Exact Unicode strings, not replacement-character checks.
        XCTAssertEqual(Set(flat.map(\.title)).count, 17, "decoded labels must stay verbatim and distinct")
        XCTAssertTrue(flat.contains(where: { $0.title == "Часто задаваемые вопросы (FAQ)" && $0.target == "/FAQ.html" }))
        XCTAssertTrue(flat.contains(where: { $0.title == "Параметры командной строки" && $0.target == "/CmdLine.html" }))
        XCTAssertTrue(flat.contains(where: { $0.title == "Файлы настроек" && $0.target == "/ConfigFiles.html" }))
        XCTAssertTrue(flat.contains(where: { $0.title == "Синтаксис регулярных выражений (англ.)" && $0.target == "/RegEx.html" }))
        XCTAssertFalse(flat.contains(where: { $0.title.contains("Îáçîð") || $0.title.contains("&") || $0.title.contains("\u{FFFD}") }))

        XCTAssertFalse(model.isShowingFallbackContents, "reference book has a usable sitemap")
        XCTAssertFalse(model.isIndexVisible, "reference book has no keyword index; Index must be hidden")
        XCTAssertTrue(model.indexEntries.isEmpty)
        XCTAssertEqual(model.homeTarget, "/Introduction.html")
        await model.close()
    }

    // MARK: - Initial page and transcoding

    func testReferenceInitialPageTitleHeadingSelectionAndDecodedHTML() async throws {
        let (model, env, _) = try await openReferenceModel()
        defer { env.cleanUp() }
        let flat = flattened(model)
        let introNode = try XCTUnwrap(flat.first(where: { $0.target == "/Introduction.html" }))
        let firstLeaf = try XCTUnwrap(flat.first(where: { !$0.isGroup }))

        XCTAssertEqual(model.documentEncoding, .automatic)
        XCTAssertEqual(model.navigationEncoding, .automatic)
        XCTAssertEqual(model.currentTarget, "/Introduction.html")
        XCTAssertEqual(model.currentPageTitle, "Введение", "initial page title")
        XCTAssertEqual(model.currentHeading, "Введение", "first page heading")
        XCTAssertEqual(model.currentPageActualEncoding, .windows1251)
        XCTAssertEqual(model.encodingState.currentPageActualEncoding, .windows1251)
        XCTAssertEqual(model.encodingState.documentSelection, .automatic)
        XCTAssertEqual(model.encodingState.documentResolved, .windows1251)
        XCTAssertEqual(model.encodingState.documentEffectiveText, "Automatic (Windows-1251)")
        XCTAssertEqual(model.encodingState.navigationResolved, .windows1251)
        XCTAssertFalse(model.encodingState.isNavigationMixed)
        XCTAssertEqual(model.encodingState.navigationEffectiveText, "Automatic (Windows-1251)")
        XCTAssertEqual(model.selectedNodeID, introNode.id, "first selected leaf must match the page")
        XCTAssertEqual(firstLeaf.id, introNode.id)
        XCTAssertEqual(firstLeaf.title, "Введение")
        let firstGroupID = try XCTUnwrap(model.contents.first?.id)
        XCTAssertEqual(model.expandedNodeIDs, [firstGroupID], "the first group should be revealed")

        let request = try XCTUnwrap(model.renderRequest)
        XCTAssertEqual(request.target, "/Introduction.html")
        XCTAssertEqual(request.generation, model.pageLoadGeneration)
        let resource = try await model.schemeResource(for: request.url)
        XCTAssertEqual(resource.statusCode, 200)
        XCTAssertEqual(resource.mimeType, "text/html; charset=utf-8")
        let html = try XCTUnwrap(String(data: resource.data, encoding: .utf8), "served HTML must be valid UTF-8")
        XCTAssertTrue(html.contains("Введение"), "decoded CP1251 heading missing")
        XCTAssertTrue(html.contains("просмотрщик"), "decoded CP1251 body text missing")
        XCTAssertTrue(html.contains("универсальный файловый просмотрщик"), "exact decoded phrase missing")
        XCTAssertFalse(html.contains("\u{FFFD}"), "replacement character in decoded article")
        XCTAssertFalse(html.contains("Ââåäåíèå"), "mojibake from decoding CP1251 as Windows-1252")
        XCTAssertFalse(html.contains("Ð’Ð²ÐµÐ´ÐµÐ½Ð¸Ðµ"), "mojibake from decoding CP1251 as UTF-8")
        XCTAssertFalse(html.contains("Îáçîð"), "legacy entity mojibake leaked into the article")

        // No conflicting charset declaration may remain; UTF-8 is delivered by the MIME type.
        let declarations = HTMLCharsetSniffer.declarations(in: resource.data, limit: 64 * 1024)
        XCTAssertTrue(
            declarations.allSatisfy { $0.resolvedEncoding == nil || $0.resolvedEncoding == .utf8 },
            "conflicting charset declarations: \(declarations.map(\.rawLabel))"
        )
        XCTAssertFalse(html.lowercased().contains("charset=windows-1251"), "conflicting windows-1251 declaration left in HTML")
        XCTAssertFalse(html.lowercased().contains("http-equiv=\"content-type\""), "old content-type meta left in HTML")
        XCTAssertTrue(html.contains("Content-Security-Policy"), "served article should carry the security policy")

        // The extracted page metadata agrees with the decoded HTML.
        XCTAssertEqual(HTMLTextExtraction.documentTitle(from: html), "Введение")
        XCTAssertEqual(HTMLTextExtraction.firstHeading(from: html), "Введение")
        await model.close()
    }

    // MARK: - Search

    func testReferenceSearchFindsIntroductionForLowercaseAndUppercaseQueries() async throws {
        let (model, env, _) = try await openReferenceModel()
        defer { env.cleanUp() }

        await model.startSearch("просмотрщик")
        guard case .finished(let hits) = model.searchState else {
            XCTFail("reference search did not finish: \(model.searchState)")
            await model.close()
            return
        }
        let introHit = try XCTUnwrap(hits.first(where: { $0.target == "/Introduction.html" }), "introduction was not found for просмотрщик")
        XCTAssertEqual(introHit.title, "Введение")
        XCTAssertFalse(introHit.matchedInTitle)
        XCTAssertEqual(introHit.matchedText.lowercased(), "просмотрщик")
        XCTAssertTrue(introHit.snippet.lowercased().contains("просмотрщик"))
        XCTAssertFalse(introHit.snippet.isEmpty)
        let nsSnippet = introHit.snippet as NSString
        XCTAssertEqual(
            nsSnippet.substring(with: NSRange(location: introHit.matchLocation, length: introHit.matchLength)),
            introHit.matchedText
        )

        await model.startSearch("ПРОСМОТРЩИК")
        guard case .finished(let upperHits) = model.searchState else {
            XCTFail("uppercase reference search did not finish")
            await model.close()
            return
        }
        XCTAssertTrue(upperHits.contains(where: { $0.target == "/Introduction.html" }), "Cyrillic case-insensitive search failed")

        await model.startSearch("Отличия Pro-версии")
        guard case .finished(let titleHits) = model.searchState else {
            XCTFail("title search did not finish")
            await model.close()
            return
        }
        XCTAssertTrue(titleHits.contains(where: { $0.target == "/FreePro.html" && $0.matchedInTitle }))
        XCTAssertTrue(model.isSearchActive)
        await model.close()
    }

    // MARK: - Navigation and history

    func testReferenceContactsThenBackRestoresIntroductionAndSidebarSelection() async throws {
        let (model, env, _) = try await openReferenceModel()
        defer { env.cleanUp() }
        let flat = flattened(model)
        let introNode = try XCTUnwrap(flat.first(where: { $0.target == "/Introduction.html" }))
        let contactsNode = try XCTUnwrap(flat.first(where: { $0.title == "Контакты" }))
        XCTAssertEqual(contactsNode.target, "/Contacts.html")
        XCTAssertEqual(model.selectedNodeID, introNode.id)
        let introductionGeneration = model.pageLoadGeneration

        await model.openNode(contactsNode.id)
        XCTAssertEqual(model.currentTarget, "/Contacts.html")
        XCTAssertEqual(model.currentPageTitle, "Контакты")
        XCTAssertEqual(model.currentHeading, "Контакты")
        XCTAssertEqual(model.currentPageActualEncoding, .windows1251)
        XCTAssertEqual(model.selectedNodeID, contactsNode.id, "sidebar selection did not follow the link")
        XCTAssertGreaterThan(model.pageLoadGeneration, introductionGeneration)
        XCTAssertTrue(model.canGoBack)
        XCTAssertFalse(model.canGoForward)
        XCTAssertEqual(model.backStack.last?.target, "/Introduction.html")
        XCTAssertEqual(model.backStack.last?.title, "Введение")
        XCTAssertEqual(model.renderRequest?.generation, model.pageLoadGeneration)
        let contactsResource = try await model.schemeResource(for: try XCTUnwrap(model.renderRequest).url)
        XCTAssertEqual(contactsResource.statusCode, 200)
        let contactsHTML = try XCTUnwrap(String(data: contactsResource.data, encoding: .utf8))
        XCTAssertTrue(contactsHTML.contains("Контакты"))
        XCTAssertFalse(contactsHTML.contains("\u{FFFD}"))
        let contactsGeneration = model.pageLoadGeneration

        await model.goBack()
        XCTAssertEqual(model.currentTarget, "/Introduction.html")
        XCTAssertEqual(model.currentPageTitle, "Введение")
        XCTAssertEqual(model.currentHeading, "Введение")
        XCTAssertEqual(model.currentPageActualEncoding, .windows1251)
        XCTAssertEqual(model.selectedNodeID, introNode.id, "Back did not restore the sidebar selection")
        XCTAssertFalse(model.canGoBack)
        XCTAssertTrue(model.canGoForward)
        XCTAssertEqual(model.forwardStack.last?.target, "/Contacts.html")
        XCTAssertEqual(model.forwardStack.last?.title, "Контакты")
        XCTAssertGreaterThan(model.pageLoadGeneration, contactsGeneration)
        XCTAssertEqual(model.renderRequest?.target, "/Introduction.html")
        XCTAssertEqual(model.renderRequest?.generation, model.pageLoadGeneration)

        let restored = try await model.schemeResource(for: try XCTUnwrap(model.renderRequest).url)
        XCTAssertEqual(restored.statusCode, 200)
        let restoredHTML = try XCTUnwrap(String(data: restored.data, encoding: .utf8))
        XCTAssertTrue(restoredHTML.contains("просмотрщик"), "restored introduction is not decoded CP1251 HTML")
        XCTAssertFalse(restoredHTML.contains("\u{FFFD}"))

        await model.goForward()
        XCTAssertEqual(model.currentTarget, "/Contacts.html")
        XCTAssertEqual(model.selectedNodeID, contactsNode.id)
        await model.close()
    }
}
