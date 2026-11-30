import AppKit
import SwiftUI
import XCTest

@MainActor
final class EditorTableTests: XCTestCase {
    static let scenario = """
    # Operating scenarios

    The plan changes with the level of commitment and the funding available.

    | Scenario | Operating Plan | What Must Be True | Funding Source | Implication |
    | :--- | :--- | :--- | :--- | :--- |
    | **Full Plan** | Open all locations and build the complete team over twelve months. | *Raise* before signing the second lease and keep six months of runway. | New equity plus operating cash flow. | Highest upside, with the most execution risk and the longest runway. |
    | **Lean Plan** | Start with one door and a compact team, then expand after demand is proven. | Hold the launch scope and measure weekly. | Existing cash and a smaller working-capital line. | Slower growth, but the business reaches evidence with less dilution. |
    """

    private func makeStack(_ text: String, width: CGFloat = 520, availableWidth: CGFloat? = nil) -> (MarkdownTextStorage, MarkdownLayoutManager, NSTextContainer) {
        let storage = MarkdownTextStorage()
        storage.tables.availableWidth = availableWidth ?? width
        let manager = MarkdownLayoutManager(theme: .standard)
        manager.allowsNonContiguousLayout = true
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        storage.load(text)
        manager.ensureLayout(for: container)
        return (storage, manager, container)
    }

    private static func threeColumns(_ value: String) -> String {
        "| First | Second | Third |\n| --- | --- | --- |\n| \(value) | \(value) | \(value) |"
    }

    func testLiveTilingAndDisplayPaintWideTableOutsideProseColumn() throws {
        let controller = EditorController()
        let scroll = controller.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 900),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = scroll
        defer { window.close() }
        controller.load(Self.threeColumns(String(repeating: "Long wrapping text. ", count: 12)), editable: true)
        let view = try XCTUnwrap(controller.textView as? EditorTextView)
        let manager = try XCTUnwrap(controller.markdownLayout)
        let range = try XCTUnwrap(controller.storage.tableRanges().first)

        // No test-side ensureLayout or document-view resize: use the application's tiling and drawing.
        for width in [CGFloat(700), 1200, 800] {
            window.setContentSize(NSSize(width: width, height: 900))
            scroll.tile()
            scroll.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            let bitmap = try XCTUnwrap(scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds))
            window.appearance?.performAsCurrentDrawingAppearance {
                scroll.cacheDisplay(in: scroll.bounds, to: bitmap)
            }
            let block = try XCTUnwrap(controller.storage.attribute(.mdTable, at: range.location, effectiveRange: nil) as? TableBlock)
            let rect = try XCTUnwrap(manager.tableRect(for: range, block: block))
                .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
            XCTAssertEqual(view.bounds.width, scroll.contentSize.width, accuracy: 0.5)
            XCTAssertEqual(rect.minX, Theme.standard.editorPadX, accuracy: 0.5)
            XCTAssertEqual(rect.maxX, view.bounds.width - Theme.standard.editorPadX, accuracy: 0.5)
            XCTAssertEqual(view.textContainer?.size.width ?? 0, controller.theme.editorMeasure, accuracy: 0.5)
            let line = manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: range.location), effectiveRange: nil)
            XCTAssertEqual(line.height, block.size.height + 2 * controller.theme.tableSpacing, accuracy: 0.5)

            // Inspect actual offscreen paint, including both margins, rather than just TableBlock.size.
            // Tables have no fill: read the rule under the header row, which spans the table's width.
            let header = view.convert(CGPoint(x: rect.midX, y: rect.minY + block.rowHeights[0] + controller.theme.tableDividerWidth / 2), to: scroll)
            let scale = CGFloat(bitmap.pixelsWide) / scroll.bounds.width
            let pixelY = Int((scroll.isFlipped ? header.y : scroll.bounds.height - header.y) * scale)
            // Tables have no fill: any pixel on the rule line that differs from the note's background is table paint.
            var background: NSColor?
            window.appearance?.performAsCurrentDrawingAppearance {
                background = controller.theme.editorBg.platform.usingColorSpace(.deviceRGB)
            }
            let paper = try XCTUnwrap(background)
            let painted = (0..<bitmap.pixelsWide).filter { x in
                guard let color = bitmap.colorAt(x: x, y: pixelY)?.usingColorSpace(.deviceRGB) else { return false }
                return abs(color.redComponent - paper.redComponent) > 0.03
                    || abs(color.greenComponent - paper.greenComponent) > 0.03
                    || abs(color.blueComponent - paper.blueComponent) > 0.03
            }
            let actualLeft = CGFloat(try XCTUnwrap(painted.first)) / scale
            let actualRight = CGFloat(try XCTUnwrap(painted.last) + 1) / scale
            let drawn = view.convert(rect, to: scroll)
            XCTAssertEqual(actualLeft, drawn.minX, accuracy: 1)
            XCTAssertEqual(actualRight, drawn.maxX, accuracy: 1)
        }
    }

    /// In-memory events delivered only to the offscreen fixture, never posted to the desktop.
    private func wheel(at point: CGPoint, dx: Int32, dy: Int32 = 0, phase: Int64 = 1,
                       momentum: Int64 = 0) throws -> NSEvent {
        let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                      wheel1: dy, wheel2: dx, wheel3: 0))
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: Double(dy))
        cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: Double(dx))
        cg.location = .zero
        let zero = try XCTUnwrap(NSEvent(cgEvent: cg)).locationInWindow
        cg.location = CGPoint(x: point.x - zero.x, y: zero.y - point.y)
        let event = try XCTUnwrap(NSEvent(cgEvent: cg))
        XCTAssertEqual(event.locationInWindow.x, point.x, accuracy: 0.01)
        XCTAssertEqual(event.locationInWindow.y, point.y, accuracy: 0.01)
        return event
    }

    func testBothWheelEntryPointsExcludeTablesFromSidebarSwipesAtBothEnds() throws {
        let previous = EditorScrollView.onSwipe
        var swipes: [Bool] = []
        EditorScrollView.onSwipe = { swipes.append($0) }
        defer { EditorScrollView.onSwipe = previous }
        for source in [Self.threeColumns("Small"), Self.scenario] {
            let stage = MarginOverlayTests.stage(source, width: 900)
            defer { stage.close() }
            let controller = stage.controller
            let view = try XCTUnwrap(controller.textView as? EditorTextView)
            let range = try XCTUnwrap(controller.storage.tableRanges().first)
            let block = try XCTUnwrap(controller.storage.attribute(.mdTable, at: range.location, effectiveRange: nil) as? TableBlock)
            let rect = try XCTUnwrap(controller.markdownLayout?.tableRect(for: range, block: block))
            let point = view.convert(CGPoint(x: rect.minX + 16 + view.textContainerOrigin.x,
                                             y: rect.minY + 16 + view.textContainerOrigin.y), to: nil)
            let left = try wheel(at: point, dx: 10_000)
            let right = try wheel(at: point, dx: -10_000)
            for receiver in [stage.scroll as NSView, view as NSView] {
                receiver.scrollWheel(with: left)
                receiver.scrollWheel(with: left) // already clamped: still owned by the table
                XCTAssertEqual(controller.storage.tables.offset(for: block), 0)
                receiver.scrollWheel(with: right)
                receiver.scrollWheel(with: right)
                XCTAssertEqual(controller.storage.tables.offset(for: block), block.contentWidth - block.size.width, accuracy: 0.01)
                receiver.scrollWheel(with: try wheel(at: point, dx: 120, dy: 240, phase: 2))
                receiver.scrollWheel(with: try wheel(at: point, dx: -120, phase: 0, momentum: 2))
                XCTAssertTrue(swipes.isEmpty)
            }
            controller.beginTableCellEditing(range: range, row: 0, column: 0)
            let editor = try XCTUnwrap(controller.tableEditing?.editor)
            editor.scrollWheel(with: right)
            editor.scrollWheel(with: right)
            XCTAssertEqual(controller.storage.tables.offset(for: block), block.contentWidth - block.size.width, accuracy: 0.01)
            XCTAssertTrue(swipes.isEmpty)
            controller.endTableCellEditing(commit: false)

            // The ordinary prose gesture still works; the table guard cannot disable all swipes.
            let outside = view.convert(CGPoint(x: view.textContainerOrigin.x, y: view.textContainerOrigin.y - 4), to: nil)
            stage.scroll.scrollWheel(with: try wheel(at: outside, dx: 120))
            XCTAssertEqual(swipes.count, 1)
            swipes.removeAll()
        }
    }

    func testScrollbarGeometryDraggingAndAccessibilityShareTableOffset() throws {
        let stage = MarginOverlayTests.stage(Self.threeColumns(String(repeating: "Wide cell text. ", count: 12)), width: 900)
        defer { stage.close() }
        let controller = stage.controller
        let view = try XCTUnwrap(controller.textView as? EditorTextView)
        let manager = try XCTUnwrap(controller.markdownLayout)
        let range = try XCTUnwrap(controller.storage.tableRanges().first)
        let block = try XCTUnwrap(controller.storage.attribute(.mdTable, at: range.location, effectiveRange: nil) as? TableBlock)
        let rect = try XCTUnwrap(manager.tableRect(for: range, block: block))
        let bar = try XCTUnwrap(controller.storage.tables.scrollbar(for: block, in: rect, theme: controller.theme))
        XCTAssertEqual(bar.thumb.width / bar.track.width, block.size.width / block.contentWidth, accuracy: 0.01)
        XCTAssertEqual(bar.hitRect.maxY, rect.maxY)
        XCTAssertNil(manager.tableCell(at: CGPoint(x: bar.thumb.midX, y: bar.thumb.midY)))
        XCTAssertNotNil(manager.table(at: CGPoint(x: bar.thumb.midX, y: bar.thumb.midY)))
        controller.beginTableCellEditing(range: range, row: 1, column: 0)
        let session = try XCTUnwrap(controller.tableEditing)
        let point = CGPoint(x: bar.thumb.midX, y: bar.thumb.midY)
        XCTAssertTrue(controller.beginTableScrollbarDrag(at: point))
        controller.dragTableScrollbar(to: CGPoint(x: bar.track.maxX + 100, y: point.y))
        XCTAssertEqual(controller.storage.tables.offset(for: block), bar.maximumOffset)
        XCTAssertTrue(session.clipView.isHidden)
        controller.dragTableScrollbar(to: CGPoint(x: bar.track.minX - 100, y: point.y))
        XCTAssertEqual(controller.storage.tables.offset(for: block), 0)
        XCTAssertFalse(session.clipView.isHidden)
        controller.tableScrollbarDrag = nil

        let accessible = try XCTUnwrap(view.accessibilityChildren()?.compactMap { $0 as? TableScrollbarAccessibilityElement }.first)
        XCTAssertEqual(accessible.accessibilityRole(), .scrollBar)
        XCTAssertEqual(accessible.accessibilityOrientation(), .horizontal)
        XCTAssertEqual(accessible.accessibilityMinValue() as? NSNumber, 0)
        XCTAssertEqual(accessible.accessibilityMaxValue() as? NSNumber, 1)
        XCTAssertGreaterThan(accessible.accessibilityFrame().width, 0)
        accessible.setAccessibilityValue(NSNumber(value: 1))
        XCTAssertEqual(controller.storage.tables.offset(for: block), bar.maximumOffset)
        XCTAssertEqual(accessible.accessibilityValue() as? NSNumber, 1)
        XCTAssertTrue(accessible.accessibilityPerformDecrement())
        XCTAssertLessThan(controller.storage.tables.offset(for: block), bar.maximumOffset)
        XCTAssertTrue(accessible.accessibilityPerformIncrement())
        XCTAssertEqual(controller.storage.tables.offset(for: block), bar.maximumOffset)
        let same = view.accessibilityChildren()?.compactMap { $0 as? TableScrollbarAccessibilityElement }.first
        XCTAssertTrue(same === accessible)
        controller.endTableCellEditing(commit: false)
        controller.load(Self.threeColumns("Small"), editable: true)
        XCTAssertTrue(view.accessibilityChildren()?.compactMap { $0 as? TableScrollbarAccessibilityElement }.isEmpty == true)
    }

    func testCellEditorMatchesRenderedTextRectAndLineFragments() throws {
        let source = "| First | Centered | Right |\n| --- | :---: | ---: |\n| **Bold** and wrapping text | A long *italic* cell with `code` and several words that wrap onto more than one line. | Right aligned words |"
        let stage = MarginOverlayTests.stage(source, width: 900)
        defer { stage.close() }
        let controller = stage.controller
        let range = try XCTUnwrap(controller.storage.tableRanges().first)
        let manager = try XCTUnwrap(controller.markdownLayout)
        for row in 0...1 {
            for column in 0...2 {
                controller.beginTableCellEditing(range: range, row: row, column: column)
                let session = try XCTUnwrap(controller.tableEditing)
                let hit = try XCTUnwrap(manager.tableCell(in: range, row: row, column: column))
                let rendered = hit.block.cellLayouts[row][column]
                let editor = session.editor
                let container = try XCTUnwrap(editor.textContainer)
                let layout = try XCTUnwrap(editor.layoutManager)
                layout.ensureLayout(for: container)
                let cellFrame = hit.rect.offsetBy(dx: stage.textView.textContainerOrigin.x, dy: stage.textView.textContainerOrigin.y)
                let expected = TableCellLayout.textRect(in: cellFrame, theme: controller.theme)
                let actual = editor.convert(CGRect(origin: editor.textContainerOrigin,
                                                   size: CGSize(width: container.size.width, height: expected.height)), to: stage.textView)
                XCTAssertEqual(actual, expected)
                XCTAssertEqual(container.lineFragmentPadding, 0)
                XCTAssertEqual(editor.attributedString(), rendered.storage)
                XCTAssertEqual(layout.usedRect(for: container), rendered.manager.usedRect(for: rendered.container))
                XCTAssertEqual(editor.convert(editor.bounds, to: stage.textView), cellFrame)
                controller.resizeTableCellEditor()
                XCTAssertEqual(editor.convert(editor.bounds, to: stage.textView), cellFrame, "Entering/resizing cannot grow the row")
                controller.endTableCellEditing(commit: false)
            }
        }
    }

    func testClickPlacesCaretAndOnlyTabSelectsAll() throws {
        let stage = MarginOverlayTests.stage(Self.threeColumns("Caret placement words"))
        defer { stage.close() }
        let controller = stage.controller
        let range = try XCTUnwrap(controller.storage.tableRanges().first)
        let hit = try XCTUnwrap(controller.markdownLayout?.tableCell(in: range, row: 1, column: 1))
        let rendered = hit.block.cellLayouts[1][1]
        let glyph = rendered.manager.glyphIndexForCharacter(at: 6)
        let line = rendered.manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let glyphPoint = rendered.manager.location(forGlyphAt: glyph)
        let textRect = TableCellLayout.textRect(in: hit.rect, theme: controller.theme)
        let point = CGPoint(x: textRect.minX + line.minX + glyphPoint.x + 0.1,
                            y: textRect.minY + line.midY)
        XCTAssertTrue(controller.beginTableCellEditing(atContainerPoint: point))
        let clicked = try XCTUnwrap(controller.tableEditing?.editor)
        XCTAssertEqual(clicked.selectedRange(), NSRange(location: 6, length: 0))
        XCTAssertEqual(clicked.selectedTextAttributes[.backgroundColor] as? NSColor, controller.theme.editorSelection.platform)
        clicked.insertTab(nil)
        let tabbed = try XCTUnwrap(controller.tableEditing?.editor)
        XCTAssertEqual(tabbed.selectedRange(), NSRange(location: 0, length: (tabbed.string as NSString).length))
        tabbed.insertBacktab(nil)
        let backtabbed = try XCTUnwrap(controller.tableEditing?.editor)
        XCTAssertEqual(backtabbed.selectedRange(), NSRange(location: 0, length: (backtabbed.string as NSString).length))
        backtabbed.moveUp(nil)
        XCTAssertEqual(controller.tableEditing?.editor.selectedRange().length, 0)
        controller.endTableCellEditing(commit: false)
    }

    func testMovingAndClosingCellClearsHighlightsAndSuppressesTableMargins() throws {
        let stage = MarginOverlayTests.stage(Self.threeColumns("Cell"), width: 1400)
        defer { stage.close() }
        let controller = stage.controller
        let range = try XCTUnwrap(controller.storage.tableRanges().first)
        let manager = try XCTUnwrap(controller.markdownLayout)
        controller.setMarginNotes([MarginNote(id: "table", range: range, comment: "Claude comment")], visible: true)
        stage.layout()
        XCTAssertNotNil(stage.box("table"))
        controller.beginTableCellEditing(range: range, row: 1, column: 0)
        stage.layout()
        XCTAssertNil(stage.box("table"))
        XCTAssertEqual(manager.editingTableRange, range)
        let oldEditor = try XCTUnwrap(controller.tableEditing?.editor)
        oldEditor.layoutManager?.addTemporaryAttribute(.backgroundColor, value: NSColor.yellow,
                                                       forCharacterRange: NSRange(location: 0, length: 1))
        manager.addTemporaryAttribute(.backgroundColor, value: NSColor.yellow, forCharacterRange: range)
        controller.moveTableCell(forward: true)
        XCTAssertNil(oldEditor.superview)
        XCTAssertNil(oldEditor.layoutManager?.temporaryAttribute(.backgroundColor, atCharacterIndex: 0, effectiveRange: nil))
        XCTAssertNil(manager.temporaryAttribute(.backgroundColor, atCharacterIndex: range.location, effectiveRange: nil))
        controller.endTableCellEditing(commit: false)
        stage.layout()
        XCTAssertNil(manager.editingTableRange)
        XCTAssertNotNil(stage.box("table"))
    }

    func testPartiallyScrolledCellKeepsFullTextWidth() throws {
        let stage = MarginOverlayTests.stage(Self.scenario, width: 900)
        defer { stage.close() }
        let controller = stage.controller
        let range = try XCTUnwrap(controller.storage.tableRanges().first)
        controller.beginTableCellEditing(range: range, row: 1, column: 0)
        let session = try XCTUnwrap(controller.tableEditing)
        let block = try XCTUnwrap(controller.storage.attribute(.mdTable, at: range.location, effectiveRange: nil) as? TableBlock)
        let width = try XCTUnwrap(session.editor.textContainer).size.width
        XCTAssertTrue(controller.storage.tables.scroll(block, by: block.columnWidths[0] / 2))
        controller.repositionTableCellEditor(reveal: false)
        XCTAssertEqual(session.editor.textContainer?.size.width, width)
        XCTAssertLessThan(session.clipView.frame.width, session.editor.frame.width)
        XCTAssertFalse(session.clipView.isHidden)
        XCTAssertTrue(controller.storage.tables.scroll(block, by: 10_000))
        controller.repositionTableCellEditor(reveal: false)
        XCTAssertTrue(session.clipView.isHidden)
        controller.endTableCellEditing(commit: false)
    }

    func testWideTableUsesViewBudgetAndCentersOnMeasure() throws {
        let measure: CGFloat = 680
        let viewWidth: CGFloat = 1200
        let gutter = Theme.standard.editorHorizontalGutter(paneWidth: viewWidth)
        let available = viewWidth - 2 * gutter
        for value in [String(repeating: "M", count: 26), String(repeating: "A long wrapping cell. ", count: 12)] {
            let source = Self.threeColumns(value)
            let (storage, manager, _) = makeStack(source, width: measure, availableWidth: available)
            let range = try XCTUnwrap(storage.tableRanges().first)
            let block = try XCTUnwrap(storage.attribute(.mdTable, at: range.location, effectiveRange: nil) as? TableBlock)
            let rect = try XCTUnwrap(manager.tableRect(for: range, block: block))
            XCTAssertGreaterThan(rect.width, measure)
            XCTAssertEqual(rect.width, min(block.contentWidth, available), accuracy: 0.01)
            XCTAssertEqual(rect.midX, measure / 2, accuracy: 0.01)
            XCTAssertEqual(rect.minX, -(rect.width - measure) / 2, accuracy: 0.01)
            XCTAssertGreaterThanOrEqual(rect.minX + (viewWidth - measure) / 2, gutter)
            XCTAssertLessThanOrEqual(rect.maxX + (viewWidth - measure) / 2, viewWidth - gutter)
            let old = TableBlock(table: block.table, availableWidth: measure, theme: .standard)
            XCTAssertGreaterThan(block.columnWidths[1], old.columnWidths[1])
            XCTAssertLessThanOrEqual(block.size.height, old.size.height)
            XCTAssertEqual(storage.tables.scroll(block, by: 10_000), block.contentWidth > available)
            XCTAssertEqual(storage.tables.offset(for: block), max(0, block.contentWidth - available), accuracy: 0.01)
        }
    }

    func testNarrowTableKeepsNaturalWidthAndTextLeftEdge() throws {
        let source = Self.threeColumns("Small")
        let (storage, manager, _) = makeStack(source, width: 680, availableWidth: 1120)
        let range = try XCTUnwrap(storage.tableRanges().first)
        let block = try XCTUnwrap(storage.attribute(.mdTable, at: range.location, effectiveRange: nil) as? TableBlock)
        let rect = try XCTUnwrap(manager.tableRect(for: range, block: block))
        let old = TableBlock(table: block.table, availableWidth: 680, theme: .standard)
        XCTAssertLessThan(rect.width, 680)
        XCTAssertEqual(block.size, old.size)
        XCTAssertEqual(block.columnWidths, old.columnWidths)
        XCTAssertEqual(rect.width, block.contentWidth)
        XCTAssertEqual(rect.minX, 0)
        XCTAssertFalse(storage.tables.scroll(block, by: 100))
    }

    func testIPhoneWidthTableMatchesExistingLayout() throws {
        // The Mac-hosted stack uses the phone's compact gutter explicitly.
        let measure = CGFloat(390) - 2 * Theme.standard.editorPadXCompact
        let source = Self.threeColumns(String(repeating: "A long wrapping cell. ", count: 12))
        let (storage, manager, _) = makeStack(source, width: measure, availableWidth: measure)
        let range = try XCTUnwrap(storage.tableRanges().first)
        let block = try XCTUnwrap(storage.attribute(.mdTable, at: range.location, effectiveRange: nil) as? TableBlock)
        let old = TableBlock(table: block.table, availableWidth: measure, theme: .standard)
        let rect = try XCTUnwrap(manager.tableRect(for: range, block: block))
        XCTAssertEqual(block.size, old.size)
        XCTAssertEqual(block.columnWidths, old.columnWidths)
        XCTAssertEqual(rect.width, measure)
        XCTAssertEqual(rect.minX, 0)
        XCTAssertTrue(storage.tables.scroll(block, by: 10_000))
        XCTAssertEqual(storage.tables.offset(for: block), block.contentWidth - measure, accuracy: 0.01)
    }

    func testWideTableMarginHitsAndRevealedCellsUseDrawnFrame() throws {
        let (storage, manager, _) = makeStack(Self.scenario, width: 680, availableWidth: 1120)
        let range = try XCTUnwrap(storage.tableRanges().first)
        let block = try XCTUnwrap(storage.attribute(.mdTable, at: range.location, effectiveRange: nil) as? TableBlock)
        let rect = try XCTUnwrap(manager.tableRect(for: range, block: block))
        let first = try XCTUnwrap(manager.tableCell(at: CGPoint(x: rect.minX + 10, y: rect.minY + 10)))
        XCTAssertLessThan(first.rect.minX, 0)
        XCTAssertEqual(first.column, 0)
        XCTAssertNil(manager.tableCell(at: CGPoint(x: rect.minX - 1, y: rect.midY)))
        let last = try XCTUnwrap(manager.tableCell(in: range, row: 0, column: block.table.columnCount - 1))
        XCTAssertGreaterThan(last.rect.maxX, 680)
        XCTAssertEqual(last.rect.maxX, rect.maxX, accuracy: 0.01)
        let hit = try XCTUnwrap(manager.tableCell(at: CGPoint(x: last.rect.midX, y: last.rect.midY)))
        XCTAssertEqual(hit.column, last.column)
        XCTAssertEqual(hit.rect, last.rect)
        XCTAssertEqual(try XCTUnwrap(manager.tableRect(containing: range)), rect)
    }

    func testViewResizeRelayoutsTablesAndKeepsCellEditorAndAccessibilityAligned() throws {
        let controller = EditorController()
        let scroll = controller.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        defer { window.close() }
        controller.load(Self.threeColumns(String(repeating: "A long wrapping cell. ", count: 12)), editable: true)
        let view = try XCTUnwrap(controller.textView as? EditorTextView)
        let manager = try XCTUnwrap(controller.markdownLayout)
        let container = try XCTUnwrap(view.textContainer)
        let range = try XCTUnwrap(controller.storage.tableRanges().first)
        controller.beginTableCellEditing(range: range, row: 1, column: 0)
        let session = try XCTUnwrap(controller.tableEditing)
        session.editor.string = "Uncommitted cell text"
        var previousWidth: CGFloat = 0
        for width in [CGFloat(900), 1200, 800] {
            window.setContentSize(NSSize(width: width, height: 700))
            scroll.layoutSubtreeIfNeeded()
            view.setFrameSize(NSSize(width: scroll.contentSize.width, height: view.frame.height))
            manager.ensureLayout(for: container)
            let available = view.bounds.width - 2 * Theme.standard.editorPadX
            XCTAssertEqual(controller.storage.tables.availableWidth, available, accuracy: 0.01)
            XCTAssertEqual(container.size.width, controller.theme.editorMeasure, accuracy: 0.5)
            let block = try XCTUnwrap(controller.storage.attribute(.mdTable, at: range.location, effectiveRange: nil) as? TableBlock)
            XCTAssertEqual(block.size.width, min(block.contentWidth, available), accuracy: 0.01)
            XCTAssertNotEqual(block.size.width, previousWidth)
            previousWidth = block.size.width
            let hit = try XCTUnwrap(manager.tableCell(in: range, row: 1, column: 0))
            let frame = hit.rect.offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
            let actualFrame = session.editor.convert(session.editor.bounds, to: view)
            XCTAssertEqual(actualFrame.minX, frame.minX, accuracy: 0.01)
            XCTAssertEqual(actualFrame.minY, frame.minY, accuracy: 0.01)
            XCTAssertEqual(session.editor.frame.width, frame.width, accuracy: 0.01)
            XCTAssertEqual(session.editor.string, "Uncommitted cell text")
            let rect = try XCTUnwrap(manager.tableRect(for: range, block: block))
            let screen = window.convertToScreen(view.convert(rect.offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y), to: nil))
            XCTAssertEqual(view.accessibilityFrame(for: range), screen)
        }
        // Scrolling must move/hide the overlay without a subsequent unchanged-width layout
        // revealing the cell again and undoing the user's horizontal scroll.
        let block = try XCTUnwrap(controller.storage.attribute(.mdTable, at: range.location, effectiveRange: nil) as? TableBlock)
        XCTAssertTrue(controller.storage.tables.scroll(block, by: 10_000))
        let offset = controller.storage.tables.offset(for: block)
        controller.repositionTableCellEditor(reveal: false)
        controller.columnWidthChanged(container.size.width, tableAvailableWidth: controller.storage.tables.availableWidth)
        XCTAssertEqual(controller.storage.tables.offset(for: block), offset)
        XCTAssertTrue(session.clipView.isHidden)
        controller.endTableCellEditing(commit: false)

        let rect = try XCTUnwrap(manager.tableRect(for: range, block: block))
        let contextHit = try XCTUnwrap(manager.tableCell(at: CGPoint(x: rect.maxX - 10, y: rect.minY + 10)))
        XCTAssertGreaterThan(rect.maxX - 10, container.size.width)
        controller.performTableCommand(.alignRight, hit: contextHit)
        let edited = try XCTUnwrap(MarkdownTables.blocks(in: controller.text).first)
        XCTAssertEqual(edited.alignments[contextHit.column], .right)
    }

    func testTableHidesSourceAndReservesDrawnHeight() throws {
        let (storage, manager, _) = makeStack(Self.scenario)
        let range = try XCTUnwrap(storage.tableRanges().first)
        let block = try XCTUnwrap(storage.attribute(.mdTable, at: range.location, effectiveRange: nil) as? TableBlock)
        XCTAssertEqual(block.table.columnCount, 5)
        XCTAssertEqual(block.table.rows.count, 2)
        XCTAssertGreaterThan(block.size.height, 150)
        XCTAssertGreaterThan(block.contentWidth, block.size.width, "five long columns overflow inside the page")
        let line = manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: range.location), effectiveRange: nil)
        XCTAssertEqual(line.height, block.size.height + 2 * Theme.standard.tableSpacing, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(manager.tableRect(for: range, block: block)).width, 520, accuracy: 0.5)
        XCTAssertTrue(HiddenMarkup.runs(in: storage, string: storage.nsString, near: range)
            .contains(HiddenRun(range.location, range.length, .table)))
        XCTAssertEqual(EditorAccessibility.spoken(storage, range: range), block.spokenLabel)
    }

    func testOverflowOffsetClampsAndCellsCanBeHit() throws {
        let (storage, manager, _) = makeStack(Self.scenario, width: 280)
        let range = try XCTUnwrap(storage.tableRanges().first)
        let block = try XCTUnwrap(storage.attribute(.mdTable, at: range.location, effectiveRange: nil) as? TableBlock)
        XCTAssertTrue(storage.tables.scroll(block, by: 10_000))
        XCTAssertEqual(storage.tables.offset(for: block), block.contentWidth - block.size.width, accuracy: 0.01)
        let tableRect = try XCTUnwrap(manager.tableRect(for: range, block: block))
        let hit = try XCTUnwrap(manager.tableCell(at: CGPoint(x: tableRect.minX + 10, y: tableRect.minY + 10)))
        XCTAssertEqual(hit.row, 0)
        XCTAssertGreaterThanOrEqual(hit.column, 0)
        XCTAssertLessThan(hit.column, block.table.columnCount)
    }

    func testCellEditWritesMarkdownAndUndoesAsOneStep() throws {
        let controller = EditorController()
        let scroll = controller.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { window.close() }
        let original = "Before\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n\nAfter"
        controller.load(original, editable: true)
        let table = try XCTUnwrap(MarkdownTables.blocks(in: controller.text).first)
        XCTAssertTrue(controller.replaceTableCell(tableRange: table.range, row: 1, column: 1, value: "new | value"))
        XCTAssertTrue(controller.text.contains("| 1 | new \\| value |"))
        controller.textView?.undoManager?.undo()
        XCTAssertEqual(controller.text, original)
    }

    /// Format › Insert Table: the table goes in as its own paragraph, the caret lands in the first
    /// header cell, and one undo takes it back.
    func testInsertTableOpensTheFirstCellAndUndoesAsOneStep() throws {
        let controller = EditorController()
        let scroll = controller.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { window.close() }
        let original = "Before\n\nAfter"
        controller.load(original, editable: true)
        controller.selection = NSRange(location: 6, length: 0)
        XCTAssertTrue(controller.insertTable())
        let table = try XCTUnwrap(MarkdownTables.blocks(in: controller.text).first)
        XCTAssertEqual(controller.text, "Before\n\n| Header 1 | Header 2 | Header 3 |\n| --- | --- | --- |\n|  |  |  |\n|  |  |  |\n\nAfter")
        let session = try XCTUnwrap(controller.tableEditing)
        XCTAssertEqual([session.row, session.column], [0, 0])
        XCTAssertEqual(session.range, table.range)
        controller.endTableCellEditing(commit: true)
        controller.textView?.undoManager?.undo()
        XCTAssertEqual(controller.text, original)

        controller.load(original, editable: false)
        XCTAssertFalse(controller.insertTable(), "never in a note that can't be edited")
        XCTAssertEqual(controller.text, original)
    }

    /// The iPhone's edit-menu entry (`InsertTableEntry`): a caret in an editable note, outside a
    /// table, on the phone only.
    func testInsertTableEntryIsOfferedOnlyAtAPhoneCaretInAnEditableNote() {
        let caret = NSRange(location: 4, length: 0)
        XCTAssertTrue(InsertTableEntry.offered(phone: true, editable: true, selection: caret, inTable: false))
        XCTAssertFalse(InsertTableEntry.offered(phone: false, editable: true, selection: caret, inTable: false), "iPad and Mac have Format › Insert Table")
        XCTAssertFalse(InsertTableEntry.offered(phone: true, editable: false, selection: caret, inTable: false), "read-only")
        XCTAssertFalse(InsertTableEntry.offered(phone: true, editable: true, selection: NSRange(location: 4, length: 3), inTable: false), "a selection")
        XCTAssertFalse(InsertTableEntry.offered(phone: true, editable: true, selection: caret, inTable: true), "inside a table")
        XCTAssertEqual(InsertTableEntry.title, AppShortcut.insertTable.title, "one name on every device")
    }

    func testNavigationWrapsAndReturnAddsARowAtTheEnd() throws {
        let table = try XCTUnwrap(MarkdownTables.blocks(in: "| A | B |\n| --- | --- |\n| 1 | 2 |").first)
        XCTAssertEqual(EditorTables.adjacentCell(row: 0, column: 0, in: table, forward: true), TableCellAddress(row: 0, column: 1))
        XCTAssertEqual(EditorTables.adjacentCell(row: 0, column: 0, in: table, forward: false), TableCellAddress(row: 1, column: 1))
        XCTAssertEqual(EditorTables.adjacentCell(row: 1, column: 1, in: table, forward: true), TableCellAddress(row: 0, column: 0))
        XCTAssertEqual(EditorTables.addingRowAfterLastCell(in: table, row: 1, column: 1),
                       "| A | B |\n| --- | --- |\n| 1 | 2 |\n|  |  |")
        XCTAssertNil(EditorTables.addingRowAfterLastCell(in: table, row: 1, column: 0))
    }

    func testPlainEditShiftsCachedTablesAndTableEditReparsesOnlyItsBlock() throws {
        let source = "Intro\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n| 3 | 4 |\n| 5 | 6 |\n\nMiddle\n\n| C | D |\n| --- | --- |\n| 7 | 8 |"
        let storage = MarkdownTextStorage()
        storage.load(source)
        storage.finishHighlighting()
        let original = storage.tableRanges()
        XCTAssertEqual(original.count, 2)

        storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "New\n")
        var shifted = storage.tableRanges()
        XCTAssertEqual(shifted, original.map { NSRange(location: $0.location + 4, length: $0.length) })

        let firstCell = storage.nsString.range(of: " A ")
        storage.replaceCharacters(in: NSRange(location: firstCell.location + 1, length: 1), with: "Alpha")
        shifted = storage.tableRanges()
        XCTAssertEqual(shifted.count, 2)
        XCTAssertEqual(shifted[0].length, original[0].length + 4)
        XCTAssertEqual((storage.attribute(.mdTable, at: shifted[0].location, effectiveRange: nil) as? TableBlock)?.table.rows.count, 3)
        XCTAssertEqual(shifted[1].location, original[1].location + 8)
        XCTAssertEqual((storage.attribute(.mdTable, at: shifted[1].location, effectiveRange: nil) as? TableBlock)?.table.header[0].plainText, "C")
    }

    func testTenLargeTablesHighlightWithinBudget() {
        let row = "| Name | A long operating plan with enough words to wrap | **Owner** | Ready |\n"
        let one = "| Scenario | Plan | Owner | State |\n| --- | --- | --- | --- |\n" + String(repeating: row, count: 30)
        let text = (0..<10).map { "## Table \($0)\n\n" + one }.joined(separator: "\n")
        let storage = MarkdownTextStorage()
        let start = DispatchTime.now().uptimeNanoseconds
        storage.load(text)
        storage.finishHighlighting()
        let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        print(String(format: "PERF tables-10x30 %.2f", milliseconds))
        XCTAssertEqual(storage.tableRanges().count, 10)
        XCTAssertLessThan(milliseconds, 250)
    }

    func testTableSnapshots() throws {
        for dark in [false, true] {
            let data = try XCTUnwrap(EditorSnapshotTests.render(Self.scenario, dark: dark, size: NSSize(width: 900, height: 800)))
            let name = dark ? "editor-table-dark" : "editor-table-light"
            print("snapshot: \(try EditorSnapshotTests.write(data, name: name).path)")
        }
        let phone = try XCTUnwrap(EditorSnapshotTests.render(Self.scenario, dark: false, size: NSSize(width: 390, height: 844)))
        print("snapshot: \(try EditorSnapshotTests.write(phone, name: "phone-editor-table-light").path)")

        let editing = try XCTUnwrap(EditorSnapshotTests.render(Self.scenario, dark: false, size: NSSize(width: 900, height: 800)) { controller in
            if let range = controller.storage.tableRanges().first {
                controller.beginTableCellEditing(range: range, row: 1, column: 1)
            }
        })
        print("snapshot: \(try EditorSnapshotTests.write(editing, name: "editor-table-editing-light").path)")

        let table = try XCTUnwrap(MarkdownTables.blocks(in: Self.scenario).first)
        let host = NSHostingView(rootView: SynthesisTableView(table: table).environment(\.theme, .standard))
        host.frame = NSRect(x: 0, y: 0, width: 760, height: 300)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        defer { window.close() }
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        print("snapshot: \(try EditorSnapshotTests.write(data, name: "synthesis-table-dark").path)")
    }
}
