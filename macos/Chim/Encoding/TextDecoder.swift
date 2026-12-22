import Foundation
import CoreFoundation

/// Error raised by the strict decoders. `.automatic` is never decoded and never silently replaced.
public enum TextDecodingError: Error, Equatable, Sendable, LocalizedError, CustomStringConvertible {
    case automaticNotResolved
    case malformedSequence(encoding: TextEncodingID, byteOffset: Int)

    public var errorDescription: String? {
        switch self {
        case .automaticNotResolved:
            return "Automatic is a selection, not a concrete encoding; resolve it before decoding."
        case let .malformedSequence(encoding, byteOffset):
            return "Invalid \(encoding.rawValue) byte sequence at offset \(byteOffset)."
        }
    }

    public var description: String { errorDescription ?? "decoding error" }
}

/// Result of decoding raw resource bytes. `text` is produced exactly once from `encoding`.
public struct DecodedText: Sendable, Equatable {
    /// Decoded Unicode text with a leading BOM (if any) removed.
    public let text: String
    /// The concrete encoding that produced `text`.
    public let encoding: TextEncodingID
    /// True when a byte order mark for `encoding` was present and stripped.
    public let hadByteOrderMark: Bool
    /// Number of single-byte code page slots that are undefined (mapped to C1 controls).
    public let undefinedByteCount: Int

    public init(text: String, encoding: TextEncodingID, hadByteOrderMark: Bool, undefinedByteCount: Int) {
        self.text = text
        self.encoding = encoding
        self.hadByteOrderMark = hadByteOrderMark
        self.undefinedByteCount = undefinedByteCount
    }
}

public enum ByteOrderMark: String, Sendable, Equatable, CaseIterable {
    case utf8
    case utf16LE
    case utf16BE

    public var encoding: TextEncodingID {
        switch self {
        case .utf8: return .utf8
        case .utf16LE: return .utf16LE
        case .utf16BE: return .utf16BE
        }
    }

    public var byteLength: Int {
        switch self {
        case .utf8: return 3
        case .utf16LE, .utf16BE: return 2
        }
    }
}

/// Strict, dependency-free decoders for every supported encoding.
///
/// Foundation/CoreFoundation is used only for the CJK mapping tables; byte-sequence validity is
/// checked here so malformed input is rejected instead of silently replaced. Single-byte code
/// pages are total (undefined slots become C1 controls and are counted in `undefinedByteCount`).
public enum TextDecoder {
    // MARK: Byte order marks

    public static func detectBOM(_ data: Data) -> ByteOrderMark? {
        let bytes = [UInt8](data.prefix(4))
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
            return .utf8
        }
        if bytes.count >= 2, bytes[0] == 0xFF, bytes[1] == 0xFE {
            // UTF-32LE BOM (FF FE 00 00) is not supported; do not report it as UTF-16LE.
            if bytes.count >= 4, bytes[2] == 0x00, bytes[3] == 0x00 { return nil }
            return .utf16LE
        }
        if bytes.count >= 2, bytes[0] == 0xFE, bytes[1] == 0xFF {
            if bytes.count >= 4, bytes[2] == 0x00, bytes[3] == 0x00 { return nil }
            return .utf16BE
        }
        return nil
    }

    // MARK: Public decoding

    /// Decodes `data` strictly as the concrete `encoding`. Strips a leading BOM matching the
    /// encoding. Throws `.automaticNotResolved` for `.automatic`; never falls back.
    public static func decode(_ data: Data, as encoding: TextEncodingID) throws -> DecodedText {
        guard encoding != .automatic else { throw TextDecodingError.automaticNotResolved }
        switch encoding {
        case .utf8:
            return try decodeUTF8(data)
        case .utf16LE:
            return try decodeUTF16(data, bigEndian: false)
        case .utf16BE:
            return try decodeUTF16(data, bigEndian: true)
        case .shiftJIS, .gb18030, .big5, .eucKR:
            return try decodeCJK(data, as: encoding)
        default:
            return decodeSingleByte(data, as: encoding)
        }
    }

    /// Convenience wrapper returning only the text.
    public static func decodeString(_ data: Data, as encoding: TextEncodingID) throws -> String {
        try decode(data, as: encoding).text
    }

    /// True if any byte is >= 0x80. Pure ASCII bytes carry no encoding evidence.
    public static func containsNonASCII(_ data: Data) -> Bool {
        data.contains { $0 >= 0x80 }
    }

    /// True if `data` is valid strict UTF-8 and contains at least one non-ASCII byte.
    public static func isValidNonASCIIUTF8(_ data: Data) -> Bool {
        guard containsNonASCII(data) else { return false }
        return (try? decodeUTF8(data)) != nil
    }

    // MARK: UTF-8

    private static func decodeUTF8(_ data: Data) throws -> DecodedText {
        let bytes = [UInt8](data)
        var hadBOM = false
        var start = 0
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
            hadBOM = true
            start = 3
        }
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(bytes.count)
        var i = start
        let n = bytes.count
        while i < n {
            let b0 = bytes[i]
            if b0 < 0x80 {
                scalars.append(Unicode.Scalar(b0))
                i += 1
                continue
            }
            let needed: Int
            var value: UInt32
            var lowerBound: UInt8 = 0x80
            var upperBound: UInt8 = 0xBF
            switch b0 {
            case 0xC2...0xDF:
                needed = 2
                value = UInt32(b0 & 0x1F)
            case 0xE0...0xEF:
                needed = 3
                value = UInt32(b0 & 0x0F)
                if b0 == 0xE0 { lowerBound = 0xA0 }
                if b0 == 0xED { upperBound = 0x9F }
            case 0xF0...0xF4:
                needed = 4
                value = UInt32(b0 & 0x07)
                if b0 == 0xF0 { lowerBound = 0x90 }
                if b0 == 0xF4 { upperBound = 0x8F }
            default:
                throw TextDecodingError.malformedSequence(encoding: .utf8, byteOffset: i)
            }
            guard i + needed <= n else {
                throw TextDecodingError.malformedSequence(encoding: .utf8, byteOffset: i)
            }
            for k in 1..<needed {
                let b = bytes[i + k]
                let low: UInt8 = (k == 1) ? lowerBound : 0x80
                let high: UInt8 = (k == 1) ? upperBound : 0xBF
                guard b >= low && b <= high else {
                    throw TextDecodingError.malformedSequence(encoding: .utf8, byteOffset: i)
                }
                value = (value << 6) | UInt32(b & 0x3F)
            }
            guard let scalar = Unicode.Scalar(value) else {
                throw TextDecodingError.malformedSequence(encoding: .utf8, byteOffset: i)
            }
            scalars.append(scalar)
            i += needed
        }
        return DecodedText(text: String(scalars), encoding: .utf8, hadByteOrderMark: hadBOM, undefinedByteCount: 0)
    }

    // MARK: UTF-16

    private static func decodeUTF16(_ data: Data, bigEndian: Bool) throws -> DecodedText {
        let encoding: TextEncodingID = bigEndian ? .utf16BE : .utf16LE
        let bytes = [UInt8](data)
        var hadBOM = false
        var start = 0
        if bytes.count >= 2 {
            if !bigEndian, bytes[0] == 0xFF, bytes[1] == 0xFE {
                hadBOM = true
                start = 2
            } else if bigEndian, bytes[0] == 0xFE, bytes[1] == 0xFF {
                hadBOM = true
                start = 2
            }
        }
        let remaining = bytes.count - start
        guard remaining % 2 == 0 else {
            throw TextDecodingError.malformedSequence(encoding: encoding, byteOffset: bytes.count - 1)
        }
        func unit(at offset: Int) -> UInt16 {
            let b0 = UInt16(bytes[offset])
            let b1 = UInt16(bytes[offset + 1])
            return bigEndian ? (b0 << 8) | b1 : (b1 << 8) | b0
        }
        var scalars = String.UnicodeScalarView()
        var i = start
        while i < bytes.count {
            let u = unit(at: i)
            if u >= 0xD800 && u <= 0xDBFF {
                guard i + 4 <= bytes.count else {
                    throw TextDecodingError.malformedSequence(encoding: encoding, byteOffset: i)
                }
                let low = unit(at: i + 2)
                guard low >= 0xDC00 && low <= 0xDFFF else {
                    throw TextDecodingError.malformedSequence(encoding: encoding, byteOffset: i)
                }
                let value = 0x10000 + ((UInt32(u) - 0xD800) << 10) + (UInt32(low) - 0xDC00)
                scalars.append(Unicode.Scalar(value)!)
                i += 4
            } else if u >= 0xDC00 && u <= 0xDFFF {
                throw TextDecodingError.malformedSequence(encoding: encoding, byteOffset: i)
            } else {
                scalars.append(Unicode.Scalar(u)!)
                i += 2
            }
        }
        return DecodedText(text: String(scalars), encoding: encoding, hadByteOrderMark: hadBOM, undefinedByteCount: 0)
    }

    // MARK: Single byte

    static func singleByteTable(for encoding: TextEncodingID) -> [UInt16]? {
        switch encoding {
        case .windows1250: return SingleByteTables.windows1250
        case .windows1251: return SingleByteTables.windows1251
        case .windows1252: return SingleByteTables.windows1252
        case .windows1253: return SingleByteTables.windows1253
        case .windows1254: return SingleByteTables.windows1254
        case .windows1255: return SingleByteTables.windows1255
        case .windows1256: return SingleByteTables.windows1256
        case .windows1257: return SingleByteTables.windows1257
        case .windows1258: return SingleByteTables.windows1258
        case .koi8R: return SingleByteTables.koi8r
        case .koi8U: return SingleByteTables.koi8u
        case .ibm866: return SingleByteTables.ibm866
        case .iso8859_1: return SingleByteTables.iso8859_1
        case .iso8859_5: return SingleByteTables.iso8859_5
        default: return nil
        }
    }

    private static func decodeSingleByte(_ data: Data, as encoding: TextEncodingID) -> DecodedText {
        guard let table = singleByteTable(for: encoding) else {
            return DecodedText(text: "", encoding: encoding, hadByteOrderMark: false, undefinedByteCount: 0)
        }
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(data.count)
        var undefinedCount = 0
        let undefinedSlots = SingleByteTables.undefinedSlots[encoding.rawValue] ?? []
        for byte in data {
            if byte < 0x80 {
                scalars.append(Unicode.Scalar(byte))
            } else {
                let value = table[Int(byte) - 0x80]
                if undefinedSlots.contains(byte) {
                    // Undefined slot in this code page: WHATWG-style C1 control.
                    undefinedCount += 1
                }
                scalars.append(Unicode.Scalar(value)!)
            }
        }
        return DecodedText(text: String(scalars), encoding: encoding, hadByteOrderMark: false, undefinedByteCount: undefinedCount)
    }

    // MARK: CJK

    /// CoreFoundation mapping for the four CJK decoders. Shift_JIS uses the Windows-31J (CP932)
    /// superset, EUC-KR uses the CP949 superset (WHATWG "euc-kr"), GB18030 uses GB18030-2000.
    static func foundationEncoding(for encoding: TextEncodingID) -> String.Encoding? {
        let cf: CFStringEncodings
        switch encoding {
        case .shiftJIS: cf = .dosJapanese
        case .gb18030: cf = .GB_18030_2000
        case .big5: cf = .big5
        case .eucKR: cf = .dosKorean
        default: return nil
        }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(cf.rawValue)))
    }

    private static func decodeCJK(_ data: Data, as encoding: TextEncodingID) throws -> DecodedText {
        let bytes = [UInt8](data)
        try validateCJKStructure(bytes, as: encoding)
        guard let foundation = foundationEncoding(for: encoding),
              let text = String(data: data, encoding: foundation),
              !text.unicodeScalars.contains("\u{FFFD}") else {
            // The whole-buffer conversion failed or produced a replacement character: locate the
            // first sequence Foundation cannot map and report it as malformed.
            let offset = firstUnmappableCJKOffset(bytes, as: encoding) ?? 0
            throw TextDecodingError.malformedSequence(encoding: encoding, byteOffset: offset)
        }
        return DecodedText(text: text, encoding: encoding, hadByteOrderMark: false, undefinedByteCount: 0)
    }

    private static func validateCJKStructure(_ bytes: [UInt8], as encoding: TextEncodingID) throws {
        var i = 0
        let n = bytes.count
        func fail(_ offset: Int) -> TextDecodingError {
            TextDecodingError.malformedSequence(encoding: encoding, byteOffset: offset)
        }
        while i < n {
            let b = bytes[i]
            switch encoding {
            case .shiftJIS:
                if b <= 0x7F || (b >= 0xA1 && b <= 0xDF) {
                    i += 1
                } else if (b >= 0x81 && b <= 0x9F) || (b >= 0xE0 && b <= 0xFC) {
                    guard i + 1 < n else { throw fail(i) }
                    let t = bytes[i + 1]
                    guard (t >= 0x40 && t <= 0x7E) || (t >= 0x80 && t <= 0xFC) else { throw fail(i) }
                    i += 2
                } else {
                    throw fail(i)
                }
            case .gb18030:
                if b <= 0x7F {
                    i += 1
                } else if b >= 0x81 && b <= 0xFE {
                    guard i + 1 < n else { throw fail(i) }
                    let t = bytes[i + 1]
                    if (t >= 0x40 && t <= 0x7E) || (t >= 0x80 && t <= 0xFE) {
                        i += 2
                    } else if t >= 0x30 && t <= 0x39 {
                        guard i + 3 < n else { throw fail(i) }
                        let t3 = bytes[i + 2]
                        let t4 = bytes[i + 3]
                        guard t3 >= 0x81 && t3 <= 0xFE, t4 >= 0x30 && t4 <= 0x39 else { throw fail(i) }
                        let linear = (((Int(b) - 0x81) * 10 + (Int(t) - 0x30)) * 126 + (Int(t3) - 0x81)) * 10 + (Int(t4) - 0x30)
                        // GB18030 four-byte pointers: 0...39419 map to the BMP, 189000...1237575
                        // map to supplementary planes. The pointer gap is unassigned.
                        let validBMP = linear <= 39419
                        let validSupplementary = linear >= 189000 && linear <= 1237575
                        guard validBMP || validSupplementary else { throw fail(i) }
                        i += 4
                    } else {
                        throw fail(i)
                    }
                } else {
                    throw fail(i)
                }
            case .big5:
                if b <= 0x7F {
                    i += 1
                } else if b >= 0x81 && b <= 0xFE {
                    guard i + 1 < n else { throw fail(i) }
                    let t = bytes[i + 1]
                    guard (t >= 0x40 && t <= 0x7E) || (t >= 0xA1 && t <= 0xFE) else { throw fail(i) }
                    i += 2
                } else {
                    throw fail(i)
                }
            case .eucKR:
                if b <= 0x7F {
                    i += 1
                } else if b >= 0x81 && b <= 0xFE {
                    guard i + 1 < n else { throw fail(i) }
                    let t = bytes[i + 1]
                    let validTrail = (t >= 0x41 && t <= 0x5A) || (t >= 0x61 && t <= 0x7A) || (t >= 0x81 && t <= 0xFE)
                    guard validTrail else { throw fail(i) }
                    i += 2
                } else {
                    throw fail(i)
                }
            default:
                i += 1
            }
        }
    }

    /// Finds the first structurally valid sequence that Foundation cannot map. Used only when the
    /// whole-buffer conversion failed, so it can afford per-sequence conversion.
    private static func firstUnmappableCJKOffset(_ bytes: [UInt8], as encoding: TextEncodingID) -> Int? {
        guard let foundation = foundationEncoding(for: encoding) else { return nil }
        var i = 0
        let n = bytes.count
        while i < n {
            let length: Int
            switch encoding {
            case .shiftJIS:
                let b = bytes[i]
                length = (b <= 0x7F || (b >= 0xA1 && b <= 0xDF)) ? 1 : 2
            case .gb18030:
                let b = bytes[i]
                if b <= 0x7F { length = 1 }
                else if i + 1 < n, bytes[i + 1] >= 0x30 && bytes[i + 1] <= 0x39 { length = 4 }
                else { length = 2 }
            default:
                length = bytes[i] <= 0x7F ? 1 : 2
            }
            let end = min(i + length, n)
            let slice = Data(bytes[i..<end])
            if let s = String(data: slice, encoding: foundation), !s.unicodeScalars.contains("\u{FFFD}") {
                i = end
            } else {
                return i
            }
        }
        return nil
    }
}
