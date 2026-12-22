import Foundation

// MARK: - Cache

/// Cache identity: decoded output only changes when the document encoding selection
/// changes or a page is reloaded, never when navigation labels are corrected.
struct ReaderResourceCacheKey: Hashable, Sendable {
    let documentGeneration: Int
    let path: String
}

/// Bounded least-recently-used byte cache for served resources.
struct ReaderResourceCache {
    let limit: Int
    private var entries: [ReaderResourceCacheKey: Entry] = [:]
    private var clock: UInt64 = 0
    private(set) var totalBytes: Int = 0

    private struct Entry {
        let resource: SchemeResource
        let cost: Int
        var lastAccess: UInt64
    }

    init(limit: Int) {
        self.limit = max(0, limit)
    }

    var count: Int { entries.count }

    mutating func resource(for key: ReaderResourceCacheKey) -> SchemeResource? {
        guard var entry = entries[key] else { return nil }
        clock &+= 1
        entry.lastAccess = clock
        entries[key] = entry
        return entry.resource
    }

    mutating func insert(_ resource: SchemeResource, for key: ReaderResourceCacheKey) {
        let cost = resource.data.count
        guard limit > 0, cost <= limit else { return }
        if let existing = entries.removeValue(forKey: key) {
            totalBytes -= existing.cost
        }
        while totalBytes + cost > limit {
            guard let victim = entries.min(by: { $0.value.lastAccess < $1.value.lastAccess })?.key,
                  let removed = entries.removeValue(forKey: victim) else { break }
            totalBytes -= removed.cost
        }
        clock &+= 1
        entries[key] = Entry(resource: resource, cost: cost, lastAccess: clock)
        totalBytes += cost
    }

    mutating func removeAll() {
        entries.removeAll(keepingCapacity: false)
        totalBytes = 0
    }
}

// MARK: - Inline error page

/// Localized, self-contained UTF-8 page shown inline when a topic cannot be served.
enum ReaderErrorPage {
    static func html(for error: ReaderDocumentError, target: String) -> String {
        let message = error.message
        let language = L10n.language.code
        return [
            "<!DOCTYPE html>",
            "<html lang=\"\(language)\">",
            "<head>",
            "<meta charset=\"utf-8\">",
            "<title>\(escape(message))</title>",
            "</head>",
            "<body>",
            "<main>",
            "<h1>\(escape(message))</h1>",
            "<p><code>\(escape(target))</code></p>",
            "</main>",
            "</body>",
            "</html>",
        ].joined(separator: "\n")
    }

    static func escape(_ text: String) -> String {
        var result = String()
        result.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&#39;"
            default: result.append(character)
            }
        }
        return result
    }
}

// MARK: - Resource provider

extension ReaderDocumentModel {
    /// Resolves one `chim://<documentID>/...` request for the scheme handler.
    ///
    /// Serves only normal members of this open archive; HTML is decoded once to UTF-8
    /// with conflicting charset declarations neutralized, CSS gets a normalized UTF-8
    /// charset rule, and every other asset is returned byte-for-byte. Missing or
    /// unreadable HTML topics yield a localized inline error page with a 4xx/5xx status.
    /// Stale page-generation tokens and cancelled work are rejected.
    public func schemeResource(for url: URL) async throws -> SchemeResource {
        guard !isClosed, loadState == .ready,
              let archive, let detector, let resolver = webResolver else {
            throw ReaderDocumentError.notReady
        }
        guard url.scheme?.lowercased() == "chim",
              let host = url.host?.lowercased(),
              host == documentID.lowercased() else {
            throw ReaderDocumentError.blockedPath(url.absoluteString)
        }

        let resolution = resolver.resolveRequestURL(url)
        let path: String
        let exists: Bool
        switch resolution {
        case .member(let memberPath):
            path = memberPath
            exists = true
        case .missing(let candidate):
            path = candidate
            exists = false
        case .blocked(let reason):
            let requestPath = Self.decodedPath(of: url) ?? url.absoluteString
            let error = Self.mapBlockReason(reason, path: requestPath)
            if Self.isPageLike(path: requestPath) {
                return inlineErrorResource(for: error, target: requestPath, statusCode: 403)
            }
            throw error
        }

        let pageLike = Self.isPageLike(path: path)
        if let token = Self.generationToken(of: url) {
            guard token == pageLoadGeneration else { throw ReaderDocumentError.cancelled }
        }

        if Task.isCancelled { throw ReaderDocumentError.cancelled }
        let startDocumentGeneration = documentContentGeneration
        let startPageGeneration = pageLoadGeneration
        let documentSelection = documentEncoding
        let key = ReaderResourceCacheKey(documentGeneration: startDocumentGeneration, path: path)

        if let cached = resourceCache.resource(for: key) {
            if Task.isCancelled { throw ReaderDocumentError.cancelled }
            return cached
        }

        if !exists {
            if pageLike {
                return try finishResource(
                    inlineErrorResource(
                        for: .missingTopic(path), target: path, statusCode: 404),
                    key: key,
                    documentGeneration: startDocumentGeneration,
                    pageGeneration: startPageGeneration
                )
            }
            throw ReaderDocumentError.missingTopic(path)
        }

        let member: CHMArchiveMember
        do {
            member = try await archive.member(atPath: path)
        } catch {
            let mapped = ReaderPagePipeline.mapArchiveError(error, path: path)
            if pageLike, mapped != .cancelled, mapped != .notReady {
                return try finishResource(
                    inlineErrorResource(for: mapped, target: path, statusCode: 404),
                    key: key,
                    documentGeneration: startDocumentGeneration,
                    pageGeneration: startPageGeneration
                )
            }
            throw mapped
        }
        guard member.isNormal, !member.isDirectory, !member.isSpecial, !member.isMeta else {
            let error = ReaderDocumentError.blockedPath(path)
            if pageLike {
                return try finishResource(
                    inlineErrorResource(for: error, target: path, statusCode: 403),
                    key: key,
                    documentGeneration: startDocumentGeneration,
                    pageGeneration: startPageGeneration
                )
            }
            throw error
        }
        guard member.length <= UInt64(ReaderPagePipeline.hardResourceLimit) else {
            let error = ReaderDocumentError.resourceTooLarge(
                path: path, limit: ReaderPagePipeline.hardResourceLimit)
            if pageLike {
                return try finishResource(
                    inlineErrorResource(for: error, target: path, statusCode: 413),
                    key: key,
                    documentGeneration: startDocumentGeneration,
                    pageGeneration: startPageGeneration
                )
            }
            throw error
        }

        let raw: Data
        do {
            raw = try await archive.read(member.path)
        } catch {
            let mapped = ReaderPagePipeline.mapArchiveError(error, path: path)
            switch mapped {
            case .cancelled, .notReady:
                throw mapped
            case .resourceTooLarge, .readFailed:
                if pageLike {
                    let status = mapped.code == "resourceTooLarge" ? 413 : 500
                    return try finishResource(
                        inlineErrorResource(for: mapped, target: path, statusCode: status),
                        key: key,
                        documentGeneration: startDocumentGeneration,
                        pageGeneration: startPageGeneration
                    )
                }
                throw mapped
            default:
                if pageLike {
                    return try finishResource(
                        inlineErrorResource(for: mapped, target: path, statusCode: 404),
                        key: key,
                        documentGeneration: startDocumentGeneration,
                        pageGeneration: startPageGeneration
                    )
                }
                throw mapped
            }
        }

        if Task.isCancelled { throw ReaderDocumentError.cancelled }
        guard !isClosed,
              startDocumentGeneration == documentContentGeneration,
              startPageGeneration == pageLoadGeneration else {
            throw ReaderDocumentError.cancelled
        }

        let resource: SchemeResource
        if ArchivePath.isPageLike(member.path) {
            let attempt = await ReaderPagePipeline.transcodeAttempt(
                raw: raw,
                path: member.path,
                detector: detector,
                documentEncoding: documentSelection
            )
            if Task.isCancelled { throw ReaderDocumentError.cancelled }
            guard !isClosed,
                  startDocumentGeneration == documentContentGeneration,
                  startPageGeneration == pageLoadGeneration else {
                throw ReaderDocumentError.cancelled
            }
            switch attempt {
            case .failure(let encoding):
                return try finishResource(
                    inlineErrorResource(
                        for: .decodingFailed(path: member.path, encoding: encoding),
                        target: member.path,
                        statusCode: 500
                    ),
                    key: key,
                    documentGeneration: startDocumentGeneration,
                    pageGeneration: startPageGeneration
                )
            case .success(let page):
                guard page.data.count <= ReaderPagePipeline.hardResourceLimit else {
                    return try finishResource(
                        inlineErrorResource(
                            for: .resourceTooLarge(
                                path: member.path, limit: ReaderPagePipeline.hardResourceLimit),
                            target: member.path,
                            statusCode: 413
                        ),
                        key: key,
                        documentGeneration: startDocumentGeneration,
                        pageGeneration: startPageGeneration
                    )
                }
                let secured = WebSecurityPolicy.prepareHTML(
                    page.html, documentID: documentID, member: member.path)
                resource = SchemeResource.html(secured)
            }
        } else if ArchivePath.isCSS(member.path) {
            let css = await ReaderPagePipeline.transcodeCSSAttempt(
                raw: raw,
                detector: detector,
                documentEncoding: documentSelection
            )
            if Task.isCancelled { throw ReaderDocumentError.cancelled }
            guard !isClosed,
                  startDocumentGeneration == documentContentGeneration,
                  startPageGeneration == pageLoadGeneration else {
                throw ReaderDocumentError.cancelled
            }
            guard let css else {
                throw ReaderDocumentError.decodingFailed(path: member.path, encoding: documentSelection)
            }
            guard css.data.count <= ReaderPagePipeline.hardResourceLimit else {
                throw ReaderDocumentError.resourceTooLarge(
                    path: member.path, limit: ReaderPagePipeline.hardResourceLimit)
            }
            resource = SchemeResource.css(css.text)
        } else {
            resource = SchemeResource.binary(raw, memberPath: member.path)
        }

        return try finishResource(
            resource,
            key: key,
            documentGeneration: startDocumentGeneration,
            pageGeneration: startPageGeneration
        )
    }

    // MARK: Helpers

    private func inlineErrorResource(
        for error: ReaderDocumentError,
        target: String,
        statusCode: Int
    ) -> SchemeResource {
        let html = ReaderErrorPage.html(for: error, target: target)
        let secured = WebSecurityPolicy.prepareHTML(html, documentID: documentID, member: target)
        return SchemeResource.html(secured, statusCode: statusCode)
    }

    private func finishResource(
        _ resource: SchemeResource,
        key: ReaderResourceCacheKey,
        documentGeneration: Int,
        pageGeneration: Int
    ) throws -> SchemeResource {
        guard !Task.isCancelled, !isClosed else { throw ReaderDocumentError.cancelled }
        guard documentGeneration == documentContentGeneration,
              pageGeneration == pageLoadGeneration else {
            throw ReaderDocumentError.cancelled
        }
        // Error pages are localized at render time and stay cheap to rebuild; only
        // successful resources occupy the bounded cache.
        if resource.statusCode == 200 {
            resourceCache.insert(resource, for: key)
        }
        return resource
    }

    static func isPageLike(path: String) -> Bool {
        ArchivePath.isPageLike(path)
    }

    private static func generationToken(of url: URL) -> Int? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let item = components.queryItems?.first(where: { $0.name == "g" }) else {
            return nil
        }
        return item.value.flatMap(Int.init)
    }

    private static func decodedPath(of url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let decoded = components.percentEncodedPath.removingPercentEncoding ?? components.path
        return decoded.isEmpty ? "/" : decoded
    }

    private static func mapBlockReason(_ reason: CHMURLBlockReason, path: String) -> ReaderDocumentError {
        switch reason {
        case .memberNotFound:
            return .missingTopic(path)
        case .ambiguousMember:
            return .ambiguousPath(path)
        case .noDefaultTopic:
            return .missingTopic(path)
        default:
            return .blockedPath(path)
        }
    }
}
