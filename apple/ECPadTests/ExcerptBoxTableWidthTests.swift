import AppKit
import XCTest

/// A table in a highlight (an excerpt box: a project's Highlights page, Add to…) is as wide as the
/// table needs (2026-11-13, Eddie: "have it just stretch to the size of the table unless it is
/// bigger than the max window"): a narrow one keeps the box's inner left; one wider than the box
/// grows past it, centered, up to the pane's width less its gutters; wider than that it scrolls
/// inside its grid. The box holding a wider table grows round it; other boxes keep the column.
/// Offscreen only; snapshots in
/// `apple/build/snapshots/highlight-table-*.png`.
@MainActor
final class ExcerptBoxTableWidthTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() {
        for window in windows { window.close() }
        windows = []
        super.tearDown()
    }

    nonisolated static let narrow = "| Price | Margin |\n| --- | ---: |\n| $3,495 | 31% |\n| $3,995 | 38% |"
    nonisolated static let medium = "| Region | First quarter units | Second quarter units | Margin before | Margin after | Attach rate |\n"
        + "| --- | ---: | ---: | ---: | ---: | ---: |\n| North | 1,200 | 1,450 | 31% | 38% | 22% |\n| South | 900 | 1,020 | 29% | 36% | 25% |"
    nonisolated static let wide = "| Sensitivity of the price | Units at the new price | Revenue at the old price | Revenue at the middle price | Revenue at the new price | Revenue at the higher price | Dealer margin at volume | Wholesale at the new price |\n"
        + "|---|---:|---:|---:|---:|---:|---:|---:|\n| No one leaves | 770 | $535k | $717k | $838k | $959k | 25% | $2,996 |\n"
        + "| Minus one | 674 (12% fewer) | $535k | $660k | $733k | $799k | 20% | $3,196 |"

    /// A Highlights page: a prose box (the text box's width), then the box holding `table`.
    static func page(_ table: String) -> String {
        "# Olto · Highlights\n\n"
            + ExcerptBox.make(label: "Olto margin · ¶3 · Nov 12, 2026", link: "<Claude Code/olto.md#:~:text=Margin>",
                              body: "Margin holds at the new price, very comfortably, because duty is charged on top of the landed cost.")
            + "\nThe line I keep coming back to.\n\n"
            + ExcerptBox.make(label: "Olto margin · ¶4 · Nov 12, 2026", link: "<Claude Code/olto.md#:~:text=Region>", body: table)
            + "\nAfter the table.\n"
    }

    func testANarrowTableKeepsTheBoxsInnerLeftAndItsOwnWidth() throws {
        try check(Self.narrow, name: "narrow") { grid, block, panel, pane in
            XCTAssertEqual(grid.width, block.contentWidth, accuracy: 0.5, "as wide as its content")
            XCTAssertEqual(grid.minX, panel.minX + Theme.standard.excerptPad, accuracy: 0.5, "at the box's inner left")
            XCTAssertLessThanOrEqual(grid.maxX, panel.maxX - Theme.standard.excerptPad + 0.5, "inside the box")
        }
    }

    func testATableWiderThanTheBoxGrowsPastItToItsOwnWidth() throws {
        try check(Self.medium, name: "medium") { grid, block, panel, pane in
            XCTAssertGreaterThan(block.contentWidth, panel.width, "the fixture is wider than the text box")
            XCTAssertLessThan(block.contentWidth, pane.width, "and narrower than the window")
            XCTAssertEqual(grid.width, block.contentWidth, accuracy: 0.5, "its whole width, no scrolling")
            XCTAssertEqual(grid.midX, pane.midX, accuracy: 0.5, "centered, past both of the box's edges")
            XCTAssertLessThan(grid.minX, panel.minX)
            XCTAssertGreaterThan(grid.maxX, panel.maxX)
        }
    }

    func testATableWiderThanTheWindowStopsAtThePaneAndScrolls() throws {
        try check(Self.wide, name: "wide") { grid, block, panel, pane in
            XCTAssertGreaterThan(block.contentWidth, pane.width, "the fixture is wider than the window")
            XCTAssertEqual(grid.width, pane.width, accuracy: 0.5, "the pane's width less its gutters")
            XCTAssertEqual(grid.minX, pane.minX, accuracy: 0.5)
            XCTAssertGreaterThan(block.contentWidth, block.size.width, "the rest scrolls inside the grid")
        }
    }

    /// The same table outside a box is laid out exactly as before: the box changes only where a
    /// table that fits its padding starts.
    func testABoxedTableIsAsWideAsTheSameTableOutsideABox() throws {
        let ns = Self.page(Self.medium) + "\n" + Self.medium + "\n"
        let editor = try hosted(ns, width: 1280)
        let manager = try XCTUnwrap(editor.markdownLayout)
        let tables = manager.wholeTables(in: NSRange(location: 0, length: editor.storage.length))
        XCTAssertEqual(tables.count, 2)
        let grids = try tables.map { range in
            let block = try XCTUnwrap(editor.storage.attribute(.mdTable, at: range.location, effectiveRange: nil) as? TableBlock)
            return try XCTUnwrap(manager.tableRect(for: range, block: block))
        }
        XCTAssertNotNil(manager.excerptRun(at: tables[0].location))
        XCTAssertNil(manager.excerptRun(at: tables[1].location))
        XCTAssertEqual(grids[0].width, grids[1].width, accuracy: 0.5)
        XCTAssertEqual(grids[0].minX, grids[1].minX, accuracy: 0.5)
    }

    // MARK: Helpers

    /// Lays `table`'s page out in a 1280 pt pane, hands the box's table grid, its block, the box's
    /// panel and the pane between its gutters (text-container coordinates) to `inspect`, checks the
    /// prose box keeps the column and the grid stays inside the window, and writes light and dark
    /// snapshots `highlight-table-<name>-light|dark`.
    private func check(_ table: String, name: String,
                       inspect: (CGRect, TableBlock, CGRect, CGRect) throws -> Void) throws {
        let text = Self.page(table)
        let width: CGFloat = 1280
        let editor = try hosted(text, width: width)
        let manager = try XCTUnwrap(editor.markdownLayout)
        let view = try XCTUnwrap(editor.textView)
        let container = try XCTUnwrap(view.textContainer)
        let range = try XCTUnwrap(manager.wholeTables(in: NSRange(location: 0, length: editor.storage.length)).first)
        let block = try XCTUnwrap(editor.storage.attribute(.mdTable, at: range.location, effectiveRange: nil) as? TableBlock)
        let grid = try XCTUnwrap(manager.tableRect(for: range, block: block))
        let box = try XCTUnwrap(manager.excerptRun(at: range.location), "the table is in a box")
        let panel = try XCTUnwrap(manager.excerptPanel(box))
        let prose = try XCTUnwrap(manager.excerptPanel(try XCTUnwrap(manager.excerptRun(at: (text as NSString).range(of: "Margin holds").location))))
        XCTAssertEqual(prose.width, container.size.width, accuracy: 0.5, "the text box keeps the column's width")
        XCTAssertNil(manager.widePanel(try XCTUnwrap(manager.excerptRun(at: (text as NSString).range(of: "Margin holds").location))))
        if grid.width > panel.width - 2 * Theme.standard.excerptPad {
            let wide = try XCTUnwrap(manager.widePanel(box), "the table's box grows round it")
            XCTAssertEqual(wide.minX, min(panel.minX, grid.minX - Theme.standard.excerptPad), accuracy: 0.5)
            XCTAssertEqual(wide.maxX, max(panel.maxX, grid.maxX + Theme.standard.excerptPad), accuracy: 0.5)
            XCTAssertEqual(wide.height, panel.height, accuracy: 0.5)
        } else {
            XCTAssertNil(manager.widePanel(box), "a box whose table fits keeps the column")
        }
        let gutter = Theme.standard.editorHorizontalGutter(paneWidth: view.bounds.width)
        let pane = CGRect(x: gutter - view.textContainerOrigin.x, y: 0, width: view.bounds.width - 2 * gutter, height: 1)
        XCTAssertGreaterThanOrEqual(grid.minX, pane.minX - 0.5, "never left of the pane's gutter")
        XCTAssertLessThanOrEqual(grid.maxX, pane.maxX + 0.5, "never right of it")
        try inspect(grid, block, panel, pane)
        for dark in [false, true] {
            let png = try XCTUnwrap(EditorSnapshotTests.render(text, dark: dark, size: NSSize(width: width, height: 760)) { controller in
                controller.textView?.enclosingScrollView?.scrollerStyle = .overlay
            })
            print("snapshot: \(try EditorSnapshotTests.write(png, name: "highlight-table-\(name)-\(dark ? "dark" : "light")").path)")
        }
    }

    private func hosted(_ text: String, width: CGFloat) throws -> EditorController {
        let editor = EditorController()
        let scroll = editor.makeScrollView()
        scroll.scrollerStyle = .overlay
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        windows.append(window)
        editor.load(text, editable: true)
        scroll.layoutSubtreeIfNeeded()
        let manager = try XCTUnwrap(editor.markdownLayout)
        manager.ensureLayout(for: try XCTUnwrap(manager.textContainers.first))
        return editor
    }
}
