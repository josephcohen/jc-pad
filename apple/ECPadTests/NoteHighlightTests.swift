import AppKit
import XCTest

/// A selection's Highlight in any note (2026-11-12, `NoteHighlights`): making, joining and removing
/// one; its anchor through edits before, after and inside the passage, a rename or move, and a
/// Claude Code rewrite that keeps or drops the words; the store file's shape for older builds; the
/// editor's drawn ranges (no attribute, no layout change); the menus; the Highlights page and
/// folder; opening one at its passage in a library note and a Claude Code note. Temp libraries only.
@MainActor
final class NoteHighlightTests: XCTestCase {
    private var roots: [URL] = []
    private var windows: [NSWindow] = []
    private var savedAutoSave: Any?
    private let date = Date(timeIntervalSince1970: 1_794_400_000)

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
        super.tearDown()
    }

    private static let garden = "# Garden notes\n\nThe garden needs **water** before noon, every day in July.\n\nThe lease ends in March and the rent rises.\n"

    private func range(_ text: String, _ words: String) -> NSRange { (text as NSString).range(of: words) }

    // MARK: Pure

    func testASelectionIsTrimmedQuotedWithoutMarkdownAndNumberedByParagraph() throws {
        let text = Self.garden
        let selection = range(text, " needs **water** before noon")
        let marking = try XCTUnwrap(NoteHighlights.mark(selection, in: text, path: "Garden/notes.md", existing: [],
                                                        packageID: "note-a", now: date).first)
        let highlight = marking.highlight
        XCTAssertEqual(highlight.quote, "needs water before noon", "Markdown the editor hides is left out")
        XCTAssertEqual(highlight.anchor?.quote, "needs **water** before noon", "the anchor keeps the raw words")
        XCTAssertEqual(marking.range, range(text, "needs **water** before noon"), "blanks at either end trimmed")
        XCTAssertEqual(highlight.paragraphLabel, "¶2")
        XCTAssertEqual(highlight.notePath, "Garden/notes.md")
        XCTAssertTrue(highlight.isNoteSelection)
        XCTAssertFalse(highlight.isDocument)
        XCTAssertFalse(highlight.isBook)
        XCTAssertEqual(highlight.created, date)
        XCTAssertTrue(NoteHighlights.mark(range(text, "\n\n"), in: text, path: "a.md", existing: [], packageID: "note-a", now: date).isEmpty,
                      "blanks alone are not a highlight")
        let again = try XCTUnwrap(NoteHighlights.mark(selection, in: text, path: "Garden/notes.md", existing: [],
                                                      packageID: "note-a", now: date.addingTimeInterval(1)).first)
        XCTAssertNotEqual(again.highlight.id, highlight.id, "the same words marked again are a new highlight")
    }

    func testOverlappingOrTouchingHighlightsJoinAndKeepTheEarliestDate() throws {
        let text = Self.garden
        let first = try XCTUnwrap(NoteHighlights.mark(range(text, "The garden needs"), in: text, path: "g.md", existing: [],
                                                      packageID: "note-a", now: date).first)
        let second = try XCTUnwrap(NoteHighlights.mark(range(text, "before noon"), in: text, path: "g.md",
                                                       existing: [(first.highlight, first.range)], packageID: "note-a",
                                                       now: date.addingTimeInterval(60)).first)
        XCTAssertTrue(second.joined.isEmpty, "apart: two highlights")
        let existing = [(highlight: first.highlight, range: first.range), (highlight: second.highlight, range: second.range)]
        // Touching the first at its end, overlapping the second.
        let joined = try XCTUnwrap(NoteHighlights.mark(range(text, " **water** before"), in: text, path: "g.md", existing: existing,
                                                       packageID: "note-a", now: date.addingTimeInterval(120)).first)
        XCTAssertEqual(Set(joined.joined.map(\.id)), [first.highlight.id, second.highlight.id])
        XCTAssertEqual(joined.range, range(text, "The garden needs **water** before noon"))
        XCTAssertEqual(joined.highlight.quote, "The garden needs water before noon")
        XCTAssertEqual(joined.highlight.created, date, "the joined passage keeps the earliest date")
    }

    func testTheAnchorFollowsEditsAroundAndInsideThePassageAndLetsGoWhenTheWordsAreGone() throws {
        let text = Self.garden
        let highlight = try XCTUnwrap(NoteHighlights.mark(range(text, "The lease ends in March"), in: text, path: "g.md",
                                                          existing: [], packageID: "note-a", now: date).first).highlight
        func found(_ edited: String) -> String? {
            NoteHighlights.resolve(highlight, in: edited).map { (edited as NSString).substring(with: $0) }
        }
        XCTAssertEqual(found(text), "The lease ends in March")
        XCTAssertEqual(found(text.replacingOccurrences(of: "# Garden notes\n", with: "# Garden notes\n\nA new first paragraph.\n")),
                       "The lease ends in March", "an edit before")
        XCTAssertEqual(found(text + "\nA closing line.\n"), "The lease ends in March", "an edit after")
        XCTAssertEqual(found(text.replacingOccurrences(of: "ends in March", with: "ends early in March")),
                       "The lease ends early in March", "a word typed inside: the highlight grows with it")
        XCTAssertEqual(found(text.replacingOccurrences(of: "The lease ends in March", with: "The lease ends in\nMarch")),
                       "The lease ends in\nMarch", "the words rewrapped")
        // Claude Code rewrites the note: the words kept elsewhere are found; words gone are an orphan.
        let rewrite = "# Garden notes (revised)\n\nRent first: the rent rises. The lease ends in March and the rent rises.\n"
        XCTAssertEqual(found(rewrite), "The lease ends in March")
        XCTAssertNil(found(text.replacingOccurrences(of: "The lease ends in March", with: "We signed a five-year renewal")),
                     "other words between the same context are not the highlight")
        XCTAssertNil(found("# Garden notes\n\nNothing about the rent.\n"))
        // A build that dropped the anchor leaves the quote, which still finds the words.
        var bare = highlight
        bare.anchor = nil
        XCTAssertEqual(NoteHighlights.resolve(bare, in: text).map { (text as NSString).substring(with: $0) }, "The lease ends in March")
    }

    func testRemoveHighlightIsOfferedOnlyInsideOne() {
        let text = Self.garden as NSString
        let lease = text.range(of: "The lease ends in March")
        let ranges = ["lease": lease, "gone": NSRange(location: 5, length: 0)]
        XCTAssertEqual(NoteHighlights.containing(NSRange(location: lease.location + 3, length: 0), ranges: ranges, text: text), "lease")
        XCTAssertEqual(NoteHighlights.containing(NSRange(location: NSMaxRange(lease), length: 0), ranges: ranges, text: text), "lease",
                       "a caret at its end")
        XCTAssertEqual(NoteHighlights.containing(text.range(of: "lease ends"), ranges: ranges, text: text), "lease")
        XCTAssertEqual(NoteHighlights.containing(text.range(of: "\nThe lease ends in March "), ranges: ranges, text: text), "lease",
                       "blanks at the ends aside")
        XCTAssertNil(NoteHighlights.containing(text.range(of: "lease ends in March and"), ranges: ranges, text: text),
                     "reaching past it: Highlight, which joins")
        XCTAssertNil(NoteHighlights.containing(NSRange(location: 5, length: 0), ranges: ranges, text: text), "an empty (orphaned) range")
    }

    func testWordsEditedWhereTheyAreDrawnAreReanchoredOthersAreLeft() throws {
        let text = Self.garden
        let marked = try XCTUnwrap(NoteHighlights.mark(range(text, "The lease ends in March"), in: text, path: "g.md",
                                                       existing: [], packageID: "note-a", now: date).first)
        let edited = text.replacingOccurrences(of: "ends in March", with: "ends in late March")
        let grown = range(edited, "The lease ends in late March")
        let updated = NoteHighlights.reanchored([(marked.highlight, grown)], in: edited, path: "g.md")
        XCTAssertEqual(updated.map(\.quote), ["The lease ends in late March"])
        XCTAssertEqual(updated.first?.id, marked.highlight.id)
        XCTAssertEqual(updated.first?.created, date)
        XCTAssertEqual(updated.first?.anchor?.start, grown.location)
        XCTAssertTrue(NoteHighlights.reanchored([(marked.highlight, marked.range)], in: text, path: "g.md").isEmpty, "unchanged words")
        XCTAssertTrue(NoteHighlights.reanchored([(marked.highlight, NSRange(location: 40, length: 0))], in: edited, path: "g.md").isEmpty,
                      "all deleted: kept as it was (an orphan)")
    }

    /// The file is the store's ordinary shape: the anchor under `bookAnchor` (builds 133+ keep it),
    /// and a build from before books decodes it as an ordinary note highlight.
    func testTheStoreFileStaysReadableByOlderBuilds() throws {
        let text = Self.garden
        let highlight = try XCTUnwrap(NoteHighlights.mark(range(text, "The lease ends in March"), in: text, path: "Garden/notes.md",
                                                          existing: [], packageID: "note-abc", now: date).first).highlight
        let root = try tempRoot().appendingPathComponent(HighlightStore.relativeFolder)
        try HighlightStore.add(highlight, joining: [], in: root)
        let data = try Data(contentsOf: HighlightStore.url(packageID: "note-abc", in: root))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["schema"] as? Int, 1, "the same schema")
        let stored = try XCTUnwrap((object["highlights"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(stored.keys), ["id", "packageID", "notePath", "page", "paragraphLabel", "paragraphID", "quote", "created", "bookAnchor"])
        XCTAssertEqual((stored["bookAnchor"] as? [String: Any])?["quote"] as? String, "The lease ends in March")

        /// `Highlight` and `HighlightFile` as build 132 (before books) declared them.
        struct OldHighlight: Codable { var id: String; var packageID: String; var notePath: String?; var documentTitle: String?
            var page: Int; var paragraphLabel: String?; var paragraphID: String?; var quote: String; var created: Date }
        struct OldFile: Codable { var schema: Int; var packageID: String; var highlights: [OldHighlight]; var removed: [String] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let old = try decoder.decode(OldFile.self, from: data)
        XCTAssertEqual(old.highlights.map(\.notePath), ["Garden/notes.md"], "an older build lists it under its note")
        XCTAssertEqual(old.highlights.map(\.quote), ["The lease ends in March"])
        XCTAssertEqual(HighlightStore.all(in: root).flatMap(\.highlights), [highlight], "and this build reads it back whole")
    }

    func testAddingTombstonesWhatItJoinedAndRemovedIdsNeverReturn() throws {
        let text = Self.garden
        let root = try tempRoot().appendingPathComponent(HighlightStore.relativeFolder)
        let first = try XCTUnwrap(NoteHighlights.mark(range(text, "The lease"), in: text, path: "g.md", existing: [],
                                                      packageID: "note-a", now: date).first)
        try HighlightStore.add(first.highlight, joining: [], in: root)
        // Another device's package for the same note holds a second one.
        let second = try XCTUnwrap(NoteHighlights.mark(range(text, "in March"), in: text, path: "g.md", existing: [],
                                                       packageID: "note-b", now: date.addingTimeInterval(5)).first)
        try HighlightStore.add(second.highlight, joining: [], in: root)
        let joined = try XCTUnwrap(NoteHighlights.mark(range(text, "lease ends in"), in: text, path: "g.md",
                                                       existing: [(first.highlight, first.range), (second.highlight, second.range)],
                                                       packageID: "note-a", now: date.addingTimeInterval(9)).first)
        let writes = try HighlightStore.add(joined.highlight, joining: joined.joined, in: root)
        XCTAssertEqual(writes.flatMap(\.added).map(\.id), [joined.highlight.id], "only the new one is added (the Highlights folder appends it)")
        let a = try XCTUnwrap(HighlightStore.load(packageID: "note-a", in: root))
        let b = try XCTUnwrap(HighlightStore.load(packageID: "note-b", in: root))
        XCTAssertEqual(a.highlights.map(\.id), [joined.highlight.id])
        XCTAssertEqual(a.removed, [first.highlight.id])
        XCTAssertTrue(b.highlights.isEmpty)
        XCTAssertEqual(b.removed, [second.highlight.id], "a joined highlight in another package is removed there")
        // The same ink or record saved again never brings a removed id back.
        try HighlightStore.record([first.highlight], packageID: "note-a", replacing: false, in: root)
        XCTAssertEqual(try HighlightStore.load(packageID: "note-a", in: root)?.highlights.map(\.id), [joined.highlight.id])
        // Update: new words for an id that is there; none for a removed one.
        var edited = joined.highlight
        edited.quote = "The lease ends in late"
        var removed = first.highlight
        removed.quote = "ghost"
        try HighlightStore.update([edited, removed], in: root)
        XCTAssertEqual(try HighlightStore.load(packageID: "note-a", in: root)?.highlights.map(\.quote), ["The lease ends in late"])
    }

    /// The editor keeps the drawn ranges on their words through typing; they are not attributes,
    /// and drawing them changes no glyph's place.
    func testDrawnRangesFollowTheWordsAndNeverChangeLayoutOrAttributes() throws {
        let editor = EditorController()
        let window = hostedWindow(editor)
        _ = window
        let text = Self.garden
        editor.load(text, editable: true)
        let manager = try XCTUnwrap(editor.markdownLayout)
        let container = try XCTUnwrap(manager.textContainers.first)
        manager.ensureLayout(for: container)
        let lease = range(text, "The lease ends in March")
        let placesBefore = (0..<manager.numberOfGlyphs).map { manager.location(forGlyphAt: $0) }
        let attributesBefore = editor.storage.attributedSubstring(from: NSRange(location: 0, length: editor.storage.length))
        editor.setNoteHighlights(["lease": lease])
        manager.ensureLayout(for: container)
        XCTAssertEqual((0..<manager.numberOfGlyphs).map { manager.location(forGlyphAt: $0) }, placesBefore, "no reflow")
        XCTAssertEqual(editor.storage.attributedSubstring(from: NSRange(location: 0, length: editor.storage.length)), attributesBefore,
                       "no attribute: restyling never drops it and the Markdown stays hidden as it was")
        XCTAssertEqual(editor.noteHighlight(for: NSRange(location: lease.location + 2, length: 0)), "lease")

        // Typing before, inside and after.
        editor.replace(NSRange(location: 2, length: 0), with: "My ", selecting: NSRange(location: 5, length: 0))
        XCTAssertEqual((editor.text as NSString).substring(with: editor.noteHighlights["lease"]!), "The lease ends in March")
        let inside = (editor.text as NSString).range(of: "ends in")
        editor.replace(NSRange(location: NSMaxRange(inside), length: 0), with: " late", selecting: NSRange(location: NSMaxRange(inside) + 5, length: 0))
        XCTAssertEqual((editor.text as NSString).substring(with: editor.noteHighlights["lease"]!), "The lease ends in late March")
        let end = NSMaxRange(editor.noteHighlights["lease"]!)
        editor.replace(NSRange(location: end, length: 0), with: "!", selecting: NSRange(location: end + 1, length: 0))
        XCTAssertEqual((editor.text as NSString).substring(with: editor.noteHighlights["lease"]!), "The lease ends in late March",
                       "typing right after it does not extend it")
        let whole = editor.noteHighlights["lease"]!
        editor.replace(whole, with: "", selecting: NSRange(location: whole.location, length: 0))
        XCTAssertEqual(editor.noteHighlights["lease"]?.length, 0, "deleted: nothing drawn")
        editor.load("# Another note\n", editable: true)
        XCTAssertTrue(editor.noteHighlights.isEmpty, "another note: none of this one's")
    }

    // MARK: Through the model

    func testHighlightingASelectionStoresItWithoutTouchingTheNoteAndRemoveTakesItAway() async throws {
        let (root, model) = try await model(notes: ["Garden/notes.md": Self.garden], open: "Garden/notes.md")
        let before = try Data(contentsOf: root.appendingPathComponent("Garden/notes.md"))
        model.editor.selection = range(model.editor.text, "The lease ends in March")
        XCTAssertEqual(model.selectionHighlightAction, .highlight)
        XCTAssertTrue(model.editor.canRunSelectionCommand(.highlight))
        XCTAssertFalse(model.editor.canRunSelectionCommand(.removeHighlight))
        model.editor.onSelectionCommand?(.highlight)
        let highlight = try XCTUnwrap(model.highlights.items.first)
        XCTAssertEqual(highlight.quote, "The lease ends in March")
        XCTAssertEqual(model.editor.noteHighlights[highlight.id], range(model.editor.text, "The lease ends in March"), "drawn at once")
        XCTAssertEqual(model.menuHighlightAction, .remove(highlight.id), "Edit › Remove Highlight with the caret at its end")
        await model.highlights.waitForWrites()
        model.flushSave()
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Garden/notes.md")), before, "the note's file is never touched")
        let file = try XCTUnwrap(HighlightStore.load(packageID: highlight.packageID, in: HighlightStore.root(in: root)))
        XCTAssertTrue(highlight.packageID.hasPrefix("note-"))
        XCTAssertEqual(file.highlights.map(\.id), [highlight.id])
        // A second one joins the same package; selecting inside the first offers Remove.
        model.editor.selection = range(model.editor.text, "every day")
        model.highlightSelection()
        XCTAssertEqual(Set(model.highlights.items.map(\.packageID)), [highlight.packageID], "one package per note")
        model.editor.selection = range(model.editor.text, "lease ends")
        XCTAssertEqual(model.selectionHighlightAction, .remove(highlight.id))
        model.toggleSelectionHighlight()
        XCTAssertNil(model.editor.noteHighlights[highlight.id], "no longer drawn")
        XCTAssertFalse(model.highlights.items.contains { $0.id == highlight.id })
        await model.highlights.waitForWrites()
        let after = try XCTUnwrap(HighlightStore.load(packageID: highlight.packageID, in: HighlightStore.root(in: root)))
        XCTAssertEqual(after.removed, [highlight.id], "tombstoned: it never comes back")
        // Marked again: a new highlight.
        model.editor.selection = range(model.editor.text, "The lease ends in March")
        model.highlightSelection()
        XCTAssertEqual(model.highlights.items.filter { $0.quote == "The lease ends in March" }.count, 1)
        XCTAssertNotEqual(model.highlights.items.first { $0.quote == "The lease ends in March" }?.id, highlight.id)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Garden/notes.md")), before)
    }

    func testNothingToHighlightInTheTrashMarkUpAPageOrAHighlightsNote() async throws {
        let (_, model) = try await model(notes: ["Garden/notes.md": Self.garden, "Highlights/garden-notes.md": "# Highlights: Garden notes\n\n> Quoted.\n"],
                                         open: "Highlights/garden-notes.md")
        model.editor.selection = range(model.editor.text, "Quoted")
        XCTAssertEqual(model.selectionHighlightAction, .none, "never a highlight of a highlights note")
        model.openNote("Garden/notes.md")
        try await until { model.openSheet?.path == "Garden/notes.md" }
        model.editor.selection = NSRange(location: 4, length: 0)
        XCTAssertEqual(model.selectionHighlightAction, .none, "a caret outside any highlight")
        model.editor.selection = range(model.editor.text, "lease")
        XCTAssertEqual(model.selectionHighlightAction, .highlight)
        model.openInsights()
        XCTAssertEqual(model.selectionHighlightAction, .none, "a page over the note")
    }

    func testEditedWordsAreSavedARenameIsFollowedAndAReopenDrawsItAgain() async throws {
        let (root, model) = try await model(notes: ["Garden/notes.md": Self.garden, "other.md": "# Other\n", "Yard/shed.md": "# Shed\n"], open: "Garden/notes.md")
        model.editor.selection = range(model.editor.text, "The lease ends in March")
        model.highlightSelection()
        let id = try XCTUnwrap(model.highlights.items.first?.id)
        await model.highlights.waitForWrites()
        // Typing before and inside it, then a save: the new words are stored.
        model.editor.replace(NSRange(location: 2, length: 0), with: "Our ", selecting: NSRange(location: 6, length: 0))
        let inside = (model.editor.text as NSString).range(of: "ends in")
        model.editor.replace(NSRange(location: NSMaxRange(inside), length: 0), with: " late",
                             selecting: NSRange(location: NSMaxRange(inside) + 5, length: 0))
        model.flushSave()
        await model.highlights.waitForWrites()
        XCTAssertEqual(model.highlights.items.first { $0.id == id }?.quote, "The lease ends in late March")
        let stored = HighlightStore.all(in: HighlightStore.root(in: root)).flatMap(\.highlights).first { $0.id == id }
        XCTAssertEqual(stored?.anchor?.quote, "The lease ends in late March")

        // Moved to another folder: it follows (remapConnection), and reopening draws it on its words.
        let sheet = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "Garden/notes.md" })
        model.move(sheet, to: "Yard")
        try await until { model.highlights.items.first { $0.id == id }?.notePath?.hasPrefix("Yard/") == true }
        let moved = try XCTUnwrap(model.highlights.items.first { $0.id == id }?.notePath)
        await model.highlights.waitForWrites()
        XCTAssertEqual(HighlightStore.all(in: HighlightStore.root(in: root)).flatMap(\.highlights).first { $0.id == id }?.notePath, moved)
        model.openNote("other.md")
        try await until { model.openSheet?.path == "other.md" }
        XCTAssertTrue(model.editor.noteHighlights.isEmpty)
        model.openNote(moved)
        try await until { model.openSheet?.path == moved }
        let drawn = try XCTUnwrap(model.editor.noteHighlights[id])
        XCTAssertEqual((model.editor.text as NSString).substring(with: drawn), "The lease ends in late March")
    }

    /// A project's Claude Code note: highlighted like a note; Claude Code rewriting it keeps the
    /// highlight while the words are there, and when they are gone it is kept but not drawn, marked
    /// on the Highlights page and removable there. Opening it from the page lands on the passage.
    func testAClaudeCodeNoteRewrittenOutsideKeepsOrOrphansItsHighlight() async throws {
        let project = "Projects/Pricing", path = "Projects/Pricing/Claude Code/olto.md"
        let original = "# Olto at 3995\n\nMargin holds at the new price, very comfortably.\n\nWrap attach rate rises to forty percent.\n"
        let (root, model) = try await model(notes: [ProjectFile.path(folder: project): ProjectFile.initial(name: "Pricing"), path: original,
                                                    "other.md": "# Other\n"], open: nil)
        let item = try XCTUnwrap(model.projectItems(project).first { $0.target == path })
        model.openProjectItem(item)
        try await until { model.openSheet?.path == path && model.editor.text == original }
        model.editor.selection = range(original, "Wrap attach rate rises")
        model.highlightSelection()
        let highlight = try XCTUnwrap(model.highlights.items.first)
        XCTAssertEqual(highlight.notePath, path)
        await model.highlights.waitForWrites()
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8), original, "the file untouched")

        // Claude Code rewrites it, keeping the words: still drawn on them.
        let kept = "# Olto at 3995 (v2)\n\nNew opening paragraph from Claude.\n\nWrap attach rate rises to forty percent, maybe more.\n"
        try writeOutside(root, path, kept)
        await model.refresh()
        try await until { model.editor.text == kept }
        let drawn = try XCTUnwrap(model.editor.noteHighlights[highlight.id])
        XCTAssertEqual((kept as NSString).substring(with: drawn), "Wrap attach rate rises")
        XCTAssertFalse(model.isOrphanedHighlight(highlight))

        // Opened from the Highlights page: the note, the caret at the passage, the highlight drawn.
        model.openHighlights()
        model.openHighlight(highlight)
        try await until { model.openSheet?.path == path && model.detailPage == nil }
        XCTAssertEqual(model.editor.selection, NSRange(location: drawn.location, length: 0))
        XCTAssertEqual(model.editor.noteHighlights[highlight.id], drawn)

        // Rewritten without the words: kept in the store, not drawn, marked on the page.
        let gone = "# Olto at 3995 (v3)\n\nMargin holds.\n\nAccessories carry the plan now.\n"
        try writeOutside(root, path, gone)
        await model.refresh()
        try await until { model.editor.text == gone }
        XCTAssertNil(model.editor.noteHighlights[highlight.id], "not drawn")
        XCTAssertTrue(model.highlights.items.contains { $0.id == highlight.id }, "never deleted")
        XCTAssertTrue(model.isOrphanedHighlight(highlight))
        model.removeHighlight(highlight)
        await model.highlights.waitForWrites()
        XCTAssertEqual(try HighlightStore.load(packageID: highlight.packageID, in: HighlightStore.root(in: root))?.removed, [highlight.id])
    }

    /// The library's page lists a selection's highlight once under its note with the Pencil's, and
    /// the Highlights folder writes it once, as it writes a Pencil highlight.
    func testTheLibraryPageAndTheHighlightsFolderIncludeItOnce() async throws {
        let (root, model) = try await model(notes: ["Garden/notes.md": Self.garden], open: "Garden/notes.md")
        // A Pencil highlight of the same note from Mark Up.
        let pencil = Highlight(id: Highlight.makeID(packageID: "pkg-1", page: 0, quote: "The garden needs water before noon"),
                               packageID: "pkg-1", notePath: "Garden/notes.md", documentTitle: nil, page: 0, paragraphLabel: "¶2",
                               paragraphID: nil, quote: "The garden needs water before noon", created: date)
        model.highlights.record([pencil], packageID: "pkg-1", replacing: false)
        await model.highlights.waitForWrites()
        model.editor.selection = range(model.editor.text, "The lease ends in March")
        model.highlightSelection()
        await model.highlights.waitForWrites()
        let selection = try XCTUnwrap(model.highlights.items.first { $0.isNoteSelection })
        let sources = HighlightSource.group(model.highlights.items)
        XCTAssertEqual(sources.count, 1, "one source: the note")
        XCTAssertEqual(sources.first?.highlights.map(\.id).sorted(), [pencil.id, selection.id].sorted())
        let note = try String(contentsOf: root.appendingPathComponent("Highlights/garden-notes.md"), encoding: .utf8)
        let day = BookNoteExport.defaultDate(selection.created)
        XCTAssertTrue(note.contains("> The lease ends in March\n>\n> — ¶3 · \(day)\n"), note)
        XCTAssertEqual(note.components(separatedBy: "The lease ends in March").count, 2, "written once")
        XCTAssertEqual(model.saveAllHighlightsToFolder().written, 0, "Save All finds it already written")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("Highlights/garden-notes.md"), encoding: .utf8), note)
        XCTAssertTrue(model.isExcludedFromAI("Highlights/garden-notes.md"), "the same privacy as every highlights note")
    }

    func testTheMacMenusOfferHighlightAndRemoveHighlight() async throws {
        let (_, model) = try await model(notes: ["Garden/notes.md": Self.garden], open: "Garden/notes.md")
        let view = try XCTUnwrap(model.editor.textView as? EditorTextView)
        model.editor.selection = range(model.editor.text, "The lease ends")
        // A right-click on the selected words (as the writer does).
        func click(on words: String) throws -> NSEvent {
            let rect = try XCTUnwrap(model.editor.firstLineRect(of: range(model.editor.text, words)))
            let point = view.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
            return try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                                    windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0,
                                                    clickCount: 1, pressure: 1))
        }
        let event = try click(on: "The lease ends")
        let menu = try XCTUnwrap(view.menu(for: event))
        XCTAssertTrue(menu.items.contains { $0.title == "Highlight" })
        XCTAssertFalse(menu.items.contains { $0.title == "Remove Highlight" })
        model.highlightSelection()
        // A right-click on the highlight with the caret elsewhere: the caret goes there, Remove Highlight.
        model.editor.selection = NSRange(location: 3, length: 0)
        let again = try XCTUnwrap(view.menu(for: try click(on: "lease")))
        XCTAssertTrue(again.items.contains { $0.title == "Remove Highlight" })
        XCTAssertFalse(again.items.contains { $0.title == "Highlight" })
        XCTAssertEqual(AppShortcut.highlight.display, "⇧⌘H")
    }

    // MARK: Helpers

    private func tempRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ecpad-note-highlights-\(UUID().uuidString)", isDirectory: true)
        roots.append(root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func hostedWindow(_ editor: EditorController) -> NSWindow {
        let scroll = editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        windows.append(window)
        return window
    }

    func model(notes: [String: String], open: String?) async throws -> (URL, AppModel) {
        let root = try tempRoot()
        let support = root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-support")
        roots.append(support)
        for (path, text) in notes {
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
        _ = hostedWindow(model.editor)
        await model.openLibrary(root, persist: false)
        try await until { !model.snapshot.sheets.isEmpty }
        if let open {
            model.openNote(open)
            try await until { model.openSheet?.path == open && model.editor.text == notes[open] }
        }
        return (root, model)
    }

    private func writeOutside(_ root: URL, _ path: String, _ text: String) throws {
        let url = root.appendingPathComponent(path)
        try Data(text.utf8).write(to: url)
        let later = (OwnWriteLedger.modificationDate(url) ?? Date()).addingTimeInterval(5)
        try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: url.path)
    }

    func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for model state", file: file, line: line)
    }
}
