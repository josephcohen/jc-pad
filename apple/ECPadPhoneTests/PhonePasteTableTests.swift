import UIKit
import XCTest
@testable import EC_Pad

/// Cells copied from Numbers or Google Sheets pasted on the phone (2026-11-16): the editor's own
/// paste (`EditorController.pasteTable`, what Paste calls with the pasteboard's `public.html` and
/// plain text) through the real `UITextView`: a block of its own, the caret after it, one undo.
/// The real pasteboard is never touched.
@MainActor
final class PhonePasteTableTests: XCTestCase {
    /// Numbers' plain text: tabs, a quoted cell holding a line break.
    private static let numbers = "Item\tCost\nRent & utilities\t$1,234.50\n\"First line\nSecond line\"\t$89.00\n"
    private static let table = "| Item | Cost |\n| --- | ---: |\n| Rent & utilities | $1,234.50 |\n| First line Second line | $89.00 |"

    func testPasteMakesItsOwnBlockLeavesTheCaretAfterItAndUndoesInOneStep() throws {
        let original = "Before the table\nAfter it"
        let editor = try PhoneEditorHarness(original)
        defer { editor.close() }
        // Paste reaches the editor only as first responder. Off it, once any earlier test has
        // loaded the keyboard, `UITextInput.replace` applies smart dashes (`---` → `—`) whatever
        // the view's own `smartDashesType` says.
        XCTAssertTrue(editor.view.becomeFirstResponder())
        editor.placeCaret(16)
        XCTAssertTrue(editor.controller.pasteTable(html: nil, text: Self.numbers))
        editor.settle()
        XCTAssertEqual(editor.controller.text, "Before the table\n\n" + Self.table + "\n\nAfter it")
        XCTAssertEqual(editor.view.selectedRange.location, (editor.controller.text as NSString).range(of: "After it").location)
        XCTAssertEqual(editor.controller.storage.tableRanges(), [(editor.controller.text as NSString).range(of: Self.table)])
        editor.view.undoManager?.undo()
        editor.settle()
        XCTAssertEqual(editor.controller.text, original)
    }

    func testOneCellPastesAsText() throws {
        let editor = try PhoneEditorHarness("Hello")
        defer { editor.close() }
        XCTAssertFalse(editor.controller.pasteTable(html: nil, text: "$1,234.50"))
        XCTAssertEqual(editor.controller.text, "Hello")
    }
}
