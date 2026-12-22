import Foundation
import CHMLib

/// Read-only archive surface used by the reader, the scheme handler and tests.
///
/// All methods are asynchronous so a caller on the main actor never performs the
/// blocking CHMLib work itself. Implementations serialize access to one handle.
public protocol CHMArchiveReading: Sendable {
    var url: URL { get }
    func members() async throws -> [CHMArchiveMember]
    func member(atPath path: String) async throws -> CHMArchiveMember
    func metadata() async throws -> CHMArchiveMetadata
    func read(_ path: String, maxLength: Int?, cancellation: CHMArchiveCancellationToken?) async throws -> Data
    func cancelPendingOperations()
    func close() async
}

public extension CHMArchiveReading {
    /// Read a whole resource with the archive's default limit.
    func read(_ path: String) async throws -> Data {
        try await read(path, maxLength: nil, cancellation: nil)
    }

    /// Read a whole resource with a caller limit capped at 64 MiB.
    func read(_ path: String, maxLength: Int) async throws -> Data {
        try await read(path, maxLength: maxLength, cancellation: nil)
    }

    /// Read a whole resource that a per-request token can cancel.
    func read(_ path: String, cancellation: CHMArchiveCancellationToken) async throws -> Data {
        try await read(path, maxLength: nil, cancellation: cancellation)
    }
}

/// Read-only CHM reader backed by the vendored CHMLib C target.
///
/// `CHMArchive` is an actor: every CHMLib call for a handle runs on the actor's
/// executor and therefore serialized, off the main actor. CHMLib is compiled
/// without its optional `CHM_MT` locks; this actor is the synchronization boundary.
///
/// Contract:
/// - `init(url:limits:)` opens the file read-only and validates the ITSF/ITSP headers
///   and directory bounds. It is synchronous and touches only the header pages; call
///   `open(at:limits:)` or create it inside a background task when opening off the
///   main actor is required.
/// - Member paths match exactly first. A path without a leading `/` then resolves
///   against the archive root. Only after both exact attempts does a Unicode
///   case-insensitive lookup run; several distinct matches throw `ambiguousMember`.
///   No path is ever interpreted as a host filesystem path; `..` is not resolved.
/// - `read` refuses directories, rejects a declared size above the effective limit
///   (default and ceiling 64 MiB, lowerable by `limits.maxResourceLength` or the
///   `maxLength` argument) before allocating, and throws `readFailed` when CHMLib
///   returns fewer bytes than declared.
/// - Cancellation: `Task` cancellation, `cancelPendingOperations()` (cancels every
///   operation on this handle that started before the call) and an optional
///   `CHMArchiveCancellationToken` per read all throw `CHMArchiveError.cancelled`.
///   Checks run at entry, per 256 KiB read chunk and per directory entry.
/// - `close()` waits for the actor, closes the C handle and is idempotent. Any
///   accessor after it throws `closed`. `deinit` closes an unclosed handle.
public actor CHMArchive: CHMArchiveReading {
    public nonisolated let url: URL
    public nonisolated let limits: CHMArchiveLimits

    private nonisolated let cancellation = ArchiveCancellation()
    private let archiveLocaleID: UInt16?

    private let handleBox: HandleBox
    private var index: ArchiveIndex?
    private var cachedMetadata: CHMArchiveMetadata?

    /// Opens an archive read-only. Throws `unsupportedURL`, `fileNotFound` or `openFailed`.
    public init(url: URL, limits: CHMArchiveLimits = .standard) throws {
        guard url.isFileURL else { throw CHMArchiveError.unsupportedURL(url) }
        let path = url.path
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            throw CHMArchiveError.fileNotFound(url)
        }
        guard !isDirectory.boolValue else { throw CHMArchiveError.openFailed(url) }

        let opened: OpaquePointer? = url.withUnsafeFileSystemRepresentation { representation in
            guard let representation else { return nil }
            return chm_open(representation)
        }
        guard let opened else { throw CHMArchiveError.openFailed(url) }

        self.url = url
        self.limits = limits
        self.handleBox = HandleBox(opened)
        self.archiveLocaleID = Self.readArchiveLocaleID(from: url)
        self.index = nil
        self.cachedMetadata = nil
    }

    /// Opens off the caller's executor. Throws `cancelled` if the calling task is already cancelled.
    public static func open(at url: URL, limits: CHMArchiveLimits = .standard) async throws -> CHMArchive {
        if Task.isCancelled { throw CHMArchiveError.cancelled }
        return try CHMArchive(url: url, limits: limits)
    }

    deinit {
        handleBox.close()
    }

    // MARK: - Public API

    /// All directory entries in archive order, including directories and `/#`, `/ $`
    /// and `::DataSpace` entries. Cached after the first call.
    public func members() throws -> [CHMArchiveMember] {
        try ensureOpen()
        let epoch = cancellation.currentEpoch
        return try loadIndex(epoch: epoch, token: nil).members
    }

    /// Resolves one member using the path rules in the type documentation.
    public func member(atPath path: String) throws -> CHMArchiveMember {
        try ensureOpen()
        let epoch = cancellation.currentEpoch
        let loaded = try loadIndex(epoch: epoch, token: nil)
        switch lookup(path, in: loaded) {
        case .found(let i): return loaded.entries[i].member
        case .notFound: throw CHMArchiveError.memberNotFound(path)
        case .ambiguous: throw CHMArchiveError.ambiguousMember(path)
        }
    }

    /// Metadata parsed from `/#SYSTEM` plus the archive locale from the ITSF header.
    /// Missing, oversized or truncated `/#SYSTEM` yields `rawSystem == nil` or a
    /// partial `records` list rather than failing the call. Throws `closed`,
    /// `cancelled` or enumeration errors.
    public func metadata() throws -> CHMArchiveMetadata {
        try ensureOpen()
        if let cachedMetadata { return cachedMetadata }
        let epoch = cancellation.currentEpoch
        let loaded = try loadIndex(epoch: epoch, token: nil)
        var rawSystem: Data?
        if case .found(let i) = lookup("/#SYSTEM", in: loaded) {
            do {
                rawSystem = try readEntry(
                    at: i, in: loaded, effectiveLimit: limits.maxResourceLength,
                    epoch: epoch, token: nil
                )
            } catch CHMArchiveError.cancelled {
                throw CHMArchiveError.cancelled
            } catch {
                rawSystem = nil
            }
        }
        let parsed = CHMArchiveMetadata(archiveLocaleID: archiveLocaleID, systemData: rawSystem)
        cachedMetadata = parsed
        return parsed
    }

    /// Reads a complete resource into memory.
    ///
    /// `maxLength` defaults to `limits.maxResourceLength`. The effective limit is
    /// `min(maxLength, limits.maxResourceLength, 64 MiB)`. A negative `maxLength`
    /// throws `invalidLimit`; a declared size above the limit throws `resourceTooLarge`.
    public func read(
        _ path: String,
        maxLength: Int? = nil,
        cancellation token: CHMArchiveCancellationToken? = nil
    ) throws -> Data {
        try ensureOpen()
        if let maxLength, maxLength < 0 { throw CHMArchiveError.invalidLimit(maxLength) }
        let epoch = cancellation.currentEpoch
        try checkCancellation(epoch: epoch, token: token)

        let loaded = try loadIndex(epoch: epoch, token: token)
        let index: Int
        switch lookup(path, in: loaded) {
        case .found(let found): index = found
        case .notFound: throw CHMArchiveError.memberNotFound(path)
        case .ambiguous: throw CHMArchiveError.ambiguousMember(path)
        }

        let requested = maxLength ?? limits.maxResourceLength
        let effectiveLimit = min(requested, limits.maxResourceLength, CHMArchiveLimits.hardMaximumResourceLength)
        return try readEntry(at: index, in: loaded, effectiveLimit: effectiveLimit, epoch: epoch, token: token)
    }

    /// Cancels every operation on this handle that has already started, without waiting
    /// for the actor. Operations started after this call use the new generation and run.
    public nonisolated func cancelPendingOperations() {
        cancellation.cancel()
    }

    /// Closes the C handle after any in-flight isolated work finishes. Idempotent.
    public func close() {
        guard handleBox.pointer != nil else { return }
        handleBox.close()
        self.index = nil
        self.cachedMetadata = nil
    }

    // MARK: - Reading

    private static let readChunkSize = 256 * 1024

    private func readEntry(
        at index: Int,
        in loaded: ArchiveIndex,
        effectiveLimit: Int,
        epoch: UInt64,
        token: CHMArchiveCancellationToken?
    ) throws -> Data {
        let entry = loaded.entries[index]
        let member = entry.member
        if member.isDirectory { throw CHMArchiveError.memberIsDirectory(member.path) }
        let total = member.length
        guard total <= UInt64(effectiveLimit) else {
            throw CHMArchiveError.resourceTooLarge(path: member.path, size: total, limit: effectiveLimit)
        }
        guard total > 0 else { return Data() }
        guard let handle = handleBox.pointer else { throw CHMArchiveError.closed }

        try checkCancellation(epoch: epoch, token: token)

        let totalInt = Int(total)
        var unit = chmUnitInfo()
        unit.start = entry.start
        unit.length = member.length
        unit.space = entry.space
        unit.flags = entry.flags

        var data = Data(count: totalInt)
        var offset = 0
        try data.withUnsafeMutableBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else {
                throw CHMArchiveError.readFailed(path: member.path, expected: totalInt, actual: 0)
            }
            while offset < totalInt {
                try checkCancellation(epoch: epoch, token: token)
                let chunk = min(Self.readChunkSize, totalInt - offset)
                let retrieved = chm_retrieve_object(
                    handle, &unit, base.advanced(by: offset), UInt64(offset), Int64(chunk)
                )
                guard retrieved == Int64(chunk) else {
                    let actual = offset + max(0, Int(retrieved))
                    throw CHMArchiveError.readFailed(path: member.path, expected: totalInt, actual: actual)
                }
                offset += chunk
            }
        }
        try checkCancellation(epoch: epoch, token: token)
        return data
    }

    // MARK: - Directory enumeration

    private func loadIndex(epoch: UInt64, token: CHMArchiveCancellationToken?) throws -> ArchiveIndex {
        if let index { return index }
        guard let handle = handleBox.pointer else { throw CHMArchiveError.closed }
        try checkCancellation(epoch: epoch, token: token)

        let context = EnumerationContext(
            maxMemberCount: limits.maxMemberCount,
            epoch: epoch,
            cancellation: cancellation,
            token: token
        )
        let status: Int32 = withExtendedLifetime(context) {
            chm_enumerate(
                handle,
                Int32(CHM_ENUMERATE_ALL),
                chmEnumerateCallback,
                Unmanaged.passUnretained(context).toOpaque()
            )
        }
        if context.cancelled { throw CHMArchiveError.cancelled }
        if context.limitReached { throw CHMArchiveError.memberLimitExceeded(limit: limits.maxMemberCount) }
        guard status != 0, !context.failed else { throw CHMArchiveError.enumerationFailed }
        try checkCancellation(epoch: epoch, token: token)

        var exact: [String: Int] = [:]
        var folded: [String: [Int]] = [:]
        exact.reserveCapacity(context.entries.count)
        folded.reserveCapacity(context.entries.count)
        for (i, entry) in context.entries.enumerated() {
            let path = entry.member.path
            if exact[path] == nil { exact[path] = i }
            folded[path.lowercased(), default: []].append(i)
        }

        let built = ArchiveIndex(
            entries: context.entries,
            exact: exact,
            folded: folded
        )
        index = built
        return built
    }

    private func lookup(_ path: String, in loaded: ArchiveIndex) -> LookupResult {
        if let i = loaded.exact[path] { return .found(i) }
        var keys = [path.lowercased()]
        if !path.hasPrefix("/") {
            let rooted = "/" + path
            if let i = loaded.exact[rooted] { return .found(i) }
            keys.append(rooted.lowercased())
        }

        var matches: [Int] = []
        var seenPaths = Set<String>()
        for key in keys {
            for i in loaded.folded[key] ?? [] {
                if seenPaths.insert(loaded.entries[i].member.path).inserted {
                    matches.append(i)
                }
            }
        }
        switch matches.count {
        case 0: return .notFound
        case 1: return .found(matches[0])
        default: return .ambiguous
        }
    }

    // MARK: - Helpers

    private func ensureOpen() throws {
        if handleBox.pointer == nil { throw CHMArchiveError.closed }
    }

    private func checkCancellation(epoch: UInt64, token: CHMArchiveCancellationToken?) throws {
        if Task.isCancelled || cancellation.isCancelled(since: epoch) || (token?.isCancelled ?? false) {
            throw CHMArchiveError.cancelled
        }
    }

    private static func readArchiveLocaleID(from url: URL) -> UInt16? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let header = try? file.read(upToCount: 0x18),
              header.count >= 0x18 else { return nil }
        let bytes = [UInt8](header)
        let value = UInt32(bytes[0x14])
            | UInt32(bytes[0x15]) << 8
            | UInt32(bytes[0x16]) << 16
            | UInt32(bytes[0x17]) << 24
        return UInt16(truncatingIfNeeded: value)
    }
}

// MARK: - Internal state

/// Owns the opaque CHMLib handle. Only the actor mutates `pointer`; `deinit` may read it.
private final class HandleBox: @unchecked Sendable {
    var pointer: OpaquePointer?

    init(_ pointer: OpaquePointer) {
        self.pointer = pointer
    }

    func close() {
        if let pointer {
            chm_close(pointer)
            self.pointer = nil
        }
    }
}

private final class ArchiveCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var epoch: UInt64 = 0

    var currentEpoch: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return epoch
    }

    func cancel() {
        lock.lock()
        epoch &+= 1
        lock.unlock()
    }

    func isCancelled(since start: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return epoch != start
    }
}

private struct ResolvedEntry {
    let member: CHMArchiveMember
    let start: UInt64
    let space: Int32
    let flags: Int32
}

private struct ArchiveIndex {
    let entries: [ResolvedEntry]
    let exact: [String: Int]
    let folded: [String: [Int]]

    var members: [CHMArchiveMember] { entries.map(\.member) }
}

private enum LookupResult {
    case found(Int)
    case notFound
    case ambiguous
}

private final class EnumerationContext {
    let maxMemberCount: Int
    let epoch: UInt64
    let cancellation: ArchiveCancellation
    let token: CHMArchiveCancellationToken?
    var entries: [ResolvedEntry] = []
    var cancelled = false
    var limitReached = false
    var failed = false

    init(maxMemberCount: Int, epoch: UInt64, cancellation: ArchiveCancellation, token: CHMArchiveCancellationToken?) {
        self.maxMemberCount = maxMemberCount
        self.epoch = epoch
        self.cancellation = cancellation
        self.token = token
        self.entries.reserveCapacity(min(maxMemberCount, 4096))
    }
}

private func chmEnumerateCallback(
    _ handle: OpaquePointer?,
    _ unitPointer: UnsafeMutablePointer<chmUnitInfo>?,
    _ contextPointer: UnsafeMutableRawPointer?
) -> Int32 {
    guard let unitPointer, let contextPointer else { return Int32(CHM_ENUMERATOR_FAILURE) }
    let context = Unmanaged<EnumerationContext>.fromOpaque(contextPointer).takeUnretainedValue()

    if context.entries.count >= context.maxMemberCount {
        context.limitReached = true
        return Int32(CHM_ENUMERATOR_FAILURE)
    }
    if Task.isCancelled || context.cancellation.isCancelled(since: context.epoch)
        || (context.token?.isCancelled ?? false) {
        context.cancelled = true
        return Int32(CHM_ENUMERATOR_FAILURE)
    }

    let unit = unitPointer.pointee
    let rawPath = withUnsafeBytes(of: unit.path) { raw in
        Array(raw.prefix(while: { $0 != 0 }))
    }
    let path = String(decoding: rawPath, as: UTF8.self)
    let flags = unit.flags
    let member = CHMArchiveMember(
        path: path,
        length: unit.length,
        isCompressed: unit.space != 0,
        isDirectory: (flags & Int32(CHM_ENUMERATE_DIRS)) != 0,
        isSpecial: (flags & Int32(CHM_ENUMERATE_SPECIAL)) != 0,
        isNormal: (flags & Int32(CHM_ENUMERATE_NORMAL)) != 0,
        isMeta: (flags & Int32(CHM_ENUMERATE_META)) != 0,
        rawFlags: flags
    )
    context.entries.append(ResolvedEntry(member: member, start: unit.start, space: unit.space, flags: flags))
    return Int32(CHM_ENUMERATOR_CONTINUE)
}
