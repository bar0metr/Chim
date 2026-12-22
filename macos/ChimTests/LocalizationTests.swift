import Observation
import XCTest
@testable import Chim

@MainActor
final class LocalizationTests: XCTestCase {
    // MARK: - Catalog

    /// `#filePath` points at this source file inside the checkout, so the test
    /// reads the committed String Catalog directly and needs no bundle resources.
    private static var catalogURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // ChimTests
            .deletingLastPathComponent() // macos
            .deletingLastPathComponent() // repository root
            .appendingPathComponent("macos/Chim/Resources/Localizable.xcstrings")
    }

    private static var appSourceRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Chim")
    }

    /// Keys whose Russian text is intentionally identical to the English
    /// source (proper names, charset IDs, URLs and other untranslatable values).
    private static let intentionallyUnchangedKeys: Set<String> = [
        "encoding.utf8", "encoding.utf16LE", "encoding.utf16BE",
        "encoding.windows1250", "encoding.windows1251", "encoding.windows1252", "encoding.windows1253",
        "encoding.windows1254", "encoding.windows1255", "encoding.windows1256", "encoding.windows1257",
        "encoding.windows1258",
        "encoding.koi8r", "encoding.koi8u", "encoding.ibm866", "encoding.iso88591", "encoding.iso88595",
        "encoding.shiftjis", "encoding.gb18030", "encoding.big5", "encoding.euckr",
        "English", "Русский", "Chim", "GitHub", "MIT License", "bar0metr"
    ]

    private func loadCatalog() throws -> [String: [String: String]] {
        let data = try Data(contentsOf: Self.catalogURL)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any], "catalog is not a JSON object")
        let strings = try XCTUnwrap(json["strings"] as? [String: Any], "catalog has no strings dictionary")
        var result: [String: [String: String]] = [:]
        for (key, rawEntry) in strings {
            let entry = try XCTUnwrap(rawEntry as? [String: Any], "entry for \(key) is not an object")
            let localizations = try XCTUnwrap(entry["localizations"] as? [String: Any], "no localizations for \(key)")
            var values: [String: String] = [:]
            for (language, rawLocalization) in localizations {
                let unit = try XCTUnwrap(
                    (rawLocalization as? [String: Any])?["stringUnit"] as? [String: Any],
                    "no stringUnit for \(language): \(key)"
                )
                values[language] = try XCTUnwrap(unit["value"] as? String, "no value for \(language): \(key)")
            }
            result[key] = values
        }
        return result
    }

    func testCatalogUsesEnglishSourceLanguageWithExplicitEnglishAndRussianEntries() throws {
        let data = try Data(contentsOf: Self.catalogURL)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["sourceLanguage"] as? String, "en")
        XCTAssertEqual(json["version"] as? String, "1.0")

        let catalog = try loadCatalog()
        XCTAssertFalse(catalog.isEmpty, "catalog must not be empty")
        for (key, values) in catalog {
            XCTAssertFalse(key.isEmpty)
            XCTAssertEqual(Set(values.keys), ["en", "ru"], "key must have exactly en and ru: \(key)")
            let english = try XCTUnwrap(values["en"])
            XCTAssertFalse(english.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "empty English value: \(key)")
            if english != key {
                // Display text normally equals its English source key. Only the
                // engine's semantic `encoding.*` keys map to a display name.
                XCTAssertTrue(
                    key.hasPrefix("encoding."),
                    "English value differs from the source key outside semantic encoding keys: \(key)"
                )
            }
            let russian = try XCTUnwrap(values["ru"])
            XCTAssertFalse(russian.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "empty Russian value: \(key)")
            if !Self.intentionallyUnchangedKeys.contains(key) {
                XCTAssertNotEqual(russian, english, "Russian value is still the English source: \(key)")
            }
            XCTAssertEqual(
                formatSpecifiers(in: english).sorted(),
                formatSpecifiers(in: russian).sorted(),
                "format specifiers differ between English and Russian: \(key)"
            )
        }
    }

    func testEveryLiteralLocalizationKeyInAppSourcesExistsInCatalog() throws {
        let catalog = try loadCatalog()
        let fm = FileManager.default
        let enumerator = try XCTUnwrap(fm.enumerator(at: Self.appSourceRoot, includingPropertiesForKeys: nil))
        let pattern = try NSRegularExpression(pattern: #"L10n\.string\(\s*"((?:[^"\\]|\\.)*)""#)
        var foundKeys = 0
        var missing: [String] = []

        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let source = try String(contentsOf: url, encoding: .utf8)
            let nsSource = source as NSString
            let matches = pattern.matches(in: source, range: NSRange(location: 0, length: nsSource.length))
            for match in matches {
                let raw = nsSource.substring(with: match.range(at: 1))
                let key = raw
                    .replacingOccurrences(of: #"\""#, with: "\"")
                    .replacingOccurrences(of: #"\\"# , with: "\\")
                foundKeys += 1
                if catalog[key] == nil {
                    missing.append("\(url.lastPathComponent): \(key)")
                }
            }
        }

        XCTAssertGreaterThan(foundKeys, 0, "no L10n.string literals found; source root is wrong")
        XCTAssertEqual(missing, [], "localization keys missing from Localizable.xcstrings:\n\(missing.joined(separator: "\n"))")
    }

    func testModelProvidedLocalizationKeysExistInCatalog() throws {
        let catalog = try loadCatalog()
        for tab in SettingsTab.allCases {
            XCTAssertNotNil(catalog[tab.titleKey], "missing tab title key: \(tab.titleKey)")
        }
        XCTAssertNotNil(catalog[LicenseInfo.chim.summaryKey])
        for document in LicenseInfo.chim.documents {
            XCTAssertNotNil(catalog[document.titleKey], "missing license document key: \(document.titleKey)")
        }
    }

    // MARK: - Runtime resolution and switching

    func testCleanLanguageStoreDefaultsToEnglishEvenWhenMacOSPrefersRussian() {
        let suiteName = "ChimTests.Localization.defaults.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(["ru"], forKey: "AppleLanguages")
        defaults.set("ru_RU", forKey: "AppleLocale")

        XCTAssertEqual(AppLanguage.persisted(in: defaults), .english)
        XCTAssertEqual(LanguageStore(defaults: defaults).language, .english)
    }

    func testExplicitLanguageSelectionIsPersistedAndRestored() {
        let suiteName = "ChimTests.Localization.persist.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let originalLanguage = LanguageStore.shared.language
        defer { LanguageStore.shared.setLanguage(originalLanguage) }

        let store = LanguageStore(defaults: defaults)
        XCTAssertEqual(store.language, .english)
        store.setLanguage(.russian)
        XCTAssertEqual(store.language, .russian)
        XCTAssertEqual(defaults.string(forKey: AppLanguage.storageKey), "ru")
        XCTAssertEqual(LanguageStore(defaults: defaults).language, .russian)

        // Unknown stored values fall back to English instead of crashing.
        defaults.set("de", forKey: AppLanguage.storageKey)
        XCTAssertEqual(LanguageStore(defaults: defaults).language, .english)
    }

    func testL10nSwitchesBetweenEnglishAndRussianAtRuntimeWithoutRestart() throws {
        let originalLanguage = LanguageStore.shared.language
        let originalBundle = L10n.resourceBundle
        let bundleURL = try makeTestResourceBundle()
        defer {
            L10n.resourceBundle = originalBundle
            LanguageStore.shared.setLanguage(originalLanguage)
            try? FileManager.default.removeItem(at: bundleURL)
        }
        let bundle = try XCTUnwrap(Bundle(url: bundleURL), "could not load test resource bundle")
        L10n.resourceBundle = bundle

        LanguageStore.shared.setLanguage(.english)
        XCTAssertEqual(L10n.language, .english)
        XCTAssertEqual(L10n.string("General"), "General")
        XCTAssertEqual(L10n.string("Reading"), "Reading")
        XCTAssertEqual(L10n.string("About"), "About")
        XCTAssertEqual(L10n.string("Version %@ (Build %@)", "0.1.0", "42"), "Version 0.1.0 (Build 42)")
        XCTAssertEqual(L10n.string("Created by %@", "Nikita Parfenovich"), "Created by Nikita Parfenovich")

        let changeExpectation = expectation(forNotification: .chimLanguageDidChange, object: LanguageStore.shared)
        LanguageStore.shared.setLanguage(.russian)
        wait(for: [changeExpectation], timeout: 1.0)

        XCTAssertEqual(L10n.language, .russian)
        XCTAssertEqual(L10n.string("General"), "Основные")
        XCTAssertEqual(L10n.string("Reading"), "Чтение")
        XCTAssertEqual(L10n.string("About"), "О программе")
        XCTAssertEqual(L10n.string("Version %@ (Build %@)", "0.1.0", "42"), "Версия 0.1.0 (сборка 42)")
        XCTAssertEqual(L10n.string("Created by %@", "Nikita Parfenovich"), "Автор: Nikita Parfenovich")
        XCTAssertEqual(L10n.string("Native macOS CHM reader. No analytics or tracking."),
                       "Нативный читатель CHM для macOS. Без аналитики и отслеживания.")

        LanguageStore.shared.setLanguage(.english)
        XCTAssertEqual(L10n.string("General"), "General")
        XCTAssertEqual(L10n.string("Version %@ (Build %@)", "0.1.0", "42"), "Version 0.1.0 (Build 42)")
    }

    func testL10nStringRegistersObservationSoSwiftUIRefreshesInPlace() {
        let originalLanguage = LanguageStore.shared.language
        defer { LanguageStore.shared.setLanguage(originalLanguage) }
        LanguageStore.shared.setLanguage(.english)

        let flag = Flag()
        withObservationTracking {
            _ = L10n.string("General")
        } onChange: {
            flag.value = true
        }
        XCTAssertFalse(flag.value)
        LanguageStore.shared.setLanguage(.russian)
        XCTAssertTrue(flag.value, "L10n.string must read LanguageStore.shared.language on the main thread so SwiftUI bodies invalidate in place")
    }

    func testUnknownKeysAndBookTextFallBackToTheSourceVerbatim() throws {
        let originalLanguage = LanguageStore.shared.language
        let originalBundle = L10n.resourceBundle
        let bundleURL = try makeTestResourceBundle()
        defer {
            L10n.resourceBundle = originalBundle
            LanguageStore.shared.setLanguage(originalLanguage)
            try? FileManager.default.removeItem(at: bundleURL)
        }
        L10n.resourceBundle = try XCTUnwrap(Bundle(url: bundleURL))
        LanguageStore.shared.setLanguage(.russian)

        XCTAssertEqual(L10n.string("A key that does not exist"), "A key that does not exist")
        XCTAssertEqual(L10n.string("Hello %@", "Мир"), "Hello Мир")
        // Book text is never passed through the catalog; unknown text stays intact.
        XCTAssertEqual(L10n.string("Обзор"), "Обзор")
        XCTAssertEqual(L10n.string("Введение"), "Введение")
        XCTAssertEqual(L10n.string("https://github.com/bar0metr/Chim"), "https://github.com/bar0metr/Chim")

        // A bundle without compiled resources falls back to English source keys.
        let emptyBundle = try XCTUnwrap(Bundle(for: type(of: self)))
        XCTAssertEqual(L10n.localizedTemplate(for: "General", language: .russian, in: emptyBundle), "General")
        XCTAssertEqual(L10n.localizedTemplate(for: "General", language: .english, in: emptyBundle), "General")
    }

    func testLanguageStorePostsChangeNotificationOnlyWhenLanguageChanges() {
        let originalLanguage = LanguageStore.shared.language
        defer { LanguageStore.shared.setLanguage(originalLanguage) }

        LanguageStore.shared.setLanguage(.english)
        let unchanged = expectation(forNotification: .chimLanguageDidChange, object: LanguageStore.shared)
        unchanged.isInverted = true
        LanguageStore.shared.setLanguage(.english)
        wait(for: [unchanged], timeout: 0.2)

        let changed = expectation(forNotification: .chimLanguageDidChange, object: LanguageStore.shared)
        LanguageStore.shared.setLanguage(.russian)
        wait(for: [changed], timeout: 1.0)
        XCTAssertEqual(L10n.language, .russian)
    }

    func testAppLanguageMetadata() {
        XCTAssertEqual(AppLanguage.allCases, [.english, .russian])
        XCTAssertEqual(AppLanguage.english.code, "en")
        XCTAssertEqual(AppLanguage.russian.code, "ru")
        XCTAssertEqual(AppLanguage.english.nativeName, "English")
        XCTAssertEqual(AppLanguage.russian.nativeName, "Русский")
    }

    // MARK: - Helpers

    /// Builds a real `.bundle` on disk with `en.lproj` and `ru.lproj`
    /// Localizable.strings generated from the committed catalog values. This
    /// exercises the same explicit-lproj lookup path used for the compiled catalog.
    private func makeTestResourceBundle() throws -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("ChimLocalizationTests-\(UUID().uuidString).bundle", isDirectory: true)
        let contents = root.appendingPathComponent("Contents", isDirectory: true)
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        try fm.createDirectory(at: resources.appendingPathComponent("en.lproj"), withIntermediateDirectories: true)
        try fm.createDirectory(at: resources.appendingPathComponent("ru.lproj"), withIntermediateDirectories: true)

        let info: [String: Any] = [
            "CFBundleIdentifier": "com.nikitaparfenovich.Chim.LocalizationTests",
            "CFBundlePackageType": "BNDL",
            "CFBundleDevelopmentRegion": "en"
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))

        let catalog = try loadCatalog()
        for language in ["en", "ru"] {
            var table: [String: String] = [:]
            for (key, values) in catalog {
                table[key] = values[language] ?? key
            }
            let data = try PropertyListSerialization.data(fromPropertyList: table, format: .xml, options: 0)
            try data.write(to: resources.appendingPathComponent("\(language).lproj/Localizable.strings"))
        }
        return root
    }

    private func formatSpecifiers(in string: String) -> [String] {
        let pattern = #"%(?:\d+\$)?[-+0#']*(?:\d+|\*)?(?:\.(?:\d+|\*))?(?:hh|h|ll|l|q|L|z|t|j)?[@dDiuUxXoOfeEgGcCsSpaAF%]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let nsString = string as NSString
        return regex.matches(in: string, range: NSRange(location: 0, length: nsString.length))
            .map { nsString.substring(with: $0.range) }
    }
}

/// Reference box for Observation callbacks that outlive the tracking call.
private final class Flag: @unchecked Sendable {
    var value = false
}
