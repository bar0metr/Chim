import Foundation

/// Stable identifier of a text encoding choice.
///
/// `rawValue` is the persistence key and must never be derived from a localized display name.
/// `.automatic` is a *selection*, not a decoder: callers resolve it through `TextEncodingDetector`
/// before calling `TextDecoder`. A manual selection never resolves to `.automatic`.
public enum TextEncodingID: String, CaseIterable, Codable, Hashable, Sendable {
    case automatic = "automatic"
    case utf8 = "utf-8"
    case utf16LE = "utf-16le"
    case utf16BE = "utf-16be"
    case windows1250 = "windows-1250"
    case windows1251 = "windows-1251"
    case windows1252 = "windows-1252"
    case windows1253 = "windows-1253"
    case windows1254 = "windows-1254"
    case windows1255 = "windows-1255"
    case windows1256 = "windows-1256"
    case windows1257 = "windows-1257"
    case windows1258 = "windows-1258"
    case koi8R = "koi8-r"
    case koi8U = "koi8-u"
    case ibm866 = "ibm866"
    case iso8859_1 = "iso-8859-1"
    case iso8859_5 = "iso-8859-5"
    case shiftJIS = "shift_jis"
    case gb18030 = "gb18030"
    case big5 = "big5"
    case eucKR = "euc-kr"

    /// True for the "Automatic" menu choice. Never a concrete decoding.
    public var isAutomatic: Bool { self == .automatic }

    /// True for every named encoding that can be persisted as a manual override.
    public var isConcrete: Bool { self != .automatic }

    /// Key into the application String Catalog. Display text is never persisted.
    public var localizationKey: String {
        switch self {
        case .automatic: return "encoding.automatic"
        case .utf8: return "encoding.utf8"
        case .utf16LE: return "encoding.utf16LE"
        case .utf16BE: return "encoding.utf16BE"
        case .windows1250: return "encoding.windows1250"
        case .windows1251: return "encoding.windows1251"
        case .windows1252: return "encoding.windows1252"
        case .windows1253: return "encoding.windows1253"
        case .windows1254: return "encoding.windows1254"
        case .windows1255: return "encoding.windows1255"
        case .windows1256: return "encoding.windows1256"
        case .windows1257: return "encoding.windows1257"
        case .windows1258: return "encoding.windows1258"
        case .koi8R: return "encoding.koi8r"
        case .koi8U: return "encoding.koi8u"
        case .ibm866: return "encoding.ibm866"
        case .iso8859_1: return "encoding.iso88591"
        case .iso8859_5: return "encoding.iso88595"
        case .shiftJIS: return "encoding.shiftjis"
        case .gb18030: return "encoding.gb18030"
        case .big5: return "encoding.big5"
        case .eucKR: return "encoding.euckr"
        }
    }

    /// English display name. The UI localizes `localizationKey`; charset names are not translated.
    public var englishDisplayName: String {
        switch self {
        case .automatic: return "Automatic"
        case .utf8: return "UTF-8"
        case .utf16LE: return "UTF-16LE"
        case .utf16BE: return "UTF-16BE"
        case .windows1250: return "Windows-1250"
        case .windows1251: return "Windows-1251"
        case .windows1252: return "Windows-1252"
        case .windows1253: return "Windows-1253"
        case .windows1254: return "Windows-1254"
        case .windows1255: return "Windows-1255"
        case .windows1256: return "Windows-1256"
        case .windows1257: return "Windows-1257"
        case .windows1258: return "Windows-1258"
        case .koi8R: return "KOI8-R"
        case .koi8U: return "KOI8-U"
        case .ibm866: return "IBM866"
        case .iso8859_1: return "ISO-8859-1"
        case .iso8859_5: return "ISO-8859-5"
        case .shiftJIS: return "Shift_JIS"
        case .gb18030: return "GB18030"
        case .big5: return "Big5"
        case .eucKR: return "EUC-KR"
        }
    }

    /// Canonical label for an explicit UTF-8 response header, CSS `@charset`, or WebKit.
    public var ianaName: String {
        switch self {
        case .automatic: return "utf-8"
        case .utf8: return "utf-8"
        case .utf16LE: return "utf-16le"
        case .utf16BE: return "utf-16be"
        case .windows1250, .windows1251, .windows1252, .windows1253, .windows1254,
             .windows1255, .windows1256, .windows1257, .windows1258, .koi8R, .koi8U,
             .ibm866, .iso8859_1, .iso8859_5, .gb18030, .eucKR:
            return rawValue
        case .shiftJIS: return "shift_jis"
        case .big5: return "big5"
        }
    }

    /// True for encodings whose ASCII byte range is the identity (everything except UTF-16).
    public var isASCIICompatible: Bool {
        self != .utf16LE && self != .utf16BE
    }

    public var isUnicode: Bool {
        self == .utf8 || self == .utf16LE || self == .utf16BE
    }

    public var isSingleByte: Bool {
        switch self {
        case .utf8, .utf16LE, .utf16BE, .shiftJIS, .gb18030, .big5, .eucKR:
            return false
        default:
            return true
        }
    }

    public var isCJK: Bool {
        self == .shiftJIS || self == .gb18030 || self == .big5 || self == .eucKR
    }

    /// The menu order used by View → Text Encoding.
    public static let concreteEncodings: [TextEncodingID] = allCases.filter { $0 != .automatic }

    /// Effective value text, e.g. "Automatic (Windows-1251)" or "Windows-1251".
    /// Returns the English form; the UI substitutes localized `localizationKey` text.
    public static func effectiveDescription(selection: TextEncodingID, resolved: TextEncodingID?) -> String {
        guard selection == .automatic else { return selection.englishDisplayName }
        guard let resolved, resolved != .automatic else { return selection.englishDisplayName }
        return "\(selection.englishDisplayName) (\(resolved.englishDisplayName))"
    }
}

public extension TextEncodingID {
    /// Resolves an HTML/CSS charset label to a concrete supported encoding.
    ///
    /// Labels are case-insensitive. Common WHATWG aliases are accepted. An explicit
    /// `iso-8859-1` label selects `.iso8859_1`; `.windows1252` is selected by its own labels and
    /// by the ASCII-only aliases (`us-ascii`, `ascii`). Unsupported labels return nil so the
    /// detector can ignore the declaration instead of guessing.
    init?(htmlLabel: String) {
        let trimmed = htmlLabel.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
        guard !trimmed.isEmpty else { return nil }
        let key = trimmed.lowercased()
        if key == "automatic" { return nil }
        if let direct = TextEncodingID(rawValue: key), direct != .automatic { self = direct; return }
        guard let mapped = TextEncodingID.htmlLabelMap[key] else { return nil }
        self = mapped
    }

    private static let htmlLabelMap: [String: TextEncodingID] = [
        // UTF-8
        "utf8": .utf8, "unicode-1-1-utf-8": .utf8, "unicode11utf8": .utf8, "unicode20utf8": .utf8,
        "x-unicode20utf8": .utf8, "csunicode11utf8": .utf8,
        // UTF-16
        "utf16": .utf16LE, "utf-16": .utf16LE, "ucs-2": .utf16LE, "ucs2": .utf16LE,
        "unicode": .utf16LE, "unicodefeff": .utf16LE, "iso-10646-ucs-2": .utf16LE,
        "unicodefffe": .utf16BE, "utf16be": .utf16BE,
        // Windows-1250 (Central European)
        "cp1250": .windows1250, "x-cp1250": .windows1250, "ms-ee": .windows1250, "windows1250": .windows1250,
        "iso-8859-2": .windows1250, "iso8859-2": .windows1250, "iso88592": .windows1250,
        "iso_8859-2": .windows1250, "iso_8859-2:1987": .windows1250, "iso-ir-101": .windows1250,
        "latin2": .windows1250, "l2": .windows1250, "csisolatin2": .windows1250,
        // Windows-1251 (Cyrillic)
        "cp1251": .windows1251, "x-cp1251": .windows1251, "windows1251": .windows1251,
        "ms-cyrl": .windows1251, "win-1251": .windows1251,
        // Windows-1252 (Western European)
        "cp1252": .windows1252, "x-cp1252": .windows1252, "windows1252": .windows1252,
        "ansi_x3.4-1968": .windows1252, "ascii": .windows1252, "us-ascii": .windows1252,
        "csascii": .windows1252, "iso-ir-6": .windows1252, "ansi_x3.4-1986": .windows1252,
        "iso646-us": .windows1252,
        // ISO-8859-1 (literal; WHATWG aliases are kept on the literal family)
        "iso-8859-1": .iso8859_1, "iso8859-1": .iso8859_1, "iso88591": .iso8859_1,
        "iso_8859-1": .iso8859_1, "iso_8859-1:1987": .iso8859_1, "iso-ir-100": .iso8859_1,
        "latin1": .iso8859_1, "l1": .iso8859_1, "cp819": .iso8859_1, "ibm819": .iso8859_1,
        "csisolatin1": .iso8859_1,
        // Windows-1253 (Greek)
        "cp1253": .windows1253, "x-cp1253": .windows1253, "windows1253": .windows1253,
        "iso-8859-7": .windows1253, "iso8859-7": .windows1253, "iso88597": .windows1253,
        "iso_8859-7": .windows1253, "iso_8859-7:1987": .windows1253, "iso-ir-126": .windows1253,
        "greek": .windows1253, "greek8": .windows1253, "elot_928": .windows1253, "ecma-118": .windows1253,
        "csisolatingreek": .windows1253, "sun_eu_greek": .windows1253,
        // Windows-1254 (Turkish)
        "cp1254": .windows1254, "x-cp1254": .windows1254, "windows1254": .windows1254,
        "iso-8859-9": .windows1254, "iso8859-9": .windows1254, "iso88599": .windows1254,
        "iso_8859-9": .windows1254, "iso_8859-9:1989": .windows1254, "iso-ir-148": .windows1254,
        "latin5": .windows1254, "l5": .windows1254, "csisolatin5": .windows1254, "latin5-tr": .windows1254,
        // Windows-1255 (Hebrew)
        "cp1255": .windows1255, "x-cp1255": .windows1255, "windows1255": .windows1255,
        "iso-8859-8": .windows1255, "iso8859-8": .windows1255, "iso88598": .windows1255,
        "iso_8859-8": .windows1255, "iso-8859-8-i": .windows1255, "iso8859-8-i": .windows1255,
        "hebrew": .windows1255, "visual": .windows1255, "logical": .windows1255,
        "csisolatinhebrew": .windows1255, "iso-ir-138": .windows1255,
        // Windows-1256 (Arabic)
        "cp1256": .windows1256, "x-cp1256": .windows1256, "windows1256": .windows1256,
        "iso-8859-6": .windows1256, "iso8859-6": .windows1256, "iso88596": .windows1256,
        "iso_8859-6": .windows1256, "iso_8859-6:1987": .windows1256, "iso-ir-127": .windows1256,
        "arabic": .windows1256, "asmo-708": .windows1256, "ecma-114": .windows1256,
        "csisolatinarabic": .windows1256,
        // Windows-1257 (Baltic)
        "cp1257": .windows1257, "x-cp1257": .windows1257, "windows1257": .windows1257,
        "iso-8859-13": .windows1257, "iso8859-13": .windows1257, "iso885913": .windows1257,
        "iso_8859-13": .windows1257, "baltic": .windows1257,
        "iso-8859-4": .windows1257, "iso8859-4": .windows1257, "iso88594": .windows1257,
        "iso_8859-4": .windows1257, "iso_8859-4:1988": .windows1257, "iso-ir-110": .windows1257,
        "latin4": .windows1257, "l4": .windows1257, "csisolatin4": .windows1257,
        // Windows-1258 (Vietnamese)
        "cp1258": .windows1258, "x-cp1258": .windows1258, "windows1258": .windows1258,
        // KOI8
        "koi8-r": .koi8R, "koi8r": .koi8R, "koi8": .koi8R, "koi8_r": .koi8R, "koi": .koi8R,
        "cskoi8r": .koi8R,
        "koi8-u": .koi8U, "koi8u": .koi8U, "koi8_u": .koi8U,
        // IBM866
        "ibm866": .ibm866, "866": .ibm866, "cp866": .ibm866, "csibm866": .ibm866,
        "ibm-866": .ibm866, "dos-866": .ibm866,
        // ISO-8859-5
        "iso-8859-5": .iso8859_5, "iso8859-5": .iso8859_5, "iso88595": .iso8859_5,
        "iso_8859-5": .iso8859_5, "iso_8859-5:1988": .iso8859_5, "iso-ir-144": .iso8859_5,
        "cyrillic": .iso8859_5, "csisolatincyrillic": .iso8859_5,
        // Shift_JIS
        "shift_jis": .shiftJIS, "shift-jis": .shiftJIS, "sjis": .shiftJIS, "x-sjis": .shiftJIS,
        "ms_kanji": .shiftJIS, "csshiftjis": .shiftJIS, "windows-31j": .shiftJIS,
        "cswindows31j": .shiftJIS, "ms932": .shiftJIS, "cp932": .shiftJIS, "shiftjis": .shiftJIS,
        // GB18030 / GBK family
        "gb18030": .gb18030, "gb18030-2000": .gb18030, "gb18030-2005": .gb18030,
        "gbk": .gb18030, "x-gbk": .gb18030, "gb2312": .gb18030, "gb_2312": .gb18030,
        "gb_2312-80": .gb18030, "chinese": .gb18030, "csgb2312": .gb18030,
        "csiso58gb231280": .gb18030, "iso-ir-58": .gb18030, "gb2312-80": .gb18030,
        // Big5
        "big5": .big5, "big5-hkscs": .big5, "cn-big5": .big5, "csbig5": .big5, "x-x-big5": .big5,
        // EUC-KR (decoded with the CP949 superset)
        "euc-kr": .eucKR, "euckr": .eucKR, "korean": .eucKR, "ks_c_5601-1987": .eucKR,
        "ksc5601": .eucKR, "ksx1001": .eucKR, "ksx1001:2002": .eucKR, "windows-949": .eucKR,
        "cp949": .eucKR, "uhc": .eucKR, "cseuckr": .eucKR, "ks_c_5601-1989": .eucKR,
    ]
}

/// Effective choice for the navigation control, applying the spec inheritance rule:
/// a manual Contents & Index selection wins; otherwise Automatic inherits a manual Document choice;
/// with both Automatic the returned value is `.automatic` and detection runs independently.
public enum EncodingSelectionPolicy {
    public static func effectiveNavigationSelection(
        navigation: TextEncodingID,
        document: TextEncodingID
    ) -> TextEncodingID {
        if navigation != .automatic { return navigation }
        return document
    }
}
