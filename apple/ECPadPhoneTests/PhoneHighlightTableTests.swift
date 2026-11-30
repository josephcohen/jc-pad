import UIKit
import XCTest
@testable import EC_Pad

/// A table in a highlight (an excerpt box) on the phone (2026-11-13): as wide as the table needs
/// up to the box's padding, wider content scrolling inside its grid; the box keeps the editor's
/// gutters (2026-11-14) and every grid starts at its inner left. Snapshot `apple/build/snapshots/phone-highlight-tables.png`.
@MainActor
final class PhoneHighlightTableTests: XCTestCase {
    private static let narrow = "| Price | Margin |\n| --- | ---: |\n| $3,495 | 31% |"
    private static let medium = "| Region | First quarter | Second quarter | Margin |\n| --- | ---: | ---: | ---: |\n| North | 1,200 | 1,450 | 38% |"
    private static let wide = "| Sensitivity | Units at the new price | Revenue at the old price | Revenue at the new price | Dealer margin |\n"
        + "|---|---:|---:|---:|---:|\n| No one leaves | 770 | $535k | $838k | 25% |"

    private static func box(_ body: String, _ n: Int) -> String {
        ExcerptBox.make(label: "Olto · ¶\(n) · Nov 12, 2026", link: "<Claude Code/olto.md>", body: body)
    }

    private static let page = "# Olto · Highlights\n\n"
        + box("Margin holds at the new price, very comfortably.", 1) + "\n"
        + box(narrow, 2) + "\n" + box(medium, 3) + "\n" + box(wide, 4)

    func testTablesInBoxesTakeTheirWidthUpToTheScreen() throws {
        let editor = try PhoneEditorHarness(Self.page)
        defer { editor.close() }
        editor.view.frame = editor.window.bounds
        editor.settle(0.2)
        let manager = try XCTUnwrap(editor.view.layoutManager as? MarkdownLayoutManager)
        manager.ensureLayout(for: editor.view.textContainer)
        let width = editor.view.bounds.width
        let gutter = Theme.standard.editorHorizontalGutter(paneWidth: width)
        let inset = editor.view.textContainerInset.left
        let pane = width - 2 * gutter
        let pad = Theme.standard.excerptPad
        let tables = manager.wholeTables(in: NSRange(location: 0, length: editor.controller.storage.length))
        XCTAssertEqual(tables.count, 3)
        var grids: [CGRect] = []
        for (index, table) in tables.enumerated() {
            let block = try XCTUnwrap(editor.controller.storage.attribute(.mdTable, at: table.location, effectiveRange: nil) as? TableBlock)
            let grid = try XCTUnwrap(manager.tableRect(for: table, block: block))
            let box = try XCTUnwrap(manager.excerptRun(at: table.location))
            let panel = try XCTUnwrap(manager.excerptPanel(box))
            grids.append(grid)
            // 2026-11-14: a box keeps the editor's gutters on the phone; its table stays inside
            // the box's padding (it grew to the screen's edges, x = 0).
            XCTAssertNil(manager.widePanel(box), "the box is not grown past the column (table \(index))")
            XCTAssertGreaterThanOrEqual(panel.minX + inset, gutter - 0.5, "the box inside the left gutter (table \(index))")
            XCTAssertLessThanOrEqual(panel.maxX + inset, width - gutter + 0.5, "the box inside the right gutter (table \(index))")
            XCTAssertEqual(grid.minX, panel.minX + pad, accuracy: 0.5, "the grid at the box's inner left (table \(index))")
            XCTAssertEqual(grid.width, min(block.contentWidth, pane - 2 * pad), accuracy: 0.5, "its width up to the box's padding (table \(index))")
        }
        XCTAssertGreaterThan(grids[2].width, grids[0].width)
        // One inner edge: the quote's prose starts at the box's padding, as a narrow grid does
        // (it sat 19 pt further in, for a rule the box does not draw).
        let prose = manager.glyphIndexForCharacter(at: (Self.page as NSString).range(of: "Margin holds").location)
        let proseX = manager.lineFragmentRect(forGlyphAt: prose, effectiveRange: nil).minX + manager.location(forGlyphAt: prose).x
        XCTAssertEqual(proseX, pad, accuracy: 0.5, "prose at the box's inner left")
        XCTAssertEqual(proseX, grids[0].minX, accuracy: 0.5, "level with the narrow table's grid")
        let wideBlock = try XCTUnwrap(editor.controller.storage.attribute(.mdTable, at: tables[2].location, effectiveRange: nil) as? TableBlock)
        XCTAssertGreaterThan(wideBlock.contentWidth, wideBlock.size.width, "the widest scrolls inside its grid")

        let image = UIGraphicsImageRenderer(bounds: editor.window.bounds).image { _ in
            editor.window.drawHierarchy(in: editor.window.bounds, afterScreenUpdates: true)
        }
        let png = try XCTUnwrap(image.pngData())
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("build/snapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try png.write(to: directory.appendingPathComponent("phone-highlight-tables.png"))
    }
}
