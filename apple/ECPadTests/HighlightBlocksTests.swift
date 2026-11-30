import AppKit
import XCTest

/// Highlights of charts and tables, the project's editable Highlights page, Add to…, Copy, Open
/// Link and the selection over a wide table (2026-11-12; Eddie: "have the page be editable as
/// well. also make sure that i am able to actually highlight a chart or table", "i should be able
/// to highlight the whole chart and move it to a highlights doc or another doc"). Pure rules
/// first, then the model on temp libraries, then offscreen snapshots (read them).
@MainActor
final class HighlightBlocksTests: XCTestCase {
    private var roots: [URL] = []
    private var windows: [NSWindow] = []
    private let day = Date(timeIntervalSince1970: 1_794_400_000)
    private var savedAutoSave: Any?

    override func setUp() {
        super.setUp()
        savedAutoSave = UserDefaults.standard.object(forKey: HighlightNotesController.autoSaveKey)
        UserDefaults.standard.removeObject(forKey: HighlightNotesController.autoSaveKey)
    }

    override func tearDown() {
        for window in windows { window.close() }
        windows = []
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots = []
        if let savedAutoSave { UserDefaults.standard.set(savedAutoSave, forKey: HighlightNotesController.autoSaveKey) }
        else { UserDefaults.standard.removeObject(forKey: HighlightNotesController.autoSaveKey) }
        UserDefaults.standard.removeObject(forKey: AppModel.addToLastKey)
        super.tearDown()
    }

    nonisolated static let note = """
    # Olto margin at $3,495 vs $3,995

    Margin holds at the new price, very comfortably.

    ## By price

    | Price | Margin | Attach |
    | --- | --- | --- |
    | 3,495 | 31% | 22% |
    | 3,995 | 38% | 40% |
    | 4,195 | 41% | 44% |

    ![Margin by price](charts/margin.png)

    Wrap attach rate rises to forty percent.
    """ + "\n"

    private func range(_ words: String, in text: String = HighlightBlocksTests.note) -> NSRange { (text as NSString).range(of: words) }

    // MARK: Pieces (pure)

    func testASelectionIsCutIntoProseTableRowsAndPicturesInOrder() {
        let text = Self.note
        let start = range("very comfortably").location
        let end = NSMaxRange(range("Wrap attach rate"))
        let pieces = SelectionPieces.pieces(NSRange(location: start, length: end - start), in: text)
        XCTAssertEqual(pieces.map(\.kind), [.prose, .table, .picture, .prose])
        XCTAssertEqual(SelectionPieces.markdown(pieces[0], in: text), "> very comfortably.\n\n## By price",
                       "part of a paragraph as a quote, a whole heading with its #")
        XCTAssertTrue(pieces[1].wholeTable)
        XCTAssertEqual(SelectionPieces.markdown(pieces[1], in: text),
                       "| Price | Margin | Attach |\n| --- | --- | --- |\n| 3,495 | 31% | 22% |\n| 3,995 | 38% | 40% |\n| 4,195 | 41% | 44% |")
        XCTAssertEqual(SelectionPieces.markdown(pieces[2], in: text, destination: { "Claude Code/" + $0 }),
                       "![Margin by price](<Claude Code/charts/margin.png>)")
        XCTAssertEqual(SelectionPieces.markdown(pieces[3], in: text), "> Wrap attach rate")

        // Rows: a selection inside the table takes whole rows with the header; all rows is the whole table.
        let rows = SelectionPieces.pieces(NSRange(location: range("31%").location, length: NSMaxRange(range("38%")) - range("31%").location), in: text)
        XCTAssertEqual(rows.count, 1)
        XCTAssertFalse(rows[0].wholeTable)
        XCTAssertEqual(SelectionPieces.markdown(rows[0], in: text),
                       "| Price | Margin | Attach |\n| --- | --- | --- |\n| 3,495 | 31% | 22% |\n| 3,995 | 38% | 40% |")
        XCTAssertEqual(rows[0].range, NSRange(location: range("| 3,495").location, length: NSMaxRange(range("40% |")) - range("| 3,495").location))
        // A caret in the table or on the picture: the whole block; in prose: nothing.
        XCTAssertEqual(SelectionPieces.pieces(NSRange(location: range("38%").location, length: 0), in: text).first?.wholeTable, true)
        XCTAssertEqual(SelectionPieces.pieces(NSRange(location: range("![Margin").location + 3, length: 0), in: text).first?.kind, .picture)
        XCTAssertTrue(SelectionPieces.pieces(NSRange(location: range("holds").location, length: 0), in: text).isEmpty)
        XCTAssertEqual(SelectionPieces.markdown(range("Margin holds at the new price, very comfortably."), in: text),
                       "Margin holds at the new price, very comfortably.", "a whole paragraph as written")
    }

    /// One highlight per piece, in order; each anchor finds its block again after edits before it.
    func testHighlightingAMixedSelectionMakesOneHighlightPerBlockAndTheyFollowEdits() throws {
        let text = Self.note
        let start = range("very comfortably").location
        let end = NSMaxRange(range("![Margin by price](charts/margin.png)"))
        let markings = NoteHighlights.mark(NSRange(location: start, length: end - start), in: text, path: "Projects/P/Claude Code/olto.md",
                                           existing: [], packageID: "note-a", now: day)
        XCTAssertEqual(markings.map { HighlightContent($0.highlight.quote) }, [
            .prose("very comfortably. By price"),
            .table("| Price | Margin | Attach |\n| --- | --- | --- |\n| 3,495 | 31% | 22% |\n| 3,995 | 38% | 40% |\n| 4,195 | 41% | 44% |"),
            .picture(NoteImages.Line(alt: "Margin by price", source: "charts/margin.png")),
        ])
        XCTAssertEqual(Set(markings.map(\.highlight.id)).count, 3, "each its own id")
        let edited = text.replacingOccurrences(of: "# Olto margin at $3,495 vs $3,995\n", with: "# Olto margin at $3,495 vs $3,995\n\nA new opening paragraph.\n")
        for marking in markings {
            let found = try XCTUnwrap(NoteHighlights.resolve(marking.highlight, in: edited))
            XCTAssertEqual((edited as NSString).substring(with: found), (text as NSString).substring(with: marking.range))
        }
        // Partial rows: the anchor is the rows' lines; a row edited inside keeps it, re-quoted with the header.
        let rows = try XCTUnwrap(NoteHighlights.mark(range("31%"), in: text, path: "n.md", existing: [], packageID: "note-a", now: day).first)
        XCTAssertEqual(rows.highlight.quote, "| Price | Margin | Attach |\n| --- | --- | --- |\n| 3,495 | 31% | 22% |")
        let rowEdited = text.replacingOccurrences(of: "| 3,495 | 31% | 22% |", with: "| 3,495 | 32% | 22% |")
        let moved = try XCTUnwrap(NoteHighlights.resolve(rows.highlight, in: rowEdited))
        XCTAssertEqual(NoteHighlights.reanchored([(rows.highlight, moved)], in: rowEdited, path: "n.md").first?.quote,
                       "| Price | Margin | Attach |\n| --- | --- | --- |\n| 3,495 | 32% | 22% |")
        // What the AI Doc reads of a picture: its title and file name, never the picture.
        XCTAssertEqual(HighlightContent("![Margin by price](charts/margin.png)").promptText, "[image: Margin by price, margin.png]")
    }

    // MARK: The Highlights page (pure)

    func testThePagesBlocksHeadingsAndPlanKeepEveryByteTheOwnerTyped() {
        let page = "Projects/P/Highlights.md", source = "Projects/P/Claude Code/olto.md"
        var picture = Highlight(id: "p1", packageID: "note-a", notePath: source, documentTitle: nil, page: 0, paragraphLabel: "¶5",
                                paragraphID: nil, quote: "![Margin by price](charts/margin.png)", created: day)
        picture.anchor = BookTextAnchor(spine: 0, start: 0, end: 0, quote: "![Margin by price](charts/margin.png)", prefix: "", suffix: "")
        let date = BookNoteExport.defaultDate(day)
        XCTAssertEqual(ProjectHighlightsPage.block(picture, itemTitle: "Olto", target: source, page: page),
                       "> [!excerpt]\n> ![Margin by price](<Claude Code/charts/margin.png>)\n>\n> From [Olto · ¶5 · \(date)](<Claude Code/olto.md#:~:text=Margin%20by%20price>)\n",
                       "an excerpt box: the picture resolves from the page; the link opens the note at its words")
        let rows = Highlight(id: "t1", packageID: "note-a", notePath: source, documentTitle: nil, page: 0, paragraphLabel: "¶4",
                             paragraphID: nil, quote: "| Price | Margin |\n| --- | --- |\n| 3,495 | 31% |", created: day)
        XCTAssertEqual(ProjectHighlightsPage.block(rows, itemTitle: "Olto", target: source, page: page),
                       "> [!excerpt]\n> | Price | Margin |\n> | --- | --- |\n> | 3,495 | 31% |\n>\n> From [Olto · ¶4 · \(date)](<Claude Code/olto.md#:~:text=Price%20Margin%203%2C495%2031%25>)\n")
        let prose = Highlight(id: "q1", packageID: "note-b", notePath: "Work/kickoff.md", documentTitle: nil, page: 0, paragraphLabel: "¶2",
                              paragraphID: nil, quote: "The buyer set the terms", created: day)
        let proseBlock = ProjectHighlightsPage.block(prose, itemTitle: "Kickoff", target: "Work/kickoff.md", page: page)
        XCTAssertEqual(proseBlock, "> [!excerpt]\n> The buyer set the terms\n>\n> From [Kickoff · ¶2 · \(date)](../../Work/kickoff.md#:~:text=The%20buyer%20set%20the%20terms)\n")

        // First blocks: a heading per item at the end; later ones under their item's heading.
        let base = ProjectHighlightsPage.initial(name: "P")
        let first = ProjectHighlightsPage.plan(text: base, page: page, entries: [
            .init(key: "k1", target: source, title: "Olto", block: ProjectHighlightsPage.block(picture, itemTitle: "Olto", target: source, page: page)),
            .init(key: "k2", target: "Work/kickoff.md", title: "Kickoff", block: proseBlock),
        ], consumed: [])
        let one = NoteOutline.applying(first.edits, to: base)
        XCTAssertEqual(one, base + "\n## Olto\n\n" + ProjectHighlightsPage.block(picture, itemTitle: "Olto", target: source, page: page)
                       + "\n## Kickoff\n\n" + proseBlock)
        // The owner types a line under Olto's block; a new Olto block goes after it, before Kickoff.
        let typed = one.replacingOccurrences(of: "\n## Kickoff", with: "\nThis chart is the whole argument.\n\n## Kickoff")
        let rowsBlock = ProjectHighlightsPage.block(rows, itemTitle: "Olto", target: source, page: page)
        let second = ProjectHighlightsPage.plan(text: typed, page: page, entries: [
            .init(key: "k3", target: source, title: "Olto", block: rowsBlock),
            .init(key: "k1", target: source, title: "Olto", block: "written before"),
            .init(key: "k2b", target: "Work/kickoff.md", title: "Kickoff", block: proseBlock),
        ], consumed: ["k1"])
        XCTAssertEqual(second.written.map(\.key), ["k3"])
        XCTAssertEqual(second.found.map(\.key), ["k2b"], "a block already there is recorded, not written again")
        let two = NoteOutline.applying(second.edits, to: typed)
        XCTAssertEqual(two, typed.replacingOccurrences(of: "This chart is the whole argument.\n\n## Kickoff",
                                                       with: "This chart is the whole argument.\n\n" + rowsBlock + "\n## Kickoff"))
        XCTAssertTrue(two.contains("This chart is the whole argument."), "the owner's words stay, byte for byte")
        // What the AI Doc reads of the page: the owner's words, not the passages again.
        XCTAssertEqual(ProjectHighlightsPage.ownersText(two), "This chart is the whole argument.")
        XCTAssertTrue(ProjectHighlightsPage.isPagePath(page))
        XCTAssertFalse(ProjectHighlightsPage.isPagePath("Projects/P/Claude Code/Highlights.md"))
        XCTAssertFalse(ProjectHighlightsPage.isPagePath("Highlights/Highlights.md"))
        XCTAssertTrue(ProjectClaudeFile.isReserved("Highlights.md"), "never a project file item")
    }

    // MARK: Add to… and Copy (pure)

    func testAddToWritesProperMarkdownWithPathsForTheDestination() throws {
        let text = Self.note, source = "Projects/P/Claude Code/olto.md"
        let date = BookNoteExport.defaultDate(day)
        func add(_ selection: NSRange, to destination: String) throws -> String {
            try XCTUnwrap(AppModel.addition(source: source, sourceTitle: "Olto", text: text, selection: selection, destination: destination, date: day))
        }
        XCTAssertEqual(try add(range("31%"), to: "Projects/P/My Doc.md"),
                       "> [!excerpt]\n> | Price | Margin | Attach |\n> | --- | --- | --- |\n> | 3,495 | 31% | 22% |\n>\n> From [Olto · ¶4 · \(date)](<Claude Code/olto.md#:~:text=3%2C495%2031%25%2022%25>)\n",
                       "rows (the model can cut them) with their header, in a box")
        let table = range("| Price | Margin | Attach |\n| --- | --- | --- |\n| 3,495 | 31% | 22% |\n| 3,995 | 38% | 40% |\n| 4,195 | 41% | 44% |")
        XCTAssertEqual(try add(table, to: "Work/plan.md"),
                       "> [!excerpt]\n> | Price | Margin | Attach |\n> | --- | --- | --- |\n> | 3,495 | 31% | 22% |\n> | 3,995 | 38% | 40% |\n> | 4,195 | 41% | 44% |\n>\n"
                       + "> From [Olto · ¶4 · \(date)](<../Projects/P/Claude Code/olto.md#:~:text=Price%20Margin%20Attach%203%2C495%2031%25%2022%25%203%2C995%2038%25>)\n",
                       "the whole table, every row behind `> ` (it renders as a table in the box)")
        XCTAssertEqual(try add(range("![Margin by price](charts/margin.png)"), to: "Work/plan.md"),
                       "> [!excerpt]\n> ![Margin by price](<../Projects/P/Claude Code/charts/margin.png>)\n>\n> From [Olto · ¶5 · \(date)](<../Projects/P/Claude Code/olto.md#:~:text=Margin%20by%20price>)\n",
                       "a picture's path rewritten to resolve from the destination (outside the project: a relative path into it)")
        let mixed = NSRange(location: range("holds at").location, length: NSMaxRange(range("| --- | --- | --- |\n| 3,495")) - range("holds at").location)
        XCTAssertEqual(try add(mixed, to: "Work/plan.md"),
                       "> [!excerpt]\n> holds at the new price, very comfortably.\n>\n> **By price**\n>\n> | Price | Margin | Attach |\n> | --- | --- | --- |\n> | 3,495 | 31% | 22% |\n>\n"
                       + "> From [Olto · ¶2 · \(date)](<../Projects/P/Claude Code/olto.md#:~:text=holds%20at%20the%20new%20price%20very%20comfortably%20By>)\n",
                       "part of a paragraph as prose, a heading bold, then the table: one box, in document order")
    }

    func testCopyOfATableOrPictureIsMarkdownAndPasteRewritesThePicturePath() throws {
        let editor = EditorController()
        hosted(editor)
        editor.imageFolder = URL(fileURLWithPath: "/lib/Projects/P/Claude Code")
        editor.load(Self.note, editable: true)
        // The editor holds a table as one block: a selection into it takes it whole.
        editor.selection = NSRange(location: range("Margin holds").location, length: NSMaxRange(range("38%")) - range("Margin holds").location)
        XCTAssertEqual(editor.copiedMarkdown(), "Margin holds at the new price, very comfortably.\n\n## By price\n\n"
                       + "| Price | Margin | Attach |\n| --- | --- | --- |\n| 3,495 | 31% | 22% |\n| 3,995 | 38% | 40% |\n| 4,195 | 41% | 44% |")
        editor.selection = range("Margin holds")
        XCTAssertNil(editor.copiedMarkdown(), "prose alone: the text view's own copy")
        let view = try XCTUnwrap(editor.textView as? EditorTextView)
        // A private pasteboard: the system clipboard is the owner's, and this copy used to replace
        // whatever he had on it every time the suite ran.
        let board = NSPasteboard(name: NSPasteboard.Name("ecpad-tests-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        view.clipboard = board
        let systemClipboard = NSPasteboard.general.changeCount
        editor.selection = range("![Margin by price](charts/margin.png)")
        view.copy(nil)
        XCTAssertEqual(board.string(forType: .string), "![Margin by price](charts/margin.png)")
        XCTAssertEqual(board.string(forType: NSPasteboard.PasteboardType(EditorController.sourceFolderType)), "/lib/Projects/P/Claude Code")
        XCTAssertEqual(NSPasteboard.general.changeCount, systemClipboard, "the copy stays off the system clipboard")
        let other = EditorController()
        hosted(other)
        other.imageFolder = URL(fileURLWithPath: "/lib/Work")
        XCTAssertEqual(other.pastedMarkdown("Look:\n![Margin by price](charts/margin.png)", from: "/lib/Projects/P/Claude Code"),
                       "Look:\n![Margin by price](<../Projects/P/Claude Code/charts/margin.png>)")
        XCTAssertNil(other.pastedMarkdown("No pictures.", from: "/lib/Projects/P/Claude Code"))
        XCTAssertEqual(NoteLinks.destination(at: 3, in: "a [b](c.md#:~:text=x) d" as NSString), "c.md#:~:text=x")
        XCTAssertEqual(NoteLinks.resolve("../../Work/kickoff.md", from: "Projects/P/Highlights.md"), "Work/kickoff.md")
        XCTAssertEqual(TextFragment.split("<Claude Code/olto.md#:~:text=Margin%20by%20price>").words, "Margin by price")
    }

    // MARK: Geometry

    /// A table drawn wider than the text column: the selection's and a highlight's rows span the
    /// grid's full drawn width, never the column's strip.
    func testATablesRowsAreFilledAcrossTheGridsWholeWidth() throws {
        let editor = EditorController()
        hosted(editor, width: 1280)
        editor.load(Self.wide, editable: true)
        let manager = try XCTUnwrap(editor.markdownLayout)
        let container = try XCTUnwrap(manager.textContainers.first)
        manager.ensureLayout(for: container)
        let table = try XCTUnwrap(manager.tableRange(at: range("| Region", in: Self.wide).location))
        let block = try XCTUnwrap(editor.storage.attribute(.mdTable, at: table.location, effectiveRange: nil) as? TableBlock)
        let grid = try XCTUnwrap(manager.tableRect(for: table, block: block))
        XCTAssertGreaterThan(grid.width, container.size.width, "the fixture's table is wider than the column")
        let rows = manager.tableRowRects(for: table)
        XCTAssertEqual(rows.count, block.rowHeights.count, "every row, the header first")
        for row in rows {
            XCTAssertEqual(row.minX, grid.minX, accuracy: 0.5)
            XCTAssertEqual(row.width, grid.width, accuracy: 0.5)
        }
        XCTAssertEqual(rows.first?.minY ?? 0, grid.minY, accuracy: 0.5)
        let oneRow = manager.tableRowRects(for: range("| South", in: Self.wide))
        XCTAssertEqual(oneRow.count, 1)
        XCTAssertEqual(oneRow.first?.width ?? 0, grid.width, accuracy: 0.5)
        XCTAssertEqual(oneRow.first?.minY ?? 0, rows[2].minY, accuracy: 0.5, "the South row itself (header, North, South)")
        // A caret in it highlights the whole table (the simplest way to take all of it).
        editor.selection = NSRange(location: range("South", in: Self.wide).location, length: 0)
        XCTAssertTrue(editor.caretInBlock)
    }

    nonisolated static let wide = """
    # Regions

    The table below is wider than the column, as a long one from Claude Code is.

    | Region | Units in the first quarter | Units in the second quarter | Margin before the change | Margin after the change | Attach rate |
    | --- | --- | --- | --- | --- | --- |
    | North | 1,200 | 1,450 | 31 percent | 38 percent | 22 percent |
    | South | 900 | 1,020 | 29 percent | 36 percent | 25 percent |
    | West | 1,600 | 1,710 | 33 percent | 39 percent | 41 percent |

    A paragraph after the table closes the section.
    """ + "\n"

    // MARK: Through the model

    /// The project's page: made on the first highlight on one of its items, a heading per item, the
    /// next one under it, the owner's words kept, a removed highlight's block taken out while
    /// untouched, never in the library or Claude's reading but for the AI Doc's view of his words;
    /// Add to… My Doc as one undo step; a link on the page opens the note at the passage.
    func testTheProjectsHighlightsPageIsAnEditableDocumentKeptByEcPad() async throws {
        let (root, model) = try await fixture()
        let page = "Projects/P/Highlights.md", source = "Projects/P/Claude Code/olto.md"
        let item = try XCTUnwrap(model.projectItems("Projects/P").first { $0.target == source })
        model.openProjectItem(item)
        try await until { model.openSheet?.path == source && model.editor.text == Self.note }
        // The whole table, from a caret in it.
        model.editor.selection = NSRange(location: range("38%").location, length: 0)
        XCTAssertEqual(model.selectionHighlightAction, .highlight)
        model.highlightSelection()
        await model.highlights.waitForWrites()
        let tableID = try XCTUnwrap(model.highlights.items.first?.id)
        XCTAssertEqual(model.editor.noteHighlights[tableID], range("| Price | Margin | Attach |\n| --- | --- | --- |\n| 3,495 | 31% | 22% |\n| 3,995 | 38% | 40% |\n| 4,195 | 41% | 44% |"))
        var text = try read(root, page)
        XCTAssertTrue(text.hasPrefix("# P · Highlights\n\n## Olto margin at $3,495 vs $3,995\n\n> [!excerpt]\n> | Price | Margin | Attach |\n"), text)
        XCTAssertTrue(text.contains(">\n> From [Olto margin at $3,495 vs $3,995 · ¶4 · "), text)
        XCTAssertTrue(text.contains("> [!excerpt]\n> | Price | Margin | Attach |\n> | --- | --- | --- |\n"), text)
        XCTAssertNil(model.snapshot.sheets.first { $0.path == page }, "not a library note: not listed, searched or indexed")
        XCTAssertTrue(model.isExcludedFromAI(page))
        XCTAssertFalse(model.projectItems("Projects/P").contains { $0.target == page }, "never a project item")
        XCTAssertEqual(try read(root, source), Self.note, "the source never changes")

        // The picture: under the same heading.
        model.editor.selection = range("![Margin by price](charts/margin.png)")
        model.highlightSelection()
        await model.highlights.waitForWrites()
        text = try read(root, page)
        XCTAssertEqual(text.components(separatedBy: "## Olto margin").count, 2, "one heading per item")
        XCTAssertTrue(text.contains("> From [Olto margin at $3,495 vs $3,995 · ¶5 · "))
        XCTAssertTrue(text.contains("> [!excerpt]\n> ![Margin by price](<Claude Code/charts/margin.png>)\n"))

        // The page opens in the editor; he types; a third highlight goes after his words; removing
        // the picture takes its block out and leaves his words.
        model.openProjectHighlightsPage("Projects/P")
        try await until { model.openSheet?.path == page }
        XCTAssertTrue(model.isProjectHighlightsPageOpen)
        let end = (model.editor.text as NSString).length
        model.editor.replace(NSRange(location: end, length: 0), with: "\nThe chart is the argument.\n", selecting: NSRange(location: end, length: 0))
        model.flushSave()
        let input = try XCTUnwrap(model.projectSynthesisInput("Projects/P"))
        XCTAssertEqual(input.highlightNotes, "The chart is the argument.", "the AI Doc reads his words, not the passages twice")
        XCTAssertEqual(input.highlights.count, 2)
        XCTAssertTrue(input.highlights.contains { $0.quote == "[image: Margin by price, margin.png]" })
        let picture = try XCTUnwrap(model.highlights.items.first { $0.quote.hasPrefix("![") })
        model.removeHighlight(picture)
        await model.highlights.waitForWrites()
        try await until { !model.editor.text.contains("![Margin by price]") }
        model.flushSave()
        text = try read(root, page)
        XCTAssertFalse(text.contains("![Margin by price]"))
        XCTAssertTrue(text.contains("The chart is the argument."))

        // A link on the page opens the note at the passage, the highlight drawn.
        let link = try XCTUnwrap((text as NSString).range(of: "](<Claude Code/olto.md#").location)
        model.editor.selection = NSRange(location: link + 3, length: 0)
        XCTAssertNotNil(model.linkAtSelection)
        model.openLinkAtSelection()
        try await until { model.openSheet?.path == source }
        XCTAssertNotNil(model.editor.noteHighlights[tableID])

        // Add to… My Doc: proper Markdown at its end, one undo step when open, the source untouched.
        model.editor.selection = NSRange(location: range("31%").location, length: 0)
        model.beginAddTo()
        let request = try XCTUnwrap(model.addToRequest)
        XCTAssertEqual(request.destinations.map(\.title), ["Highlights", "My Doc", "New Note"])
        model.addSelection(request, to: request.destinations[1])
        XCTAssertNil(model.addToRequest)
        let myDoc = try read(root, "Projects/P/My Doc.md")
        let wholeTable = range("| Price | Margin | Attach |\n| --- | --- | --- |\n| 3,495 | 31% | 22% |\n| 3,995 | 38% | 40% |\n| 4,195 | 41% | 44% |")
        let fragment = TextFragment.make(TextFragment.words((Self.note as NSString).substring(with: wholeTable)))
        XCTAssertTrue(myDoc.hasPrefix("# P\n\nMy view.\n\n> [!excerpt]\n> | Price | Margin | Attach |\n"), myDoc)
        XCTAssertTrue(myDoc.hasSuffix("> | 4,195 | 41% | 44% |\n>\n> From [Olto margin at $3,495 vs $3,995 · ¶4 · \(BookNoteExport.defaultDate(Date()))](<Claude Code/olto.md#\(fragment)>)\n"),
                      "the whole table in a box, after his text")
        XCTAssertEqual(try read(root, source), Self.note)
        XCTAssertEqual(UserDefaults.standard.string(forKey: AppModel.addToLastKey), "Projects/P/My Doc.md")
        model.openProjectMyDoc("Projects/P")
        try await until { model.openSheet?.path == "Projects/P/My Doc.md" }
        let before = model.editor.text
        model.openNote(source)
        try await until { model.openSheet?.path == source }
        model.editor.selection = range("Wrap attach rate")
        model.beginAddTo()
        let again = try XCTUnwrap(model.addToRequest)
        XCTAssertEqual(again.destinations.map(\.title), ["Highlights", "My Doc", "New Note"], "My Doc is also the last one: listed once")
        model.openProjectMyDoc("Projects/P")
        try await until { model.openSheet?.path == "Projects/P/My Doc.md" }
        model.addSelection(again, toNote: "Projects/P/My Doc.md")
        XCTAssertTrue(model.editor.text.hasSuffix("> [!excerpt]\n> Wrap attach rate\n>\n> From [Olto margin at $3,495 vs $3,995 · ¶6 · \(BookNoteExport.defaultDate(Date()))](<Claude Code/olto.md#:~:text=Wrap%20attach%20rate>)\n"), model.editor.text)
        model.undoManager?.undo()
        XCTAssertEqual(model.editor.text, before, "one undo step")
    }

    /// A project that had highlights before this build gets its page once, from what its items have.
    func testAProjectsEarlierHighlightsFillItsPageOnceOnFirstOpen() async throws {
        let (root, model) = try await fixture()
        let source = "Projects/P/Claude Code/olto.md"
        let old = Highlight(id: "old1", packageID: "pkg-old", notePath: source, documentTitle: nil, page: 0, paragraphLabel: "¶2",
                            paragraphID: nil, quote: "Margin holds at the new price", created: day)
        try HighlightStore.write(HighlightFile(packageID: "pkg-old", highlights: [old]), replacing: nil, in: HighlightStore.root(in: root))
        model.highlights.reload()
        await model.highlights.waitForReload()
        XCTAssertNil(model.projectHighlightsPage("Projects/P"))
        model.openProject("Projects/P")
        let text = try read(root, "Projects/P/Highlights.md")
        XCTAssertTrue(text.contains("> [!excerpt]\n> Margin holds at the new price\n>\n> From [Olto margin at $3,495 vs $3,995 · ¶2 · "), text)
        try Data("# P · Highlights\n\nMine only.\n".utf8).write(to: root.appendingPathComponent("Projects/P/Highlights.md"))
        await model.refresh()
        model.openProject("Projects/P")
        XCTAssertEqual(try read(root, "Projects/P/Highlights.md"), "# P · Highlights\n\nMine only.\n", "once: a deleted block stays deleted")
    }

    // MARK: Snapshots (read them)

    func testSnapshotsOfAWideTableSelectedAndHighlightedAndAHighlightedChart() throws {
        let folder = try tempRoot().appendingPathComponent("Notes")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("charts"), withIntermediateDirectories: true)
        try TestImage.data(width: 800, height: 450).write(to: folder.appendingPathComponent("charts/margin.png"))
        let wide = Self.wide
        let selection = NSRange(location: range("The table below", in: wide).location,
                                length: NSMaxRange(range("closes the section", in: wide)) - range("The table below", in: wide).location)
        let table = try XCTUnwrap(MarkdownTables.blocks(in: wide).first).range
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            let selected = try XCTUnwrap(EditorSnapshotTests.render(wide, dark: dark, size: NSSize(width: 1280, height: 640)) { editor in
                editor.selection = selection
            })
            _ = try EditorSnapshotTests.write(selected, name: "wide-table-selected-\(mode)")
            let highlighted = try XCTUnwrap(EditorSnapshotTests.render(wide, dark: dark, size: NSSize(width: 1280, height: 640)) { editor in
                editor.setNoteHighlights(["t": table])
            })
            _ = try EditorSnapshotTests.write(highlighted, name: "wide-table-highlighted-\(mode)")
            let chart = try XCTUnwrap(EditorSnapshotTests.render(Self.note, dark: dark, size: NSSize(width: 900, height: 1100), imageFolder: folder) { editor in
                editor.setNoteHighlights(["c": self.range("![Margin by price](charts/margin.png)"),
                                          "t": self.range("| 3,995 | 38% | 40% |"), "p": self.range("very comfortably.")])
            })
            _ = try EditorSnapshotTests.write(chart, name: "highlighted-chart-and-row-\(mode)")
        }
    }

    // MARK: Helpers

    private func tempRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ecpad-highlight-blocks-\(UUID().uuidString)", isDirectory: true)
        roots.append(root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @discardableResult
    private func hosted(_ editor: EditorController, width: CGFloat = 800) -> NSWindow {
        let scroll = editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        windows.append(window)
        return window
    }

    private func fixture() async throws -> (URL, AppModel) {
        let root = try tempRoot()
        let support = root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-support")
        roots.append(support)
        let files = [
            ProjectFile.path(folder: "Projects/P"): ProjectFile.initial(name: "P"),
            "Projects/P/Claude Code/olto.md": Self.note,
            "Projects/P/My Doc.md": "# P\n\nMy view.\n",
            "Work/plan.md": "# Plan\n",
        ]
        for (path, text) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let model = AppModel(lock: AppLock(enabled: false),
                             connectionURL: { _ in support.appendingPathComponent("connections.json") },
                             pinsURL: { _ in support.appendingPathComponent("pins.json") },
                             journalURL: { _ in support.appendingPathComponent("journal.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel(); model.highlightNotes.cancelRetries() }
        let window = hosted(model.editor)
        model.undoManager = window.contentView.flatMap { ($0 as? NSScrollView)?.documentView?.undoManager }
        await model.openLibrary(root, persist: false)
        try await until { model.projectItems("Projects/P").contains { $0.target == "Projects/P/Claude Code/olto.md" && $0.state == .live } }
        return (root, model)
    }

    private func read(_ root: URL, _ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for model state", file: file, line: line)
    }
}
