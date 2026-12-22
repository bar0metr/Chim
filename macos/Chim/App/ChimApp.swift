import AppKit
import SwiftUI

@main
struct ChimApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var menuRelay = MenuBarRelay.shared

    init() {
        // Taking AppSettings.shared applies the persisted interface language
        // before any window or command menu is constructed. A clean install
        // is English even when macOS prefers another language.
        _ = AppSettings.shared
        _ = LanguageStore.shared
    }

    var body: some Scene {
        WindowGroup(id: ReaderWindowRouter.windowGroupID, for: DocumentLaunch.self) { $launch in
            ReaderWindowHost(launch: launch)
        } defaultValue: {
            DocumentLaunch.welcome
        }
        .defaultSize(width: 1040, height: 720)
        .commands {
            ChimCommands(relay: menuRelay)
        }

        Settings {
            SettingsView()
        }
        .defaultSize(width: 660, height: 500)
    }
}
