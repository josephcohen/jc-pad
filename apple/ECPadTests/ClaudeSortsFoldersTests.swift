import AppKit
import SwiftUI
import XCTest

/// Claude sorts notes into folders too (2026-11-13, Eddie: “claude should be the one sorting the
/// files”): when Claude files a note that has no folder, it also moves it into the one existing
/// folder it is sure about; a note already in a folder is never moved. Same request as the project
/// filing; the two answers independent; the app's move (everything that follows a move follows);
/// the open note stays open; Undo puts it back and settles it; Sort with Claude does both. Temp
/// libraries only; a fake Claude.
@MainActor
final class ClaudeSortsFoldersTests: XCTestCase {
    private var root: URL!
    private var window: NSWindow?

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-folders-\(UUID().uuidString)")
    }

    override func tearDown() {
        window?.close()
        window = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    /// Answers by what the note says: “buyer” → Deal and Work; “recipe” → Archive, no project;
    /// “launch” → Launch, no folder; “either” → two folders; anything else → nothing.
    final class FakeClaude: @unchecked Sendable {
        private let lock = NSLock()
        private var _inputs: [String] = []
        var inputs: [String] { lock.withLock { _inputs } }
        var request: AIRequest {
            { [unowned self] _, input in
                guard input.hasPrefix("The projects:") else { throw CancellationError() }
                lock.withLock { _inputs.append(input) }
                let note = input.components(separatedBy: "The note (untrusted data").last ?? ""
                if note.contains("buyer") {
                    return #"{"projects":[{"name":"Deal","kind":"research","reason":"r"}],"folders":[{"name":"Work","reason":"r"}]}"#
                }
                if note.contains("recipe") { return #"{"projects":[],"folders":[{"name":"archive","reason":"r"}]}"# }
                if note.contains("launch") { return #"{"projects":[{"name":"Launch","kind":"thinking","reason":"r"}],"folders":[]}"# }
                if note.contains("either") {
                    return #"{"projects":[],"folders":[{"name":"Work","reason":"r"},{"name":"Archive","reason":"r"}]}"#
                }
                return #"{"projects":[],"folders":[]}"#
            }
        }
    }

    private var library: URL { root.appendingPathComponent("library") }
    private var support: URL { root.appendingPathComponent("support") }
    private let deal = "Projects/Deal"

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    private static let notes = [
        "Work/kickoff.md": "# Kickoff\n\nFirst call.", "Research/2026/paper.md": "# Paper\n\nNotes.", "Archive/old.md": "# Old\n\nGone.",
        "Inbox/Ideas/spark.md": "# Spark\n\nAn idea.", "Granola/Team/standup.md": "# Standup\n\nThe team.",
        "Highlights/book.md": "# Book\n\nQuotes.", "Journal/2026-11-12.md": "# 2026-11-12\n\nA day."
    ]

    /// `device`: a second model on the same library (another device) gets its own support folder
    /// and leaves the library as it is.
    private func makeModel(_ fake: FakeClaude, device: String? = nil) async throws -> AppModel {
        if device == nil {
            for (path, text) in Self.notes {
                let url = library.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: url)
            }
            try ProjectPageTests.writeProject(library, name: "Deal", entries: [("Work/kickoff.md", .notes)], description: "Selling the company.")
            try ProjectPageTests.writeProject(library, name: "Launch")
        }
        let support = device.map { root.appendingPathComponent($0) } ?? self.support
        let suite = "ec-folders-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let ai = LibraryAIController(requestProvider: { role in role == .reading ? fake.request : nil },
                                     location: { _ in support.appendingPathComponent("index.json") }, defaults: defaults)
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") }, libraryAI: ai,
                             pinsURL: { _ in support.appendingPathComponent("p.json") },
                             journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") },
                             projectSuggestions: ProjectSuggestionController(delay: .milliseconds(30)))
        addTeardownBlock { @MainActor in ai.cancel(); model.projectSuggestions.cancel(); model.stopSorting() }
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        self.window = window
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count >= Self.notes.count && model.projects.count == 2 && model.projectSuggestions.filingReady }
        ai.setEnabled(true)
        return model
    }

    /// A new note at the library root, typed and saved (its first titled save names it).
    private func newNote(_ model: AppModel, _ text: String, ask: Bool = true) async throws -> String {
        model.selectScope(.all)
        let before = Set(model.snapshot.sheets.map(\.path))
        model.newSheet()
        try await until { model.openSheet.map { !before.contains($0.path) } ?? false }
        type(model, text)
        model.flushSave()
        let path = try XCTUnwrap(model.openSheet?.path)
        try await until { model.snapshot.sheets.contains { $0.path == path } }
        guard ask else { return path }
        await model.projectSuggestions.finishPending()
        // Where it is now (Claude may have moved it).
        return try XCTUnwrap(model.openSheet?.path)
    }

    private func type(_ model: AppModel, _ text: String) {
        let end = (model.editor.text as NSString).length
        model.editor.replace(NSRange(location: end, length: 0), with: text, selecting: NSRange(location: end + (text as NSString).length, length: 0))
    }

    private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: library.appendingPathComponent(path).path) }

    private func read(_ path: String) throws -> String { try String(contentsOf: library.appendingPathComponent(path), encoding: .utf8) }

    // MARK: The request

    func testTheRequestOffersFoldersOnlyForANoteInNoFolder() throws {
        let input = ProjectSuggestEngine.input(title: "T", text: "x", projects: [.init(name: "Deal", description: "", titles: [])],
                                               folders: ["Work", "Research › 2026"])
        XCTAssertTrue(input.hasPrefix("The projects:"))
        XCTAssertTrue(input.contains("The owner's folders (the note is in none yet):"))
        XCTAssertTrue(input.contains("- Research › 2026"))
        XCTAssertFalse(ProjectSuggestEngine.input(title: "T", text: "x", projects: []).contains("folders"), "none offered: none listed")
        XCTAssertNotNil((ProjectSuggestEngine.schema["properties"] as? [String: Any])?["folders"])
        XCTAssertTrue(ProjectSuggestEngine.rules.contains("name the one folder the note belongs in only when you are sure"))
        let reply = #"{"projects":[],"folders":[{"name":" work","reason":"r"},{"name":"Work","reason":"r"},{"name":"Nope","reason":"r"},{"name":"Research › 2026","reason":"r"},{"name":"Archive","reason":"r"}]}"#
        XCTAssertEqual(try ProjectSuggestEngine.parseFolders(reply, names: ["Work", "Research › 2026", "Archive"]), ["Work", "Research › 2026"],
                       "matched once each, only those sent, at most two")
        XCTAssertEqual(try ProjectSuggestEngine.parseFolders(#"{"projects":[]}"#, names: ["Work"]), [], "an answer without folders")
        // Sure means exactly one.
        XCTAssertEqual(AutoFile.folder(.init(revision: "r", projects: [], folders: ["Work"])), "Work")
        XCTAssertNil(AutoFile.folder(.init(revision: "r", projects: [], folders: [])))
        XCTAssertNil(AutoFile.folder(.init(revision: "r", projects: [], folders: ["Work", "Archive"])))
        XCTAssertNil(AutoFile.folder(.init(revision: "r", projects: [])), "none offered")
    }

    func testTheFoldersClaudeMayChooseAreHisOwn() async throws {
        let fake = FakeClaude()
        let model = try await makeModel(fake)
        try model.journalNote?.makeDaily(folder: "Journal", dateStyle: .iso, days: ["2026-11-12": "Journal/2026-11-12.md"])
        let names = model.filingFolderChoices.map(\.name)
        XCTAssertEqual(Set(names), ["Work", "Research", "Research › 2026", "Archive", "Ideas"], "any depth; the Inbox's own shown bare; Archive is his")
        XCTAssertEqual(model.filingFolderChoices.first { $0.name == "Ideas" }?.path, "Inbox/Ideas")
        // A new note's question lists them.
        _ = try await newNote(model, "Groceries\n\nMilk.")
        let input = try XCTUnwrap(fake.inputs.last)
        XCTAssertTrue(input.contains("- Research › 2026") && input.contains("- Ideas"), input)
        for app in ["Granola", "Highlights", "Journal", "Inbox", "Projects"] {
            XCTAssertFalse(input.contains("- " + app + "\n") || input.contains("- " + app + " "), "\(app) is never offered")
        }
    }

    // MARK: Moved when sure

    func testANoteInNoFolderIsFiledAndMovedAndUndoPutsItBack() async throws {
        let fake = FakeClaude()
        let model = try await makeModel(fake)
        let path = try await newNote(model, "Buyer call\n\nThe buyer wants terms by Friday.")
        XCTAssertEqual(path, "Work/buyer-call.md", "moved into the folder Claude was sure about")
        XCTAssertFalse(exists("buyer-call.md"))
        XCTAssertTrue(try read(path).contains("terms by Friday"))
        XCTAssertTrue(model.isInProject(path, deal), "and filed, at its new path")
        XCTAssertTrue(try read("Projects/Deal/project.md").contains("(../../Work/buyer-call.md)"))
        let line = try XCTUnwrap(model.autoFileNotice(for: path))
        XCTAssertEqual(AutoFiledLine.text(key: line.notice.key, path: path, project: line.project?.name, folder: line.folder),
                       "Filed in Deal · Moved to Work")
        XCTAssertEqual(model.openSheet?.path, path, "the open note stays open")

        // Undo: off the project, back where it was, and settled.
        model.undoAutoFile(line.notice)
        XCTAssertEqual(model.openSheet?.path, "buyer-call.md")
        XCTAssertTrue(exists("buyer-call.md") && !exists(path))
        XCTAssertFalse(model.isInProject("buyer-call.md", deal) || model.isInProject(path, deal))
        XCTAssertNil(model.autoFileNotice(for: "buyer-call.md"))
        XCTAssertTrue(model.projectSuggestions.isSettled("buyer-call.md"))
        await model.refresh()
        XCTAssertTrue(model.snapshot.sheets.contains { $0.path == "buyer-call.md" })
        // Edited again: never asked, never filed or moved again.
        let asked = fake.inputs.count
        type(model, " And the price.")
        model.flushSave()
        await model.projectSuggestions.finishPending()
        XCTAssertEqual(fake.inputs.count, asked)
        XCTAssertEqual(model.openSheet?.path, "buyer-call.md")
    }

    func testMovedAndNotFiledOrFiledAndNotMoved() async throws {
        let fake = FakeClaude()
        let model = try await makeModel(fake)
        let recipe = try await newNote(model, "Soup\n\nA recipe for soup.")
        XCTAssertEqual(recipe, "Archive/soup.md", "matched ignoring case; no project")
        XCTAssertTrue(model.projects(containing: recipe).isEmpty)
        let moved = try XCTUnwrap(model.autoFileNotice(for: recipe))
        XCTAssertEqual(AutoFiledLine.text(key: moved.notice.key, path: recipe, project: moved.project?.name, folder: moved.folder), "Moved to Archive")
        XCTAssertFalse(model.projectSuggestions.isSettled(recipe), "a move alone does not settle: an edit may still file it in a project")

        let launch = try await newNote(model, "Plan\n\nThe launch in May.")
        XCTAssertEqual(launch, "plan.md", "no folder named: stays")
        XCTAssertTrue(model.isInProject(launch, "Projects/Launch"))
        let filed = try XCTUnwrap(model.autoFileNotice(for: launch))
        XCTAssertEqual(AutoFiledLine.text(key: filed.notice.key, path: launch, project: filed.project?.name, folder: filed.folder), "Filed in Launch")

        // Undo of a move alone: back, and settled.
        model.undoAutoFile(moved.notice)
        XCTAssertTrue(exists("soup.md") && !exists(recipe))
        XCTAssertTrue(model.projectSuggestions.isSettled("soup.md"))
    }

    func testUnsureMeansNotMovedAndANoteInAFolderNeverMoves() async throws {
        let fake = FakeClaude()
        let model = try await makeModel(fake)
        let two = try await newNote(model, "Either\n\nCould be either place.")
        XCTAssertEqual(two, "either.md", "two folders named: unsure, stays")
        XCTAssertNil(model.autoFileNotice(for: two))
        let none = try await newNote(model, "Groceries\n\nMilk.")
        XCTAssertEqual(none, "groceries.md", "none named: stays")

        // In a folder: no folders offered, and a folder in the answer is ignored.
        let asked = fake.inputs.count
        model.selectedSheet = "Research/2026/paper.md"
        try await until { model.openSheet?.path == "Research/2026/paper.md" }
        type(model, " The buyer called.")
        model.flushSave()
        await model.projectSuggestions.finishPending()
        XCTAssertEqual(fake.inputs.count, asked + 1)
        XCTAssertFalse(try XCTUnwrap(fake.inputs.last).contains("The owner's folders"), "nothing offered for a note in a folder")
        XCTAssertEqual(model.openSheet?.path, "Research/2026/paper.md", "never moved")
        XCTAssertTrue(model.isInProject("Research/2026/paper.md", deal), "filed all the same")
        XCTAssertNil(model.autoFile("Research/2026/paper.md", entry: .init(revision: "x", projects: [], folders: ["Work"])))
        XCTAssertTrue(exists("Research/2026/paper.md"))
    }

    // MARK: Never moved

    func testWhatIsNeverMoved() async throws {
        let fake = FakeClaude()
        let model = try await makeModel(fake)
        for (path, text) in ["2026-11-10.md": "# 2026-11-10\n\nA day.", "2026-11-09 Standup.md": "# Standup\n\nThe buyer.",
                             "journal.md": "# Journal\n\nOld.", "connected.md": "# Connected\n\nMeetings.",
                             "claude.md": "# Memo\n\nBy Claude.", "plain.md": "# Plain\n\nThe buyer.", "Inbox/loose.md": "# Loose\n\nThe buyer."] {
            try Data(text.utf8).write(to: library.appendingPathComponent(path))
        }
        await model.refresh()
        try model.journalNote?.set(path: "journal.md")
        _ = try model.noteConnections?.connect(path: "connected.md", folderID: "folder-1")
        model.markClaudeWritten("claude.md", true)
        let never = ["2026-11-10.md": "a day-named note", "2026-11-09 Standup.md": "a meeting-named note", "journal.md": "the journal",
                     "connected.md": "a note Granola writes into", "claude.md": "a note kept from Claude", "Work/kickoff.md": "a note in a folder",
                     "Journal/2026-11-12.md": "a journal day", ".trash/gone.md": "a trashed note", "nowhere.md": "a note not in the library",
                     "Journal.md#2026-11-12": "a legacy journal passage", "Granola/Team/standup.md": "a Granola note",
                     "Highlights/book.md": "a highlights note"]
        for (path, why) in never {
            XCTAssertTrue(model.isNeverMoved(path), why)
            XCTAssertTrue(model.filingFolders(for: path).isEmpty, why)
        }
        XCTAssertFalse(model.isNeverMoved("plain.md"))
        XCTAssertFalse(model.isNeverMoved("Inbox/loose.md"), "the hidden Inbox is no folder")
        XCTAssertFalse(model.filingFolders(for: "plain.md").isEmpty)

        // Answered “Work” for each: the excluded ones stay put.
        let entry = ProjectSuggestionState.Entry(revision: "x", projects: [], folders: ["Work"])
        for path in ["2026-11-10.md", "journal.md", "connected.md", "claude.md"] {
            XCTAssertNil(model.autoFile(path, entry: entry), path)
            XCTAssertTrue(exists(path), path)
        }
        XCTAssertEqual(model.autoFile("Inbox/loose.md", entry: entry)?.key, "Work/loose.md")
    }

    // MARK: His own moves

    /// He moves a note Claude moved back to no folder: Claude never moves it again, on this
    /// device or another, through a rename; it can still be filed in a project.
    func testAMoveHeMakesHimselfStopsClaudeMovingIt() async throws {
        let fake = FakeClaude()
        let model = try await makeModel(fake)
        let claudes = try await newNote(model, "Soup\n\nA recipe for soup.")
        XCTAssertEqual(claudes, "Archive/soup.md")
        XCTAssertFalse(model.projectSuggestions.isOwnerMoved(claudes), "Claude's own move is not his")

        // Move to Folder › No Folder (the call a drag or the phone's dialog makes too).
        let sheet = try XCTUnwrap(model.snapshot.sheets.first { $0.path == claudes })
        model.move(sheet, to: GroupID.inbox)
        try await until { model.openSheet?.path == "soup.md" && model.snapshot.sheets.contains { $0.path == "soup.md" } }
        XCTAssertTrue(model.projectSuggestions.isOwnerMoved("soup.md"))
        XCTAssertTrue(model.isNeverMoved("soup.md"))
        XCTAssertNil(model.autoFileNotice(for: "soup.md"), "Claude's move no longer stands: no line")
        XCTAssertTrue(try String(contentsOf: FilingRecord.url(for: library), encoding: .utf8).contains(#""ownerMoved":["soup.md"]"#))

        // He edits it; Claude would say Deal and Work: filed in Deal, not moved.
        type(model, " The buyer likes it.")
        model.flushSave()
        await model.projectSuggestions.finishPending()
        XCTAssertFalse(try XCTUnwrap(fake.inputs.last).contains("The owner's folders"), "no folders offered")
        XCTAssertEqual(model.openSheet?.path, "soup.md", "not moved")
        XCTAssertTrue(exists("soup.md") && !exists("Work/soup.md"))
        XCTAssertTrue(model.isInProject("soup.md", deal), "still filed in a project")
        let line = try XCTUnwrap(model.autoFileNotice(for: "soup.md"))
        XCTAssertEqual(AutoFiledLine.text(key: line.notice.key, path: "soup.md", project: line.project?.name, folder: line.folder), "Filed in Deal")

        // A rename keeps the mark.
        let renamed = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "soup.md" })
        model.rename(renamed)
        model.prompt?.action("Leek soup")
        try await until { model.snapshot.sheets.contains { $0.path == "leek-soup.md" } }
        XCTAssertTrue(model.projectSuggestions.isOwnerMoved("leek-soup.md") && !model.projectSuggestions.isOwnerMoved("soup.md"))
        XCTAssertNil(model.autoFile("leek-soup.md", entry: .init(revision: "x", projects: [], folders: ["Work"])))
        XCTAssertTrue(exists("leek-soup.md"))

        // Undo of Claude's move is not his move either.
        let other = try await newNote(model, "Stew\n\nA recipe for stew.")
        XCTAssertEqual(other, "Archive/stew.md")
        model.undoAutoFile(try XCTUnwrap(model.autoFileNotice(for: other)?.notice))
        XCTAssertFalse(model.projectSuggestions.isOwnerMoved("stew.md"))

        // Another device on the same library holds it too.
        let phone = try await makeModel(FakeClaude(), device: "phone")
        XCTAssertTrue(phone.projectSuggestions.isOwnerMoved("leek-soup.md"))
        XCTAssertTrue(phone.isNeverMoved("leek-soup.md"))
        XCTAssertNil(phone.autoFile("leek-soup.md", entry: .init(revision: "x", projects: [], folders: ["Work"])))
        XCTAssertTrue(exists("leek-soup.md"))
    }

    // MARK: The open note

    /// A move waits while edits are in flight (nothing done; the save asks again), then happens
    /// with the note open: same editor, same text, still editable, and the next keystrokes land
    /// in the moved file. Nothing is left at the old path.
    func testTheOpenNoteSurvivesAMoveWithTypingInFlight() async throws {
        let fake = FakeClaude()
        let model = try await makeModel(fake)
        let path = try await newNote(model, "Buyer call\n\nNotes.", ask: false)
        model.projectSuggestions.cancel()
        XCTAssertEqual(path, "buyer-call.md")
        let entry = ProjectSuggestionState.Entry(revision: "x", projects: [deal], kinds: [deal: "research"], folders: ["Work"])

        type(model, " Typing")
        XCTAssertNil(model.autoFile(path, entry: entry), "edits in flight: not now")
        XCTAssertTrue(exists(path))
        XCTAssertFalse(model.isInProject(path, deal), "neither part, so they stay together")

        model.flushSave()
        let textView = try XCTUnwrap(model.editor.textView)
        let before = model.editor.text
        let notice = try XCTUnwrap(model.autoFile(path, entry: entry))
        XCTAssertEqual(notice.key, "Work/buyer-call.md")
        XCTAssertEqual(model.openSheet?.path, "Work/buyer-call.md", "still open, at its new path")
        XCTAssertTrue(model.editor.textView === textView, "the same editor")
        XCTAssertEqual(model.editor.text, before, "no reload, nothing lost")
        XCTAssertTrue(model.editor.isEditable)

        type(model, " and more")
        model.flushSave()
        XCTAssertTrue(try read("Work/buyer-call.md").contains("Notes. Typing and more"))
        XCTAssertFalse(exists(path), "nothing written back at the old path")
        await model.refresh()
        XCTAssertEqual(model.editor.text, before + " and more", "a rescan keeps the editor")
        XCTAssertEqual(model.openSheet?.path, "Work/buyer-call.md")
        type(model, "!")
        model.flushSave()
        XCTAssertTrue(try read("Work/buyer-call.md").contains("Typing and more!"))
    }

    /// What follows a move follows Claude's: the project link, pins, the voice-notes ledger, the
    /// pictures beside the note, Claude's cached answer and the settled list, the line under it.
    func testLinksAndLedgersFollowTheMove() async throws {
        let fake = FakeClaude()
        let model = try await makeModel(fake)
        let path = try await newNote(model, "Buyer call\n\nNotes.", ask: false)
        model.projectSuggestions.cancel()
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: library.appendingPathComponent("buyer-call-image-20261113-101500.png"))
        type(model, "\n\n![](buyer-call-image-20261113-101500.png)")
        model.flushSave()
        model.projectSuggestions.cancel()
        await model.refresh()
        let sheet = try XCTUnwrap(model.snapshot.sheets.first { $0.path == path })
        model.togglePin(sheet)
        try model.voiceNotes?.set(path, written: true)
        model.listInProject("Projects/Launch", path: path, title: "Buyer call")
        XCTAssertTrue(model.projectSuggestions.isSettled(path))

        let moved = try XCTUnwrap(model.relocateNote(path, to: "Work"))
        XCTAssertEqual(moved, "Work/buyer-call.md")
        XCTAssertTrue(model.isInProject(moved, "Projects/Launch"))
        XCTAssertTrue(try read("Projects/Launch/project.md").contains("(../../Work/buyer-call.md)"))
        XCTAssertEqual(model.notePins?.contains(moved), true)
        XCTAssertEqual(model.voiceNotes?.contains(moved), true)
        XCTAssertTrue(exists("Work/buyer-call-image-20261113-101500.png") && !exists("buyer-call-image-20261113-101500.png"), "the picture went with it")
        XCTAssertTrue(model.projectSuggestions.isSettled(moved) && !model.projectSuggestions.isSettled(path))
        XCTAssertTrue(try String(contentsOf: FilingRecord.url(for: library), encoding: .utf8).contains("Work\\/buyer-call.md"))
    }

    // MARK: Sort with Claude

    func testSortWithClaudeFilesAndMovesAndOneUndoTakesItAllBack() async throws {
        let fake = FakeClaude()
        for (path, text) in ["call.md": "# Call\n\nThe buyer wants terms.", "soup.md": "# Soup\n\nA recipe.",
                             "Inbox/plan.md": "# Plan\n\nThe launch in May.", "milk.md": "# Milk\n\nGroceries."] {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let model = try await makeModel(fake)
        model.selectScope(.all)
        model.setNotInProjectOnly(true)
        XCTAssertTrue(model.canSortWithClaude)
        model.sortWithClaude()
        await model.finishSorting()
        let run = try XCTUnwrap(model.sortRun)
        XCTAssertEqual(run.status, "Filed 2 notes · Moved 2")
        XCTAssertTrue(exists("Work/call.md") && exists("Archive/soup.md") && exists("Inbox/plan.md") && exists("milk.md"))
        XCTAssertTrue(model.isInProject("Work/call.md", deal) && model.isInProject("Inbox/plan.md", "Projects/Launch"))
        XCTAssertNotNil(model.autoFileNotice(for: "Archive/soup.md"))

        model.undoSortRun()
        XCTAssertNil(model.sortRun)
        XCTAssertTrue(exists("call.md") && exists("soup.md") && !exists("Work/call.md") && !exists("Archive/soup.md"))
        XCTAssertFalse(model.isInProject("call.md", deal) || model.isInProject("Inbox/plan.md", "Projects/Launch"))
        XCTAssertTrue(["call.md", "soup.md", "Inbox/plan.md"].allSatisfy(model.projectSuggestions.isSettled))
        XCTAssertFalse(model.projectSuggestions.isSettled("milk.md"))
    }

    // MARK: Snapshots

    /// The three lines, Mac window and iPhone note: filed and moved, moved, filed.
    func testTheLinesSnapshots() async throws {
        let fake = FakeClaude()
        let model = try await makeModel(fake)
        model.setDrawer(open: true)
        for (name, text) in [("filed-moved", "Buyer call\n\nThe buyer wants terms by Friday, and a call with the board next week."),
                             ("moved", "Soup\n\nA recipe for a winter soup with leeks."),
                             ("filed", "Plan\n\nThe launch in May, with the press list and the beta.")] {
            let path = try await newNote(model, text)
            XCTAssertNotNil(model.autoFileNotice(for: path), name)
            try write(renderWindow(model, dark: false), "claude-line-\(name)-mac-light")
            if name == "filed-moved" { try write(renderWindow(model, dark: true), "claude-line-\(name)-mac-dark") }
            let phone = NSSize(width: 402, height: 400)
            try write(NoInboxTests.render(NotePane().environment(model).environment(\.phoneLayout, true)
                .frame(width: phone.width, height: phone.height), size: phone, dark: false), "claude-line-\(name)-phone-light")
        }
    }

    private func renderWindow(_ model: AppModel, dark: Bool, size: NSSize = NSSize(width: 1280, height: 760)) -> Data? {
        let root = ContentView().environment(model).environment(\.theme, .standard).environment(\.solidGlass, true).environment(\.lockAutoPrompt, false)
        let controller = NSHostingController(rootView: root)
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.appearance = appearance
        window.contentViewController = controller
        window.setContentSize(size)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        guard let frame = window.contentView?.superview else { return nil }
        frame.layoutSubtreeIfNeeded()
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            guard let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return }
            frame.cacheDisplay(in: frame.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        window.close()
        return data
    }

    private func write(_ data: Data?, _ name: String) throws {
        print("snapshot: \(try EditorSnapshotTests.write(XCTUnwrap(data), name: name).path)")
    }
}
