import UIKit
import XCTest
@testable import EC_Pad

/// Table edits on the phone through the real `UITextView` (2026-11-16 audit). Each one rewrites the
/// table's source, its `| --- |` delimiter row included, usually while the editor is not first
/// responder (the cell's own text view is, or nothing is). Off first responder, once the keyboard
/// has loaded, `UITextInput.replace` turns `---` into an em dash whatever `smartDashesType` says,
/// and a table whose delimiter row became `| — |` stops being a table.
@MainActor
final class PhoneTableEditTests: XCTestCase {
    private static let note = "Intro\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n\nEnd"

    private func harness() throws -> PhoneEditorHarness {
        let editor = try PhoneEditorHarness(Self.note)
        // The keyboard loads once something has been first responder (as in the app).
        XCTAssertTrue(editor.view.becomeFirstResponder())
        editor.settle()
        return editor
    }

    private func assertTableIntact(_ editor: PhoneEditorHarness, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        let text = editor.controller.text
        XCTAssertFalse(text.contains("—"), "\(what): no em dash in \(text.debugDescription)", file: file, line: line)
        XCTAssertEqual(editor.controller.storage.tableRanges().count, 1, "\(what): still a table", file: file, line: line)
    }

    func testCommittingACellKeepsTheDelimiterRow() throws {
        let editor = try harness()
        defer { editor.close() }
        let range = try XCTUnwrap(editor.controller.storage.tableRanges().first)
        editor.controller.beginTableCellEditing(range: range, row: 1, column: 1)
        editor.settle()
        let cell = try XCTUnwrap(editor.controller.tableEditing?.editor)
        XCTAssertTrue(cell.isFirstResponder)
        cell.selectedRange = NSRange(location: 1, length: 0)
        cell.insertText("0")
        editor.controller.endTableCellEditing(commit: true)
        editor.settle()
        XCTAssertTrue(editor.controller.text.contains("| 1 | 20 |"))
        assertTableIntact(editor, "commit")
    }

    func testReturnInTheLastCellKeepsTheDelimiterRow() throws {
        let editor = try harness()
        defer { editor.close() }
        let range = try XCTUnwrap(editor.controller.storage.tableRanges().first)
        editor.controller.beginTableCellEditing(range: range, row: 1, column: 1)
        editor.settle()
        XCTAssertTrue(editor.controller.returnInTableCell())
        editor.settle()
        editor.controller.endTableCellEditing(commit: false)
        XCTAssertTrue(editor.controller.text.contains("| 1 | 2 |\n|  |  |"))
        assertTableIntact(editor, "Return")
    }

    func testTableCommandsOffFirstResponderKeepTheDelimiterRow() throws {
        let editor = try harness()
        defer { editor.close() }
        for command in [TableCommand.insertRowBelow, .insertColumnRight, .alignCenter, .deleteRow] {
            editor.view.resignFirstResponder()
            editor.settle()
            let range = try XCTUnwrap(editor.controller.storage.tableRanges().first)
            let hit = try XCTUnwrap(editor.controller.markdownLayout?.tableCell(in: range, row: 1, column: 1, reveal: false))
            let before = editor.controller.text
            editor.controller.performTableCommand(command, hit: hit)
            editor.settle()
            assertTableIntact(editor, "\(command)")
            let after = editor.controller.text
            XCTAssertNotEqual(after, before)
            editor.view.undoManager?.undo()
            editor.settle()
            XCTAssertEqual(editor.controller.text, before, "\(command): one undo")
            editor.view.undoManager?.redo()
            editor.settle()
            XCTAssertEqual(editor.controller.text, after, "\(command): redo")
        }
    }

    /// A programmatic edit of the note (Claude's, a sync's) carrying a delimiter row or a rule.
    func testAQuietEditOffFirstResponderKeepsItsDashes() throws {
        let editor = try harness()
        defer { editor.close() }
        editor.view.resignFirstResponder()
        editor.settle()
        let end = editor.controller.storage.length
        XCTAssertTrue(editor.controller.replaceQuietly([(NSRange(location: end, length: 0), "\n\n---\n\n| C | D |\n| --- | :---: |\n| 3 | 4 |")],
                                                       undoName: "Test"))
        editor.settle()
        XCTAssertTrue(editor.controller.text.hasSuffix("\n\n---\n\n| C | D |\n| --- | :---: |\n| 3 | 4 |"), editor.controller.text.debugDescription)
        XCTAssertEqual(editor.controller.storage.tableRanges().count, 2)
        editor.view.undoManager?.undo()
        editor.settle()
        XCTAssertEqual(editor.controller.text, Self.note)
    }

    /// The toolbar reads Done while a cell has the keyboard (it read Edit: the note's view had
    /// resigned), and Done closes the cell with its words kept.
    func testACellWithTheKeyboardIsEditingAndDoneClosesIt() throws {
        let editor = try harness()
        defer { editor.close() }
        var editing: [Bool] = []
        editor.controller.onFirstResponderChange = { editing.append($0) }
        let range = try XCTUnwrap(editor.controller.storage.tableRanges().first)
        editor.controller.beginTableCellEditing(range: range, row: 1, column: 0)
        editor.settle()
        XCTAssertEqual(editing.last, true, "a cell with the keyboard is editing: Done shows")
        let cell = try XCTUnwrap(editor.controller.tableEditing?.editor)
        cell.selectedRange = NSRange(location: 1, length: 0)
        cell.insertText("0")
        editor.controller.endEditing()
        editor.settle()
        XCTAssertEqual(editing.last, false)
        XCTAssertNil(editor.controller.tableEditing)
        XCTAssertTrue(editor.controller.text.contains("| 10 | 2 |"))
        XCTAssertFalse(editor.view.isFirstResponder)
    }
}
