import AppKit
import SwiftUI
import XCTest

/// Draft with Claude: the engine's prompt and material, the controller with a fake stream, and
/// the app placing drafts in the Draft pane, kept outside the library (`DraftStore`) until Keep as Note.
@MainActor
final class DraftTests: XCTestCase {
    private var root: URL!
    private var scopeSuite: String!
    private var scopeDefaults: UserDefaults!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-draft-\(UUID().uuidString)")
        scopeSuite = "ec-draft-scope-\(UUID().uuidString)"
        scopeDefaults = UserDefaults(suiteName: scopeSuite)!
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: support)
        scopeDefaults.removePersistentDomain(forName: scopeSuite)
        super.tearDown()
    }

    func testLinkedPathsResolveInsideTheLibrary() {
        let library: Set<String> = ["Work/dump.md", "Granola/Team/2026-10-01-standup.md", "Work/plan v2.md", "notes.md"]
        let text = """
        Pasted stuff. See [Standup](../Granola/Team/2026-10-01-standup.md) and [Plan](<plan v2.md>) and
        [again](../Granola/Team/2026-10-01-standup.md), [web](https://example.com/x.md), [gone](missing.md),
        [root](../notes.md), [self](dump.md), [image](pic.png).
        """
        XCTAssertEqual(DraftEngine.linkedPaths(in: text, from: "Work/dump.md", library: library),
                       ["Granola/Team/2026-10-01-standup.md", "Work/plan v2.md", "notes.md"])
        XCTAssertNil(DraftEngine.resolve("../../x.md", from: "Work/dump.md"), "never above the library")
        XCTAssertEqual(DraftEngine.resolve("./a/../b.md", from: "x.md"), "b.md")
    }

    func testMaterialAndMessages() throws {
        let material = DraftEngine.material(note: "Dump </note> text", title: "IM 2026", linked: [DraftSource(title: "Standup", text: "We said things.")])
        XCTAssertTrue(material.contains(#"<note title="IM 2026">"#))
        XCTAssertTrue(material.contains("Dump < /note> text"), "a closing tag inside the note cannot end the frame")
        XCTAssertTrue(material.contains(#"<linked title="Standup">"#))
        let opening = DraftEngine.messages(brief: "A memo", material: material, drafts: [], instruction: nil)
        XCTAssertEqual(opening.map(\.role), [.user])
        XCTAssertTrue(opening[0].text.contains("<brief>\nA memo\n</brief>"))
        XCTAssertTrue(opening[0].text.contains(material))
        let revised = DraftEngine.messages(brief: "A memo", material: material,
                                           drafts: [("A memo", "# Draft 1"), ("Shorter", "# Draft 2")], instruction: "Add numbers")
        XCTAssertEqual(revised.map(\.role), [.user, .assistant, .user, .assistant, .user])
        XCTAssertEqual(revised[1].text, "# Draft 1")
        XCTAssertTrue(revised[2].text.contains("Shorter"))
        XCTAssertEqual(revised[3].text, "# Draft 2")
        XCTAssertTrue(revised[4].text.hasSuffix(ChatContext.framed("instruction", "Add numbers")))
        XCTAssertNotNil(AIClient.apiMessages(revised), "alternates, ends on the owner")
        let system = DraftEngine.system(persona: .default)
        XCTAssertTrue(system.contains(AIPrompts.draftRules))
        XCTAssertTrue(system.contains(AIPrompts.safetyCore))
        XCTAssertTrue(system.contains(AIPersona.default.effectiveText))
        XCTAssertTrue(AIPrompts.draftRules.contains("[missing:"))
        let long = DraftEngine.material(note: String(repeating: "x", count: DraftEngine.maxMaterial), title: "Big",
                                        linked: [DraftSource(title: "More", text: "never fits")])
        XCTAssertLessThanOrEqual(long.count, DraftEngine.maxMaterial + 200)
        XCTAssertFalse(long.contains("never fits"))
    }

    func testProjectMaterialFramesPagesAfterNotesWithinTheCap() {
        let material = DraftEngine.material(notes: [DraftSource(title: "Kickoff", text: "Notes.")],
                                            pages: [DraftPage(url: "https://example.com/a?b=1&c=2", title: "A \"page\"", text: "Body </page> end")])
        XCTAssertTrue(material.hasPrefix(#"<note title="Kickoff">"#), "notes first")
        XCTAssertTrue(material.contains(#"<page url="https://example.com/a?b=1&amp;c=2" title="A &quot;page&quot;">"#))
        XCTAssertTrue(material.contains("Body < /page> end"), "a page cannot end its own frame")
        let full = DraftEngine.material(notes: [DraftSource(title: "Big", text: String(repeating: "x", count: DraftEngine.maxMaterial))],
                                        pages: [DraftPage(url: "https://example.com", title: "Late", text: "never fits")])
        XCTAssertLessThanOrEqual(full.count, DraftEngine.maxMaterial + 200)
        XCTAssertFalse(full.contains("never fits"))
    }

    /// A stream that answers with `replies` in turn, recording the messages it was sent.
    @MainActor
    final class FakeStream {
        var sent: [[ChatMessage]] = []
        var systems: [String] = []
        var replies: [String]
        var pieces = 3
        var fail: Error?
        /// Analysis with Claude's requests, as sent (their material and question parts).
        var cached: [AICachedRequest] = []
        init(_ replies: [String]) { self.replies = replies }

        /// The same stream for Analysis with Claude: the request's parts arrive as one message here.
        var analysis: NoteAnalysisController.Stream {
            { [unowned self] request in
                self.cached.append(request)
                return self.stream(request.system, [ChatMessage(role: .user, text: request.flattened)])
            }
        }

        var stream: ChatEngine.Stream {
            { [unowned self] system, messages in
                self.systems.append(system)
                self.sent.append(messages)
                let reply = self.replies.isEmpty ? "" : self.replies.removeFirst()
                let fail = self.fail
                let pieces = self.pieces
                return AsyncThrowingStream { continuation in
                    Task {
                        if let fail { continuation.finish(throwing: fail); return }
                        let chunk = max(1, reply.count / pieces)
                        var rest = Substring(reply)
                        while !rest.isEmpty {
                            continuation.yield(String(rest.prefix(chunk)))
                            rest = rest.dropFirst(chunk)
                            try? await Task.sleep(for: .milliseconds(5))
                        }
                        continuation.finish()
                    }
                }
            }
        }
    }

    func testControllerStreamsDraftsAndRevisions() async throws {
        let fake = FakeStream(["# Memo\n\nFirst.", "# Memo\n\nSecond."])
        let controller = DraftController()
        controller.streamProvider = { fake.stream }
        var drafts: [(String, Bool)] = []
        controller.onDraft = { drafts.append(($0, $1)) }
        controller.begin(sourcePath: "Work/dump.md", material: "<note>m</note>", brief: "A memo")
        XCTAssertTrue(controller.isWorking)
        await controller.finish()
        XCTAssertFalse(controller.isWorking)
        XCTAssertEqual(controller.turns.map(\.draft), ["# Memo\n\nFirst."])
        XCTAssertEqual(controller.turns.first?.instruction, "A memo")
        XCTAssertEqual(drafts.map(\.0), ["# Memo\n\nFirst."])
        XCTAssertEqual(drafts.first?.1, true)
        XCTAssertEqual(fake.sent[0].count, 1)
        controller.revise("Shorter")
        await controller.finish()
        XCTAssertEqual(controller.turns.count, 2)
        XCTAssertEqual(drafts.last?.1, false)
        XCTAssertEqual(fake.sent[1].map(\.role), [.user, .assistant, .user])
        XCTAssertEqual(fake.sent[1][1].text, "# Memo\n\nFirst.")
        XCTAssertTrue(fake.systems[0].contains(AIPrompts.draftRules))
        XCTAssertTrue(controller.concerns("Work/dump.md"))

        // Cancel drops the document in progress; an error is a fixed message; no key says so.
        fake.replies = ["# Memo\n\nThird."]
        fake.pieces = 20
        controller.revise("Longer")
        try await Task.sleep(for: .milliseconds(20))
        controller.cancel()
        await controller.finish()
        XCTAssertEqual(controller.turns.count, 2)
        XCTAssertEqual(controller.streamingText, "")
        fake.fail = LibraryAIError.http(529)
        controller.revise("Again")
        await controller.finish()
        XCTAssertEqual(controller.error, LibraryAIError.http(529).localizedDescription)
        XCTAssertEqual(drafts.count, 2)
        controller.streamProvider = { nil }
        controller.revise("Once more")
        XCTAssertEqual(controller.error, LibraryAIError.noKey.localizedDescription)
        XCTAssertFalse(controller.isWorking)
        controller.reset()
        XCTAssertNil(controller.sourcePath)
        XCTAssertTrue(controller.turns.isEmpty)
    }

    /// Waits (≤ 2 s) for `condition`, letting tasks and scans run.
    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    }

    /// A window holding `scroll` (offscreen, never ordered front).
    private func host(_ scroll: NSScrollView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        return window
    }

    private func read(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// Drafts and the Claude-written ledger live here, outside the library (`root`).
    private var support: URL { root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-support") }
    private var drafts: URL { support.appendingPathComponent("drafts") }

    private func makeModel() -> AppModel {
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in self.support.appendingPathComponent("connections.json") },
                             pinsURL: { _ in self.support.appendingPathComponent("pins.json") },
                             journalURL: { _ in self.support.appendingPathComponent("journal.json") },
                             claudeNotesURL: { _ in self.support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in self.drafts }, scopeDefaults: scopeDefaults)
        addTeardownBlock { @MainActor in model.libraryAI.cancel(); model.draft.cancel() }
        return model
    }

    static let dump = "# IM 2026 Thoughts\n\nWe're not seeing success in two domains.\n\nSee [Standup](../Granola/Team/standup.md).\n"
    static let source = "Work/im-2026-thoughts.md"
    static let standup = "Granola/Team/standup.md"

    /// A library with the source note and the meeting it links to.
    private func writeLibrary() throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Work"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Granola/Team"), withIntermediateDirectories: true)
        try Data(Self.dump.utf8).write(to: root.appendingPathComponent(Self.source))
        try Data("# Standup\n\nFundraising is slow this quarter.".utf8).write(to: root.appendingPathComponent(Self.standup))
    }

    private func session(_ id: String) throws -> DraftSession {
        try XCTUnwrap(DraftStore.load(id, in: drafts)?.session)
    }

    /// The Draft pane: the document lands in the pane's editor (the source stays open) and in a
    /// draft file outside the library, so the drawer lists nothing new; revisions replace it as one
    /// undo step in the pane; the writer's edits are saved there and sent with the next revision;
    /// × keeps the draft, and ⇧⌘D on the source brings it back after another note put it away.
    func testTheDraftLivesOutsideTheLibraryInThePane() async throws {
        try writeLibrary()
        let model = makeModel()
        let window = host(model.editor.makeScrollView())
        defer { window.close() }
        let paneWindow = host(model.draftEditor.makeScrollView())
        defer { paneWindow.close() }
        let first = "# Board Memo\n\nFundraising is slow this quarter."
        let fake = FakeStream([first, "# Board Memo\n\nShorter."])
        model.draft.streamProvider = { fake.stream }
        await model.openLibrary(root, persist: false)
        try await until { model.snapshot.sheets.count >= 2 }
        model.selectedSheet = Self.source
        XCTAssertEqual(model.editor.text, Self.dump)
        XCTAssertTrue(model.canDraft)

        model.openDraftPane()
        XCTAssertTrue(model.showsDraftPane)
        XCTAssertTrue(model.draftPaneVisible)
        XCTAssertEqual(model.draftSourceTitle, "IM 2026 Thoughts")
        XCTAssertEqual(model.draftEditor.text, "")
        model.startDraft(brief: "A memo for the board")
        await model.draft.finish()
        let sentMaterial = try XCTUnwrap(fake.sent.first?.first?.text)
        XCTAssertTrue(sentMaterial.contains("We're not seeing success"), "the note is the material")
        XCTAssertTrue(sentMaterial.contains("Fundraising is slow this quarter."), "the linked meeting too")
        XCTAssertTrue(sentMaterial.contains(#"<linked title="Standup">"#))

        // Outside the library: a draft file and its session; the library and the drawer are unchanged.
        let draftURL = try XCTUnwrap(model.draft.draftURL)
        let id = try XCTUnwrap(model.draft.sessionID)
        XCTAssertEqual(id, DraftStore.id(sourcePath: Self.source, projectPath: nil))
        XCTAssertEqual(draftURL, drafts.appendingPathComponent(id).appendingPathComponent("draft.md"))
        XCTAssertEqual(try String(contentsOf: draftURL, encoding: .utf8), first)
        let saved = try session(id)
        XCTAssertEqual(saved.sourcePath, Self.source)
        XCTAssertNil(saved.projectPath)
        XCTAssertEqual(saved.brief, "A memo for the board")
        XCTAssertEqual(saved.instructions, ["A memo for the board"])
        XCTAssertEqual(saved.materialLabel, "“IM 2026 Thoughts”")
        let sessionText = try String(contentsOf: drafts.appendingPathComponent(id).appendingPathComponent("session.json"), encoding: .utf8)
        XCTAssertFalse(sessionText.contains("Fundraising"), "neither the draft nor the material is in the session")
        await model.refresh()
        XCTAssertEqual(Set(model.snapshot.sheets.map(\.path)), [Self.source, Self.standup], "nothing new in the library")
        XCTAssertEqual(Set(model.recentSections().flatMap(\.sheets).map(\.path)), [Self.source, Self.standup], "nor in the drawer")
        XCTAssertEqual(try read(Self.source), Self.dump, "the source is untouched")
        XCTAssertEqual(model.openSheet?.path, Self.source, "the source stays open on the note side")
        XCTAssertEqual(model.draftEditor.text, first, "the draft is in the pane")
        XCTAssertTrue(model.draftEditor.isEditable)
        XCTAssertEqual(model.draftStats.words, 7)

        // The writer edits the pane: saved to the draft file, and the next revision starts from it.
        let end = NSRange(location: model.draftEditor.storage.length, length: 0)
        model.draftEditor.replace(end, with: "\n\nAsk for the bridge round.", selecting: NSRange(location: end.location, length: 0))
        let edited = first + "\n\nAsk for the bridge round."
        XCTAssertEqual(model.draftStats.words, 12)
        model.flushDraftSave()
        XCTAssertEqual(try String(contentsOf: draftURL, encoding: .utf8), edited)
        XCTAssertEqual(model.editor.text, Self.dump, "the note side never sees the pane's edits")

        // A revision: the pane is read-only while it streams, then the new text replaces it as one undo step.
        model.reviseDraft("Shorter")
        XCTAssertFalse(model.draftEditor.isEditable)
        await model.draft.finish()
        XCTAssertEqual(fake.sent[1].map(\.role), [.user, .assistant, .user])
        XCTAssertEqual(fake.sent[1][1].text, edited, "the edited draft is what Claude revises")
        XCTAssertEqual(model.draftEditor.text, "# Board Memo\n\nShorter.")
        XCTAssertTrue(model.draftEditor.isEditable)
        XCTAssertEqual(try String(contentsOf: draftURL, encoding: .utf8), "# Board Memo\n\nShorter.")
        XCTAssertEqual(try session(id).instructions, ["A memo for the board", "Shorter"])
        let undo = try XCTUnwrap(model.draftEditor.textView?.undoManager)
        XCTAssertFalse(undo === model.editor.textView?.undoManager, "the pane has its own undo history")
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        XCTAssertEqual(model.draftEditor.text, edited, "undo restores the draft as it was")
        model.flushDraftSave()
        XCTAssertEqual(try String(contentsOf: draftURL, encoding: .utf8), edited)

        // The Format menu acts on the pane while its text has focus.
        XCTAssertTrue(model.formatEditor === model.editor)
        paneWindow.makeFirstResponder(model.draftEditor.textView)
        XCTAssertTrue(model.formatEditor === model.draftEditor)
        paneWindow.makeFirstResponder(nil)

        // Stop: the pane goes back to the last kept draft.
        fake.replies = ["# Board Memo\n\nA much longer third version of the memo."]
        fake.pieces = 20
        model.reviseDraft("Longer")
        try await until { !model.draft.streamingText.isEmpty }
        model.showDraftStream()
        XCTAssertTrue("# Board Memo\n\nA much longer third version of the memo.".hasPrefix(model.draftEditor.text))
        XCTAssertFalse(model.draftEditor.isEditable)
        model.draft.cancel()
        await model.draft.finish()
        XCTAssertEqual(model.draftEditor.text, edited)
        XCTAssertTrue(model.draftEditor.isEditable)

        // × keeps the draft; ⇧⌘D shows it again, and again closes it.
        model.closeDraftPane()
        XCTAssertFalse(model.showsDraftPane)
        XCTAssertTrue(FileManager.default.fileExists(atPath: draftURL.path))
        model.toggleDraftPane()
        XCTAssertTrue(model.showsDraftPane)
        XCTAssertEqual(model.draftEditor.text, edited)
        XCTAssertEqual(model.draft.turns.count, 2, "the session is kept")
        model.toggleDraftPane()
        XCTAssertFalse(model.showsDraftPane, "⇧⌘D again closes it")

        // Another note puts the session away (its draft stays on disk); the source brings it back.
        model.selectedSheet = Self.standup
        model.openDraftPane()
        XCTAssertEqual(model.claudePaneMode, .draft)
        XCTAssertTrue(model.draft.turns.isEmpty)
        XCTAssertEqual(model.draftEditor.text, "")
        XCTAssertTrue(FileManager.default.fileExists(atPath: draftURL.path))
        model.selectedSheet = Self.source
        model.openDraftPane()
        XCTAssertEqual(model.draft.turns.map(\.instruction), ["A memo for the board", "Shorter"])
        XCTAssertEqual(model.draftEditor.text, edited)
        XCTAssertEqual(AppShortcut.draftWithClaude.display, "⇧⌘D")
        XCTAssertEqual(AppShortcut.draftWithClaude.menu, .file)
        XCTAssertTrue(AppShortcut.draftWithClaude.macOnly)
    }

    /// Write It Up streaming in: a scroll down and a selection made mid-stream hold through the end
    /// (the document then turns editable where the reader is), the pane loads once, then only grows.
    func testTheStreamingDraftKeepsTheReadersPlaceAndSelection() async throws {
        try writeLibrary()
        let model = makeModel()
        let window = host(model.editor.makeScrollView())
        defer { window.close() }
        let paneWindow = host(model.draftEditor.makeScrollView())
        defer { paneWindow.close() }
        let reply = NoteAnalysisTests.longReply
        let fake = FakeStream([reply])
        fake.pieces = 200
        model.draft.streamProvider = { fake.stream }
        await model.openLibrary(root, persist: false)
        try await until { model.snapshot.sheets.count >= 2 }
        model.selectedSheet = Self.source
        model.openDraftPane()
        let editor = model.draftEditor
        let loads = editor.loads
        var shown = "", updates = 0
        // The pane's `.onChange(of: draft.streamingText)`.
        func follow() {
            guard model.draft.streamingText != shown else { return }
            shown = model.draft.streamingText
            updates += 1
            model.showDraftStream()
        }
        model.startDraft(brief: "A long memo")
        for _ in 0..<1_000 where model.draft.isWorking && (model.draft.streamingText as NSString).length < reply.count / 3 {
            follow()
            try await Task.sleep(for: .milliseconds(2))
        }
        follow()
        XCTAssertTrue(model.draft.isWorking, "mid-stream")
        XCTAssertFalse(editor.isEditable)
        let tv = try XCTUnwrap(editor.textView)
        let scroll = try XCTUnwrap(tv.enclosingScrollView)
        tv.layoutManager?.ensureLayout(for: try XCTUnwrap(tv.textContainer))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 300))
        scroll.reflectScrolledClipView(scroll.contentView)
        let selection = NSRange(location: 40, length: 12)
        tv.setSelectedRange(selection)
        for _ in 0..<2_000 where model.draft.isWorking {
            follow()
            try await Task.sleep(for: .milliseconds(2))
        }
        await model.draft.finish()
        follow()
        XCTAssertEqual(editor.text, reply, "the whole document")
        XCTAssertTrue(editor.isEditable, "the finished draft is the writer's to edit")
        XCTAssertEqual(scroll.contentView.bounds.minY, 300, accuracy: 1, "the reader's scroll position held")
        XCTAssertEqual(tv.selectedRange(), selection, "the reader's selection held")
        XCTAssertEqual(editor.loads - loads, 1, "the brief clears the pane once; the document only grows")
        XCTAssertLessThan(updates, 60)
        XCTAssertEqual(model.draftStats.words, MarkdownText.stats(reply).words)
    }

    /// A relaunch (a new model on the same library and drafts folder): ⇧⌘D on the source reopens
    /// the session with its instructions and the draft file's text; the next revision reads the
    /// material again and sends the brief, that draft and the new instruction.
    func testASessionSurvivesARelaunch() async throws {
        try writeLibrary()
        let before = makeModel()
        let window = host(before.editor.makeScrollView())
        defer { window.close() }
        let paneWindow = host(before.draftEditor.makeScrollView())
        defer { paneWindow.close() }
        let fake = FakeStream(["# Memo\n\nFirst.", "# Memo\n\nSecond."])
        before.draft.streamProvider = { fake.stream }
        await before.openLibrary(root, persist: false)
        try await until { before.snapshot.sheets.count >= 2 }
        before.selectedSheet = Self.source
        before.openDraftPane()
        before.startDraft(brief: "A memo")
        await before.draft.finish()
        before.reviseDraft("Shorter")
        await before.draft.finish()
        let end = NSRange(location: before.draftEditor.storage.length, length: 0)
        before.draftEditor.replace(end, with: " Edited.", selecting: NSRange(location: end.location, length: 0))
        before.flushDraftSave()
        let id = try XCTUnwrap(before.draft.sessionID)
        XCTAssertEqual(try String(contentsOf: DraftStore.draftURL(id, in: drafts), encoding: .utf8), "# Memo\n\nSecond. Edited.")
        before.libraryAI.cancel()

        let after = makeModel()
        let afterWindow = host(after.editor.makeScrollView())
        defer { afterWindow.close() }
        let next = FakeStream(["# Memo\n\nThird."])
        after.draft.streamProvider = { next.stream }
        await after.openLibrary(root, persist: false)
        try await until { after.snapshot.sheets.count >= 2 }
        after.selectedSheet = Self.source
        XCTAssertTrue(after.draft.turns.isEmpty, "nothing until ⇧⌘D")
        after.openDraftPane()
        XCTAssertEqual(after.draft.turns.map(\.instruction), ["A memo", "Shorter"])
        XCTAssertEqual(after.draftEditor.text, "# Memo\n\nSecond. Edited.")
        XCTAssertTrue(after.draftEditor.isEditable)
        XCTAssertEqual(after.draft.materialLabel, "“IM 2026 Thoughts”")
        XCTAssertTrue(after.draft.needsMaterial)

        after.reviseDraft("Add numbers")
        await after.draft.finish()
        let sent = try XCTUnwrap(next.sent.first)
        XCTAssertEqual(sent.map(\.role), [.user, .assistant, .user])
        XCTAssertTrue(sent[0].text.contains("We're not seeing success"), "the material is read again")
        XCTAssertTrue(sent[0].text.contains("<brief>\nA memo\n</brief>"))
        XCTAssertEqual(sent[1].text, "# Memo\n\nSecond. Edited.", "the latest draft as it is on disk")
        XCTAssertTrue(sent[2].text.contains("Add numbers"))
        XCTAssertEqual(after.draftEditor.text, "# Memo\n\nThird.")
        XCTAssertEqual(try session(id).instructions, ["A memo", "Shorter", "Add numbers"])
        XCTAssertFalse(after.draft.needsMaterial)
    }

    /// Insert at Caret puts the draft into the open note as one undo step and keeps it; Keep as
    /// Note makes it a Claude-written note beside the source, opens it and deletes the draft;
    /// Discard deletes a draft and empties the pane.
    func testInsertAtCaretKeepAsNoteAndDiscard() async throws {
        try writeLibrary()
        let model = makeModel()
        let window = host(model.editor.makeScrollView())
        defer { window.close() }
        let paneWindow = host(model.draftEditor.makeScrollView())
        defer { paneWindow.close() }
        let first = "# Board Memo\n\nFundraising is slow this quarter."
        let fake = FakeStream([first, "# Second Memo\n\nThrown away."])
        model.draft.streamProvider = { fake.stream }
        await model.openLibrary(root, persist: false)
        try await until { model.snapshot.sheets.count >= 2 }
        model.selectedSheet = Self.source
        model.openDraftPane()
        XCTAssertFalse(model.canKeepDraft, "nothing to keep yet")
        XCTAssertFalse(model.canInsertDraft)
        model.startDraft(brief: "A memo for the board")
        await model.draft.finish()
        let folder = try XCTUnwrap(model.draft.draftURL).deletingLastPathComponent()

        // Insert at Caret: at the end of the note, blank line before, one undo step; the draft stays.
        XCTAssertTrue(model.canInsertDraft)
        model.editor.selection = NSRange(location: model.editor.storage.length, length: 0)
        model.insertDraftAtCaret()
        XCTAssertEqual(model.editor.text, Self.dump + "\n" + first + "\n")
        let undo = try XCTUnwrap(model.editor.textView?.undoManager)
        XCTAssertEqual(undo.undoActionName, "Insert Draft")
        undo.undo()
        XCTAssertEqual(model.editor.text, Self.dump, "one undo takes it out")
        model.flushSave()
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path), "the draft stays")
        XCTAssertEqual(model.draftEditor.text, first)

        // Keep as Note: a note beside the source, Claude-written, open; the draft and session gone.
        XCTAssertTrue(model.canKeepDraft)
        model.keepDraftAsNote()
        XCTAssertEqual(model.openSheet?.path, "Work/board-memo.md")
        XCTAssertEqual(model.editor.text, first)
        XCTAssertEqual(try read("Work/board-memo.md"), first)
        XCTAssertTrue(model.isClaudeWritten("Work/board-memo.md"))
        XCTAssertFalse(model.isClaudeWritten(Self.source))
        XCTAssertFalse(model.showsDraftPane)
        XCTAssertNil(model.draft.sessionID)
        XCTAssertTrue(model.draft.turns.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        try await until { model.snapshot.contains("Work/board-memo.md") }

        // Discard: the draft folder goes, the pane empties and stays for a new brief.
        model.selectedSheet = Self.source
        model.openDraftPane()
        XCTAssertTrue(model.draft.turns.isEmpty, "a kept draft is not reopened")
        model.startDraft(brief: "Another memo")
        await model.draft.finish()
        let second = try XCTUnwrap(model.draft.draftURL).deletingLastPathComponent()
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
        model.discardDraft()
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
        XCTAssertEqual(model.draftEditor.text, "")
        XCTAssertFalse(model.draftEditor.isEditable)
        XCTAssertTrue(model.draft.turns.isEmpty)
        XCTAssertNil(model.draft.draftURL)
        XCTAssertTrue(model.showsDraftPane)
        XCTAssertEqual(Set(model.snapshot.sheets.map(\.path)), [Self.source, Self.standup, "Work/board-memo.md"])

        // On a project page there is no note to insert into.
        fake.replies = ["# Third\n\nText."]
        model.startDraft(brief: "A third memo")
        await model.draft.finish()
        try ProjectPageTests.writeProject(root, name: "Work")
        await model.refresh()
        model.openProject("Projects/Work")
        XCTAssertFalse(model.canInsertDraft)
    }

    /// Drafts no one reopened for 30 days are deleted at launch; younger ones stay.
    func testPruneRemovesDraftsOlderThanThirtyDays() throws {
        let now = Date()
        func save(_ id: String, daysAgo: Double) throws {
            let date = now.addingTimeInterval(-daysAgo * 86_400)
            try DraftStore.save(DraftSession(id: id, sourcePath: "\(id).md", projectPath: nil, materialLabel: "", brief: "B",
                                             instructions: ["B"], created: date, updated: date), text: "# Draft", in: drafts)
        }
        try save("old", daysAgo: 31)
        try save("young", daysAgo: 29)
        DraftStore.prune(drafts, now: now)
        XCTAssertNil(DraftStore.load("old", in: drafts))
        XCTAssertEqual(DraftStore.load("young", in: drafts)?.text, "# Draft")
        XCTAssertNotEqual(DraftStore.id(sourcePath: "Deal/a.md", projectPath: "Deal"), DraftStore.id(sourcePath: "Deal/a.md", projectPath: nil))
        XCTAssertEqual(DraftStore.id(sourcePath: "Deal/a.md", projectPath: "Deal"), DraftStore.id(sourcePath: "Deal/b.md", projectPath: "Deal"),
                       "one draft per project")
    }

    func testEditsAmendOnlyTheLatestDraft() async {
        let fake = FakeStream(["# One", "# Two"])
        let controller = DraftController()
        controller.streamProvider = { fake.stream }
        var stops = 0
        controller.onStopped = { stops += 1 }
        controller.amendLatestDraft("nothing yet")
        XCTAssertTrue(controller.turns.isEmpty)
        controller.begin(sourcePath: "a.md", material: "m", brief: "A memo")
        await controller.finish()
        controller.amendLatestDraft("# One, edited")
        XCTAssertEqual(controller.turns.map(\.draft), ["# One, edited"])
        controller.revise("More")
        controller.amendLatestDraft("ignored while working")
        await controller.finish()
        XCTAssertEqual(controller.turns.map(\.draft), ["# One, edited", "# Two"])
        XCTAssertEqual(fake.sent[1][1].text, "# One, edited")
        XCTAssertEqual(stops, 0, "a finished document is not a stop")
        controller.cancel()
        XCTAssertEqual(stops, 0, "nothing was working")
        fake.fail = LibraryAIError.http(529)
        controller.revise("Again")
        await controller.finish()
        XCTAssertEqual(stops, 1, "an error goes back to the last draft")
    }

    /// A project lists notes from any folder: a draft from it reads them all, lands in the Inbox
    /// listed in the project, and the session follows the project.
    func testADraftReadsEverythingTheProjectLists() async throws {
        for folder in ["Deal/Research", "Granola/Team", ".ecpad"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try Data("# Dump one\n\nFirst pile of thoughts.".utf8).write(to: root.appendingPathComponent("Deal/dump-one.md"))
        try Data("# Dump two\n\nPasted meeting notes here.".utf8).write(to: root.appendingPathComponent("Deal/dump-two.md"))
        try Data("# Numbers\n\nRevenue 10m.".utf8).write(to: root.appendingPathComponent("Deal/Research/numbers.md"))
        try Data("# Elsewhere\n\nNot in the project.".utf8).write(to: root.appendingPathComponent("elsewhere.md"))
        try Data("# Standup\n\nA synced meeting.".utf8).write(to: root.appendingPathComponent("Granola/Team/standup.md"))
        try ProjectPageTests.writeProject(root, name: "Deal", entries: [("Deal/dump-one.md", .notes), ("Deal/dump-two.md", .notes),
                                                                      ("Deal/Research/numbers.md", .notes)])
        let deal = ProjectPageTests.deal
        let model = makeModel()
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        defer { window.close() }
        let fake = FakeStream(["# Deal Memo\n\nRevenue 10m."])
        model.draft.streamProvider = { fake.stream }
        await model.openLibrary(root, persist: false)
        for _ in 0..<200 where model.snapshot.sheets.count < 5 { try await Task.sleep(for: .milliseconds(10)) }

        XCTAssertEqual(model.projects.map(\.name), ["Deal"])
        XCTAssertEqual(model.projectFolder(of: "Deal/Research/numbers.md")?.name, "Deal")
        XCTAssertNil(model.projectFolder(of: "elsewhere.md"))
        XCTAssertEqual(Set(model.projectNotes(in: deal).map(\.path)), ["Deal/dump-one.md", "Deal/dump-two.md", "Deal/Research/numbers.md"])
        XCTAssertEqual(model.moveTargets.map(\.path), ["Deal", "Deal/Research", "Granola", "Granola/Team"], "Move to Folder: every folder")

        model.selectedSheet = "Deal/dump-one.md"
        XCTAssertEqual(model.draftProject?.name, "Deal")
        // Claude's reading weighs the project's other notes (the pane's “Reading with …” line switches it).
        let readingScope = UserDefaults.standard.object(forKey: "ecpad.reading.project")
        defer { UserDefaults.standard.set(readingScope, forKey: "ecpad.reading.project") }
        model.readingUsesProject = true
        XCTAssertEqual(Set(model.readingContext(path: "Deal/dump-one.md", text: "x").candidates.map(\.path)),
                       ["Deal/dump-two.md", "Deal/Research/numbers.md"])
        model.readingUsesProject = false
        XCTAssertTrue(model.readingContext(path: "Deal/dump-one.md", text: "x").candidates.isEmpty)
        model.readingUsesProject = true
        model.startDraft(brief: "A memo for the partners", scope: .project(deal))
        XCTAssertEqual(model.draft.materialLabel, "“Deal” (3 notes)")
        await model.draft.finish()
        let material = try XCTUnwrap(fake.sent.first?.first?.text)
        for piece in ["First pile of thoughts.", "Pasted meeting notes here.", "Revenue 10m."] { XCTAssertTrue(material.contains(piece), piece) }
        XCTAssertFalse(material.contains("Not in the project."))
        XCTAssertFalse(material.contains("A synced meeting."))
        XCTAssertEqual(model.draft.targetFolder, GroupID.inbox, "Keep as Note puts it in the Inbox (the project lists it)")
        XCTAssertEqual(model.draft.sessionID, DraftStore.id(sourcePath: "Deal/dump-one.md", projectPath: deal))
        XCTAssertFalse(model.draft.concerns("elsewhere.md"))

        // ⇧⌘D on any note the project lists reopens the project's draft (after another note put it away).
        model.selectedSheet = "elsewhere.md"
        model.openDraftPane()
        XCTAssertTrue(model.draft.turns.isEmpty)
        model.selectedSheet = "Deal/Research/numbers.md"
        model.openDraftPane()
        XCTAssertEqual(model.draft.turns.map(\.instruction), ["A memo for the partners"])
        XCTAssertEqual(model.draftEditor.text, "# Deal Memo\n\nRevenue 10m.")
        XCTAssertEqual(model.draft.projectPath, deal)
        XCTAssertEqual(model.draft.targetFolder, GroupID.inbox, "a restored project session keeps to the Inbox too")

        // A note Claude wrote is not material for the next project draft.
        model.markClaudeWritten("Deal/dump-two.md", true)
        XCTAssertEqual(model.draftProjectLabel(deal), "“Deal” (2 notes)")
        fake.replies = ["# Second\n\nText."]
        model.startDraft(brief: "Another memo", scope: .project(deal))
        await model.draft.finish()
        XCTAssertFalse(try XCTUnwrap(fake.sent.last?.first?.text).contains("Pasted meeting notes here."))

        // File › New Project… makes `Projects/Launch` and shows it.
        model.newProject()
        let prompt = try XCTUnwrap(model.prompt)
        XCTAssertEqual(prompt.title, "New Project")
        prompt.action("Launch")
        // The project can appear (a rescan) a moment before `openProject` runs: wait for both.
        for _ in 0..<300 where model.project("Projects/Launch") == nil || model.scope != .project("Projects/Launch") {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(model.scope, .project("Projects/Launch"))
        XCTAssertEqual(model.projects.map(\.name), ["Deal", "Launch"])
        XCTAssertEqual(AppShortcut.newProject.display, "⌥⌘N")
    }

    /// The subtitle states the scope: one note is not "everything in" it.
    func testTheSubtitleSaysTheScope() {
        XCTAssertEqual(DraftPane.subtitle(material: "“Garden”", isProject: false), "From “Garden”")
        XCTAssertEqual(DraftPane.subtitle(material: "“Deal” (2 notes)", isProject: true), "From everything in “Deal” (2 notes)")
    }

    /// `draft-pane-{light,dark}.png`: the whole window, the source note on the left and a draft
    /// with one revision in the Draft pane on the right.
    func testPaneSnapshots() async throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Work"), withIntermediateDirectories: true)
        let dump = """
        # IM 2026 Thoughts

        We're not seeing success in two domains: enterprise pilots stall after the first month, and the fund conversations keep circling back to the same question about retention.

        Pasted from the Tuesday call: Dana thinks the bridge round is the cleaner story. Marcus wants to wait for the October numbers.

        - Pilots: 3 live, 1 renewing
        - Runway: 11 months
        """
        try Data(dump.utf8).write(to: root.appendingPathComponent("Work/im-2026-thoughts.md"))
        let model = makeModel()
        let fake = FakeStream([
            "# Board Memo\n\nFundraising stalled because pilots stall.",
            """
            # Board Memo: Why Fundraising Stalled

            **The ask:** approve a bridge round now rather than waiting for the October numbers.

            ## What happened

            Enterprise pilots stall after the first month, and every fund conversation returns to retention. Three pilots are live and one is renewing; runway is 11 months.

            ## What we do next

            - Close the bridge with existing investors by November
            - Put one owner on pilot retention
            - Report the October numbers as a follow-up, not a precondition
            """
        ])
        model.draft.streamProvider = { fake.stream }
        await model.openLibrary(root, persist: false)
        try await until { !model.snapshot.sheets.isEmpty }
        model.selectedSheet = "Work/im-2026-thoughts.md"
        model.openDraftPane()
        model.startDraft(brief: "A one-page memo for the board on why fundraising stalled, and what we do next")
        await model.draft.finish()
        model.reviseDraft("Lead with the ask and keep the pilot numbers")
        await model.draft.finish()
        XCTAssertEqual(model.draft.turns.count, 2)
        XCTAssertEqual(model.openSheet?.path, "Work/im-2026-thoughts.md")
        XCTAssertEqual(model.draft.materialLabel, "“IM 2026 Thoughts”")
        XCTAssertNil(model.draft.projectPath, "one note: the subtitle reads “From “IM 2026 Thoughts””")
        XCTAssertEqual(model.draft.writingLine, "Writing from “IM 2026 Thoughts”…", "what the pane says while Claude writes")
        for dark in [false, true] {
            let data = try XCTUnwrap(Self.renderWindow(model, dark: dark))
            let url = try EditorSnapshotTests.write(data, name: "draft-pane-\(dark ? "dark" : "light")")
            print("snapshot: \(url.path)")
        }
        // A wide window (`draft-pane-wide-light.png`): the pane is wider than a note's measure, so
        // the document keeps the note's line length at the shared left edge.
        let wide = try XCTUnwrap(Self.renderWindow(model, dark: false, size: NSSize(width: 2_400, height: 900)))
        print("snapshot: \(try EditorSnapshotTests.write(wide, name: "draft-pane-wide-light").path)")
        let tv = try XCTUnwrap(model.draftEditor.textView)
        let container = try XCTUnwrap(tv.textContainer), lm = try XCTUnwrap(tv.layoutManager)
        lm.ensureLayout(for: container)
        var longest = 0
        lm.enumerateLineFragments(forGlyphRange: lm.glyphRange(for: container)) { _, _, _, glyphs, _ in
            longest = max(longest, lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil).length)
        }
        print("draft pane wide: pane \(tv.frame.width) pt, column \(container.size.width) pt at x \(tv.textContainerOrigin.x), longest line \(longest) characters")
        XCTAssertGreaterThan(tv.frame.width, Theme.standard.editorMeasure + 2 * Theme.standard.space5, "the pane is wider than the measure here")
        XCTAssertEqual(container.size.width, Theme.standard.editorMeasure, accuracy: 0.5)
        XCTAssertEqual(tv.textContainerOrigin.x, Theme.standard.space5, accuracy: 0.5)
    }

    static func renderWindow(_ model: AppModel, dark: Bool, size: NSSize = NSSize(width: 1280, height: 800)) -> Data? {
        let controller = NSHostingController(rootView: ContentView().environment(model).environment(\.theme, .standard).environment(\.solidGlass, true)
            .environment(\.lockAutoPrompt, false))
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.appearance = appearance
        window.contentViewController = controller
        window.setContentSize(size)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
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
}
