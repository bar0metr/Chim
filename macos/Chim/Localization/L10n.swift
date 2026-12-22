import Foundation
import Observation

extension Notification.Name {
    /// Posted on the main thread after the interface language changed.
    public static let chimLanguageDidChange = Notification.Name("chim.languageDidChange")
}

/// Observable holder of the active interface language.
///
/// The selection is explicit: a clean install always uses English, regardless
/// of the macOS preferred language. Views that call `L10n.string` on the main
/// thread observe this store automatically and refresh in place.
@Observable
public final class LanguageStore: @unchecked Sendable {
    public static let shared: LanguageStore = {
        let store = LanguageStore(defaults: .standard)
        L10n.updateLanguageSnapshot(store.language)
        return store
    }()

    /// Active interface language. Mutate through ``setLanguage(_:)``.
    public private(set) var language: AppLanguage

    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.language = AppLanguage.persisted(in: defaults)
    }

    /// Switches the interface language, persists the explicit choice and
    /// notifies observers. Call on the main thread.
    public func setLanguage(_ newLanguage: AppLanguage) {
        let changed = language != newLanguage
        language = newLanguage
        defaults.set(newLanguage.rawValue, forKey: AppLanguage.storageKey)
        L10n.updateLanguageSnapshot(newLanguage)
        if changed {
            NotificationCenter.default.post(name: .chimLanguageDidChange, object: self)
        }
    }
}

/// Runtime localization backed by the compiled String Catalog.
///
/// Keys are the English source strings. Translations are loaded from the
/// explicit `en.lproj` / `ru.lproj` resources inside ``resourceBundle``; the
/// system preferred language is never consulted. A missing translation falls
/// back to the key, which is the English source text.
public enum L10n {
    /// Bundle that contains the compiled `Localizable.strings` resources.
    /// Overridable for previews and tests; the app keeps the default.
    nonisolated(unsafe) public static var resourceBundle: Bundle = .main

    private static let snapshotLock = NSLock()
    nonisolated(unsafe) private static var snapshotLanguage: AppLanguage = .english

    /// Active interface language. Reading this inside a SwiftUI `body` through
    /// ``string(_:_:)`` registers Observation on `LanguageStore.shared`.
    public static var language: AppLanguage {
        if Thread.isMainThread {
            return LanguageStore.shared.language
        }
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return snapshotLanguage
    }

    /// Returns the localized template for `key` in the active language.
    ///
    /// Format specifiers follow `String(format:)`. Arguments are substituted
    /// using the active language's locale. With no arguments the template is
    /// returned unchanged, so literal percent signs are safe.
    public static func string(_ key: String, _ arguments: CVarArg...) -> String {
        let activeLanguage = language
        let template = localizedTemplate(for: key, language: activeLanguage, in: resourceBundle)
        guard !arguments.isEmpty else { return template }
        return String(format: template, locale: activeLanguage.locale, arguments: arguments)
    }

    /// Resolves `key` from the explicit language folder of `bundle`, falling
    /// back to the English source key. Exposed for tests and diagnostics.
    public static func localizedTemplate(for key: String, language: AppLanguage, in bundle: Bundle) -> String {
        if let path = bundle.path(forResource: language.code, ofType: "lproj"),
           let languageBundle = Bundle(path: path) {
            let value = languageBundle.localizedString(forKey: key, value: key, table: nil)
            if !value.isEmpty { return value }
        }
        return key
    }

    static func updateLanguageSnapshot(_ language: AppLanguage) {
        snapshotLock.lock()
        snapshotLanguage = language
        snapshotLock.unlock()
    }
}
