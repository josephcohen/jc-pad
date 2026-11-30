import AppKit
import XCTest

/// A Claude note the owner edits (2026-11-17, Eddie: “if i edit a claude written note, it should
/// mark that and be a different color”): the edited ledger (`claude-notes-edited.json` beside
/// Claude's shared ledger) is marked only by an editor's save that changes the text of a note that
/// is Claude's at that moment; Claude's own writes never mark it; the mark follows the note
/// wherever Claude's ledger does, goes with Empty Trash and with “Written by Claude” turned off,
/// and another device reads it. Synthetic notes in a temp library; fake streams only.
@MainActor
final class ClaudeNoteEditedTests: XCTestCase {
    private static let project = "Projects/Pricing"
    private static let claudeCode = project + "/Claude Code/olto.md"
    private static let claudeCodeText = "# Olto at 3995\n\nMargin holds at the new price.\n"
    private var root: URL!
    private var windows: [NSWindow] = []

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-claude-edited-\(UUID().uuidString)")
    }

    override func tearDown() {
        for window in windows { window.close() }
        windows = []
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private var library: URL { root.appendingPathComponent("library") }
    private var editedURL: URL { NotePathLedger.editedURL(besideShared: ClaudeNoteLedger.url(for: library)) }

    // MARK: The ledger

    func testTheEditedLedgerLivesBesideClaudesAndTheSharedFileIsTheWholeTruth() throws {
        XCTAssertEqual(editedURL.lastPathComponent, "claude-notes-edited.json")
        XCTAssertEqual(editedURL.deletingLastPathComponent(), ClaudeNoteLedger.url(for: library).deletingLastPathComponent(),
                       "in `.ecpad`, beside claude-notes.json, so it syncs with the library")
        let ledger = NotePathLedger(sharedURL: editedURL, writeShared: writeTestFile)
        XCTAssertTrue(ledger.paths.isEmpty)
        try ledger.refreshSharedIfAvailable()
        XCTAssertFalse(FileManager.default.fileExists(atPath: editedURL.path), "nothing to say: no file that could stand in for another device's")

        try ledger.set("Deal/memo.md", written: true)
        XCTAssertEqual(try String(contentsOf: editedURL, encoding: .utf8), #"{"paths":["Deal\/memo.md"]}"#)
        try ledger.remap(from: "Deal", to: "Bridge", descendants: true)
        XCTAssertEqual(NotePathLedger(sharedURL: editedURL).paths, ["Bridge/memo.md"], "a fresh reader (another device)")

        // Another device takes the mark off: this one follows on its next refresh, never re-adds it.
        let other = NotePathLedger(sharedURL: editedURL, writeShared: writeTestFile)
        try other.set("Bridge/memo.md", written: false)
        try ledger.refreshSharedIfAvailable()
        XCTAssertTrue(ledger.paths.isEmpty)
        try ledger.set("kept.md", written: true)
        try ledger.remap(from: "kept.md", to: GroupID.trash + "/kept.md")
        try ledger.clearTrash()
        XCTAssertTrue(NotePathLedger(sharedURL: editedURL).paths.isEmpty)
    }

    func testAnUndownloadedEditedLedgerIsNeverOverwritten() throws {
        let placeholder = editedURL.deletingLastPathComponent().appendingPathComponent(".claude-notes-edited.json.icloud")
        try FileManager.default.createDirectory(at: placeholder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: placeholder)
        var requested: URL?
        let ledger = NotePathLedger(sharedURL: editedURL, requestDownload: { requested = $0 }, writeShared: writeTestFile)
        XCTAssertEqual(requested, editedURL)
        XCTAssertThrowsError(try ledger.set("memo.md", written: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: editedURL.path))
    }

    // MARK: What marks it

    /// The note's editor: a save that changes a Claude note's text marks it; opening, a save with
    /// nothing changed, or an edit typed and taken back does not; his own notes never are; nothing
    /// is written into the note; Library AI still treats it as Claude's.
    func testAnEditorSaveThatChangesAClaudeNoteMarksIt() async throws {
        let memo = "# Memo\n\nClaude's words.\n", mine = "# Mine\n\nMy words.\n"
        let model = try await makeModel(notes: ["memo.md": memo, "mine.md": mine])
        model.markClaudeWritten("memo.md", true)
        try await open("memo.md", in: model, text: memo)
        model.flushSave()
        XCTAssertFalse(model.isClaudeEdited("memo.md"), "opening is not an edit")

        append("x", in: model)
        model.editor.replace(NSRange(location: (model.editor.text as NSString).length - 1, length: 1), with: "",
                             selecting: NSRange(location: (model.editor.text as NSString).length - 1, length: 0))
        model.flushSave()
        XCTAssertFalse(model.isClaudeEdited("memo.md"), "the same text saved is not an edit")

        append("My line.\n", in: model)
        model.flushSave()
        XCTAssertTrue(model.isClaudeEdited("memo.md"))
        XCTAssertTrue(model.isClaudeWritten("memo.md"), "still Claude's, in the Written by Claude list")
        XCTAssertTrue(NoteProvenance.isExcludedFromAI("memo.md", ledger: model.claudeNotes), "Library AI reads it as Claude's still")
        XCTAssertEqual(try read("memo.md"), memo + "My line.\n", "nothing written into the note")
        XCTAssertEqual(NotePathLedger(sharedURL: editedURL).paths, ["memo.md"], "in the shared file")

        try await open("mine.md", in: model, text: mine)
        append("More.\n", in: model)
        model.flushSave()
        XCTAssertFalse(model.isClaudeEdited("mine.md"), "his own note is never marked")
        XCTAssertEqual(model.claudeEditedPaths, ["memo.md"])
    }

    /// The list's card turns blue as soon as the edit is saved: no rescan, no relaunch (the card
    /// cache is keyed on the edited ledger); Home still leaves Claude's notes out.
    func testTheCardTurnsBlueWhenTheEditIsSaved() async throws {
        let memo = "# Memo\n\nClaude's words.\n"
        let model = try await makeModel(notes: ["memo.md": memo, "mine.md": "# Mine\n\nMy words.\n", "other.md": "# Other\n\nClaude's.\n"])
        model.markClaudeWritten("memo.md", true)
        model.markClaudeWritten("other.md", true)
        func card(_ path: String = "memo.md") -> NoteCardItem? {
            model.noteCards(tag: nil).claude.sections.flatMap(\.items).first { $0.path == path }
        }
        XCTAssertEqual(card()?.provenance, .claude)
        XCTAssertEqual(model.noteCards(tag: nil).cards.sections.flatMap(\.items).first { $0.path == "mine.md" }?.provenance, .writer)
        try await open("memo.md", in: model, text: memo)
        append("Mine now too.\n", in: model)
        let scans = model.scansStarted
        model.flushSave()
        XCTAssertEqual(card()?.provenance, .edited, "in the Written by Claude section, blue")
        XCTAssertEqual(model.scansStarted, scans, "without a rescan")

        // Marked with no change to the notes (another device's mark arriving): the list follows too.
        XCTAssertEqual(card("other.md")?.provenance, .claude)
        try model.claudeEdits?.set("other.md", written: true)
        XCTAssertEqual(card("other.md")?.provenance, .edited)
        XCTAssertFalse(model.homeCards().sections.flatMap(\.items).contains { $0.path == "memo.md" }, "Home leaves Claude's notes out, as before")
    }

    /// Keep as Note makes and opens the note: not an edit. A Claude Code note rewritten from
    /// outside while open reloads: not an edit; his typing then is. Open Beside's editor counts too.
    func testClaudesOwnWritesNeverMarkAndTheBesideEditorDoes() async throws {
        let model = try await makeModel(notes: ["source.md": "# Source\n\nMine.\n", "aside.md": "# Aside\n\nClaude's aside.\n"],
                                        claudeCode: true)
        // Keep as Note: written by the app, opened in the editor.
        let stream = DraftTests.FakeStream(["# Kept Draft\n\nClaude's draft."])
        model.draft.streamProvider = { stream.stream }
        addTeardownBlock { @MainActor in model.draft.cancel() }
        host(model.draftEditor.makeScrollView())
        try await open("source.md", in: model, text: "# Source\n\nMine.\n")
        model.openDraftPane()
        model.startDraft(brief: "A draft")
        await model.draft.finish()
        model.keepDraftAsNote()
        let kept = try XCTUnwrap(model.openSheet?.path)
        XCTAssertTrue(model.isClaudeWritten(kept))
        model.flushSave()
        await model.refresh()
        model.flushSave()
        XCTAssertFalse(model.isClaudeEdited(kept), "Keep as Note is Claude's write")

        // A Claude Code note: Claude Code rewrites it while it is open (a reload), then he types.
        let item = try XCTUnwrap(model.projectItems(Self.project).first { $0.target == Self.claudeCode })
        model.openProjectItem(item)
        try await until { model.openSheet?.path == Self.claudeCode && model.editor.text == Self.claudeCodeText }
        let rewritten = "# Olto at 3995\n\nClaude Code's second pass.\n"
        try writeOutside(Self.claudeCode, rewritten)
        await model.refresh()
        try await until { model.editor.text == rewritten }
        model.flushSave()
        XCTAssertFalse(model.isClaudeEdited(Self.claudeCode), "Claude Code writing its own file is not his edit")
        append("Mine.\n", in: model)
        model.flushSave()
        XCTAssertTrue(model.isClaudeEdited(Self.claudeCode), "his typing in a Claude Code note")

        // Open Beside: the second editor's save counts the same.
        model.markClaudeWritten("aside.md", true)
        host(model.besideEditor.makeScrollView())
        model.openBeside("aside.md")
        try await until { model.besidePath == "aside.md" && model.besideEditor.text == "# Aside\n\nClaude's aside.\n" }
        let end = (model.besideEditor.text as NSString).length
        model.besideEditor.replace(NSRange(location: end, length: 0), with: "Beside.\n", selecting: NSRange(location: end, length: 0))
        model.flushBesideSave()
        XCTAssertTrue(model.isClaudeEdited("aside.md"))
        XCTAssertNil(model.errorMessage)
    }

    // MARK: Where it goes

    /// The mark follows a move, a rename, a folder rename, a project rename (a Claude Code note),
    /// Trash and restore (a note, and a Claude Code note with Undo); Empty Trash drops it; turning
    /// “Written by Claude” off clears it; a duplicate of an edited note is edited too.
    func testTheMarkFollowsTheNoteAndGoesWithEmptyTrashAndWrittenByClaudeOff() async throws {
        let memo = "# Memo\n\nClaude's words.\n"
        let model = try await makeModel(notes: ["Work/memo.md": memo, "Work/other.md": "# Other\n\nClaude's too.\n"], claudeCode: true)
        model.markClaudeWritten("Work/memo.md", true)
        model.markClaudeWritten("Work/other.md", true)
        for path in ["Work/memo.md", "Work/other.md"] {
            try await open(path, in: model, text: try read(path))
            append("Edited.\n", in: model)
            model.flushSave()
            XCTAssertTrue(model.isClaudeEdited(path), path)
        }

        try FileManager.default.createDirectory(at: library.appendingPathComponent("Archive"), withIntermediateDirectories: true)
        await model.refresh()
        model.move(try meta(model, "Work/memo.md"), to: "Archive")
        try await until { model.snapshot.contains("Archive/memo.md") }
        XCTAssertTrue(model.isClaudeEdited("Archive/memo.md"), "moved")
        XCTAssertFalse(model.isClaudeEdited("Work/memo.md"))

        model.rename(try meta(model, "Archive/memo.md"))
        try XCTUnwrap(model.prompt).action("Board Memo")
        try await until { model.snapshot.contains("Archive/board-memo.md") }
        XCTAssertTrue(model.isClaudeEdited("Archive/board-memo.md"), "renamed")

        let archive = try XCTUnwrap(model.snapshot.root.groups.first { $0.name == "Archive" })
        model.rename(group: archive)
        try XCTUnwrap(model.prompt).action("Office")
        try await until { model.snapshot.contains("Office/board-memo.md") }
        XCTAssertTrue(model.isClaudeEdited("Office/board-memo.md"), "its folder renamed")

        model.trash(try meta(model, "Office/board-memo.md"))
        try await until { model.snapshot.trash.contains { $0.path.hasSuffix("board-memo.md") } }
        let trashed = try XCTUnwrap(model.snapshot.trash.first { $0.path.hasSuffix("board-memo.md") }?.path)
        XCTAssertTrue(model.isClaudeEdited(trashed), "trashed")
        model.restore(path: trashed)
        try await until { model.snapshot.contains("board-memo.md") }
        XCTAssertTrue(model.isClaudeEdited("board-memo.md"), "restored")

        model.duplicate(try meta(model, "board-memo.md"))
        try await until { model.snapshot.sheets.count == 3 }
        let copy = try XCTUnwrap(model.snapshot.sheets.first { !["board-memo.md", "Work/other.md"].contains($0.path) }?.path)
        XCTAssertTrue(model.isClaudeWritten(copy))
        XCTAssertTrue(model.isClaudeEdited(copy), "a copy of his edited text keeps his edits")

        // A Claude Code note, edited, then its project renamed, then to the Trash and back with Undo.
        let item = try XCTUnwrap(model.projectItems(Self.project).first { $0.target == Self.claudeCode })
        model.openProjectItem(item)
        try await until { model.openSheet?.path == Self.claudeCode && model.editor.text == Self.claudeCodeText }
        append("Mine.\n", in: model)
        model.flushSave()
        XCTAssertTrue(model.isClaudeEdited(Self.claudeCode))
        try await open("board-memo.md", in: model, text: try read("board-memo.md"))
        model.renameProject(try XCTUnwrap(model.project(Self.project)))
        try XCTUnwrap(model.prompt).action("Pricing Two")
        let renamed = "Projects/Pricing Two/Claude Code/olto.md"
        try await until { model.project("Projects/Pricing Two") != nil }
        XCTAssertTrue(model.isClaudeEdited(renamed), "its project renamed")
        let undo = UndoManager()
        model.undoManager = undo
        model.trashProjectFile(folder: "Projects/Pricing Two", target: renamed)
        try await until { model.snapshot.trash.contains { $0.path.hasSuffix("olto.md") } }
        XCTAssertFalse(model.isClaudeEdited(renamed))
        XCTAssertTrue(model.claudeEditedPaths.contains { $0.hasPrefix(GroupID.trash + "/") && $0.hasSuffix("olto.md") }, "trashed with it")
        undo.undo()
        try await until { model.isClaudeEdited(renamed) }

        // Empty Trash: the trashed notes' marks go.
        model.trash(try meta(model, "Work/other.md"))
        try await until { model.snapshot.trash.contains { $0.path.hasSuffix("other.md") } }
        XCTAssertEqual(model.claudeEditedPaths.count, 4)
        model.emptyTrash()
        try await until { model.snapshot.trash.isEmpty }
        XCTAssertEqual(model.claudeEditedPaths, ["board-memo.md", copy, renamed])

        // “Written by Claude” off: his own note now, the mark goes with it.
        model.markClaudeWritten(copy, false)
        XCTAssertFalse(model.isClaudeEdited(copy))
        XCTAssertEqual(NotePathLedger(sharedURL: editedURL).paths, ["board-memo.md", renamed])
        XCTAssertNil(model.errorMessage)
    }

    /// Another device opening the library reads the mark from the shared file.
    func testASecondDeviceReadsTheMark() async throws {
        let memo = "# Memo\n\nClaude's words.\n"
        let first = try await makeModel(notes: ["memo.md": memo])
        first.markClaudeWritten("memo.md", true)
        try await open("memo.md", in: first, text: memo)
        append("Edited here.\n", in: first)
        first.flushSave()
        XCTAssertTrue(first.isClaudeEdited("memo.md"))

        let second = try await makeModel(notes: [:], support: "support-2")
        try await until { second.snapshot.contains("memo.md") }
        XCTAssertTrue(second.isClaudeWritten("memo.md"))
        XCTAssertTrue(second.isClaudeEdited("memo.md"), "read back from .ecpad/claude-notes-edited.json")
    }

    // MARK: Helpers

    private func makeModel(notes: [String: String], claudeCode: Bool = false, support name: String = "support") async throws -> AppModel {
        let support = root.appendingPathComponent(name)
        for (path, text) in notes { try write(path, text) }
        if claudeCode {
            try write(ProjectFile.path(folder: Self.project), ProjectFile.initial(name: "Pricing"))
            try write(Self.claudeCode, Self.claudeCodeText)
        }
        let model = meetingAppModel(support: support, granola: GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("g.json")))
        host(model.editor.makeScrollView())
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count >= notes.count }
        if claudeCode {
            try await until { model.projectItems(Self.project).contains { $0.target == Self.claudeCode && $0.state == .live } }
        }
        return model
    }

    private func open(_ path: String, in model: AppModel, text: String) async throws {
        model.selectedSheet = path
        try await until { model.openSheet?.path == path && model.editor.text == text }
    }

    private func append(_ text: String, in model: AppModel) {
        let end = (model.editor.text as NSString).length
        model.editor.replace(NSRange(location: end, length: 0), with: text, selecting: NSRange(location: end + (text as NSString).length, length: 0))
    }

    private func meta(_ model: AppModel, _ path: String) throws -> SheetMeta {
        try XCTUnwrap((model.snapshot.sheets + model.snapshot.trash).first { $0.path == path }, path)
    }

    @discardableResult
    private func write(_ path: String, _ text: String) throws -> URL {
        let url = library.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    /// Claude Code (or iCloud) writing the file: plain bytes, a later date.
    private func writeOutside(_ path: String, _ text: String) throws {
        let url = try write(path, text)
        let later = (OwnWriteLedger.modificationDate(url) ?? Date()).addingTimeInterval(5)
        try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: url.path)
    }

    private func read(_ path: String) throws -> String {
        try String(contentsOf: library.appendingPathComponent(path), encoding: .utf8)
    }

    private func writeTestFile(_ data: Data, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// An offscreen, never-shown window for an editor.
    private func host(_ scroll: NSScrollView) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        windows.append(window)
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<600 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }
}
