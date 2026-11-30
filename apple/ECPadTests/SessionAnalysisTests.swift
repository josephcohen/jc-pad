import XCTest

/// Claude's therapy session analysis (`SessionAnalysisEngine`, `SessionAnalysisController`): the
/// `## Session analysis (Claude)` section (insert after the Summary, replace in place, remove, the
/// Summary ends at it), the request's material (the session, earlier sessions oldest first with
/// the two newest carrying their transcript, My Doc and AI Doc; clipped, the cut disclosed,
/// analyses never in it), the reply's checks, the arrival rule (a recent therapy session without
/// an analysis, once; never history, other projects or a note that has one), retries across
/// passes, the guarded write, the manual command, and the Granola folder sync end to end with the
/// mock API. Synthetic notes in temp libraries; a fake thinking model.
@MainActor
final class SessionAnalysisTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots = []
        super.tearDown()
    }
    static let note = """
    # Session

    November 2, 2026 · Dana

    ## Summary

    I talked about work again and the weekend with my brother.

    ## Transcript

    **Me:** I keep saying yes to everything.

    **Therapist:** What happens when you say no?

    **Full transcript**

    > **Full transcript**

    > **Me:** raw words nobody should read

    """

    static let analysis = """
    ### What this session was about

    You came back to “saying yes to everything” and what it costs you.
    """

    private func day(_ text: String) -> Date {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: text)!
    }

    // MARK: The section (pure)

    func testTheAnalysisGoesAfterTheSummaryAndBeforeTheTranscript() throws {
        let next = SessionAnalysisEngine.inserting(Self.analysis, into: Self.note)
        let summary = try XCTUnwrap(next.range(of: "## Summary"))
        let section = try XCTUnwrap(next.range(of: "## Session analysis (Claude)"))
        let transcript = try XCTUnwrap(next.range(of: "## Transcript"))
        XCTAssertTrue(summary.upperBound < section.lowerBound && section.upperBound < transcript.lowerBound)
        XCTAssertTrue(next.contains("my brother.\n\n## Session analysis (Claude)\n\n### What this session was about\n"),
                      "one blank line above the section: \(next)")
        XCTAssertTrue(next.contains("what it costs you.\n\n## Transcript\n"), "one blank line below it")
        XCTAssertTrue(SessionAnalysisEngine.hasAnalysis(next))
        XCTAssertFalse(SessionAnalysisEngine.hasAnalysis(Self.note))
        XCTAssertFalse(next.contains("<!--"), "standard Markdown only, no hidden markers")

        XCTAssertEqual(SessionAnalysisEngine.removing(from: next), Self.note, "removing gives back the note as it was")
        XCTAssertTrue(MeetingNoteDocument.hasSummary(next))
        XCTAssertEqual(MeetingNoteDocument.summaryText(in: next), "I talked about work again and the weekend with my brother.",
                       "the Summary ends at the analysis heading")
    }

    func testARerunReplacesTheSectionInPlace() {
        let first = SessionAnalysisEngine.inserting(Self.analysis, into: Self.note)
        let second = SessionAnalysisEngine.inserting("### Patterns\n\nA second, different reading of the session.", into: first)
        XCTAssertEqual(second.components(separatedBy: "## Session analysis (Claude)").count, 2, "one section, never two")
        XCTAssertFalse(second.contains("what it costs you"))
        XCTAssertTrue(second.contains("## Session analysis (Claude)\n\n### Patterns\n\nA second, different reading of the session.\n\n## Transcript\n"))
        XCTAssertEqual(SessionAnalysisEngine.removing(from: second), Self.note)
    }

    func testInsertionWithoutASummaryOrTranscriptFollowsFillingSummary() {
        let bare = "# Session\n\nNovember 2, 2026\n\n## Transcript\n\n**Me:** words.\n"
        XCTAssertTrue(SessionAnalysisEngine.inserting(Self.analysis, into: bare)
            .hasPrefix("# Session\n\nNovember 2, 2026\n\n## Session analysis (Claude)\n\n### What"))
        let foldOnly = "# Session\n\nSome notes.\n\n**Full transcript**\n\n> **Full transcript**\n\n> **Me:** raw\n"
        let withFold = SessionAnalysisEngine.inserting(Self.analysis, into: foldOnly)
        XCTAssertTrue(withFold.contains("costs you.\n\n**Full transcript**\n"), withFold)
        XCTAssertEqual(SessionAnalysisEngine.removing(from: withFold), foldOnly)
        let plain = "# Session\n\nJust text"
        XCTAssertEqual(SessionAnalysisEngine.inserting(Self.analysis, into: plain),
                       "# Session\n\nJust text\n\n## Session analysis (Claude)\n\n" + Self.analysis + "\n")
    }

    func testAMissingSummaryFilledLaterGoesAboveTheAnalysis() {
        let noSummary = "# Session\n\nNovember 2, 2026\n\n## Transcript\n\n**Me:** words.\n"
        let analyzed = SessionAnalysisEngine.inserting(Self.analysis, into: noSummary)
        XCTAssertFalse(MeetingNoteDocument.hasSummary(analyzed), "the analysis is never taken for a summary")
        let filled = MeetingNoteDocument.fillingSummary("My summary.", in: analyzed)
        let summary = filled.range(of: "## Summary")!, section = filled.range(of: "## Session analysis (Claude)")!
        XCTAssertTrue(summary.upperBound < section.lowerBound, filled)
    }

    func testAIMaterialDropsTheAnalysisAndTheFold() {
        let next = SessionAnalysisEngine.inserting(Self.analysis, into: Self.note)
        let material = AIMaterial.text(next)
        XCTAssertFalse(material.contains("costs you"))
        XCTAssertFalse(material.contains("raw words nobody should read"))
        XCTAssertTrue(material.contains("I keep saying yes to everything."))
        let whole = NSRange(location: 0, length: (next as NSString).length)
        let parts = AIMaterial.included(whole, of: next).map { (next as NSString).substring(with: $0) }.joined()
        XCTAssertFalse(parts.contains("costs you") || parts.contains("raw words"))
        XCTAssertTrue(parts.contains("my brother") && parts.contains("What happens when you say no?"))
    }

    func testInsightsAndPersonalOSNeverReadTheAnalysisAsTheOwnersWords() {
        let next = SessionAnalysisEngine.inserting(Self.analysis, into: Self.note)
        let sheet = SheetMeta(path: "Granola/Therapy/s.md", title: "Session", excerpt: "", mtime: .distantPast, group: "", content: next)
        let passages = AICorpus.chunks(from: [sheet])
        XCTAssertFalse(passages.contains { $0.text.contains("costs you") }, "Library AI (Insights) skips Claude's analysis")
        XCTAssertTrue(passages.contains { $0.text.contains("my brother") })
        for passage in passages {
            XCTAssertEqual((next as NSString).substring(with: NSRange(location: passage.location, length: passage.text.utf16.count)), passage.text,
                           "a passage is exactly the note's text at its location")
        }
        let activities = NoteActivities.passages(of: sheet.path, title: "Session", text: next)
        XCTAssertFalse(activities.contains { $0.text.contains("costs you") })
        XCTAssertEqual(NoteActivities.passages(of: sheet.path, title: "Session", text: Self.note).map(\.text), activities.map(\.text),
                       "adding the analysis changes no Personal OS passage")
    }

    // MARK: The request (pure)

    func testTheInputOrdersEarlierSessionsAndGivesTheNewestTwoTheirTranscript() {
        func session(_ date: String, _ words: String) -> SessionAnalysisSession {
            let text = SessionAnalysisEngine.inserting("### Patterns\n\nOLD ANALYSIS \(date) should never be sent.",
                into: "# Session \(date)\n\n## Summary\n\nSummary \(words).\n\n## Transcript\n\n**Me:** transcript \(words).\n\n**Full transcript**\n\n> **Full transcript**\n\n> **Me:** raw \(words)\n")
            return SessionAnalysisSession(title: "Session \(date)", date: day(date), text: text)
        }
        let earlier = [session("2026-10-26", "four"), session("2026-10-05", "one"), session("2026-10-19", "three"), session("2026-10-12", "two")]
        let input = SessionAnalysisEngine.input(session: SessionAnalysisSession(title: "Session", date: day("2026-11-02"), text: Self.note),
                                                earlier: earlier, myDoc: "# Therapy\n\nWhat I'm working on: boundaries.",
                                                aiDoc: "# Therapy · AI Doc\n\nAn AI synthesis.", today: day("2026-11-02"))
        XCTAssertTrue(input.hasPrefix("Today is 2026-11-02."))
        let positions = ["Summary one", "Summary two", "Summary three", "Summary four"].map { input.range(of: $0)!.lowerBound }
        XCTAssertEqual(positions, positions.sorted(), "earlier sessions oldest first")
        XCTAssertTrue(input.contains(#"<earlier-session n="1" title="Session 2026-10-05" date="2026-10-05">"#))
        XCTAssertFalse(input.contains("transcript one") || input.contains("transcript two"), "older sessions: Summary only")
        XCTAssertTrue(input.contains("transcript three") && input.contains("transcript four"), "the two newest carry their transcript")
        XCTAssertFalse(input.contains("OLD ANALYSIS"), "prior analyses are never material")
        XCTAssertFalse(input.contains("raw "), "folded transcripts are never material")
        let session = input.range(of: "<session")!.lowerBound, first = input.range(of: "<earlier-session")!.lowerBound
        let myDoc = input.range(of: "<my-doc>")!.lowerBound, aiDoc = input.range(of: "<ai-doc>")!.lowerBound
        XCTAssertTrue(session < first && first < myDoc && myDoc < aiDoc)
        XCTAssertTrue(input.contains("I keep saying yes to everything."), "the session carries its cleaned transcript")
        XCTAssertTrue(input.contains("never the owner's words"), "the AI Doc is framed as AI-written")
        XCTAssertFalse(input.contains("left out for length"))
    }

    func testTheInputIsClippedAndTheOldestSessionsAreLeftOutFirst() {
        let long = String(repeating: "word ", count: 12_000)
        let input = SessionAnalysisEngine.input(session: SessionAnalysisSession(title: "S", date: nil, text: "# S\n\n## Summary\n\n" + long),
                                                earlier: (1...20).map { SessionAnalysisSession(title: "E\($0)", date: Date(timeIntervalSince1970: Double($0) * 86_400),
                                                                                               text: "# E\($0)\n\n## Summary\n\nMARK\($0)X " + long) },
                                                myDoc: nil, aiDoc: nil)
        XCTAssertLessThanOrEqual(input.count, SessionAnalysisEngine.maxTotal + 1_000)
        XCTAssertTrue(input.contains(SessionAnalysisEngine.clipMarker))
        XCTAssertTrue(input.contains("MARK20X") && input.contains("MARK19X"), "the newest sessions are kept")
        XCTAssertFalse(input.contains("MARK1X"), "the oldest are left out first")
        XCTAssertTrue(input.contains("oldest earlier sessions were left out for length"), "the cut is disclosed")
        XCTAssertFalse(input.contains("<my-doc>") || input.contains("<ai-doc>"))
        let alone = SessionAnalysisEngine.input(session: SessionAnalysisSession(title: "S", date: nil, text: Self.note), earlier: [], myDoc: nil, aiDoc: nil)
        XCTAssertTrue(alone.contains("There are no earlier sessions."))
    }

    func testTheSystemPromptCarriesTheRulesAndThePersona() {
        let system = SessionAnalysisEngine.system(persona: AIPersona(text: "Read me as a skeptical friend."))
        XCTAssertTrue(system.hasPrefix(AIPrompts.safetyCore), "the safety core comes first")
        XCTAssertTrue(system.contains("### Against earlier sessions") && system.contains("### For next time"))
        XCTAssertTrue(system.contains("No diagnoses") && system.contains("no flattery"))
        XCTAssertTrue(system.contains("Read me as a skeptical friend."))
    }

    func testTheReplyIsCheckedAndKeptToOneSection() throws {
        XCTAssertThrowsError(try SessionAnalysisEngine.finished("Too short.")) { error in
            XCTAssertEqual(error as? LibraryAIError, .invalidResponse)
        }
        let reply = """
        ```markdown
        ## Session analysis (Claude)

        ### What this session was about

        You came back to the same question.

        ## Patterns

        A loop that recurs.

        ```swift
        # not a heading
        ```
        ```
        """
        let finished = try SessionAnalysisEngine.finished(reply)
        XCTAssertTrue(finished.hasPrefix("### What this session was about"), finished)
        XCTAssertTrue(finished.contains("\n### Patterns\n"), "an inner ## becomes a subhead so the section stays whole")
        XCTAssertTrue(finished.contains("# not a heading"), "code is left alone")
        let note = SessionAnalysisEngine.inserting(finished, into: Self.note)
        XCTAssertEqual(SessionAnalysisEngine.removing(from: note), Self.note)
    }

    // MARK: The controller (a temp library, a fake thinking model)

    nonisolated static let reply = """
    ### What this session was about

    You came back to “saying yes to everything” and what it costs you.

    ### Against earlier sessions

    On 2026-10-19 you named the same pull toward agreeing.
    """

    /// Records each request; answers `reply`, or throws `failure`, after `delay`.
    final class FakeModel {
        var requests: [(system: String, input: String)] = []
        var reply = SessionAnalysisTests.reply
        var failure: Error?
        var delay: Duration = .zero
        var duringRequest: (() -> Void)?
        var request: AIRequest {
            { [unowned self] system, input in
                self.requests.append((system, input))
                self.duringRequest?()
                if self.delay > .zero { try await Task.sleep(for: self.delay) }
                if let failure = self.failure { throw failure }
                return self.reply
            }
        }
    }

    private struct Fixture {
        let model: AppModel
        let fake: FakeModel
        let library: URL
        let support: URL
        var analysis: SessionAnalysisController { model.libraryAI.sessionAnalysis }
        func read(_ path: String) -> String? { try? String(contentsOf: library.appendingPathComponent(path), encoding: .utf8) }
    }

    private let therapy = "Projects/Therapy"
    private var today: String { ProjectSynthesisEngine.day(Date())! }
    private var newPath: String { "Granola/Therapy/\(today) Session.md" }
    private let earlierPath = "Granola/Therapy/2026-10-19 Session.md"
    private let oldPath = "Granola/Therapy/2025-01-06 Session.md"

    private func session(_ summary: String, analysis: String? = nil) -> String {
        let text = "# Session\n\nA day · Dana\n\n## Summary\n\n\(summary)\n\n## Transcript\n\n**Me:** \(summary) in my words.\n\n"
            + "**Full transcript**\n\n> **Full transcript**\n\n> **Me:** raw words nobody should read\n"
        return analysis.map { SessionAnalysisEngine.inserting($0, into: text) } ?? text
    }

    private func fixture(notes extra: [String: String] = [:], projects: [(name: String, entries: [String])]? = nil,
                         automatic: Bool = true) async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-session-analysis-\(UUID().uuidString)")
        roots.append(root)
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        var notes = [
            newPath: session("I talked about saying yes to everything"),
            earlierPath: session("I said I would practice saying no", analysis: "### Patterns\n\nOLD ANALYSIS that must never be sent."),
            oldPath: session("A session from long ago"),
            "Projects/Therapy/My Doc.md": "# Therapy\n\nWhat I am working on: boundaries at work.\n",
        ]
        notes.merge(extra) { _, new in new }
        for (path, text) in notes {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        for project in projects ?? [("Therapy", [newPath, earlierPath, oldPath])] {
            try ProjectPageTests.writeProject(library, name: project.name, entries: project.entries.map { ($0, .meetings) })
        }
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let suite = "ec-session-analysis-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let fake = FakeModel()
        let ai = LibraryAIController(requestProvider: { role in role == .thinking ? fake.request : nil },
                                     location: { _ in support.appendingPathComponent("ai/index.json") }, defaults: defaults,
                                     projectSynthesis: ProjectSynthesisController(automatic: false),
                                     projectKinds: ProjectKindController(delay: .seconds(60)),
                                     sessionAnalysis: SessionAnalysisController(automatic: automatic))
        ai.setPersona(AIPersona(text: "Read me as a candid friend."))
        let model = meetingAppModel(support: support, granola: GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("g.json")),
                                    libraryAI: ai)
        addTeardownBlock { @MainActor in ai.sessionAnalysis.cancel() }
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count >= notes.count - 1 && !model.snapshot.projects.isEmpty }
        return Fixture(model: model, fake: fake, library: library, support: support)
    }

    private func until(_ condition: () -> Bool, timeout: Int = 600, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<timeout {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    func testANewTherapySessionIsAnalyzedOnceIntoTheNote() async throws {
        let f = try await fixture()
        f.model.queueArrivedTherapySessions()
        await f.analysis.finishPending()
        XCTAssertEqual(f.fake.requests.count, 1, "one request: the recent session only, never the 2025 or 2026-10-19 ones")
        let request = try XCTUnwrap(f.fake.requests.first)
        XCTAssertTrue(request.system.contains("### Against earlier sessions") && request.system.contains("Read me as a candid friend."))
        XCTAssertTrue(request.input.contains("I talked about saying yes to everything in my words."), "the session with its transcript")
        XCTAssertTrue(request.input.contains("I said I would practice saying no"), "earlier sessions' summaries")
        XCTAssertTrue(request.input.contains(#"date="2026-10-19""#))
        XCTAssertTrue(request.input.contains("boundaries at work"), "My Doc")
        XCTAssertFalse(request.input.contains("OLD ANALYSIS"), "an earlier analysis is never material")
        XCTAssertFalse(request.input.contains("raw words nobody should read"), "nor a folded transcript")
        let first = request.input.range(of: "A session from long ago")!.lowerBound
        XCTAssertTrue(first < request.input.range(of: "I said I would practice saying no")!.lowerBound, "oldest first")

        let note = try XCTUnwrap(f.read(newPath))
        XCTAssertTrue(note.contains("## Session analysis (Claude)\n\n### What this session was about"))
        XCTAssertTrue(note.range(of: "## Session analysis")!.lowerBound < note.range(of: "## Transcript")!.lowerBound)
        XCTAssertTrue(note.contains("raw words nobody should read"), "the rest of the note is kept")
        XCTAssertTrue(f.analysis.isDone(newPath))
        XCTAssertNil(f.model.libraryAI.sessionAnalysis.statuses[newPath])
        XCTAssertFalse(f.model.isClaudeWritten(newPath), "the session note stays the owner's")
        XCTAssertTrue(f.model.snapshot.sheets.first { $0.path == newPath }?.content.contains("Session analysis (Claude)") == true,
                      "the snapshot has the written bytes at once")
        let items = f.model.projectSynthesisItems(therapy).compactMap(\.text).joined()
        XCTAssertTrue(items.contains("saying yes to everything") && !items.contains("what it costs you"),
                      "the AI Doc never reads the analysis as the owner's words")
        let saved = SessionAnalysisState.load(f.support.appendingPathComponent("ai/sessions.json"))
        XCTAssertNotNil(saved.done[newPath], "bookkeeping beside the Library AI index")
        XCTAssertTrue(saved.pending.isEmpty)

        f.model.queueArrivedTherapySessions()
        await f.analysis.finishPending()
        XCTAssertEqual(f.fake.requests.count, 1, "a second pass asks nothing")
    }

    func testOldOtherProjectsAndAnalyzedSessionsAreLeftAlone() async throws {
        let analyzed = "Granola/Therapy/\(today) Analyzed.md"
        let work = "Granola/Work/\(today) Standup.md"
        let f = try await fixture(notes: [analyzed: session("Already analyzed", analysis: "### Patterns\n\nThere already."),
                                          work: session("A work meeting today")],
                                  projects: [("Therapy", [oldPath, analyzed]), ("Work", [work])])
        f.model.queueArrivedTherapySessions()
        await f.analysis.finishPending()
        XCTAssertTrue(f.fake.requests.isEmpty, "history, a non-therapy project's meeting and an analyzed session: no request")
        XCTAssertFalse(f.read(oldPath)?.contains("Session analysis") ?? true)
        XCTAssertFalse(f.read(work)?.contains("Session analysis") ?? true)
        XCTAssertTrue(f.analysis.pending.isEmpty)
    }

    func testAProjectLinkedToATherapyFolderCountsWhateverItsName() async throws {
        let f = try await fixture(projects: [("Inner Work", [newPath])])
        let folder = "Projects/Inner Work"
        XCTAssertFalse(f.model.isTherapyProject(try XCTUnwrap(f.model.project(folder))), "not named Therapy, not linked")
        f.model.queueArrivedTherapySessions()
        await f.analysis.finishPending()
        XCTAssertEqual(f.fake.requests.count, 1, "a note under Granola/Therapy is a session in any project")
        try f.model.updateProjectFile(folder) { text, _ in
            try ProjectGranolaFolder.setting(ProjectGranolaFolder(folderID: "fol_t", name: "My Therapy", enabled: false), in: text)
        }
        XCTAssertTrue(f.model.isTherapyProject(try XCTUnwrap(f.model.project(folder))), "linked to a folder named like Therapy")
    }

    func testAFailureStaysPendingAndIsRetriedOnTheNextPass() async throws {
        let f = try await fixture()
        f.fake.failure = LibraryAIError.http(529)
        f.model.queueArrivedTherapySessions()
        await f.analysis.finishPending()
        XCTAssertEqual(f.fake.requests.count, 1)
        XCTAssertEqual(f.analysis.pending[newPath], 1, "one try counted")
        XCTAssertEqual(f.analysis.statuses[newPath], SessionAnalysisController.failedStatus)
        XCTAssertFalse(f.read(newPath)?.contains("Session analysis") ?? true)
        let saved = SessionAnalysisState.load(f.support.appendingPathComponent("ai/sessions.json"))
        XCTAssertEqual(saved.pending[newPath]?.attempts, 1, "pending survives a relaunch")
        XCTAssertEqual(saved.pending[newPath]?.project, therapy)

        // The open note's status line offers Try Again.
        f.model.selectedSheet = newPath
        XCTAssertEqual(f.model.meetingNoteStatus, SessionAnalysisController.failedStatus)
        XCTAssertTrue(f.model.canRetryMeetingNote)
        f.model.selectedSheet = nil

        f.fake.failure = nil
        f.model.queueArrivedTherapySessions()
        await f.analysis.finishPending()
        XCTAssertEqual(f.fake.requests.count, 2, "the next pass sends it again")
        XCTAssertTrue(f.read(newPath)?.contains("## Session analysis (Claude)") ?? false)
        XCTAssertTrue(f.analysis.pending.isEmpty)
        XCTAssertNil(f.analysis.statuses[newPath])
    }

    func testAutomaticTriesStopAfterTheLimit() async throws {
        let f = try await fixture()
        f.fake.failure = LibraryAIError.http(500)
        for _ in 0..<(SessionAnalysisController.maxAttempts + 2) {
            f.model.queueArrivedTherapySessions()
            await f.analysis.finishPending()
        }
        XCTAssertEqual(f.fake.requests.count, SessionAnalysisController.maxAttempts)
    }

    func testTheWriteIsRefusedWhenTheNoteChangedMeanwhile() async throws {
        let f = try await fixture()
        let url = f.library.appendingPathComponent(newPath)
        let edited = session("I talked about saying yes to everything") + "\nMy own afterthought, typed elsewhere.\n"
        f.fake.duringRequest = { try? Data(edited.utf8).write(to: url) }
        f.model.queueArrivedTherapySessions()
        await f.analysis.finishPending()
        XCTAssertEqual(f.fake.requests.count, 1)
        XCTAssertEqual(f.read(newPath), edited, "the owner's change is kept, the analysis not written over it")
        XCTAssertEqual(f.analysis.pending[newPath], 1)
        XCTAssertEqual(f.analysis.statuses[newPath], SessionAnalysisController.failedStatus)

        f.fake.duringRequest = nil
        f.model.queueArrivedTherapySessions()
        await f.analysis.finishPending()
        let note = try XCTUnwrap(f.read(newPath))
        XCTAssertTrue(note.contains("## Session analysis (Claude)") && note.contains("My own afterthought"), "the retry reads the new text")
    }

    func testTheMenuCommandAnalyzesAndReplaces() async throws {
        let f = try await fixture(automatic: false)
        f.model.queueArrivedTherapySessions()
        await f.analysis.finishPending()
        XCTAssertTrue(f.fake.requests.isEmpty, "no automatic runs where automatic is off (iPhone, iPad)")

        f.model.selectedSheet = earlierPath
        XCTAssertTrue(f.model.canAnalyzeSession)
        f.model.analyzeSession()
        await f.analysis.finishPending()
        XCTAssertEqual(f.fake.requests.count, 1)
        XCTAssertFalse(f.fake.requests[0].input.contains("I talked about saying yes"), "a later session is not an earlier one")
        f.fake.reply = "### Patterns\n\nA second reading, replacing the first one entirely."
        f.model.analyzeSession()
        await f.analysis.finishPending()
        let note = try XCTUnwrap(f.read(earlierPath))
        XCTAssertEqual(note.components(separatedBy: "## Session analysis (Claude)").count, 2, "one section")
        XCTAssertTrue(note.contains("A second reading") && !note.contains("OLD ANALYSIS"))
        XCTAssertEqual(f.model.editor.text, note, "the open note shows the new section")

        f.model.selectedSheet = "Projects/Therapy/My Doc.md"
        XCTAssertFalse(f.model.canAnalyzeSession, "only therapy sessions")
    }

    // MARK: The Granola folder sync, end to end (mock API)

    private func granolaClient() -> GranolaClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockGranolaProtocol.self]
        var client = GranolaClient(apiKey: "synthetic-key", session: URLSession(configuration: configuration))
        client.maxRetries = 0
        return client
    }

    private func serveTherapy(_ notes: [(id: String, created: String)]) {
        MockGranolaProtocol.reset { request in
            let path = request.url!.path
            if path == "/v1/folders" { return .init(json: #"{"folders":[{"id":"fol_therapy","name":"Therapy"}],"hasMore":false}"#) }
            if path == "/v1/notes" {
                let listed = notes.map { ["id": $0.id, "title": "Session \($0.id)", "created_at": $0.created] }
                return .init(json: String(decoding: try! JSONSerialization.data(withJSONObject: ["notes": listed, "hasMore": false]), as: UTF8.self))
            }
            for note in notes where path == "/v1/notes/" + note.id {
                return .init(json: String(decoding: try! JSONSerialization.data(withJSONObject: [
                    "id": note.id, "title": "Session \(note.id)", "created_at": note.created,
                    "folder_membership": [["id": "fol_therapy", "name": "Therapy"]],
                    "summary_markdown": "I talked about my week (\(note.id))."
                ]), as: UTF8.self))
            }
            if path.hasSuffix("/transcript") { return .init(json: #"{"transcript":[],"hasMore":false}"#) }
            return .init(status: 404, json: "{}")
        }
    }

    func testAFolderSyncAnalyzesTodaysTherapyNoteOnce() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-session-sync-\(UUID().uuidString)")
        roots.append(root)
        let support = root.appendingPathComponent("support")
        let folder = "Projects/Sessions"
        try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        try Data(ProjectFile.initial(name: "Sessions").utf8).write(to: root.appendingPathComponent(folder + "/project.md"))
        try GranolaLedger().save(to: support.appendingPathComponent("granola.json"))
        let iso = ISO8601DateFormatter()
        serveTherapy([("not_new00000000000", iso.string(from: Date())), ("not_old00000000000", "2025-03-03T10:00:00Z")])
        let api = granolaClient()
        let granola = GranolaController(clientProvider: { api }, ledgerURL: support.appendingPathComponent("granola.json"))
        let fake = FakeModel()
        let ai = LibraryAIController(requestProvider: { role in role == .thinking ? fake.request : nil },
                                     location: { _ in support.appendingPathComponent("ai/index.json") },
                                     projectSynthesis: ProjectSynthesisController(automatic: false),
                                     projectKinds: ProjectKindController(delay: .seconds(60)),
                                     sessionAnalysis: SessionAnalysisController(automatic: true))
        let model = meetingAppModel(support: support, granola: granola, libraryAI: ai)
        addTeardownBlock { @MainActor in model.projectGranolaFolders.cancelAll(); ai.sessionAnalysis.cancel() }
        await model.openLibrary(root, persist: false)
        await model.refresh()

        await model.linkProjectToGranolaFolder(folder, source: GranolaFolder(id: "fol_therapy", name: "Therapy"))?.value
        await ai.sessionAnalysis.finishPending()
        let project = try XCTUnwrap(model.project(folder))
        XCTAssertEqual(project.entries.count, 2, "both meetings are listed")
        let new = try XCTUnwrap(project.entries.first { $0.target.contains(ProjectSynthesisEngine.day(Date())!) }?.target)
        let old = try XCTUnwrap(project.entries.first { $0.target.contains("2025-03-03") }?.target)
        XCTAssertTrue(new.hasPrefix(TherapySeparation.folder + "/"), new)
        XCTAssertEqual(fake.requests.count, 1, "today's session only: linking never analyzes history")
        XCTAssertTrue(fake.requests.first?.input.contains("I talked about my week (not_new00000000000).") ?? false)
        let note = try String(contentsOf: root.appendingPathComponent(new), encoding: .utf8)
        XCTAssertTrue(note.contains("## Summary\n\nI talked about my week (not_new00000000000).\n\n## Session analysis (Claude)\n\n### What this session was about"), note)
        XCTAssertFalse(try String(contentsOf: root.appendingPathComponent(old), encoding: .utf8).contains("Session analysis"))

        for task in model.syncProjectGranolaFolders(force: true) { await task.value }
        await ai.sessionAnalysis.finishPending()
        XCTAssertEqual(fake.requests.count, 1, "a second pass sends nothing")
    }
}
