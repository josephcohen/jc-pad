import AppKit
import XCTest

/// Eddie (2026-11-16): "if the app stalls or quits, i have to rewrite the claude analysis to see the
/// previous work". Claude's work in the pane (answers to “Ask or tell Claude”, Go Deeper's
/// analysis) is written as it is produced and comes back when the app opens again, including on a
/// project's Highlights page, which Claude doesn't read with the owner's notes (the screenshot).
/// Each “relaunch” is a second model over the same library and support folders; nothing of the
/// first model's shutdown runs (a crash, a force quit after a stall). Synthetic notes in a temp
/// library; fake streams only.
@MainActor
final class ClaudeWorkSurvivesTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-claude-work-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private let deal = "Projects/Deal"
    private let highlights = "Projects/Deal/Highlights.md"
    private let pricing = "Work/pricing.md"
    private var library: URL { root.appendingPathComponent("library") }
    private var support: URL { root.appendingPathComponent("support") }
    /// Where the meeting fixture's Library AI keeps the pane's records.
    private var store: ConversationStore { ConversationStore(directory: support.appendingPathComponent("ai/conversations")) }

    private static let highlightsPage = """
    # Deal · Highlights

    > “We can do 2027 pricing if the volume holds.”

    > “The buyer wants a cap on increases.”

    """

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for model state", file: file, line: line)
    }

    /// A model over the temp library (written the first time); `relaunch` opens the same folders again.
    private func launch(relaunch: Bool = false, finding note: String? = nil) async throws -> AppModel {
        if !relaunch {
            let notes = [pricing: "# Pricing\n\nWe should raise prices before the launch.\n", highlights: Self.highlightsPage]
            for (path, text) in notes {
                let url = library.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: url)
            }
            try ProjectPageTests.writeProject(library, name: "Deal", entries: [(pricing, .notes)])
        }
        let model = meetingAppModel(support: support, granola: GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("g.json")))
        // The first launch's editor in an offscreen window; a relaunch's is hosted by the window
        // render (`ContentView`), as the app presents it.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        if !relaunch {
            let scroll = model.editor.makeScrollView()
            scroll.frame = window.contentLayoutRect
            window.contentView = scroll
        }
        addTeardownBlock { @MainActor in
            model.libraryAI.exchange.cancel()
            model.libraryAI.noteAnalysis.cancel()
            window.close()
        }
        await model.openLibrary(library, persist: false)
        let note = note ?? pricing
        try await until { model.snapshot.sheets.contains { $0.path == note } && model.project(deal) != nil }
        return model
    }

    private func openHighlights(_ model: AppModel) async throws {
        try await until { model.projectHighlightsPage(deal) != nil }
        model.openProjectHighlightsPage(deal)
        try await until { model.openSheet?.path == highlights }
    }

    /// A reply that sends its first words and then never finishes (the app stalls, then dies).
    final class StallingStream {
        var sent: [[ChatMessage]] = []
        let partial: String
        init(_ partial: String) { self.partial = partial }

        var stream: ChatEngine.Stream {
            { [unowned self] _, messages in
                self.sent.append(messages)
                let partial = self.partial
                return AsyncThrowingStream { continuation in
                    let task = Task {
                        continuation.yield(partial)
                        try? await Task.sleep(for: .seconds(3_600))
                    }
                    continuation.onTermination = { _ in task.cancel() }
                }
            }
        }

        var analysis: NoteAnalysisController.Stream {
            { [unowned self] request in self.stream(request.system, [ChatMessage(role: .user, text: request.flattened)]) }
        }
    }

    // MARK: Ask or tell Claude

    /// The screenshot: the Highlights page open, the pane empty after the app came back. Claude
    /// never reads that page with the owner's notes (no reading, by design), but an answer asked
    /// on it is Claude's work and comes back, with its history for a follow-up.
    func testAnAnswerOnTheHighlightsPageComesBackAfterTheAppDies() async throws {
        let model = try await launch()
        let fake = DraftTests.FakeStream(["The cap matters more than the price.", "Ask for a 5% cap."])
        model.libraryAI.exchange.streamProvider = { fake.stream }
        try await openHighlights(model)
        XCTAssertTrue(model.libraryAI.reading.isExcluded(highlights), "no reading on this page, by design")
        model.askClaude("What stands out?")
        await model.libraryAI.exchange.finish()
        model.askClaude("What should I ask for?")
        await model.libraryAI.exchange.finish()
        XCTAssertEqual(model.libraryAI.exchange.answer, "Ask for a 5% cap.")

        let again = try await launch(relaunch: true)
        try await openHighlights(again)
        let exchange = again.libraryAI.exchange
        XCTAssertEqual(exchange.path, highlights)
        XCTAssertEqual(exchange.question, "What should I ask for?")
        XCTAssertEqual(exchange.answer, "Ask for a 5% cap.")
        XCTAssertNil(exchange.error)
        XCTAssertNil(exchange.interruptedText)
        XCTAssertTrue(again.canAddClaudeAnswer, "a finished answer, as before the quit")
        // ✦ Claude from closed: the home, with the answer block.
        again.toggleClaudePane()
        XCTAssertEqual(again.claudePaneMode, .reading)
        XCTAssertTrue(again.showsClaudeAnswerBlock)
        try renderWindow(again, name: "claude-relaunch-answer", presented: again.isClaudePaneVisible && again.showsClaudeAnswerBlock)
        again.closeDraftPane()

        // Another note puts it away; coming back brings it again (it no longer lives only in memory).
        again.selectedSheet = pricing
        try await until { again.openSheet?.path == pricing }
        XCTAssertNil(exchange.answer)
        try await openHighlights(again)
        XCTAssertEqual(exchange.answer, "Ask for a 5% cap.")

        // A follow-up after the relaunch carries the earlier turns.
        let next = DraftTests.FakeStream(["Because volume is uncertain."])
        exchange.streamProvider = { next.stream }
        again.askClaude("Why the cap?")
        await exchange.finish()
        XCTAssertEqual(next.sent.first?.map(\.text), ["What stands out?", "The cap matters more than the price.",
                                                      "What should I ask for?", "Ask for a 5% cap.", "Why the cap?"])
    }

    /// The app dies while an answer streams: the earlier answers stay (as history), and the
    /// question comes back with the words that had arrived, marked as stopped, never as an answer;
    /// Try Again asks it again.
    func testAnAnswerThatWasStreamingComesBackMarkedAsStopped() async throws {
        let model = try await launch()
        let fake = DraftTests.FakeStream(["The cap matters more than the price."])
        model.libraryAI.exchange.streamProvider = { fake.stream }
        try await openHighlights(model)
        model.askClaude("What stands out?")
        await model.libraryAI.exchange.finish()
        let stalling = StallingStream("Three things stand out: the cap, ")
        model.libraryAI.exchange.streamProvider = { stalling.stream }
        model.askClaude("What else?")
        try await until { store.record(.noteAnswers(path: highlights))?.messages.last?.interrupted == true
                          && store.record(.noteAnswers(path: highlights))?.messages.last?.role == .assistant }
        XCTAssertTrue(model.libraryAI.exchange.isAnswering, "still streaming when the app dies")

        let again = try await launch(relaunch: true)
        try await openHighlights(again)
        let exchange = again.libraryAI.exchange
        XCTAssertEqual(exchange.question, "What else?")
        XCTAssertNil(exchange.answer, "never shown as a finished answer")
        XCTAssertEqual(exchange.interruptedText, "Three things stand out: the cap, ")
        XCTAssertEqual(exchange.error, ReadingExchange.interruptedMessage)
        XCTAssertFalse(again.canAddClaudeAnswer, "no Add to Note for words that never finished")
        XCTAssertEqual(exchange.turns.map(\.text), ["What stands out?", "The cap matters more than the price."], "the earlier answer kept")
        // ✦ Claude from closed: the home, with the stopped answer's block (rendering asks nothing).
        again.toggleClaudePane()
        XCTAssertEqual(again.claudePaneMode, .reading)
        XCTAssertTrue(again.showsClaudeAnswerBlock)
        try renderWindow(again, name: "claude-relaunch-answer-stopped",
                         presented: again.isClaudePaneVisible && again.showsClaudeAnswerBlock && exchange.interruptedText != nil)
        again.closeDraftPane()

        let next = DraftTests.FakeStream(["The cap, the volume and the date."])
        exchange.streamProvider = { next.stream }
        again.askClaudeAgain()
        await exchange.finish()
        XCTAssertEqual(next.sent.first?.map(\.text), ["What stands out?", "The cap matters more than the price.", "What else?"])
        XCTAssertEqual(exchange.answer, "The cap, the volume and the date.")
        XCTAssertNil(exchange.interruptedText)
        XCTAssertNil(exchange.error)
        XCTAssertTrue(again.canAddClaudeAnswer)
    }

    /// A margin note opening the block on a note with saved answers: they stay as history and in
    /// the record (the margin note's conversation never writes over them).
    func testAMarginNoteKeepsTheNotesEarlierAnswers() async throws {
        let model = try await launch()
        let fake = DraftTests.FakeStream(["An answer.", "Because the launch is close."])
        model.libraryAI.exchange.streamProvider = { fake.stream }
        model.selectedSheet = pricing
        try await until { model.openSheet?.path == pricing }
        model.askClaude("A question?")
        await model.libraryAI.exchange.finish()
        model.discussMarginNote(MarginConversation(paragraphID: "p", range: NSRange(location: 0, length: 9),
                                                   paragraph: "We should raise prices before the launch.", comment: "You hedge on timing."))
        XCTAssertEqual(model.libraryAI.exchange.answer, "You hedge on timing.")
        model.askClaude("Why now?")
        await model.libraryAI.exchange.finish()
        XCTAssertEqual(fake.sent.last?.map(\.text), ["A question?", "An answer.", "You hedge on timing.", "Why now?"])
        XCTAssertEqual(store.record(.noteAnswers(path: pricing))?.messages.map(\.text),
                       ["A question?", "An answer.", "You hedge on timing.", "Why now?", "Because the launch is close."])
    }

    // MARK: Go Deeper

    /// A finished analysis comes back when the note opens after a relaunch, usable as before (Add
    /// to Note), and the ✦ Claude button opens on it, as it did before the quit.
    func testAnAnalysisComesBackAfterTheAppDies() async throws {
        let model = try await launch()
        let fake = DraftTests.FakeStream([NoteAnalysisTests.reply])
        model.libraryAI.noteAnalysis.streamProvider = { fake.analysis }
        try await openHighlights(model)
        model.openClaudePane(.analysis)
        model.analyzeOpenNote(scope: .note, focus: "")
        await model.libraryAI.noteAnalysis.finish()
        XCTAssertEqual(model.libraryAI.noteAnalysis.analysis, NoteAnalysisTests.reply)

        let again = try await launch(relaunch: true)
        try await openHighlights(again)
        let analysis = again.libraryAI.noteAnalysis
        XCTAssertEqual(analysis.sourcePath, highlights)
        XCTAssertEqual(analysis.analysis, NoteAnalysisTests.reply)
        XCTAssertNil(analysis.error)
        XCTAssertNil(analysis.notice)
        XCTAssertTrue(again.openNoteHasAnalysis)
        again.openClaudePane()
        XCTAssertEqual(again.claudePaneMode, .analysis, "✦ Claude reopens on the note's analysis")
        XCTAssertTrue(again.showsAnalysisResult)
        try renderWindow(again, name: "claude-relaunch-analysis", presented: again.isClaudePaneVisible && again.showsAnalysisResult)
        again.showAnalysisStream()
        XCTAssertEqual(again.analysisEditor.text, NoteAnalysisTests.reply)
        XCTAssertTrue(again.canAddAnalysisToNote)
    }

    /// What the owner sees after the relaunch, by the flags the views switch on (`ClaudePane` on
    /// `claudePaneMode`, the home's block on `showsClaudeAnswerBlock`, the Analysis page's result
    /// on `showsAnalysisResult`): (1) the pane already open when the note opens, (2) ✦ Claude
    /// from closed; a note with answers and a note with an analysis.
    func testThePaneShowsTheRestoredWorkWhenTheNoteOpens() async throws {
        let model = try await launch()
        let fake = DraftTests.FakeStream(["The cap matters.", NoteAnalysisTests.reply])
        model.libraryAI.exchange.streamProvider = { fake.stream }
        model.libraryAI.noteAnalysis.streamProvider = { fake.analysis }
        try await openHighlights(model)
        model.askClaude("What stands out?")
        await model.libraryAI.exchange.finish()
        model.selectedSheet = pricing
        try await until { model.openSheet?.path == pricing }
        model.analyzeOpenNote(scope: .note, focus: "")
        await model.libraryAI.noteAnalysis.finish()

        // (2) The pane closed (as at every launch), the note opened, then ✦ Claude.
        let again = try await launch(relaunch: true)
        XCTAssertFalse(again.isClaudePaneVisible, "the pane starts closed")
        try await openHighlights(again)
        again.toggleClaudePane()
        XCTAssertTrue(again.isClaudePaneVisible)
        XCTAssertEqual(again.claudePaneMode, .reading, "answers live on the home")
        XCTAssertTrue(again.showsClaudeAnswerBlock)
        again.closeDraftPane()
        again.selectedSheet = pricing
        try await until { again.openSheet?.path == pricing }
        XCTAssertFalse(again.showsClaudeAnswerBlock, "no answers on this note")
        again.toggleClaudePane()
        XCTAssertEqual(again.claudePaneMode, .analysis, "✦ Claude opens on the note's analysis")
        XCTAssertTrue(again.showsAnalysisResult)

        // (1) The pane already open on its home (another note's), then the note opens.
        again.openClaudePane(.reading)
        try await openHighlights(again)
        XCTAssertEqual(again.claudePaneMode, .reading)
        XCTAssertTrue(again.showsClaudeAnswerBlock, "the answer block shows at once")
        again.selectedSheet = pricing
        try await until { again.openSheet?.path == pricing }
        XCTAssertTrue(again.isClaudePaneVisible)
        XCTAssertEqual(again.claudePaneMode, .analysis, "the open home switches to the note's analysis")
        XCTAssertTrue(again.showsAnalysisResult)
        // ‹ Claude leads back to the home; reopening the note there shows its analysis again.
        again.openClaudePane(.reading)
        XCTAssertEqual(again.claudePaneMode, .reading)
    }

    /// The app dies while an analysis streams. With an earlier analysis of the note, that one comes
    /// back whole and usable, with a line that a newer one stopped; with none, what had arrived
    /// comes back marked as stopped, without Add to Note or Keep as Note.
    func testAnAnalysisThatWasStreamingKeepsTheEarlierOneOrComesBackMarkedAsStopped() async throws {
        let model = try await launch()
        let analysis = model.libraryAI.noteAnalysis
        let fake = DraftTests.FakeStream([NoteAnalysisTests.reply])
        analysis.streamProvider = { fake.analysis }
        try await openHighlights(model)
        model.analyzeOpenNote(scope: .note, focus: "")
        await analysis.finish()
        let stalling = StallingStream("### What this page holds\n\nTwo quotes about")
        analysis.streamProvider = { stalling.analysis }
        model.analyzeOpenNote(scope: .note, focus: "the cap")
        try await until { store.record(ConversationScope.noteAnalysis(path: highlights, session: false, project: nil))?.messages.count == 2 }
        XCTAssertTrue(analysis.isWorking, "still streaming when the app dies")
        // Another note's first analysis, also cut off (the stalled run above is stopped by this one:
        // its record keeps the earlier analysis, as a Stop does).
        model.selectedSheet = pricing
        try await until { model.openSheet?.path == pricing }
        model.analyzeOpenNote(scope: .note, focus: "")
        try await until { store.record(ConversationScope.noteAnalysis(path: pricing, session: false, project: nil))?.messages.last?.interrupted == true }

        let again = try await launch(relaunch: true)
        let restored = again.libraryAI.noteAnalysis
        again.selectedSheet = pricing
        try await until { again.openSheet?.path == pricing }
        XCTAssertEqual(restored.sourcePath, pricing)
        XCTAssertEqual(restored.text, "### What this page holds\n\nTwo quotes about")
        XCTAssertEqual(restored.error, NoteAnalysisController.interrupted)
        XCTAssertNil(restored.analysis, "never shown as finished")
        XCTAssertFalse(again.canAddAnalysisToNote)
        XCTAssertFalse(again.canKeepAnalysis)

        try await openHighlights(again)
        XCTAssertEqual(restored.analysis, NoteAnalysisTests.reply, "the earlier analysis, whole")
        XCTAssertNil(restored.notice, "the stopped run was ended by another Analyze, which put the record back")
        XCTAssertTrue(again.canAddAnalysisToNote)
    }

    /// The app dies mid-run with an earlier analysis of the same note (nothing else ran after it):
    /// the earlier one comes back usable, with the line that a newer one stopped before it finished.
    func testAnAnalysisCutOffByTheAppDyingLeavesTheEarlierOneWithANotice() async throws {
        let model = try await launch()
        let analysis = model.libraryAI.noteAnalysis
        let fake = DraftTests.FakeStream([NoteAnalysisTests.reply])
        analysis.streamProvider = { fake.analysis }
        model.selectedSheet = pricing
        try await until { model.openSheet?.path == pricing }
        model.analyzeOpenNote(scope: .note, focus: "")
        await analysis.finish()
        let stalling = StallingStream("### Patterns\n\nThe cap comes up")
        analysis.streamProvider = { stalling.analysis }
        model.analyzeOpenNote(scope: .note, focus: "the cap")
        let scope = ConversationScope.noteAnalysis(path: pricing, session: false, project: nil)
        try await until { store.record(scope)?.messages.count == 2 }

        let again = try await launch(relaunch: true)
        again.selectedSheet = pricing
        try await until { again.openSheet?.path == pricing }
        let restored = again.libraryAI.noteAnalysis
        XCTAssertEqual(restored.analysis, NoteAnalysisTests.reply, "the earlier analysis, whole and usable")
        XCTAssertEqual(restored.notice, NoteAnalysisController.newerStopped)
        XCTAssertTrue(again.canAddAnalysisToNote)
        // Keep as Note makes it a note: the record goes with it.
        XCTAssertTrue(again.canKeepAnalysis)
        again.keepAnalysisAsNote()
        XCTAssertNil(store.record(scope))
    }

    /// The whole window as the app presents it (`ContentView`, light and dark) as
    /// `<name>-{light,dark}.png`, written only when `presented` holds: a run where the work did not
    /// come back fails here and leaves no picture that could pass for the fix.
    private func renderWindow(_ model: AppModel, name: String, presented: Bool, file: StaticString = #filePath, line: UInt = #line) throws {
        guard presented else { return XCTFail("\(name): the restored work is not presented; no render written", file: file, line: line) }
        for dark in [false, true] {
            let png = try XCTUnwrap(DraftTests.renderWindow(model, dark: dark))
            print("snapshot: \(try EditorSnapshotTests.write(png, name: "\(name)-\(dark ? "dark" : "light")").path)")
        }
    }

    // MARK: The files

    /// Files an older build wrote (and still writes) load as before: the Insights page lists only
    /// the library's conversations, a pre-2026-10-15 note-chat file is skipped and never taken for
    /// a pane record; the pane's records are files an older build skips (its scope has no such
    /// kind), and a message without `interrupted` writes no such key.
    func testOlderConversationFilesStillLoadAndOlderBuildsSkipThePaneRecords() throws {
        let directory = support.appendingPathComponent("ai/conversations")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let libraryID = "5B0D1E7C-0A49-4E11-9C59-2D9B1F2B7A10", noteChatID = "8E2F9A51-3C3B-4D8E-A2A7-0C5E9E3E3F11"
        let older = """
        {"created":"2026-10-01T09:00:00Z","id":"\(libraryID)","messages":[{"date":"2026-10-01T09:00:00Z","id":"0E0B0B57-6B7E-4E8C-9D0A-1D9E2F3A4B5C","role":"user","text":"What do my notes say about pricing?"},{"date":"2026-10-01T09:00:05Z","id":"1E0B0B57-6B7E-4E8C-9D0A-1D9E2F3A4B5C","role":"assistant","text":"They keep circling it."}],"model":"claude-opus-5-5","personaHash":"p","scope":{"kind":"library"},"title":"What do my notes say about…","updated":"2026-10-01T09:00:05Z"}
        """
        let noteChat = """
        {"created":"2026-10-01T09:00:00Z","id":"\(noteChatID)","messages":[],"model":"m","personaHash":"p","scope":{"kind":"note","path":"\(pricing)"},"title":"New conversation","updated":"2026-10-01T09:00:00Z"}
        """
        // The app's own decoder reads dates as seconds: write the older files as the app wrote them.
        func reencode(_ json: String) throws -> Data {
            let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
            var fixed = object
            for key in ["created", "updated"] { fixed[key] = ISO8601DateFormatter().date(from: object[key] as! String)!.timeIntervalSinceReferenceDate }
            fixed["messages"] = (object["messages"] as! [[String: Any]]).map { message -> [String: Any] in
                var m = message
                m["date"] = ISO8601DateFormatter().date(from: message["date"] as! String)!.timeIntervalSinceReferenceDate
                return m
            }
            return try JSONSerialization.data(withJSONObject: fixed)
        }
        try reencode(older).write(to: directory.appendingPathComponent(libraryID + ".json"))
        try reencode(noteChat).write(to: directory.appendingPathComponent(noteChatID + ".json"))
        let store = ConversationStore(directory: directory)
        try store.saveRecord(.noteAnswers(path: pricing), messages: [ChatMessage(role: .user, text: "Q"), ChatMessage(role: .assistant, text: "A")])
        try store.saveRecord(.noteAnalysis(path: pricing, session: false, project: deal), messages: [ChatMessage(role: .assistant, text: "### Patterns\n\nX")])

        let conversations = ConversationsController()
        conversations.load(directory: directory)
        XCTAssertEqual(conversations.conversations.map(\.id), [libraryID], "Insights lists the library's conversation only")
        XCTAssertEqual(conversations.conversations.first?.messages.map(\.text), ["What do my notes say about pricing?", "They keep circling it."])
        XCTAssertEqual(conversations.conversations.first?.messages.compactMap(\.interrupted), [], "an older message reads as finished")
        XCTAssertEqual(store.record(.noteAnswers(path: pricing))?.messages.map(\.text), ["Q", "A"], "the old note chat is not this record")
        XCTAssertEqual(store.record(.noteAnalysis(path: pricing, session: true, project: nil))?.scope,
                       .noteAnalysis(path: pricing, session: false, project: deal), "found whatever its kind")

        // An older build's scope knows only the library: it cannot decode a pane record (so its
        // `list` skips the file) and reads the library's conversation as always.
        struct OlderScope: Decodable {
            enum Kind: String, Decodable { case library }
            let kind: Kind
        }
        struct OlderConversation: Decodable { let id: String; let scope: OlderScope; let messages: [ChatMessage] }
        for scope in [ConversationScope.noteAnswers(path: pricing), .noteAnalysis(path: pricing, session: false, project: deal)] {
            let data = try Data(contentsOf: directory.appendingPathComponent(try XCTUnwrap(scope.recordID) + ".json"))
            XCTAssertThrowsError(try JSONDecoder().decode(OlderConversation.self, from: data))
        }
        XCTAssertNoThrow(try JSONDecoder().decode(OlderConversation.self, from: Data(contentsOf: directory.appendingPathComponent(libraryID + ".json"))))

        let plain = String(decoding: try JSONEncoder().encode(ChatMessage(role: .user, text: "Q")), as: UTF8.self)
        XCTAssertFalse(plain.contains("interrupted"), "a finished message is written as before")
    }

    // MARK: Analyze and Synthesize (2026-11-17)

    /// A note keeps an analysis and a synthesis side by side, each in its own record, and both
    /// come back after the app dies; an analysis saved before Synthesize existed loads as
    /// Analyze's result and never as a synthesis; each follows its note when it moves.
    func testAnalysisAndSynthesisAreKeptApartAndAnOlderAnalysisLoadsAsAnalyze() async throws {
        // An analysis kept by an earlier build (its record's kind and key are unchanged).
        try store.saveRecord(.noteAnalysis(path: pricing, session: false, project: deal), messages: [ChatMessage(role: .assistant, text: NoteAnalysisTests.reply)])
        let model = try await launch()
        let fake = DraftTests.FakeStream([SynthesisTests.reply])
        model.libraryAI.noteSynthesis.streamProvider = { fake.analysis }
        addTeardownBlock { @MainActor in model.libraryAI.noteSynthesis.cancel() }
        model.selectedSheet = pricing
        try await until { model.openSheet?.path == pricing }
        XCTAssertEqual(model.libraryAI.noteAnalysis.analysis, NoteAnalysisTests.reply, "the older analysis is Analyze's")
        XCTAssertNil(model.libraryAI.noteSynthesis.sourcePath, "and never a synthesis")
        XCTAssertNil(store.record(.noteSynthesis(path: pricing, project: nil)))

        model.openNoteAnalysis(.synthesize)
        model.analyzeOpenNote(scope: .project, focus: "")
        await model.libraryAI.noteSynthesis.finish()
        let synthesis = try XCTUnwrap(model.libraryAI.noteSynthesis.analysis)
        XCTAssertEqual(store.record(.noteSynthesis(path: pricing, project: nil))?.scope, .noteSynthesis(path: pricing, project: deal))
        XCTAssertEqual(store.record(.noteSynthesis(path: pricing, project: nil))?.messages.map(\.text), [synthesis])
        XCTAssertEqual(store.record(.noteAnalysis(path: pricing, session: false, project: nil))?.messages.map(\.text), [NoteAnalysisTests.reply],
                       "the analysis's record is untouched")
        XCTAssertNotEqual(ConversationScope.noteSynthesis(path: pricing, project: nil).recordID,
                          ConversationScope.noteAnalysis(path: pricing, session: false, project: nil).recordID)

        let again = try await launch(relaunch: true)
        again.selectedSheet = pricing
        try await until { again.openSheet?.path == pricing }
        XCTAssertEqual(again.libraryAI.noteAnalysis.analysis, NoteAnalysisTests.reply)
        XCTAssertEqual(again.libraryAI.noteSynthesis.analysis, synthesis)
        XCTAssertEqual(again.libraryAI.noteSynthesis.kind, .synthesis)
        XCTAssertEqual(again.libraryAI.noteSynthesis.projectFolder, deal)
        again.openClaudePane()
        XCTAssertEqual(again.claudePaneMode, .analysis, "a fresh launch's page mode is Analyze, and the note has one")
        again.openClaudePane(.synthesis)
        XCTAssertTrue(again.showsAnalysisResult)
        XCTAssertTrue(again.canAddAnalysisToNote)

        // The owner's Move to Folder: both records follow the note.
        again.move(try XCTUnwrap(again.snapshot.sheets.first { $0.path == pricing }), to: GroupID.inbox)
        let moved = "pricing.md"
        try await until { again.openSheet?.path == moved }
        XCTAssertNil(store.record(.noteSynthesis(path: pricing, project: nil)))
        XCTAssertEqual(store.record(.noteSynthesis(path: moved, project: nil))?.messages.map(\.text), [synthesis])
        XCTAssertEqual(store.record(.noteAnalysis(path: moved, session: false, project: nil))?.messages.map(\.text), [NoteAnalysisTests.reply])
    }

    /// A note renamed (its first titled save) or moved keeps its answers and its analysis.
    func testARecordFollowsItsNoteWhenItMoves() async throws {
        let model = try await launch()
        let fake = DraftTests.FakeStream(["An answer.", NoteAnalysisTests.reply])
        model.libraryAI.exchange.streamProvider = { fake.stream }
        model.libraryAI.noteAnalysis.streamProvider = { fake.analysis }
        model.selectedSheet = pricing
        try await until { model.openSheet?.path == pricing }
        model.askClaude("A question?")
        await model.libraryAI.exchange.finish()
        model.analyzeOpenNote(scope: .note, focus: "")
        await model.libraryAI.noteAnalysis.finish()
        // The owner's Move to Folder (the Inbox): the same remap as a rename or the first titled save.
        model.move(try XCTUnwrap(model.snapshot.sheets.first { $0.path == pricing }), to: GroupID.inbox)
        let moved = "pricing.md"
        try await until { model.openSheet?.path == moved }
        XCTAssertNil(store.record(.noteAnswers(path: pricing)))
        XCTAssertEqual(store.record(.noteAnswers(path: moved))?.messages.map(\.text), ["A question?", "An answer."])
        XCTAssertEqual(store.record(.noteAnalysis(path: moved, session: false, project: nil))?.messages.map(\.text), [NoteAnalysisTests.reply])

        let again = try await launch(relaunch: true, finding: moved)
        again.selectedSheet = moved
        try await until { again.openSheet?.path == moved }
        XCTAssertEqual(again.libraryAI.exchange.answer, "An answer.")
        XCTAssertEqual(again.libraryAI.noteAnalysis.analysis, NoteAnalysisTests.reply)
    }
}
