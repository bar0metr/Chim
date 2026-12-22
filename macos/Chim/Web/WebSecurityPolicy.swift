import Foundation

/// Pure HTML hardening applied to every article before it is served through `chim://`.
///
/// The transform keeps author markup and colors intact, but:
/// - removes author CSP `<meta>` elements (regular and report-only) and refresh metas,
/// - removes every `<base>` element so relative URLs cannot be retargeted,
/// - injects one restrictive CSP `<meta>` as early as possible: directly after the document's
///   `<head>`, or after `<html>`, or after the doctype / at the start when no head exists.
///
/// The CSP allows inline and same-archive styles plus archive/data images and fonts. It forbids
/// scripts, frames, plugins, forms, network connections, media and every other fetch. HTML is
/// expected to be UTF-8 already; strict decoding is the document layer's job.
public enum WebSecurityPolicy {
    /// The exact CSP delivered in the injected `<meta http-equiv="Content-Security-Policy">`.
    public static let contentSecurityPolicy = [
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
    ].joined(separator: "; ")

    /// The `<meta>` element injected into every prepared document.
    public static let contentSecurityPolicyMeta =
        "<meta http-equiv=\"Content-Security-Policy\" content=\"\(contentSecurityPolicy)\">"

    /// Returns `html` with author CSP/refresh metas and `<base>` removed and the policy meta injected.
    ///
    /// `documentID` and `member` identify the served document for callers. The policy is
    /// origin-independent (`'self'` plus the `chim:` scheme), so the same policy applies to every
    /// member of every book. The transform is idempotent.
    public static func prepareHTML(_ html: String, documentID: String, member: String) -> String {
        _ = documentID
        _ = member

        let scalars = Array(html.unicodeScalars)
        let total = scalars.count
        guard total > 0 else {
            return contentSecurityPolicyMeta
        }

        let metaScalars = Array(contentSecurityPolicyMeta.unicodeScalars)
        var output: [Unicode.Scalar] = []
        output.reserveCapacity(total + metaScalars.count + 32)

        // Leading BOM stays first.
        var index = 0
        if scalars[0].value == 0xFEFF {
            output.append(scalars[0])
            index = 1
        }
        var leadingEnd = index
        while leadingEnd < total, isHTMLSpace(scalars[leadingEnd]) {
            leadingEnd += 1
        }

        // Only a canonical leading sequence (BOM/space, comments, doctype, one <html> tag) may
        // provide an injection anchor. Anything else falls back to the document prefix, which the
        // HTML parser always places in the implicit head before body content.
        var cleanPrefix = true
        var sawHTMLStart = false
        var firstHeadEnd: Int?
        var firstHTMLEnd: Int?
        var doctypeEnd: Int?

        var i = index
        while i < total {
            let scalar = scalars[i]
            if scalar.value != 0x3C { // "<"
                let start = i
                while i < total, scalars[i].value != 0x3C { i += 1 }
                output.append(contentsOf: scalars[start..<i])
                if cleanPrefix {
                    for position in start..<i where !isHTMLSpace(scalars[position]) {
                        cleanPrefix = false
                        break
                    }
                }
                continue
            }

            // Comment: "<!--" ... "-->", including the abrupt "<!-->" and "<!--->" forms.
            if startsWith(scalars, at: i, ascii: "<!--") {
                let end = commentEnd(scalars, from: i)
                output.append(contentsOf: scalars[i..<end])
                i = end
                continue
            }

            // Doctype, CDATA-like bogus comments and processing instructions.
            if startsWith(scalars, at: i, ascii: "<!") || startsWith(scalars, at: i, ascii: "<?") {
                let end = scanTagEnd(scalars, from: i + 2)
                if cleanPrefix, doctypeEnd == nil, startsWithCaseInsensitive(scalars, at: i, ascii: "<!doctype") {
                    doctypeEnd = end
                }
                output.append(contentsOf: scalars[i..<end])
                i = end
                continue
            }

            // End tag.
            if startsWith(scalars, at: i, ascii: "</") {
                let end = scanTagEnd(scalars, from: i + 2)
                output.append(contentsOf: scalars[i..<end])
                if cleanPrefix { cleanPrefix = false }
                i = end
                continue
            }

            // Start tag.
            if i + 1 < total, isASCIIAlpha(scalars[i + 1]) {
                guard let tag = parseStartTag(scalars, at: i) else {
                    output.append(contentsOf: scalars[i..<total])
                    i = total
                    break
                }
                let name = tag.name

                if name == "base" {
                    // Drop <base> entirely: CSP base-uri 'none' is the second line of defence.
                    i = tag.end
                    if cleanPrefix { cleanPrefix = false }
                    continue
                }
                if name == "meta", isBlockedMeta(tag.attributes) {
                    // Drop author CSP (regular/report-only) and refresh metas.
                    i = tag.end
                    if cleanPrefix { cleanPrefix = false }
                    continue
                }

                output.append(contentsOf: scalars[i..<tag.end])

                if cleanPrefix {
                    if name == "html", !sawHTMLStart, firstHTMLEnd == nil {
                        firstHTMLEnd = tag.end
                        sawHTMLStart = true
                    } else if name == "head", firstHeadEnd == nil {
                        firstHeadEnd = tag.end
                        cleanPrefix = false
                    } else {
                        cleanPrefix = false
                    }
                }

                i = tag.end

                // Raw text elements hide markup from the HTML parser; skip their contents so a
                // string such as "<base>" inside a stylesheet or script is left alone.
                if let rawEnd = Self.rawTextEndMode(for: name) {
                    if rawEnd == .plaintext {
                        if i < total {
                            output.append(contentsOf: scalars[i..<total])
                            i = total
                        }
                        break
                    }
                    if let closing = findRawTextEnd(scalars, from: i, tagName: name) {
                        if closing > i {
                            output.append(contentsOf: scalars[i..<closing])
                        }
                        i = closing
                    } else {
                        if i < total {
                            output.append(contentsOf: scalars[i..<total])
                        }
                        i = total
                        break
                    }
                }
                continue
            }

            // A lone "<" that does not start a tag is text.
            output.append(scalar)
            if cleanPrefix { cleanPrefix = false }
            i += 1
        }

        let insertion: Int
        var injected: [Unicode.Scalar]
        if let headEnd = firstHeadEnd {
            insertion = min(headEnd, output.count)
            injected = metaScalars
        } else if let htmlEnd = firstHTMLEnd {
            insertion = min(htmlEnd, output.count)
            injected = Array("<head>".unicodeScalars) + metaScalars + Array("</head>".unicodeScalars)
        } else if let doctype = doctypeEnd {
            insertion = min(doctype, output.count)
            injected = metaScalars
        } else {
            insertion = min(leadingEnd, output.count)
            injected = metaScalars
        }

        var result: [Unicode.Scalar] = []
        result.reserveCapacity(output.count + injected.count)
        result.append(contentsOf: output[0..<insertion])
        result.append(contentsOf: injected)
        result.append(contentsOf: output[insertion...])

        var view = String.UnicodeScalarView()
        view.reserveCapacity(result.count)
        view.append(contentsOf: result)
        return String(view)
    }

    // MARK: - Meta classification

    private static func isBlockedMeta(_ attributes: [String: String]) -> Bool {
        guard let raw = attributes["http-equiv"] else { return false }
        let value = trimHTMLSpace(raw).lowercased()
        return value == "content-security-policy"
            || value == "content-security-policy-report-only"
            || value == "refresh"
    }

    // MARK: - Raw text elements

    private enum RawTextMode {
        case rawText
        case plaintext
    }

    private static func rawTextEndMode(for name: String) -> RawTextMode? {
        switch name {
        case "plaintext":
            return .plaintext
        case "script", "style", "textarea", "title", "xmp", "iframe", "noembed", "noframes":
            // "noscript" is intentionally absent: with scripting disabled the parser treats its
            // children as active markup, so they must be scanned (and stripped) like normal HTML.
            return .rawText
        default:
            return nil
        }
    }

    private static func findRawTextEnd(_ scalars: [Unicode.Scalar], from start: Int, tagName: String) -> Int? {
        let name = Array(tagName.unicodeScalars)
        let count = scalars.count
        guard name.count >= 2 else { return nil }
        var position = start
        while position + name.count + 2 <= count {
            if scalars[position].value == 0x3C, scalars[position + 1].value == 0x2F,
               matchesCaseInsensitive(scalars, at: position + 2, asciiScalars: name) {
                let after = position + 2 + name.count
                if after < count {
                    let next = scalars[after].value
                    if next == 0x3E || next == 0x2F || isHTMLSpace(scalars[after]) {
                        return position
                    }
                }
            }
            position += 1
        }
        return nil
    }

    // MARK: - Tag scanning

    private struct StartTag {
        let name: String
        let attributes: [String: String]
        let end: Int
    }

    private static func parseStartTag(_ scalars: [Unicode.Scalar], at start: Int) -> StartTag? {
        let count = scalars.count
        var i = start + 1
        let nameStart = i
        while i < count, isTagNameScalar(scalars[i]) { i += 1 }
        guard i > nameStart else { return nil }
        let name = string(from: scalars[nameStart..<i]).lowercased()

        var attributes: [String: String] = [:]
        while i < count {
            while i < count, isHTMLSpace(scalars[i]) { i += 1 }
            if i >= count { break }
            let current = scalars[i].value
            if current == 0x3E { // ">"
                i += 1
                return StartTag(name: name, attributes: attributes, end: i)
            }
            if current == 0x2F { // "/"
                if i + 1 < count, scalars[i + 1].value == 0x3E {
                    i += 2
                    return StartTag(name: name, attributes: attributes, end: i)
                }
                i += 1
                continue
            }

            let attributeStart = i
            while i < count {
                let value = scalars[i].value
                if isHTMLSpace(scalars[i]) || value == 0x3D || value == 0x3E || value == 0x2F { break }
                i += 1
            }
            guard i > attributeStart else {
                i += 1
                continue
            }
            let attributeName = string(from: scalars[attributeStart..<i]).lowercased()
            while i < count, isHTMLSpace(scalars[i]) { i += 1 }

            var attributeValue = ""
            if i < count, scalars[i].value == 0x3D { // "="
                i += 1
                while i < count, isHTMLSpace(scalars[i]) { i += 1 }
                if i >= count { break }
                let quote = scalars[i].value
                if quote == 0x22 || quote == 0x27 { // double or single quote
                    i += 1
                    let valueStart = i
                    while i < count, scalars[i].value != quote { i += 1 }
                    attributeValue = decodeAttributeValue(string(from: scalars[valueStart..<i]))
                    if i < count { i += 1 }
                } else {
                    let valueStart = i
                    while i < count {
                        let value = scalars[i].value
                        if isHTMLSpace(scalars[i]) || value == 0x3E { break }
                        i += 1
                    }
                    attributeValue = decodeAttributeValue(string(from: scalars[valueStart..<i]))
                }
            }
            if attributes[attributeName] == nil {
                attributes[attributeName] = attributeValue
            }
        }
        return StartTag(name: name, attributes: attributes, end: count)
    }

    /// Decodes the character references that can appear in an `http-equiv` value. This is enough
    /// to recognise entity-obfuscated CSP/refresh metas; unknown references are kept literally.
    private static func decodeAttributeValue(_ raw: String) -> String {
        guard raw.contains("&") else { return raw }
        let scalars = Array(raw.unicodeScalars)
        let count = scalars.count
        var result = ""
        var i = 0
        while i < count {
            let scalar = scalars[i]
            if scalar.value != 0x26 || i + 1 >= count {
                result.unicodeScalars.append(scalar)
                i += 1
                continue
            }
            var j = i + 1
            var decoded: Unicode.Scalar?
            if scalars[j].value == 0x23 { // "#"
                j += 1
                var hex = false
                if j < count, scalars[j].value == 0x78 || scalars[j].value == 0x58 {
                    hex = true
                    j += 1
                }
                let digitsStart = j
                var value: UInt32 = 0
                var overflow = false
                while j < count {
                    let digit = hex ? hexDigit(scalars[j]) : decimalDigit(scalars[j])
                    guard let digit else { break }
                    if value > 0x10FFFF { overflow = true } else {
                        value = value * (hex ? 16 : 10) + UInt32(digit)
                    }
                    j += 1
                }
                if j > digitsStart, !overflow, let scalarValue = Unicode.Scalar(value), value != 0 {
                    decoded = scalarValue
                    if j < count, scalars[j].value == 0x3B { j += 1 } // optional ";"
                }
            } else {
                let nameStart = j
                while j < count, isASCIIAlphaNumeric(scalars[j]) { j += 1 }
                if j > nameStart {
                    let name = string(from: scalars[nameStart..<j]).lowercased()
                    let named: [String: Unicode.Scalar] = [
                        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
                        "tab": "\t", "newline": "\n", "nbsp": "\u{00A0}"
                    ]
                    if let value = named[name] {
                        decoded = value
                        if j < count, scalars[j].value == 0x3B { j += 1 }
                    }
                }
            }
            if let decoded {
                result.unicodeScalars.append(decoded)
                i = j
            } else {
                result.unicodeScalars.append(scalar)
                i += 1
            }
        }
        return result
    }

    private static func commentEnd(_ scalars: [Unicode.Scalar], from start: Int) -> Int {
        let count = scalars.count
        var i = start + 4
        if i < count, scalars[i].value == 0x3E { return i + 1 } // <!-->
        if i + 1 < count, scalars[i].value == 0x2D, scalars[i + 1].value == 0x3E { return i + 2 } // <!--->
        while i + 2 < count {
            if scalars[i].value == 0x2D, scalars[i + 1].value == 0x2D {
                if scalars[i + 2].value == 0x3E { return i + 3 }
                if scalars[i + 2].value == 0x21, i + 3 < count, scalars[i + 3].value == 0x3E { return i + 4 }
            }
            i += 1
        }
        return count
    }

    /// Returns the index just past the `>` that closes a tag or declaration, ignoring quoted `>`.
    private static func scanTagEnd(_ scalars: [Unicode.Scalar], from start: Int) -> Int {
        let count = scalars.count
        var quote: UInt32 = 0
        var i = start
        while i < count {
            let value = scalars[i].value
            if quote != 0 {
                if value == quote { quote = 0 }
            } else if value == 0x22 || value == 0x27 {
                quote = value
            } else if value == 0x3E {
                return i + 1
            }
            i += 1
        }
        return count
    }

    // MARK: - Scalar helpers

    private static func string(from slice: ArraySlice<Unicode.Scalar>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: slice)
        return String(view)
    }

    private static func startsWith(_ scalars: [Unicode.Scalar], at index: Int, ascii: String) -> Bool {
        let pattern = Array(ascii.unicodeScalars)
        guard index + pattern.count <= scalars.count else { return false }
        for offset in 0..<pattern.count where scalars[index + offset] != pattern[offset] {
            return false
        }
        return true
    }

    private static func startsWithCaseInsensitive(_ scalars: [Unicode.Scalar], at index: Int, ascii: String) -> Bool {
        let pattern = Array(ascii.unicodeScalars)
        guard index + pattern.count <= scalars.count else { return false }
        return matchesCaseInsensitive(scalars, at: index, asciiScalars: pattern)
    }

    private static func matchesCaseInsensitive(
        _ scalars: [Unicode.Scalar],
        at index: Int,
        asciiScalars pattern: [Unicode.Scalar]
    ) -> Bool {
        guard index + pattern.count <= scalars.count else { return false }
        for offset in 0..<pattern.count {
            let a = scalars[index + offset].value
            let b = pattern[offset].value
            if a == b { continue }
            let aLower = (a >= 0x41 && a <= 0x5A) ? a + 0x20 : a
            let bLower = (b >= 0x41 && b <= 0x5A) ? b + 0x20 : b
            if aLower != bLower { return false }
        }
        return true
    }

    private static func isHTMLSpace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09, 0x0A, 0x0C, 0x0D, 0x20:
            return true
        default:
            return false
        }
    }

    private static func trimHTMLSpace(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        var lower = 0
        var upper = scalars.count
        while lower < upper, isHTMLSpace(scalars[lower]) { lower += 1 }
        while upper > lower, isHTMLSpace(scalars[upper - 1]) { upper -= 1 }
        return string(from: scalars[lower..<upper])
    }

    private static func isASCIIAlpha(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return (value >= 0x41 && value <= 0x5A) || (value >= 0x61 && value <= 0x7A)
    }

    private static func isASCIIAlphaNumeric(_ scalar: Unicode.Scalar) -> Bool {
        isASCIIAlpha(scalar) || (scalar.value >= 0x30 && scalar.value <= 0x39)
    }

    private static func isTagNameScalar(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        if isASCIIAlphaNumeric(scalar) { return true }
        return value == 0x2D || value == 0x3A || value == 0x5F
    }

    private static func hexDigit(_ scalar: Unicode.Scalar) -> UInt8? {
        switch scalar.value {
        case 0x30...0x39: return UInt8(scalar.value - 0x30)
        case 0x41...0x46: return UInt8(scalar.value - 0x41 + 10)
        case 0x61...0x66: return UInt8(scalar.value - 0x61 + 10)
        default: return nil
        }
    }

    private static func decimalDigit(_ scalar: Unicode.Scalar) -> UInt8? {
        switch scalar.value {
        case 0x30...0x39: return UInt8(scalar.value - 0x30)
        default: return nil
        }
    }
}
