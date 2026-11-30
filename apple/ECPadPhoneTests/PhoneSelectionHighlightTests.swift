import UIKit
import XCTest
@testable import EC_Pad

/// A selection's Highlight on the phone (2026-11-12): the edit menu of a real `UITextView` offers
/// Highlight (and Add to…), Highlight stores it and draws it, the menu then offers Remove
/// Highlight; a selection over a table is its rows across the grid's width. Temp library only.
@MainActor
final class PhoneSelectionHighlightTests: XCTestCase {
    private static let note = """
    # Prices

    Margin holds at the new price, very comfortably.

    | Price | Margin | Attach |
    | --- | --- | --- |
    | 3,495 | 31% | 22% |
    | 3,995 | 38% | 40% |

    Wrap attach rate rises to forty percent.
    """ + "\n"

    func testTheEditMenuOffersHighlightThenRemoveHighlight() async throws {
        let editor = try await PhoneEditorHarness.withModel(Self.note)
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        let words = (Self.note as NSString).range(of: "very comfortably")
        editor.view.selectedRange = words
        editor.settle()
        let titles = { (model.editor.highlightMenuActions()).map(\.title) }
        XCTAssertEqual(titles(), ["Highlight", "Add to…"])
        let menu = try XCTUnwrap(model.editor.textView(editor.view, editMenuForTextIn: words, suggestedActions: []))
        XCTAssertEqual((menu.children.first as? UIMenu)?.children.compactMap { ($0 as? UIAction)?.title }, ["Highlight", "Add to…"],
                       "first in the selection's menu")
        model.editor.highlightMenuActions().first?.performWithSender(nil, target: nil)
        await model.highlights.waitForWrites()
        let highlight = try XCTUnwrap(model.highlights.items.first)
        XCTAssertEqual(highlight.quote, "very comfortably")
        XCTAssertEqual(model.editor.noteHighlights[highlight.id], words)
        editor.view.selectedRange = NSRange(location: words.location + 3, length: 0)
        editor.settle()
        XCTAssertEqual(titles().first, "Remove Highlight")
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(model.libraryURL).appendingPathComponent("note.md"), encoding: .utf8), Self.note,
                       "the note is never changed")
    }

    func testASelectionOverATableIsItsRowsAcrossTheGrid() throws {
        let editor = try PhoneEditorHarness(Self.note)
        defer { editor.close() }
        let ns = Self.note as NSString
        let from = ns.range(of: "very").location, to = NSMaxRange(ns.range(of: "Wrap attach"))
        guard let start = editor.view.position(from: editor.view.beginningOfDocument, offset: from),
              let end = editor.view.position(from: editor.view.beginningOfDocument, offset: to),
              let range = editor.view.textRange(from: start, to: end),
              let manager = editor.view.layoutManager as? MarkdownLayoutManager else { return XCTFail("no range") }
        let table = try XCTUnwrap(manager.tableRange(at: ns.range(of: "| Price").location))
        let block = try XCTUnwrap(editor.controller.storage.attribute(.mdTable, at: table.location, effectiveRange: nil) as? TableBlock)
        let grid = try XCTUnwrap(manager.tableRect(for: table, block: block))
        let rects = editor.view.selectionRects(for: range).map(\.rect)
        let rows = rects.filter { abs($0.width - grid.width) < 0.5 }
        XCTAssertEqual(rows.count, block.rowHeights.count, "every row, the grid's width")
        XCTAssertTrue(rects.contains { $0.minY < rows[0].minY }, "the prose above keeps its own")
    }
}
