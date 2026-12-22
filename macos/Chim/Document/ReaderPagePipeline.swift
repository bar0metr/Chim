import Foundation

/// Transcode outcome for one HTML article.
struct PageTranscode: Sendable {
    let encoding: TextEncodingID
    let html: String
    let data: Data
    let title: String?
    let heading: String?
}

/// Resolved metadata and error state of the current article.
struct ResolvedPage: Sendable {
    let target: String
    let encoding: TextEncodingID?
    let title: String?
    let heading: String?
    let error: ReaderDocumentError?

    var isUsable: Bool { error == nil }
}

/// Outcome of running the HTML transcode off the main actor.
enum PageTranscodeAttempt: Sendable {
    case success(PageTranscode)
    case failure(encoding: TextEncodingID)
}

/// Decodes one article exactly once for display, metadata and search.
enum ReaderPagePipeline {
    static let hardResourceLimit = CHMArchiveLimits.hardMaximumResourceLength

    /// Nonisolated async wrapper: CPU-bound transcoding runs off the main actor.
    static func transcodeAttempt(
        raw: Data,
        path: String,
        detector: TextEncodingDetector,
        documentEncoding: TextEncodingID
    ) async -> PageTranscodeAttempt {
        let detection = detector.detectArticle(data: raw, path: path, override: documentEncoding)
        do {
            let result = try HTMLTranscoder.transcodeHTML(raw, detection: detection)
            return .success(PageTranscode(
                encoding: result.sourceEncoding,
                html: result.text,
                data: result.data,
                title: HTMLTextExtraction.documentTitle(from: result.text),
                heading: HTMLTextExtraction.firstHeading(from: result.text)
            ))
        } catch {
            return .failure(encoding: detection.encoding)
        }
    }

    /// Nonisolated async wrapper: CSS decoding/transcoding runs off the main actor.
    static func transcodeCSSAttempt(
        raw: Data,
        detector: TextEncodingDetector,
        documentEncoding: TextEncodingID
    ) async -> CSSTranscodeResult? {
        let inherited = detector.detectDocument(override: documentEncoding)
        return try? CSSDecoder.transcode(raw, inherited: inherited, override: .automatic)
    }

    static func transcode(
        raw: Data,
        path: String,
        detector: TextEncodingDetector,
        documentEncoding: TextEncodingID
    ) throws -> PageTranscode {
        let detection = detector.detectArticle(data: raw, path: path, override: documentEncoding)
        let result = try HTMLTranscoder.transcodeHTML(raw, detection: detection)
        return PageTranscode(
            encoding: result.sourceEncoding,
            html: result.text,
            data: result.data,
            title: HTMLTextExtraction.documentTitle(from: result.text),
            heading: HTMLTextExtraction.firstHeading(from: result.text)
        )
    }

    static func resolve(
        archive: CHMArchive,
        rawTarget: String,
        detector: TextEncodingDetector,
        documentEncoding: TextEncodingID
    ) async -> ResolvedPage {
        guard let target = ArchivePath.normalize(rawTarget)?.path else {
            return ResolvedPage(
                target: rawTarget, encoding: nil, title: nil, heading: nil,
                error: .blockedPath(rawTarget)
            )
        }
        let member: CHMArchiveMember
        do {
            member = try await archive.member(atPath: target)
        } catch {
            return failed(target: target, error: mapArchiveError(error, path: target))
        }
        guard member.isNormal, !member.isDirectory, !member.isSpecial, !member.isMeta else {
            return failed(target: target, error: .blockedPath(target))
        }
        let raw: Data
        do {
            raw = try await archive.read(member.path)
        } catch {
            return failed(target: target, error: mapArchiveError(error, path: target))
        }
        if Task.isCancelled {
            return failed(target: target, error: .cancelled)
        }
        let detection = detector.detectArticle(data: raw, path: member.path, override: documentEncoding)
        do {
            let result = try HTMLTranscoder.transcodeHTML(raw, detection: detection)
            return ResolvedPage(
                target: target,
                encoding: result.sourceEncoding,
                title: HTMLTextExtraction.documentTitle(from: result.text),
                heading: HTMLTextExtraction.firstHeading(from: result.text),
                error: nil
            )
        } catch {
            return ResolvedPage(
                target: target,
                encoding: nil,
                title: nil,
                heading: nil,
                error: .decodingFailed(path: target, encoding: detection.encoding)
            )
        }
    }

    private static func failed(target: String, error: ReaderDocumentError) -> ResolvedPage {
        ResolvedPage(target: target, encoding: nil, title: nil, heading: nil, error: error)
    }

    /// Maps archive failures to reader-facing errors. Presentation text belongs to the model.
    static func mapArchiveError(_ error: Error, path: String?) -> ReaderDocumentError {
        if error is CancellationError { return .cancelled }
        guard let archiveError = error as? CHMArchiveError else {
            return .archiveFailure(String(describing: error))
        }
        switch archiveError {
        case .fileNotFound:
            return .fileNotFound
        case .unsupportedURL:
            return .unsupportedURL
        case .openFailed, .enumerationFailed, .memberLimitExceeded, .invalidLimit:
            return .archiveFailure(archiveError.description)
        case .closed:
            return .notReady
        case .cancelled:
            return .cancelled
        case .memberNotFound(let missing):
            return .missingTopic(path ?? missing)
        case .ambiguousMember(let ambiguous):
            return .ambiguousPath(path ?? ambiguous)
        case .memberIsDirectory(let directory):
            return .blockedPath(path ?? directory)
        case .resourceTooLarge(_, _, let limit):
            return .resourceTooLarge(path: path ?? "", limit: limit)
        case .readFailed:
            return .readFailed(path ?? "")
        }
    }
}
