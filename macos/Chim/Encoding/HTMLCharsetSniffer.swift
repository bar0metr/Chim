import Foundation

/// One charset declaration found in the first bytes of an HTML resource.
public struct HTMLCharsetDeclaration: Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable {
        case metaCharset
        case metaHTTPEquiv
        case xmlDeclaration
    }

    public let kind: Kind
    /// The label exactly as written in the document (trimmed, quotes removed).
    public let rawLabel: String
    /// A supported concrete encoding, or nil when the label is unknown/unsupported.
    public let resolvedEncoding: TextEncodingID?
    /// Byte offset of the declaring `<meta` / `<?xml` in the scanned prefix.
    public let byteOffset: Int

    public init(kind: Kind, rawLabel: String, resolvedEncoding: TextEncodingID?, byteOffset: Int) {
        self.kind = kind
        self.rawLabel = rawLabel
        self.resolvedEncoding = resolvedEncoding
        self.byteOffset = byteOffset
    }
}

/// Tolerant ASCII prescan of HTML `<meta charset>`, `<meta http-equiv="content-type">` and
/// leading XML declarations. Scans raw bytes so a declaration can be found before decoding;
/// all comparisons are ASCII case-insensitive and byte offsets are stable.
public enum HTMLCharsetSniffer {
    public static let defaultPrescanLimit = 4096

    public static func declarations(in data: Data, limit: Int = defaultPrescanLimit) -> [HTMLCharsetDeclaration] {
        let bytes = [UInt8](data.prefix(max(0, limit)))
        return scan(bytes)
    }

    /// Same scan over already-decoded text. Offsets are UTF-8 byte offsets in `text`.
    public static func declarations(inText text: String) -> [HTMLCharsetDeclaration] {
        scan([UInt8](text.utf8))
    }

    // MARK: Scanner

    private static func scan(_ bytes: [UInt8]) -> [HTMLCharsetDeclaration] {
        var results: [HTMLCharsetDeclaration] = []
        let n = bytes.count
        var i = 0

        // Leading XML declaration.
        var xmlStart = 0
        if n >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF { xmlStart = 3 }
        while xmlStart < n, isWhitespace(bytes[xmlStart]) { xmlStart += 1 }
        if matches(bytes, at: xmlStart, literal: "<?xml") {
            if let close = find(bytes, from: xmlStart + 5, literal: "?>") {
                let inner = latin1(bytes[(xmlStart + 5)..<close])
                if let value = attributeValue(named: "encoding", in: inner) {
                    results.append(makeDeclaration(kind: .xmlDeclaration, rawLabel: value, offset: xmlStart))
                }
            }
        }

        while i < n {
            guard bytes[i] == 0x3C else { i += 1; continue } // '<'
            if starts(bytes, at: i, with: "<!--") {
                if let end = find(bytes, from: i + 4, literal: "-->") {
                    i = end + 3
                } else {
                    break
                }
                continue
            }
            if matches(bytes, at: i, literal: "<meta"), i + 5 < n {
                let next = bytes[i + 5]
                if isWhitespace(next) || next == 0x2F || next == 0x3E {
                    let parsed = parseAttributes(bytes, from: i + 5)
                    var attrs: [String: String] = [:]
                    for (name, value) in parsed.attributes where attrs[name] == nil {
                        attrs[name] = value
                    }
                    let charsetAttr = attrs["charset"].map(trim)
                    var emittedCharsetLabel: String?
                    if let label = charsetAttr, !label.isEmpty {
                        results.append(makeDeclaration(kind: .metaCharset, rawLabel: label, offset: i))
                        emittedCharsetLabel = label
                    }
                    if let equiv = attrs["http-equiv"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                       equiv == "content-type",
                       let content = attrs["content"],
                       let label = charsetParameter(in: content) {
                        let trimmed = trim(label)
                        if !trimmed.isEmpty, emittedCharsetLabel == nil || emittedCharsetLabel?.lowercased() != trimmed.lowercased() {
                            results.append(makeDeclaration(kind: .metaHTTPEquiv, rawLabel: trimmed, offset: i))
                        }
                    }
                    i = max(parsed.end, i + 5)
                    continue
                }
            }
            i += 1
        }
        return results
    }

    private static func makeDeclaration(kind: HTMLCharsetDeclaration.Kind, rawLabel: String, offset: Int) -> HTMLCharsetDeclaration {
        HTMLCharsetDeclaration(
            kind: kind,
            rawLabel: rawLabel,
            resolvedEncoding: TextEncodingID(htmlLabel: rawLabel),
            byteOffset: offset
        )
    }

    private static func asciiLowercaseBytes(_ s: String) -> [UInt8] {
        Array(s.utf8).map { b in (b >= 0x41 && b <= 0x5A) ? b + 0x20 : b }
    }

    private static func charsetParameter(in content: String) -> String? {
        // ASCII-only lowercasing keeps byte indices aligned with the original UTF-8 bytes so the
        // returned label preserves the document's original casing.
        let original = Array(content.utf8)
        let lower = asciiLowercaseBytes(content)
        let needle = Array("charset".utf8)
        var i = 0
        while i + needle.count <= lower.count {
            if lower[i..<(i + needle.count)].elementsEqual(needle) {
                let beforeOK = i == 0 || isWhitespace(lower[i - 1]) || lower[i - 1] == 0x3B
                var j = i + needle.count
                while j < lower.count, isWhitespace(lower[j]) { j += 1 }
                if beforeOK, j < lower.count, lower[j] == 0x3D { // '='
                    j += 1
                    while j < lower.count, isWhitespace(lower[j]) { j += 1 }
                    guard j < lower.count else { return nil }
                    let quote = lower[j]
                    if quote == 0x22 || quote == 0x27 {
                        let start = j + 1
                        var k = start
                        while k < lower.count, lower[k] != quote { k += 1 }
                        return String(decoding: original[start..<min(k, original.count)], as: UTF8.self)
                    }
                    let start = j
                    var k = start
                    while k < lower.count, lower[k] != 0x3B, !isWhitespace(lower[k]), lower[k] != 0x22, lower[k] != 0x27 { k += 1 }
                    return String(decoding: original[start..<k], as: UTF8.self)
                }
            }
            i += 1
        }
        return nil
    }

    private static func attributeValue(named name: String, in text: String) -> String? {
        let lower = Array(text.lowercased().utf8)
        let needle = Array(name.lowercased().utf8)
        let original = Array(text.utf8)
        var i = 0
        while i + needle.count <= lower.count {
            if lower[i..<(i + needle.count)].elementsEqual(needle) {
                let beforeOK = i == 0 || isWhitespace(lower[i - 1])
                var j = i + needle.count
                while j < lower.count, isWhitespace(lower[j]) { j += 1 }
                if beforeOK, j < lower.count, lower[j] == 0x3D {
                    j += 1
                    while j < lower.count, isWhitespace(lower[j]) { j += 1 }
                    guard j < lower.count else { return nil }
                    let quote = lower[j]
                    if quote == 0x22 || quote == 0x27 {
                        let start = j + 1
                        var k = start
                        while k < lower.count, lower[k] != quote { k += 1 }
                        return latin1(original[start..<min(k, lower.count)])
                    }
                    let start = j
                    var k = start
                    while k < lower.count, !isWhitespace(lower[k]), lower[k] != 0x3F, lower[k] != 0x3E { k += 1 }
                    return latin1(original[start..<k])
                }
            }
            i += 1
        }
        return nil
    }

    private struct ParsedAttributes {
        let attributes: [(name: String, value: String)]
        let end: Int
    }

    private static func parseAttributes(_ bytes: [UInt8], from start: Int) -> ParsedAttributes {
        var attributes: [(name: String, value: String)] = []
        let n = bytes.count
        var i = start
        while i < n {
            while i < n, isWhitespace(bytes[i]) || bytes[i] == 0x2F { i += 1 } // '/' self closing
            guard i < n else { break }
            if bytes[i] == 0x3E { // '>'
                i += 1
                break
            }
            let nameStart = i
            while i < n, !isWhitespace(bytes[i]), bytes[i] != 0x3D, bytes[i] != 0x3E, bytes[i] != 0x2F { i += 1 }
            guard i > nameStart else { i += 1; continue }
            let name = latin1(bytes[nameStart..<i]).lowercased()
            while i < n, isWhitespace(bytes[i]) { i += 1 }
            var value = ""
            if i < n, bytes[i] == 0x3D { // '='
                i += 1
                while i < n, isWhitespace(bytes[i]) { i += 1 }
                guard i < n else { break }
                let quote = bytes[i]
                if quote == 0x22 || quote == 0x27 {
                    i += 1
                    let valueStart = i
                    while i < n, bytes[i] != quote { i += 1 }
                    // Tolerate a missing closing quote at end of buffer: use what was read.
                    value = latin1(bytes[valueStart..<i])
                    if i < n { i += 1 }
                } else {
                    let valueStart = i
                    while i < n, !isWhitespace(bytes[i]), bytes[i] != 0x3E { i += 1 }
                    value = latin1(bytes[valueStart..<i])
                }
            }
            attributes.append((name, value))
        }
        return ParsedAttributes(attributes: attributes, end: i)
    }

    // MARK: ASCII helpers

    private static func isWhitespace(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x0C
    }

    private static func trim(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func latin1(_ slice: ArraySlice<UInt8>) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(slice.count)
        for b in slice { scalars.append(Unicode.Scalar(b)) }
        return String(scalars)
    }

    private static func matches(_ bytes: [UInt8], at index: Int, literal: String) -> Bool {
        let lower = Array(literal.lowercased().utf8)
        guard index >= 0, index + lower.count <= bytes.count else { return false }
        for k in 0..<lower.count {
            var b = bytes[index + k]
            if b >= 0x41 && b <= 0x5A { b += 0x20 }
            if b != lower[k] { return false }
        }
        return true
    }

    private static func starts(_ bytes: [UInt8], at index: Int, with literal: String) -> Bool {
        let lit = Array(literal.utf8)
        guard index >= 0, index + lit.count <= bytes.count else { return false }
        return bytes[index..<(index + lit.count)].elementsEqual(lit)
    }

    private static func find(_ bytes: [UInt8], from start: Int, literal: String) -> Int? {
        let lit = Array(literal.utf8)
        guard lit.count > 0, start + lit.count <= bytes.count else { return nil }
        var i = start
        while i + lit.count <= bytes.count {
            if bytes[i..<(i + lit.count)].elementsEqual(lit) { return i }
            i += 1
        }
        return nil
    }
}
