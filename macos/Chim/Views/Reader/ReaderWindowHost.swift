import AppKit
import SwiftUI

/// Root SwiftUI content of one native reader window.
///
/// Each window owns a `ReaderWindowCoordinator` for its entire lifetime and
/// publishes it as the focused scene value so the command menus can act on
/// the active reader.
struct ReaderWindowHost: View {
    @State private var coordinator: ReaderWindowCoordinator

    init(launch: DocumentLaunch) {
        _coordinator = State(initialValue: ReaderWindowCoordinator(launch: launch))
    }

    var body: some View {
        ReaderWindowContent(coordinator: coordinator)
            .background(WindowAccessor { window in
                coordinator.attach(window: window)
            })
            .focusedSceneValue(\.readerWindow, coordinator)
            .modifier(ReaderRootInstallers())
            .navigationTitle(coordinator.windowTitle)
            .navigationSubtitle(coordinator.windowSubtitle)
            .onDisappear {
                coordinator.close()
            }
    }
}

/// Installs process-wide handlers that need SwiftUI environment actions,
/// and receives file URLs as a fallback to the app delegate.
private struct ReaderRootInstallers: ViewModifier {
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content
            .installsSettingsOpener()
            .onOpenURL { url in
                ReaderWindowRouter.shared.route(urls: [url])
            }
            .onAppear {
                ReaderWindowRouter.shared.installOpenWindowHandler {
                    // Always open a plain welcome window. The router presents
                    // its queued launch into this window when it registers.
                    openWindow(id: ReaderWindowRouter.windowGroupID)
                }
            }
    }
}

/// Reports the NSWindow hosting the SwiftUI content, including when SwiftUI
/// moves the view into its window after creation.
private struct WindowAccessor: NSViewRepresentable {
    let onWindow: @MainActor (NSWindow) -> Void

    func makeNSView(context: Context) -> WindowProbeView {
        let view = WindowProbeView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: WindowProbeView, context: Context) {
        nsView.onWindow = onWindow
        nsView.reportWindowIfAvailable()
    }
}

final class WindowProbeView: NSView {
    var onWindow: (@MainActor (NSWindow) -> Void)?
    private var reportedWindow: ObjectIdentifier?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        reportWindowIfAvailable()
    }

    func reportWindowIfAvailable() {
        guard let window else { return }
        let identity = ObjectIdentifier(window)
        guard reportedWindow != identity else { return }
        reportedWindow = identity
        let callback = onWindow
        // Let SwiftUI finish configuring the window before attaching.
        Task { @MainActor in
            callback?(window)
        }
    }
}
