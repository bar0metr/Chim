import Foundation

// MARK: - Members

/// One entry from the archive directory, as CHMLib reports it.
public struct CHMArchiveMember: Hashable, Sendable {
    /// Path stored in the directory page, for example `/Introduction.html`.
    public let path: String
    /// Uncompressed size declared by the directory entry. `read` verifies it; directories use `0`.
    public let length: UInt64
    /// True when the bytes live in the `MSCompressed` space and require LZX decoding.
    public let isCompressed: Bool
    /// True when the path ends with `/`.
    public let isDirectory: Bool
    /// True for `/#...` and `/$...` resources such as `/#SYSTEM`.
    public let isSpecial: Bool
    /// True for regular book resources below the archive root.
    public let isNormal: Bool
    /// True for `::DataSpace/...` control entries.
    public let isMeta: Bool
    /// Unmodified CHMLib `CHM_ENUMERATE_*` type flags.
    public let rawFlags: Int32

    public var isFile: Bool { !isDirectory }
}

// MARK: - Limits

/// Caller-tunable caps. Values above the hard limits are clamped.
public struct CHMArchiveLimits: Sendable, Equatable {
    /// Hard ceiling for one resource read, 64 MiB.
    public static let hardMaximumResourceLength = 64 * 1024 * 1024
    /// Hard ceiling for directory enumeration.
    public static let hardMaximumMemberCount = 1_000_000
    public static let standard = CHMArchiveLimits()

    /// Default per-resource ceiling. A `maxLength` argument can lower it, never raise it.
    public let maxResourceLength: Int
    /// Enumeration stops with `memberLimitExceeded` after this many entries.
    public let maxMemberCount: Int

    public init(
        maxResourceLength: Int = CHMArchiveLimits.hardMaximumResourceLength,
        maxMemberCount: Int = 250_000
    ) {
        self.maxResourceLength = min(max(maxResourceLength, 0), Self.hardMaximumResourceLength)
        self.maxMemberCount = min(max(maxMemberCount, 0), Self.hardMaximumMemberCount)
    }
}

// MARK: - Errors

/// Archive failures. Presentation text belongs to the UI layer, which maps these cases.
public enum CHMArchiveError: Error, Equatable, Sendable, CustomStringConvertible {
    case unsupportedURL(URL)
    case fileNotFound(URL)
    /// The file exists but `chm_open` rejected it (bad signature, version, header or truncated directory).
    case openFailed(URL)
    /// `close()` already ran on this handle.
    case closed
    /// `Task` cancellation, `cancelPendingOperations()` or the per-read token fired.
    case cancelled
    case memberNotFound(String)
    /// Several distinct members match the requested path case-insensitively.
    case ambiguousMember(String)
    case memberIsDirectory(String)
    /// Declared size exceeds the effective limit; nothing was allocated or read.
    case resourceTooLarge(path: String, size: UInt64, limit: Int)
    /// `maxLength` was negative.
    case invalidLimit(Int)
    /// The directory or resource ended early, or LZX decoding failed.
    case readFailed(path: String, expected: Int, actual: Int)
    case enumerationFailed
    case memberLimitExceeded(limit: Int)

    public var description: String {
        switch self {
        case .unsupportedURL(let url): return "Unsupported URL: \(url)"
        case .fileNotFound(let url): return "File not found: \(url.path)"
        case .openFailed(let url): return "Not a readable CHM archive: \(url.path)"
        case .closed: return "Archive is closed"
        case .cancelled: return "Archive operation cancelled"
        case .memberNotFound(let path): return "Member not found: \(path)"
        case .ambiguousMember(let path): return "Ambiguous member path: \(path)"
        case .memberIsDirectory(let path): return "Member is a directory: \(path)"
        case .resourceTooLarge(let path, let size, let limit):
            return "Resource \(path) is \(size) bytes, limit is \(limit)"
        case .invalidLimit(let value): return "Invalid read limit: \(value)"
        case .readFailed(let path, let expected, let actual):
            return "Short or corrupt read for \(path): expected \(expected) bytes, got \(actual)"
        case .enumerationFailed: return "Archive directory could not be enumerated"
        case .memberLimitExceeded(let limit): return "Archive exceeds the \(limit)-member limit"
        }
    }
}

// MARK: - Cancellation

/// Cooperative token for cancelling one in-flight `read`. Checked before and between chunks.
public final class CHMArchiveCancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    public init() {}

    public func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

// MARK: - /#SYSTEM metadata

/// One non-empty record from `/#SYSTEM`: a 16-bit code, a 16-bit length and payload bytes.
public struct CHMSystemRecord: Hashable, Sendable {
    public static let contentsFileCode: UInt16 = 0x0000
    public static let indexFileCode: UInt16 = 0x0001
    public static let defaultTopicCode: UInt16 = 0x0002
    public static let titleCode: UInt16 = 0x0003
    public static let localeCode: UInt16 = 0x0004
    public static let compilerVersionCode: UInt16 = 0x0009
    public static let timestampCode: UInt16 = 0x000A

    public let code: UInt16
    public let data: Data
}

/// Parsed view of `/#SYSTEM` plus the archive locale from the ITSF header.
public struct CHMArchiveMetadata: Equatable, Sendable {
    /// Low 16 bits of the ITSF `lang_id` field (offset `0x14`). `nil` when the header was unreadable.
    public let archiveLocaleID: UInt16?
    /// First four bytes of `/#SYSTEM` as a little-endian integer when records
    /// follow that version header. `nil` for bare record streams or unreadable data.
    public let systemFormatVersion: UInt32?
    /// Complete raw `/#SYSTEM` bytes, bounded by the resource limit. `nil` when absent or unreadable.
    public let rawSystem: Data?
    /// Non-empty records in source order. Empty records act as padding and are dropped.
    /// A bare stream without the four-byte version prefix is parsed from byte 0.
    public let records: [CHMSystemRecord]
    /// False when `rawSystem` is missing, shorter than a record header, or a
    /// record header or payload runs past its end.
    public let isSystemWellFormed: Bool

    /// Locale from `/#SYSTEM` record 4 (first two bytes, little-endian).
    public var systemLocaleID: UInt16? {
        guard let data = rawPayload(forCode: CHMSystemRecord.localeCode), data.count >= 2 else { return nil }
        let bytes = [UInt8](data.prefix(2))
        return UInt16(bytes[0]) | UInt16(bytes[1]) << 8
    }

    /// Record 2, trailing NUL bytes trimmed, decoded as UTF-8 (invalid sequences replaced).
    public var defaultTopic: String? { text(forCode: CHMSystemRecord.defaultTopicCode) }
    /// Record 3, decoded like `defaultTopic`.
    public var title: String? { text(forCode: CHMSystemRecord.titleCode) }
    /// Record 0: the `.hhc` sitemap path as stored, usually without a leading slash.
    public var sitemapPath: String? { text(forCode: CHMSystemRecord.contentsFileCode) }
    /// Record 1: the `.hhk` keyword index path as stored.
    public var indexPath: String? { text(forCode: CHMSystemRecord.indexFileCode) }
    /// Record 9, for example `HHA Version 4.74.8702`.
    public var compilerVersion: String? { text(forCode: CHMSystemRecord.compilerVersionCode) }

    /// First non-empty record with `code`, or `nil`. Use this for non-UTF-8 titles.
    public func rawPayload(forCode code: UInt16) -> Data? {
        records.first(where: { $0.code == code })?.data
    }

    private func text(forCode code: UInt16) -> String? {
        guard let data = rawPayload(forCode: code) else { return nil }
        var end = data.count
        while end > 0, data[data.startIndex + end - 1] == 0 {
            end -= 1
        }
        guard end > 0 else { return nil }
        let bytes = [UInt8](data.prefix(end))
        return String(decoding: bytes, as: UTF8.self)
    }

    init(archiveLocaleID: UInt16?, systemData: Data?) {
        self.archiveLocaleID = archiveLocaleID
        self.rawSystem = systemData

        guard let systemData else {
            self.systemFormatVersion = nil
            self.records = []
            self.isSystemWellFormed = false
            return
        }

        let bytes = [UInt8](systemData)
        guard bytes.count >= 4 else {
            self.systemFormatVersion = nil
            self.records = []
            self.isSystemWellFormed = false
            return
        }

        let version =
            UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
        let prefixed = Self.walkSystemRecords(bytes, from: 4)

        // Versioned /#SYSTEM starts with a 4-byte format version. Some writers
        // emit the bare record stream instead; retry from byte 0 when the
        // versioned walk yields nothing usable.
        if !prefixed.records.isEmpty {
            self.systemFormatVersion = version
            self.records = prefixed.records
            self.isSystemWellFormed = prefixed.wellFormed
            return
        }
        let unprefixed = Self.walkSystemRecords(bytes, from: 0)
        if !unprefixed.records.isEmpty {
            self.systemFormatVersion = nil
            self.records = unprefixed.records
            self.isSystemWellFormed = unprefixed.wellFormed
            return
        }
        self.systemFormatVersion = nil
        self.records = []
        self.isSystemWellFormed = unprefixed.wellFormed
    }

    private static func walkSystemRecords(
        _ bytes: [UInt8],
        from start: Int
    ) -> (records: [CHMSystemRecord], wellFormed: Bool) {
        var parsed: [CHMSystemRecord] = []
        var offset = start
        var wellFormed = true
        while bytes.count - offset >= 4 {
            let code = UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
            let length = Int(bytes[offset + 2]) | Int(bytes[offset + 3]) << 8
            offset += 4
            guard length <= bytes.count - offset else {
                wellFormed = false
                break
            }
            if length > 0 {
                parsed.append(CHMSystemRecord(code: code, data: Data(bytes[offset..<(offset + length)])))
            }
            offset += length
        }
        return (parsed, wellFormed)
    }
}
