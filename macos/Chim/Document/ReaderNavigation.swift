import Foundation

/// Contents tree, keyword index and home target for one encoding selection.
struct NavigationSnapshot: Sendable {
    let contents: [ReaderNode]
    let indexEntries: [ReaderIndexEntry]
    let isFallback: Bool
    /// Every concrete encoding that decoded navigation labels in this snapshot.
    let navigationEncodings: Set<TextEncodingID>
    /// Declared default topic, or the first working linked topic, or the first readable article.
    let homeTarget: String?
    /// First contents label for each canonical target path.
    let treeTitlesByTarget: [String: String]
    let parentByNodeID: [ReaderNodeID: ReaderNodeID]
    let allNodeIDs: Set<ReaderNodeID>

    func nodeID(forTarget target: String) -> ReaderNodeID? {
        ReaderNavigation.nodeID(forTarget: target, in: contents)
    }

    func ancestorIDs(of nodeID: ReaderNodeID) -> [ReaderNodeID] {
        var result: [ReaderNodeID] = []
        var current = parentByNodeID[nodeID]
        var guardCount = 0
        while let parent = current, guardCount < 100_000 {
            result.append(parent)
            current = parentByNodeID[parent]
            guardCount += 1
        }
        return result
    }
}

/// Builds the reader-facing tree, index and home target from raw archive resources.
///
/// All encoding decisions, legacy label repair and sitemap parsing are delegated to the
/// Encoding module. This type only maps parser output to stable reader nodes and adds
/// the binary-table and article-list fallbacks required by the specification.
enum ReaderNavigation {
    // MARK: Metadata strings

    /// Decodes a `/#SYSTEM` payload (default topic, sitemap, index, title) using the
    /// manual Document selection when present, otherwise document detection.
    static func decodedMetadataString(
        metadata: CHMArchiveMetadata,
        code: UInt16,
        detector: TextEncodingDetector?,
        documentEncoding: TextEncodingID
    ) -> String? {
        guard let payload = metadata.rawPayload(forCode: code) else { return nil }
        var end = payload.count
        while end > 0, payload[payload.startIndex + end - 1] == 0 { end -= 1 }
        guard end > 0 else { return nil }
        let bytes = Data(payload.prefix(end))
        let concrete: TextEncodingID
        if documentEncoding != .automatic {
            concrete = documentEncoding
        } else if let detector {
            concrete = detector.detectArticle(data: bytes, path: "/#SYSTEM", override: .automatic).encoding
        } else {
            concrete = .utf8
        }
        let decoded = (try? TextDecoder.decodeString(bytes, as: concrete))
            ?? String(decoding: bytes, as: UTF8.self)
        let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: Snapshot

    static func buildSnapshot(
        archive: CHMArchive,
        detector: TextEncodingDetector,
        resolver: CHMURLResolver,
        metadata: CHMArchiveMetadata,
        decodedDefaultTopic: String?,
        decodedSitemapPath: String?,
        decodedIndexPath: String?,
        documentEncoding: TextEncodingID,
        navigationEncoding: TextEncodingID,
        normalMembers: [CHMArchiveMember]
    ) async -> NavigationSnapshot {
        let effectiveNavigation = EncodingSelectionPolicy.effectiveNavigationSelection(
            navigation: navigationEncoding, document: documentEncoding)
        let repairMode: LegacyRepairMode = effectiveNavigation == .automatic ? .automatic : .manual
        let localeEncoding = localeEncoding(from: metadata)
        let topicTitles = decodedTopicTitles(from: detector, documentEncoding: documentEncoding)
        let evidence = LegacyRepairEvidence(localeEncoding: localeEncoding, topicTitles: topicTitles)

        let htmlMembers = normalMembers
            .filter { !$0.isDirectory && ArchivePath.isPageLike($0.path) }
            .sorted { ArchivePath.stableOrder($0.path, $1.path) }

        let sitemapRaw = await readSitemapLike(
            decodedPath: decodedSitemapPath, archive: archive, resolver: resolver)
        let indexRaw = await readSitemapLike(
            decodedPath: decodedIndexPath, archive: archive, resolver: resolver)

        var navSamples: [EncodingSample] = []
        if let sitemapRaw, let decodedSitemapPath {
            navSamples.append(EncodingSample(path: decodedSitemapPath, data: sitemapRaw, kind: .sitemap))
        }
        if let indexRaw, let decodedIndexPath {
            navSamples.append(EncodingSample(path: decodedIndexPath, data: indexRaw, kind: .index))
        }
        let navigationFallback = detector.detectNavigation(
            samples: navSamples,
            navigationSelection: navigationEncoding,
            documentSelection: documentEncoding
        )

        var encodingsUsed = Set<TextEncodingID>()
        var parsedNodes: [NavigationNode] = []
        var didBuildContents = false
        var isFallback = false

        // 1. Preferred: usable text sitemap.
        if let sitemapRaw, let decodedSitemapPath {
            let detection = detector.detectNavigationResource(
                data: sitemapRaw,
                path: decodedSitemapPath,
                kind: .sitemap,
                navigationSelection: navigationEncoding,
                documentSelection: documentEncoding,
                navigationFallback: navigationFallback
            )
            let options = SitemapParseOptions(
                encoding: detection.encoding,
                mode: repairMode,
                evidence: evidence,
                basePath: decodedSitemapPath
            )
            if let text = try? TextDecoder.decodeString(sitemapRaw, as: detection.encoding) {
                let parsed = HTMLHelpSitemapParser.parseContents(text: text, options: options)
                if parsed.isUsable {
                    parsedNodes = parsed.nodes
                    encodingsUsed.insert(parsed.encoding)
                    didBuildContents = true
                }
            }
        }

        // 2. Binary contents tables (#TOCIDX/#TOPICS/#STRINGS/#URLTBL/#URLSTR).
        if !didBuildContents, let binary = await readBinaryResources(archive: archive), binary.isUsable {
            let detection = detector.detectNavigation(
                samples: binary.detectionSamples,
                navigationSelection: navigationEncoding,
                documentSelection: documentEncoding
            )
            let options = SitemapParseOptions(
                encoding: detection.encoding,
                mode: repairMode,
                evidence: evidence,
                basePath: "/#TOCIDX"
            )
            let resources = binary.resources
            var parsed = BinaryNavigationParser.parseContents(resources: resources, options: options)
            if !parsed.isUsable {
                parsed = BinaryNavigationParser.parseTopicList(resources: resources, options: options)
            }
            if parsed.isUsable {
                parsedNodes = parsed.nodes
                encodingsUsed.insert(parsed.encoding)
                didBuildContents = true
            }
        }

        // 3. Fallback: list readable articles with decoded titles or paths.
        var fallbackContents: [ReaderNode] = []
        if !didBuildContents {
            isFallback = true
            var built: [ReaderNode] = []
            built.reserveCapacity(htmlMembers.count)
            for (index, member) in htmlMembers.enumerated() {
                if Task.isCancelled { break }
                let title: String
                if let raw = try? await archive.read(member.path) {
                    let detection = detector.detectArticle(
                        data: raw, path: member.path, override: documentEncoding)
                    encodingsUsed.insert(detection.encoding)
                    if let transcoded = try? HTMLTranscoder.transcodeHTML(raw, detection: detection),
                       let pageTitle = HTMLTextExtraction.documentTitle(from: transcoded.text) {
                        title = pageTitle
                    } else {
                        // Fallback listings label a page by its <title> or its path only.
                        title = member.path
                    }
                } else {
                    title = member.path
                }
                built.append(ReaderNode(
                    id: "list:\(index):\(member.path)",
                    title: title,
                    target: member.path,
                    fragment: nil,
                    children: []
                ))
            }
            fallbackContents = built
        }

        let contents: [ReaderNode]
        if didBuildContents {
            contents = parsedNodes.map { convert($0, resolver: resolver) }
        } else {
            contents = fallbackContents
        }

        // Keyword index: only a usable HHK index is shown.
        var indexEntries: [ReaderIndexEntry] = []
        if let indexRaw, let decodedIndexPath {
            let detection = detector.detectNavigationResource(
                data: indexRaw,
                path: decodedIndexPath,
                kind: .index,
                navigationSelection: navigationEncoding,
                documentSelection: documentEncoding,
                navigationFallback: navigationFallback
            )
            let options = SitemapParseOptions(
                encoding: detection.encoding,
                mode: repairMode,
                evidence: evidence,
                basePath: decodedIndexPath
            )
            if let text = try? TextDecoder.decodeString(indexRaw, as: detection.encoding) {
                let parsed = HTMLHelpSitemapParser.parseIndex(text: text, options: options)
                if parsed.hasUsableIndex {
                    encodingsUsed.insert(parsed.encoding)
                    indexEntries = convertIndex(parsed.entries, resolver: resolver)
                }
            }
        }

        let flattened = contents.flatMap(\.flattened)
        var parentByNodeID: [ReaderNodeID: ReaderNodeID] = [:]
        var allNodeIDs = Set<ReaderNodeID>()
        var titlesByTarget: [String: String] = [:]
        func visit(_ nodes: [ReaderNode], parent: ReaderNodeID?) {
            for node in nodes {
                allNodeIDs.insert(node.id)
                if let parent { parentByNodeID[node.id] = parent }
                if let target = node.target {
                    let path = ArchivePath.normalize(target)?.path ?? target
                    if titlesByTarget[path] == nil { titlesByTarget[path] = node.title }
                }
                visit(node.children, parent: node.id)
            }
        }
        visit(contents, parent: nil)
        _ = flattened

        // Home: declared default topic, else first working linked topic, else first article.
        var homeTarget: String?
        if let decodedDefaultTopic, let candidate = memberPath(for: decodedDefaultTopic, resolver: resolver),
           let member = normalMembers.first(where: { $0.path == candidate }),
           !member.isDirectory, ArchivePath.isPageLike(member.path) {
            homeTarget = member.path
        }
        if homeTarget == nil {
            let linkedTargets = flattened.compactMap(\.target)
            for raw in linkedTargets {
                guard let candidate = memberPath(for: raw, resolver: resolver),
                      let member = normalMembers.first(where: { $0.path == candidate }),
                      !member.isDirectory, ArchivePath.isPageLike(member.path) else { continue }
                homeTarget = member.path
                break
            }
        }
        if homeTarget == nil {
            homeTarget = htmlMembers.first?.path
        }

        return NavigationSnapshot(
            contents: contents,
            indexEntries: indexEntries,
            isFallback: isFallback,
            navigationEncodings: encodingsUsed,
            homeTarget: homeTarget,
            treeTitlesByTarget: titlesByTarget,
            parentByNodeID: parentByNodeID,
            allNodeIDs: allNodeIDs
        )
    }

    // MARK: Tree mapping

    static func nodeID(forTarget target: String, in contents: [ReaderNode]) -> ReaderNodeID? {
        guard let wanted = ArchivePath.normalize(target)?.path else { return nil }
        func search(_ nodes: [ReaderNode]) -> ReaderNodeID? {
            for node in nodes {
                if let nodeTarget = node.target,
                   let path = ArchivePath.normalize(nodeTarget)?.path,
                   path == wanted {
                    return node.id
                }
                if let found = search(node.children) { return found }
            }
            return nil
        }
        return search(contents)
    }

    private static func convert(_ node: NavigationNode, resolver: CHMURLResolver) -> ReaderNode {
        let id = "\(node.origin.rawValue):\(node.id)"
        var target: String?
        var fragment: String?
        if let primary = node.targets.first {
            let mapped = mapTarget(primary.local, resolver: resolver)
            target = mapped.target
            fragment = mapped.fragment
        }
        return ReaderNode(
            id: id,
            title: node.title,
            target: target,
            fragment: fragment,
            children: node.children.map { convert($0, resolver: resolver) }
        )
    }

    private static func convertIndex(_ entries: [IndexEntry], resolver: CHMURLResolver) -> [ReaderIndexEntry] {
        var result: [ReaderIndexEntry] = []
        for entry in entries {
            for (targetIndex, target) in entry.targets.enumerated() {
                let mapped = mapTarget(target.local, resolver: resolver)
                guard let path = mapped.target else { continue }
                let combined: String
                if let fragment = mapped.fragment, !fragment.isEmpty {
                    combined = "\(path)#\(fragment)"
                } else {
                    combined = path
                }
                result.append(ReaderIndexEntry(
                    id: "\(entry.origin.rawValue):\(entry.id):\(targetIndex)",
                    keyword: entry.keyword,
                    target: combined,
                    title: entry.keyword
                ))
            }
            result.append(contentsOf: convertIndex(entry.children, resolver: resolver))
        }
        return result
    }

    /// Maps a parser Local value to a navigable archive target.
    ///
    /// Existing members and well-formed missing paths become canonical archive paths;
    /// links the resolver blocks (traversal, other books, unsupported schemes) keep the
    /// raw Local so navigating them reports a blocked-link error instead of a fake page.
    static func mapTarget(_ rawLocal: String, resolver: CHMURLResolver) -> (target: String?, fragment: String?) {
        switch resolver.resolve(href: rawLocal, from: "/") {
        case .member(let reference):
            return (reference.member, reference.fragment)
        case .blocked(.memberNotFound(let candidate)):
            return (candidate, ArchivePath.fragment(of: rawLocal))
        case .blocked(.ambiguousMember(let candidate, _)):
            return (candidate, ArchivePath.fragment(of: rawLocal))
        case .external:
            return (rawLocal, nil)
        case .blocked:
            return (rawLocal, ArchivePath.fragment(of: rawLocal))
        }
    }

    // MARK: Raw resource helpers

    private static func localeEncoding(from metadata: CHMArchiveMetadata) -> TextEncodingID? {
        if let system = metadata.systemLocaleID, let mapped = TextEncodingDetector.encodingForWindowsLanguageID(UInt32(system)) {
            return mapped
        }
        if let archive = metadata.archiveLocaleID, let mapped = TextEncodingDetector.encodingForWindowsLanguageID(UInt32(archive)) {
            return mapped
        }
        return nil
    }

    private static func decodedTopicTitles(
        from detector: TextEncodingDetector,
        documentEncoding: TextEncodingID
    ) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for sample in detector.samples {
            let detection = detector.detectArticle(
                data: sample.data, path: sample.path, override: documentEncoding)
            guard let text = try? TextDecoder.decodeString(sample.data, as: detection.encoding) else { continue }
            for candidate in [
                HTMLTextExtraction.documentTitle(from: text),
                HTMLTextExtraction.firstHeading(from: text),
            ] {
                if let candidate, !candidate.isEmpty, seen.insert(candidate).inserted {
                    result.append(candidate)
                }
            }
        }
        return result
    }

    private static func memberPath(for raw: String, resolver: CHMURLResolver) -> String? {
        switch resolver.resolve(href: raw, from: "/") {
        case .member(let reference): return reference.member
        default: return ArchivePath.normalize(raw)?.path
        }
    }

    private static func readSitemapLike(
        decodedPath: String?,
        archive: CHMArchive,
        resolver: CHMURLResolver
    ) async -> Data? {
        guard let decodedPath, !decodedPath.isEmpty else { return nil }
        guard let path = memberPath(for: decodedPath, resolver: resolver) else { return nil }
        return try? await archive.read(path)
    }

    private struct BinaryResources {
        let resources: BinaryNavigationResources
        let detectionSamples: [EncodingSample]
        let isUsable: Bool
    }

    private static func readBinaryResources(archive: CHMArchive) async -> BinaryResources? {
        async let tocIndex = try? archive.read("/#TOCIDX")
        async let topics = try? archive.read("/#TOPICS")
        async let strings = try? archive.read("/#STRINGS")
        async let urlTable = try? archive.read("/#URLTBL")
        async let urlStrings = try? archive.read("/#URLSTR")
        guard let topics = await topics, let strings = await strings,
              let urlTable = await urlTable, let urlStrings = await urlStrings else {
            return nil
        }
        let toc = await tocIndex
        let resources = BinaryNavigationResources(
            tocIndex: toc,
            topics: topics,
            strings: strings,
            urlTable: urlTable,
            urlStrings: urlStrings
        )
        let samples = [EncodingSample(path: "/#STRINGS", data: strings, kind: .other)]
        return BinaryResources(resources: resources, detectionSamples: samples, isUsable: true)
    }
}
