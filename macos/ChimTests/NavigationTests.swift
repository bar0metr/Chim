import XCTest
import CoreFoundation
@testable import Chim

final class NavigationTests: XCTestCase {
    // The sitemap of the reference book Viewer.Russian.chm (ASCII entity labels, CRLF normalized to LF).
    static let referenceHHC = #"""
<!DOCTYPE HTML PUBLIC "-//IETF//DTD HTML//EN">
<HTML>
<HEAD>
<meta name="GENERATOR" content="Microsoft&reg; HTML Help Workshop 4.1">
<!-- Sitemap 1.0 -->
</HEAD><BODY>
<OBJECT type="text/site properties">
	<param name="ImageType" value="Folder">
</OBJECT>
<UL>
	<LI> <OBJECT type="text/sitemap">
		<param name="Name" value="&Icirc;&aacute;&ccedil;&icirc;&eth;">
		</OBJECT>
	<UL>
		<LI> <OBJECT type="text/sitemap">
			<param name="Name" value="&Acirc;&acirc;&aring;&auml;&aring;&iacute;&egrave;&aring;">
			<param name="Local" value="Introduction.html">
			</OBJECT>
		<LI> <OBJECT type="text/sitemap">
			<param name="Name" value="&Icirc;&ograve;&euml;&egrave;&divide;&egrave;&yuml; Pro-&acirc;&aring;&eth;&ntilde;&egrave;&egrave;">
			<param name="Local" value="FreePro.html">
			</OBJECT>
		<LI> <OBJECT type="text/sitemap">
			<param name="Name" value="&Auml;&icirc;&iuml;&icirc;&euml;&iacute;&aring;&iacute;&egrave;&aring; NavPanel">
			<param name="Local" value="IntroNav.html">
			</OBJECT>
	</UL>
	<LI> <OBJECT type="text/sitemap">
		<param name="Name" value="&Euml;&egrave;&ouml;&aring;&iacute;&ccedil;&egrave;&yuml; &egrave; &eth;&aring;&atilde;&egrave;&ntilde;&ograve;&eth;&agrave;&ouml;&egrave;&yuml;">
		</OBJECT>
	<UL>
		<LI> <OBJECT type="text/sitemap">
			<param name="Name" value="&Euml;&egrave;&ouml;&aring;&iacute;&ccedil;&egrave;&yuml;: Universal Viewer Free">
			<param name="Local" value="LicenseFree.html">
			</OBJECT>
	</UL>
	<LI> <OBJECT type="text/sitemap">
		<param name="Name" value="&Auml;&icirc;&iuml;&icirc;&euml;&iacute;&egrave;&ograve;&aring;&euml;&uuml;&iacute;&agrave;&yuml; &egrave;&iacute;&ocirc;&icirc;&eth;&igrave;&agrave;&ouml;&egrave;&yuml;">
		</OBJECT>
	<UL>
		<LI> <OBJECT type="text/sitemap">
			<param name="Name" value="&times;&agrave;&ntilde;&ograve;&icirc; &ccedil;&agrave;&auml;&agrave;&acirc;&agrave;&aring;&igrave;&ucirc;&aring; &acirc;&icirc;&iuml;&eth;&icirc;&ntilde;&ucirc; (FAQ)">
			<param name="Local" value="FAQ.html">
			</OBJECT>
		<LI> <OBJECT type="text/sitemap">
			<param name="Name" value="&Egrave;&ntilde;&iuml;&icirc;&euml;&uuml;&ccedil;&icirc;&acirc;&agrave;&iacute;&egrave;&aring; &iuml;&euml;&agrave;&atilde;&egrave;&iacute;&icirc;&acirc;">
			<param name="Local" value="Plugins.html">
			</OBJECT>
		<LI> <OBJECT type="text/sitemap">
			<param name="Name" value="&Iuml;&agrave;&eth;&agrave;&igrave;&aring;&ograve;&eth;&ucirc; &ecirc;&icirc;&igrave;&agrave;&iacute;&auml;&iacute;&icirc;&eacute; &ntilde;&ograve;&eth;&icirc;&ecirc;&egrave;">
			<param name="Local" value="CmdLine.html">
			</OBJECT>
		<LI> <OBJECT type="text/sitemap">
			<param name="Name" value="&Ocirc;&agrave;&eacute;&euml;&ucirc; &iacute;&agrave;&ntilde;&ograve;&eth;&icirc;&aring;&ecirc;">
			<param name="Local" value="ConfigFiles.html">
			</OBJECT>
		<LI> <OBJECT type="text/sitemap">
			<param name="Name" value="&Ntilde;&egrave;&iacute;&ograve;&agrave;&ecirc;&ntilde;&egrave;&ntilde; &eth;&aring;&atilde;&oacute;&euml;&yuml;&eth;&iacute;&ucirc;&otilde; &acirc;&ucirc;&eth;&agrave;&aelig;&aring;&iacute;&egrave;&eacute; (&agrave;&iacute;&atilde;&euml;.)">
			<param name="Local" value="RegEx.html">
			</OBJECT>
		<LI> <OBJECT type="text/sitemap">
			<param name="Name" value="&Auml;&icirc;&iuml;&icirc;&euml;&iacute;&egrave;&ograve;&aring;&euml;&uuml;&iacute;&ucirc;&aring; &egrave;&ecirc;&icirc;&iacute;&ecirc;&egrave;">
			<param name="Local" value="Icons.html">
			</OBJECT>
		<LI> <OBJECT type="text/sitemap">
			<param name="Name" value="&Ntilde;&ecirc;&eth;&ucirc;&ograve;&ucirc;&aring; &icirc;&iuml;&ouml;&egrave;&egrave;">
			<param name="Local" value="HiddenOptions.html">
			</OBJECT>
	</UL>
	<LI> <OBJECT type="text/sitemap">
		<param name="Name" value="&Iuml;&eth;&icirc;&divide;&aring;&aring;">
		</OBJECT>
	<UL>
		<LI> <OBJECT type="text/sitemap">
			<param name="Name" value="&Aacute;&euml;&agrave;&atilde;&icirc;&auml;&agrave;&eth;&iacute;&icirc;&ntilde;&ograve;&egrave;">
			<param name="Local" value="Credits.html">
			</OBJECT>
		<LI> <OBJECT type="text/sitemap">
			<param name="Name" value="&Ecirc;&icirc;&iacute;&ograve;&agrave;&ecirc;&ograve;&ucirc;">
			<param name="Local" value="Contacts.html">
			</OBJECT>
	</UL>
</UL>
</BODY></HTML>
"""#

    private let topicTitles = ["Введение", "Отличия Pro-версии", "Контакты", "Обзор"]

    private func options(
        encoding: TextEncodingID = .windows1251,
        mode: LegacyRepairMode = .automatic,
        evidence: LegacyRepairEvidence? = nil,
        path: String? = "/Table of Contents.hhc"
    ) -> SitemapParseOptions {
        SitemapParseOptions(
            encoding: encoding,
            mode: mode,
            evidence: evidence ?? LegacyRepairEvidence(localeEncoding: .windows1251, topicTitles: topicTitles),
            basePath: path
        )
    }

    private func parseReference(
        encoding: TextEncodingID = .windows1251,
        mode: LegacyRepairMode = .automatic,
        evidence: LegacyRepairEvidence? = nil
    ) -> ContentsParseResult {
        HTMLHelpSitemapParser.parseContents(text: Self.referenceHHC, options: options(encoding: encoding, mode: mode, evidence: evidence))
    }

    // MARK: Reference sitemap

    func testReferenceSitemapProducesExactTree() {
        let result = parseReference()
        XCTAssertTrue(result.isUsable)
        XCTAssertEqual(result.encoding, .windows1251)
        XCTAssertTrue(result.warnings.isEmpty, "unexpected warnings: \(result.warnings.map(\.message))")
        XCTAssertTrue(result.labelSummary.repairApplied)
        XCTAssertTrue(result.labelSummary.localeAgrees)
        XCTAssertGreaterThanOrEqual(result.labelSummary.titleMatchCount, 1)

        let all = result.flattenedNodes()
        XCTAssertEqual(all.count, 17)
        XCTAssertEqual(result.groupCount, 4)
        XCTAssertEqual(result.linkCount, 13)
        XCTAssertEqual(result.nodes.count, 4)
        XCTAssertEqual(result.nodes.map(\.title), ["Обзор", "Лицензия и регистрация", "Дополнительная информация", "Прочее"])

        let expectedLabels = [
            "Обзор", "Введение", "Отличия Pro-версии", "Дополнение NavPanel",
            "Лицензия и регистрация", "Лицензия: Universal Viewer Free",
            "Дополнительная информация", "Часто задаваемые вопросы (FAQ)", "Использование плагинов",
            "Параметры командной строки", "Файлы настроек", "Синтаксис регулярных выражений (англ.)",
            "Дополнительные иконки", "Скрытые опции", "Прочее", "Благодарности", "Контакты",
        ]
        XCTAssertEqual(all.map(\.title), expectedLabels)

        // The first group is “Обзор”; its raw token is preserved for inspection.
        XCTAssertEqual(result.nodes[0].title, "Обзор")
        XCTAssertEqual(result.nodes[0].rawTitle, "&Icirc;&aacute;&ccedil;&icirc;&eth;")
        XCTAssertTrue(result.nodes[0].isGroup)
        XCTAssertNil(result.nodes[0].target)
        XCTAssertTrue(result.nodes[0].targets.isEmpty)
        XCTAssertEqual(result.nodes[0].origin, .sitemapContents)
        XCTAssertEqual(result.nodes[0].children.map(\.title), ["Введение", "Отличия Pro-версии", "Дополнение NavPanel"])
        XCTAssertEqual(result.nodes[0].children.map(\.target), ["Introduction.html", "FreePro.html", "IntroNav.html"])
        XCTAssertEqual(result.nodes[0].sourcePosition.line, 11)

        // Exact labels and Local targets required for the reference book (archive path = "/" + Local).
        let targetsByTitle = Dictionary(uniqueKeysWithValues: all.compactMap { node in node.target.map { (node.title, $0) } })
        XCTAssertEqual(targetsByTitle["Введение"], "Introduction.html")
        XCTAssertEqual(targetsByTitle["Отличия Pro-версии"], "FreePro.html")
        XCTAssertEqual(targetsByTitle["Часто задаваемые вопросы (FAQ)"], "FAQ.html")
        XCTAssertEqual(targetsByTitle["Параметры командной строки"], "CmdLine.html")
        XCTAssertEqual(targetsByTitle["Файлы настроек"], "ConfigFiles.html")
        XCTAssertEqual(targetsByTitle["Контакты"], "Contacts.html")
        XCTAssertEqual(targetsByTitle.count, 13)

        // IDs are unique and independent of decoded titles.
        XCTAssertEqual(Set(all.map(\.id)).count, 17)
        for node in all {
            XCTAssertTrue(node.id.hasPrefix("hhc:l"), node.id)
            XCTAssertFalse(node.id.contains("Введение"))
            XCTAssertFalse(node.id.contains("Обзор"))
        }
        // Source positions are stable 1-based lines with UTF-8 byte offsets.
        XCTAssertGreaterThan(all[0].sourcePosition.utf8Offset, 0)
        XCTAssertEqual(all[0].sourcePosition.line, 11)
        XCTAssertEqual(all[0].sourcePosition.column, 2)
    }

    func testReferenceSitemapAutomaticModeCorroboratesByRepeatedImprovement() {
        // No locale or title evidence: repeated improvement across the 17 labels corroborates repair.
        let bare = parseReference(evidence: LegacyRepairEvidence())
        XCTAssertEqual(bare.flattenedNodes().count, 17)
        XCTAssertEqual(bare.nodes[0].title, "Обзор")
        XCTAssertEqual(bare.nodes[0].rawTitle, "&Icirc;&aacute;&ccedil;&icirc;&eth;")
        XCTAssertTrue(bare.labelSummary.repairApplied)
        XCTAssertFalse(bare.labelSummary.localeAgrees)
        XCTAssertEqual(bare.labelSummary.titleMatchCount, 0)
        XCTAssertEqual(bare.labelSummary.improvedLabelCount, 17)
        XCTAssertEqual(bare.labelSummary.repairedLabelCount, 17)

        // A contradicting locale hint does not veto repeated improvement; it simply does not agree.
        let wrongLocale = parseReference(evidence: LegacyRepairEvidence(localeEncoding: .windows1252))
        XCTAssertEqual(wrongLocale.nodes[0].title, "Обзор")
        XCTAssertFalse(wrongLocale.labelSummary.localeAgrees)
        XCTAssertTrue(wrongLocale.labelSummary.repairApplied)

        // Locale evidence alone is enough (locale agreement + improvement across labels).
        let localeOnly = parseReference(evidence: LegacyRepairEvidence(localeEncoding: .windows1251))
        XCTAssertEqual(localeOnly.nodes[0].title, "Обзор")
        XCTAssertTrue(localeOnly.labelSummary.repairApplied)
        XCTAssertEqual(localeOnly.flattenedNodes().count, 17)

        // Title corroboration alone is enough.
        let titleOnly = parseReference(evidence: LegacyRepairEvidence(topicTitles: ["Обзор"]))
        XCTAssertEqual(titleOnly.nodes[0].title, "Обзор")
        XCTAssertEqual(titleOnly.labelSummary.titleMatchCount, 1)
        XCTAssertTrue(titleOnly.labelSummary.repairApplied)

        // Manual mode repairs every eligible label even without any evidence.
        let manual = parseReference(mode: .manual, evidence: LegacyRepairEvidence())
        XCTAssertEqual(manual.flattenedNodes().map(\.title), parseReference().flattenedNodes().map(\.title))
        XCTAssertTrue(manual.labelSummary.repairApplied)
        XCTAssertEqual(manual.labelSummary.mode, .manual)
        XCTAssertEqual(manual.flattenedNodes().count, 17)
    }

    // MARK: Tolerant HHC parsing

    func testTolerantHHCParsingOmittedClosingTagsNestingGroupsAndDuplicates() {
        let text = """
        <!DOCTYPE html>
        <HTML><BODY>
        <UL>
         <LI><OBJECT type="text/sitemap">
            <param name="Name" value="Root Link">
            <param name="Local" value="root.html">
         <UL>
           <LI><OBJECT type="text/sitemap"><param name="Name" value="First Child"><param name="Local" value="one.html">
           <LI><OBJECT type="text/sitemap"><param name="Name" value="Group Without Local">
           <UL>
              <LI><OBJECT type="text/sitemap"><param name="Name" value="Nested Leaf"><param name="Local" value="two.html"></OBJECT>
           </UL>
           <LI><OBJECT type="text/sitemap"><param name="Name" value="Duplicate"><param name="Local" value="dup1.html">
           <LI><OBJECT type="text/sitemap"><param name="Name" value="Duplicate"><param name="Local" value="dup2.html">
         </UL>
         <LI><OBJECT type="text/sitemap"><param name="Name" value="Second Root"><param name="Local" value="second.html">
        </UL>
        </BODY></HTML>
        """
        let result = HTMLHelpSitemapParser.parseContents(text: text)
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings.map(\.message))")
        XCTAssertEqual(result.nodes.map(\.title), ["Root Link", "Second Root"])
        XCTAssertEqual(result.nodes[1].target, "second.html")
        XCTAssertEqual(result.groupCount, 1)

        let rootLink = result.nodes[0]
        XCTAssertEqual(rootLink.target, "root.html")
        XCTAssertEqual(rootLink.children.map(\.title), ["First Child", "Group Without Local", "Duplicate", "Duplicate"])

        let group = rootLink.children[1]
        XCTAssertTrue(group.isGroup)
        XCTAssertNil(group.target)
        XCTAssertEqual(group.children.map(\.title), ["Nested Leaf"])
        XCTAssertEqual(group.children[0].target, "two.html")
        XCTAssertEqual(group.children[0].children.count, 0)

        let duplicates = [rootLink.children[2], rootLink.children[3]]
        XCTAssertEqual(duplicates.map(\.target), ["dup1.html", "dup2.html"])
        XCTAssertNotEqual(duplicates[0].id, duplicates[1].id)
        XCTAssertEqual(Set(result.flattenedNodes().map(\.id)).count, 7)
        XCTAssertEqual(result.flattenedNodes().count, 7)
        XCTAssertEqual(result.linkCount, 6)
    }

    func testCaseVariantsUnquotedAndSingleQuotedAttributes() {
        let text = #"""
        <UL><LI><OBJECT TYPE='text/sitemap'><PARAM NAME=Name VALUE=UnquotedName><param name=Local value=page.html></OBJECT></UL>
        """#
        let result = HTMLHelpSitemapParser.parseContents(text: text)
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings.map(\.message))")
        XCTAssertEqual(result.nodes.count, 1)
        XCTAssertEqual(result.nodes[0].title, "UnquotedName")
        XCTAssertEqual(result.nodes[0].rawTitle, "UnquotedName")
        XCTAssertEqual(result.nodes[0].target, "page.html")
        XCTAssertEqual(result.nodes[0].origin, .sitemapContents)

        // Attribute values may contain '>' inside quotes; attributes in any order; mixed case tags.
        let quotedGT = #"""
        <ul><li><object type="text/sitemap"><param value="A > B" name="Name"><param name="Local" value="gt.html"></object></ul>
        """#
        let gtResult = HTMLHelpSitemapParser.parseContents(text: quotedGT)
        XCTAssertEqual(gtResult.nodes.first?.title, "A > B")
        XCTAssertEqual(gtResult.nodes.first?.target, "gt.html")
    }

    func testLiteralNonASCIITitlesAndTargetsInAttributesArePreserved() throws {
        // Regression: attribute values are slices of decoded text, so literal Cyrillic must not be
        // reinterpreted as Latin-1 bytes (which produced mojibake titles/targets).
        let text = #"""
        <UL>
        <LI><OBJECT type="text/sitemap"><param name="Name" value="Введение"><param name="Local" value="Введение.html"></OBJECT>
        <LI><OBJECT type="text/sitemap"><param name="Name" value="Отличия Pro-версии"><param name="Local" value="страница/Отличия.html"></OBJECT>
        </UL>
        """#
        let parsedText = HTMLHelpSitemapParser.parseContents(text: text, options: SitemapParseOptions(encoding: .utf8, mode: .manual))
        XCTAssertEqual(parsedText.nodes.map(\.title), ["Введение", "Отличия Pro-версии"])
        XCTAssertEqual(parsedText.nodes.map(\.target), ["Введение.html", "страница/Отличия.html"])
        XCTAssertFalse(parsedText.labelSummary.repairApplied)

        // Same content as raw CP1251 bytes decoded through the data overload.
        let bytes = text.data(using: .windowsCP1251)!
        let parsedData = try HTMLHelpSitemapParser.parseContents(data: bytes, options: SitemapParseOptions(encoding: .windows1251, mode: .manual))
        XCTAssertEqual(parsedData.nodes.map(\.title), ["Введение", "Отличия Pro-версии"])
        XCTAssertEqual(parsedData.nodes.map(\.target), ["Введение.html", "страница/Отличия.html"])

        // The same bytes parsed as a wrong encoding stay consistently mojibake (no mixed-state titles).
        let wrong = try HTMLHelpSitemapParser.parseContents(data: bytes, options: SitemapParseOptions(encoding: .windows1252, mode: .manual))
        XCTAssertNotEqual(wrong.nodes.map(\.title), ["Введение", "Отличия Pro-версии"])
        XCTAssertEqual(wrong.nodes.count, 2)

        // AppleScript-style Unicode input in a keyword index keeps literal non-ASCII keywords.
        let hhk = "<UL><LI><OBJECT type=\"text/sitemap\"><param name=\"Name\" value=\"Ключевое слово\"><param name=\"Local\" value=\"topic.html\"></OBJECT></UL>"
        let index = HTMLHelpSitemapParser.parseIndex(text: hhk, options: SitemapParseOptions(encoding: .utf8, mode: .manual))
        XCTAssertEqual(index.entries.map(\.keyword), ["Ключевое слово"])
        XCTAssertEqual(index.entries.first?.targets.map(\.local), ["topic.html"])
    }

    func testOmittedClosingTagsAtEOFAndCommonWarnings() {
        // No </OBJECT>, no </UL>: still yields the entry and a warning.
        let unclosed = #"<UL><LI><OBJECT type="text/sitemap"><param name="Name" value="A"><param name="Local" value="a.html">"#
        let unclosedResult = HTMLHelpSitemapParser.parseContents(text: unclosed)
        XCTAssertEqual(unclosedResult.nodes.map(\.title), ["A"])
        XCTAssertEqual(unclosedResult.nodes[0].target, "a.html")
        XCTAssertTrue(unclosedResult.warnings.contains { $0.code == .unclosedList })
        XCTAssertTrue(unclosedResult.warnings.allSatisfy { $0.sourcePosition != nil })

        // Stray closing list tag.
        let stray = #"</ul><ul><li><object type="text/sitemap"><param name="Name" value="X"><param name="Local" value="x.html"></object></ul>"#
        let strayResult = HTMLHelpSitemapParser.parseContents(text: stray)
        XCTAssertEqual(strayResult.nodes.map(\.title), ["X"])
        XCTAssertTrue(strayResult.warnings.contains { $0.code == .strayClosingTag })

        // Missing Name but with a target: entry kept with an empty title and a warning.
        let missingName = #"<ul><li><object type="text/sitemap"><param name="Local" value="x.html"></object></ul>"#
        let missingNameResult = HTMLHelpSitemapParser.parseContents(text: missingName)
        XCTAssertEqual(missingNameResult.nodes.count, 1)
        XCTAssertEqual(missingNameResult.nodes[0].title, "")
        XCTAssertEqual(missingNameResult.nodes[0].target, "x.html")
        XCTAssertTrue(missingNameResult.warnings.contains { $0.code == .missingTitle })

        // Leaf with a Name but no Local: kept as a group with a warning.
        let missingTarget = #"<ul><li><object type="text/sitemap"><param name="Name" value="Only Name"></object></ul>"#
        let missingTargetResult = HTMLHelpSitemapParser.parseContents(text: missingTarget)
        XCTAssertEqual(missingTargetResult.nodes.map(\.title), ["Only Name"])
        XCTAssertTrue(missingTargetResult.nodes[0].isGroup)
        XCTAssertTrue(missingTargetResult.warnings.contains { $0.code == .missingTarget })

        // Empty items and site-properties objects produce no nodes.
        let empties = #"<OBJECT type="text/site properties"><param name="ImageType" value="Folder"></OBJECT><UL><LI><OBJECT type="text/sitemap"></OBJECT></UL>"#
        let emptiesResult = HTMLHelpSitemapParser.parseContents(text: empties)
        XCTAssertTrue(emptiesResult.nodes.isEmpty)
        XCTAssertFalse(emptiesResult.isUsable)

        // Empty input is not usable.
        let emptyInput = HTMLHelpSitemapParser.parseContents(text: "")
        XCTAssertTrue(emptyInput.nodes.isEmpty)
        XCTAssertFalse(emptyInput.isUsable)
        XCTAssertTrue(emptyInput.warnings.isEmpty)

        // Deep nesting is capped with a warning instead of crashing.
        var deep = ""
        for _ in 0..<600 { deep += "<ul><li><object type=\"text/sitemap\"><param name=\"Name\" value=\"G\"></object>" }
        deep += "<li><object type=\"text/sitemap\"><param name=\"Name\" value=\"Leaf\"><param name=\"Local\" value=\"leaf.html\"></object>"
        for _ in 0..<600 { deep += "</ul>" }
        let deepResult = HTMLHelpSitemapParser.parseContents(text: deep)
        XCTAssertTrue(deepResult.warnings.contains { $0.code == .nestingLimitExceeded })
        XCTAssertTrue(deepResult.flattenedNodes().contains { $0.title == "Leaf" && $0.target == "leaf.html" })
    }

    func testRawAttributeTokensArePreservedAndURLsAreNeverEntityRepaired() {
        let text = #"""
        <UL><LI><OBJECT type="text/sitemap">
        <param name="Name" value="&Icirc;&aacute;&ccedil;&icirc;&eth;">
        <param name="Local" value="&Icirc;&aacute;&ccedil;&icirc;&eth;.html?x=1&amp;y=2">
        <param name="URL" value="&Icirc;&aacute;&ccedil;&icirc;&eth;.html?z=3&amp;w=4">
        </OBJECT></UL>
        """#
        let result = HTMLHelpSitemapParser.parseContents(text: text, options: options(mode: .manual, evidence: LegacyRepairEvidence()))
        XCTAssertEqual(result.nodes.count, 1)
        let node = result.nodes[0]
        XCTAssertEqual(node.rawTitle, "&Icirc;&aacute;&ccedil;&icirc;&eth;")
        XCTAssertEqual(node.title, "Обзор")
        XCTAssertEqual(node.targets.count, 1)
        let target = node.targets[0]
        XCTAssertEqual(target.rawLocal, "&Icirc;&aacute;&ccedil;&icirc;&eth;.html?x=1&amp;y=2")
        // Ordinary HTML entity expansion only: the path is never legacy byte-repaired.
        XCTAssertEqual(target.local, "Îáçîð.html?x=1&y=2")
        XCTAssertNotEqual(target.local, "Обзор.html?x=1&y=2")
        XCTAssertEqual(target.rawURL, "&Icirc;&aacute;&ccedil;&icirc;&eth;.html?z=3&amp;w=4")
        XCTAssertEqual(target.url, "Îáçîð.html?z=3&w=4")
        XCTAssertFalse(target.local.contains("Обзор"))
        XCTAssertFalse((target.url ?? "").contains("Обзор"))
    }

    func testIDsDependOnPositionAndTargetNotOnDecodedOrTranslatedTitles() throws {
        let template = """
        <UL>
        <LI><OBJECT type="text/sitemap"><param name="Name" value="%@"><param name="Local" value="a.html"></OBJECT>
        <UL>
        <LI><OBJECT type="text/sitemap"><param name="Name" value="%@"><param name="Local" value="b.html"></OBJECT>
        </UL>
        <LI><OBJECT type="text/sitemap"><param name="Name" value="%@"><param name="Local" value="c.html"></OBJECT>
        </UL>
        """
        let english = String(format: template, "Overview", "Introduction", "Appendix")
        let other = String(format: template, "&Icirc;&aacute;&ccedil;&icirc;&eth;", "Very long translated title with entities &eacute; &mdash; and more", "Другое")
        let englishResult = HTMLHelpSitemapParser.parseContents(text: english, options: SitemapParseOptions(encoding: .utf8, mode: .manual))
        let otherResult = HTMLHelpSitemapParser.parseContents(text: other, options: options(mode: .manual, evidence: LegacyRepairEvidence()))
        XCTAssertEqual(englishResult.flattenedNodes().map(\.title), ["Overview", "Introduction", "Appendix"])
        XCTAssertEqual(otherResult.flattenedNodes().map(\.title), ["Обзор", "Very long translated title with entities é — and more", "Другое"])
        XCTAssertEqual(englishResult.flattenedNodes().map(\.id), otherResult.flattenedNodes().map(\.id))
        XCTAssertEqual(Set(englishResult.flattenedNodes().map(\.id)).count, 3)
        XCTAssertFalse(englishResult.flattenedNodes()[0].id.contains("Overview"))

        // Changing a target changes the ID; the title alone does not.
        let differentTarget = String(format: template, "Overview", "Introduction", "Appendix").replacingOccurrences(of: "c.html", with: "d.html")
        let targetResult = HTMLHelpSitemapParser.parseContents(text: differentTarget, options: SitemapParseOptions(encoding: .utf8, mode: .manual))
        XCTAssertNotEqual(targetResult.flattenedNodes()[2].id, englishResult.flattenedNodes()[2].id)
        XCTAssertEqual(targetResult.flattenedNodes()[0].id, englishResult.flattenedNodes()[0].id)

        // Build a CP1251-encoded document and parse it with both CP1251 and CP1252: titles change
        // under the wrong single-byte encoding, positions/targets (and therefore IDs) do not.
        let base = String(format: template, "Base", "Base child", "Base last")
        let cp1251Bytes = base.replacingOccurrences(of: "Base child", with: "Введение").replacingOccurrences(of: "Base last", with: "Отличия Pro-версии").data(using: .windowsCP1251)!
        let asCP1251 = try HTMLHelpSitemapParser.parseContents(data: cp1251Bytes, options: SitemapParseOptions(encoding: .windows1251, mode: .manual))
        let asCP1252 = try HTMLHelpSitemapParser.parseContents(data: cp1251Bytes, options: SitemapParseOptions(encoding: .windows1252, mode: .manual))
        XCTAssertNotEqual(asCP1251.flattenedNodes().map(\.title), asCP1252.flattenedNodes().map(\.title))
        XCTAssertEqual(asCP1251.flattenedNodes().map(\.id), asCP1252.flattenedNodes().map(\.id))
        XCTAssertEqual(Set(asCP1251.flattenedNodes().map(\.id)).count, 3)
    }

    // MARK: Index (HHK)

    func testIndexParsingMultipleTargetsDuplicateKeywordsAndNestedLists() {
        let text = """
        <HTML><BODY><UL>
        <LI><OBJECT type="text/sitemap">
          <param name="Name" value="&Icirc;&aacute;&ccedil;&icirc;&eth;">
          <param name="Local" value="one.html">
          <param name="Local" value="two.html">
          <param name="Local" value="one.html">
        </OBJECT>
        <LI><OBJECT type="text/sitemap">
          <param name="Name" value="Duplicate">
          <param name="Local" value="dup1.html">
        </OBJECT>
        <LI><OBJECT type="text/sitemap">
          <param name="Name" value="Duplicate">
          <param name="Local" value="dup2.html">
        </OBJECT>
        <LI><OBJECT type="text/sitemap">
          <param name="Name" value="Parent Keyword">
          <param name="Local" value="parent.html">
        </OBJECT>
        <UL>
          <LI><OBJECT type="text/sitemap">
            <param name="Name" value="Child Keyword">
            <param name="Local" value="child.html">
          </OBJECT>
        </UL>
        <LI><OBJECT type="text/sitemap">
          <param name="Name" value="Only Group">
        </OBJECT>
        </UL></BODY></HTML>
        """
        let result = HTMLHelpSitemapParser.parseIndex(
            text: text,
            options: options(mode: .manual, evidence: LegacyRepairEvidence(), path: "/Index.hhk")
        )
        XCTAssertTrue(result.hasUsableIndex)
        XCTAssertEqual(result.encoding, .windows1251)
        XCTAssertEqual(result.entries.count, 4)

        XCTAssertEqual(result.entries[0].keyword, "Обзор")
        XCTAssertEqual(result.entries[0].rawKeyword, "&Icirc;&aacute;&ccedil;&icirc;&eth;")
        // Multiple targets per keyword, in source order; duplicate Local values within one item are collapsed.
        XCTAssertEqual(result.entries[0].targets.map(\.local), ["one.html", "two.html"])
        XCTAssertTrue(result.entries[0].children.isEmpty)
        XCTAssertEqual(result.entries[0].origin, .sitemapIndex)
        XCTAssertTrue(result.entries[0].id.hasPrefix("hhk:l"))

        // Duplicate keywords are kept as separate entries with distinct IDs.
        XCTAssertEqual(result.entries[1].keyword, "Duplicate")
        XCTAssertEqual(result.entries[1].targets.map(\.local), ["dup1.html"])
        XCTAssertEqual(result.entries[2].keyword, "Duplicate")
        XCTAssertEqual(result.entries[2].targets.map(\.local), ["dup2.html"])
        XCTAssertNotEqual(result.entries[1].id, result.entries[2].id)

        // Nested keyword list becomes children.
        XCTAssertEqual(result.entries[3].keyword, "Parent Keyword")
        XCTAssertEqual(result.entries[3].children.map(\.keyword), ["Child Keyword"])
        XCTAssertEqual(result.entries[3].children[0].targets.map(\.local), ["child.html"])

        // A keyword with neither targets nor children is dropped with a warning.
        XCTAssertTrue(result.warnings.contains { $0.code == .droppedEntry })
        XCTAssertEqual(result.flattenedEntries().count, 5)
        XCTAssertEqual(Set(result.flattenedEntries().map(\.id)).count, 5)
        XCTAssertEqual(result.labelSummary.improvedLabelCount, 1) // only the entity keyword
        XCTAssertTrue(result.labelSummary.repairApplied)

        // No usable keyword index.
        let none = HTMLHelpSitemapParser.parseIndex(text: "<html><body></body></html>")
        XCTAssertTrue(none.entries.isEmpty)
        XCTAssertFalse(none.hasUsableIndex)

        // A keyword-only group with children is kept and still counts as a usable index if a child links.
        let nestedOnly = """
        <UL><LI><OBJECT type="text/sitemap"><param name="Name" value="Group"></OBJECT>
        <UL><LI><OBJECT type="text/sitemap"><param name="Name" value="Leaf"><param name="Local" value="leaf.html"></OBJECT></UL></UL>
        """
        let nestedResult = HTMLHelpSitemapParser.parseIndex(text: nestedOnly)
        XCTAssertEqual(nestedResult.entries.count, 1)
        XCTAssertTrue(nestedResult.entries[0].isGroup)
        XCTAssertEqual(nestedResult.entries[0].children.map(\.keyword), ["Leaf"])
        XCTAssertTrue(nestedResult.hasUsableIndex)
    }

    func testDataOverloadsDecodeAndRejectMalformedBytes() throws {
        let hhc = #"<UL><LI><OBJECT type="text/sitemap"><param name="Name" value="Введение"><param name="Local" value="intro.html"></OBJECT></UL>"#
        let cp1251 = hhc.data(using: .windowsCP1251)!
        let result = try HTMLHelpSitemapParser.parseContents(data: cp1251, options: SitemapParseOptions(encoding: .windows1251, mode: .manual))
        XCTAssertEqual(result.nodes.map(\.title), ["Введение"])

        // UTF-16LE with BOM decodes through the detector's manual choice and strips the BOM.
        let utf16 = Data([0xFF, 0xFE]) + hhc.data(using: .utf16LittleEndian)!
        let utf16Result = try HTMLHelpSitemapParser.parseContents(data: utf16, options: SitemapParseOptions(encoding: .utf16LE, mode: .manual))
        XCTAssertEqual(utf16Result.nodes.map(\.title), ["Введение"])
        XCTAssertEqual(utf16Result.nodes.first?.target, "intro.html")

        // Malformed input for a manual encoding throws instead of falling back to Automatic.
        XCTAssertThrowsError(try HTMLHelpSitemapParser.parseContents(data: Data([0xFF, 0xFF]), options: SitemapParseOptions(encoding: .utf8, mode: .manual)))
        XCTAssertThrowsError(try HTMLHelpSitemapParser.parseIndex(data: Data([0x93]), options: SitemapParseOptions(encoding: .shiftJIS, mode: .manual)))
    }

    // MARK: Binary tables

    private func writeU32(_ bytes: inout [UInt8], at offset: Int, _ value: UInt32) {
        bytes[offset] = UInt8(value & 0xFF)
        bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 2] = UInt8((value >> 16) & 0xFF)
        bytes[offset + 3] = UInt8((value >> 24) & 0xFF)
    }

    private func appendU32(_ value: UInt32) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)]
    }

    private struct SyntheticBinary {
        var toc: Data
        var topics: Data
        var strings: Data
        var urlTable: Data
        var urlStrings: Data
        var groupOffsetInTOC: Int = 4096
        var child1OffsetInTOC: Int = 4124
        var child2OffsetInTOC: Int = 4144

        var resources: BinaryNavigationResources {
            BinaryNavigationResources(tocIndex: toc, topics: topics, strings: strings, urlTable: urlTable, urlStrings: urlStrings)
        }
    }

    /// Two topics (`one.html`, `two.html`) under one book without Local, stored in #TOCIDX.
    private func makeSyntheticBinary(
        groupTitle: String = "Группа",
        firstTitle: String = "Тема один",
        secondTitle: String = "Тема два",
        firstTarget: String = "one.html",
        secondTarget: String = "two.html"
    ) -> SyntheticBinary {
        // #STRINGS: leading NUL, then NUL-terminated CP1251 strings.
        var strings: [UInt8] = [0]
        var titleOffsets: [UInt32] = []
        for title in [groupTitle, firstTitle, secondTitle] {
            titleOffsets.append(UInt32(strings.count))
            strings.append(contentsOf: Array(title.data(using: .windowsCP1251)!))
            strings.append(0)
        }

        // #URLSTR: each entry = DWORD urlOffset (0), DWORD frameOffset (0), Local NT string.
        var urlStrings: [UInt8] = []
        var urlStrOffsets: [UInt32] = []
        for target in [firstTarget, secondTarget] {
            urlStrOffsets.append(UInt32(urlStrings.count))
            urlStrings.append(contentsOf: appendU32(0))
            urlStrings.append(contentsOf: appendU32(0))
            urlStrings.append(contentsOf: Array(target.utf8))
            urlStrings.append(0)
        }

        // #URLTBL: 12-byte records [unknown, topicIndex, urlStrOffset].
        var urlTable: [UInt8] = []
        for index in 0..<2 {
            urlTable.append(contentsOf: appendU32(0))
            urlTable.append(contentsOf: appendU32(UInt32(index)))
            urlTable.append(contentsOf: appendU32(urlStrOffsets[index]))
        }

        // #TOPICS: 16-byte records [tocOffset, titleOffset, urlTableOffset, flags, unknown].
        var topics: [UInt8] = []
        for index in 0..<2 {
            topics.append(contentsOf: appendU32(0))
            topics.append(contentsOf: appendU32(titleOffsets[1 + index]))
            topics.append(contentsOf: appendU32(UInt32(index * 12)))
            topics.append(contentsOf: appendU32(6))
        }

        // #TOCIDX: 4096-byte header, then 28-byte book node, then two 20-byte leaf nodes.
        var toc = [UInt8](repeating: 0, count: 4096 + 28 + 20 + 20)
        writeU32(&toc, at: 0, 4096) // root node offset
        // Book at 4096: flags 0x04 (has children, no Local), nameIndex = #STRINGS offset, child = 4124.
        writeU32(&toc, at: 4096 + 4, 0x04)
        writeU32(&toc, at: 4096 + 8, titleOffsets[0])
        writeU32(&toc, at: 4096 + 12, 0) // parent
        writeU32(&toc, at: 4096 + 16, 0) // next sibling
        writeU32(&toc, at: 4096 + 20, 4124) // first child
        // Child 1 at 4124: flags 0x08 (has Local -> index into #TOPICS), next = 4144.
        writeU32(&toc, at: 4124 + 4, 0x08)
        writeU32(&toc, at: 4124 + 8, 0)
        writeU32(&toc, at: 4124 + 12, 4096) // parent
        writeU32(&toc, at: 4124 + 16, 4144) // next sibling
        // Child 2 at 4144: flags 0x08, index 1, next = 0.
        writeU32(&toc, at: 4144 + 4, 0x08)
        writeU32(&toc, at: 4144 + 8, 1)
        writeU32(&toc, at: 4144 + 12, 4096)
        writeU32(&toc, at: 4144 + 16, 0)

        return SyntheticBinary(
            toc: Data(toc),
            topics: Data(topics),
            strings: Data(strings),
            urlTable: Data(urlTable),
            urlStrings: Data(urlStrings)
        )
    }

    func testBinaryContentsTreeParsesTOCIDXWithPositionsTitlesAndTargets() {
        let synthetic = makeSyntheticBinary()
        let result = BinaryNavigationParser.parseContents(
            resources: synthetic.resources,
            options: SitemapParseOptions(encoding: .windows1251, mode: .manual)
        )
        XCTAssertTrue(result.isUsable)
        XCTAssertEqual(result.topicCount, 2)
        XCTAssertEqual(result.encoding, .windows1251)
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings.map(\.message))")
        XCTAssertEqual(result.nodes.count, 1)

        let group = result.nodes[0]
        XCTAssertEqual(group.title, "Группа")
        XCTAssertTrue(group.isGroup)
        XCTAssertEqual(group.origin, .binaryContents)
        XCTAssertEqual(group.sourcePosition, .binary(byteOffset: 4096))
        XCTAssertEqual(group.children.count, 2)
        XCTAssertEqual(group.children.map(\.title), ["Тема один", "Тема два"])
        XCTAssertEqual(group.children.map(\.target), ["one.html", "two.html"])
        XCTAssertEqual(group.children.map(\.origin), [.binaryContents, .binaryContents])
        XCTAssertEqual(group.children.map(\.sourcePosition.utf8Offset), [4124, 4144])
        XCTAssertEqual(group.children[0].sourcePosition.line, 0)
        XCTAssertEqual(group.children[0].sourcePosition.column, 0)
        XCTAssertEqual(group.children[0].targets[0].rawLocal, "one.html")
        XCTAssertEqual(group.children[0].targets[0].rawURL, nil)
        XCTAssertEqual(result.linkCount, 2)
        XCTAssertEqual(result.groupCount, 1)
        XCTAssertEqual(result.flattenedNodes().count, 3)
        XCTAssertEqual(Set(result.flattenedNodes().map(\.id)).count, 3)
        XCTAssertTrue(group.children[0].id.hasPrefix("btoc:4124:"))
        XCTAssertFalse(group.children[0].id.contains("Тема"))
        // Stable IDs across repeated parses.
        let again = BinaryNavigationParser.parseContents(
            resources: synthetic.resources,
            options: SitemapParseOptions(encoding: .windows1251, mode: .manual)
        )
        XCTAssertEqual(result.flattenedNodes().map(\.id), again.flattenedNodes().map(\.id))
    }

    func testBinaryLabelsUseSameTextPolicy() {
        // Entity label stored as ASCII bytes inside #STRINGS.
        let entityResources = makeSyntheticBinary(firstTitle: "&Icirc;&aacute;&ccedil;&icirc;&eth;")
        let manual = BinaryNavigationParser.parseContents(
            resources: entityResources.resources,
            options: SitemapParseOptions(encoding: .windows1251, mode: .manual)
        )
        XCTAssertEqual(manual.nodes[0].children[0].title, "Обзор")
        XCTAssertEqual(manual.nodes[0].children[0].rawTitle, "&Icirc;&aacute;&ccedil;&icirc;&eth;")
        XCTAssertEqual(manual.nodes[0].children[0].target, "one.html")
        XCTAssertTrue(manual.labelSummary.repairApplied)
        XCTAssertEqual(manual.labelSummary.mode, .manual)

        // Automatic without corroboration keeps ordinary Unicode.
        let bare = BinaryNavigationParser.parseContents(
            resources: entityResources.resources,
            options: SitemapParseOptions(encoding: .windows1251, mode: .automatic)
        )
        XCTAssertEqual(bare.nodes[0].children[0].title, "Îáçîð")
        XCTAssertFalse(bare.labelSummary.repairApplied)

        // Automatic with the locale mapped to CP1251 repairs.
        let withLocale = BinaryNavigationParser.parseContents(
            resources: entityResources.resources,
            options: SitemapParseOptions(encoding: .windows1251, mode: .automatic, evidence: LegacyRepairEvidence(localeEncoding: .windows1251))
        )
        XCTAssertEqual(withLocale.nodes[0].children[0].title, "Обзор")
        XCTAssertTrue(withLocale.labelSummary.localeAgrees)
        XCTAssertTrue(withLocale.labelSummary.repairApplied)

        // Raw CP1251 bytes decode directly without needing entity repair.
        let rawBytes = makeSyntheticBinary(firstTitle: "Обзор", secondTitle: "Отличия Pro-версии")
        let rawResult = BinaryNavigationParser.parseContents(
            resources: rawBytes.resources,
            options: SitemapParseOptions(encoding: .windows1251, mode: .automatic)
        )
        XCTAssertEqual(rawResult.nodes[0].children.map(\.title), ["Обзор", "Отличия Pro-версии"])
        XCTAssertEqual(rawResult.labelSummary.improvedLabelCount, 0)
        XCTAssertFalse(rawResult.labelSummary.repairApplied)

        // Targets are never legacy-repaired.
        let urlNames = makeSyntheticBinary(firstTarget: "&Icirc;&aacute;&amp;x.html")
        let urlResult = BinaryNavigationParser.parseContents(
            resources: urlNames.resources,
            options: SitemapParseOptions(encoding: .windows1251, mode: .manual)
        )
        XCTAssertEqual(urlResult.nodes[0].children[0].title, "Тема один")
        XCTAssertEqual(urlResult.nodes[0].children[0].target, "Îá&x.html")
        XCTAssertEqual(urlResult.nodes[0].children[0].targets[0].rawLocal, "&Icirc;&aacute;&amp;x.html")
    }

    func testBinaryBoundsCyclesTruncationAndLimits() {
        let encodingOptions = SitemapParseOptions(encoding: .windows1251, mode: .manual)
        let synthetic = makeSyntheticBinary()

        // Missing or empty #TOCIDX.
        let missing = BinaryNavigationParser.parseContents(resources: synthetic.resources, options: encodingOptions)
        XCTAssertEqual(missing.encoding, .windows1251)
        _ = missing
        var noToc = synthetic
        noToc.toc = Data()
        let emptyTOC = BinaryNavigationParser.parseContents(resources: noToc.resources, options: encodingOptions)
        XCTAssertFalse(emptyTOC.isUsable)
        XCTAssertTrue(emptyTOC.warnings.contains { $0.code == .binaryEmpty })

        // Truncated header.
        var truncatedHeader = synthetic
        truncatedHeader.toc = Data([0, 0, 0, 0, 0, 0, 0, 0])
        let shortHeader = BinaryNavigationParser.parseContents(resources: truncatedHeader.resources, options: encodingOptions)
        XCTAssertFalse(shortHeader.isUsable)
        XCTAssertTrue(shortHeader.warnings.contains { $0.code == .binaryTruncated })

        // Root offset out of bounds.
        var badRoot = synthetic
        var badRootBytes = [UInt8](badRoot.toc)
        writeU32(&badRootBytes, at: 0, 99_999)
        badRoot.toc = Data(badRootBytes)
        let outOfBoundsRoot = BinaryNavigationParser.parseContents(resources: badRoot.resources, options: encodingOptions)
        XCTAssertTrue(outOfBoundsRoot.warnings.contains { $0.code == .binaryOutOfBounds })

        // Next-sibling cycle: child1 points to itself.
        var cyclic = synthetic
        var cyclicBytes = [UInt8](cyclic.toc)
        writeU32(&cyclicBytes, at: 4124 + 16, 4124)
        cyclic.toc = Data(cyclicBytes)
        let cyclicResult = BinaryNavigationParser.parseContents(resources: cyclic.resources, options: encodingOptions)
        XCTAssertTrue(cyclicResult.warnings.contains { $0.code == .binaryCycleDetected })
        XCTAssertEqual(cyclicResult.nodes.count, 1)
        XCTAssertEqual(cyclicResult.nodes[0].children.count, 1)
        XCTAssertEqual(cyclicResult.nodes[0].children[0].title, "Тема один")

        // Two-node cycle: book.child -> child; child.next -> book.
        var twoNodeCycle = synthetic
        var twoNodeBytes = [UInt8](twoNodeCycle.toc)
        writeU32(&twoNodeBytes, at: 4144 + 16, 4096)
        twoNodeCycle.toc = Data(twoNodeBytes)
        let twoNodeResult = BinaryNavigationParser.parseContents(resources: twoNodeCycle.resources, options: encodingOptions)
        XCTAssertTrue(twoNodeResult.warnings.contains { $0.code == .binaryCycleDetected })
        XCTAssertLessThanOrEqual(twoNodeResult.flattenedNodes().count, 4)

        // Child offset out of bounds.
        var badChild = synthetic
        var badChildBytes = [UInt8](badChild.toc)
        writeU32(&badChildBytes, at: 4096 + 20, 999_999)
        badChild.toc = Data(badChildBytes)
        let badChildResult = BinaryNavigationParser.parseContents(resources: badChild.resources, options: encodingOptions)
        XCTAssertTrue(badChildResult.warnings.contains { $0.code == .binaryOutOfBounds })
        XCTAssertEqual(badChildResult.nodes.map(\.title), ["Группа"])
        XCTAssertTrue(badChildResult.nodes[0].children.isEmpty)

        // Truncated book node (flags 0x04 but no room for the first-child DWORD).
        var truncatedBook = synthetic
        truncatedBook.toc = synthetic.toc.prefix(4096 + 20)
        let truncatedResult = BinaryNavigationParser.parseContents(resources: truncatedBook.resources, options: encodingOptions)
        XCTAssertTrue(truncatedResult.warnings.contains { $0.code == .binaryTruncated })

        // #URLTBL offset out of bounds: title survives, target is dropped with a warning.
        var badURL = synthetic
        var badURLTopics = [UInt8](badURL.topics)
        writeU32(&badURLTopics, at: 8, 5000)
        badURL.topics = Data(badURLTopics)
        let badURLResult = BinaryNavigationParser.parseContents(resources: badURL.resources, options: encodingOptions)
        XCTAssertTrue(badURLResult.warnings.contains { $0.code == .binaryURLOutOfBounds || $0.code == .binaryOutOfBounds })
        XCTAssertEqual(badURLResult.nodes[0].children[0].title, "Тема один")
        XCTAssertNil(badURLResult.nodes[0].children[0].target)

        // #STRINGS title offset out of bounds: target survives, title is empty, warning emitted.
        var badTitle = synthetic
        var badTitleTopics = [UInt8](badTitle.topics)
        writeU32(&badTitleTopics, at: 4, 99_999)
        badTitle.topics = Data(badTitleTopics)
        let badTitleResult = BinaryNavigationParser.parseContents(resources: badTitle.resources, options: encodingOptions)
        XCTAssertTrue(badTitleResult.warnings.contains { $0.code == .binaryTitleOutOfBounds })
        XCTAssertEqual(badTitleResult.nodes[0].children[0].target, "one.html")
        XCTAssertEqual(badTitleResult.nodes[0].children[0].title, "")

        // Topic index out of bounds in the tree.
        var badIndex = synthetic
        var badIndexBytes = [UInt8](badIndex.toc)
        writeU32(&badIndexBytes, at: 4124 + 8, 99)
        badIndex.toc = Data(badIndexBytes)
        let badIndexResult = BinaryNavigationParser.parseContents(resources: badIndex.resources, options: encodingOptions)
        XCTAssertTrue(badIndexResult.warnings.contains { $0.code == .binaryOutOfBounds })
        XCTAssertEqual(badIndexResult.nodes[0].children.map(\.title), ["Тема два"])

        // Topic table with suspiciously large offsets never traps.
        var hugeURL = synthetic
        var hugeTopics = [UInt8](hugeURL.topics)
        writeU32(&hugeTopics, at: 8, 0xFFFF_FFF0)
        hugeURL.topics = Data(hugeTopics)
        let hugeResult = BinaryNavigationParser.parseContents(resources: hugeURL.resources, options: encodingOptions)
        XCTAssertTrue(hugeResult.warnings.contains { $0.code == .binaryURLOutOfBounds })

        // Depth limit: chain of nested books.
        var deepTOC = [UInt8](repeating: 0, count: 4096)
        var deepStrings: [UInt8] = [0]
        deepStrings.append(contentsOf: Array("G".utf8))
        deepStrings.append(0)
        let nodeCount = 6
        let nodesStart = 4096
        for index in 0..<nodeCount {
            deepTOC.append(contentsOf: [UInt8](repeating: 0, count: 28))
            let offset = nodesStart + index * 28
            writeU32(&deepTOC, at: offset + 4, 0x04)
            writeU32(&deepTOC, at: offset + 8, 1) // #STRINGS offset of "G"
            writeU32(&deepTOC, at: offset + 20, index + 1 < nodeCount ? UInt32(offset + 28) : 0)
        }
        writeU32(&deepTOC, at: 0, 4096)
        let deepResources = BinaryNavigationResources(tocIndex: Data(deepTOC), topics: Data(), strings: Data(deepStrings), urlTable: Data(), urlStrings: Data())
        let depthLimited = BinaryNavigationParser.parseContents(
            resources: deepResources,
            options: encodingOptions,
            limits: BinaryNavigationLimits(maxNodes: 100, maxDepth: 2, maxStringBytes: 1024)
        )
        XCTAssertTrue(depthLimited.warnings.contains { $0.code == .binaryDepthLimitExceeded })
        XCTAssertEqual(depthLimited.flattenedNodes().count, 3)

        let nodeLimited = BinaryNavigationParser.parseContents(
            resources: deepResources,
            options: encodingOptions,
            limits: BinaryNavigationLimits(maxNodes: 1, maxDepth: 10, maxStringBytes: 1024)
        )
        XCTAssertEqual(nodeLimited.flattenedNodes().count, 1)
        XCTAssertTrue(nodeLimited.warnings.contains { $0.code == .binaryNodeLimitExceeded })

        // Unterminated strings beyond maxStringBytes are rejected.
        let longStrings = Data([0]) + Data(repeating: 0x41, count: 4096)
        let longResources = BinaryNavigationResources(tocIndex: nil, topics: synthetic.topics, strings: longStrings, urlTable: synthetic.urlTable, urlStrings: synthetic.urlStrings)
        let longTitle = BinaryNavigationParser.parseTopicList(
            resources: longResources,
            options: encodingOptions,
            limits: BinaryNavigationLimits(maxNodes: 100, maxDepth: 10, maxStringBytes: 16)
        )
        XCTAssertTrue(longTitle.warnings.contains { $0.code == .binaryTitleOutOfBounds || $0.code == .binaryOutOfBounds })
    }

    func testBinaryTopicListFallbackFromSyntheticAndRealFixtureResources() {
        let synthetic = makeSyntheticBinary()
        let list = BinaryNavigationParser.parseTopicList(
            resources: synthetic.resources,
            options: SitemapParseOptions(encoding: .windows1251, mode: .manual)
        )
        XCTAssertTrue(list.isUsable)
        XCTAssertEqual(list.topicCount, 2)
        XCTAssertEqual(list.nodes.map(\.title), ["Тема один", "Тема два"])
        XCTAssertEqual(list.nodes.map(\.target), ["one.html", "two.html"])
        XCTAssertEqual(list.nodes.map(\.origin), [.binaryTopicList, .binaryTopicList])
        XCTAssertEqual(list.nodes.map(\.sourcePosition.utf8Offset), [0, 16])

        let limited = BinaryNavigationParser.parseTopicList(
            resources: synthetic.resources,
            options: SitemapParseOptions(encoding: .windows1251, mode: .manual),
            limits: BinaryNavigationLimits(maxNodes: 1, maxDepth: 10, maxStringBytes: 1024)
        )
        XCTAssertEqual(limited.nodes.count, 1)
        XCTAssertTrue(limited.warnings.contains { $0.code == .binaryNodeLimitExceeded })

        let empty = BinaryNavigationParser.parseTopicList(resources: BinaryNavigationResources(tocIndex: nil, topics: Data(), strings: Data(), urlTable: Data(), urlStrings: Data()), options: SitemapParseOptions(encoding: .windows1251, mode: .manual))
        XCTAssertFalse(empty.isUsable)
        XCTAssertTrue(empty.warnings.contains { $0.code == .binaryEmpty })

        // Real reference book tables extracted from Viewer.Russian.chm (44,870 bytes, /#TOPICS etc.).
        let resources = BinaryNavigationResources(
            tocIndex: nil,
            topics: encodingTestData(base64: "6BAAAMAAAAAYAAAABgAAAGARAAA8AQAAYAAAAAYAAAA4EQAAIAEAACQAAAAGAAAAcBAAAD8AAACQAAAABgAAABARAADqAAAASAAAAAYAAABMEQAALgEAAAwAAAAGAAAAwBAAAIoAAABUAAAABgAAAKwQAABvAAAAhAAAAAYAAAD8EAAA2wAAAAAAAAAGAAAAJBEAAAoBAAA8AAAABgAAANQQAACpAAAAMAAAAAYAAACYEAAAWwAAAHgAAAAGAAAAhBAAAEgAAABsAAAABgAAAA=="),
            strings: encodingTestData(base64: "AM7h5+7wAMvo9uXt5+j/IOgg8OXj6PHy8OD26P8AxO7v7uvt6PLl6/zt4P8g6O307vDs4Pbo/wDP8O735eUAwuLl5OXt6OUAzvLr6Pfo/yBQcm8t4uXw8ejoAMTu7+7r7eXt6OUgTmF2UGFuZWwAy+j25e3n6P86IFVuaXZlcnNhbCBWaWV3ZXIA1+Dx8u4g5+Dk4OLg5ez75SDi7u/w7vH7IChGQVEpAMjx7+7r/Ofu4uDt6OUg7+vg4+jt7uIAz+Dw4Ozl8vD7IOru7ODt5O3u6SDx8vDu6ugA1ODp6/sg7eDx8vDu5eoAUENSRSBSZWd1bGFyIEV4cHJlc3Npb25zIFN5bnRheADE7u/u6+3o8uXr/O375SDo6u7t6ugA0erw+/L75SDu7/bo6ADB6+Dj7uTg8O3u8fLoAMru7fLg6vL7AA=="),
            urlTable: encodingTestData(base64: "fNmRAQgAAACzAAAA+/3aCgUAAAB0AAAAC0vTDQAAAAABAAAAmZMYKQIAAAAsAAAA2e8IPgoAAADfAAAAh/UXWwkAAADMAAAAykCcXwQAAABhAAAAeweDegYAAACJAAAArudmlQEAAAAWAAAALMdb3AwAAAAKAQAAFjSo3QsAAAD0AAAA/CUG5QcAAACaAAAAW7Yo6QMAAABHAAAA"),
            urlStrings: encodingTestData(base64: "AAAAAAAAAAAAQ21kTGluZS5odG1sAAAAAAAAAAAAQ29udGFjdHMuaHRtbAAAAAAAAAAAAEhpZGRlbk9wdGlvbnMuaHRtbAAAAAAAAAAAAEludHJvZHVjdGlvbi5odG1sAAAAAAAAAAAAUmVnRXguaHRtbAAAAAAAAAAAAENyZWRpdHMuaHRtbAAAAAAAAAAAAEZBUS5odG1sAAAAAAAAAAAATGljZW5zZUZyZWUuaHRtbAAAAAAAAAAAAENvbmZpZ0ZpbGVzLmh0bWwAAAAAAAAAAABJY29ucy5odG1sAAAAAAAAAAAAUGx1Z2lucy5odG1sAAAAAAAAAAAASW50cm9OYXYuaHRtbAAAAAAAAAAAAEZyZWVQcm8uaHRtbAA=")
        )
        let real = BinaryNavigationParser.parseTopicList(
            resources: resources,
            options: SitemapParseOptions(encoding: .windows1251, mode: .automatic, evidence: LegacyRepairEvidence(localeEncoding: .windows1251))
        )
        XCTAssertTrue(real.isUsable)
        XCTAssertEqual(real.topicCount, 13)
        XCTAssertEqual(real.nodes.count, 13)
        XCTAssertTrue(real.warnings.isEmpty, "\(real.warnings.map(\.message))")
        let mapping = Dictionary(uniqueKeysWithValues: real.nodes.map { ($0.title, $0.target ?? "") })
        XCTAssertEqual(mapping["Введение"], "Introduction.html")
        XCTAssertEqual(mapping["Отличия Pro-версии"], "FreePro.html")
        XCTAssertEqual(mapping["Часто задаваемые вопросы (FAQ)"], "FAQ.html")
        XCTAssertEqual(mapping["Параметры командной строки"], "CmdLine.html")
        XCTAssertEqual(mapping["Файлы настроек"], "ConfigFiles.html")
        XCTAssertEqual(mapping["Контакты"], "Contacts.html")
        XCTAssertEqual(mapping["Скрытые опции"], "HiddenOptions.html")
        XCTAssertEqual(mapping["PCRE Regular Expressions Syntax"], "RegEx.html")
        XCTAssertEqual(real.labelSummary.improvedLabelCount, 0)
        XCTAssertFalse(real.labelSummary.repairApplied)
        XCTAssertEqual(Set(real.nodes.map(\.id)).count, 13)
        XCTAssertEqual(real.nodes[0].sourcePosition.utf8Offset, 0)
        XCTAssertEqual(real.nodes[1].sourcePosition.utf8Offset, 16)
    }

    // MARK: Binary budgets (malicious oversized / cyclic TOC regression)

    /// Builds a linear chain of 20-byte `#TOCIDX` leaf nodes (flags 0x08, index 0 into #TOPICS)
    /// linked through the next-sibling field, optionally closing into a cycle.
    private func makeChainTOC(nodeCount: Int, nameIndex: UInt32 = 0, lastNext: Int? = nil) -> Data {
        var toc = [UInt8](repeating: 0, count: 4096 + nodeCount * 20)
        writeU32(&toc, at: 0, 4096)
        for index in 0..<nodeCount {
            let offset = 4096 + index * 20
            writeU32(&toc, at: offset + 4, 0x08) // has Local, not a book
            writeU32(&toc, at: offset + 8, nameIndex)
            writeU32(&toc, at: offset + 12, 0)
            let next: UInt32
            if index + 1 < nodeCount {
                next = UInt32(offset + 20)
            } else if let lastNext {
                next = UInt32(lastNext)
            } else {
                next = 0
            }
            writeU32(&toc, at: offset + 16, next)
        }
        return Data(toc)
    }

    private func resourcesReplacingTOC(_ base: SyntheticBinary, with toc: Data) -> BinaryNavigationResources {
        BinaryNavigationResources(
            tocIndex: toc,
            topics: base.topics,
            strings: base.strings,
            urlTable: base.urlTable,
            urlStrings: base.urlStrings
        )
    }

    func testBinaryNavigationEnforcesBudgetsDuringTraversal() {
        let base = makeSyntheticBinary()
        let options = SitemapParseOptions(encoding: .windows1251, mode: .manual)
        // 200,000 nodes in ~4 MiB: a malicious table must not build millions of RawItems/labels.
        let hugeTOC = makeChainTOC(nodeCount: 200_000)
        let hugeResources = resourcesReplacingTOC(base, with: hugeTOC)

        // 1. Node budget is enforced inside walkTOC: only 7 nodes are ever appended/decoded.
        let nodeLimited = BinaryNavigationParser.parseContents(
            resources: hugeResources,
            options: options,
            limits: BinaryNavigationLimits(maxNodes: 7, maxDepth: 100, maxStringBytes: 1024)
        )
        XCTAssertEqual(nodeLimited.flattenedNodes().count, 7)
        XCTAssertTrue(nodeLimited.warnings.contains { $0.code == .binaryNodeLimitExceeded })
        XCTAssertFalse(nodeLimited.warnings.contains { $0.code == .binaryStringBudgetExceeded })
        XCTAssertEqual(Set(nodeLimited.flattenedNodes().map(\.id)).count, 7)
        XCTAssertEqual(nodeLimited.nodes.map(\.title), Array(repeating: "Тема один", count: 7))
        XCTAssertEqual(nodeLimited.nodes.map(\.target), Array(repeating: "one.html", count: 7))

        // 2. Total string budget stops decoding and traversal before the node budget is reached.
        //    Each node consumes 17 bytes (title "Тема один") + 8 bytes (target "one.html") = 25.
        let stringBudget = BinaryNavigationParser.parseContents(
            resources: hugeResources,
            options: options,
            limits: BinaryNavigationLimits(maxNodes: 200_000, maxDepth: 100, maxStringBytes: 1024, maxTotalStringBytes: 30)
        )
        XCTAssertEqual(stringBudget.flattenedNodes().count, 1)
        XCTAssertTrue(stringBudget.warnings.contains { $0.code == .binaryStringBudgetExceeded })
        XCTAssertFalse(stringBudget.warnings.contains { $0.code == .binaryNodeLimitExceeded })

        // 3. Oversized cyclic chain: the cycle is detected and traversal is bounded.
        let cyclicTOC = makeChainTOC(nodeCount: 20_000, lastNext: 4096 + 20 * 10)
        let cyclicResources = resourcesReplacingTOC(base, with: cyclicTOC)
        let cyclic = BinaryNavigationParser.parseContents(
            resources: cyclicResources,
            options: options,
            limits: BinaryNavigationLimits(maxNodes: 50_000, maxDepth: 100, maxStringBytes: 1024)
        )
        XCTAssertEqual(cyclic.flattenedNodes().count, 20_000)
        XCTAssertTrue(cyclic.warnings.contains { $0.code == .binaryCycleDetected })
        XCTAssertFalse(cyclic.warnings.contains { $0.code == .binaryNodeLimitExceeded })

        // The node budget still wins before the cycle is reached.
        let cyclicBudget = BinaryNavigationParser.parseContents(
            resources: cyclicResources,
            options: options,
            limits: BinaryNavigationLimits(maxNodes: 100, maxDepth: 100, maxStringBytes: 1024)
        )
        XCTAssertEqual(cyclicBudget.flattenedNodes().count, 100)
        XCTAssertTrue(cyclicBudget.warnings.contains { $0.code == .binaryNodeLimitExceeded })

        // 4. Runaway malformed chain (every entry has an out-of-range topic index): diagnostics
        //    are capped and traversal stays bounded by the visit budget.
        let badTOC = makeChainTOC(nodeCount: 5_000, nameIndex: 99)
        let badResources = resourcesReplacingTOC(base, with: badTOC)
        let bad = BinaryNavigationParser.parseContents(
            resources: badResources,
            options: options,
            limits: BinaryNavigationLimits(maxNodes: 200_000, maxDepth: 100, maxStringBytes: 1024)
        )
        XCTAssertTrue(bad.nodes.isEmpty)
        XCTAssertLessThanOrEqual(bad.warnings.count, 258)
        XCTAssertTrue(bad.warnings.contains { $0.code == .binaryOutOfBounds })

        // 5. #TOPICS flat listing honours the same total string budget and node budget.
        let listBudget = BinaryNavigationParser.parseTopicList(
            resources: base.resources,
            options: options,
            limits: BinaryNavigationLimits(maxNodes: 100, maxDepth: 10, maxStringBytes: 1024, maxTotalStringBytes: 30)
        )
        XCTAssertEqual(listBudget.nodes.count, 1)
        XCTAssertTrue(listBudget.warnings.contains { $0.code == .binaryStringBudgetExceeded })

        // 6. Depth budget and node budget combine on a nested malicious tree; no crash.
        let zeroBudget = BinaryNavigationParser.parseContents(
            resources: hugeResources,
            options: options,
            limits: BinaryNavigationLimits(maxNodes: 0, maxDepth: 100, maxStringBytes: 1024)
        )
        XCTAssertTrue(zeroBudget.nodes.isEmpty)
        XCTAssertTrue(zeroBudget.warnings.contains { $0.code == .binaryNodeLimitExceeded })

        // 7. Real synthetic fixture still yields the exact tree under default limits.
        let normal = BinaryNavigationParser.parseContents(
            resources: base.resources,
            options: options,
            limits: BinaryNavigationLimits(maxNodes: 7, maxDepth: 100, maxStringBytes: 1024)
        )
        XCTAssertTrue(normal.warnings.isEmpty, "\(normal.warnings.map(\.message))")
        XCTAssertEqual(normal.flattenedNodes().count, 3)
    }

}
