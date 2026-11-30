import AppKit
import SwiftUI
import XCTest

/// The note panel's Claude tab (Mac): the reading made while the tab shows, a question into the
/// field, a connection opening its note, asking with follow-ups kept in memory only, Add to Note,
/// Make a Draft, a margin note seeding the block, ⌃⌘A, and the `claude-reading-*` snapshots.
/// Synthetic notes in a temp library, a fake reading model and a fake stream; the editor sits in
/// a borderless window that is never ordered onscreen.
@MainActor
final class ClaudeReadingTests: XCTestCase {
    private var root: URL!
    private var savedPanel: Any?

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-claude-\(UUID().uuidString)")
        savedPanel = UserDefaults.standard.object(forKey: "ecpad.notePanelVisible")
    }

    override func tearDown() {
        UserDefaults.standard.set(savedPanel, forKey: "ecpad.notePanelVisible")
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    static let garden = "# Garden\n\nA long walk to the allotment helped me plan the raised beds for the tomatoes this spring.\n\nSee [March](Work/march.md) and [Budget](budget.md).\n"
    static let notes = ["garden.md": garden, "plain.md": "# Plain\n\nA second note, about nothing in particular.\n"]
        .merging(ReadingTests.others) { a, _ in a }

    static let readingReply = ReadingTests.reply(
        reflection: "You keep circling the walk, as if the deciding happens on the way rather than at the desk. The beds are almost an excuse.",
        questions: ["What do you know on the walk that you do not know at the desk?",
                    "Which bed would you plant first if nobody asked?",
                    "What would the spring look like without a plan?"],
        connections: [("Work/march.md", "I only knew what I wanted once I was out of the house", "The same walk settles things in March."),
                      ("budget.md", "Compost, seeds and a new hose", "The plan already has a price.")])

    private struct Fixture {
        let model: AppModel
        let ai: LibraryAIController
        let reader: ReadingTests.FakeReader
        let stream: DraftTests.FakeStream
        let window: NSWindow
        let support: URL
        @MainActor func close() { window.close(); ai.cancel(); ai.reading.cancel(); ai.exchange.cancel() }
    }

    private func fixture(replies: [String] = []) async throws -> Fixture {
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: library.appendingPathComponent("Work"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        for (path, text) in Self.notes { try Data(text.utf8).write(to: library.appendingPathComponent(path)) }
        let suite = "ec-claude-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let reader = ReadingTests.FakeReader()
        reader.reply = Self.readingReply
        let ai = LibraryAIController(requestProvider: { role in
            role == .reading ? { system, input in try await reader.structured(system, input, nil) } : nil
        }, location: { _ in support.appendingPathComponent("index.json") }, defaults: defaults, readingDelay: .milliseconds(10), readingSaveDelay: .milliseconds(10))
        let stream = DraftTests.FakeStream(replies)
        ai.exchange.streamProvider = { stream.stream }
        let model = AppModel(lock: AppLock(enabled: false), granola: GranolaController(clientProvider: { nil }, ledgerURL: root.appendingPathComponent("l.json")),
                             connectionURL: { [root] _ in root!.appendingPathComponent("c.json") }, libraryAI: ai,
                             pinsURL: { [root] _ in root!.appendingPathComponent("p.json") }, journalURL: { [root] _ in root!.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroll = model.editor.makeScrollView()
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count >= Self.notes.count }
        model.selectedSheet = "garden.md"
        try await until { model.editor.text == Self.garden }
        return Fixture(model: model, ai: ai, reader: reader, stream: stream, window: window, support: support)
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    // MARK: The reading

    func testTheReadingIsMadeWhileTheTabShowsAndItsRowsAct() async throws {
        let f = try await fixture()
        defer { f.close() }
        let model = f.model
        await f.ai.reading.finishPending()
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertTrue(f.reader.requests.isEmpty, "The Claude tab is not showing: nothing is read")
        XCTAssertFalse(f.ai.enabled, "Library AI is off: the reading needs only a key")

        model.claudePaneShown(true)
        await f.ai.reading.finishPending()
        XCTAssertEqual(f.reader.requests.count, 1)
        let input = try XCTUnwrap(f.reader.requests.first?.input)
        XCTAssertTrue(input.contains("<candidate path=\"Work/march.md\""), "The linked notes are the candidates")
        XCTAssertTrue(input.contains("<candidate path=\"budget.md\""))
        let reading = try XCTUnwrap(f.ai.reading.reading(for: "garden.md"))
        XCTAssertEqual(reading.questions.count, 3)
        XCTAssertEqual(reading.connections.map(\.path), ["Work/march.md", "budget.md"], "Both quotes verify against the notes on disk")
        XCTAssertEqual(model.noteTitle("Work/march.md"), "March")

        // A question opens its own answer field (the ask field stays empty); a connection opens its note.
        model.pickClaudeQuestion(reading.questions[1])
        XCTAssertEqual(model.answeringQuestion, reading.questions[1])
        XCTAssertEqual(model.claudeField, "")
        model.pickClaudeQuestion(reading.questions[1])
        XCTAssertNil(model.answeringQuestion, "a second click closes it")
        model.openConnection("Work/march.md")
        XCTAssertEqual(model.openSheet?.path, "Work/march.md")
        XCTAssertNil(f.ai.reading.reading(for: "garden.md"), "The reading follows the open note")

        // An `ecpad://note/` link in an answer names a library path.
        XCTAssertEqual(ClaudeReadingView.notePath(try XCTUnwrap(URL(string: "ecpad://note/Work/My%20March.md"))), "Work/My March.md")
        XCTAssertNil(ClaudeReadingView.notePath(try XCTUnwrap(URL(string: "https://example.com/note/a.md"))))
    }

    // MARK: Answering a question into the note

    func testAnAnswerGoesIntoTheNoteUnderItsQuestionAsOneUndoStep() async throws {
        let f = try await fixture()
        defer { f.close() }
        let model = f.model
        model.openClaudePane()
        model.claudePaneShown(true)
        await f.ai.reading.finishPending()
        let question = try XCTUnwrap(f.ai.reading.reading(for: "garden.md")?.questions.first)

        model.pickClaudeQuestion(question)
        XCTAssertFalse(model.canAnswerQuestion, "nothing written yet")
        model.questionAnswer = "  The order of the beds.  "
        XCTAssertTrue(model.canAnswerQuestion)
        model.answerQuestionIntoNote()
        XCTAssertEqual(model.editor.text, Self.garden + "\n**" + question + "**\n\nThe order of the beds.\n",
                       "appended: a blank line, the question in bold, the answer in the writer's words")
        XCTAssertNil(model.answeringQuestion)
        XCTAssertEqual(model.questionAnswer, "")
        XCTAssertTrue(model.answeredQuestions.contains(question))
        let undo = try XCTUnwrap(model.editor.textView?.undoManager)
        XCTAssertEqual(undo.undoActionName, "Answer Question")
        undo.undo()
        XCTAssertEqual(model.editor.text, Self.garden, "one undo step")

        XCTAssertEqual(AppModel.answeredQuestionBlock(question: "What is «the *real* plan»?", answer: " Mine. "),
                       "**What is “the real plan”?**\n\nMine.")
        model.selectedSheet = "plain.md"
        try await until { model.openSheet?.path == "plain.md" }
        XCTAssertTrue(model.answeredQuestions.isEmpty, "the checks belong to the note left")
    }

    func testTheHomeStartsNothingButTheReadingAndBackCancelsNothing() async throws {
        let f = try await fixture(replies: ["A draft."])
        defer { f.close() }
        let model = f.model
        model.toggleClaudePane()
        XCTAssertEqual(model.claudePaneMode, .reading)
        XCTAssertFalse(model.draft.isReadingNote || model.draft.isWorking, "opening Claude starts no Polish or draft")
        XCTAssertTrue(f.stream.sent.isEmpty)

        model.openClaudePane(.analysis)
        XCTAssertEqual(model.claudePaneMode, .analysis, "Go Deeper")
        model.openClaudePane(.reading)
        XCTAssertEqual(model.claudePaneMode, .reading, "‹ Claude")
        model.openDraftPane()
        XCTAssertEqual(model.claudePaneMode, .draft, "Write It Up")
        model.openClaudePane(.reading)
        XCTAssertTrue(model.isClaudePaneVisible)
        model.toggleClaudePane()
        XCTAssertFalse(model.isClaudePaneVisible)
        model.toggleClaudePane()
        XCTAssertEqual(model.claudePaneMode, .reading, "the button always opens the home")
    }

    /// Go Deeper shows whenever a note is open, also while the reading is on its way or failed
    /// (`claude-home-no-reading-{pending,failed}.png`: SwiftUI exposes no accessibility tree
    /// offscreen, so the button is checked by eye there), and the ✦ Claude button brings back the
    /// open note's analysis while it runs or holds text.
    func testGoDeeperShowsWithoutAReadingAndTheButtonReturnsToTheAnalysis() async throws {
        let f = try await fixture()
        defer { f.close(); f.model.libraryAI.noteAnalysis.reset() }
        let model = f.model
        f.reader.waits = true
        model.openClaudePane()
        XCTAssertEqual(model.claudePaneMode, .reading)
        model.claudePaneShown(true)
        try await until { f.reader.gate != nil }
        XCTAssertNil(f.ai.reading.reading(for: "garden.md"), "the reading is on its way")
        let size = NSSize(width: 640, height: 500)
        let pending = try XCTUnwrap(render(ClaudePane().environment(model), size: size, dark: false))
        print("snapshot: \(try EditorSnapshotTests.write(pending, name: "claude-home-no-reading-pending").path)")
        f.reader.gate?.resume(throwing: LibraryAIError.http(500))
        await f.ai.reading.finishPending()
        XCTAssertNotNil(f.ai.reading.error)
        let failed = try XCTUnwrap(render(ClaudePane().environment(model), size: size, dark: false))
        print("snapshot: \(try EditorSnapshotTests.write(failed, name: "claude-home-no-reading-failed").path)")
        XCTAssertEqual(f.ai.reading.error, "Claude couldn't answer just now. Your note is unchanged.", "plain words, no status code")
        // Try Again (under the error) reads the note again at once.
        let asked = f.reader.requests.count
        f.reader.waits = false
        // The offscreen renders above show and hide the pane a moment later: let them settle.
        try await Task.sleep(for: .milliseconds(300))
        model.claudePaneShown(true)
        f.ai.reading.readAgain()
        try await until { f.reader.requests.count > asked }
        await f.ai.reading.finishPending()
        XCTAssertNotNil(f.ai.reading.reading(for: "garden.md"), "Try Again brought the reading")
        XCTAssertNil(f.ai.reading.error)

        let slow = DraftTests.FakeStream([NoteAnalysisTests.longReply])
        slow.pieces = 200
        model.libraryAI.noteAnalysis.streamProvider = { slow.analysis }
        model.openClaudePane(.analysis)
        model.analyzeOpenNote(scope: .note, focus: "")
        XCTAssertTrue(model.libraryAI.noteAnalysis.isWorking)
        model.toggleClaudePane()
        XCTAssertFalse(model.isClaudePaneVisible)
        model.toggleClaudePane()
        XCTAssertEqual(model.claudePaneMode, .analysis, "the button brings back the running analysis")
        await model.libraryAI.noteAnalysis.finish()
        model.toggleClaudePane()
        model.toggleClaudePane()
        XCTAssertEqual(model.claudePaneMode, .analysis, "and the finished one")
        model.openClaudePane(.reading)
        XCTAssertEqual(model.claudePaneMode, .reading, "‹ Claude still leads home")

        model.toggleClaudePane()
        model.selectedSheet = "plain.md"
        try await until { model.openSheet?.path == "plain.md" }
        model.toggleClaudePane()
        XCTAssertEqual(model.claudePaneMode, .reading, "another note's analysis does not take its home")
    }

    /// Synthesize outside a project starts on the related notes: the reading's connections (each
    /// quote verified by the reading), read whole and cited by a link from the note; a quote the
    /// cited note does not hold is marked when the synthesis ends.
    func testSynthesizeOutsideAProjectReadsTheRelatedNotes() async throws {
        let reply = """
        ### The through-line

        The walk decides.

        ### Key points

        - You plan on foot: “helped me plan the raised beds” ([Garden](garden.md)) and “once I was out of the house” ([March](Work/march.md)).
        - The budget is firm: “a budget I never wrote” ([Budget](budget.md)).
        """
        let f = try await fixture(replies: [reply])
        defer { f.close(); f.ai.noteSynthesis.reset() }
        let model = f.model
        f.ai.noteSynthesis.streamProvider = { f.stream.analysis }
        model.claudePaneShown(true)
        await f.ai.reading.finishPending()
        XCTAssertNotNil(f.ai.reading.reading(for: "garden.md"))
        model.openNoteAnalysis(.synthesize)
        XCTAssertEqual(model.claudePaneMode, .synthesis)
        XCTAssertNil(model.analysisProject)
        XCTAssertEqual(model.analysisScopes(.synthesize), [.related, .library])
        XCTAssertEqual(model.defaultAnalysisScope(.synthesize), .related, "no project: the related notes")
        XCTAssertEqual(model.analysisRelatedPaths(), ["Work/march.md", "budget.md"], "the reading's connections, closest first")

        model.analyzeOpenNote(scope: model.defaultAnalysisScope(.synthesize), focus: "")
        await f.ai.noteSynthesis.finish()
        let input = try XCTUnwrap(f.stream.cached.last).flattened
        XCTAssertTrue(input.contains("Scope: notes related to this one, closest first, 2 notes"), input)
        XCTAssertTrue(input.contains(#"link="Work/march.md""#) && input.contains("walking past the allotment"), "read whole, cited from the note")
        XCTAssertTrue(input.contains(#"link="garden.md""#), "the note itself is citable")
        XCTAssertTrue(f.stream.systems.last?.contains("### The through-line") ?? false)
        let done = try XCTUnwrap(f.ai.noteSynthesis.analysis)
        XCTAssertEqual(SynthesisQuotes.notFoundCount(done), 1, done)
        XCTAssertTrue(done.contains("([Budget](budget.md)) \(SynthesisQuotes.notFound)"), "the invented quote is marked")
        XCTAssertFalse(done.contains("([March](Work/march.md)) \(SynthesisQuotes.notFound)"), "a real one is not")
        XCTAssertNil(f.ai.noteAnalysis.sourcePath, "Analyze's result is its own")
    }

    /// A failed answer says so in plain words, and Try Again (the block's Ask Again) asks the same
    /// question once more.
    func testAFailedAnswerCanBeTriedAgain() async throws {
        // The failed request takes the first reply; the second answers Try Again.
        let f = try await fixture(replies: ["Lost.", "Because the walk is where you decide."])
        defer { f.close() }
        f.stream.fail = LibraryAIError.stream("overloaded_error")
        f.model.askClaude("Why the walk?")
        await f.ai.exchange.finish()
        XCTAssertEqual(f.ai.exchange.error, "Claude is busy. Try again in a moment.")
        XCTAssertNil(f.ai.exchange.answer)
        f.stream.fail = nil
        f.model.askClaudeAgain()
        await f.ai.exchange.finish()
        XCTAssertNil(f.ai.exchange.error)
        XCTAssertEqual(f.ai.exchange.question, "Why the walk?", "the same question")
        XCTAssertEqual(f.ai.exchange.answer, "Because the walk is where you decide.")
        XCTAssertEqual(f.stream.sent.count, 2)
    }

    /// While Claude answers, the home follows the answer only when the reader is at the bottom, and
    /// the answer reaches the block in a few batches a second (its Markdown parsed per batch).
    func testTheAnswerIsFollowedOnlyAtTheBottomAndArrivesInBatches() async throws {
        XCTAssertTrue(ClaudeReadingView.isAtBottom(contentHeight: 1_000, visibleBottom: 1_000))
        XCTAssertTrue(ClaudeReadingView.isAtBottom(contentHeight: 1_000, visibleBottom: 990), "a line short still follows")
        XCTAssertFalse(ClaudeReadingView.isAtBottom(contentHeight: 1_000, visibleBottom: 700), "scrolled up to the reading: left there")

        let long = (1...200).map { "word\($0)" }.joined(separator: " ")
        let f = try await fixture(replies: [long])
        defer { f.close() }
        f.stream.pieces = 200
        f.model.askClaude("Why?")
        var seen = Set<String>()
        for _ in 0..<2_000 where f.ai.exchange.isAnswering {
            seen.insert(f.ai.exchange.streamingText)
            try await Task.sleep(for: .milliseconds(2))
        }
        await f.ai.exchange.finish()
        XCTAssertEqual(f.ai.exchange.answer, long, "the whole answer")
        XCTAssertLessThan(seen.count, 60, "200 pieces in a few batches a second")
        XCTAssertGreaterThan(seen.count, 2)
    }

    // MARK: Ask or tell

    func testAnAnswerStreamsIntoOneBlockFollowUpsCarryHistoryAndIsKeptForTheNote() async throws {
        let f = try await fixture(replies: ["The walk sorts what you **already** know.", "Compost first.", "Compost, then the beds."])
        defer { f.close() }
        let model = f.model
        model.claudeField = "Why the walk?"
        model.askClaude(model.claudeField)
        XCTAssertEqual(model.claudeField, "", "The field empties")
        XCTAssertTrue(f.ai.exchange.isAnswering)
        XCTAssertEqual(f.ai.exchange.question, "Why the walk?")
        try await until { !f.ai.exchange.streamingText.isEmpty }
        await f.ai.exchange.finish()
        XCTAssertFalse(f.ai.exchange.isAnswering)
        XCTAssertEqual(f.ai.exchange.answer, "The walk sorts what you **already** know.")
        XCTAssertEqual(f.stream.sent.first?.map(\.text), ["Why the walk?"])
        let system = try XCTUnwrap(f.stream.systems.first)
        XCTAssertTrue(system.contains(AIPrompts.chatRules), "The chat role, Thinking model, persona voice")
        XCTAssertTrue(system.contains("<note>\n" + Self.garden + "\n</note>"))
        XCTAssertTrue(system.contains("<linked path=\"Work/march.md\" title=\"March\">"), "The linked notes' text, as Draft reads it")
        XCTAssertTrue(system.contains("ecpad://note/"))

        // A follow-up continues the exchange; one block shows, the earlier pair goes as history.
        model.askClaude("And the soil?")
        await f.ai.exchange.finish()
        XCTAssertEqual(f.stream.sent[1].map(\.text), ["Why the walk?", "The walk sorts what you **already** know.", "And the soil?"])
        XCTAssertEqual(f.ai.exchange.question, "And the soil?")
        XCTAssertEqual(f.ai.exchange.answer, "Compost first.")
        model.askClaudeAgain()
        await f.ai.exchange.finish()
        XCTAssertEqual(f.stream.sent[2].map(\.text), f.stream.sent[1].map(\.text), "Ask Again sends the same question with the same history")
        XCTAssertEqual(f.ai.exchange.answer, "Compost, then the beds.")
        XCTAssertEqual(f.ai.exchange.turns.count, 4)

        // On disk (2026-11-16, so a quit or a crash loses nothing): one record for the note, its
        // turns; never an Insights conversation.
        let directory = try XCTUnwrap(f.ai.conversationsDirectory)
        let path = try XCTUnwrap(f.ai.exchange.path)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path),
                       [try XCTUnwrap(ConversationScope.noteAnswers(path: path).recordID) + ".json"])
        XCTAssertEqual(ConversationStore(directory: directory).record(.noteAnswers(path: path))?.messages.map(\.text),
                       f.ai.exchange.turns.map(\.text))
        f.ai.conversations.load(directory: directory)
        XCTAssertTrue(f.ai.conversations.conversations.isEmpty)

        // Another note puts the exchange away; this note brings it back.
        model.selectedSheet = "plain.md"
        XCTAssertNil(f.ai.exchange.question)
        XCTAssertNil(f.ai.exchange.answer)
        XCTAssertTrue(f.ai.exchange.turns.isEmpty)
        model.selectedSheet = path
        try await until { f.ai.exchange.answer == "Compost, then the beds." }
        XCTAssertEqual(f.ai.exchange.question, "And the soil?")
        XCTAssertEqual(f.ai.exchange.turns.count, 4)
    }

    func testAddToNoteInsertsTheAnswerAtTheCaretAsOneUndoStep() async throws {
        let f = try await fixture(replies: ["  Plant the tomatoes in the sunniest bed.  "])
        defer { f.close() }
        let model = f.model
        XCTAssertFalse(model.canAddClaudeAnswer, "No answer yet")
        model.askClaude("What first?")
        await f.ai.exchange.finish()
        XCTAssertTrue(model.canAddClaudeAnswer)
        let paragraph = (Self.garden as NSString).range(of: "this spring.")
        model.editor.selection = NSRange(location: NSMaxRange(paragraph), length: 0)
        model.addClaudeAnswerToNote()
        let added = Self.garden.replacingOccurrences(of: "this spring.\n", with: "this spring.\n\nPlant the tomatoes in the sunniest bed.\n")
        XCTAssertEqual(model.editor.text, added)
        let end = (added as NSString).range(of: "sunniest bed.")
        XCTAssertEqual(model.editor.selection, NSRange(location: NSMaxRange(end), length: 0), "The caret after the answer")
        let undo = try XCTUnwrap(model.editor.textView?.undoManager)
        XCTAssertEqual(undo.undoActionName, "Add from Claude")
        undo.undo()
        XCTAssertEqual(model.editor.text, Self.garden, "One undo takes it out")

        // Blank lines only where the text around does not give one.
        func insert(_ text: String, at location: Int) -> String {
            let ns = text as NSString
            return ns.replacingCharacters(in: NSRange(location: location, length: 0), with: ReadingExchange.insertion("A.", in: ns, at: location).text)
        }
        XCTAssertEqual(insert("", at: 0), "A.\n")
        XCTAssertEqual(insert("One.", at: 4), "One.\n\nA.\n")
        XCTAssertEqual(insert("One.\n", at: 5), "One.\n\nA.\n")
        XCTAssertEqual(insert("One.\n\nTwo.", at: 5), "One.\n\nA.\n\nTwo.")
        XCTAssertEqual(insert("One.\n\nTwo.", at: 6), "One.\n\nA.\n\nTwo.")
        XCTAssertEqual(insert("One. Two.", at: 4), "One.\n\nA.\n\n Two.")
        XCTAssertEqual(ReadingExchange.insertion(" A. ", in: "", at: 0).caret, 2)
    }

    func testMakeADraftOpensTheDraftPaneWithTheQuestionAsItsBrief() async throws {
        let f = try await fixture(replies: ["Start with the sunniest bed."])
        defer { f.close(); f.model.draft.cancel() }
        let model = f.model
        let drafts = DraftTests.FakeStream(["# Spring plan\n\nThe beds."])
        model.draft.streamProvider = { drafts.stream }
        model.askClaude("Write me a spring plan for the beds")
        await f.ai.exchange.finish()
        model.draftFromClaudeAnswer()
        XCTAssertTrue(model.draftPaneVisible)
        XCTAssertEqual(model.draft.brief, "Write me a spring plan for the beds")
        XCTAssertTrue(model.draft.isWorking, "The draft starts at once")
        await model.draft.finish()
        XCTAssertTrue(try XCTUnwrap(drafts.sent.first?.first?.text).contains("Write me a spring plan for the beds"))
    }

    // MARK: Margin notes and the menu

    func testAMarginNoteSeedsTheBlockAndSwitchesTheTab() async throws {
        let f = try await fixture(replies: ["Because the walk comes first."])
        defer { f.close() }
        let model = f.model
        model.notePanelVisible = false
        model.notePanelTab = .contents
        let paragraph = try XCTUnwrap(MarginParagraphs.split(model.editor.text, path: "garden.md").first)
        let passage = (model.editor.text as NSString).substring(with: paragraph.range)
        model.discussMarginNote(MarginConversation(paragraphID: paragraph.id, range: paragraph.range, paragraph: passage,
                                                   comment: "You plan best while walking."))
        XCTAssertTrue(model.isClaudePaneVisible)
        XCTAssertEqual(model.claudePaneMode, .reading)
        XCTAssertFalse(model.notePanelVisible, "the note panel is left as it was")
        XCTAssertTrue(model.focusClaudeField)
        XCTAssertEqual(f.ai.exchange.answer, "You plan best while walking.")
        XCTAssertNil(f.ai.exchange.question)
        XCTAssertEqual(f.ai.exchange.caption, "Claude's margin note on “A long walk to the allotment…”")
        XCTAssertFalse(model.canAddClaudeAnswer, "A margin note is not an answer to add")

        model.askClaude("Why the walk?")
        await f.ai.exchange.finish()
        XCTAssertEqual(f.stream.sent.first?.map(\.text), [ChatEngine.openingLead, "You plan best while walking.", "Why the walk?"])
        let system = try XCTUnwrap(f.stream.systems.first)
        XCTAssertTrue(system.contains("<passage>\n" + passage + "\n</passage>"), "The paragraph is in the context")
        XCTAssertTrue(system.contains("<comment>\nYou plan best while walking.\n</comment>"))
        XCTAssertNil(f.ai.exchange.caption, "A question replaces the margin note's block")
        XCTAssertEqual(f.ai.exchange.answer, "Because the walk comes first.")
        XCTAssertTrue(f.ai.conversations.conversations.isEmpty)
    }

    func testViewClaudeShowsThePanelOnTheClaudeTab() async throws {
        let f = try await fixture()
        defer { f.close() }
        let model = f.model
        model.notePanelVisible = false
        model.notePanelTab = .contents
        XCTAssertTrue(model.canShowClaude)
        model.showClaude()
        XCTAssertTrue(model.isClaudePaneVisible)
        XCTAssertEqual(model.claudePaneMode, .reading)
        XCTAssertTrue(model.focusClaudeField)
        XCTAssertEqual(AppShortcut.claude.display, "⌃⌘A")
        XCTAssertEqual(AppShortcut.claude.menu, .view)
        XCTAssertTrue(AppShortcut.claude.macOnly)
        let focus = UserDefaults.standard.object(forKey: AppModel.focusKey)
        defer { UserDefaults.standard.set(focus, forKey: AppModel.focusKey) }
        model.isFocus = true
        XCTAssertFalse(model.canShowClaude, "Focus hides the panel")
        model.isFocus = false
    }

    // MARK: Snapshots

    func testClaudeTabSnapshots() async throws {
        let answer = "You wrote «helped me plan», not «helped me decide». The walk seems to **sort** what you already know; your [March note](ecpad://note/Work/march.md) says the same."
        let f = try await fixture(replies: [answer])
        defer { f.close() }
        let model = f.model
        model.openClaudePane()
        XCTAssertEqual(model.claudePaneMode, .reading, "the ✦ Claude button opens the home")
        model.claudePaneShown(true)
        await f.ai.reading.finishPending()
        let reading = try XCTUnwrap(f.ai.reading.reading(for: "garden.md"))
        let size = NSSize(width: 640, height: 900)
        for dark in [false, true] {
            let png = try XCTUnwrap(render(ClaudePane().environment(model), size: size, dark: dark))
            print("snapshot: \(try EditorSnapshotTests.write(png, name: "claude-home-\(dark ? "dark" : "light")").path)")
        }
        // A question being answered.
        model.pickClaudeQuestion(reading.questions[0])
        model.questionAnswer = "The order of the beds. At the desk I only see the list."
        for dark in [false, true] {
            let png = try XCTUnwrap(render(ClaudePane().environment(model), size: size, dark: dark))
            print("snapshot: \(try EditorSnapshotTests.write(png, name: "claude-home-answering-\(dark ? "dark" : "light")").path)")
        }
        model.answerQuestionIntoNote()
        // One answered, and an answer from the field.
        model.askClaude("Why do I only decide on the walk?")
        await f.ai.exchange.finish()
        XCTAssertEqual(f.ai.exchange.answer, answer)
        for dark in [false, true] {
            let png = try XCTUnwrap(render(ClaudePane().environment(model), size: size, dark: dark))
            print("snapshot: \(try EditorSnapshotTests.write(png, name: "claude-reading-\(dark ? "dark" : "light")").path)")
        }
        // Write It Up, before a draft.
        model.openDraftPane()
        for dark in [false, true] {
            let png = try XCTUnwrap(render(ClaudePane().environment(model), size: size, dark: dark))
            print("snapshot: \(try EditorSnapshotTests.write(png, name: "claude-write-it-up-\(dark ? "dark" : "light")").path)")
        }
        model.openClaudePane(.reading)
        XCTAssertLessThanOrEqual(f.reader.requests.count, 2, "at most one reading per text (the answer changed the note); rendering sends nothing more")
    }

    /// The Liquid Glass window: drawer, note and the note panel on the Claude tab with an answer.
    /// `window-glass-{light,dark}.png` (the real window offscreen with glass on: the editor and every
    /// position, but `cacheDisplay` leaves glass surfaces empty; `ImageRenderer` draws glass but no
    /// scroll views or AppKit editor, so it cannot render the window), `window-glass-solid-{light,dark}.png`
    /// (Reduce Transparency's fills) and `title-row-glass-dark.png` (the title-row glass buttons,
    /// through `ImageRenderer`).
    func testWindowGlassSnapshots() async throws {
        let answer = "You wrote «helped me plan», not «helped me decide». The walk seems to **sort** what you already know."
        let f = try await fixture(replies: [answer])
        defer { f.close() }
        let model = f.model
        let panel = model.notePanelVisible
        defer { model.notePanelVisible = panel }
        model.drawerOpen = true
        model.notePanelVisible = true
        model.openClaudePane()
        model.claudePaneShown(true)
        await f.ai.reading.finishPending()
        model.askClaude("Why do I only decide on the walk?")
        await f.ai.exchange.finish()
        XCTAssertEqual(f.ai.exchange.answer, answer)
        let size = NSSize(width: 1280, height: 800)
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            let glass = try XCTUnwrap(GlassSnapshot.window(model, dark: dark, solid: false, size: size))
            print("snapshot: \(try EditorSnapshotTests.write(glass, name: "window-glass-\(mode)").path)")
            _ = try EditorSnapshotTests.write(XCTUnwrap(GlassSnapshot.window(model, dark: dark, solid: true, size: size)),
                                              name: "window-glass-solid-\(mode)")
        }
        let theme = Theme.standard
        let row = HStack(spacing: 0) {
            MacTitleRow(inDrawer: true)
                .frame(width: theme.drawerWidth, height: theme.titleBarHeight * 2)
                .ecGlass(.chrome, in: Rectangle())
            Spacer(minLength: 0)
            MacNoteControls()
        }
        .background(theme.mainBg.color)
        .environment(model)
        let strip = try XCTUnwrap(GlassSnapshot.render(row, size: NSSize(width: 720, height: theme.titleBarHeight * 2), dark: true, solid: false))
        print("snapshot: \(try EditorSnapshotTests.write(strip, name: "title-row-glass-dark").path)")
        XCTAssertEqual(f.reader.requests.count, 1, "Rendering the window sends nothing more")
    }

    private func render<V: View>(_ view: V, size: NSSize, dark: Bool) -> Data? {
        let host = NSHostingView(rootView: view.environment(\.theme, .standard).environment(\.solidGlass, true))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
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
