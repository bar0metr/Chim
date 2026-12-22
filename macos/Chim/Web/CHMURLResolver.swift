import Foundation

// MARK: - Public value types

/// A member inside the open archive plus its optional, percent-decoded fragment and query.
public struct CHMMemberReference: Hashable, Sendable {
    /// Canonical archive member path with a leading slash, e.g. `/dir/Page.html`.
    public let member: String
    /// Percent-decoded fragment without the leading `#`.
    public let fragment: String?
    /// Percent-decoded query without the leading `?` (`+` is left untouched).
    public let query: String?

    public init(member: String, fragment: String? = nil, query: String? = nil) {
        self.member = member
        self.fragment = fragment
        self.query = query
    }
}

/// Result of resolving an href against the archive that owns the current document.
public enum CHMDestination: Equatable, Sendable {
    case member(CHMMemberReference)
    case external(URL)
    case blocked(CHMURLBlockReason)
}

/// Why a reference could not be turned into an archive member or an external link.
public enum CHMURLBlockReason: Error, Equatable, Sendable {
    case malformedReference
    case unsupportedScheme(String)
    case wrongHost
    case userInfoOrPortNotAllowed
    case networkPathReference
    case encodedSeparator
    case controlCharacter
    case invalidPercentEscape
    case invalidUTF8
    case traversalAboveRoot
    /// An `ms-its:` or `mk:@MSITStore:` link naming an archive other than the open one.
    case crossBookArchive(String)
    case malformedArchiveLink
    case memberNotFound(String)
    case ambiguousMember(String, candidates: [String])
    case noDefaultTopic
    case invalidExternalURL
    case popupBlocked
    case subframeBlocked
    case automaticNetworkLoadBlocked
    case formSubmissionBlocked
    /// An http(s) download was requested; network fetching stays disabled.
    case externalDownloadBlocked
    case downloadBlocked
    case responseBlocked
    case securityRulesUnavailable
}

/// Classification of a `chim://` request URL before any bytes are served.
public enum CHMRequestResolution: Equatable, Sendable {
    /// The URL names an existing member; the associated value is its canonical path.
    case member(String)
    /// The URL is a well-formed, in-root member path with no matching member. The handler
    /// forwards it to the provider so the document layer can render an inline missing-topic page.
    case missing(String)
    case blocked(CHMURLBlockReason)
}

// MARK: - Resolver

/// Maps between `chim://<document-id>/...` URLs, archive member paths and hrefs inside a book.
///
/// The resolver never produces or consumes host filesystem paths. One instance represents one
/// open archive; the member list is fixed for the lifetime of the document (rebuild the resolver
/// with a new document id when the archive is reopened).
public struct CHMURLResolver: Sendable {
    /// Custom URL scheme served by `CHMSchemeHandler`.
    public static let scheme = "chim"

    /// Opaque document identifier used as the `chim://` host.
    public let documentID: String
    /// Base file name of the open archive, compared case-insensitively against archive links.
    public let archiveFileName: String
    /// Canonical member path used for the archive root, or `nil` when the archive declares none.
    public let defaultTopic: String?
    /// Canonical member paths in archive order, with leading slash and normalized separators.
    public let members: [String]

    private let exactMembers: Set<String>
    private let foldedMembers: [String: [String]]
    private let defaultMember: String?

    /// Creates a resolver for one open archive.
    ///
    /// - Parameters:
    ///   - documentID: Opaque identifier embedded in `chim://` URLs (see `makeDocumentID()`).
    ///   - archiveFileName: File name of the open archive, used to recognize same-book archive links.
    ///   - members: Archive member names. Backslashes become slashes and a leading slash is added.
    ///   - defaultTopic: Member that represents the archive root. It is resolved against `members`
    ///     and dropped when it does not identify exactly one member.
    public init(documentID: String, archiveFileName: String, members: [String], defaultTopic: String? = nil) {
        self.documentID = documentID

        let normalizedArchive = archiveFileName.replacingOccurrences(of: "\\", with: "/")
        self.archiveFileName = normalizedArchive
            .split(separator: "/", omittingEmptySubsequences: true)
            .last
            .map(String.init) ?? ""

        var canonicalList: [String] = []
        var exact = Set<String>()
        var folded: [String: [String]] = [:]
        for raw in members {
            let canonical = Self.canonicalMemberName(raw)
            guard canonical != "/", exact.insert(canonical).inserted else { continue }
            canonicalList.append(canonical)
            folded[canonical.lowercased(), default: []].append(canonical)
        }
        self.members = canonicalList
        self.exactMembers = exact
        self.foldedMembers = folded

        var resolvedDefault: String?
        if let defaultTopic {
            let candidate = Self.candidateForDefaultTopic(defaultTopic)
            if case let .success(member) = Self.lookup(candidate, exact: exact, folded: folded) {
                resolvedDefault = member
            }
        }
        self.defaultMember = resolvedDefault
        self.defaultTopic = resolvedDefault
    }

    /// Creates an opaque, URL-host-safe document identifier.
    public static func makeDocumentID() -> String {
        UUID().uuidString.lowercased()
    }

    // MARK: Request URLs

    /// Classifies a `chim://` request URL for the scheme handler.
    public func resolveRequestURL(_ url: URL) -> CHMRequestResolution {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .blocked(.malformedReference)
        }
        guard let rawScheme = components.scheme, !rawScheme.isEmpty else {
            return .blocked(.malformedReference)
        }
        let scheme = rawScheme.lowercased()
        guard scheme == Self.scheme else {
            return .blocked(.unsupportedScheme(scheme))
        }
        guard components.user == nil, components.password == nil, components.port == nil else {
            return .blocked(.userInfoOrPortNotAllowed)
        }
        guard let host = components.host, !host.isEmpty else {
            return .blocked(.wrongHost)
        }
        guard !documentID.isEmpty, host.lowercased() == documentID.lowercased() else {
            return .blocked(.wrongHost)
        }
        return resolveRequestPath(components.percentEncodedPath)
    }

    /// Maps a `chim://` request URL to an existing archive member, or returns `nil`.
    public func memberPath(forRequestURL url: URL) -> String? {
        switch resolveRequestURL(url) {
        case let .member(path):
            return path
        case .missing, .blocked:
            return nil
        }
    }

    // MARK: Href resolution

    /// Resolves an href written inside `currentMember`.
    ///
    /// Use `from: "/"` for archive-root-relative targets such as sitemap entries. Fragment and
    /// query values in the returned reference are percent-decoded; `url(forMember:)` re-encodes them.
    public func resolve(href: String, from currentMember: String) -> CHMDestination {
        let trimmed = Self.trimASCIIWhitespace(href)
        if Self.hasControlCharacter(trimmed) {
            return .blocked(.controlCharacter)
        }

        if let scheme = Self.schemePrefix(of: trimmed) {
            switch scheme.scheme {
            case Self.scheme:
                guard let url = URL(string: trimmed) else { return .blocked(.malformedReference) }
                return resolveChimHref(url)
            case "http", "https":
                guard let url = URL(string: trimmed), let host = url.host, !host.isEmpty else {
                    return .blocked(.invalidExternalURL)
                }
                return .external(url)
            case "ms-its", "mk":
                return resolveArchiveLink(trimmed)
            default:
                return .blocked(.unsupportedScheme(scheme.scheme))
            }
        }

        return resolveRelativeReference(trimmed, currentMember: currentMember)
    }

    // MARK: URL construction

    /// Builds a `chim://` URL for an archive path.
    ///
    /// `path` is a root-relative archive path (a leading slash is optional; backslashes are treated
    /// as separators). It is matched exact-first and then case-insensitively; unknown, ambiguous or
    /// unsafe paths return `nil`. `fragment` and `query` are decoded text and are percent-encoded.
    public func url(forMember path: String, fragment: String? = nil, query: String? = nil) -> URL? {
        guard !Self.hasControlCharacter(path) else { return nil }
        if let fragment, Self.hasControlCharacter(fragment) { return nil }
        if let query, Self.hasControlCharacter(query) { return nil }

        var normalized = path.replacingOccurrences(of: "\\", with: "/")
        if !normalized.hasPrefix("/") {
            normalized = "/" + normalized
        }
        let trailingSlash = normalized.hasSuffix("/")
        let parts = normalized.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let canonical: String
        if parts.isEmpty {
            guard let defaultMember else { return nil }
            canonical = defaultMember
        } else {
            let candidate = "/" + parts.joined(separator: "/") + (trailingSlash ? "/" : "")
            switch Self.lookup(candidate, exact: exactMembers, folded: foldedMembers) {
            case let .success(member):
                canonical = member
            case .failure:
                return nil
            }
        }

        let host = documentID.lowercased()
        guard !host.isEmpty, host.unicodeScalars.allSatisfy(Self.isHostCharacter) else { return nil }

        var result = "chim://" + host
        let components = canonical.split(separator: "/", omittingEmptySubsequences: true)
        for component in components {
            result += "/" + Self.encodePercent(String(component), allowed: Self.pathComponentAllowed)
        }
        if canonical.hasSuffix("/") {
            result += "/"
        }
        if let query {
            result += "?" + Self.encodePercent(query, allowed: Self.queryOrFragmentAllowed)
        }
        if let fragment {
            result += "#" + Self.encodePercent(fragment, allowed: Self.queryOrFragmentAllowed)
        }
        return URL(string: result)
    }

    // MARK: Private - request and path resolution

    private func resolveRequestPath(_ rawPath: String) -> CHMRequestResolution {
        if rawPath.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
            return .blocked(.controlCharacter)
        }
        if rawPath.contains("\\") {
            return .blocked(.encodedSeparator)
        }
        if rawPath.isEmpty || rawPath == "/" {
            if let defaultMember { return .member(defaultMember) }
            return .blocked(.noDefaultTopic)
        }

        let trailingSlash = rawPath.hasSuffix("/")
        var stack: [String] = []
        var endedWithDotSegment = false
        for rawSegment in rawPath.split(separator: "/", omittingEmptySubsequences: true) {
            switch Self.percentDecode(rawSegment, rejectSeparators: true) {
            case let .failure(reason):
                return .blocked(reason)
            case let .success(decoded):
                if decoded == "." {
                    endedWithDotSegment = true
                    continue
                }
                if decoded == ".." {
                    guard !stack.isEmpty else { return .blocked(.traversalAboveRoot) }
                    stack.removeLast()
                    endedWithDotSegment = true
                    continue
                }
                if decoded.isEmpty { continue }
                stack.append(decoded)
                endedWithDotSegment = false
            }
        }
        guard !stack.isEmpty else {
            if let defaultMember { return .member(defaultMember) }
            return .blocked(.noDefaultTopic)
        }
        let directorySuffix = trailingSlash || endedWithDotSegment
        let candidate = "/" + stack.joined(separator: "/") + (directorySuffix ? "/" : "")
        return classification(forCandidate: candidate)
    }

    private func classification(forCandidate candidate: String) -> CHMRequestResolution {
        switch Self.lookup(candidate, exact: exactMembers, folded: foldedMembers) {
        case let .success(member):
            return .member(member)
        case let .failure(.memberNotFound(path)):
            return .missing(path)
        case let .failure(reason):
            return .blocked(reason)
        }
    }

    private func resolveChimHref(_ url: URL) -> CHMDestination {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .blocked(.malformedReference)
        }
        guard components.user == nil, components.password == nil, components.port == nil else {
            return .blocked(.userInfoOrPortNotAllowed)
        }
        guard let host = components.host, !host.isEmpty,
              !documentID.isEmpty, host.lowercased() == documentID.lowercased() else {
            return .blocked(.wrongHost)
        }

        let fragment: String?
        if let rawFragment = components.percentEncodedFragment {
            switch Self.percentDecode(rawFragment[...], rejectSeparators: false) {
            case let .success(value): fragment = value
            case let .failure(reason): return .blocked(reason)
            }
        } else {
            fragment = nil
        }
        let query: String?
        if let rawQuery = components.percentEncodedQuery {
            switch Self.percentDecode(rawQuery[...], rejectSeparators: false) {
            case let .success(value): query = value
            case let .failure(reason): return .blocked(reason)
            }
        } else {
            query = nil
        }

        switch resolveRequestPath(components.percentEncodedPath) {
        case let .member(member):
            return .member(CHMMemberReference(member: member, fragment: fragment, query: query))
        case let .missing(candidate):
            return .blocked(.memberNotFound(candidate))
        case let .blocked(reason):
            return .blocked(reason)
        }
    }

    private func resolveRelativeReference(_ reference: String, currentMember: String) -> CHMDestination {
        let beforeHash: Substring
        let fragmentRaw: Substring?
        if let hashIndex = reference.firstIndex(of: "#") {
            beforeHash = reference[..<hashIndex]
            fragmentRaw = reference[reference.index(after: hashIndex)...]
        } else {
            beforeHash = reference[...]
            fragmentRaw = nil
        }

        let pathRaw: Substring
        let queryRaw: Substring?
        if let queryIndex = beforeHash.firstIndex(of: "?") {
            pathRaw = beforeHash[..<queryIndex]
            queryRaw = beforeHash[beforeHash.index(after: queryIndex)...]
        } else {
            pathRaw = beforeHash
            queryRaw = nil
        }

        let fragment: String?
        if let fragmentRaw {
            switch Self.percentDecode(fragmentRaw, rejectSeparators: false) {
            case let .success(value): fragment = value
            case let .failure(reason): return .blocked(reason)
            }
        } else {
            fragment = nil
        }
        let query: String?
        if let queryRaw {
            switch Self.percentDecode(queryRaw, rejectSeparators: false) {
            case let .success(value): query = value
            case let .failure(reason): return .blocked(reason)
            }
        } else {
            query = nil
        }

        // Backslashes separate components in Windows-authored hrefs. They are normalized only in
        // the path portion, never in the query or fragment.
        let path = pathRaw.replacingOccurrences(of: "\\", with: "/")
        if path.hasPrefix("//") {
            return .blocked(.networkPathReference)
        }
        if path.isEmpty {
            // "", "?query" and "#fragment" all refer to the current document.
            switch currentMemberLookup(currentMember) {
            case let .success(member):
                return .member(CHMMemberReference(member: member, fragment: fragment, query: query))
            case let .failure(reason):
                return .blocked(reason)
            }
        }

        let isAbsolute = path.hasPrefix("/")
        let trailingSlash = path.hasSuffix("/")
        var stack: [String] = isAbsolute ? [] : Self.directoryComponents(ofMember: currentMember)
        var endedWithDotSegment = false

        for rawSegment in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch Self.percentDecode(rawSegment, rejectSeparators: true) {
            case let .failure(reason):
                return .blocked(reason)
            case let .success(decoded):
                if decoded == "." {
                    endedWithDotSegment = true
                    continue
                }
                if decoded == ".." {
                    guard !stack.isEmpty else { return .blocked(.traversalAboveRoot) }
                    stack.removeLast()
                    endedWithDotSegment = true
                    continue
                }
                if decoded.isEmpty { continue }
                stack.append(decoded)
                endedWithDotSegment = false
            }
        }

        guard !stack.isEmpty else {
            guard let defaultMember else { return .blocked(.noDefaultTopic) }
            return .member(CHMMemberReference(member: defaultMember, fragment: fragment, query: query))
        }
        let directorySuffix = trailingSlash || endedWithDotSegment
        let candidate = "/" + stack.joined(separator: "/") + (directorySuffix ? "/" : "")
        switch Self.lookup(candidate, exact: exactMembers, folded: foldedMembers) {
        case let .success(member):
            return .member(CHMMemberReference(member: member, fragment: fragment, query: query))
        case let .failure(reason):
            return .blocked(reason)
        }
    }

    private func currentMemberLookup(_ currentMember: String) -> Result<String, CHMURLBlockReason> {
        var normalized = currentMember.replacingOccurrences(of: "\\", with: "/")
        if !normalized.hasPrefix("/") {
            normalized = "/" + normalized
        }
        if normalized == "/" {
            guard let defaultMember else { return .failure(.noDefaultTopic) }
            return .success(defaultMember)
        }
        return Self.lookup(normalized, exact: exactMembers, folded: foldedMembers)
    }

    // MARK: Private - archive links (ms-its:, mk:@MSITStore:)

    private func resolveArchiveLink(_ href: String) -> CHMDestination {
        let lower = href.lowercased()
        let rest: Substring
        if lower.hasPrefix("ms-its:") {
            rest = href[href.index(href.startIndex, offsetBy: 7)...]
        } else if lower.hasPrefix("mk:@msitstore:") {
            rest = href[href.index(href.startIndex, offsetBy: 14)...]
        } else {
            return .blocked(.malformedArchiveLink)
        }
        guard let separator = rest.range(of: "::") else {
            return .blocked(.malformedArchiveLink)
        }

        let rawArchive = Self.trimASCIIWhitespace(String(rest[..<separator.lowerBound]))
        let archiveSpecifier: String
        switch Self.percentDecode(rawArchive[...], rejectSeparators: false) {
        case let .success(value):
            archiveSpecifier = value
        case let .failure(reason):
            return .blocked(reason)
        }
        let normalizedSpecifier = archiveSpecifier.replacingOccurrences(of: "\\", with: "/")
        let fileName = normalizedSpecifier
            .split(separator: "/", omittingEmptySubsequences: true)
            .last
            .map(String.init) ?? ""
        guard !fileName.isEmpty else { return .blocked(.malformedArchiveLink) }
        guard !archiveFileName.isEmpty, fileName.lowercased() == archiveFileName.lowercased() else {
            return .blocked(.crossBookArchive(fileName))
        }

        let inner = Self.trimASCIIWhitespace(String(rest[separator.upperBound...]))
        if inner.isEmpty || inner == "/" {
            guard let defaultMember else { return .blocked(.noDefaultTopic) }
            return .member(CHMMemberReference(member: defaultMember, fragment: nil, query: nil))
        }
        // The part after "::" names an archive-root path; resolve it against the root.
        return resolveRelativeReference(inner, currentMember: "/")
    }

    // MARK: Private - member lookup and canonicalization

    private static func lookup(
        _ candidate: String,
        exact: Set<String>,
        folded: [String: [String]]
    ) -> Result<String, CHMURLBlockReason> {
        if exact.contains(candidate) {
            return .success(candidate)
        }
        let matches = folded[candidate.lowercased()] ?? []
        if matches.count == 1, let only = matches.first {
            return .success(only)
        }
        if matches.isEmpty {
            return .failure(.memberNotFound(candidate))
        }
        return .failure(.ambiguousMember(candidate, candidates: matches.sorted()))
    }

    private static func canonicalMemberName(_ raw: String) -> String {
        var name = raw.replacingOccurrences(of: "\\", with: "/")
        if name.isEmpty { return "/" }
        if !name.hasPrefix("/") { name = "/" + name }
        return name
    }

    private static func candidateForDefaultTopic(_ raw: String) -> String {
        let normalized = canonicalMemberName(raw.replacingOccurrences(of: "\\", with: "/"))
        let parts = normalized.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !parts.isEmpty else { return "/" }
        return "/" + parts.joined(separator: "/")
    }

    private static func directoryComponents(ofMember member: String) -> [String] {
        var normalized = member.replacingOccurrences(of: "\\", with: "/")
        if !normalized.hasPrefix("/") { normalized = "/" + normalized }
        let parts = normalized.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if parts.isEmpty { return [] }
        if normalized.hasSuffix("/") { return parts }
        return Array(parts.dropLast())
    }

    // MARK: Private - decoding and encoding

    /// Decodes percent escapes (and raw non-ASCII) into UTF-8 text.
    ///
    /// Rejects malformed escapes, invalid UTF-8 and control characters. When `rejectSeparators`
    /// is true, decoded `/` or `\` inside a path segment is rejected as separator injection.
    private static func percentDecode(
        _ raw: Substring,
        rejectSeparators: Bool
    ) -> Result<String, CHMURLBlockReason> {
        let scalars = raw.unicodeScalars
        var bytes: [UInt8] = []
        bytes.reserveCapacity(raw.utf8.count)
        var index = scalars.startIndex

        while index < scalars.endIndex {
            let scalar = scalars[index]
            if scalar.value == 0x25 { // "%"
                let first = scalars.index(after: index)
                guard first < scalars.endIndex else { return .failure(.invalidPercentEscape) }
                let second = scalars.index(after: first)
                guard second < scalars.endIndex,
                      let high = hexValue(scalars[first]),
                      let low = hexValue(scalars[second]) else {
                    return .failure(.invalidPercentEscape)
                }
                bytes.append(high << 4 | low)
                index = scalars.index(after: second)
            } else if scalar.isASCII {
                if rejectSeparators, scalar.value == 0x2F || scalar.value == 0x5C {
                    return .failure(.encodedSeparator)
                }
                bytes.append(UInt8(scalar.value))
                index = scalars.index(after: index)
            } else {
                bytes.append(contentsOf: String(scalar).utf8)
                index = scalars.index(after: index)
            }
        }

        guard let decoded = String(bytes: bytes, encoding: .utf8) else {
            return .failure(.invalidUTF8)
        }
        if hasControlCharacter(decoded) {
            return .failure(.controlCharacter)
        }
        if rejectSeparators, decoded.unicodeScalars.contains(where: { $0.value == 0x2F || $0.value == 0x5C }) {
            return .failure(.encodedSeparator)
        }
        return .success(decoded)
    }

    private static func encodePercent(_ text: String, allowed: (UInt8) -> Bool) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        for byte in text.utf8 {
            if allowed(byte) {
                result.append(Character(UnicodeScalar(byte)))
            } else {
                result.append("%")
                result.append(hexDigit(byte >> 4))
                result.append(hexDigit(byte & 0x0F))
            }
        }
        return result
    }

    private static func hexDigit(_ value: UInt8) -> Character {
        let digits: [Character] = ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "A", "B", "C", "D", "E", "F"]
        return digits[Int(value & 0x0F)]
    }

    private static func hexValue(_ scalar: Unicode.Scalar) -> UInt8? {
        switch scalar.value {
        case 0x30...0x39: return UInt8(scalar.value - 0x30)
        case 0x41...0x46: return UInt8(scalar.value - 0x41 + 10)
        case 0x61...0x66: return UInt8(scalar.value - 0x61 + 10)
        default: return nil
        }
    }

    private static func isUnreserved(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x2D, 0x2E, 0x5F, 0x7E:
            return true
        default:
            return false
        }
    }

    private static func isSubDelimiter(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x21, 0x24, 0x26, 0x27, 0x28, 0x29, 0x2A, 0x2B, 0x2C, 0x3B, 0x3D:
            return true
        default:
            return false
        }
    }

    /// RFC 3986 `pchar` set: unreserved, sub-delims, ":" and "@".
    private static func pathComponentAllowed(_ byte: UInt8) -> Bool {
        isUnreserved(byte) || isSubDelimiter(byte) || byte == 0x3A || byte == 0x40
    }

    /// `pchar` plus "/" and "?" (query/fragment data).
    private static func queryOrFragmentAllowed(_ byte: UInt8) -> Bool {
        pathComponentAllowed(byte) || byte == 0x2F || byte == 0x3F
    }

    private static func isHostCharacter(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        switch value {
        case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x2D, 0x2E, 0x5F, 0x7E:
            return true
        default:
            return false
        }
    }

    private static func hasControlCharacter(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    private static func isASCIIWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20:
            return true
        default:
            return false
        }
    }

    private static func trimASCIIWhitespace(_ text: String) -> String {
        let scalars = text.unicodeScalars
        var lower = scalars.startIndex
        var upper = scalars.endIndex
        while lower < upper, isASCIIWhitespace(scalars[lower]) {
            lower = scalars.index(after: lower)
        }
        while lower < upper {
            let previous = scalars.index(before: upper)
            guard isASCIIWhitespace(scalars[previous]) else { break }
            upper = previous
        }
        guard lower < upper else { return "" }
        var result = ""
        result.unicodeScalars.append(contentsOf: scalars[lower..<upper])
        return result
    }

    /// Returns the lowercased scheme and the remainder after `:` when the text starts with a
    /// syntactically valid scheme. Windows drive paths (`C:\...`) intentionally parse as scheme `c`
    /// and are blocked by the caller.
    private static func schemePrefix(of text: String) -> (scheme: String, rest: Substring)? {
        let bytes = Array(text.utf8)
        guard let first = bytes.first, isASCIIAlpha(first) else { return nil }
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if isASCIIAlpha(byte) || (byte >= 0x30 && byte <= 0x39) || byte == 0x2B || byte == 0x2D || byte == 0x2E {
                index += 1
            } else {
                break
            }
        }
        guard index < bytes.count, bytes[index] == 0x3A else { return nil }
        let scheme = String(decoding: bytes[0..<index], as: UTF8.self).lowercased()
        let restStart = text.index(text.startIndex, offsetBy: index + 1)
        return (scheme, text[restStart...])
    }

    private static func isASCIIAlpha(_ byte: UInt8) -> Bool {
        (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
    }
}
