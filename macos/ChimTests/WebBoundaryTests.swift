import XCTest
import WebKit
@testable import Chim

// MARK: - Test doubles

/// Synchronous WKURLSchemeTask double. Only used on the main actor from these tests.
private final class FakeSchemeTask: NSObject, WKURLSchemeTask {
    let request: URLRequest
    private(set) var events: [String] = []
    private(set) var response: URLResponse?
    private(set) var data = Data()
    private(set) var failure: (any Error)?
    private(set) var finished = false

    init(url: URL) {
        self.request = URLRequest(url: url)
        super.init()
    }

    func didReceive(_ response: URLResponse) {
        events.append("response")
        self.response = response
    }

    func didReceive(_ data: Data) {
        events.append("data")
        self.data.append(data)
    }

    func didFinish() {
        events.append("finish")
        finished = true
    }

    func didFailWithError(_ error: any Error) {
        events.append("fail")
        failure = error
        finished = true
    }
}

private final class RequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [URL] = []

    func append(_ url: URL) {
        lock.lock()
        storage.append(url)
        lock.unlock()
    }

    var urls: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}

private actor StartSignal {
    private var started = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func signal() {
        started = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }

    func wait() async {
        if started { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if started {
                continuation.resume()
            } else {
                waiters.append(continuation)
            }
        }
    }

    func isSignaled() -> Bool { started }
}

private actor Gate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        opened = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }

    func wait() async {
        if opened { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if opened {
                continuation.resume()
            } else {
                waiters.append(continuation)
            }
        }
    }
}

// MARK: - MIME registry and SchemeResource

final class CHMMIMETypeTests: XCTestCase {
    func testHTMLAndCSSContentTypesCarryExplicitUTF8() {
        for path in ["/index.html", "/INDEX.HTM", "/dir/Page.html", "/x.xhtml", "/x.xht", "/page.shtml", "/topic.HTML"] {
            XCTAssertEqual(CHMMIMEType.mimeType(forMemberPath: path), "text/html", path)
            XCTAssertEqual(CHMMIMEType.contentType(forMemberPath: path), "text/html; charset=utf-8", path)
            XCTAssertTrue(CHMMIMEType.isHTML(path), path)
            XCTAssertFalse(CHMMIMEType.isCSS(path), path)
        }
        for path in ["/style.css", "/dir/Theme.CSS"] {
            XCTAssertEqual(CHMMIMEType.mimeType(forMemberPath: path), "text/css", path)
            XCTAssertEqual(CHMMIMEType.contentType(forMemberPath: path), "text/css; charset=utf-8", path)
            XCTAssertTrue(CHMMIMEType.isCSS(path), path)
            XCTAssertFalse(CHMMIMEType.isHTML(path), path)
        }
    }

    func testImageFontTextMarkupAndScriptTypes() {
        let cases: [(String, String, String)] = [
            ("/pic.png", "image/png", "image/png"),
            ("/pic.PNG", "image/png", "image/png"),
            ("/photo.jpg", "image/jpeg", "image/jpeg"),
            ("/photo.jpeg", "image/jpeg", "image/jpeg"),
            ("/anim.gif", "image/gif", "image/gif"),
            ("/bitmap.bmp", "image/bmp", "image/bmp"),
            ("/image.webp", "image/webp", "image/webp"),
            ("/favicon.ico", "image/x-icon", "image/x-icon"),
            ("/icon.svg", "image/svg+xml", "image/svg+xml"),
            ("/font.woff", "font/woff", "font/woff"),
            ("/font.woff2", "font/woff2", "font/woff2"),
            ("/font.ttf", "font/ttf", "font/ttf"),
            ("/font.otf", "font/otf", "font/otf"),
            ("/notes.txt", "text/plain", "text/plain; charset=utf-8"),
            ("/data.xml", "application/xml", "application/xml; charset=utf-8"),
            // Scripts are advertised as inert plain text, never as a script MIME type.
            ("/app.js", "text/plain", "text/plain; charset=utf-8"),
            ("/module.mjs", "text/plain", "text/plain; charset=utf-8"),
            ("/tool.exe", "application/octet-stream", "application/octet-stream"),
            ("/tool.hta", "application/octet-stream", "application/octet-stream"),
            ("/payload.vbs", "application/octet-stream", "application/octet-stream"),
            ("/archive.cab", "application/octet-stream", "application/octet-stream"),
            ("/manual.pdf", "application/pdf", "application/pdf"),
            ("/manual.PDF", "application/pdf", "application/pdf"),
            ("/file/unattended.oszone.net.7z", "application/octet-stream", "application/octet-stream"),
            ("/files/archive.zip", "application/octet-stream", "application/octet-stream"),
            ("/setup.exe", "application/octet-stream", "application/octet-stream"),
            ("/library.dll", "application/octet-stream", "application/octet-stream"),
            ("/installer.msi", "application/octet-stream", "application/octet-stream"),
            ("/README", "application/octet-stream", "application/octet-stream"),
            ("/dir.html/file", "application/octet-stream", "application/octet-stream"),
            ("/.html", "application/octet-stream", "application/octet-stream"),
            ("/archive.chm", "application/octet-stream", "application/octet-stream")
        ]
        for (path, mime, content) in cases {
            XCTAssertEqual(CHMMIMEType.mimeType(forMemberPath: path), mime, path)
            XCTAssertEqual(CHMMIMEType.contentType(forMemberPath: path), content, path)
        }
        XCTAssertTrue(CHMMIMEType.isJavaScript("/app.js"))
        XCTAssertTrue(CHMMIMEType.isJavaScript("/MODULE.MJS"))
        XCTAssertFalse(CHMMIMEType.isJavaScript("/app.json"))
        XCTAssertFalse(CHMMIMEType.isHTML("/style.css"))
        XCTAssertFalse(CHMMIMEType.isCSS("/index.html"))
    }

    func testMainFrameRenderPredicateKeepsArticlesAndTextualDocumentsRenderable() {
        let renderable = [
            "/catalog.html", "/INDEX.HTM", "/dir/Page.html", "/x.xhtml", "/x.xht", "/page.shtml",
            "/notes.txt", "/notes.TEXT",
            "/pic.png", "/photo.jpg", "/photo.jpeg", "/anim.gif", "/bitmap.bmp",
            "/image.webp", "/favicon.ico", "/diagram.svg", "/manual.pdf",
            // Shared page-like classification: extensionless CHM topics are HTML pages.
            "/README", "/topic", "/dir.html/file", "/_#_README_#_"
        ]
        for path in renderable {
            XCTAssertTrue(CHMMIMEType.isRenderableMainFrame(path), path)
            XCTAssertFalse(CHMMIMEType.isAttachment(path), path)
            XCTAssertEqual(
                CHMMIMEType.mainFrameDisposition(forMemberPath: path, shouldPerformDownload: false),
                .render,
                path
            )
            XCTAssertEqual(
                CHMMIMEType.mainFrameDisposition(forMemberPath: path, shouldPerformDownload: true),
                .download,
                path
            )
        }
    }

    func testAttachmentsAreNeverRenderableMainFrame() {
        let attachments = [
            "/file/unattended.oszone.net.7z",
            "/files/sample.7z",
            "/files/archive.zip",
            "/setup.exe", "/SETUP.EXE", "/library.dll",
            "/installer.msi", "/data.cab", "/payload.bin", "/archive.rar",
            "/app.js", "/module.mjs", "/style.css", "/font.woff2", "/data.xml",
            "/topic.hta", "/script.vbs", "/payload.xyz", "/page.html.bak"
        ]
        for path in attachments {
            XCTAssertFalse(CHMMIMEType.isRenderableMainFrame(path), path)
            XCTAssertTrue(CHMMIMEType.isAttachment(path), path)
            XCTAssertEqual(
                CHMMIMEType.mainFrameDisposition(forMemberPath: path, shouldPerformDownload: false),
                .download,
                path
            )
            XCTAssertEqual(
                CHMMIMEType.mainFrameDisposition(forMemberPath: path, shouldPerformDownload: true),
                .download,
                path
            )
        }
    }

    func testSuggestedFilenameComesFromTheMemberLastComponent() {
        XCTAssertEqual(
            CHMMIMEType.suggestedFilename(forMemberPath: "/file/unattended.oszone.net.7z"),
            "unattended.oszone.net.7z"
        )
        XCTAssertEqual(CHMMIMEType.suggestedFilename(forMemberPath: "/files/sample.7z"), "sample.7z")
        XCTAssertEqual(CHMMIMEType.suggestedFilename(forMemberPath: "archive.tar.gz"), "archive.tar.gz")
        XCTAssertEqual(CHMMIMEType.suggestedFilename(forMemberPath: "/dir/Привет мир.7z"), "Привет мир.7z")
        XCTAssertEqual(CHMMIMEType.suggestedFilename(forMemberPath: "/dir/sub/"), "sub")
        XCTAssertEqual(CHMMIMEType.suggestedFilename(forMemberPath: "/"), "attachment")
        XCTAssertEqual(CHMMIMEType.suggestedFilename(forMemberPath: ""), "attachment")
        XCTAssertEqual(CHMMIMEType.suggestedFilename(forMemberPath: "/a/.."), "attachment")
        XCTAssertEqual(CHMMIMEType.suggestedFilename(forMemberPath: "/a/.hidden"), "hidden")
    }

    func testFilenameSanitizerRemovesSeparatorsControlsAndDotPrefixes() {
        XCTAssertEqual(CHMMIMEType.sanitizedFilename("unattended.oszone.net.7z"), "unattended.oszone.net.7z")
        XCTAssertEqual(CHMMIMEType.sanitizedFilename("a/b\\c:d.7z"), "a_b_c_d.7z")
        XCTAssertEqual(CHMMIMEType.sanitizedFilename("bad\u{0000}name\u{000A}.txt"), "badname.txt")
        XCTAssertEqual(CHMMIMEType.sanitizedFilename("  spaced name.txt  "), "spaced name.txt")
        XCTAssertEqual(CHMMIMEType.sanitizedFilename(".hidden"), "hidden")
        XCTAssertEqual(CHMMIMEType.sanitizedFilename("..."), "attachment")
        XCTAssertEqual(CHMMIMEType.sanitizedFilename(".."), "attachment")
        XCTAssertEqual(CHMMIMEType.sanitizedFilename("."), "attachment")
        XCTAssertEqual(CHMMIMEType.sanitizedFilename(""), "attachment")
        XCTAssertEqual(CHMMIMEType.sanitizedFilename("   \n\t "), "attachment")
        XCTAssertEqual(CHMMIMEType.sanitizedFilename("файл с пробелом.7z"), "файл с пробелом.7z")
        XCTAssertFalse(CHMMIMEType.sanitizedFilename("../../etc/passwd").contains("/"))
        XCTAssertFalse(CHMMIMEType.sanitizedFilename("..\\..\\evil.exe").contains("\\"))
        let long = String(repeating: "a", count: 350) + ".7z"
        let sanitized = CHMMIMEType.sanitizedFilename(long)
        XCTAssertLessThanOrEqual(sanitized.count, 200)
        XCTAssertFalse(sanitized.isEmpty)
        XCTAssertFalse(sanitized.hasPrefix("."))
    }

    func testSchemeResourceFactories() {
        let html = SchemeResource.html("<p>Привет</p>")
        XCTAssertEqual(html.mimeType, "text/html; charset=utf-8")
        XCTAssertEqual(html.data, Data("<p>Привет</p>".utf8))
        XCTAssertEqual(html.statusCode, 200)

        let errorPage = SchemeResource.html("<p>missing</p>", statusCode: 404)
        XCTAssertEqual(errorPage.statusCode, 404)
        XCTAssertEqual(errorPage.mimeType, "text/html; charset=utf-8")

        let css = SchemeResource.css("body { color: red; }")
        XCTAssertEqual(css.mimeType, "text/css; charset=utf-8")
        XCTAssertEqual(css.data, Data("body { color: red; }".utf8))
        XCTAssertEqual(css.statusCode, 200)

        let bytes = Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0xFF])
        let png = SchemeResource.binary(bytes, memberPath: "/img/pic.png")
        XCTAssertEqual(png.mimeType, "image/png")
        XCTAssertEqual(png.data, bytes)
        XCTAssertEqual(png.statusCode, 200)

        let custom = SchemeResource(data: Data("x".utf8), mimeType: "text/plain", statusCode: 503)
        XCTAssertEqual(custom.statusCode, 503)
        XCTAssertEqual(custom.mimeType, "text/plain")
    }
}

// MARK: - WebSecurityPolicy

final class WebSecurityPolicyTests: XCTestCase {
    private let cspMeta = WebSecurityPolicy.contentSecurityPolicyMeta
    private let cspOpen = "<meta http-equiv=\"Content-Security-Policy\""

    private func cspMetaCount(in html: String) -> Int {
        html.components(separatedBy: cspOpen).count - 1
    }

    private func prepare(_ html: String) -> String {
        WebSecurityPolicy.prepareHTML(html, documentID: "doc-1", member: "/index.html")
    }

    func testPolicyDirectivesAreRestrictive() {
        let policy = WebSecurityPolicy.contentSecurityPolicy
        for directive in [
            "default-src 'none'",
            "script-src 'none'",
            "style-src 'self' 'unsafe-inline' chim:",
            "img-src 'self' chim: data:",
            "font-src 'self' chim: data:",
            "connect-src 'none'",
            "media-src 'none'",
            "object-src 'none'",
            "frame-src 'none'",
            "child-src 'none'",
            "worker-src 'none'",
            "manifest-src 'none'",
            "form-action 'none'",
            "base-uri 'none'"
        ] {
            XCTAssertTrue(policy.contains(directive), directive)
        }
        XCTAssertFalse(policy.contains("http:"))
        XCTAssertFalse(policy.contains("https:"))
        XCTAssertFalse(policy.contains("*"))
        XCTAssertFalse(policy.contains("unsafe-eval"))
        XCTAssertFalse(policy.contains("frame-ancestors"))
        XCTAssertFalse(policy.contains("script-src 'self'"))
        XCTAssertEqual(cspMeta, "<meta http-equiv=\"Content-Security-Policy\" content=\"\(policy)\">")
    }

    func testInjectsPolicyImmediatelyAfterHeadAndPreservesDocument() {
        let source = """
        <!DOCTYPE html>
        <html lang="ru">
        <head data-lang="ru">
        <meta charset="windows-1251">
        <title>Введение &amp; обзор</title>
        <link rel="stylesheet" href="style.css">
        <style>body { background-color: #fafafa; color: #123456; }</style>
        </head>
        <body style="color: #654321">
        <h1>Привет</h1>
        <a id="internal" href="dir/Page.html#frag">Внутри</a>
        <a id="external" href="https://example.com/a?b=1#c">Внешняя</a>
        <img src="img/pic.png">
        <p>2 &lt; 3 &amp;&amp; 4 &gt; 1</p>
        </body>
        </html>
        """
        let prepared = prepare(source)
        XCTAssertTrue(prepared.hasPrefix("<!DOCTYPE html>"))
        XCTAssertTrue(prepared.contains("<head data-lang=\"ru\">\(cspMeta)\n<meta charset=\"windows-1251\">"))
        XCTAssertEqual(cspMetaCount(in: prepared), 1)
        // Colors, markup, links and text are untouched.
        for fragment in [
            "body { background-color: #fafafa; color: #123456; }",
            "<body style=\"color: #654321\">",
            "<link rel=\"stylesheet\" href=\"style.css\">",
            "<title>Введение &amp; обзор</title>",
            "<h1>Привет</h1>",
            "<a id=\"internal\" href=\"dir/Page.html#frag\">Внутри</a>",
            "<a id=\"external\" href=\"https://example.com/a?b=1#c\">Внешняя</a>",
            "<img src=\"img/pic.png\">",
            "<p>2 &lt; 3 &amp;&amp; 4 &gt; 1</p>",
            "<meta charset=\"windows-1251\">"
        ] {
            XCTAssertTrue(prepared.contains(fragment), fragment)
        }
        let headRange = prepared.range(of: "<head data-lang=\"ru\">")!
        let metaRange = prepared.range(of: cspMeta)!
        let charsetRange = prepared.range(of: "<meta charset=")!
        XCTAssertLessThanOrEqual(headRange.upperBound, metaRange.lowerBound)
        XCTAssertLessThan(metaRange.upperBound, charsetRange.lowerBound)
    }

    func testStripsAuthorCSPMetasInManyForms() {
        let variants = [
            "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src * 'unsafe-inline' ALLOW-TOKEN\">",
            "<meta http-equiv='content-security-policy' content='script-src * ALLOW-TOKEN'>",
            "<META HTTP-EQUIV=\"CONTENT-SECURITY-POLICY\" CONTENT=\"ALLOW-TOKEN\"/>",
            "<meta content=\"ALLOW-TOKEN\" http-equiv=\"Content-Security-Policy\" />",
            "<meta\n  http-equiv = \"Content-Security-Policy\"\n  content = \"ALLOW-TOKEN\" >",
            "<meta http-equiv=Content-Security-Policy content=ALLOW-TOKEN>",
            "<meta http-equiv=\"Content-Security-Policy-Report-Only\" content=\"ALLOW-TOKEN\">",
            "<meta http-equiv=\"&#67;ontent-Security-Policy\" content=\"ALLOW-TOKEN\">",
            "<meta http-equiv=\"Content-Security-Polic&#121;\" content=\"ALLOW-TOKEN\">",
            "<meta data-x=\"a>b\" http-equiv=\"Content-Security-Policy\" content=\"ALLOW-TOKEN\">"
        ]
        for variant in variants {
            let prepared = prepare("<html><head>\(variant)<title>T</title></head><body>x</body></html>")
            XCTAssertEqual(cspMetaCount(in: prepared), 1, variant)
            XCTAssertFalse(prepared.contains("ALLOW-TOKEN"), variant)
            XCTAssertTrue(prepared.contains("<title>T</title>"), variant)
            XCTAssertTrue(prepared.contains(cspMeta), variant)
        }
        // A benign meta survives.
        let benign = prepare("<html><head><meta http-equiv=\"X-UA-Compatible\" content=\"IE=edge\"><meta name=\"author\" content=\"A\"></head><body>x</body></html>")
        XCTAssertTrue(benign.contains("<meta http-equiv=\"X-UA-Compatible\" content=\"IE=edge\">"))
        XCTAssertTrue(benign.contains("<meta name=\"author\" content=\"A\">"))
        XCTAssertEqual(cspMetaCount(in: benign), 1)
    }

    func testStripsRefreshMetas() {
        let variants = [
            "<meta http-equiv=\"refresh\" content=\"0;url=https://evil.example/\">",
            "<META HTTP-EQUIV='Refresh' CONTENT='0; URL=https://evil.example/'>",
            "<meta http-equiv=REFRESH content=0;url=https://evil.example/>",
            "<meta content=\"0;url=https://evil.example/\" http-equiv=\" refresh \">",
            "<meta http-equiv=\"&#82;efresh\" content=\"0;url=https://evil.example/\">"
        ]
        for variant in variants {
            let prepared = prepare("<html><head>\(variant)<title>T</title></head><body>x</body></html>")
            XCTAssertFalse(prepared.lowercased().contains("http-equiv=\"refresh\""), variant)
            XCTAssertFalse(prepared.lowercased().contains("http-equiv='refresh'"), variant)
            XCTAssertFalse(prepared.contains("evil.example"), variant)
            XCTAssertEqual(cspMetaCount(in: prepared), 1, variant)
        }
    }

    func testStripsBaseElementsAndForbidsBaseURI() {
        let source = """
        <html><head><base href="https://evil.example/"><base href="other/" target="_blank"><title>T</title></head>
        <body><base href='a>b'><p><a href="page.html">link</a></p></body></html>
        """
        let prepared = prepare(source)
        XCTAssertFalse(prepared.lowercased().contains("<base"))
        XCTAssertTrue(prepared.contains("<a href=\"page.html\">link</a>"))
        XCTAssertTrue(prepared.contains("base-uri 'none'"))
        XCTAssertEqual(cspMetaCount(in: prepared), 1)
    }

    func testPreservesMarkupInsideCommentsRawTextAndTitle() {
        let source = """
        <!doctype html>
        <html><head><!-- <base href="comment-base"> <meta http-equiv="refresh" content="0;url=comment"> -->
        <title>Title with <base href="title-base"> text</title>
        <style>.x::after { content: "<base href='style-base'>"; }</style>
        <script>var s = '<base href="script-base"><meta http-equiv="refresh" content="0">';</script>
        </head><body><textarea><base href="textarea-base"></textarea><p>x</p></body></html>
        """
        let prepared = prepare(source)
        XCTAssertEqual(cspMetaCount(in: prepared), 1)
        XCTAssertTrue(prepared.contains("<!-- <base href=\"comment-base\"> <meta http-equiv=\"refresh\" content=\"0;url=comment\"> -->"))
        XCTAssertTrue(prepared.contains("Title with <base href=\"title-base\"> text"))
        XCTAssertTrue(prepared.contains(".x::after { content: \"<base href='style-base'>\"; }"))
        XCTAssertTrue(prepared.contains("var s = '<base href=\"script-base\"><meta http-equiv=\"refresh\" content=\"0\">';"))
        XCTAssertTrue(prepared.contains("<textarea><base href=\"textarea-base\"></textarea>"))
        // The injected policy still precedes all of the head content.
        let metaRange = prepared.range(of: cspMeta)!
        let titleRange = prepared.range(of: "<title>")!
        let scriptRange = prepared.range(of: "<script>")!
        XCTAssertLessThan(metaRange.upperBound, titleRange.lowerBound)
        XCTAssertLessThan(metaRange.upperBound, scriptRange.lowerBound)
    }

    func testAbruptCommentEndingsCannotHideBaseOrRefreshMetas() {
        for html in [
            "<!doctype html><html><head><!--><base href=\"https://evil.example/\"></head><body>x</body></html>",
            "<!doctype html><html><head><!-- x --!><meta http-equiv=\"refresh\" content=\"0;url=https://evil.example/\"></head><body>x</body></html>",
            "<!doctype html><html><head><!---><base href=\"https://evil.example/\"></head><body>x</body></html>"
        ] {
            let prepared = prepare(html)
            XCTAssertFalse(prepared.lowercased().contains("<base"), html)
            XCTAssertFalse(prepared.contains("evil.example"), html)
            XCTAssertEqual(cspMetaCount(in: prepared), 1, html)
            XCTAssertTrue(prepared.contains("<head>\(cspMeta)"), html)
        }
    }

    func testNoscriptChildrenAreSanitizedBecauseScriptingIsDisabled() {
        let source = """
        <!doctype html><html><head><meta charset="utf-8"></head><body>
        <noscript><meta http-equiv="refresh" content="0;url=https://evil.example/"><base href="https://evil.example/"></noscript>
        <p>visible</p></body></html>
        """
        let prepared = prepare(source)
        XCTAssertFalse(prepared.contains("evil.example"))
        XCTAssertFalse(prepared.lowercased().contains("<base"))
        XCTAssertEqual(cspMetaCount(in: prepared), 1)
        XCTAssertTrue(prepared.contains("<noscript></noscript>"))
        XCTAssertTrue(prepared.contains("<p>visible</p>"))
    }

    func testInjectsAfterHtmlWhenThereIsNoHead() {
        let prepared = prepare("<html lang=\"ru\"><body><p>hi</p></body></html>")
        XCTAssertEqual(prepared, "<html lang=\"ru\"><head>\(cspMeta)</head><body><p>hi</p></body></html>")

        let uppercase = prepare("<HTML><BODY><p>x</p></BODY></HTML>")
        XCTAssertTrue(uppercase.hasPrefix("<HTML><head>\(cspMeta)</head><BODY>"))
        XCTAssertEqual(cspMetaCount(in: uppercase), 1)

        let attributes = prepare("<html data-x=\">\"><body><p>x</p></body></html>")
        XCTAssertTrue(attributes.hasPrefix("<html data-x=\">\"><head>\(cspMeta)</head><body>"))
    }

    func testInjectsAfterDoctypeWhenThereIsNoHtmlOrHead() {
        XCTAssertEqual(prepare("<!DOCTYPE html><p>hello</p>"), "<!DOCTYPE html>\(cspMeta)<p>hello</p>")
        XCTAssertEqual(prepare("  <!DOCTYPE html><p>x</p>"), "  <!DOCTYPE html>\(cspMeta)<p>x</p>")
        XCTAssertEqual(prepare("\u{FEFF}<!DOCTYPE html><p>x</p>"), "\u{FEFF}<!DOCTYPE html>\(cspMeta)<p>x</p>")
        XCTAssertEqual(
            prepare("<!doctype html public \"x>y\"><p>x</p>"),
            "<!doctype html public \"x>y\">\(cspMeta)<p>x</p>"
        )
    }

    func testInjectsAtPrefixForFragmentsAndEmptyDocuments() {
        XCTAssertEqual(prepare("<p>hello</p>"), "\(cspMeta)<p>hello</p>")
        XCTAssertEqual(prepare("text"), "\(cspMeta)text")
        XCTAssertEqual(prepare(""), cspMeta)
        XCTAssertEqual(prepare("\u{FEFF}<p>x</p>"), "\u{FEFF}\(cspMeta)<p>x</p>")
        XCTAssertEqual(cspMetaCount(in: prepare("<p>hello</p>")), 1)
    }

    func testDecoyHeadTagsOutsideCanonicalPrefixCannotCaptureInjection() {
        let decoys = [
            "<template><head></head></template><p>x</p>",
            "<svg><head></head></svg><p>x</p>",
            "<math><head></head></math><p>x</p>",
            "<div><head></head></div><p>x</p>",
            "text<head></head><p>x</p>",
            "<!-- <head> --><p>x</p>",
            "<title><head></title><p>x</p>",
            "<script>'<head>'</script><p>x</p>",
            "<meta charset=\"utf-8\"><head></head><p>x</p>",
            "<noscript><head></head></noscript><p>x</p>",
            "</head><p>x</p>"
        ]
        for html in decoys {
            let prepared = prepare(html)
            XCTAssertEqual(cspMetaCount(in: prepared), 1, html)
            XCTAssertTrue(prepared.hasPrefix(cspMeta), "Expected prefix injection for \(html), got \(prepared)")
            // The decoy markup itself is preserved after the injected policy.
            XCTAssertTrue(prepared.hasSuffix(html), html)
        }

        let htmlThenTemplate = prepare("<html><template><head></head></template><body><p>x</p></body></html>")
        XCTAssertEqual(
            htmlThenTemplate,
            "<html><head>\(cspMeta)</head><template><head></head></template><body><p>x</p></body></html>"
        )
        XCTAssertEqual(cspMetaCount(in: htmlThenTemplate), 1)
    }

    func testCommentAndWhitespaceBeforeHtmlKeepHtmlAsAnchor() {
        let prepared = prepare("<!-- lead -->\n<html><body><p>x</p></body></html>")
        XCTAssertEqual(prepared, "<!-- lead -->\n<html><head>\(cspMeta)</head><body><p>x</p></body></html>")

        let withDoctype = prepare("<!DOCTYPE html>\n<!-- c -->\n<html lang=\"en\"><body><p>x</p></body></html>")
        XCTAssertEqual(prepared.count > 0, true)
        XCTAssertTrue(withDoctype.hasPrefix("<!DOCTYPE html>\n<!-- c -->\n<html lang=\"en\"><head>\(cspMeta)</head><body>"))
        XCTAssertEqual(cspMetaCount(in: withDoctype), 1)
    }

    func testHeadTagWithQuotedGreaterThanInAttributeIsInjectionAnchor() {
        let prepared = prepare("<html><head data-x=\"a>b\"><title>T</title></head><body>x</body></html>")
        XCTAssertTrue(prepared.contains("<head data-x=\"a>b\">\(cspMeta)<title>T</title></head>"))
        XCTAssertEqual(cspMetaCount(in: prepared), 1)
    }

    func testSelfClosingScriptStillHidesFollowingRawText() {
        let source = "<html><head><script/>var s = '<base href=\"raw-base\">';</script><title>T</title></head><body><a href=\"x.html\">x</a></body></html>"
        let prepared = prepare(source)
        XCTAssertEqual(cspMetaCount(in: prepared), 1)
        XCTAssertTrue(prepared.contains("var s = '<base href=\"raw-base\">';"))
        XCTAssertTrue(prepared.contains("<title>T</title>"))
        XCTAssertTrue(prepared.contains("<a href=\"x.html\">x</a>"))
        XCTAssertTrue(prepared.contains("<head>\(cspMeta)<script/>"))
    }

    func testBodyTextBeforeHeadPreventsDecoyAnchor() {
        let prepared = prepare("<body><p>text</p><head></head></body>")
        XCTAssertTrue(prepared.hasPrefix(cspMeta))
        XCTAssertEqual(cspMetaCount(in: prepared), 1)
        XCTAssertTrue(prepared.hasSuffix("<body><p>text</p><head></head></body>"))
    }

    func testPrepareHTMLIsIdempotent() {
        let inputs = [
            "<!DOCTYPE html><html lang=\"ru\"><head><meta charset=\"utf-8\"><title>T</title></head><body><p>x</p></body></html>",
            "<html><body><p>x</p></body></html>",
            "<!DOCTYPE html><p>hello</p>",
            "<p>fragment</p>",
            "\u{FEFF}<!DOCTYPE html><p>x</p>",
            "<template><head></head></template><p>x</p>",
            "<html><head><meta http-equiv=\"Content-Security-Policy\" content=\"default-src *\"><base href=\"/x/\"></head><body><a href=\"http://example.com\">x</a></body></html>",
            ""
        ]
        for input in inputs {
            let once = prepare(input)
            let twice = prepare(once)
            XCTAssertEqual(once, twice, input)
            XCTAssertEqual(cspMetaCount(in: twice), 1, input)
        }
    }

    func testLinksRemainIntactForTheNavigationDelegate() {
        let hrefs = [
            "http://example.com/path",
            "https://example.com/path?q=1#frag",
            "page.html#section",
            "ms-its:Book.chm::/other.html",
            "mk:@MSITStore:C:\\Books\\Book.chm::/other.html",
            "file:///etc/passwd",
            "mailto:user@example.com",
            "#anchor"
        ]
        let anchors = hrefs.map { "<a href=\"\($0)\">\($0)</a>" }.joined()
        let prepared = prepare("<html><head></head><body>\(anchors)</body></html>")
        for href in hrefs {
            XCTAssertTrue(prepared.contains("href=\"\(href)\""), href)
        }
        XCTAssertEqual(cspMetaCount(in: prepared), 1)
    }
}

// MARK: - Scheme handler

@MainActor
final class CHMSchemeHandlerTests: XCTestCase {
    private static let dummyWebView = WKWebView(frame: .zero)

    private func makeResolver(
        members: [String] = ["/index.html", "/style.css", "/app.js", "/img.png", "/note.txt", "/data.xml", "/page.html"]
    ) -> CHMURLResolver {
        CHMURLResolver(
            documentID: "doc-1",
            archiveFileName: "Book.chm",
            members: members,
            defaultTopic: "index.html"
        )
    }

    private func waitUntil(_ timeout: TimeInterval = 3.0, _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    private func start(_ handler: CHMSchemeHandler, _ rawURL: String) -> FakeSchemeTask {
        let task = FakeSchemeTask(url: URL(string: rawURL)!)
        handler.webView(Self.dummyWebView, start: task)
        return task
    }

    /// `URLResponse.mimeType` drops parameters; the full value lives in the Content-Type header.
    private func contentType(of response: URLResponse?) -> String? {
        (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? response?.mimeType
    }

    func testServesValidatedMemberAndHardensHTML() async {
        let resolver = makeResolver()
        let calls = RequestLog()
        let html = "<!DOCTYPE html><html><head><title>Topic</title></head><body><a href=\"page.html\">next</a><p>Привет</p></body></html>"
        let provider: CHMSchemeProvider = { url in
            calls.append(url)
            return SchemeResource.html(html)
        }
        let handler = CHMSchemeHandler(resolver: resolver, provider: provider)
        let task = start(handler, "chim://doc-1/index.html?g=7")
        let completed = await waitUntil { task.finished }

        XCTAssertTrue(completed)
        XCTAssertEqual(task.events, ["response", "data", "finish"])
        XCTAssertEqual(calls.urls.map(\.absoluteString), ["chim://doc-1/index.html?g=7"])
        XCTAssertEqual((task.response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(contentType(of: task.response), "text/html; charset=utf-8")
        XCTAssertEqual(task.response?.url?.absoluteString, "chim://doc-1/index.html?g=7")
        let http = task.response as? HTTPURLResponse
        XCTAssertEqual(http?.value(forHTTPHeaderField: "Cache-Control"), "no-store")
        XCTAssertEqual(http?.value(forHTTPHeaderField: "Content-Type"), "text/html; charset=utf-8")
        let expectedHTML = WebSecurityPolicy.prepareHTML(html, documentID: "doc-1", member: "/index.html")
        XCTAssertEqual(String(decoding: task.data, as: UTF8.self), expectedHTML)
        XCTAssertEqual(handler.activeTaskCount, 0)
    }

    func testAlreadyPreparedHTMLIsNotDoubleWrapped() async {
        let resolver = makeResolver()
        let html = "<html><head><title>T</title></head><body><p>x</p></body></html>"
        let once = WebSecurityPolicy.prepareHTML(html, documentID: "doc-1", member: "/index.html")
        let handler = CHMSchemeHandler(resolver: resolver) { _ in SchemeResource.html(once) }
        let task = start(handler, "chim://doc-1/index.html")
        _ = await waitUntil { task.finished }
        let body = String(decoding: task.data, as: UTF8.self)
        XCTAssertEqual(body, once)
        XCTAssertEqual(body.components(separatedBy: "<meta http-equiv=\"Content-Security-Policy\"").count - 1, 1)
    }

    func testForwardsMissingMembersToProviderAndKeepsStatus() async {
        let resolver = makeResolver()
        let calls = RequestLog()
        let errorHTML = "<!DOCTYPE html><html><head><title>Missing Topic</title></head><body><h1>Missing</h1></body></html>"
        let handler = CHMSchemeHandler(resolver: resolver) { url in
            calls.append(url)
            return SchemeResource.html(errorHTML, statusCode: 404)
        }
        let task = start(handler, "chim://doc-1/missing.html?g=2")
        let completed = await waitUntil { task.finished }

        XCTAssertTrue(completed)
        XCTAssertEqual(task.events, ["response", "data", "finish"])
        XCTAssertEqual(calls.urls.map(\.absoluteString), ["chim://doc-1/missing.html?g=2"])
        XCTAssertEqual((task.response as? HTTPURLResponse)?.statusCode, 404)
        XCTAssertEqual(contentType(of: task.response), "text/html; charset=utf-8")
        let body = String(decoding: task.data, as: UTF8.self)
        XCTAssertEqual(body, WebSecurityPolicy.prepareHTML(errorHTML, documentID: "doc-1", member: "/missing.html"))
        XCTAssertTrue(body.contains(WebSecurityPolicy.contentSecurityPolicyMeta))
    }

    func testBlockedRequestURLsNeverReachTheProvider() async {
        let resolver = makeResolver()
        let calls = RequestLog()
        let handler = CHMSchemeHandler(resolver: resolver) { url in
            calls.append(url)
            return SchemeResource.html("<p>never</p>")
        }
        let blocked = [
            "chim://doc-1/%2e%2e/%2e%2e/etc/passwd",
            "chim://doc-1/..%2F..%2Fsecret.html",
            "chim://doc-1/index%00.html",
            "chim://doc-1:8080/index.html",
            "chim://user@doc-1/index.html",
            "chim://doc-2/index.html",
            "chim:///index.html",
            "https://doc-1/index.html",
            "file:///etc/passwd"
        ]
        for raw in blocked {
            let task = start(handler, raw)
            let completed = await waitUntil { task.finished }
            XCTAssertTrue(completed, raw)
            XCTAssertEqual(task.events, ["fail"], raw)
            XCTAssertNil(task.response, raw)
            XCTAssertEqual((task.failure as NSError?)?.domain, "ChimScheme", raw)
            XCTAssertEqual((task.failure as NSError?)?.code, 1, raw)
        }
        XCTAssertTrue(calls.urls.isEmpty)
        XCTAssertEqual(handler.activeTaskCount, 0)
    }

    func testProviderErrorsAreForwardedInline() async {
        let resolver = makeResolver()
        let handler = CHMSchemeHandler(resolver: resolver) { _ in
            throw NSError(domain: "EngineDomain", code: 42, userInfo: [NSLocalizedDescriptionKey: "engine exploded"])
        }
        let task = start(handler, "chim://doc-1/index.html")
        let completed = await waitUntil { task.finished }
        XCTAssertTrue(completed)
        XCTAssertEqual(task.events, ["fail"])
        XCTAssertNil(task.response)
        let error = task.failure as NSError?
        XCTAssertEqual(error?.domain, "EngineDomain")
        XCTAssertEqual(error?.code, 42)
        XCTAssertEqual(error?.localizedDescription, "engine exploded")
        XCTAssertEqual(handler.activeTaskCount, 0)
    }

    func testNormalizesContentTypesAndLeavesBinaryUntouched() async {
        let resolver = makeResolver()
        let cssBytes = Data("h1 { color: #123456; }".utf8)
        let jsBytes = Data("document.title = 'PWNED';".utf8)
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0xFF])
        let txtBytes = Data("привет".utf8)
        let xmlBytes = Data("<root>ok</root>".utf8)
        let handler = CHMSchemeHandler(resolver: resolver) { url in
            let path = resolver.memberPath(forRequestURL: url) ?? ""
            switch path {
            case "/style.css":
                return SchemeResource(data: cssBytes, mimeType: "text/css")
            case "/app.js":
                return SchemeResource(data: jsBytes, mimeType: "application/javascript")
            case "/img.png":
                return SchemeResource.binary(pngBytes, memberPath: path)
            case "/note.txt":
                return SchemeResource(data: txtBytes, mimeType: "text/plain; charset=utf-8")
            case "/data.xml":
                return SchemeResource.binary(xmlBytes, memberPath: path)
            case "/page.html":
                return SchemeResource.html("<p>text</p>")
            default:
                throw CHMSchemeError(code: 9, message: "unexpected")
            }
        }

        let css = start(handler, "chim://doc-1/style.css")
        _ = await waitUntil { css.finished }
        XCTAssertEqual(contentType(of: css.response), "text/css; charset=utf-8")
        XCTAssertEqual(css.data, cssBytes)
        XCTAssertEqual(css.events, ["response", "data", "finish"])

        let js = start(handler, "chim://doc-1/app.js")
        _ = await waitUntil { js.finished }
        XCTAssertEqual(contentType(of: js.response), "text/plain; charset=utf-8")
        XCTAssertEqual(js.data, jsBytes)

        let png = start(handler, "chim://doc-1/img.png")
        _ = await waitUntil { png.finished }
        XCTAssertEqual(png.response?.mimeType, "image/png")
        XCTAssertEqual(png.data, pngBytes)

        let txt = start(handler, "chim://doc-1/note.txt")
        _ = await waitUntil { txt.finished }
        XCTAssertEqual(contentType(of: txt.response), "text/plain; charset=utf-8")
        XCTAssertEqual(txt.data, txtBytes)

        let xml = start(handler, "chim://doc-1/data.xml")
        _ = await waitUntil { xml.finished }
        XCTAssertEqual(contentType(of: xml.response), "application/xml; charset=utf-8")
        XCTAssertEqual(xml.data, xmlBytes)
    }

    func testBinaryAttachmentBytesAreServedUntouched() async {
        let members = ["/catalog.html", "/file/unattended.oszone.net.7z"]
        let resolver = CHMURLResolver(
            documentID: "doc-1",
            archiveFileName: "Book.chm",
            members: members,
            defaultTopic: "catalog.html"
        )
        let bytes: Data = {
            var data = Data([0x4D, 0x5A, 0x90, 0x00, 0xFF, 0xFE, 0x00, 0x80])
            data.append(contentsOf: (0..<256).map { UInt8($0) })
            data.append(contentsOf: [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C, 0x00, 0x04])
            return data
        }()
        let handler = CHMSchemeHandler(resolver: resolver) { url in
            let path = resolver.memberPath(forRequestURL: url) ?? ""
            return SchemeResource.binary(bytes, memberPath: path)
        }
        let task = start(handler, "chim://doc-1/file/unattended.oszone.net.7z")
        let completed = await waitUntil { task.finished }
        XCTAssertTrue(completed)
        XCTAssertEqual(task.events, ["response", "data", "finish"])
        XCTAssertEqual(task.data, bytes)
        XCTAssertEqual(contentType(of: task.response), "application/octet-stream")
        XCTAssertEqual(task.response?.mimeType, "application/octet-stream")
    }

    func testNormalizesInvalidStatusAndRejectsHeaderInjection() async {
        let resolver = makeResolver()
        let handler = CHMSchemeHandler(resolver: resolver) { url in
            switch url.path {
            case "/page.html":
                return SchemeResource.html("<p>error</p>", statusCode: 999)
            case "/note.txt":
                return SchemeResource(data: Data("note".utf8), mimeType: "text/plain\r\nX-Injected: 1", statusCode: 200)
            default:
                return SchemeResource(data: Data("forbidden".utf8), mimeType: "text/plain", statusCode: 403)
            }
        }
        let badStatus = start(handler, "chim://doc-1/page.html")
        _ = await waitUntil { badStatus.finished }
        XCTAssertEqual((badStatus.response as? HTTPURLResponse)?.statusCode, 500)
        XCTAssertEqual(contentType(of: badStatus.response), "text/html; charset=utf-8")
        XCTAssertTrue(String(decoding: badStatus.data, as: UTF8.self).contains(WebSecurityPolicy.contentSecurityPolicyMeta))

        let injected = start(handler, "chim://doc-1/note.txt")
        _ = await waitUntil { injected.finished }
        XCTAssertEqual(contentType(of: injected.response), "text/plain; charset=utf-8")
        let headers = (injected.response as? HTTPURLResponse)?.allHeaderFields ?? [:]
        XCTAssertNil(headers["X-Injected"])

        let preserved = start(handler, "chim://doc-1/index.html")
        _ = await waitUntil { preserved.finished }
        // index.html is treated as HTML regardless of the provider's mime type.
        XCTAssertEqual(contentType(of: preserved.response), "text/html; charset=utf-8")
    }

    func testStopSuppressesCallbacksEvenWhenProviderIgnoresCancellation() async {
        let resolver = makeResolver()
        let started = StartSignal()
        let gate = Gate()
        let handler = CHMSchemeHandler(resolver: resolver) { _ in
            await started.signal()
            await gate.wait()
            return SchemeResource.html("<p>late response</p>")
        }
        let task = start(handler, "chim://doc-1/index.html")
        await started.wait()
        XCTAssertEqual(handler.activeTaskCount, 1)

        handler.webView(Self.dummyWebView, stop: task)
        await gate.open()
        try? await Task.sleep(for: .milliseconds(120))

        XCTAssertTrue(task.events.isEmpty)
        XCTAssertFalse(task.finished)
        XCTAssertNil(task.response)
        XCTAssertEqual(handler.activeTaskCount, 0)
    }

    func testStopCancelsTheProviderTask() async {
        let resolver = makeResolver()
        let started = StartSignal()
        let cancelled = StartSignal()
        let handler = CHMSchemeHandler(resolver: resolver) { _ in
            await started.signal()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(2))
            }
            await cancelled.signal()
            throw CancellationError()
        }
        let task = start(handler, "chim://doc-1/index.html")
        await started.wait()
        handler.webView(Self.dummyWebView, stop: task)
        var didCancel = false
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            if await cancelled.isSignaled() {
                didCancel = true
                break
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(didCancel, "Provider task was not cancelled on stop")
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(task.events.isEmpty)
        XCTAssertFalse(task.finished)
        XCTAssertEqual(handler.activeTaskCount, 0)
    }

    func testInvalidateDropsPendingCallbacksAndNewTasksStillWork() async {
        let resolver = makeResolver()
        let started = StartSignal()
        let gate = Gate()
        let counter = Counter()
        let handler = CHMSchemeHandler(resolver: resolver) { _ in
            if counter.next() == 1 {
                await started.signal()
                await gate.wait()
                return SchemeResource.html("<p>stale generation</p>")
            }
            return SchemeResource.css("body { color: red; }")
        }
        let stale = start(handler, "chim://doc-1/index.html")
        await started.wait()
        handler.invalidate()
        XCTAssertEqual(handler.activeTaskCount, 0)
        await gate.open()
        try? await Task.sleep(for: .milliseconds(120))
        XCTAssertTrue(stale.events.isEmpty)
        XCTAssertFalse(stale.finished)

        let fresh = start(handler, "chim://doc-1/style.css")
        _ = await waitUntil { fresh.finished }
        XCTAssertEqual(fresh.events, ["response", "data", "finish"])
        XCTAssertEqual(contentType(of: fresh.response), "text/css; charset=utf-8")
        XCTAssertEqual(String(decoding: fresh.data, as: UTF8.self), "body { color: red; }")
    }

    func testRestartWithSameTaskObjectIgnoresTheStaleToken() async {
        let resolver = makeResolver()
        let started = StartSignal()
        let gate = Gate()
        let counter = Counter()
        let handler = CHMSchemeHandler(resolver: resolver) { _ in
            if counter.next() == 1 {
                await started.signal()
                await gate.wait()
                return SchemeResource.html("<p>stale first response</p>")
            }
            return SchemeResource.html("<p>second response</p>")
        }
        let task = start(handler, "chim://doc-1/index.html")
        await started.wait()
        handler.webView(Self.dummyWebView, stop: task)
        // Reuse the same task object: the in-flight first job must not deliver into it.
        handler.webView(Self.dummyWebView, start: task)
        let completed = await waitUntil { task.finished }
        XCTAssertTrue(completed)
        let eventsAfterSecond = task.events
        XCTAssertEqual(eventsAfterSecond, ["response", "data", "finish"])
        XCTAssertTrue(String(decoding: task.data, as: UTF8.self).contains("second response"))

        await gate.open()
        try? await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(task.events, eventsAfterSecond)
        XCTAssertTrue(String(decoding: task.data, as: UTF8.self).contains("second response"))
        XCTAssertFalse(String(decoding: task.data, as: UTF8.self).contains("stale first response"))
        XCTAssertEqual(handler.activeTaskCount, 0)
    }
}
