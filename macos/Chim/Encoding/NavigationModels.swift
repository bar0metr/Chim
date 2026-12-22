import Foundation

/// Stable position of a navigation entry in its source resource.
/// HTML sitemaps use 1-based `line`/`column` and a 0-based UTF-8 `utf8Offset`. Binary tables use
/// `line == 0`, `column == 0`, and `utf8Offset` as the byte offset in the binary resource.
public struct SourcePosition: Sendable, Equatable, Hashable, Codable {
    public let line: Int
    public let column: Int
    public let utf8Offset: Int

    public init(line: Int, column: Int, utf8Offset: Int) {
        self.line = line
        self.column = column
        self.utf8Offset = utf8Offset
    }

    public static func binary(byteOffset: Int) -> SourcePosition {
        SourcePosition(line: 0, column: 0, utf8Offset: byteOffset)
    }
}

public enum NavigationOrigin: String, Sendable, Codable, Equatable {
    case sitemapContents
    case sitemapIndex
    case binaryContents
    case binaryIndex
    case binaryTopicList
}

/// A target of a navigation entry. `rawLocal`/`rawURL` are the original attribute tokens.
/// `local`/`url` have ordinary HTML entity expansion only; legacy byte repair is NEVER applied
/// to URLs or filenames.
public struct NavigationTarget: Sendable, Equatable, Hashable, Codable {
    public let rawLocal: String
    public let local: String
    public let rawURL: String?
    public let url: String?

    public init(rawLocal: String, local: String, rawURL: String? = nil, url: String? = nil) {
        self.rawLocal = rawLocal
        self.local = local
        self.rawURL = rawURL
        self.url = url
    }
}

/// One contents-tree entry. `id` depends on source position and target only, never on a title,
/// so it survives encoding changes and title translations. `targets` is empty for a group
/// without a Local value.
public struct NavigationNode: Sendable, Equatable, Identifiable {
    public let id: String
    /// Final display/search title (ordinary HTML expansion plus corroborated legacy repair).
    public let title: String
    /// Original Name token before entity expansion.
    public let rawTitle: String
    public let targets: [NavigationTarget]
    public let children: [NavigationNode]
    public let sourcePosition: SourcePosition
    public let origin: NavigationOrigin

    public init(
        id: String,
        title: String,
        rawTitle: String,
        targets: [NavigationTarget],
        children: [NavigationNode],
        sourcePosition: SourcePosition,
        origin: NavigationOrigin
    ) {
        self.id = id
        self.title = title
        self.rawTitle = rawTitle
        self.targets = targets
        self.children = children
        self.sourcePosition = sourcePosition
        self.origin = origin
    }

    /// Primary Local target (nil for groups).
    public var target: String? { targets.first?.local }
    /// A group has no Local target. (A group may still have children.)
    public var isGroup: Bool { targets.isEmpty }

    /// Pre-order flattened list including self and descendants.
    public func flattened() -> [NavigationNode] {
        var result: [NavigationNode] = [self]
        for child in children { result.append(contentsOf: child.flattened()) }
        return result
    }
}

/// One keyword entry in the index. `targets` may hold several Local values (multiple targets per
/// keyword); nested keywords live in `children`; duplicate keywords are kept as separate entries.
public struct IndexEntry: Sendable, Equatable, Identifiable {
    public let id: String
    public let keyword: String
    public let rawKeyword: String
    public let targets: [NavigationTarget]
    public let children: [IndexEntry]
    public let sourcePosition: SourcePosition
    public let origin: NavigationOrigin

    public init(
        id: String,
        keyword: String,
        rawKeyword: String,
        targets: [NavigationTarget],
        children: [IndexEntry],
        sourcePosition: SourcePosition,
        origin: NavigationOrigin
    ) {
        self.id = id
        self.keyword = keyword
        self.rawKeyword = rawKeyword
        self.targets = targets
        self.children = children
        self.sourcePosition = sourcePosition
        self.origin = origin
    }

    public var isGroup: Bool { targets.isEmpty }

    public func flattened() -> [IndexEntry] {
        var result: [IndexEntry] = [self]
        for child in children { result.append(contentsOf: child.flattened()) }
        return result
    }
}

public enum NavigationWarningCode: String, Sendable, Codable, Equatable {
    case missingTitle
    case missingTarget
    case unclosedList
    case strayClosingTag
    case malformedTag
    case droppedEntry
    case duplicateTarget
    case nestingLimitExceeded
    case binaryOutOfBounds
    case binaryCycleDetected
    case binaryInvalidOffset
    case binaryDepthLimitExceeded
    case binaryEmpty
    case binaryMalformedRecord
    case binaryTitleOutOfBounds
    case binaryURLOutOfBounds
    case binaryTruncated
    case binaryNodeLimitExceeded
    case binaryStringBudgetExceeded
    case decodingFailed
}

public struct NavigationWarning: Sendable, Equatable {
    public let code: NavigationWarningCode
    /// Human-readable English diagnostic. UI may present it as-is or map `code` to localized copy.
    public let message: String
    public let sourcePosition: SourcePosition?
    public let path: String?

    public init(code: NavigationWarningCode, message: String, sourcePosition: SourcePosition? = nil, path: String? = nil) {
        self.code = code
        self.message = message
        self.sourcePosition = sourcePosition
        self.path = path
    }
}

/// Shared options for HHK/HHC and binary navigation parsing.
public struct SitemapParseOptions: Sendable, Equatable {
    /// Effective concrete navigation encoding from `TextEncodingDetector`.
    public var encoding: TextEncodingID
    /// `.manual` when navigation is manually selected or inherited from a manual Document choice.
    public var mode: LegacyRepairMode
    public var evidence: LegacyRepairEvidence
    /// Archive path of the sitemap/index resource, reported in warnings.
    public var basePath: String?

    public init(
        encoding: TextEncodingID = .windows1252,
        mode: LegacyRepairMode = .automatic,
        evidence: LegacyRepairEvidence = LegacyRepairEvidence(),
        basePath: String? = nil
    ) {
        self.encoding = encoding
        self.mode = mode
        self.evidence = evidence
        self.basePath = basePath
    }
}

public struct ContentsParseResult: Sendable, Equatable {
    public let nodes: [NavigationNode]
    public let warnings: [NavigationWarning]
    public let encoding: TextEncodingID
    public let labelSummary: LegacyCorroborationSummary

    public init(nodes: [NavigationNode], warnings: [NavigationWarning], encoding: TextEncodingID, labelSummary: LegacyCorroborationSummary) {
        self.nodes = nodes
        self.warnings = warnings
        self.encoding = encoding
        self.labelSummary = labelSummary
    }

    public func flattenedNodes() -> [NavigationNode] {
        nodes.flatMap { $0.flattened() }
    }

    public var groupCount: Int { flattenedNodes().filter(\.isGroup).count }
    public var linkCount: Int { flattenedNodes().filter { !$0.isGroup }.count }
    public var isUsable: Bool { !nodes.isEmpty }
}

public struct IndexParseResult: Sendable, Equatable {
    public let entries: [IndexEntry]
    public let warnings: [NavigationWarning]
    public let encoding: TextEncodingID
    public let labelSummary: LegacyCorroborationSummary

    public init(entries: [IndexEntry], warnings: [NavigationWarning], encoding: TextEncodingID, labelSummary: LegacyCorroborationSummary) {
        self.entries = entries
        self.warnings = warnings
        self.encoding = encoding
        self.labelSummary = labelSummary
    }

    public func flattenedEntries() -> [IndexEntry] {
        entries.flatMap { $0.flattened() }
    }

    /// True when at least one keyword entry links to a target.
    public var hasUsableIndex: Bool {
        flattenedEntries().contains { !$0.targets.isEmpty }
    }
}
