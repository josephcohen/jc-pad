import AppKit
import XCTest

/// Verifies the typography craft pass: display tracking, push-out line breaking, ligatures,
/// x-height–matched inline code pills, softened link underlines, tabular digits in tables &
/// ordered lists, character-based dynamic measure, print widow/orphan avoidance, book reader
/// optical CSS, and Markdown-safe Smart Punctuation with single-Backspace revert.
@MainActor
final class TypographyCraftTests: XCTestCase {
    private func styled(_ text: String, _ prefs: TypographyPreferences = .default) -> MarkdownTextStorage {
        let storage = MarkdownTextStorage(highlighter: MarkdownHighlighter(theme: Theme.standard.with(prefs)))
        storage.load(text)
        storage.finishHighlighting()
        return storage
    }

    // MARK: Editor micro-typography

    func testDisplayTrackingAppliesToNamedFamiliesAndSkipsSystemOpticalFonts() throws {
        let text = "# Title\n## Section\n### Sub\n#### Minor\nBody line."
        let ns = text as NSString

        let helv = styled(text, .default)
        let h1Track = try XCTUnwrap(helv.attribute(.tracking, at: ns.range(of: "Title").location, effectiveRange: nil) as? CGFloat)
        let h2Track = try XCTUnwrap(helv.attribute(.tracking, at: ns.range(of: "Section").location, effectiveRange: nil) as? CGFloat)
        let h3Track = try XCTUnwrap(helv.attribute(.tracking, at: ns.range(of: "Sub").location, effectiveRange: nil) as? CGFloat)
        XCTAssertLessThan(h1Track, h2Track, "H1 tightens more than H2")
        XCTAssertLessThan(h2Track, h3Track, "H2 tightens more than H3")
        XCTAssertLessThan(h3Track, 0, "H3 has gentle negative tracking")
        XCTAssertNil(helv.attribute(.tracking, at: ns.range(of: "Minor").location, effectiveRange: nil))
        XCTAssertNil(helv.attribute(.tracking, at: ns.range(of: "Body").location, effectiveRange: nil))

        for system in [TypographyPreferences.EditorFont.sfPro, .newYork] {
            var p = TypographyPreferences()
            p.font = system
            let s = styled(text, p)
            XCTAssertNil(s.attribute(.tracking, at: ns.range(of: "Title").location, effectiveRange: nil),
                         "\(system.label) uses native CoreText optical tracking")
        }
    }

    func testPushOutLineBreakStrategyAndLigatures() throws {
        let text = "# Heading\n\nBody with `inline` and [link](https://example.com).\n\n```\nlet a = 1\n```"
        let ns = text as NSString
        let s = styled(text)

        let bodyStyle = try XCTUnwrap(s.attribute(.paragraphStyle, at: ns.range(of: "Body").location, effectiveRange: nil) as? NSParagraphStyle)
        let headingStyle = try XCTUnwrap(s.attribute(.paragraphStyle, at: ns.range(of: "Heading").location, effectiveRange: nil) as? NSParagraphStyle)
        let codeStyle = try XCTUnwrap(s.attribute(.paragraphStyle, at: ns.range(of: "let a").location, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertTrue(bodyStyle.lineBreakStrategy.contains(.pushOut))
        XCTAssertTrue(headingStyle.lineBreakStrategy.contains(.pushOut))
        XCTAssertFalse(codeStyle.lineBreakStrategy.contains(.pushOut), "code blocks keep exact wrapping")

        XCTAssertEqual(s.attribute(.ligature, at: ns.range(of: "Body").location, effectiveRange: nil) as? Int, 1)
        XCTAssertEqual(s.attribute(.ligature, at: ns.range(of: "inline").location, effectiveRange: nil) as? Int, 0)
        XCTAssertEqual(s.attribute(.ligature, at: ns.range(of: "let a").location, effectiveRange: nil) as? Int, 0)

        // Inline code uses .mdInlineCode pill attribute rather than raw .backgroundColor.
        let inlineAt = ns.range(of: "inline").location
        XCTAssertEqual(s.attribute(.mdInlineCode, at: inlineAt, effectiveRange: nil) as? Bool, true)
        XCTAssertNil(s.attribute(.backgroundColor, at: inlineAt, effectiveRange: nil))

        // Link uses softened underline color.
        let linkAt = ns.range(of: "link").location
        XCTAssertEqual(s.attribute(.underlineColor, at: linkAt, effectiveRange: nil) as? NSColor,
                       Theme.standard.mdLinkUnderline.platform)
    }

    func testInlineCodeMatchesBodyXHeight() {
        let theme = Theme.standard
        let helv = theme.editorFont(size: 17)
        var nyPrefs = TypographyPreferences()
        nyPrefs.font = .newYork
        let ny = Theme.standard.with(nyPrefs).editorFont(size: 17)
        let helvCode = theme.inlineCodeFont(matching: helv)
        let nyCode = Theme.standard.with(nyPrefs).inlineCodeFont(matching: ny)
        XCTAssertLessThan(nyCode.pointSize, helvCode.pointSize, "lower x-height serif gets proportionally smaller inline code")
    }

    // MARK: Tabular figures & dynamic measure

    func testTabularDigitsAlignInSystemFontsAndTables() throws {
        var sfPrefs = TypographyPreferences()
        sfPrefs.font = .sfPro
        let sfTheme = Theme.standard.with(sfPrefs)
        let body = sfTheme.editorFont(size: 17)
        let tab = Theme.tabularDigits(body)
        let w1 = ("11111" as NSString).size(withAttributes: [.font: tab]).width
        let w8 = ("88888" as NSString).size(withAttributes: [.font: tab]).width
        XCTAssertEqual(w1, w8, accuracy: 0.01, "tabular digits align 1 and 8 identically in SF Pro")

        let md = "| Item | Price |\n| --- | ---: |\n| A | 111 |\n| B | 888 |"
        let table = try XCTUnwrap(MarkdownTables.blocks(in: md).first)
        let block = TableBlock(table: table, availableWidth: 520, theme: sfTheme)
        let cellFont = try XCTUnwrap(block.cells[1][1].attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        XCTAssertEqual(("111" as NSString).size(withAttributes: [.font: cellFont]).width,
                       ("888" as NSString).size(withAttributes: [.font: cellFont]).width, accuracy: 0.01)
        XCTAssertLessThan(cellFont.pointSize, sfTheme.editorSize, "table text scales slightly under prose size")
    }

    func testWideOrderedListNumbersExpandGutterWithoutColliding() throws {
        let text = "1. First\n100. Hundredth"
        let ns = text as NSString
        let s = styled(text)
        let p1 = try XCTUnwrap(s.attribute(.paragraphStyle, at: ns.range(of: "First").location, effectiveRange: nil) as? NSParagraphStyle)
        let p100 = try XCTUnwrap(s.attribute(.paragraphStyle, at: ns.range(of: "Hundredth").location, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertGreaterThan(p100.headIndent, p1.headIndent, "three-digit number widens the gutter")
        XCTAssertGreaterThanOrEqual(p100.firstLineHeadIndent, 0)
    }

    func testMeasureAdaptsToFontFamilyWidthWithoutCrowdingMarginsAtLargeSizes() {
        var mono = TypographyPreferences()
        mono.font = .sfMono
        XCTAssertGreaterThan(Theme.standard.with(mono).editorMeasure, Theme.standard.editorMeasure,
                             "wider monospaced glyphs get a wider column")
        var large = TypographyPreferences()
        large.size = 27
        XCTAssertEqual(Theme.standard.with(large).editorMeasure, Theme.standard.editorMeasure,
                       "enlarging Helvetica Neue preserves the column budget for the Project Rail and margin notes")
    }

    func testBundledEditorialFontsLoadWithTraitsAndAdjustedMeasure() throws {
        let available = Theme.availableEditorFonts
        XCTAssertTrue(available.contains(.iaWriterQuattro), "bundled iA Writer Quattro registers automatically")
        XCTAssertTrue(available.contains(.newsreader), "bundled Newsreader registers automatically")

        var quattro = TypographyPreferences()
        quattro.font = .iaWriterQuattro
        var newsreader = TypographyPreferences()
        newsreader.font = .newsreader

        XCTAssertGreaterThan(Theme.standard.with(quattro).editorMeasure, Theme.standard.editorMeasure,
                             "wider Quattro duospace widens the measure to preserve ~65ch rhythm")
        XCTAssertLessThan(Theme.standard.with(newsreader).editorMeasure, Theme.standard.editorMeasure,
                          "compact Newsreader serif trims the measure slightly")

        let text = "# Title\n\nBody **bold** *italic* ***both***."
        let ns = text as NSString
        for choice in [TypographyPreferences.EditorFont.iaWriterQuattro, .newsreader] {
            var p = TypographyPreferences()
            p.font = choice
            let s = styled(text, p)
            let body = try XCTUnwrap(s.attribute(.font, at: ns.range(of: "Body").location, effectiveRange: nil) as? NSFont)
            let bold = try XCTUnwrap(s.attribute(.font, at: ns.range(of: "bold").location, effectiveRange: nil) as? NSFont)
            let italic = try XCTUnwrap(s.attribute(.font, at: ns.range(of: "italic").location, effectiveRange: nil) as? NSFont)
            let both = try XCTUnwrap(s.attribute(.font, at: ns.range(of: "both").location, effectiveRange: nil) as? NSFont)
            XCTAssertEqual(body.familyName, choice.family)
            XCTAssertTrue(bold.fontDescriptor.symbolicTraits.contains(.bold), "\(choice.label) bold")
            XCTAssertTrue(italic.fontDescriptor.symbolicTraits.contains(.italic), "\(choice.label) italic")
            XCTAssertTrue(both.fontDescriptor.symbolicTraits.contains(.bold), "\(choice.label) bold-italic bold")
            XCTAssertTrue(both.fontDescriptor.symbolicTraits.contains(.italic), "\(choice.label) bold-italic italic")
        }
    }

    // MARK: Print widow/orphan avoidance & Book Reader optical CSS

    func testPrintPaginationAvoidsParagraphOrphansAndWidows() {
        // 6 single lines, then a 3-line paragraph spanning lines 6..8, then 5 lines (page height = 140 -> 7 lines).
        // Naive cut at 140 would leave line 6 (first line of paragraph) stranded as an orphan at the page bottom.
        let lines: [NotePrint.Line] = (0..<14).map { i in
            let paraFirst = i <= 5 || i == 6 || i >= 9
            let paraLast = i <= 5 || i == 8 || i >= 9
            return NotePrint.Line(top: CGFloat(i) * 20, bottom: CGFloat(i + 1) * 20,
                                  heading: false, blank: false, paragraphFirst: paraFirst, paragraphLast: paraLast)
        }
        let pages = NotePrint.pages(lines: lines, ink: [], textHeight: 140)
        XCTAssertEqual(pages.first?.bottom, 120, "cuts before the paragraph instead of stranding its opening line as an orphan")
    }

    func testBookReaderCSSIncludesOpticalTypographyProperties() {
        XCTAssertTrue(BookReaderScript.source.contains("hanging-punctuation:first last allow-end"))
        XCTAssertTrue(BookReaderScript.source.contains("text-wrap:pretty"))
        XCTAssertTrue(BookReaderScript.source.contains("font-variant-numeric:tabular-nums"))
    }

    // MARK: Markdown-safe Smart Punctuation

    func testSmartPunctuationConvertsProseAndRespectsMarkdownSyntax() {
        func apply(_ initial: String, typing ch: String, inCode: Bool = false) -> SmartPunctuation.Edit? {
            let ns = initial as NSString
            return SmartPunctuation.edit(for: ch, at: NSRange(location: ns.length, length: 0), in: ns, inCodeBlock: inCode)
        }

        // Opening and closing double quotes.
        XCTAssertEqual(apply("", typing: "\"")?.replacement, "\u{201C}")
        XCTAssertEqual(apply("She said ", typing: "\"")?.replacement, "\u{201C}")
        XCTAssertEqual(apply("**", typing: "\"")?.replacement, "\u{201C}")
        XCTAssertEqual(apply("She said \u{201C}hello", typing: "\"")?.replacement, "\u{201D}")

        // Opening single quote vs apostrophe / closing quote.
        XCTAssertEqual(apply("He said ", typing: "'")?.replacement, "\u{2018}")
        XCTAssertEqual(apply("don", typing: "'")?.replacement, "\u{2019}")
        XCTAssertEqual(apply("Eddie", typing: "'")?.replacement, "\u{2019}")

        // Em dash in prose, never at line start (`---` horizontal rule) or inside pipe tables.
        let dash = apply("Wait -", typing: "-")
        XCTAssertEqual(dash?.replacement, "\u{2014}")
        XCTAssertEqual(dash?.undoOriginal, "--")
        XCTAssertNil(apply("-", typing: "-"), "line-leading -- stays ASCII for thematic breaks")
        XCTAssertNil(apply("--", typing: "-"), "line-leading --- stays ASCII")
        XCTAssertNil(apply("> -", typing: "-"), "blockquote-leading rule stays ASCII")
        XCTAssertNil(apply("| -", typing: "-"), "pipe table separator stays ASCII")

        // Ellipsis.
        let dots = apply("Wait..", typing: ".")
        XCTAssertEqual(dots?.replacement, "\u{2026}")
        XCTAssertEqual(dots?.undoOriginal, "...")

        // Skips code blocks, inline code, fences, and link destinations.
        XCTAssertNil(apply("let s = ", typing: "\"", inCode: true))
        XCTAssertNil(apply("Use `foo", typing: "\""))
        XCTAssertNotNil(apply("Use `foo` ", typing: "\""), "resumes after closing backtick")
        XCTAssertNil(apply("[site](https://example.com/", typing: "-"))
        XCTAssertNil(apply("```", typing: "\""))
    }

    func testEditorSmartPunctuationAndSingleBackspaceRevert() throws {
        let controller = EditorController()
        let scroll = controller.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        defer { window.close() }

        controller.load("Hello ", editable: true)
        let tv = try XCTUnwrap(controller.textView)
        controller.selection = NSRange(location: 6, length: 0)
        tv.insertText("\"", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(controller.text, "Hello \u{201C}", "opening curly quote")
        tv.deleteBackward(nil)
        XCTAssertEqual(controller.text, "Hello \"", "immediate Backspace reverts to straight quote")

        // Em dash + immediate Backspace revert.
        controller.load("Wait -", editable: true)
        controller.selection = NSRange(location: 6, length: 0)
        tv.insertText("-", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(controller.text, "Wait \u{2014}")
        tv.deleteBackward(nil)
        XCTAssertEqual(controller.text, "Wait --")

        // Toggle off in preferences disables conversion.
        var off = TypographyPreferences()
        off.smartPunctuation = false
        controller.setTypography(off)
        controller.load("Hello ", editable: true)
        controller.selection = NSRange(location: 6, length: 0)
        tv.insertText("\"", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(controller.text, "Hello \"")
    }

    // MARK: Wide-pane optical margins

    func testOpticalMarginsActivateOnWidePanesAndStayInsideOnNarrowAndExcerpts() throws {
        let md = """
        # Title

        Prose line.

        > Plain quote line.

        - Top bullet
          - Nested bullet
        1. First ordered
        - [ ] Open task

        > [!excerpt]
        > - Excerpt bullet
        >
        > From Source
        """
        let ns = md as NSString

        // Wide pane (900 pt): optical margins active, top-level spine aligns at x = 0, excerpt stays inset.
        let wide = EditorController()
        let wideScroll = wide.makeScrollView()
        let wideWin = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 800),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        wideWin.isReleasedWhenClosed = false
        wideScroll.frame = wideWin.contentLayoutRect
        wideWin.contentView = wideScroll
        defer { wideWin.close() }
        wide.load(md, editable: true)
        wideScroll.layoutSubtreeIfNeeded()
        XCTAssertTrue(wide.opticalMarginsActive)
        XCTAssertEqual(wide.markdownLayout?.outdentMargins, true)

        func headIndent(_ word: String, in storage: MarkdownTextStorage) throws -> CGFloat {
            let style = try XCTUnwrap(storage.attribute(.paragraphStyle, at: ns.range(of: word).location, effectiveRange: nil) as? NSParagraphStyle)
            return style.headIndent
        }
        XCTAssertEqual(try headIndent("Plain quote", in: wide.storage), 0, "plain quote aligns to prose spine")
        XCTAssertEqual(try headIndent("Top bullet", in: wide.storage), 0, "level-0 bullet aligns to prose spine")
        XCTAssertGreaterThan(try headIndent("Nested bullet", in: wide.storage), 15, "nested bullet indents one gutter")
        let orderedStyle = try XCTUnwrap(wide.storage.attribute(.paragraphStyle, at: ns.range(of: "First ordered").location, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertEqual(orderedStyle.firstLineHeadIndent, 0, "level-0 ordered number sits flush on the left spine")
        XCTAssertGreaterThan(orderedStyle.headIndent, 15, "wrapped ordered lines hang cleanly under the text")
        XCTAssertEqual(try headIndent("Open task", in: wide.storage), 0, "level-0 task aligns to prose spine")
        XCTAssertGreaterThan(try headIndent("Excerpt bullet", in: wide.storage), Theme.standard.excerptPad,
                             "excerpt box list stays inside the gray card")

        // Task box sits cleanly in the left margin (x < 0) and still hit-tests accurately.
        let lm = try XCTUnwrap(wide.markdownLayout)
        lm.ensureLayout(for: try XCTUnwrap(lm.textContainers.first))
        let taskBox = try XCTUnwrap(lm.taskBoxRect(onLineAt: ns.range(of: "- [ ] Open task").location))
        XCTAssertLessThan(taskBox.maxX, 0, "outdented checkbox hangs in the left optical margin")
        XCTAssertNotNil(lm.taskBox(atContainerPoint: CGPoint(x: taskBox.midX, y: taskBox.midY), minimumTarget: .zero))

        // VoiceOver still speaks outdented ordered numbers.
        let orderedRange = ns.lineRange(for: ns.range(of: "First ordered"))
        XCTAssertTrue(EditorAccessibility.spoken(wide.storage, range: orderedRange).hasPrefix("1. "))

        // Narrow pane (540 pt): optical margins stay off so markers never crowd the window edge.
        let narrow = EditorController()
        let narrowScroll = narrow.makeScrollView()
        let narrowWin = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 800),
                                 styleMask: [.borderless], backing: .buffered, defer: false)
        narrowWin.isReleasedWhenClosed = false
        narrowScroll.frame = narrowWin.contentLayoutRect
        narrowWin.contentView = narrowScroll
        defer { narrowWin.close() }
        narrow.load(md, editable: true)
        narrowScroll.layoutSubtreeIfNeeded()
        XCTAssertFalse(narrow.opticalMarginsActive)
        XCTAssertGreaterThan(try headIndent("Top bullet", in: narrow.storage), 15)
        XCTAssertGreaterThan(try headIndent("Plain quote", in: narrow.storage), 10)

        // Preference toggle off disables optical margins even on a wide pane.
        var off = TypographyPreferences()
        off.opticalMargins = false
        wide.setTypography(off)
        wideScroll.layoutSubtreeIfNeeded()
        XCTAssertFalse(wide.opticalMarginsActive)
        XCTAssertGreaterThan(try headIndent("Top bullet", in: wide.storage), 15)
    }

    func testSnapshotsOfBundledFontsAndOpticalMargins() throws {
        var quattro = TypographyPreferences()
        quattro.font = .iaWriterQuattro
        let qLight = try XCTUnwrap(EditorSnapshotTests.render(EditorSnapshotTests.sample, dark: false) { $0.setTypography(quattro) })
        _ = try EditorSnapshotTests.write(qLight, name: "editor-quattro-light")

        var newsreader = TypographyPreferences()
        newsreader.font = .newsreader
        let nDark = try XCTUnwrap(EditorSnapshotTests.render(EditorSnapshotTests.sample, dark: true) { $0.setTypography(newsreader) })
        _ = try EditorSnapshotTests.write(nDark, name: "editor-newsreader-dark")

        let nestedBullets = """
        ## Strategic Paths

        - Operational leverage across legacy categories where software and industrial design compound together:
          - Operational compression: Acquire a profitable $5M–$20M revenue legacy brand running on spreadsheets and legacy ERP. Drop in agents, cut back-office bloat, and immediately expand EBITDA margins.
          - Design arbitrage: Legacy physical brands almost always have strong distribution, loyal customers, and tired industrial design. Refreshing the product line raises gross margins without starting from zero.
        - Turn internal capabilities into a high-ticket studio—selling AI ops transformations and rapid design-to-launch sprints to other physical-product brands without dilution.
        - Inside-the-building due diligence: Get paid to look under the hood of real physical-product companies and see which workflows repeat across categories.

        - Model 1: The “AI-Native Braun / Dyson” (Build New Products)
          - Traditional hardware is a brutal venture bet because one product takes 3 years and $30M. A proprietary operating system turns hardware from a single-bet lottery into a compounding product engine.
        - The Hybrid Thesis: Acquire 1–2 profitable, sleepy legacy physical brands specifically for their existing distribution, retail doors, certifications, and cash flow—then plug them into the engine.
        """
        let nestedDark = try XCTUnwrap(EditorSnapshotTests.render(nestedBullets, dark: true, size: NSSize(width: 900, height: 1100)))
        _ = try EditorSnapshotTests.write(nestedDark, name: "editor-nested-bullets-dark")
    }

    func testDarkModeOpticalTrackingAndListItemBreathingRoom() throws {
        let text = "# Heading\n\nPlain body with `code`.\n- First item\n  - Child item"
        let ns = text as NSString

        let light = MarkdownTextStorage(highlighter: MarkdownHighlighter(theme: .standard, isDark: false))
        light.load(text); light.finishHighlighting()
        XCTAssertNil(light.attribute(.tracking, at: ns.range(of: "Plain").location, effectiveRange: nil))

        let dark = MarkdownTextStorage(highlighter: MarkdownHighlighter(theme: .standard, isDark: true))
        dark.load(text); dark.finishHighlighting()
        let darkTrack = try XCTUnwrap(dark.attribute(.tracking, at: ns.range(of: "Plain").location, effectiveRange: nil) as? CGFloat)
        XCTAssertGreaterThan(darkTrack, 0, "dark mode opens prose tracking slightly to counter OLED halation")
        XCTAssertNil(dark.attribute(.tracking, at: ns.range(of: "code").location, effectiveRange: nil), "inline code keeps exact tracking")

        let firstStyle = try XCTUnwrap(dark.attribute(.paragraphStyle, at: ns.range(of: "First").location, effectiveRange: nil) as? NSParagraphStyle)
        let childStyle = try XCTUnwrap(dark.attribute(.paragraphStyle, at: ns.range(of: "Child").location, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertGreaterThanOrEqual(firstStyle.paragraphSpacing, 5, "list items have built-in vertical breathing room")
        XCTAssertGreaterThanOrEqual(childStyle.headIndent - firstStyle.headIndent, 25, "nested items step clearly inward")
    }
}
