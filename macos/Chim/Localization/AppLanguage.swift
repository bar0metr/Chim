import Foundation

/// The two interface languages Chim ships. Raw values are the stable codes used
/// on disk and for resolving `en.lproj` / `ru.lproj` resources.
public enum AppLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    case english = "en"
    case russian = "ru"

    /// UserDefaults key holding the explicit interface language selection.
    public static let storageKey = "chim.settings.interfaceLanguage"

    public var id: String { rawValue }

    /// Stable language code (`en`, `ru`); also the `.lproj` folder name.
    public var code: String { rawValue }

    /// Language name written in that language. Language names are proper names
    /// and stay the same in every interface language.
    public var nativeName: String {
        switch self {
        case .english: return "English"
        case .russian: return "Русский"
        }
    }

    /// Locale used to format numbers substituted into localized templates.
    public var locale: Locale {
        switch self {
        case .english: return Locale(identifier: "en_US")
        case .russian: return Locale(identifier: "ru_RU")
        }
    }

    /// The persisted explicit selection, or English when nothing was chosen yet.
    /// A clean install starts in English even when macOS prefers another language.
    public static func persisted(in defaults: UserDefaults) -> AppLanguage {
        guard let raw = defaults.string(forKey: storageKey),
              let language = AppLanguage(rawValue: raw) else {
            return .english
        }
        return language
    }
}
