import Foundation

/// Bytes, content type and status returned by a document-layer resource provider.
///
/// Use `.html` and `.css` for UTF-8 text that has already been transcoded by the encoding layer,
/// and `.binary` (or `init`) for raw assets. The scheme handler never writes resources to disk.
public struct SchemeResource: Sendable, Equatable {
    public let data: Data
    /// Full `Content-Type` value; text types include their charset (for example `text/css; charset=utf-8`).
    public let mimeType: String
    /// HTTP-style status code. Values outside 100...599 are normalized to 500 by the handler.
    public let statusCode: Int

    public init(data: Data, mimeType: String, statusCode: Int = 200) {
        self.data = data
        self.mimeType = mimeType
        self.statusCode = statusCode
    }

    /// UTF-8 HTML. The handler still applies `WebSecurityPolicy.prepareHTML` before serving.
    public static func html(_ html: String, statusCode: Int = 200) -> SchemeResource {
        SchemeResource(data: Data(html.utf8), mimeType: "text/html; charset=utf-8", statusCode: statusCode)
    }

    /// UTF-8 CSS with an explicit charset response.
    public static func css(_ css: String, statusCode: Int = 200) -> SchemeResource {
        SchemeResource(data: Data(css.utf8), mimeType: "text/css; charset=utf-8", statusCode: statusCode)
    }

    /// Raw member bytes with the registered content type for `memberPath`.
    public static func binary(_ data: Data, memberPath: String, statusCode: Int = 200) -> SchemeResource {
        SchemeResource(data: data, mimeType: CHMMIMEType.contentType(forMemberPath: memberPath), statusCode: statusCode)
    }
}

/// Error raised by `CHMSchemeHandler` itself (blocked request or provider failure).
public struct CHMSchemeError: Error, LocalizedError, Equatable, Sendable {
    public let code: Int
    public let message: String

    public init(code: Int, message: String) {
        self.code = code
        self.message = message
    }

    public var errorDescription: String? { message }

    /// A request was rejected before reaching the provider.
    public static func blocked(_ reason: CHMURLBlockReason) -> CHMSchemeError {
        CHMSchemeError(code: 1, message: "Blocked chim request: \(reason)")
    }
}
