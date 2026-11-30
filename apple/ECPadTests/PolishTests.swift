import AppKit
import SwiftUI
import XCTest

/// Polish (the note's Claude button): Claude reads the note and asks 3–6 questions tied to its
/// blocks, the writer answers or skips them, and the polished version streams into the Draft pane.
/// The questions and answers live in the draft session outside the library, never in the note.
@MainActor
final class PolishTests: XCTestCase {
    private var root: URL!
    private var scopeSuite: String!
    private var scopeDefaults: UserDefaults!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-polish-\(UUID().uuidString)")
        scopeSuite = "ec-polish-scope-\(UUID().uuidString)"
        scopeDefaults = UserDefaults(suiteName: scopeSuite)!
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: support)
        scopeDefaults.removePersistentDomain(forName: scopeSuite)
        super.tearDown()
    }

    private var support: URL { root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-support") }
    private var drafts: URL { support.appendingPathComponent("drafts") }

    static let note = """
    # IM 2026 Thoughts

    **We're not seeing success right now in two domains:**
    1. Fundraising
    2. Parabolic Demand

    **What we're good at:**
    1. Our team is very competent and we're clearly able to execute well.
    2. Product is excellent

    **What we're not great at:**
    1. Running a DTC brand

    See [Standup](../Granola/Team/standup.md).
    """
    static let path = "Work/im-2026-thoughts.md"

    /// A reply naming blocks by number: 2 = the first bold list, 4 = "What we're not great at".
    static let reading = """
    {"read": "You are trying to say why growth stalled and what to do about it. The strengths are listed, but the two failures have no reasons yet.",
     "questions": [
       {"paragraph": 2, "question": "What does 'parabolic demand' mean for you, in a number?"},
       {"paragraph": 4, "question": "Why is running a DTC brand hard for this team?"},
       {"paragraph": 3, "question": "What would 'executing well' look like to an investor?"},
       {"paragraph": 99, "question": "Who reads this document?"},
       {"paragraph": 2, "question": "What evidence would make you call «parabolic demand» real?"},
       {"paragraph": 2, "question": "\(String(repeating: "x", count: 170))"}
     ]}
    """

    private func makeModel() -> AppModel {
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in self.support.appendingPathComponent("connections.json") },
                             pinsURL: { _ in self.support.appendingPathComponent("pins.json") },
                             journalURL: { _ in self.support.appendingPathComponent("journal.json") },
                             claudeNotesURL: { _ in self.support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in self.drafts }, scopeDefaults: scopeDefaults)
        addTeardownBlock { @MainActor in model.libraryAI.cancel(); model.draft.cancel() }
        return model
    }

    private func writeLibrary() throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Work"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Granola/Team"), withIntermediateDirectories: true)
        try Data(Self.note.utf8).write(to: root.appendingPathComponent(Self.path))
        try Data("# Standup\n\nFundraising is slow this quarter.".utf8).write(to: root.appendingPathComponent("Granola/Team/standup.md"))
    }

    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    }

    func testReadingInputNumbersTheBlocksAndParseTiesQuestionsToThem() throws {
        let blocks = MarginParagraphs.blocks(Self.note, path: Self.path)
        XCTAssertEqual(blocks.first?.text, "# IM 2026 Thoughts", "headings are blocks too")
        XCTAssertTrue(blocks[3].text.hasPrefix("**What we're not great at:**"))
        let input = PolishEngine.readingInput(title: "IM 2026 Thoughts", blocks: blocks,
                                              linked: [DraftSource(title: "Standup", text: "Fundraising is slow.")])
        XCTAssertTrue(input.contains(#"<note title="IM 2026 Thoughts">"#))
        XCTAssertTrue(input.contains("[4] **What we're not great at:**\n1. Running a DTC brand"))
        XCTAssertTrue(input.contains(#"<linked title="Standup">"#))
        XCTAssertTrue(PolishEngine.readingSystem(persona: .default).contains(AIPrompts.polishReadingRules))

        let session = try PolishEngine.parse(Self.reading, blocks: blocks)
        XCTAssertTrue(session.read.hasPrefix("You are trying to say"))
        XCTAssertEqual(session.questions.map(\.id), [1, 2, 3, 4, 5], "the 170-character question is dropped")
        XCTAssertEqual(session.questions[0].paragraphID, blocks[1].id)
        XCTAssertEqual(session.questions[1].paragraphID, blocks[3].id)
        XCTAssertNil(session.questions[3].paragraphID, "a block number Claude was not sent ties to nothing")
        XCTAssertTrue(session.questions.allSatisfy { $0.question.count <= PolishEngine.maxQuestion })
        let many = #"{"read":"r.","questions":["# + (1...9).map { #"{"paragraph":1,"question":"Q\#($0)?"}"# }.joined(separator: ",") + "]}"
        XCTAssertEqual(try PolishEngine.parse(many, blocks: blocks).questions.count, 6, "at most six")
        XCTAssertThrowsError(try PolishEngine.parse(#"{"read":"r.","questions":[]}"#, blocks: blocks))
        XCTAssertThrowsError(try PolishEngine.parse(#"{"read":"","questions":[{"paragraph":1,"question":"Q?"}]}"#, blocks: blocks))
    }

    func testAnswersFlowIntoThePolishAndSkippedOnesAreLeftOut() throws {
        var session = PolishSession(read: "You are circling growth.", questions: [
            PolishQuestion(id: 1, paragraphID: "a", question: "What is parabolic demand?", answer: "  10x in a year  "),
            PolishQuestion(id: 2, paragraphID: "b", question: "Why is DTC hard?", answer: "We never ran ads", skipped: true),
            PolishQuestion(id: 3, paragraphID: nil, question: "Who reads it?", answer: "   "),
        ])
        let opening = PolishEngine.opening(material: "<note>m</note>", session: session)
        XCTAssertTrue(opening.contains("<note>m</note>"))
        XCTAssertTrue(opening.contains("<reading>\nYou are circling growth.\n</reading>"))
        XCTAssertTrue(opening.contains(#"<answer question="What is parabolic demand?">"# + "\n10x in a year\n</answer>"))
        XCTAssertFalse(opening.contains("We never ran ads"), "a skipped answer is left out")
        XCTAssertFalse(opening.contains("Who reads it?"), "an empty answer is left out")
        session.questions[0].skipped = true
        XCTAssertTrue(PolishEngine.opening(material: "m", session: session).contains("None: I skipped every question."))
        let system = PolishEngine.system(persona: .default)
        XCTAssertTrue(system.contains(AIPrompts.polishRules))
        XCTAssertTrue(AIPrompts.polishRules.contains("[missing:"))
        XCTAssertTrue(AIPrompts.polishRules.contains("own words and facts"))
        XCTAssertTrue(AIPrompts.polishReadingRules.contains("curly quotation marks"))
    }

    /// The whole flow in the app: the Claude button reads the note (no Draft request yet), the
    /// questions are answered, skipped and saved in the session file (never the note), they come
    /// back after a relaunch without a new request, and the polished version streams into the pane.
    func testTheClaudeButtonReadsAsksAndPolishes() async throws {
        try writeLibrary()
        var model: AppModel! = makeModel()
        var requests: [(String, String)] = []
        model.draft.structuredProvider = { { system, input, _ in requests.append((system, input)); return Self.reading } }
        let fake = DraftTests.FakeStream(["# Why Growth Stalled\n\nDemand is not yet 10x."])
        model.draft.streamProvider = { fake.stream }
        await model.openLibrary(root, persist: false)
        try await until { model.snapshot.sheets.count >= 2 }
        model.selectedSheet = Self.path
        XCTAssertTrue(model.canPolish)

        model.polishWithClaude()
        XCTAssertTrue(model.draftPaneVisible)
        XCTAssertEqual(model.claudePaneMode, .polish)
        XCTAssertTrue(model.draft.isPolish)
        XCTAssertTrue(model.draft.isReadingNote)
        await model.draft.finish()
        XCTAssertEqual(requests.count, 1)
        XCTAssertTrue(requests[0].0.contains(AIPrompts.polishReadingRules), "the reading's own rules")
        XCTAssertTrue(requests[0].1.contains("Running a DTC brand"), "the note is read")
        XCTAssertTrue(requests[0].1.contains("Fundraising is slow this quarter."), "with the notes it links to")
        let polish = try XCTUnwrap(model.draft.polish)
        XCTAssertEqual(polish.questions.count, 5)
        XCTAssertTrue(fake.sent.isEmpty, "nothing is written before the answers")

        model.draft.setAnswer(1, "Ten times the orders in twelve months")
        model.draft.setSkipped(2, true)
        model.draft.setAnswer(3, "Shipping the app every week")
        model.flushPolishSave()
        let id = DraftStore.polishID(sourcePath: Self.path)
        XCTAssertNotEqual(id, DraftStore.id(sourcePath: Self.path, projectPath: nil), "a Draft with Claude session is never replaced")
        let saved = try XCTUnwrap(DraftStore.load(id, in: drafts)).session
        XCTAssertEqual(saved.polish?.questions.first?.answer, "Ten times the orders in twelve months")
        XCTAssertEqual(saved.polish?.questions[1].skipped, true)
        XCTAssertEqual(saved.instructions, [])
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(Self.path), encoding: .utf8), Self.note, "never in the note")

        // Relaunch: the questions and answers come back, with no new reading.
        model.closeDraftPane()
        model.libraryAI.cancel()
        model = nil
        model = makeModel()
        model.draft.structuredProvider = { { _, _, _ in XCTFail("no second reading"); return Self.reading } }
        model.draft.streamProvider = { fake.stream }
        await model.openLibrary(root, persist: false)
        try await until { model.snapshot.sheets.count >= 2 }
        model.selectedSheet = Self.path
        model.polishWithClaude()
        XCTAssertEqual(model.claudePaneMode, .polish)
        XCTAssertEqual(model.draft.polish?.questions.first?.answer, "Ten times the orders in twelve months")
        XCTAssertFalse(model.draft.isReadingNote)

        model.writePolishedVersion()
        await model.draft.finish()
        let sent = try XCTUnwrap(fake.sent.first)
        XCTAssertEqual(sent.count, 1)
        XCTAssertTrue(sent[0].text.contains("Ten times the orders in twelve months"))
        XCTAssertTrue(sent[0].text.contains("Shipping the app every week"))
        XCTAssertFalse(sent[0].text.contains("Why is running a DTC brand hard"), "the skipped question is left out")
        XCTAssertTrue(sent[0].text.contains("Running a DTC brand"), "the note itself is sent")
        XCTAssertTrue(try XCTUnwrap(fake.systems.first).contains(AIPrompts.polishRules))
        XCTAssertEqual(model.draftEditor.text, "# Why Growth Stalled\n\nDemand is not yet 10x.", "it lands in the pane")
        XCTAssertEqual(model.draft.turns.map(\.instruction), [PolishEngine.instruction])
        let after = try XCTUnwrap(DraftStore.load(id, in: drafts))
        XCTAssertEqual(after.text, "# Why Growth Stalled\n\nDemand is not yet 10x.")
        XCTAssertEqual(after.session.polish?.answered.count, 2)
        XCTAssertTrue(model.canKeepDraft, "then Keep as Note, Insert at Caret, Revise and Discard work as for any draft")

        model.openClaudePane(.margins)
        XCTAssertTrue(model.draftPaneVisible)
        XCTAssertEqual(model.claudePaneMode, .margins, "the Claude control opens the requested segment")
        model.openClaudePane(.draft)
        XCTAssertEqual(model.claudePaneMode, .draft)
        XCTAssertFalse(model.draft.isPolish, "Draft and Polish keep separate sessions")
    }

    func testPolishQuestionsSnapshots() async throws {
        let model = makeModel()
        let polish = try PolishEngine.parse(Self.reading, blocks: MarginParagraphs.blocks(Self.note, path: Self.path))
        let now = Date(timeIntervalSinceReferenceDate: 0)
        model.draft.restore(DraftSession(id: DraftStore.polishID(sourcePath: Self.path), sourcePath: Self.path,
                                         projectPath: nil, materialLabel: "“IM 2026 Thoughts”", brief: "",
                                         instructions: [], created: now, updated: now, polish: polish), draft: "")
        model.draft.setAnswer(1, "Ten times the orders in twelve months, from the same ad spend.")
        model.draft.setSkipped(4, true)
        XCTAssertEqual(model.draft.polish?.questions.count, 5)
        for dark in [false, true] {
            let data = try XCTUnwrap(renderPane(model, dark: dark))
            let url = try EditorSnapshotTests.write(data, name: "draft-polish-questions-\(dark ? "dark" : "light")")
            print("snapshot: \(url.path)")
        }
    }

    /// The Polish interview itself at the brief's 900 × 1100 review size.
    private func renderPane(_ model: AppModel, dark: Bool) -> Data? {
        let size = NSSize(width: 900, height: 1_100)
        let controller = NSHostingController(rootView: DraftPane().environment(model).environment(\.theme, .standard)
            .environment(\.solidGlass, true))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.appearance = appearance
        window.contentViewController = controller
        window.setContentSize(size)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        guard let view = window.contentView else { return nil }
        view.layoutSubtreeIfNeeded()
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        window.close()
        return data
    }
}
