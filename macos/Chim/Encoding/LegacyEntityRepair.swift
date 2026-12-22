import Foundation

/// How legacy entity runs may be repaired for navigation labels.
public enum LegacyRepairMode: String, Sendable, Codable {
    /// Use a legacy candidate only with corroborating evidence (locale + titles or repetition).
    case automatic
    /// Use the selected navigation encoding for every eligible legacy run.
    case manual
}

/// Book evidence used to corroborate automatic-mode repairs.
public struct LegacyRepairEvidence: Sendable, Equatable {
    /// Code page mapped from /#SYSTEM locale or archive language.
    public var localeEncoding: TextEncodingID?
    /// Decoded article titles/headings, used for "matching topic titles" corroboration.
    public var topicTitles: [String]

    public init(localeEncoding: TextEncodingID? = nil, topicTitles: [String] = []) {
        self.localeEncoding = localeEncoding
        self.topicTitles = topicTitles
    }
}

public struct LegacyCorroborationSummary: Sendable, Equatable {
    public let mode: LegacyRepairMode
    public let encoding: TextEncodingID
    /// Number of labels with at least one eligible legacy run (ignoring corroboration).
    public let improvedLabelCount: Int
    public let localeAgrees: Bool
    /// Number of labels whose repaired text exactly matches one of the supplied topic titles.
    public let titleMatchCount: Int
    public let repairedLabelCount: Int
    /// True when at least one label was repaired.
    public let repairApplied: Bool

    public init(
        mode: LegacyRepairMode,
        encoding: TextEncodingID,
        improvedLabelCount: Int,
        localeAgrees: Bool,
        titleMatchCount: Int,
        repairedLabelCount: Int,
        repairApplied: Bool
    ) {
        self.mode = mode
        self.encoding = encoding
        self.improvedLabelCount = improvedLabelCount
        self.localeAgrees = localeAgrees
        self.titleMatchCount = titleMatchCount
        self.repairedLabelCount = repairedLabelCount
        self.repairApplied = repairApplied
    }
}

public struct LegacyLabelResult: Sendable, Equatable {
    /// Original token as found in the source.
    public let raw: String
    /// Final display/search text (equals `ordinaryText` when no repair was applied).
    public let text: String
    /// Standard HTML entity expansion without legacy byte reinterpretation.
    public let ordinaryText: String
    public let didRepair: Bool
    public let repairedRunCount: Int
}

public struct LegacyLabelBatchResult: Sendable, Equatable {
    public let labels: [LegacyLabelResult]
    public let summary: LegacyCorroborationSummary
    public var texts: [String] { labels.map(\.text) }
}

/// HTML Help legacy label handling.
///
/// Raw attribute tokens are expanded exactly once. Alongside the ordinary Unicode expansion a
/// legacy candidate is built for maximal runs of character references whose scalar values map
/// losslessly back to single bytes (inverse Windows-1252, Latin-1 fallback); those bytes are then
/// decoded with the effective navigation encoding. Only eligible runs are repaired: candidates
/// must be script-consistent text, ordinary expansions must look like mojibake, and Cyrillic/
/// Greek/Hebrew/Arabic runs glued to Latin letters are rejected. In manual mode every eligible
/// run is repaired; in automatic mode corroboration is required and ordinary Unicode wins ties.
public enum LegacyEntityRepair {
    // MARK: Public API

    /// Standard HTML entity expansion, exactly once. Never performs legacy byte repair.
    public static func expandEntities(_ raw: String) -> String {
        let parts = tokenize(raw)
        var text = ""
        for part in parts {
            switch part {
            case let .text(s): text += s
            case let .entity(token): text += token.expansionText
            }
        }
        return text
    }

    /// Decodes one label. No batch corroboration is available here, so automatic mode repairs
    /// only when `evidence.localeEncoding == encoding` (and at least one run improves) or when
    /// the repaired label matches a supplied topic title. Use `decodeLabels` for corpora.
    public static func decodeLabel(
        _ raw: String,
        encoding: TextEncodingID,
        mode: LegacyRepairMode,
        evidence: LegacyRepairEvidence = LegacyRepairEvidence()
    ) -> LegacyLabelResult {
        decodeLabels([raw], encoding: encoding, mode: mode, evidence: evidence).labels[0]
    }

    /// Decodes a corpus of raw label tokens. All eligible runs are identified first so automatic
    /// mode can corroborate via locale agreement plus improvement, repeated improvement across
    /// labels, or a repaired label matching a decoded topic title.
    public static func decodeLabels(
        _ rawLabels: [String],
        encoding: TextEncodingID,
        mode: LegacyRepairMode,
        evidence: LegacyRepairEvidence = LegacyRepairEvidence()
    ) -> LegacyLabelBatchResult {
        let prepared = rawLabels.map { prepare($0, encoding: encoding) }
        let improvedLabelCount = prepared.filter { !$0.runReplacements.isEmpty }.count
        let localeAgrees = evidence.localeEncoding == encoding
        let topicTitles = Set(evidence.topicTitles.map(trimWhitespace))

        var titleMatchCount = 0
        var results: [LegacyLabelResult] = []
        results.reserveCapacity(prepared.count)
        for item in prepared {
            let fullyRepairedText = apply(item)
            let hasEligibleRuns = !item.runReplacements.isEmpty
            let titleMatches = hasEligibleRuns && topicTitles.contains(trimWhitespace(fullyRepairedText))
            if titleMatches { titleMatchCount += 1 }

            let shouldRepair: Bool
            switch mode {
            case .manual:
                shouldRepair = hasEligibleRuns
            case .automatic:
                let globalCorroboration = (localeAgrees && improvedLabelCount >= 1) || improvedLabelCount >= 2
                shouldRepair = hasEligibleRuns && (titleMatches || globalCorroboration)
            }
            if shouldRepair {
                results.append(LegacyLabelResult(
                    raw: item.raw,
                    text: fullyRepairedText,
                    ordinaryText: item.ordinaryText,
                    didRepair: true,
                    repairedRunCount: item.runReplacements.count
                ))
            } else {
                results.append(LegacyLabelResult(
                    raw: item.raw,
                    text: item.ordinaryText,
                    ordinaryText: item.ordinaryText,
                    didRepair: false,
                    repairedRunCount: 0
                ))
            }
        }
        let repairedLabelCount = results.filter(\.didRepair).count
        let summary = LegacyCorroborationSummary(
            mode: mode,
            encoding: encoding,
            improvedLabelCount: improvedLabelCount,
            localeAgrees: localeAgrees,
            titleMatchCount: titleMatchCount,
            repairedLabelCount: repairedLabelCount,
            repairApplied: repairedLabelCount > 0
        )
        return LegacyLabelBatchResult(labels: results, summary: summary)
    }

    // MARK: Eligibility

    private struct PreparedLabel {
        let raw: String
        let ordinaryText: String
        /// Replacement text keyed by the ordinal of the maximal entity run in the token stream.
        let runReplacements: [Int: String]
    }

    private enum ScriptKind: Hashable {
        case latin, cyrillic, greek, hebrew, arabic, cjk, other
    }

    private enum Part {
        case text(String)
        case entity(EntityToken)
    }

    private struct EntityToken {
        let raw: String
        let rawScalarCount: Int
        let expansion: [Unicode.Scalar]
        let byte: UInt8?
        var expansionText: String {
            var view = String.UnicodeScalarView()
            for scalar in expansion { view.append(scalar) }
            return String(view)
        }
    }

    private static func prepare(_ raw: String, encoding: TextEncodingID) -> PreparedLabel {
        let parts = tokenize(raw)
        let scalars = Array(raw.unicodeScalars)
        var ordinary = ""
        // Scalar offsets of each part in the original raw label.
        var partOffsets: [Int] = []
        var offset = 0
        for part in parts {
            partOffsets.append(offset)
            switch part {
            case let .text(s): offset += s.unicodeScalars.count
            case let .entity(token): offset += token.rawScalarCount
            }
        }
        for part in parts {
            switch part {
            case let .text(s): ordinary += s
            case let .entity(token): ordinary += token.expansionText
            }
        }

        // Scripts of letters written literally in the raw label (outside entity references).
        // A single-entity legacy run needs this context to be eligible for a non-Latin code page.
        var literalScripts: Set<ScriptKind> = []
        for part in parts {
            if case let .text(text) = part {
                for scalar in text.unicodeScalars where CharacterSet.letters.contains(scalar) {
                    literalScripts.insert(scriptKind(of: scalar))
                }
            }
        }
        var runReplacements: [Int: String] = [:]
        var runOrdinal = 0
        var index = 0
        while index < parts.count {
            guard case let .entity(firstToken) = parts[index], firstToken.byte != nil else {
                index += 1
                continue
            }
            var tokens: [EntityToken] = [firstToken]
            var j = index + 1
            while j < parts.count, case let .entity(next) = parts[j], next.byte != nil {
                tokens.append(next)
                j += 1
            }
            let startOffset = partOffsets[index]
            let endOffset = j < parts.count ? partOffsets[j] : scalars.count
            let leftNeighbor: Unicode.Scalar? = startOffset > 0 ? scalars[startOffset - 1] : nil
            let rightNeighbor: Unicode.Scalar? = endOffset < scalars.count ? scalars[endOffset] : nil
            let leftWordLength = startOffset > 0 ? literalWordLength(around: startOffset - 1, in: scalars) : 0
            let rightWordLength = endOffset < scalars.count ? literalWordLength(around: endOffset, in: scalars) : 0

            let bytes = tokens.compactMap(\.byte)
            let ordinaryRun = tokens.map(\.expansionText).joined()
            if let decoded = try? TextDecoder.decodeString(Data(bytes), as: encoding) {
                if isEligibleRun(
                    ordinaryRun: ordinaryRun,
                    candidate: decoded,
                    encoding: encoding,
                    tokenCount: tokens.count,
                    leftNeighbor: leftNeighbor,
                    rightNeighbor: rightNeighbor,
                    leftWordLength: leftWordLength,
                    rightWordLength: rightWordLength,
                    literalScripts: literalScripts
                ) {
                    runReplacements[runOrdinal] = decoded
                }
            }
            runOrdinal += 1
            index = j
        }
        return PreparedLabel(raw: raw, ordinaryText: ordinary, runReplacements: runReplacements)
    }

    private static func apply(_ prepared: PreparedLabel) -> String {
        guard !prepared.runReplacements.isEmpty else { return prepared.ordinaryText }
        let parts = tokenize(prepared.raw)
        var output = ""
        var runOrdinal = 0
        var index = 0
        while index < parts.count {
            switch parts[index] {
            case let .text(s):
                output += s
                index += 1
            case let .entity(firstToken):
                if firstToken.byte == nil {
                    output += firstToken.expansionText
                    index += 1
                    continue
                }
                // Consume the same maximal run that `prepare` evaluated.
                var j = index + 1
                while j < parts.count, case let .entity(next) = parts[j], next.byte != nil { j += 1 }
                if let replacement = prepared.runReplacements[runOrdinal] {
                    output += replacement
                } else {
                    for k in index..<j {
                        if case let .entity(token) = parts[k] { output += token.expansionText }
                    }
                }
                runOrdinal += 1
                index = j
            }
        }
        return output
    }

    private static func isEligibleRun(
        ordinaryRun: String,
        candidate: String,
        encoding: TextEncodingID,
        tokenCount: Int,
        leftNeighbor: Unicode.Scalar?,
        rightNeighbor: Unicode.Scalar?,
        leftWordLength: Int,
        rightWordLength: Int,
        literalScripts: Set<ScriptKind>
    ) -> Bool {
        guard !candidate.isEmpty, candidate != ordinaryRun else { return false }
        guard encoding != .automatic else { return false }

        // Candidate must be clean, script-consistent text.
        var candidateLetters: [Unicode.Scalar] = []
        for scalar in candidate.unicodeScalars {
            let v = scalar.value
            if v < 0x20 || (v >= 0x7F && v <= 0x9F) || v == 0xFFFD { return false }
            if v >= 0xE000 && v <= 0xF8FF { return false }
            if CharacterSet.letters.contains(scalar) {
                candidateLetters.append(scalar)
            } else if v == 0xAD || CharacterSet.nonBaseCharacters.contains(scalar) || CharacterSet.whitespaces.contains(scalar)
                        || CharacterSet.punctuationCharacters.contains(scalar) || CharacterSet.symbols.contains(scalar)
                        || CharacterSet.decimalDigits.contains(scalar) {
                continue
            } else {
                return false
            }
        }
        guard let candidateScript = singleScript(of: candidateLetters) else { return false }

        // Ordinary side must actually look like mojibake rather than genuine text.
        var ordinaryLetters: [Unicode.Scalar] = []
        for scalar in ordinaryRun.unicodeScalars where CharacterSet.letters.contains(scalar) {
            ordinaryLetters.append(scalar)
        }
        guard !ordinaryLetters.isEmpty else { return false }
        let ordinaryHasNonASCIILetter = ordinaryLetters.contains { $0.value >= 0x80 }
        let ordinaryHasMojibakeLetter = ordinaryLetters.contains { scalar in
            let v = scalar.value
            if v >= 0xC0 && v <= 0x24F { return true } // Latin-1 / Latin Extended letters
            return false
        }

        switch candidateScript {
        case .latin:
            // Latin candidates only for Latin single-byte code pages or Unicode encodings.
            let isLatinFamily = encoding.isUnicode
                || encoding == .windows1250 || encoding == .windows1252 || encoding == .windows1254
                || encoding == .windows1257 || encoding == .windows1258 || encoding == .iso8859_1
            guard isLatinFamily else { return false }
            guard ordinaryHasNonASCIILetter else { return false }
            if encoding == .windows1252 || encoding == .iso8859_1 {
                // Byte mapping is the identity for these code pages: nothing to repair.
                return false
            }
            if tokenCount >= 2 {
                // Multi-entity runs: accept when the candidate is native text of the code page.
                let native = nativeLatinAlphabet(for: encoding)
                return candidateLetters.contains { native.contains($0.value) }
            }
            // A single entity glued inside a Latin word is genuine accented text ("na&iuml;ve",
            // "&Eacute;t&eacute;") unless the code page is the identity for that byte. Single
            // tokens are only considered when the run stands alone as its own token.
            if let leftNeighbor, CharacterSet.letters.contains(leftNeighbor) { return false }
            if let rightNeighbor, CharacterSet.letters.contains(rightNeighbor) { return false }
            let native = nativeLatinAlphabet(for: encoding)
            guard candidateLetters.allSatisfy({ native.contains($0.value) }) else { return false }
            return ordinaryLetters.contains { !native.contains($0.value) }

        case .cyrillic, .greek, .hebrew, .arabic, .cjk:
            guard ordinaryHasMojibakeLetter || ordinaryRun.unicodeScalars.contains(where: { scalar in
                let v = scalar.value
                return v >= 0x80 && v <= 0xBF && !CharacterSet.letters.contains(scalar)
            }) else { return false }
            // No letter of the target script is already present in the ordinary expansion.
            for scalar in ordinaryLetters where scriptKind(of: scalar) == candidateScript {
                return false
            }
            // Cyrillic/Greek/Hebrew/Arabic/CJK runs glued to a multi-letter Latin word are
            // rejected: this keeps "Caf&eacute;", "Fran&ccedil;ais", "na&iuml;ve" and even
            // multi-entity genuine forms like "cr&eacute;&eacute;e" intact under CP1251.
            // A lone Latin letter between legacy runs ("Процесcоры") is a homoglyph inside the
            // same mojibake word, not a genuine Latin word, and is allowed.
            if let leftNeighbor, isGluedDisallowed(leftNeighbor, candidateScript: candidateScript, tokenCount: tokenCount, neighborWordLength: leftWordLength) { return false }
            if let rightNeighbor, isGluedDisallowed(rightNeighbor, candidateScript: candidateScript, tokenCount: tokenCount, neighborWordLength: rightWordLength) { return false }
            if tokenCount == 1 {
                // A lone accented entity inside otherwise Latin text ("… entities &eacute; …")
                // is genuine text, not legacy bytes. Accept single-token runs when the label
                // literally uses the candidate script, has no literal Latin letters, or the
                // candidate is a plausible standalone word of the target script. This repairs
                // real HTML Help labels such as "Microsoft Windows 8 &egrave; 8.1" -> "… 8 и 8.1"
                // and "Outlook &egrave; &ograve;.&auml;." -> "Outlook и т.д." while keeping
                // "&eacute;" -> "й" (not a Russian word) and "&agrave;" -> "а" (ambiguous with
                // French) untouched.
                let corroboratedByContext = literalScripts.contains(candidateScript) || !literalScripts.contains(.latin)
                if !corroboratedByContext,
                   !isPlausibleStandaloneCandidate(candidate, script: candidateScript, leftNeighbor: leftNeighbor, rightNeighbor: rightNeighbor) {
                    return false
                }
            }
            return true

        case .other:
            return false
        }
    }

    private static func isGluedDisallowed(
        _ neighbor: Unicode.Scalar,
        candidateScript: ScriptKind,
        tokenCount: Int,
        neighborWordLength: Int
    ) -> Bool {
        guard CharacterSet.letters.contains(neighbor) else { return false }
        guard scriptKind(of: neighbor) != candidateScript else { return false }
        // Multi-token legacy runs may contain a single literal Latin homoglyph ("Процесcоры").
        if tokenCount >= 2, neighborWordLength <= 1 { return false }
        return true
    }

    /// Length (in letters) of the literal word that contains `index`, computed on raw label
    /// scalars. Entity syntax characters (';', '&') stop the expansion, so a Latin letter right
    /// between two entity runs has word length 1.
    private static func literalWordLength(around index: Int, in scalars: [Unicode.Scalar]) -> Int {
        guard index >= 0, index < scalars.count, CharacterSet.letters.contains(scalars[index]) else { return 0 }
        var start = index
        var end = index
        while start > 0, CharacterSet.letters.contains(scalars[start - 1]) { start -= 1 }
        while end + 1 < scalars.count, CharacterSet.letters.contains(scalars[end + 1]) { end += 1 }
        return end - start + 1
    }

    /// True when a single-scalar candidate is a plausible standalone word of the target script.
    /// For Cyrillic this is the set of common one-letter Russian words/prepositions minus the
    /// ambiguous "а" (French "à" must survive), plus "т"/"д" next to a dot ("т.д." abbreviations).
    private static func isPlausibleStandaloneCandidate(
        _ candidate: String,
        script: ScriptKind,
        leftNeighbor: Unicode.Scalar?,
        rightNeighbor: Unicode.Scalar?
    ) -> Bool {
        guard script == .cyrillic else { return false }
        let letters = candidate.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        guard letters.count == 1, let scalar = letters.first else { return false }
        let lowered = String(scalar).lowercased()
        if ["и", "в", "с", "к", "о", "у", "я"].contains(lowered) { return true }
        if ["т", "д"].contains(lowered) {
            return rightNeighbor?.value == 0x2E || leftNeighbor?.value == 0x2E
        }
        return false
    }

    private static func singleScript(of letters: [Unicode.Scalar]) -> ScriptKind? {
        guard !letters.isEmpty else { return nil }
        var seen: ScriptKind?
        for scalar in letters {
            let script = scriptKind(of: scalar)
            if let seen, seen != script { return nil }
            seen = script
        }
        return seen
    }

    private static func scriptKind(of scalar: Unicode.Scalar) -> ScriptKind {
        let v = scalar.value
        switch v {
        case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F, 0x1E00...0x1EFF:
            return .latin
        case 0x370...0x3FF, 0x1F00...0x1FFF:
            return .greek
        case 0x400...0x52F:
            return .cyrillic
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

    private static func nativeLatinAlphabet(for encoding: TextEncodingID) -> Set<UInt32> {
        let base = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
        let extra: String
        switch encoding {
        case .windows1250:
            extra = "áčďéěíňóřšťúůýžÁČĎÉĚÍŇÓŘŠŤÚŮÝŽąćęłńśźżĄĆĘŁŃŚŹŻőűŐŰđĐşţŞŢăĂ"
        case .windows1254:
            extra = "çğıöşüÇĞİÖŞÜâîûÂÎÛ"
        case .windows1257:
            extra = "ąčęėįšųūžĄČĘĖĮŠŲŪŽāēīōūķļņģĀĒĪŌŪĶĻŅĢ"
        case .windows1258:
            extra = "ăâđêôơưĂÂĐÊÔƠƯáàảãạéèẻẽẹíìỉĩịóòỏõọúùủũụýỳỷỹỵ"
        default:
            extra = "áàâäãåæçéèêëíìîïñóòôöõøúùûüýÿßœ" + "ÁÀÂÄÃÅÆÇÉÈÊËÍÌÎÏÑÓÒÔÖÕØÚÙÛÜÝŸẞŒ"
        }
        return Set((base + extra).unicodeScalars.map(\.value))
    }

    private static func trimWhitespace(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Tokenizer

    /// Splits a raw token into literal text and HTML character references, expanding each
    /// reference exactly once. Named references use the HTML5 table; a small semicolon-less
    /// legacy form is accepted only when it is not followed by an alphanumeric or '='.
    private static func tokenize(_ raw: String) -> [Part] {
        let scalars = Array(raw.unicodeScalars)
        let n = scalars.count
        var parts: [Part] = []
        var literal = String.UnicodeScalarView()
        func flushLiteral() {
            if !literal.isEmpty {
                parts.append(.text(String(literal)))
                literal = String.UnicodeScalarView()
            }
        }
        var i = 0
        while i < n {
            let scalar = scalars[i]
            guard scalar.value == 0x26, i + 1 < n else { // '&'
                literal.append(scalar)
                i += 1
                continue
            }
            // Numeric character reference.
            if scalars[i + 1].value == 0x23 { // '#'
                var j = i + 2
                var isHex = false
                if j < n, scalars[j].value == 0x78 || scalars[j].value == 0x58 { // x / X
                    isHex = true
                    j += 1
                }
                let digitsStart = j
                while j < n, isDigit(scalars[j], hex: isHex) { j += 1 }
                guard j > digitsStart else {
                    literal.append(scalar)
                    i += 1
                    continue
                }
                var value: UInt32 = 0
                var overflow = false
                let radix: UInt32 = isHex ? 16 : 10
                for k in digitsStart..<j {
                    let d = digitValue(scalars[k], hex: isHex)
                    if value > 0x110000 { overflow = true }
                    value = value &* radix &+ d
                }
                let consumedEnd: Int
                if j < n, scalars[j].value == 0x3B { // ';'
                    consumedEnd = j + 1
                } else {
                    consumedEnd = j
                }
                let expanded: Unicode.Scalar = overflow ? Unicode.Scalar(0xFFFD)! : numericReference(value)
                let rawString = string(from: scalars[i..<consumedEnd])
                flushLiteral()
                parts.append(.entity(EntityToken(
                    raw: rawString,
                    rawScalarCount: consumedEnd - i,
                    expansion: [expanded],
                    byte: inverseByte(expanded)
                )))
                i = consumedEnd
                continue
            }
            // Named character reference: read ASCII alphanumerics.
            var j = i + 1
            while j < n, isASCIIAlphanumeric(scalars[j]) { j += 1 }
            let name = string(from: scalars[i + 1..<j])
            if !name.isEmpty {
                if j < n, scalars[j].value == 0x3B, let expansion = HTMLEntityTable.named[name] { // ';'
                    let consumedEnd = j + 1
                    flushLiteral()
                    parts.append(.entity(makeNamedToken(raw: string(from: scalars[i..<consumedEnd]), rawScalarCount: consumedEnd - i, expansion: expansion)))
                    i = consumedEnd
                    continue
                }
                // Semicolon-less legacy names (attribute rules: not followed by alphanumeric or '=').
                if let expansion = HTMLEntityTable.legacy[name] {
                    let nextValue = j < n ? scalars[j].value : 0
                    let blocked = j < n && (isASCIIAlphanumeric(scalars[j]) || nextValue == 0x3D)
                    if !blocked {
                        flushLiteral()
                        parts.append(.entity(makeNamedToken(raw: string(from: scalars[i..<j]), rawScalarCount: j - i, expansion: expansion)))
                        i = j
                        continue
                    }
                }
            }
            literal.append(scalar)
            i += 1
        }
        flushLiteral()
        return parts
    }

    private static func makeNamedToken(raw: String, rawScalarCount: Int, expansion: [UInt32]) -> EntityToken {
        let scalars = expansion.compactMap { Unicode.Scalar($0) }
        let byte: UInt8? = scalars.count == 1 ? inverseByte(scalars[0]) : nil
        return EntityToken(raw: raw, rawScalarCount: rawScalarCount, expansion: scalars, byte: byte)
    }

    private static func string(from slice: ArraySlice<Unicode.Scalar>) -> String {
        var view = String.UnicodeScalarView()
        for scalar in slice { view.append(scalar) }
        return String(view)
    }

    private static func isDigit(_ scalar: Unicode.Scalar, hex: Bool) -> Bool {
        let v = scalar.value
        if v >= 0x30 && v <= 0x39 { return true }
        guard hex else { return false }
        return (v >= 0x41 && v <= 0x46) || (v >= 0x61 && v <= 0x66)
    }

    private static func digitValue(_ scalar: Unicode.Scalar, hex: Bool) -> UInt32 {
        let v = scalar.value
        if v >= 0x30 && v <= 0x39 { return v - 0x30 }
        if hex {
            if v >= 0x41 && v <= 0x46 { return v - 0x41 + 10 }
            if v >= 0x61 && v <= 0x66 { return v - 0x61 + 10 }
        }
        return 0
    }

    private static func isASCIIAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A)
    }

    /// HTML5 numeric character reference end state: C1 values are remapped through Windows-1252,
    /// NUL/surrogates/out-of-range become U+FFFD.
    private static func numericReference(_ value: UInt32) -> Unicode.Scalar {
        if value == 0 || value > 0x10FFFF || (value >= 0xD800 && value <= 0xDFFF) {
            return Unicode.Scalar(0xFFFD)!
        }
        if value >= 0x80 && value <= 0x9F, let mapped = c1Replacement[Int(value - 0x80)] {
            return Unicode.Scalar(mapped)!
        }
        return Unicode.Scalar(value)!
    }

    private static let c1Replacement: [UInt32?] = [
        0x20AC, nil, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
        0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, nil, 0x017D, nil,
        nil, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
        0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, nil, 0x017E, 0x0178,
    ]

    /// Lossless inverse of the Windows-1252 mapping (which is a bijection over all 256 bytes),
    /// with Latin-1 identity as fallback for the few C1 scalars not in the Windows-1252 table.
    private static let inverseTable: [UInt32: UInt8] = {
        var table: [UInt32: UInt8] = [:]
        for byte in 0..<0x80 { table[UInt32(byte)] = UInt8(byte) }
        for (offset, scalar) in SingleByteTables.windows1252.enumerated() {
            table[UInt32(scalar)] = UInt8(0x80 + offset)
        }
        for value in 0x80..<0x100 where table[UInt32(value)] == nil {
            table[UInt32(value)] = UInt8(value)
        }
        return table
    }()

    /// Secondary lossless single-byte inverse for scalars outside the Windows-1252 repertoire,
    /// using the Windows-1250 table (e.g. "&Dstrok;" U+0110 -> byte 0xD0, which is CP1251 "Р").
    /// Real HTML Help sitemaps occasionally contain such Central-European entity spellings for
    /// CP1251 bytes. Scalars already in the Windows-1252/Latin-1 inverse are never remapped.
    private static let inverseLatin2Fallback: [UInt32: UInt8] = {
        var table: [UInt32: UInt8] = [:]
        for (offset, scalar) in SingleByteTables.windows1250.enumerated() {
            let key = UInt32(scalar)
            if inverseTable[key] == nil, table[key] == nil {
                table[key] = UInt8(0x80 + offset)
            }
        }
        return table
    }()

    private static func inverseByte(_ scalar: Unicode.Scalar) -> UInt8? {
        inverseTable[scalar.value] ?? inverseLatin2Fallback[scalar.value]
    }
}
