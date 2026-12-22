import XCTest
@testable import Chim

final class URLResolverTests: XCTestCase {
    // MARK: - Fixtures

    private let documentID = "doc-1"

    private let standardMembers = [
        "/index.html",
        "/other.html",
        "/dir/",
        "/dir/Page.html",
        "/dir/other.html",
        "/dir/Sub Page.html",
        "/dir/images/pic.png",
        "/styles/main.css",
        "/styles/other.css",
        "/Привет мир.html",
        "/a#b?c.html",
        "/100%.html",
        "/a%20b.html",
        "/Ambiguous.html",
        "/ambiguous.html"
    ]

    private func makeResolver(
        documentID: String = "doc-1",
        archiveFileName: String = "Book.chm",
        members: [String]? = nil,
        defaultTopic: String? = "index.html"
    ) -> CHMURLResolver {
        CHMURLResolver(
            documentID: documentID,
            archiveFileName: archiveFileName,
            members: members ?? standardMembers,
            defaultTopic: defaultTopic
        )
    }

    private func url(_ string: String, file: StaticString = #filePath, line: UInt = #line) -> URL {
        guard let url = URL(string: string) else {
            XCTFail("Could not build URL from \(string)", file: file, line: line)
            return URL(string: "chim://invalid/")!
        }
        return url
    }

    private func assertMember(
        _ destination: CHMDestination,
        member: String,
        fragment: String? = nil,
        query: String? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(
            destination,
            .member(CHMMemberReference(member: member, fragment: fragment, query: query)),
            file: file,
            line: line
        )
    }

    // MARK: - Document identity and URL construction

    func testGeneratedDocumentIDIsLowercaseAndURLHostSafe() {
        let id = CHMURLResolver.makeDocumentID()
        XCTAssertEqual(id, id.lowercased())
        XCTAssertEqual(UUID(uuidString: id)?.uuidString.lowercased(), id)
        XCTAssertFalse(id.isEmpty)

        let resolver = makeResolver(documentID: id)
        XCTAssertEqual(resolver.url(forMember: "index.html")?.host, id)
        XCTAssertEqual(resolver.url(forMember: "index.html")?.scheme, "chim")
    }

    func testResolverStoresCanonicalMembersAndNormalizesTheirSeparators() {
        let resolver = CHMURLResolver(
            documentID: documentID,
            archiveFileName: #"C:\Books\Book.chm"#,
            members: [#"dir\Page.html"#, "/index.html", "index.html", "/dir/Page.html"],
            defaultTopic: "index.html"
        )
        XCTAssertEqual(resolver.archiveFileName, "Book.chm")
        XCTAssertEqual(resolver.members, ["/dir/Page.html", "/index.html"])
        XCTAssertEqual(resolver.defaultTopic, "/index.html")
    }

    func testDocumentIDComparisonIsCaseInsensitiveAndBuilderLowercasesHost() {
        let resolver = makeResolver(documentID: "DOC-1")
        let built = resolver.url(forMember: "index.html")
        XCTAssertEqual(built?.absoluteString, "chim://doc-1/index.html")
        XCTAssertEqual(resolver.memberPath(forRequestURL: url("chim://doc-1/dir/Page.html")), "/dir/Page.html")
        XCTAssertEqual(resolver.memberPath(forRequestURL: url("chim://DOC-1/dir/Page.html")), "/dir/Page.html")
    }

    func testInvalidOrEmptyDocumentIDProducesNoURL() {
        for badID in ["", "bad host", "bad/host", "host:80", "user@host", "host?x"] {
            let resolver = makeResolver(documentID: badID)
            XCTAssertNil(resolver.url(forMember: "index.html"), "documentID \(badID)")
        }
        let empty = makeResolver(documentID: "")
        XCTAssertEqual(empty.resolveRequestURL(url("chim://doc-1/index.html")), .blocked(.wrongHost))
    }

    func testURLBuilderUsesCanonicalMemberAndEncodesPath() {
        let resolver = makeResolver()
        XCTAssertEqual(resolver.url(forMember: "dir/Page.html")?.absoluteString, "chim://doc-1/dir/Page.html")
        XCTAssertEqual(resolver.url(forMember: "/dir/Page.html")?.absoluteString, "chim://doc-1/dir/Page.html")
        XCTAssertEqual(resolver.url(forMember: #"dir\Page.html"#)?.absoluteString, "chim://doc-1/dir/Page.html")
        // Case-insensitive lookup returns the archive's canonical spelling.
        XCTAssertEqual(resolver.url(forMember: "DIR/PAGE.HTML")?.absoluteString, "chim://doc-1/dir/Page.html")
        XCTAssertEqual(
            resolver.url(forMember: "/dir/Sub Page.html")?.absoluteString,
            "chim://doc-1/dir/Sub%20Page.html"
        )
        XCTAssertEqual(
            resolver.url(forMember: "Привет мир.html")?.absoluteString,
            "chim://doc-1/%D0%9F%D1%80%D0%B8%D0%B2%D0%B5%D1%82%20%D0%BC%D0%B8%D1%80.html"
        )
        let tricky = resolver.url(forMember: "/a#b?c.html")
        XCTAssertEqual(tricky?.absoluteString, "chim://doc-1/a%23b%3Fc.html")
        XCTAssertEqual(tricky.flatMap { resolver.memberPath(forRequestURL: $0) }, "/a#b?c.html")
    }

    func testURLBuilderRejectsUnknownAmbiguousAndUnsafeMembers() {
        let resolver = makeResolver()
        XCTAssertNil(resolver.url(forMember: "missing.html"))
        XCTAssertNil(resolver.url(forMember: "index.html\n"))
        XCTAssertNil(resolver.url(forMember: "index.html", fragment: "bad\nfrag"))
        XCTAssertNil(resolver.url(forMember: "index.html", query: "a=\u{0000}"))

        let ambiguous = CHMURLResolver(
            documentID: documentID,
            archiveFileName: "Book.chm",
            members: ["/Ambiguous.html", "/ambiguous.html"]
        )
        XCTAssertNil(ambiguous.url(forMember: "AMBIGUOUS.HTML"))
        XCTAssertEqual(ambiguous.url(forMember: "ambiguous.html")?.absoluteString, "chim://doc-1/ambiguous.html")
    }

    func testURLBuilderRoundTripsLiteralPercentNames() {
        let resolver = makeResolver()
        let literalPercent = resolver.url(forMember: "/100%.html")
        XCTAssertEqual(literalPercent?.absoluteString, "chim://doc-1/100%25.html")
        XCTAssertEqual(literalPercent.flatMap { resolver.memberPath(forRequestURL: $0) }, "/100%.html")

        let literalEscape = resolver.url(forMember: "/a%20b.html")
        XCTAssertEqual(literalEscape?.absoluteString, "chim://doc-1/a%2520b.html")
        XCTAssertEqual(literalEscape.flatMap { resolver.memberPath(forRequestURL: $0) }, "/a%20b.html")

        // One decode layer only: a%2520b.html means the literal member name a%20b.html.
        assertMember(
            resolver.resolve(href: "a%2520b.html", from: "/"),
            member: "/a%20b.html"
        )
        assertMember(resolver.resolve(href: "100%25.html", from: "/"), member: "/100%.html")
    }

    func testURLBuilderRoundTripsFragmentAndQuery() {
        let resolver = makeResolver()
        guard let built = resolver.url(
            forMember: "/dir/Page.html",
            fragment: "sec 1&x",
            query: "a=1&b=hello world"
        ) else {
            return XCTFail("Expected a URL")
        }
        XCTAssertEqual(built.scheme, "chim")
        XCTAssertEqual(built.host, "doc-1")
        assertMember(
            resolver.resolve(href: built.absoluteString, from: "/"),
            member: "/dir/Page.html",
            fragment: "sec 1&x",
            query: "a=1&b=hello world"
        )

        let unicode = resolver.url(forMember: "/dir/Page.html", fragment: "Введение")
        XCTAssertEqual(
            unicode?.absoluteString,
            "chim://doc-1/dir/Page.html#%D0%92%D0%B2%D0%B5%D0%B4%D0%B5%D0%BD%D0%B8%D0%B5"
        )
        assertMember(
            resolver.resolve(href: unicode?.absoluteString ?? "", from: "/"),
            member: "/dir/Page.html",
            fragment: "Введение"
        )
    }

    // MARK: - Default topic and root handling

    func testRootResolvesToDefaultTopic() {
        let resolver = makeResolver(defaultTopic: "INDEX.HTML")
        XCTAssertEqual(resolver.defaultTopic, "/index.html")
        XCTAssertEqual(resolver.url(forMember: "/")?.absoluteString, "chim://doc-1/index.html")
        XCTAssertEqual(resolver.url(forMember: "")?.absoluteString, "chim://doc-1/index.html")
        XCTAssertEqual(resolver.memberPath(forRequestURL: url("chim://doc-1/")), "/index.html")
        XCTAssertEqual(resolver.memberPath(forRequestURL: url("chim://doc-1")), "/index.html")
        XCTAssertEqual(resolver.resolveRequestURL(url("chim://doc-1/")), .member("/index.html"))
        XCTAssertEqual(resolver.resolveRequestURL(url("chim://doc-1")), .member("/index.html"))
        assertMember(resolver.resolve(href: "/", from: "/dir/Page.html"), member: "/index.html")
        assertMember(resolver.resolve(href: "..", from: "/dir/Page.html"), member: "/index.html")
        assertMember(resolver.resolve(href: "../", from: "/dir/Page.html"), member: "/index.html")
    }

    func testMissingOrAmbiguousDefaultTopicLeavesRootUnmapped() {
        for defaultTopic in [nil, "missing.html", "AMBIGUOUS.html"] as [String?] {
            let resolver = CHMURLResolver(
                documentID: documentID,
                archiveFileName: "Book.chm",
                members: ["/index.html", "/Ambiguous.html", "/ambiguous.html"],
                defaultTopic: defaultTopic
            )
            XCTAssertNil(resolver.defaultTopic, "\(String(describing: defaultTopic))")
            XCTAssertNil(resolver.url(forMember: "/"))
            XCTAssertEqual(resolver.resolveRequestURL(url("chim://doc-1/")), .blocked(.noDefaultTopic))
            XCTAssertEqual(resolver.resolveRequestURL(url("chim://doc-1")), .blocked(.noDefaultTopic))
            XCTAssertEqual(resolver.resolve(href: "/", from: "/index.html"), .blocked(.noDefaultTopic))
            XCTAssertNil(resolver.memberPath(forRequestURL: url("chim://doc-1/")))
        }
    }

    // MARK: - Request URL mapping

    func testRequestURLMapsExistingMembers() {
        let resolver = makeResolver()
        XCTAssertEqual(resolver.resolveRequestURL(url("chim://doc-1/index.html")), .member("/index.html"))
        XCTAssertEqual(resolver.memberPath(forRequestURL: url("chim://doc-1/dir/Page.html")), "/dir/Page.html")
        // Exact path wins even when a case-insensitive twin exists.
        let twins = CHMURLResolver(
            documentID: documentID,
            archiveFileName: "Book.chm",
            members: ["/Ambiguous.html", "/ambiguous.html"]
        )
        XCTAssertEqual(twins.resolveRequestURL(url("chim://doc-1/ambiguous.html")), .member("/ambiguous.html"))
        XCTAssertEqual(twins.resolveRequestURL(url("chim://doc-1/Ambiguous.html")), .member("/Ambiguous.html"))
        XCTAssertEqual(
            twins.resolveRequestURL(url("chim://doc-1/AMBIGUOUS.HTML")),
            .blocked(.ambiguousMember("/AMBIGUOUS.HTML", candidates: ["/Ambiguous.html", "/ambiguous.html"]))
        )
    }

    func testRequestURLUsesUniqueCaseInsensitiveMatch() {
        let resolver = makeResolver()
        XCTAssertEqual(resolver.memberPath(forRequestURL: url("chim://doc-1/DIR/PAGE.HTML")), "/dir/Page.html")
        XCTAssertEqual(resolver.memberPath(forRequestURL: url("chim://doc-1/dir/page.html")), "/dir/Page.html")
        XCTAssertEqual(
            resolver.memberPath(forRequestURL: url("chim://doc-1/%D0%BF%D1%80%D0%B8%D0%B2%D0%B5%D1%82%20%D0%9C%D0%98%D0%A0.html")),
            "/Привет мир.html"
        )
    }

    func testRequestURLDecodesSpacesAndIgnoresQueryAndFragment() {
        let resolver = makeResolver()
        XCTAssertEqual(resolver.memberPath(forRequestURL: url("chim://doc-1/dir/Sub%20Page.html")), "/dir/Sub Page.html")
        XCTAssertEqual(
            resolver.memberPath(forRequestURL: url("chim://doc-1/dir/Sub%20Page.html?g=42&x=1#section")),
            "/dir/Sub Page.html"
        )
        XCTAssertEqual(resolver.memberPath(forRequestURL: url("chim://doc-1/a%23b%3Fc.html?x=1")), "/a#b?c.html")
    }

    func testRequestURLNormalizesDotSegments() {
        let resolver = makeResolver()
        XCTAssertEqual(resolver.memberPath(forRequestURL: url("chim://doc-1/dir/../dir/Page.html")), "/dir/Page.html")
        XCTAssertEqual(resolver.memberPath(forRequestURL: url("chim://doc-1/./dir/./Page.html")), "/dir/Page.html")
        XCTAssertEqual(resolver.memberPath(forRequestURL: url("chim://doc-1/dir/%2e%2e/styles/main.css")), "/styles/main.css")
        XCTAssertEqual(resolver.memberPath(forRequestURL: url("chim://doc-1/dir/Page.html/..")), "/dir/")
        XCTAssertEqual(
            resolver.resolveRequestURL(url("chim://doc-1/%2e%2e/%2e%2e/etc/passwd")),
            .blocked(.traversalAboveRoot)
        )
        XCTAssertEqual(
            resolver.resolveRequestURL(url("chim://doc-1/../index.html")),
            .blocked(.traversalAboveRoot)
        )
    }

    func testRequestURLRejectsTraversalAndEncodedSeparators() {
        let resolver = makeResolver()
        for raw in [
            "chim://doc-1/dir%2FPage.html",
            "chim://doc-1/dir%5CPage.html",
            "chim://doc-1/..%2F..%2Fetc%2Fpasswd",
            "chim://doc-1/dir/%2e%2e%2fstyles/main.css"
        ] {
            XCTAssertEqual(resolver.resolveRequestURL(url(raw)), .blocked(.encodedSeparator), raw)
            XCTAssertNil(resolver.memberPath(forRequestURL: url(raw)), raw)
        }
        // Raw backslashes are never accepted in a request URL path.
        XCTAssertEqual(resolver.resolveRequestURL(url(#"chim://doc-1/dir\Page.html"#)), .blocked(.encodedSeparator))
    }

    func testRequestURLRejectsEncodedControlCharacters() {
        let resolver = makeResolver()
        for raw in ["chim://doc-1/index%00.html", "chim://doc-1/index%0a.html", "chim://doc-1/dir%5C%0d%0aPage.html"] {
            let result = resolver.resolveRequestURL(url(raw))
            guard case .blocked(let reason) = result else {
                return XCTFail("Expected blocked for \(raw), got \(result)")
            }
            XCTAssertTrue(
                reason == .controlCharacter || reason == .encodedSeparator,
                "Unexpected reason \(reason) for \(raw)"
            )
            XCTAssertNil(resolver.memberPath(forRequestURL: url(raw)))
        }
    }

    func testRequestURLDistinguishesMissingFromBlocked() {
        let resolver = makeResolver()
        XCTAssertEqual(resolver.resolveRequestURL(url("chim://doc-1/missing.html?g=3")), .missing("/missing.html"))
        XCTAssertEqual(resolver.resolveRequestURL(url("chim://doc-1/dir/missing.html")), .missing("/dir/missing.html"))
        XCTAssertNil(resolver.memberPath(forRequestURL: url("chim://doc-1/missing.html")))
        // A raw dot segment that stays inside the root is just a missing member path.
        XCTAssertEqual(resolver.resolveRequestURL(url("chim://doc-1/dir/../nope.html")), .missing("/nope.html"))
    }

    func testRequestURLRejectsWrongSchemeHostUserInfoAndPort() {
        let resolver = makeResolver()
        XCTAssertEqual(
            resolver.resolveRequestURL(url("https://doc-1/index.html")),
            .blocked(.unsupportedScheme("https"))
        )
        XCTAssertEqual(
            resolver.resolveRequestURL(url("file:///etc/passwd")),
            .blocked(.unsupportedScheme("file"))
        )
        XCTAssertEqual(
            resolver.resolveRequestURL(URL(fileURLWithPath: "/etc/passwd")),
            .blocked(.unsupportedScheme("file"))
        )
        XCTAssertEqual(
            resolver.resolveRequestURL(url("chim://doc-2/index.html")),
            .blocked(.wrongHost)
        )
        XCTAssertEqual(
            resolver.resolveRequestURL(url("chim:///index.html")),
            .blocked(.wrongHost)
        )
        XCTAssertEqual(
            resolver.resolveRequestURL(url("chim://doc-1./index.html")),
            .blocked(.wrongHost)
        )
        XCTAssertEqual(
            resolver.resolveRequestURL(url("chim://user@doc-1/index.html")),
            .blocked(.userInfoOrPortNotAllowed)
        )
        XCTAssertEqual(
            resolver.resolveRequestURL(url("chim://user:pass@doc-1/index.html")),
            .blocked(.userInfoOrPortNotAllowed)
        )
        XCTAssertEqual(
            resolver.resolveRequestURL(url("chim://doc-1:8080/index.html")),
            .blocked(.userInfoOrPortNotAllowed)
        )
        XCTAssertEqual(
            resolver.resolveRequestURL(url("http://doc-1/index.html")),
            .blocked(.unsupportedScheme("http"))
        )
    }

    // MARK: - Relative href resolution

    func testRelativeHrefsResolveAgainstCurrentMemberDirectory() {
        let resolver = makeResolver()
        assertMember(resolver.resolve(href: "other.html", from: "/dir/Page.html"), member: "/dir/other.html")
        assertMember(resolver.resolve(href: "./other.html", from: "/dir/Page.html"), member: "/dir/other.html")
        assertMember(resolver.resolve(href: "../other.html", from: "/dir/Page.html"), member: "/other.html")
        assertMember(resolver.resolve(href: "../index.html", from: "/dir/Page.html"), member: "/index.html")
        XCTAssertEqual(
            resolver.resolve(href: "../../index.html", from: "/dir/Page.html"),
            .blocked(.traversalAboveRoot)
        )
        assertMember(resolver.resolve(href: "/dir/Sub%20Page.html", from: "/styles/main.css"), member: "/dir/Sub Page.html")
        assertMember(resolver.resolve(href: "main.css", from: "/styles/other.css"), member: "/styles/main.css")
        assertMember(resolver.resolve(href: "sub/../other.html", from: "/dir/Page.html"), member: "/dir/other.html")
        assertMember(resolver.resolve(href: "  other.html  ", from: "/dir/Page.html"), member: "/dir/other.html")
        assertMember(resolver.resolve(href: "images/pic.png", from: "/dir/Page.html"), member: "/dir/images/pic.png")
        assertMember(resolver.resolve(href: "Sub%20Page.html", from: "/dir/Page.html"), member: "/dir/Sub Page.html")
        assertMember(resolver.resolve(href: "Привет%20мир.html", from: "/"), member: "/Привет мир.html")
    }

    func testRelativeResolutionNormalizesRawBackslashesAsSeparators() {
        let resolver = makeResolver()
        assertMember(resolver.resolve(href: #"images\pic.png"#, from: "/dir/Page.html"), member: "/dir/images/pic.png")
        assertMember(resolver.resolve(href: #"..\other.html"#, from: "/dir/Page.html"), member: "/other.html")
        assertMember(resolver.resolve(href: #"..\styles\main.css"#, from: "/dir/Page.html"), member: "/styles/main.css")
        assertMember(resolver.resolve(href: #"\index.html"#, from: "/dir/Page.html"), member: "/index.html")
        assertMember(resolver.resolve(href: #"..\styles\main.css?x=1#top"#, from: "/dir/Page.html"), member: "/styles/main.css", fragment: "top", query: "x=1")
    }

    func testEncodedDotsAreResolvedThenTraversalIsRejected() {
        let resolver = makeResolver()
        assertMember(resolver.resolve(href: "%2e%2e/styles/main.css", from: "/dir/Page.html"), member: "/styles/main.css")
        assertMember(resolver.resolve(href: "%2E%2E/other.html", from: "/dir/Page.html"), member: "/other.html")
        assertMember(resolver.resolve(href: "%2e/other.html", from: "/dir/Page.html"), member: "/dir/other.html")
        XCTAssertEqual(
            resolver.resolve(href: "%2e%2e/%2e%2e/index.html", from: "/dir/Page.html"),
            .blocked(.traversalAboveRoot)
        )
        XCTAssertEqual(
            resolver.resolve(href: "../../../etc/passwd", from: "/dir/Page.html"),
            .blocked(.traversalAboveRoot)
        )
        XCTAssertEqual(resolver.resolve(href: "/../index.html", from: "/dir/Page.html"), .blocked(.traversalAboveRoot))
        XCTAssertEqual(resolver.resolve(href: ".../index.html", from: "/"), .blocked(.memberNotFound("/.../index.html")))
    }

    func testEncodedSeparatorsInHrefsAreRejected() {
        let resolver = makeResolver()
        for href in ["..%2fother.html", "images%2Fpic.png", "..%2F..%2Fetc%2Fpasswd", "images%5Cpic.png", "%2e%2e%5cstyles%5cmain.css"] {
            XCTAssertEqual(resolver.resolve(href: href, from: "/dir/Page.html"), .blocked(.encodedSeparator), href)
        }
    }

    func testControlCharactersAndMalformedEscapesAreRejected() {
        let resolver = makeResolver()
        XCTAssertEqual(resolver.resolve(href: "other\u{0000}.html", from: "/dir/Page.html"), .blocked(.controlCharacter))
        XCTAssertEqual(resolver.resolve(href: "other%00.html", from: "/dir/Page.html"), .blocked(.controlCharacter))
        XCTAssertEqual(resolver.resolve(href: "other%0a.html", from: "/dir/Page.html"), .blocked(.controlCharacter))
        XCTAssertEqual(resolver.resolve(href: "other%0d%0aX", from: "/dir/Page.html"), .blocked(.controlCharacter))
        XCTAssertEqual(resolver.resolve(href: "other%zz.html", from: "/dir/Page.html"), .blocked(.invalidPercentEscape))
        XCTAssertEqual(resolver.resolve(href: "other%.html", from: "/dir/Page.html"), .blocked(.invalidPercentEscape))
        XCTAssertEqual(resolver.resolve(href: "other%2.html", from: "/dir/Page.html"), .blocked(.invalidPercentEscape))
        XCTAssertEqual(resolver.resolve(href: "other%FF.html", from: "/dir/Page.html"), .blocked(.invalidUTF8))
        XCTAssertEqual(resolver.resolve(href: "%C3%28.html", from: "/dir/Page.html"), .blocked(.invalidUTF8))
        XCTAssertEqual(resolver.resolve(href: "http://example.com/\nX", from: "/dir/Page.html"), .blocked(.controlCharacter))
    }

    func testMissingAndAmbiguousHrefTargets() {
        let resolver = makeResolver()
        XCTAssertEqual(resolver.resolve(href: "nope.html", from: "/dir/Page.html"), .blocked(.memberNotFound("/dir/nope.html")))
        XCTAssertEqual(resolver.resolve(href: "/nope.html", from: "/dir/Page.html"), .blocked(.memberNotFound("/nope.html")))

        let twins = CHMURLResolver(
            documentID: documentID,
            archiveFileName: "Book.chm",
            members: ["/dir/Page.html", "/dir/page.html", "/index.html"],
            defaultTopic: "index.html"
        )
        // Exact request picks the exact twin.
        assertMember(twins.resolve(href: "page.html", from: "/dir/other.html"), member: "/dir/page.html")
        assertMember(twins.resolve(href: "Page.html", from: "/dir/other.html"), member: "/dir/Page.html")
        // No exact twin and two case-insensitive matches: ambiguous, rejected.
        XCTAssertEqual(
            twins.resolve(href: "PAGE.HTML", from: "/dir/other.html"),
            .blocked(.ambiguousMember("/dir/PAGE.HTML", candidates: ["/dir/Page.html", "/dir/page.html"]))
        )
        XCTAssertEqual(
            twins.resolve(href: "page.html", from: "/dir/Page.html"),
            .member(CHMMemberReference(member: "/dir/page.html"))
        )
    }

    func testCaseInsensitiveRelativeLookupCanonicalizesMember() {
        let resolver = makeResolver()
        // Candidate /dir/page.html has no exact member; unique CI match is /dir/Page.html.
        assertMember(resolver.resolve(href: "page.html", from: "/dir/other.html"), member: "/dir/Page.html")
        assertMember(resolver.resolve(href: "PAGE.HTML", from: "/dir/other.html"), member: "/dir/Page.html")
        assertMember(resolver.resolve(href: "OTHER.html", from: "/dir/Page.html"), member: "/dir/other.html")
        assertMember(resolver.resolve(href: "INDEX.HTML", from: "/"), member: "/index.html")
    }

    func testDotOnlyHrefsResolveToDirectoryCandidates() {
        let resolver = makeResolver()
        assertMember(resolver.resolve(href: ".", from: "/dir/Page.html"), member: "/dir/")
        assertMember(resolver.resolve(href: "./", from: "/dir/Page.html"), member: "/dir/")
        assertMember(resolver.resolve(href: "..", from: "/dir/subdir/missing.html"), member: "/dir/")
        XCTAssertEqual(resolver.resolve(href: "../..", from: "/dir/Page.html"), .blocked(.traversalAboveRoot))
        XCTAssertEqual(resolver.resolve(href: ".", from: "/index.html"), .member(CHMMemberReference(member: "/index.html")))
        XCTAssertEqual(resolver.resolve(href: "/dir/", from: "/index.html"), .member(CHMMemberReference(member: "/dir/")))
    }

    // MARK: - Anchors and queries

    func testFragmentOnlyQueryOnlyAndEmptyHrefsStayOnCurrentMember() {
        let resolver = makeResolver()
        assertMember(resolver.resolve(href: "#section", from: "/dir/Page.html"), member: "/dir/Page.html", fragment: "section")
        assertMember(resolver.resolve(href: "", from: "/dir/Page.html"), member: "/dir/Page.html")
        assertMember(resolver.resolve(href: "   ", from: "/dir/Page.html"), member: "/dir/Page.html")
        assertMember(resolver.resolve(href: "?x=1&y=two", from: "/dir/Page.html"), member: "/dir/Page.html", query: "x=1&y=two")
        assertMember(resolver.resolve(href: "?x=1#frag", from: "/dir/Page.html"), member: "/dir/Page.html", fragment: "frag", query: "x=1")
        assertMember(resolver.resolve(href: "other.html?q=1#frag?still", from: "/dir/Page.html"), member: "/dir/other.html", fragment: "frag?still", query: "q=1")
        assertMember(resolver.resolve(href: "other.html?", from: "/dir/Page.html"), member: "/dir/other.html", query: "")
        assertMember(resolver.resolve(href: "other.html#", from: "/dir/Page.html"), member: "/dir/other.html", fragment: "")
    }

    func testFragmentsAndQueriesArePercentDecoded() {
        let resolver = makeResolver()
        assertMember(
            resolver.resolve(href: "#%D0%92%D0%B2%D0%B5%D0%B4%D0%B5%D0%BD%D0%B8%D0%B5", from: "/dir/Page.html"),
            member: "/dir/Page.html",
            fragment: "Введение"
        )
        assertMember(
            resolver.resolve(href: "#first%20heading", from: "/dir/Page.html"),
            member: "/dir/Page.html",
            fragment: "first heading"
        )
        assertMember(
            resolver.resolve(href: "other.html?x=%20&y=%D0%AF#a%23b", from: "/dir/Page.html"),
            member: "/dir/other.html",
            fragment: "a#b",
            query: "x= &y=Я"
        )
        // "+" is not a space in a URL query.
        assertMember(resolver.resolve(href: "?q=a+b", from: "/dir/Page.html"), member: "/dir/Page.html", query: "q=a+b")
        // Raw Unicode and raw spaces in fragments are accepted and re-encoded by the builder.
        assertMember(resolver.resolve(href: "#Введение", from: "/dir/Page.html"), member: "/dir/Page.html", fragment: "Введение")
        let rebuilt = resolver.url(forMember: "/dir/Page.html", fragment: "a#b c")
        XCTAssertEqual(rebuilt?.absoluteString, "chim://doc-1/dir/Page.html#a%23b%20c")
    }

    func testFragmentAndQueryMalformedEncodingsAreRejected() {
        let resolver = makeResolver()
        XCTAssertEqual(resolver.resolve(href: "#%zz", from: "/dir/Page.html"), .blocked(.invalidPercentEscape))
        XCTAssertEqual(resolver.resolve(href: "?x=%zz", from: "/dir/Page.html"), .blocked(.invalidPercentEscape))
        XCTAssertEqual(resolver.resolve(href: "#%FF", from: "/dir/Page.html"), .blocked(.invalidUTF8))
        XCTAssertEqual(resolver.resolve(href: "?x=%FF", from: "/dir/Page.html"), .blocked(.invalidUTF8))
        XCTAssertEqual(resolver.resolve(href: "#%00", from: "/dir/Page.html"), .blocked(.controlCharacter))
        XCTAssertEqual(resolver.resolve(href: "?x=%0d%0a", from: "/dir/Page.html"), .blocked(.controlCharacter))
        XCTAssertEqual(resolver.resolve(href: "other.html#a%2Fb", from: "/dir/Page.html"), .member(CHMMemberReference(member: "/dir/other.html", fragment: "a/b")))
    }

    func testSameDocumentAnchorFromUnknownCurrentMemberIsRejected() {
        let resolver = makeResolver()
        XCTAssertEqual(resolver.resolve(href: "#frag", from: "/nope.html"), .blocked(.memberNotFound("/nope.html")))
        XCTAssertEqual(resolver.resolve(href: "?x=1", from: "/nope.html"), .blocked(.memberNotFound("/nope.html")))
        // The current member is canonicalized case-insensitively for anchors.
        assertMember(resolver.resolve(href: "#frag", from: "/dir/page.html"), member: "/dir/Page.html", fragment: "frag")
    }

    // MARK: - External links and blocked schemes

    func testDeliberateHttpAndHttpsLinksBecomeExternalURLs() {
        let resolver = makeResolver()
        let http = "http://example.com/a?b=1#c"
        XCTAssertEqual(resolver.resolve(href: http, from: "/dir/Page.html"), .external(URL(string: http)!))
        let https = "https://example.com/"
        XCTAssertEqual(resolver.resolve(href: https, from: "/dir/Page.html"), .external(URL(string: https)!))
        let upper = "HTTP://EXAMPLE.COM/x"
        guard case .external(let url) = resolver.resolve(href: upper, from: "/dir/Page.html") else {
            return XCTFail("Expected external URL")
        }
        XCTAssertEqual(url.scheme?.lowercased(), "http")
        XCTAssertEqual(url.host?.lowercased(), "example.com")
        // Leading/trailing whitespace around a deliberate link is trimmed.
        XCTAssertEqual(resolver.resolve(href: "  https://example.com/x \n", from: "/dir/Page.html"), .external(URL(string: "https://example.com/x")!))
    }

    func testMalformedHttpLinksAreBlocked() {
        let resolver = makeResolver()
        for href in ["http://", "https:///path", "http:example.com", "https://?x=1"] {
            XCTAssertEqual(resolver.resolve(href: href, from: "/dir/Page.html"), .blocked(.invalidExternalURL), href)
        }
    }

    func testUnsupportedSchemesAreBlockedNotOpened() {
        let resolver = makeResolver()
        let cases: [(String, String)] = [
            ("javascript:alert(1)", "javascript"),
            ("JaVaScRiPt:alert(1)", "javascript"),
            ("data:text/html,<h1>hi</h1>", "data"),
            ("file:///etc/passwd", "file"),
            ("file://localhost/etc/passwd", "file"),
            ("mailto:user@example.com", "mailto"),
            ("ftp://example.com/archive.chm", "ftp"),
            ("blob:https://example.com/123", "blob"),
            ("vbscript:msgbox(1)", "vbscript"),
            ("ms-help://example/book.htm", "ms-help"),
            ("ms-itsx:Book.chm::/index.html", "ms-itsx"),
            ("chrome://settings", "chrome"),
            ("about:blank", "about"),
            ("tel:+123", "tel")
        ]
        for (href, scheme) in cases {
            XCTAssertEqual(
                resolver.resolve(href: href, from: "/dir/Page.html"),
                .blocked(.unsupportedScheme(scheme)),
                href
            )
        }
        XCTAssertEqual(resolver.resolve(href: "  javascript:alert(1) ", from: "/dir/Page.html"), .blocked(.unsupportedScheme("javascript")))
    }

    func testWindowsDrivePathsAreBlockedAsSchemesNeverFilesystemPaths() {
        let resolver = makeResolver()
        XCTAssertEqual(resolver.resolve(href: #"C:\Windows\win.ini"#, from: "/dir/Page.html"), .blocked(.unsupportedScheme("c")))
        XCTAssertEqual(resolver.resolve(href: "C:/Windows/win.ini", from: "/dir/Page.html"), .blocked(.unsupportedScheme("c")))
        XCTAssertEqual(resolver.resolve(href: #"\Windows\win.ini"#, from: "/dir/Page.html"), .blocked(.memberNotFound("/Windows/win.ini")))
        XCTAssertEqual(resolver.resolve(href: "/etc/passwd", from: "/dir/Page.html"), .blocked(.memberNotFound("/etc/passwd")))
        // Even a CHM that happens to contain such a member path can only serve it through chim://.
        let withMember = makeResolver(members: ["/etc/passwd", "/index.html"])
        let destination = withMember.resolve(href: "/etc/passwd", from: "/index.html")
        assertMember(destination, member: "/etc/passwd")
        guard case let .member(ref) = destination, let built = withMember.url(forMember: ref.member) else {
            return XCTFail("Expected a chim URL")
        }
        XCTAssertEqual(built.scheme, "chim")
        XCTAssertEqual(built.host, documentID)
        XCTAssertNotEqual(built.scheme, "file")
    }

    func testProtocolRelativeAndBackslashNetworkReferencesAreBlocked() {
        let resolver = makeResolver()
        for href in ["//example.com/x", "///path", #"\\example.com\share"#, #"\\.\pipe\x"#] {
            XCTAssertEqual(resolver.resolve(href: href, from: "/dir/Page.html"), .blocked(.networkPathReference), href)
        }
    }

    // MARK: - chim:// hrefs

    func testExplicitChimHrefsAreValidated() {
        let resolver = makeResolver()
        assertMember(
            resolver.resolve(href: "chim://doc-1/dir/Page.html#frag", from: "/styles/main.css"),
            member: "/dir/Page.html",
            fragment: "frag"
        )
        assertMember(
            resolver.resolve(href: "CHIM://DOC-1/dir/Sub%20Page.html?x=1#f", from: "/"),
            member: "/dir/Sub Page.html",
            fragment: "f",
            query: "x=1"
        )
        assertMember(
            resolver.resolve(href: "chim://doc-1/dir/../dir/Page.html", from: "/"),
            member: "/dir/Page.html"
        )
        assertMember(resolver.resolve(href: "chim://doc-1/", from: "/dir/Page.html"), member: "/index.html")
        XCTAssertEqual(
            resolver.resolve(href: "chim://evil/doc-1/index.html", from: "/"),
            .blocked(.wrongHost)
        )
        XCTAssertEqual(
            resolver.resolve(href: "chim://doc-1:99/index.html", from: "/"),
            .blocked(.userInfoOrPortNotAllowed)
        )
        XCTAssertEqual(
            resolver.resolve(href: "chim://doc-1/missing.html", from: "/"),
            .blocked(.memberNotFound("/missing.html"))
        )
        XCTAssertEqual(
            resolver.resolve(href: "chim://doc-1/%2e%2e/index.html", from: "/"),
            .blocked(.traversalAboveRoot)
        )
        XCTAssertEqual(
            resolver.resolve(href: "chim://doc-1/..%2Findex.html", from: "/"),
            .blocked(.encodedSeparator)
        )
        XCTAssertEqual(
            resolver.resolve(href: "chim://doc-1/AMBIGUOUS.html", from: "/"),
            .blocked(.ambiguousMember("/AMBIGUOUS.html", candidates: ["/Ambiguous.html", "/ambiguous.html"]))
        )
    }

    // MARK: - ms-its: and mk:@MSITStore:

    private func makeArchiveResolver(defaultTopic: String? = "index.html") -> CHMURLResolver {
        CHMURLResolver(
            documentID: documentID,
            archiveFileName: "Book Name.chm",
            members: ["/index.html", "/other.html", "/dir/Page.html", "/dir/other.html"],
            defaultTopic: defaultTopic
        )
    }

    func testMsItsLinksForTheOpenArchiveResolveToMembers() {
        let resolver = makeArchiveResolver()
        assertMember(resolver.resolve(href: "ms-its:Book Name.chm::/other.html", from: "/dir/Page.html"), member: "/other.html")
        assertMember(resolver.resolve(href: "MS-ITS:book name.CHM::/dir/Page.html#frag", from: "/index.html"), member: "/dir/Page.html", fragment: "frag")
        assertMember(resolver.resolve(href: "ms-its:Book%20Name.chm::/other.html?x=1#top", from: "/"), member: "/other.html", fragment: "top", query: "x=1")
        assertMember(resolver.resolve(href: #"ms-its:C:\Help\Book Name.chm::/other.html"#, from: "/index.html"), member: "/other.html")
        assertMember(resolver.resolve(href: "ms-its:/Users/someone/books/Book Name.chm::/dir/other.html", from: "/index.html"), member: "/dir/other.html")
        assertMember(resolver.resolve(href: "ms-its:./Book%20Name.chm::other.html", from: "/index.html"), member: "/other.html")
        assertMember(resolver.resolve(href: "ms-its:Book Name.chm::/other.html#", from: "/"), member: "/other.html", fragment: "")
    }

    func testMkMsItStoreLinksForTheOpenArchiveResolveToMembers() {
        let resolver = makeArchiveResolver()
        assertMember(resolver.resolve(href: #"mk:@MSITStore:C:\Help\Book Name.chm::/other.html"#, from: "/index.html"), member: "/other.html")
        assertMember(resolver.resolve(href: "mk:@MSITStore:Book%20Name.chm::/dir/Page.html#frag", from: "/"), member: "/dir/Page.html", fragment: "frag")
        assertMember(resolver.resolve(href: "MK:@msitstore:c:/help/BOOK%20NAME.CHM::other.html?q=1", from: "/"), member: "/other.html", query: "q=1")
        assertMember(resolver.resolve(href: "mk:@MSITStore:Book Name.chm::other.html", from: "/dir/Page.html"), member: "/other.html")
    }

    func testArchiveLinksToAnotherBookAreBlocked() {
        let resolver = makeArchiveResolver()
        XCTAssertEqual(
            resolver.resolve(href: "ms-its:Other.chm::/other.html", from: "/index.html"),
            .blocked(.crossBookArchive("Other.chm"))
        )
        XCTAssertEqual(
            resolver.resolve(href: "ms-its:Book Name.chm.bak::/other.html", from: "/index.html"),
            .blocked(.crossBookArchive("Book Name.chm.bak"))
        )
        XCTAssertEqual(
            resolver.resolve(href: #"mk:@MSITStore:C:\Help\Other.chm::/other.html"#, from: "/index.html"),
            .blocked(.crossBookArchive("Other.chm"))
        )
        XCTAssertEqual(
            resolver.resolve(href: "ms-its:Book.chm::/other.html", from: "/index.html"),
            .blocked(.crossBookArchive("Book.chm"))
        )
        XCTAssertEqual(
            resolver.resolve(href: "mk:@MSITStore:C:\\Help\\evil.chm::/index.html", from: "/index.html"),
            .blocked(.crossBookArchive("evil.chm"))
        )
    }

    func testArchiveLinksUseDefaultTopicForEmptyMemberPath() {
        let resolver = makeArchiveResolver()
        assertMember(resolver.resolve(href: "ms-its:Book Name.chm::", from: "/dir/Page.html"), member: "/index.html")
        assertMember(resolver.resolve(href: "ms-its:Book Name.chm::/", from: "/dir/Page.html"), member: "/index.html")
        assertMember(resolver.resolve(href: "mk:@MSITStore:Book Name.chm::/", from: "/dir/Page.html"), member: "/index.html")

        let noDefault = makeArchiveResolver(defaultTopic: nil)
        XCTAssertEqual(noDefault.resolve(href: "ms-its:Book Name.chm::", from: "/dir/Page.html"), .blocked(.noDefaultTopic))
        XCTAssertEqual(noDefault.resolve(href: "mk:@MSITStore:Book Name.chm::/", from: "/dir/Page.html"), .blocked(.noDefaultTopic))
    }

    func testMalformedArchiveLinksAreBlocked() {
        let resolver = makeArchiveResolver()
        let malformed = [
            "ms-its:Book Name.chm/other.html",
            "ms-its:",
            "ms-its:::",
            "ms-its:::/other.html",
            "mk:@MSITStore:Book Name.chm/other.html",
            "mk:@MSITStore::/other.html",
            "mk:Book Name.chm::/other.html",
            "mk:@OtherStore:Book Name.chm::/other.html"
        ]
        for href in malformed {
            XCTAssertEqual(resolver.resolve(href: href, from: "/index.html"), .blocked(.malformedArchiveLink), href)
        }
    }

    func testArchiveLinkInnerPathsAreValidatedLikeAnyArchivePath() {
        let resolver = makeArchiveResolver()
        XCTAssertEqual(
            resolver.resolve(href: "ms-its:Book Name.chm::/../other.html", from: "/index.html"),
            .blocked(.traversalAboveRoot)
        )
        XCTAssertEqual(
            resolver.resolve(href: "ms-its:Book Name.chm::/%2e%2e/other.html", from: "/index.html"),
            .blocked(.traversalAboveRoot)
        )
        XCTAssertEqual(
            resolver.resolve(href: "ms-its:Book Name.chm::/dir%2Fother.html", from: "/index.html"),
            .blocked(.encodedSeparator)
        )
        XCTAssertEqual(
            resolver.resolve(href: "ms-its:Book Name.chm::/dir%5Cother.html", from: "/index.html"),
            .blocked(.encodedSeparator)
        )
        XCTAssertEqual(
            resolver.resolve(href: "ms-its:Book Name.chm::/missing.html", from: "/index.html"),
            .blocked(.memberNotFound("/missing.html"))
        )
        assertMember(resolver.resolve(href: "ms-its:Book Name.chm::/DIR/OTHER.HTML", from: "/index.html"), member: "/dir/other.html")
        XCTAssertEqual(
            resolver.resolve(href: "ms-its:Book%zzName.chm::/other.html", from: "/index.html"),
            .blocked(.invalidPercentEscape)
        )
        XCTAssertEqual(
            resolver.resolve(href: "ms-its:Book Name.chm::/other%00.html", from: "/index.html"),
            .blocked(.controlCharacter)
        )
    }

    func testArchiveLinkMatchingNeedsANonEmptyArchiveFilename() {
        let resolver = CHMURLResolver(
            documentID: documentID,
            archiveFileName: "",
            members: ["/index.html", "/other.html"],
            defaultTopic: "index.html"
        )
        XCTAssertEqual(
            resolver.resolve(href: "ms-its:Book.chm::/other.html", from: "/index.html"),
            .blocked(.crossBookArchive("Book.chm"))
        )
    }

    // MARK: - Invariants

    func testResolvedMembersAlwaysExistAndCarryLeadingSlash() {
        let resolver = makeResolver()
        let hrefs = [
            "index.html", "other.html", "./dir/Page.html", "../other.html", "#frag", "?q=1", "/dir/",
            "ms-its:Book.chm::/other.html", "chim://doc-1/dir/Page.html#x", "missing.html", "//evil/x"
        ]
        let memberSet = Set(resolver.members)
        for href in hrefs {
            if case let .member(reference) = resolver.resolve(href: href, from: "/dir/Page.html") {
                XCTAssertTrue(reference.member.hasPrefix("/"), href)
                XCTAssertTrue(memberSet.contains(reference.member), href)
                let built = resolver.url(forMember: reference.member, fragment: reference.fragment, query: reference.query)
                XCTAssertEqual(built?.scheme, "chim", href)
                XCTAssertEqual(built?.host, documentID, href)
                if let built {
                    let mapped = resolver.memberPath(forRequestURL: built)
                    XCTAssertEqual(mapped, reference.member, href)
                }
            }
        }
    }

    func testResolverIsAValueTypeAndDeterministic() {
        let first = makeResolver()
        let second = makeResolver()
        for href in ["../other.html", "other%2F.html", "#x", "ms-its:Other.chm::/x.html", "https://example.com/"] {
            XCTAssertEqual(first.resolve(href: href, from: "/dir/Page.html"), second.resolve(href: href, from: "/dir/Page.html"))
        }
        XCTAssertEqual(first.url(forMember: "index.html"), second.url(forMember: "index.html"))
    }
}
