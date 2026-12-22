import XCTest
@testable import Chim

@MainActor
final class SearchTests: XCTestCase {
    // MARK: - Pure matching

    func testCyrillicCaseInsensitiveMatchingWithFixedLocale() {
        let article = IndexedArticle(
            target: "/intro.html",
            title: "Введение",
            visibleText: "Добро пожаловать в демонстрационную книгу Chim. Эта страница помогает проверить просмотрщик CHM."
        )
        for query in ["просмотрщик", "ПРОСМОТРЩИК", "ПрОсМоТрЩиК"] {
            let hits = BookSearchMatcher.hits(query: query, in: [article])
            XCTAssertEqual(hits.count, 1, "query \(query)")
            let hit = hits[0]
            XCTAssertEqual(hit.target, "/intro.html")
            XCTAssertEqual(hit.title, "Введение")
            XCTAssertFalse(hit.matchedInTitle)
            XCTAssertEqual(hit.matchedText, "просмотрщик", "matched text must keep original book casing")
            XCTAssertTrue(hit.snippet.contains("просмотрщик"))
            XCTAssertEqual(hit.matchLength, "просмотрщик".utf16.count)
            let nsSnippet = hit.snippet as NSString
            XCTAssertEqual(nsSnippet.substring(with: NSRange(location: hit.matchLocation, length: hit.matchLength)), hit.matchedText)
        }

        // A title match is reported separately and keeps the original title text.
        let titleHits = BookSearchMatcher.hits(query: "ВВЕДЕНИЕ", in: [article])
        XCTAssertEqual(titleHits.count, 1)
        XCTAssertTrue(titleHits[0].matchedInTitle)
        XCTAssertEqual(titleHits[0].snippet, "Введение")
        XCTAssertEqual(titleHits[0].matchedText, "Введение")
        XCTAssertEqual(titleHits[0].matchLocation, 0)
        XCTAssertEqual(titleHits[0].textOffset, 0)

        XCTAssertTrue(BookSearchMatcher.hits(query: "отсутствующее", in: [article]).isEmpty)
        XCTAssertTrue(BookSearchMatcher.hits(query: "   ", in: [article]).isEmpty)
        XCTAssertEqual(BookSearchMatcher.normalizeQuery("  поиск \n по\tкниге "), "поиск по книге")
    }

    func testMatchingDoesNotDependOnInterfaceLanguage() {
        let article = IndexedArticle(
            target: "/search.html",
            title: "Поиск по книге",
            visibleText: "Полнотекстовый поиск ищет слова в заголовках и тексте статей. ПРОСМОТРЩИК."
        )
        let previous = LanguageStore.shared.language
        defer { LanguageStore.shared.setLanguage(previous) }
        LanguageStore.shared.setLanguage(.english)
        let english = BookSearchMatcher.hits(query: "просмотрщик", in: [article])
        LanguageStore.shared.setLanguage(.russian)
        let russian = BookSearchMatcher.hits(query: "просмотрщик", in: [article])
        XCTAssertEqual(english, russian)
        XCTAssertEqual(english.count, 1)
        XCTAssertEqual(english[0].matchedText, "ПРОСМОТРЩИК")
    }

    func testSnippetsAndUTF16OffsetsWithEmojiAndMultipleOccurrences() {
        let article = IndexedArticle(
            target: "/notes.html",
            title: "Заметки",
            visibleText: "😀 Эмодзи перед текстом. Тест первый, затем длинный промежуточный фрагмент и ещё один тест в конце."
        )
        let hits = BookSearchMatcher.hits(query: "ТЕСТ", in: [article])
        XCTAssertEqual(hits.count, 2)
        let nsText = article.visibleText as NSString
        for (index, hit) in hits.enumerated() {
            XCTAssertFalse(hit.matchedInTitle)
            XCTAssertEqual(hit.matchedText, index == 0 ? "Тест" : "тест")
            XCTAssertEqual(
                nsText.substring(with: NSRange(location: hit.textOffset, length: hit.matchLength)),
                hit.matchedText,
                "textOffset must be a UTF-16 offset into the visible text"
            )
            let nsSnippet = hit.snippet as NSString
            XCTAssertEqual(
                nsSnippet.substring(with: NSRange(location: hit.matchLocation, length: hit.matchLength)),
                hit.matchedText,
                "matchLocation must be a UTF-16 offset into the snippet"
            )
            if index > 0 {
                XCTAssertGreaterThan(hit.textOffset, hits[index - 1].textOffset)
                XCTAssertNotEqual(hit.id, hits[index - 1].id)
            }
        }
    }

    func testVisibleTextIncludesNoscriptButHidesRawScriptAndStyleText() {
        let html = """
        <html><body>
        <p>Visible paragraph</p>
        <noscript><p>Fallback просмотрщик text</p></noscript>
        <script/>var hidden = "просмотрщик script marker";</script>
        <style/>.hidden::after { content: "просмотрщик style marker"; }</style>
        <p>After raw text</p>
        </body></html>
        """
        let visible = HTMLTextExtraction.visibleText(from: html)
        XCTAssertTrue(visible.contains("Visible paragraph"))
        XCTAssertTrue(visible.contains("Fallback просмотрщик text"),
                      "noscript children are rendered with page scripting disabled")
        XCTAssertTrue(visible.contains("After raw text"))
        XCTAssertFalse(visible.contains("script marker"), "self-closing script raw text leaked into visible text")
        XCTAssertFalse(visible.contains("style marker"), "self-closing style raw text leaked into visible text")
        XCTAssertFalse(visible.contains("document"))
        XCTAssertEqual(visible.components(separatedBy: "просмотрщик").count - 1, 1,
                       "only the noscript occurrence should be visible")

        let article = IndexedArticle(target: "/noscript.html", title: "Fallback", visibleText: visible)
        let fallbackHits = BookSearchMatcher.hits(query: "просмотрщик", in: [article])
        XCTAssertEqual(fallbackHits.count, 1)
        XCTAssertTrue(fallbackHits.allSatisfy { !$0.snippet.contains("script") && !$0.snippet.contains("style") })
        XCTAssertTrue(BookSearchMatcher.hits(query: "script marker", in: [article]).isEmpty,
                      "invisible script text must not be searchable")
        XCTAssertTrue(BookSearchMatcher.hits(query: "style marker", in: [article]).isEmpty,
                      "invisible style text must not be searchable")

        // A self-closing script start tag still opens raw text that hides the rest of the input,
        // matching HTML parsing where the slash is ignored for non-void elements.
        let unclosed = "<p>Before</p><script/>document.write('просмотрщик');<p>Hidden too</p>"
        let unclosedText = HTMLTextExtraction.visibleText(from: unclosed)
        XCTAssertTrue(unclosedText.contains("Before"))
        XCTAssertFalse(unclosedText.contains("просмотрщик"))
        XCTAssertFalse(unclosedText.contains("Hidden too"))

        // Normal closed script/style elements remain hidden as before.
        let normal = "<p>One</p><script>var marker = 'просмотрщик';</script><style>p{content:'просмотрщик'}</style><p>Two</p>"
        let normalText = HTMLTextExtraction.visibleText(from: normal)
        XCTAssertTrue(normalText.contains("One"))
        XCTAssertTrue(normalText.contains("Two"))
        XCTAssertFalse(normalText.contains("просмотрщик"))
        XCTAssertFalse(normalText.contains("marker"))

        // Self-closing syntax on title/heading elements still opens their text.
        let headings = "<html><head><title/>Self Closing Title</title></head><body><h1/>Self Closing Heading</h1><p>Body</p></body></html>"
        XCTAssertEqual(HTMLTextExtraction.documentTitle(from: headings), "Self Closing Title")
        XCTAssertEqual(HTMLTextExtraction.firstHeading(from: headings), "Self Closing Heading")
    }

    func testTitleHitsPrecedeBodyHitsWithinOneArticle() {
        let article = IndexedArticle(
            target: "/search.html",
            title: "Поиск по книге",
            visibleText: "Полнотекстовый поиск ищет слова в заголовках и тексте статей. Поиск работает в фоне."
        )
        let hits = BookSearchMatcher.hits(query: "поиск", in: [article])
        XCTAssertGreaterThanOrEqual(hits.count, 3)
        XCTAssertTrue(hits[0].matchedInTitle, "title hit should come first")
        XCTAssertEqual(hits[0].matchedText, "Поиск")
        XCTAssertTrue(hits.dropFirst().allSatisfy { !$0.matchedInTitle })
        XCTAssertEqual(Set(hits.map(\.id)).count, hits.count)
    }

    func testSearchStateHelpersExposeHitsProgressAndActivity() {
        let hit = BookSearchHit(
            id: "x", target: "/a.html", title: "A", snippet: "a match", matchedText: "match",
            matchLocation: 2, matchLength: 5, textOffset: 2, matchedInTitle: false
        )
        XCTAssertEqual(BookSearchState.idle.hits.count, 0)
        XCTAssertNil(BookSearchState.idle.progress)
        XCTAssertFalse(BookSearchState.idle.isIndexing)
        XCTAssertFalse(BookSearchState.idle.isActive)

        let indexing = BookSearchState.indexing(progress: 0.4, hits: [hit])
        XCTAssertEqual(indexing.hits, [hit])
        XCTAssertEqual(indexing.progress ?? -1, 0.4, accuracy: 1e-9)
        XCTAssertTrue(indexing.isIndexing)
        XCTAssertTrue(indexing.isActive)

        let finished = BookSearchState.finished(hits: [hit])
        XCTAssertEqual(finished.hits, [hit])
        XCTAssertNil(finished.progress)
        XCTAssertFalse(finished.isIndexing)
        XCTAssertTrue(finished.isActive)

        XCTAssertEqual(BookSearchState.cancelled(hits: [hit]).hits, [hit])
        XCTAssertEqual(BookSearchState.failed(hits: [], message: "boom").hits.count, 0)
        XCTAssertTrue(BookSearchState.failed(hits: [], message: "boom").isActive)
    }

    // MARK: - Model search over decoded articles

    func testModelSearchMatchesCyrillicAcrossEncodedPagesAndTitleHits() async throws {
        let manifest = try EngineTestSupport.fixture(id: "encodings")
        let env = EngineTestEnvironment.make()
        defer { env.cleanUp() }
        let model = await openEngineModel(try EngineTestSupport.fixtureURL(manifest.file), settings: env.settings)
        XCTAssertTrue(model.isReady)
        XCTAssertEqual(model.searchState, .idle)
        XCTAssertFalse(model.isSearchActive)

        await model.startSearch("ПРИВЕТ")
        guard case .finished(let hits) = model.searchState else {
            XCTFail("search should finish, got \(model.searchState)")
            return
        }
        XCTAssertFalse(model.isSearchIndexing)
        XCTAssertNil(model.searchProgress)
        XCTAssertEqual(model.searchQuery, "ПРИВЕТ")
        XCTAssertTrue(model.isSearchActive)
        let targets = Set(hits.map(\.target))
        for expected in ["/utf8.html", "/utf8-bom.html", "/utf16le.html", "/utf16be.html", "/koi8-r.html", "/iso-8859-5.html"] {
            XCTAssertTrue(targets.contains(expected), "missing Cyrillic hit for \(expected)")
        }
        for hit in hits {
            XCTAssertEqual(hit.matchedText.lowercased(), "привет")
            XCTAssertTrue(hit.snippet.lowercased().contains("привет"))
            XCTAssertFalse(hit.title.isEmpty)
            XCTAssertFalse(hit.target.isEmpty)
        }

        // Search by title, including CJK text.
        await model.startSearch("windows-1251")
        guard case .finished(let titleHits) = model.searchState else {
            XCTFail("title search should finish")
            return
        }
        let titleHit = try XCTUnwrap(titleHits.first(where: { $0.target == "/windows-1251.html" && $0.matchedInTitle }))
        XCTAssertEqual(titleHit.title, "windows-1251")
        XCTAssertEqual(titleHit.matchedText.lowercased(), "windows-1251")

        await model.startSearch("日本語")
        guard case .finished(let cjkHits) = model.searchState else {
            XCTFail("CJK search should finish")
            return
        }
        XCTAssertTrue(cjkHits.contains(where: { $0.target == "/shift_jis.html" && $0.snippet.contains("日本語") }))

        // Selecting a hit opens its topic and updates the sidebar selection.
        let targetHit = try XCTUnwrap(cjkHits.first(where: { $0.target == "/shift_jis.html" }))
        await model.openSearchHit(targetHit)
        XCTAssertEqual(model.currentTarget, "/shift_jis.html")
        XCTAssertEqual(model.currentPageTitle, "shift_jis")
        XCTAssertEqual(model.selectedNodeID, model.nodeID(forTarget: "/shift_jis.html"))

        await model.startSearch("   ")
        XCTAssertEqual(model.searchState, .idle)
        XCTAssertEqual(model.searchQuery, "")
        XCTAssertFalse(model.isSearchActive)
        XCTAssertTrue(model.searchHits.isEmpty)
        await model.close()
    }

    func testModelSearchIncludesTitlesOfArticlesWithoutTOCEntry() async throws {
        let manifest = try EngineTestSupport.fixture(id: "encodings")
        let env = EngineTestEnvironment.make()
        defer { env.cleanUp() }
        let model = await openEngineModel(try EngineTestSupport.fixtureURL(manifest.file), settings: env.settings)
        XCTAssertTrue(model.isReady)
        // The home page is a readable article that is not listed in the TOC.
        XCTAssertNil(model.nodeID(forTarget: "/index.html"), "fixture precondition: home page is not in the TOC")
        XCTAssertEqual(model.searchableMembers.count, manifest.articles?.count ?? 24)
        XCTAssertTrue(model.searchableMembers.contains(where: { $0.path == "/index.html" }))

        await model.startSearch("Encoding pages")
        guard case .finished(let hits) = model.searchState else {
            XCTFail("search should finish")
            return
        }
        let hit = try XCTUnwrap(hits.first(where: { $0.target == "/index.html" && $0.matchedInTitle }))
        XCTAssertEqual(hit.title, "Encoding pages")
        XCTAssertTrue(hit.matchedInTitle)
        XCTAssertEqual(hit.snippet, "Encoding pages")
        await model.close()
    }

    func testModelSearchReportsProgressPartialHitsAndCancels() async throws {
        let manifest = try EngineTestSupport.fixture(id: "encodings")
        let env = EngineTestEnvironment.make()
        defer { env.cleanUp() }
        let model = await openEngineModel(try EngineTestSupport.fixtureURL(manifest.file), settings: env.settings)
        XCTAssertTrue(model.isReady)

        var sawIndexing = false
        var sawPartialHits = false
        var progressValues: [Double] = []
        let searchTask = Task { await model.startSearch("привет") }
        for _ in 0..<50_000 {
            if case .indexing(let progress, let hits) = model.searchState {
                sawIndexing = true
                progressValues.append(progress)
                XCTAssertGreaterThanOrEqual(progress, 0)
                XCTAssertLessThanOrEqual(progress, 1)
                if !hits.isEmpty && progress < 1 {
                    sawPartialHits = true
                }
            }
            if case .finished = model.searchState { break }
            if !model.isSearchIndexing && model.searchState != .idle {
                if case .indexing = model.searchState {} else { break }
            }
            await Task.yield()
        }
        await searchTask.value
        XCTAssertTrue(sawIndexing, "never observed the indexing state")
        XCTAssertTrue(sawPartialHits, "never observed partial hits while indexing")
        XCTAssertFalse(progressValues.isEmpty)
        guard case .finished(let allHits) = model.searchState else {
            XCTFail("search should finish, got \(model.searchState)")
            return
        }
        XCTAssertFalse(allHits.isEmpty)

        // A new query supersedes the running one; stale hits from the older query never leak.
        model.clearSearch()
        let oldQuery = Task { await model.startSearch("windows") }
        await waitForMainActorCondition("old query active") {
            model.isSearchActive && model.searchQuery == "windows"
        }
        await model.startSearch("привет")
        await oldQuery.value
        XCTAssertEqual(model.searchQuery, "привет")
        guard case .finished(let newHits) = model.searchState else {
            XCTFail("new query should finish, got \(model.searchState)")
            return
        }
        XCTAssertFalse(newHits.isEmpty)
        XCTAssertTrue(newHits.allSatisfy { $0.matchedText.lowercased() == "привет" })

        // Cancellation keeps partial hits and stops indexing; a later search resumes and finishes.
        model.clearSearch()
        let cancellable = Task { await model.startSearch("windows") }
        await waitForMainActorCondition("cancellable query started indexing") {
            model.isSearchActive && model.isSearchIndexing
        }
        model.cancelSearch()
        await cancellable.value
        guard case .cancelled(let partial) = model.searchState else {
            XCTFail("cancel should publish cancelled, got \(model.searchState)")
            return
        }
        XCTAssertFalse(model.isSearchIndexing)
        XCTAssertEqual(model.searchHits, partial)
        XCTAssertFalse(model.isSearchActive)

        await model.startSearch("windows")
        guard case .finished(let resumed) = model.searchState else {
            XCTFail("search after cancel should finish")
            return
        }
        XCTAssertTrue(resumed.contains(where: { $0.target == "/windows-1251.html" }))
        XCTAssertTrue(resumed.allSatisfy { $0.title.lowercased().contains("windows") || $0.snippet.lowercased().contains("windows") })
        await model.close()
    }

    func testEncodingChangeInvalidatesAndRebuildsSearchResults() async throws {
        let manifest = try EngineTestSupport.fixture(id: "legacy-entities")
        let env = EngineTestEnvironment.make()
        defer { env.cleanUp() }
        let model = await openEngineModel(try EngineTestSupport.fixtureURL(manifest.file), settings: env.settings)
        XCTAssertTrue(model.isReady, "load failed: \(String(describing: model.loadError))")
        XCTAssertEqual(model.currentPageTitle, "Введение")

        // Force a wrong manual Document encoding: the manual choice must win over the
        // correct Windows-1251 declaration and garble the decoded page.
        await model.setDocumentEncoding(.windows1252)
        XCTAssertEqual(model.currentPageActualEncoding, .windows1252)
        let garbledTitle = model.currentPageTitle
        XCTAssertNotEqual(garbledTitle, "Введение")

        await model.startSearch(garbledTitle)
        guard case .finished(let garbledHits) = model.searchState else {
            XCTFail("garbled search should finish, got \(model.searchState)")
            await model.close()
            return
        }
        XCTAssertTrue(garbledHits.contains(where: { $0.target == "/intro.html" }),
                      "expected mojibake title hit before the override")

        // Activating the correct override discards the old index/results and restarts the
        // active query against the new decoding.
        await model.setDocumentEncoding(.windows1251)
        XCTAssertEqual(model.searchQuery, garbledTitle)
        XCTAssertFalse(model.searchHits.contains(where: { $0.title == garbledTitle }),
                       "stale garbled hits survived the encoding change")
        await model.waitForSearchCompletion()
        guard case .finished(let staleHits) = model.searchState else {
            XCTFail("restarted query should finish, got \(model.searchState)")
            await model.close()
            return
        }
        XCTAssertTrue(staleHits.isEmpty, "garbled query should no longer match after decoding correctly")

        await model.startSearch("Введение")
        guard case .finished(let hits) = model.searchState else {
            XCTFail("correct search should finish")
            await model.close()
            return
        }
        XCTAssertTrue(hits.contains(where: { $0.target == "/intro.html" && $0.matchedInTitle && $0.title == "Введение" }))
        XCTAssertFalse(EngineTestSupport.containsMojibake(hits.map(\.title).joined(separator: " ")))
        await model.close()
    }

    func testSearchAndRenderingDoNotExtractBookToDisk() async throws {
        let manifest = try EngineTestSupport.fixture(id: "encodings")
        let fixtureURL = try EngineTestSupport.fixtureURL(manifest.file)
        let directory = EngineTestSupport.syntheticDirectory
        let before = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        let digestBefore = EngineTestSupport.sha256Hex(try Data(contentsOf: fixtureURL))
        let tempBefore = Set(try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path))

        let env = EngineTestEnvironment.make()
        defer { env.cleanUp() }
        let model = await openEngineModel(fixtureURL, settings: env.settings)
        XCTAssertTrue(model.isReady)
        await model.startSearch("windows-1251")
        guard case .finished(let hits) = model.searchState else {
            XCTFail("search should finish")
            return
        }
        let hit = try XCTUnwrap(hits.first)
        await model.openSearchHit(hit)
        _ = try await model.schemeResource(for: try XCTUnwrap(model.renderRequest).url)
        await model.close()

        let after = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        XCTAssertEqual(before, after, "engine wrote files into the fixture directory")
        XCTAssertEqual(EngineTestSupport.sha256Hex(try Data(contentsOf: fixtureURL)), digestBefore, "source archive was modified")
        let tempAfter = Set(try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path))
        XCTAssertTrue(tempAfter.subtracting(tempBefore).allSatisfy { !$0.contains("chim") || !$0.contains("encodings") },
                      "engine extracted book content into the temporary directory")
    }
}
