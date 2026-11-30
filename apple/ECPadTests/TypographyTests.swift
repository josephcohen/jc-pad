import AppKit
import XCTest

/// Settings › Writing › Text (`TypographyPreferences`): storage, the fonts offered, the
/// attributes each control changes, and a change applied to an open note in place.
@MainActor
final class TypographyTests: XCTestCase {
    /// A non-default combination used across the tests and the snapshots.
    static let custom: TypographyPreferences = {
        var p = TypographyPreferences()
        p.font = .georgia
        p.size = 20
        p.lineSpacing = 1.8
        p.paragraphSpacing = .medium
        p.blankLine = .half
        p.lineWidth = .wide
        p.headingSize = .large
        return p
    }()

    override func tearDown() {
        // Model tests write the app-wide preference: leave the test process at the defaults.
        TypographyPreferences.default.save()
        super.tearDown()
    }

    private func styled(_ text: String, _ prefs: TypographyPreferences) -> MarkdownTextStorage {
        let storage = MarkdownTextStorage(highlighter: MarkdownHighlighter(theme: Theme.standard.with(prefs)))
        storage.load(text)
        storage.finishHighlighting()
        return storage
    }

    private func font(_ s: NSAttributedString, at i: Int) throws -> NSFont {
        try XCTUnwrap(s.attribute(.font, at: i, effectiveRange: nil) as? NSFont)
    }

    private func paragraph(_ s: NSAttributedString, at i: Int) throws -> NSParagraphStyle {
        try XCTUnwrap(s.attribute(.paragraphStyle, at: i, effectiveRange: nil) as? NSParagraphStyle)
    }

    // MARK: Defaults, storage, clamping

    func testDefaultsAreTheDesignTokens() throws {
        let t = Theme.standard
        XCTAssertEqual(t.typography, .default)
        XCTAssertEqual(t.editorSize, 17)
        XCTAssertEqual(t.editorLineHeight, 1.55)
        XCTAssertEqual(t.editorMeasure, 520)
        XCTAssertEqual([t.h1Size, t.h2Size, t.h3Size, t.h4Size], [1.62, 1.30, 1.12, 1.0])
        XCTAssertEqual(t.editorParagraphSpacing, 0)
        XCTAssertFalse(t.halvesEveryBlankLine)
        XCTAssertTrue(t.typography.smartPunctuation)
        XCTAssertEqual(t.editorFont(size: 17).familyName, "Helvetica Neue")
        // The default body paragraph is exactly what it was: no space after it.
        let s = styled("Plain line.\n\nNext.", .default)
        XCTAssertEqual(try paragraph(s, at: 0).paragraphSpacing, 0)
        XCTAssertEqual(try font(s, at: 0).pointSize, 17)
    }

    func testRoundTripAndClamp() throws {
        let suite = "ecpad.typography.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(TypographyPreferences.load(from: defaults), .default, "nothing saved")
        Self.custom.save(to: defaults)
        XCTAssertEqual(TypographyPreferences.load(from: defaults), Self.custom)
        TypographyPreferences.default.save(to: defaults)
        XCTAssertNil(defaults.object(forKey: TypographyPreferences.storageKey), "defaults leave nothing behind")

        var p = TypographyPreferences()
        p.size = 40; XCTAssertEqual(p.clamped().size, 34)
        p.size = 5; XCTAssertEqual(p.clamped().size, 13)
        p.size = 17.4; XCTAssertEqual(p.clamped().size, 17)
        p.size = .nan; XCTAssertEqual(p.clamped().size, 17)
        p.lineSpacing = 3; XCTAssertEqual(p.clamped().lineSpacing, 2.0, accuracy: 0.0001)
        p.lineSpacing = 1.0; XCTAssertEqual(p.clamped().lineSpacing, 1.2, accuracy: 0.0001)
        p.lineSpacing = 1.33; XCTAssertEqual(p.clamped().lineSpacing, 1.35, accuracy: 0.0001)

        // Stored by another build: unknown values and missing fields fall back, numbers clamp.
        let json = #"{"font":"comicSans","size":99,"lineSpacing":1.6,"lineWidth":"wide","headingSize":"enormous"}"#
        let decoded = try JSONDecoder().decode(TypographyPreferences.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.font, .helveticaNeue)
        XCTAssertEqual(decoded.size, 34)
        XCTAssertEqual(decoded.lineSpacing, 1.6, accuracy: 0.0001)
        XCTAssertEqual(decoded.lineWidth, .wide)
        XCTAssertEqual(decoded.headingSize, .standard)
        XCTAssertEqual(decoded.paragraphSpacing, .none)
        XCTAssertEqual(decoded.blankLine, .full)
        defaults.set(Data("not json".utf8), forKey: TypographyPreferences.storageKey)
        XCTAssertEqual(TypographyPreferences.load(from: defaults), .default)
    }

    // MARK: Fonts

    func testFontsAreFilteredToInstalledFamilies() {
        typealias F = TypographyPreferences.EditorFont
        XCTAssertEqual(F.available(isInstalled: { $0 == "Georgia" }), [.newYork, .sfPro, .sfMono, .georgia],
                       "system designs always, named families only when installed")
        XCTAssertEqual(F.available(isInstalled: { _ in true }), F.allCases)
        XCTAssertEqual(F.allCases.map(\.label), ["Helvetica Neue", "New York", "SF Pro", "SF Mono",
                                                  "iA Writer Quattro", "Newsreader", "Georgia",
                                                  "Avenir Next", "Iowan Old Style", "Charter", "Seravek", "Athelas", "Baskerville"])
        let here = Theme.availableEditorFonts
        XCTAssertEqual(here.first, .helveticaNeue)
        for system in [F.newYork, .sfPro, .sfMono] { XCTAssertTrue(here.contains(system)) }
        XCTAssertEqual(Theme.font(.georgia, size: 17) != nil, Theme.isInstalled("Georgia"), "a family font only when installed")
    }

    /// Every face this Mac has: body in that face, headings the same family in bold, code monospaced.
    func testEachFontSetsBodyAndBoldHeadingsAndKeepsCodeMonospaced() throws {
        let text = "# Title\n\nBody with **bold** and *italic* and `code`.\n\n```\nlet x = 1\n```"
        let ns = text as NSString
        for choice in Theme.availableEditorFonts {
            var p = TypographyPreferences()
            p.font = choice
            let s = styled(text, p)
            let expected = try XCTUnwrap(Theme.font(choice, size: 17), choice.label)
            let body = try font(s, at: ns.range(of: "Body").location)
            XCTAssertEqual(body.fontName, expected.fontName, choice.label)
            let heading = try font(s, at: ns.range(of: "Title").location)
            XCTAssertTrue(heading.fontDescriptor.symbolicTraits.contains(.bold), "\(choice.label) heading is bold: \(heading.fontName)")
            XCTAssertEqual(heading.familyName, body.familyName, "\(choice.label): headings use the same family")
            XCTAssertEqual(heading.pointSize, 17 * Theme.standard.h1Size, accuracy: 0.01)
            let bold = try font(s, at: ns.range(of: "bold").location)
            XCTAssertTrue(bold.fontDescriptor.symbolicTraits.contains(.bold), "\(choice.label) **bold**")
            let italic = try font(s, at: ns.range(of: "italic").location)
            if choice != .sfMono { XCTAssertTrue(italic.fontDescriptor.symbolicTraits.contains(.italic), "\(choice.label) *italic*: \(italic.fontName)") }
            XCTAssertTrue(try font(s, at: ns.range(of: "code").location).isFixedPitch, "\(choice.label) inline code")
            XCTAssertTrue(try font(s, at: ns.range(of: "let x").location).isFixedPitch, "\(choice.label) code block")
        }
        var georgia = TypographyPreferences()
        georgia.font = .georgia
        if Theme.isInstalled("Georgia") {
            XCTAssertEqual(try font(styled("Body", georgia), at: 0).familyName, "Georgia")
        }
    }

    // MARK: Each control

    func testSizeAndLineSpacing() throws {
        var p = TypographyPreferences()
        p.size = 21
        p.lineSpacing = 2.0
        let s = styled("Body line.\n## Heading", p)
        let body = try font(s, at: 0)
        XCTAssertEqual(body.pointSize, 21)
        let natural = body.ascender - body.descender + body.leading
        XCTAssertEqual(try paragraph(s, at: 0).lineSpacing, 21 * 2.0 - natural, accuracy: 0.01, "CSS-like line height 2.0")
        XCTAssertEqual(try font(s, at: 14).pointSize, 21 * Theme.standard.h2Size, accuracy: 0.01, "headings scale with the size")
    }

    func testParagraphSpacingAfterWrittenParagraphsOnly() throws {
        let text = "Body.\n\n- Item\n> Quote\n## Heading\n```\ncode\n```"
        let ns = text as NSString
        for spacing in TypographyPreferences.ParagraphSpacing.allCases {
            var p = TypographyPreferences()
            p.paragraphSpacing = spacing
            let s = styled(text, p)
            let after = (17 * spacing.em).rounded()
            XCTAssertEqual(try paragraph(s, at: 0).paragraphSpacing, after, "\(spacing) body")
            let listAfter = max(after, (17 * Theme.standard.listItemSpacing).rounded())
            XCTAssertEqual(try paragraph(s, at: ns.range(of: "Item").location).paragraphSpacing, listAfter, "\(spacing) list")
            XCTAssertEqual(try paragraph(s, at: ns.range(of: "Quote").location).paragraphSpacing, after, "\(spacing) quote")
            XCTAssertEqual(try paragraph(s, at: 6).paragraphSpacing, 0, "\(spacing): a blank line gets none")
            XCTAssertEqual(try paragraph(s, at: ns.range(of: "Heading").location).paragraphSpacing,
                           (17 * Theme.standard.h2Size * Theme.standard.headingSpaceAfter), accuracy: 0.01, "\(spacing): headings keep theirs")
            XCTAssertEqual(try paragraph(s, at: ns.range(of: "code").location).paragraphSpacing, 0, "\(spacing): code")
        }
        XCTAssertEqual(TypographyPreferences.ParagraphSpacing.allCases.map(\.em), [0, 0.3, 0.6, 1.0])
    }

    func testBlankLineHeight() throws {
        let text = "### Day\n\nText.\n\n\nMore."
        let underHeading = 8, secondBlank = 16
        let full = styled(text, .default)
        XCTAssertEqual(try paragraph(full, at: underHeading).maximumLineHeight, 0, "Full: the blank line under a heading keeps a whole line")
        XCTAssertGreaterThan(try paragraph(full, at: secondBlank).maximumLineHeight, 0, "Full: blank runs still collapse")
        var p = TypographyPreferences()
        p.blankLine = .half
        let half = styled(text, p)
        let halfLine = (17 * 1.55 * Theme.standard.blankRunScale).rounded()
        XCTAssertEqual(try paragraph(half, at: underHeading).maximumLineHeight, halfLine, "Half: every blank line")
        XCTAssertEqual(try paragraph(half, at: secondBlank).maximumLineHeight, halfLine)
        XCTAssertEqual(try paragraph(half, at: 10).maximumLineHeight, 0, "text lines are untouched")
    }

    func testLineWidthMovesTheColumn() {
        let widths: [(TypographyPreferences.LineWidth, CGFloat)] = [(.narrow, 260), (.medium, 240), (.wide, 180), (.full, 40)]
        for (width, inset) in widths {
            var p = TypographyPreferences()
            p.lineWidth = width
            XCTAssertEqual(Theme.standard.with(p).editorColumnInset(paneWidth: 1000), inset, "\(width)")
        }
        XCTAssertEqual(TypographyPreferences.LineWidth.allCases.prefix(3).map(\.measure), [480, 520, 640])
    }

    /// An odd pane width (983 pt: a 1000 pt pane beside a legacy scroll bar when a mouse
    /// is connected) still gets the whole measure, so wrapping never depends on the scroller.
    func testOddPaneWidthKeepsTheWholeMeasure() {
        for lineWidth in TypographyPreferences.LineWidth.allCases.prefix(3) {
            var p = TypographyPreferences()
            p.lineWidth = lineWidth
            let theme = Theme.standard.with(p)
            for pane in [983.0, 984.0, 985.0, 1001.0] as [CGFloat] {
                XCTAssertEqual(pane - 2 * theme.editorColumnInset(paneWidth: pane), lineWidth.measure, "\(lineWidth) \(pane)")
            }
        }
    }

    func testHeadingSizeScalesH1ToH4() throws {
        let text = "# One\n## Two\n### Three\n#### Four"
        let ns = text as NSString
        for size in TypographyPreferences.HeadingSize.allCases {
            var p = TypographyPreferences()
            p.headingSize = size
            let s = styled(text, p)
            for (word, em) in [("One", 1.62), ("Two", 1.30), ("Three", 1.12), ("Four", 1.0)] as [(String, CGFloat)] {
                XCTAssertEqual(try font(s, at: ns.range(of: word).location).pointSize, 17 * em * size.scale, accuracy: 0.01, "\(size) \(word)")
            }
        }
        XCTAssertEqual(TypographyPreferences.HeadingSize.allCases.map(\.scale), [0.85, 1.0, 1.15])
    }

    // MARK: Applied to an open note

    private static let longNote: String = (1...80).map { i in
        (i % 10 == 1 ? "## Section \(i)\n\n" : "") + "Paragraph \(i) has enough words to wrap across the column more than once, so line heights matter here.\n"
    }.joined(separator: "\n")

    private func editor(_ text: String, width: CGFloat = 1000, height: CGFloat = 700) -> (EditorController, NSWindow) {
        let c = EditorController()
        c.typewriterScrollDuration = 0
        let scroll = c.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        c.load(text, editable: true)
        c.textView!.layoutManager!.ensureLayout(for: c.textView!.textContainer!)
        scroll.layoutSubtreeIfNeeded()
        return (c, window)
    }

    /// The viewport y of the line holding character `index`.
    private func lineTop(_ c: EditorController, _ index: Int) throws -> CGFloat {
        let tv = try XCTUnwrap(c.textView)
        let lm = try XCTUnwrap(tv.layoutManager)
        let glyph = lm.glyphIndexForCharacter(at: index)
        lm.ensureLayout(forGlyphRange: NSRange(location: 0, length: glyph + 1))
        return lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + tv.textContainerOrigin.y
            - tv.enclosingScrollView!.contentView.bounds.minY
    }

    func testChangeKeepsTheFirstVisibleCharacterAndTheSelection() throws {
        let (c, window) = editor(Self.longNote)
        defer { window.close() }
        let tv = try XCTUnwrap(c.textView)
        let clip = try XCTUnwrap(tv.enclosingScrollView?.contentView)
        clip.scroll(to: NSPoint(x: 0, y: 2400))
        tv.enclosingScrollView?.reflectScrolledClipView(clip)
        // A selection just under the viewport's top; setting it may scroll a clipped line into
        // view, so the anchor is measured after it (the test is about the restyle, not the scroll).
        let first = try XCTUnwrap(c.viewportAnchor())
        c.selection = NSRange(location: first.index + 5, length: 3)
        let anchor = try XCTUnwrap(c.viewportAnchor())
        let topBefore = try lineTop(c, anchor.index)
        let undoBefore = tv.undoManager?.canUndo ?? false
        let text = c.text

        for prefs in [Self.custom, .default, { var p = Self.custom; p.size = 13; p.lineWidth = .full; return p }()] {
            c.setTypography(prefs)
            XCTAssertEqual(c.theme.typography, prefs)
            XCTAssertEqual(try font(c.storage, at: anchor.index).pointSize, prefs.size, "restyled")
            XCTAssertEqual(try lineTop(c, anchor.index), topBefore, accuracy: 1, "the first visible character stays put")
            XCTAssertEqual(c.selection, NSRange(location: first.index + 5, length: 3), "selection kept")
            XCTAssertEqual(c.text, text, "attributes only")
            XCTAssertEqual(tv.undoManager?.canUndo ?? false, undoBefore, "no undo step")
            XCTAssertEqual((tv.typingAttributes[.font] as? NSFont)?.pointSize, prefs.size, "typing follows")
            XCTAssertEqual(tv.textContainerInset.width, Theme.standard.with(prefs).editorColumnInset(paneWidth: tv.frame.width),
                           "the column and the footer share the inset")
        }
        XCTAssertEqual(tv.textContainer!.size.width, tv.frame.width - 2 * Theme.standard.editorPadX, accuracy: 0.5, "Full fills the pane")
        c.setTypography(Self.custom)
        XCTAssertEqual(tv.textContainer!.size.width, Theme.standard.with(Self.custom).editorMeasure, accuracy: 0.5, "Wide scaled to 20 pt Georgia")
    }

    func testCaretFollowsTheNewFont() throws {
        let (c, window) = editor("Some text on a line.\n\nMore.")
        defer { window.close() }
        let tv = try XCTUnwrap(c.textView as? EditorTextView)
        c.setTypography(Self.custom)
        c.selection = NSRange(location: 4, length: 0)
        let caret = tv.caretRect(near: NSRect(x: 40, y: 0, width: 1, height: 1))
        let f = try font(c.storage, at: 3)
        XCTAssertEqual(f.familyName, Theme.isInstalled("Georgia") ? "Georgia" : "Helvetica Neue")
        XCTAssertEqual(caret.height, f.ascender - f.descender, accuracy: 0.5)
        XCTAssertEqual(caret.width, Theme.standard.caretWidth)
    }

    func testTypewriterRecentersAfterAChange() throws {
        let (c, window) = editor(Self.longNote)
        defer { window.close() }
        c.typewriter = TypewriterOptions(scrolling: true, position: .middle, focus: .off)
        c.selection = NSRange(location: (Self.longNote as NSString).length / 2, length: 0)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        c.settleTypewriter()
        let tv = try XCTUnwrap(c.textView)
        let clip = try XCTUnwrap(tv.enclosingScrollView?.contentView)
        func caretMid() -> CGFloat {
            c.caretLine(at: c.selection.location)!.rect.midY + tv.textContainerOrigin.y - clip.bounds.minY
        }
        let target = clip.bounds.height * Theme.standard.typewriterMiddle
        XCTAssertEqual(caretMid(), target, accuracy: 2)
        for prefs in [Self.custom, { var p = Self.custom; p.size = 13; return p }(), .default] {
            c.setTypography(prefs)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            XCTAssertEqual(caretMid(), target, accuracy: 2, "\(prefs.size) pt")
        }
    }

    /// The model stores the choice app-wide and pushes it to the open editor.
    func testModelPersistsAndAppliesToTheEditor() throws {
        let model = AppModel(lock: AppLock(enabled: false))
        defer { model.libraryAI.cancel() }
        model.typography = Self.custom
        XCTAssertEqual(model.editor.theme.typography, Self.custom)
        XCTAssertEqual(TypographyPreferences.load(), Self.custom)
        let again = AppModel(lock: AppLock(enabled: false))
        defer { again.libraryAI.cancel() }
        XCTAssertEqual(again.typography, Self.custom)
        XCTAssertEqual(again.editor.theme.typography, Self.custom, "a new editor starts with the saved choice")
        model.typography.size = 99
        XCTAssertEqual(model.typography.size, 34, "clamped on the way in")
        model.typography = .default
        XCTAssertNil(UserDefaults.standard.object(forKey: TypographyPreferences.storageKey))
    }

    /// View › Make Text Bigger ⌘+ / Smaller ⌘− / Actual Size ⌘0: one point a step, 13–34 pt (200%).
    func testBiggerSmallerActualSizeBounds() {
        let model = AppModel(lock: AppLock(enabled: false))
        defer { model.libraryAI.cancel(); model.typography = .default }
        model.typography = Self.custom  // 20 pt, other choices kept by every step
        model.makeTextBigger()
        XCTAssertEqual(model.typography.size, 21)
        XCTAssertEqual(model.editor.theme.editorSize, 21, "the open editor follows")
        for _ in 0..<20 { model.makeTextBigger() }
        XCTAssertEqual(model.typography.size, 34, "200% of 17")
        XCTAssertFalse(model.typography.canMakeBigger)
        XCTAssertTrue(model.typography.canMakeSmaller)
        for _ in 0..<30 { model.makeTextSmaller() }
        XCTAssertEqual(model.typography.size, 13)
        XCTAssertFalse(model.typography.canMakeSmaller)
        XCTAssertFalse(model.typography.isActualSize)
        model.makeTextActualSize()
        XCTAssertEqual(model.typography.size, 17)
        XCTAssertTrue(model.typography.isActualSize)
        var rest = model.typography
        rest.size = Self.custom.size
        XCTAssertEqual(rest, Self.custom, "only the size changed")
        XCTAssertEqual(TypographyPreferences.load(), model.typography, "saved")
    }

    /// At the largest size (34 pt, 200%) the editor lays out as at any other: the column keeps its
    /// measure, every line fits it. Prints the characters per line for each Line Width, and
    /// renders `editor-size-34-{light,dark}.png`.
    func testTheLargestSizeLaysOutInTheColumn() throws {
        let paragraph = String(repeating: "The quick reader takes in the line at a glance and moves to the next one without effort. ", count: 12)
        for width in TypographyPreferences.LineWidth.allCases where width != .full {
            var prefs = TypographyPreferences.default
            prefs.size = TypographyPreferences.sizeRange.upperBound
            prefs.lineWidth = width
            let editor = EditorController()
            editor.setTypography(prefs)
            let scroll = editor.makeScrollView()
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 900), styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            scroll.frame = NSRect(x: 0, y: 0, width: 1200, height: 900)
            window.contentView = scroll
            editor.load(paragraph, editable: true)
            let manager = try XCTUnwrap(editor.markdownLayout)
            let container = try XCTUnwrap(manager.textContainers.first)
            manager.ensureLayout(for: container)
            var counts: [Int] = []
            var widest: CGFloat = 0
            manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) { _, used, _, glyphs, _ in
                counts.append(manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil).length)
                widest = max(widest, used.width)
            }
            let full = counts.dropLast()
            let perLine = Double(full.reduce(0, +)) / Double(max(1, full.count))
            print(String(format: "characters per line at 34 pt, %@: %.1f (column %.0f pt)", "\(width)", perLine, container.size.width))
            XCTAssertLessThanOrEqual(widest, container.size.width + 0.5, "every line inside the column")
            XCTAssertGreaterThan(perLine, 25, "a readable line still")
        }
        for dark in [false, true] {
            var prefs = TypographyPreferences.default
            prefs.size = TypographyPreferences.sizeRange.upperBound
            let data = try XCTUnwrap(EditorSnapshotTests.render(EditorSnapshotTests.sample, dark: dark,
                                                                size: NSSize(width: 1000, height: 1400)) { $0.setTypography(prefs) })
            _ = try EditorSnapshotTests.write(data, name: "editor-size-34-\(dark ? "dark" : "light")")
        }
    }

    // MARK: Seeing it

    /// `editor-text-preferences-{light,dark}.png`: Georgia 20 / 1.8, medium paragraph spacing,
    /// half blank lines, wide column, large headings.
    func testSnapshotsAtANonDefaultCombination() throws {
        for dark in [false, true] {
            let data = try XCTUnwrap(EditorSnapshotTests.render(EditorSnapshotTests.sample, dark: dark,
                                                                size: NSSize(width: 1000, height: 1400)) { $0.setTypography(Self.custom) })
            let url = try EditorSnapshotTests.write(data, name: "editor-text-preferences-\(dark ? "dark" : "light")")
            print("snapshot: \(url.path)")
        }
    }
}
