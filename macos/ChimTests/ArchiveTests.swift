import XCTest
import CryptoKit
@testable import Chim

final class ArchiveTests: XCTestCase {
    private static let referenceFixtureDigest =
        "f084418262a7048812c442fd2773c760c90e5473334cb3d7973664a728f5d5a3"

    private var temporaryDirectories: [URL] = []

    override func tearDown() {
        for directory in temporaryDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        temporaryDirectories = []
        super.tearDown()
    }

    // MARK: - Reference fixture (only when explicitly downloaded under build/fixtures)

    func testReferenceFixtureMetadataAndMembers() async throws {
        let url = try verifiedReferenceFixtureURL()
        let archive = try CHMArchive(url: url)
        let members = try await archive.members()

        XCTAssertEqual(members.count, 30)
        let byPath = Dictionary(uniqueKeysWithValues: members.map { ($0.path, $0) })

        let root = try XCTUnwrap(byPath["/"])
        XCTAssertTrue(root.isDirectory)
        XCTAssertTrue(root.isNormal)
        XCTAssertEqual(root.length, 0)

        let system = try XCTUnwrap(byPath["/#SYSTEM"])
        XCTAssertTrue(system.isFile)
        XCTAssertTrue(system.isSpecial)
        XCTAssertFalse(system.isNormal)
        XCTAssertFalse(system.isCompressed)
        XCTAssertEqual(system.length, 4282)

        let intro = try XCTUnwrap(byPath["/Introduction.html"])
        XCTAssertEqual(intro.length, 3148)
        XCTAssertTrue(intro.isCompressed)
        XCTAssertTrue(intro.isNormal)
        XCTAssertTrue(intro.isFile)

        let sitemap = try XCTUnwrap(byPath["/Table of Contents.hhc"])
        XCTAssertEqual(sitemap.length, 4296)
        XCTAssertTrue(sitemap.isCompressed)

        let meta = try XCTUnwrap(byPath["::DataSpace/NameList"])
        XCTAssertTrue(meta.isMeta)
        XCTAssertEqual(meta.length, 60)

        let metadata = try await archive.metadata()
        XCTAssertEqual(metadata.archiveLocaleID, 0x0419)
        XCTAssertEqual(metadata.systemLocaleID, 0x0419)
        XCTAssertEqual(metadata.systemFormatVersion, 3)
        XCTAssertTrue(metadata.isSystemWellFormed)
        XCTAssertEqual(metadata.records.count, 10)
        XCTAssertEqual(metadata.title, "Universal Viewer")
        XCTAssertEqual(metadata.defaultTopic, "Introduction.html")
        XCTAssertEqual(metadata.sitemapPath, "Table of Contents.hhc")
        XCTAssertNil(metadata.indexPath)
        XCTAssertEqual(metadata.compilerVersion, "HHA Version 4.74.8702")

        let rawSystem = try XCTUnwrap(metadata.rawSystem)
        XCTAssertEqual(rawSystem.count, 4282)
        XCTAssertEqual(Self.sha256Hex(rawSystem), "eb15c872e6bcd3c59c893234af6e87f7b88b7b7a1479d27929bd4d4166080a4f")
        let rawLocale = try XCTUnwrap(metadata.rawPayload(forCode: CHMSystemRecord.localeCode))
        XCTAssertEqual([UInt8](rawLocale.prefix(4)), [0x19, 0x04, 0x00, 0x00])

        await archive.close()
    }

    func testReferenceFixtureReadsCompressedAndRawResources() async throws {
        let url = try verifiedReferenceFixtureURL()
        let archive = try CHMArchive(url: url)

        let intro = try await archive.read("/Introduction.html")
        XCTAssertEqual(intro.count, 3148)
        XCTAssertEqual(Self.sha256Hex(intro), "cf4886864c12cde27c9db95a40e0f4331e0620f7c67f3fdc4419b9a0b429dc9a")
        XCTAssertNotNil(intro.range(of: Data("windows-1251".utf8)))
        // "Введение" in Windows-1251, stored as legacy bytes in the original file.
        XCTAssertNotNil(intro.range(of: Data([0xC2, 0xE2, 0xE5, 0xE4, 0xE5, 0xED, 0xE8, 0xE5])))

        let sitemap = try await archive.read("/Table of Contents.hhc")
        XCTAssertEqual(sitemap.count, 4296)
        XCTAssertEqual(Self.sha256Hex(sitemap), "4228f5d45f9273be095d9dfb87c890b8ff97fc141ce0a94cb4197f548e955066")
        XCTAssertNotNil(sitemap.range(of: Data("&Icirc;&aacute;&ccedil;&icirc;&eth;".utf8)))
        XCTAssertNotNil(sitemap.range(of: Data("Introduction.html".utf8)))

        let faq = try await archive.read("/FAQ.html")
        XCTAssertEqual(Self.sha256Hex(faq), "89c09315fdff9733eac43f1411622f3e9d5d3142f11f8a6ff71fc87f7b4e95d5")
        let contacts = try await archive.read("/Contacts.html")
        XCTAssertEqual(Self.sha256Hex(contacts), "0d1b7deff8f3a2731dd608dec0f8345c636d484174145165182bfc752c8116aa")
        let css = try await archive.read("/Main.css")
        XCTAssertEqual(css.count, 550)
        XCTAssertEqual(Self.sha256Hex(css), "83fe6ee8780b116a37d738a7bd85de9bed9db75029e364b596cc705118d75fde")

        let rawSystem = try await archive.read("/#SYSTEM")
        let metadata = try await archive.metadata()
        XCTAssertEqual(rawSystem, metadata.rawSystem)

        // Relative and case-insensitive lookup reach the same member.
        let relative = try await archive.read("Introduction.html")
        XCTAssertEqual(relative, intro)
        let insensitive = try await archive.read("/introduction.HTML")
        XCTAssertEqual(insensitive, intro)

        // maxLength can lower the limit, and an exact-size limit still succeeds.
        let exact = try await archive.read("/Introduction.html", maxLength: 3148)
        XCTAssertEqual(exact, intro)
        await assertArchiveError(.resourceTooLarge(path: "/Introduction.html", size: 3148, limit: 100)) { try await archive.read("/Introduction.html", maxLength: 100) }
        let oversizedArgument = try await archive.read("/Introduction.html", maxLength: 1_000_000_000)
        XCTAssertEqual(oversizedArgument, intro)

        await assertArchiveError(.memberIsDirectory("/")) { try await archive.read("/") }
        await assertArchiveError(.memberNotFound("/NotInBook.html")) { try await archive.read("/NotInBook.html") }
        await assertArchiveError(.memberNotFound("/NotInBook.html")) { try await archive.member(atPath: "/NotInBook.html") }

        let token = CHMArchiveCancellationToken()
        token.cancel()
        await assertArchiveError(.cancelled) { try await archive.read("/Introduction.html", cancellation: token) }

        await archive.close()
        await assertArchiveError(.closed) { try await archive.members() }
        await assertArchiveError(.closed) { try await archive.metadata() }
        await assertArchiveError(.closed) { try await archive.member(atPath: "/Introduction.html") }
        await assertArchiveError(.closed) { try await archive.read("/Introduction.html") }
        await archive.close()
    }

    func testReferenceFixtureEveryFileMatchesDeclaredLength() async throws {
        let url = try verifiedReferenceFixtureURL()
        let archive = try CHMArchive(url: url)
        let members = try await archive.members()

        var filesRead = 0
        for member in members where member.isFile {
            let data = try await archive.read(member.path)
            XCTAssertEqual(UInt64(data.count), member.length, "length mismatch for \(member.path)")
            filesRead += 1
        }
        XCTAssertEqual(filesRead, 28)
        await archive.close()
    }

    // MARK: - Synthetic archives: metadata and resource reads

    func testSyntheticMetadataAndResourceReads() async throws {
        let synthetic = makeStandardSyntheticArchive()
        let url = try writeTemporaryArchive(synthetic)
        let archive = try CHMArchive(url: url)

        let members = try await archive.members()
        XCTAssertEqual(members.count, 12)
        let byPath = Dictionary(uniqueKeysWithValues: members.map { ($0.path, $0) })

        let root = try XCTUnwrap(byPath["/"])
        XCTAssertTrue(root.isDirectory)
        XCTAssertFalse(root.isSpecial)
        let system = try XCTUnwrap(byPath["/#SYSTEM"])
        XCTAssertTrue(system.isSpecial)
        XCTAssertFalse(system.isCompressed)
        XCTAssertEqual(system.length, UInt64(try XCTUnwrap(synthetic.members.first { $0.path == "/#SYSTEM" }?.data.count)))
        let folder = try XCTUnwrap(byPath["/Folder/"])
        XCTAssertTrue(folder.isDirectory)
        let big = try XCTUnwrap(byPath["/Big.bin"])
        XCTAssertEqual(big.length, 300_000)
        XCTAssertFalse(big.isCompressed)

        let metadata = try await archive.metadata()
        XCTAssertEqual(metadata.archiveLocaleID, 0x0419)
        XCTAssertEqual(metadata.systemLocaleID, 0x0419)
        XCTAssertEqual(metadata.systemFormatVersion, 3)
        XCTAssertTrue(metadata.isSystemWellFormed)
        XCTAssertEqual(metadata.title, "Synthetic Test Book")
        XCTAssertEqual(metadata.defaultTopic, "Start.html")
        XCTAssertEqual(metadata.sitemapPath, "Contents.hhc")
        XCTAssertEqual(metadata.indexPath, "Index.hhk")
        XCTAssertEqual(metadata.compilerVersion, "HHA Version 4.74.8702")
        XCTAssertEqual(metadata.records.count, 8)
        XCTAssertEqual(metadata.rawSystem?.count, synthetic.members.first { $0.path == "/#SYSTEM" }?.data.count)
        let rawSystemRead = try await archive.read("/#SYSTEM")
        XCTAssertEqual(rawSystemRead, metadata.rawSystem)

        // Cached metadata is value-equal across calls.
        let secondMetadata = try await archive.metadata()
        XCTAssertEqual(metadata, secondMetadata)

        let start = try await archive.read("/Start.html")
        XCTAssertEqual(start, synthetic.members.first { $0.path == "/Start.html" }?.data)
        XCTAssertNotNil(start.range(of: Data([0xC2, 0xE2, 0xE5, 0xE4, 0xE5, 0xED, 0xE8, 0xE5])))
        let relativeRead = try await archive.read("Start.html")
        XCTAssertEqual(relativeRead, start)
        let upperRead = try await archive.read("/START.HTML")
        XCTAssertEqual(upperRead, start)
        let bigRead = try await archive.read("/Big.bin")
        let bigExpected = synthetic.members.first { $0.path == "/Big.bin" }?.data
        XCTAssertEqual(bigRead, bigExpected)
        let nestedRead = try await archive.read("/Folder/Nested.txt")
        XCTAssertEqual(nestedRead, Data("nested".utf8))
        let emptyRead = try await archive.read("/Empty.txt")
        XCTAssertEqual(emptyRead, Data())

        // Exact path wins over a case-insensitive collision.
        let upperCaseRead = try await archive.read("/Case.html")
        XCTAssertEqual(upperCaseRead, Data("UPPER".utf8))
        let lowerCaseRead = try await archive.read("/case.html")
        XCTAssertEqual(lowerCaseRead, Data("lower".utf8))
        await assertArchiveError(.ambiguousMember("/CASE.HTML")) { try await archive.read("/CASE.HTML") }
        await assertArchiveError(.ambiguousMember("Case.HTML")) { try await archive.member(atPath: "Case.HTML") }
        await assertArchiveError(.memberIsDirectory("/Folder/")) { try await archive.read("/Folder/") }
        await assertArchiveError(.memberNotFound("/Missing.html")) { try await archive.read("/Missing.html") }
        await assertArchiveError(.invalidLimit(-1)) { try await archive.read("/Start.html", maxLength: -1) }
        await assertArchiveError(.resourceTooLarge(path: "/Start.html", size: UInt64(start.count), limit: 0)) { try await archive.read("/Start.html", maxLength: 0) }
        let emptyWithZeroLimit = try await archive.read("/Empty.txt", maxLength: 0)
        XCTAssertEqual(emptyWithZeroLimit, Data())

        // Directory entry lies about its length; the short read is reported.
        await assertArchiveError(.readFailed(path: "/Truncated.bin", expected: 100, actual: 4)) { try await archive.read("/Truncated.bin") }
        // A failed read does not poison unrelated uncompressed resources.
        let startAfterFailure = try await archive.read("/Start.html")
        XCTAssertEqual(startAfterFailure, start)

        // Declared length above the 64 MiB hard cap is rejected before allocation.
        let declaredSize = UInt64(CHMArchiveLimits.hardMaximumResourceLength + 1)
        await assertArchiveError(.resourceTooLarge( path: "/Oversized.bin", size: declaredSize, limit: CHMArchiveLimits.hardMaximumResourceLength )) { try await archive.read("/Oversized.bin") }
        await assertArchiveError(.resourceTooLarge(path: "/Oversized.bin", size: declaredSize, limit: 10)) { try await archive.read("/Oversized.bin", maxLength: 10) }

        await archive.close()
        await assertArchiveError(.closed) { try await archive.read("/Start.html") }
    }

    func testMemberLimitAndArchiveLimitsClamping() async throws {
        XCTAssertEqual(
            CHMArchiveLimits(maxResourceLength: Int.max, maxMemberCount: Int.max),
            CHMArchiveLimits(
                maxResourceLength: CHMArchiveLimits.hardMaximumResourceLength,
                maxMemberCount: CHMArchiveLimits.hardMaximumMemberCount
            )
        )
        XCTAssertEqual(CHMArchiveLimits(maxResourceLength: -5, maxMemberCount: -5).maxResourceLength, 0)
        XCTAssertEqual(CHMArchiveLimits(maxResourceLength: -5, maxMemberCount: -5).maxMemberCount, 0)

        let url = try writeTemporaryArchive(makeStandardSyntheticArchive())

        let limitedMembers = try CHMArchive(url: url, limits: CHMArchiveLimits(maxMemberCount: 3))
        await assertArchiveError(.memberLimitExceeded(limit: 3)) { try await limitedMembers.members() }
        await assertArchiveError(.memberLimitExceeded(limit: 3)) { try await limitedMembers.read("/Start.html") }
        await limitedMembers.close()

        let limitedResource = try CHMArchive(url: url, limits: CHMArchiveLimits(maxResourceLength: 16))
        XCTAssertEqual(limitedResource.limits.maxResourceLength, 16)
        // "/Start.html" is longer than 16 bytes; maxLength cannot raise the archive limit.
        let startSize = UInt64(try XCTUnwrap(makeStandardSyntheticArchive().members.first { $0.path == "/Start.html" }?.data.count))
        await assertArchiveError(.resourceTooLarge(path: "/Start.html", size: startSize, limit: 16)) { try await limitedResource.read("/Start.html", maxLength: 4096) }
        let limitedEmptyRead = try await limitedResource.read("/Empty.txt")
        XCTAssertEqual(limitedEmptyRead, Data())
        let limitedCaseRead = try await limitedResource.read("/Case.html")
        XCTAssertEqual(limitedCaseRead, Data("UPPER".utf8))
        await assertArchiveError(.resourceTooLarge(path: "/Big.bin", size: 300_000, limit: 16)) { try await limitedResource.read("/Big.bin") }
        await limitedResource.close()

        // Existential use goes through the protocol's async surface.
        let reader: any CHMArchiveReading = try CHMArchive(
            url: url,
            limits: CHMArchiveLimits(maxResourceLength: 1_000_000_000, maxMemberCount: 5_000_000)
        )
        XCTAssertEqual(reader.url, url)
        let members = try await reader.members()
        XCTAssertEqual(members.count, 12)
        let expectedStart = Data(try XCTUnwrap(makeStandardSyntheticArchive().members.first { $0.path == "/Start.html" }?.data))
        let readerStart = try await reader.read("/Start.html")
        XCTAssertEqual(readerStart, expectedStart)
        let bigMember = try await reader.member(atPath: "/Big.bin")
        XCTAssertEqual(bigMember.length, 300_000)
        let token = CHMArchiveCancellationToken()
        token.cancel()
        XCTAssertTrue(token.isCancelled)
        await assertArchiveError(.cancelled) { try await reader.read("/Start.html", cancellation: token) }
        await reader.close()
        await assertArchiveError(.closed) { try await reader.read("/Start.html") }
    }

    func testMetadataParserToleranceAndRawBytes() async throws {
        // No /#SYSTEM at all: still opens, metadata degrades gracefully.
        var withoutSystem = SyntheticArchive(members: [
            SyntheticMember(path: "/", data: Data()),
            SyntheticMember(path: "/Only.html", data: Data("only".utf8)),
        ])
        withoutSystem.languageID = 0x0419
        let withoutURL = try writeTemporaryArchive(withoutSystem)
        let withoutArchive = try CHMArchive(url: withoutURL)
        let missing = try await withoutArchive.metadata()
        XCTAssertEqual(missing.archiveLocaleID, 0x0419)
        XCTAssertNil(missing.systemLocaleID)
        XCTAssertNil(missing.rawSystem)
        XCTAssertNil(missing.systemFormatVersion)
        XCTAssertNil(missing.defaultTopic)
        XCTAssertNil(missing.title)
        XCTAssertTrue(missing.records.isEmpty)
        XCTAssertFalse(missing.isSystemWellFormed)
        let onlyRead = try await withoutArchive.read("/Only.html")
        XCTAssertEqual(onlyRead, Data("only".utf8))
        await withoutArchive.close()

        // Valid prefix, then a record header whose payload runs past the buffer.
        var truncatedSystem: [UInt8] = []
        truncatedSystem += Self.le32(3)
        truncatedSystem += Self.record(code: CHMSystemRecord.localeCode, payload: Data([0x19, 0x04, 0, 0]))
        truncatedSystem += Self.record(code: CHMSystemRecord.titleCode, payload: Data("Before Cut".utf8) + Data([0]))
        truncatedSystem += Self.le16(0x000D)
        truncatedSystem += Self.le16(100) // claims 100 bytes, supplies only 5
        truncatedSystem += [1, 2, 3, 4, 5]
        let truncated = SyntheticArchive(members: [
            SyntheticMember(path: "/#SYSTEM", data: Data(truncatedSystem)),
            SyntheticMember(path: "/Page.html", data: Data("page".utf8)),
        ])
        let truncatedArchive = try CHMArchive(url: try writeTemporaryArchive(truncated))
        let partial = try await truncatedArchive.metadata()
        XCTAssertEqual(partial.rawSystem, Data(truncatedSystem))
        XCTAssertEqual(partial.systemFormatVersion, 3)
        XCTAssertTrue(partial.archiveLocaleID != nil)
        XCTAssertEqual(partial.systemLocaleID, 0x0419)
        XCTAssertEqual(partial.title, "Before Cut")
        XCTAssertNil(partial.defaultTopic)
        XCTAssertEqual(partial.records.count, 2)
        XCTAssertFalse(partial.isSystemWellFormed)
        await truncatedArchive.close()

        // Empty records are padding; non-UTF-8 titles stay available as raw bytes.
        let cp1251Title = Data([0xD2, 0xE5, 0xF1, 0xF2, 0x00]) // "Тест" + NUL
        var paddedSystem: [UInt8] = []
        paddedSystem += Self.le32(2)
        paddedSystem += Self.le16(0x0000) + Self.le16(0) // empty record
        paddedSystem += Self.record(code: CHMSystemRecord.titleCode, payload: cp1251Title)
        paddedSystem += Self.le16(0x0000) + Self.le16(0) // empty record
        paddedSystem += Self.record(code: CHMSystemRecord.defaultTopicCode, payload: Data("Index.html".utf8) + Data([0]))
        paddedSystem += [0, 0, 0, 0] // trailing padding shorter than a record header
        let padded = SyntheticArchive(members: [
            SyntheticMember(path: "/#SYSTEM", data: Data(paddedSystem)),
            SyntheticMember(path: "/Index.html", data: Data("index".utf8)),
        ])
        let paddedArchive = try CHMArchive(url: try writeTemporaryArchive(padded))
        let parsed = try await paddedArchive.metadata()
        XCTAssertEqual(parsed.systemFormatVersion, 2)
        XCTAssertTrue(parsed.isSystemWellFormed)
        XCTAssertEqual(parsed.records.count, 2)
        XCTAssertEqual(parsed.rawPayload(forCode: CHMSystemRecord.titleCode), cp1251Title)
        XCTAssertEqual(parsed.defaultTopic, "Index.html")
        // UTF-8 convenience decoding replaces the two invalid CP1251 lead bytes.
        XCTAssertEqual(parsed.title, "\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}")
        XCTAssertNotNil(parsed.archiveLocaleID)
        XCTAssertNil(parsed.systemLocaleID)
        await paddedArchive.close()

        // Bare record stream without the four-byte version prefix
        // (Tests/FixtureTools/generate_fixtures.py system_blob layout).
        let bareLocalePayload = Data([0x19, 0x04, 0, 0]) + Data(repeating: 0, count: 32)
        let bareSystem: [UInt8] =
            Self.record(code: CHMSystemRecord.contentsFileCode, payload: Data("toc.hhc".utf8) + Data([0])) +
            Self.record(code: CHMSystemRecord.indexFileCode, payload: Data("index.hhk".utf8) + Data([0])) +
            Self.record(code: CHMSystemRecord.defaultTopicCode, payload: Data("page.html".utf8) + Data([0])) +
            Self.record(code: CHMSystemRecord.titleCode, payload: Data("Bare Stream Book".utf8) + Data([0])) +
            Self.record(code: CHMSystemRecord.localeCode, payload: bareLocalePayload) +
            Self.record(code: 0x0006, payload: Data("fixture".utf8) + Data([0])) +
            Self.record(code: CHMSystemRecord.compilerVersionCode, payload: Data("Chim fixture writer 1.0".utf8) + Data([0])) +
            Self.record(code: CHMSystemRecord.timestampCode, payload: Data([0x78, 0x56, 0x34, 0x12])) +
            Self.record(code: 0x000F, payload: Data([0, 0, 0, 0]))
        let bare = SyntheticArchive(members: [
            SyntheticMember(path: "/#SYSTEM", data: Data(bareSystem)),
            SyntheticMember(path: "/page.html", data: Data("page".utf8)),
        ])
        let bareArchive = try CHMArchive(url: try writeTemporaryArchive(bare))
        let bareMetadata = try await bareArchive.metadata()
        XCTAssertEqual(bareMetadata.rawSystem, Data(bareSystem))
        XCTAssertNil(bareMetadata.systemFormatVersion)
        XCTAssertTrue(bareMetadata.isSystemWellFormed)
        XCTAssertEqual(bareMetadata.records.count, 9)
        XCTAssertEqual(bareMetadata.systemLocaleID, 0x0419)
        XCTAssertEqual(bareMetadata.defaultTopic, "page.html")
        XCTAssertEqual(bareMetadata.title, "Bare Stream Book")
        XCTAssertEqual(bareMetadata.sitemapPath, "toc.hhc")
        XCTAssertEqual(bareMetadata.indexPath, "index.hhk")
        XCTAssertEqual(bareMetadata.compilerVersion, "Chim fixture writer 1.0")
        XCTAssertEqual(bareMetadata.rawPayload(forCode: CHMSystemRecord.localeCode), bareLocalePayload)
        XCTAssertEqual(bareMetadata.rawPayload(forCode: 0x0006), Data("fixture".utf8) + Data([0]))
        await bareArchive.close()

        // Bare stream cut inside its last record: keep the valid prefix.
        let cutBareSystem = bareSystem + Self.le16(0x000D) + Self.le16(50) + [1, 2, 3]
        let cutBare = SyntheticArchive(members: [
            SyntheticMember(path: "/#SYSTEM", data: Data(cutBareSystem)),
        ])
        let cutBareArchive = try CHMArchive(url: try writeTemporaryArchive(cutBare))
        let cutBareMetadata = try await cutBareArchive.metadata()
        XCTAssertNil(cutBareMetadata.systemFormatVersion)
        XCTAssertFalse(cutBareMetadata.isSystemWellFormed)
        XCTAssertEqual(cutBareMetadata.records.count, 9)
        XCTAssertEqual(cutBareMetadata.title, "Bare Stream Book")
        await cutBareArchive.close()

        // /#SYSTEM shorter than its four-byte version field.
        let tiny = SyntheticArchive(members: [
            SyntheticMember(path: "/#SYSTEM", data: Data([1, 2])),
        ])
        let tinyArchive = try CHMArchive(url: try writeTemporaryArchive(tiny))
        let tinyMetadata = try await tinyArchive.metadata()
        XCTAssertEqual(tinyMetadata.rawSystem, Data([1, 2]))
        XCTAssertNil(tinyMetadata.systemFormatVersion)
        XCTAssertTrue(tinyMetadata.records.isEmpty)
        XCTAssertFalse(tinyMetadata.isSystemWellFormed)
        await tinyArchive.close()
    }

    // MARK: - Invalid, missing and truncated input

    func testMissingAndInvalidArchivesAreRejectedAtOpen() async throws {
        let missing = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Chim-missing-\(UUID().uuidString).chm")
        await assertArchiveError(.fileNotFound(missing)) { try CHMArchive(url: missing) }

        let http = URL(string: "https://example.com/book.chm")!
        await assertArchiveError(.unsupportedURL(http)) { try CHMArchive(url: http) }

        let directory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        await assertArchiveError(.openFailed(directory)) { try CHMArchive(url: directory) }

        let emptyURL = try writeTemporaryFile(Data())
        await assertArchiveError(.openFailed(emptyURL)) { try CHMArchive(url: emptyURL) }

        let garbage = Data((0..<512).map { UInt8(truncatingIfNeeded: $0 &* 17) })
        let garbageURL = try writeTemporaryFile(garbage)
        await assertArchiveError(.openFailed(garbageURL)) { try CHMArchive(url: garbageURL) }

        let valid = makeStandardSyntheticArchive().build()
        let headerTruncated = try writeTemporaryFile(valid.prefix(0x20))
        await assertArchiveError(.openFailed(headerTruncated)) { try CHMArchive(url: headerTruncated) }

        // Complete ITSF header, directory cut off mid-page.
        let directoryTruncated = try writeTemporaryFile(valid.prefix(0x60 + 0x54 + 100))
        await assertArchiveError(.openFailed(directoryTruncated)) { try CHMArchive(url: directoryTruncated) }

        // Corrupt ITSF signature while keeping the file long enough.
        var badSignature = valid
        badSignature.replaceSubrange(0..<4, with: Array("XTSF".utf8))
        let badSignatureURL = try writeTemporaryFile(badSignature)
        await assertArchiveError(.openFailed(badSignatureURL)) { try CHMArchive(url: badSignatureURL) }

        // No file handle is leaked for rejected paths: a second open behaves the same.
        await assertArchiveError(.openFailed(garbageURL)) { try CHMArchive(url: garbageURL) }
    }

    func testTruncatedDataSectionOpensButReadFails() async throws {
        let synthetic = SyntheticArchive(members: [
            SyntheticMember(path: "/", data: Data()),
            SyntheticMember(path: "/a.txt", data: Data("hello world".utf8)),
        ])
        let full = synthetic.build()
        // Keep the whole directory but only four bytes of the data section.
        let truncated = try writeTemporaryFile(full.prefix(full.count - 7))
        let archive = try CHMArchive(url: truncated)
        let members = try await archive.members()
        let member = try XCTUnwrap(members.first { $0.path == "/a.txt" })
        XCTAssertEqual(member.length, 11)
        await assertArchiveError(.readFailed(path: "/a.txt", expected: 11, actual: 4)) { try await archive.read("/a.txt") }
        // Repeated attempts stay failed rather than exposing partial data.
        await assertArchiveError(.readFailed(path: "/a.txt", expected: 11, actual: 4)) { try await archive.read("/a.txt") }
        await archive.close()
    }

    func testCorruptDirectoryPageFailsEnumerationCleanly() async throws {
        var corrupt = makeStandardSyntheticArchive()
        corrupt.corruptPageSignature = true
        let url = try writeTemporaryArchive(corrupt)
        let archive = try CHMArchive(url: url)
        await assertArchiveError(.enumerationFailed) { try await archive.members() }
        await assertArchiveError(.enumerationFailed) { try await archive.metadata() }
        await assertArchiveError(.enumerationFailed) { try await archive.read("/Start.html") }
        await archive.close()
    }

    func testCyclicDirectoryChainAndMalformedPageDoNotHang() async throws {
        var cyclic = SyntheticArchive(members: [
            SyntheticMember(path: "/", data: Data()),
            SyntheticMember(path: "/Loop.html", data: Data("loop".utf8)),
        ])
        cyclic.pageNext = 0 // block_next points back at the first page
        let cyclicAsync = try writeTemporaryArchive(cyclic)
        let cyclicArchive = try CHMArchive(url: cyclicAsync)
        await assertArchiveError(.enumerationFailed) { try await cyclicArchive.members() }
        await cyclicArchive.close()

        var hugeFreeSpace = SyntheticArchive(members: [
            SyntheticMember(path: "/", data: Data()),
            SyntheticMember(path: "/Loop.html", data: Data("loop".utf8)),
        ])
        hugeFreeSpace.freeSpaceOverride = 0xFFFF_FFFF
        let freeSpaceArchive = try CHMArchive(url: try writeTemporaryArchive(hugeFreeSpace))
        await assertArchiveError(.enumerationFailed) { try await freeSpaceArchive.members() }
        await freeSpaceArchive.close()

        var overlongName = SyntheticArchive(members: [
            SyntheticMember(path: "/", data: Data()),
        ])
        overlongName.overlongFirstEntryName = true
        let overlongArchive = try CHMArchive(url: try writeTemporaryArchive(overlongName))
        await assertArchiveError(.enumerationFailed) { try await overlongArchive.members() }
        await overlongArchive.close()
    }

    func testCancellationTokenAndPendingEpochSemantics() async throws {
        let url = try writeTemporaryArchive(makeStandardSyntheticArchive())
        let archive = try CHMArchive(url: url)

        let cancelledToken = CHMArchiveCancellationToken()
        cancelledToken.cancel()
        XCTAssertTrue(cancelledToken.isCancelled)
        await assertArchiveError(.cancelled) { try await archive.read("/Start.html", cancellation: cancelledToken) }
        await assertArchiveError(.cancelled) { try await archive.read("/Big.bin", cancellation: cancelledToken) }

        // A live token does not interfere with a normal read.
        let liveToken = CHMArchiveCancellationToken()
        XCTAssertFalse(liveToken.isCancelled)
        let liveTokenRead = try await archive.read("/Case.html", cancellation: liveToken)
        XCTAssertEqual(liveTokenRead, Data("UPPER".utf8))

        // cancelPendingOperations() moves to a new generation: calls that start later succeed.
        archive.cancelPendingOperations()
        let pendingRead = try await archive.read("/Start.html")
        let pendingExpected = Data(try XCTUnwrap(makeStandardSyntheticArchive().members.first { $0.path == "/Start.html" }?.data))
        XCTAssertEqual(pendingRead, pendingExpected)
        let memberCount = try await archive.members().count
        XCTAssertEqual(memberCount, 12)
        await archive.close()
    }

    func testCancelledTaskThrowsFromReadAndMembers() async throws {
        let url = try writeTemporaryArchive(makeStandardSyntheticArchive())
        let archive = try CHMArchive(url: url)

        let readTask = Task { () -> CHMArchiveError? in
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try await archive.read("/Start.html")
                return nil
            } catch let error as CHMArchiveError {
                return error
            } catch {
                return nil
            }
        }
        let readError = await readTask.value
        XCTAssertEqual(readError, .cancelled)

        let membersTask = Task { () -> CHMArchiveError? in
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try await archive.members()
                return nil
            } catch let error as CHMArchiveError {
                return error
            } catch {
                return nil
            }
        }
        let membersError = await membersTask.value
        XCTAssertEqual(membersError, .cancelled)

        // The cancellation was task-local: the archive still works from a live task.
        let start = try await archive.read("/Start.html")
        XCTAssertFalse(start.isEmpty)
        await archive.close()
    }

    func testOpenAtThrowsCancelledFromCancelledTask() async throws {
        let url = try writeTemporaryArchive(makeStandardSyntheticArchive())
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await CHMArchive.open(at: url)
        }
        do {
            let archive = try await task.value
            await archive.close()
            XCTFail("Expected cancelled open")
        } catch CHMArchiveError.cancelled {
            // expected
        } catch {
            XCTFail("Expected CHMArchiveError.cancelled, got \(error)")
        }
    }

    // MARK: - Reference fixture helpers

    private func verifiedReferenceFixtureURL() throws -> URL {
        var candidates: [URL] = []
        var fromSource = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<12 {
            candidates.append(fromSource.appendingPathComponent("build/fixtures/Viewer.Russian.chm"))
            fromSource.deleteLastPathComponent()
        }
        var fromWorkingDirectory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        for _ in 0..<12 {
            candidates.append(fromWorkingDirectory.appendingPathComponent("build/fixtures/Viewer.Russian.chm"))
            fromWorkingDirectory.deleteLastPathComponent()
        }
        guard let url = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            throw XCTSkip("Reference fixture not downloaded under build/fixtures; skipping real-book coverage")
        }
        let data = try Data(contentsOf: url)
        let digest = Self.sha256Hex(data)
        guard digest == Self.referenceFixtureDigest else {
            XCTFail("Unexpected digest for \(url.path): \(digest)")
            throw XCTSkip("Reference fixture digest mismatch")
        }
        return url
    }

    // MARK: - Synthetic archive builder

    private func makeStandardSyntheticArchive() -> SyntheticArchive {
        let startHTML = Data("<html><head><meta charset=\"windows-1251\"></head><body>".utf8)
            + Data([0xC2, 0xE2, 0xE5, 0xE4, 0xE5, 0xED, 0xE8, 0xE5])
            + Data("</body></html>".utf8)
        let bigData = Data((0..<300_000).map { UInt8(truncatingIfNeeded: ($0 &* 31) &+ 7) })

        var system: [UInt8] = []
        system += Self.le32(3)
        system += Self.record(code: CHMSystemRecord.timestampCode, payload: Data([0xA1, 0x4C, 0xB3, 0x4F]))
        system += Self.record(code: CHMSystemRecord.compilerVersionCode, payload: Data("HHA Version 4.74.8702".utf8) + Data([0]))
        system += Self.record(code: CHMSystemRecord.localeCode, payload: Data([0x19, 0x04, 0, 0]) + Data(repeating: 0, count: 32))
        system += Self.record(code: CHMSystemRecord.defaultTopicCode, payload: Data("Start.html".utf8) + Data([0]))
        system += Self.record(code: CHMSystemRecord.titleCode, payload: Data("Synthetic Test Book".utf8) + Data([0]))
        system += Self.record(code: CHMSystemRecord.contentsFileCode, payload: Data("Contents.hhc".utf8) + Data([0]))
        system += Self.record(code: CHMSystemRecord.indexFileCode, payload: Data("Index.hhk".utf8) + Data([0]))
        system += Self.record(code: 0x000D, payload: Data(repeating: 0xAB, count: 4096))

        let members: [SyntheticMember] = [
            SyntheticMember(path: "/", data: Data()),
            SyntheticMember(path: "/#SYSTEM", data: Data(system)),
            SyntheticMember(path: "/Start.html", data: startHTML),
            SyntheticMember(path: "/Contents.hhc", data: Data("<ul><li>Start</li></ul>".utf8)),
            SyntheticMember(path: "/Big.bin", data: bigData),
            SyntheticMember(path: "/Case.html", data: Data("UPPER".utf8)),
            SyntheticMember(path: "/case.html", data: Data("lower".utf8)),
            SyntheticMember(path: "/Empty.txt", data: Data()),
            SyntheticMember(path: "/Folder/", data: Data()),
            SyntheticMember(path: "/Folder/Nested.txt", data: Data("nested".utf8)),
            SyntheticMember(path: "/Oversized.bin", data: Data(), declaredLength: CHMArchiveLimits.hardMaximumResourceLength + 1),
            SyntheticMember(path: "/Truncated.bin", data: Data([1, 2, 3, 4]), declaredLength: 100),
        ]
        return SyntheticArchive(members: members)
    }

    private func writeTemporaryArchive(_ archive: SyntheticArchive) throws -> URL {
        try writeTemporaryFile(archive.build())
    }

    private func writeTemporaryFile(_ data: Data) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChimArchiveTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        temporaryDirectories.append(directory)
        let url = directory.appendingPathComponent("fixture.chm")
        try data.write(to: url)
        return url
    }

    // MARK: - Assertion and byte helpers

    private func assertArchiveError<T>(
        _ expected: CHMArchiveError,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ operation: () async throws -> T
    ) async {
        do {
            _ = try await operation()
            XCTFail("Expected \(expected) but the call succeeded", file: file, line: line)
        } catch let error as CHMArchiveError {
            XCTAssertEqual(error, expected, file: file, line: line)
        } catch {
            XCTFail("Expected \(expected), got \(error)", file: file, line: line)
        }
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    fileprivate static func le16(_ value: UInt16) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)]
    }

    fileprivate static func le32(_ value: UInt32) -> [UInt8] {
        [
            UInt8(value & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 24) & 0xFF),
        ]
    }

    fileprivate static func le64(_ value: UInt64) -> [UInt8] {
        (0..<8).map { UInt8(truncatingIfNeeded: value >> (8 * UInt64($0))) }
    }

    fileprivate static func record(code: UInt16, payload: Data) -> [UInt8] {
        le16(code) + le16(UInt16(payload.count)) + [UInt8](payload)
    }
}

// MARK: - Minimal uncompressed CHM writer for offline fixtures

private struct SyntheticMember {
    let path: String
    var data: Data = Data()
    var space: Int = 0
    var declaredLength: Int? = nil

    var isDirectory: Bool { path.hasSuffix("/") }
}

private struct SyntheticArchive {
    var members: [SyntheticMember]
    var languageID: UInt32 = 0x0419
    var itspLanguageID: UInt32 = 0x0409
    var pageSize: Int = 4096
    var pageNext: Int32 = -1
    var freeSpaceOverride: UInt32? = nil
    var corruptPageSignature: Bool = false
    var overlongFirstEntryName: Bool = false

    /// Writes one PMGL page, a valid ITSF/ITSP header, and the uncompressed data section.
    func build() -> Data {
        let itsfLength = 0x60
        let itspLength = 0x54
        let dirOffset = itsfLength
        let dirLength = itspLength + pageSize
        let dataOffset = dirOffset + dirLength

        var dataSection: [UInt8] = []
        var directoryEntries: [(path: String, space: Int, start: Int, length: Int)] = []
        for member in members {
            if member.isDirectory {
                directoryEntries.append((member.path, 0, 0, 0))
            } else {
                let start = dataSection.count
                let length = member.declaredLength ?? member.data.count
                directoryEntries.append((member.path, member.space, start, length))
                dataSection += [UInt8](member.data)
            }
        }

        var body: [UInt8] = []
        for entry in directoryEntries {
            let pathBytes = [UInt8](entry.path.utf8)
            body += SyntheticArchive.cword(pathBytes.count)
            body += pathBytes
            body += SyntheticArchive.cword(entry.space)
            body += SyntheticArchive.cword(entry.start)
            body += SyntheticArchive.cword(entry.length)
        }
        precondition(body.count <= pageSize - 0x14, "synthetic directory page overflow")
        if overlongFirstEntryName, !body.isEmpty {
            body[0] = 0x7F // claims a 127-byte name
        }

        var page = [UInt8](repeating: 0, count: pageSize)
        page.replaceSubrange(0..<4, with: [UInt8]((corruptPageSignature ? "XXXX" : "PMGL").utf8))
        let freeSpace = freeSpaceOverride ?? UInt32(pageSize - 0x14 - body.count)
        page.replaceSubrange(4..<8, with: ArchiveTests.le32(freeSpace))
        page.replaceSubrange(8..<12, with: ArchiveTests.le32(0))
        page.replaceSubrange(12..<16, with: ArchiveTests.le32(UInt32(bitPattern: -1)))
        page.replaceSubrange(16..<20, with: ArchiveTests.le32(UInt32(bitPattern: pageNext)))
        page.replaceSubrange(0x14..<(0x14 + body.count), with: body)

        var itsf = [UInt8](repeating: 0, count: itsfLength)
        itsf.replaceSubrange(0..<4, with: Array("ITSF".utf8))
        itsf.replaceSubrange(4..<8, with: ArchiveTests.le32(3))
        itsf.replaceSubrange(8..<12, with: ArchiveTests.le32(UInt32(itsfLength)))
        itsf.replaceSubrange(12..<16, with: ArchiveTests.le32(1))
        itsf.replaceSubrange(0x14..<0x18, with: ArchiveTests.le32(languageID))
        itsf.replaceSubrange(0x48..<0x50, with: ArchiveTests.le64(UInt64(dirOffset)))
        itsf.replaceSubrange(0x50..<0x58, with: ArchiveTests.le64(UInt64(dirLength)))
        itsf.replaceSubrange(0x58..<0x60, with: ArchiveTests.le64(UInt64(dataOffset)))

        var itsp = [UInt8](repeating: 0, count: itspLength)
        itsp.replaceSubrange(0..<4, with: Array("ITSP".utf8))
        itsp.replaceSubrange(4..<8, with: ArchiveTests.le32(1))
        itsp.replaceSubrange(8..<12, with: ArchiveTests.le32(UInt32(itspLength)))
        itsp.replaceSubrange(0x10..<0x14, with: ArchiveTests.le32(UInt32(pageSize)))
        itsp.replaceSubrange(0x14..<0x18, with: ArchiveTests.le32(1))
        itsp.replaceSubrange(0x1C..<0x20, with: ArchiveTests.le32(UInt32(bitPattern: -1)))
        itsp.replaceSubrange(0x20..<0x24, with: ArchiveTests.le32(0))
        itsp.replaceSubrange(0x28..<0x2C, with: ArchiveTests.le32(0xFFFF_FFFF))
        itsp.replaceSubrange(0x30..<0x34, with: ArchiveTests.le32(itspLanguageID))

        return Data(itsf + itsp + page + dataSection)
    }

    /// Big-endian 7-bit groups with the high bit set on every byte except the last.
    private static func cword(_ value: Int) -> [UInt8] {
        precondition(value >= 0)
        var groups: [UInt8] = [UInt8(value & 0x7F)]
        var remaining = value >> 7
        while remaining > 0 {
            groups.append(UInt8(remaining & 0x7F))
            remaining >>= 7
        }
        var bytes = Array(groups.reversed())
        for index in 0..<(bytes.count - 1) {
            bytes[index] |= 0x80
        }
        return bytes
    }
}
