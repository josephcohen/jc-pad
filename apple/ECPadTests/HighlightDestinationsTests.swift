import AppKit
import XCTest

/// Where highlights go (2026-11-13): a highlight on a project's item goes onto that project's
/// Highlights page only, never also into the Highlights folder (Eddie: “why are they all separate
/// notes here”); a page's build-145 blocks become excerpt boxes once; All Notes leaves the
/// Highlights folder's notes out (“i dont want to see that in all notes tho”). Temp folders only.
@MainActor
final class HighlightDestinationsTests: XCTestCase {
    private var root: URL!
    private var savedAutoSave: Any?
    private let date = Date(timeIntervalSince1970: 1_794_400_000)

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-highlight-dest-\(UUID().uuidString)")
        savedAutoSave = UserDefaults.standard.object(forKey: HighlightNotesController.autoSaveKey)
        UserDefaults.standard.removeObject(forKey: HighlightNotesController.autoSaveKey)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        if let savedAutoSave { UserDefaults.standard.set(savedAutoSave, forKey: HighlightNotesController.autoSaveKey) }
        else { UserDefaults.standard.removeObject(forKey: HighlightNotesController.autoSaveKey) }
        super.tearDown()
    }

    private func highlight(_ quote: String, note: String, package: String, paragraph: String = "¶2", seconds: TimeInterval = 0) -> Highlight {
        Highlight(id: Highlight.makeID(packageID: package, page: 0, quote: quote), packageID: package, notePath: note,
                  documentTitle: nil, page: 0, paragraphLabel: paragraph, paragraphID: nil, quote: quote, created: date.addingTimeInterval(seconds))
    }

    private func write(_ path: String, _ text: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func text(_ path: String) throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
    private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    /// `Work/price.md` in “Olto” and “Deal”, `Work/margin.md` in “Olto”, `Garden/notes.md` in none.
    private func makeModel(extra: [String: String] = [:]) async throws -> AppModel {
        let notes = ["Work/price.md": "# Price\n\nThe price lands at 3,995.\n\nAttach rises.\n",
                     "Work/margin.md": "# Margin\n\nMargin holds.\n",
                     "Garden/notes.md": "# Garden notes\n\nThe garden needs water.\n"].merging(extra) { $1 }
        for (path, body) in notes { try write(path, body) }
        try ProjectPageTests.writeProject(root, name: "Olto", entries: [("Work/price.md", .notes), ("Work/margin.md", .notes)])
        try ProjectPageTests.writeProject(root, name: "Deal", entries: [("Work/price.md", .notes)])
        let support = root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-support")
        addTeardownBlock { try? FileManager.default.removeItem(at: support) }
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude.json") }, draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel(); model.highlightNotes.cancelRetries() }
        await model.openLibrary(root, persist: false)
        try await until { model.snapshot.sheets.count >= notes.count && model.project("Projects/Olto") != nil && model.project("Projects/Deal") != nil }
        return model
    }

    private func persist(_ model: AppModel, _ found: [Highlight], package: String) async {
        model.highlights.record(found, packageID: package, replacing: false)
        await model.highlights.waitForWrites()
    }

    // MARK: I. A project's item: its project's page only

    func testAProjectSourceGoesOnItsPagesOnlyAndAnOtherSourceToTheFolder() async throws {
        let model = try await makeModel()
        XCTAssertTrue(model.highlightNotes.autoSave, "the folder export is on")
        // In one project.
        await persist(model, [highlight("Margin holds.", note: "Work/margin.md", package: "pkg-m")], package: "pkg-m")
        XCTAssertTrue(try text("Projects/Olto/Highlights.md").contains("> Margin holds."))
        XCTAssertFalse(exists("Highlights"), "no Highlights-folder note for a project's item")
        // In two projects: both pages, still no folder note.
        await persist(model, [highlight("The price lands at 3,995.", note: "Work/price.md", package: "pkg-p")], package: "pkg-p")
        XCTAssertTrue(try text("Projects/Olto/Highlights.md").contains("> The price lands at 3,995."))
        XCTAssertTrue(try text("Projects/Deal/Highlights.md").contains("> The price lands at 3,995."))
        XCTAssertFalse(exists("Highlights"))
        // Save All follows the same rule.
        XCTAssertEqual(model.saveAllHighlightsToFolder().written, 0)
        XCTAssertFalse(exists("Highlights"))
        // A note in no project: the folder note as before, and no project page gets it.
        await persist(model, [highlight("The garden needs water.", note: "Garden/notes.md", package: "pkg-g")], package: "pkg-g")
        XCTAssertTrue(try text("Highlights/garden-notes.md").hasPrefix("# Highlights: Garden notes\n\n> The garden needs water."))
        XCTAssertFalse(try text("Projects/Olto/Highlights.md").contains("garden"))
        XCTAssertNil(model.errorMessage)
    }

    /// A note highlighted before it joined a project keeps its folder note: nothing is added to
    /// it for the project's later highlights, it is never rewritten, and removing the earlier
    /// highlight still takes its untouched block out.
    func testAnExistingFolderNoteIsLeftAloneButStillLosesARemovedBlock() async throws {
        let model = try await makeModel(extra: ["Work/loose.md": "# Loose\n\nFirst thought.\n\nSecond thought.\n"])
        let first = highlight("First thought.", note: "Work/loose.md", package: "pkg-l")
        await persist(model, [first], package: "pkg-l")
        let folderNote = "Highlights/loose.md"
        let written = try Data(contentsOf: root.appendingPathComponent(folderNote))
        model.addNoteToProject(folder: "Projects/Olto", notePath: "Work/loose.md")
        try await until { model.projectItems("Projects/Olto").contains { $0.target == "Work/loose.md" } }

        let second = highlight("Second thought.", note: "Work/loose.md", package: "pkg-l", paragraph: "¶3", seconds: 60)
        await persist(model, [first, second], package: "pkg-l")
        XCTAssertTrue(try text("Projects/Olto/Highlights.md").contains("> Second thought."))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(folderNote)), written, "the folder note is not appended to")
        XCTAssertEqual(model.saveAllHighlightsToFolder().written, 0)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(folderNote)), written, "nor by Save All")

        model.removeHighlight(try XCTUnwrap(model.highlights.items.first { $0.id == first.id }))
        await model.highlights.waitForWrites()
        XCTAssertFalse(try text(folderNote).contains("First thought."), "an untouched block still goes with its highlight")
        XCTAssertTrue(exists(folderNote), "the note itself stays")
    }

    // MARK: II. Build 145's blocks become boxes

    /// Build 145's block, exactly as it wrote it (`ProjectHighlightsPage.block` before the box).
    private func legacyBlock(_ highlight: Highlight, itemTitle: String, target: String, page: String) -> String {
        let body: String
        switch HighlightContent(highlight.quote) {
        case .prose(let text): body = "> " + text
        case .table(let text): body = text
        case .picture: body = highlight.quote
        }
        let label = [itemTitle, highlight.paragraphLabel ?? "", BookNoteExport.defaultDate(highlight.created)].filter { !$0.isEmpty }.joined(separator: " · ")
        let escaped = label.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
        let words = TextFragment.words(highlight.anchor?.quote ?? highlight.quote)
        return body + "\n\n— [" + escaped + "](" + ProjectHighlightsPage.link(to: target, from: page, words: words) + ")\n"
    }

    private static let table = "| Price | Margin |\n| --- | --- |\n| 3,495 | 31% |\n| 3,995 | 38% |"

    func testAFirstFormatBlockBecomesExactlyTheBoxTodaysBuilderWrites() {
        let page = "Projects/Olto/Highlights.md"
        for (quote, title, target) in [("The price lands at 3,995.", "Price [draft]", "Work/price.md"),
                                       (Self.table, "Olto margin at $3,495", "Projects/Olto/Claude Code/olto margin.md"),
                                       ("One ==marked== word.", "Price", "Work/price.md")] {
            let mark = highlight(quote, note: target, package: "pkg")
            let old = legacyBlock(mark, itemTitle: title, target: target, page: page)
            XCTAssertEqual(ProjectHighlightsPage.boxed(legacy: old),
                           ProjectHighlightsPage.block(mark, itemTitle: title, target: target, page: page), quote)
        }
        let box = ProjectHighlightsPage.block(highlight("x", note: "Work/price.md", package: "pkg"), itemTitle: "Price", target: "Work/price.md", page: page)
        XCTAssertNil(ProjectHighlightsPage.boxed(legacy: box), "a box is never converted again")
        XCTAssertNil(ProjectHighlightsPage.boxed(legacy: "Just my words.\n"))
    }

    func testTheMigrationConvertsUntouchedBlocksLeavesEditedOnesAndIsIdempotent() {
        let page = "Projects/Olto/Highlights.md"
        let a = highlight("The price lands at 3,995.", note: "Work/price.md", package: "pkg")
        let b = highlight(Self.table, note: "Work/price.md", package: "pkg", paragraph: "¶4")
        let c = highlight("Attach rises.", note: "Work/price.md", package: "pkg", paragraph: "¶3")
        let d = highlight("Margin holds.", note: "Work/margin.md", package: "pkg")
        let oldA = legacyBlock(a, itemTitle: "Price", target: "Work/price.md", page: page)
        let oldB = legacyBlock(b, itemTitle: "Price", target: "Work/price.md", page: page)
        let oldC = legacyBlock(c, itemTitle: "Price", target: "Work/price.md", page: page)
        let boxD = ProjectHighlightsPage.block(d, itemTitle: "Margin", target: "Work/margin.md", page: page)
        let editedC = oldC.replacingOccurrences(of: "Attach rises.", with: "Attach rises (my note).")
        // A page that mixes both formats, an edited block and his own words.
        let text = "# Olto · Highlights\n\n## Price\n\n" + oldA + "\nMy words.\n\n" + oldB + "\n" + editedC + "\n## Margin\n\n" + boxD
        let blocks = ["k-a": oldA, "k-b": oldB, "k-c": oldC, "k-d": boxD]
        let migration = ProjectHighlightsPage.migration(text: text, blocks: blocks)
        XCTAssertEqual(Set(migration.converted.keys), ["k-a", "k-b"], "the edited block and the box are left")
        let after = NoteOutline.applying(migration.edits, to: text)
        let boxA = ProjectHighlightsPage.block(a, itemTitle: "Price", target: "Work/price.md", page: page)
        let boxB = ProjectHighlightsPage.block(b, itemTitle: "Price", target: "Work/price.md", page: page)
        XCTAssertEqual(after, "# Olto · Highlights\n\n## Price\n\n" + boxA + "\nMy words.\n\n" + boxB + "\n" + editedC + "\n## Margin\n\n" + boxD)
        XCTAssertEqual(migration.converted["k-a"], boxA)
        // Again, with the record as it now is: nothing.
        let again = ProjectHighlightsPage.migration(text: after, blocks: blocks.merging(migration.converted) { $1 })
        XCTAssertTrue(again.edits.isEmpty)
        XCTAssertTrue(again.converted.isEmpty)
    }

    /// Through the model: opening the page converts it and records that it ran; a page already in
    /// boxes (his, converted by hand) comes through byte for byte.
    func testOpeningAPageBoxesItOnceAndAConvertedPageIsANoOp() async throws {
        let model = try await makeModel()
        let page = "Projects/Olto/Highlights.md", deal = "Projects/Deal/Highlights.md"
        let a = highlight("The price lands at 3,995.", note: "Work/price.md", package: "pkg")
        let b = highlight(Self.table, note: "Work/price.md", package: "pkg", paragraph: "¶4")
        let oldA = legacyBlock(a, itemTitle: "Price", target: "Work/price.md", page: page)
        let oldB = legacyBlock(b, itemTitle: "Price", target: "Work/price.md", page: page)
        let boxA = ProjectHighlightsPage.block(a, itemTitle: "Price", target: "Work/price.md", page: deal)
        try write(page, "# Olto · Highlights\n\n## Price\n\n" + oldA + "\n" + oldB)
        try write(deal, "# Deal · Highlights\n\n## Price\n\n" + boxA)
        var record = HighlightNoteRecord()
        record.backfilled = ["Projects/Olto", "Projects/Deal"]
        record.written["Projects/Olto|a"] = .init(source: "Projects/Olto", note: page, block: oldA)
        record.written["Projects/Olto|b"] = .init(source: "Projects/Olto", note: page, block: oldB)
        record.written["Projects/Deal|a"] = .init(source: "Projects/Deal", note: deal, block: boxA)
        try HighlightNoteStore.write(record, in: root, relativePath: ProjectHighlightsPage.recordPath)
        await model.refresh()
        let dealBytes = try Data(contentsOf: root.appendingPathComponent(deal))

        model.openProjectHighlightsPage("Projects/Olto")
        try await until { model.openSheet?.path == page }
        let boxB = ProjectHighlightsPage.block(b, itemTitle: "Price", target: "Work/price.md", page: page)
        let converted = "# Olto · Highlights\n\n## Price\n\n" + ProjectHighlightsPage.block(a, itemTitle: "Price", target: "Work/price.md", page: page) + "\n" + boxB
        XCTAssertEqual(try text(page), converted)
        var saved = try HighlightNoteStore.load(in: root, relativePath: ProjectHighlightsPage.recordPath)
        XCTAssertEqual(saved.written["Projects/Olto|b"]?.block, boxB)
        XCTAssertEqual(saved.boxed, ["Projects/Olto"])

        model.openProjectHighlightsPage("Projects/Deal")
        try await until { model.openSheet?.path == deal }
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(deal)), dealBytes, "already boxes: untouched")
        saved = try HighlightNoteStore.load(in: root, relativePath: ProjectHighlightsPage.recordPath)
        XCTAssertEqual(saved.written["Projects/Deal|a"]?.block, boxA)
        XCTAssertEqual(Set(saved.boxed ?? []), ["Projects/Olto", "Projects/Deal"])
        model.openProjectHighlightsPage("Projects/Olto")
        XCTAssertEqual(try text(page), converted, "once")
    }

    // MARK: III. All Notes

    func testAllNotesLeavesTheHighlightsFolderOutAndTheFolderAndSearchKeepIt() async throws {
        let model = try await makeModel(extra: ["Highlights/garden-notes.md": "# Highlights: Garden notes\n\n> The garden needs water.\n"])
        model.selectScope(.all)
        XCTAssertFalse(model.scopedSheets.contains { $0.path == "Highlights/garden-notes.md" })
        XCTAssertTrue(model.scopedSheets.contains { $0.path == "Garden/notes.md" })
        XCTAssertFalse(model.recentSections().flatMap(\.sheets).contains { $0.path.hasPrefix("Highlights/") }, "the list All Notes shows")
        model.selectScope(.folder("Highlights"))
        XCTAssertEqual(model.scopedSheets.map(\.path), ["Highlights/garden-notes.md"])
        XCTAssertTrue(model.searchResults("Highlights: Garden").contains { $0.sheet.path == "Highlights/garden-notes.md" })
        XCTAssertTrue(exists("Highlights/garden-notes.md"))
    }
}
