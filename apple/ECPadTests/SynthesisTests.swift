import AppKit
import SwiftUI
import XCTest

/// Analyze and Synthesize, the Claude pane's two items (2026-11-17, Eddie: "I miss the Claude
/// analyze feature. I think it should be Analyze and Synthesize as separate items."): the items
/// open their pages, each mode has its prompt, default scope, result, record and section, the
/// synthesis's quotes are checked against the notes they cite, and the `analyze-synthesize-*`
/// renders. Synthetic notes in a temp library; a fake stream.
@MainActor
final class SynthesisTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots = []
        super.tearDown()
    }

    private let pricing = "Work/pricing.md"
    private let kickoff = "Work/kickoff.md"
    private let loose = "loose.md"
    private let session = "Granola/Therapy/2026-10-19 Session.md"

    /// A synthesis of Pricing with its project: one quote from each note, one invented.
    static let reply = """
    ### The through-line

    You want higher prices, and the buyer holds the terms.

    ### Key points

    - You lean to raising: “We should raise prices before the launch.” ([Pricing](pricing.md))
    - The buyer leads: “The buyer set the terms.” ([Kickoff](kickoff.md))
    - A claim with nothing behind it: “Prices never matter” ([Kickoff](kickoff.md))

    ### Open questions

    Whether the buyer accepts a raise.
    """

    private struct Fixture {
        let model: AppModel
        let stream: DraftTests.FakeStream
        let library: URL
        func read(_ path: String) -> String? { try? String(contentsOf: library.appendingPathComponent(path), encoding: .utf8) }
    }

    private func fixture(replies: [String]) async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-synthesis-\(UUID().uuidString)")
        roots.append(root)
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        let notes = [
            pricing: "# Pricing\n\nWe should raise prices before the launch.\n",
            kickoff: "# Kickoff\n\nThe buyer set the terms.\n",
            loose: "# Loose\n\nA note in no project.\n",
            session: "# Session\n\n## Summary\n\nI talked about work.\n\n## Transcript\n\n**Me:** Work again.\n",
        ]
        for (path, text) in notes {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try ProjectPageTests.writeProject(library, name: "Deal", entries: [(pricing, .notes), (kickoff, .meetings)])
        try ProjectPageTests.writeProject(library, name: "Therapy", entries: [(session, .meetings)])
        let model = meetingAppModel(support: support, granola: GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("g.json")))
        let stream = DraftTests.FakeStream(replies)
        model.libraryAI.noteAnalysis.streamProvider = { stream.analysis }
        model.libraryAI.noteSynthesis.streamProvider = { stream.analysis }
        addTeardownBlock { @MainActor in
            model.libraryAI.noteAnalysis.reset()
            model.libraryAI.noteSynthesis.reset()
        }
        await model.openLibrary(library, persist: false)
        for _ in 0..<600 where model.snapshot.sheets.count < notes.count || model.snapshot.projects.count < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        return Fixture(model: model, stream: stream, library: library)
    }

    /// An offscreen, never-shown window for an editor (`replace` needs its text view).
    private func host(_ scroll: NSScrollView) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        addTeardownBlock { @MainActor in window.close() }
    }

    // MARK: Routing

    /// Each item opens its page (Analyze → “Analysis”, Synthesize → “Synthesis”), ‹ Claude leads
    /// home, and ✦ Claude comes back to the result last shown (the page's mode first, else the other).
    func testEachItemOpensItsPageAndClaudeComesBackToTheResultShown() async throws {
        // One fake stream answers both modes, in the order they ask: the synthesis first here.
        let f = try await fixture(replies: [Self.reply, NoteAnalysisTests.reply])
        let model = f.model
        host(model.analysisEditor.makeScrollView())
        model.selectedSheet = pricing
        model.openClaudePane(.reading)
        model.openNoteAnalysis(.analyze)
        XCTAssertEqual(model.claudePaneMode, .analysis)
        XCTAssertEqual(model.analysisMode, .analyze)
        XCTAssertTrue(model.noteWork === model.libraryAI.noteAnalysis)
        model.openClaudePane(.reading)
        model.openNoteAnalysis(.synthesize)
        XCTAssertEqual(model.claudePaneMode, .synthesis)
        XCTAssertTrue(model.noteWork === model.libraryAI.noteSynthesis)
        XCTAssertTrue(model.isClaudePaneVisible)

        model.toggleClaudePane()
        model.toggleClaudePane()
        XCTAssertEqual(model.claudePaneMode, .reading, "nothing to come back to: the home")

        model.openNoteAnalysis(.synthesize)
        model.analyzeOpenNote(scope: .project, focus: "")
        await model.libraryAI.noteSynthesis.finish()
        model.openClaudePane(.reading)
        model.toggleClaudePane()
        model.toggleClaudePane()
        XCTAssertEqual(model.claudePaneMode, .synthesis, "✦ Claude comes back to the synthesis")

        model.openNoteAnalysis(.analyze)
        XCTAssertFalse(model.showsAnalysisResult, "the analysis page shows no synthesis")
        model.analyzeOpenNote(scope: .note, focus: "")
        await model.libraryAI.noteAnalysis.finish()
        XCTAssertTrue(model.showsAnalysisResult)
        model.toggleClaudePane()
        model.toggleClaudePane()
        XCTAssertEqual(model.claudePaneMode, .analysis, "the page's own mode first")
        model.showAnalysisStream()
        XCTAssertEqual(model.analysisEditor.text, NoteAnalysisTests.reply)
        model.openClaudePane(.synthesis)
        model.showAnalysisStream()
        XCTAssertTrue(model.analysisEditor.text.hasPrefix("### The through-line"), "switching loads the other result")
        XCTAssertEqual(f.stream.cached.count, 2, "opening pages sends nothing")
    }

    // MARK: Prompts and scopes

    /// Analyze and Synthesize send their own system prompt and wording over the same material;
    /// Synthesize cites the note and every item by a link from the note.
    func testEachModeSendsItsPrompt() async throws {
        let f = try await fixture(replies: [NoteAnalysisTests.reply, Self.reply])
        let model = f.model
        model.selectedSheet = pricing
        model.openNoteAnalysis(.analyze)
        model.analyzeOpenNote(scope: .project, focus: "")
        await model.libraryAI.noteAnalysis.finish()
        model.openNoteAnalysis(.synthesize)
        model.analyzeOpenNote(scope: .project, focus: "Where is the money?")
        await model.libraryAI.noteSynthesis.finish()

        let (analyze, synthesize) = (f.stream.systems[0], f.stream.systems[1])
        XCTAssertTrue(analyze.contains("you take the note apart") && analyze.contains("### Assumptions") && analyze.contains("### Gaps"))
        XCTAssertFalse(analyze.contains("### The through-line"))
        for subhead in ["### The through-line", "### Key points", "### Where they agree", "### Where they conflict",
                        "### What it adds up to", "### Open questions"] {
            XCTAssertTrue(synthesize.contains(subhead), subhead)
        }
        XCTAssertTrue(synthesize.contains("“the words” ([Title](link))"), "quotes cited by their link")
        XCTAssertFalse(synthesize.contains("### Assumptions"))

        let analyzeInput = f.stream.cached[0].flattened, synthesisInput = f.stream.cached[1].flattened
        XCTAssertTrue(analyzeInput.contains("The note to analyze") && analyzeInput.hasSuffix("Write the analysis of the note in <note> now."))
        XCTAssertTrue(synthesisInput.contains("The note to synthesize around"))
        XCTAssertTrue(synthesisInput.hasSuffix("answer it within the structure: Where is the money?\n\nWrite the synthesis around the note in <note> now."))
        XCTAssertTrue(synthesisInput.contains(#"<note title="Pricing""#) && synthesisInput.contains(#"link="pricing.md""#), "the note is citable")
        XCTAssertTrue(synthesisInput.contains(#"title="Kickoff" link="kickoff.md""#), "an item's link is from the note, not from project.md")
        XCTAssertEqual(model.libraryAI.noteSynthesis.kind, .synthesis)
        XCTAssertEqual(model.libraryAI.noteSynthesis.projectFolder, model.analysisProject?.folder)
    }

    /// The scopes each mode offers and starts on, in a project, outside one, and for a therapy session.
    func testEachModeStartsOnItsScope() async throws {
        let f = try await fixture(replies: [Self.reply])
        let model = f.model
        model.selectedSheet = pricing
        XCTAssertEqual(model.analysisScopes(.analyze), [.project, .library, .note])
        XCTAssertEqual(model.analysisScopes(.synthesize), [.project, .related, .library])
        XCTAssertEqual(model.defaultAnalysisScope(.analyze), .note, "Analyze: this note")
        XCTAssertEqual(model.defaultAnalysisScope(.synthesize), .project, "Synthesize: its project")

        model.selectedSheet = loose
        XCTAssertEqual(model.analysisScopes(.analyze), [.library, .note])
        XCTAssertEqual(model.analysisScopes(.synthesize), [.related, .library])
        XCTAssertEqual(model.defaultAnalysisScope(.analyze), .note)
        XCTAssertEqual(model.defaultAnalysisScope(.synthesize), .related, "no project: the related notes")

        model.selectedSheet = session
        XCTAssertEqual(model.defaultAnalysisScope(.analyze), .project, "a session reads against the earlier sessions")
        XCTAssertEqual(model.defaultAnalysisScope(.synthesize), .project)

        // A scope the mode does not offer runs as its default: Synthesize's “this note only” is its project.
        model.selectedSheet = pricing
        model.openNoteAnalysis(.synthesize)
        model.analyzeOpenNote(scope: .note, focus: "")
        await model.libraryAI.noteSynthesis.finish()
        XCTAssertTrue(f.stream.cached.first?.flattened.contains("Scope: the rest of the project “Deal”") ?? false)
    }

    /// The All-notes synthesis cites each note by a link from the open note, and checks quotes against the whole note.
    func testTheAllNotesSynthesisCitesFromTheOpenNote() async throws {
        let reply = "### Key points\n\n- “A note in no project.” ([Loose](../loose.md)) and “not in it” ([Loose](../loose.md))"
        let f = try await fixture(replies: [reply])
        let model = f.model
        model.selectedSheet = pricing
        model.openNoteAnalysis(.synthesize)
        model.analyzeOpenNote(scope: .library, focus: "")
        await model.libraryAI.noteSynthesis.finish()
        let input = try XCTUnwrap(f.stream.cached.first).flattened
        XCTAssertTrue(input.contains(#"link="../loose.md""#), input)
        XCTAssertTrue(input.contains(#"link="kickoff.md""#))
        let done = try XCTUnwrap(model.libraryAI.noteSynthesis.analysis)
        XCTAssertEqual(done, reply + " " + SynthesisQuotes.notFound)
    }

    // MARK: The result

    /// A synthesis checks its quotes, goes into the note as its own `## Synthesis (Claude)` beside
    /// the analysis (neither replaces the other, neither is material), and Keep as Note names it.
    func testASynthesisMarksItsQuotesAndKeepsItsOwnSection() async throws {
        let f = try await fixture(replies: [NoteAnalysisTests.reply, Self.reply])
        let model = f.model
        host(model.editor.makeScrollView())
        host(model.analysisEditor.makeScrollView())
        model.selectedSheet = pricing
        model.openNoteAnalysis(.analyze)
        model.analyzeOpenNote(scope: .note, focus: "")
        await model.libraryAI.noteAnalysis.finish()
        model.addAnalysisToNote()
        model.openNoteAnalysis(.synthesize)
        model.analyzeOpenNote(scope: .project, focus: "")
        await model.libraryAI.noteSynthesis.finish()

        let done = try XCTUnwrap(model.libraryAI.noteSynthesis.analysis)
        XCTAssertEqual(SynthesisQuotes.notFoundCount(done), 1, done)
        XCTAssertTrue(done.contains("“Prices never matter” ([Kickoff](kickoff.md)) " + SynthesisQuotes.notFound))
        XCTAssertTrue(done.contains("before the launch.” ([Pricing](pricing.md))\n"), "the note's own quote is found")
        XCTAssertNil(model.libraryAI.noteSynthesis.error)
        XCTAssertNotNil(model.libraryAI.noteAnalysis.analysis, "the analysis stays")

        XCTAssertTrue(model.canAddAnalysisToNote)
        model.addAnalysisToNote()
        let note = model.editor.text
        XCTAssertTrue(note.contains("## Analysis (Claude)\n\n### What this note is about"), note)
        XCTAssertTrue(note.contains("## Synthesis (Claude)\n\n### The through-line"), note)
        model.addAnalysisToNote()
        XCTAssertEqual(model.editor.text.components(separatedBy: "## Synthesis (Claude)").count, 2, "replaced, not added twice")
        XCTAssertEqual(AIMaterial.text(model.editor.text).trimmingCharacters(in: .whitespacesAndNewlines),
                       "# Pricing\n\nWe should raise prices before the launch.", "neither section is material")
        XCTAssertEqual(f.read(pricing), model.editor.text, "saved")

        model.keepAnalysisAsNote()
        let kept = try XCTUnwrap(model.openSheet?.path)
        XCTAssertTrue(f.read(kept)?.hasPrefix("# Synthesis · Pricing\n\n### The through-line") ?? false)
        XCTAssertTrue(model.isClaudeWritten(kept))
        XCTAssertNil(model.libraryAI.noteSynthesis.sourcePath, "kept, then forgotten")
        XCTAssertNotNil(model.libraryAI.noteAnalysis.analysis, "the analysis is not")
    }

    /// The page's lines name the mode: the waiting line, the focus prompt and the errors.
    func testThePagesLinesNameTheMode() {
        XCTAssertEqual(AnalysisPane.waitingText(title: "Pricing", others: 2, project: "Deal"), "Reading “Pricing” with 2 notes from “Deal”…")
        XCTAssertEqual(AnalysisPane.waitingText(title: "Pricing", others: 2, project: "Deal", mode: .synthesize),
                       "Putting together “Pricing” with 2 notes from “Deal”…")
        XCTAssertEqual(AnalysisPane.waitingText(title: "Pricing", others: 1, related: true, mode: .synthesize),
                       "Putting together “Pricing” with 1 related note…")
        XCTAssertEqual(AnalysisPane.waitingText(title: "Pricing", others: 3, mode: .synthesize), "Putting together “Pricing” with all 3 notes…")
        XCTAssertEqual(AnalysisPane.waitingText(title: "Pricing", related: true, mode: .synthesize), "Putting together “Pricing”…", "none found")
        XCTAssertTrue(AnalysisPane.focusPrompt(.synthesize).contains("standard synthesis"))
        XCTAssertEqual(NoteAnalysisController.messages(.synthesize).unusable, "Claude's synthesis could not be used. Synthesize again.")
        XCTAssertEqual(NoteAnalysisController.messages(.synthesize).stopped, "The synthesis stopped. Check your connection, then Synthesize again.")
        XCTAssertEqual(NoteAnalysisController.unusable, "Claude's analysis could not be used. Analyze again.", "Analyze's words as before")
        XCTAssertEqual(NoteAnalysisController.interrupted, "The analysis stopped before it finished. Analyze again for the whole analysis.")
    }

    /// A synthesis that fails says so in Synthesize's words, and the button tries again.
    func testAFailedSynthesisSaysSoAndTriesAgain() async throws {
        let f = try await fixture(replies: ["", Self.reply])
        let model = f.model
        model.selectedSheet = pricing
        model.openNoteAnalysis(.synthesize)
        f.stream.fail = URLError(.notConnectedToInternet)
        model.analyzeOpenNote(scope: .project, focus: "")
        await model.libraryAI.noteSynthesis.finish()
        XCTAssertEqual(model.libraryAI.noteSynthesis.error, "The synthesis stopped. Check your connection, then Synthesize again.")
        XCTAssertTrue(model.canAnalyzeNote, "Synthesize is there to try again")
        f.stream.fail = nil
        model.analyzeOpenNote(scope: .project, focus: "")
        await model.libraryAI.noteSynthesis.finish()
        XCTAssertNil(model.libraryAI.noteSynthesis.error)
        XCTAssertNotNil(model.libraryAI.noteSynthesis.analysis)
    }

    // MARK: Quotes (pure)

    func testQuotesAreFoundInTheNoteTheyCite() {
        let sources = ["a.md": "# A\n\nWe **should** raise   prices\nbefore the [launch](x.md) — and it’s late.", "b.md": "Nothing here."]
        let text = """
        - “We should raise prices before the launch” ([A](a.md))
        - "it's late" — [A](a.md)
        - “should raise … it’s late” ([A](a.md))
        - “raise prices” ([B](b.md))
        - “raise prices” ([C](c.md))
        - “an uncited quote”
        """
        let marked = SynthesisQuotes.marked(text, sources: sources)
        let lines = marked.components(separatedBy: "\n")
        XCTAssertFalse(lines[0].contains(SynthesisQuotes.notFound), "emphasis, spacing and a link's text are ignored")
        XCTAssertFalse(lines[1].contains(SynthesisQuotes.notFound), "straight quotes and apostrophes, a dash before the link")
        XCTAssertFalse(lines[2].contains(SynthesisQuotes.notFound), "each part around an ellipsis")
        XCTAssertTrue(lines[3].hasSuffix("([B](b.md)) " + SynthesisQuotes.notFound), "not in the note it cites")
        XCTAssertTrue(lines[4].hasSuffix("([C](c.md)) " + SynthesisQuotes.notFound), "a link the material never gave")
        XCTAssertEqual(lines[5], "- “an uncited quote”", "no citation: left as it is")
        XCTAssertEqual(SynthesisQuotes.marked(marked, sources: sources), marked, "checked twice: marked once")
        XCTAssertEqual(SynthesisQuotes.notFoundCount(marked), 2)
    }

    // MARK: Renders

    /// The home with its two items, and each page with its result, light and dark.
    func testTheHomeAndBothPagesRender() async throws {
        let f = try await fixture(replies: [NoteAnalysisTests.reply, Self.reply])
        let model = f.model
        model.selectedSheet = pricing
        model.openClaudePane(.reading)
        for dark in [false, true] {
            let data = try XCTUnwrap(DraftTests.renderWindow(model, dark: dark))
            print("snapshot: \(try EditorSnapshotTests.write(data, name: "analyze-synthesize-home-\(dark ? "dark" : "light")").path)")
        }
        model.openNoteAnalysis(.analyze)
        model.analyzeOpenNote(scope: .note, focus: "")
        await model.libraryAI.noteAnalysis.finish()
        for dark in [false, true] {
            let data = try XCTUnwrap(DraftTests.renderWindow(model, dark: dark))
            print("snapshot: \(try EditorSnapshotTests.write(data, name: "analyze-synthesize-analysis-\(dark ? "dark" : "light")").path)")
        }
        model.openClaudePane(.reading)
        model.openNoteAnalysis(.synthesize)
        let empty = try XCTUnwrap(DraftTests.renderWindow(model, dark: false))
        print("snapshot: \(try EditorSnapshotTests.write(empty, name: "analyze-synthesize-synthesis-empty-light").path)")
        model.analyzeOpenNote(scope: .project, focus: "")
        await model.libraryAI.noteSynthesis.finish()
        for dark in [false, true] {
            let data = try XCTUnwrap(DraftTests.renderWindow(model, dark: dark))
            print("snapshot: \(try EditorSnapshotTests.write(data, name: "analyze-synthesize-synthesis-\(dark ? "dark" : "light")").path)")
        }
        XCTAssertEqual(f.stream.cached.count, 2, "rendering sends nothing")
    }
}
