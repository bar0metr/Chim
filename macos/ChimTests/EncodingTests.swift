import XCTest
import CoreFoundation
@testable import Chim

// Shared helpers for the encoding/navigation/legacy test files.
func encodingTestData(hex: String) -> Data {
    let cleaned = hex.filter { !$0.isWhitespace }
    var data = Data(capacity: cleaned.count / 2)
    var index = cleaned.startIndex
    while index < cleaned.endIndex {
        let next = cleaned.index(index, offsetBy: 2)
        data.append(UInt8(cleaned[index..<next], radix: 16)!)
        index = next
    }
    return data
}

func encodingTestData(_ bytes: [UInt8]) -> Data {
    Data(bytes)
}

func encodingTestData(base64: String) -> Data {
    Data(base64Encoded: base64)!
}

final class EncodingTests: XCTestCase {
    // MARK: Identifiers and localization metadata

    func testStableIdentifiersAndLocalizationKeys() {
        XCTAssertEqual(TextEncodingID.automatic.rawValue, "automatic")
        XCTAssertEqual(TextEncodingID.utf8.rawValue, "utf-8")
        XCTAssertEqual(TextEncodingID.utf16LE.rawValue, "utf-16le")
        XCTAssertEqual(TextEncodingID.utf16BE.rawValue, "utf-16be")
        XCTAssertEqual(TextEncodingID.windows1251.rawValue, "windows-1251")
        XCTAssertEqual(TextEncodingID.koi8R.rawValue, "koi8-r")
        XCTAssertEqual(TextEncodingID.koi8U.rawValue, "koi8-u")
        XCTAssertEqual(TextEncodingID.ibm866.rawValue, "ibm866")
        XCTAssertEqual(TextEncodingID.iso8859_1.rawValue, "iso-8859-1")
        XCTAssertEqual(TextEncodingID.iso8859_5.rawValue, "iso-8859-5")
        XCTAssertEqual(TextEncodingID.shiftJIS.rawValue, "shift_jis")
        XCTAssertEqual(TextEncodingID.gb18030.rawValue, "gb18030")
        XCTAssertEqual(TextEncodingID.big5.rawValue, "big5")
        XCTAssertEqual(TextEncodingID.eucKR.rawValue, "euc-kr")

        XCTAssertEqual(TextEncodingID.concreteEncodings.count, 21)
        XCTAssertEqual(TextEncodingID.allCases.count, 22)
        XCTAssertFalse(TextEncodingID.concreteEncodings.contains(.automatic))
        XCTAssertTrue(TextEncodingID.automatic.isAutomatic)
        XCTAssertFalse(TextEncodingID.automatic.isConcrete)
        XCTAssertTrue(TextEncodingID.windows1251.isConcrete)

        // Raw persistence IDs, localization keys and English display names are separate values.
        let keys = TextEncodingID.allCases.map(\.localizationKey)
        XCTAssertEqual(Set(keys).count, keys.count)
        XCTAssertEqual(Set(TextEncodingID.allCases.map(\.rawValue)).count, TextEncodingID.allCases.count)
        XCTAssertEqual(TextEncodingID.automatic.localizationKey, "encoding.automatic")
        XCTAssertEqual(TextEncodingID.windows1251.localizationKey, "encoding.windows1251")
        XCTAssertEqual(TextEncodingID.windows1251.englishDisplayName, "Windows-1251")
        XCTAssertEqual(TextEncodingID.iso8859_5.englishDisplayName, "ISO-8859-5")
        XCTAssertEqual(TextEncodingID.shiftJIS.englishDisplayName, "Shift_JIS")
        XCTAssertEqual(TextEncodingID.eucKR.englishDisplayName, "EUC-KR")
        XCTAssertEqual(TextEncodingID.eucKR.ianaName, "euc-kr")
        for encoding in TextEncodingID.allCases {
            XCTAssertFalse(encoding.englishDisplayName.isEmpty)
            XCTAssertNotEqual(encoding.localizationKey, encoding.rawValue)
        }
        XCTAssertEqual(TextEncodingID.effectiveDescription(selection: .automatic, resolved: .windows1251), "Automatic (Windows-1251)")
        XCTAssertEqual(TextEncodingID.effectiveDescription(selection: .utf8, resolved: .windows1251), "UTF-8")
        XCTAssertEqual(TextEncodingID.effectiveDescription(selection: .automatic, resolved: nil), "Automatic")

        // Charset label aliases resolve to concrete encodings, never to Automatic.
        XCTAssertEqual(TextEncodingID(htmlLabel: "Windows-1251"), .windows1251)
        XCTAssertEqual(TextEncodingID(htmlLabel: " cp1251 "), .windows1251)
        XCTAssertEqual(TextEncodingID(htmlLabel: "utf8"), .utf8)
        XCTAssertEqual(TextEncodingID(htmlLabel: "UTF-8"), .utf8)
        XCTAssertEqual(TextEncodingID(htmlLabel: "unicode-1-1-utf-8"), .utf8)
        XCTAssertEqual(TextEncodingID(htmlLabel: "Shift-JIS"), .shiftJIS)
        XCTAssertEqual(TextEncodingID(htmlLabel: "windows-31j"), .shiftJIS)
        XCTAssertEqual(TextEncodingID(htmlLabel: "gbk"), .gb18030)
        XCTAssertEqual(TextEncodingID(htmlLabel: "big5-hkscs"), .big5)
        XCTAssertEqual(TextEncodingID(htmlLabel: "ks_c_5601-1987"), .eucKR)
        XCTAssertEqual(TextEncodingID(htmlLabel: "koi8_r"), .koi8R)
        XCTAssertEqual(TextEncodingID(htmlLabel: "cp866"), .ibm866)
        XCTAssertEqual(TextEncodingID(htmlLabel: "iso-8859-5"), .iso8859_5)
        XCTAssertEqual(TextEncodingID(htmlLabel: "iso-8859-1"), .iso8859_1)
        XCTAssertEqual(TextEncodingID(htmlLabel: "latin1"), .iso8859_1)
        XCTAssertEqual(TextEncodingID(htmlLabel: "windows-1252"), .windows1252)
        XCTAssertNil(TextEncodingID(htmlLabel: "automatic"))
        XCTAssertNil(TextEncodingID(htmlLabel: "x-made-up-encoding"))
        XCTAssertNil(TextEncodingID(htmlLabel: ""))
    }

    func testNavigationSelectionInheritancePolicy() {
        XCTAssertEqual(
            EncodingSelectionPolicy.effectiveNavigationSelection(navigation: .koi8R, document: .utf8),
            .koi8R
        )
        XCTAssertEqual(
            EncodingSelectionPolicy.effectiveNavigationSelection(navigation: .automatic, document: .windows1251),
            .windows1251
        )
        XCTAssertEqual(
            EncodingSelectionPolicy.effectiveNavigationSelection(navigation: .automatic, document: .automatic),
            .automatic
        )
    }

    // MARK: Decoders

    private let decoderVectors: [(encoding: TextEncodingID, bytes: [UInt8], expected: String)] = [
        (TextEncodingID.windows1250, [0x50, 0xF8, 0xED, 0x6C, 0x69, 0x9A, 0x20, 0x9E, 0x6C, 0x75, 0x9D, 0x6F, 0x75, 0xE8, 0x6B, 0xFD, 0x20, 0x6B, 0xF9, 0xF2, 0x20, 0xFA, 0x70, 0xEC, 0x6C, 0x20, 0xEF, 0xE1, 0x62, 0x65, 0x6C, 0x73, 0x6B, 0xE9, 0x20, 0xF3, 0x64, 0x79, 0x2E], "Příliš žluťoučký kůň úpěl ďábelské ódy."),
        (TextEncodingID.windows1251, [0xCF, 0xF0, 0xE8, 0xE2, 0xE5, 0xF2, 0x2C, 0x20, 0xEC, 0xE8, 0xF0, 0x21, 0x20, 0xA8, 0xEB, 0xEA, 0xE0, 0x20, 0x97, 0x20, 0xAB, 0xF2, 0xE5, 0xF1, 0xF2, 0xBB, 0x20, 0xB9, 0x31, 0x2E], "Привет, мир! Ёлка — «тест» №1."),
        (TextEncodingID.windows1252, [0x43, 0x61, 0x66, 0xE9, 0x20, 0x80, 0x20, 0x97, 0x20, 0x93, 0x71, 0x75, 0x6F, 0x74, 0x65, 0x64, 0x94, 0x85], "Café € — “quoted”…"),
        (TextEncodingID.windows1253, [0xC3, 0xE5, 0xE9, 0xDC, 0x20, 0xF3, 0xEF, 0xF5, 0x20, 0xCA, 0xFC, 0xF3, 0xEC, 0xE5, 0x21], "Γειά σου Κόσμε!"),
        (TextEncodingID.windows1254, [0x54, 0xFC, 0x72, 0x6B, 0xE7, 0x65, 0x20, 0xFE, 0xF0, 0xFC, 0xFD, 0xF6, 0xE7, 0x20, 0xDD, 0x73, 0x74, 0x61, 0x6E, 0x62, 0x75, 0x6C], "Türkçe şğüıöç İstanbul"),
        (TextEncodingID.windows1255, [0xF9, 0xEC, 0xE5, 0xED, 0x20, 0xF2, 0xE5, 0xEC, 0xED], "שלום עולם"),
        (TextEncodingID.windows1256, [0xE3, 0xD1, 0xCD, 0xC8, 0xC7, 0x20, 0xC8, 0xC7, 0xE1, 0xDA, 0xC7, 0xE1, 0xE3], "مرحبا بالعالم"),
        (TextEncodingID.windows1257, [0x4C, 0x61, 0x74, 0x76, 0x69, 0x65, 0xF0, 0x75, 0x20, 0xE2, 0xE7, 0xEE, 0xF4, 0xFB, 0x20, 0xED, 0xEF, 0xF2, 0xEC], "Latviešu āēīōū ķļņģ"),
        (TextEncodingID.windows1258, [0x54, 0x69, 0xEA, 0x6E, 0x67, 0x20, 0x56, 0x69, 0xEA, 0x74, 0x20, 0x6E, 0x61, 0x6D, 0x20, 0x83, 0xEA], "Ti\u{EA}ng Vi\u{EA}t nam \u{192}\u{EA}"),
        (TextEncodingID.koi8R, [0xF0, 0xD2, 0xC9, 0xD7, 0xC5, 0xD4, 0x2C, 0x20, 0xCD, 0xC9, 0xD2, 0x21], "Привет, мир!"),
        (TextEncodingID.koi8U, [0xF0, 0xD2, 0xC9, 0xD7, 0xA6, 0xD4, 0x2C, 0x20, 0xD3, 0xD7, 0xA6, 0xD4, 0x21], "Привіт, світ!"),
        (TextEncodingID.ibm866, [0x8F, 0xE0, 0xA8, 0xA2, 0xA5, 0xE2, 0x2C, 0x20, 0xAC, 0xA8, 0xE0, 0x21], "Привет, мир!"),
        (TextEncodingID.iso8859_1, [0x43, 0x61, 0x66, 0xE9, 0x20, 0xA3, 0x31, 0x30, 0x30, 0x20, 0x6E, 0x61, 0xEF, 0x76, 0x65], "Café £100 naïve"),
        (TextEncodingID.iso8859_5, [0xBF, 0xE0, 0xD8, 0xD2, 0xD5, 0xE2, 0x2C, 0x20, 0xDC, 0xD8, 0xE0, 0x21], "Привет, мир!"),
        (TextEncodingID.shiftJIS, [0x93, 0xFA, 0x96, 0x7B, 0x8C, 0xEA, 0x82, 0xCC, 0x83, 0x65, 0x83, 0x58, 0x83, 0x67], "日本語のテスト"),
        (TextEncodingID.gb18030, [0xD6, 0xD0, 0xCE, 0xC4, 0xB2, 0xE2, 0xCA, 0xD4, 0x20, 0x94, 0x39, 0xFC, 0x36], "中文测试 😀"),
        (TextEncodingID.big5, [0xA4, 0xA4, 0xA4, 0xE5, 0xB4, 0xFA, 0xB8, 0xD5], "中文測試"),
        (TextEncodingID.eucKR, [0xC7, 0xD1, 0xB1, 0xDB, 0x20, 0xC5, 0xD7, 0xBD, 0xBA, 0xC6, 0xAE], "한글 테스트"),
    ]

    func testEveryConcreteDecoderWithKnownByteVectors() throws {
        let covered = Set(decoderVectors.map(\.encoding))
        XCTAssertEqual(covered, Set(TextEncodingID.concreteEncodings).subtracting([.utf8, .utf16LE, .utf16BE]))
        for vector in decoderVectors {
            let decoded = try TextDecoder.decode(Data(vector.bytes), as: vector.encoding)
            XCTAssertEqual(decoded.text, vector.expected, "vector failed for \(vector.encoding.rawValue)")
            XCTAssertEqual(decoded.encoding, vector.encoding)
            XCTAssertFalse(decoded.hadByteOrderMark)
            XCTAssertEqual(decoded.undefinedByteCount, 0, "unexpected undefined bytes in \(vector.encoding.rawValue)")
        }

        // UTF-8 including multi-byte scripts and astral plane.
        let utf8Text = "Привет, 世界 😀"
        let utf8 = try TextDecoder.decode(Data(utf8Text.utf8), as: .utf8)
        XCTAssertEqual(utf8.text, utf8Text)

        // UTF-16LE/BE, with and without a BOM.
        let le = encodingTestData(hex: "1F 04 40 04 38 04 32 04 35 04 42 04 20 00 3D D8 00 DE")
        let be = encodingTestData(hex: "04 1F 04 40 04 38 04 32 04 35 04 42 00 20 D8 3D DE 00")
        XCTAssertEqual(try TextDecoder.decode(le, as: .utf16LE).text, "Привет 😀")
        XCTAssertEqual(try TextDecoder.decode(be, as: .utf16BE).text, "Привет 😀")
        let leWithBOM = try TextDecoder.decode(Data([0xFF, 0xFE]) + le, as: .utf16LE)
        XCTAssertEqual(leWithBOM.text, "Привет 😀")
        XCTAssertTrue(leWithBOM.hadByteOrderMark)
        let beWithBOM = try TextDecoder.decode(Data([0xFE, 0xFF]) + be, as: .utf16BE)
        XCTAssertEqual(beWithBOM.text, "Привет 😀")
        XCTAssertTrue(beWithBOM.hadByteOrderMark)
        // A mismatched BOM is data, not stripped for the other endianness.
        XCTAssertNotEqual(try TextDecoder.decode(Data([0xFF, 0xFE]) + le, as: .utf16BE).text, "Привет 😀")

        // UTF-8 BOM is stripped.
        let utf8BOM = try TextDecoder.decode(Data([0xEF, 0xBB, 0xBF]) + Data("test".utf8), as: .utf8)
        XCTAssertEqual(utf8BOM.text, "test")
        XCTAssertTrue(utf8BOM.hadByteOrderMark)
        XCTAssertEqual(TextDecoder.detectBOM(Data([0xEF, 0xBB, 0xBF, 0x41])), .utf8)
        XCTAssertEqual(TextDecoder.detectBOM(Data([0xFF, 0xFE, 0x41, 0x00])), .utf16LE)
        XCTAssertEqual(TextDecoder.detectBOM(Data([0xFE, 0xFF, 0x00, 0x41])), .utf16BE)
        // UTF-32 BOMs are unsupported and must not be misreported as UTF-16.
        XCTAssertNil(TextDecoder.detectBOM(Data([0xFF, 0xFE, 0x00, 0x00])))
        XCTAssertNil(TextDecoder.detectBOM(Data([0xFE, 0xFF, 0x00, 0x00])))
    }

    func testMalformedSequencesAreRejected() {
        let cases: [(TextEncodingID, [UInt8], Int)] = [
            (.utf8, [0xC0, 0xAF], 0),                          // overlong
            (.utf8, [0xE2, 0x82], 0),                          // truncated 3-byte
            (.utf8, [0x80], 0),                                // stray continuation
            (.utf8, [0xED, 0xA0, 0x80], 0),                    // surrogate
            (.utf8, [0xF4, 0x90, 0x80, 0x80], 0),              // > U+10FFFF
            (.utf8, [0x41, 0xE2, 0x82, 0xAC, 0xFF], 4),
            (.utf16LE, [0x41, 0x00, 0x42], 2),                 // odd length
            (.utf16LE, [0x00, 0xD8, 0x41, 0x00], 0),           // lone high surrogate
            (.utf16LE, [0x00, 0xDC], 0),                       // lone low surrogate
            (.utf16BE, [0xD8, 0x00, 0x00, 0x41], 0),           // lone high surrogate BE
            (.utf16BE, [0xDC, 0x00], 0),                       // lone low surrogate BE
            (.shiftJIS, [0x93], 0),                            // truncated lead
            (.shiftJIS, [0x93, 0x20], 0),                      // invalid trail
            (.shiftJIS, [0x80], 0),                            // invalid single byte
            (.shiftJIS, [0x41, 0xFD], 1),
            (.gb18030, [0x80], 0),
            (.gb18030, [0xD6], 0),
            (.gb18030, [0x81, 0x30, 0x81], 0),
            (.gb18030, [0x81, 0x30, 0x41, 0x30], 0),
            (.gb18030, [0xFE, 0x39, 0xFE, 0x39], 0),           // out of four-byte range
            (.gb18030, [0x84, 0x31, 0xA4, 0x37], 0),           // unassigned pointer -> U+FFFD in ICU
            (.gb18030, [0x41, 0xA1, 0xFF], 1),
            (.big5, [0x81], 0),
            (.big5, [0xA4, 0x7F], 0),
            (.big5, [0xA4, 0xA0], 0),
            (.big5, [0x80], 0),
            (.big5, [0x41, 0x81, 0x40], 1),
            (.eucKR, [0x80], 0),
            (.eucKR, [0xC7, 0x20], 0),
            (.eucKR, [0xC7], 0),
            (.eucKR, [0x41, 0xC7, 0x20], 1),
        ]
        for (encoding, bytes, offset) in cases {
            XCTAssertThrowsError(try TextDecoder.decode(Data(bytes), as: encoding), "expected rejection for \(encoding.rawValue) \(bytes)") { error in
                XCTAssertEqual(error as? TextDecodingError, .malformedSequence(encoding: encoding, byteOffset: offset), "wrong error for \(encoding.rawValue) \(bytes)")
            }
        }
        XCTAssertThrowsError(try TextDecoder.decode(Data("abc".utf8), as: .automatic)) { error in
            XCTAssertEqual(error as? TextDecodingError, .automaticNotResolved)
        }
        // Valid CP949 extension bytes are accepted by the EUC-KR decoder.
        XCTAssertEqual(try TextDecoder.decode(Data([0x81, 0x41]), as: .eucKR).text, "\u{AC02}")
        // Shift_JIS half-width katakana single bytes are valid.
        XCTAssertEqual(try TextDecoder.decode(Data([0xB1]), as: .shiftJIS).text, "\u{FF71}")
        // GB18030 four-byte supplementary and boundary pointers.
        XCTAssertEqual(try TextDecoder.decode(encodingTestData(hex: "94 39 FC 36"), as: .gb18030).text, "😀")
        XCTAssertEqual(try TextDecoder.decode(encodingTestData(hex: "90 30 81 30"), as: .gb18030).text, "\u{10000}")
        XCTAssertEqual(try TextDecoder.decode(encodingTestData(hex: "E3 32 9A 35"), as: .gb18030).text, "\u{10FFFF}")
        XCTAssertEqual(try TextDecoder.decode(encodingTestData(hex: "81 30 81 30"), as: .gb18030).text, "\u{0080}")
    }

    func testSingleByteUndefinedBytesBecomeCountedControls() throws {
        let cp1251 = try TextDecoder.decode(Data([0x41, 0x98, 0x42]), as: .windows1251)
        XCTAssertEqual(cp1251.text, "A\u{0098}B")
        XCTAssertEqual(cp1251.undefinedByteCount, 1)

        let cp1252 = try TextDecoder.decode(Data([0x81, 0x8D, 0x8F, 0x90, 0x9D]), as: .windows1252)
        XCTAssertEqual(cp1252.undefinedByteCount, 5)
        XCTAssertEqual(cp1252.text.unicodeScalars.map(\.value), [0x81, 0x8D, 0x8F, 0x90, 0x9D])

        // ISO-8859-1 defines the C1 range, so it is not "undefined".
        let latin1 = try TextDecoder.decode(Data([0x98]), as: .iso8859_1)
        XCTAssertEqual(latin1.text, "\u{0098}")
        XCTAssertEqual(latin1.undefinedByteCount, 0)

        // Windows-1252 maps 0x80..0x9F typographic punctuation.
        let cp1252Punctuation = try TextDecoder.decode(Data([0x80, 0x85, 0x93, 0x94, 0x97, 0x99]), as: .windows1252)
        XCTAssertEqual(cp1252Punctuation.text, "€…“”—™")
    }

    // MARK: Manual selection guarantees

    func testManualSelectionsNeverFallBack() throws {
        let cp1251Bytes = encodingTestData(hex: "CE E1 E7 EE F0") // Обзор in CP1251
        let primary = EncodingSample(
            path: "/Intro.html",
            data: Data("<html><head><meta charset=\"windows-1251\"></head><body>Привет</body></html>".data(using: .windowsCP1251)!)
        )
        let detector = TextEncodingDetector(samples: [primary], hints: EncodingHints(systemLocale: 0x0419))

        // Manual document override is returned even when it contradicts every piece of evidence.
        let forced = detector.detectArticle(data: cp1251Bytes, override: .utf8)
        XCTAssertEqual(forced.encoding, .utf8)
        XCTAssertEqual(forced.source, .manualSelection)
        XCTAssertEqual(forced.selection, .utf8)
        XCTAssertEqual(forced.confidence, .certain)
        XCTAssertTrue(forced.isManualOverride)
        XCTAssertFalse(forced.isFallback)
        // Decoding with the forced choice fails loudly instead of falling back.
        XCTAssertThrowsError(try TextDecoder.decode(cp1251Bytes, as: forced.encoding))

        let forcedDoc = detector.detectDocument(override: .windows1252)
        XCTAssertEqual(forcedDoc.encoding, .windows1252)
        XCTAssertEqual(forcedDoc.source, .manualSelection)
        XCTAssertEqual(forcedDoc.selection, .windows1252)

        let navForced = detector.detectNavigation(samples: [], navigationSelection: .koi8R, documentSelection: .windows1251)
        XCTAssertEqual(navForced.encoding, .koi8R)
        XCTAssertEqual(navForced.source, .manualSelection)
        XCTAssertEqual(navForced.selection, .koi8R)

        // Navigation Automatic inherits a manual Document choice.
        let navInherited = detector.detectNavigation(samples: [], navigationSelection: .automatic, documentSelection: .windows1251)
        XCTAssertEqual(navInherited.encoding, .windows1251)
        XCTAssertEqual(navInherited.source, .inheritedManualDocument)
        XCTAssertEqual(navInherited.selection, .automatic)
        XCTAssertTrue(navInherited.isManualOverride)

        // A manual navigation choice is not replaced by an in-band declaration in the resource.
        let sitemap = EncodingSample(
            path: "/toc.hhc",
            data: Data("<meta charset=\"utf-8\"><UL><LI><OBJECT type=\"text/sitemap\"><param name=\"Name\" value=\"x\"></OBJECT></UL>".utf8),
            kind: .sitemap
        )
        let navManual = detector.detectNavigation(samples: [sitemap], navigationSelection: .windows1251, documentSelection: .automatic)
        XCTAssertEqual(navManual.encoding, .windows1251)
        XCTAssertEqual(navManual.source, .manualSelection)
        let navInheritedManual = detector.detectNavigation(samples: [sitemap], navigationSelection: .automatic, documentSelection: .koi8R)
        XCTAssertEqual(navInheritedManual.encoding, .koi8R)
        XCTAssertEqual(navInheritedManual.source, .inheritedManualDocument)

        // A resource-level navigation decision honours a manual selection too.
        let manualResource = detector.detectNavigationResource(
            data: Data([0xFF, 0xFF]),
            navigationSelection: .big5,
            documentSelection: .automatic
        )
        XCTAssertEqual(manualResource.encoding, .big5)
        XCTAssertEqual(manualResource.source, .manualSelection)
    }

    // MARK: Sniffing

    func testHTMLCharsetSniffing() {
        let meta = HTMLCharsetSniffer.declarations(in: Data(#"<html><head><META CHARSET='Windows-1251'></head>"#.utf8))
        XCTAssertEqual(meta.count, 1)
        XCTAssertEqual(meta[0].kind, .metaCharset)
        XCTAssertEqual(meta[0].rawLabel, "Windows-1251")
        XCTAssertEqual(meta[0].resolvedEncoding, .windows1251)
        XCTAssertEqual(meta[0].byteOffset, 12)

        let httpEquiv = HTMLCharsetSniffer.declarations(in: Data(#"<meta content="text/html; charset=KOI8-R" http-equiv="Content-Type">"#.utf8))
        XCTAssertEqual(httpEquiv.count, 1)
        XCTAssertEqual(httpEquiv[0].kind, .metaHTTPEquiv)
        XCTAssertEqual(httpEquiv[0].rawLabel, "KOI8-R")
        XCTAssertEqual(httpEquiv[0].resolvedEncoding, .koi8R)

        let unquoted = HTMLCharsetSniffer.declarations(in: Data("<meta http-equiv=content-type content='text/html;charset=\"Shift_JIS\"'>".utf8))
        XCTAssertEqual(unquoted.count, 1)
        XCTAssertEqual(unquoted[0].kind, .metaHTTPEquiv)
        XCTAssertEqual(unquoted[0].rawLabel, "Shift_JIS")
        XCTAssertEqual(unquoted[0].resolvedEncoding, .shiftJIS)

        // Comments are skipped; a later real declaration is still found.
        let commented = HTMLCharsetSniffer.declarations(in: Data(#"<!-- <meta charset="utf-8"> --><meta charset="windows-1251">"#.utf8))
        XCTAssertEqual(commented.count, 1)
        XCTAssertEqual(commented[0].resolvedEncoding, .windows1251)

        // Leading XML declaration.
        let xml = HTMLCharsetSniffer.declarations(in: Data(#"<?xml version="1.0" encoding="windows-1250"?><html></html>"#.utf8))
        XCTAssertEqual(xml.count, 1)
        XCTAssertEqual(xml[0].kind, .xmlDeclaration)
        XCTAssertEqual(xml[0].resolvedEncoding, .windows1250)

        // Unsupported labels are recorded but do not resolve to an encoding.
        let unsupported = HTMLCharsetSniffer.declarations(in: Data(#"<meta charset="x-made-up-42">"#.utf8))
        XCTAssertEqual(unsupported.count, 1)
        XCTAssertNil(unsupported[0].resolvedEncoding)

        // Both charset and http-equiv pragma on one tag: conflicting declarations are both reported.
        let both = HTMLCharsetSniffer.declarations(in: Data(#"<meta charset="windows-1251" http-equiv="Content-Type" content="text/html; charset=utf-8">"#.utf8))
        XCTAssertEqual(both.count, 2)
        XCTAssertEqual(both[0].resolvedEncoding, .windows1251)
        XCTAssertEqual(both[1].resolvedEncoding, .utf8)

        // Prescan limit: declarations beyond the limit are not seen unless the limit is raised.
        let padded = String(repeating: "a", count: 5000) + #"<meta charset="windows-1251">"#
        XCTAssertTrue(HTMLCharsetSniffer.declarations(in: Data(padded.utf8)).isEmpty)
        XCTAssertEqual(HTMLCharsetSniffer.declarations(in: Data(padded.utf8), limit: 6000).first?.resolvedEncoding, .windows1251)

        // charset parameter without an http-equiv content-type pragma is not a declaration.
        XCTAssertTrue(HTMLCharsetSniffer.declarations(in: Data(#"<meta name="description" content="charset=windows-1251">"#.utf8)).isEmpty)
    }

    // MARK: Detection pipeline

    private func htmlData(_ html: String, encoding: String.Encoding) -> Data {
        XCTAssertNotNil(html.data(using: encoding))
        return html.data(using: encoding) ?? Data()
    }

    func testBOMAndDeclarationAndStrictUTF8Pipeline() throws {
        let cp1251HTML = htmlData("<html><head><meta charset=\"windows-1251\"></head><body>Привет</body></html>", encoding: .windowsCP1251)
        let detector = TextEncodingDetector(samples: [EncodingSample(path: "/Intro.html", data: cp1251HTML)], hints: EncodingHints(systemLocale: 0x0419))

        // In-band declaration.
        let declared = detector.detectArticle(data: cp1251HTML)
        XCTAssertEqual(declared.encoding, .windows1251)
        XCTAssertEqual(declared.source, .inBandDeclaration)
        XCTAssertEqual(declared.declaredLabel, "windows-1251")
        XCTAssertEqual(declared.confidence, .high)
        XCTAssertFalse(declared.isFallback)

        // http-equiv declaration.
        let httpEquivHTML = htmlData("<html><head><meta http-equiv=\"Content-Type\" content=\"text/html; charset=windows-1251\"></head><body>Привет</body></html>", encoding: .windowsCP1251)
        let viaEquiv = detector.detectArticle(data: httpEquivHTML)
        XCTAssertEqual(viaEquiv.encoding, .windows1251)
        XCTAssertEqual(viaEquiv.source, .inBandDeclaration)
        XCTAssertEqual(viaEquiv.declaredLabel, "windows-1251")

        // Literal iso-8859-1 declaration maps to ISO-8859-1 (not silently to Windows-1252).
        let latinHTML = Data("<html><head><meta charset=\"iso-8859-1\"></head><body>Café</body></html>".data(using: .isoLatin1)!)
        let latin = detector.detectArticle(data: latinHTML)
        XCTAssertEqual(latin.encoding, .iso8859_1)
        XCTAssertEqual(latin.source, .inBandDeclaration)

        // Strict non-ASCII UTF-8 without any declaration.
        let utf8HTML = Data("<html><body>Привет мир</body></html>".utf8)
        let strictUTF8 = detector.detectArticle(data: utf8HTML)
        XCTAssertEqual(strictUTF8.encoding, .utf8)
        XCTAssertEqual(strictUTF8.source, .strictUTF8)
        XCTAssertEqual(strictUTF8.confidence, .high)

        // Valid UTF-8 BOM beats a conflicting declaration.
        let bomHTML = Data([0xEF, 0xBB, 0xBF]) + Data("<meta charset=\"windows-1251\"><p>Привет</p>".utf8)
        let bom = detector.detectArticle(data: bomHTML)
        XCTAssertEqual(bom.encoding, .utf8)
        XCTAssertEqual(bom.source, .byteOrderMark)
        XCTAssertEqual(bom.confidence, .certain)

        // UTF-16LE / UTF-16BE BOMs.
        let utf16LE = Data([0xFF, 0xFE]) + "<p>Привет</p>".data(using: .utf16LittleEndian)!
        let bomLE = detector.detectArticle(data: utf16LE)
        XCTAssertEqual(bomLE.encoding, .utf16LE)
        XCTAssertEqual(bomLE.source, .byteOrderMark)
        let utf16BE = Data([0xFE, 0xFF]) + "<p>Привет</p>".data(using: .utf16BigEndian)!
        let bomBE = detector.detectArticle(data: utf16BE)
        XCTAssertEqual(bomBE.encoding, .utf16BE)
        XCTAssertEqual(bomBE.source, .byteOrderMark)

        // Invalid UTF-8 after a BOM: BOM is not a valid Unicode BOM and is ignored.
        let invalidBOM = Data([0xEF, 0xBB, 0xBF, 0xC0, 0xFF])
        let invalid = detector.detectArticle(data: invalidBOM)
        XCTAssertNotEqual(invalid.source, .byteOrderMark)
        XCTAssertEqual(invalid.encoding, .windows1251)
        // The book's declared page (the CP1251 sample) is the majority evidence for the article.
        XCTAssertEqual(invalid.source, .pageDeclarationMajority)

        // Declared UTF-8 but bytes are CP1251: malformed declaration is rejected.
        let wrongUTF8HTML = htmlData("<html><head><meta charset=\"utf-8\"></head><body>Привет</body></html>", encoding: .windowsCP1251)
        let wrongUTF8 = detector.detectArticle(data: wrongUTF8HTML)
        XCTAssertEqual(wrongUTF8.encoding, .windows1251)
        XCTAssertNotEqual(wrongUTF8.source, .inBandDeclaration)
        XCTAssertEqual(wrongUTF8.declaredLabel, nil)

        // Declaration says windows-1252, bytes are actually UTF-8 Cyrillic, locale agrees it is Russian.
        let wrongCP1252 = Data("<html><head><meta charset=\"windows-1252\"></head><body>Привет мир, это тест кодировки.</body></html>".utf8)
        let reconsidered = detector.detectArticle(data: wrongCP1252)
        XCTAssertEqual(reconsidered.encoding, .utf8)
        XCTAssertEqual(reconsidered.source, .inBandDeclarationReconsidered)
        XCTAssertTrue(reconsidered.reviewedDeclarations)
        XCTAssertEqual(reconsidered.declaredLabel, "windows-1252")
        XCTAssertEqual(reconsidered.confidence, .medium)

        // Wrongly declared windows-1251 with actual UTF-8 bytes is reconsidered too.
        let wrongCP1251 = Data("<html><head><meta charset=\"windows-1251\"></head><body>Привет мир, это тест кодировки.</body></html>".utf8)
        let reconsidered2 = detector.detectArticle(data: wrongCP1251)
        XCTAssertEqual(reconsidered2.encoding, .utf8)
        XCTAssertEqual(reconsidered2.source, .inBandDeclarationReconsidered)
    }

    func testDeclarationConflictUsesIndependentEvidenceAndKeepsHonestDeclarations() throws {
        let detector = TextEncodingDetector(samples: [], hints: EncodingHints(systemLocale: 0x0419))
        let cp1251Body = htmlData("<p>Обзор программы и её возможностей</p>", encoding: .windowsCP1251)

        // Declared windows-1252 over CP1251 bytes: decoding CP1251 Cyrillic through Windows-1252
        // yields accent mojibake ("Ââåäåíèå", "Îáçîð…"), an obvious corruption signature. The
        // Russian locale independently supports Windows-1251, so the declaration is reconsidered.
        let wrong = Data("<meta charset=\"windows-1252\">".utf8) + cp1251Body
        let result = detector.detectArticle(data: wrong)
        XCTAssertEqual(result.encoding, .windows1251)
        XCTAssertEqual(result.source, .inBandDeclarationReconsidered)
        XCTAssertEqual(result.declaredLabel, "windows-1252")
        XCTAssertTrue(result.reviewedDeclarations)
        XCTAssertEqual(result.confidence, .medium)
        XCTAssertTrue(try TextDecoder.decodeString(wrong, as: result.encoding).contains("Обзор программы"))
        XCTAssertTrue(try TextDecoder.decodeString(wrong, as: .windows1252).contains("Îáçîð"))
        let forced = detector.detectArticle(data: wrong, override: .windows1251)
        XCTAssertEqual(forced.encoding, .windows1251)
        XCTAssertEqual(forced.source, .manualSelection)

        // Same declaration without any independent evidence for CP1251: the declaration is honored.
        let noEvidence = TextEncodingDetector(samples: [], hints: EncodingHints())
        let honored = noEvidence.detectArticle(data: wrong)
        XCTAssertEqual(honored.encoding, .windows1252)
        XCTAssertEqual(honored.source, .inBandDeclaration)
        XCTAssertEqual(honored.declaredLabel, "windows-1252")
        XCTAssertFalse(honored.reviewedDeclarations)

        // Honest declarations are never second-guessed.
        let honest = detector.detectArticle(data: Data("<meta charset=\"windows-1252\">".utf8) + Data("<p>Café crème — déjà vu</p>".data(using: .windowsCP1252)!))
        XCTAssertEqual(honest.encoding, .windows1252)
        XCTAssertEqual(honest.source, .inBandDeclaration)
        XCTAssertFalse(honest.reviewedDeclarations)

        // Conflicting declarations inside one resource: the UTF-8 text is obvious mojibake when
        // decoded as the first-declared windows-1251, so the supported UTF-8 declaration wins.
        let conflict = Data("<meta charset=\"windows-1251\"><meta http-equiv=\"Content-Type\" content=\"text/html; charset=utf-8\">".utf8) + Data("<p>Привет мир, это проверка конфликта объявлений.</p>".utf8)
        let resolved = detector.detectArticle(data: conflict)
        XCTAssertEqual(resolved.encoding, .utf8)
        XCTAssertEqual(resolved.source, .inBandDeclarationReconsidered)
        XCTAssertTrue(resolved.reviewedDeclarations)

        // A declaration that really does produce obvious mojibake (UTF-8 bytes shown through
        // windows-1252: "ÐŸÑ€Ð¸Ð²ÐµÑ‚…") is still reconsidered to UTF-8.
        let utf8Mislabelled = Data("<meta charset=\"windows-1252\">".utf8) + Data("<p>Привет, это страница в UTF-8 с неверным объявлением кодировки.</p>".utf8)
        let reconsidered = detector.detectArticle(data: utf8Mislabelled)
        XCTAssertEqual(reconsidered.encoding, .utf8)
        XCTAssertEqual(reconsidered.source, .inBandDeclarationReconsidered)
        XCTAssertTrue(reconsidered.reviewedDeclarations)
        XCTAssertEqual(reconsidered.declaredLabel, "windows-1252")
        XCTAssertEqual(reconsidered.confidence, .medium)
    }

    // MARK: encodings.chm regression: valid declarations must survive a foreign locale hint

    private struct EncodingPageCase {
        let path: String
        let encoding: TextEncodingID
        let label: String?
        let bom: Bool
        let marker: String
        let markerHex: String
        let title: String
    }

    /// Byte-exact markers and declarations of all 23 pages of Tests/Fixtures/Synthetic/encodings.chm.
    private let encodingPageCases: [EncodingPageCase] = [
        EncodingPageCase(path: "/utf8.html", encoding: .utf8, label: "utf-8", bom: false, marker: "UTF-8: Привет, мир! 世界 café", markerHex: "5554462d383a20d09fd180d0b8d0b2d0b5d1822c20d0bcd0b8d1802120e4b896e7958c20636166c3a9", title: "utf-8"),
        EncodingPageCase(path: "/utf8-bom.html", encoding: .utf8, label: nil, bom: true, marker: "BOM: Привет, 世界", markerHex: "424f4d3a20d09fd180d0b8d0b2d0b5d1822c20e4b896e7958c", title: "utf-8"),
        EncodingPageCase(path: "/utf16le.html", encoding: .utf16LE, label: "utf-16le", bom: true, marker: "UTF-16LE: Привет, 世界", markerHex: "5500540046002d00310036004c0045003a0020001f04400438043204350442042c002000164e4c75", title: "utf-16le"),
        EncodingPageCase(path: "/utf16be.html", encoding: .utf16BE, label: "utf-16be", bom: true, marker: "UTF-16BE: Привет, 世界", markerHex: "005500540046002d0031003600420045003a0020041f04400438043204350442002c00204e16754c", title: "utf-16be"),
        EncodingPageCase(path: "/windows-1250.html", encoding: .windows1250, label: "windows-1250", bom: false, marker: "Příliš žluťoučký kůň úpěl ďábelské ódy", markerHex: "50f8ed6c699a209e6c759d6f75e86bfd206bf9f220fa70ec6c20efe162656c736be920f36479", title: "windows-1250"),
        EncodingPageCase(path: "/windows-1251.html", encoding: .windows1251, label: "windows-1251", bom: false, marker: "Съешь ещё этих мягких французских булок", markerHex: "d1fae5f8fc20e5f9b820fdf2e8f520ecffe3eae8f520f4f0e0edf6f3e7f1eae8f520e1f3ebeeea", title: "windows-1251"),
        EncodingPageCase(path: "/windows-1252.html", encoding: .windows1252, label: "windows-1252", bom: false, marker: "Café crème, naïve façade, €10", markerHex: "436166e9206372e86d652c206e61ef7665206661e76164652c20803130", title: "windows-1252"),
        EncodingPageCase(path: "/windows-1252-punctuation.html", encoding: .windows1252, label: "windows-1252", bom: false, marker: "€ ‚ ƒ „ … † ‡ ˆ ‰ Š ‹ Œ Ž ‘ ’ “ ” • – — ˜ ™ š › œ ž Ÿ", markerHex: "8020822083208420852086208720882089208a208b208c208e209120922093209420952096209720982099209a209b209c209e209f", title: "windows-1252"),
        EncodingPageCase(path: "/windows-1253.html", encoding: .windows1253, label: "windows-1253", bom: false, marker: "Καλημέρα κόσμε", markerHex: "cae1ebe7ecddf1e120eafcf3ece5", title: "windows-1253"),
        EncodingPageCase(path: "/windows-1254.html", encoding: .windows1254, label: "windows-1254", bom: false, marker: "Türkçe şğüıöçİ", markerHex: "54fc726be76520fef0fcfdf6e7dd", title: "windows-1254"),
        EncodingPageCase(path: "/windows-1255.html", encoding: .windows1255, label: "windows-1255", bom: false, marker: "שלום עולם", markerHex: "f9ece5ed20f2e5eced", title: "windows-1255"),
        EncodingPageCase(path: "/windows-1256.html", encoding: .windows1256, label: "windows-1256", bom: false, marker: "مرحبا بالعالم", markerHex: "e3d1cdc8c720c8c7e1dac7e1e3", title: "windows-1256"),
        EncodingPageCase(path: "/windows-1257.html", encoding: .windows1257, label: "windows-1257", bom: false, marker: "Latviešu valoda: ā, č, ē, ģ, ī, ķ, ļ, ņ, š, ū, ž", markerHex: "4c6174766965f0752076616c6f64613a20e22c20e82c20e72c20ec2c20ee2c20ed2c20ef2c20f22c20f02c20fb2c20fe", title: "windows-1257"),
        EncodingPageCase(path: "/windows-1258.html", encoding: .windows1258, label: "windows-1258", bom: false, marker: "Xin chào", markerHex: "58696e206368e06f", title: "windows-1258"),
        EncodingPageCase(path: "/koi8-r.html", encoding: .koi8R, label: "koi8-r", bom: false, marker: "Привет, мир!", markerHex: "f0d2c9d7c5d42c20cdc9d221", title: "koi8-r"),
        EncodingPageCase(path: "/koi8-u.html", encoding: .koi8U, label: "koi8-u", bom: false, marker: "Привіт, світ! Їжак", markerHex: "f0d2c9d7a6d42c20d3d7a6d42120b7d6c1cb", title: "koi8-u"),
        EncodingPageCase(path: "/ibm866.html", encoding: .ibm866, label: "ibm866", bom: false, marker: "Проверка кодировки", markerHex: "8fe0aea2a5e0aaa020aaaea4a8e0aea2aaa8", title: "ibm866"),
        EncodingPageCase(path: "/iso-8859-1.html", encoding: .iso8859_1, label: "iso-8859-1", bom: false, marker: "Café naïve résumé ©", markerHex: "436166e9206e61ef76652072e973756de920a9", title: "iso-8859-1"),
        EncodingPageCase(path: "/iso-8859-5.html", encoding: .iso8859_5, label: "iso-8859-5", bom: false, marker: "Привет, мир!", markerHex: "bfe0d8d2d5e22c20dcd8e021", title: "iso-8859-5"),
        EncodingPageCase(path: "/shift_jis.html", encoding: .shiftJIS, label: "shift_jis", bom: false, marker: "日本語のテキスト、こんにちは世界", markerHex: "93fa967b8cea82cc8365834c83588367814182b182f182c982bf82cd90a28a45", title: "shift_jis"),
        EncodingPageCase(path: "/gb18030.html", encoding: .gb18030, label: "gb18030", bom: false, marker: "中文测试，你好世界", markerHex: "d6d0cec4b2e2cad4a3acc4e3bac3cac0bde7", title: "gb18030"),
        EncodingPageCase(path: "/big5.html", encoding: .big5, label: "big5", bom: false, marker: "繁體中文測試", markerHex: "c163c5e9a4a4a4e5b4fab8d5", title: "big5"),
        EncodingPageCase(path: "/euc-kr.html", encoding: .eucKR, label: "euc-kr", bom: false, marker: "한국어 테스트", markerHex: "c7d1b1b9beee20c5d7bdbac6ae", title: "euc-kr"),
    ]

    private func makeEncodingPage(_ page: EncodingPageCase) -> Data {
        let meta = page.label.map { "<meta charset=\"\($0)\">\n" } ?? ""
        let prefix = "<!DOCTYPE html>\n<html lang=\"en\">\n<head>\n\(meta)<title>\(page.title)</title>\n</head>\n<body>\n<h1 id=\"heading\">\(page.title)</h1>\n<p id=\"marker\">"
        let suffix = "</p>\n<p><a href=\"index.html\">index</a></p>\n</body>\n</html>\n"
        let marker = encodingTestData(hex: page.markerHex)
        switch page.encoding {
        case .utf16LE:
            return Data([0xFF, 0xFE]) + prefix.data(using: .utf16LittleEndian)! + marker + suffix.data(using: .utf16LittleEndian)!
        case .utf16BE:
            return Data([0xFE, 0xFF]) + prefix.data(using: .utf16BigEndian)! + marker + suffix.data(using: .utf16BigEndian)!
        case .utf8 where page.bom:
            return Data([0xEF, 0xBB, 0xBF]) + Data(prefix.utf8) + marker + Data(suffix.utf8)
        default:
            return Data(prefix.utf8) + marker + Data(suffix.utf8)
        }
    }

    private func encodingFixturePages() -> [String: Data] {
        var pages: [String: Data] = [:]
        for page in encodingPageCases { pages[page.path] = makeEncodingPage(page) }
        pages["/index.html"] = Data("<!DOCTYPE html>\n<html lang=\"en\">\n<head>\n<meta charset=\"utf-8\">\n<title>Encoding pages</title>\n</head>\n<body>\n<h1 id=\"heading\">Encoding pages</h1>\n</body>\n</html>\n".utf8)
        return pages
    }

    private func encodingFixtureDetector() -> TextEncodingDetector {
        let pages = encodingFixturePages()
        // The realistic sample set passed by the document engine: home page + 7 stable pages.
        let samplePaths = ["/index.html", "/big5.html", "/euc-kr.html", "/gb18030.html", "/ibm866.html", "/iso-8859-1.html", "/iso-8859-5.html", "/koi8-r.html"]
        let samples = samplePaths.map { EncodingSample(path: $0, data: pages[$0]!) }
        return TextEncodingDetector(samples: samples, hints: EncodingHints(systemLocale: 0x0419, archiveLanguageID: 0x0419))
    }

    func testEncodingsFixturePagesKeepDeclaredEncodingUnderRussianLocaleHint() throws {
        XCTAssertEqual(encodingPageCases.count, 23)
        let pages = encodingFixturePages()
        let detector = encodingFixtureDetector()
        // The UTF-8 home page fixes the document encoding; the Russian locale hint is only a hint.
        XCTAssertEqual(detector.automaticDocumentDetection.encoding, .utf8)
        XCTAssertEqual(detector.automaticDocumentDetection.source, .inBandDeclaration)

        for page in encodingPageCases {
            let data = pages[page.path]!
            let detection = detector.detectArticle(data: data, path: page.path, override: .automatic)
            XCTAssertEqual(detection.encoding, page.encoding, "\(page.path) must keep its declared/BOM encoding under a Russian locale hint (got \(detection.encoding.rawValue) via \(detection.source.rawValue))")
            if page.bom {
                XCTAssertEqual(detection.source, .byteOrderMark, page.path)
            } else {
                XCTAssertEqual(detection.source, .inBandDeclaration, page.path)
                XCTAssertFalse(detection.reviewedDeclarations, "\(page.path) has a clean declared decode and must not be reconsidered")
            }
            XCTAssertFalse(detection.isManualOverride, page.path)
            let text = try TextDecoder.decodeString(data, as: detection.encoding)
            XCTAssertTrue(text.contains(page.marker), "\(page.path) decoded as \(detection.encoding.rawValue) must contain its marker")
            XCTAssertFalse(text.contains("\u{FFFD}"), page.path)
        }

        // Explicit anti-regression from the engine report: Shift_JIS must not flip to Windows-1251.
        let sjis = pages["/shift_jis.html"]!
        let sjisDetection = detector.detectArticle(data: sjis, path: "/shift_jis.html", override: .automatic)
        XCTAssertEqual(sjisDetection.encoding, .shiftJIS)
        XCTAssertEqual(sjisDetection.source, .inBandDeclaration)
        XCTAssertEqual(sjisDetection.confidence, .high)
        XCTAssertFalse(sjisDetection.reviewedDeclarations)
        let sjisText = try TextDecoder.decodeString(sjis, as: sjisDetection.encoding)
        XCTAssertTrue(sjisText.contains("日本語のテキスト、こんにちは世界"))
        XCTAssertFalse(sjisText.contains("“ъ–{Њк"))

        // GB18030, Big5 and EUC-KR under the same Russian hint.
        XCTAssertEqual(detector.detectArticle(data: pages["/gb18030.html"]!, path: "/gb18030.html").encoding, .gb18030)
        XCTAssertEqual(detector.detectArticle(data: pages["/big5.html"]!, path: "/big5.html").encoding, .big5)
        XCTAssertEqual(detector.detectArticle(data: pages["/euc-kr.html"]!, path: "/euc-kr.html").encoding, .eucKR)

        // Manual choices on these pages are still honored without fallback.
        for manual in [TextEncodingID.windows1251, .utf8, .shiftJIS] {
            let forced = detector.detectArticle(data: sjis, path: "/shift_jis.html", override: manual)
            XCTAssertEqual(forced.encoding, manual)
            XCTAssertEqual(forced.source, .manualSelection)
            XCTAssertEqual(forced.selection, manual)
            XCTAssertTrue(forced.isManualOverride)
        }
    }

    func testMisdeclaredCP1251PagesAreReconsideredToWindows1251AndManualOverrideWorks() throws {
        func misdeclaredPage(title: String, marker: String) -> Data {
            let html = "<!DOCTYPE html>\n<html lang=\"ru\">\n<head>\n<meta http-equiv=\"Content-Type\" content=\"text/html; charset=windows-1252\">\n<title>\(title)</title>\n</head>\n<body>\n<h1>\(title)</h1>\n<p id=\"marker\">\(marker)</p>\n<p>Слово кодировка встречается здесь и на странице подробностей.</p>\n</body>\n</html>\n"
            return html.data(using: .windowsCP1251)!
        }
        let samples = [
            EncodingSample(path: "/intro.html", data: misdeclaredPage(title: "Введение", marker: "Страница набрана в кодировке Windows-1251, но объявляет Windows-1252.")),
            EncodingSample(path: "/details.html", data: misdeclaredPage(title: "Подробности", marker: "Принудительный выбор Windows-1251 должен исправить страницы.")),
            EncodingSample(path: "/results.html", data: misdeclaredPage(title: "Итоги", marker: "Сброс настроек возвращает автоматическое определение.")),
        ]
        let detector = TextEncodingDetector(samples: samples, hints: EncodingHints(systemLocale: 0x0419, archiveLanguageID: 0x0419))

        // ENC-03: the pages declare windows-1252 over CP1251 bytes. The declared decode is obvious
        // accent mojibake (Latin words made of non-ASCII letters), and the Russian locale
        // independently supports Windows-1251, so automatic detection reconsiders the declaration.
        let document = detector.detectDocument()
        XCTAssertEqual(document.encoding, .windows1251)
        XCTAssertEqual(document.source, .inBandDeclarationReconsidered)
        XCTAssertEqual(document.confidence, .medium)
        XCTAssertTrue(document.reviewedDeclarations)
        XCTAssertEqual(document.declaredLabel, "windows-1252")

        for sample in samples {
            let auto = detector.detectArticle(data: sample.data, path: sample.path, override: .automatic)
            XCTAssertEqual(auto.encoding, .windows1251)
            XCTAssertEqual(auto.source, .inBandDeclarationReconsidered)
            XCTAssertEqual(auto.declaredLabel, "windows-1252")
            XCTAssertTrue(auto.reviewedDeclarations)
            XCTAssertFalse(auto.isManualOverride)
            let autoText = try TextDecoder.decodeString(sample.data, as: auto.encoding)
            XCTAssertTrue(autoText.contains("кодировк"))
            XCTAssertTrue(autoText.contains("Введение") || autoText.contains("Подробности") || autoText.contains("Итоги"))

            // Manual Windows-1251 gives the same text and is never replaced by Automatic.
            let manual = detector.detectArticle(data: sample.data, path: sample.path, override: .windows1251)
            XCTAssertEqual(manual.encoding, .windows1251)
            XCTAssertEqual(manual.source, .manualSelection)
            XCTAssertEqual(manual.selection, .windows1251)
            XCTAssertTrue(manual.isManualOverride)
            XCTAssertEqual(try TextDecoder.decodeString(sample.data, as: manual.encoding), autoText)

            // A manual Windows-1252 choice is honored too (and shows the mojibake text).
            let western = detector.detectArticle(data: sample.data, path: sample.path, override: .windows1252)
            XCTAssertEqual(western.encoding, .windows1252)
            XCTAssertEqual(western.source, .manualSelection)
            let westernText = try TextDecoder.decodeString(sample.data, as: western.encoding)
            XCTAssertFalse(westernText.contains("Введение") || westernText.contains("Подробности") || westernText.contains("Итоги"))
        }

        // Reset from the manual override returns to the same automatic reconsidered state.
        XCTAssertEqual(detector.detectDocument(override: .automatic).encoding, .windows1251)
        XCTAssertEqual(detector.detectDocument(override: .automatic).source, .inBandDeclarationReconsidered)

        // Without any independent CP1251 evidence (no locale/titles/hint) the same declaration is
        // honored in Automatic mode; no silent guess replaces it.
        let bare = TextEncodingDetector(samples: samples, hints: EncodingHints())
        let bareDocument = bare.detectDocument()
        XCTAssertEqual(bareDocument.encoding, .windows1252)
        XCTAssertEqual(bareDocument.source, .inBandDeclaration)
    }

    // MARK: Restored coverage (language IDs, scoring, book/article/navigation pipeline, HTML/CSS transcoding)

    func testWindowsLanguageIDMapping() {
        XCTAssertEqual(TextEncodingDetector.encodingForWindowsLanguageID(0x0419), .windows1251)
        XCTAssertEqual(TextEncodingDetector.encodingForWindowsLanguageID(0x0422), .windows1251)
        XCTAssertEqual(TextEncodingDetector.encodingForWindowsLanguageID(0x0423), .windows1251)
        XCTAssertEqual(TextEncodingDetector.encodingForWindowsLanguageID(0x0402), .windows1251)
        XCTAssertEqual(TextEncodingDetector.encodingForWindowsLanguageID(0x0419 & 0x3FF), .windows1251)
        XCTAssertEqual(TextEncodingDetector.encodingForWindowsLanguageID(0x0409), .windows1252)
        XCTAssertEqual(TextEncodingDetector.encodingForWindowsLanguageID(0x0407), .windows1252)
        XCTAssertEqual(TextEncodingDetector.encodingForWindowsLanguageID(0x040C), .windows1252)
        XCTAssertEqual(TextEncodingDetector.encodingForWindowsLanguageID(0x0405), .windows1250)
        XCTAssertEqual(TextEncodingDetector.encodingForWindowsLanguageID(0x0415), .windows1250)
        XCTAssertEqual(TextEncodingDetector.encodingForWindowsLanguageID(0x0411), .shiftJIS)
        XCTAssertEqual(TextEncodingDetector.encodingForWindowsLanguageID(0x0804), .gb18030)
        XCTAssertEqual(TextEncodingDetector.encodingForWindowsLanguageID(0x1004), .gb18030)
        XCTAssertEqual(TextEncodingDetector.encodingForWindowsLanguageID(0x0404), .big5)
        XCTAssertEqual(TextEncodingDetector.encodingForWindowsLanguageID(0x0C04), .big5)
        XCTAssertEqual(TextEncodingDetector.encodingForWindowsLanguageID(0x0412), .eucKR)
        XCTAssertEqual(TextEncodingDetector.encodingForWindowsLanguageID(0x041F), .windows1254)
        XCTAssertEqual(TextEncodingDetector.encodingForWindowsLanguageID(0x040D), .windows1255)
        XCTAssertEqual(TextEncodingDetector.encodingForWindowsLanguageID(0x0401), .windows1256)
        XCTAssertEqual(TextEncodingDetector.encodingForWindowsLanguageID(0x0425), .windows1257)
        XCTAssertEqual(TextEncodingDetector.encodingForWindowsLanguageID(0x0426), .windows1257)
        XCTAssertEqual(TextEncodingDetector.encodingForWindowsLanguageID(0x0427), .windows1257)
        XCTAssertEqual(TextEncodingDetector.encodingForWindowsLanguageID(0x042A), .windows1258)
        XCTAssertEqual(TextEncodingDetector.encodingForWindowsLanguageID(0x0408), .windows1253)
        XCTAssertNil(TextEncodingDetector.encodingForWindowsLanguageID(0))
        XCTAssertNil(TextEncodingDetector.encodingForWindowsLanguageID(0x041E)) // Thai: not supported
        XCTAssertNil(TextEncodingDetector.encodingForWindowsLanguageID(0xFFFF))
    }

    func testASCIIAloneIsNoEvidenceAndFinalFallbackIsWindows1252() {
        let ascii = EncodingSample(path: "/Intro.html", data: Data("<html><body>Hello, plain ASCII</body></html>".utf8))
        let noHints = TextEncodingDetector(samples: [ascii], hints: EncodingHints())
        let fallback = noHints.detectDocument()
        XCTAssertEqual(fallback.encoding, .windows1252)
        XCTAssertEqual(fallback.source, .windows1252Fallback)
        XCTAssertEqual(fallback.confidence, .low)
        XCTAssertTrue(fallback.isFallback)

        let asciiDetector = TextEncodingDetector(samples: [ascii], hints: EncodingHints(systemLocale: 0x0419))
        let locale = asciiDetector.detectDocument()
        XCTAssertEqual(locale.encoding, .windows1251)
        XCTAssertEqual(locale.source, .windowsLanguageID)
        XCTAssertEqual(locale.confidence, .medium)
        XCTAssertFalse(locale.isFallback)

        // An ASCII-only article without own evidence inherits the effective document encoding.
        let article = asciiDetector.detectArticle(data: Data("<p>Plain ASCII topic</p>".utf8))
        XCTAssertEqual(article.encoding, .windows1251)
        XCTAssertEqual(article.source, .inheritedDocumentHint)
        XCTAssertEqual(article.hintEncoding, .windows1251)
        XCTAssertEqual(article.selection, .automatic)

        // With no hints at all the document itself falls back to Windows-1252; an ASCII-only
        // article inherits that effective document encoding as a hint.
        let plain = noHints.detectArticle(data: Data("<p>Plain</p>".utf8))
        XCTAssertEqual(plain.encoding, .windows1252)
        XCTAssertEqual(plain.source, .inheritedDocumentHint)
        XCTAssertEqual(plain.hintEncoding, .windows1252)
        XCTAssertFalse(plain.isFallback)

        // Pure ASCII never produces strictUTF8 evidence.
        XCTAssertFalse(TextDecoder.isValidNonASCIIUTF8(Data("plain ascii".utf8)))
        XCTAssertFalse(TextDecoder.containsNonASCII(Data("plain ascii".utf8)))
    }

    func testScoringPicksLegacyCodePageWithoutHintsAndFallsBackForAmbiguousWestern() throws {
        let russianCP1251 = "Обзор программы и основные возможности просмотрщика файлов справки.".data(using: .windowsCP1251)!
        let koi8 = "Обзор программы и основные возможности просмотрщика файлов справки.".data(using: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.KOI8_R.rawValue))))!
        let cp866 = "Обзор программы и основные возможности просмотрщика файлов справки.".data(using: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosRussian.rawValue))))!

        let cp1251Result = TextEncodingDetector(samples: []).detectArticle(data: russianCP1251)
        XCTAssertEqual(cp1251Result.encoding, .windows1251)
        XCTAssertEqual(cp1251Result.source, .contentScoring)

        let koi8Result = TextEncodingDetector(samples: []).detectArticle(data: koi8)
        XCTAssertEqual(koi8Result.encoding, .koi8R)
        XCTAssertEqual(koi8Result.source, .contentScoring)

        let cp866Result = TextEncodingDetector(samples: []).detectArticle(data: cp866)
        XCTAssertEqual(cp866Result.encoding, .ibm866)
        XCTAssertEqual(cp866Result.source, .contentScoring)

        // Deterministic: repeated detection returns the same decision.
        XCTAssertEqual(TextEncodingDetector(samples: []).detectArticle(data: russianCP1251), cp1251Result)
        XCTAssertEqual(TextEncodingDetector(samples: []).detectArticle(data: koi8), koi8Result)

        // Western text that decodes identically under several Latin code pages does not beat the
        // Windows-1252 baseline clearly, so the final fallback is used rather than a random choice.
        let french = "Café crème — déjà vu, naïve façade.".data(using: .windowsCP1252)!
        let frenchResult = TextEncodingDetector(samples: []).detectArticle(data: french)
        XCTAssertEqual(frenchResult.encoding, .windows1252)
        XCTAssertEqual(frenchResult.source, .windows1252Fallback)

        // Czech CP1250 text contains letters that are mojibake under Windows-1252/1250 comparisons.
        let czechText = "Příliš žluťoučký kůň úpěl ďábelské ódy. Příliš žluťoučký kůň."
        let czech = czechText.data(using: .windowsCP1250)!
        let czechResult = TextEncodingDetector(samples: []).detectArticle(data: czech)
        XCTAssertEqual(czechResult.encoding, .windows1250)
        XCTAssertEqual(czechResult.source, .contentScoring)
    }

    func testScoringPenaltiesAreDeterministic() {
        let clean = TextQualityScoring.qualityScore(of: "Привет, мир! Это обычный русский текст.", encoding: .windows1251)
        let controls = TextQualityScoring.qualityScore(of: "Привет\u{0098}, мир!", encoding: .windows1251)
        XCTAssertGreaterThan(controls.controlCount, 0)
        XCTAssertLessThan(controls.total, clean.total)

        let utf8MojibakeText = "РџСЂРёРІРµС‚, РјРёСЂ!"
        let mojibake = TextQualityScoring.qualityScore(of: utf8MojibakeText, encoding: .windows1251)
        XCTAssertTrue(mojibake.utf8Mojibake)
        XCTAssertGreaterThan(mojibake.mojibakeCount, 0)
        let equivalentClean = TextQualityScoring.qualityScore(of: "Привет, мир!", encoding: .windows1251)
        XCTAssertLessThan(mojibake.total, equivalentClean.total)

        let latinMojibake = TextQualityScoring.qualityScore(of: "ÐŸÑ€Ð¸Ð²ÐµÑ‚, Ð¼Ð¸Ñ€!", encoding: .windows1252)
        XCTAssertTrue(latinMojibake.utf8Mojibake)
        XCTAssertGreaterThan(latinMojibake.mojibakeCount, 0)

        // Single-byte case alternation inside words is penalized (classic wrong-code-page signal).
        let gibberish = TextQualityScoring.qualityScore(of: "нАГНП", encoding: .koi8R)
        let readable = TextQualityScoring.qualityScore(of: "Обзор", encoding: .windows1251)
        XCTAssertLessThan(gibberish.total, readable.total)

        // Mixed scripts are penalized.
        let mixed = TextQualityScoring.qualityScore(of: "Cafй", encoding: .windows1251)
        let latin = TextQualityScoring.qualityScore(of: "Café", encoding: .windows1252)
        XCTAssertLessThan(mixed.total, latin.total)

        // Accent mojibake: CP1251 Russian decoded as Windows-1252 consists of Latin words made
        // almost entirely of non-ASCII letters; that is an obvious corruption signature.
        let accentMojibakeText = try! TextDecoder.decodeString("Обзор программы и её возможностей".data(using: .windowsCP1251)!, as: .windows1252)
        let accentMojibake = TextQualityScoring.qualityScore(of: accentMojibakeText, encoding: .windows1252)
        XCTAssertGreaterThanOrEqual(accentMojibake.latinMojibakeWords, 2)
        XCTAssertGreaterThanOrEqual(accentMojibake.latinMojibakeLetters, 6)
        XCTAssertTrue(accentMojibake.showsObviousCorruption)
        // Clean CJK, Cyrillic, Greek and Western decodes are not corruption signatures.
        XCTAssertFalse(TextQualityScoring.qualityScore(of: "日本語のテキスト、こんにちは世界", encoding: .shiftJIS).showsObviousCorruption)
        XCTAssertFalse(TextQualityScoring.qualityScore(of: "中文测试，你好世界", encoding: .gb18030).showsObviousCorruption)
        XCTAssertFalse(TextQualityScoring.qualityScore(of: "繁體中文測試", encoding: .big5).showsObviousCorruption)
        XCTAssertFalse(TextQualityScoring.qualityScore(of: "한국어 테스트", encoding: .eucKR).showsObviousCorruption)
        XCTAssertFalse(TextQualityScoring.qualityScore(of: "Обзор программы и её возможностей", encoding: .windows1251).showsObviousCorruption)
        XCTAssertFalse(TextQualityScoring.qualityScore(of: "Příliš žluťoučký kůň úpěl ďábelské ódy", encoding: .windows1250).showsObviousCorruption)
        XCTAssertFalse(TextQualityScoring.qualityScore(of: "Türkçe şğüıöçİ", encoding: .windows1254).showsObviousCorruption)
        XCTAssertFalse(TextQualityScoring.qualityScore(of: "Café crème, naïve façade, €10", encoding: .windows1252).showsObviousCorruption)
        XCTAssertFalse(TextQualityScoring.qualityScore(of: "€ ‚ ƒ „ … † ‡ ˆ ‰ Š ‹ Œ Ž ‘ ’ “ ” • – — ˜ ™ š › œ ž Ÿ", encoding: .windows1252).showsObviousCorruption)
        XCTAssertFalse(TextQualityScoring.qualityScore(of: "Καλημέρα κόσμε", encoding: .windows1253).showsObviousCorruption)

        // A clear Windows-1251 Russian decode beats the Windows-1252 baseline.
        let sample = "Обзор возможностей программы".data(using: .windowsCP1251)!
        let cp1251Decoded = try! TextDecoder.decode(sample, as: .windows1251).text
        let fallbackDecoded = try! TextDecoder.decode(sample, as: .windows1252).text
        XCTAssertNotEqual(fallbackDecoded, cp1251Decoded)
        let good = TextQualityScoring.qualityScore(of: cp1251Decoded, encoding: .windows1251)
        let bad = TextQualityScoring.qualityScore(of: fallbackDecoded, encoding: .windows1252)
        XCTAssertGreaterThan(good.total, bad.total + 1.0)
    }

    private func htmlSample(_ name: String, _ html: String, encoding: String.Encoding = .windowsCP1251) -> EncodingSample {
        EncodingSample(path: name, data: html.data(using: encoding) ?? Data())
    }

    func testBookLevelDetectionPipeline() {
        let undeclaredHome = EncodingSample(path: "/Home.html", data: "<p>Привет</p>".data(using: .windowsCP1251)!)
        let declaredA = htmlSample("/A.html", "<meta charset=\"windows-1251\"><p>Привет</p>")
        let declaredB = htmlSample("/B.html", "<meta charset=\"windows-1251\"><p>Мир</p>")
        let declaredUTF8 = EncodingSample(path: "/C.html", data: Data("<meta charset=\"utf-8\"><p>Привет</p>".utf8))

        // Undeclared home page + consistent majority of page declarations.
        let majorityDetector = TextEncodingDetector(samples: [undeclaredHome, declaredA, declaredB, declaredUTF8], hints: EncodingHints())
        let majority = majorityDetector.detectDocument()
        XCTAssertEqual(majority.encoding, .windows1251)
        XCTAssertEqual(majority.source, .pageDeclarationMajority)
        XCTAssertEqual(majority.confidence, .medium) // 2 of 3 declared resources; strict but not unanimous

        // Unanimous declarations -> high confidence.
        let unanimousDetector = TextEncodingDetector(samples: [undeclaredHome, declaredA, declaredB], hints: EncodingHints())
        let unanimous = unanimousDetector.detectDocument()
        XCTAssertEqual(unanimous.encoding, .windows1251)
        XCTAssertEqual(unanimous.source, .pageDeclarationMajority)
        XCTAssertEqual(unanimous.confidence, .high)

        // A split (no strict majority) falls through to the locale mapping.
        let splitDetector = TextEncodingDetector(
            samples: [undeclaredHome, declaredA, declaredUTF8],
            hints: EncodingHints(systemLocale: 0x0419)
        )
        let split = splitDetector.detectDocument()
        XCTAssertEqual(split.encoding, .windows1251)
        XCTAssertEqual(split.source, .windowsLanguageID)

        // Home page declares -> in-band declaration directly.
        let homeDeclaredDetector = TextEncodingDetector(samples: [declaredA, declaredUTF8], hints: EncodingHints())
        XCTAssertEqual(homeDeclaredDetector.detectDocument().source, .inBandDeclaration)
        XCTAssertEqual(homeDeclaredDetector.detectDocument().encoding, .windows1251)

        // ASCII-only home page + other samples strictly UTF-8 Cyrillic -> strict UTF-8 for the book.
        let asciiHome = EncodingSample(path: "/Home.html", data: Data("<html><body>Home</body></html>".utf8))
        let utf8Topics = [
            EncodingSample(path: "/One.html", data: Data("<p>Привет мир</p>".utf8)),
            EncodingSample(path: "/Two.html", data: Data("<p>Ещё одна страница</p>".utf8)),
        ]
        let utf8Book = TextEncodingDetector(samples: [asciiHome] + utf8Topics, hints: EncodingHints(systemLocale: 0x0419))
        let utf8Result = utf8Book.detectDocument()
        XCTAssertEqual(utf8Result.encoding, .utf8)
        XCTAssertEqual(utf8Result.source, .strictUTF8)

        // Undeclared CP1251 home page, no hints -> content scoring on the sampled bytes.
        let scoring = TextEncodingDetector(samples: [undeclaredHome, htmlSample("/D.html", "<p>Основные возможности и параметры программы.</p>")], hints: EncodingHints())
        let scored = scoring.detectDocument()
        XCTAssertEqual(scored.encoding, .windows1251)
        XCTAssertEqual(scored.source, .contentScoring)
    }

    func testArticleDetectionUsesOwnEvidenceThenBookEvidence() {
        let home = htmlSample("/Home.html", "<html><head><meta charset=\"windows-1251\"></head><body>Привет</body></html>")
        let asciiSitemap = EncodingSample(path: "/toc.hhc", data: Data("<UL></UL>".utf8), kind: .sitemap)
        let detector = TextEncodingDetector(samples: [home, asciiSitemap], hints: EncodingHints(systemLocale: 0x0419))

        // Own evidence: an article declaring UTF-8 inside a CP1251 book.
        let utf8Declared = Data("<html><head><meta charset=\"utf-8\"></head><body>Привет</body></html>".utf8)
        let utf8Article = detector.detectArticle(data: utf8Declared)
        XCTAssertEqual(utf8Article.encoding, .utf8)
        XCTAssertEqual(utf8Article.source, .inBandDeclaration)

        // Own evidence: strict UTF-8 without declaration.
        let utf8Undeclared = Data("<p>Это отдельная статья в UTF-8 без объявления кодировки.</p>".utf8)
        let strict = detector.detectArticle(data: utf8Undeclared)
        XCTAssertEqual(strict.encoding, .utf8)
        XCTAssertEqual(strict.source, .strictUTF8)

        // Undeclared legacy article: book majority (declared home page) wins over per-article guessing.
        let legacy = "<p>Обычная статья в кодировке Windows-1251 без объявления.</p>".data(using: .windowsCP1251)!
        let legacyArticle = detector.detectArticle(data: legacy, path: "/Legacy.html")
        XCTAssertEqual(legacyArticle.encoding, .windows1251)
        XCTAssertEqual(legacyArticle.source, .pageDeclarationMajority)

        // ASCII-only article inherits the document encoding.
        let ascii = detector.detectArticle(data: Data("<p>Plain ASCII</p>".utf8))
        XCTAssertEqual(ascii.encoding, .windows1251)
        XCTAssertEqual(ascii.source, .inheritedDocumentHint)

        // No samples: locale maps the legacy article.
        let localeOnly = TextEncodingDetector(samples: [], hints: EncodingHints(systemLocale: 0x0419))
        let localeArticle = localeOnly.detectArticle(data: legacy)
        XCTAssertEqual(localeArticle.encoding, .windows1251)
        XCTAssertEqual(localeArticle.source, .windowsLanguageID)
        XCTAssertEqual(localeArticle.confidence, .medium)

        // A book detected as KOI8-R without hints: the document hint resolves near ties.
        let koi8Text = "Обзор программы и основные возможности просмотрщика файлов справки. Это достаточно длинный текст для определения кодировки."
        let koi8Data = koi8Text.data(using: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.KOI8_R.rawValue))))!
        let koi8Book = TextEncodingDetector(samples: [EncodingSample(path: "/Home.html", data: koi8Data)], hints: EncodingHints())
        XCTAssertEqual(koi8Book.detectDocument().encoding, .koi8R)
        let koi8ArticleData = "Другой текст в кодировке КОИ8-Р для проверки наследования подсказки.".data(using: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.KOI8_R.rawValue))))!
        let koi8Article = koi8Book.detectArticle(data: koi8ArticleData)
        XCTAssertEqual(koi8Article.encoding, .koi8R)
        XCTAssertEqual(koi8Article.source, .contentScoring)
    }

    func testNavigationDetectionIsIndependentAndInheritsDocumentHints() {
        let home = htmlSample("/Introduction.html", "<html><head><meta charset=\"windows-1251\"></head><body>Привет</body></html>")
        let detector = TextEncodingDetector(samples: [home], hints: EncodingHints(systemLocale: 0x0419))
        XCTAssertEqual(detector.detectDocument().encoding, .windows1251)

        // ASCII-only sitemap with entity labels: no own evidence -> inherits the detected document encoding.
        let asciiSitemap = EncodingSample(path: "/toc.hhc", data: Data("<UL></UL>".utf8), kind: .sitemap)
        let inherited = detector.detectNavigation(samples: [asciiSitemap], navigationSelection: .automatic, documentSelection: .automatic)
        XCTAssertEqual(inherited.encoding, .windows1251)
        XCTAssertEqual(inherited.source, .inheritedDocumentHint)
        XCTAssertEqual(inherited.hintEncoding, .windows1251)
        XCTAssertEqual(inherited.selection, .automatic)
        XCTAssertFalse(inherited.isManualOverride)

        // Sitemap with its own UTF-8 declaration is detected independently of the CP1251 document.
        let utf8Sitemap = EncodingSample(
            path: "/toc.hhc",
            data: Data("<meta charset=\"utf-8\"><UL><LI><OBJECT type=\"text/sitemap\"><param name=\"Name\" value=\"Обзор\"></OBJECT></UL>".utf8),
            kind: .sitemap
        )
        let independent = detector.detectNavigation(samples: [utf8Sitemap], navigationSelection: .automatic, documentSelection: .automatic)
        XCTAssertEqual(independent.encoding, .utf8)
        XCTAssertEqual(independent.source, .inBandDeclaration)

        // Navigation control manual selection wins over both declarations and the document.
        let forcedNav = detector.detectNavigation(samples: [utf8Sitemap], navigationSelection: .windows1251, documentSelection: .automatic)
        XCTAssertEqual(forcedNav.encoding, .windows1251)
        XCTAssertEqual(forcedNav.source, .manualSelection)

        // Automatic navigation inherits a manual Document choice even when the sitemap declares otherwise.
        let inheritedManual = detector.detectNavigation(samples: [utf8Sitemap], navigationSelection: .automatic, documentSelection: .windows1251)
        XCTAssertEqual(inheritedManual.encoding, .windows1251)
        XCTAssertEqual(inheritedManual.source, .inheritedManualDocument)

        // Strict UTF-8 sitemap without declaration.
        let strictSitemap = EncodingSample(path: "/toc.hhc", data: Data("<UL><LI>Обзор</UL>".utf8), kind: .sitemap)
        let strict = detector.detectNavigation(samples: [strictSitemap], navigationSelection: .automatic, documentSelection: .automatic)
        XCTAssertEqual(strict.encoding, .utf8)
        XCTAssertEqual(strict.source, .strictUTF8)

        // Declared CP1251 sitemap is detected through its own declaration even if the document is UTF-8.
        let utf8Home = EncodingSample(path: "/Home.html", data: Data("<meta charset=\"utf-8\"><p>Привет мир</p>".utf8))
        let utf8Doc = TextEncodingDetector(samples: [utf8Home], hints: EncodingHints(systemLocale: 0x0419))
        XCTAssertEqual(utf8Doc.detectDocument().encoding, .utf8)
        let cp1251Sitemap = EncodingSample(path: "/toc.hhc", data: "<meta charset=\"windows-1251\"><UL>Обзор</UL>".data(using: .windowsCP1251)!, kind: .sitemap)
        let own = utf8Doc.detectNavigation(samples: [cp1251Sitemap], navigationSelection: .automatic, documentSelection: .automatic)
        XCTAssertEqual(own.encoding, .windows1251)
        XCTAssertEqual(own.source, .inBandDeclaration)

        // Undeclared legacy sitemap with locale hints: the Windows language ID decides.
        let legacySitemap = EncodingSample(path: "/toc.hhc", data: "<UL><LI>Обзор программы и основные возможности</UL>".data(using: .windowsCP1251)!, kind: .sitemap)
        let localeSitemap = detector.detectNavigation(samples: [legacySitemap], navigationSelection: .automatic, documentSelection: .automatic)
        XCTAssertEqual(localeSitemap.encoding, .windows1251)
        XCTAssertEqual(localeSitemap.source, .windowsLanguageID)

        // No locale hints: content scoring with the document encoding as a near-tie hint.
        let englishDetector = TextEncodingDetector(samples: [home], hints: EncodingHints())
        XCTAssertEqual(englishDetector.detectDocument().encoding, .windows1251)
        let scoredSitemap = englishDetector.detectNavigation(samples: [legacySitemap], navigationSelection: .automatic, documentSelection: .automatic)
        XCTAssertEqual(scoredSitemap.encoding, .windows1251)
        XCTAssertEqual(scoredSitemap.source, .contentScoring)
        XCTAssertEqual(scoredSitemap.hintEncoding, .windows1251)

        // Navigation resources: own evidence first, then the navigation-level fallback.
        let resourceOwn = detector.detectNavigationResource(data: utf8Sitemap.data, kind: .sitemap, navigationFallback: inherited)
        XCTAssertEqual(resourceOwn.encoding, .utf8)
        XCTAssertEqual(resourceOwn.source, .inBandDeclaration)
        let resourceFallback = detector.detectNavigationResource(data: asciiSitemap.data, kind: .sitemap, navigationFallback: inherited)
        XCTAssertEqual(resourceFallback.encoding, .windows1251)
        XCTAssertEqual(resourceFallback.source, .inheritedDocumentHint)
    }

    // MARK: HTML transcoding

    func testHTMLTranscodingNeutralizesConflictingDeclarations() throws {
        let html = "<html><head><meta charset=\"windows-1251\"><meta http-equiv=\"Content-Type\" content=\"text/html; charset=windows-1251\"><meta name=\"GENERATOR\" content=\"Microsoft&reg; HTML Help Workshop 4.1\"><!-- <meta charset=\"koi8-r\"> --></head><body><h1>Введение</h1><p>Привет, мир!</p></body></html>"
        let data = html.data(using: .windowsCP1251)!
        let detection = EncodingDetectionResult(encoding: .windows1251, source: .inBandDeclaration, confidence: .high, declaredLabel: "windows-1251")
        let result = try HTMLTranscoder.transcodeHTML(data, detection: detection)
        XCTAssertEqual(result.sourceEncoding, .windows1251)
        XCTAssertEqual(result.responseCharset, "utf-8")
        XCTAssertEqual(result.detection, detection)
        XCTAssertFalse(result.hadByteOrderMark)
        XCTAssertEqual(result.removedCharsetDeclarations, 2)
        XCTAssertFalse(result.text.lowercased().contains("windows-1251"))
        // No live charset declaration remains; the only mention is inside the HTML comment.
        XCTAssertTrue(HTMLCharsetSniffer.declarations(inText: result.text).isEmpty)
        XCTAssertTrue(result.text.contains("<h1>Введение</h1>"))
        XCTAssertTrue(result.text.contains("Microsoft&reg; HTML Help Workshop 4.1"))
        XCTAssertTrue(result.text.contains("<!-- <meta charset=\"koi8-r\"> -->"))
        XCTAssertEqual(result.data, Data(result.text.utf8))
        XCTAssertEqual(String(data: result.data, encoding: .utf8), result.text)
        XCTAssertEqual(try HTMLTranscoder.decodeHTMLText(data, detection: detection), result.text)

        // A UTF-8 declaration does not conflict with the UTF-8 response and is left alone.
        let utf8HTML = Data("<html><head><meta charset=\"utf-8\"></head><body>Привет</body></html>".utf8)
        let utf8Only = try HTMLTranscoder.transcodeHTML(utf8HTML, detection: EncodingDetectionResult(encoding: .utf8, source: .inBandDeclaration, confidence: .high))
        XCTAssertEqual(utf8Only.removedCharsetDeclarations, 0)
        XCTAssertTrue(utf8Only.text.contains("charset=\"utf-8\""))

        // XML declaration encoding is rewritten to utf-8; the content is decoded from the source encoding.
        let xml = "<?xml version=\"1.0\" encoding=\"windows-1251\"?><html><body>Привет</body></html>".data(using: .windowsCP1251)!
        let xmlResult = try HTMLTranscoder.transcodeHTML(xml, detection: detection)
        XCTAssertTrue(xmlResult.text.hasPrefix("<?xml version=\"1.0\" encoding=\"utf-8\"?>"))
        XCTAssertEqual(xmlResult.removedCharsetDeclarations, 1)
        XCTAssertTrue(xmlResult.text.contains("<body>Привет</body>"))

        // HTML Help legacy entities are NOT repaired in page content.
        let entityPage = Data("<html><body><p>&Icirc;&aacute;&ccedil;&icirc;&eth;</p></body></html>".utf8)
        let entityTranscoded = try HTMLTranscoder.transcodeHTML(entityPage, detection: EncodingDetectionResult(encoding: .utf8, source: .strictUTF8, confidence: .high))
        XCTAssertTrue(entityTranscoded.text.contains("&Icirc;&aacute;&ccedil;&icirc;&eth;"))
        XCTAssertFalse(entityTranscoded.text.contains("Обзор"))

        // Malformed bytes for a manual choice throw and never fall back.
        let manual = EncodingDetectionResult(encoding: .utf8, source: .manualSelection, confidence: .certain, selection: .utf8)
        let firstNonASCII = data.firstIndex(where: { $0 >= 0x80 }).map { data.distance(from: data.startIndex, to: $0) } ?? 0
        XCTAssertThrowsError(try HTMLTranscoder.transcodeHTML(data, detection: manual)) { error in
            XCTAssertEqual(error as? TextDecodingError, .malformedSequence(encoding: .utf8, byteOffset: firstNonASCII))
        }

        // Convenience overload runs the detector with the given override.
        let detector = TextEncodingDetector(samples: [EncodingSample(path: "/Intro.html", data: data)], hints: EncodingHints(systemLocale: 0x0419))
        let viaDetector = try HTMLTranscoder.transcodeHTML(data, override: .automatic, detector: detector)
        XCTAssertEqual(viaDetector.sourceEncoding, .windows1251)
        XCTAssertEqual(viaDetector.detection.source, .inBandDeclaration)
    }

    func testResourceClassificationAndPassThrough() {
        XCTAssertTrue(HTMLTranscoder.isTextResource(path: "/Intro.html", mimeType: "text/html"))
        XCTAssertTrue(HTMLTranscoder.isTextResource(path: "/style.css", mimeType: nil))
        XCTAssertTrue(HTMLTranscoder.isTextResource(path: "/page.htm", mimeType: "application/octet-stream"))
        XCTAssertTrue(HTMLTranscoder.isTextResource(path: nil, mimeType: "text/css"))
        XCTAssertTrue(HTMLTranscoder.isTextResource(path: "/doc.xhtml", mimeType: "application/xhtml+xml"))
        XCTAssertFalse(HTMLTranscoder.isTextResource(path: "/image.png", mimeType: "image/png"))
        XCTAssertFalse(HTMLTranscoder.isTextResource(path: "/logo.gif", mimeType: nil))
        XCTAssertFalse(HTMLTranscoder.isTextResource(path: "/photo.jpg", mimeType: "image/jpeg"))
        XCTAssertFalse(HTMLTranscoder.isTextResource(path: "/font.woff2", mimeType: "font/woff2"))
        XCTAssertFalse(HTMLTranscoder.isTextResource(path: "/archive.zip", mimeType: "application/zip"))
        XCTAssertFalse(HTMLTranscoder.isTextResource(path: nil, mimeType: nil))

        let png = encodingTestData(hex: "89 50 4E 47 0D 0A 1A 0A 00 00 00 0D")
        let detection = EncodingDetectionResult(encoding: .windows1251, source: .inBandDeclaration, confidence: .high)
        let outcome = HTMLTranscoder.transcodeResource(png, path: "/image.png", mimeType: "image/png", detection: detection)
        XCTAssertEqual(outcome, .passThrough(png))
        XCTAssertEqual(png, encodingTestData(hex: "89 50 4E 47 0D 0A 1A 0A 00 00 00 0D"), "binary payload must stay untouched")

        let htmlData = "<meta charset=\"windows-1251\"><p>Привет</p>".data(using: .windowsCP1251)!
        if case let .transcoded(transcoded) = HTMLTranscoder.transcodeResource(htmlData, path: "/a.html", mimeType: "text/html", detection: detection) {
            XCTAssertEqual(transcoded.sourceEncoding, .windows1251)
            XCTAssertEqual(transcoded.text, "<p>Привет</p>")
        } else {
            XCTFail("HTML resource should transcode")
        }

        let broken = Data([0xFF, 0xFF])
        let failed = HTMLTranscoder.transcodeResource(broken, path: "/a.html", mimeType: "text/html", detection: EncodingDetectionResult(encoding: .utf8, source: .manualSelection, confidence: .certain, selection: .utf8))
        if case let .failed(error) = failed {
            XCTAssertEqual(error, .malformedSequence(encoding: .utf8, byteOffset: 0))
        } else {
            XCTFail("malformed HTML under a manual encoding must fail without falling back")
        }
    }

    // MARK: CSS

    func testCSSDecodingUsesOwnDeclarationOrInheritedEncodingAndNormalizesCharset() throws {
        let css = "@charset \"windows-1251\";\nbody { font-family: \"Times New Roman\"; } /* Привет */\np { content: \"Обзор\"; }"
        let cssCP1251 = css.data(using: .windowsCP1251)!
        let declared = try CSSDecoder.transcode(cssCP1251, inherited: nil)
        XCTAssertEqual(declared.sourceEncoding, .windows1251)
        XCTAssertEqual(declared.detection.source, .inBandDeclaration)
        XCTAssertEqual(declared.detection.declaredLabel, "windows-1251")
        XCTAssertTrue(declared.hadCharsetRule)
        XCTAssertTrue(declared.normalizedCharsetRule)
        XCTAssertTrue(declared.text.hasPrefix("@charset \"UTF-8\";\n"))
        XCTAssertTrue(declared.text.contains("/* Привет */"))
        XCTAssertTrue(declared.text.contains("content: \"Обзор\";"))
        XCTAssertFalse(declared.text.lowercased().contains("windows-1251"))
        XCTAssertEqual(declared.data, Data(declared.text.utf8))
        XCTAssertEqual(CSSDecoder.charsetDeclaration(in: cssCP1251)?.resolvedEncoding, .windows1251)

        // No @charset: inherit the document encoding and prepend a normalized rule.
        let plainCSS = "body { color: red; } /* Привет */".data(using: .windowsCP1251)!
        XCTAssertNil(CSSDecoder.charsetDeclaration(in: plainCSS))
        let inherited = EncodingDetectionResult(encoding: .windows1251, source: .inBandDeclaration, confidence: .high)
        let inheritedResult = try CSSDecoder.transcode(plainCSS, inherited: inherited)
        XCTAssertEqual(inheritedResult.sourceEncoding, .windows1251)
        XCTAssertEqual(inheritedResult.detection, inherited)
        XCTAssertFalse(inheritedResult.hadCharsetRule)
        XCTAssertTrue(inheritedResult.normalizedCharsetRule)
        XCTAssertTrue(inheritedResult.text.hasPrefix("@charset \"UTF-8\";\n"))
        XCTAssertTrue(inheritedResult.text.contains("/* Привет */"))

        // Manual override wins over @charset and inherited encoding.
        let manual = try CSSDecoder.transcode(cssCP1251, inherited: inherited, override: .windows1252)
        XCTAssertEqual(manual.sourceEncoding, .windows1252)
        XCTAssertEqual(manual.detection.source, .manualSelection)
        XCTAssertTrue(manual.text.hasPrefix("@charset \"UTF-8\";\n"))

        // BOM wins over @charset.
        let bomCSS = Data([0xEF, 0xBB, 0xBF]) + Data("@charset \"windows-1251\";\nbody { content: \"Привет\"; }".utf8)
        let bomResult = try CSSDecoder.transcode(bomCSS, inherited: inherited)
        XCTAssertEqual(bomResult.sourceEncoding, .utf8)
        XCTAssertEqual(bomResult.detection.source, .byteOrderMark)
        XCTAssertTrue(bomResult.hadByteOrderMark)
        XCTAssertTrue(bomResult.text.hasPrefix("@charset \"UTF-8\";"))

        // No declaration, no inherited encoding: strict UTF-8, then Windows-1252 fallback.
        let utf8CSS = Data("@charset \"utf-8\"; body { content: \"Привет\"; }".utf8)
        let utf8Result = try CSSDecoder.transcode(utf8CSS, inherited: nil)
        XCTAssertEqual(utf8Result.sourceEncoding, .utf8)
        let westernCSS = "body { content: \"Café crème\"; }".data(using: .windowsCP1252)!
        let westernResult = try CSSDecoder.transcode(westernCSS, inherited: nil)
        XCTAssertEqual(westernResult.sourceEncoding, .windows1252)
        XCTAssertEqual(westernResult.detection.source, .windows1252Fallback)
        let asciiCSS = Data("body { color: blue; }".utf8)
        XCTAssertEqual(try CSSDecoder.transcode(asciiCSS, inherited: nil).sourceEncoding, .utf8)

        // @charset that is not at the very beginning is ignored.
        XCTAssertNil(CSSDecoder.charsetDeclaration(in: Data("/* comment */\n@charset \"windows-1251\";\n".utf8)))
        let lateCharset = "/* comment */\n@charset \"windows-1251\";\nbody { color: red; }".data(using: .windowsCP1251)!
        let lateResult = try CSSDecoder.transcode(lateCharset, inherited: nil)
        XCTAssertEqual(lateResult.hadCharsetRule, false)
        XCTAssertNotEqual(lateResult.sourceEncoding, .windows1251)
        XCTAssertEqual(lateResult.sourceEncoding, .utf8)
        XCTAssertTrue(lateResult.text.hasPrefix("@charset \"UTF-8\";\n/* comment */"))

        // Resource-level CSS transcode path.
        if case let .cssTranscoded(result) = HTMLTranscoder.transcodeResource(plainCSS, path: "/Main.css", mimeType: nil, detection: inherited) {
            XCTAssertEqual(result.sourceEncoding, .windows1251)
            XCTAssertTrue(result.text.hasPrefix("@charset \"UTF-8\";\n"))
        } else {
            XCTFail("CSS resource should be cssTranscoded")
        }
    }


    // MARK: Automatic navigation with an ASCII legacy-entity sitemap under a UTF-8 document hint

    func testAutomaticNavigationUsesLocaleCP1251ForASCIIEntitySitemapUnderUTF8DocumentHint() throws {
        // Modern CHM layout: UTF-8 pages (declared) + pure-ASCII HTML Help sitemap with CP1251
        // legacy entities. Locale 0x0419 plus repeated legacy-entity improvement selects CP1251.
        func utf8Page(title: String, body: String) -> Data {
            Data("<!DOCTYPE html>\n<html lang=\"ru\">\n<head>\n<meta charset=\"utf-8\">\n<title>\(title)</title>\n</head>\n<body>\n<h1>\(title)</h1>\n<p>\(body)</p>\n</body>\n</html>\n".utf8)
        }
        let samples = [
            EncodingSample(path: "/index.html", data: utf8Page(title: "OSzone.net — Прощальное сообщение", body: "До свидания")),
            EncodingSample(path: "/catalog.html", data: utf8Page(title: "Документация OSzone", body: "Каталог")),
            EncodingSample(path: "/forum.html", data: utf8Page(title: "Компьютерный форум OSzone.net", body: "Форум")),
            EncodingSample(path: "/subforum/forum-3.html", data: utf8Page(title: "Клиентские ОС Microsoft", body: "Обсуждение")),
        ]
        let hints = EncodingHints(systemLocale: 0x0419, archiveLanguageID: 0x0419, defaultTopicPath: "index.html", sitemapPath: "TOC.hhc")
        let detector = TextEncodingDetector(samples: samples, hints: hints)
        XCTAssertEqual(detector.automaticDocumentDetection.encoding, .utf8)
        XCTAssertEqual(detector.automaticDocumentDetection.source, .inBandDeclaration)

        let tocText = #"""
        <!DOCTYPE HTML PUBLIC "-//IETF//DTD HTML//EN">
        <HTML><BODY>
        <UL>
        <LI><OBJECT type="text/sitemap"><param name="Name" value="&Auml;&icirc; &ntilde;&acirc;&egrave;&auml;&agrave;&iacute;&egrave;&yuml;"><param name="Local" value="index.html"></OBJECT>
        <LI><OBJECT type="text/sitemap"><param name="Name" value="&Auml;&icirc;&ecirc;&oacute;&igrave;&aring;&iacute;&ograve;&agrave;&ouml;&egrave;&yuml; OSzone"><param name="Local" value="catalog.html"></OBJECT>
        <LI><OBJECT type="text/sitemap"><param name="Name" value="&Ocirc;&icirc;&eth;&oacute;&igrave;"><param name="Local" value="forum.html"></OBJECT>
        <LI><OBJECT type="text/sitemap"><param name="Name" value="Microsoft Windows 8 &egrave; 8.1"><param name="Local" value="subforum/forum-116.html"></OBJECT>
        <LI><OBJECT type="text/sitemap"><param name="Name" value="Microsoft Office (Word, Excel, Outlook &egrave; &ograve;.&auml;.)"><param name="Local" value="office.html"></OBJECT>
        <LI><OBJECT type="text/sitemap"><param name="Name" value="Caf&eacute; &agrave; Paris"><param name="Local" value="cafe.html"></OBJECT>
        <LI><OBJECT type="text/sitemap"><param name="Name" value="A &amp; B"><param name="Local" value="amp.html"></OBJECT>
        <LI><OBJECT type="text/sitemap"><param name="Name" value="&#1054;&#1073;&#1079;&#1086;&#1088;"><param name="Local" value="obzor.html"></OBJECT>
        </UL>
        </BODY></HTML>
        """#
        let tocData = Data(tocText.utf8)
        XCTAssertFalse(TextDecoder.containsNonASCII(tocData))
        XCTAssertTrue(HTMLCharsetSniffer.declarations(in: tocData).isEmpty)

        let navSamples = [EncodingSample(path: "/TOC.hhc", data: tocData, kind: .sitemap)]
        let navigation = detector.detectNavigation(samples: navSamples, navigationSelection: .automatic, documentSelection: .automatic)
        XCTAssertEqual(navigation.encoding, .windows1251)
        XCTAssertEqual(navigation.source, .windowsLanguageID)
        XCTAssertEqual(navigation.confidence, .medium)
        XCTAssertNil(navigation.hintEncoding)
        XCTAssertFalse(navigation.reviewedDeclarations)
        XCTAssertEqual(navigation.selection, .automatic)
        XCTAssertFalse(navigation.isManualOverride)

        let resource = detector.detectNavigationResource(
            data: tocData,
            path: "/TOC.hhc",
            kind: .sitemap,
            navigationSelection: .automatic,
            documentSelection: .automatic,
            navigationFallback: navigation
        )
        XCTAssertEqual(resource.encoding, .windows1251)
        XCTAssertEqual(resource.source, .inheritedDocumentHint)
        XCTAssertEqual(resource.hintEncoding, .windows1251)

        let text = try TextDecoder.decodeString(tocData, as: resource.encoding)
        let expected = [
            "До свидания",
            "Документация OSzone",
            "Форум",
            "Microsoft Windows 8 и 8.1",
            "Microsoft Office (Word, Excel, Outlook и т.д.)",
            "Café à Paris",
            "A & B",
            "Обзор",
        ]
        let options = SitemapParseOptions(
            encoding: resource.encoding,
            mode: .automatic,
            evidence: LegacyRepairEvidence(localeEncoding: .windows1251, topicTitles: ["До свидания", "Документация OSzone"]),
            basePath: "/TOC.hhc"
        )
        let parsed = HTMLHelpSitemapParser.parseContents(text: text, options: options)
        XCTAssertTrue(parsed.warnings.isEmpty, "\(parsed.warnings.map(\.message))")
        XCTAssertTrue(parsed.labelSummary.localeAgrees)
        XCTAssertTrue(parsed.labelSummary.repairApplied)
        XCTAssertEqual(parsed.flattenedNodes().map(\.title), expected)
        XCTAssertEqual(parsed.nodes.map(\.rawTitle), [
            "&Auml;&icirc; &ntilde;&acirc;&egrave;&auml;&agrave;&iacute;&egrave;&yuml;",
            "&Auml;&icirc;&ecirc;&oacute;&igrave;&aring;&iacute;&ograve;&agrave;&ouml;&egrave;&yuml; OSzone",
            "&Ocirc;&icirc;&eth;&oacute;&igrave;",
            "Microsoft Windows 8 &egrave; 8.1",
            "Microsoft Office (Word, Excel, Outlook &egrave; &ograve;.&auml;.)",
            "Caf&eacute; &agrave; Paris",
            "A &amp; B",
            "&#1054;&#1073;&#1079;&#1086;&#1088;",
        ])

        // Negative control: without locale evidence the UTF-8 document hint is inherited and
        // legacy entities keep their ordinary DOM expansion (no repair without corroboration).
        let englishDetector = TextEncodingDetector(samples: samples, hints: EncodingHints())
        let englishNav = englishDetector.detectNavigation(samples: navSamples, navigationSelection: .automatic, documentSelection: .automatic)
        XCTAssertEqual(englishNav.encoding, .utf8)
        XCTAssertEqual(englishNav.source, .inheritedDocumentHint)
        let ordinaryText = try TextDecoder.decodeString(tocData, as: englishNav.encoding)
        let ordinary = HTMLHelpSitemapParser.parseContents(
            text: ordinaryText,
            options: SitemapParseOptions(encoding: englishNav.encoding, mode: .automatic, evidence: LegacyRepairEvidence())
        )
        XCTAssertEqual(ordinary.flattenedNodes().first?.title, "Äî ñâèäàíèÿ")
        XCTAssertFalse(ordinary.labelSummary.repairApplied)

        // Manual Contents & Index selection stays manual and repairs the same real labels.
        let manualNav = detector.detectNavigation(samples: navSamples, navigationSelection: .windows1251, documentSelection: .automatic)
        XCTAssertEqual(manualNav.encoding, .windows1251)
        XCTAssertEqual(manualNav.source, .manualSelection)
        let manualText = try TextDecoder.decodeString(tocData, as: manualNav.encoding)
        let manual = HTMLHelpSitemapParser.parseContents(
            text: manualText,
            options: SitemapParseOptions(encoding: manualNav.encoding, mode: .manual, evidence: LegacyRepairEvidence())
        )
        XCTAssertEqual(manual.flattenedNodes().map(\.title), expected)

        // A single eligible run is not "repeated improvement": a one-label sitemap does not
        // override the UTF-8 document hint on locale alone.
        let single = #"<UL><LI><OBJECT type="text/sitemap"><param name="Name" value="&Ocirc;&icirc;&eth;&oacute;&igrave;"><param name="Local" value="forum.html"></OBJECT></UL>"#
        let singleNav = detector.detectNavigation(
            samples: [EncodingSample(path: "/one.hhc", data: Data(single.utf8), kind: .sitemap)],
            navigationSelection: .automatic,
            documentSelection: .automatic
        )
        XCTAssertEqual(singleNav.encoding, .utf8)
        XCTAssertEqual(singleNav.source, .inheritedDocumentHint)
    }

}
