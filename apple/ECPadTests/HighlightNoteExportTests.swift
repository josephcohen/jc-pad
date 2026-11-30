import AppKit
import XCTest

/// Highlights saved as Markdown in `Highlights/` (2026-11-12): the pure formatting, appending,
/// exact-block and placement rules, the synced record, and the whole path through the model on
/// temporary libraries (first highlight, appends, repeats, a second device with and without the
/// record, owner edits byte for byte, an open note with unsaved typing, removals, moves, books,
/// the setting and Save All, a crash between the note and the record). Temp folders only.
@MainActor
final class HighlightNoteExportTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_762_900_000)
    private var day: String { BookNoteExport.defaultDate(date) }
    private var root: URL!
    private var savedAutoSave: Any?

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-highlight-notes-\(UUID().uuidString)")
        savedAutoSave = UserDefaults.standard.object(forKey: HighlightNotesController.autoSaveKey)
        UserDefaults.standard.removeObject(forKey: HighlightNotesController.autoSaveKey)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        if let savedAutoSave { UserDefaults.standard.set(savedAutoSave, forKey: HighlightNotesController.autoSaveKey) }
        else { UserDefaults.standard.removeObject(forKey: HighlightNotesController.autoSaveKey) }
        super.tearDown()
    }

    private func highlight(_ quote: String, package: String = "pkg-1", note: String? = "Garden/notes.md", paragraph: String? = "¶2",
                           page: Int = 0, created: Date? = nil) -> Highlight {
        Highlight(id: Highlight.makeID(packageID: package, page: page, quote: quote), packageID: package, notePath: note,
                  documentTitle: note == nil ? "Field Guide" : nil, page: page, paragraphLabel: note == nil ? nil : paragraph,
                  paragraphID: nil, quote: quote, created: created ?? date)
    }

    private func block(_ quote: String, _ place: String) -> String { "> \(quote)\n>\n> — \(place) · \(day)\n" }

    // MARK: Pure

    func testBlocksShareTheBookLookAndTheHeadingReadsApart() {
        XCTAssertEqual(HighlightNotes.block(highlight("The garden needs water.")), block("The garden needs water.", "¶2"))
        XCTAssertEqual(HighlightNotes.block(highlight("A wren's song.", package: "doc", note: nil, page: 3)), block("A wren's song.", "p. 4"))
        var book = highlight("the keeper wrote", package: "book-b1", note: nil)
        book.bookID = "b1"
        book.chapter = "Chapter 2"
        XCTAssertEqual(HighlightNotes.block(book),
                       BookNoteExport.block(.quote(id: book.id, text: "the keeper wrote", chapter: "Chapter 2", date: date)),
                       "one look with Create Note from Highlights")
        XCTAssertEqual(HighlightNotes.newNote(title: "The Mill", author: "Ada_Lane"), "# Highlights: The Mill\n\n*Ada\\_Lane*\n")
        XCTAssertEqual(HighlightNotes.newNote(title: "Garden [notes]", author: ""), "# Highlights: Garden (notes)\n")
        XCTAssertEqual(HighlightNotes.sourceKey(highlight("x")), "note:Garden/notes.md")
        XCTAssertEqual(HighlightNotes.sourceKey(highlight("x", package: "doc", note: nil)), "document:doc")
        XCTAssertEqual(HighlightNotes.sourceKey(book), "book:b1")
        for line in (HighlightNotes.newNote(title: "Transcript", author: "Full transcript") + block("**Full transcript**", "¶1"))
            .components(separatedBy: "\n") {
            XCTAssertFalse(["**Supporting excerpts**", "**Full transcript**", "## Transcript"].contains(line), line)
            XCTAssertFalse(line == "---", "no front matter")
        }
    }

    func testAppendSkipsWhatWasWrittenOrIsThereAndKeepsEveryByte() {
        let a = HighlightNoteEntry(key: "p/a", block: block("Alpha.", "¶1"))
        let b = HighlightNoteEntry(key: "p/b", block: block("Beta.", "¶2"))
        let owner = "# Highlights: Garden\n\nMy cafe\u{301} thoughts.\r\n\tTwo trailing spaces.  "
        let plan = HighlightNotes.append(to: owner, entries: [a, b, a], consumed: [])
        XCTAssertEqual(plan.written, [a, b])
        XCTAssertEqual(plan.addition, "\n\n" + a.block + "\n" + b.block)
        XCTAssertTrue(Data((owner + plan.addition).utf8).starts(with: Data(owner.utf8)), "the owner's bytes, untouched")
        let again = HighlightNotes.append(to: owner + plan.addition, entries: [a, b], consumed: [])
        XCTAssertEqual(again.addition, "", "already there")
        XCTAssertEqual(again.found, [a, b])
        let deleted = HighlightNotes.append(to: owner, entries: [a], consumed: ["p/a"])
        XCTAssertEqual(deleted, HighlightNotes.Append(addition: "", written: [], found: []), "written once: never again")
    }

    func testABlockIsFoundOnlyStandingAloneAndByteForByte() {
        let quote = block("caf\u{e9} au lait", "¶1")
        XCTAssertTrue(HighlightNotes.contains(quote, in: "# H\n\n" + quote))
        XCTAssertTrue(HighlightNotes.contains(quote, in: quote + "\nAfter.\n"))
        let decomposed = "# H\n\n" + quote.replacingOccurrences(of: "\u{e9}", with: "e\u{301}")
        XCTAssertEqual(decomposed, "# H\n\n" + quote, "Swift's == calls them equal")
        XCTAssertFalse(HighlightNotes.contains(quote, in: decomposed), "different bytes: an edit")
        XCTAssertFalse(HighlightNotes.contains(quote, in: "# H\n\n> Mine first.\n" + quote), "joined to the owner's quote")
        XCTAssertFalse(HighlightNotes.contains(quote, in: "# H\n\n" + quote + "My words right after.\n"), "continued by the owner")
        XCTAssertFalse(HighlightNotes.contains(quote, in: "# H\n\nx" + quote))
    }

    func testRemovalTakesOutTheBlockAndItsBlankLineOnly() throws {
        let a = block("Alpha.", "¶1"), b = block("Beta.", "¶2")
        let text = "# Highlights: G\n\n" + a + "\n" + b + "\nMine.\n"
        let range = try XCTUnwrap(HighlightNotes.removal(of: a, in: text))
        XCTAssertEqual((text as NSString).replacingCharacters(in: range, with: ""), "# Highlights: G\n\n" + b + "\nMine.\n")
        let last = try XCTUnwrap(HighlightNotes.removal(of: b, in: text))
        XCTAssertEqual((text as NSString).replacingCharacters(in: last, with: ""), "# Highlights: G\n\n" + a + "\nMine.\n")
        let first = try XCTUnwrap(HighlightNotes.removal(of: a, in: a + "\nAfter.\n"))
        XCTAssertEqual(((a + "\nAfter.\n") as NSString).replacingCharacters(in: first, with: ""), "After.\n")
        XCTAssertNil(HighlightNotes.removal(of: a, in: text.replacingOccurrences(of: "Alpha.", with: "Alpha, edited.")))
    }

    func testPlacesSkipOtherSourcesAndOtherNotesAndAdoptTheirOwn() {
        let occupants: [String: HighlightNotes.Occupant] = ["Highlights/garden.md": .other, "Highlights/garden-2.md": .sameHeading]
        XCTAssertEqual(HighlightNotes.place(title: "Garden", claimed: [], occupant: { occupants[$0] ?? .free }), .adopt("Highlights/garden-2.md"))
        XCTAssertEqual(HighlightNotes.place(title: "Garden", claimed: ["Highlights/garden-2.md"], occupant: { occupants[$0] ?? .free }),
                       .create("Highlights/garden-3.md"))
        XCTAssertEqual(HighlightNotes.place(title: "Café & Sea", claimed: [], occupant: { _ in .free }), .create("Highlights/cafe-sea.md"))
        XCTAssertEqual(HighlightNotes.place(title: "Garden", claimed: [], occupant: { _ in .downloading }), .wait)
        XCTAssertTrue(HighlightNotes.hasHeading("# Highlights: Garden\n\nx", title: "Garden"))
        XCTAssertFalse(HighlightNotes.hasHeading("# Garden\n", title: "Garden"))
    }

    func testTheRecordKeepsExactBytesAndFollowsMoves() throws {
        var record = HighlightNoteRecord()
        record.sources["note:Garden/notes.md"] = .init(note: "Highlights/notes.md", title: "Garden notes")
        record.packages["pkg-1"] = "note:Garden/notes.md"
        let nfd = block("cafe\u{301}", "¶1")
        record.written["pkg-1/a"] = .init(source: "note:Garden/notes.md", note: "Highlights/notes.md", block: nfd)
        let decoded = try JSONDecoder().decode(HighlightNoteRecord.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(Data(try XCTUnwrap(decoded.written["pkg-1/a"]).block.utf8), Data(nfd.utf8), "no normalization")
        XCTAssertEqual(try JSONDecoder().decode(HighlightNoteRecord.self, from: Data("{}".utf8)), HighlightNoteRecord(), "keys may be missing")
        record.remap(from: "Garden", to: "Yard", descendants: true)
        XCTAssertEqual(record.packages["pkg-1"], "note:Yard/notes.md", "the source follows its note")
        XCTAssertEqual(record.sources["note:Yard/notes.md"]?.note, "Highlights/notes.md")
        record.remap(from: "Highlights/notes.md", to: "Reading/quotes.md", descendants: false)
        XCTAssertEqual(record.sources["note:Yard/notes.md"]?.note, "Reading/quotes.md", "and so does its highlights note")
        XCTAssertEqual(record.written["pkg-1/a"]?.note, "Reading/quotes.md")
        XCTAssertEqual(record.notePaths, ["Reading/quotes.md"])
        var moved = highlight("x")
        moved.notePath = "Elsewhere/new.md"
        XCTAssertEqual(record.sourceKey(for: moved), "note:Yard/notes.md", "a known package keeps its source")
    }

    // MARK: Through the model

    private func makeModel(_ notes: [String: String] = [:]) async throws -> AppModel {
        for (path, text) in notes where !FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let support = FileManager.default.temporaryDirectory.appendingPathComponent("ec-highlight-notes-support-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: support) }
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("connections.json") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel(); model.highlightNotes.cancelRetries() }
        await model.openLibrary(root, persist: false)
        try await until("the first scan") { !model.snapshot.sheets.isEmpty }
        return model
    }

    private func until(_ what: String = "condition", _ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), what)
    }

    private func persist(_ model: AppModel, _ found: [Highlight], package: String = "pkg-1", replacing: Bool = false) async {
        model.highlights.record(found, packageID: package, replacing: replacing)
        await model.highlights.waitForWrites()
    }

    private func text(_ path: String) throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
    private func bytes(_ path: String) throws -> Data { try Data(contentsOf: root.appendingPathComponent(path)) }
    private func record() throws -> HighlightNoteRecord { try HighlightNoteStore.load(in: root) }

    private static let garden = ["Garden/notes.md": "# Garden notes\n\nThe garden needs water before noon.\n\nThe lease ends in March.\n"]

    func testFirstHighlightMakesTheFolderAndNoteThenAppendsAndARepeatChangesNothing() async throws {
        let model = try await makeModel(Self.garden)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Highlights").path))
        let water = highlight("The garden needs water before noon.")
        await persist(model, [water])
        let path = "Highlights/garden-notes.md"
        XCTAssertEqual(try text(path), "# Highlights: Garden notes\n\n" + block("The garden needs water before noon.", "¶2"))
        XCTAssertEqual(try record().sources["note:Garden/notes.md"]?.note, path)
        XCTAssertEqual(try record().written[HighlightNotes.key(water)]?.block, block("The garden needs water before noon.", "¶2"))

        let lease = highlight("The lease ends in March.", paragraph: "¶3", created: date.addingTimeInterval(60))
        await persist(model, [lease])
        let two = "# Highlights: Garden notes\n\n" + block("The garden needs water before noon.", "¶2") + "\n" + block("The lease ends in March.", "¶3")
        XCTAssertEqual(try text(path), two)

        // The same ink saved again, the same pass run again, Save All: nothing changes.
        await persist(model, [water, lease])
        model.runHighlightNotes(HighlightNoteWork(additions: [water, lease]), attempt: 0)
        XCTAssertEqual(model.saveAllHighlightsToFolder().written, 0)
        XCTAssertEqual(try text(path), two)
        XCTAssertEqual(model.highlightNotes.notice, "Every highlight is already in the Highlights folder.")
        await model.refresh()
        let meta = try XCTUnwrap(model.snapshot.sheets.first { $0.path == path }, "an ordinary note in the library")
        XCTAssertEqual(meta.title, "Highlights: Garden notes")
        XCTAssertFalse(model.isClaudeWritten(path), "never marked as Claude's")
    }

    func testASecondDeviceNeverWritesTwiceWithOrWithoutTheRecord() async throws {
        let first = try await makeModel(Self.garden)
        let water = highlight("The garden needs water before noon.")
        await persist(first, [water])
        let path = "Highlights/garden-notes.md"
        let written = try bytes(path)

        // Another device (fresh memory, same folder) persists the same passage: the record says it is written.
        let second = try await makeModel()
        second.highlightsWritten([HighlightWrite(before: nil, after: HighlightFile(packageID: "pkg-1", highlights: [water]))])
        XCTAssertEqual(try bytes(path), written)
        XCTAssertEqual(second.saveAllHighlightsToFolder().written, 0)

        // The record lost (not synced yet): the note is found by its heading, the quote by its exact block.
        try FileManager.default.removeItem(at: HighlightNoteStore.url(in: root))
        let third = try await makeModel()
        third.highlightsWritten([HighlightWrite(before: nil, after: HighlightFile(packageID: "pkg-1", highlights: [water]))])
        XCTAssertEqual(try bytes(path), written, "no duplicate")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Highlights/garden-notes-2.md").path))
        XCTAssertEqual(try record().written[HighlightNotes.key(water)]?.note, path, "recorded again")
    }

    func testTheOwnersTextAroundAppendedEntriesStaysByteForByte() async throws {
        let model = try await makeModel(Self.garden)
        await persist(model, [highlight("The garden needs water before noon.")])
        let path = "Highlights/garden-notes.md"
        let owner = try text(path).replacingOccurrences(of: "# Highlights: Garden notes", with: "# My garden quotes")
            + "\nA cafe\u{301} thought,\r\nwith CRLF and two trailing spaces.  "
        try Data(owner.utf8).write(to: root.appendingPathComponent(path))
        await model.refresh()
        await persist(model, [highlight("The lease ends in March.", paragraph: "¶3")])
        var expected = Data(owner.utf8)
        expected.append(Data(("\n\n" + block("The lease ends in March.", "¶3")).utf8))
        XCTAssertEqual(try bytes(path), expected)
    }

    func testAnOpenNoteWithUnsavedTypingGetsTheEntryInTheEditor() async throws {
        let model = try await makeModel(Self.garden)
        await persist(model, [highlight("The garden needs water before noon.")])
        let path = "Highlights/garden-notes.md"
        await model.refresh()
        model.selectedSheet = path
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = model.editor.makeScrollView()
        defer { window.close() }
        let saved = try text(path)
        try await until("opened") { model.editor.text == saved }
        let end = (saved as NSString).length
        model.editor.replace(NSRange(location: end, length: 0), with: "\nNot saved yet.", selecting: NSRange(location: end + 15, length: 0))
        XCTAssertEqual(model.saveState, .unsaved)
        XCTAssertEqual(try text(path), saved, "the typing is only in the editor")

        await persist(model, [highlight("The lease ends in March.", paragraph: "¶3")])
        let expected = saved + "\nNot saved yet." + "\n\n" + block("The lease ends in March.", "¶3")
        XCTAssertEqual(model.editor.text, expected)
        XCTAssertEqual(try text(path), expected, "saved with the typing")
        XCTAssertEqual(model.saveState, .saved)
        let undo = try XCTUnwrap(model.editor.textView?.undoManager)
        XCTAssertEqual(undo.undoActionName, "Add Highlights", "one undo step")
    }

    func testRemovingTakesOutAnUntouchedBlockLeavesAnEditedOneAndNeitherReturns() async throws {
        let model = try await makeModel(Self.garden)
        let water = highlight("The garden needs water before noon.")
        let lease = highlight("The lease ends in March.", paragraph: "¶3")
        let cafe = highlight("caf\u{e9} by the fence", paragraph: "¶4")
        await persist(model, [water, lease, cafe])
        let path = "Highlights/garden-notes.md"
        // The owner edits one block and rewrites another in a different Unicode form (same words).
        let edited = try text(path).replacingOccurrences(of: "> The lease ends in March.", with: "> The lease ends in March (!).")
            .replacingOccurrences(of: "caf\u{e9}", with: "cafe\u{301}")
        try Data(edited.utf8).write(to: root.appendingPathComponent(path))
        await model.refresh()

        let file = try XCTUnwrap(model.highlights.items.first { $0.id == water.id })
        model.removeHighlight(file)
        model.removeHighlight(try XCTUnwrap(model.highlights.items.first { $0.id == lease.id }))
        model.removeHighlight(try XCTUnwrap(model.highlights.items.first { $0.id == cafe.id }))
        await model.highlights.waitForWrites()
        let after = try text(path)
        XCTAssertFalse(after.contains("The garden needs water"), "untouched: taken out")
        XCTAssertTrue(after.contains("> The lease ends in March (!)."), "edited: stays")
        XCTAssertTrue(Data(after.utf8).range(of: Data("cafe\u{301}".utf8)) != nil, "a different byte form is an edit: stays")
        XCTAssertEqual(after, "# Highlights: Garden notes\n\n" + edited.components(separatedBy: "# Highlights: Garden notes\n\n" + block("The garden needs water before noon.", "¶2") + "\n")[1])
        XCTAssertTrue(try record().written.values.allSatisfy { $0.removed == true })

        // Neither comes back: the same ink saved, Save All.
        await persist(model, [water, lease, cafe])
        XCTAssertEqual(model.saveAllHighlightsToFolder().written, 0)
        XCTAssertEqual(try text(path), after)
    }

    func testSameTitledSourcesGetTheirOwnNotesAndASourceKeepsItsNoteThroughMoves() async throws {
        let model = try await makeModel(["Garden/notes.md": "# Notes\n\nOne.\n", "Work/notes.md": "# Notes\n\nTwo.\n"])
        await persist(model, [highlight("One.", note: "Garden/notes.md")], package: "pkg-1")
        await persist(model, [highlight("Two.", package: "pkg-2", note: "Work/notes.md")], package: "pkg-2")
        XCTAssertTrue(try text("Highlights/notes.md").contains("> One."))
        XCTAssertTrue(try text("Highlights/notes-2.md").contains("> Two."))

        // The source moved here: later highlights (a new Mark Up copy) still go to its note.
        await model.refresh()
        model.move(try XCTUnwrap(model.snapshot.sheets.first { $0.path == "Garden/notes.md" }), to: "Work")
        try await until { model.snapshot.contains("Work/notes-2.md") }
        await persist(model, [highlight("Again one.", package: "pkg-3", note: "Work/notes-2.md")], package: "pkg-3")
        XCTAssertTrue(try text("Highlights/notes.md").contains("> Again one."))

        // Its highlights note moved here too: followed.
        model.move(try XCTUnwrap(model.snapshot.sheets.first { $0.path == "Highlights/notes.md" }), to: "Work")
        try await until { model.snapshot.contains("Work/notes-3.md") }
        XCTAssertTrue(model.isExcludedFromAI("Work/notes-3.md"), "still kept from Claude")
        await persist(model, [highlight("Third one.", package: "pkg-3", note: "Work/notes-2.md")], package: "pkg-3")
        XCTAssertTrue(try text("Work/notes-3.md").contains("> Third one."))

        // Deleted outside the app: a fresh note in Highlights/, no error on every pass.
        try FileManager.default.removeItem(at: root.appendingPathComponent("Work/notes-3.md"))
        await model.refresh()
        await persist(model, [highlight("Fourth one.", package: "pkg-3", note: "Work/notes-2.md")], package: "pkg-3")
        XCTAssertEqual(try text("Highlights/notes.md"), "# Highlights: Notes\n\n" + block("Fourth one.", "¶2"))
        XCTAssertNil(model.errorMessage)
    }

    func testAHighlightsNoteMovedOutsideTheAppIsFollowedOnlyWhileItKeepsItsHeading() async throws {
        let model = try await makeModel(Self.garden.merging(["Reading/other.md": "# Other\n"]) { a, _ in a })
        await persist(model, [highlight("The garden needs water before noon.")])
        // Moved in Finder (or on a device running an older build): followed by name and heading.
        try FileManager.default.moveItem(at: root.appendingPathComponent("Highlights/garden-notes.md"),
                                         to: root.appendingPathComponent("Reading/garden-notes.md"))
        await model.refresh()
        XCTAssertTrue(model.isExcludedFromAI("Reading/garden-notes.md"), "found again after the scan, before any new highlight")
        XCTAssertFalse(model.libraryAI.notePaths.contains("Reading/garden-notes.md"))
        await persist(model, [highlight("The lease ends in March.", paragraph: "¶3")])
        XCTAssertTrue(try text("Reading/garden-notes.md").hasSuffix(block("The lease ends in March.", "¶3")))
        XCTAssertEqual(try record().sources["note:Garden/notes.md"]?.note, "Reading/garden-notes.md")
        XCTAssertTrue(model.isExcludedFromAI("Reading/garden-notes.md"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Highlights/garden-notes.md").path))

        // Moved again with its heading rewritten: not followed (it may be the owner's note now); a fresh one.
        let mine = try text("Reading/garden-notes.md").replacingOccurrences(of: "# Highlights: Garden notes", with: "# My quotes")
        try FileManager.default.removeItem(at: root.appendingPathComponent("Reading/garden-notes.md"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Archive"), withIntermediateDirectories: true)
        try Data(mine.utf8).write(to: root.appendingPathComponent("Archive/garden-notes.md"))
        await model.refresh()
        await persist(model, [highlight("Seedlings grow slowly.", paragraph: "¶4")])
        XCTAssertEqual(try text("Archive/garden-notes.md"), mine, "left alone")
        XCTAssertEqual(try text("Highlights/garden-notes.md"), "# Highlights: Garden notes\n\n" + block("Seedlings grow slowly.", "¶4"))
        XCTAssertNil(model.errorMessage)
    }

    func testABookHasOneNoteAndAnEarlierUnfiledNoteKeepsBeingUsed() async throws {
        let model = try await makeModel(["old-book.md": "# Older Book\n\n*Ben Ray*\n\n> the first line\n>\n> — Chapter 1 · \(BookNoteExport.defaultDate(date))\n"])
        let text0 = "The river ran slow past the mill"
        var state = BookState(bookID: "b1", title: "The Mill at Evening", author: "Ada Lane", path: "Books/mill.epub")
        state.highlights = [BookHighlight(id: "h1", anchor: .make(spine: 0, start: 4, end: 9, in: text0), chapter: "Chapter 1", created: date)]
        model.books.save(state)
        await model.books.waitForWrites()
        let path = "Highlights/the-mill-at-evening.md"
        try await until { (try? self.text(path)) != nil }
        XCTAssertEqual(try text(path), "# Highlights: The Mill at Evening\n\n*Ada Lane*\n\n" + block("river", "Chapter 1"))
        try await until { model.books.state("b1")?.note?.path == path }
        XCTAssertEqual(model.books.state("b1")?.note?.exported, ["h1"], "older builds' Add New Highlights skips it too")

        // Create Note from Highlights: the same note; only the margin note is new.
        var withNote = try XCTUnwrap(model.books.state("b1"))
        withNote.marginNotes = [BookMarginNote(id: "n1", anchor: .make(spine: 0, start: 0, end: 3, in: text0), chapter: "Chapter 1",
                                               text: "Whose mill?", drawing: nil, width: 220, height: 0, created: date, modified: date)]
        let result = try XCTUnwrap(try model.writeBookNote(withNote))
        XCTAssertEqual(result.path, path)
        XCTAssertEqual(result.added, 1)
        XCTAssertEqual(try text(path), "# Highlights: The Mill at Evening\n\n*Ada Lane*\n\n" + block("river", "Chapter 1")
                       + "\nWhose mill?\n\n*Margin note · Chapter 1 · \(day)*\n")
        XCTAssertEqual(Set(result.ids), ["h1", "n1"])
        XCTAssertNil(try model.writeBookNote(BookState(bookID: "empty", title: "Empty")), "nothing to save")

        // A book whose note was made in Unfiled before keeps that note.
        var older = BookState(bookID: "b2", title: "Older Book", author: "Ben Ray", path: "Books/old.epub")
        older.highlights = [BookHighlight(id: "o1", anchor: .make(spine: 0, start: 0, end: 14, in: "the first line"), chapter: "Chapter 1", created: date)]
        older.note = BookNoteRecord(path: "old-book.md", exported: ["o1"])
        model.books.save(older)
        await model.books.waitForWrites()
        older.highlights.append(BookHighlight(id: "o2", anchor: .make(spine: 1, start: 0, end: 6, in: "second"), chapter: "Chapter 2", created: date))
        model.books.save(older)
        await model.books.waitForWrites()
        try await until { (try? self.text("old-book.md"))?.contains("> second") == true }
        let old = try text("old-book.md")
        XCTAssertEqual(old.components(separatedBy: "> the first line").count, 2, "the earlier quote not written again")
        XCTAssertTrue(old.hasSuffix("\n" + block("second", "Chapter 2")))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Highlights/older-book.md").path))
        XCTAssertTrue(model.isExcludedFromAI("old-book.md"), "a book's note in Unfiled is kept from Claude too")
    }

    /// A device whose book state is behind (it lacks a highlight another device made) saves:
    /// the passage is neither taken out of the note nor forgotten, and the mirror keeps it; the
    /// newer state adds only what is new. An explicit removal (tap, Undo, joined) still takes
    /// the untouched block out.
    func testAStaleBookStateNeverRemovesAQuoteAndAnExplicitRemovalDoes() async throws {
        let model = try await makeModel(Self.garden)
        let words = "The river ran slow past the mill"
        func mark(_ id: String, _ start: Int, _ end: Int) -> BookHighlight {
            BookHighlight(id: id, anchor: .make(spine: 0, start: start, end: end, in: words), chapter: "Chapter 1", created: date)
        }
        var state = BookState(bookID: "b1", title: "The Mill", author: "", path: "Books/mill.epub")
        state.highlights = [mark("h1", 4, 9)]
        model.books.save(state)
        await model.books.waitForWrites()
        let path = "Highlights/the-mill.md"
        try await until { (try? self.text(path))?.contains("> river") == true }
        let written = try bytes(path)

        // The stale device: no h1, no tombstone for it.
        var stale = BookState(bookID: "b1", title: "The Mill", author: "", path: "Books/mill.epub")
        stale.highlights = []
        model.books.save(stale)
        await model.books.waitForWrites()
        XCTAssertEqual(try bytes(path), written, "the saved quote stays")
        XCTAssertNil(try record().written["book-b1/h1"]?.removed, "and is not marked removed")
        let mirror = try XCTUnwrap(HighlightStore.load(packageID: "book-b1", in: HighlightStore.root(in: root)))
        XCTAssertEqual(mirror.highlights.map(\.id), ["h1"], "the Highlights page keeps it too")

        // The newer state arrives: only the new passage is added.
        state.highlights.append(mark("h2", 14, 18))
        model.books.save(state)
        await model.books.waitForWrites()
        try await until { (try? self.text(path))?.contains("> slow") == true }
        let both = try text(path)
        XCTAssertEqual(both.components(separatedBy: "> river").count, 2, "nothing written twice")
        XCTAssertEqual(both.components(separatedBy: "> slow").count, 2)

        // Tapped to remove (a tombstone): the untouched block goes; the record keeps the id.
        state.highlights.removeAll { $0.id == "h1" }
        state.removed = ["h1"]
        model.books.save(state)
        await model.books.waitForWrites()
        try await until { (try? self.text(path))?.contains("> river") == false }
        XCTAssertEqual(try text(path), "# Highlights: The Mill\n\n" + block("slow", "Chapter 1"))
        XCTAssertEqual(try record().written["book-b1/h1"]?.removed, true)
        XCTAssertFalse(try XCTUnwrap(HighlightStore.load(packageID: "book-b1", in: HighlightStore.root(in: root))).highlights.contains { $0.id == "h1" })
    }

    /// Undo takes a highlight away as a removal (a tombstone), never as a silent drop.
    func testUndoRemovesWhatItTakesAway() {
        let anchor = BookTextAnchor.make(spine: 0, start: 0, end: 5, in: "words here")
        var before = BookState(bookID: "b")
        before.highlights = [BookHighlight(id: "old", anchor: anchor, chapter: nil, created: date)]
        var after = before
        after.highlights = [BookHighlight(id: "joined", anchor: anchor, chapter: nil, created: date)]
        after.removed = ["old"]
        let undone = BookReader.undone(after, to: before)
        XCTAssertEqual(undone.highlights.map(\.id), ["old"])
        XCTAssertEqual(undone.removed, ["joined"])
        XCTAssertEqual(BookReader.undone(before, to: before), before, "nothing taken away, nothing removed")
    }

    /// A document (or live-editor Mark Up) saved again from a copy without a passage: its saved
    /// quote stays (erasing ink is not a removal); Remove Highlight takes it out.
    func testADocumentSavedWithoutAPassageKeepsItsQuoteUntilRemoveHighlight() async throws {
        let model = try await makeModel(Self.garden)
        let wren = highlight("A wren's song.", package: "doc", note: nil, page: 0)
        let swift = highlight("The swifts arrive.", package: "doc", note: nil, page: 1)
        await persist(model, [wren, swift], package: "doc", replacing: true)
        let path = "Highlights/field-guide.md"
        let written = try bytes(path)
        await persist(model, [swift], package: "doc", replacing: true)
        XCTAssertEqual(try bytes(path), written, "missing from this save is not removed")
        XCTAssertNil(try record().written[HighlightNotes.key(wren)]?.removed)
        await persist(model, [wren, swift], package: "doc", replacing: true)
        XCTAssertEqual(try bytes(path), written, "back in the ink: not written twice")
        model.removeHighlight(try XCTUnwrap(model.highlights.items.first { $0.id == wren.id }))
        await model.highlights.waitForWrites()
        XCTAssertEqual(try text(path), "# Highlights: Field Guide\n\n" + block("The swifts arrive.", "p. 2"))
    }

    func testWithTheSettingOffNothingIsWrittenUntilSaveAll() async throws {
        let model = try await makeModel(Self.garden)
        model.highlightNotes.autoSave = false
        await persist(model, [highlight("The garden needs water before noon.")])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Highlights").path))
        await model.highlights.waitForReload()
        let outcome = model.saveAllHighlightsToFolder()
        XCTAssertEqual(outcome.written, 1)
        XCTAssertEqual(model.highlightNotes.notice, "Saved 1 highlight to the Highlights folder.")
        XCTAssertEqual(try text("Highlights/garden-notes.md"), "# Highlights: Garden notes\n\n" + block("The garden needs water before noon.", "¶2"))
        model.highlightNotes.autoSave = true
    }

    func testACrashBetweenTheNoteAndTheRecordHealsWithoutADuplicate() async throws {
        let model = try await makeModel(Self.garden)
        let water = highlight("The garden needs water before noon.")
        // The note was written, the record never was.
        let entry = HighlightNoteEntry(key: HighlightNotes.key(water), block: HighlightNotes.block(water))
        _ = try model.writeHighlightEntries("Highlights/garden-notes.md", create: true, title: "Garden notes", author: "",
                                            entries: [entry], consumed: [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: HighlightNoteStore.url(in: root).path))
        let written = try bytes("Highlights/garden-notes.md")
        await persist(model, [water])
        XCTAssertEqual(try bytes("Highlights/garden-notes.md"), written)
        XCTAssertEqual(try record().written[HighlightNotes.key(water)]?.note, "Highlights/garden-notes.md")
    }
}
