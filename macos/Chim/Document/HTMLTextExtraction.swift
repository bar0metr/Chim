import Foundation

/// Pure helpers that read page metadata and visible text from already-decoded HTML.
///
/// Only extraction lives here: charset detection, decoding, entity repair and HTML
/// transcoding belong to the Encoding module. Entities are expanded exactly once,
/// after tags were removed, so `&lt;b&gt;` stays literal text.
enum HTMLTextExtraction {
    private static let skippedElements: Set<String> = [
        "script", "style", "head", "title", "template"
    ]

    /// Elements whose content the HTML parser treats as raw text even when the start
    /// tag uses XML-style self-closing syntax (`<script/>` is still a script start tag).
    private static let rawTextElements: Set<String> = [
        "script", "style", "title", "textarea", "xmp", "iframe", "noembed", "noframes", "plaintext"
    ]

    private static let headingNames: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]

    /// First non-empty `<title>` text, entities expanded, whitespace collapsed.
    static func documentTitle(from html: String) -> String? {
        firstElementText(in: html, matching: ["title"])
    }

    /// First non-empty `h1`…`h6` text, entities expanded, whitespace collapsed.
    static func firstHeading(from html: String) -> String? {
        firstElementText(in: html, matching: headingNames)
    }

    /// Visible text: tags stripped, script/style/head omitted, entities decoded once,
    /// all whitespace (including non-breaking spaces) collapsed to single spaces.
    static func visibleText(from html: String) -> String {
        var raw = String()
        raw.reserveCapacity(min(html.count, 1 << 20))
        var i = html.startIndex
        let end = html.endIndex
        var skipUntil: String?

        while i < end {
            let ch = html[i]
            if ch == "<" {
                if html[i...].hasPrefix("<!--") {
                    if let close = html.range(of: "-->", range: i..<end) {
                        i = close.upperBound
                    } else {
                        break
                    }
                    continue
                }
                if let tag = parseTag(in: html, at: i, end: end) {
                    if let skip = skipUntil {
                        if tag.isEnd, tag.name == skip {
                            skipUntil = nil
                        }
                    } else if !tag.isEnd,
                              (!tag.isSelfClosing || rawTextElements.contains(tag.name)),
                              skippedElements.contains(tag.name) {
                        skipUntil = tag.name
                    } else {
                        raw.append(" ")
                    }
                    i = tag.next
                    continue
                }
            }
            if skipUntil == nil {
                raw.append(ch)
            }
            i = html.index(after: i)
        }
        return normalizedWhitespace(LegacyEntityRepair.expandEntities(raw))
    }

    static func normalizedWhitespace(_ text: String) -> String {
        var result = String()
        result.reserveCapacity(text.count)
        var pendingSpace = false
        var started = false
        for scalar in text.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                if started { pendingSpace = true }
                continue
            }
            if pendingSpace {
                result.append(" ")
                pendingSpace = false
            }
            result.unicodeScalars.append(scalar)
            started = true
        }
        return result
    }

    // MARK: - Element text

    private static func firstElementText(in html: String, matching names: Set<String>) -> String? {
        var i = html.startIndex
        let end = html.endIndex
        var collectingName: String?
        var buffer = String()

        while i < end {
            if html[i] == "<" {
                if html[i...].hasPrefix("<!--") {
                    if let close = html.range(of: "-->", range: i..<end) {
                        i = close.upperBound
                        continue
                    }
                    break
                }
                if let tag = parseTag(in: html, at: i, end: end) {
                    if let name = collectingName {
                        if tag.isEnd, tag.name == name {
                            let text = normalizedWhitespace(LegacyEntityRepair.expandEntities(buffer))
                            if !text.isEmpty { return text }
                            collectingName = nil
                            buffer.removeAll(keepingCapacity: true)
                        } else if tag.isEnd, tag.name == "title" || tag.name == "head" || tag.name == "body" {
                            // Malformed unclosed heading/title: do not run past its container.
                            let text = normalizedWhitespace(LegacyEntityRepair.expandEntities(buffer))
                            if !text.isEmpty { return text }
                            collectingName = nil
                            buffer.removeAll(keepingCapacity: true)
                        } else if !tag.isEnd {
                            buffer.append(" ")
                        }
                    } else if !tag.isEnd, names.contains(tag.name) {
                        collectingName = tag.name
                        buffer.removeAll(keepingCapacity: true)
                    }
                    i = tag.next
                    continue
                }
            }
            if collectingName != nil {
                buffer.append(html[i])
            }
            i = html.index(after: i)
        }
        if collectingName != nil {
            let text = normalizedWhitespace(LegacyEntityRepair.expandEntities(buffer))
            if !text.isEmpty { return text }
        }
        return nil
    }

    // MARK: - Tag scanner

    private struct Tag {
        let name: String
        let isEnd: Bool
        let isSelfClosing: Bool
        let next: String.Index
    }

    /// Parses one tag starting at `<`. Returns `nil` for a lone `<` so it stays text.
    private static func parseTag(in html: String, at start: String.Index, end: String.Index) -> Tag? {
        var i = html.index(after: start)
        guard i < end else { return nil }
        var isEnd = false
        if html[i] == "/" {
            isEnd = true
            i = html.index(after: i)
        }
        guard i < end else { return nil }
        let first = html[i]
        if first == "!" || first == "?" {
            // Doctype, CDATA, processing instruction: skip to the next `>`.
            guard let close = html.range(of: ">", range: i..<end) else { return nil }
            return Tag(name: "", isEnd: isEnd, isSelfClosing: false, next: close.upperBound)
        }
        guard first.isASCII, first.isLetter else { return nil }
        let nameStart = i
        while i < end {
            let c = html[i]
            guard c.isASCII, c.isLetter || c.isNumber || c == "-" || c == ":" else { break }
            i = html.index(after: i)
        }
        let name = String(html[nameStart..<i]).lowercased()
        var quote: Character?
        var lastNonSpace: Character = " "
        while i < end {
            let c = html[i]
            if let activeQuote = quote {
                if c == activeQuote { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == ">" {
                let next = html.index(after: i)
                return Tag(name: name, isEnd: isEnd, isSelfClosing: lastNonSpace == "/", next: next)
            }
            if !c.isWhitespace { lastNonSpace = c }
            i = html.index(after: i)
        }
        return nil
    }
}
