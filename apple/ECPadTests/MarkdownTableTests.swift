import XCTest

final class MarkdownTableTests: XCTestCase {
    private let source = """
    Before

    | Scenario | Operating Plan | What Must Be True |
    | :--- | :---: | ---: |
    | **Full Plan** | 2,000–2,500 units | *Raise* \\| sell |
    | Lean | `one` door | [Fund it](https://example.com) |

    After
    """

    func testParsesCellsAlignmentEscapesAndInlineSpans() throws {
        let table = try XCTUnwrap(MarkdownTables.blocks(in: source).first)
        XCTAssertEqual(table.columnCount, 3)
        XCTAssertEqual(table.header.map(\.text), ["Scenario", "Operating Plan", "What Must Be True"])
        XCTAssertEqual(table.alignments, [.left, .center, .right])
        XCTAssertEqual(table.rows.count, 2)
        XCTAssertEqual(table.rows[0].map(\.text), ["**Full Plan**", "2,000–2,500 units", "*Raise* | sell"])
        XCTAssertEqual(table.rows[0][0].plainText, "Full Plan")
        XCTAssertEqual(table.rows[0][0].spans.map(\.kind), [.strong])
        XCTAssertEqual(table.rows[0][2].spans.map(\.kind), [.emphasis])
        XCTAssertEqual(table.rows[1][1].spans.map(\.kind), [.code])
        XCTAssertEqual(table.rows[1][2].spans.map(\.kind), [.link("https://example.com")])
        XCTAssertEqual((source as NSString).substring(with: table.range), table.source)
    }

    func testMissingOuterPipesAndRaggedRowsAreAcceptedAndPadded() throws {
        let text = "Name | Owner | State\n--- | :---: | ---:\nAlpha | Eddie\nBeta | Sam | Ready\n"
        let table = try XCTUnwrap(MarkdownTables.blocks(in: text).first)
        XCTAssertFalse(table.hasOuterPipes)
        XCTAssertEqual(table.rows[0].map(\.text), ["Alpha", "Eddie", ""])
        XCTAssertEqual(table.normalizedMarkdown(),
                       "Name | Owner | State\n--- | :---: | ---:\nAlpha | Eddie | \nBeta | Sam | Ready")
    }

    func testUnchangedCellsKeepTheirExactSpacing() throws {
        let text = "|  A  |B|  C |\n| --- | --- | --- |\n| x |  y  |z|"
        let table = try XCTUnwrap(MarkdownTables.blocks(in: text).first)
        XCTAssertEqual(table.markdown(), text)
        XCTAssertEqual(table.replacingCell(row: 1, column: 1, with: "new | value"),
                       "|  A  |B|  C |\n| --- | --- | --- |\n| x |  new \\| value  |z|")
    }

    func testStructuralEditingAndAlignment() throws {
        let table = try XCTUnwrap(MarkdownTables.blocks(in: "| A | B |\n| --- | --- |\n| 1 | 2 |").first)
        XCTAssertEqual(table.insertingRow(at: 1), "| A | B |\n| --- | --- |\n|  |  |\n| 1 | 2 |")
        XCTAssertEqual(table.insertingColumn(at: 1), "| A |  | B |\n| --- | --- | --- |\n| 1 |  | 2 |")
        XCTAssertEqual(table.deletingRow(at: 1), "| A | B |\n| --- | --- |")
        let threeColumns = try XCTUnwrap(MarkdownTables.blocks(in: "| A | B | C |\n| --- | --- | --- |\n| 1 | 2 | 3 |").first)
        XCTAssertEqual(threeColumns.deletingColumn(at: 0), "| B | C |\n| --- | --- |\n| 2 | 3 |")
        XCTAssertEqual(table.settingAlignment(.center, column: 1), "| A | B |\n| --- | :---: |\n| 1 | 2 |")
    }

    func testDeletingAColumnKeepsTheMinimumTwoColumnTable() throws {
        let source = "| A | B |\n| --- | --- |\n| 1 | 2 |"
        let table = try XCTUnwrap(MarkdownTables.blocks(in: source).first)
        XCTAssertEqual(table.deletingColumn(at: 0), source)
    }

    func testFindsSeveralBlocksButNotPipesInProseOrFences() {
        let text = """
        a | pipe in prose

        ```
        | A | B |
        | --- | --- |
        ```

        A | B
        --- | ---
        1 | 2

        | C | D |
        | --- | --- |
        | 3 | 4 |
        """
        XCTAssertEqual(MarkdownTables.blocks(in: text).map(\.header).map { $0.map(\.text) }, [["A", "B"], ["C", "D"]])
    }

    func testInsertTableIsThreeByThreeAndSurroundedByParagraphBreaks() throws {
        let edit = MarkdownTables.insertion(in: "BeforeAfter" as NSString, replacing: NSRange(location: 6, length: 0))
        XCTAssertEqual(edit.replacement, "\n\n| Header 1 | Header 2 | Header 3 |\n| --- | --- | --- |\n|  |  |  |\n|  |  |  |\n\n")
        let inserted = ("BeforeAfter" as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
        let table = try XCTUnwrap(MarkdownTables.blocks(in: inserted).first)
        XCTAssertEqual(table.columnCount, 3)
        XCTAssertEqual(table.rows.count, 2)
        XCTAssertEqual(edit.firstCell, NSRange(location: 10, length: 8))
    }
}

final class MarkdownTablePasteTests: XCTestCase {
    func testClaudeLikeHTMLKeepsBoldItalicAndLinks() throws {
        let html = """
        <table><thead><tr><th>Scenario</th><th>Implication</th></tr></thead>
        <tbody><tr><td><strong>Full Plan</strong></td><td>Commit <em>now</em></td></tr>
        <tr><td>Lean</td><td><a href="https://example.com">Read more</a></td></tr></tbody></table>
        """
        XCTAssertEqual(MarkdownTablePaste.html(html),
                       "| Scenario | Implication |\n| --- | --- |\n| **Full Plan** | Commit *now* |\n| Lean | [Read more](https://example.com) |")
    }

    func testSheetsHTMLCollapsesCellBreaksAndEscapesPipes() throws {
        let html = """
        <table><tbody><tr><td>Owner</td><td>Plan</td></tr><tr><td>Eddie</td>
        <td><div>One | two</div><div>Three</div></td></tr></tbody></table>
        """
        XCTAssertEqual(MarkdownTablePaste.html(html),
                       "| Owner | Plan |\n| --- | --- |\n| Eddie | One \\| two Three |")
    }

    func testTSVAndQuotedCSVBecomeTables() {
        XCTAssertEqual(MarkdownTablePaste.delimited("Name\tPlan\nEddie\tOne | two"),
                       "| Name | Plan |\n| --- | --- |\n| Eddie | One \\| two |")
        XCTAssertEqual(MarkdownTablePaste.delimited("Name,Plan\nEddie,\"One, then two\""),
                       "| Name | Plan |\n| --- | --- |\n| Eddie | One, then two |")
        XCTAssertNil(MarkdownTablePaste.delimited("one column\nsecond line"))
    }

    func testPlainMarkdownTableIsLeftAlone() {
        let markdown = "| A | B |\n| --- | --- |\n| 1 | 2 |"
        XCTAssertTrue(MarkdownTablePaste.isMarkdownTable(markdown))
        XCTAssertNil(MarkdownTablePaste.delimited(markdown))
    }
}
