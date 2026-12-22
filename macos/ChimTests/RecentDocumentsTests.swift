import XCTest
@testable import Chim

@MainActor
final class RecentDocumentsTests: XCTestCase {
    // MARK: - Helpers

    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "chim.tests.recents.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suite)
        }
        return (defaults, suite)
    }

    private func makeTempDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chim-recents-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
        }
        return directory
    }

    @discardableResult
    private func makeBook(_ directory: URL, name: String, contents: String = "not a real archive") throws -> URL {
        let url = directory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
        return url
    }

    // MARK: - Recording, ordering and persistence

    func testRecordInsertsMostRecentFirstAndPersistsAcrossInstances() throws {
        let (defaults, _) = makeDefaults()
        let directory = try makeTempDirectory()
        let first = try makeBook(directory, name: "First.chm")
        let second = try makeBook(directory, name: "Second.chm")
        let store = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")

        let early = Date(timeIntervalSince1970: 1_000)
        let late = Date(timeIntervalSince1970: 2_000)
        XCTAssertTrue(store.record(url: first, date: early))
        XCTAssertTrue(store.record(url: second, date: late))

        XCTAssertEqual(store.entries.map(\.fileName), ["Second.chm", "First.chm"])
        XCTAssertEqual(store.entries.first?.lastOpened, late)

        let reloaded = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        XCTAssertEqual(reloaded.entries.map(\.filePath), store.entries.map(\.filePath))
        XCTAssertEqual(reloaded.entries.map(\.fileName), ["Second.chm", "First.chm"])
    }

    func testRecordSameFileTwiceMovesItToFrontWithoutDuplicating() throws {
        let (defaults, _) = makeDefaults()
        let directory = try makeTempDirectory()
        let first = try makeBook(directory, name: "First.chm")
        let second = try makeBook(directory, name: "Second.chm")
        let store = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")

        store.record(url: first, date: Date(timeIntervalSince1970: 1_000))
        store.record(url: second, date: Date(timeIntervalSince1970: 2_000))
        store.record(url: first, date: Date(timeIntervalSince1970: 3_000))

        XCTAssertEqual(store.entries.count, 2)
        XCTAssertEqual(store.entries.map(\.fileName), ["First.chm", "Second.chm"])
        XCTAssertEqual(store.entries.first?.lastOpened, Date(timeIntervalSince1970: 3_000))
    }

    func testRecordThroughSymlinkDeduplicatesByCanonicalPath() throws {
        let (defaults, _) = makeDefaults()
        let directory = try makeTempDirectory()
        let real = try makeBook(directory, name: "Real.chm")
        let link = directory.appendingPathComponent("Alias.chm")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let store = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")

        XCTAssertTrue(store.record(url: link))
        XCTAssertTrue(store.record(url: real))

        XCTAssertEqual(store.entries.count, 1)
        XCTAssertEqual(store.entries.first?.filePath, RecentDocumentsStore.canonicalPath(for: real))
        XCTAssertEqual(store.entries.first?.fileName, "Real.chm")
    }

    func testSameNamedFilesInDifferentFoldersStaySeparateAndDisambiguateInMenu() throws {
        let (defaults, _) = makeDefaults()
        let directory = try makeTempDirectory()
        let copyA = try makeBook(directory.appendingPathComponent("FolderA"), name: "Guide.chm", contents: "A")
        let copyB = try makeBook(directory.appendingPathComponent("FolderB"), name: "Guide.chm", contents: "B")
        let store = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")

        store.record(url: copyA, date: Date(timeIntervalSince1970: 1_000))
        store.record(url: copyB, date: Date(timeIntervalSince1970: 2_000))

        XCTAssertEqual(store.entries.count, 2)
        XCTAssertNotEqual(store.entries[0].filePath, store.entries[1].filePath)

        let titles = store.menuItems.map(\.title)
        XCTAssertEqual(titles.count, 2)
        XCTAssertTrue(titles.contains { $0.contains("Guide.chm") && $0.contains("FolderA") })
        XCTAssertTrue(titles.contains { $0.contains("Guide.chm") && $0.contains("FolderB") })
    }

    func testUniqueFileNamesKeepPlainMenuTitle() throws {
        let (defaults, _) = makeDefaults()
        let directory = try makeTempDirectory()
        let book = try makeBook(directory.appendingPathComponent("Nested"), name: "Guide.chm")
        let store = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        store.record(url: book)

        XCTAssertEqual(store.menuItems.map(\.title), ["Guide.chm"])
    }

    func testListIsCappedAtMaximumCountKeepingNewest() throws {
        let (defaults, _) = makeDefaults()
        let directory = try makeTempDirectory()
        let store = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        var urls: [URL] = []
        for index in 0..<(RecentDocumentsStore.maximumCount + 3) {
            let url = try makeBook(directory, name: "Book\(index).chm")
            urls.append(url)
            store.record(url: url, date: Date(timeIntervalSince1970: Double(index)))
        }

        XCTAssertEqual(store.entries.count, RecentDocumentsStore.maximumCount)
        XCTAssertEqual(store.entries.first?.fileName, "Book\(RecentDocumentsStore.maximumCount + 2).chm")
        XCTAssertFalse(store.entries.contains { $0.fileName == "Book0.chm" })

        let reloaded = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        XCTAssertEqual(reloaded.entries.count, RecentDocumentsStore.maximumCount)
        XCTAssertEqual(reloaded.entries.map(\.filePath), store.entries.map(\.filePath))
    }

    func testRemoveAndRemoveAllPersist() throws {
        let (defaults, _) = makeDefaults()
        let directory = try makeTempDirectory()
        let first = try makeBook(directory, name: "First.chm")
        let second = try makeBook(directory, name: "Second.chm")
        let store = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        store.record(url: first)
        store.record(url: second)

        store.remove(store.entries[0])
        XCTAssertEqual(store.entries.map(\.fileName), ["First.chm"])
        XCTAssertEqual(RecentDocumentsStore(defaults: defaults, storageKey: "test.recents").entries.map(\.fileName), ["First.chm"])

        store.removeAll()
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertTrue(RecentDocumentsStore(defaults: defaults, storageKey: "test.recents").entries.isEmpty)
    }

    func testCorruptPersistedListIsIgnored() {
        let (defaults, _) = makeDefaults()
        defaults.set(Data("not json".utf8), forKey: "test.recents")
        let store = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        XCTAssertTrue(store.entries.isEmpty)
    }

    // MARK: - Bookmark resolution

    func testResolveRoundTripsToTheRecordedFileAndStopsAccess() throws {
        let (defaults, _) = makeDefaults()
        let directory = try makeTempDirectory()
        let book = try makeBook(directory, name: "Book.chm", contents: "payload")
        let store = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        XCTAssertTrue(store.record(url: book))
        let entry = try XCTUnwrap(store.entries.first)

        let resolved = try XCTUnwrap(store.resolve(entry))
        defer { resolved.stopAccessing() }

        XCTAssertEqual(RecentDocumentsStore.canonicalPath(for: resolved.url), RecentDocumentsStore.canonicalPath(for: book))
        XCTAssertEqual(try Data(contentsOf: resolved.url), Data("payload".utf8))
        XCTAssertEqual(store.entries.count, 1)
        // Stopping twice must be harmless.
        resolved.stopAccessing()
    }

    func testResolveDropsEntryWhoseFileWasDeleted() throws {
        let (defaults, _) = makeDefaults()
        let directory = try makeTempDirectory()
        let book = try makeBook(directory, name: "Gone.chm")
        let store = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        XCTAssertTrue(store.record(url: book))
        let entry = try XCTUnwrap(store.entries.first)
        try FileManager.default.removeItem(at: book)

        XCTAssertNil(store.resolve(entry))
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertTrue(RecentDocumentsStore(defaults: defaults, storageKey: "test.recents").entries.isEmpty)
    }

    func testResolveDropsEntryWithUnreadableBookmark() throws {
        let (defaults, _) = makeDefaults()
        let store = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        let broken = RecentDocument(
            filePath: "/tmp/does-not-matter.chm",
            fileName: "broken.chm",
            bookmark: Data([0x00, 0x01, 0x02, 0x03]),
            usesSecurityScope: false,
            lastOpened: Date())
        store.record(url: URL(fileURLWithPath: "/tmp/does-not-matter.chm")) // may fail; irrelevant
        XCTAssertNil(store.resolve(broken))
    }

    func testEntryLookupAndMenuIDsFollowCanonicalPath() throws {
        let (defaults, _) = makeDefaults()
        let directory = try makeTempDirectory()
        let book = try makeBook(directory, name: "Book.chm")
        let store = RecentDocumentsStore(defaults: defaults, storageKey: "test.recents")
        store.record(url: book)

        let path = RecentDocumentsStore.canonicalPath(for: book)
        XCTAssertEqual(store.entry(forPath: path)?.fileName, "Book.chm")
        XCTAssertNil(store.entry(forPath: path + ".other"))
        XCTAssertEqual(store.menuItems.first?.id, path)
    }
}
