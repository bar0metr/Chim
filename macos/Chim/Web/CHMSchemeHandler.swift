import Foundation
import WebKit

/// Async resource provider supplied by the document layer.
///
/// The handler calls it with a validated `chim://<document-id>/<member>` URL (query preserved,
/// e.g. a generation token) after checking scheme, host and membership. It runs detached from the
/// main actor and is cancelled when WebKit stops the task; implementations should check
/// `Task.isCancelled` and bound their work.
public typealias CHMSchemeProvider = @Sendable (URL) async throws -> SchemeResource

/// Serves members of exactly one open archive over `chim://<opaque-document-id>/...`.
///
/// The handler validates every request with its `CHMURLResolver`, never touches the filesystem and
/// forwards only validated in-archive URLs to the injected provider. HTML is always run through
/// `WebSecurityPolicy.prepareHTML`, CSS always gets an explicit UTF-8 content type, and script
/// members are downgraded to inert `text/plain`. Callbacks for stopped, cancelled or superseded
/// tasks are suppressed.
@MainActor
public final class CHMSchemeHandler: NSObject, WKURLSchemeHandler {
    private struct ActiveTask {
        let task: any WKURLSchemeTask
        let job: Task<Void, Never>
        let token: UInt64
        let url: URL
    }

    private struct NormalizedResponse: Sendable {
        let data: Data
        let mimeType: String
        let statusCode: Int
    }

    private struct Failure: Sendable {
        let domain: String
        let code: Int
        let message: String

        init(_ error: any Error) {
            let nsError = error as NSError
            self.domain = nsError.domain
            self.code = nsError.code
            self.message = nsError.localizedDescription
        }

        var nsError: NSError {
            NSError(domain: domain, code: code, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private enum Outcome: Sendable {
        case success(NormalizedResponse)
        case failure(Failure)
    }

    private let resolver: CHMURLResolver
    private let provider: CHMSchemeProvider
    private var active: [ObjectIdentifier: ActiveTask] = [:]
    private var generation: UInt64 = 0
    private var nextToken: UInt64 = 0

    /// Creates a handler bound to one document resolver and one resource provider.
    public init(resolver: CHMURLResolver, provider: @escaping CHMSchemeProvider) {
        self.resolver = resolver
        self.provider = provider
        super.init()
    }

    /// Number of scheme tasks currently in flight (diagnostics and tests).
    public var activeTaskCount: Int { active.count }

    /// Cancels every in-flight request and invalidates all pending completions.
    public func invalidate() {
        generation &+= 1
        let entries = active.values
        active.removeAll()
        for entry in entries {
            entry.job.cancel()
        }
    }

    // MARK: WKURLSchemeHandler

    public func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        startTask(urlSchemeTask)
    }

    public func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        stopTask(urlSchemeTask)
    }

    // MARK: Task lifecycle

    private func startTask(_ task: any WKURLSchemeTask) {
        let key = ObjectIdentifier(task)
        if let previous = active.removeValue(forKey: key) {
            previous.job.cancel()
        }

        guard let url = task.request.url else {
            task.didFailWithError(CHMSchemeError.blocked(.malformedReference).nsError)
            return
        }

        let member: String
        switch resolver.resolveRequestURL(url) {
        case let .member(path):
            member = path
        case let .missing(candidate):
            // Well-formed in-root paths without a member are forwarded so the document layer can
            // render an inline missing-topic page.
            member = candidate
        case let .blocked(reason):
            task.didFailWithError(CHMSchemeError.blocked(reason).nsError)
            return
        }

        nextToken &+= 1
        let token = nextToken
        let startedGeneration = generation
        let provider = self.provider
        let documentID = resolver.documentID

        let job = Task.detached(priority: .userInitiated) { [weak self] () -> Void in
            let outcome = await Self.load(
                provider: provider,
                url: url,
                member: member,
                documentID: documentID
            )
            await self?.deliver(outcome, key: key, token: token, generation: startedGeneration)
        }
        active[key] = ActiveTask(task: task, job: job, token: token, url: url)
    }

    private func stopTask(_ task: any WKURLSchemeTask) {
        guard let entry = active.removeValue(forKey: ObjectIdentifier(task)) else { return }
        entry.job.cancel()
    }

    private func deliver(_ outcome: Outcome, key: ObjectIdentifier, token: UInt64, generation: UInt64) {
        guard generation == self.generation,
              let entry = active[key],
              entry.token == token else {
            return
        }
        // Remove before any WebKit callback: a callback may synchronously stop or restart tasks.
        active.removeValue(forKey: key)

        switch outcome {
        case let .failure(failure):
            entry.task.didFailWithError(failure.nsError)
        case let .success(response):
            let headers: [String: String] = [
                "Content-Type": response.mimeType,
                "Content-Length": "\(response.data.count)",
                "Cache-Control": "no-store"
            ]
            let urlResponse: URLResponse
            if let http = HTTPURLResponse(
                url: entry.url,
                statusCode: response.statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: headers
            ) {
                urlResponse = http
            } else {
                urlResponse = URLResponse(
                    url: entry.url,
                    mimeType: response.mimeType,
                    expectedContentLength: response.data.count,
                    textEncodingName: nil
                )
            }
            entry.task.didReceive(urlResponse)
            if !response.data.isEmpty {
                entry.task.didReceive(response.data)
            }
            entry.task.didFinish()
        }
    }

    // MARK: Off-main resource preparation

    private nonisolated static func load(
        provider: CHMSchemeProvider,
        url: URL,
        member: String,
        documentID: String
    ) async -> Outcome {
        do {
            let resource = try await provider(url)
            return .success(normalize(resource, member: member, documentID: documentID))
        } catch {
            return .failure(Failure(error))
        }
    }

    private nonisolated static func normalize(
        _ resource: SchemeResource,
        member: String,
        documentID: String
    ) -> NormalizedResponse {
        let status = (100...599).contains(resource.statusCode) ? resource.statusCode : 500
        let baseMime = baseMediaType(resource.mimeType)

        if CHMMIMEType.isHTML(member) || baseMime == "text/html" || baseMime == "application/xhtml+xml" {
            let html = String(decoding: resource.data, as: UTF8.self)
            let prepared = WebSecurityPolicy.prepareHTML(html, documentID: documentID, member: member)
            return NormalizedResponse(
                data: Data(prepared.utf8),
                mimeType: "text/html; charset=utf-8",
                statusCode: status
            )
        }

        if CHMMIMEType.isJavaScript(member)
            || baseMime == "text/javascript"
            || baseMime == "application/javascript"
            || baseMime == "application/ecmascript"
            || baseMime == "text/ecmascript" {
            return NormalizedResponse(
                data: resource.data,
                mimeType: "text/plain; charset=utf-8",
                statusCode: status
            )
        }

        if CHMMIMEType.isCSS(member) || baseMime == "text/css" {
            return NormalizedResponse(data: resource.data, mimeType: "text/css; charset=utf-8", statusCode: status)
        }

        return NormalizedResponse(
            data: resource.data,
            mimeType: sanitizedMimeType(resource.mimeType, member: member),
            statusCode: status
        )
    }

    private nonisolated static func baseMediaType(_ mimeType: String) -> String {
        let base = mimeType.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        return base.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private nonisolated static func sanitizedMimeType(_ raw: String, member: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasControl = value.unicodeScalars.contains { scalar in
            scalar.properties.generalCategory == .control || !scalar.isASCII
        }
        if hasControl || value.isEmpty || value.count > 200 {
            value = CHMMIMEType.contentType(forMemberPath: member)
        }
        return value
    }
}

private extension CHMSchemeError {
    var nsError: NSError {
        NSError(domain: "ChimScheme", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
