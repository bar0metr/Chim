import Foundation

/// Tolerant parser for HTML Help sitemaps: `.hhc` contents and `.hhk` index files.
///
/// Handles omitted closing tags (`</LI>`, `</OBJECT>`, `</UL>`), case variants, nested lists,
/// groups without `Local`, quoted/unquoted attributes, duplicate titles and multiple `Local`
/// targets per keyword. Labels are decoded from the preserved raw `Name`/`Keyword` attribute
/// tokens through `LegacyEntityRepair`; URLs/filenames only receive ordinary HTML entity
/// expansion and are never legacy-repaired.
public enum HTMLHelpSitemapParser {
    // MARK: Public API

    public static func parseContents(text: String, options: SitemapParseOptions = SitemapParseOptions()) -> ContentsParseResult {
        let parsed = parseItems(text: text, path: options.basePath)
        let labels = parsed.items.compactMap { item -> String? in
            guard let name = sitemapName(of: item) else { return nil }
            return name
        }
        let batch = LegacyEntityRepair.decodeLabels(labels, encoding: options.encoding, mode: options.mode, evidence: options.evidence)
        var labelIndex = 0
        var warnings = parsed.warnings
        let ids = IDAllocator()
        let nodes = buildNodes(
            parsed.rootItems,
            origin: .sitemapContents,
            idPrefix: "hhc",
            batch: batch,
            labelIndex: &labelIndex,
            options: options,
            warnings: &warnings,
            ids: ids
        )
        return ContentsParseResult(nodes: nodes, warnings: warnings, encoding: options.encoding, labelSummary: batch.summary)
    }

    public static func parseContents(data: Data, options: SitemapParseOptions) throws -> ContentsParseResult {
        let text = try TextDecoder.decode(data, as: options.encoding).text
        return parseContents(text: text, options: options)
    }

    public static func parseIndex(text: String, options: SitemapParseOptions = SitemapParseOptions()) -> IndexParseResult {
        let parsed = parseItems(text: text, path: options.basePath)
        let labels = parsed.items.compactMap { item -> String? in
            guard let name = sitemapName(of: item) else { return nil }
            return name
        }
        let batch = LegacyEntityRepair.decodeLabels(labels, encoding: options.encoding, mode: options.mode, evidence: options.evidence)
        var labelIndex = 0
        var warnings = parsed.warnings
        let ids = IDAllocator()
        let entries = buildIndexEntries(
            parsed.rootItems,
            origin: .sitemapIndex,
            idPrefix: "hhk",
            batch: batch,
            labelIndex: &labelIndex,
            options: options,
            warnings: &warnings,
            ids: ids
        )
        return IndexParseResult(entries: entries, warnings: warnings, encoding: options.encoding, labelSummary: batch.summary)
    }

    public static func parseIndex(data: Data, options: SitemapParseOptions) throws -> IndexParseResult {
        let text = try TextDecoder.decode(data, as: options.encoding).text
        return parseIndex(text: text, options: options)
    }

    // MARK: Internal item model

    private final class ParsedItem {
        let position: SourcePosition
        var params: [(name: String, value: String)] = []
        var children: [ParsedItem] = []
        let ordinal: Int

        init(position: SourcePosition, ordinal: Int) {
            self.position = position
            self.ordinal = ordinal
        }
    }

    private final class Frame {
        var items: [ParsedItem] = []
        var activeItem: Bool = false
    }

    private struct ParsedDocument {
        let rootItems: [ParsedItem]
        let items: [ParsedItem] // pre-order, same order labels are decoded in
        let warnings: [NavigationWarning]
    }

    private static func sitemapName(of item: ParsedItem) -> String? {
        for (name, value) in item.params where name == "name" || name == "keyword" {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    // MARK: Scanner

    private enum ObjectKind {
        case none, sitemap, other
    }

    private static let maximumListDepth = 512

    private static func parseItems(text: String, path: String?) -> ParsedDocument {
        let bytes = [UInt8](text.utf8)
        let lineStarts = LineStarts(bytes: bytes)
        let n = bytes.count
        let root = Frame()
        var stack: [Frame] = [root]
        var ignoredULDepth = 0
        var objectKind: ObjectKind = .none
        var warnings: [NavigationWarning] = []
        var ordinal = 0

        func position(at offset: Int) -> SourcePosition {
            lineStarts.position(for: offset)
        }
        func warn(_ code: NavigationWarningCode, _ message: String, at offset: Int) {
            warnings.append(NavigationWarning(code: code, message: message, sourcePosition: position(at: offset), path: path))
        }
        func makeItem(at offset: Int) -> ParsedItem {
            let item = ParsedItem(position: position(at: offset), ordinal: ordinal)
            ordinal += 1
            return item
        }
        func attachPoppedFrame(_ popped: Frame) {
            guard let parent = stack.last else {
                root.items.append(contentsOf: popped.items)
                return
            }
            if let last = parent.items.last {
                last.children.append(contentsOf: popped.items)
            } else {
                // A list without a preceding item: flatten into the parent so entries are not lost.
                parent.items.append(contentsOf: popped.items)
            }
        }

        var i = 0
        while i < n {
            guard bytes[i] == 0x3C else { i += 1; continue } // '<'
            let tagStart = i
            if starts(bytes, at: i, literal: "<!--") {
                if let end = find(bytes, from: i + 4, literal: "-->") { i = end + 3 } else { break }
                continue
            }
            if i + 1 < n, bytes[i + 1] == 0x21 || bytes[i + 1] == 0x3F { // <! or <?
                if let end = find(bytes, from: i + 2, literal: ">") { i = end + 1 } else { break }
                continue
            }
            var isClosing = false
            var cursor = i + 1
            if cursor < n, bytes[cursor] == 0x2F {
                isClosing = true
                cursor += 1
            }
            let nameStart = cursor
            while cursor < n, isASCIIAlpha(bytes[cursor]) { cursor += 1 }
            let tagName = latin1(bytes[nameStart..<cursor]).lowercased()
            let tag = parseTagAttributes(bytes, from: cursor)
            i = tag.end
            guard !tagName.isEmpty else { continue }

            if isClosing {
                switch tagName {
                case "ul":
                    objectKind = .none
                    if ignoredULDepth > 0 {
                        ignoredULDepth -= 1
                    } else if stack.count > 1 {
                        let popped = stack.removeLast()
                        attachPoppedFrame(popped)
                    } else {
                        warn(.strayClosingTag, "Stray </ul> without an open list.", at: tagStart)
                    }
                case "li":
                    objectKind = .none
                    if let frame = stack.last, frame.activeItem { frame.activeItem = false }
                case "object":
                    objectKind = .none
                default:
                    break
                }
                continue
            }

            switch tagName {
            case "ul":
                objectKind = .none
                if stack.count >= maximumListDepth {
                    ignoredULDepth += 1
                    warn(.nestingLimitExceeded, "List nesting exceeds \(maximumListDepth) levels; list ignored.", at: tagStart)
                } else {
                    stack.append(Frame())
                }
            case "li":
                objectKind = .none
                if let frame = stack.last {
                    // Items inside lists deeper than the limit are attached to the deepest allowed
                    // frame so their entries are not lost.
                    let item = makeItem(at: tagStart)
                    frame.items.append(item)
                    frame.activeItem = true
                }
            case "object":
                let type = tag.attributes.first(where: { $0.name == "type" })?.value.lowercased() ?? ""
                if type.contains("site properties") {
                    objectKind = .other
                } else {
                    objectKind = .sitemap
                    // Tolerate a missing <LI>: create an item when the current list has no active one.
                    if let frame = stack.last, !frame.activeItem {
                        let item = makeItem(at: tagStart)
                        frame.items.append(item)
                        frame.activeItem = true
                    }
                }
            case "param":
                let paramName = (tag.attributes.first(where: { $0.name == "name" })?.value ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let paramValue = tag.attributes.first(where: { $0.name == "value" })?.value ?? ""
                if !paramName.isEmpty, objectKind != .other, let frame = stack.last, let item = frame.items.last {
                    item.params.append((paramName, paramValue))
                }
            default:
                break
            }
        }

        // Tolerate omitted </ul> at EOF: close remaining frames.
        while stack.count > 1 {
            let popped = stack.removeLast()
            attachPoppedFrame(popped)
            warnings.append(NavigationWarning(
                code: .unclosedList,
                message: "List not closed before end of resource.",
                sourcePosition: SourcePosition(line: 0, column: 0, utf8Offset: n),
                path: path
            ))
        }

        var preorder: [ParsedItem] = []
        func visit(_ items: [ParsedItem]) {
            for item in items {
                preorder.append(item)
                visit(item.children)
            }
        }
        visit(root.items)
        return ParsedDocument(rootItems: root.items, items: preorder, warnings: warnings)
    }

    // MARK: Tree building

    private static func targets(from params: [(name: String, value: String)]) -> [NavigationTarget] {
        var locals: [String] = []
        var urls: [String] = []
        for (name, value) in params {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if name == "local" {
                if !locals.contains(trimmed) { locals.append(trimmed) }
            } else if name == "url" {
                if !urls.contains(trimmed) { urls.append(trimmed) }
            }
        }
        if !locals.isEmpty {
            return locals.enumerated().map { index, rawLocal in
                let rawURL: String? = index < urls.count ? urls[index] : nil
                return NavigationTarget(
                    rawLocal: rawLocal,
                    local: LegacyEntityRepair.expandEntities(rawLocal),
                    rawURL: rawURL,
                    url: rawURL.map { LegacyEntityRepair.expandEntities($0) }
                )
            }
        }
        // Some sitemaps only carry URL params; keep them usable without applying label repair.
        return urls.map { rawURL in
            let expanded = LegacyEntityRepair.expandEntities(rawURL)
            return NavigationTarget(rawLocal: rawURL, local: expanded, rawURL: rawURL, url: expanded)
        }
    }

    /// Allocates node IDs from line number + per-line sequence + target. Decoded title length
    /// never participates, so changing encoding or translated titles keeps IDs stable.
    private final class IDAllocator {
        private var lineCounters: [Int: Int] = [:]
        private var seen: Set<String> = []

        func id(prefix: String, position: SourcePosition, target: String?) -> String {
            let line = position.line
            let sequence = lineCounters[line, default: 0]
            lineCounters[line] = sequence + 1
            let base = "\(prefix):l\(line):n\(sequence):\(target ?? "-")"
            if seen.insert(base).inserted { return base }
            var suffix = 1
            while true {
                let candidate = "\(base)#\(suffix)"
                if seen.insert(candidate).inserted { return candidate }
                suffix += 1
            }
        }
    }

    private static func buildNodes(
        _ items: [ParsedItem],
        origin: NavigationOrigin,
        idPrefix: String,
        batch: LegacyLabelBatchResult,
        labelIndex: inout Int,
        options: SitemapParseOptions,
        warnings: inout [NavigationWarning],
        ids: IDAllocator
    ) -> [NavigationNode] {
        var nodes: [NavigationNode] = []
        for item in items {
            let rawName = sitemapName(of: item)
            let title: String
            let rawTitle: String
            if rawName != nil {
                let label = batch.labels[labelIndex]
                labelIndex += 1
                title = label.text
                rawTitle = label.raw
            } else {
                title = ""
                rawTitle = ""
                warnings.append(NavigationWarning(
                    code: .missingTitle,
                    message: "Sitemap entry has no Name parameter.",
                    sourcePosition: item.position,
                    path: options.basePath
                ))
            }
            let itemTargets = targets(from: item.params)
            let id = ids.id(prefix: idPrefix, position: item.position, target: itemTargets.first?.local)
            let children = buildNodes(
                item.children,
                origin: origin,
                idPrefix: idPrefix,
                batch: batch,
                labelIndex: &labelIndex,
                options: options,
                warnings: &warnings,
                ids: ids
            )
            if rawName == nil, itemTargets.isEmpty, children.isEmpty { continue }
            if itemTargets.isEmpty, children.isEmpty {
                warnings.append(NavigationWarning(
                    code: .missingTarget,
                    message: "Leaf sitemap entry has no Local or URL target.",
                    sourcePosition: item.position,
                    path: options.basePath
                ))
            }
            nodes.append(NavigationNode(
                id: id,
                title: title,
                rawTitle: rawTitle,
                targets: itemTargets,
                children: children,
                sourcePosition: item.position,
                origin: origin
            ))
        }
        return nodes
    }

    private static func buildIndexEntries(
        _ items: [ParsedItem],
        origin: NavigationOrigin,
        idPrefix: String,
        batch: LegacyLabelBatchResult,
        labelIndex: inout Int,
        options: SitemapParseOptions,
        warnings: inout [NavigationWarning],
        ids: IDAllocator
    ) -> [IndexEntry] {
        var entries: [IndexEntry] = []
        for item in items {
            let rawName = sitemapName(of: item)
            let keyword: String
            let rawKeyword: String
            if rawName != nil {
                let label = batch.labels[labelIndex]
                labelIndex += 1
                keyword = label.text
                rawKeyword = label.raw
            } else {
                keyword = ""
                rawKeyword = ""
            }
            let itemTargets = targets(from: item.params)
            let id = ids.id(prefix: idPrefix, position: item.position, target: itemTargets.first?.local)
            let children = buildIndexEntries(
                item.children,
                origin: origin,
                idPrefix: idPrefix,
                batch: batch,
                labelIndex: &labelIndex,
                options: options,
                warnings: &warnings,
                ids: ids
            )
            if rawName == nil, itemTargets.isEmpty, children.isEmpty { continue }
            if itemTargets.isEmpty, children.isEmpty {
                warnings.append(NavigationWarning(
                    code: .droppedEntry,
                    message: "Index entry has no target and no children; dropped.",
                    sourcePosition: item.position,
                    path: options.basePath
                ))
                continue
            }
            if rawName == nil {
                warnings.append(NavigationWarning(
                    code: .missingTitle,
                    message: "Index entry has no Name/Keyword parameter.",
                    sourcePosition: item.position,
                    path: options.basePath
                ))
            }
            entries.append(IndexEntry(
                id: id,
                keyword: keyword,
                rawKeyword: rawKeyword,
                targets: itemTargets,
                children: children,
                sourcePosition: item.position,
                origin: origin
            ))
        }
        return entries
    }

    // MARK: Low-level HTML scanning

    private struct Tag {
        let attributes: [(name: String, value: String)]
        let end: Int
    }

    /// Parses attributes up to the closing '>' (or end of input). Quoted values may contain '>'.
    /// A missing closing quote falls back to the next '>' or end of input (tolerant).
    private static func parseTagAttributes(_ bytes: [UInt8], from start: Int) -> Tag {
        var attributes: [(name: String, value: String)] = []
        let n = bytes.count
        var i = start
        while i < n {
            while i < n, isSpace(bytes[i]) || bytes[i] == 0x2F { i += 1 }
            guard i < n else { break }
            if bytes[i] == 0x3E {
                i += 1
                break
            }
            let nameStart = i
            while i < n, !isSpace(bytes[i]), bytes[i] != 0x3D, bytes[i] != 0x3E, bytes[i] != 0x2F { i += 1 }
            guard i > nameStart else { i += 1; continue }
            let name = latin1(bytes[nameStart..<i]).lowercased()
            while i < n, isSpace(bytes[i]) { i += 1 }
            var value = ""
            if i < n, bytes[i] == 0x3D {
                i += 1
                while i < n, isSpace(bytes[i]) { i += 1 }
                guard i < n else { break }
                let quote = bytes[i]
                if quote == 0x22 || quote == 0x27 {
                    let valueStart = i + 1
                    if let closing = bytes[valueStart...].firstIndex(of: quote) {
                        value = utf8String(bytes[valueStart..<closing])
                        i = closing + 1
                    } else if let gt = bytes[valueStart...].firstIndex(of: 0x3E) {
                        value = utf8String(bytes[valueStart..<gt])
                        i = gt
                    } else {
                        value = utf8String(bytes[valueStart..<n])
                        i = n
                    }
                } else {
                    let valueStart = i
                    while i < n, !isSpace(bytes[i]), bytes[i] != 0x3E { i += 1 }
                    value = utf8String(bytes[valueStart..<i])
                }
            }
            attributes.append((name, value))
        }
        return Tag(attributes: attributes, end: i)
    }

    private static func isSpace(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x0C
    }

    private static func isASCIIAlpha(_ b: UInt8) -> Bool {
        (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
    }

    private static func latin1(_ slice: ArraySlice<UInt8>) -> String {
        var view = String.UnicodeScalarView()
        view.reserveCapacity(slice.count)
        for b in slice { view.append(Unicode.Scalar(b)) }
        return String(view)
    }

    /// Attribute values are slices of the already-decoded text re-encoded as UTF-8, so they must
    /// be decoded as UTF-8 (not Latin-1) to preserve literal non-ASCII titles and targets.
    private static func utf8String(_ slice: ArraySlice<UInt8>) -> String {
        String(decoding: slice, as: UTF8.self)
    }

    private static func starts(_ bytes: [UInt8], at index: Int, literal: String) -> Bool {
        let lit = Array(literal.utf8)
        guard index >= 0, index + lit.count <= bytes.count else { return false }
        return bytes[index..<(index + lit.count)].elementsEqual(lit)
    }

    private static func find(_ bytes: [UInt8], from start: Int, literal: String) -> Int? {
        let lit = Array(literal.utf8)
        guard !lit.isEmpty, start + lit.count <= bytes.count else { return nil }
        var i = start
        while i + lit.count <= bytes.count {
            if bytes[i..<(i + lit.count)].elementsEqual(lit) { return i }
            i += 1
        }
        return nil
    }
}

/// Maps UTF-8 byte offsets in decoded text to 1-based line and byte-column positions.
struct LineStarts {
    private let starts: [Int]

    init(bytes: [UInt8]) {
        var result = [0]
        for (index, byte) in bytes.enumerated() where byte == 0x0A {
            result.append(index + 1)
        }
        self.starts = result
    }

    func position(for offset: Int) -> SourcePosition {
        var low = 0
        var high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= offset { low = mid } else { high = mid - 1 }
        }
        return SourcePosition(line: low + 1, column: offset - starts[low] + 1, utf8Offset: offset)
    }
}
