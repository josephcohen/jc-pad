import AppKit
import XCTest

/// Table defects found in the 2026-11-16 audit ("the table functionality is very slow and buggy"),
/// each reproduced here before its fix, in offscreen editors (never shown).
@MainActor
final class TableBugTests: XCTestCase {
    private func stage(_ text: String, width: CGFloat = 1000) -> MarginOverlayTests.Stage {
        MarginOverlayTests.stage(text, width: width, height: 800)
    }

    /// Let the run loop close the current undo group (the app's event loop does between keys).
    private func spin() { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }

    private func block(_ storage: MarkdownTextStorage, _ ordinal: Int = 0) throws -> TableBlock {
        let range = try XCTUnwrap(storage.tableRanges()[safe: ordinal])
        return try XCTUnwrap(storage.attribute(.mdTable, at: range.location, effectiveRange: nil) as? TableBlock)
    }

    // MARK: Text loss

    /// Typing in a cell and then opening another note (or quitting): the save before the switch
    /// wrote the note without the cell's words, and the switch threw them away.
    func testWordsTypedInAnOpenCellAreSavedWhenTheNoteIsLeft() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-table-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = "# Plan\n\n| Item | Owner |\n| --- | --- |\n| Lease | Ana |\n"
        try Data(source.utf8).write(to: root.appendingPathComponent("plan.md"))
        try Data("# Other\n".utf8).write(to: root.appendingPathComponent("other.md"))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        let stage = MarginOverlayTests.stage("", controller: model.editor, width: 1000, height: 800)
        defer { stage.close() }
        await model.openLibrary(root, persist: false)
        model.selectedSheet = "plan.md"
        for _ in 0..<300 where model.editor.text != source { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.editor.text, source)
        stage.layout()
        let range = try XCTUnwrap(model.editor.storage.tableRanges().first)
        model.editor.beginTableCellEditing(range: range, row: 1, column: 1)
        let editor = try XCTUnwrap(model.editor.tableEditing?.editor)
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        editor.insertText(" and Ben", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(model.editor.committedText.contains("| Lease | Ana and Ben |"), "what a save writes holds the open cell")

        model.selectedSheet = "other.md"
        for _ in 0..<300 where model.editor.text != "# Other\n" { try await Task.sleep(for: .milliseconds(10)) }
        let saved = try String(contentsOf: root.appendingPathComponent("plan.md"), encoding: .utf8)
        XCTAssertEqual(saved, "# Plan\n\n| Item | Owner |\n| --- | --- |\n| Lease | Ana and Ben |\n")
    }

    /// Typing in a cell reports an edit (so autosave runs and an outside change cannot reload
    /// over the words), and what a save writes holds them.
    func testTypingInACellIsAnEditAndCommittedTextHoldsIt() throws {
        let stage = stage("Intro\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n")
        defer { stage.close() }
        let controller = stage.controller
        var changes = 0
        controller.onChange = { changes += 1 }
        let range = try XCTUnwrap(controller.storage.tableRanges().first)
        controller.beginTableCellEditing(range: range, row: 1, column: 0)
        let editor = try XCTUnwrap(controller.tableEditing?.editor)
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        editor.insertText("0", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertGreaterThan(changes, 0)
        XCTAssertEqual(controller.committedText, "Intro\n\n| A | B |\n| --- | --- |\n| 10 | 2 |\n")
        XCTAssertEqual(controller.text, "Intro\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n", "the note itself waits for the commit")
        controller.endTableCellEditing(commit: true)
        XCTAssertEqual(controller.text, "Intro\n\n| A | B |\n| --- | --- |\n| 10 | 2 |\n")
        XCTAssertEqual(controller.committedText, controller.text)
    }

    /// Editing a cell with bold, italic, code or a link wrote back only its plain words: the
    /// markup and the link's address were gone.
    func testEditingAFormattedCellKeepsItsMarkupAndLinks() throws {
        let cell = "**Bold** and *soft* with `a\\|b` at [the **best** site](https://example.com/x) today"
        let stage = stage("| Name | Notes |\n| --- | --- |\n| One | \(cell) |")
        defer { stage.close() }
        let controller = stage.controller
        let range = try XCTUnwrap(controller.storage.tableRanges().first)
        controller.beginTableCellEditing(range: range, row: 1, column: 1)
        let editor = try XCTUnwrap(controller.tableEditing?.editor)
        XCTAssertEqual(editor.string, "Bold and soft with a|b at the best site today")
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        editor.insertText(" now", replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.setSelectedRange(NSRange(location: 2, length: 0)) // inside the bold word
        editor.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        controller.endTableCellEditing(commit: true)
        let table = try XCTUnwrap(MarkdownTables.blocks(in: controller.text).first)
        XCTAssertEqual(table.rows[0][1].text, "**Boxld** and *soft* with `a|b` at [the **best** site](https://example.com/x) today now")
        XCTAssertTrue(controller.text.contains("| One | **Boxld** and *soft* with `a\\|b` at [the **best** site](https://example.com/x) today now |"))

        // Unchanged markup survives a second edit, and a cell's words can still drop it.
        let again = try XCTUnwrap(controller.storage.tableRanges().first)
        controller.beginTableCellEditing(range: again, row: 1, column: 1)
        let second = try XCTUnwrap(controller.tableEditing?.editor)
        second.setSelectedRange(NSRange(location: 0, length: 6))
        second.insertText("", replacementRange: NSRange(location: NSNotFound, length: 0))
        controller.endTableCellEditing(commit: true)
        XCTAssertEqual(try XCTUnwrap(MarkdownTables.blocks(in: controller.text).first).rows[0][1].text,
                       "and *soft* with `a|b` at [the **best** site](https://example.com/x) today now")
    }

    // MARK: Rendering kept whole

    /// Typing on a line right above a table (no blank line between) restyled the table's header
    /// line as prose and re-parsed only its first two lines: the table broke into two grids.
    func testTypingOnTheLineRightAboveATableKeepsItWhole() throws {
        let storage = MarkdownTextStorage()
        storage.load("Intro line\n| A | B |\n| --- | --- |\n| 1 | 2 |\n| 3 | 4 |\n\nAfter")
        storage.finishHighlighting()
        let before = try XCTUnwrap(storage.tableRanges().first)
        storage.replaceCharacters(in: NSRange(location: 10, length: 0), with: "x")
        XCTAssertEqual(storage.tableRanges(), [NSRange(location: before.location + 1, length: before.length)])
        XCTAssertEqual(try block(storage).table.rows.count, 2)
        XCTAssertTrue(storage.tables.hasTables)
        // Prose with a pipe of its own, a blank line above the table, reaches it the same way.
        storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "A | B prose\n\n")
        XCTAssertEqual(try block(storage).table.rows.count, 2)
        XCTAssertEqual(storage.tableRanges().count, 1)
    }

    /// A row typed on the line right below a table joins it (GFM); the scan that saw only the
    /// table's last line and the new one dropped the table from the index instead.
    func testARowTypedRightBelowATableJoinsIt() throws {
        let storage = MarkdownTextStorage()
        storage.load("| A | B |\n| --- | --- |\n| 1 | 2 |\n3 ")
        storage.finishHighlighting()
        storage.replaceCharacters(in: NSRange(location: storage.length, length: 0), with: "| 4")
        XCTAssertEqual(storage.tableRanges(), [NSRange(location: 0, length: storage.length)])
        XCTAssertEqual(try block(storage).table.rows.count, 2)
        XCTAssertTrue(storage.tables.hasTables)
    }

    // MARK: Horizontal scroll

    /// Committing a cell (Esc, ⌘↩, a click elsewhere) scrolled a wide table back to its first
    /// column, and so did typing on the line right above it.
    func testCommittingACellKeepsTheTablesHorizontalScroll() throws {
        let wide = "| " + (0..<8).map { "Column heading \($0)" }.joined(separator: " | ") + " |\n"
            + "| " + Array(repeating: "---", count: 8).joined(separator: " | ") + " |\n"
            + "| " + (0..<8).map { "Value \($0)" }.joined(separator: " | ") + " |"
        let stage = stage("Intro\n" + wide + "\n\nAfter", width: 700)
        defer { stage.close() }
        let controller = stage.controller
        let range = try XCTUnwrap(controller.storage.tableRanges().first)
        controller.beginTableCellEditing(range: range, row: 1, column: 6)
        let scrolled = controller.storage.tables.offset(for: try block(controller.storage))
        XCTAssertGreaterThan(scrolled, 0, "the cell was revealed")
        let editor = try XCTUnwrap(controller.tableEditing?.editor)
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        editor.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
        controller.endTableCellEditing(commit: true)
        XCTAssertTrue(controller.text.contains("Value 6!"))
        XCTAssertEqual(controller.storage.tables.offset(for: try block(controller.storage)), scrolled, accuracy: 0.5)
        // Typing on the line right above it keeps it too, and so does undoing the commit.
        spin()
        controller.selection = NSRange(location: 5, length: 0)
        stage.textView.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(controller.storage.tables.offset(for: try block(controller.storage)), scrolled, accuracy: 0.5)
        spin()
        stage.textView.undoManager?.undo()
        XCTAssertFalse(controller.text.contains("Introx"))
        stage.textView.undoManager?.undo()
        XCTAssertFalse(controller.text.contains("Value 6!"))
        XCTAssertEqual(controller.storage.tables.offset(for: try block(controller.storage)), scrolled, accuracy: 0.5)
    }

    // MARK: Arrow keys

    /// Down from the line above a table opens its first cell, Up from the line below its last
    /// row; prose between keeps the arrows native. (Each arrow key parsed the whole note.)
    func testArrowKeysEnterTheNearestTableOnly() throws {
        let text = "Above\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n\nBelow\n\nProse\n\n| C | D |\n| --- | --- |\n| 3 | 4 |"
        let stage = stage(text)
        defer { stage.close() }
        let controller = stage.controller
        let ns = controller.storage.nsString
        controller.selection = NSRange(location: 2, length: 0)
        stage.textView.moveDown(nil)
        XCTAssertEqual(controller.tableEditing.map { [$0.range.location, $0.row, $0.column] }, [7, 0, 0])
        controller.endTableCellEditing(commit: false)
        controller.selection = NSRange(location: ns.range(of: "Below").location + 2, length: 0)
        stage.textView.moveUp(nil)
        XCTAssertEqual(controller.tableEditing.map { [$0.range.location, $0.row, $0.column] }, [7, 1, 0])
        controller.endTableCellEditing(commit: false)
        controller.selection = NSRange(location: ns.range(of: "Below").location + 2, length: 0)
        stage.textView.moveDown(nil)
        XCTAssertNil(controller.tableEditing, "prose before the next table")
        controller.selection = NSRange(location: ns.range(of: "Prose").location + 2, length: 0)
        stage.textView.moveDown(nil)
        XCTAssertEqual(controller.tableEditing?.range.location, ns.range(of: "| C").location)
        controller.endTableCellEditing(commit: false)
    }

    /// Down on the first line of a wrapped paragraph right above a table jumped into the table,
    /// past the paragraph's other lines (and Up on the last line of one below it).
    func testArrowsMoveThroughAWrappedParagraphBeforeEnteringATable() throws {
        let long = String(repeating: "A paragraph long enough to wrap over several lines. ", count: 8)
        let text = long + "\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n\n" + long
        let stage = stage(text)
        defer { stage.close() }
        let controller = stage.controller
        let manager = try XCTUnwrap(controller.markdownLayout)
        func lineTop(_ index: Int) -> CGFloat {
            manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: index), effectiveRange: nil).minY
        }
        XCTAssertGreaterThan(lineTop((long as NSString).length - 1), lineTop(0), "the paragraph wraps")
        controller.selection = NSRange(location: 3, length: 0)
        stage.textView.moveDown(nil)
        XCTAssertNil(controller.tableEditing)
        XCTAssertGreaterThan(lineTop(controller.selection.location), lineTop(0), "to the paragraph's second line")
        let below = (text as NSString).length - (long as NSString).length
        controller.selection = NSRange(location: (text as NSString).length - 3, length: 0)
        stage.textView.moveUp(nil)
        XCTAssertNil(controller.tableEditing)
        XCTAssertGreaterThan(controller.selection.location, below, "still in the paragraph below")
        // From the last line going down (the first going up), into the table.
        controller.selection = NSRange(location: (long as NSString).length - 2, length: 0)
        stage.textView.moveDown(nil)
        XCTAssertEqual(controller.tableEditing?.row, 0)
        controller.endTableCellEditing(commit: false)
        controller.selection = NSRange(location: below + 2, length: 0)
        stage.textView.moveUp(nil)
        XCTAssertEqual(controller.tableEditing?.row, 1)
        controller.endTableCellEditing(commit: false)
    }

    /// Changing the font or text size left a small table drawn in the old type (the new block
    /// was equal by table and size, so the storage kept the old one), and an open cell's editor in
    /// the old type over the grid; the cell now closes with its words kept.
    func testATypographyChangeClosesAnOpenCellKeepingItsWords() throws {
        let stage = stage("| A | B |\n| --- | --- |\n| 1 | 2 |")
        defer { stage.close() }
        let controller = stage.controller
        let range = try XCTUnwrap(controller.storage.tableRanges().first)
        controller.beginTableCellEditing(range: range, row: 1, column: 1)
        let editor = try XCTUnwrap(controller.tableEditing?.editor)
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        editor.insertText("0", replacementRange: NSRange(location: NSNotFound, length: 0))
        controller.setTypography(TypographyTests.custom)
        XCTAssertNil(controller.tableEditing)
        XCTAssertNil(editor.superview)
        XCTAssertEqual(controller.text, "| A | B |\n| --- | --- |\n| 1 | 20 |")
        controller.beginTableCellEditing(range: try XCTUnwrap(controller.storage.tableRanges().first), row: 1, column: 1)
        let reopened = try XCTUnwrap(controller.tableEditing?.editor)
        XCTAssertEqual((reopened.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize,
                       Theme.standard.with(TypographyTests.custom).tableFontSize)
        controller.endTableCellEditing(commit: false)
    }

    /// Each table action is one undo step that restores the text exactly, and redo re-applies it.
    func testEveryTableActionUndoesAndRedoesAsOneStep() throws {
        let original = "Intro\n\n| A | B | C |\n| --- | --- | --- |\n| 1 | 2 | 3 |\n| 4 | 5 | 6 |\n\nEnd"
        let stage = stage(original)
        defer { stage.close() }
        let controller = stage.controller
        let undo = try XCTUnwrap(stage.textView.undoManager)
        let actions: [(String, () throws -> Void)] = [
            ("commit", {
                controller.beginTableCellEditing(range: try XCTUnwrap(controller.storage.tableRanges().first), row: 1, column: 1)
                let editor = try XCTUnwrap(controller.tableEditing?.editor)
                editor.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
                controller.endTableCellEditing(commit: true)
            }),
            ("return-new-row", {
                controller.beginTableCellEditing(range: try XCTUnwrap(controller.storage.tableRanges().first), row: 2, column: 2)
                XCTAssertTrue(controller.returnInTableCell())
                controller.endTableCellEditing(commit: false)
            }),
        ] + ([.insertRowAbove, .insertRowBelow, .deleteRow, .insertColumnLeft, .insertColumnRight, .deleteColumn,
              .alignCenter, .alignRight, .deleteTable] as [TableCommand]).map { command in
            ("\(command)", {
                let range = try XCTUnwrap(controller.storage.tableRanges().first)
                let hit = try XCTUnwrap(controller.markdownLayout?.tableCell(in: range, row: 1, column: 1, reveal: false))
                controller.performTableCommand(command, hit: hit)
            })
        }
        for (name, action) in actions {
            spin()
            let before = controller.text
            try action()
            let after = controller.text
            XCTAssertNotEqual(after, before, name)
            spin()
            undo.undo()
            XCTAssertEqual(controller.text, before, "\(name): one undo restores the text")
            XCTAssertEqual(controller.storage.tableRanges().count, 1, "\(name): the table is drawn again")
            undo.redo()
            XCTAssertEqual(controller.text, after, "\(name): redo re-applies it")
            undo.undo()
        }
        XCTAssertEqual(controller.text, original)
    }

    /// After Insert Table the caret sat before "Header 1", so the first word typed went in front
    /// of the placeholder; it is now selected and typing replaces it.
    func testInsertTableSelectsTheFirstPlaceholder() throws {
        let stage = stage("Before\n\nAfter")
        defer { stage.close() }
        let controller = stage.controller
        controller.selection = NSRange(location: 6, length: 0)
        XCTAssertTrue(controller.insertTable())
        let editor = try XCTUnwrap(controller.tableEditing?.editor)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: ("Header 1" as NSString).length))
        editor.insertText("Name", replacementRange: NSRange(location: NSNotFound, length: 0))
        controller.endTableCellEditing(commit: true)
        XCTAssertTrue(controller.text.contains("| Name | Header 2 | Header 3 |"), controller.text)
    }

    // MARK: Parsing

    /// A cell starting or ending with an emoji (any character outside the Basic Multilingual
    /// Plane, next to its pipe) crashed the parser, so opening such a note crashed the app: the
    /// cell trimming made a `UnicodeScalar` from half a surrogate pair and force-unwrapped it.
    func testEmojiCJKAndRTLCellsParse() throws {
        let source = "| 😀 | 中文 |\n| --- | --- |\n| שלום | a 👍🏽 |\n| 𠀀x | |"
        let table = try XCTUnwrap(MarkdownTables.blocks(in: source).first)
        XCTAssertEqual(table.header.map(\.text), ["😀", "中文"])
        XCTAssertEqual(table.rows.map { $0.map(\.text) }, [["שלום", "a 👍🏽"], ["𠀀x", ""]])
        XCTAssertEqual(try XCTUnwrap(MarkdownTables.blocks(in: table.replacingCell(row: 1, column: 1, with: "🎉")).first).rows[0][1].text, "🎉")
        // Prose with a pipe beside an emoji is read on every keystroke too.
        XCTAssertTrue(MarkdownTables.blocks(in: "Mood | 😀\nnext line").isEmpty)
    }

    /// A lone backtick (an apostrophe typed as one) opened a "code span" to the line's end, so
    /// every pipe after it stopped dividing cells: the row ended the table early, or a header
    /// with one never became a table.
    func testALoneBacktickDoesNotSwallowTheRowsPipes() throws {
        let table = try XCTUnwrap(MarkdownTables.blocks(in: "| It`s | Plan |\n| --- | --- |\n| don`t | fine |\n| code | `a|b` |\n| last | row |").first)
        XCTAssertEqual(table.header.map(\.text), ["It`s", "Plan"])
        XCTAssertEqual(table.rows.map { $0.map(\.text) }, [["don`t", "fine"], ["code", "`a|b`"], ["last", "row"]])
    }

    func testCellMarkdownWritesNestedMarkupBack() {
        func cell(_ source: String) -> NSAttributedString {
            let table = MarkdownTables.blocks(in: "| A | B |\n| --- | --- |\n| x | \(source) |").first!
            return TableBlock(table: table, availableWidth: 600, theme: .standard).cells[1][1]
        }
        for source in ["plain words", "**bold *both* bold**", "*a* **b** `c`", "[**x** y](u)", "a * b", "[l](u) **k**"] {
            XCTAssertEqual(TableBlock.markdown(of: cell(source)), source)
        }
    }
}

private extension Array {
    subscript(safe index: Index) -> Element? { indices.contains(index) ? self[index] : nil }
}
