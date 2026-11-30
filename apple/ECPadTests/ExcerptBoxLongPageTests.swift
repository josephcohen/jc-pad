import AppKit
import XCTest

/// Excerpt boxes on a long page (2026-11-12, build 146, a 35 KB project Highlights page with 69
/// boxes: every box past the first 24,000 characters drew as a plain quote, a grey rule and no
/// panel, its marker hidden and its lines inset, and a four-column table in one of them was pushed
/// left of the column with the rule through it). A long note is styled in background chunks after
/// its first draw; the layout manager kept the first draw's list of boxes, which had only the
/// first chunk's. Here: every box is found at once after a load and after an external reload, a
/// box far down is a filled panel with no rule (pixels, after the app's order of drawing), and a
/// table in a box is as wide as it needs, up to the pane (2026-11-13). Offscreen only; snapshots in `apple/build/snapshots/`.
@MainActor
final class ExcerptBoxLongPageTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() {
        for window in windows { window.close() }
        windows = []
        super.tearDown()
    }

    // MARK: The page

    nonisolated static let boxCount = 69
    /// The last box's words, and a four-column table's in a box past the first chunk.
    nonisolated static let lastWords = "Sensitivity of the last box"
    nonisolated static let lateTableWords = "| Dealer volume |"

    /// A Highlights page shaped like his (anonymised): a title, ten headed groups of boxes one
    /// blank line apart, prose lines up to ~1,400 characters, four-column tables in boxes
    /// throughout (one past the first chunk) and a six-column table in the last box.
    nonisolated static let longPage: String = {
        let sentences = [
            "The landed cost rises because duty is charged on top of the factory price.",
            "A price rise of five hundred dollars returns almost all of that per unit.",
            "About one in nine test riders buys, and most who buy do it the same day.",
            "Leads have become almost entirely paid digital since September, and conversion drifted down.",
            "Dealers at higher volume take a larger margin, so wholesale falls with volume.",
            "Wrap attach has climbed since black sold out, to about four in ten orders.",
        ]
        let fourColumns = "| Dealer volume | Dealer margin | Wholesale at the old price | Wholesale at the new price, same share |\n"
            + "|---|---:|---:|---:|\n| Fewer than 5 a month | 15% | $2,970 | $3,396 |\n| 5 to 20 a month | 20% | $2,796 | $3,196 |\n"
            + "| More than 20 a month | 25% | $2,621 | $2,996 |"
        let sixColumns = "| \(lastWords) | Units at the new price | Old price | Middle price | New price | Higher price |\n"
            + "|---|---:|---:|---:|---:|---:|\n| No one leaves | 770 | $535k | $717k | $838k | $959k |\n"
            + "| Minus one | 674 (12% fewer) | $535k | $660k | $733k | $799k |\n| Minus two | 589 (24% fewer) | $535k | $608k | $641k | $666k |"
        var page = "# Pricing · Highlights\n\n"
        var box = 0
        for group in 1...10 {
            page += "## Topic \(group) and what it means for the price\n\n"
            for _ in 0..<(group == 10 ? 6 : 7) {
                box += 1
                let body: String
                if box == boxCount {
                    body = sixColumns
                } else if box == 52 {
                    body = fourColumns.replacingOccurrences(of: "| Dealer volume |", with: lateTableWords)
                } else if box % 9 == 4 {
                    body = fourColumns.replacingOccurrences(of: "| Dealer volume |", with: "| Volume \(box) |")
                } else {
                    let count = 3 + (box * 7) % 17
                    body = "Box \(box). " + (0..<count).map { sentences[($0 + box) % sentences.count] }.joined(separator: " ")
                }
                page += ExcerptBox.make(label: "Topic \(group) · ¶\(box) · Nov 12, 2026",
                                        link: "<Claude Code/Topic \(group).md#:~:text=Box%20\(box)>", body: body) + "\n"
            }
        }
        return page
    }()

    // MARK: (i) Found at once

    /// Every box is a box right after the page loads (only its first chunk styled yet), after the
    /// background chunks, and after the whole text is replaced as an external change reloads it,
    /// with no edit in between.
    func testEveryBoxIsFoundAtOnceAfterALoadAndAnExternalReload() throws {
        let page = Self.longPage
        let ns = page as NSString
        XCTAssertGreaterThan(ns.length, MarkdownTextStorage.highlightChunk * 2, "long enough to be styled in chunks")
        XCTAssertEqual(page.components(separatedBy: ExcerptBox.marker).count - 1, Self.boxCount)
        XCTAssertGreaterThan(ns.range(of: Self.lateTableWords).location, MarkdownTextStorage.highlightChunk, "past the first chunk")
        let editor = EditorController()
        hosted(editor, width: 1100)
        editor.load(page, editable: true)
        let manager = try XCTUnwrap(editor.markdownLayout)
        XCTAssertNotNil(editor.storage.highlightFrontier, "the rest is styled in the background")
        XCTAssertEqual(manager.excerptBoxes().count, Self.boxCount, "right after the load")
        manager.ensureLayout(for: try XCTUnwrap(manager.textContainers.first))
        editor.storage.finishHighlighting()
        XCTAssertEqual(manager.excerptBoxes().count, Self.boxCount, "after the background chunks")
        let last = ns.range(of: Self.lastWords).location
        let run = try XCTUnwrap(manager.excerptRun(at: last), "the last box")
        XCTAssertEqual(editor.storage.attribute(.mdBlock, at: run.location, effectiveRange: nil) as? String, MarkdownHighlighter.Block.quote)
        XCTAssertNotNil(manager.excerptPanel(run))

        // Claude Code adds a box; the open page reloads the whole text from disk.
        let more = page + ExcerptBox.make(label: "Topic 10 · ¶70 · Nov 12, 2026", link: "<Claude Code/Topic 10.md>", body: "One more box at the very end.")
        editor.reloadKeepingSelection(more)
        XCTAssertNotNil(editor.storage.highlightFrontier)
        XCTAssertEqual(manager.excerptBoxes().count, Self.boxCount + 1, "right after the reload")
        editor.storage.finishHighlighting()
        XCTAssertEqual(manager.excerptBoxes().count, Self.boxCount + 1)
        XCTAssertNotNil(manager.excerptRun(at: (more as NSString).range(of: "One more box").location))

        // A box written inside a fenced code block is code, not a box.
        editor.load("```\n> [!excerpt]\n> Shown as code.\n>\n> From [S](s.md)\n```\n", editable: true)
        XCTAssertTrue(manager.excerptBoxes().isEmpty)
    }

    // MARK: (ii) Drawn far down

    /// The app's order (the first draw while only the first chunk is styled, then the background
    /// chunks, then scrolling down): the last box and a box with a table past the first chunk are
    /// filled panels, with no quote rule where a plain quote's would be; light and dark.
    func testABoxFarDownALongPageIsAFilledPanelWithNoRule() throws {
        for dark in [false, true] {
            for words in [Self.lastWords, Self.lateTableWords] {
                try renderLikeTheApp(Self.longPage, dark: dark, width: 1100, at: words,
                                     name: "excerpt-long-page-\(words == Self.lastWords ? "last" : "table")-\(dark ? "dark" : "light")") { editor, sample in
                    let manager = try XCTUnwrap(editor.markdownLayout)
                    let index = (Self.longPage as NSString).range(of: words).location
                    let box = try XCTUnwrap(ExcerptBox.range(containing: index, in: Self.longPage as NSString))
                    XCTAssertEqual(manager.excerptRun(at: index), box)
                    let panel = try XCTUnwrap(manager.excerptPanel(box))
                    let theme = Theme.standard
                    // A box grown round a wide table (2026-11-13): sampled above its grid, beside the grown panel.
                    let shape = manager.widePanel(box) ?? panel
                    let gridTop = manager.wholeTables(in: box).compactMap { table -> CGFloat? in
                        guard let block = editor.storage.attribute(.mdTable, at: table.location, effectiveRange: nil) as? TableBlock else { return nil }
                        return manager.tableRect(for: table, block: block)?.minY
                    }.min()
                    let y = gridTop.map { (panel.minY + $0) / 2 } ?? panel.midY
                    let fill = try XCTUnwrap(sample(CGPoint(x: panel.minX + 10, y: y)), "inside the left padding")
                    let ruleColumn = try XCTUnwrap(sample(CGPoint(x: panel.minX + theme.quoteRuleWidth / 2, y: y)))
                    let page = try XCTUnwrap(sample(CGPoint(x: shape.minX - 12, y: y)), "beside the box")
                    XCTAssertTrue(Self.same(fill, ruleColumn), "no rule: \(ruleColumn) vs the panel's \(fill) (\(words), dark \(dark))")
                    XCTAssertFalse(Self.same(fill, page), "a filled panel: \(fill) vs the page's \(page) (\(words), dark \(dark))")
                }
            }
        }
    }

    // MARK: (iii) A table in a box

    /// A table in a box that fits the box's padding starts at its inner left and ends inside it; a
    /// wider one is as wide as its content up to the pane between its gutters (2026-11-13), at a
    /// normal Mac width and at one where a table is wider than the window (it scrolls inside its
    /// grid then); never outside the pane.
    func testATableInABoxIsAsWideAsItNeedsUpToThePane() throws {
        for width: CGFloat in [1100, 640] {
            try renderLikeTheApp(Self.longPage, dark: true, width: width, at: Self.lateTableWords,
                                 name: "excerpt-long-page-table-\(Int(width))") { editor, _ in
                let manager = try XCTUnwrap(editor.markdownLayout)
                let view = try XCTUnwrap(editor.textView)
                let pad = Theme.standard.excerptPad
                let gutter = Theme.standard.editorHorizontalGutter(paneWidth: view.bounds.width)
                let pane = view.bounds.width - 2 * gutter
                var scrolls = false
                for table in manager.wholeTables(in: NSRange(location: 0, length: editor.storage.length)) {
                    let block = try XCTUnwrap(editor.storage.attribute(.mdTable, at: table.location, effectiveRange: nil) as? TableBlock)
                    let grid = try XCTUnwrap(manager.tableRect(for: table, block: block))
                    let box = try XCTUnwrap(manager.excerptRun(at: table.location), "every table of the page is in a box")
                    let panel = try XCTUnwrap(manager.excerptPanel(box))
                    if block.contentWidth <= panel.width - 2 * pad {
                        XCTAssertEqual(grid.minX, panel.minX + pad, accuracy: 0.5, "at the inner left (\(width))")
                        XCTAssertLessThanOrEqual(grid.maxX, panel.maxX - pad + 0.5, "inside the right padding (\(width))")
                    } else {
                        XCTAssertEqual(grid.width, min(block.contentWidth, pane), accuracy: 0.5, "its own width up to the pane (\(width))")
                    }
                    XCTAssertGreaterThanOrEqual(grid.minX + view.textContainerOrigin.x, gutter - 0.5, "never left of the pane (\(width))")
                    XCTAssertLessThanOrEqual(grid.maxX + view.textContainerOrigin.x, view.bounds.width - gutter + 0.5, "never right of it (\(width))")
                    XCTAssertTrue(panel.minY <= grid.minY && panel.maxY >= grid.maxY, "on the box's lines")
                    if block.contentWidth > block.size.width + 0.5 { scrolls = true }
                }
                if width == 640 { XCTAssertTrue(scrolls, "a table wider than the window scrolls inside its grid") }
            }
        }
    }

    // MARK: Helpers

    @discardableResult
    private func hosted(_ editor: EditorController, width: CGFloat) -> NSWindow {
        let scroll = editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        windows.append(window)
        return window
    }

    /// Load `text`, draw once (only the first chunk is styled), finish the background chunks,
    /// scroll `words` near the top and draw again; `inspect` gets the editor and a sampler of the
    /// second drawing at a text-container point (sRGB). The PNG is written as `name`.
    private func renderLikeTheApp(_ text: String, dark: Bool, width: CGFloat, at words: String, name: String,
                                  inspect: (EditorController, (CGPoint) -> NSColor?) throws -> Void) throws {
        let size = NSSize(width: width, height: 1000)
        let editor = EditorController()
        let scroll = editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        let appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
        window.appearance = appearance
        window.isReleasedWhenClosed = false
        scroll.frame = NSRect(origin: .zero, size: size)
        window.contentView = scroll
        windows.append(window)
        editor.load(text, editable: true)
        let view = try XCTUnwrap(editor.textView)
        let manager = try XCTUnwrap(editor.markdownLayout)
        let container = try XCTUnwrap(view.textContainer)
        scroll.layoutSubtreeIfNeeded()
        let first = try XCTUnwrap(scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds))
        appearance.performAsCurrentDrawingAppearance { scroll.cacheDisplay(in: scroll.bounds, to: first) }
        XCTAssertNotNil(editor.storage.highlightFrontier, "drawn before the background chunks")
        editor.storage.finishHighlighting()
        manager.ensureLayout(for: container)
        let index = (text as NSString).range(of: words).location
        let line = manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: index), effectiveRange: nil)
        view.scroll(NSPoint(x: 0, y: max(0, line.minY + view.textContainerOrigin.y - 200)))
        let rep = try XCTUnwrap(scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds))
        appearance.performAsCurrentDrawingAppearance { scroll.cacheDisplay(in: scroll.bounds, to: rep) }
        if let png = rep.representation(using: .png, properties: [:]) {
            print("snapshot: \(try EditorSnapshotTests.write(png, name: name).path)")
        }
        let scale = CGFloat(rep.pixelsWide) / scroll.bounds.width
        try inspect(editor) { point in
            let inView = CGPoint(x: point.x + view.textContainerOrigin.x, y: point.y + view.textContainerOrigin.y)
            let inScroll = scroll.convert(inView, from: view)
            let top = scroll.isFlipped ? inScroll.y : scroll.bounds.height - inScroll.y
            let x = Int(inScroll.x * scale), y = Int(top * scale)
            guard x >= 0, y >= 0, x < rep.pixelsWide, y < rep.pixelsHigh else { return nil }
            return rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
        }
    }

    private static func same(_ a: NSColor, _ b: NSColor) -> Bool {
        abs(a.redComponent - b.redComponent) < 0.02 && abs(a.greenComponent - b.greenComponent) < 0.02
            && abs(a.blueComponent - b.blueComponent) < 0.02
    }
}
