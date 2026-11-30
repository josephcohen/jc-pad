import AppKit
import XCTest

/// What tables cost on the Mac (2026-11-16, "the table functionality is very slow"): the same
/// ~3,000-line note with no table, one 3 × 4 table, one 8 × 60 table, and ten 5 × 12 tables
/// spread through it, in an offscreen 1000 × 800 editor (never shown). Prints
/// `PERF table-<fixture>-<measure> <ms>` (medians); ceilings are generous (regressions, not targets).
@MainActor
final class TablePerformanceTests: XCTestCase {
    static let proseLines = 3_000

    static func prose(_ index: Int) -> String {
        "Line \(index): the plan changes with the level of commitment and the funding that is available this quarter."
    }

    static func table(columns: Int, rows: Int, tag: String) -> String {
        let header = "| " + (0..<columns).map { "Head \(tag)\($0)" }.joined(separator: " | ") + " |"
        let rule = "| " + Array(repeating: "---", count: columns).joined(separator: " | ") + " |"
        let body = (0..<rows).map { row in
            "| " + (0..<columns).map { column in
                column == 0 ? "**Row \(row)**" : "Cell \(row).\(column) with *some* words"
            }.joined(separator: " | ") + " |"
        }
        return ([header, rule] + body).joined(separator: "\n")
    }

    /// Prose lines with `tables` inserted before the given line numbers, each after a blank line
    /// and followed by one.
    static func note(tables: [(line: Int, source: String)]) -> String {
        var out: [String] = []
        let byLine = Dictionary(uniqueKeysWithValues: tables.map { ($0.line, $0.source) })
        for index in 0..<proseLines {
            if let source = byLine[index] { out.append(""); out.append(source); out.append("") }
            out.append(prose(index))
        }
        return out.joined(separator: "\n")
    }

    static let fixtures: [(name: String, text: String)] = [
        ("none", note(tables: [])),
        ("small", note(tables: [(1_500, table(columns: 3, rows: 3, tag: "S"))])),
        ("large", note(tables: [(1_500, table(columns: 8, rows: 60, tag: "L"))])),
        ("ten", note(tables: (1...10).map { ($0 * 280, table(columns: 5, rows: 12, tag: "T\($0)")) })),
    ]

    private func ms(_ body: () -> Void) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        body()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    private func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }

    private var results: [String: Double] = [:]

    private func report(_ fixture: String, _ name: String, _ value: Double) {
        results["\(fixture)-\(name)"] = value
        print(String(format: "PERF table-%@-%@ %.3f", fixture, name, value))
    }

    private func stage(_ text: String) -> MarginOverlayTests.Stage {
        MarginOverlayTests.stage(text, width: 1000, height: 800)
    }

    /// Draw the visible rect offscreen (what one frame paints).
    private func drawVisible(_ view: NSTextView) {
        let rect = NSIntegralRect(view.visibleRect)
        guard rect.width > 0, rect.height > 0, let rep = view.bitmapImageRepForCachingDisplay(in: rect) else { return }
        view.cacheDisplay(in: rect, to: rep)
    }

    private func scroll(_ stage: MarginOverlayTests.Stage, toCharacter index: Int) {
        let view = stage.textView
        let manager = view.layoutManager!
        let glyph = manager.glyphIndexForCharacter(at: index)
        let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        view.scroll(NSPoint(x: 0, y: max(0, line.minY + view.textContainerOrigin.y - 200)))
    }

    private func tableRange(_ controller: EditorController, _ ordinal: Int) -> NSRange? {
        let ranges = controller.storage.tableRanges()
        return ranges.indices.contains(ordinal) ? ranges[ordinal] : nil
    }

    func testTableCosts() throws {
        for (name, text) in Self.fixtures {
            try measureFixture(name, text)
        }
        // Prose typing must not depend on how many tables the note holds.
        if let none = results["none-key-far"], let ten = results["ten-key-far"] {
            XCTAssertLessThan(ten, max(none * 4, 3), "a keystroke far from any table")
        }
        // Arrow keys and cell moves never parse the note (2026-11-16: 39 ms a Down arrow and
        // 180 ms a Tab in the ten-table note, which parsed it on each).
        for name in ["none", "ten"] {
            XCTAssertLessThan(results["\(name)-arrow-down-prose"] ?? .infinity, 3, "Down arrow in prose (\(name))")
        }
        XCTAssertLessThan(results["ten-cell-tab-after-edit"] ?? .infinity, 60, "Tab after an edit (ten tables)")
        XCTAssertLessThan(results["ten-cell-open"] ?? .infinity, 10, "opening a cell (ten tables)")
    }

    /// A redraw of one row's band of a 60-row table (a caret blink, a scrolled-in strip, an iOS
    /// tile) paints that row's cells, not all 488 (it cost as much as drawing the whole table).
    func testABandOfALargeTableDrawsOnlyItsRows() throws {
        let stage = stage(Self.table(columns: 8, rows: 60, tag: "L"))
        defer { stage.close() }
        let view = stage.textView
        let manager = try XCTUnwrap(stage.controller.markdownLayout)
        let range = try XCTUnwrap(stage.controller.storage.tableRanges().first)
        let block = try XCTUnwrap(stage.controller.storage.attribute(.mdTable, at: range.location, effectiveRange: nil) as? TableBlock)
        let grid = try XCTUnwrap(manager.tableRect(for: range, block: block))
            .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
        func draw(_ rect: NSRect) -> Double {
            let rect = NSIntegralRect(rect)
            let rep = view.bitmapImageRepForCachingDisplay(in: rect)!
            return median((0..<10).map { _ in ms { view.cacheDisplay(in: rect, to: rep) } })
        }
        let whole = draw(grid)
        let band = draw(NSRect(x: grid.minX, y: grid.midY, width: grid.width, height: block.rowHeights[30]))
        report("large", "draw-whole-grid", whole)
        report("large", "draw-one-row-band", band)
        XCTAssertLessThan(band, whole / 8, "a band paints only its rows (2026-11-16: 3.0 against 8.0 ms)")
    }

    /// Editing one cell of an 8 x 60 table re-shapes that cell (and its column when its width
    /// changes), not all 488: every commit, Tab after an edit and row or column command rebuilt
    /// every cell's text layout (2026-11-16: 63-70 ms a commit, 40 after).
    func testEditingOneCellReusesTheOtherCellsLayouts() throws {
        let storage = MarkdownTextStorage()
        storage.tables.availableWidth = 900
        storage.load(Self.table(columns: 8, rows: 60, tag: "L"))
        storage.finishHighlighting()
        func block() throws -> TableBlock {
            try XCTUnwrap(storage.attribute(.mdTable, at: 0, effectiveRange: nil) as? TableBlock)
        }
        let before = try block()
        let replacement = before.table.replacingCell(row: 5, column: 3, with: "x")
        storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: replacement)
        let after = try block()
        XCTAssertEqual(after.table.rows[4][3].text, "x")
        var reused = 0
        for row in after.cellLayouts.indices {
            for column in after.cellLayouts[row].indices where after.cellLayouts[row][column] === before.cellLayouts[row][column] {
                reused += 1
            }
        }
        XCTAssertGreaterThanOrEqual(reused, 61 * 7, "every cell outside the edited column keeps its layout")
    }

    private func measureFixture(_ name: String, _ text: String) throws {
        // Open: load (first chunk styled), the rest styled, the whole note laid out, one frame.
        let empty = stage("")
        defer { empty.close() }
        let controller = empty.controller
        let view = empty.textView
        let manager = try XCTUnwrap(controller.markdownLayout)
        let container = try XCTUnwrap(view.textContainer)
        report(name, "open-load", ms { controller.load(text, editable: true); drawVisible(view) })
        report(name, "open-style-rest", ms { controller.storage.finishHighlighting() })
        report(name, "open-layout-all", ms { manager.ensureLayout(for: container) })

        let ns = controller.storage.nsString
        let tableCount = controller.storage.tableRanges().count
        let target = name == "ten" ? 4 : 0

        // A keystroke far from any table (line 100) and one at the end of the prose line right
        // above a table (a blank line between), each with the caret paragraph drawn.
        func keystrokes(at location: Int, _ label: String) {
            controller.selection = NSRange(location: location, length: 0)
            scroll(empty, toCharacter: location)
            drawVisible(view)
            var times: [Double] = []
            for _ in 0..<40 {
                times.append(ms {
                    view.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
                    view.drawCaretParagraph()
                })
            }
            report(name, label, median(times))
            for _ in 0..<40 { view.deleteBackward(nil) }
        }
        let far = NSMaxRange(ns.range(of: Self.prose(100)))
        keystrokes(at: far, "key-far")
        if let range = tableRange(controller, target) {
            // The prose line before the blank line above the table.
            let above = ns.lineRange(for: NSRange(location: range.location - 2, length: 0))
            keystrokes(at: NSMaxRange(above) - 1, "key-above-table")
        }

        // Down arrow in prose far from any table (the Mac checks for a table below the caret).
        controller.selection = NSRange(location: far, length: 0)
        var arrows: [Double] = []
        for _ in 0..<40 { arrows.append(ms { view.moveDown(nil) }) }
        report(name, "arrow-down-prose", median(arrows))

        // Scrolling: every viewport of the note, top to bottom, one frame each.
        view.scroll(.zero)
        var frames: [Double] = []
        let height = view.bounds.height
        var y: CGFloat = 0
        while y < height {
            view.scroll(NSPoint(x: 0, y: y))
            frames.append(ms { drawVisible(view) })
            y += 700
        }
        report(name, "scroll-frame-mean", frames.reduce(0, +) / Double(max(1, frames.count)))
        report(name, "scroll-frame-worst", frames.max() ?? 0)

        guard tableCount > 0, var range = tableRange(controller, target) else { return }
        scroll(empty, toCharacter: range.location)
        drawVisible(view)
        // Frames over the table only (the table on screen).
        var tableFrames: [Double] = []
        for _ in 0..<10 { tableFrames.append(ms { view.needsDisplay = true; drawVisible(view) }) }
        report(name, "table-frame", median(tableFrames))

        // The cell editor: open, one keystroke, commit; Tab; Return adding a row.
        var opens: [Double] = [], keys: [Double] = [], commits: [Double] = []
        for round in 0..<8 {
            range = try XCTUnwrap(tableRange(controller, target))
            opens.append(ms { controller.beginTableCellEditing(range: range, row: 1, column: 1) })
            let editor = try XCTUnwrap(controller.tableEditing?.editor)
            editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
            keys.append(ms { editor.insertText("\(round)", replacementRange: NSRange(location: NSNotFound, length: 0)) })
            commits.append(ms { controller.endTableCellEditing(commit: true); drawVisible(view) })
        }
        report(name, "cell-open", median(opens))
        report(name, "cell-key", median(keys))
        report(name, "cell-commit", median(commits))

        range = try XCTUnwrap(tableRange(controller, target))
        controller.beginTableCellEditing(range: range, row: 1, column: 0)
        var tabs: [Double] = []
        for _ in 0..<12 {
            let editor = try XCTUnwrap(controller.tableEditing?.editor)
            editor.insertText("t", replacementRange: NSRange(location: NSNotFound, length: 0))
            tabs.append(ms { editor.insertTab(nil); drawVisible(view) })
        }
        controller.endTableCellEditing(commit: true)
        report(name, "cell-tab-after-edit", median(tabs))

        var returns: [Double] = []
        for _ in 0..<5 {
            range = try XCTUnwrap(tableRange(controller, target))
            let table = try XCTUnwrap((controller.storage.attribute(.mdTable, at: range.location, effectiveRange: nil) as? TableBlock)?.table)
            controller.beginTableCellEditing(range: range, row: table.rows.count, column: table.columnCount - 1)
            returns.append(ms { _ = controller.returnInTableCell(); drawVisible(view) })
            controller.endTableCellEditing(commit: false)
        }
        report(name, "cell-return-new-row", median(returns))

        // Structure commands from the context menu.
        let commands: [(String, TableCommand)] = [
            ("insert-row", .insertRowBelow), ("delete-row", .deleteRow),
            ("insert-column", .insertColumnRight), ("delete-column", .deleteColumn),
            ("align-center", .alignCenter), ("align-left", .alignLeft),
        ]
        for (label, command) in commands {
            var times: [Double] = []
            for _ in 0..<4 {
                range = try XCTUnwrap(tableRange(controller, target))
                let hit = try XCTUnwrap(manager.tableCell(in: range, row: 1, column: 1, reveal: false))
                times.append(ms { controller.performTableCommand(command, hit: hit); drawVisible(view) })
                // Keep the table's size steady (undo is measured on its own below).
                view.undoManager?.undo()
            }
            report(name, label, median(times))
        }
        range = try XCTUnwrap(tableRange(controller, target))
        let hit = try XCTUnwrap(manager.tableCell(in: range, row: 1, column: 1, reveal: false))
        controller.performTableCommand(.insertRowBelow, hit: hit)
        report(name, "undo-insert-row", ms { view.undoManager?.undo(); drawVisible(view) })
    }
}
