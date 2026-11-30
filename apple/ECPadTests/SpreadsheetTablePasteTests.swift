import AppKit
import XCTest

/// Pasting cells from Apple Numbers or Google Sheets (2026-11-16, Eddie: "I should be able to copy
/// a table from Numbers or Google Sheets and it should format it appropriately"). The fixtures
/// (`SpreadsheetPasteFixtures`) stand for what those apps put on the pasteboard; they run through
/// the same choice ⌘V / Paste makes (`MarkdownTablePaste.table`: HTML first, then plain text) and
/// the editor's own paste (`EditorController.pasteTable`). The real pasteboard is never touched.
@MainActor
final class SpreadsheetTablePasteTests: XCTestCase {
    private typealias F = SpreadsheetPasteFixtures

    /// The converted text, which must also read back as one whole table (so the editor draws it
    /// as a grid) with the header, columns and alignments it was given.
    private func table(html: String? = nil, text: String?, file: StaticString = #filePath, line: UInt = #line) -> String? {
        guard let markdown = MarkdownTablePaste.table(html: html, text: text) else { return nil }
        let blocks = MarkdownTables.blocks(in: markdown)
        XCTAssertEqual(blocks.count, 1, "one table", file: file, line: line)
        XCTAssertEqual(blocks.first?.range, NSRange(location: 0, length: (markdown as NSString).length), "the whole paste is the table", file: file, line: line)
        if let block = blocks.first {
            XCTAssertTrue(block.rows.allSatisfy { $0.count == block.columnCount }, file: file, line: line)
            XCTAssertEqual(block.alignments.count, block.columnCount, file: file, line: line)
        }
        return markdown
    }

    // MARK: Numbers (plain text: tab-separated)

    func testNumbersRowsBecomeATableWithNumbersRightAligned() throws {
        XCTAssertEqual(table(text: F.numbersTSV), F.numbersTSVTable)
        let block = try XCTUnwrap(MarkdownTables.blocks(in: F.numbersTSVTable).first)
        XCTAssertEqual(block.header.map(\.text), ["Item", "Owner", "Cost", "Share"])
        XCTAssertEqual(block.alignments, [.left, .left, .right, .right])
        XCTAssertEqual(block.rows[1][1].text, "", "an empty cell stays empty")
        XCTAssertEqual(block.rows[2][1].text, "A | B", "a pipe stays in its cell")
        XCTAssertEqual(block.rows[2][0].text, "Fees, misc.", "a comma stays in its cell")
    }

    func testNumbersQuotedLineBreakStaysInItsCell() {
        // Before 2026-11-16 the quoted break split the row and nothing became a table.
        XCTAssertEqual(table(text: F.numbersLineBreakTSV), F.numbersLineBreakTable)
    }

    func testEmptyColumnsAndRowsAtTheEdgesAreDropped() {
        XCTAssertEqual(table(text: F.numbersTrailingEmptyTSV), F.numbersTrailingEmptyTable)
        XCTAssertEqual(table(text: "\t\t\n\tName\tCity\n\tAmy\tOslo\n"), "| Name | City |\n| --- | --- |\n| Amy | Oslo |")
    }

    func testRaggedRowsArePaddedToTheWidest() {
        XCTAssertEqual(table(text: F.raggedTSV), F.raggedTable)
    }

    func testOneColumnOneRowOrOneCellStaysText() {
        for text in [F.numbersSingleColumn, F.numbersSingleColumnNoHeader, F.numbersSingleRow,
                     F.numbersSingleCell, F.numbersSingleCellWithBreak] {
            XCTAssertNil(MarkdownTablePaste.table(html: nil, text: text), text.debugDescription)
        }
    }

    // MARK: Google Sheets (HTML first, plain text beside it)

    func testSheetsFromChromeKeepsMergesBreaksLinksEntitiesAndPipes() throws {
        XCTAssertEqual(table(html: F.sheetsChromeHTML, text: F.sheetsTSV), F.sheetsTable)
        let block = try XCTUnwrap(MarkdownTables.blocks(in: F.sheetsTable).first)
        XCTAssertEqual(block.rows[0][1].text, "$1,234.50", "a `>` inside a formula attribute ends no tag")
        XCTAssertEqual(block.rows[2][0].text, "", "a two-row merge leaves its second row's cell empty")
        XCTAssertEqual(block.rows[2][3].text, "A | B", "the cells after a merge stay in their columns")
        XCTAssertEqual(block.rows[3].map(\.text), ["Total across all items", "", "", "Done"])
        XCTAssertEqual(block.rows[1][3].plainText, "Brief")
        XCTAssertEqual(block.rows[1][3].spans.first?.kind, .link("https://example.com/brief?a=1&b=2"))
    }

    func testSheetsFromSafariReadsTheSameTable() {
        XCTAssertEqual(table(html: F.sheetsSafariHTML, text: F.sheetsTSV), F.sheetsTable)
    }

    func testSheetsPlainTextAloneStillMakesTheTable() {
        XCTAssertEqual(table(text: F.sheetsTSV), F.sheetsTSVTable)
    }

    func testSheetsOneRowOneColumnOrOneCellStaysText() {
        XCTAssertNil(MarkdownTablePaste.table(html: F.sheetsSingleRowHTML, text: "Item\tOwner"))
        XCTAssertNil(MarkdownTablePaste.table(html: F.sheetsSingleColumnHTML, text: "Amount\n$1,234.50"))
        XCTAssertNil(MarkdownTablePaste.table(html: F.sheetsSingleCellHTML, text: "$1,234.50"))
        XCTAssertNil(MarkdownTablePaste.table(html: F.sheetsSingleCellTableHTML, text: "$1,234.50"))
    }

    func testCocoaHTMLForAnRTFTable() {
        XCTAssertEqual(table(html: F.cocoaHTML, text: nil), F.cocoaTable)
    }

    func testUnquotedSpanAttributes() {
        let html = "<table><tr><td colspan=2>Wide</td><td>C</td></tr><tr><td>1</td><td>2</td><td>3</td></tr></table>"
        XCTAssertEqual(table(html: html, text: nil), "| Wide |  | C |\n| ---: | ---: | ---: |\n| 1 | 2 | 3 |")
    }

    // MARK: Not tables

    func testProseWithTabsOrCommasIsNotATable() {
        for text in F.prose {
            XCTAssertNil(MarkdownTablePaste.table(html: nil, text: text), text.debugDescription)
        }
    }

    func testAWebSelectionWithProseAroundATablePastesAsText() {
        XCTAssertNil(MarkdownTablePaste.table(html: F.articleHTML, text: "Our plan for the quarter.\nA\tB\n1\t2\nMore after the table."))
    }

    func testCSVFileTextStillBecomesATable() {
        XCTAssertEqual(table(text: F.csv), F.csvTable)
    }

    func testAMarkdownTableIsLeftAlone() {
        XCTAssertNil(MarkdownTablePaste.table(html: nil, text: "| A | B |\n| --- | --- |\n| 1 | 2 |"))
    }

    // MARK: The editor's paste

    private func editor(_ text: String) -> (EditorController, NSWindow) {
        let controller = EditorController()
        let scroll = controller.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        controller.load(text, editable: true)
        return (controller, window)
    }

    func testPasteInsideAParagraphMakesItsOwnBlockAndOneUndoStep() throws {
        let original = "Before the table\nAfter it"
        let (controller, window) = editor(original)
        defer { window.close() }
        controller.selection = NSRange(location: ("Before the table" as NSString).length, length: 0)
        XCTAssertTrue(controller.pasteTable(html: F.sheetsChromeHTML, text: F.sheetsTSV))
        XCTAssertEqual(controller.text, "Before the table\n\n" + F.sheetsTable + "\n\nAfter it")
        XCTAssertEqual(controller.selection, NSRange(location: (controller.text as NSString).range(of: "After it").location, length: 0),
                       "the caret after the table, at the next paragraph")
        let ranges = controller.storage.tableRanges()
        XCTAssertEqual(ranges, [(controller.text as NSString).range(of: F.sheetsTable)], "drawn as a grid")
        controller.textView?.undoManager?.undo()
        XCTAssertEqual(controller.text, original, "one undo takes the whole paste back")
    }

    func testPasteMidLineAndAtTheEndOfTheNote() throws {
        let (controller, window) = editor("Costs: and more")
        defer { window.close() }
        controller.selection = NSRange(location: 7, length: 0)
        XCTAssertTrue(controller.pasteTable(html: nil, text: F.numbersTSV))
        XCTAssertEqual(controller.text, "Costs: \n\n" + F.numbersTSVTable + "\n\nand more")

        let (end, endWindow) = editor("Notes\n")
        defer { endWindow.close() }
        end.selection = NSRange(location: 6, length: 0)
        XCTAssertTrue(end.pasteTable(html: nil, text: F.numbersTSV))
        XCTAssertEqual(end.text, "Notes\n\n" + F.numbersTSVTable + "\n\n")
        XCTAssertEqual(end.selection, NSRange(location: (end.text as NSString).length, length: 0),
                       "typing goes on below the table, not into its last row")
        XCTAssertEqual(MarkdownTables.blocks(in: end.text).first?.rows.count, 3)
    }

    func testPasteReplacesTheSelection() throws {
        let (controller, window) = editor("Keep this.\n\nREPLACE ME\n\nAnd this.")
        defer { window.close() }
        controller.selection = (controller.text as NSString).range(of: "REPLACE ME")
        XCTAssertTrue(controller.pasteTable(html: nil, text: F.numbersLineBreakTSV))
        XCTAssertEqual(controller.text, "Keep this.\n\n" + F.numbersLineBreakTable + "\n\nAnd this.")
    }

    /// `apple/build/snapshots/editor-table-pasted-sheets-light.png`: the pasted Sheets copy drawn
    /// as the grid, numbers right-aligned, prose above and below.
    func testPastedSheetsTableSnapshot() throws {
        let data = try XCTUnwrap(EditorSnapshotTests.render("Budget for the quarter\nNotes after the table.", dark: false,
                                                            size: NSSize(width: 900, height: 600)) { controller in
            controller.selection = NSRange(location: 22, length: 0)
            XCTAssertTrue(controller.pasteTable(html: F.sheetsChromeHTML, text: F.sheetsTSV))
        })
        print("snapshot: \(try EditorSnapshotTests.write(data, name: "editor-table-pasted-sheets-light").path)")
    }

    func testNothingTabularLeavesThePasteToTheTextView() {
        let (controller, window) = editor("Hello")
        defer { window.close() }
        XCTAssertFalse(controller.pasteTable(html: F.sheetsSingleCellHTML, text: "$1,234.50"))
        XCTAssertFalse(controller.pasteTable(html: nil, text: F.prose[0]))
        XCTAssertEqual(controller.text, "Hello")
    }
}
