import Foundation

// MARK: - HTML

/// Result of decoding one HTML resource to UTF-8 for display/search.
public struct HTMLTranscodeResult: Sendable, Equatable {
    /// Decoded Unicode text with conflicting charset declarations neutralized.
    public let text: String
    /// UTF-8 bytes of `text` (serve with `responseCharset`).
    public let data: Data
    /// Explicit charset for the WebKit response (`"utf-8"`).
    public let responseCharset: String
    /// Actual encoding of the source bytes.
    public let sourceEncoding: TextEncodingID
    /// Full detection decision that produced `sourceEncoding`.
    public let detection: EncodingDetectionResult
    /// Number of charset declarations removed or rewritten (meta tags removed, XML encodings rewritten).
    public let removedCharsetDeclarations: Int
    public let hadByteOrderMark: Bool
}

public enum ResourceTranscodeOutcome: Sendable, Equatable {
    case transcoded(HTMLTranscodeResult)
    case cssTranscoded(CSSTranscodeResult)
    case passThrough(Data)
    case failed(TextDecodingError)
}

/// Decodes HTML/CSS bytes to UTF-8. Binary resources pass through untouched. Legacy label entity
/// repair is never applied to page content; it belongs to navigation labels only.
public enum HTMLTranscoder {
    // MARK: HTML

    /// Decodes raw HTML bytes with `detection`, strips charset declarations that would conflict
    /// with the explicit UTF-8 response, and returns UTF-8 text and bytes.
    /// Throws `TextDecodingError` on malformed input for the chosen encoding; never falls back.
    public static func transcodeHTML(_ data: Data, detection: EncodingDetectionResult) throws -> HTMLTranscodeResult {
        let decoded = try TextDecoder.decode(data, as: detection.encoding)
        let neutralized = neutralizeHTMLCharsetDeclarations(decoded.text)
        let utf8 = Data(neutralized.text.utf8)
        return HTMLTranscodeResult(
            text: neutralized.text,
            data: utf8,
            responseCharset: "utf-8",
            sourceEncoding: detection.encoding,
            detection: detection,
            removedCharsetDeclarations: neutralized.count,
            hadByteOrderMark: decoded.hadByteOrderMark
        )
    }

    /// Convenience: detect the article with the supplied control value, then transcode.
    public static func transcodeHTML(_ data: Data, override: TextEncodingID, detector: TextEncodingDetector) throws -> HTMLTranscodeResult {
        let detection = detector.detectArticle(data: data, override: override)
        return try transcodeHTML(data, detection: detection)
    }

    /// Decoded Unicode text for search/accessibility (same text as `transcodeHTML(...).text`).
    public static func decodeHTMLText(_ data: Data, detection: EncodingDetectionResult) throws -> String {
        try transcodeHTML(data, detection: detection).text
    }

    /// True when the resource should be decoded as text rather than passed through as binary.
    /// Uses MIME type when it is specific, otherwise the file extension. `application/octet-stream`
    /// and missing MIME fall back to the extension.
    public static func isTextResource(path: String?, mimeType: String? = nil) -> Bool {
        let extensionLower = path.map { ($0 as NSString).pathExtension.lowercased() } ?? ""
        if let rawMime = mimeType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !rawMime.isEmpty {
            let mime = rawMime.split(separator: ";").first.map(String.init) ?? rawMime
            if mime.hasPrefix("text/") { return true }
            switch mime {
            case "application/xhtml+xml", "application/xml", "application/javascript", "application/x-javascript",
                 "application/json", "image/svg+xml", "application/ecmascript":
                return true
            case "application/octet-stream", "binary/octet-stream", "application/unknown", "application/x-unknown":
                break // fall through to extension
            default:
                if mime.hasPrefix("image/") || mime.hasPrefix("audio/") || mime.hasPrefix("video/")
                    || mime.hasPrefix("font/") || mime.hasPrefix("application/") || mime.hasPrefix("model/") {
                    return false
                }
                return false
            }
        }
        let textExtensions: Set<String> = [
            "html", "htm", "xhtml", "xht", "xml", "css", "txt", "text", "js", "mjs", "json", "svg", "md", "csv",
        ]
        return textExtensions.contains(extensionLower)
    }

    /// Transcodes a resource according to its kind: HTML/text -> UTF-8 HTML, CSS -> normalized
    /// UTF-8 CSS (inheriting `detection` when it has no own declaration), binary -> untouched.
    public static func transcodeResource(
        _ data: Data,
        path: String?,
        mimeType: String? = nil,
        detection: EncodingDetectionResult
    ) -> ResourceTranscodeOutcome {
        guard isTextResource(path: path, mimeType: mimeType) else {
            return .passThrough(data)
        }
        let extensionLower = path.map { ($0 as NSString).pathExtension.lowercased() } ?? ""
        let mime = mimeType?.lowercased() ?? ""
        let isCSS = extensionLower == "css" || mime.hasPrefix("text/css")
        do {
            if isCSS {
                return .cssTranscoded(try CSSDecoder.transcode(data, inherited: detection))
            }
            return .transcoded(try transcodeHTML(data, detection: detection))
        } catch let error as TextDecodingError {
            return .failed(error)
        } catch {
            return .failed(.automaticNotResolved)
        }
    }

    // MARK: Charset declaration neutralization

    /// Removes `<meta charset>` and `<meta http-equiv="content-type" ... charset=...>` tags and
    /// rewrites a conflicting XML declaration encoding to utf-8. Comments and other markup are
    /// preserved byte-for-byte; declarations that are already UTF-8 are left alone.
    static func neutralizeHTMLCharsetDeclarations(_ text: String) -> (text: String, count: Int) {
        let bytes = [UInt8](text.utf8)
        let n = bytes.count
        var out = Data()
        out.reserveCapacity(n)
        var removed = 0
        var i = 0
        var copiedUntil = 0
        func flush(upTo end: Int) {
            if end > copiedUntil { out.append(contentsOf: bytes[copiedUntil..<end]) }
        }
        while i < n {
            guard bytes[i] == 0x3C else { i += 1; continue } // '<'
            if matchASCII(bytes, at: i, literal: "<!--") {
                if let end = findASCII(bytes, from: i + 4, literal: "-->") {
                    i = end + 3
                } else {
                    break
                }
                continue
            }
            if matchASCII(bytes, at: i, literal: "<meta"), i + 5 < n {
                let next = bytes[i + 5]
                if next == 0x20 || next == 0x09 || next == 0x0A || next == 0x0D || next == 0x0C || next == 0x2F || next == 0x3E {
                    let tag = parseMetaTag(bytes, from: i)
                    if metaTagConflictsWithUTF8(tag.attributes) {
                        flush(upTo: i)
                        removed += 1
                        i = tag.end
                        copiedUntil = tag.end
                        continue
                    }
                    i = tag.end
                    continue
                }
            }
            if matchASCII(bytes, at: i, literal: "<?xml") {
                if let close = findASCII(bytes, from: i + 5, literal: "?>") {
                    let end = close + 2
                    let inner = latin1String(bytes[(i + 5)..<close])
                    if let label = xmlEncodingLabel(in: inner), TextEncodingID(htmlLabel: label) != nil || label.lowercased() == "utf-8" {
                        if label.lowercased() != "utf-8" {
                            flush(upTo: i)
                            let rewritten = rewriteXMLDeclarationEncoding(inner)
                            out.append(contentsOf: Array("<?xml".utf8))
                            out.append(contentsOf: Array(rewritten.utf8))
                            out.append(contentsOf: Array("?>".utf8))
                            copiedUntil = end
                            removed += 1
                        }
                    }
                    i = end
                    continue
                }
            }
            i += 1
        }
        flush(upTo: n)
        let result = String(decoding: out, as: UTF8.self)
        return (result, removed)
    }

    private struct MetaTag {
        let attributes: [(name: String, value: String)]
        let end: Int
    }

    private static func parseMetaTag(_ bytes: [UInt8], from start: Int) -> MetaTag {
        var attributes: [(name: String, value: String)] = []
        let n = bytes.count
        var i = start + 5 // after "<meta"
        while i < n {
            while i < n, isSpace(bytes[i]) || bytes[i] == 0x2F { i += 1 }
            guard i < n else { break }
            if bytes[i] == 0x3E {
                i += 1
                break
            }
            let nameStart = i
            while i < n, !isSpace(bytes[i]), bytes[i] != 0x3D, bytes[i] != 0x3E, bytes[i] != 0x2F { i += 1 }
            guard i > nameStart else { i += 1; continue }
            let name = latin1String(bytes[nameStart..<i]).lowercased()
            while i < n, isSpace(bytes[i]) { i += 1 }
            var value = ""
            if i < n, bytes[i] == 0x3D {
                i += 1
                while i < n, isSpace(bytes[i]) { i += 1 }
                guard i < n else { break }
                let quote = bytes[i]
                if quote == 0x22 || quote == 0x27 {
                    i += 1
                    let valueStart = i
                    while i < n, bytes[i] != quote { i += 1 }
                    value = latin1String(bytes[valueStart..<i])
                    if i < n { i += 1 }
                } else {
                    let valueStart = i
                    while i < n, !isSpace(bytes[i]), bytes[i] != 0x3E { i += 1 }
                    value = latin1String(bytes[valueStart..<i])
                }
            }
            attributes.append((name, value))
        }
        return MetaTag(attributes: attributes, end: i)
    }

    private static func metaTagConflictsWithUTF8(_ attributes: [(name: String, value: String)]) -> Bool {
        var isContentType = false
        for (name, value) in attributes {
            if name == "charset" {
                let label = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !label.isEmpty, label.lowercased() != "utf-8", label.lowercased() != "utf8" { return true }
            }
            if name == "http-equiv", value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "content-type" {
                isContentType = true
            }
        }
        if isContentType, let content = attributes.first(where: { $0.name == "content" })?.value {
            let lower = content.lowercased()
            if let range = lower.range(of: "charset") {
                let after = lower[range.upperBound...]
                if let eq = after.firstIndex(of: "=") {
                    let label = after[after.index(after: eq)...]
                        .trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n\"';"))
                    if !label.isEmpty, label != "utf-8", label != "utf8" { return true }
                }
            }
        }
        return false
    }

    private static func xmlEncodingLabel(in inner: String) -> String? {
        let lower = inner.lowercased()
        guard let range = lower.range(of: "encoding") else { return nil }
        let after = inner[range.upperBound...]
        guard let eq = after.firstIndex(of: "=") else { return nil }
        let rest = after[after.index(after: eq)...].drop(while: { $0 == " " || $0 == "\t" || $0 == "\r" || $0 == "\n" })
        guard let quote = rest.first, quote == "\"" || quote == "'" else { return nil }
        let value = rest.dropFirst().prefix(while: { $0 != quote })
        return String(value)
    }

    private static func rewriteXMLDeclarationEncoding(_ inner: String) -> String {
        guard let range = inner.range(of: "encoding", options: .caseInsensitive) else { return inner }
        var result = inner
        let after = inner[range.upperBound...]
        guard let eq = after.firstIndex(of: "=") else { return inner }
        let rest = after[after.index(after: eq)...].drop(while: { $0 == " " || $0 == "\t" || $0 == "\r" || $0 == "\n" })
        guard let quote = rest.first, quote == "\"" || quote == "'" else { return inner }
        guard let close = rest.dropFirst().firstIndex(of: quote) else { return inner }
        let valueStart = rest.index(after: rest.startIndex)
        result.replaceSubrange(valueStart..<close, with: "utf-8")
        return result
    }

    private static func isSpace(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x0C
    }

    private static func latin1String(_ slice: ArraySlice<UInt8>) -> String {
        var view = String.UnicodeScalarView()
        view.reserveCapacity(slice.count)
        for b in slice { view.append(Unicode.Scalar(b)) }
        return String(view)
    }

    private static func matchASCII(_ bytes: [UInt8], at index: Int, literal: String) -> Bool {
        let lower = Array(literal.lowercased().utf8)
        guard index >= 0, index + lower.count <= bytes.count else { return false }
        for k in 0..<lower.count {
            var b = bytes[index + k]
            if b >= 0x41 && b <= 0x5A { b += 0x20 }
            if b != lower[k] { return false }
        }
        return true
    }

    private static func findASCII(_ bytes: [UInt8], from start: Int, literal: String) -> Int? {
        let lit = Array(literal.utf8)
        guard !lit.isEmpty, start + lit.count <= bytes.count else { return nil }
        var i = start
        while i + lit.count <= bytes.count {
            if bytes[i..<(i + lit.count)].elementsEqual(lit) { return i }
            i += 1
        }
        return nil
    }
}

// MARK: - CSS

public struct CSSTranscodeResult: Sendable, Equatable {
    /// Decoded CSS text with a leading `@charset "UTF-8";` rule.
    public let text: String
    /// UTF-8 bytes of `text`.
    public let data: Data
    public let sourceEncoding: TextEncodingID
    public let detection: EncodingDetectionResult
    public let hadByteOrderMark: Bool
    /// True when the source already had a leading `@charset` rule (which was rewritten).
    public let hadCharsetRule: Bool
    /// Always true: the output carries a normalized UTF-8 charset rule.
    public let normalizedCharsetRule: Bool
}

/// Decodes external CSS and normalizes its charset to UTF-8.
public enum CSSDecoder {
    public struct DeclaredCharset: Sendable, Equatable {
        public let rawLabel: String
        public let resolvedEncoding: TextEncodingID?
    }

    /// Detects a leading `@charset "label";` rule in raw ASCII-compatible bytes.
    public static func charsetDeclaration(in data: Data) -> DeclaredCharset? {
        var bytes = [UInt8](data.prefix(256))
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
            bytes.removeFirst(3)
        }
        let prefix = Array("@charset".utf8)
        guard bytes.count > prefix.count else { return nil }
        for k in 0..<prefix.count {
            var b = bytes[k]
            if b >= 0x41 && b <= 0x5A { b += 0x20 }
            if b != prefix[k] { return nil }
        }
        var i = prefix.count
        while i < bytes.count, bytes[i] == 0x20 || bytes[i] == 0x09 || bytes[i] == 0x0A || bytes[i] == 0x0D { i += 1 }
        guard i < bytes.count, bytes[i] == 0x22 || bytes[i] == 0x27 else { return nil }
        let quote = bytes[i]
        i += 1
        let start = i
        while i < bytes.count, bytes[i] != quote, bytes[i] != 0x0A, bytes[i] != 0x0D { i += 1 }
        guard i < bytes.count, bytes[i] == quote else { return nil }
        let rawBytes = Array(bytes[start..<i])
        let label = String(decoding: rawBytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty else { return nil }
        return DeclaredCharset(rawLabel: label, resolvedEncoding: TextEncodingID(htmlLabel: label))
    }

    /// Decodes CSS bytes. Priority: manual `override` > BOM > leading `@charset` > inherited
    /// document encoding > strict UTF-8 > Windows-1252 fallback. Output always starts with a
    /// normalized `@charset "UTF-8";` rule. Throws `TextDecodingError` on malformed input.
    public static func transcode(
        _ data: Data,
        inherited: EncodingDetectionResult?,
        override: TextEncodingID = .automatic
    ) throws -> CSSTranscodeResult {
        let detection: EncodingDetectionResult
        if override != .automatic {
            detection = EncodingDetectionResult(encoding: override, source: .manualSelection, confidence: .certain, selection: override)
        } else if let bom = TextDecoder.detectBOM(data), (try? TextDecoder.decode(data, as: bom.encoding)) != nil {
            detection = EncodingDetectionResult(encoding: bom.encoding, source: .byteOrderMark, confidence: .certain)
        } else if let declaration = charsetDeclaration(in: data),
                  let resolved = declaration.resolvedEncoding,
                  (try? TextDecoder.decode(data, as: resolved)) != nil {
            detection = EncodingDetectionResult(
                encoding: resolved,
                source: .inBandDeclaration,
                confidence: .high,
                declaredLabel: declaration.rawLabel
            )
        } else if let inherited {
            detection = inherited
        } else if TextDecoder.isValidNonASCIIUTF8(data) || !TextDecoder.containsNonASCII(data) {
            detection = EncodingDetectionResult(encoding: .utf8, source: .strictUTF8, confidence: .high)
        } else {
            detection = EncodingDetectionResult(encoding: .windows1252, source: .windows1252Fallback, confidence: .low)
        }
        let decoded = try TextDecoder.decode(data, as: detection.encoding)
        let normalized = normalizeCharsetRule(decoded.text)
        let output = Data(normalized.text.utf8)
        return CSSTranscodeResult(
            text: normalized.text,
            data: output,
            sourceEncoding: detection.encoding,
            detection: detection,
            hadByteOrderMark: decoded.hadByteOrderMark,
            hadCharsetRule: normalized.hadRule,
            normalizedCharsetRule: true
        )
    }

    /// Rewrites a leading `@charset "..."` rule to UTF-8, or prepends one when absent.
    static func normalizeCharsetRule(_ text: String) -> (text: String, hadRule: Bool) {
        let scalars = Array(text.unicodeScalars)
        let prefix = Array("@charset".unicodeScalars)
        var hasPrefix = scalars.count >= prefix.count
        if hasPrefix {
            for k in 0..<prefix.count {
                let a = scalars[k].value
                let lowerA: UInt32 = (a >= 0x41 && a <= 0x5A) ? a + 0x20 : a
                if lowerA != prefix[k].value { hasPrefix = false; break }
            }
        }
        if hasPrefix {
            var i = prefix.count
            while i < scalars.count, scalars[i].properties.isWhitespace { i += 1 }
            if i < scalars.count, scalars[i].value == 0x22 || scalars[i].value == 0x27 {
                let quote = scalars[i].value
                i += 1
                while i < scalars.count, scalars[i].value != quote, scalars[i].value != 0x0A, scalars[i].value != 0x0D { i += 1 }
                if i < scalars.count, scalars[i].value == quote {
                    i += 1
                    while i < scalars.count, scalars[i].properties.isWhitespace { i += 1 }
                    if i < scalars.count, scalars[i].value == 0x3B {
                        i += 1
                        var rest = String.UnicodeScalarView()
                        for s in scalars[i...] { rest.append(s) }
                        return ("@charset \"UTF-8\";" + String(rest), true)
                    }
                }
            }
        }
        return ("@charset \"UTF-8\";\n" + text, false)
    }
}
