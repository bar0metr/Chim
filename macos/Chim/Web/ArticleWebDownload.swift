import AppKit
import Foundation

/// A validated archive member proposed for saving to a user-chosen location.
public struct ArticleDownloadProposal: Equatable, Sendable {
    /// Canonical archive member path (for example `/file/unattended.oszone.net.7z`).
    public let member: String
    /// Sanitized filename suggested in the save panel.
    public let suggestedFilename: String
    /// The validated `chim://` URL requested by the download pipeline.
    public let sourceURL: URL

    public init(member: String, suggestedFilename: String, sourceURL: URL) {
        self.member = member
        self.suggestedFilename = suggestedFilename
        self.sourceURL = sourceURL
    }
}

/// Lifecycle of a deliberate same-book attachment download.
public enum ArticleWebDownloadEvent: Equatable, Sendable {
    /// The download was accepted by WebKit; the destination has not been chosen yet.
    case started(ArticleDownloadProposal)
    /// The bytes were written to the location the user confirmed.
    case finished(ArticleDownloadProposal, destination: URL)
    /// The user dismissed the save panel (or the download was cancelled before finishing).
    case cancelled(ArticleDownloadProposal)
    /// Writing or fetching the member failed.
    case failed(ArticleDownloadProposal, message: String)
}

/// Native save-panel presentation for archive attachments.
@MainActor
public enum ArticleWebDownload {
    /// Resolves the destination for a download. `nil` means the user cancelled.
    public typealias DestinationChooser = @MainActor (ArticleDownloadProposal, NSWindow?) async -> URL?

    /// Presents a native `NSSavePanel` with the sanitized suggested filename.
    ///
    /// The panel is attached as a sheet to `window` when it is visible, otherwise it runs
    /// app-modally. The returned URL is only ever a location the user explicitly confirmed;
    /// cancellation returns `nil` and no file is written.
    public static func chooseDestination(
        for proposal: ArticleDownloadProposal,
        window: NSWindow?
    ) async -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = proposal.suggestedFilename
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.allowsOtherFileTypes = false

        let anchor = window ?? NSApp?.keyWindow ?? NSApp?.mainWindow
        return await withCheckedContinuation { (continuation: CheckedContinuation<URL?, Never>) in
            let completion: (NSApplication.ModalResponse) -> Void = { response in
                continuation.resume(returning: response == .OK ? panel.url : nil)
            }
            if let anchor, anchor.isVisible {
                panel.beginSheetModal(for: anchor, completionHandler: completion)
            } else {
                panel.begin(completionHandler: completion)
            }
        }
    }
}
