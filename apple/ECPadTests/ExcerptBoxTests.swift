import AppKit
import XCTest

/// One Highlight and the excerpt box (2026-11-12; Eddie, after the toolbar's Highlight wrapped a
/// heading, a paragraph and a table in `==…==`: "the highlight fucked up the formatting. i still
/// want on right click the ability to add it to a note and then it shows up on a new note in like
/// a block box to show that it is a copy from another document"). The toolbar's Highlight is the
/// stored one; Add to… writes an excerpt box (plain Markdown, a blockquote with an
/// `[!excerpt]` source line) that the editor draws as one panel with a table and a picture inside.
/// Temp libraries; offscreen snapshots (read them).
@MainActor
final class ExcerptBoxTests: XCTestCase {
    private var roots: [URL] = []
    private var windows: [NSWindow] = []
    private let day = Date(timeIntervalSince1970: 1_794_400_000)

    override func tearDown() {
        for window in windows { window.close() }
        windows = []
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots = []
        UserDefaults.standard.removeObject(forKey: AppModel.addToLastKey)
        super.tearDown()
    }

    /// His note, as Claude Code wrote it (build 144's toolbar Highlight broke exactly this).
    nonisolated static let olto = """
    # Olto margin at $3,495 vs $3,995

    ## The numbers per unit

    Margin holds at the new price, very comfortably.

    | | $3,495 | $3,995 |
    |---|---:|---:|
    | Margin | 31% | 38% |
    | Attach | 22% | 40% |

    ![Margin by price](charts/margin.png)

    Wrap attach rate rises to forty percent.
    """ + "\n"

    private func range(_ words: String, in text: String = ExcerptBoxTests.olto) -> NSRange { (text as NSString).range(of: words) }

    // MARK: F. One Highlight

    /// His case: a heading, a paragraph and a table selected, the toolbar's Highlight pressed: the
    /// file is byte for byte as it was, the table still parses, the store has the highlights.
    func testTheToolbarsHighlightNeverWritesIntoTheNote() async throws {
        let (root, model) = try await fixture()
        let path = "Projects/P/Claude Code/olto.md"
        model.openNote(path)
        try await until { model.openSheet?.path == path && model.editor.text == Self.olto }
        let start = range("## The numbers per unit").location
        let view = try XCTUnwrap(model.editor.textView)
        view.window?.makeFirstResponder(view)
        model.editor.selection = NSRange(location: start, length: NSMaxRange(range("| Attach | 22% | 40% |")) - start)
        model.editor.selectionBar.perform(.highlight)
        await model.highlights.waitForWrites()
        model.flushSave()
        let file = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        XCTAssertEqual(Data(file.utf8), Data(Self.olto.utf8), "the note's bytes are untouched")
        XCTAssertFalse(file.contains("=="))
        XCTAssertEqual(MarkdownTables.blocks(in: file).count, 1, "the table is still a table")
        let quotes = model.highlights.items.filter { $0.notePath == path }.map { HighlightContent($0.quote) }
        XCTAssertEqual(quotes.count, 2, "the heading and paragraph, and the table")
        XCTAssertTrue(quotes.contains(.table("| | $3,495 | $3,995 |\n|---|---:|---:|\n| Margin | 31% | 38% |\n| Attach | 22% | 40% |")))
        // Inside one now: the toolbar's button is Remove Highlight.
        model.editor.selection = range("very comfortably")
        XCTAssertTrue(model.editor.canRunSelectionCommand(.removeHighlight))
        XCTAssertTrue(SelectionBarState(text: model.editor.storage.nsString, selection: model.editor.selection,
                                        highlighted: model.editor.canRunSelectionCommand(.removeHighlight)).highlighted)
        model.editor.selectionBar.perform(.highlight)
        XCTAssertFalse(model.highlights.items.contains { $0.quote.contains("very comfortably") }, "removed")
        // `==` typed by hand still renders as before.
        let editor = EditorController()
        hosted(editor)
        editor.load("A ==marked== word.", editable: true)
        XCTAssertNotNil(editor.storage.attribute(.mdHighlight, at: 6, effectiveRange: nil), "drawn as a highlight, never written")
    }

    // MARK: G. The box's Markdown (pure)

    func testTheBoxIsPlainMarkdownForProseATableAPictureAndAMix() throws {
        let source = "Projects/P/Claude Code/olto.md", date = BookNoteExport.defaultDate(day)
        func add(_ selection: NSRange, to destination: String = "Work/plan.md") throws -> String {
            try XCTUnwrap(AppModel.addition(source: source, sourceTitle: "Olto", text: Self.olto, selection: selection,
                                            destination: destination, date: day))
        }
        let from = ">\n> From [Olto · "
        XCTAssertEqual(try add(range("Margin holds at the new price, very comfortably.")),
                       "> [!excerpt]\n> Margin holds at the new price, very comfortably.\n"
                       + from + "¶3 · \(date)](<../Projects/P/Claude Code/olto.md#:~:text=Margin%20holds%20at%20the%20new%20price%20very%20comfortably>)\n")
        XCTAssertEqual(try add(NSRange(location: range("| | $3,495").location, length: 0)),
                       "> [!excerpt]\n> | | $3,495 | $3,995 |\n> |---|---:|---:|\n> | Margin | 31% | 38% |\n> | Attach | 22% | 40% |\n"
                       + from + "¶4 · \(date)](<../Projects/P/Claude Code/olto.md#:~:text=%243%2C495%20%243%2C995%20Margin%2031%25%2038%25%20Attach%2022%25%2040%25>)\n",
                       "a caret in the table: the whole table")
        XCTAssertEqual(try add(range("![Margin by price](charts/margin.png)"), to: "Projects/P/Highlights.md"),
                       "> [!excerpt]\n> ![Margin by price](<Claude Code/charts/margin.png>)\n"
                       + from + "¶5 · \(date)](<Claude Code/olto.md#:~:text=Margin%20by%20price>)\n")
        let mixed = NSRange(location: range("## The numbers").location, length: NSMaxRange(range("![Margin by price](charts/margin.png)")) - range("## The numbers").location)
        let box = try add(mixed)
        XCTAssertTrue(box.hasPrefix("> [!excerpt]\n> **The numbers per unit**\n>\n> Margin holds at the new price, very comfortably.\n>\n"
                                    + "> | | $3,495 | $3,995 |\n> |---|---:|---:|\n> | Margin | 31% | 38% |\n> | Attach | 22% | 40% |\n>\n"
                                    + "> ![Margin by price](<../Projects/P/Claude Code/charts/margin.png>)\n>\n> From [Olto · ¶2 · "), box)
        // It reads back: one box, its source line, a table inside it.
        let note = "# Plan\n\nMy words.\n\n" + box + "\nMore of mine.\n"
        let ns = note as NSString
        let found = try XCTUnwrap(ExcerptBox.range(containing: ns.range(of: "Margin holds").location, in: ns))
        XCTAssertEqual(ns.substring(with: found), box.trimmingCharacters(in: .newlines))
        XCTAssertEqual(ExcerptBox.source(ns.substring(with: found))?.label, "Olto · ¶2 · \(date)")
        let tables = MarkdownTables.blocks(in: note)
        XCTAssertEqual(tables.count, 1, "the table inside the box parses as a table")
        XCTAssertEqual(tables.first?.quotePrefix, "> ")
        XCTAssertEqual(tables.first?.header.map(\.text), ["", "$3,495", "$3,995"])
        XCTAssertEqual(NoteImages.lines(in: note).first?.line.source, "<../Projects/P/Claude Code/charts/margin.png>".dropFirst().dropLast().description)
        XCTAssertEqual(ProjectHighlightsPage.ownersText(note), "My words.\n\nMore of mine.", "text inside a box is the excerpt, outside is his")
    }

    /// A table in a box edits like any table: a cell, a new row, keep the `> ` markers.
    func testATableInABoxKeepsItsMarkersWhenEdited() throws {
        let quoted = "> [!excerpt]\n> | a | b |\n> | --- | --- |\n> | 1 | 2 |\n>\n> From [S](s.md)"
        let table = try XCTUnwrap(MarkdownTables.blocks(in: quoted).first)
        XCTAssertEqual(table.rows.map { $0.map(\.text) }, [["1", "2"]])
        XCTAssertEqual(table.replacingCell(row: 1, column: 1, with: "20"), "> | a | b |\n> | --- | --- |\n> | 1 | 20 |")
        XCTAssertEqual(table.insertingRow(at: 2), "> | a | b |\n> | --- | --- |\n> | 1 | 2 |\n> |  |  |")
        XCTAssertTrue(MarkdownTables.blocks(in: "> | a | b |\n| --- | --- |").isEmpty, "a quoted header with an unquoted separator is no table")
        XCTAssertEqual(MarkdownTables.blocks(in: "| a | b |\n| --- | --- |\n| 1 | 2 |").first?.quotePrefix, "", "unquoted tables unchanged")
    }

    /// From inside a box, Add to… copies its content under its own source line: never a box in a box.
    func testAddingFromInsideABoxNeverNestsBoxes() throws {
        let first = try XCTUnwrap(AppModel.addition(source: "Projects/P/Claude Code/olto.md", sourceTitle: "Olto", text: Self.olto,
                                                    selection: NSRange(location: range("| | $3,495").location, length: 0),
                                                    destination: "Work/plan.md", date: day))
        let plan = "# Plan\n\n" + first
        let inside = (plan as NSString).range(of: "| Margin | 31% | 38% |")
        let again = try XCTUnwrap(AppModel.addition(source: "Work/plan.md", sourceTitle: "Plan", text: plan, selection: inside,
                                                    destination: "Archive/2026/notes.md", date: day.addingTimeInterval(86_400)))
        XCTAssertEqual(again.components(separatedBy: "[!excerpt]").count, 2, "one box")
        XCTAssertTrue(again.contains(">\n> From [Olto · ¶4 · \(BookNoteExport.defaultDate(day))](<../../Projects/P/Claude Code/olto.md#:~:text="),
                      "the original source line, its link rewritten for the new place: \(again)")
        XCTAssertTrue(again.hasPrefix("> [!excerpt]\n"), again)
        XCTAssertTrue(again.contains("> | Margin | 31% | 38% |\n"), again)
        XCTAssertEqual(again.components(separatedBy: "From [").count, 2, "one source line")
        XCTAssertFalse(again.contains("> >"), "no marker doubled")
    }

    /// Old in-file `==…==` highlights never leak into a quote, a box or the AI Doc: a selection that
    /// starts inside one run and ends in plain text, and a pair inside a box (the source unchanged).
    func testHighlightMarkersNeverLeakIntoQuotesOrBoxes() throws {
        let text = "# Duty\n\nThe landed cost rises ==because duty is charged on top of it.== The price rise returns $393 per unit.\n"
        let start = (text as NSString).range(of: "duty is charged").location
        let selection = NSRange(location: start, length: NSMaxRange((text as NSString).range(of: "$393 per unit")) - start)
        let marking = try XCTUnwrap(NoteHighlights.mark(selection, in: text, path: "n.md", existing: [], packageID: "note-a", now: day).first)
        XCTAssertEqual(marking.highlight.quote, "duty is charged on top of it. The price rise returns $393 per unit")
        XCTAssertFalse(HighlightContent(marking.highlight.quote).promptText.contains("=="), "nor what the AI Doc reads")
        let box = try XCTUnwrap(AppModel.addition(source: "n.md", sourceTitle: "Duty", text: text, selection: selection, destination: "m.md", date: day))
        XCTAssertTrue(box.hasPrefix("> [!excerpt]\n> duty is charged on top of it. The price rise returns $393 per unit\n"), box)
        XCTAssertFalse(box.contains("=="))
        XCTAssertEqual(ExcerptBox.withoutHighlightMarkers("a ==pair== and a == b"), "a pair and a == b", "a spaced `==` is not a marker")
        XCTAssertEqual(SelectionPieces.markdown(NSRange(location: 0, length: (text as NSString).length), in: text).contains("=="), false)
        // A heading in a box is a bold line (a quote holds no heading in the editor).
        XCTAssertEqual(ExcerptBox.make(label: "S", link: "s.md", body: "## Duty\n\nWords."), "> [!excerpt]\n> **Duty**\n>\n> Words.\n>\n> From [S](s.md)\n")
    }

    // MARK: G. Through the model

    /// New Note: made in the project's new-note folder, listed in the project, the box its first
    /// content under `# From <source>`, opened beside (the Mac). A caret in the table offers Add to…
    /// on the right-click menu and takes the whole table.
    func testNewNoteHoldsTheBoxIsListedInTheProjectAndOpensBeside() async throws {
        let (root, model) = try await fixture()
        let path = "Projects/P/Claude Code/olto.md"
        model.openProject("Projects/P")
        model.openNote(path)
        try await until { model.openSheet?.path == path && model.editor.text == Self.olto }
        model.editor.selection = NSRange(location: range("| Margin | 31%").location + 3, length: 0)
        XCTAssertTrue(model.canAddSelection, "a caret in a table")
        let view = try XCTUnwrap(model.editor.textView as? EditorTextView)
        let rect = try XCTUnwrap(model.editor.markdownLayout?.tableRect(containing: range("| | $3,495 | $3,995 |\n|---|---:|---:|\n| Margin | 31% | 38% |\n| Attach | 22% | 40% |")))
        let point = view.convert(CGPoint(x: rect.minX + 20 + view.textContainerOrigin.x, y: rect.midY + view.textContainerOrigin.y), to: nil)
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                                     windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        model.editor.selection = NSRange(location: range("| Margin | 31%").location + 3, length: 0)
        let tableMenu = try XCTUnwrap(view.menu(for: click))
        XCTAssertTrue(tableMenu.items.contains { $0.title == "Add to…" }, "the table's own menu offers Add to…")
        XCTAssertTrue(tableMenu.items.contains { $0.title == "Highlight" })
        model.editor.selection = NSRange(location: range("| Margin | 31%").location + 3, length: 0)
        model.beginAddTo()
        let request = try XCTUnwrap(model.addToRequest)
        XCTAssertEqual(request.destinations.map(\.title), ["Highlights", "My Doc", "New Note"])
        model.addSelection(request, to: try XCTUnwrap(request.destinations.last))
        let made = try await waitForFile(in: root, startingWith: "# From Olto margin")
        let text = try String(contentsOf: made, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("# From Olto margin at $3,495 vs $3,995\n\n> [!excerpt]\n> | | $3,495 | $3,995 |\n"), text)
        XCTAssertTrue(text.contains(">\n> From [Olto margin at $3,495 vs $3,995 · ¶4 · "), text)
        XCTAssertTrue(text.contains("> | Margin | 31% | 38% |\n> | Attach | 22% | 40% |\n"), "the whole table")
        let rel = String(made.resolvingSymlinksInPath().path.dropFirst(root.resolvingSymlinksInPath().path.count + 1))
        try await until { model.project("Projects/P")?.contains(rel) == true }
        try await until { model.besidePath == rel }
        XCTAssertEqual(model.openSheet?.path, path, "the source stays open")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8), Self.olto, "the source is unchanged")
    }

    /// The editor draws the box as one panel over its lines, the table inside laid out as a table,
    /// the picture as the picture; snapshots light and dark.
    func testTheBoxIsDrawnAsOnePanelWithATableAndAPictureInside() throws {
        let folder = try tempRoot().appendingPathComponent("Work")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("charts"), withIntermediateDirectories: true)
        try TestImage.data(width: 800, height: 450).write(to: folder.appendingPathComponent("charts/margin.png"))
        let box = ExcerptBox.make(label: "Olto margin at $3,495 vs $3,995 · ¶4 · Nov 12, 2026", link: "<../Projects/P/Claude Code/olto.md#:~:text=Margin>",
                                  body: "Margin holds at the new price, very comfortably.\n\n| | $3,495 | $3,995 |\n|---|---:|---:|\n| Margin | 31% | 38% |\n| Attach | 22% | 40% |\n\n![Margin by price](charts/margin.png)")
        let note = "# Plan\n\nWhat I think before the numbers.\n\n" + box + "\nWhat I think after them.\n"
        let editor = EditorController()
        hosted(editor, width: 900)
        editor.imageFolder = folder
        editor.load(note, editable: true)
        let manager = try XCTUnwrap(editor.markdownLayout)
        manager.ensureLayout(for: try XCTUnwrap(manager.textContainers.first))
        let inBox = (note as NSString).range(of: "Margin holds").location
        let run = try XCTUnwrap(manager.excerptRun(at: inBox), "the box is one run")
        XCTAssertEqual((note as NSString).substring(with: run).components(separatedBy: "\n").first?.hasPrefix("> [!excerpt]"), true)
        XCTAssertNotNil(manager.excerptPanel(run))
        XCTAssertNil(manager.excerptRun(at: (note as NSString).range(of: "What I think after").location), "his text is outside")
        let table = try XCTUnwrap(manager.tableRange(at: (note as NSString).range(of: "| Margin |").location), "a table inside the box")
        XCTAssertNotNil(manager.tableRect(containing: table))
        XCTAssertNotNil(manager.imageRange(at: (note as NSString).range(of: "> ![Margin").location), "a picture inside the box")
        // One inner edge (2026-11-14): prose, the source line, the table's grid and the picture all
        // start at the box's padding (were 39, 39, 20 and 0 pt from its edge).
        let container = try XCTUnwrap(manager.textContainers.first)
        func textX(_ words: String) -> CGFloat {
            let glyph = manager.glyphIndexForCharacter(at: (note as NSString).range(of: words).location)
            return manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minX + manager.location(forGlyphAt: glyph).x
        }
        let pad = Theme.standard.excerptPad
        XCTAssertEqual(textX("Margin holds"), pad, accuracy: 0.5, "prose")
        XCTAssertEqual(textX("From ["), pad, accuracy: 0.5, "the source line")
        XCTAssertEqual(try XCTUnwrap(manager.tableRect(containing: table)).minX, pad, accuracy: 0.5, "the table's grid")
        let pictureRange = try XCTUnwrap(manager.imageRange(at: (note as NSString).range(of: "> ![Margin").location))
        let picture = try XCTUnwrap(editor.storage.attribute(.mdImage, at: pictureRange.location, effectiveRange: nil) as? ImageBlock)
        let pictureRect = try XCTUnwrap(manager.imageRect(for: pictureRange, block: picture))
        XCTAssertEqual(pictureRect.minX, pad, accuracy: 0.5, "the picture")
        XCTAssertEqual(pictureRect.maxX, container.size.width - pad, accuracy: 1, "the picture, inside the padding on the right too")
        for dark in [false, true] {
            let png = try XCTUnwrap(EditorSnapshotTests.render(note, dark: dark, size: NSSize(width: 900, height: 1300), imageFolder: folder))
            _ = try EditorSnapshotTests.write(png, name: "excerpt-box-\(dark ? "dark" : "light")")
        }
    }

    /// A project's Highlights page: three entries (a paragraph, a wide table, a list with a nested
    /// level) as callout boxes, his typed words between two of them; light and dark.
    func testSnapshotsOfAHighlightsPageWithThreeBoxes() throws {
        let link = "<Claude Code/olto.md#:~:text=Margin>"
        let page = "# Olto · Highlights\n\n## Olto margin at $3,495 vs $3,995\n\n"
            + ExcerptBox.make(label: "Olto margin at $3,495 vs $3,995 · ¶3 · Nov 12, 2026", link: link,
                              body: "Margin holds at the new price, very comfortably, because duty is charged on top of the landed cost and the rise returns $393 per unit.")
            + "\nThis is the line I keep coming back to.\n\n"
            + ExcerptBox.make(label: "Olto margin at $3,495 vs $3,995 · ¶4 · Nov 12, 2026", link: link,
                              body: "| Region | Units in the first quarter | Units in the second quarter | Margin before the change | Margin after the change | Attach rate |\n| --- | --- | --- | --- | --- | --- |\n| North | 1,200 | 1,450 | 31 percent | 38 percent | 22 percent |\n| South | 900 | 1,020 | 29 percent | 36 percent | 25 percent |")
            + "\n## Deposit history\n\n"
            + ExcerptBox.make(label: "Deposit history · ¶2 · Nov 12, 2026", link: "<Claude Code/deposits.md#:~:text=85>",
                              body: "**How past deposits behaved**\n\n- 85 Olto deposits, median wait 172 days.\n  - The longest waits came in August.\n- Refunds came mostly after four months.")
        for dark in [false, true] {
            let png = try XCTUnwrap(EditorSnapshotTests.render(page, dark: dark, size: NSSize(width: 1280, height: 1400)))
            _ = try EditorSnapshotTests.write(png, name: "highlights-page-boxes-\(dark ? "dark" : "light")")
            // The grown box's top and bottom edges are one row, as bright over the column as past it
            // (2026-11-14: the column's part of the top edge was 46 against 24 on black).
            let image = try XCTUnwrap(NSBitmapImageRep(data: png))
            let scale = CGFloat(image.pixelsWide) / 1280
            func gray(_ x: CGFloat, _ y: Int) -> CGFloat { image.colorAt(x: Int(x * scale), y: y)?.usingColorSpace(.deviceGray)?.whiteComponent ?? -1 }
            let outside: CGFloat = 200, inside: CGFloat = 640   // past the column, and in it
            let background = gray(outside, 2)
            let rows = (0..<image.pixelsHigh).filter { abs(gray(outside, $0) - background) > 0.01 }
            let top = try XCTUnwrap(rows.first, "the grown box reaches past the column")
            let bottom = try XCTUnwrap(rows.last)
            for y in [top, bottom] {
                XCTAssertEqual(gray(inside, y), gray(outside, y), accuracy: 0.01, "edge row \(y) (\(dark ? "dark" : "light"))")
            }
        }
        XCTAssertEqual(ProjectHighlightsPage.ownersText(page), "This is the line I keep coming back to.")
    }

    // MARK: Helpers

    private func tempRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ecpad-excerpt-\(UUID().uuidString)", isDirectory: true)
        roots.append(root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @discardableResult
    private func hosted(_ editor: EditorController, width: CGFloat = 900) -> NSWindow {
        let scroll = editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 800), styleMask: [.borderless], backing: .buffered, defer: false)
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
            "Projects/P/Claude Code/olto.md": Self.olto,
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
        hosted(model.editor)
        await model.openLibrary(root, persist: false)
        try await until { model.projectItems("Projects/P").contains { $0.target == "Projects/P/Claude Code/olto.md" && $0.state == .live } }
        return (root, model)
    }

    private func waitForFile(in root: URL, startingWith heading: String) async throws -> URL {
        for _ in 0..<500 {
            let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
            while let url = walker?.nextObject() as? URL {
                if url.pathExtension == "md", (try? String(contentsOf: url, encoding: .utf8))?.hasPrefix(heading) == true { return url }
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("no note starting \(heading)")
        throw CancellationError()
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for model state", file: file, line: line)
    }
}

/// Every menu a right-click brings up on the Mac offers Highlight and Add to… where they apply
/// (2026-11-12; Eddie, right-clicking a selected table: "how do i add it to a note?"): the table's
/// own menu (a selection spanning prose and the table; a caret elsewhere), a picture, and the
/// table's row and column items still there.
@MainActor
final class BlockMenuTests: XCTestCase {
    private var windows: [NSWindow] = []
    private var roots: [URL] = []

    override func tearDown() {
        for window in windows { window.close() }
        windows = []
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots = []
        super.tearDown()
    }

    func testTableAndPictureMenusOfferHighlightAndAddTo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ecpad-block-menus-\(UUID().uuidString)", isDirectory: true)
        roots.append(root)
        let text = ExcerptBoxTests.olto
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Work/charts"), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: root.appendingPathComponent("Work/olto.md"))
        try TestImage.data(width: 800, height: 450).write(to: root.appendingPathComponent("Work/charts/margin.png"))
        let support = root.appendingPathComponent(".support")
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel(); model.highlightNotes.cancelRetries() }
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 1400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        windows.append(window)
        await model.openLibrary(root, persist: false)
        for _ in 0..<300 where model.snapshot.sheets.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        model.openNote("Work/olto.md")
        for _ in 0..<300 where model.editor.text != text { try await Task.sleep(for: .milliseconds(10)) }
        let view = try XCTUnwrap(model.editor.textView as? EditorTextView)
        let manager = try XCTUnwrap(model.editor.markdownLayout)
        manager.ensureLayout(for: try XCTUnwrap(manager.textContainers.first))
        let ns = text as NSString
        let table = try XCTUnwrap(manager.tableRange(at: ns.range(of: "| Margin |").location))
        func click(at point: CGPoint) throws -> NSEvent {
            let window = view.convert(CGPoint(x: point.x + view.textContainerOrigin.x, y: point.y + view.textContainerOrigin.y), to: nil)
            return try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: window, modifierFlags: [], timestamp: 0,
                                                    windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let grid = try XCTUnwrap(manager.tableRect(containing: table))
        let onTable = try click(at: CGPoint(x: grid.minX + 30, y: grid.maxY - 10))
        func titles(_ menu: NSMenu) -> [String] { menu.items.map { $0.isSeparatorItem ? "-" : $0.title } }

        // A selection from the heading through the table, the click on the table.
        let start = ns.range(of: "## The numbers").location
        let spanning = NSRange(location: start, length: NSMaxRange(table) - start)
        model.editor.selection = spanning
        let menu = try XCTUnwrap(view.menu(for: onTable))
        XCTAssertEqual(Array(titles(menu).prefix(3)), ["Highlight", "Add to…", "-"], "first, above the row items")
        XCTAssertTrue(titles(menu).contains("Insert Row Above") && titles(menu).contains("Delete Column"), "the table's items stay")
        XCTAssertTrue(menu.items.prefix(2).allSatisfy { view.validateMenuItem($0) }, "enabled")
        XCTAssertEqual(model.editor.selection, spanning, "on the whole selection, prose included")
        menu.items[1].target.map { _ = ($0 as? NSObject)?.perform(menu.items[1].action, with: menu.items[1]) }
        let request = try XCTUnwrap(model.addToRequest)
        XCTAssertTrue(try XCTUnwrap(AppModel.addition(source: request.source, sourceTitle: "Olto", text: request.text, selection: request.selection,
                                                      destination: "Work/plan.md", date: Date())).contains("> **The numbers per unit**"))
        model.addToRequest = nil

        // A caret elsewhere, the click on the table: the whole table.
        model.editor.selection = NSRange(location: ns.range(of: "Wrap attach").location, length: 0)
        let caretMenu = try XCTUnwrap(view.menu(for: onTable))
        XCTAssertEqual(Array(titles(caretMenu).prefix(3)), ["Highlight", "Add to…", "-"])
        let target = model.editor.selection
        XCTAssertTrue(target == NSRange(location: table.location, length: 0) || target == table,
                      "the whole table (a caret at it, or the table selected): \(target)")

        // A picture.
        let picture = try XCTUnwrap(manager.imageRange(at: ns.range(of: "![Margin").location))
        let block = try XCTUnwrap(model.editor.storage.attribute(.mdImage, at: picture.location, effectiveRange: nil) as? ImageBlock)
        let rect = try XCTUnwrap(manager.imageRect(for: picture, block: block))
        model.editor.selection = NSRange(location: ns.range(of: "Wrap attach").location, length: 0)
        let pictureMenu = try XCTUnwrap(view.menu(for: try click(at: CGPoint(x: rect.midX, y: rect.midY))))
        XCTAssertTrue(titles(pictureMenu).contains("Highlight"), "\(titles(pictureMenu))")
        XCTAssertTrue(titles(pictureMenu).contains("Add to…"))
    }
}
