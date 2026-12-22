import AppKit
import Foundation

/// Application icon shown on the About tab.
public enum AboutIcon {
    /// Uses the icon bundled with the app (`AppIcon.icns`) when present, and
    /// otherwise asks AppKit for the running application's icon. The bundled
    /// resource keeps previews and off-screen renders deterministic.
    @MainActor
    public static func image(in bundle: Bundle = .main) -> NSImage {
        if let url = bundle.url(forResource: "AppIcon", withExtension: "icns"),
           let icon = NSImage(contentsOf: url) {
            return icon
        }
        return NSApplication.shared.applicationIconImage
    }
}

/// Product identity, authorship and contact details shown on the About tab.
public struct AboutContent: Sendable, Equatable {
    /// The single configurable contact address used for the email button.
    public static let contactEmail = "bar0metr.crazy@yandex.com"
    /// Public project page.
    public static let projectURL = URL(string: "https://github.com/bar0metr/Chim")!
    /// Product name, author name, handle and copyright year are proper names
    /// and stay unchanged in every interface language.
    public static let shared = AboutContent(
        appName: "Chim",
        authorName: "Nikita Parfenovich",
        handle: "bar0metr",
        copyrightYear: "2026",
        contactEmail: contactEmail,
        projectURL: projectURL
    )

    public let appName: String
    public let authorName: String
    public let handle: String
    public let copyrightYear: String
    public let contactEmail: String
    public let projectURL: URL

    public init(
        appName: String,
        authorName: String,
        handle: String,
        copyrightYear: String,
        contactEmail: String,
        projectURL: URL
    ) {
        self.appName = appName
        self.authorName = authorName
        self.handle = handle
        self.copyrightYear = copyrightYear
        self.contactEmail = contactEmail
        self.projectURL = projectURL
    }

    /// `mailto:` URL derived from ``contactEmail``.
    public var emailURL: URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = contactEmail
        return components.url
    }
}

/// Version and build numbers read from the app bundle's Info.plist.
public struct AboutVersion: Equatable, Sendable {
    public let shortVersion: String
    public let build: String

    public init(shortVersion: String, build: String) {
        self.shortVersion = shortVersion
        self.build = build
    }

    /// Reads `CFBundleShortVersionString` and `CFBundleVersion`. Missing or
    /// empty values fall back to the release baseline (`0.1.0`, build `1`)
    /// so previews and unconfigured test bundles still render.
    public init(bundle: Bundle = .main) {
        let short = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let buildNumber = (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.shortVersion = (short?.isEmpty == false) ? short! : "0.1.0"
        self.build = (buildNumber?.isEmpty == false) ? buildNumber! : "1"
    }
}

/// Configurable description of the shipped license and third-party notices.
///
/// Chim's original code is MIT-licensed (copyright 2026 Nikita Parfenovich).
/// CHMLib is vendored as a separate third-party component under LGPL 2.1 or
/// later; its notice and the full license text ship offline alongside the MIT
/// text.
public struct LicenseInfo: Sendable, Equatable {
    public struct Document: Identifiable, Sendable, Equatable {
        /// Stable identifier used by the viewer's picker.
        public let id: String
        /// Localization key for the document title.
        public let titleKey: String
        /// Resource base name inside the bundle (`.txt` extension).
        public let resourceName: String
        public let resourceExtension: String

        public init(id: String, titleKey: String, resourceName: String, resourceExtension: String = "txt") {
            self.id = id
            self.titleKey = titleKey
            self.resourceName = resourceName
            self.resourceExtension = resourceExtension
        }
    }

    /// Actual license name, shown unchanged in every language.
    public let name: String
    /// Localization key for the one-line summary.
    public let summaryKey: String
    /// Offline documents shown by the license viewer, in display order.
    public let documents: [Document]

    public init(name: String, summaryKey: String, documents: [Document]) {
        self.name = name
        self.summaryKey = summaryKey
        self.documents = documents
    }

    public static let chim = LicenseInfo(
        name: "MIT License",
        summaryKey: "A permissive license to use, modify and share Chim.",
        documents: [
            Document(id: "license", titleKey: "Chim license", resourceName: "LICENSE"),
            Document(id: "notices", titleKey: "Third-party notices", resourceName: "THIRD_PARTY_NOTICES")
        ]
    )
}

/// Loads bundled offline license documents from the app bundle.
///
/// Files may be copied either into a `Licenses` subdirectory or flat into the
/// resources root; both layouts are supported.
public enum LicenseDocumentLoader {
    public static func url(for document: LicenseInfo.Document, in bundle: Bundle = .main) -> URL? {
        if let url = bundle.url(
            forResource: document.resourceName,
            withExtension: document.resourceExtension,
            subdirectory: "Licenses"
        ) {
            return url
        }
        return bundle.url(forResource: document.resourceName, withExtension: document.resourceExtension)
    }

    public static func text(for document: LicenseInfo.Document, in bundle: Bundle = .main) -> String? {
        guard let url = url(for: document, in: bundle) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}
