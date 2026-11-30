import AppKit
import SwiftUI
import XCTest

/// Analysis with Claude (the Claude pane's Analysis tab; `SessionAnalysisEngine` `.note`,
/// `NoteAnalysisController`): the note-kind section `## Analysis (Claude)` (at the end of a plain
/// note, after a Summary otherwise, replaced in place, never AI material), the note request (the
/// project's other items, My Doc, AI Doc, the owner's focus; no therapy wording), the pane's flow
/// (Analyze streams, Add to Note writes one section as one undo step, Keep as Note makes a
/// Claude-written note) and its offscreen renders. Synthetic notes in a temp library; a fake stream.
@MainActor
final class NoteAnalysisTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots = []
        super.tearDown()
    }

    static let reply = """
    ### What this note is about

    You keep circling “the pricing question” without naming a number.

    ### Open threads

    Whether to raise prices before the launch.
    """

    // MARK: The engine (pure)

    func testANoteAnalysisGoesAtTheEndOfAPlainNoteAndIsReplacedInPlace() {
        let plain = "# Pricing\n\nWe should raise prices.\n\n## Risks\n\nChurn.\n"
        let once = SessionAnalysisEngine.inserting(Self.reply, into: plain, kind: .note)
        XCTAssertEqual(once, plain + "\n## Analysis (Claude)\n\n" + Self.reply + "\n", "at the end, one blank line above")
        XCTAssertTrue(SessionAnalysisEngine.hasAnalysis(once, kind: .note))
        XCTAssertFalse(SessionAnalysisEngine.hasAnalysis(once), "not a session analysis: the arrival rule ignores it")
        XCTAssertEqual(SessionAnalysisEngine.inserting(Self.reply, into: once, kind: .note), once, "Add to Note again changes nothing")
        let replaced = SessionAnalysisEngine.inserting("### Patterns\n\nA different reading of the same note.", into: once, kind: .note)
        XCTAssertEqual(replaced.components(separatedBy: "## Analysis (Claude)").count, 2)
        XCTAssertFalse(replaced.contains("pricing question"))
        XCTAssertEqual(SessionAnalysisEngine.removing(from: replaced), plain)

        let edit = SessionAnalysisEngine.edit(Self.reply, in: once, kind: .note)
        XCTAssertEqual(edit.range, SessionAnalysisEngine.range(in: once, kind: .note), "a rerun replaces exactly the section")
    }

    func testANoteAnalysisInAMeetingNoteFollowsTheSummaryAndBothHeadingsAreHygiene() {
        let meeting = "# Standup\n\n## Summary\n\nWe agreed to ship.\n\n## Transcript\n\n**Me:** Ship it.\n"
        let analyzed = SessionAnalysisEngine.inserting(Self.reply, into: meeting, kind: .note)
        XCTAssertTrue(analyzed.contains("We agreed to ship.\n\n## Analysis (Claude)\n\n### What this note"), analyzed)
        XCTAssertEqual(MeetingNoteDocument.summaryText(in: analyzed), "We agreed to ship.", "the Summary ends at it")
        let both = SessionAnalysisEngine.inserting("### Patterns\n\nSESSION READING here.", into: analyzed, kind: .session)
        XCTAssertEqual(both.components(separatedBy: "## Analysis (Claude)").count, 2, "the session section is separate")
        let material = AIMaterial.text(both)
        XCTAssertFalse(material.contains("pricing question") || material.contains("SESSION READING"), "neither is the owner's words")
        XCTAssertTrue(material.contains("We agreed to ship.") && material.contains("Ship it."))
        let whole = NSRange(location: 0, length: (both as NSString).length)
        let parts = AIMaterial.included(whole, of: both).map { (both as NSString).substring(with: $0) }.joined()
        XCTAssertFalse(parts.contains("pricing question") || parts.contains("SESSION READING"))
    }

    func testTheNoteRequestReadsTheProjectAndTheFocusWithoutTherapyWords() {
        let items = [
            ProjectSynthesisItem(title: "Kickoff", link: "../../kickoff.md", kind: "Conversations", type: "meeting",
                                 date: Date(timeIntervalSince1970: 1_790_000_000),
                                 text: SessionAnalysisEngine.inserting("### Patterns\n\nOLD ANALYSIS", into: "# Kickoff\n\nThe buyer set the terms.", kind: .note)),
            ProjectSynthesisItem(title: "Numbers", link: "../../numbers.md", kind: "Data", type: "note", date: nil, text: "Revenue 10m."),
        ]
        let input = SessionAnalysisEngine.noteInput(note: SessionAnalysisSession(title: "Pricing", date: nil, text: "# Pricing\n\nWe should raise prices."),
                                                    scope: .project("Deal"), items: items, myDoc: "# Deal\n\nSell in Q2.", aiDoc: "# Deal · AI Doc\n\nA synthesis.",
                                                    focus: "  What am I avoiding?  ")
        XCTAssertTrue(input.contains("<note") && input.contains("We should raise prices."))
        XCTAssertTrue(input.contains("Scope: the rest of the project “Deal”") && input.contains("The buyer set the terms.") && input.contains("Revenue 10m."))
        XCTAssertTrue(input.range(of: "Revenue 10m.")!.lowerBound < input.range(of: "The buyer set the terms.")!.lowerBound, "undated first, then oldest")
        XCTAssertFalse(input.contains("OLD ANALYSIS"), "an analysis inside an item is never material")
        XCTAssertTrue(input.contains("<my-doc>") && input.contains("<ai-doc>"))
        XCTAssertTrue(input.hasSuffix("answer it within the structure: What am I avoiding?\n\nWrite the analysis of the note in <note> now."))
        let alone = SessionAnalysisEngine.noteInput(note: SessionAnalysisSession(title: "Pricing", date: nil, text: "# Pricing\n\nText."),
                                                    scope: .alone)
        XCTAssertTrue(alone.contains("No other material: analyze the note on its own."))
        XCTAssertTrue(alone.hasSuffix("\n\nWrite the analysis of the note in <note> now."), "no focus, no question")

        let system = SessionAnalysisEngine.system(.note, persona: AIPersona(text: "Read me plainly."))
        // Analyze takes the note apart (2026-11-17); putting the material together is Synthesize's.
        for subhead in ["### What it says", "### Patterns", "### Assumptions", "### Tensions", "### Gaps", "### For next time"] {
            XCTAssertTrue(system.contains(subhead), subhead)
        }
        XCTAssertFalse(system.contains("### Against the rest"), "the cross-note section moved out")
        XCTAssertFalse(system.contains("### The through-line"), "nor Synthesize's structure")
        XCTAssertFalse(system.lowercased().contains("session") || system.lowercased().contains("therapist"), "no therapy wording")
        XCTAssertTrue(system.contains("Read me plainly."))
    }

    // MARK: The pane (a temp library, a fake stream)

    private struct Fixture {
        let model: AppModel
        let stream: DraftTests.FakeStream
        let library: URL
        func read(_ path: String) -> String? { try? String(contentsOf: library.appendingPathComponent(path), encoding: .utf8) }
    }

    private let pricing = "Work/pricing.md"
    private let kickoff = "Work/kickoff.md"
    private let loose = "loose.md"
    private let session = "Granola/Therapy/2026-10-19 Session.md"

    /// An offscreen, never-shown window for an editor (`replace` needs its text view).
    private func host(_ scroll: NSScrollView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        addTeardownBlock { @MainActor in window.close() }
        return window
    }

    private func fixture(replies: [String]) async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-note-analysis-\(UUID().uuidString)")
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
        addTeardownBlock { @MainActor in model.libraryAI.noteAnalysis.reset() }
        await model.openLibrary(library, persist: false)
        for _ in 0..<600 where model.snapshot.sheets.count < notes.count || model.snapshot.projects.count < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        return Fixture(model: model, stream: stream, library: library)
    }

    func testAnalyzeStreamsThenAddToNoteWritesOneSectionAndKeepMakesAClaudeNote() async throws {
        let f = try await fixture(replies: [Self.reply, "### Patterns\n\nA second reading that replaces the first."])
        let model = f.model
        _ = host(model.editor.makeScrollView())
        _ = host(model.analysisEditor.makeScrollView())
        model.selectedSheet = pricing
        model.openClaudePane(.analysis)
        XCTAssertEqual(model.claudePaneMode, .analysis)
        XCTAssertTrue(model.draftPaneVisible)
        XCTAssertEqual(model.analysisProject?.name, "Deal")
        XCTAssertTrue(model.canAnalyzeNote)
        XCTAssertFalse(model.canAddAnalysisToNote)

        model.analyzeOpenNote(scope: .project, focus: "What am I avoiding?")
        await model.libraryAI.noteAnalysis.finish()
        let input = try XCTUnwrap(f.stream.sent.first?.first?.text)
        XCTAssertTrue(input.contains("We should raise prices") && input.contains("The buyer set the terms."), "the note and the project")
        XCTAssertTrue(input.contains("What am I avoiding?"))
        XCTAssertTrue(f.stream.systems.first?.contains("### Assumptions") ?? false)
        XCTAssertEqual(model.libraryAI.noteAnalysis.kind, .note)
        model.showAnalysisStream()
        XCTAssertEqual(model.analysisEditor.text, Self.reply)
        XCTAssertTrue(model.canAddAnalysisToNote)

        model.addAnalysisToNote()
        XCTAssertTrue(model.editor.text.hasSuffix("## Analysis (Claude)\n\n" + Self.reply + "\n"))
        XCTAssertEqual(f.read(pricing), model.editor.text, "saved")
        model.addAnalysisToNote()
        XCTAssertEqual(model.editor.text.components(separatedBy: "## Analysis (Claude)").count, 2, "Add to Note twice: one section")
        XCTAssertFalse(model.isClaudeWritten(pricing), "the note stays the owner's")

        model.analyzeOpenNote(scope: .note, focus: "")
        await model.libraryAI.noteAnalysis.finish()
        XCTAssertFalse(f.stream.sent[1].first?.text.contains("The buyer set the terms.") ?? true, "This note only")
        XCTAssertFalse(f.stream.sent[1].first?.text.contains("pricing question") ?? true, "the note's own analysis is not material")
        model.addAnalysisToNote()
        XCTAssertTrue(model.editor.text.contains("A second reading") && !model.editor.text.contains("pricing question"), "replaced in place")

        model.selectedSheet = kickoff
        XCTAssertFalse(model.canAddAnalysisToNote, "another note's analysis is not added here")
        model.showAnalysisStream()
        XCTAssertEqual(model.analysisEditor.text, "")
        model.selectedSheet = pricing
        XCTAssertTrue(model.canKeepAnalysis)
        model.keepAnalysisAsNote()
        let kept = try XCTUnwrap(model.openSheet?.path)
        XCTAssertTrue(kept.hasPrefix("Work/"), "beside its note: \(kept)")
        XCTAssertTrue(model.isClaudeWritten(kept))
        XCTAssertTrue(f.read(kept)?.hasPrefix("# Analysis · Pricing\n\n### Patterns") ?? false)
        XCTAssertNil(model.libraryAI.noteAnalysis.sourcePath, "kept, then forgotten")
        XCTAssertFalse(model.showsDraftPane)
    }

    /// A long reply in 200 pieces, as Claude streams one.
    static let longReply = (1...60).map { "### Part \($0)\n\nParagraph \($0) of a long analysis that keeps going for a while longer." }
        .joined(separator: "\n\n")

    /// The pane's `.onChange(of: analysis.text)`: each time the text changed, the editor follows.
    @MainActor private final class Follower {
        var shown = ""
        var updates = 0
        func follow(_ model: AppModel) {
            let text = model.libraryAI.noteAnalysis.text
            guard text != shown else { return }
            shown = text
            updates += 1
            model.showAnalysisStream()
        }
    }

    /// While the analysis streams, the reader keeps their place: a scroll down and a selection made
    /// mid-stream hold to the end, the editor loads once and then only grows, and the pane updates
    /// a few times a second rather than once per piece.
    func testTheStreamingAnalysisKeepsTheReadersPlaceAndSelection() async throws {
        let f = try await fixture(replies: [Self.longReply])
        f.stream.pieces = 200
        let model = f.model
        _ = host(model.editor.makeScrollView())
        _ = host(model.analysisEditor.makeScrollView())
        model.selectedSheet = pricing
        model.openClaudePane(.analysis)
        model.showAnalysisStream()
        let analysis = model.libraryAI.noteAnalysis
        let editor = model.analysisEditor
        let loads = editor.loads
        let follower = Follower()
        model.analyzeOpenNote(scope: .note, focus: "")
        for _ in 0..<1_000 where analysis.isWorking && (analysis.text as NSString).length < Self.longReply.count / 3 {
            follower.follow(model)
            try await Task.sleep(for: .milliseconds(2))
        }
        follower.follow(model)
        XCTAssertTrue(analysis.isWorking, "mid-stream")
        let tv = try XCTUnwrap(editor.textView)
        let scroll = try XCTUnwrap(tv.enclosingScrollView)
        tv.layoutManager?.ensureLayout(for: try XCTUnwrap(tv.textContainer))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 300))
        scroll.reflectScrolledClipView(scroll.contentView)
        let selection = NSRange(location: 40, length: 12)
        tv.setSelectedRange(selection)
        for _ in 0..<2_000 where analysis.isWorking {
            follower.follow(model)
            try await Task.sleep(for: .milliseconds(2))
        }
        await analysis.finish()
        follower.follow(model)
        XCTAssertFalse(analysis.isWorking)
        XCTAssertEqual(editor.text, Self.longReply, "the whole reply")
        XCTAssertEqual(scroll.contentView.bounds.minY, 300, accuracy: 1, "the reader's scroll position held")
        XCTAssertEqual(tv.selectedRange(), selection, "the reader's selection held")
        XCTAssertEqual(editor.loads - loads, 1, "one load, then only the new ends")
        XCTAssertLessThan(follower.updates, 60, "200 pieces reach the pane in a few batches a second")
        XCTAssertGreaterThan(follower.updates, 1)
    }

    /// The analysis sits in the pane like Write It Up's document: just under the controls (not
    /// under the note's 96 pt top), with no margin-note column, named for VoiceOver.
    func testTheAnalysisEditorIsLaidOutLikeTheDraftEditor() throws {
        let model = AppModel(lock: AppLock(enabled: false))
        let analysis = model.analysisEditor, draft = model.draftEditor
        XCTAssertEqual(analysis.topPadding, Theme.standard.draftPaneEditorPadTop)
        XCTAssertFalse(analysis.marginsVisible)
        XCTAssertEqual(analysis.accessibilityTitle, "Analysis")
        _ = host(analysis.makeScrollView())
        _ = host(draft.makeScrollView())
        analysis.load(Self.reply, editable: false)
        draft.load(Self.reply, editable: false)
        let shown = try XCTUnwrap(analysis.textView as? EditorTextView), drafted = try XCTUnwrap(draft.textView as? EditorTextView)
        XCTAssertEqual(Self.firstLineTop(analysis), Self.firstLineTop(draft), accuracy: 0.5, "the same top as the draft")
        XCTAssertEqual(Self.firstLineTop(analysis), Theme.standard.draftPaneEditorPadTop, accuracy: 0.5, "not the note's 96 pt")
        XCTAssertEqual(shown.textContainerOrigin.x, drafted.textContainerOrigin.x, accuracy: 0.5, "no margin-note column")
        XCTAssertEqual(shown.accessibilityLabel(), "Analysis")
    }

    /// The earlier analysis, dimmed while a new one starts, still reads at 4.5:1 on the pane, light
    /// and dark (it was 3.1:1 at 0.45 over an already ink colour).
    func testThePreviousAnalysisStaysReadable() {
        let t = Theme.standard
        func channel(_ c: UInt32, _ shift: UInt32) -> Double { Double((c >> shift) & 0xFF) / 255 }
        func luminance(_ r: Double, _ g: Double, _ b: Double) -> Double {
            func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
        }
        for (fg, bg) in [(t.textPrimary.light, t.mainBg.light), (t.textPrimary.dark, t.mainBg.dark)] {
            let a = t.previousResultOpacity
            let mixed = [16, 8, 0].map { a * channel(fg, UInt32($0)) + (1 - a) * channel(bg, UInt32($0)) }
            let l1 = luminance(mixed[0], mixed[1], mixed[2]), l2 = luminance(channel(bg, 16), channel(bg, 8), channel(bg, 0))
            XCTAssertGreaterThanOrEqual((max(l1, l2) + 0.05) / (min(l1, l2) + 0.05), 4.5)
        }
    }

    /// The waiting line says what Claude is reading, from the scope.
    func testTheWaitingLineSaysWhatClaudeReads() {
        XCTAssertEqual(AnalysisPane.waitingText(title: "Pricing", others: 2, project: "Deal"), "Reading “Pricing” with 2 notes from “Deal”…")
        XCTAssertEqual(AnalysisPane.waitingText(title: "Pricing", others: 1, project: "Deal"), "Reading “Pricing” with 1 note from “Deal”…")
        XCTAssertEqual(AnalysisPane.waitingText(title: "Pricing", others: 3), "Reading “Pricing” with all 3 notes…")
        XCTAssertEqual(AnalysisPane.waitingText(title: "Pricing"), "Reading “Pricing”…")
        XCTAssertEqual(AnalysisPane.waitingText(title: "Pricing", others: 0, project: "Deal"), "Reading “Pricing”…", "nothing else in the project")
    }

    /// A pane's result in a narrow and in a wide pane: its text starts at 16 pt in both, and its
    /// column is min(pane − 32, the note's measure), the spare width on the right (a half-window
    /// pane on a wide screen ran lines far past a note's).
    func testAPaneResultKeepsTheNotesLineLengthInAWidePane() throws {
        let t = Theme.standard
        for width in [CGFloat(420), 1_000] {
            let model = AppModel(lock: AppLock(enabled: false))
            for editor in [model.analysisEditor, model.draftEditor] {
                let scroll = editor.makeScrollView()
                scroll.scrollerStyle = .overlay
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 600), styleMask: [.borderless], backing: .buffered, defer: true)
                window.isReleasedWhenClosed = false
                scroll.frame = window.contentLayoutRect
                window.contentView = scroll
                addTeardownBlock { @MainActor in window.close() }
                editor.load(Self.reply, editable: false)
                let tv = try XCTUnwrap(editor.textView as? EditorTextView)
                tv.layoutSubtreeIfNeeded()
                let column = try XCTUnwrap(tv.textContainer).size.width
                XCTAssertEqual(tv.textContainerOrigin.x, t.space5, accuracy: 0.5, "width \(width): the shared left edge")
                XCTAssertEqual(column, min(tv.frame.width - 2 * t.space5, t.editorMeasure), accuracy: 1, "width \(width)")
                XCTAssertLessThanOrEqual(column, t.editorMeasure + 0.5, "never longer lines than a note's")
                let lm = try XCTUnwrap(tv.layoutManager)
                lm.ensureLayout(for: try XCTUnwrap(tv.textContainer))
                XCTAssertLessThanOrEqual(lm.usedRect(for: try XCTUnwrap(tv.textContainer)).maxX, column + 0.5, "the text stays in its column")
            }
        }
        XCTAssertEqual(EditorController.paneColumnSide(width: 420, pad: 16, measure: 520), 16, "narrow: fills between the gutters")
        XCTAssertEqual(EditorController.paneColumnSide(width: 1_000, pad: 16, measure: 520), 240, "wide: a 520 pt column")
        XCTAssertEqual(EditorController.paneColumnSide(width: 1_000, pad: 16, measure: .greatestFiniteMagnitude), 16, "Full line width fills the pane")
    }

    /// Analysis, Write It Up and Live: the result's text starts at the pane's `space5` gutter, the
    /// left edge of the controls above it and the footer below (it sat 24 pt further in, at the
    /// note's 40 pt column inset). A note editor keeps its column, in the same pane width.
    func testPaneResultsShareThePanesGutterAndANoteKeepsItsColumn() throws {
        let t = Theme.standard
        let model = AppModel(lock: AppLock(enabled: false))
        for editor in [model.analysisEditor, model.draftEditor] {
            XCTAssertEqual(editor.sidePadding, t.space5)
            _ = host(editor.makeScrollView())
            editor.load(Self.reply, editable: false)
            let tv = try XCTUnwrap(editor.textView as? EditorTextView)
            XCTAssertEqual(tv.textContainerOrigin.x, t.space5, accuracy: 0.5, "\(editor.accessibilityTitle)")
            XCTAssertEqual(try XCTUnwrap(tv.textContainer).size.width, min(tv.frame.width - 2 * t.space5, t.editorMeasure), accuracy: 1)
        }
        let note = model.editor
        XCTAssertNil(note.sidePadding, "a note editor never takes a pane's gutter")
        _ = host(note.makeScrollView())
        note.load(Self.reply, editable: true)
        let tv = try XCTUnwrap(note.textView as? EditorTextView)
        XCTAssertEqual(tv.textContainerOrigin.x, t.editorColumnInset(paneWidth: tv.frame.width), accuracy: 0.5)
        XCTAssertGreaterThan(tv.textContainerOrigin.x, t.space5)
    }

    /// Another note's analysis in flight: this note's page keeps Analyze (no bare Stop, no
    /// spinner), and Analyze analyzes the open note, stopping the other one.
    func testAnotherNotesAnalysisInFlightLeavesAnalyzeForTheOpenNote() async throws {
        let f = try await fixture(replies: [Self.longReply, Self.reply])
        f.stream.pieces = 200
        let model = f.model
        let analysis = model.libraryAI.noteAnalysis
        model.selectedSheet = pricing
        model.openClaudePane(.analysis)
        model.analyzeOpenNote(scope: .note, focus: "")
        XCTAssertTrue(analysis.isWorking)
        XCTAssertTrue(model.isAnalyzingOpenNote, "Stop and the spinner for the note's own analysis")
        XCTAssertFalse(model.canAnalyzeNote)
        for _ in 0..<500 where analysis.text.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertFalse(analysis.text.isEmpty, "streaming")

        model.selectedSheet = kickoff
        XCTAssertTrue(analysis.isWorking, "the other note's analysis runs on")
        XCTAssertFalse(model.isAnalyzingOpenNote, "no Stop or spinner for another note's analysis")
        XCTAssertTrue(model.canAnalyzeNote, "Analyze is there for the open note")
        model.analyzeOpenNote(scope: .note, focus: "")
        await analysis.finish()
        XCTAssertEqual(f.stream.sent.count, 2)
        XCTAssertEqual(analysis.sourcePath, kickoff, "the open note was analyzed")
        XCTAssertNotNil(analysis.analysis)
        XCTAssertFalse(analysis.text.contains("Part 60"), "the first note's analysis stopped")
        XCTAssertTrue(model.canAddAnalysisToNote)
    }

    /// No Claude key: Analyze says so in the home's words (not Library AI's) with the home's
    /// Settings link, and rendering the page reads no credentials (the provider is asked once, by Analyze).
    func testWithoutAKeyThePageSaysSoAndRenderingReadsNoCredentials() async throws {
        let f = try await fixture(replies: [])
        let model = f.model
        var asked = 0
        model.libraryAI.noteAnalysis.streamProvider = { asked += 1; return nil }
        model.selectedSheet = pricing
        model.openClaudePane(.analysis)
        model.analyzeOpenNote(scope: .note, focus: "")
        await model.libraryAI.noteAnalysis.finish()
        XCTAssertEqual(asked, 1)
        XCTAssertTrue(model.libraryAI.noteAnalysis.needsKey)
        XCTAssertNil(model.libraryAI.noteAnalysis.error, "not Library AI's “enable Library AI” message")
        XCTAssertFalse(model.isAnalyzingOpenNote)
        XCTAssertEqual(AnalysisPane.needsKeyMessage, "Add your Claude key in Settings.")
        let data = try XCTUnwrap(DraftTests.renderWindow(model, dark: false))
        print("snapshot: \(try EditorSnapshotTests.write(data, name: "analysis-pane-no-key").path)")
        XCTAssertEqual(asked, 1, "rendering the page asked for no credentials")

        f.model.libraryAI.noteAnalysis.streamProvider = { f.stream.analysis }
        f.stream.replies = [Self.reply]
        model.analyzeOpenNote(scope: .note, focus: "")
        await model.libraryAI.noteAnalysis.finish()
        XCTAssertFalse(model.libraryAI.noteAnalysis.needsKey, "a key added: the analysis runs")
        XCTAssertNotNil(model.libraryAI.noteAnalysis.analysis)
    }

    /// The window, hosted offscreen and kept open (the caller closes it).
    private func hostedWindow(_ model: AppModel) async throws -> NSWindow {
        let controller = NSHostingController(rootView: ContentView().environment(model).environment(\.theme, .standard)
            .environment(\.solidGlass, true).environment(\.lockAutoPrompt, false))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 1280, height: 800))
        try await Task.sleep(for: .milliseconds(500))
        return window
    }

    /// The scope is said once, by the picker, whose labels carry the counts; the All-notes count
    /// is worked out when the controls change, not for every streamed piece.
    func testThePickerCarriesTheCountsAndTheyAreNotRecountedPerPiece() async throws {
        let f = try await fixture(replies: [Self.longReply])
        f.stream.pieces = 200
        let model = f.model
        model.selectedSheet = pricing
        model.openClaudePane(.analysis)
        XCTAssertEqual(model.draftProjectLabel(try XCTUnwrap(model.analysisProject).folder), "“Deal” (2 notes)", "Project “Deal” (2 notes)")
        let window = try await hostedWindow(model)
        defer { window.close() }
        let before = model.analysisLibraryCountReads
        XCTAssertGreaterThan(before, 0, "the picker shows All notes (N)")
        model.analyzeOpenNote(scope: .note, focus: "")
        var shown = Set<Int>()
        var rendered = false
        for _ in 0..<1_000 where model.libraryAI.noteAnalysis.isWorking {
            try await Task.sleep(for: .milliseconds(10))
            shown.insert(model.analysisEditor.text.count)
            // Mid-stream, as the reader sees it (`analysis-pane-streaming.png`).
            if !rendered, model.analysisEditor.text.count > Self.longReply.count / 2, let frame = window.contentView?.superview,
               let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) {
                rendered = true
                frame.cacheDisplay(in: frame.bounds, to: rep)
                let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                print("snapshot: \(try EditorSnapshotTests.write(png, name: "analysis-pane-streaming").path)")
            }
        }
        XCTAssertTrue(rendered, "rendered mid-stream")
        await model.libraryAI.noteAnalysis.finish()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(model.analysisEditor.text, Self.longReply, "the result streamed into the hosted pane")
        XCTAssertGreaterThan(shown.count, 5, "it grew piece by piece on screen")
        XCTAssertLessThanOrEqual(model.analysisLibraryCountReads - before, 6, "the count follows the controls (started, finished), not the pieces")
    }

    /// Once finished the pane shows what Add to Note and Keep as Note write (the reply cleaned:
    /// no title, `##` made `###`), and Analyze again keeps the earlier result until the new one's
    /// first piece arrives; Stop before then leaves it as it was.
    func testThePaneShowsWhatIsKeptAndAnalyzeAgainWipesNothingEarly() async throws {
        let titled = "# Analysis of Pricing\n\n## What this note is about\n\nYou keep circling the number.\n\n## Open threads\n\nThe launch date."
        let f = try await fixture(replies: [titled, Self.reply, Self.reply])
        let model = f.model
        let analysis = model.libraryAI.noteAnalysis
        _ = host(model.analysisEditor.makeScrollView())
        model.selectedSheet = pricing
        model.openClaudePane(.analysis)
        model.analyzeOpenNote(scope: .note, focus: "")
        await analysis.finish()
        model.showAnalysisStream()
        let kept = try XCTUnwrap(analysis.analysis)
        XCTAssertEqual(kept, "You keep circling the number.\n\n### Open threads\n\nThe launch date.", "the title and the heading on top go; ## is ###")
        XCTAssertEqual(model.analysisEditor.text, kept, "the pane shows what is kept, not the raw reply")

        // Analyze again, then Stop before anything arrived: the earlier result stays.
        model.analyzeOpenNote(scope: .note, focus: "")
        XCTAssertTrue(analysis.isShowingPrevious)
        model.showAnalysisStream()
        XCTAssertEqual(model.analysisEditor.text, kept, "kept visible while the new one starts")
        analysis.cancel()
        model.showAnalysisStream()
        XCTAssertEqual(analysis.analysis, kept, "a misclick wipes nothing")
        XCTAssertEqual(model.analysisEditor.text, kept)

        // Analyze again for real: the new one replaces it from its first piece.
        f.stream.pieces = 20
        model.analyzeOpenNote(scope: .note, focus: "")
        XCTAssertEqual(analysis.text, titled, "still the earlier one before the first piece")
        for _ in 0..<500 where analysis.isShowingPrevious { try await Task.sleep(for: .milliseconds(2)) }
        model.showAnalysisStream()
        XCTAssertTrue(Self.reply.hasPrefix(model.analysisEditor.text), "the new analysis from its first piece")
        XCTAssertFalse(model.analysisEditor.text.contains("circling the number"))
        await analysis.finish()
        model.showAnalysisStream()
        XCTAssertEqual(model.analysisEditor.text, Self.reply)
        XCTAssertEqual(f.stream.sent.count, 2, "the run stopped before its material was gathered sent nothing")
    }

    /// A key pressed in the offscreen test window (in-process; nothing reaches the desktop).
    private func press(_ window: NSWindow, _ characters: String, keyCode: UInt16, command: Bool) -> Bool {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: command ? [.command] : [],
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                           isARepeat: false, keyCode: keyCode) else { return false }
        return window.performKeyEquivalent(with: event)
    }

    /// ⌘↩ runs Analyze whenever the page shows (not only from the focus field), Esc stops it, and
    /// neither takes the keys from the note's text while it has focus.
    func testCommandReturnAnalyzesAndEscapeStopsUnlessTheNoteHasFocus() async throws {
        let f = try await fixture(replies: [Self.longReply, Self.longReply])
        f.stream.pieces = 200
        let model = f.model
        model.selectedSheet = pricing
        model.openClaudePane(.analysis)
        let window = try await hostedWindow(model)
        defer { window.close() }
        window.makeFirstResponder(nil)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(model.noteEditorFocused)
        XCTAssertTrue(press(window, "\r", keyCode: 36, command: true), "⌘↩ with the focus nowhere in particular")
        XCTAssertTrue(model.isAnalyzingOpenNote, "Analyze ran")
        try await Task.sleep(for: .milliseconds(150))
        _ = press(window, "\u{1b}", keyCode: 53, command: false)
        XCTAssertFalse(model.libraryAI.noteAnalysis.isWorking, "Esc stopped it")

        let note = try XCTUnwrap(model.editor.textView)
        XCTAssertTrue(window.makeFirstResponder(note))
        XCTAssertTrue(model.noteEditorFocused)
        try await Task.sleep(for: .milliseconds(150))
        _ = press(window, "\r", keyCode: 36, command: true)
        XCTAssertFalse(model.libraryAI.noteAnalysis.isWorking, "⌘↩ in the note's text is the note's, not Analyze")
        window.makeFirstResponder(nil)
        XCTAssertFalse(model.noteEditorFocused)
    }

    /// Analyze shows Claude analyzing before any material is gathered (the input is built after,
    /// off the main thread); Stop meanwhile sends nothing.
    func testTheWorkingStateShowsBeforeTheMaterialIsGathered() async throws {
        let f = try await fixture(replies: [Self.reply, Self.reply])
        let model = f.model
        let analysis = model.libraryAI.noteAnalysis
        model.selectedSheet = loose
        model.openClaudePane(.analysis)
        model.analyzeOpenNote(scope: .library, focus: "")
        XCTAssertTrue(analysis.isWorking, "the spinner at once")
        XCTAssertTrue(model.isAnalyzingOpenNote)
        XCTAssertEqual(analysis.requests, 0, "the material comes after")
        XCTAssertTrue(f.stream.sent.isEmpty)
        await analysis.finish()
        XCTAssertEqual(analysis.requests, 1)
        let input = try XCTUnwrap(f.stream.sent.first?.first?.text)
        XCTAssertTrue(input.contains("Scope: the rest of your notes, newest first, 3 notes"), "the All-notes material, built off the main thread")
        XCTAssertNotNil(analysis.analysis)

        model.analyzeOpenNote(scope: .library, focus: "")
        analysis.cancel()
        await analysis.finish()
        XCTAssertEqual(analysis.requests, 1, "stopped while gathering: nothing sent")
        XCTAssertEqual(f.stream.sent.count, 1)
        XCTAssertFalse(analysis.isWorking)
        XCTAssertNotNil(analysis.analysis, "the earlier result stays")
    }

    /// The request's material is the same whatever the focus (so a second Analyze reads it from
    /// the cache); the focus and the instruction close it, uncached.
    func testTheMaterialIsTheSameForEveryFocusAndTheFocusClosesTheRequest() async throws {
        let f = try await fixture(replies: [Self.reply, Self.reply])
        let model = f.model
        model.selectedSheet = pricing
        model.openClaudePane(.analysis)
        model.analyzeOpenNote(scope: .project, focus: "What am I avoiding?")
        await model.libraryAI.noteAnalysis.finish()
        model.analyzeOpenNote(scope: .project, focus: "Where is the money?")
        await model.libraryAI.noteAnalysis.finish()
        XCTAssertEqual(f.stream.cached.count, 2)
        let (first, second) = (f.stream.cached[0], f.stream.cached[1])
        XCTAssertEqual(first.material, second.material, "the cached part does not change with the focus")
        XCTAssertEqual(first.system, second.system)
        XCTAssertTrue(first.material.contains("We should raise prices") && first.material.contains("The buyer set the terms."))
        XCTAssertFalse(first.material.contains("What am I avoiding?"))
        XCTAssertTrue(first.question.contains("What am I avoiding?") && first.question.hasSuffix("Write the analysis of the note in <note> now."))
        XCTAssertTrue(second.question.contains("Where is the money?"))
    }

    /// Where the first line sits below the pane's visible top: its used line box (TextKit lays a
    /// first paragraph's space above out of the text container's top, so a heading starts there too).
    static func firstLineTop(_ editor: EditorController) -> CGFloat {
        guard let tv = editor.textView, let lm = tv.layoutManager, let container = tv.textContainer,
              let clip = tv.enclosingScrollView?.contentView, editor.storage.length > 0 else { return .nan }
        lm.ensureLayout(for: container)
        return tv.textContainerOrigin.y - clip.bounds.minY + lm.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil).minY
    }

    /// The first line of a pane's result sits just under the controls whatever it is (`###`, `#`,
    /// a plain paragraph), while it streams and after the cleaned text replaces the stream, and
    /// also when its view was made at size zero and then sized by the pane (as `AnalysisResult`
    /// is): the room above grows before the frame, which used to leave it ~60 pt low.
    func testThePanesFirstLineSitsUnderTheControlsWhateverItIs() throws {
        let model = AppModel(lock: AppLock(enabled: false))
        let editor = model.analysisEditor
        XCTAssertTrue(editor.staysAtStart && model.draftEditor.staysAtStart)
        _ = host(editor.makeScrollView())
        let pad = Theme.standard.draftPaneEditorPadTop
        for (name, text) in [("###", "### What this note is about\n\nBody."), ("#", "# Analysis of Pricing\n\nBody."),
                             ("plain", "You keep circling the number.\n\nBody.")] {
            editor.load(text, editable: false)
            let top = Self.firstLineTop(editor)
            XCTAssertEqual(top, pad, accuracy: 2, "\(name): the first line just under the controls")
            print("first line \(name): \(top) pt below the pane's top")
        }

        // Streaming: the first piece is a heading, the text grows, then the cleaned text replaces it.
        let reply = "# Analysis of Pricing\n\n### What this note is about\n\nYou keep circling the number.\n\n## Open threads\n\nThe launch date."
        editor.load("", editable: false)
        var tops: [CGFloat] = []
        for end in stride(from: 3, through: (reply as NSString).length, by: 7) {
            editor.appendStreamed((reply as NSString).substring(to: end))
            tops.append(Self.firstLineTop(editor))
        }
        editor.appendStreamed(reply)
        editor.showStreamed(try SessionAnalysisEngine.finished(reply))
        XCTAssertTrue(tops.allSatisfy { abs($0 - pad) <= 2 }, "while it streams: \(tops)")
        XCTAssertEqual(Self.firstLineTop(editor), pad, accuracy: 2, "after the cleaned text replaced it, no jump")

        // A view made at size zero, then sized by the pane.
        do {
            let late = EditorController()
            late.topPadding = pad
            late.staysAtStart = true
            late.load("### What this note is about\n\nBody.\n\n" + String(repeating: "More text. ", count: 80), editable: false)
            let scroll = late.makeScrollView()
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = NSView(frame: window.contentLayoutRect)
            scroll.frame = .zero
            window.contentView?.addSubview(scroll)
            scroll.frame = NSRect(x: 0, y: 0, width: 700, height: 120)
            scroll.layoutSubtreeIfNeeded()
            scroll.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
            scroll.layoutSubtreeIfNeeded()
            let top = Self.firstLineTop(late)
            XCTAssertEqual(top, pad, accuracy: 2, "made at size zero, sized by the pane: still at the top")
            window.close()
        }
    }

    func testATherapySessionInThePaneGetsTheSessionSection() async throws {
        let f = try await fixture(replies: [SessionAnalysisTests.reply])
        _ = host(f.model.editor.makeScrollView())
        f.model.selectedSheet = session
        f.model.openClaudePane(.analysis)
        XCTAssertEqual(f.model.analysisProject?.name, "Therapy")
        f.model.analyzeOpenNote(scope: .project, focus: "")
        await f.model.libraryAI.noteAnalysis.finish()
        XCTAssertEqual(f.model.libraryAI.noteAnalysis.kind, .session)
        XCTAssertTrue(f.stream.systems.first?.contains("### Against earlier sessions") ?? false)
        f.model.addAnalysisToNote()
        let note = try XCTUnwrap(f.read(session))
        XCTAssertTrue(note.contains("I talked about work.\n\n## Session analysis (Claude)\n\n### What this session was about"), note)
        XCTAssertTrue(SessionAnalysisEngine.hasAnalysis(note), "exactly what the automatic run writes")
    }

    func testANoteInNoProjectIsReadAgainstAllNotesAndBothStatesRender() async throws {
        let f = try await fixture(replies: [Self.reply, Self.reply])
        let model = f.model
        model.markClaudeWritten(kickoff, true)
        model.selectedSheet = loose
        model.openClaudePane(.analysis)
        XCTAssertNil(model.analysisProject)
        XCTAssertTrue(model.canAnalyzeNote, "every note can be analyzed")
        XCTAssertEqual(model.analysisLibraryCount, 2, "pricing and the session: not the open note, not Claude's")
        let empty = try XCTUnwrap(DraftTests.renderWindow(model, dark: false))
        print("snapshot: \(try EditorSnapshotTests.write(empty, name: "analysis-pane-all-notes").path)")

        model.analyzeOpenNote(scope: .library, focus: "")
        await model.libraryAI.noteAnalysis.finish()
        let input = try XCTUnwrap(f.stream.sent.first?.first?.text)
        XCTAssertTrue(input.contains("Scope: the rest of your notes, newest first, 2 notes"))
        XCTAssertTrue(input.contains(#"link="Work/pricing.md""#) && input.contains("Opening: # Pricing"))
        XCTAssertFalse(input.contains("The buyer set the terms."), "a Claude-written note is not material")
        XCTAssertFalse(input.contains(#"link="loose.md""#), "nor the open note")
        XCTAssertNil(model.libraryAI.noteAnalysis.projectFolder)
        _ = host(model.editor.makeScrollView())
        model.addAnalysisToNote()
        XCTAssertTrue(f.read(loose)?.hasSuffix("## Analysis (Claude)\n\n" + Self.reply + "\n") ?? false)

        model.selectedSheet = pricing
        model.openClaudePane(.analysis)
        model.analyzeOpenNote(scope: .project, focus: "")
        await model.libraryAI.noteAnalysis.finish()
        for dark in [false, true] {
            let data = try XCTUnwrap(DraftTests.renderWindow(model, dark: dark))
            print("snapshot: \(try EditorSnapshotTests.write(data, name: "analysis-pane-project-\(dark ? "dark" : "light")").path)")
            // In the window, the result (opening with a `###`) rests just under the controls.
            XCTAssertEqual(Self.firstLineTop(model.analysisEditor), Theme.standard.draftPaneEditorPadTop, accuracy: 2, "the first line under the controls")
        }
        let wide = try XCTUnwrap(DraftTests.renderWindow(model, dark: false, size: NSSize(width: 2_400, height: 900)))
        print("snapshot: \(try EditorSnapshotTests.write(wide, name: "analysis-pane-project-wide-light").path)")
        let tv = try XCTUnwrap(model.analysisEditor.textView)
        print("analysis pane wide: pane \(tv.frame.width) pt, column \(tv.textContainer?.size.width ?? 0) pt at x \(tv.textContainerOrigin.x)")
        XCTAssertEqual(tv.textContainer?.size.width ?? 0, min(tv.frame.width - 2 * Theme.standard.space5, Theme.standard.editorMeasure), accuracy: 0.5)
        XCTAssertEqual(f.stream.sent.count, 2, "rendering sends nothing")
    }

    // MARK: All notes (pure)

    private func sheet(_ path: String, _ content: String, mtime: TimeInterval, trashed: Bool = false, available: Bool = true) -> SheetMeta {
        var meta = SheetMeta(path: trashed ? GroupID.trash + "/" + path : path, title: "", excerpt: "",
                             mtime: Date(timeIntervalSince1970: mtime), group: "", content: content)
        meta.contentAvailable = available
        return meta
    }

    func testTheAllNotesMaterialExcludesOrdersAndFallsBackToTheOpening() {
        let long = "# Journal\n\n" + String(repeating: "word ", count: 400)
        let analyzed = SessionAnalysisEngine.inserting("### Patterns\n\nCLAUDE TEXT", into: "# Analyzed\n\nMy own words.", kind: .note)
        let sheets = [
            sheet("open.md", "# Open\n\nThe note being analyzed.", mtime: 500),
            sheet("claude.md", "# Claude\n\nWritten by Claude.", mtime: 400),
            sheet("gone.md", "# Gone\n\nIn the Trash.", mtime: 450, trashed: true),
            sheet("cloud.md", "", mtime: 460, available: false),
            sheet("2026-10-01 Old.md", "# Old\n\nSummarized note.", mtime: 900),
            sheet("journal.md", long, mtime: 300),
            sheet("analyzed.md", analyzed, mtime: 200),
        ]
        let notes = SessionAnalysisEngine.libraryNotes(sheets, excluding: { ["open.md", "claude.md"].contains($0) }) { path in
            path == "journal.md" ? "A summary of the journal." : nil
        }
        XCTAssertEqual(notes.map(\.path), ["2026-10-01 Old.md", "journal.md", "analyzed.md"],
                       "newest first by date (a dated file name over its mtime); open, Claude's, trashed and downloading notes left out")
        XCTAssertEqual(notes[0].title, "2026-10-01 Old", "an untitled sheet is named by its file")
        XCTAssertEqual(notes[1].summary, "A summary of the journal.")
        XCTAssertEqual(notes[1].excerpt, "", "a summarized note sends no opening")
        XCTAssertNil(notes[2].summary)
        XCTAssertFalse(notes[2].excerpt.contains("CLAUDE TEXT"), "the opening never carries an analysis")
        XCTAssertTrue(notes[2].excerpt.contains("My own words."))

        let unsummarized = SessionAnalysisEngine.libraryNotes([sheet("journal.md", long, mtime: 1)], excluding: { _ in false }) { _ in nil }
        XCTAssertEqual(unsummarized[0].excerpt.count, SessionAnalysisEngine.maxExcerpt + 1, "600 characters and an ellipsis")
        XCTAssertTrue(unsummarized[0].excerpt.hasSuffix("…"))
        let block = SessionAnalysisEngine.libraryBlock(notes[1], number: 1)
        XCTAssertTrue(block.contains(#"<item n="1" title="journal" link="journal.md""#) && block.contains("Summary: A summary of the journal."))
    }

    func testTheAllNotesInputIsCappedAndTheOlderNotesAreDisclosed() {
        let notes = (1...400).map { n in
            SessionAnalysisEngine.LibraryNote(title: "Note \(n)", path: "n\(n).md", date: Date(timeIntervalSince1970: Double(10_000 - n)),
                                              summary: nil, excerpt: "MARK\(n)X " + String(repeating: "x", count: 590))
        }
        let input = SessionAnalysisEngine.noteInput(note: SessionAnalysisSession(title: "Open", date: nil, text: "# Open\n\nText."),
                                                    scope: .library, library: notes, focus: "Money?")
        XCTAssertLessThanOrEqual(input.count, SessionAnalysisEngine.maxTotal + 1_000)
        XCTAssertTrue(input.contains("400 notes") && input.contains("MARK1X"), "the newest are kept")
        XCTAssertFalse(input.contains("MARK400X"), "the oldest are left out first")
        let kept = (1...400).filter { input.contains("MARK\($0)X") }.count
        XCTAssertTrue(kept > 100 && (1...kept).allSatisfy { input.contains("MARK\($0)X") }, "a newest-first run with no gaps")
        XCTAssertTrue(input.contains("NOTE: \(400 - kept) older notes left out for length."), "the cut is disclosed with its count")
        XCTAssertTrue(input.hasSuffix("answer it within the structure: Money?\n\nWrite the analysis of the note in <note> now."))
        XCTAssertFalse(input.contains("<my-doc>") || input.contains("<ai-doc>"), "the project's docs belong to the project scope")
        let few = SessionAnalysisEngine.noteInput(note: SessionAnalysisSession(title: "Open", date: nil, text: "# Open"), scope: .library,
                                                  library: Array(notes.prefix(3)))
        XCTAssertFalse(few.contains("left out"))
    }
}
