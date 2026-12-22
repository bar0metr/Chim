import Foundation

/// Identifies what a reader window should show when it is created.
///
/// The value is stored by `WindowGroup(for:)`, so it stays small and Codable:
/// paths and names only. Security-scoped access is resolved separately from
/// the session registry or the recent-documents bookmarks.
struct DocumentLaunch: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        case welcome
        case file
        case missingFile
        case unsupportedFile
        case unavailableRecent
    }

    var kind: Kind
    var filePath: String?
    var displayName: String?

    static let welcome = DocumentLaunch(kind: .welcome)

    static func file(_ url: URL) -> DocumentLaunch {
        let canonical = URL(fileURLWithPath: RecentDocumentsStore.canonicalPath(for: url))
        return DocumentLaunch(
            kind: .file,
            filePath: canonical.path,
            displayName: canonical.lastPathComponent)
    }

    static func missingFile(path: String, name: String) -> DocumentLaunch {
        DocumentLaunch(kind: .missingFile, filePath: path, displayName: name)
    }

    static func unsupportedFile(name: String) -> DocumentLaunch {
        DocumentLaunch(kind: .unsupportedFile, filePath: nil, displayName: name)
    }

    static func unavailableRecent(name: String, path: String? = nil) -> DocumentLaunch {
        DocumentLaunch(kind: .unavailableRecent, filePath: path, displayName: name)
    }

    /// File name shown in error copy; never a localized string.
    var fileName: String {
        if let displayName, !displayName.isEmpty { return displayName }
        if let filePath { return (filePath as NSString).lastPathComponent }
        return ""
    }
}

/// Result of classifying URLs delivered by Finder, drag and drop or a panel.
struct FileOpenPlan: Equatable, Sendable {
    /// Existing-looking CHM files in input order, de-duplicated by canonical path.
    var files: [URL]
    /// Windows that explain why another URL was rejected, in input order.
    var failures: [DocumentLaunch]
}

enum FileOpenPlanner {
    static func isCHM(_ url: URL) -> Bool {
        url.isFileURL && url.pathExtension.lowercased() == "chm"
    }

    /// Pure classification, independent of the file system: non-file URLs are
    /// ignored, non-CHM files become error launches and CHM files are
    /// canonicalized and de-duplicated. Whether a file actually opens is
    /// decided by the document model.
    static func plan(for urls: [URL]) -> FileOpenPlan {
        var files: [URL] = []
        var failures: [DocumentLaunch] = []
        var seen = Set<String>()

        for url in urls {
            guard url.isFileURL else { continue }
            let canonicalPath = RecentDocumentsStore.canonicalPath(for: url)
            let canonicalURL = URL(fileURLWithPath: canonicalPath)
            guard isCHM(canonicalURL) else {
                failures.append(.unsupportedFile(name: url.lastPathComponent))
                continue
            }
            guard seen.insert(canonicalPath).inserted else { continue }
            files.append(canonicalURL)
        }
        return FileOpenPlan(files: files, failures: failures)
    }
}
