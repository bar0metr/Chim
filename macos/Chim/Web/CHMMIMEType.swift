import Foundation

/// Content-type registry for archive members served through `chim://`.
///
/// HTML and CSS always carry an explicit UTF-8 charset. Binary assets are served untouched with
/// their bare media type. Scripts are deliberately served inert as `text/plain`; page JavaScript
/// is disabled in every `ArticleWebView` and the injected CSP forbids script execution.
public enum CHMMIMEType {
    /// What a main-frame navigation to an archive member should do.
    public enum MainFrameDisposition: Equatable, Sendable {
        /// Show the member in the article WebView (HTML, images, plain text, PDF).
        case render
        /// Never render the member as a document: save it through a user-chosen destination.
        case download
    }

    /// Returns the bare media type (no parameters) for a member path.
    public static func mimeType(forMemberPath path: String) -> String {
        switch fileExtension(of: path) {
        case "html", "htm", "xhtml", "xht", "shtml":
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
        case "pdf":
            return "application/pdf"
        default:
            return "application/octet-stream"
        }
    }

    /// Returns the full `Content-Type` value including the explicit UTF-8 charset for text types.
    public static func contentType(forMemberPath path: String) -> String {
        switch fileExtension(of: path) {
        case "html", "htm", "xhtml", "xht", "shtml", "css", "txt", "text", "xml", "js", "mjs":
            return mimeType(forMemberPath: path) + "; charset=utf-8"
        default:
            return mimeType(forMemberPath: path)
        }
    }

    /// True when the member is an HTML article that must receive the security policy.
    public static func isHTML(_ path: String) -> Bool {
        switch fileExtension(of: path) {
        case "html", "htm", "xhtml", "xht", "shtml":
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

    // MARK: - Main-frame render vs attachment

    /// Members that can be shown safely as a top-level document in the hardened WebView:
    /// HTML articles, plain text, images and PDF. Everything else, including scripts, styles,
    /// fonts, archives, executables and unknown octet-stream data, is an attachment.
    private static let renderableMainFrameExtensions: Set<String> = [
        "html", "htm", "xhtml", "xht", "shtml",
        "txt", "text",
        "png", "jpg", "jpeg", "jpe", "gif", "bmp", "webp", "ico", "svg",
        "pdf"
    ]

    /// True when a main-frame navigation to this member may be rendered as a document.
    ///
    /// Extensionless member names follow the document layer's shared page-like classification
    /// (`ArchivePath.isPageLike`): CHM books commonly store HTML topics without an extension and
    /// the provider transcodes them as HTML pages. Files with an unknown extension are still
    /// octet-stream attachments.
    public static func isRenderableMainFrame(_ path: String) -> Bool {
        let ext = fileExtension(of: path)
        if ext.isEmpty { return true }
        return renderableMainFrameExtensions.contains(ext)
    }

    /// True when the member must never be rendered as an article and is only offered for saving.
    public static func isAttachment(_ path: String) -> Bool {
        !isRenderableMainFrame(path)
    }

    /// Pure main-frame navigation policy: an explicit download request (context menu
    /// "Download Linked File", `<a download>`) always wins; otherwise only attachments download.
    public static func mainFrameDisposition(
        forMemberPath path: String,
        shouldPerformDownload: Bool
    ) -> MainFrameDisposition {
        if shouldPerformDownload || isAttachment(path) {
            return .download
        }
        return .render
    }

    // MARK: - Suggested download filename

    /// Sanitized save-panel filename derived from the last non-empty member path component.
    /// Percent escapes are already decoded in canonical member paths.
    public static func suggestedFilename(forMemberPath path: String) -> String {
        let separators = CharacterSet(charactersIn: "/\\")
        let component = path.components(separatedBy: separators).last(where: { !$0.isEmpty }) ?? ""
        return sanitizedFilename(component)
    }

    /// Makes `raw` safe as a single suggested file name: drops control characters, replaces path
    /// separators and ":" with "_", removes leading dots, trims whitespace and caps the length.
    /// It never invents a directory; an empty result becomes "attachment".
    public static func sanitizedFilename(_ raw: String) -> String {
        var name = ""
        for scalar in raw.unicodeScalars {
            if scalar.properties.generalCategory == .control { continue }
            switch scalar.value {
            case 0x2F, 0x5C, 0x3A:
                name.append("_")
            default:
                name.unicodeScalars.append(scalar)
            }
        }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") {
            name.removeFirst()
        }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return "attachment" }
        if name.count > 200 {
            name = String(name.prefix(200))
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        }
        return name.isEmpty ? "attachment" : name
    }

    private static func fileExtension(of path: String) -> String {
        let separators = CharacterSet(charactersIn: "/\\")
        let name = path.components(separatedBy: separators).last ?? path
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        let suffix = name[name.index(after: dot)...]
        return suffix.lowercased()
    }
}
