import AppKit
import Combine

extension Notification.Name {
    /// Posted by a reader window after document state changes that influence
    /// menu titles, checkmarks or enabled states.
    static let chimReaderStateDidChange = Notification.Name("chim.readerStateDidChange")
}

/// Imperative refresh bridge for the SwiftUI command menus.
///
/// Command bodies read language, recent documents and the focused window.
/// This relay makes SwiftUI re-evaluate them when a notification changes one
/// of those inputs, in addition to Observation of the models themselves.
@MainActor
final class MenuBarRelay: ObservableObject {
    static let shared = MenuBarRelay()

    private var observers: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            .chimLanguageDidChange,
            .chimRecentDocumentsDidChange,
            .chimReaderStateDidChange,
            NSWindow.didBecomeKeyNotification,
            NSWindow.didBecomeMainNotification,
            NSWindow.didResignKeyNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
            NSWindow.willCloseNotification,
        ]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.objectWillChange.send()
                }
            })
        }
    }

    /// Asks every command body that observes the relay to rebuild its menus.
    func documentStateDidChange() {
        objectWillChange.send()
    }
}
