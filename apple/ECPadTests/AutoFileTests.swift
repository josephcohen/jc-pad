import AppKit
import SwiftUI
import XCTest

/// Claude files the notes he edits (2026-11-13): when Claude names exactly one project for a note
/// he edited (old or new) the note is listed there, in the section of the kind it gave, with
/// “Filed in <Project> · Undo” under it; none or two and nothing happens. The same request as the
/// old suggestion (one per change, after the pause), never for a note he only opened, one the app
/// or another device changed, one kept from Claude, one in a project or one filed once, nor while
/// Library AI is off or has no key. Temp libraries only; a fake Claude.
@MainActor
final class AutoFileTests: XCTestCase {
    private var root: URL!
    private var window: NSWindow?

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-autofile-\(UUID().uuidString)")
    }

    override func tearDown() {
        window?.close()
        window = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    /// Answers the project question with `reply`; everything else (Library AI's own reading) fails.
    final class FakeClaude {
        var inputs: [String] = []
        var reply = #"{"projects":[{"name":"Deal","kind":"research","reason":"About the buyer."}]}"#
        var request: AIRequest {
            { [unowned self] _, input in
                guard input.hasPrefix("The projects:") else { throw CancellationError() }
                self.inputs.append(input)
                return self.reply
            }
        }
    }

    private var library: URL { root.appendingPathComponent("library") }
    private var support: URL { root.appendingPathComponent("support") }
    private let deal = "Projects/Deal"

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    private func makeModel(_ fake: FakeClaude, key: Bool = true, aiOn: Bool = true) async throws -> AppModel {
        for (path, text) in ["old.md": "# Old note\n\nThe buyer, from last year.", "Work/kickoff.md": "# Kickoff\n\nFirst call."] {
            let url = library.appendingPathComponent(path)
            if FileManager.default.fileExists(atPath: url.path) { continue }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        if !FileManager.default.fileExists(atPath: library.appendingPathComponent(deal).path) {
            try ProjectPageTests.writeProject(library, name: "Deal", entries: [("Work/kickoff.md", .notes)], description: "Selling the company.")
            try ProjectPageTests.writeProject(library, name: "Launch")
        }
        let suite = "ec-autofile-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let ai = LibraryAIController(requestProvider: { role in key && role == .reading ? fake.request : nil },
                                     location: { _ in self.support.appendingPathComponent("index.json") }, defaults: defaults)
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in self.support.appendingPathComponent("c.json") }, libraryAI: ai,
                             pinsURL: { _ in self.support.appendingPathComponent("p.json") },
                             journalURL: { _ in self.support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in self.support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in self.support.appendingPathComponent("drafts") },
                             projectSuggestions: ProjectSuggestionController(delay: .milliseconds(30)))
        addTeardownBlock { @MainActor in ai.cancel(); model.projectSuggestions.cancel() }
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        self.window = window
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count >= 2 && model.projects.count == 2 }
        if aiOn { ai.setEnabled(true) }
        return model
    }

    /// A new note from All, typed and saved; returns its path once the library lists it.
    private func newNote(_ model: AppModel, _ text: String) async throws -> String {
        model.selectScope(.all)
        let before = Set(model.snapshot.sheets.map(\.path))
        model.newSheet()
        try await until { model.openSheet.map { !before.contains($0.path) } ?? false }
        let end = (model.editor.text as NSString).length
        model.editor.replace(NSRange(location: end, length: 0), with: text, selecting: NSRange(location: end + (text as NSString).length, length: 0))
        model.flushSave()
        let path = try XCTUnwrap(model.openSheet?.path)
        try await until { model.snapshot.sheets.contains { $0.path == path } }
        return path
    }

    private func projectFile(_ name: String = "Deal") throws -> String {
        try String(contentsOf: library.appendingPathComponent("Projects/\(name)/project.md"), encoding: .utf8)
    }

    func testTheEngineGivesKindsAndOnlyProjectsItWasSent() throws {
        let picks = try ProjectSuggestEngine.parse(#"{"projects":[{"name":" Deal","kind":"Research","reason":"r"},{"name":"deal","reason":"r"},{"name":"Nope","reason":"r"},{"name":"Launch","kind":"drafts","reason":"r"}]}"#,
                                                   names: ["Deal", "Launch"])
        XCTAssertEqual(picks, [.init(name: "Deal", kind: .research), .init(name: "Launch", kind: nil)], "matched once each; drafts is not Claude's to give")
        XCTAssertThrowsError(try ProjectSuggestEngine.parse("not json", names: ["Deal"]))
        XCTAssertTrue(ProjectSuggestEngine.system.contains(AIPrompts.safetyCore))
        XCTAssertTrue(ProjectSuggestEngine.rules.contains("Name one project only when you are sure"))
        // Sure means exactly one.
        XCTAssertEqual(AutoFile.pick(.init(revision: "r", projects: ["Projects/Deal"], kinds: ["Projects/Deal": "data"]))?.kind, .data)
        XCTAssertNil(AutoFile.pick(.init(revision: "r", projects: [])))
        XCTAssertNil(AutoFile.pick(.init(revision: "r", projects: ["Projects/Deal", "Projects/Launch"])))
        XCTAssertEqual(AutoFile.section(kind: nil, key: "Granola/Team/standup.md"), .conversations)
        XCTAssertEqual(AutoFile.section(kind: nil, key: "idea.md"), .thinking)
        // An answer file from before 2026-11-13 still reads, and so does the integration build's
        // (its `autoFileSince` is read past).
        let old = Data(#"{"notes":{"a.md":{"revision":"r","projects":["Projects/Deal"]}},"dismissed":[]}"#.utf8)
        let state = try XCTUnwrap(ProjectSuggestionState.legacy(old))
        XCTAssertEqual(state.state.notes["a.md"]?.projects, ["Projects/Deal"])
        XCTAssertTrue(state.filing.isEmpty)
        let integration = Data(#"{"notes":{},"dismissed":[{"path":"c.md","project":"Projects/Deal"}],"autoFileSince":784000000,"settled":["b.md"]}"#.utf8)
        XCTAssertEqual(ProjectSuggestionState.legacy(integration)?.filing,
                       FilingRecord(settled: ["b.md"], dismissed: [.init(path: "c.md", project: "Projects/Deal")]))
    }

    func testANewNoteIsFiledWhenClaudeIsSureAndUndoIsFinal() async throws {
        let fake = FakeClaude()
        let model = try await makeModel(fake)
        let path = try await newNote(model, "Buyer call\n\nThe buyer wants terms by Friday.")
        var heard: [String] = []
        let post = Announcer.shared.post
        Announcer.shared.post = { heard.append($0) }
        defer { Announcer.shared.post = post }
        await model.projectSuggestions.finishPending()
        for _ in 0..<100 where !heard.contains(where: { $0.hasPrefix("Claude filed") }) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(heard.filter { $0.hasPrefix("Claude filed") }, ["Claude filed this note in Deal"], "VoiceOver hears the filing line")
        XCTAssertEqual(fake.inputs.count, 1, "one request, the one the suggestion made")
        XCTAssertTrue(fake.inputs[0].contains("terms by Friday"))
        XCTAssertTrue(model.isInProject(path, deal), "filed")
        XCTAssertTrue(try projectFile().contains("## Research\n- [Buyer call]("), "in the section of the kind Claude gave")
        XCTAssertFalse(try String(contentsOf: library.appendingPathComponent(path), encoding: .utf8).contains("Deal"), "nothing written into the note")
        let line = try XCTUnwrap(model.autoFileNotice(for: path))
        XCTAssertEqual(line.project?.name, "Deal")
        XCTAssertEqual(AutoFiledLine.text(key: line.notice.key, path: path, project: line.project?.name), "Filed in Deal")
        XCTAssertTrue(model.projectSuggestions.isSettled(path))

        // Undo: off the project, and never filed again, whatever Claude says next.
        model.undoAutoFile(line.notice)
        XCTAssertFalse(model.isInProject(path, deal))
        XCTAssertNil(model.autoFileNotice(for: path))
        let end = (model.editor.text as NSString).length
        model.editor.replace(NSRange(location: end, length: 0), with: " And the price.", selecting: NSRange(location: end + 15, length: 0))
        model.flushSave()
        await model.projectSuggestions.finishPending()
        XCTAssertEqual(fake.inputs.count, 1, "not asked again")
        XCTAssertFalse(model.isInProject(path, deal))
        XCTAssertTrue(model.notInProjectSheets.contains { $0.path == path })
    }

    func testUnsureMeansNothingHappens() async throws {
        let fake = FakeClaude()
        fake.reply = #"{"projects":[{"name":"Deal","kind":"thinking","reason":"r"},{"name":"Launch","kind":"thinking","reason":"r"}]}"#
        let model = try await makeModel(fake)
        let two = try await newNote(model, "Two ways\n\nCould be either.")
        await model.projectSuggestions.finishPending()
        XCTAssertEqual(fake.inputs.count, 1)
        XCTAssertFalse(model.isInProject(two, deal) || model.isInProject(two, "Projects/Launch"), "two named: unsure")
        XCTAssertNil(model.autoFileNotice(for: two))
        fake.reply = #"{"projects":[]}"#
        let none = try await newNote(model, "Groceries\n\nMilk.")
        await model.projectSuggestions.finishPending()
        XCTAssertEqual(fake.inputs.count, 2)
        XCTAssertTrue(Set(model.notInProjectSheets.map(\.path)).isSuperset(of: [two, none]), "both stay Not in a project")
        XCTAssertFalse(model.projectSuggestions.isSettled(two), "unsure is not settled: Sort with Claude may try again")
    }

    /// “File old notes”: an old note he edits is filed like a new one; one he only opens, one a
    /// rescan, another device or the app itself changes is not.
    func testAnOldNoteHeEditsIsFiledAndOneHeOnlyTouchesIsNot() async throws {
        let fake = FakeClaude()
        let model = try await makeModel(fake)
        let other = library.appendingPathComponent("other.md")
        try Data("# Other\n\nThe buyer, last spring.".utf8).write(to: other)
        await model.refresh()

        // Opened, read, left; the library rescanned: nothing asked.
        model.selectedSheet = "old.md"
        try await until { model.openSheet?.path == "old.md" }
        model.flushSave()
        await model.refresh()
        await model.projectSuggestions.finishPending()
        XCTAssertTrue(fake.inputs.isEmpty, "opening and a rescan ask nothing")

        // Another device rewrites the open note (a sync lands it): reloaded, not asked.
        try Data("# Old note\n\nThe buyer, from last year. Edited on the phone.".utf8)
            .write(to: library.appendingPathComponent("old.md"))
        await model.refresh()
        try await until { model.editor.text.contains("Edited on the phone") }
        model.flushSave()
        await model.projectSuggestions.finishPending()
        XCTAssertTrue(fake.inputs.isEmpty, "another device's change is not his edit here")

        // The app changes the open note quietly (a transcript filled in): saved, not asked.
        let end = (model.editor.text as NSString).length
        XCTAssertTrue(model.editor.replaceQuietly([(range: NSRange(location: end, length: 0), replacement: "\n\nTranscript.")],
                                                  undoName: "Add Full Transcripts"))
        model.flushSave()
        await model.projectSuggestions.finishPending()
        XCTAssertTrue(try String(contentsOf: library.appendingPathComponent("old.md"), encoding: .utf8).contains("Transcript."), "saved")
        XCTAssertTrue(fake.inputs.isEmpty, "the app's own change asks nothing")

        // A sync rewrites a note the library already had (a meeting's later update): not asked.
        try Data("# Other\n\nThe buyer, last spring. Updated by the sync.".utf8).write(to: other)
        model.suggestArrivals([other])
        await model.projectSuggestions.finishPending()
        XCTAssertTrue(fake.inputs.isEmpty, "a sync's rewrite is the app's change")

        // He edits the old note: asked once and filed, like a new note.
        let typed = (model.editor.text as NSString).length
        model.editor.replace(NSRange(location: typed, length: 0), with: " More.", selecting: NSRange(location: typed + 6, length: 0))
        model.flushSave()
        await model.projectSuggestions.finishPending()
        XCTAssertEqual(fake.inputs.count, 1)
        XCTAssertTrue(model.isInProject("old.md", deal), "an old note he edits is filed")
        XCTAssertEqual(model.autoFileNotice(for: "old.md")?.project?.name, "Deal")
        XCTAssertFalse(model.isInProject("other.md", deal), "the one he did not touch waits for Sort with Claude")
        XCTAssertTrue(model.mayAutoFile("other.md"))
    }

    func testWhatIsNeverFiled() async throws {
        let fake = FakeClaude()
        let model = try await makeModel(fake)

        // A note made in a project: listed there, never asked about.
        model.openProject(deal)
        let before = Set(model.snapshot.sheets.map(\.path))
        model.newSheet()
        try await until { model.openSheet.map { !before.contains($0.path) } ?? false }
        let made = try XCTUnwrap(model.openSheet?.path)
        model.editor.replace(NSRange(location: (model.editor.text as NSString).length, length: 0), with: "Made here\n\nIn the project.",
                             selecting: NSRange(location: 0, length: 0))
        model.flushSave()
        await model.projectSuggestions.finishPending()
        XCTAssertTrue(fake.inputs.isEmpty)
        XCTAssertTrue(model.isInProject(model.openSheet?.path ?? made, deal))
        XCTAssertEqual(model.projects(containing: model.openSheet?.path ?? made).count, 1, "not filed anywhere else")

        // A note kept from Claude (Claude's own): never.
        let claudes = try await newNote(model, "Claude memo\n\nWritten by Claude.")
        model.markClaudeWritten(claudes, true)
        XCTAssertFalse(model.mayAutoFile(claudes))
    }

    func testNothingIsAskedWithLibraryAIOffOrWithoutAKey() async throws {
        let off = FakeClaude()
        let model = try await makeModel(off, aiOn: false)
        let path = try await newNote(model, "Buyer call\n\nTerms by Friday.")
        await model.projectSuggestions.finishPending()
        XCTAssertTrue(off.inputs.isEmpty, "Library AI off: nothing asked")
        XCTAssertFalse(model.isInProject(path, deal))
        XCTAssertFalse(model.autoFilingAvailable)

        window?.close()
        try? FileManager.default.removeItem(at: root)
        let keyless = FakeClaude()
        let other = try await makeModel(keyless, key: false)
        let note = try await newNote(other, "Buyer call\n\nTerms by Friday.")
        await other.projectSuggestions.finishPending()
        XCTAssertTrue(keyless.inputs.isEmpty, "no key: nothing asked")
        XCTAssertFalse(other.isInProject(note, deal))
    }

    func testTheLineEndsWhenTheOwnerLeavesTheNote() async throws {
        let fake = FakeClaude()
        let model = try await makeModel(fake)
        let path = try await newNote(model, "Buyer call\n\nTerms by Friday.")
        await model.projectSuggestions.finishPending()
        XCTAssertNotNil(model.autoFileNotice(for: path))
        model.selectedSheet = "old.md"
        try await until { model.openSheet?.path == "old.md" }
        XCTAssertNil(model.autoFileNotice(for: path), "left: the line is gone")
        XCTAssertTrue(model.isInProject(path, deal), "the filing stays")
    }

    /// A meeting a sync writes is asked about like a saved note, once the library lists it, and
    /// filed in the section Claude gives (here Conversations).
    func testAMeetingASyncBringsInIsFiled() async throws {
        let fake = FakeClaude()
        fake.reply = #"{"projects":[{"name":"Deal","kind":"conversations","reason":"The buyer call."}]}"#
        let model = try await makeModel(fake)
        let meeting = library.appendingPathComponent("Granola/Team/standup.md")
        try FileManager.default.createDirectory(at: meeting.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("# Standup\n\nOctober 14, 2026 · Ana Ruiz\n\nWe talked about the buyer.".utf8).write(to: meeting)
        model.suggestArrivals([meeting])
        await model.refresh()
        await model.projectSuggestions.finishPending()
        XCTAssertEqual(fake.inputs.count, 1)
        XCTAssertTrue(model.isInProject("Granola/Team/standup.md", deal))
        let file = try projectFile()
        XCTAssertTrue(file.contains("## Conversations\n- [Standup](../../Granola/Team/standup.md)"), file)
    }

    func testLegacyJournalPassageKeepsTopicsUntilTheNextDateAtAnyLevel() {
        let first = "### 3.02.26\n\n### Personal Growth\nReflection.\n## Current Life Assessment\nMore thoughts.\n"
        let second = "# 2026-03-03\n\nNext day.\n"
        let passage = JournalPassages.passage(in: "# Journal\n" + first + second, day: "2026-03-02")
        XCTAssertEqual(passage?.text, first.trimmingCharacters(in: .whitespacesAndNewlines))
        XCTAssertEqual(JournalPassages.passage(in: first + second, day: "2026-03-03")?.text,
                       second.trimmingCharacters(in: .whitespacesAndNewlines))
        XCTAssertEqual(JournalPassages.split("Journal.md#2026-03-02").day, "2026-03-02")
    }

    func testJournalPassagesAreReadByDay() {
        let text = "# Journal\n\n## 2026-10-16\n\n### Walk\n\nMorning.\n\n## 2026-10-15\n\nEvening.\n"
        let passage = JournalPassages.passage(in: text, day: "2026-10-16")
        XCTAssertEqual(passage?.title, "Journal · Oct 16 · Walk")
        XCTAssertEqual(passage?.text, "## 2026-10-16\n\n### Walk\n\nMorning.")
        XCTAssertEqual(JournalPassages.passage(in: text, day: "2026-10-15")?.text, "## 2026-10-15\n\nEvening.")
        XCTAssertNil(JournalPassages.passage(in: text, day: "2026-10-14"))
        XCTAssertEqual(JournalPassages.split("J.md#2026-10-16").day, "2026-10-16")
        XCTAssertNil(JournalPassages.split("Notes#1.md").day)
        let now = JournalPassages.date("2026-10-16")!
        XCTAssertEqual(JournalPassages.recentDays(in: text, now: now), ["2026-10-16", "2026-10-15"])
        XCTAssertEqual(JournalPassages.recentDays(in: text, now: now.addingTimeInterval(86_400)), ["2026-10-16"])
        // A passage follows its journal's move.
        var file = ProjectFile.adding(title: "Journal · Oct 16", target: "J.md#2026-10-16", section: .thinking, to: "# D\n", path: "Projects/D/project.md")
        XCTAssertTrue(file.contains("(../../J.md#2026-10-16)"))
        file = ProjectFile.remapping(from: "J.md", to: "Life/J.md", descendants: false, in: file, path: "Projects/D/project.md")
        XCTAssertEqual(ProjectFile.parse(file, path: "Projects/D/project.md").entries.first?.target, "Life/J.md#2026-10-16")
    }

    /// Claude's line shows in the footer's own row (2026-11-14): the editor keeps its frame when it
    /// appears (10 s after a save, while he may be typing) and when Undo takes it away.
    func testTheFiledLineNeverMovesTheEditor() async throws {
        let fake = FakeClaude()
        let model = try await makeModel(fake)
        let path = try await newNote(model, "Buyer call\n\nThe buyer wants terms by Friday.")
        await model.projectSuggestions.finishPending()
        let notice = try XCTUnwrap(model.autoFileNotice(for: path)).notice
        for phone in [false, true] {
            let size = phone ? NSSize(width: 402, height: 500) : NSSize(width: 900, height: 600)
            let host = NSHostingView(rootView: NotePane().environment(model).environment(\.phoneLayout, phone)
                .environment(\.theme, .standard).environment(\.solidGlass, true))
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }
            func editorFrame() throws -> NSRect {
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                host.layoutSubtreeIfNeeded()
                let scroll = try XCTUnwrap(model.editor.textView?.enclosingScrollView)
                return scroll.convert(scroll.bounds, to: host)
            }
            let side = phone ? "phone" : "Mac"
            model.autoFileNotices[path] = notice
            let filed = try editorFrame()
            // Gone (Undo, or leaving the note) and back: the same frame each time.
            model.autoFileNotices[path] = nil
            let plain = try editorFrame()
            XCTAssertEqual(filed, plain, "\(side): the editor's frame with and without the line")
            model.autoFileNotices[path] = notice
            XCTAssertEqual(try editorFrame(), plain, "\(side): unchanged when the line appears")
            XCTAssertEqual(plain.height, filed.height, accuracy: 0.5)
        }
    }

    /// The line under a filed note: the Mac window and the iPhone note, light and dark.
    func testFiledLineSnapshots() async throws {
        let fake = FakeClaude()
        let model = try await makeModel(fake)
        let path = try await newNote(model, "Buyer call\n\nThe buyer wants terms by Friday, and a call with the board next week.")
        await model.projectSuggestions.finishPending()
        XCTAssertNotNil(model.autoFileNotice(for: path))
        model.setDrawer(open: true)
        for dark in [false, true] {
            try write(renderWindow(model, dark: dark), "auto-filed-mac-\(dark ? "dark" : "light")")
        }
        let phone = NSSize(width: 402, height: 400)
        try write(NoInboxTests.render(NotePane().environment(model).environment(\.phoneLayout, true)
            .frame(width: phone.width, height: phone.height), size: phone, dark: false), "auto-filed-phone-light")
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
