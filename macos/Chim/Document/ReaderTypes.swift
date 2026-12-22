import Foundation

/// Stable identifier of a contents-tree node.
///
/// Derived from the node's position in the source sitemap plus its target, never
/// from its decoded title, so encoding changes keep expansion and selection valid.
public typealias ReaderNodeID = String

/// One entry in the document's contents tree.
public struct ReaderNode: Identifiable, Hashable, Sendable {
    public let id: ReaderNodeID
    public let title: String
    /// Normalized archive path (for example `/Introduction.html`), or `nil` for a group.
    public let target: String?
    /// Anchor carried by the sitemap entry, without `#`, when the entry linked to one.
    public let fragment: String?
    public let children: [ReaderNode]

    public var isGroup: Bool { target == nil }
    public var isExpandable: Bool { !children.isEmpty }

    public init(
        id: ReaderNodeID,
        title: String,
        target: String?,
        fragment: String? = nil,
        children: [ReaderNode]
    ) {
        self.id = id
        self.title = title
        self.target = target
        self.fragment = fragment
        self.children = children
    }

    /// This node and all descendants in depth-first source order.
    public var flattened: [ReaderNode] {
        var result: [ReaderNode] = [self]
        for child in children {
            result.append(contentsOf: child.flattened)
        }
        return result
    }
}

/// One keyword/target pair from the book's keyword index.
public struct ReaderIndexEntry: Identifiable, Hashable, Sendable {
    public let id: String
    public let keyword: String
    /// Normalized archive path of the keyword target.
    public let target: String
    public let title: String?

    public init(id: String, keyword: String, target: String, title: String? = nil) {
        self.id = id
        self.keyword = keyword
        self.target = target
        self.title = title
    }
}

/// One back/forward history destination with its preserved scroll position.
public struct HistoryEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var target: String
    public var fragment: String?
    public var title: String
    public var scrollOffset: Double
    /// TOC node that was selected when this entry was recorded, when known.
    public var nodeID: ReaderNodeID?

    public init(
        id: UUID = UUID(),
        target: String,
        fragment: String? = nil,
        title: String = "",
        scrollOffset: Double = 0,
        nodeID: ReaderNodeID? = nil
    ) {
        self.id = id
        self.target = target
        self.fragment = fragment
        self.title = title
        self.scrollOffset = scrollOffset
        self.nodeID = nodeID
    }
}

/// Inline state shown while the current target resolves to a readable error page.
public struct ReaderMissingTopic: Equatable, Sendable {
    public let target: String
    public let message: String

    public init(target: String, message: String) {
        self.target = target
        self.message = message
    }
}

/// Describes which article URL the article web view must load and its cache generation.
///
/// A new value appears only when the article must actually reload: navigating to a
/// different target, or a document-encoding change that changes the current page's
/// decoded bytes. Navigation-only corrections leave this value untouched.
public struct ArticleRenderRequest: Equatable, Sendable, Identifiable {
    public let generation: Int
    public let url: URL
    public let target: String
    public let fragment: String?

    public var id: Int { generation }

    public init(generation: Int, url: URL, target: String, fragment: String?) {
        self.generation = generation
        self.url = url
        self.target = target
        self.fragment = fragment
    }
}

/// Scroll restoration request applied by the article web view after a page load.
///
/// `offset` wins when it is greater than zero; otherwise a non-empty `fragment`
/// scrolls to that anchor; otherwise the view scrolls to the top. The request is
/// only valid for the matching `generation` of `pageLoadGeneration`.
public struct ScrollRequest: Equatable, Sendable, Identifiable {
    public let id: Int
    public let generation: Int
    public let target: String
    public let fragment: String?
    public let offset: Double?

    public init(id: Int, generation: Int, target: String, fragment: String?, offset: Double?) {
        self.id = id
        self.generation = generation
        self.target = target
        self.fragment = fragment
        self.offset = offset
    }
}

/// Effective encoding values shown next to the two View → Text Encoding controls.
public struct ReaderEncodingState: Equatable, Sendable {
    /// Selected value of the Document control (`.automatic` or a manual encoding).
    public let documentSelection: TextEncodingID
    /// Selected value of the Contents & Index control.
    public let navigationSelection: TextEncodingID
    /// Effective Document encoding: the current page's actual encoding, or the manual
    /// selection. `nil` before any page has been resolved.
    public let documentResolved: TextEncodingID?
    /// Concrete encoding that decoded the current page's bytes, `nil` before resolution.
    public let currentPageActualEncoding: TextEncodingID?
    /// Single effective navigation encoding, or `nil` when navigation is mixed.
    public let navigationResolved: TextEncodingID?
    /// True when automatic navigation detection produced more than one encoding.
    public let isNavigationMixed: Bool
    /// Localized menu text, for example "Automatic (Windows-1251)" or "Windows-1251".
    public let documentEffectiveText: String
    /// Localized menu text, for example "Automatic (Windows-1251)", "Mixed" or a manual name.
    public let navigationEffectiveText: String
    /// Localized charset name of the current page, for example "Windows-1251".
    public let currentPageActualText: String?

    public init(
        documentSelection: TextEncodingID,
        navigationSelection: TextEncodingID,
        documentResolved: TextEncodingID?,
        currentPageActualEncoding: TextEncodingID?,
        navigationResolved: TextEncodingID?,
        isNavigationMixed: Bool,
        documentEffectiveText: String,
        navigationEffectiveText: String,
        currentPageActualText: String?
    ) {
        self.documentSelection = documentSelection
        self.navigationSelection = navigationSelection
        self.documentResolved = documentResolved
        self.currentPageActualEncoding = currentPageActualEncoding
        self.navigationResolved = navigationResolved
        self.isNavigationMixed = isNavigationMixed
        self.documentEffectiveText = documentEffectiveText
        self.navigationEffectiveText = navigationEffectiveText
        self.currentPageActualText = currentPageActualText
    }
}

/// Lifecycle of one document model.
public enum ReaderLoadState: Equatable, Sendable {
    case idle
    case loading
    case ready
    case failed(ReaderDocumentError)
}

/// Failures surfaced for an open attempt or a blocked resource.
public enum ReaderDocumentError: Error, Equatable, Sendable, LocalizedError {
    case fileNotFound
    case notReadable
    case unsupportedURL
    case fileChanged
    case archiveFailure(String)
    case resourceTooLarge(path: String, limit: Int)
    case readFailed(String)
    case missingTopic(String)
    case blockedPath(String)
    case ambiguousPath(String)
    case decodingFailed(path: String, encoding: TextEncodingID?)
    case cancelled
    case notReady

    public var errorDescription: String? {
        switch self {
        case .fileNotFound:
            return L10n.string("The file was not found.")
        case .notReadable:
            return L10n.string("The file is not a readable CHM archive.")
        case .unsupportedURL:
            return L10n.string("Only local CHM files can be opened.")
        case .fileChanged:
            return L10n.string("The file changed while it was being opened.")
        case .archiveFailure:
            return L10n.string("The book could not be opened.")
        case .resourceTooLarge:
            return L10n.string("This resource is too large to display.")
        case .readFailed:
            return L10n.string("This topic could not be read from the book.")
        case .missingTopic:
            return L10n.string("This topic could not be found in the book.")
        case .blockedPath:
            return L10n.string("The requested page is outside the book.")
        case .ambiguousPath:
            return L10n.string("The path is ambiguous in this book.")
        case .decodingFailed:
            return L10n.string("The text of this topic could not be decoded.")
        case .cancelled:
            return L10n.string("The operation was cancelled.")
        case .notReady:
            return L10n.string("The book is not open yet.")
        }
    }

    /// Localized message for display in inline error pages and alerts.
    public var message: String { errorDescription ?? "" }

    /// Short stable key for tests and diagnostics.
    public var code: String {
        switch self {
        case .fileNotFound: return "fileNotFound"
        case .notReadable: return "notReadable"
        case .unsupportedURL: return "unsupportedURL"
        case .fileChanged: return "fileChanged"
        case .archiveFailure: return "archiveFailure"
        case .resourceTooLarge: return "resourceTooLarge"
        case .readFailed: return "readFailed"
        case .missingTopic: return "missingTopic"
        case .blockedPath: return "blockedPath"
        case .ambiguousPath: return "ambiguousPath"
        case .decodingFailed: return "decodingFailed"
        case .cancelled: return "cancelled"
        case .notReady: return "notReady"
        }
    }
}

/// Path helpers shared by the tree, navigation, search and the resource provider.
enum ArchivePath {
    /// Normalizes a sitemap or link target to an absolute archive path.
    ///
    /// A `#fragment` is split off and returned separately. Backslashes become
    /// forward slashes, leading slashes collapse to one, `.` segments are dropped
    /// and `..` above the archive root is rejected by returning `nil`.
    static func normalize(_ raw: String) -> (path: String, fragment: String?)? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        var fragment: String?
        if let hash = value.firstIndex(of: "#") {
            let rawFragment = String(value[value.index(after: hash)...])
            fragment = rawFragment.isEmpty ? nil : rawFragment
            value = String(value[..<hash])
        }
        value = value.replacingOccurrences(of: "\\", with: "/")
        var segments: [String] = []
        for component in value.split(separator: "/", omittingEmptySubsequences: true) {
            if component == "." { continue }
            if component == ".." {
                guard !segments.isEmpty else { return nil }
                segments.removeLast()
                continue
            }
            segments.append(String(component))
        }
        guard !segments.isEmpty else { return nil }
        return ("/" + segments.joined(separator: "/"), fragment)
    }

    /// Splits a raw `path#fragment` reference into normalized path and fragment.
    static func splitFragment(_ raw: String) -> (path: String, fragment: String?)? {
        normalize(raw)
    }

    static func fragment(of raw: String) -> String? {
        guard let hash = raw.firstIndex(of: "#") else { return nil }
        let fragment = String(raw[raw.index(after: hash)...])
        return fragment.isEmpty ? nil : fragment
    }

    static func fileExtension(_ path: String) -> String {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return String(name[name.index(after: dot)...]).lowercased()
    }

    static func isHTML(_ path: String) -> Bool {
        switch fileExtension(path) {
        case "html", "htm", "xhtml", "shtml": return true
        default: return false
        }
    }

    /// True for resources the reader renders as HTML topics: HTML/SHTML files and
    /// extensionless member names (a common CHM topic shape). Binary assets keep
    /// their extensions and are never classified as pages.
    static func isPageLike(_ path: String) -> Bool {
        isHTML(path) || fileExtension(path).isEmpty
    }

    static func isCSS(_ path: String) -> Bool {
        fileExtension(path) == "css"
    }

    /// Stable path ordering (UTF-8 bytes), independent of locale and interface language.
    static func stableOrder(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.lexicographicallyPrecedes(rhs.utf8)
    }
}
