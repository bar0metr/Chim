import Observation
import SwiftUI

/// Tabs of the single Settings window.
public enum SettingsTab: String, CaseIterable, Identifiable, Sendable {
    case general
    case reading
    case about

    public var id: String { rawValue }

    /// English source key for the segmented tab title.
    public var titleKey: String {
        switch self {
        case .general: return "General"
        case .reading: return "Reading"
        case .about: return "About"
        }
    }
}

/// Shared state of the Settings window: selected tab plus the route used by
/// menu commands to open or front the window.
@MainActor
@Observable
public final class SettingsNavigation {
    public static let shared = SettingsNavigation()

    /// Selected tab. Persists for the lifetime of the process so reopening
    /// Settings returns to the last tab; `openAboutSettings()` forces About.
    public var selectedTab: SettingsTab

    /// Installed by ``SettingsOpenerModifier``. Opens (or fronts) the Settings
    /// window; when the root uses a custom `Window(id: "settings")` the app can
    /// install `{ openWindow(id: "settings") }` instead.
    @ObservationIgnored public var openWindowHandler: (@MainActor () -> Void)?

    public init(selectedTab: SettingsTab = .general) {
        self.selectedTab = selectedTab
    }

    /// Selects `tab` and asks the host to open/front the Settings window.
    public func open(_ tab: SettingsTab) {
        selectedTab = tab
        openWindowHandler?()
    }

    public func installOpenWindowHandler(_ handler: @escaping @MainActor () -> Void) {
        openWindowHandler = handler
    }
}

/// Routes to the General tab of Settings.
@MainActor
public func openSettings(tab: SettingsTab = .general) {
    SettingsNavigation.shared.open(tab)
}

/// Chim → About Chim: opens Settings directly on the About tab.
@MainActor
public func openAboutSettings() {
    SettingsNavigation.shared.open(.about)
}

/// Installs the SwiftUI `openSettings` action as the Settings window opener.
///
/// Attach once to the root content view when the app declares a `Settings`
/// scene: `SettingsView().installsSettingsOpener()`.
private struct SettingsOpenerModifier: ViewModifier {
    @Environment(\.openSettings) private var openSettings

    func body(content: Content) -> some View {
        content.onAppear {
            let action = openSettings
            SettingsNavigation.shared.installOpenWindowHandler {
                action()
            }
        }
    }
}

public extension View {
    /// Lets ``openAboutSettings()`` and ``openSettings(tab:)`` open or front
    /// the native `Settings` scene through its `openSettings` environment action.
    func installsSettingsOpener() -> some View {
        modifier(SettingsOpenerModifier())
    }
}

/// Single Settings window content: centered segmented selector with
/// General / Reading / About tabs. Compact at 660 × 500 points and resizable
/// so longer Russian copy never clips.
public struct SettingsView: View {
    public let settings: AppSettings
    public let navigation: SettingsNavigation

    @MainActor
    public init(settings: AppSettings = .shared, navigation: SettingsNavigation = .shared) {
        self.settings = settings
        self.navigation = navigation
    }

    public var body: some View {
        @Bindable var navigation = navigation

        VStack(spacing: 0) {
            Picker(L10n.string("Settings section"), selection: $navigation.selectedTab) {
                ForEach(SettingsTab.allCases) { tab in
                    Text(L10n.string(tab.titleKey)).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 320)
            .padding(.top, 18)
            .padding(.bottom, 14)
            .accessibilityLabel(L10n.string("Settings section"))
            .accessibilityIdentifier("settings.tabPicker")

            Divider()

            Group {
                switch navigation.selectedTab {
                case .general:
                    GeneralSettingsView(settings: settings)
                case .reading:
                    ReadingSettingsView(settings: settings)
                case .about:
                    AboutView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 660, idealWidth: 660, minHeight: 500, idealHeight: 500)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
