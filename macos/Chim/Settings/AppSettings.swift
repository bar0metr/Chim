import Foundation
import Observation

/// Global, persisted Chim preferences.
///
/// Every property writes through to the injected `UserDefaults` immediately.
/// Per-document state lives in ``SavedDocumentStateStore``, not here, so books
/// never leak state into each other or into global preferences.
@MainActor
@Observable
public final class AppSettings {
    public enum DefaultsKey {
        public static let interfaceLanguage = AppLanguage.storageKey
        public static let restoreLastTopicAndScroll = "chim.settings.restoreLastTopicAndScroll"
        public static let rememberEncodingOverrides = "chim.settings.rememberEncodingOverrides"
        public static let defaultZoom = "chim.settings.defaultZoom"
        public static let revealCurrentTopic = "chim.settings.revealCurrentTopic"
        public static let showSidebarInNewWindows = "chim.settings.showSidebarInNewWindows"
    }

    public static let defaultZoomRange: ClosedRange<Double> = 0.5...3.0
    public static let defaultZoomStep: Double = 0.1
    public static let defaultZoomValue: Double = 1.0

    public static let shared = AppSettings()

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let languageSync: @MainActor (AppLanguage) -> Void

    /// Per-document store shared with the reading windows.
    public let documentState: SavedDocumentStateStore

    /// Interface language. English on a clean install; an explicit choice is
    /// persisted and applied immediately to the running app.
    public var interfaceLanguage: AppLanguage {
        didSet {
            guard interfaceLanguage != oldValue else { return }
            defaults.set(interfaceLanguage.rawValue, forKey: DefaultsKey.interfaceLanguage)
            languageSync(interfaceLanguage)
        }
    }

    /// Restore the last topic, fragment and scroll position when reopening a book.
    public var restoreLastTopicAndScroll: Bool {
        didSet {
            guard restoreLastTopicAndScroll != oldValue else { return }
            defaults.set(restoreLastTopicAndScroll, forKey: DefaultsKey.restoreLastTopicAndScroll)
        }
    }

    /// Remember manual encoding overrides per document.
    ///
    /// Turning this off clears saved overrides immediately. Open windows keep
    /// their in-memory choices until they close; the reading layer must check
    /// this flag before writing new overrides.
    public var rememberEncodingOverrides: Bool {
        didSet {
            guard rememberEncodingOverrides != oldValue else { return }
            defaults.set(rememberEncodingOverrides, forKey: DefaultsKey.rememberEncodingOverrides)
            if !rememberEncodingOverrides {
                documentState.clearEncodingOverrides()
            }
        }
    }

    /// Default zoom for newly opened windows (and their web views). Values are
    /// clamped to 0.5...3.0 and rounded to 0.1 steps. Open windows keep their
    /// own zoom.
    public var defaultZoom: Double {
        didSet {
            let normalized = Self.normalizedZoom(defaultZoom)
            if normalized != defaultZoom {
                defaultZoom = normalized
            }
            guard normalized != oldValue else { return }
            defaults.set(normalized, forKey: DefaultsKey.defaultZoom)
        }
    }

    /// Reveal the current topic in the Contents tree.
    public var revealCurrentTopic: Bool {
        didSet {
            guard revealCurrentTopic != oldValue else { return }
            defaults.set(revealCurrentTopic, forKey: DefaultsKey.revealCurrentTopic)
        }
    }

    /// Show the sidebar in new document windows.
    public var showSidebarInNewWindows: Bool {
        didSet {
            guard showSidebarInNewWindows != oldValue else { return }
            defaults.set(showSidebarInNewWindows, forKey: DefaultsKey.showSidebarInNewWindows)
        }
    }

    /// Drives the confirmation alert for clearing saved document state. Not persisted.
    public var isConfirmingClearSavedDocumentState: Bool = false

    /// - Parameters:
    ///   - defaults: Persistence domain. Tests pass an isolated suite.
    ///   - documentState: Per-document store. Defaults to the shared store for
    ///     the standard domain, otherwise a store on the same domain.
    ///   - languageSync: Applies the stored language to the running UI. The
    ///     default updates `LanguageStore.shared`; tests pass a no-op or spy.
    public init(
        defaults: UserDefaults = .standard,
        documentState: SavedDocumentStateStore? = nil,
        languageSync: (@MainActor (AppLanguage) -> Void)? = nil
    ) {
        self.defaults = defaults
        self.languageSync = languageSync ?? { LanguageStore.shared.setLanguage($0) }

        if let documentState {
            self.documentState = documentState
        } else if defaults === UserDefaults.standard {
            self.documentState = SavedDocumentStateStore.shared
        } else {
            self.documentState = SavedDocumentStateStore(defaults: defaults)
        }

        let language = AppLanguage.persisted(in: defaults)
        self.interfaceLanguage = language
        self.restoreLastTopicAndScroll = Self.storedBool(
            in: defaults, key: DefaultsKey.restoreLastTopicAndScroll, default: true)
        self.rememberEncodingOverrides = Self.storedBool(
            in: defaults, key: DefaultsKey.rememberEncodingOverrides, default: true)
        self.defaultZoom = Self.normalizedZoom(
            Self.storedDouble(in: defaults, key: DefaultsKey.defaultZoom, default: Self.defaultZoomValue))
        self.revealCurrentTopic = Self.storedBool(
            in: defaults, key: DefaultsKey.revealCurrentTopic, default: true)
        self.showSidebarInNewWindows = Self.storedBool(
            in: defaults, key: DefaultsKey.showSidebarInNewWindows, default: true)

        // Apply the persisted selection before windows and menus are built.
        self.languageSync(language)
    }

    // MARK: - Clear saved document state

    /// Shows the confirmation alert.
    public func requestClearSavedDocumentState() {
        isConfirmingClearSavedDocumentState = true
    }

    /// Confirms the alert: removes saved positions, expansion state and saved
    /// encoding overrides. Source files and global preferences are untouched.
    public func confirmClearSavedDocumentState() {
        clearSavedDocumentState()
        isConfirmingClearSavedDocumentState = false
    }

    public func cancelClearSavedDocumentState() {
        isConfirmingClearSavedDocumentState = false
    }

    /// Clears all saved document state without asking. Bound to the destructive
    /// confirmation button through ``confirmClearSavedDocumentState()``.
    public func clearSavedDocumentState() {
        documentState.clearAll()
    }

    // MARK: - Default zoom display

    /// "100%" for a zoom factor of 1.0. The percent sign is not translated.
    public static func zoomPercentText(_ zoom: Double) -> String {
        let percent = Int((zoom * 100).rounded())
        return "\(percent)%"
    }

    // MARK: - Default zoom normalization

    /// Clamps to 0.5...3.0 and rounds to the nearest 0.1 step. Infinities clamp
    /// to the nearest bound; NaN falls back to 100%.
    public static func normalizedZoom(_ value: Double) -> Double {
        guard !value.isNaN else { return defaultZoomValue }
        let clamped = min(max(value, defaultZoomRange.lowerBound), defaultZoomRange.upperBound)
        let stepped = (clamped * 10).rounded() / 10
        return min(max(stepped, defaultZoomRange.lowerBound), defaultZoomRange.upperBound)
    }

    // MARK: - Defaults helpers

    private static func storedBool(in defaults: UserDefaults, key: String, default defaultValue: Bool) -> Bool {
        guard defaults.object(forKey: key) != nil else { return defaultValue }
        return defaults.bool(forKey: key)
    }

    private static func storedDouble(in defaults: UserDefaults, key: String, default defaultValue: Double) -> Double {
        guard defaults.object(forKey: key) != nil else { return defaultValue }
        return defaults.double(forKey: key)
    }
}
