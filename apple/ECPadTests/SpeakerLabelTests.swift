import AppKit
import OSLog
import SwiftUI
import XCTest

/// Label Speakers (2026-11-24), the action: the menu, the sheet's session and Apply through the
/// model with a fake diarizer and transcriber and a fake Claude (one undo step, rewriting from the
/// labels, a failed rewrite still labelling, a changed note left alone, failures and stops), and
/// the sheet's steps rendered offscreen. Synthetic words and recordings only.
@MainActor
final class SpeakerLabelTests: XCTestCase {
    private var root: URL!
    private var window: NSWindow?

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-speakers-\(UUID().uuidString)")
    }

    override func tearDown() {
        window?.close()
        window = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    // MARK: Fixtures

    static let session = SpeakerLabelFixture.lines
    static let tidied = SpeakerLabelFixture.tidied
    static func memoNote(title: String = "Hard week, poor sleep") -> String { SpeakerLabelFixture.memoNote(title: title) }
    static var labelled: [GranolaTranscriptEntry] { SpeakerLabelFixture.labelled }
    static func conversation(_ lines: [(String, String, Double, Double)]) -> (runs: [TimedRun], segments: [SpeakerSegment]) {
        SpeakerLabelFixture.conversation(lines)
    }

    // MARK: The menu

    /// Label Speakers… is the last item of Format Voice Note's submenu and only while a recording
    /// can be the memo's; the “…” menu's own entries are as many as before on the Mac and iOS.
    func testLabelSpeakersSitsInsideTheFormatSubmenu() {
        XCTAssertEqual(NoteMenuPolicy.voiceItems(labelSpeakers: false).map(\.title), ["Summary", "Therapy Notes", "Journal Entry", "Tidied Words"])
        XCTAssertEqual(NoteMenuPolicy.voiceItems(labelSpeakers: true).map(\.title),
                       ["Summary", "Therapy Notes", "Journal Entry", "Tidied Words", "Label Speakers…"])
        XCTAssertEqual(NoteMenuPolicy.actions(rowExtras: false, mac: true, voiceFormat: true).count, 9)
        XCTAssertEqual(NoteMenuPolicy.actions(rowExtras: false, mac: false, beside: false, voiceFormat: true).count, 9)
        XCTAssertEqual(NoteMenuPolicy.actions(rowExtras: false, mac: true, voiceFormat: true).first?.title, "Format Voice Note")
        XCTAssertFalse(NoteMenuPolicy.actions(rowExtras: true, mac: true, voiceFormat: true).contains { $0.action == .formatVoice })
    }

    // MARK: The sheet and Apply, through the model

    typealias FakeDiarizer = SpeakerLabelFixture.FakeDiarizer
    typealias FakeTranscriber = SpeakerLabelFixture.FakeTranscriber

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    private var library: URL { root.appendingPathComponent("library") }
    private var memos: URL { root.appendingPathComponent("memos") }
    private var voiceprints: URL { root.appendingPathComponent("voiceprint") }

    private func read(_ path: String) throws -> String {
        try String(contentsOf: library.appendingPathComponent(path), encoding: .utf8)
    }

    /// A temp library holding `note` at `session.md` (created two minutes after a 48-minute recording
    /// this device keeps ended), optionally in a project named Therapy; the note open in an editor.
    private func makeModel(_ cleaner: VoiceDestinationTests.FakeCleaner, note: String? = nil, therapy: Bool = false,
                           engine: SpeakerLabelEngine? = nil) async throws -> AppModel {
        let note = note ?? Self.memoNote()
        let support = root.appendingPathComponent("support")
        let notes = ["session.md": note, "garden.md": "# Garden\n\nTomatoes.\n"]
        for (path, text) in notes {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let start = Date().addingTimeInterval(-3 * 3600)
        let end = start.addingTimeInterval(48 * 60)
        try FileManager.default.createDirectory(at: memos, withIntermediateDirectories: true)
        let recording = memos.appendingPathComponent(VoiceMemoStore.fileName(for: start))
        try Data().write(to: recording)
        try FileManager.default.setAttributes([.modificationDate: end], ofItemAtPath: recording.path)
        try FileManager.default.setAttributes([.creationDate: end.addingTimeInterval(120)], ofItemAtPath: library.appendingPathComponent("session.md").path)
        if therapy { try ProjectPageTests.writeProject(library, name: "Therapy", entries: [("session.md", .notes)]) }
        let suite = "ec-speakers-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let ai = LibraryAIController(requestProvider: { role in role == .reading ? cleaner.request : nil },
                                     location: { _ in support.appendingPathComponent("index.json") }, defaults: defaults)
        let voice = VoiceMemoController(recorder: NeverRecorder(), transcriber: NeverTranscriber(), directory: { nil }, defaults: defaults)
        let model = AppModel(lock: AppLock(enabled: false), granola: GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("g.json")),
                             voice: voice, connectionURL: { _ in support.appendingPathComponent("c.json") }, libraryAI: ai,
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in ai.cancel() }
        let memos = self.memos, voiceprints = self.voiceprints
        model.voiceRecordingsDirectory = { memos }
        // Never the real Application Support: the test host is not sandboxed.
        model.voiceprintDirectory = { voiceprints }
        let conversation = Self.conversation(Self.session)
        model.speakerLabelEngine = engine ?? SpeakerLabelEngine(diarizer: FakeDiarizer(segments: conversation.segments),
                                                                transcriber: FakeTranscriber(runs: conversation.runs))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroll = model.editor.makeScrollView()
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        self.window = window
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count == notes.count }
        model.selectedSheet = "session.md"
        try await until { model.openSheet?.path == "session.md" && model.editor.text == note }
        return model
    }

    @MainActor final class NeverRecorder: VoiceRecording {
        func start(to url: URL, events: VoiceRecordingEvents) async throws { throw VoiceMemoError.microphoneDenied }
        func pause() {}
        func resume() throws {}
        func stop() async -> String? { nil }
    }

    struct NeverTranscriber: VoiceTranscribing {
        func transcribe(_ url: URL) async throws -> String { "" }
    }

    /// Opens the sheet, runs the passes and picks voice `me` (its id).
    private func review(_ model: AppModel, me: String = "A") async throws -> SpeakerLabelSession {
        XCTAssertTrue(model.canLabelSpeakers)
        model.openLabelSpeakers()
        let session = try XCTUnwrap(model.speakerLabels)
        XCTAssertTrue(session.isCertain, "the recording that ended just before the note was created")
        XCTAssertEqual(session.speakers, .two)
        model.labelSpeakers(session)
        try await until { session.stage == .review }
        XCTAssertFalse(session.canApply, "Apply waits for his pick")
        session.me = me
        return session
    }

    private func route(_ cleaner: VoiceDestinationTests.FakeCleaner, summary: Bool = true) {
        cleaner.respond = { system, input in
            if system == VoiceNoteEngine.titleSystem { return #"{"title":"Sleep and work"}"# }
            return summary ? VoiceFormatTests.summaryReply(system: system, input: input) : nil
        }
    }

    /// Leave the text as it is: only the fold changes, one undo step back to the exact original,
    /// saved; “Labeled 2 speakers.”
    func testApplyWithoutRewritingLabelsTheFoldAsOneUndoStep() async throws {
        let cleaner = VoiceDestinationTests.FakeCleaner()
        let model = try await makeModel(cleaner)
        let original = model.editor.text
        let session = try await review(model)
        XCTAssertEqual(session.voices.map(\.id), ["A", "B"])
        XCTAssertFalse(session.wordsDiffer, "the same words as the note's transcript")
        session.rewrite = .leave
        model.applySpeakerLabels(session)
        try await until { model.speakerLabels == nil }
        XCTAssertEqual(model.addToNotice, "Labeled 2 speakers.")
        let expected = VoiceNoteEngine.note(title: "Hard week, poor sleep",
                                            body: VoiceNoteEngine.body(words: Self.tidied, entries: Self.labelled.map {
                                                GranolaTranscriptEntry(text: $0.text, speaker: $0.speaker == "Me" ? "Me" : "Them") }))
        XCTAssertEqual(model.editor.text, expected, "Them: not a therapy project")
        XCTAssertEqual(try read("session.md"), expected, "saved")
        XCTAssertTrue(cleaner.requests.isEmpty, "no Claude request")
        let undo = try XCTUnwrap(model.editor.textView?.undoManager)
        XCTAssertEqual(undo.undoActionName, "Label Speakers")
        undo.undo()
        XCTAssertEqual(model.editor.text, original, "one step back, exactly")
        XCTAssertTrue(model.canLabelSpeakers, "offered again")
    }

    /// In a therapy project the other voice is the Therapist and Therapy Notes is preselected; the
    /// body is rewritten from the labelled transcript with the single-microphone instruction off.
    func testApplyRewritesTheNoteFromTheLabelledTranscript() async throws {
        let cleaner = VoiceDestinationTests.FakeCleaner()
        route(cleaner)
        let model = try await makeModel(cleaner, therapy: true)
        let session = try await review(model)
        XCTAssertEqual(session.rewrite, .format(.therapy), "a therapy project preselects Therapy Notes")
        model.applySpeakerLabels(session)
        try await until { model.speakerLabels == nil }
        XCTAssertEqual(model.addToNotice, "Labeled 2 speakers and rewrote the note as Therapy Notes.")
        let summaries = cleaner.requests.filter { $0.system != VoiceNoteEngine.titleSystem }
        XCTAssertEqual(summaries.count, 1)
        let request = try XCTUnwrap(summaries.first)
        XCTAssertFalse(request.system.contains(TranscriptSummaryEngine.singleMicrophoneRules(.therapy)), "labels mean something now")
        let chunks = try JSONDecoder().decode([AIChunk].self, from: Data(request.input.utf8))
        XCTAssertEqual(chunks.map(\.text).joined(separator: "\n\n"), TherapyNotesCollection.transcriptParagraphs(Self.labelled))
        XCTAssertTrue(cleaner.requests.allSatisfy { $0.system != VoiceNoteEngine.titleSystem }, "no title asked: the title is not a fallback")
        let text = model.editor.text
        XCTAssertTrue(text.hasPrefix("# Hard week, poor sleep\n\n"))
        XCTAssertTrue(text.hasSuffix(TranscriptFold.block(Self.labelled)! + "\n"), "the labelled fold")
        let memo = try XCTUnwrap(VoiceNoteEngine.memo(in: text))
        XCTAssertEqual(memo.entries, Self.labelled)
        XCTAssertFalse((text as NSString).substring(with: memo.body).contains(Self.tidied), "the body rewritten")
        XCTAssertEqual(model.editor.textView?.undoManager?.undoActionName, "Label Speakers")
    }

    /// The format fails (Claude unavailable): the labels still go in, and the notice says so.
    func testAFailedRewriteStillLabels() async throws {
        let cleaner = VoiceDestinationTests.FakeCleaner()
        route(cleaner, summary: false)
        let model = try await makeModel(cleaner, therapy: true)
        let original = model.editor.text
        let session = try await review(model, me: "B")
        model.applySpeakerLabels(session)
        try await until { model.speakerLabels == nil }
        XCTAssertEqual(model.addToNotice, "Labeled 2 speakers. Couldn't rewrite the note, so its text is as it was.")
        let memo = try XCTUnwrap(VoiceNoteEngine.memo(in: model.editor.text))
        XCTAssertEqual(memo.turns.first?.speaker, "Therapist", "he picked the second voice")
        XCTAssertEqual(memo.turns[1].speaker, "Me")
        let source = model.editor.text as NSString, before = original as NSString
        XCTAssertEqual(source.substring(with: memo.body), before.substring(with: try XCTUnwrap(VoiceNoteEngine.memo(in: original)).body))
    }

    /// He types in the memo while Claude works: nothing is written.
    func testNothingIsWrittenWhenTheNoteChanged() async throws {
        let cleaner = VoiceDestinationTests.FakeCleaner()
        let model = try await makeModel(cleaner)
        let session = try await review(model)
        let memo = try XCTUnwrap(model.openNoteVoiceMemo)
        let at = memo.body.location + 1
        cleaner.respond = { [weak model] system, input in
            model?.editor.replace(NSRange(location: at, length: 0), with: "so ", selecting: NSRange(location: at + 3, length: 0))
            return VoiceFormatTests.summaryReply(system: system, input: input) ?? #"{"title":"T"}"#
        }
        let typed = (model.editor.text as NSString).replacingCharacters(in: NSRange(location: at, length: 0), with: "so ")
        session.rewrite = .format(.summary)
        model.applySpeakerLabels(session)
        try await until { model.speakerLabels == nil }
        XCTAssertEqual(model.addToNotice, "The note changed, so the speakers were not labeled.")
        XCTAssertEqual(model.editor.text, typed, "only his typing")
    }

    /// A failure in a pass, one voice only (a result: Back runs it again), Cancel and leaving the
    /// app: the sheet says so and the note is untouched.
    func testFailuresAndStopsWriteNothing() async throws {
        let cleaner = VoiceDestinationTests.FakeCleaner()
        let conversation = Self.conversation(Self.session)
        let failing = SpeakerLabelEngine(diarizer: FakeDiarizer(segments: [], failure: 7), transcriber: FakeTranscriber(runs: conversation.runs))
        let model = try await makeModel(cleaner, engine: failing)
        let original = model.editor.text
        model.openLabelSpeakers()
        var session = try XCTUnwrap(model.speakerLabels)
        model.labelSpeakers(session)
        try await until { if case .failed = session.stage { true } else { false } }
        XCTAssertEqual(session.stage, .failed("Couldn't label the speakers (error 7). Try again; if it keeps failing, restart EC Pad."))
        model.closeLabelSpeakers()

        model.speakerLabelEngine = SpeakerLabelEngine(diarizer: FakeDiarizer(segments: [SpeakerSegment(speaker: "A", start: 0, end: 20)]),
                                                      transcriber: FakeTranscriber(runs: conversation.runs))
        model.openLabelSpeakers()
        session = try XCTUnwrap(model.speakerLabels)
        model.labelSpeakers(session)
        try await until { session.isOneVoice }
        XCTAssertEqual(session.stage, .oneVoice(isYou: false), "a result, not an error")
        session.goBackKeepingVoicesApart()
        XCTAssertEqual(session.stage, .choose, "Back: the first step")
        XCTAssertTrue(session.canLabel, "the recording still chosen")
        XCTAssertTrue(session.keepVoicesApart)
        session.speakers = .three
        model.labelSpeakers(session)
        try await until { session.isOneVoice }
        XCTAssertEqual(session.stage, .oneVoice(isYou: false), "the diarizer itself found one voice")
        model.closeLabelSpeakers()

        model.openLabelSpeakers()
        session = try XCTUnwrap(model.speakerLabels)
        model.labelSpeakers(session)
        XCTAssertTrue(session.isWorking)
        session.stopForBackground()
        XCTAssertEqual(session.stage, .failed("Labelling stopped because EC Pad left the screen. Keep EC Pad open until it finishes, then try again."))
        model.closeLabelSpeakers()
        XCTAssertNil(model.speakerLabels)
        XCTAssertEqual(model.editor.text, original)
    }

    /// Not offered without a kept recording that can be the memo's.
    func testNotOfferedWithoutARecording() async throws {
        let cleaner = VoiceDestinationTests.FakeCleaner()
        let model = try await makeModel(cleaner)
        XCTAssertTrue(model.canLabelSpeakers)
        let empty = root.appendingPathComponent("none")
        model.voiceRecordingsDirectory = { empty }
        model.keptRecordingsCache = nil
        XCTAssertFalse(model.canLabelSpeakers)
        XCTAssertTrue(model.canFormatVoiceNote, "Format Voice Note itself stays")
        model.openLabelSpeakers()
        XCTAssertNil(model.speakerLabels)
    }

    // MARK: His voice (2026-11-25)

    private let voiceA = SpeakerLabelFixture.voiceA, voiceB = SpeakerLabelFixture.voiceB, voiceAAgain = SpeakerLabelFixture.voiceAAgain
    private var voices: [String: [Float]] { ["A": voiceA, "B": voiceB] }

    /// His voice alone, as stored (`people`: named voices too).
    private func storedPrint(_ vector: [Float], count: Int = 1, version: String = SpeakerLabelFixture.FakeDiarizer.version,
                             people: [(String, [Float])] = []) -> RememberedVoices {
        SpeakerLabelFixture.remembered(me: vector, count: count, people: people, version: version)
    }

    /// Opens the sheet and runs the passes without picking anyone.
    private func found(_ model: AppModel, before: (SpeakerLabelSession) -> Void = { _ in }) async throws -> SpeakerLabelSession {
        model.openLabelSpeakers()
        let session = try XCTUnwrap(model.speakerLabels)
        before(session)
        model.labelSpeakers(session)
        try await until { session.stage == .review }
        return session
    }

    private func label(_ model: AppModel, _ session: SpeakerLabelSession) async throws {
        session.rewrite = .leave
        model.applySpeakerLabels(session)
        try await until { model.speakerLabels == nil }
    }

    /// Nothing remembered yet: nothing is recognized; Label with the toggle on (its default) stores
    /// his picked voice, only his (the other voice is unnamed), and Settings learns there is one.
    func testLabelRemembersHisVoiceWithTheToggleOn() async throws {
        let model = try await makeModel(VoiceDestinationTests.FakeCleaner(), engine: SpeakerLabelFixture.engine(voices: voices))
        let store = try XCTUnwrap(model.voiceprintStore)
        XCTAssertEqual(store.url.deletingLastPathComponent().path, voiceprints.path)
        let session = try await found(model)
        XCTAssertTrue(session.rememberVoice, "on by default")
        XCTAssertNil(session.recognized)
        XCTAssertNil(session.me, "nothing preselected without a print")
        XCTAssertFalse(store.exists, "nothing stored before Label")
        XCTAssertEqual(session.labelProblem, "Choose which voice is you.")
        session.me = "A"
        try await label(model, session)
        XCTAssertEqual(model.addToNotice, "Labeled 2 speakers.")
        let set = try XCTUnwrap(store.load())
        XCTAssertEqual(set.version, SpeakerLabelFixture.FakeDiarizer.version)
        XCTAssertEqual(set.voices.count, 1, "the unnamed voice is never stored")
        let saved = try XCTUnwrap(set.me)
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved.vector, VoiceprintMath.normalized(voiceA), "his voice")
        XCTAssertLessThan(VoiceprintMath.cosine(saved.vector, voiceB), 0.5, "never the other speaker's")
        XCTAssertEqual(model.rememberedVoices.map(\.title), ["You"])
    }

    /// Off: nothing is compared, nothing is stored, and the choice is remembered on this device.
    func testWithTheToggleOffNothingIsComparedOrStored() async throws {
        let model = try await makeModel(VoiceDestinationTests.FakeCleaner(), engine: SpeakerLabelFixture.engine(voices: voices))
        let store = try XCTUnwrap(model.voiceprintStore)
        let before = storedPrint(voiceAAgain, count: 3)
        try store.save(before)
        let session = try await found(model) { $0.rememberVoice = false }
        XCTAssertNil(session.recognized, "not compared")
        XCTAssertNil(session.me, "not preselected")
        XCTAssertFalse(model.voice.rememberMyVoice, "remembered on this device")
        session.me = "A"
        try await label(model, session)
        XCTAssertEqual(store.load(), before, "not stored")
        model.openLabelSpeakers()
        XCTAssertEqual(model.speakerLabels?.rememberVoice, false, "the next sheet starts off")
        model.speakerLabels?.rememberVoice = true
        XCTAssertTrue(model.voice.rememberMyVoice)
        model.closeLabelSpeakers()
    }

    /// His voice clears the threshold by the margin: preselected, marked, and Label reinforces the print.
    func testHisVoiceIsRecognizedAndPreselected() async throws {
        let model = try await makeModel(VoiceDestinationTests.FakeCleaner(), engine: SpeakerLabelFixture.engine(voices: voices))
        let store = try XCTUnwrap(model.voiceprintStore)
        try store.save(storedPrint(voiceAAgain, count: 3))
        let session = try await found(model)
        XCTAssertEqual(session.recognized, "A")
        XCTAssertEqual(session.me, "A", "preselected")
        XCTAssertTrue(session.canApply)
        // Turning the toggle off takes the recognition away (nothing compared), on brings it back.
        session.rememberVoice = false
        XCTAssertNil(session.recognized)
        session.rememberVoice = true
        XCTAssertEqual(session.recognized, "A")
        try await label(model, session)
        let saved = try XCTUnwrap(store.load()?.me)
        XCTAssertEqual(saved.count, 4, "reinforced")
        XCTAssertGreaterThan(VoiceprintMath.cosine(saved.vector, voiceA), 0.99)
    }

    /// Below the threshold, or two voices too alike to tell: nothing preselected; he is asked.
    func testNoPreselectionWhenNoVoiceIsClearlyHis() async throws {
        let model = try await makeModel(VoiceDestinationTests.FakeCleaner(), engine: SpeakerLabelFixture.engine(voices: voices))
        let store = try XCTUnwrap(model.voiceprintStore)
        // Nobody's: far from both.
        try store.save(storedPrint([0, 0, 0, 0, 0, 0, 1, -1]))
        var session = try await found(model)
        XCTAssertNil(session.recognized)
        XCTAssertNil(session.me)
        model.closeLabelSpeakers()
        // Midway between them: both alike, neither ahead by the margin.
        let middle = zip(VoiceprintMath.normalized(voiceA), VoiceprintMath.normalized(voiceB)).map { $0 + $1 }
        try store.save(storedPrint(middle))
        session = try await found(model)
        XCTAssertGreaterThan(VoiceprintMath.cosine(middle, voiceA), VoiceprintMath.threshold, "above the threshold…")
        XCTAssertNil(session.recognized, "…but not ahead by the margin")
        XCTAssertNil(session.me)
        model.closeLabelSpeakers()
        // A print from another model version is never compared, and Label replaces it.
        try store.save(storedPrint(voiceAAgain, count: 5, version: "old-model"))
        session = try await found(model)
        XCTAssertNil(session.recognized)
        session.me = "A"
        try await label(model, session)
        XCTAssertEqual(store.load()?.version, SpeakerLabelFixture.FakeDiarizer.version)
        XCTAssertEqual(store.load()?.me?.count, 1, "replaced, not averaged with the old model's numbers")
    }

    /// The print wrongly recognizes B; he picks A: the print starts again from A, never reinforcing B.
    func testACorrectionReplacesThePrint() async throws {
        let model = try await makeModel(VoiceDestinationTests.FakeCleaner(), engine: SpeakerLabelFixture.engine(voices: voices))
        let store = try XCTUnwrap(model.voiceprintStore)
        try store.save(storedPrint(voiceB, count: 6))
        let session = try await found(model)
        XCTAssertEqual(session.recognized, "B")
        XCTAssertEqual(session.me, "B")
        session.me = "A"
        try await label(model, session)
        let saved = try XCTUnwrap(store.load()?.me)
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved.vector, VoiceprintMath.normalized(voiceA))
    }

    /// The note changed before Label could write: no labels, and no voiceprint either.
    func testNothingIsRememberedWhenTheNoteChanged() async throws {
        let cleaner = VoiceDestinationTests.FakeCleaner()
        let model = try await makeModel(cleaner, engine: SpeakerLabelFixture.engine(voices: voices))
        let store = try XCTUnwrap(model.voiceprintStore)
        let session = try await found(model)
        session.me = "A"
        let at = try XCTUnwrap(model.openNoteVoiceMemo).body.location + 1
        cleaner.respond = { [weak model] system, input in
            model?.editor.replace(NSRange(location: at, length: 0), with: "so ", selecting: NSRange(location: at + 3, length: 0))
            return VoiceFormatTests.summaryReply(system: system, input: input) ?? #"{"title":"T"}"#
        }
        session.rewrite = .format(.summary)
        model.applySpeakerLabels(session)
        try await until { model.speakerLabels == nil }
        XCTAssertEqual(model.addToNotice, "The note changed, so the speakers were not labeled.")
        XCTAssertFalse(store.exists)
        XCTAssertTrue(model.rememberedVoices.isEmpty)
    }

    /// Forget one voice: the others stay; Forget All Voices deletes the file at once; Settings then
    /// lists nothing.
    func testForgetOneAndForgetAll() async throws {
        let model = try await makeModel(VoiceDestinationTests.FakeCleaner())
        let store = try XCTUnwrap(model.voiceprintStore)
        model.refreshRememberedVoices()
        XCTAssertTrue(model.rememberedVoices.isEmpty)
        try store.save(storedPrint(voiceA, people: [("Zoe", voiceB), ("Ana", voiceAAgain)]))
        model.refreshRememberedVoices()
        XCTAssertEqual(model.rememberedVoices.map(\.title), ["You", "Ana", "Zoe"], "You, then names alphabetically")
        let ana = try XCTUnwrap(model.rememberedVoices.first { $0.name == "Ana" })
        model.forgetVoice(ana.id)
        XCTAssertEqual(model.rememberedVoices.map(\.title), ["You", "Zoe"])
        XCTAssertEqual(store.load()?.voices.count, 2)
        model.forgetAllVoices()
        XCTAssertFalse(store.exists)
        XCTAssertTrue(model.rememberedVoices.isEmpty)
    }

    // MARK: Named voices (2026-11-25)

    /// He names the other voice: the note says the name, and Label remembers it next to his own.
    /// The next recording recognizes both; Label averages both in.
    func testANamedVoiceIsWrittenRememberedAndRecognizedNextTime() async throws {
        let model = try await makeModel(VoiceDestinationTests.FakeCleaner(), engine: SpeakerLabelFixture.engine(voices: voices))
        let store = try XCTUnwrap(model.voiceprintStore)
        try store.save(storedPrint(voiceAAgain, count: 2))
        var session = try await found(model)
        XCTAssertEqual(session.choice("A"), .me, "recognized as him")
        XCTAssertEqual(session.choice("B"), .unnamed)
        session.choose(.newPerson, for: "B")
        session.newNames["B"] = "  Dr. Rivera "
        XCTAssertNil(session.labelProblem)
        try await label(model, session)
        let memo = try XCTUnwrap(VoiceNoteEngine.memo(in: model.editor.text))
        XCTAssertEqual(Set(memo.turns.map(\.speaker)), ["Me", "Dr. Rivera"], "the name, cleaned, in the fold")
        var set = try XCTUnwrap(store.load())
        XCTAssertEqual(set.me?.count, 3)
        let rivera = try XCTUnwrap(set.people.first)
        XCTAssertEqual(rivera.name, "Dr. Rivera")
        XCTAssertFalse(rivera.isMe)
        XCTAssertEqual(rivera.count, 1)
        XCTAssertEqual(rivera.vector, VoiceprintMath.normalized(voiceB))
        XCTAssertEqual(model.rememberedVoices.map(\.title), ["You", "Dr. Rivera"])

        // Next time: both recognized, the rows start on them, Label averages both in.
        model.editor.textView?.undoManager?.undo()
        session = try await found(model)
        XCTAssertEqual(session.choice("A"), .me)
        XCTAssertEqual(session.choice("B"), .person(rivera.id))
        XCTAssertEqual(session.recognizedPerson("B")?.name, "Dr. Rivera")
        XCTAssertEqual(session.people.map(\.name), ["Dr. Rivera"], "the menu offers remembered people")
        try await label(model, session)
        set = try XCTUnwrap(store.load())
        XCTAssertEqual(set.me?.count, 4)
        XCTAssertEqual(set.people.first?.count, 2, "averaged in")
        XCTAssertEqual(set.people.first?.id, rivera.id)
    }

    /// With Remember Voices off a typed name is still the note's label, but nothing is compared or
    /// stored; an unnamed voice is never stored either way.
    func testWithRememberOffANameIsOnlyALabel() async throws {
        let model = try await makeModel(VoiceDestinationTests.FakeCleaner(), engine: SpeakerLabelFixture.engine(voices: voices))
        let store = try XCTUnwrap(model.voiceprintStore)
        let session = try await found(model) { $0.rememberVoice = false }
        session.me = "A"
        session.choose(.newPerson, for: "B")
        session.newNames["B"] = "Ana"
        try await label(model, session)
        XCTAssertEqual(Set(try XCTUnwrap(VoiceNoteEngine.memo(in: model.editor.text)).turns.map(\.speaker)), ["Me", "Ana"])
        XCTAssertFalse(store.exists, "nothing stored")
        model.closeLabelSpeakers()
    }

    /// Three voices: him, a remembered person recognized as B, and C. He gives that person to C
    /// instead and leaves B unnamed: the person starts again from C (a correction replaces); B is
    /// not stored. Another remembered person recognized nowhere and given to nobody is untouched.
    func testACorrectionReplacesANamedPersonAndTheReassignedAwayAreUntouched() async throws {
        let third: [Float] = [0.0123, 0.0571, 0.0311, 0.1047, 0.0129, 0.9113, 0.1071, 0.3711]
        let lines: [(String, String, Double, Double)] = SpeakerLabelFixture.lines + [("C", "Sorry I am late, the train was slow.", 14, 16)]
        let conversation = Self.conversation(lines)
        let engine = SpeakerLabelEngine(diarizer: FakeDiarizer(segments: conversation.segments, voices: ["A": voiceA, "B": voiceB, "C": third]),
                                        transcriber: FakeTranscriber(runs: conversation.runs))
        let model = try await makeModel(VoiceDestinationTests.FakeCleaner(), engine: engine)
        let store = try XCTUnwrap(model.voiceprintStore)
        let far: [Float] = [0, 0, 0, 0, 0, 0, 1, -1]
        let before = storedPrint(voiceAAgain, count: 2, people: [("Ana", voiceB), ("Bea", far)])
        try store.save(before)
        let ana = try XCTUnwrap(before.people.first { $0.name == "Ana" }), bea = try XCTUnwrap(before.people.first { $0.name == "Bea" })
        let session = try await found(model)
        XCTAssertEqual(session.choice("B"), .person(ana.id))
        XCTAssertEqual(session.choice("C"), .unnamed)
        session.choose(.person(ana.id), for: "C")
        XCTAssertEqual(session.labelProblem, "Ana is chosen for more than one voice.")
        XCTAssertFalse(session.canApply)
        session.choose(.unnamed, for: "B")
        XCTAssertNil(session.labelProblem)
        XCTAssertEqual(session.labels(), ["A": "Me", "B": "Speaker 2", "C": "Ana"], "outside therapy, “Them” only when it is the only other voice")
        try await label(model, session)
        let set = try XCTUnwrap(store.load())
        let after = try XCTUnwrap(set.voices.first { $0.id == ana.id })
        XCTAssertEqual(after.count, 1, "started again")
        XCTAssertEqual(after.vector, VoiceprintMath.normalized(third), "from the voice he chose")
        XCTAssertEqual(set.voices.first { $0.id == bea.id }, bea, "untouched")
        XCTAssertEqual(set.voices.count, 3, "B, unnamed, is not stored")
    }

    // MARK: One voice stays one (2026-11-25)

    /// One person split into two clusters (two alike embeddings): joined into one voice, so the
    /// sheet shows the one-voice result and writes nothing; Done closes it. Back runs it again with
    /// the voices kept apart: then both rows are offered.
    func testOnePersonSplitInTwoIsOneVoice() async throws {
        let split = ["A": voiceA, "B": voiceAAgain]
        let model = try await makeModel(VoiceDestinationTests.FakeCleaner(), engine: SpeakerLabelFixture.engine(voices: split))
        let original = model.editor.text
        let session = try await oneVoice(model)
        XCTAssertEqual(session.stage, .oneVoice(isYou: false), "no voice remembered: “Only one voice …”")
        XCTAssertFalse(session.canApply)
        XCTAssertFalse(try XCTUnwrap(model.voiceprintStore).exists, "nothing stored")
        session.goBackKeepingVoicesApart()
        XCTAssertEqual(session.stage, .choose)
        XCTAssertEqual(session.speakers, .two, "the count as he chose it")
        model.labelSpeakers(session)
        try await until { session.stage == .review }
        XCTAssertEqual(session.voices.map(\.id), ["A", "B"], "kept apart this time")
        model.closeLabelSpeakers()
        XCTAssertNil(model.speakerLabels)
        XCTAssertEqual(model.editor.text, original, "nothing written")
        // A new sheet joins again.
        let again = try await oneVoice(model)
        XCTAssertFalse(again.keepVoicesApart)
        model.closeLabelSpeakers()
    }

    /// The one voice is his remembered voice: “Only your voice …”; with Remember off it is not
    /// compared, so “Only one voice …”.
    func testOneVoiceRecognizedAsHis() async throws {
        let split = ["A": voiceA, "B": voiceAAgain]
        let model = try await makeModel(VoiceDestinationTests.FakeCleaner(), engine: SpeakerLabelFixture.engine(voices: split))
        let store = try XCTUnwrap(model.voiceprintStore)
        try store.save(storedPrint(voiceA, count: 3))
        let session = try await oneVoice(model)
        XCTAssertEqual(session.stage, .oneVoice(isYou: true))
        model.closeLabelSpeakers()
        let off = try await oneVoice(model) { $0.rememberVoice = false }
        XCTAssertEqual(off.stage, .oneVoice(isYou: false))
        model.closeLabelSpeakers()
        XCTAssertEqual(store.load()?.me?.count, 3, "a one-voice result stores nothing")
    }

    /// Opens the sheet and runs the passes to a one-voice result.
    private func oneVoice(_ model: AppModel, before: (SpeakerLabelSession) -> Void = { _ in }) async throws -> SpeakerLabelSession {
        model.openLabelSpeakers()
        let session = try XCTUnwrap(model.speakerLabels)
        before(session)
        model.labelSpeakers(session)
        try await until { session.isOneVoice }
        return session
    }

    /// The voice log lines carry counts only: no names and none of a voice's numbers.
    func testTheLogsCarryNoNamesOrVoiceNumbers() async throws {
        let model = try await makeModel(VoiceDestinationTests.FakeCleaner(), engine: SpeakerLabelFixture.engine(voices: voices))
        try XCTUnwrap(model.voiceprintStore).save(storedPrint(voiceAAgain, count: 2, people: [("Quentin", [0, 0, 0, 0, 0, 0, 1, -1])]))
        let began = Date()
        let session = try await found(model)
        session.choose(.newPerson, for: "B")
        session.newNames["B"] = "Zebedee"
        try await label(model, session)
        model.forgetVoice(try XCTUnwrap(model.rememberedVoices.first { $0.name == "Zebedee" }).id)
        let logs = try OSLogStore(scope: .currentProcessIdentifier)
        let messages = try logs.getEntries(at: logs.position(date: began.addingTimeInterval(-1)))
            .compactMap { $0 as? OSLogEntryLog }
            .filter { $0.subsystem == "com.eddie.ecpad" && $0.category == "voice" }
            .map(\.composedMessage)
        XCTAssertTrue(messages.contains("Voice: recognized his voice; 0 named voices recognized."), "the log was read: \(messages)")
        XCTAssertTrue(messages.contains("Voice: 3 voices remembered; his covers 3 recordings."))
        XCTAssertTrue(messages.contains("Voice: one remembered voice was forgotten."))
        let numbers = (voiceA + voiceB + voiceAAgain).map { String(format: "%.4f", $0) }
            + (try XCTUnwrap(model.voiceprintStore?.load())).voices.flatMap(\.vector).map { String(format: "%.4f", $0) }
        for message in messages {
            for number in numbers { XCTAssertFalse(message.contains(number), "\(message) holds \(number)") }
            for name in ["Quentin", "Zebedee"] { XCTAssertFalse(message.contains(name), "\(message) names someone") }
        }
    }

    // MARK: Snapshots

    /// The sheet's three steps, offscreen at the Mac sheet's size: `label-speakers-choose-light`
    /// (the recording found), `label-speakers-pick-dark` (a list to pick from),
    /// `label-speakers-working-light`, `label-speakers-review-light` / `-dark`,
    /// `label-speakers-failed-light` (a pass failed: Try Again), `label-speakers-one-voice-light` / `-dark`
    /// (one voice remains: Back and Done), `label-speakers-recognized-light` / `-dark` (his voice
    /// recognized from the stored voiceprint).
    func testTheSheetsStepsSnapshots() async throws {
        let model = AppModel(lock: AppLock(enabled: false), granola: GranolaController(clientProvider: { nil }, ledgerURL: root.appendingPathComponent("g.json")),
                             connectionURL: { $0.appendingPathComponent("c.json") })
        model.speakerLabelEngine = SpeakerLabelFixture.engine()
        func render(_ session: SpeakerLabelSession, _ name: String, dark: Bool) throws {
            let host = NSHostingView(rootView: LabelSpeakersSheet(session: session).environment(model)
                .environment(\.theme, .standard).environment(\.solidGlass, true))
            host.frame = NSRect(x: 0, y: 0, width: Theme.standard.settingsWidth, height: Theme.standard.voiceSheetHeight)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
            window.appearance = appearance
            window.contentView = host
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            host.layoutSubtreeIfNeeded()
            var data: Data?
            appearance.performAsCurrentDrawingAppearance {
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
                host.cacheDisplay(in: host.bounds, to: rep)
                data = rep.representation(using: .png, properties: [:])
            }
            _ = try EditorSnapshotTests.write(XCTUnwrap(data), name: name)
        }
        try render(SpeakerLabelFixture.session(), "label-speakers-choose-light", dark: false)
        let pick = SpeakerLabelFixture.session(certain: false)
        pick.selected = pick.recordings[1]
        try render(pick, "label-speakers-pick-dark", dark: true)

        let working = SpeakerLabelFixture.session()
        working.label(with: SpeakerLabelFixture.engine(hold: 0.42))
        try await until { working.stage == .working(.reading, 0.42) }
        try render(working, "label-speakers-working-light", dark: false)
        working.cancel()

        let review = SpeakerLabelFixture.session()
        review.label(with: SpeakerLabelFixture.engine())
        try await until { review.stage == .review }
        review.me = "A"
        try render(review, "label-speakers-review-light", dark: false)
        try render(review, "label-speakers-review-dark", dark: true)

        // His voice and a named person recognized from the remembered voices: preselected and marked in words.
        let print = SpeakerLabelFixture.remembered(me: SpeakerLabelFixture.voiceAAgain, count: 4, people: [("Dr. Rivera", SpeakerLabelFixture.voiceB)])
        let recognized = SpeakerLabelFixture.session(remembered: print)
        recognized.label(with: SpeakerLabelFixture.engine(voices: ["A": SpeakerLabelFixture.voiceA, "B": SpeakerLabelFixture.voiceB]))
        try await until { recognized.stage == .review }
        XCTAssertEqual(recognized.me, "A")
        XCTAssertEqual(recognized.recognizedPerson("B")?.name, "Dr. Rivera")
        try render(recognized, "label-speakers-recognized-light", dark: false)
        try render(recognized, "label-speakers-recognized-dark", dark: true)

        // A New Person whose name he left as “Me”: the message beside the field and the reason line.
        let named = SpeakerLabelFixture.session(remembered: SpeakerLabelFixture.remembered(me: nil, people: [("Ana", [0, 0, 0, 0, 0, 0, 1, -1])]))
        named.label(with: SpeakerLabelFixture.engine(voices: ["A": SpeakerLabelFixture.voiceA, "B": SpeakerLabelFixture.voiceB]))
        try await until { named.stage == .review }
        named.me = "A"
        named.choose(.newPerson, for: "B")
        named.newNames["B"] = "me"
        named.leftNames.insert("B")
        XCTAssertEqual(named.shownNameProblem("B"), "Choose a different name: “Me” is your own label.")
        XCTAssertEqual(named.labelProblem, "Choose a different name for Voice 2.")
        try render(named, "label-speakers-new-person-light", dark: false)
        try render(named, "label-speakers-new-person-dark", dark: true)

        let failed = SpeakerLabelFixture.session()
        failed.label(with: SpeakerLabelEngine(diarizer: SpeakerLabelFixture.FakeDiarizer(segments: [], failure: 7),
                                              transcriber: SpeakerLabelFixture.FakeTranscriber(runs: SpeakerLabelFixture.conversation().runs)))
        try await until { if case .failed = failed.stage { true } else { false } }
        try render(failed, "label-speakers-failed-light", dark: false)

        // One voice remains: a result with Back and Done; his own when it is recognized.
        let one = SpeakerLabelFixture.session(remembered: print)
        one.label(with: SpeakerLabelFixture.engine(voices: ["A": SpeakerLabelFixture.voiceA, "B": SpeakerLabelFixture.voiceAAgain]))
        try await until { one.isOneVoice }
        XCTAssertEqual(one.stage, .oneVoice(isYou: true))
        try render(one, "label-speakers-one-voice-light", dark: false)
        let someone = SpeakerLabelFixture.session()
        someone.label(with: SpeakerLabelFixture.engine(voices: ["A": SpeakerLabelFixture.voiceA, "B": SpeakerLabelFixture.voiceAAgain]))
        try await until { someone.isOneVoice }
        XCTAssertEqual(someone.stage, .oneVoice(isYou: false))
        try render(someone, "label-speakers-one-voice-dark", dark: true)
    }

    /// Settings › Privacy with three remembered voices (You, then names alphabetically, each with a
    /// Forget button, then Forget All Voices…); forgetting them all removes the section.
    /// `settings-privacy-voice-light.png`, `-dark.png`.
    func testTheSettingsRowSnapshots() async throws {
        let model = try await makeModel(VoiceDestinationTests.FakeCleaner())
        var set = storedPrint(voiceA, count: 6, people: [("Dr. Rivera", voiceB), ("Ana", voiceAAgain)])
        set.voices[1].count = 3
        try XCTUnwrap(model.voiceprintStore).save(set)
        model.refreshRememberedVoices()
        XCTAssertEqual(model.rememberedVoices.map(\.title), ["You", "Ana", "Dr. Rivera"])
        func render(_ name: String, dark: Bool) throws {
            let host = NSHostingView(rootView: SettingsForm(panes: [.privacy], refreshesKey: false).environment(model)
                .environment(\.theme, .standard).environment(\.solidGlass, true))
            host.frame = NSRect(x: 0, y: 0, width: Theme.standard.settingsWidth, height: 560)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
            window.appearance = appearance
            window.contentView = host
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
            host.layoutSubtreeIfNeeded()
            var data: Data?
            appearance.performAsCurrentDrawingAppearance {
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
                host.cacheDisplay(in: host.bounds, to: rep)
                data = rep.representation(using: .png, properties: [:])
            }
            _ = try EditorSnapshotTests.write(XCTUnwrap(data), name: name)
        }
        try render("settings-privacy-voice-light", dark: false)
        try render("settings-privacy-voice-dark", dark: true)
        model.forgetAllVoices()
        XCTAssertTrue(model.rememberedVoices.isEmpty, "the rows go")
    }
}
