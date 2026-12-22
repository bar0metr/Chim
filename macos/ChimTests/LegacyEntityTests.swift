import XCTest
@testable import Chim

final class LegacyEntityTests: XCTestCase {
    private let mojibakeObzor = "&Icirc;&aacute;&ccedil;&icirc;&eth;"
    private let mojibakeOtl = "&Icirc;&ograve;&euml;&egrave;&divide;&egrave;&yuml;"
    private let mojibakeMixed = "&Icirc;&ograve;&euml;&egrave;&divide;&egrave;&yuml; Pro-&acirc;&aring;&eth;&ntilde;&egrave;&egrave;"

    // MARK: The exact reference sequence

    func testExactReferenceEntitySequenceRepairsInManualCP1251Context() {
        let manual = LegacyEntityRepair.decodeLabel(mojibakeObzor, encoding: .windows1251, mode: .manual)
        XCTAssertEqual(manual.raw, mojibakeObzor)
        XCTAssertEqual(manual.text, "Обзор")
        XCTAssertEqual(manual.ordinaryText, "Îáçîð")
        XCTAssertTrue(manual.didRepair)
        XCTAssertEqual(manual.repairedRunCount, 1)
        XCTAssertEqual(LegacyEntityRepair.expandEntities(mojibakeObzor), "Îáçîð")

        // Ordinary expansion is idempotent and does not touch already-Unicode text.
        XCTAssertEqual(LegacyEntityRepair.expandEntities("Обзор"), "Обзор")
        XCTAssertEqual(LegacyEntityRepair.expandEntities("&#1054;&#1073;&#1079;&#1086;&#1088;"), "Обзор")

        // Automatic mode without corroboration prefers ordinary Unicode.
        let automaticBare = LegacyEntityRepair.decodeLabels([mojibakeObzor], encoding: .windows1251, mode: .automatic)
        XCTAssertEqual(automaticBare.texts, ["Îáçîð"])
        XCTAssertFalse(automaticBare.labels[0].didRepair)
        XCTAssertEqual(automaticBare.labels[0].repairedRunCount, 0)
        XCTAssertEqual(automaticBare.summary.improvedLabelCount, 1)
        XCTAssertFalse(automaticBare.summary.repairApplied)
        XCTAssertFalse(automaticBare.summary.repairedLabelCount != 0)

        // Automatic with the book locale mapped to the same code page: locale + improvement.
        let automaticLocale = LegacyEntityRepair.decodeLabels(
            [mojibakeObzor],
            encoding: .windows1251,
            mode: .automatic,
            evidence: LegacyRepairEvidence(localeEncoding: .windows1251)
        )
        XCTAssertEqual(automaticLocale.texts, ["Обзор"])
        XCTAssertTrue(automaticLocale.summary.localeAgrees)
        XCTAssertTrue(automaticLocale.summary.repairApplied)
        XCTAssertEqual(automaticLocale.summary.repairedLabelCount, 1)
        XCTAssertEqual(automaticLocale.summary.titleMatchCount, 0)

        // Locale mapping to a different code page is not corroboration.
        let wrongLocale = LegacyEntityRepair.decodeLabels(
            [mojibakeObzor],
            encoding: .windows1251,
            mode: .automatic,
            evidence: LegacyRepairEvidence(localeEncoding: .windows1252)
        )
        XCTAssertEqual(wrongLocale.texts, ["Îáçîð"])
        XCTAssertFalse(wrongLocale.summary.localeAgrees)
        XCTAssertFalse(wrongLocale.summary.repairApplied)

        // Matching a decoded topic title corroborates repair even without locale evidence.
        let titleMatch = LegacyEntityRepair.decodeLabels(
            [mojibakeObzor],
            encoding: .windows1251,
            mode: .automatic,
            evidence: LegacyRepairEvidence(topicTitles: ["Обзор"])
        )
        XCTAssertEqual(titleMatch.texts, ["Обзор"])
        XCTAssertEqual(titleMatch.summary.titleMatchCount, 1)
        XCTAssertTrue(titleMatch.summary.repairApplied)

        // Repeated improvement across labels corroborates repair without locale or titles.
        let repeated = LegacyEntityRepair.decodeLabels(
            [mojibakeObzor, mojibakeOtl],
            encoding: .windows1251,
            mode: .automatic
        )
        XCTAssertEqual(repeated.texts, ["Обзор", "Отличия"])
        XCTAssertEqual(repeated.summary.improvedLabelCount, 2)
        XCTAssertEqual(repeated.summary.repairedLabelCount, 2)
        XCTAssertTrue(repeated.summary.repairApplied)
        XCTAssertEqual(repeated.summary.mode, .automatic)
        XCTAssertEqual(repeated.summary.encoding, .windows1251)

        // A single improved label plus plain labels is not "repeated improvement".
        let notRepeated = LegacyEntityRepair.decodeLabels(
            [mojibakeObzor, "Обычный текст", "Contacts"],
            encoding: .windows1251,
            mode: .automatic
        )
        XCTAssertEqual(notRepeated.texts, ["Îáçîð", "Обычный текст", "Contacts"])
        XCTAssertEqual(notRepeated.summary.improvedLabelCount, 1)
        XCTAssertFalse(notRepeated.summary.repairApplied)
    }

    func testRawCP1251CorrectUTF8AndUnicodeNumericCyrillicNeedNoRepair() throws {
        // Raw CP1251 bytes decoded once to Unicode.
        let rawCP1251 = encodingTestData(hex: "CE E1 E7 EE F0")
        let rawDecoded = try TextDecoder.decode(rawCP1251, as: .windows1251).text
        XCTAssertEqual(rawDecoded, "Обзор")
        let fromRaw = LegacyEntityRepair.decodeLabel(rawDecoded, encoding: .windows1251, mode: .manual)
        XCTAssertEqual(fromRaw.text, "Обзор")
        XCTAssertFalse(fromRaw.didRepair)
        XCTAssertEqual(fromRaw.ordinaryText, "Обзор")
        let batchRaw = LegacyEntityRepair.decodeLabels([rawDecoded], encoding: .windows1251, mode: .automatic)
        XCTAssertEqual(batchRaw.texts, ["Обзор"])
        XCTAssertEqual(batchRaw.summary.improvedLabelCount, 0)

        // Correct UTF-8 bytes decoded once to Unicode.
        let utf8 = encodingTestData(hex: "D0 9E D0 B1 D0 B7 D0 BE D1 80")
        let utf8Decoded = try TextDecoder.decode(utf8, as: .utf8).text
        XCTAssertEqual(utf8Decoded, "Обзор")
        let fromUTF8 = LegacyEntityRepair.decodeLabel(utf8Decoded, encoding: .windows1251, mode: .manual)
        XCTAssertEqual(fromUTF8.text, "Обзор")
        XCTAssertFalse(fromUTF8.didRepair)

        // Unicode numeric references with code points above the byte range stay untouched.
        for raw in ["&#1054;&#1073;&#1079;&#1086;&#1088;", "&#x41E;&#x431;&#x437;&#x43E;&#x440;", "&#1054;&#x431;&#1079;&#x43E;&#1088;"] {
            let result = LegacyEntityRepair.decodeLabel(raw, encoding: .windows1251, mode: .manual)
            XCTAssertEqual(result.text, "Обзор", raw)
            XCTAssertEqual(result.ordinaryText, "Обзор")
            XCTAssertFalse(result.didRepair, "Unicode numeric Cyrillic must not be treated as legacy bytes: \(raw)")
            XCTAssertEqual(LegacyEntityRepair.expandEntities(raw), "Обзор")
        }
        let automatic = LegacyEntityRepair.decodeLabels(["&#1054;&#1073;&#1079;&#1086;&#1088;"], encoding: .windows1251, mode: .automatic, evidence: LegacyRepairEvidence(localeEncoding: .windows1251))
        XCTAssertEqual(automatic.texts, ["Обзор"])
        XCTAssertEqual(automatic.summary.improvedLabelCount, 0)
        XCTAssertFalse(automatic.labels[0].didRepair)
    }

    func testDecimalAndHexadecimalByteReferenceRunsRepair() {
        let variants = [
            "&#206;&#225;&#231;&#238;&#240;",             // decimal
            "&#xCE;&#xE1;&#xE7;&#xEE;&#xF0;",             // hex, upper
            "&#xce;&#xe1;&#xe7;&#xee;&#xf0;",             // hex, lower
            "&#206;&#xE1;&#231;&#xEE;&#xF0;",             // mixed
            "&#0206;&#0225;&#0231;&#0238;&#0240;",        // leading zeros, decimal
        ]
        for raw in variants {
            let result = LegacyEntityRepair.decodeLabel(raw, encoding: .windows1251, mode: .manual)
            XCTAssertEqual(result.text, "Обзор", "byte reference variant failed: \(raw)")
            XCTAssertTrue(result.didRepair, raw)
            XCTAssertEqual(result.repairedRunCount, 1, raw)
        }
        // Numeric Windows-1252 C1 remapping happens in the ordinary expansion (&#151; is an em dash).
        XCTAssertEqual(LegacyEntityRepair.expandEntities("&#151;"), "—")
        XCTAssertEqual(LegacyEntityRepair.expandEntities("&#128;"), "€")
        XCTAssertEqual(LegacyEntityRepair.expandEntities("&#146;"), "’")
        XCTAssertEqual(LegacyEntityRepair.expandEntities("&#0;"), "\u{FFFD}")
        XCTAssertEqual(LegacyEntityRepair.expandEntities("&#xD800;"), "\u{FFFD}")
        XCTAssertEqual(LegacyEntityRepair.expandEntities("&#x110000;"), "\u{FFFD}")
        // Punctuation-only references are never rewritten into letters under manual CP1251.
        for raw in ["&#151;", "&#128;", "&mdash;", "&euro;", "&hellip;", "&laquo;", "&raquo;", "&copy;", "&nbsp;", "&deg;"] {
            let result = LegacyEntityRepair.decodeLabel(raw, encoding: .windows1251, mode: .manual)
            XCTAssertEqual(result.text, result.ordinaryText, "punctuation changed: \(raw)")
            XCTAssertFalse(result.didRepair, "punctuation repaired: \(raw)")
        }
        // Byte references on either side of a Unicode reference are separate eligible runs; the
        // Unicode reference itself stays intact (ordinary О is not reinterpreted as a byte).
        let mixedRange = LegacyEntityRepair.decodeLabel("&#206;&#1054;&#225;", encoding: .windows1251, mode: .manual)
        XCTAssertEqual(mixedRange.ordinaryText, "ÎОá")
        XCTAssertEqual(mixedRange.text, "ООб")
        XCTAssertTrue(mixedRange.didRepair)
        XCTAssertEqual(mixedRange.repairedRunCount, 2)

        // A Unicode numeric reference next to a byte run never becomes a byte itself.
        let unicodeThenByte = LegacyEntityRepair.decodeLabel("&Icirc;&#1054;&aacute;", encoding: .windows1251, mode: .manual)
        XCTAssertEqual(unicodeThenByte.ordinaryText, "ÎОá")
        XCTAssertEqual(unicodeThenByte.text, "ООб")
        XCTAssertEqual(unicodeThenByte.repairedRunCount, 2)
    }

    // MARK: Genuine text must stay intact

    func testGenuineAccentsPunctuationAndMixedTextStayIntact() {
        let encodings: [TextEncodingID] = [
            .windows1251, .windows1252, .windows1250, .windows1254, .koi8R, .ibm866,
            .iso8859_1, .iso8859_5, .utf8, .utf16LE, .shiftJIS, .gb18030, .big5, .eucKR,
        ]
        for encoding in encodings {
            let cafe = LegacyEntityRepair.decodeLabel("Caf&eacute;", encoding: encoding, mode: .manual)
            XCTAssertEqual(cafe.text, "Café", "Caf&eacute; corrupted under \(encoding.rawValue)")
            XCTAssertFalse(cafe.didRepair, "Caf&eacute; must remain ordinary Unicode under \(encoding.rawValue)")

            let francais = LegacyEntityRepair.decodeLabel("Fran&ccedil;ais", encoding: encoding, mode: .manual)
            XCTAssertEqual(francais.text, "Français", "Fran&ccedil;ais corrupted under \(encoding.rawValue)")
            XCTAssertFalse(francais.didRepair, "Fran&ccedil;ais must remain ordinary Unicode under \(encoding.rawValue)")

            let amp = LegacyEntityRepair.decodeLabel("A &amp; B", encoding: encoding, mode: .manual)
            XCTAssertEqual(amp.text, "A & B", "A &amp; B corrupted under \(encoding.rawValue)")
            XCTAssertFalse(amp.didRepair, "A &amp; B must remain ordinary Unicode under \(encoding.rawValue)")

            let accents = LegacyEntityRepair.decodeLabel("&Eacute;t&eacute;", encoding: encoding, mode: .manual)
            XCTAssertEqual(accents.text, "Été", "glued accented entities corrupted under \(encoding.rawValue)")

            let naive = LegacyEntityRepair.decodeLabel("na&iuml;ve", encoding: encoding, mode: .manual)
            XCTAssertEqual(naive.text, "naïve", "na&iuml;ve corrupted under \(encoding.rawValue)")

            // Literal Unicode text has no references and must pass through unchanged.
            for literal in ["Café", "Français", "naïve", "Über — „Zitat“", "Отличия Pro-версии", "Уже готово", "A & B < C > D \"E\""] {
                let result = LegacyEntityRepair.decodeLabel(literal, encoding: encoding, mode: .manual)
                XCTAssertEqual(result.text, literal, "literal corrupted under \(encoding.rawValue): \(literal)")
                XCTAssertFalse(result.didRepair)
            }

            // Markup delimiters and ordinary named references expand normally.
            let syntax = LegacyEntityRepair.decodeLabel("A &amp; B &lt; C &gt; D &quot;E&quot; &apos;F&apos;", encoding: encoding, mode: .manual)
            XCTAssertEqual(syntax.text, "A & B < C > D \"E\" 'F'")
            XCTAssertFalse(syntax.didRepair)
        }
    }

    func testMixedEnglishAndCyrillicEntityLabelRepairs() {
        let manual = LegacyEntityRepair.decodeLabel(mojibakeMixed, encoding: .windows1251, mode: .manual)
        XCTAssertEqual(manual.text, "Отличия Pro-версии")
        XCTAssertEqual(manual.ordinaryText, "Îòëè÷èÿ Pro-âåðñèè")
        XCTAssertTrue(manual.didRepair)
        XCTAssertEqual(manual.repairedRunCount, 2) // two maximal entity runs around " Pro-"

        let titleMatches = LegacyEntityRepair.decodeLabels(
            [mojibakeMixed],
            encoding: .windows1251,
            mode: .automatic,
            evidence: LegacyRepairEvidence(localeEncoding: .windows1251, topicTitles: ["Отличия Pro-версии"])
        )
        XCTAssertEqual(titleMatches.texts, ["Отличия Pro-версии"])
        XCTAssertEqual(titleMatches.summary.titleMatchCount, 1)

        let literal = LegacyEntityRepair.decodeLabel("Отличия Pro-версии", encoding: .windows1251, mode: .manual)
        XCTAssertEqual(literal.text, "Отличия Pro-версии")
        XCTAssertFalse(literal.didRepair)

        let plugins = LegacyEntityRepair.decodeLabel(
            "&Egrave;&ntilde;&iuml;&icirc;&euml;&uuml;&ccedil;&icirc;&acirc;&agrave;&iacute;&egrave;&aring; &iuml;&euml;&agrave;&atilde;&egrave;&iacute;&icirc;&acirc;",
            encoding: .windows1251,
            mode: .manual
        )
        XCTAssertEqual(plugins.text, "Использование плагинов")
        XCTAssertTrue(plugins.didRepair)

        let contacts = LegacyEntityRepair.decodeLabel("&Ecirc;&icirc;&iacute;&ograve;&agrave;&ecirc;&ograve;&ucirc;", encoding: .windows1251, mode: .manual)
        XCTAssertEqual(contacts.text, "Контакты")
    }

    // MARK: Manual vs automatic code page choice

    func testManualModeUsesSelectedCodePageEvenWhenHintsDisagree() {
        // Wrong archive hint does not stop manual CP1251.
        let wrongHint = LegacyEntityRepair.decodeLabels(
            [mojibakeObzor],
            encoding: .windows1251,
            mode: .manual,
            evidence: LegacyRepairEvidence(localeEncoding: .windows1252, topicTitles: ["Something else"])
        )
        XCTAssertEqual(wrongHint.texts, ["Обзор"])
        XCTAssertEqual(wrongHint.summary.mode, .manual)
        XCTAssertEqual(wrongHint.summary.repairedLabelCount, 1)

        // Manual KOI8-R decodes the recovered bytes with KOI8-R, not with CP1251.
        let koi8 = LegacyEntityRepair.decodeLabel(mojibakeObzor, encoding: .koi8R, mode: .manual)
        XCTAssertEqual(koi8.text, "нАГНП")
        XCTAssertNotEqual(koi8.text, "Обзор")
        XCTAssertTrue(koi8.didRepair)
        let koi8u = LegacyEntityRepair.decodeLabel(mojibakeObzor, encoding: .koi8U, mode: .manual)
        XCTAssertEqual(koi8u.text, "нАГНП")

        // Manual IBM866 uses the CP866 mapping of the same bytes.
        let cp866 = LegacyEntityRepair.decodeLabel(mojibakeObzor, encoding: .ibm866, mode: .manual)
        XCTAssertEqual(cp866.text, "╬счюЁ")

        // Manual CP1252: the recovered bytes already equal the ordinary text, so nothing changes.
        let cp1252 = LegacyEntityRepair.decodeLabel(mojibakeObzor, encoding: .windows1252, mode: .manual)
        XCTAssertEqual(cp1252.text, "Îáçîð")
        XCTAssertFalse(cp1252.didRepair)

        // Manual encodings that cannot decode the recovered bytes leave the label in ordinary Unicode.
        let manualUTF8 = LegacyEntityRepair.decodeLabel(mojibakeObzor, encoding: .utf8, mode: .manual)
        XCTAssertEqual(manualUTF8.text, "Îáçîð")
        XCTAssertFalse(manualUTF8.didRepair)
        let manualUTF16 = LegacyEntityRepair.decodeLabel(mojibakeObzor, encoding: .utf16LE, mode: .manual)
        XCTAssertEqual(manualUTF16.text, "Îáçîð")
        XCTAssertFalse(manualUTF16.didRepair)
    }

    func testLegacyCP1250EntityMojibakeRepairsWithSelectedCodePage() {
        let raw = "P&oslash;&iacute;li&scaron;"
        XCTAssertEqual(LegacyEntityRepair.expandEntities(raw), "Pøíliš")

        let manual = LegacyEntityRepair.decodeLabel(raw, encoding: .windows1250, mode: .manual)
        XCTAssertEqual(manual.text, "Příliš")
        XCTAssertTrue(manual.didRepair)

        let automaticLocale = LegacyEntityRepair.decodeLabel(
            raw,
            encoding: .windows1250,
            mode: .automatic,
            evidence: LegacyRepairEvidence(localeEncoding: .windows1250)
        )
        XCTAssertEqual(automaticLocale.text, "Příliš")

        let automaticBare = LegacyEntityRepair.decodeLabel(raw, encoding: .windows1250, mode: .automatic)
        XCTAssertEqual(automaticBare.text, "Pøíliš")
        XCTAssertFalse(automaticBare.didRepair)

        // The same label under manual CP1252 keeps the genuine Western characters.
        let western = LegacyEntityRepair.decodeLabel(raw, encoding: .windows1252, mode: .manual)
        XCTAssertEqual(western.text, "Pøíliš")
        XCTAssertFalse(western.didRepair)
    }

    func testUTF8EntityMojibakeRepairIsManualAndCorroborationGated() {
        let raw = "&Atilde;&copy;"
        XCTAssertEqual(LegacyEntityRepair.expandEntities(raw), "Ã©")
        let manual = LegacyEntityRepair.decodeLabel(raw, encoding: .utf8, mode: .manual)
        XCTAssertEqual(manual.text, "é")
        XCTAssertTrue(manual.didRepair)

        let automaticBare = LegacyEntityRepair.decodeLabel(raw, encoding: .utf8, mode: .automatic)
        XCTAssertEqual(automaticBare.text, "Ã©")
        XCTAssertFalse(automaticBare.didRepair)

        let titled = LegacyEntityRepair.decodeLabel(
            raw,
            encoding: .utf8,
            mode: .automatic,
            evidence: LegacyRepairEvidence(topicTitles: ["é"])
        )
        XCTAssertEqual(titled.text, "é")
        XCTAssertTrue(titled.didRepair)

        // Under manual CP1252 the recovered bytes already equal the ordinary text: nothing changes.
        let cp1252 = LegacyEntityRepair.decodeLabel(raw, encoding: .windows1252, mode: .manual)
        XCTAssertEqual(cp1252.text, "Ã©")
        XCTAssertFalse(cp1252.didRepair)
        // Under manual CP1251 the bytes C3 A9 really decode to "Г©"; manual mode honors that code
        // page instead of silently using UTF-8 or Automatic.
        let cp1251 = LegacyEntityRepair.decodeLabel(raw, encoding: .windows1251, mode: .manual)
        XCTAssertEqual(cp1251.text, "Г©")
        XCTAssertEqual(cp1251.ordinaryText, "Ã©")
    }

    // MARK: Expansion once, idempotence, no double decoding

    func testExpansionHappensOnceAndRepeatedDecodingIsStable() {
        // &amp;eacute; is the literal text "&eacute;", not "é".
        XCTAssertEqual(LegacyEntityRepair.expandEntities("&amp;eacute;"), "&eacute;")
        let first = LegacyEntityRepair.decodeLabel("&amp;eacute;", encoding: .windows1251, mode: .manual)
        XCTAssertEqual(first.text, "&eacute;")
        XCTAssertFalse(first.didRepair)
        // Decoding the same raw token again produces the same result (no accumulated expansion).
        XCTAssertEqual(LegacyEntityRepair.decodeLabel("&amp;eacute;", encoding: .windows1251, mode: .manual).text, "&eacute;")
        XCTAssertEqual(LegacyEntityRepair.decodeLabel("&amp;Icirc;", encoding: .windows1251, mode: .manual).text, "&Icirc;")
        XCTAssertEqual(LegacyEntityRepair.expandEntities("&amp;amp;"), "&amp;")
        XCTAssertEqual(LegacyEntityRepair.expandEntities("&amp;"), "&")
        XCTAssertEqual(LegacyEntityRepair.expandEntities("A &amp B"), "A & B")
        XCTAssertEqual(LegacyEntityRepair.expandEntities("&copy 2026"), "© 2026")
        XCTAssertEqual(LegacyEntityRepair.expandEntities("&copyx"), "&copyx")
        XCTAssertEqual(LegacyEntityRepair.expandEntities("&amp=1"), "&amp=1")
        XCTAssertEqual(LegacyEntityRepair.expandEntities("&Aacute;&aacute;"), "Áá")
        XCTAssertEqual(LegacyEntityRepair.expandEntities("&#65;&#x42;&#67"), "ABC")
        XCTAssertEqual(LegacyEntityRepair.expandEntities("&unknown; &; &#; &"), "&unknown; &; &#; &")

        // Valid entity run next to double-escaped text only expands the run once.
        XCTAssertEqual(LegacyEntityRepair.expandEntities("&Icirc;&aacute; &amp;eacute;"), "Îá &eacute;")

        // Repeated flows over the same original token never double-decode.
        let raw = mojibakeMixed
        let manual1 = LegacyEntityRepair.decodeLabel(raw, encoding: .windows1251, mode: .manual)
        let manual2 = LegacyEntityRepair.decodeLabel(raw, encoding: .windows1251, mode: .manual)
        XCTAssertEqual(manual1, manual2)
        XCTAssertEqual(manual1.text, "Отличия Pro-версии")

        let againOnDecoded = LegacyEntityRepair.decodeLabel(manual1.text, encoding: .windows1251, mode: .manual)
        XCTAssertEqual(againOnDecoded.text, "Отличия Pro-версии")
        XCTAssertFalse(againOnDecoded.didRepair)
        XCTAssertEqual(againOnDecoded.text, LegacyEntityRepair.decodeLabel(againOnDecoded.text, encoding: .windows1251, mode: .manual).text)

        // Feeding already decoded texts back through the batch decoder changes nothing.
        let batch = LegacyEntityRepair.decodeLabels([mojibakeObzor, mojibakeMixed], encoding: .windows1251, mode: .manual)
        let secondPass = LegacyEntityRepair.decodeLabels(batch.texts, encoding: .windows1251, mode: .manual)
        XCTAssertEqual(secondPass.texts, ["Обзор", "Отличия Pro-версии"])
        XCTAssertEqual(secondPass.summary.improvedLabelCount, 0)
        XCTAssertFalse(secondPass.labels[0].didRepair)
        XCTAssertFalse(secondPass.labels[1].didRepair)

        // Switching modes and back on the original tokens is deterministic.
        let automatic1 = LegacyEntityRepair.decodeLabels([mojibakeObzor], encoding: .windows1251, mode: .automatic, evidence: LegacyRepairEvidence(localeEncoding: .windows1251))
        let afterManual = LegacyEntityRepair.decodeLabels([mojibakeObzor], encoding: .windows1251, mode: .automatic, evidence: LegacyRepairEvidence(localeEncoding: .windows1251))
        XCTAssertEqual(automatic1, afterManual)
        XCTAssertEqual(automatic1.texts, ["Обзор"])

        // Empty label list and empty labels are handled.
        let empty = LegacyEntityRepair.decodeLabels([], encoding: .windows1251, mode: .automatic)
        XCTAssertTrue(empty.labels.isEmpty)
        XCTAssertEqual(empty.summary.improvedLabelCount, 0)
        XCTAssertFalse(empty.summary.repairApplied)
        let blank = LegacyEntityRepair.decodeLabel("", encoding: .windows1251, mode: .manual)
        XCTAssertEqual(blank.text, "")
        XCTAssertFalse(blank.didRepair)
    }

    // MARK: Real-archive labels (OSzone CHM): single-entity words, homoglyphs and 1250 fallback

    func testRealArchiveLegacyEntityLabelsRepairCompletely() {
        let cases: [(raw: String, expected: String)] = [
        ("&Auml;&icirc; &ntilde;&acirc;&egrave;&auml;&agrave;&iacute;&egrave;&yuml;", "До свидания"),
        ("&Auml;&icirc;&ecirc;&oacute;&igrave;&aring;&iacute;&ograve;&agrave;&ouml;&egrave;&yuml; OSzone", "Документация OSzone"),
        ("&Ocirc;&icirc;&eth;&oacute;&igrave;", "Форум"),
        ("&Ecirc;&euml;&egrave;&aring;&iacute;&ograve;&ntilde;&ecirc;&egrave;&aring; &Icirc;&Ntilde; Microsoft", "Клиентские ОС Microsoft"),
        ("Microsoft Windows 8 &egrave; 8.1", "Microsoft Windows 8 и 8.1"),
        ("Microsoft Windows 95/98/Me (&agrave;&eth;&otilde;&egrave;&acirc;)", "Microsoft Windows 95/98/Me (архив)"),
        ("Microsoft Office (Word, Excel, Outlook &egrave; &ograve;.&auml;.)", "Microsoft Office (Word, Excel, Outlook и т.д.)"),
        ("&Iuml;&eth;&icirc;&ouml;&aring;&ntilde;c&icirc;&eth;&ucirc;", "Процесcоры"),
        ("&Dstrok;&agrave;&ccedil;&atilde;&icirc;&iacute;, &icirc;&otilde;&euml;&agrave;&aelig;&auml;&aring;&iacute;&egrave;&aring; &egrave; &igrave;&icirc;&auml;&auml;&egrave;&iacute;&atilde;", "Разгон, охлаждение и моддинг"),
        ("&Iacute;&aring;&iuml;&icirc;&iacute;&yuml;&ograve;&iacute;&ucirc;&aring; &iuml;&eth;&icirc;&aacute;&euml;&aring;&igrave;&ucirc; &ntilde; &AElig;&aring;&euml;&aring;&ccedil;&icirc;&igrave;", "Непонятные проблемы с Железом"),
        ("Linux &egrave; FreeBSD", "Linux и FreeBSD"),
        ("&Iuml;&eth;&icirc;&atilde;&eth;&agrave;&igrave;&igrave;&iacute;&icirc;&aring; &icirc;&aacute;&aring;&ntilde;&iuml;&aring;&divide;&aring;&iacute;&egrave;&aring; Linux &egrave; FreeBSD", "Программное обеспечение Linux и FreeBSD"),
        ("&Iuml;&eth;&icirc;&atilde;&eth;&agrave;&igrave;&igrave;&egrave;&eth;&icirc;&acirc;&agrave;&iacute;&egrave;&aring; &acirc; *nix", "Программирование в *nix"),
        ("&Ntilde;&aring;&ograve;&aring;&acirc;&ucirc;&aring; &ograve;&aring;&otilde;&iacute;&icirc;&euml;&icirc;&atilde;&egrave;&egrave;", "Сетевые технологии"),
        ]
        for item in cases {
            let manual = LegacyEntityRepair.decodeLabel(item.raw, encoding: .windows1251, mode: .manual)
            XCTAssertEqual(manual.text, item.expected, "manual CP1251 label failed: \(item.raw)")
            XCTAssertTrue(manual.didRepair, item.raw)
            XCTAssertNotEqual(manual.ordinaryText, item.expected, item.raw)
        }
        // Automatic mode corroborated by the mapped locale repairs every label in the batch.
        let batch = LegacyEntityRepair.decodeLabels(
            cases.map(\.raw),
            encoding: .windows1251,
            mode: .automatic,
            evidence: LegacyRepairEvidence(localeEncoding: .windows1251)
        )
        XCTAssertEqual(batch.texts, cases.map(\.expected))
        XCTAssertEqual(batch.summary.repairedLabelCount, cases.count)
        XCTAssertTrue(batch.summary.localeAgrees)
        XCTAssertTrue(batch.summary.repairApplied)

        // Single-entity Russian function words inside Latin labels ("и", "в", "с", "т.", "д.").
        XCTAssertEqual(LegacyEntityRepair.decodeLabel("Microsoft Windows 8 &egrave; 8.1", encoding: .windows1251, mode: .manual).text, "Microsoft Windows 8 и 8.1")
        XCTAssertEqual(LegacyEntityRepair.decodeLabel("Linux &egrave; FreeBSD", encoding: .windows1251, mode: .manual).text, "Linux и FreeBSD")
        XCTAssertEqual(LegacyEntityRepair.decodeLabel("Programming &acirc; *nix", encoding: .windows1251, mode: .manual).text, "Programming в *nix")
        XCTAssertEqual(LegacyEntityRepair.decodeLabel("Problems &ntilde; hardware", encoding: .windows1251, mode: .manual).text, "Problems с hardware")
        XCTAssertEqual(LegacyEntityRepair.decodeLabel("Microsoft Office (Word, Excel, Outlook &egrave; &ograve;.&auml;.)", encoding: .windows1251, mode: .manual).text, "Microsoft Office (Word, Excel, Outlook и т.д.)")

        // A lone literal Latin homoglyph inside a mojibake word does not block repair of its runs.
        let homoglyph = LegacyEntityRepair.decodeLabel("&Iuml;&eth;&icirc;&ouml;&aring;&ntilde;c&icirc;&eth;&ucirc;", encoding: .windows1251, mode: .manual)
        XCTAssertEqual(homoglyph.text, "Процесcоры")
        XCTAssertTrue(homoglyph.didRepair)
        XCTAssertEqual(homoglyph.repairedRunCount, 2)

        // "&Dstrok;" (U+0110) is outside the Windows-1252/Latin-1 inverse; the lossless
        // Windows-1250 fallback maps it to byte 0xD0 = CP1251 "Р".
        let overclocking = LegacyEntityRepair.decodeLabel(
            "&Dstrok;&agrave;&ccedil;&atilde;&icirc;&iacute;, &icirc;&otilde;&euml;&agrave;&aelig;&auml;&aring;&iacute;&egrave;&aring; &egrave; &igrave;&icirc;&auml;&auml;&egrave;&iacute;&atilde;",
            encoding: .windows1251,
            mode: .manual
        )
        XCTAssertEqual(overclocking.text, "Разгон, охлаждение и моддинг")
        XCTAssertTrue(overclocking.didRepair)
    }

    func testSingleTokenPlausibilityKeepsGenuineAccentsUnderCP1251() {
        let genuine = [
            "Caf&eacute;",
            "Fran&ccedil;ais",
            "&Eacute;t&eacute;",
            "na&iuml;ve",
            "cr&eacute;&eacute;e",
            "va &agrave; Paris",
            "A &amp; B",
            "Very long translated title with entities &eacute; &mdash; and more",
            "&#1054;&#1073;&#1079;&#1086;&#1088;",
        ]
        for raw in genuine {
            let ordinary = LegacyEntityRepair.expandEntities(raw)
            let manual = LegacyEntityRepair.decodeLabel(raw, encoding: .windows1251, mode: .manual)
            XCTAssertEqual(manual.text, ordinary, "genuine text was repaired under CP1251: \(raw) -> \(manual.text)")
            XCTAssertFalse(manual.didRepair, raw)
        }
        XCTAssertEqual(LegacyEntityRepair.expandEntities("cr&eacute;&eacute;e"), "créée")
        XCTAssertEqual(LegacyEntityRepair.expandEntities("&Eacute;t&eacute;"), "Été")

        // Even in automatic mode with locale agreement and a repairable label in the same batch,
        // genuine accents and punctuation stay ordinary Unicode.
        let batch = LegacyEntityRepair.decodeLabels(
            genuine + ["&Icirc;&aacute;&ccedil;&icirc;&eth;"],
            encoding: .windows1251,
            mode: .automatic,
            evidence: LegacyRepairEvidence(localeEncoding: .windows1251)
        )
        XCTAssertEqual(Array(batch.texts.dropLast()), genuine.map { LegacyEntityRepair.expandEntities($0) })
        XCTAssertEqual(batch.texts.last, "Обзор")
        XCTAssertEqual(batch.summary.repairedLabelCount, 1)
        XCTAssertEqual(batch.summary.titleMatchCount, 0)
    }

}
