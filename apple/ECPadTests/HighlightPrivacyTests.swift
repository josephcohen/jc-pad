import XCTest

/// Highlights notes (other people's words) stay ordinary notes for browsing, editing and text
/// search, but every reader of the owner's thinking leaves them out (`NoteProvenance`): Library
/// AI and Insights, related notes, Claude's reading and its linked candidates, margin notes,
/// all-notes analysis, project draft and synthesis material (My Doc included), project
/// suggestions, kinds and tags, Personal OS activities and the dating export, whose automatic
/// sources can't bring them back. In `Highlights/`, moved elsewhere (the record), or a book's
/// earlier note in Unfiled (its state). Never marked as Claude's. Temp libraries only.
@MainActor
final class HighlightPrivacyTests: XCTestCase {
    private var root: URL!
    private var library: URL { root.appendingPathComponent("library") }
    private let highlightPaths: Set<String> = ["Highlights/book.md", "Highlights/Archive/article.md", "Archive/moved-quotes.md", "saved-book.md"]

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-highlight-privacy-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func fixture(project: Bool = false) async throws -> AppModel {
        let support = root.appendingPathComponent("support")
        let notes = [
            "mine.md": "# My writing\n\nMy own thinking. See [Quotes](Highlights/book.md) and [Moved](Archive/moved-quotes.md).\n",
            "Highlights/book.md": "# Highlights: Book\n\n> QUOTED ORCHARD WORDS\n>\n> — Chapter One · Nov 12, 2026\n",
            "Highlights/Archive/article.md": "# Highlights: Article\n\n> QUOTED RIVER WORDS\n",
            "saved-book.md": "# Earlier book note\n\n> QUOTED MOUNTAIN WORDS\n",
            "Archive/moved-quotes.md": "# Highlights: Moved\n\n> QUOTED FOREST WORDS\n"
        ]
        for (path, text) in notes {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        var record = HighlightNoteRecord()
        record.sources["note:gone.md"] = .init(note: "Archive/moved-quotes.md", title: "Moved")
        try HighlightNoteStore.write(record, in: library)
        var book = BookState(bookID: "b1", title: "Earlier", author: "", path: "Books/earlier.epub")
        book.note = BookNoteRecord(path: "saved-book.md", exported: [])
        try BookStore.write(book, in: BookStore.root(in: library))
        if project {
            try ProjectPageTests.writeProject(library, name: "Deal", entries: [("mine.md", .notes), ("Highlights/book.md", .notes)])
            let path = ProjectFile.path(folder: ProjectPageTests.deal)
            let url = library.appendingPathComponent(path)
            let text = try String(contentsOf: url, encoding: .utf8)
            try Data(ProjectFile.settingMyDoc("Highlights/book.md", in: text, path: path).utf8).write(to: url)
        }
        let suite = "ec-highlight-privacy-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let ai = LibraryAIController(requestProvider: { _ in nil }, location: { _ in support.appendingPathComponent("ai/index.json") }, defaults: defaults)
        let dating = DatingExportController(location: { _ in support.appendingPathComponent("dating.json") }, readToken: { _ in nil })
        let model = AppModel(lock: AppLock(enabled: false),
                             granola: GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("granola.json")),
                             connectionURL: { _ in support.appendingPathComponent("connections.json") }, libraryAI: ai, datingExport: dating,
                             pinsURL: { _ in support.appendingPathComponent("pins.json") }, journalURL: { _ in support.appendingPathComponent("journal.json") },
                             openLoopsURL: { _ in support.appendingPathComponent("loops.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel(); model.libraryAI.reading.cancel(); model.personalOSActivities.cancel() }
        await model.openLibrary(library, persist: false)
        for _ in 0..<300 where !(model.snapshot.sheets.count >= 5 && model.isExcludedFromAI("saved-book.md")) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(model.isExcludedFromAI("saved-book.md"), "a book's earlier note, from its state")
        return model
    }

    func testHighlightsNotesAreOrdinarySearchableNotesButNeverAIInput() async throws {
        let model = try await fixture()
        XCTAssertTrue(highlightPaths.isSubset(of: Set(model.snapshot.sheets.map(\.path))), "ordinary notes in the library")
        XCTAssertEqual(model.snapshot.search("ORCHARD").map(\.sheet.path), ["Highlights/book.md"], "text search finds the quotes")
        XCTAssertEqual(model.snapshot.search("FOREST").map(\.sheet.path), ["Archive/moved-quotes.md"])
        for path in highlightPaths {
            XCTAssertTrue(model.isExcludedFromAI(path), path)
            XCTAssertFalse(model.isClaudeWritten(path), "\(path): never marked as Claude's (no badge, no Mark as Mine)")
            XCTAssertTrue(model.libraryAI.margins.excluded(path), "\(path): margin notes")
            XCTAssertTrue(model.libraryAI.reading.isExcluded(path), "\(path): Claude's reading")
            XCTAssertTrue(model.projectSuggestions.excluded(path), "\(path): project suggestions")
        }
        XCTAssertFalse(model.isExcludedFromAI("mine.md"))
        XCTAssertTrue(model.libraryAI.notePaths.isDisjoint(with: highlightPaths), "Library AI's index, which Insights reads")
        XCTAssertTrue(model.libraryAI.notePaths.contains("mine.md"))
        XCTAssertTrue(Set(model.analysisLibraryNotes().map(\.path)).isDisjoint(with: highlightPaths), "all-notes analysis")
        let mine = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "mine.md" })
        XCTAssertTrue(model.readingContext(path: "mine.md", text: mine.content).candidates.isEmpty, "a link never pulls the quotes in")
        XCTAssertTrue(highlightPaths.isSubset(of: model.aiExcludedPaths), "Personal OS activities and the dating export take this set")
        XCTAssertFalse(model.aiExcludedPaths.contains("mine.md"))
        XCTAssertEqual(PersonalOSActivitiesController.fingerprint(model.snapshot, excluded: model.aiExcludedPaths),
                       PersonalOSActivitiesController.fingerprint({ var only = model.snapshot; only.sheets.removeAll { $0.path != "mine.md" }; return only }(),
                                                                  excluded: []),
                       "activities read only the owner's note")
    }

    func testProjectMaterialAndSynthesisLeaveThemOutMyDocIncluded() async throws {
        let model = try await fixture(project: true)
        let input = try XCTUnwrap(model.projectSynthesisInput(ProjectPageTests.deal))
        XCTAssertFalse(input.items.contains { ($0.text ?? "").contains("QUOTED") })
        XCTAssertTrue(input.items.contains { ($0.text ?? "").contains("My own thinking") })
        XCTAssertNil(input.myDoc, "a highlights note chosen as My Doc is not read either")
        let material = try XCTUnwrap(model.projectMaterial(ProjectPageTests.deal))
        XCTAssertFalse(material.notes.contains { $0.text.contains("QUOTED") }, "Draft with Claude and the project box")
        XCTAssertTrue(material.notes.contains { $0.text.contains("My own thinking") })
        XCTAssertFalse(model.projectKindCandidates().flatMap { $0 }.contains { $0.excerpt.contains("QUOTED") }, "kinds")
        XCTAssertFalse(model.projectTagCandidates().flatMap(\.items).contains { $0.excerpt.contains("QUOTED") }, "tags")
    }

    func testTheDatingExportNeverSendsThemEvenAsAnAutomaticSource() async throws {
        let model = try await fixture()
        let dating = model.datingExport
        dating.setSelected("Highlights", folder: true, selected: true)
        dating.setSelected("Archive", folder: true, selected: true)
        dating.setSelected("saved-book.md", folder: false, selected: true)
        for path in highlightPaths { XCTAssertFalse(dating.isSelected(path), "\(path): a folder or note choice can't send it") }
        // The strict set wins over an automatic source (the journal, a therapy note).
        let controller = DatingExportController(location: { _ in self.root.appendingPathComponent("dating-2.json") }, readToken: { _ in nil })
        controller.update(snapshot: model.snapshot, library: library, unlocked: true, excluded: [],
                          automatic: ["Highlights/book.md", "mine.md"], neverExported: model.aiExcludedPaths)
        XCTAssertFalse(controller.isSelected("Highlights/book.md"))
        XCTAssertTrue(controller.isSelected("mine.md"))
    }
}
