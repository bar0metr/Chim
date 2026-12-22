// Swift
import Foundation

/// Raw bytes of the binary navigation tables. `tocIndex` is optional because a book may have
/// only `#TOPICS` (flat topic list fallback).
public struct BinaryNavigationResources: Sendable, Equatable {
    public let tocIndex: Data?
    public let topics: Data
    public let strings: Data
    public let urlTable: Data
    public let urlStrings: Data

    public init(tocIndex: Data? = nil, topics: Data, strings: Data, urlTable: Data, urlStrings: Data) {
        self.tocIndex = tocIndex
        self.topics = topics
        self.strings = strings
        self.urlTable = urlTable
        self.urlStrings = urlStrings
    }
}

public struct BinaryNavigationLimits: Sendable, Equatable {
    /// Maximum number of navigation entries built during one parse. Enforced while walking raw
    /// tables, before labels are decoded or collected for entity repair.
    public var maxNodes: Int
    /// Maximum nesting depth of the binary contents tree.
    public var maxDepth: Int
    /// Maximum raw bytes of one title/target/URL string.
    public var maxStringBytes: Int
    /// Maximum total raw bytes of title, target and URL strings decoded during one parse.
    public var maxTotalStringBytes: Int

    public init(
        maxNodes: Int = 200_000,
        maxDepth: Int = 256,
        maxStringBytes: Int = 1 << 20,
        maxTotalStringBytes: Int = 16 * 1024 * 1024
    ) {
        self.maxNodes = maxNodes
        self.maxDepth = maxDepth
        self.maxStringBytes = maxStringBytes
        self.maxTotalStringBytes = maxTotalStringBytes
    }
}

public struct BinaryContentsParseResult: Sendable, Equatable {
    public let nodes: [NavigationNode]
    public let warnings: [NavigationWarning]
    public let encoding: TextEncodingID
    public let labelSummary: LegacyCorroborationSummary
    public let isUsable: Bool
    /// Number of 16-byte records in `#TOPICS`.
    public let topicCount: Int

    public init(
        nodes: [NavigationNode],
        warnings: [NavigationWarning],
        encoding: TextEncodingID,
        labelSummary: LegacyCorroborationSummary,
        isUsable: Bool,
        topicCount: Int
    ) {
        self.nodes = nodes
        self.warnings = warnings
        self.encoding = encoding
        self.labelSummary = labelSummary
        self.isUsable = isUsable
        self.topicCount = topicCount
    }

    public func flattenedNodes() -> [NavigationNode] {
        nodes.flatMap { $0.flattened() }
    }

    public var linkCount: Int { flattenedNodes().filter { !$0.isGroup }.count }
    public var groupCount: Int { flattenedNodes().filter(\.isGroup).count }
}

/// Fallback reader for binary CHM navigation tables.
///
/// `#TOPICS` records are 16 bytes: [tocOffset, titleOffset in #STRINGS or 0xFFFFFFFF,
/// urlTableOffset, flags]. `#URLTBL` records are 12 bytes in 4096-byte blocks (341 records then
/// a trailing DWORD): [unknown, topicIndex, urlStringsOffset]. `#URLSTR` entries are
/// [urlOffset, frameNameOffset, Local NT string]. `#TOCIDX` is a header (root offset at 0,
/// link-table offset at 4, link count at 8, DWORD-list offset at 12) followed by 20/28-byte
/// nodes: [flags at +4 (0x04 book, 0x08 has Local), name index at +8, next at +16, first child
/// at +20 for books]. All reads are bounds-checked, traversal is cycle-checked and depth-limited.
public enum BinaryNavigationParser {
    // MARK: Public API

    /// Parses the binary contents tree from `/#TOCIDX`. Returns an unusable result with warnings
    /// when the table is missing, truncated, out of bounds, cyclic or too deep.
    public static func parseContents(
        resources: BinaryNavigationResources,
        options: SitemapParseOptions,
        limits: BinaryNavigationLimits = BinaryNavigationLimits()
    ) -> BinaryContentsParseResult {
        var context = Context(resources: resources, options: options, limits: limits)
        let nodes = context.parseContentsTree()
        return context.finish(nodes: nodes)
    }

    /// Flat listing of all `#TOPICS` records (titles + targets), used when no usable sitemap or
    /// binary contents tree exists. Never returns groups; entries without title or target are
    /// skipped with warnings.
    public static func parseTopicList(
        resources: BinaryNavigationResources,
        options: SitemapParseOptions,
        limits: BinaryNavigationLimits = BinaryNavigationLimits()
    ) -> BinaryContentsParseResult {
        var context = Context(resources: resources, options: options, limits: limits)
        let nodes = context.parseTopicList()
        return context.finish(nodes: nodes)
    }

    // MARK: Implementation

    private struct RawItem {
        let position: SourcePosition
        let rawLabel: String?
        let rawLocal: String?
        let rawURL: String?
        var children: [RawItem]
    }

    private struct Context {
        let resources: BinaryNavigationResources
        let options: SitemapParseOptions
        let limits: BinaryNavigationLimits
        let topicsBytes: [UInt8]
        let stringsBytes: [UInt8]
        let urlTableBytes: [UInt8]
        let urlStringsBytes: [UInt8]
        let tocBytes: [UInt8]
        let topicCount: Int

        var warnings: [NavigationWarning] = []
        var visited: Set<Int> = []
        var renderedNodeCount = 0
        /// Nodes appended while walking raw tables. Reserved in pre-order before descending.
        var itemBudgetCount = 0
        /// Remaining raw bytes available for title/target/URL strings in this parse.
        var remainingStringBytes = 0
        /// Set when a budget is exhausted; all traversal loops stop and keep what was built.
        var stopTraversal = false
        var didWarnNodeLimit = false
        var didWarnStringBudget = false
        /// Hard cap on visited node offsets even when entries produce no usable item.
        let visitBudget: Int
        /// Maximum number of diagnostics kept; budget warnings are always allowed through.
        let warningBudget = 256

        init(resources: BinaryNavigationResources, options: SitemapParseOptions, limits: BinaryNavigationLimits) {
            self.resources = resources
            self.options = options
            self.limits = limits
            let topics = [UInt8](resources.topics)
            self.topicsBytes = topics
            self.stringsBytes = [UInt8](resources.strings)
            self.urlTableBytes = [UInt8](resources.urlTable)
            self.urlStringsBytes = [UInt8](resources.urlStrings)
            self.tocBytes = [UInt8](resources.tocIndex ?? Data())
            self.topicCount = topics.count / 16
            self.remainingStringBytes = max(0, limits.maxTotalStringBytes)
            if limits.maxNodes > (Int.max - 1024) / 2 {
                self.visitBudget = Int.max
            } else {
                self.visitBudget = max(1024, limits.maxNodes * 2 + 1024)
            }
        }

        mutating func warn(_ code: NavigationWarningCode, _ message: String, at offset: Int? = nil) {
            let alwaysKeep = code == .binaryNodeLimitExceeded || code == .binaryStringBudgetExceeded
            if warnings.count >= warningBudget, !alwaysKeep { return }
            let position = offset.map { SourcePosition.binary(byteOffset: $0) }
            warnings.append(NavigationWarning(code: code, message: message, sourcePosition: position, path: options.basePath))
        }

        mutating func warnNodeLimit(at offset: Int?) {
            if !didWarnNodeLimit {
                didWarnNodeLimit = true
                warn(.binaryNodeLimitExceeded, "Binary navigation node budget \(limits.maxNodes) reached; traversal stopped.", at: offset)
            }
            stopTraversal = true
        }

        mutating func warnStringBudget(at offset: Int?) {
            if !didWarnStringBudget {
                didWarnStringBudget = true
                warn(.binaryStringBudgetExceeded, "Binary navigation string budget \(limits.maxTotalStringBytes) bytes reached; traversal stopped.", at: offset)
            }
            stopTraversal = true
        }

        func finish(nodes: [NavigationNode]) -> BinaryContentsParseResult {
            let summary = lastLabelSummary ?? LegacyCorroborationSummary(
                mode: options.mode,
                encoding: options.encoding,
                improvedLabelCount: 0,
                localeAgrees: options.evidence.localeEncoding == options.encoding,
                titleMatchCount: 0,
                repairedLabelCount: 0,
                repairApplied: false
            )
            return BinaryContentsParseResult(
                nodes: nodes,
                warnings: warnings,
                encoding: options.encoding,
                labelSummary: summary,
                isUsable: !nodes.isEmpty,
                topicCount: topicCount
            )
        }

        // MARK: Little-endian reads

        static func readU32(_ bytes: [UInt8], at offset: Int) -> UInt32? {
            guard offset >= 0, offset <= bytes.count - 4 else { return nil }
            let b0 = UInt32(bytes[offset])
            let b1 = UInt32(bytes[offset + 1]) << 8
            let b2 = UInt32(bytes[offset + 2]) << 16
            let b3 = UInt32(bytes[offset + 3]) << 24
            return b0 | b1 | b2 | b3
        }

        /// Reads a NUL-terminated byte string at `offset`, respecting the allocation limit.
        /// Returns nil when the offset is outside the resource.
        func cStringBytes(_ bytes: [UInt8], at offset: Int) -> Data? {
            guard offset >= 0, offset < bytes.count else { return nil }
            let remaining = bytes.count - offset
            let cap = min(remaining, max(0, limits.maxStringBytes))
            let limit = offset + cap
            var end = offset
            while end < limit, bytes[end] != 0 { end += 1 }
            guard end < bytes.count, end > offset || bytes[end] == 0 else { return nil }
            if end == limit, end < bytes.count { return nil } // unterminated within limit
            return Data(bytes[offset..<end])
        }

        /// Accounts the raw string bytes against the per-parse total budget before decoding.
        /// When the budget is exhausted traversal stops and the string is rejected.
        mutating func decodeText(_ data: Data) -> String? {
            guard !data.isEmpty else { return "" }
            guard data.count <= remainingStringBytes else {
                remainingStringBytes = 0
                warnStringBudget(at: nil)
                return nil
            }
            remainingStringBytes -= data.count
            guard let text = try? TextDecoder.decode(data, as: options.encoding).text else { return nil }
            return text
        }

        // MARK: #TOPICS / #URLTBL / #URLSTR

        struct TopicRecord {
            let titleOffset: UInt32
            let urlTableOffset: UInt32
            let flags: UInt32
        }

        func topicRecord(index: UInt32) -> TopicRecord? {
            let offset64 = UInt64(index) * 16
            guard offset64 + 16 <= UInt64(topicsBytes.count), offset64 <= UInt64(Int.max) else { return nil }
            let offset = Int(offset64)
            guard let title = Self.readU32(topicsBytes, at: offset + 4),
                  let urlTableOffset = Self.readU32(topicsBytes, at: offset + 8),
                  let flags = Self.readU32(topicsBytes, at: offset + 12) else { return nil }
            return TopicRecord(titleOffset: title, urlTableOffset: urlTableOffset, flags: flags)
        }

        /// Resolves a #TOPICS record to raw (undecoded) title and target strings.
        mutating func resolveTopic(index: UInt32, at position: SourcePosition) -> (title: String?, local: String?, url: String?) {
            guard !stopTraversal else { return (nil, nil, nil) }
            guard let record = topicRecord(index: index) else {
                warn(.binaryOutOfBounds, "Topic index \(index) is outside #TOPICS.", at: position.utf8Offset)
                return (nil, nil, nil)
            }
            var title: String?
            if record.titleOffset != 0xFFFF_FFFF {
                if let bytes = cStringBytes(stringsBytes, at: Int(record.titleOffset)) {
                    if let decoded = decodeText(bytes) { title = decoded } else if !stopTraversal {
                        warn(.decodingFailed, "Topic title at #STRINGS offset \(record.titleOffset) cannot be decoded as \(options.encoding.rawValue).", at: position.utf8Offset)
                    }
                } else {
                    warn(.binaryTitleOutOfBounds, "Topic title offset \(record.titleOffset) is outside #STRINGS.", at: position.utf8Offset)
                }
            }
            guard !stopTraversal else { return (title, nil, nil) }
            guard let urlTableOffset = Int(exactly: record.urlTableOffset) else {
                warn(.binaryURLOutOfBounds, "Topic #URLTBL offset is out of range.", at: position.utf8Offset)
                return (title, nil, nil)
            }
            // #URLTBL blocks hold 341 12-byte records followed by a 4-byte trailer. Offsets are
            // raw file offsets; reject records that would cross a block boundary.
            let withinBlock = urlTableOffset % 4096
            guard urlTableOffset >= 0, urlTableOffset <= urlTableBytes.count - 12, withinBlock <= 4092 - 12 else {
                warn(.binaryURLOutOfBounds, "Topic #URLTBL offset \(urlTableOffset) is outside #URLTBL.", at: position.utf8Offset)
                return (title, nil, nil)
            }
            guard let urlStrOffset = Self.readU32(urlTableBytes, at: urlTableOffset + 8) else {
                warn(.binaryURLOutOfBounds, "Topic #URLTBL entry is truncated.", at: position.utf8Offset)
                return (title, nil, nil)
            }
            let entryOffset = Int(exactly: urlStrOffset) ?? -1
            guard entryOffset >= 0, entryOffset <= urlStringsBytes.count - 8 else {
                warn(.binaryURLOutOfBounds, "Topic #URLSTR offset \(urlStrOffset) is outside #URLSTR.", at: position.utf8Offset)
                return (title, nil, nil)
            }
            var local: String?
            if let localBytes = cStringBytes(urlStringsBytes, at: entryOffset + 8) {
                if let decoded = decodeText(localBytes) {
                    let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { local = trimmed }
                } else if !stopTraversal {
                    warn(.decodingFailed, "Topic target cannot be decoded as \(options.encoding.rawValue).", at: position.utf8Offset)
                }
            }
            guard !stopTraversal else { return (title, local, nil) }
            var url: String?
            if let urlOffset = Self.readU32(urlStringsBytes, at: entryOffset), urlOffset != 0 {
                if let urlBytes = cStringBytes(urlStringsBytes, at: Int(urlOffset)), let decoded = decodeText(urlBytes) {
                    let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { url = trimmed }
                }
            }
            return (title, local, url)
        }

        // MARK: #TOCIDX tree

        mutating func parseContentsTree() -> [NavigationNode] {
            guard !tocBytes.isEmpty else {
                warn(.binaryEmpty, "Binary contents table #TOCIDX is empty.")
                return []
            }
            guard tocBytes.count >= 16, let rootOffset = Self.readU32(tocBytes, at: 0), rootOffset != 0 else {
                warn(.binaryTruncated, "Binary contents header is missing or has no root node.")
                return []
            }
            let root = Int(exactly: rootOffset) ?? -1
            let rawItems = walkTOC(offset: root, depth: 0)
            return buildNodes(rawItems, origin: .binaryContents, idPrefix: "btoc")
        }

        mutating func walkTOC(offset: Int, depth: Int) -> [RawItem] {
            guard !stopTraversal else { return [] }
            guard depth <= limits.maxDepth else {
                warn(.binaryDepthLimitExceeded, "Binary contents nesting exceeds \(limits.maxDepth) levels.", at: offset)
                return []
            }
            var items: [RawItem] = []
            var current = offset
            while current != 0 {
                if stopTraversal { break }
                // Budgets are enforced here, while walking raw tables, before any label is
                // decoded or collected for entity repair. A 64 MiB #TOCIDX cannot allocate
                // millions of RawItems or strings.
                if itemBudgetCount >= limits.maxNodes {
                    warnNodeLimit(at: current)
                    break
                }
                if visited.count >= visitBudget {
                    warnNodeLimit(at: current)
                    break
                }
                guard current >= 0, current <= tocBytes.count - 20 else {
                    warn(.binaryOutOfBounds, "Binary contents node offset \(current) is outside #TOCIDX.", at: current >= 0 ? current : nil)
                    break
                }
                guard visited.insert(current).inserted else {
                    warn(.binaryCycleDetected, "Binary contents node offset \(current) was already visited; cycle or shared node rejected.", at: current)
                    break
                }
                guard let flags = Self.readU32(tocBytes, at: current + 4),
                      let nameIndex = Self.readU32(tocBytes, at: current + 8),
                      let nextOffset = Self.readU32(tocBytes, at: current + 16) else {
                    warn(.binaryMalformedRecord, "Binary contents node at \(current) is truncated.", at: current)
                    break
                }
                let isBook = flags & 0x04 != 0
                let hasLocal = flags & 0x08 != 0
                let position = SourcePosition.binary(byteOffset: current)
                var rawLabel: String?
                var rawLocal: String?
                var rawURL: String?
                if hasLocal {
                    // Index into #TOPICS for title + target.
                    let resolved = resolveTopic(index: nameIndex, at: position)
                    rawLabel = resolved.title
                    rawLocal = resolved.local
                    rawURL = resolved.url
                    if stopTraversal { break }
                    if rawLabel == nil, rawLocal == nil, rawURL == nil {
                        warn(.missingTitle, "Binary contents entry at \(current) has no readable title or target.", at: current)
                    }
                } else if isBook {
                    // Book without Local: the index is a direct #STRINGS offset.
                    if let bytes = cStringBytes(stringsBytes, at: Int(exactly: nameIndex) ?? -1) {
                        if let decoded = decodeText(bytes) {
                            rawLabel = decoded
                        } else if !stopTraversal {
                            warn(.decodingFailed, "Book title at #STRINGS offset \(nameIndex) cannot be decoded.", at: current)
                        }
                    } else {
                        warn(.binaryTitleOutOfBounds, "Book title offset \(nameIndex) is outside #STRINGS.", at: current)
                    }
                    if stopTraversal { break }
                }

                let trimmedLabel = rawLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
                let labelValue = (trimmedLabel?.isEmpty ?? true) ? nil : trimmedLabel
                let hasTarget = rawLocal != nil || rawURL != nil
                if labelValue != nil || hasTarget || isBook {
                    // Reserve the budget slot in pre-order before descending into children so a
                    // parent is retained rather than dropped in favour of its descendants.
                    items.append(RawItem(
                        position: position,
                        rawLabel: labelValue,
                        rawLocal: rawLocal,
                        rawURL: rawURL,
                        children: []
                    ))
                    itemBudgetCount += 1
                    let itemIndex = items.count - 1
                    if isBook {
                        guard current <= tocBytes.count - 24, let childOffset = Self.readU32(tocBytes, at: current + 20) else {
                            warn(.binaryTruncated, "Binary contents book at \(current) is missing its child offset.", at: current)
                            break
                        }
                        if childOffset != 0 {
                            items[itemIndex].children = walkTOC(offset: Int(exactly: childOffset) ?? -1, depth: depth + 1)
                        }
                    }
                    // An empty book shell (no label, no target, no readable children) is dropped.
                    if labelValue == nil, !hasTarget, items[itemIndex].children.isEmpty {
                        items.removeLast()
                        itemBudgetCount -= 1
                    }
                    if stopTraversal { break }
                }
                guard let next = Int(exactly: nextOffset) else {
                    warn(.binaryOutOfBounds, "Binary contents next offset is out of range.", at: current)
                    break
                }
                current = next
            }
            return items
        }

        // MARK: #TOPICS flat list

        mutating func parseTopicList() -> [NavigationNode] {
            guard topicsBytes.count >= 16 else {
                warn(.binaryEmpty, "Binary topic table #TOPICS is empty or truncated.")
                return []
            }
            var rawItems: [RawItem] = []
            let count = min(topicCount, 1_000_000)
            var scanned = 0
            for index in 0..<count {
                if stopTraversal { break }
                if itemBudgetCount >= limits.maxNodes {
                    warnNodeLimit(at: index * 16)
                    break
                }
                if scanned >= visitBudget {
                    warnNodeLimit(at: index * 16)
                    break
                }
                scanned += 1
                let position = SourcePosition.binary(byteOffset: index * 16)
                let resolved = resolveTopic(index: UInt32(index), at: position)
                if stopTraversal { break }
                let trimmedLabel = resolved.title?.trimmingCharacters(in: .whitespacesAndNewlines)
                let hasLabel = !(trimmedLabel?.isEmpty ?? true)
                let hasTarget = resolved.local != nil || resolved.url != nil
                guard hasLabel || hasTarget else { continue }
                rawItems.append(RawItem(
                    position: position,
                    rawLabel: hasLabel ? trimmedLabel : nil,
                    rawLocal: resolved.local,
                    rawURL: resolved.url,
                    children: []
                ))
                itemBudgetCount += 1
            }
            return buildNodes(rawItems, origin: .binaryTopicList, idPrefix: "btopic")
        }

        // MARK: Conversion with shared text policy

        mutating func buildNodes(_ rawItems: [RawItem], origin: NavigationOrigin, idPrefix: String) -> [NavigationNode] {
            // Decode every raw label through the same legacy entity policy used for sitemaps.
            // Labels are consumed in pre-order (parent, then its descendants), so they must be
            // collected at every nesting level, not only from the top-level items.
            var labels: [String] = []
            var labelBudgetHit = false
            func collectLabels(_ items: [RawItem]) {
                if labelBudgetHit { return }
                for item in items {
                    // Defensive label-count budget: no more labels than the node budget reach
                    // entity repair, even if RawItems were ever produced by another path.
                    if labels.count >= limits.maxNodes {
                        labelBudgetHit = true
                        return
                    }
                    if let label = item.rawLabel { labels.append(label) }
                    collectLabels(item.children)
                    if labelBudgetHit { return }
                }
            }
            collectLabels(rawItems)
            if labelBudgetHit {
                warnNodeLimit(at: nil)
            }
            let batch = LegacyEntityRepair.decodeLabels(labels, encoding: options.encoding, mode: options.mode, evidence: options.evidence)
            var labelIndex = 0
            // Track the class-level summary in `finish` via stored property.
            lastLabelSummary = batch.summary
            return convert(rawItems, origin: origin, idPrefix: idPrefix, batch: batch, labelIndex: &labelIndex)
        }

        var lastLabelSummary: LegacyCorroborationSummary?

        mutating func convert(
            _ rawItems: [RawItem],
            origin: NavigationOrigin,
            idPrefix: String,
            batch: LegacyLabelBatchResult,
            labelIndex: inout Int
        ) -> [NavigationNode] {
            var result: [NavigationNode] = []
            for item in rawItems {
                let title: String
                let rawTitle: String
                if item.rawLabel != nil, labelIndex < batch.labels.count {
                    let label = batch.labels[labelIndex]
                    labelIndex += 1
                    title = label.text
                    rawTitle = label.raw
                } else {
                    // Defensive fallback: never index past the decoded label batch.
                    title = item.rawLabel ?? ""
                    rawTitle = item.rawLabel ?? ""
                }
                let itemTargets = makeTargets(rawLocal: item.rawLocal, rawURL: item.rawURL)
                if rawTitle.isEmpty, itemTargets.isEmpty, item.children.isEmpty { continue }
                if renderedNodeCount >= limits.maxNodes {
                    warn(.binaryNodeLimitExceeded, "Binary navigation node limit \(limits.maxNodes) reached.", at: item.position.utf8Offset)
                    break
                }
                renderedNodeCount += 1
                let children = convert(item.children, origin: origin, idPrefix: idPrefix, batch: batch, labelIndex: &labelIndex)
                let targetKey = itemTargets.first?.local ?? "-"
                let baseID = "\(idPrefix):\(item.position.utf8Offset):\(targetKey)"
                var id = baseID
                var suffix = 1
                while usedIDs.contains(id) {
                    id = "\(baseID)#\(suffix)"
                    suffix += 1
                }
                usedIDs.insert(id)
                if title.isEmpty, itemTargets.isEmpty, children.isEmpty {
                    warn(.missingTarget, "Binary navigation entry has no title or target.", at: item.position.utf8Offset)
                } else if itemTargets.isEmpty, children.isEmpty {
                    warn(.missingTarget, "Binary navigation leaf has no target.", at: item.position.utf8Offset)
                }
                result.append(NavigationNode(
                    id: id,
                    title: title,
                    rawTitle: rawTitle,
                    targets: itemTargets,
                    children: children,
                    sourcePosition: item.position,
                    origin: origin
                ))
            }
            return result
        }

        var usedIDs: Set<String> = []

        func makeTargets(rawLocal: String?, rawURL: String?) -> [NavigationTarget] {
            if let rawLocal, !rawLocal.isEmpty {
                return [NavigationTarget(
                    rawLocal: rawLocal,
                    local: LegacyEntityRepair.expandEntities(rawLocal),
                    rawURL: rawURL,
                    url: rawURL.map { LegacyEntityRepair.expandEntities($0) }
                )]
            }
            if let rawURL, !rawURL.isEmpty {
                let expanded = LegacyEntityRepair.expandEntities(rawURL)
                return [NavigationTarget(rawLocal: rawURL, local: expanded, rawURL: rawURL, url: expanded)]
            }
            return []
        }
    }
}
