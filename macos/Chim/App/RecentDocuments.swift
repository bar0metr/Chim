import Foundation
import Observation

extension Notification.Name {
    /// Posted on the main thread after the recent-documents list changed.
    static let chimRecentDocumentsDidChange = Notification.Name("chim.recentDocumentsDidChange")
}

/// One entry of the File → Open Recent menu.
///
/// The bookmark is the durable reference: sandboxed apps cannot reopen a
/// previously selected file by path alone. `filePath` is kept for display and
/// de-duplication only, never as the access grant.
struct RecentDocument: Codable, Hashable, Identifiable, Sendable {
    let filePath: String
    let fileName: String
    let bookmark: Data
    let usesSecurityScope: Bool
    let lastOpened: Date

    var id: String { filePath }
}

/// A resolved recent entry with live security-scoped access.
///
/// The holder must call ``stopAccessing()`` once the window that opened the
/// document is finished with it, or after a failed open.
struct ResolvedRecentDocument {
    let url: URL
    let didStartSecurityScope: Bool

    /// Releases the access started by the store. Safe to call more than once.
    func stopAccessing() {
        guard didStartSecurityScope else { return }
        url.stopAccessingSecurityScopedResource()
    }
}

/// Menu-ready recent entry with a title that distinguishes equal file names.
struct RecentMenuItem: Identifiable, Equatable, Sendable {
    let entry: RecentDocument
    let title: String
    var id: String { entry.id }
}

/// Persisted, per-app list of recently opened CHM files.
///
/// Entries are keyed by canonical path so the same file never appears twice,
/// and different files with the same name stay separate. Missing or
/// unresolvable entries are dropped when resolution is attempted.
@MainActor
@Observable
final class RecentDocumentsStore {
    static let shared = RecentDocumentsStore()
    static let defaultStorageKey = "chim.recentDocuments.v1"
    static let maximumCount = 10

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let key: String

    /// Most recently opened first.
    private(set) var entries: [RecentDocument] = []

    init(defaults: UserDefaults = .standard, storageKey: String = RecentDocumentsStore.defaultStorageKey) {
        self.defaults = defaults
        self.key = storageKey
        self.entries = Self.load(from: defaults, key: storageKey)
    }

    /// Canonical identity of a file URL: symlinks resolved, standardized path.
    nonisolated static func canonicalPath(for url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// Records a successfully opened document, moving it to the front.
    /// Returns false when no bookmark can be created for the URL.
    @discardableResult
    func record(url: URL, date: Date = Date()) -> Bool {
        guard url.isFileURL else { return false }
        let canonical = URL(fileURLWithPath: Self.canonicalPath(for: url))
        // Prefer the URL instance the user granted access to (panel, Finder or
        // resolved bookmark) so sandboxed builds can create a security-scoped
        // bookmark; fall back to the canonical path form.
        guard let bookmark = Self.makeBookmark(for: url) ?? Self.makeBookmark(for: canonical) else { return false }

        let entry = RecentDocument(
            filePath: canonical.path,
            fileName: canonical.lastPathComponent,
            bookmark: bookmark.data,
            usesSecurityScope: bookmark.usesSecurityScope,
            lastOpened: date)
        var next = entries.filter { $0.filePath != canonical.path }
        next.insert(entry, at: 0)
        if next.count > Self.maximumCount {
            next.removeLast(next.count - Self.maximumCount)
        }
        setEntries(next)
        return true
    }

    func remove(_ entry: RecentDocument) {
        let next = entries.filter { $0.filePath != entry.filePath }
        guard next.count != entries.count else { return }
        setEntries(next)
    }

    func removeAll() {
        guard !entries.isEmpty else { return }
        setEntries([])
    }

    /// Resolves the bookmark and starts security-scoped access on success.
    /// The caller owns the returned access and must stop it.
    ///
    /// Entries for files that no longer exist or cannot be resolved are
    /// removed from the list.
    func resolve(_ entry: RecentDocument) -> ResolvedRecentDocument? {
        let options: URL.BookmarkResolutionOptions = entry.usesSecurityScope
            ? [.withSecurityScope, .withoutUI]
            : [.withoutUI]
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: entry.bookmark,
            options: options,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale)
        else {
            remove(entry)
            return nil
        }

        let didStart = entry.usesSecurityScope ? url.startAccessingSecurityScopedResource() : false
        guard FileManager.default.fileExists(atPath: url.path) else {
            if didStart { url.stopAccessingSecurityScopedResource() }
            remove(entry)
            return nil
        }

        if isStale, let refreshed = Self.makeBookmark(for: url), let index = entries.firstIndex(of: entry) {
            var next = entries
            next[index] = RecentDocument(
                filePath: entry.filePath,
                fileName: entry.fileName,
                bookmark: refreshed.data,
                usesSecurityScope: refreshed.usesSecurityScope,
                lastOpened: entry.lastOpened)
            setEntries(next)
        }
        return ResolvedRecentDocument(url: url, didStartSecurityScope: didStart)
    }

    /// Finds the stored entry for a canonical file path.
    func entry(forPath path: String) -> RecentDocument? {
        entries.first { $0.filePath == path }
    }

    /// Menu entries whose titles disambiguate equal file names by folder.
    var menuItems: [RecentMenuItem] {
        let nameCounts = Dictionary(grouping: entries, by: \.fileName).mapValues(\.count)
        return entries.map { entry in
            guard (nameCounts[entry.fileName] ?? 0) > 1 else {
                return RecentMenuItem(entry: entry, title: entry.fileName)
            }
            let folder = (entry.filePath as NSString).deletingLastPathComponent
            let folderName = (folder as NSString).lastPathComponent
            return RecentMenuItem(entry: entry, title: "\(entry.fileName) — \(folderName)")
        }
    }

    // MARK: - Persistence and bookmarks

    private func setEntries(_ next: [RecentDocument]) {
        guard next != entries else { return }
        entries = next
        persist()
        NotificationCenter.default.post(name: .chimRecentDocumentsDidChange, object: self)
    }

    private func persist() {
        guard !entries.isEmpty else {
            defaults.removeObject(forKey: key)
            return
        }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: key)
    }

    private static func load(from defaults: UserDefaults, key: String) -> [RecentDocument] {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode([RecentDocument].self, from: data)
        else { return [] }
        var seen = Set<String>()
        let unique = decoded.filter { !$0.filePath.isEmpty && seen.insert($0.filePath).inserted }
        return Array(unique.prefix(maximumCount))
    }

    private static func makeBookmark(for url: URL) -> (data: Data, usesSecurityScope: Bool)? {
        if let data = try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil) {
            return (data, true)
        }
        if let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            return (data, false)
        }
        return nil
    }
}
