import AppKit

/// Receives Finder / Open With document events and the Dock reopen action.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var launchCompletedAt: Date?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Start observing language, recents and window key changes before
        // the first menu is built.
        _ = MenuBarRelay.shared
        launchCompletedAt = Date()
    }

    /// Files delivered by Finder, `open -a Chim`, or an Open With request.
    func application(_ application: NSApplication, open urls: [URL]) {
        ReaderWindowRouter.shared.route(urls: urls)
    }

    /// Clicking the Dock icon with no visible windows opens a welcome window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // LaunchServices can send a reopen while the initial window is still
        // being created; do not race the default window at startup.
        if launchCompletedAt == nil || Date().timeIntervalSince(launchCompletedAt ?? Date()) < 1.0 {
            return true
        }
        if !flag {
            ReaderWindowRouter.shared.showWelcomeWindowIfNeeded()
        }
        return true
    }

    /// A reader may stay open with zero windows; File → Open can follow.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
