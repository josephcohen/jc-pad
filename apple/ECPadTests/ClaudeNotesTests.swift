import AppKit
import SwiftUI
import XCTest

/// Notes Claude wrote (`ClaudeNoteLedger`, `NoteProvenance`): the ledger follows renames, moves,
/// Trash and restore and forgets notes deleted from the Trash; a Claude-written note stays out of
/// Library AI's index, margin notes, Claude's reading and its candidates, related notes, note
/// activities and the dating export, while text search still finds it; marking it as the owner's
/// lets everything read it again. Synthetic notes in a temp library; fake models only.
@MainActor
final class ClaudeNotesTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-claude-notes-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    func testTheLedgerKeepsPathsOnlyAndFollowsMoves() throws {
        let url = root.appendingPathComponent("support/claude-notes.json")
        let ledger = ClaudeNoteLedger(url: url)
        XCTAssertTrue(ledger.paths.isEmpty, "a missing file is an empty ledger")
        try ledger.set("Deal/memo.md", written: true)
        try ledger.set("Deal/Research/numbers.md", written: true)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), #"{"paths":["Deal\/Research\/numbers.md","Deal\/memo.md"]}"#)
        try ledger.remap(from: "Deal/memo.md", to: "Deal/board-memo.md")
        try ledger.remap(from: "Deal", to: "Bridge", descendants: true)
        XCTAssertEqual(ledger.paths, ["Bridge/board-memo.md", "Bridge/Research/numbers.md"])
        try ledger.remap(from: "Bridge/board-memo.md", to: GroupID.trash + "/board-memo.md")
        try ledger.clearTrash()
        XCTAssertEqual(ClaudeNoteLedger(url: url).paths, ["Bridge/Research/numbers.md"], "reloaded from disk")
        try ledger.set("Bridge/Research/numbers.md", written: false)
        XCTAssertTrue(ClaudeNoteLedger(url: url).paths.isEmpty)
        try Data("not json".utf8).write(to: url)
        XCTAssertTrue(ClaudeNoteLedger(url: url).paths.isEmpty, "an unreadable file excludes nothing")
        XCTAssertEqual(ClaudeNoteLedger.url(for: URL(fileURLWithPath: "/tmp/lib")).lastPathComponent, "claude-notes.json")
        XCTAssertEqual(ClaudeNoteLedger.url(for: URL(fileURLWithPath: "/tmp/lib")).deletingLastPathComponent(),
                       URL(fileURLWithPath: "/tmp/lib/.ecpad", isDirectory: true), "inside the shared dotfolder")
        XCTAssertEqual(ClaudeNoteLedger.legacyURL(for: URL(fileURLWithPath: "/tmp/lib")).deletingLastPathComponent(),
                       LibraryAIController.defaultURL(for: URL(fileURLWithPath: "/tmp/lib")).deletingLastPathComponent())
    }

    func testSharedLedgerUnionsLegacyOnceThenRemapsAndClearsWithoutResurrectingMarks() throws {
        let library = root.appendingPathComponent("library", isDirectory: true)
        let shared = ClaudeNoteLedger.url(for: library)
        let legacy = root.appendingPathComponent("support/claude-notes.json")
        try FileManager.default.createDirectory(at: shared.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"paths":["shared.md","Work/memo.md"]}"#.utf8).write(to: shared)
        try Data(#"{"paths":["legacy.md","Work/memo.md"]}"#.utf8).write(to: legacy)

        let first = ClaudeNoteLedger(url: shared, merging: legacy, writeShared: writeTestFile)
        XCTAssertEqual(first.paths, ["legacy.md", "shared.md", "Work/memo.md"])
        try first.refreshSharedIfAvailable()
        try first.remap(from: "Work", to: "Archive", descendants: true)
        try first.set("legacy.md", written: false)
        try first.remap(from: "shared.md", to: GroupID.trash + "/shared.md")
        try first.clearTrash()
        XCTAssertEqual(first.paths, ["Archive/memo.md"])

        // The legacy mirror still has a migration marker, so an older path cannot be unioned again.
        let reopened = ClaudeNoteLedger(url: shared, merging: legacy, writeShared: writeTestFile)
        XCTAssertEqual(reopened.paths, ["Archive/memo.md"])
        XCTAssertTrue(try String(contentsOf: legacy, encoding: .utf8).contains(#""sharedMigration":true"#))
    }

    func testSharedLedgerRequestsAnICloudPlaceholderBeforeUsingIt() throws {
        let library = root.appendingPathComponent("library", isDirectory: true)
        let shared = ClaudeNoteLedger.url(for: library)
        let legacy = root.appendingPathComponent("support/claude-notes.json")
        let placeholder = shared.deletingLastPathComponent().appendingPathComponent(".claude-notes.json.icloud")
        try FileManager.default.createDirectory(at: placeholder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: placeholder)
        try Data(#"{"paths":["local.md"]}"#.utf8).write(to: legacy)
        var requested: URL?

        let ledger = ClaudeNoteLedger(url: shared, merging: legacy, requestDownload: { requested = $0 })
        XCTAssertEqual(ledger.paths, ["local.md"], "the visible legacy mark is kept while iCloud downloads")
        XCTAssertEqual(requested, shared)
        XCTAssertFalse(FileManager.default.fileExists(atPath: shared.path), "never overwrite an undownloaded shared file")
        XCTAssertThrowsError(try ledger.set("new.md", written: true))
    }

    private func writeTestFile(_ data: Data, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    private func makeModel(ai: LibraryAIController? = nil, notes: [String: String]) async throws -> AppModel {
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        for (path, text) in notes {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let model = AppModel(lock: AppLock(enabled: false), granola: GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("granola.json")),
                             connectionURL: { _ in support.appendingPathComponent("connections.json") }, libraryAI: ai,
                             pinsURL: { _ in support.appendingPathComponent("pins.json") }, journalURL: { _ in support.appendingPathComponent("journal.json") },
                             openLoopsURL: { _ in support.appendingPathComponent("loops.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel(); model.libraryAI.reading.cancel() }
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count >= notes.count }
        return model
    }

    private func meta(_ model: AppModel, _ path: String) throws -> SheetMeta {
        try XCTUnwrap((model.snapshot.sheets + model.snapshot.trash).first { $0.path == path }, path)
    }

    func testTheFlagFollowsRenameMoveTrashAndRestoreAndEmptyTrashDropsIt() async throws {
        let model = try await makeModel(notes: ["memo.md": "# Memo\n\nClaude's words.", "Deal/kickoff.md": "# Kickoff\n\nMine.",
                                                "other.md": "# Other\n\nAlso Claude's."])
        XCTAssertFalse(model.isClaudeWritten("memo.md"))
        model.markClaudeWritten("memo.md", true)
        XCTAssertTrue(model.isClaudeWritten("memo.md"))
        XCTAssertFalse(model.isClaudeWritten("Deal/kickoff.md"))

        model.move(try meta(model, "memo.md"), to: "Deal")
        try await until { model.snapshot.contains("Deal/memo.md") }
        XCTAssertTrue(model.isClaudeWritten("Deal/memo.md"), "moved")
        XCTAssertFalse(model.isClaudeWritten("memo.md"))

        model.rename(try meta(model, "Deal/memo.md"))
        try XCTUnwrap(model.prompt).action("Board Memo")
        try await until { model.snapshot.contains("Deal/board-memo.md") }
        XCTAssertTrue(model.isClaudeWritten("Deal/board-memo.md"), "renamed")

        model.trash(try meta(model, "Deal/board-memo.md"))
        try await until { model.snapshot.trash.contains { $0.path.hasSuffix("board-memo.md") } }
        let trashed = try XCTUnwrap(model.snapshot.trash.first { $0.path.hasSuffix("board-memo.md") }?.path)
        XCTAssertTrue(model.isClaudeWritten(trashed), "trashed")
        model.restore(path: trashed)
        try await until { model.snapshot.contains("board-memo.md") }
        XCTAssertTrue(model.isClaudeWritten("board-memo.md"), "restored (to the Inbox)")

        model.duplicate(try meta(model, "board-memo.md"))
        try await until { model.snapshot.sheets.count == 4 }
        let copy = try XCTUnwrap(model.snapshot.sheets.first { !["board-memo.md", "Deal/kickoff.md", "other.md"].contains($0.path) }?.path)
        XCTAssertTrue(model.isClaudeWritten(copy), "a copy of Claude's text is Claude's")

        // Deleted from the Trash: forgotten.
        model.markClaudeWritten("other.md", true)
        model.trash(try meta(model, "other.md"))
        try await until { model.snapshot.trash.contains { $0.path.hasSuffix("other.md") } }
        XCTAssertEqual(model.claudeWrittenPaths.count, 3)
        model.emptyTrash()
        try await until { model.snapshot.trash.isEmpty }
        XCTAssertEqual(model.claudeWrittenPaths, ["board-memo.md", copy])

        // Unmarked: the owner's.
        model.markClaudeWritten(copy, false)
        XCTAssertFalse(model.isClaudeWritten(copy))
        XCTAssertEqual(ClaudeNoteLedger(url: root.appendingPathComponent("support/claude-notes.json")).paths, ["board-memo.md"])
    }

    /// The index, related notes, the reading's candidates and the Claude tab leave a Claude-written
    /// note out; text search still finds it; marking it as the owner's brings it back.
    func testAClaudeWrittenNoteIsLeftOutOfEverythingThatReadsTheOwnersNotes() async throws {
        let support = root.appendingPathComponent("support")
        let suite = "ec-claude-notes-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let reader = ReadingTests.FakeReader()
        let ai = LibraryAIController(requestProvider: { role in
            role == .reading ? { system, input in try await reader.structured(system, input, nil) } : nil
        }, location: { _ in support.appendingPathComponent("index.json") }, defaults: defaults, readingDelay: .milliseconds(10), readingSaveDelay: .milliseconds(10))
        let garden = "# Garden\n\nA long walk to the allotment helped me plan the raised beds.\n\nSee [Budget](budget.md) and [March](Work/march.md).\n"
        let model = try await makeModel(ai: ai, notes: ["garden.md": garden].merging(ReadingTests.others) { a, _ in a })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroll = model.editor.makeScrollView()
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        defer { window.close() }
        XCTAssertEqual(ai.notePaths, ["garden.md", "budget.md", "Work/march.md"])

        // Claude wrote the budget: the index, the reading's candidates and Personal OS leave it out.
        model.markClaudeWritten("budget.md", true)
        XCTAssertEqual(ai.notePaths, ["garden.md", "Work/march.md"], "the corpus skips it")
        let context = model.readingContext(path: "garden.md", text: garden)
        XCTAssertEqual(context.candidates.map(\.path), ["Work/march.md"], "a linked Claude note is no candidate")
        XCTAssertEqual(model.snapshot.search("hose").map(\.sheet.path), ["budget.md"], "⌘K text search still finds it")

        // The Claude tab on that note: the message, no request; Mark as Mine reads it.
        model.selectedSheet = "budget.md"
        try await until { model.openSheet?.path == "budget.md" }
        XCTAssertTrue(model.relatedNotes().isEmpty)
        model.claudePaneShown(true)
        await ai.reading.finishPending()
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertTrue(reader.requests.isEmpty, "Claude does not read its own note")
        XCTAssertTrue(ai.reading.isExcluded("budget.md"))
        XCTAssertNil(ai.reading.reading(for: "budget.md"))
        XCTAssertTrue(ClaudeReadingView.claudeWroteMessage.hasPrefix("Claude wrote this note. Mark it as yours"))
        model.markClaudeWritten("budget.md", false)
        XCTAssertFalse(ai.reading.isExcluded("budget.md"))
        try await until { !reader.requests.isEmpty }
        await ai.reading.finishPending()
        XCTAssertEqual(reader.requests.count, 1, "marked as mine, it is read")
        XCTAssertEqual(ai.notePaths, ["garden.md", "budget.md", "Work/march.md"], "and indexed again")
        model.claudePaneShown(false)
    }

    /// Margin notes: no request for a Claude-written note, and saved comments are not shown; once
    /// it is the owner's, the open note is asked again and its comments show.
    func testMarginNotesSkipAClaudeWrittenNote() async throws {
        let directory = root.appendingPathComponent("margins")
        let fake = MarginNotesControllerTests.FakeClaude()
        let margins = MarginNotesController(delay: .milliseconds(10))
        margins.configure(requestProvider: { _ in fake.structured }, persona: { .default }, model: { "claude-sonnet-5-5" }, allowed: { true })
        margins.load(directory: directory)
        var claude = true
        margins.excluded = { _ in claude }
        let path = MarginParagraphsTests.path, text = MarginParagraphsTests.note
        margins.noteOpened(path: path, text: text)
        await margins.finishPending()
        margins.sweep([(path: "other.md", text: text)])
        await margins.finishSweep()
        XCTAssertTrue(fake.margins.isEmpty, "no request for Claude's notes")

        claude = false
        margins.settingsChanged()
        await margins.finishPending()
        XCTAssertEqual(fake.margins.count, 1)
        XCTAssertEqual(margins.visibleComments(path).count, 1)
        claude = true
        XCTAssertTrue(margins.visibleComments(path).isEmpty, "a saved comment is not shown on Claude's note")
        XCTAssertTrue(margins.hiddenComments(path).isEmpty)
    }

    /// `drawer-claude-tag-light.png`: a dated list with one Claude-written row showing the muted tag;
    /// the footer line and what VoiceOver hears.
    func testTheDrawerTagsClaudesNotes() async throws {
        let model = try await makeModel(notes: ["im-2026-thinking.md": "# IM 2026 Thinking\n\nMine.",
                                                "im-2026-thoughts-ai.md": "# IM 2026 Thoughts [AI]\n\nClaude's.",
                                                "im-2026-thoughts.md": "# IM 2026 Thoughts\n\nMine too."])
        model.markClaudeWritten("im-2026-thoughts-ai.md", true)
        XCTAssertEqual(DrawerAccessibility.label("IM 2026 Thoughts [AI]", claude: true), "IM 2026 Thoughts [AI], written by Claude")
        XCTAssertEqual(DrawerAccessibility.label("IM 2026 Thoughts", claude: false), "IM 2026 Thoughts")
        let now = Date()
        XCTAssertEqual(NoteDates.label(created: nil, edited: now, writtenByClaude: true, now: now).components(separatedBy: " · ").first,
                       "Written by Claude")
        XCTAssertFalse(NoteDates.label(created: nil, edited: now, now: now).contains("Claude"))
        model.selectedSheet = "im-2026-thoughts.md"
        let data = renderDrawer(model)
        let url = try EditorSnapshotTests.write(XCTUnwrap(data), name: "drawer-claude-tag-light")
        print("snapshot: \(url.path)")
    }

    /// The list column alone, light, offscreen (never ordered front).
    private func renderDrawer(_ model: AppModel) -> Data? {
        let host = NSHostingView(rootView: NotesListView().environment(model).environment(\.theme, .standard).environment(\.solidGlass, true))
        host.frame = NSRect(x: 0, y: 0, width: 260, height: 360)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let appearance = NSAppearance(named: .aqua)!
        window.appearance = appearance
        window.contentView = host
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        window.close()
        return data
    }
}
