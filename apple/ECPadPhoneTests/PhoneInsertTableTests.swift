import UIKit
import XCTest
@testable import EC_Pad

/// Insert Table on the iPhone (2026-11-16): the edit menu at a caret offers it (a real
/// `UITextView` in the host app's window), it puts the Mac's table in through `insertTable()`
/// with the caret in the first cell, and one undo takes it back. Not on a selection, in a table,
/// in a note that can't be edited, or on the iPad (which has its shortcut bar's Table).
@MainActor
final class PhoneInsertTableTests: XCTestCase {
    private static let note = "# Plan\n\nFirst paragraph.\n\nSecond paragraph."

    private func titles(_ menu: UIMenu?) -> [String] {
        ((menu?.children.first as? UIMenu)?.children ?? []).compactMap { ($0 as? UIAction)?.title }
    }

    func testTheCaretsEditMenuInsertsATableWithTheCaretInTheFirstCellAndUndoes() throws {
        let editor = try PhoneEditorHarness(Self.note)
        defer { editor.close() }
        XCTAssertTrue(editor.view.becomeFirstResponder())
        let caret = NSRange(location: NSMaxRange((Self.note as NSString).range(of: "First paragraph.")), length: 0)
        editor.placeCaret(caret.location)

        let menu = editor.controller.textView(editor.view, editMenuForTextIn: caret, suggestedActions: [])
        XCTAssertEqual(titles(menu), [InsertTableEntry.title], "first in the caret's menu")
        let action = try XCTUnwrap(editor.controller.insertTableMenuActions(at: caret).first)
        action.performWithSender(nil, target: nil)
        editor.settle()

        let table = try XCTUnwrap(MarkdownTables.blocks(in: editor.controller.text).first, "a table went in")
        XCTAssertEqual(table.columnCount, 3)
        XCTAssertTrue(editor.controller.text.hasPrefix("# Plan\n\nFirst paragraph.\n\n| Header 1 | Header 2 | Header 3 |"))
        XCTAssertTrue(editor.controller.text.hasSuffix("|  |  |  |\n\nSecond paragraph."))
        let session = try XCTUnwrap(editor.controller.tableEditing, "the caret is in a cell")
        XCTAssertEqual(session.row, 0)
        XCTAssertEqual(session.column, 0)
        XCTAssertEqual(session.range, table.range)

        editor.controller.endTableCellEditing(commit: true)
        editor.settle()
        XCTAssertTrue(editor.view.undoManager?.canUndo == true)
        editor.view.undoManager?.undo()
        editor.settle()
        XCTAssertEqual(editor.controller.text, Self.note, "one undo takes the table back")
    }

    func testOfferedOnlyAtACaretInAnEditableNoteOutsideATableOnThePhone() throws {
        let editor = try PhoneEditorHarness(Self.note)
        defer { editor.close() }
        let caret = NSRange(location: 3, length: 0)
        XCTAssertEqual(editor.controller.insertTableMenuActions(at: caret).map(\.title), ["Insert Table"])
        XCTAssertEqual(editor.controller.insertTableMenuActions(at: NSRange(location: 3, length: 4)), [],
                       "a selection gets Highlight and the system's items, never a table over it")
        XCTAssertEqual(editor.controller.insertTableMenuActions(at: caret, idiom: .pad), [],
                       "the iPad's shortcut bar already has Table")
        XCTAssertNil(editor.controller.textView(editor.view, editMenuForTextIn: NSRange(location: 3, length: 4), suggestedActions: []),
                     "the system's own menu on a selection")

        editor.controller.load(Self.note, editable: false)
        editor.settle()
        XCTAssertEqual(editor.controller.insertTableMenuActions(at: caret), [], "a note that can't be edited")

        let withTable = "Before\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n\nAfter"
        editor.controller.load(withTable, editable: true)
        editor.settle()
        let inside = (withTable as NSString).range(of: "| 1").location
        XCTAssertEqual(editor.controller.insertTableMenuActions(at: NSRange(location: inside, length: 0)), [], "inside a table")
        XCTAssertEqual(editor.controller.insertTableMenuActions(at: NSRange(location: 2, length: 0)).count, 1, "beside one")
    }
}
