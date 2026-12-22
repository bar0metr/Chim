import Foundation

/// Content-type registry for archive members served through `chim://`.
///
/// HTML and CSS always carry an explicit UTF-8 charset. Binary assets are served untouched with
/// their bare media type. Scripts are deliberately served inert as `text/plain`; page JavaScript
/// is disabled in every `ArticleWebView` and the injected CSP forbids script execution.
public enum CHMMIMEType {
    /// Returns the bare media type (no parameters) for a member path.
    public static func mimeType(forMemberPath path: String) -> String {
        switch fileExtension(of: path) {
        case "html", "htm", "xhtml", "xht":
            return "text/html"
        case "css":
            return "text/css"
        case "png":
            return "image/png"
        case "jpg", "jpeg", "jpe":
            return "image/jpeg"
        case "gif":
            return "image/gif"
        case "bmp":
            return "image/bmp"
        case "webp":
            return "image/webp"
        case "ico":
            return "image/x-icon"
        case "svg":
            return "image/svg+xml"
        case "woff":
            return "font/woff"
        case "woff2":
            return "font/woff2"
        case "ttf":
            return "font/ttf"
        case "otf":
            return "font/otf"
        case "txt", "text":
            return "text/plain"
        case "xml":
            return "application/xml"
        case "js", "mjs":
            // Never advertised as an executable script type.
            return "text/plain"
        default:
            return "application/octet-stream"
        }
    }

    /// Returns the full `Content-Type` value including the explicit UTF-8 charset for text types.
    public static func contentType(forMemberPath path: String) -> String {
        switch fileExtension(of: path) {
        case "html", "htm", "xhtml", "xht", "css", "txt", "text", "xml", "js", "mjs":
            return mimeType(forMemberPath: path) + "; charset=utf-8"
        default:
            return mimeType(forMemberPath: path)
        }
    }

    /// True when the member is an HTML article that must receive the security policy.
    public static func isHTML(_ path: String) -> Bool {
        switch fileExtension(of: path) {
        case "html", "htm", "xhtml", "xht":
            return true
        default:
            return false
        }
    }

    /// True when the member is a stylesheet.
    public static func isCSS(_ path: String) -> Bool {
        fileExtension(of: path) == "css"
    }

    /// True when the member would be an executable script type on a regular web origin.
    /// Such members are always served as inert `text/plain`.
    public static func isJavaScript(_ path: String) -> Bool {
        switch fileExtension(of: path) {
        case "js", "mjs":
            return true
        default:
            return false
        }
    }

    private static func fileExtension(of path: String) -> String {
        let separators = CharacterSet(charactersIn: "/\\")
        let name = path.components(separatedBy: separators).last ?? path
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        let suffix = name[name.index(after: dot)...]
        return suffix.lowercased()
    }
}
