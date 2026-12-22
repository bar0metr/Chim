import Foundation

// MARK: - Inputs

public enum EncodingSampleKind: String, Sendable, Codable, Equatable {
    case htmlTopic
    case sitemap
    case index
    case css
    case metadata
    case other
}

/// Raw bytes of one resource plus the info the detector needs to weigh evidence.
public struct EncodingSample: Sendable, Equatable {
    public let path: String
    public let data: Data
    public let kind: EncodingSampleKind

    public init(path: String, data: Data, kind: EncodingSampleKind = .htmlTopic) {
        self.path = path
        self.data = data
        self.kind = kind
    }
}

/// Book-level hints parsed from /#SYSTEM and archive metadata by the caller.
public struct EncodingHints: Sendable, Equatable {
    /// /#SYSTEM code 4 LCID, e.g. 0x0419 for Russian.
    public var systemLocale: UInt32?
    /// Optional archive language field when the reader exposes one.
    public var archiveLanguageID: UInt32?
    public var defaultTopicPath: String?
    public var sitemapPath: String?
    public var indexPath: String?

    public init(
        systemLocale: UInt32? = nil,
        archiveLanguageID: UInt32? = nil,
        defaultTopicPath: String? = nil,
        sitemapPath: String? = nil,
        indexPath: String? = nil
    ) {
        self.systemLocale = systemLocale
        self.archiveLanguageID = archiveLanguageID
        self.defaultTopicPath = defaultTopicPath
        self.sitemapPath = sitemapPath
        self.indexPath = indexPath
    }
}

// MARK: - Results

public enum EncodingDetectionSource: String, Sendable, Codable, Equatable {
    /// The caller passed a manual selection for this control.
    case manualSelection
    /// Navigation control is Automatic and inherits a manual Document choice.
    case inheritedManualDocument
    /// A valid UTF-8/UTF-16 byte order mark.
    case byteOrderMark
    /// A supported in-band HTML/XML declaration that survived validation.
    case inBandDeclaration
    /// A declaration was rejected as corrupted and another supported encoding was chosen.
    case inBandDeclarationReconsidered
    /// Strict non-ASCII UTF-8 without a declaration.
    case strictUTF8
    /// Consistent majority of per-resource declarations.
    case pageDeclarationMajority
    /// Mapped Windows language ID (LCID/LANGID), e.g. 0x0419 -> Windows-1251.
    case windowsLanguageID
    /// Deterministic candidate scoring (controls, mojibake, script/case coherence).
    case contentScoring
    /// No own evidence: used the effective document encoding as a hint.
    case inheritedDocumentHint
    /// Final fallback, only after all other evidence was absent.
    case windows1252Fallback
}

public enum EncodingConfidence: String, Sendable, Codable, Equatable, Comparable {
    case low
    case medium
    case high
    case certain

    private var rank: Int {
        switch self {
        case .low: return 0
        case .medium: return 1
        case .high: return 2
        case .certain: return 3
        }
    }

    public static func < (lhs: EncodingConfidence, rhs: EncodingConfidence) -> Bool {
        lhs.rank < rhs.rank
    }
}

/// Observable decision for one control/resource. `encoding` is always concrete.
public struct EncodingDetectionResult: Sendable, Equatable {
    /// The concrete encoding selected. Never `.automatic`.
    public let encoding: TextEncodingID
    public let source: EncodingDetectionSource
    public let confidence: EncodingConfidence
    /// Raw declaration label that drove the decision, when the decision came from a declaration.
    public let declaredLabel: String?
    /// The requested control value at the time of the decision (`.automatic` or the manual choice).
    public let selection: TextEncodingID
    /// Document/navigation hint that contributed to the decision, when any.
    public let hintEncoding: TextEncodingID?
    /// True when conflicting declarations or mojibake reconsideration were evaluated.
    public let reviewedDeclarations: Bool

    public init(
        encoding: TextEncodingID,
        source: EncodingDetectionSource,
        confidence: EncodingConfidence,
        declaredLabel: String? = nil,
        selection: TextEncodingID = .automatic,
        hintEncoding: TextEncodingID? = nil,
        reviewedDeclarations: Bool = false
    ) {
        self.encoding = encoding
        self.source = source
        self.confidence = confidence
        self.declaredLabel = declaredLabel
        self.selection = selection
        self.hintEncoding = hintEncoding
        self.reviewedDeclarations = reviewedDeclarations
    }

    public var isManualOverride: Bool {
        source == .manualSelection || source == .inheritedManualDocument
    }

    public var isFallback: Bool { source == .windows1252Fallback }
}

// MARK: - Detector

/// Detects a concrete encoding from raw resource bytes.
///
/// Detection pipeline: BOM -> validated in-band declaration (with conflict/mojibake
/// reconsideration) -> strict non-ASCII UTF-8 -> consistent declaration majority -> mapped
/// Windows language ID -> deterministic candidate scoring -> Windows-1252 fallback.
/// ASCII alone is never counted as charset evidence. A manual selection is returned as-is.
public struct TextEncodingDetector: Sendable {
    public let hints: EncodingHints
    public let samples: [EncodingSample]
    private let evidence: BookEvidence

    /// Builds book evidence from the home page and sampled topics. The first sample is treated
    /// as the primary (home) resource; pass an empty array when only hints are known.
    public init(samples: [EncodingSample], hints: EncodingHints = EncodingHints()) {
        self.hints = hints
        self.samples = samples
        self.evidence = BookEvidence(samples: samples, hints: hints)
    }

    /// Automatic book-level (document metadata) detection with no samples.
    public init(hints: EncodingHints) {
        self.init(samples: [], hints: hints)
    }

    /// The effective document encoding when the Document control is Automatic.
    public var automaticDocumentDetection: EncodingDetectionResult {
        detectDocument(override: .automatic)
    }

    // MARK: Document / book level

    /// Resolves the Document control. With a manual `override` the override always wins.
    public func detectDocument(override: TextEncodingID = .automatic) -> EncodingDetectionResult {
        if override != .automatic {
            return EncodingDetectionResult(
                encoding: override,
                source: .manualSelection,
                confidence: .certain,
                selection: override
            )
        }
        guard let primary = samples.first else {
            if let locale = evidence.localeEncoding {
                return makeResult(locale, source: .windowsLanguageID, confidence: .medium)
            }
            return makeResult(.windows1252, source: .windows1252Fallback, confidence: .low)
        }
        let supporting = evidence.supportingEncodings(excluding: 0)
        if let own = automaticOwnEvidence(
            data: primary.data,
            supporting: supporting,
            reviewed: HTMLCharsetSniffer.declarations(in: primary.data).count > 1
        ) {
            return own
        }

        // No decisive evidence in the primary resource: combine evidence from all samples.
        if evidence.allNonASCIISamplesAreValidUTF8 {
            return makeResult(.utf8, source: .strictUTF8, confidence: .high)
        }
        if let majority = evidence.majorityEncoding {
            return makeResult(
                majority,
                source: .pageDeclarationMajority,
                confidence: evidence.majorityUnanimous ? .high : .medium,
                reviewed: evidence.anyDeclarationReconsidered
            )
        }
        if let locale = evidence.localeEncoding {
            return makeResult(locale, source: .windowsLanguageID, confidence: .medium)
        }
        let scored = TextQualityScoring.scoreCandidates(samples: samples.map(\.data), hint: nil, hintBonus: 0)
        if let best = scored.best, let chosen = acceptScored(best: best, fallback: scored.fallback) {
            return makeResult(chosen, source: .contentScoring, confidence: confidenceFor(best: best, fallback: scored.fallback))
        }
        return makeResult(.windows1252, source: .windows1252Fallback, confidence: .low)
    }

    // MARK: Articles

    /// Resolves one article. Pass the Document control value as `override`; a manual choice is
    /// honored without consulting detection. Automatic mode evaluates this article's own
    /// evidence first, then book evidence (majority, locale, scoring with document hint).
    public func detectArticle(data: Data, path: String? = nil, override: TextEncodingID = .automatic) -> EncodingDetectionResult {
        if override != .automatic {
            return EncodingDetectionResult(
                encoding: override,
                source: .manualSelection,
                confidence: .certain,
                selection: override
            )
        }
        let documentHint = evidence.bookDetection(builtWith: self)
        let supporting = evidence.supportingEncodings(excluding: nil).union([documentHint.encoding, .utf8])
        if let own = automaticOwnEvidence(
            data: data,
            supporting: supporting,
            reviewed: HTMLCharsetSniffer.declarations(in: data).count > 1
        ) {
            return own
        }
        if !TextDecoder.containsNonASCII(data) {
            // Pure ASCII: no charset evidence. Inherit an ASCII-compatible document hint.
            if documentHint.encoding.isASCIICompatible {
                return makeResult(documentHint.encoding, source: .inheritedDocumentHint, confidence: .low, hint: documentHint.encoding)
            }
            if let locale = evidence.localeEncoding, locale.isASCIICompatible {
                return makeResult(locale, source: .windowsLanguageID, confidence: .medium)
            }
            return makeResult(.windows1252, source: .windows1252Fallback, confidence: .low)
        }
        if let majority = evidence.majorityEncoding {
            return makeResult(
                majority,
                source: .pageDeclarationMajority,
                confidence: evidence.majorityUnanimous ? .high : .medium,
                reviewed: evidence.anyDeclarationReconsidered
            )
        }
        if let locale = evidence.localeEncoding {
            return makeResult(locale, source: .windowsLanguageID, confidence: .medium)
        }
        let scored = TextQualityScoring.scoreCandidates(samples: [data], hint: documentHint.encoding, hintBonus: 0.75)
        if let best = scored.best, let chosen = acceptScored(best: best, fallback: scored.fallback) {
            return makeResult(
                chosen,
                source: .contentScoring,
                confidence: confidenceFor(best: best, fallback: scored.fallback),
                hint: scored.hintApplied ? documentHint.encoding : nil
            )
        }
        return makeResult(.windows1252, source: .windows1252Fallback, confidence: .low)
    }

    // MARK: Navigation

    /// Resolves the Contents & Index control. Manual navigation wins, then a manual Document
    /// choice is inherited; with both Automatic the navigation resources are detected
    /// independently using their own evidence and the detected document encoding as a hint.
    public func detectNavigation(
        samples navigationSamples: [EncodingSample],
        navigationSelection: TextEncodingID = .automatic,
        documentSelection: TextEncodingID = .automatic
    ) -> EncodingDetectionResult {
        if navigationSelection != .automatic {
            return EncodingDetectionResult(
                encoding: navigationSelection,
                source: .manualSelection,
                confidence: .certain,
                selection: navigationSelection,
                hintEncoding: documentSelection != .automatic ? documentSelection : nil
            )
        }
        if documentSelection != .automatic {
            return EncodingDetectionResult(
                encoding: documentSelection,
                source: .inheritedManualDocument,
                confidence: .certain,
                selection: .automatic,
                hintEncoding: documentSelection
            )
        }
        // Both controls Automatic: independent navigation detection.
        let documentHint = automaticDocumentDetection.encoding
        guard !navigationSamples.isEmpty else {
            if documentHint.isASCIICompatible {
                return makeResult(documentHint, source: .inheritedDocumentHint, confidence: .low, hint: documentHint)
            }
            return makeResult(.windows1252, source: .windows1252Fallback, confidence: .low)
        }
        let navEvidence = BookEvidence(samples: navigationSamples, hints: hints)
        let primary = navigationSamples[0]
        var supporting = navEvidence.supportingEncodings(excluding: 0)
        supporting.insert(documentHint)
        supporting.insert(.utf8)
        if let own = automaticOwnEvidence(
            data: primary.data,
            supporting: supporting,
            reviewed: HTMLCharsetSniffer.declarations(in: primary.data).count > 1
        ) {
            return own
        }
        if navEvidence.allNonASCIISamplesAreValidUTF8 {
            return makeResult(.utf8, source: .strictUTF8, confidence: .high)
        }
        if let majority = navEvidence.majorityEncoding {
            return makeResult(
                majority,
                source: .pageDeclarationMajority,
                confidence: navEvidence.majorityUnanimous ? .high : .medium,
                reviewed: navEvidence.anyDeclarationReconsidered
            )
        }
        if !navEvidence.anyNonASCII {
            // ASCII-only navigation resources carry no byte-level charset evidence. HTML Help
            // sitemaps, however, store legacy CP1251 labels as ASCII HTML entities. When the
            // document pages themselves are UTF-8 (common for modern CHMs) inheriting the
            // document hint would leave those labels as Latin-1 mojibake. The mapped Windows
            // language ID plus repeated eligible legacy-entity improvement is independent
            // evidence for the locale code page, so prefer it over a different ASCII hint.
            if let locale = navEvidence.localeEncoding, locale.isASCIICompatible, locale != documentHint,
               hasRepeatedLegacyEntityEvidence(samples: navigationSamples, encoding: locale) {
                return makeResult(locale, source: .windowsLanguageID, confidence: .medium, hint: nil, reviewed: false)
            }
            // Otherwise ASCII-only nav resources carry no charset evidence: inherit the document hint.
            if documentHint.isASCIICompatible {
                return makeResult(documentHint, source: .inheritedDocumentHint, confidence: .low, hint: documentHint)
            }
        }
        if let locale = navEvidence.localeEncoding {
            return makeResult(locale, source: .windowsLanguageID, confidence: .medium)
        }
        let scored = TextQualityScoring.scoreCandidates(
            samples: navigationSamples.map(\.data),
            hint: documentHint,
            hintBonus: 0.75
        )
        if let best = scored.best, let chosen = acceptScored(best: best, fallback: scored.fallback) {
            return makeResult(
                chosen,
                source: .contentScoring,
                confidence: confidenceFor(best: best, fallback: scored.fallback),
                hint: scored.hintApplied ? documentHint : nil,
                reviewed: navEvidence.anyDeclarationReconsidered
            )
        }
        return makeResult(.windows1252, source: .windows1252Fallback, confidence: .low)
    }

    /// Per-resource navigation decision for a sitemap or index file when both controls are
    /// Automatic: own evidence wins, otherwise the navigation-level fallback/document hint.
    public func detectNavigationResource(
        data: Data,
        path: String? = nil,
        kind: EncodingSampleKind = .sitemap,
        navigationSelection: TextEncodingID = .automatic,
        documentSelection: TextEncodingID = .automatic,
        navigationFallback: EncodingDetectionResult? = nil
    ) -> EncodingDetectionResult {
        if navigationSelection != .automatic {
            return EncodingDetectionResult(
                encoding: navigationSelection,
                source: .manualSelection,
                confidence: .certain,
                selection: navigationSelection,
                hintEncoding: documentSelection != .automatic ? documentSelection : nil
            )
        }
        if documentSelection != .automatic {
            return EncodingDetectionResult(
                encoding: documentSelection,
                source: .inheritedManualDocument,
                confidence: .certain,
                selection: .automatic,
                hintEncoding: documentSelection
            )
        }
        let documentHint = automaticDocumentDetection.encoding
        var supporting = evidence.supportingEncodings(excluding: nil)
        supporting.insert(documentHint)
        supporting.insert(.utf8)
        if let own = automaticOwnEvidence(
            data: data,
            supporting: supporting,
            reviewed: HTMLCharsetSniffer.declarations(in: data).count > 1
        ) {
            return own
        }
        if let fallback = navigationFallback {
            return makeResult(fallback.encoding, source: .inheritedDocumentHint, confidence: .low, hint: fallback.encoding)
        }
        return detectNavigation(
            samples: [EncodingSample(path: path ?? "", data: data, kind: kind)],
            navigationSelection: navigationSelection,
            documentSelection: documentSelection
        )
    }

    // MARK: Windows language ID

    /// Maps a Windows LCID/LANGID (or an archive language field holding one) to the code page
    /// Windows uses for that language. Russian 0x0419 -> Windows-1251. Unknown languages -> nil.
    public static func encodingForWindowsLanguageID(_ lcid: UInt32) -> TextEncodingID? {
        let value = lcid & 0xFFFF
        guard value != 0 else { return nil }
        let primary = value & 0x3FF
        let sublanguage = (value >> 10) & 0x3F
        switch primary {
        case 0x01: return .windows1256 // Arabic
        case 0x02: return .windows1251 // Bulgarian
        case 0x03, 0x06, 0x07, 0x09, 0x0A, 0x0B, 0x0C, 0x0F, 0x10, 0x13, 0x14, 0x16, 0x1D,
             0x21, 0x36, 0x3E, 0x41, 0x56:
            return .windows1252 // Western European languages
        case 0x04: // Chinese: distinguish Traditional (Taiwan/Hong Kong/Macao) from Simplified
            switch sublanguage {
            case 0x01, 0x03, 0x05: return .big5
            default: return .gb18030
            }
        case 0x05, 0x0E, 0x15, 0x18, 0x1B, 0x1C, 0x24:
            return .windows1250 // Czech, Hungarian, Polish, Romanian, Slovak, Albanian, Slovenian
        case 0x08: return .windows1253 // Greek
        case 0x0D: return .windows1255 // Hebrew
        case 0x11: return .shiftJIS // Japanese
        case 0x12: return .eucKR // Korean
        case 0x19, 0x22, 0x23, 0x28, 0x2F, 0x3F, 0x40, 0x44, 0x50, 0x6D:
            return .windows1251 // Russian, Ukrainian, Belarusian, Tajik, Kazakh, Kyrgyz, Tatar, Mongolian, Macedonian...
        case 0x1A: // Serbian: even sublanguage ids are Latin, odd are Cyrillic
            return sublanguage % 2 == 0 ? .windows1250 : .windows1251
        case 0x1F: return .windows1254 // Turkish
        case 0x25, 0x26, 0x27: return .windows1257 // Estonian, Latvian, Lithuanian
        case 0x29: return .windows1256 // Persian (Arabic code page)
        case 0x2A: return .windows1258 // Vietnamese
        default: return nil
        }
    }

    private var localeEncoding: TextEncodingID? {
        if let locale = hints.systemLocale, let e = Self.encodingForWindowsLanguageID(locale) { return e }
        if let archive = hints.archiveLanguageID, let e = Self.encodingForWindowsLanguageID(archive) { return e }
        return nil
    }

    /// True when pure-ASCII navigation resources contain at least two eligible HTML Help legacy
    /// entity runs under `encoding` (the "repeated improvement across labels" corroboration).
    /// Uses the same eligibility rules as `LegacyEntityRepair` in manual mode purely to count
    /// runs; no decoded text is surfaced from here.
    private func hasRepeatedLegacyEntityEvidence(samples: [EncodingSample], encoding: TextEncodingID) -> Bool {
        var repairedRuns = 0
        for sample in samples where !sample.data.isEmpty {
            guard !TextDecoder.containsNonASCII(sample.data) else { continue }
            let ascii = String(decoding: sample.data, as: UTF8.self)
            let probe = LegacyEntityRepair.decodeLabel(ascii, encoding: encoding, mode: .manual)
            repairedRuns += probe.repairedRunCount
            if repairedRuns >= 2 { return true }
        }
        return false
    }

    // MARK: Decision helpers

    private func makeResult(
        _ encoding: TextEncodingID,
        source: EncodingDetectionSource,
        confidence: EncodingConfidence,
        declaredLabel: String? = nil,
        hint: TextEncodingID? = nil,
        reviewed: Bool = false
    ) -> EncodingDetectionResult {
        EncodingDetectionResult(
            encoding: encoding,
            source: source,
            confidence: confidence,
            declaredLabel: declaredLabel,
            selection: .automatic,
            hintEncoding: hint,
            reviewedDeclarations: reviewed
        )
    }

    /// Evidence that belongs to the resource itself: BOM, in-band declaration, strict UTF-8.
    /// Returns nil when the resource has no decisive own evidence.
    private func automaticOwnEvidence(
        data: Data,
        supporting: Set<TextEncodingID>,
        reviewed: Bool
    ) -> EncodingDetectionResult? {
        if let bom = TextDecoder.detectBOM(data), let decoded = try? TextDecoder.decode(data, as: bom.encoding) {
            _ = decoded
            return makeResult(bom.encoding, source: .byteOrderMark, confidence: .certain)
        }
        let declarations = HTMLCharsetSniffer.declarations(in: data)
        let supported = declarations.filter { $0.resolvedEncoding != nil }
        if !supported.isEmpty {
            var extendedSupport = supporting
            for declaration in supported {
                if let e = declaration.resolvedEncoding { extendedSupport.insert(e) }
            }
            for declaration in supported {
                guard let raw = declaration.resolvedEncoding else { continue }
                guard (try? TextDecoder.decode(data, as: raw)) != nil else { continue } // malformed -> reject candidate
                let resolution = resolveDeclaration(data: data, raw: raw, supporting: extendedSupport)
                let encoding = resolution.encoding
                let source: EncodingDetectionSource = resolution.reconsidered ? .inBandDeclarationReconsidered : .inBandDeclaration
                let confidence: EncodingConfidence = resolution.reconsidered ? .medium : .high
                return makeResult(
                    encoding,
                    source: source,
                    confidence: confidence,
                    declaredLabel: declaration.rawLabel,
                    reviewed: reviewed || resolution.reconsidered
                )
            }
        }
        if TextDecoder.isValidNonASCIIUTF8(data) {
            return makeResult(.utf8, source: .strictUTF8, confidence: .high)
        }
        return nil
    }

    /// Reconsiders a declared encoding when its decoded result is obviously corrupt and other
    /// independent evidence supports a better candidate. Prefers the declaration otherwise.
    private func resolveDeclaration(
        data: Data,
        raw: TextEncodingID,
        supporting: Set<TextEncodingID>
    ) -> (encoding: TextEncodingID, reconsidered: Bool) {
        guard let decoded = try? TextDecoder.decode(data, as: raw) else {
            return (raw, false)
        }
        let baseline = TextQualityScoring.qualityScore(of: decoded.text, encoding: raw)
        // A declaration is reconsidered only when its own decode shows obvious corruption
        // (control/replacement characters, characteristic mojibake pairs, UTF-8-as-legacy
        // mojibake, or accent-mojibake Latin words such as CP1251 bytes shown as "Ââåäåíèå").
        // Clean legacy text in any script (Shift_JIS, GB18030, Big5, EUC-KR, Western code pages)
        // keeps its declaration even when the book locale hints at another code page.
        guard baseline.showsObviousCorruption else { return (raw, false) }
        var best: (encoding: TextEncodingID, total: Double)?
        for candidate in orderedSupporting(supporting) where candidate != raw {
            guard let text = try? TextDecoder.decode(data, as: candidate), !text.text.unicodeScalars.contains("\u{FFFD}") else { continue }
            let score = TextQualityScoring.qualityScore(of: text.text, encoding: candidate)
            guard score.letterCount > 0, score.controlCount == 0 else { continue }
            if best == nil || score.total > best!.total + 0.0001 {
                best = (candidate, score.total)
            }
        }
        if let best, best.total >= baseline.total + 1.5 {
            return (best.encoding, true)
        }
        return (raw, false)
    }

    private func orderedSupporting(_ set: Set<TextEncodingID>) -> [TextEncodingID] {
        // Independent evidence ranked deterministically: locale, UTF-8, then menu order.
        var ordered: [TextEncodingID] = []
        if let locale = localeEncoding, set.contains(locale) { ordered.append(locale) }
        if set.contains(.utf8), !ordered.contains(.utf8) { ordered.append(.utf8) }
        for encoding in TextEncodingID.concreteEncodings where set.contains(encoding) && !ordered.contains(encoding) {
            ordered.append(encoding)
        }
        return ordered
    }

    private func acceptScored(best: CandidateScore, fallback: TextQualityScore) -> TextEncodingID? {
        guard best.letterCount > 0, best.total > 0 else { return nil }
        guard best.total >= fallback.total + 1.0 else { return nil }
        return best.encoding
    }

    private func confidenceFor(best: CandidateScore, fallback: TextQualityScore) -> EncodingConfidence {
        best.total - fallback.total >= 3.0 ? .medium : .low
    }
}

// MARK: - Book evidence

struct SampleFacts: Sendable {
    let index: Int
    let path: String
    let kind: EncodingSampleKind
    let data: Data
    let declarations: [HTMLCharsetDeclaration]
    let rawDeclared: TextEncodingID?
    let bomEncoding: TextEncodingID?
    let hasNonASCII: Bool
    let isValidNonASCIIUTF8: Bool
    var resolvedDeclared: TextEncodingID?
    var declarationReconsidered: Bool = false
}

struct BookEvidence: Sendable {
    let hints: EncodingHints
    let samples: [EncodingSample]
    let facts: [SampleFacts]
    let localeEncoding: TextEncodingID?
    let majorityEncoding: TextEncodingID?
    let majorityShare: Double
    let majorityUnanimous: Bool
    let declaredEncodings: [TextEncodingID]
    let anyNonASCII: Bool
    let allNonASCIISamplesAreValidUTF8: Bool
    let bomEncodings: [TextEncodingID]
    let anyDeclarationReconsidered: Bool

    init(samples: [EncodingSample], hints: EncodingHints) {
        self.hints = hints
        self.samples = samples
        let locale: TextEncodingID?
        if let system = hints.systemLocale, let e = TextEncodingDetector.encodingForWindowsLanguageID(system) {
            locale = e
        } else if let archive = hints.archiveLanguageID, let e = TextEncodingDetector.encodingForWindowsLanguageID(archive) {
            locale = e
        } else {
            locale = nil
        }
        self.localeEncoding = locale

        // Pass 1: raw facts.
        var rawFacts: [SampleFacts] = []
        rawFacts.reserveCapacity(samples.count)
        for (index, sample) in samples.enumerated() {
            let declarations = HTMLCharsetSniffer.declarations(in: sample.data)
            let rawDeclared = declarations.compactMap(\.resolvedEncoding).first
            let bom = TextDecoder.detectBOM(sample.data)
            let bomEncoding: TextEncodingID?
            if let bom, (try? TextDecoder.decode(sample.data, as: bom.encoding)) != nil {
                bomEncoding = bom.encoding
            } else {
                bomEncoding = nil
            }
            rawFacts.append(SampleFacts(
                index: index,
                path: sample.path,
                kind: sample.kind,
                data: sample.data,
                declarations: declarations,
                rawDeclared: rawDeclared,
                bomEncoding: bomEncoding,
                hasNonASCII: TextDecoder.containsNonASCII(sample.data),
                isValidNonASCIIUTF8: TextDecoder.isValidNonASCIIUTF8(sample.data),
                resolvedDeclared: nil,
                declarationReconsidered: false
            ))
        }
        self.bomEncodings = rawFacts.compactMap(\.bomEncoding)

        // Pass 2: validate each declaration and apply conflict/mojibake reconsideration.
        var resolvedFacts = rawFacts
        for i in resolvedFacts.indices {
            guard let raw = resolvedFacts[i].rawDeclared else { continue }
            let data = resolvedFacts[i].data
            guard (try? TextDecoder.decode(data, as: raw)) != nil else { continue } // malformed candidate: rejected
            var supporting = Set<TextEncodingID>()
            if let locale { supporting.insert(locale) }
            for encoding in rawFacts.compactMap(\.bomEncoding) { supporting.insert(encoding) }
            for (j, other) in rawFacts.enumerated() where j != i {
                if let declared = other.rawDeclared { supporting.insert(declared) }
            }
            for declaration in rawFacts[i].declarations {
                if let e = declaration.resolvedEncoding { supporting.insert(e) }
            }
            if rawFacts[i].isValidNonASCIIUTF8 { supporting.insert(.utf8) }
            let resolution = Self.resolveDeclaration(data: data, raw: raw, supporting: supporting)
            resolvedFacts[i].resolvedDeclared = resolution.encoding
            resolvedFacts[i].declarationReconsidered = resolution.reconsidered
        }
        self.facts = resolvedFacts

        let declaredList = resolvedFacts.compactMap(\.rawDeclared)
        self.declaredEncodings = declaredList
        var counts: [TextEncodingID: Int] = [:]
        for fact in resolvedFacts {
            if let encoding = fact.resolvedDeclared { counts[encoding, default: 0] += 1 }
        }
        let totalDeclaredResources = counts.values.reduce(0, +)
        var majority: TextEncodingID?
        var majorityCount = 0
        for encoding in TextEncodingID.concreteEncodings {
            let count = counts[encoding] ?? 0
            if count * 2 > totalDeclaredResources, count > majorityCount {
                majority = encoding
                majorityCount = count
            }
        }
        self.majorityEncoding = majority
        self.majorityShare = totalDeclaredResources > 0 ? Double(majorityCount) / Double(totalDeclaredResources) : 0
        self.majorityUnanimous = majority != nil && majorityCount == totalDeclaredResources
        self.anyNonASCII = rawFacts.contains(where: \.hasNonASCII)
        let nonASCIISamples = rawFacts.filter(\.hasNonASCII)
        self.allNonASCIISamplesAreValidUTF8 = !nonASCIISamples.isEmpty && nonASCIISamples.allSatisfy(\.isValidNonASCIIUTF8)
        self.anyDeclarationReconsidered = resolvedFacts.contains(where: \.declarationReconsidered)
    }

    var bookDetectionCache: EncodingDetectionResult?

    func bookDetection(builtWith detector: TextEncodingDetector) -> EncodingDetectionResult {
        detector.automaticDocumentDetection
    }

    /// Independent evidence usable to reconsider a declaration in sample `index`
    /// (nil = all samples). Includes locale, BOM candidates, other samples' declarations and
    /// declarations inside the same resource.
    func supportingEncodings(excluding index: Int?) -> Set<TextEncodingID> {
        var supporting = Set<TextEncodingID>()
        if let localeEncoding { supporting.insert(localeEncoding) }
        for encoding in bomEncodings { supporting.insert(encoding) }
        for fact in facts where fact.index != index {
            if let declared = fact.rawDeclared { supporting.insert(declared) }
            if fact.isValidNonASCIIUTF8 { supporting.insert(.utf8) }
        }
        if let index, facts.indices.contains(index), facts[index].isValidNonASCIIUTF8 {
            supporting.insert(.utf8)
        }
        if index == nil, facts.contains(where: \.isValidNonASCIIUTF8) {
            supporting.insert(.utf8)
        }
        if let index, facts.indices.contains(index) {
            for declaration in facts[index].declarations {
                if let e = declaration.resolvedEncoding { supporting.insert(e) }
            }
        } else if index == nil {
            for fact in facts {
                for declaration in fact.declarations {
                    if let e = declaration.resolvedEncoding { supporting.insert(e) }
                }
            }
        }
        return supporting
    }

    private static func resolveDeclaration(
        data: Data,
        raw: TextEncodingID,
        supporting: Set<TextEncodingID>
    ) -> (encoding: TextEncodingID, reconsidered: Bool) {
        guard let decoded = try? TextDecoder.decode(data, as: raw) else { return (raw, false) }
        let baseline = TextQualityScoring.qualityScore(of: decoded.text, encoding: raw)
        // Reconsider only when the declared decode itself is obviously corrupt and independent
        // evidence backs a clearly better candidate.
        guard baseline.showsObviousCorruption else { return (raw, false) }
        var best: (encoding: TextEncodingID, total: Double)?
        var ordered: [TextEncodingID] = []
        // Deterministic ordering regardless of Set iteration order.
        if supporting.contains(.utf8) { ordered.append(.utf8) }
        for encoding in TextEncodingID.concreteEncodings where supporting.contains(encoding) && !ordered.contains(encoding) {
            ordered.append(encoding)
        }
        for candidate in ordered where candidate != raw {
            guard let text = try? TextDecoder.decode(data, as: candidate), !text.text.unicodeScalars.contains("\u{FFFD}") else { continue }
            let score = TextQualityScoring.qualityScore(of: text.text, encoding: candidate)
            guard score.letterCount > 0, score.controlCount == 0 else { continue }
            if best == nil || score.total > best!.total + 0.0001 {
                best = (candidate, score.total)
            }
        }
        if let best, best.total >= baseline.total + 1.5 {
            return (best.encoding, true)
        }
        return (raw, false)
    }
}

// MARK: - Scoring

internal struct TextQualityScore: Sendable, Equatable {
    var total: Double = 0
    var letterCount: Int = 0
    var controlCount: Int = 0
    var mojibakeCount: Int = 0
    var utf8Mojibake: Bool = false
    /// Latin words made almost entirely of non-ASCII letters: CP1251/Latin-1 text shown through
    /// Windows-1252/1250/1254 (an accent-mojibake signature, not a UTF-8 byte signature).
    var latinMojibakeWords: Int = 0
    var latinMojibakeLetters: Int = 0

    /// True when the decoded text carries an unmistakable corruption signature. Clean legacy
    /// text in any script (including CJK and Western declarations) must not satisfy this.
    var showsObviousCorruption: Bool {
        mojibakeCount > 0 || utf8Mojibake || controlCount > 0 || total < 0
            || (latinMojibakeWords >= 2 && latinMojibakeLetters >= 6)
    }
}

internal struct CandidateScore: Sendable, Equatable {
    let encoding: TextEncodingID
    let total: Double
    let letterCount: Int
    let controlCount: Int
    let mojibakeCount: Int
}

internal struct ScoredCandidates: Sendable {
    let best: CandidateScore?
    let fallback: TextQualityScore
    let hintApplied: Bool
}

internal enum TextQualityScoring {
    /// Candidate encodings for deterministic scoring. Windows-1252 and ISO-8859-1 are excluded:
    /// Windows-1252 is only a final fallback baseline, ISO-8859-1 only an explicit choice.
    static let candidates: [TextEncodingID] = [
        .windows1251, .koi8R, .koi8U, .ibm866, .iso8859_5,
        .windows1250, .windows1253, .windows1254, .windows1255, .windows1256,
        .windows1257, .windows1258,
        .shiftJIS, .gb18030, .big5, .eucKR,
    ]

    private static let cyrillicCommon: Set<UInt32> = scalarSet("оеаинтсрвлкмдпуяыьгзбчйхжшюцщэфъОЕАИНТСРВЛКМДПУЯЫЬГЗБЧЙХЖШЮЦЩЭФЪ")
    private static let cyrillicNonRussian: Set<UInt32> = scalarSet("ёЁђѓєѕіїјљњћќўџЂЃЄЅІЇЈЉЊЋЌЎЏ")
    private static let latinCommon: Set<UInt32> = scalarSet(
        "áàâäãåæçéèêëíìîïñóòôöõøúùûüýÿßœ" +
        "ÁÀÂÄÃÅÆÇÉÈÊËÍÌÎÏÑÓÒÔÖÕØÚÙÛÜÝŸẞŒ" +
        "ąćęłńśźżčďěňřšťůžőűāēīūķļņģ" +
        "ĄĆĘŁŃŚŹŻČĎĚŇŘŠŤŮŽŐŰĀĒĪŪĶĻŅĢ" +
        "ăđơưĂĐƠƯ"
    )
    private static let greekCommon: Set<UInt32> = scalarSet("αεοινστρληκμυπδωβχγθζξψ")
    private static let commonSymbols: Set<UInt32> = scalarSet("«»„“”‘’‚‹›–—―…•·°±µ©®™€₽№§¶†‡‰′″¡¿¬¦¯¨¸´ˆ˜£¥¢¤")

    private static func scalarSet(_ s: String) -> Set<UInt32> {
        Set(s.unicodeScalars.map(\.value))
    }

    private enum Script: Int {
        case latin = 0, cyrillic, greek, hebrew, arabic, cjk, other
        static let count = 7
    }

    private static func script(of value: UInt32) -> Script {
        switch value {
        case 0x41...0x5A, 0x61...0x7A, 0xC0...0xFF, 0x100...0x24F, 0x1E00...0x1EFF:
            return .latin
        case 0x400...0x52F, 0x2DE0...0x2DFF, 0xA640...0xA69F:
            return .cyrillic
        case 0x370...0x3FF, 0x1F00...0x1FFF:
            return .greek
        case 0x590...0x5FF, 0xFB1D...0xFB4F:
            return .hebrew
        case 0x600...0x6FF, 0x750...0x77F, 0x8A0...0x8FF, 0xFB50...0xFDFF, 0xFE70...0xFEFF:
            return .arabic
        case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF,
             0x20000...0x2FA1F, 0x1100...0x11FF, 0x3130...0x318F:
            return .cjk
        default:
            return .other
        }
    }

    private static func letterBonus(_ value: UInt32, _ script: Script) -> Double {
        switch script {
        case .cyrillic:
            return cyrillicCommon.contains(value) ? 0.45 : 0.0
        case .latin:
            if value < 0x80 { return 0.35 }
            return latinCommon.contains(value) ? 0.35 : 0.0
        case .greek:
            return greekCommon.contains(value) ? 0.35 : 0.15
        case .hebrew, .arabic:
            return 0.3
        case .cjk:
            return 0.3
        case .other:
            return 0.0
        }
    }

    private static func isCommonSymbol(_ value: UInt32) -> Bool {
        if commonSymbols.contains(value) { return true }
        switch value {
        case 0x80...0xBF: return true
        case 0x2010...0x2027, 0x2030...0x205E, 0x20A0...0x20CF, 0x2100...0x214F: return true
        case 0x2190...0x21FF, 0x2200...0x22FF, 0x2460...0x24FF, 0x25A0...0x27BF: return true
        case 0x3000...0x303F, 0xFF00...0xFFEF, 0xFE30...0xFE4F: return true
        default: return false
        }
    }

    /// Deterministic text plausibility score. Penalizes controls, replacement characters,
    /// private use, script mixing, case alternation inside words, UTF-8-as-legacy mojibake and
    /// characteristic mojibake pairs; rewards letters and common punctuation.
    static func qualityScore(of text: String, encoding: TextEncodingID) -> TextQualityScore {
        var result = TextQualityScore()
        let scalars = Array(text.unicodeScalars)
        let letters = CharacterSet.letters
        let decimalDigits = CharacterSet.decimalDigits
        let marks = CharacterSet.nonBaseCharacters

        var scriptCounts = [Int](repeating: 0, count: Script.count)
        var wordLetterCount = 0
        var wordSawLowercase = false
        var caseTransitions = 0
        var totalLettersForBonus = 0.0
        var latinWordLetters = 0
        var latinWordNonASCII = 0
        var latinWordPenalty = 0.0

        // A Latin word made almost entirely of non-ASCII letters is the signature of bytes being
        // read through the wrong Latin code page (e.g. CP1251 Cyrillic shown as CP1252 accents).
        func finalizeLatinWord() {
            if latinWordLetters >= 2, latinWordNonASCII > 0,
               Double(latinWordNonASCII) / Double(latinWordLetters) > 0.75 {
                latinWordPenalty += 0.6 * Double(latinWordNonASCII)
                result.latinMojibakeWords += 1
                result.latinMojibakeLetters += latinWordNonASCII
            }
            latinWordLetters = 0
            latinWordNonASCII = 0
        }

        for scalar in scalars {
            let v = scalar.value
            if v < 0xA0 {
                switch v {
                case 0x09, 0x0A, 0x0D:
                    break
                case 0x20:
                    result.total += 0.2
                case 0x30...0x39:
                    result.total += 0.4
                case 0x41...0x5A, 0x61...0x7A:
                    let sc = script(of: v)
                    result.total += 1.0 + letterBonus(v, sc)
                    totalLettersForBonus += letterBonus(v, sc)
                    result.letterCount += 1
                    scriptCounts[sc.rawValue] += 1
                    latinWordLetters += 1
                    wordLetterCount += 1
                    if v >= 0x61 && v <= 0x7A {
                        wordSawLowercase = true
                    } else if wordSawLowercase {
                        caseTransitions += 1 // internal lower -> upper
                    }
                case 0x21...0x7E:
                    result.total += 0.35
                default:
                    result.total -= 12.0
                    result.controlCount += 1
                }
                let isASCIILetter = (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A)
                if !isASCIILetter {
                    wordLetterCount = 0
                    wordSawLowercase = false
                    finalizeLatinWord()
                }
                continue
            }
            if v >= 0x80 && v <= 0x9F {
                result.total -= 12.0
                result.controlCount += 1
                wordLetterCount = 0
                wordSawLowercase = false
                finalizeLatinWord()
                continue
            }
            if v == 0xFFFD {
                result.total -= 30.0
                wordLetterCount = 0
                wordSawLowercase = false
                finalizeLatinWord()
                continue
            }
            if letters.contains(scalar) {
                let sc = script(of: v)
                let bonus = letterBonus(v, sc)
                result.total += 1.0 + bonus
                totalLettersForBonus += bonus
                result.letterCount += 1
                scriptCounts[sc.rawValue] += 1
                if sc == .latin {
                    latinWordLetters += 1
                    latinWordNonASCII += 1
                } else {
                    finalizeLatinWord()
                }
                // Case alternation only applies to cased scripts (Latin, Cyrillic, Greek).
                if sc == .latin || sc == .cyrillic || sc == .greek {
                    let isUpper = isUppercase(scalar)
                    let isLower = isLowercase(scalar)
                    wordLetterCount += 1
                    if isLower {
                        wordSawLowercase = true
                    } else if isUpper && wordSawLowercase {
                        caseTransitions += 1
                    }
                } else {
                    wordLetterCount = 0
                    wordSawLowercase = false
                }
                continue
            }
            // Word boundary for non-letters.
            wordLetterCount = 0
            wordSawLowercase = false
            finalizeLatinWord()

            if scalar.properties.isWhitespace {
                result.total += 0.1
            } else if decimalDigits.contains(scalar) {
                result.total += 0.4
            } else if marks.contains(scalar) {
                result.total += 0.5
            } else if v == 0xAD || v == 0x200B || v == 0x200C || v == 0x200D || v == 0xFEFF {
                // soft hyphen / zero width: neutral
                result.total += 0.05
            } else if v >= 0xE000 && v <= 0xF8FF || v >= 0xF0000 && v <= 0x10FFFD {
                result.total -= 6.0
            } else if v >= 0x2500 && v <= 0x259F {
                result.total -= 0.2
            } else if isCommonSymbol(v) {
                result.total += 0.3
            } else {
                result.total -= 0.8
            }
        }
        _ = totalLettersForBonus
        finalizeLatinWord()
        result.total -= latinWordPenalty

        // Deterministic case-alternation penalty (classic single-byte decode failure signal).
        if caseTransitions > 0 {
            result.total -= 0.8 * Double(caseTransitions)
        }

        // Script coherence: penalize letters outside the dominant letter script.
        if result.letterCount > 0 {
            let dominant = scriptCounts.max() ?? 0
            let nonDominant = result.letterCount - dominant
            if nonDominant > 0 {
                result.total -= 0.6 * Double(nonDominant)
            }
        }

        // Characteristic mojibake pairs (UTF-8 bytes shown through CP1251/CP1252).
        let markerCount = mojibakeMarkerCount(scalars)
        if markerCount > 0 {
            result.total -= 2.5 * Double(markerCount)
            result.mojibakeCount += markerCount
        }

        // Whole-text UTF-8-as-single-byte mojibake detection (re-encode and reinterpret as UTF-8).
        if encoding.isSingleByte, isUTF8Mojibake(text, encoding: encoding) {
            result.utf8Mojibake = true
            result.mojibakeCount += 1
            result.total -= 2.0 * Double(max(1, result.letterCount))
        }
        return result
    }

    private static func mojibakeMarkerCount(_ scalars: [Unicode.Scalar]) -> Int {
        var count = 0
        let n = scalars.count
        var i = 0
        while i < n {
            let a = scalars[i].value
            guard i + 1 < n else { break }
            let b = scalars[i + 1].value
            let bIsLatinSupplementSymbol = b >= 0x80 && b <= 0xBF
            let bIsPunctuation = (b >= 0x2010 && b <= 0x203A) || b == 0x20AC || b == 0x2122
            var matched = false
            if a == 0x420 || a == 0x421 { // Р / С as UTF-8 lead bytes under CP1251
                if bIsLatinSupplementSymbol || bIsPunctuation || (b >= 0x400 && b <= 0x45F && !cyrillicCommon.contains(b)) {
                    matched = true
                }
            }
            if a == 0xC3 || a == 0xC2 || a == 0xD0 || a == 0xD1 || a == 0xE2 { // Ã Â Ð Ñ â under CP1252
                if bIsLatinSupplementSymbol || bIsPunctuation { matched = true }
            }
            if !matched, (a == 0x432 && b == 0x402) { // "вЂ": UTF-8 dash shown through CP1251
                matched = true
            }
            if !matched, a == 0x43F && b == 0xBB, i + 2 < n, scalars[i + 2].value == 0x457 { // "п»ї": UTF-8 BOM through CP1251
                matched = true
            }
            if matched {
                count += 1
                i += 2
            } else {
                i += 1
            }
        }
        return count
    }

    /// Re-encodes single-byte text and checks whether the bytes are valid non-ASCII UTF-8 that
    /// produces a plausible alternative text. Classic double-encoding mojibake detector.
    private static func isUTF8Mojibake(_ text: String, encoding: TextEncodingID) -> Bool {
        guard let table = TextDecoder.singleByteTable(for: encoding) else { return false }
        var reverse: [UInt32: UInt8] = [:]
        reverse.reserveCapacity(256)
        for byte in 0..<0x80 { reverse[UInt32(byte)] = UInt8(byte) }
        for (offset, scalar) in table.enumerated() {
            let byte = UInt8(0x80 + offset)
            // Undefined slots are stored as U+0080+byte; they reverse to themselves.
            reverse[UInt32(scalar)] = byte
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            guard let b = reverse[scalar.value] else { return false }
            bytes.append(b)
        }
        guard bytes.contains(where: { $0 >= 0x80 }) else { return false }
        guard let alternative = try? TextDecoder.decodeString(Data(bytes), as: .utf8) else { return false }
        guard alternative != text else { return false }
        // The alternative must look like text (contain letters) instead of control soup.
        var alternativeLetters = 0
        var alternativeControls = 0
        for scalar in alternative.unicodeScalars {
            if CharacterSet.letters.contains(scalar) { alternativeLetters += 1 }
            if scalar.value >= 0x80 && scalar.value <= 0x9F { alternativeControls += 1 }
        }
        return alternativeLetters > 0 && alternativeControls == 0
    }

    private static func isUppercase(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        if v >= 0x41 && v <= 0x5A { return true }
        if v >= 0x61 && v <= 0x7A { return false }
        // Latin-1 / Latin Extended / Cyrillic / Greek: uppercase if lowercasing changes it.
        let lowered = String(scalar).lowercased()
        return lowered.unicodeScalars.first.map { $0.value != v } ?? false
    }

    private static func isLowercase(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        if v >= 0x61 && v <= 0x7A { return true }
        if v >= 0x41 && v <= 0x5A { return false }
        let uppered = String(scalar).uppercased()
        return uppered.unicodeScalars.first.map { $0.value != v } ?? false
    }

    /// Scores all candidates against the non-ASCII samples. Returns the best candidate (if any)
    /// and the Windows-1252 fallback baseline. `hintBonus` nudges a document hint in near ties.
    static func scoreCandidates(samples: [Data], hint: TextEncodingID?, hintBonus: Double) -> ScoredCandidates {
        let content = samples.filter { TextDecoder.containsNonASCII($0) }
        // Fallback baseline: Windows-1252 always decodes.
        var fallback = TextQualityScore()
        for data in content {
            let text = TextDecoder.decodeSingleByteForScoring(data, as: .windows1252)
            let q = qualityScore(of: text, encoding: .windows1252)
            fallback.total += q.total
            fallback.letterCount += q.letterCount
            fallback.controlCount += q.controlCount
            fallback.mojibakeCount += q.mojibakeCount
        }
        guard !content.isEmpty else {
            return ScoredCandidates(best: nil, fallback: fallback, hintApplied: false)
        }
        var best: CandidateScore?
        var hintApplied = false
        for candidate in candidates {
            var total = 0.0
            var letterCount = 0
            var controlCount = 0
            var mojibakeCount = 0
            var valid = true
            for data in content {
                guard let decoded = try? TextDecoder.decode(data, as: candidate),
                      !decoded.text.unicodeScalars.contains("\u{FFFD}") else {
                    valid = false
                    break
                }
                let q = qualityScore(of: decoded.text, encoding: candidate)
                total += q.total
                letterCount += q.letterCount
                controlCount += q.controlCount
                mojibakeCount += q.mojibakeCount
            }
            guard valid, letterCount > 0 else { continue }
            if let hint, hint == candidate, hintBonus > 0 {
                total += hintBonus
            }
            if best == nil || total > best!.total + 0.0001 {
                best = CandidateScore(encoding: candidate, total: total, letterCount: letterCount, controlCount: controlCount, mojibakeCount: mojibakeCount)
                if let hint, hint == candidate, hintBonus > 0 { hintApplied = true } else { hintApplied = false }
            }
        }
        return ScoredCandidates(best: best, fallback: fallback, hintApplied: hintApplied)
    }
}

extension TextDecoder {
    /// Internal helper for the fallback baseline; the single-byte decoder is total.
    fileprivate static func decodeSingleByteForScoring(_ data: Data, as encoding: TextEncodingID) -> String {
        (try? decode(data, as: encoding))?.text ?? ""
    }
}
