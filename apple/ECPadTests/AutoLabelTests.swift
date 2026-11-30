import AppKit
import OSLog
import SwiftUI
import XCTest

/// Label New Recordings Automatically (2026-11-25), through the model with fakes for the passes,
/// Claude, the stores and the clock: a memo is queued once written; one voice changes nothing; his
/// recognized voice labels it (the open note in one undo step, any other note through a checked
/// file write with its history kept), the body rewritten in the format it was written in; two
/// voices without his ask once, the notice opening the sheet at its review step; anything edited,
/// deleted or gone drops the job; the queue file survives a relaunch and gives up after three
/// failed runs. Synthetic words and voices only.
@MainActor
final class AutoLabelTests: XCTestCase {
    private var root: URL!
    private var window: NSWindow?

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-auto-label-\(UUID().uuidString)")
    }

    override func tearDown() {
        window?.close()
        window = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    typealias FakeCleaner = VoiceDestinationTests.FakeCleaner
    private let voiceA = SpeakerLabelFixture.voiceA, voiceB = SpeakerLabelFixture.voiceB, voiceAAgain = SpeakerLabelFixture.voiceAAgain

    private var library: URL { root.appendingPathComponent("library") }
    private var memos: URL { root.appendingPathComponent("memos") }
    private var voiceprints: URL { root.appendingPathComponent("voiceprint") }
    private var queues: URL { root.appendingPathComponent("auto-label") }
    private var date: Date { Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 15, minute: 4))! }

    /// The fixture conversation (40 words: always Tidied Words), or four rounds of it (160 words:
    /// a preset is written as chosen).
    static func lines(long: Bool) -> [(String, String, Double, Double)] {
        guard long else { return SpeakerLabelFixture.lines }
        return (0..<4).flatMap { round in SpeakerLabelFixture.lines.map { ($0.0, $0.1, $0.2 + Double(round) * 14, $0.3 + Double(round) * 14) } }
    }

    static func words(long: Bool) -> String { lines(long: long).map(\.1).joined(separator: " ") }

    /// A transcriber that waits until `open` (or until cancelled): the passes still running.
    final class Gate: @unchecked Sendable {
        var open = true
        var runs = 0
    }

    struct GatedTranscriber: TimedTranscribing {
        let runs: [TimedRun]
        let gate: Gate
        func transcribe(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [TimedRun] {
            gate.runs += 1
            while !gate.open { try await Task.sleep(for: .milliseconds(10)) }
            progress(1)
            return runs
        }
    }

    static func engine(long: Bool = false, voices: [String: [Float]], gate: Gate = Gate(), failure: Int? = nil,
                       segments: [SpeakerSegment]? = nil) -> SpeakerLabelEngine {
        let conversation = SpeakerLabelFixture.conversation(lines(long: long))
        return SpeakerLabelEngine(diarizer: SpeakerLabelFixture.FakeDiarizer(segments: segments ?? conversation.segments, failure: failure, voices: voices),
                                  transcriber: GatedTranscriber(runs: conversation.runs, gate: gate))
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    private func route(_ cleaner: FakeCleaner, summary: Bool = true) {
        cleaner.respond = { system, input in
            if system == VoiceNoteEngine.titleSystem { return #"{"title":"Sleep and work"}"# }
            if system == VoiceNoteEngine.system {
                // Tidied Words: the words as they came.
                let text = input.components(separatedBy: "<transcript>").last?.components(separatedBy: "</transcript>").first ?? ""
                let data = try! JSONSerialization.data(withJSONObject: ["title": "Sleep and work", "text": text.trimmingCharacters(in: .whitespacesAndNewlines)])
                return String(decoding: data, as: UTF8.self)
            }
            return summary ? VoiceFormatTests.summaryReply(system: system, input: input) : nil
        }
    }

    private var defaults: UserDefaults!

    /// A temp library (an open note `garden.md`, a journal note), this device's folders in temp
    /// places, the passes faked, a kept recording `recording` for each memo.
    private func makeModel(_ cleaner: FakeCleaner, engine: SpeakerLabelEngine, therapy: Bool = false,
                           remembered: RememberedVoices? = nil, reuse: UserDefaults? = nil) async throws -> AppModel {
        let support = root.appendingPathComponent("support")
        let notes = ["garden.md": "# Garden\n\nTomatoes.\n", "journal.md": "# Journal\n"]
        for (path, text) in notes where !FileManager.default.fileExists(atPath: library.appendingPathComponent(path).path) {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        if therapy { try ProjectPageTests.writeProject(library, name: "Therapy", entries: [("garden.md", .notes)]) }
        if let reuse { defaults = reuse } else {
            let suite = "ec-auto-label-\(UUID().uuidString)"
            defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        }
        let ai = LibraryAIController(requestProvider: { role in role == .reading ? cleaner.request : nil },
                                     location: { _ in support.appendingPathComponent("index.json") }, defaults: defaults)
        let voice = VoiceMemoController(recorder: FakeRecorder(), transcriber: SpeakerLabelTests.NeverTranscriber(),
                                        directory: { [memos] in memos }, defaults: defaults)
        let model = AppModel(lock: AppLock(enabled: false), granola: GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("g.json")),
                             voice: voice, connectionURL: { _ in support.appendingPathComponent("c.json") }, libraryAI: ai,
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in ai.cancel() }
        let memos = self.memos, voiceprints = self.voiceprints, queues = self.queues
        model.voiceRecordingsDirectory = { memos }
        model.voiceprintDirectory = { voiceprints }
        model.autoLabelDirectory = { queues }
        model.speakerLabelEngine = engine
        try FileManager.default.createDirectory(at: memos, withIntermediateDirectories: true)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroll = model.editor.makeScrollView()
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        self.window = window
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count >= notes.count }
        if let remembered { try XCTUnwrap(model.voiceprintStore).save(remembered) }
        model.selectedSheet = "garden.md"
        try await until { model.openSheet?.path == "garden.md" }
        return model
    }

    @MainActor final class FakeRecorder: VoiceRecording {
        func start(to url: URL, events: VoiceRecordingEvents) async throws { try Data().write(to: url) }
        func pause() {}
        func resume() throws {}
        func stop() async -> String? { "Words." }
    }

    /// A kept recording for the memo (its file name is the one the app gives it).
    private func recording() throws -> URL {
        let url = memos.appendingPathComponent(VoiceMemoStore.fileName(for: date))
        try Data().write(to: url)
        return url
    }

    private func jobs(_ model: AppModel) -> [AutoLabelJob] { model.autoLabelStore?.load() ?? [] }
    private func me(_ vector: [Float] = SpeakerLabelFixture.voiceAAgain, people: [(String, [Float])] = []) -> RememberedVoices {
        SpeakerLabelFixture.remembered(me: vector, count: 3, people: people)
    }

    private func read(_ path: String) throws -> String { try String(contentsOf: library.appendingPathComponent(path), encoding: .utf8) }

    // MARK: Case 3: his voice recognized

    /// A memo added to the open note, written as Therapy Notes in a therapy project: labelled
    /// without asking (Me and Therapist), the body written again as Therapy Notes from the labelled
    /// turns (single-microphone off), one “Label Speakers” step back to the text as written at
    /// Stop, the quiet notice in Label Speakers' words, his voice reinforced, nobody created.
    func testHisVoiceRecognizedLabelsTheOpenNoteAsOneUndoStep() async throws {
        let cleaner = FakeCleaner()
        route(cleaner)
        let gate = Gate()
        gate.open = false
        let model = try await makeModel(cleaner, engine: Self.engine(long: true, voices: ["A": voiceA, "B": voiceB], gate: gate),
                                        therapy: true, remembered: me())
        let line = try await model.writeVoiceMemo(transcript: Self.words(long: true), date: date, destination: .note("garden.md"),
                                                  format: .therapy, recording: try recording())
        XCTAssertEqual(line, "Added to “Garden”.", "the memo is written as before, not waiting on the passes")
        let written = model.editor.text
        XCTAssertEqual(jobs(model).count, 1, "queued at once")
        XCTAssertEqual(jobs(model).first?.format, "therapy")
        try await until { model.autoLabelRunning != nil }
        XCTAssertEqual(model.autoLabelStatusForOpenNote, "Telling the voices apart…")
        let summariesBefore = cleaner.requests.filter { $0.system != VoiceNoteEngine.titleSystem }.count
        gate.open = true
        try await until { model.autoLabelRunning == nil && self.jobs(model).isEmpty }
        let memo = try XCTUnwrap(VoiceNoteEngine.memo(in: model.editor.text))
        XCTAssertEqual(Set(memo.turns.map(\.speaker)), ["Me", "Therapist"])
        XCTAssertEqual(memo.transcript, Self.words(long: true), "every word, in order")
        let rewrite = try XCTUnwrap(cleaner.requests.filter { $0.system != VoiceNoteEngine.titleSystem }.dropFirst(summariesBefore).first)
        XCTAssertFalse(rewrite.system.contains(TranscriptSummaryEngine.singleMicrophoneRules(.therapy)), "labels mean something now")
        XCTAssertTrue(rewrite.system.contains("Allowed categories"), "a preset again")
        XCTAssertEqual(model.addToNotice, "Labeled 2 speakers and rewrote the note as Therapy Notes.")
        let undo = try XCTUnwrap(model.editor.textView?.undoManager)
        XCTAssertEqual(undo.undoActionName, "Label Speakers")
        XCTAssertEqual(try read("garden.md"), model.editor.text, "saved")
        let set = try XCTUnwrap(model.voiceprintStore?.load())
        XCTAssertEqual(set.me?.count, 4, "his voice reinforced")
        XCTAssertEqual(set.voices.count, 1, "nobody created")
        undo.undo()
        XCTAssertEqual(model.editor.text, written, "one step back to the memo as written")
    }

    /// The same for each format the memo can be written in: Summary and Journal Entry rewrite the
    /// body from the labels; Tidied Words (and the 120-word floor) keeps his words and changes the
    /// fold alone, asking Claude nothing more.
    func testTheSameFormatIsWrittenAgain() async throws {
        for (format, long) in [(VoiceFormat.summary, true), (.journal, true), (.tidied, true), (.summary, false)] {
            let cleaner = FakeCleaner()
            route(cleaner)
            let model = try await makeModel(cleaner, engine: Self.engine(long: long, voices: ["A": voiceA, "B": voiceB]), remembered: me())
            _ = try await model.writeVoiceMemo(transcript: Self.words(long: long), date: date, destination: .note("garden.md"),
                                               format: format, recording: try recording())
            let written = model.editor.text
            let requests = cleaner.requests.count
            let job = try XCTUnwrap(jobs(model).first)
            let expected = long ? format : .tidied
            XCTAssertEqual(job.format, expected.rawValue, "the format it was written in (\(format), long \(long))")
            try await until { self.jobs(model).isEmpty && model.autoLabelRunning == nil }
            let after = model.editor.text
            let memo = try XCTUnwrap(VoiceNoteEngine.memo(in: after))
            XCTAssertEqual(Set(memo.turns.map(\.speaker)), ["Me", "Them"], "\(format)")
            let before = try XCTUnwrap(VoiceNoteEngine.memo(in: written))
            if expected == .tidied {
                XCTAssertEqual(cleaner.requests.count, requests, "Tidied Words: no second request")
                XCTAssertEqual((after as NSString).substring(with: memo.body), (written as NSString).substring(with: before.body), "his words as they were")
                XCTAssertEqual(model.addToNotice, "Labeled 2 speakers.")
            } else {
                XCTAssertGreaterThan(cleaner.requests.count, requests)
                XCTAssertEqual(model.addToNotice, "Labeled 2 speakers and rewrote the note as \(expected.title).")
            }
            window?.close()
            try? FileManager.default.removeItem(at: root)
        }
    }

    /// The rewrite fails (Claude unavailable): the labels still go in, and the notice says so.
    func testAFailedRewriteStillLabels() async throws {
        let cleaner = FakeCleaner()
        route(cleaner)
        let model = try await makeModel(cleaner, engine: Self.engine(long: true, voices: ["A": voiceA, "B": voiceB]), remembered: me())
        _ = try await model.writeVoiceMemo(transcript: Self.words(long: true), date: date, destination: .note("garden.md"),
                                           format: .summary, recording: try recording())
        let written = model.editor.text
        route(cleaner, summary: false)
        try await until { self.jobs(model).isEmpty && model.autoLabelRunning == nil }
        XCTAssertEqual(model.addToNotice, "Labeled 2 speakers. Couldn't rewrite the note, so its text is as it was.")
        let memo = try XCTUnwrap(VoiceNoteEngine.memo(in: model.editor.text))
        XCTAssertEqual(Set(memo.turns.map(\.speaker)), ["Me", "Them"])
        let before = try XCTUnwrap(VoiceNoteEngine.memo(in: written))
        XCTAssertEqual((model.editor.text as NSString).substring(with: memo.body), (written as NSString).substring(with: before.body))
    }

    /// A new note, not the open one: written through a checked file write; the version before the
    /// labels stays in the note's history; the notice names the note; a recognized named person is
    /// labelled by name and reinforced.
    func testANoteThatIsNotOpenIsWrittenThroughItsFileWithHistory() async throws {
        let cleaner = FakeCleaner()
        route(cleaner)
        let rivera: [Float] = SpeakerLabelFixture.voiceB.map { $0 * 1.01 }
        let model = try await makeModel(cleaner, engine: Self.engine(long: true, voices: ["A": voiceA, "B": voiceB]),
                                        remembered: me(people: [("Dr. Rivera", rivera)]))
        _ = try await model.writeVoiceMemo(transcript: Self.words(long: true), date: date, destination: .newNote(""),
                                           format: .summary, recording: try recording())
        let path = try XCTUnwrap(model.lastVoiceMemoPath)
        XCTAssertNotEqual(model.openSheet?.path, path)
        let written = try read(path)
        try await until { self.jobs(model).isEmpty && model.autoLabelRunning == nil }
        let labelled = try read(path)
        let memo = try XCTUnwrap(VoiceNoteEngine.memo(in: labelled))
        XCTAssertEqual(Set(memo.turns.map(\.speaker)), ["Me", "Dr. Rivera"], "a recognized person by name")
        XCTAssertEqual(model.addToNotice, "Labeled 2 speakers in “Sleep and work” and rewrote it as Summary.")
        let history = try XCTUnwrap(model.noteHistory)
        let versions = try NoteHistoryQueue.shared.sync { try history.versions(for: path) }
        let texts = try versions.map { version in try NoteHistoryQueue.shared.sync { try history.content(path: path, versionID: version.id) } }
        XCTAssertTrue(texts.contains(written), "the memo as written is kept in the note's history")
        let set = try XCTUnwrap(model.voiceprintStore?.load())
        XCTAssertEqual(set.people.first?.count, 2, "the recognized person reinforced")
        XCTAssertEqual(set.voices.count, 2, "nobody created")
    }

    // MARK: Case 2: one voice

    func testOneVoiceChangesNothing() async throws {
        let cleaner = FakeCleaner()
        route(cleaner)
        let model = try await makeModel(cleaner, engine: Self.engine(voices: ["A": voiceA], segments: [SpeakerSegment(speaker: "A", start: 0, end: 20)]),
                                        remembered: me())
        _ = try await model.writeVoiceMemo(transcript: Self.words(long: false), date: date, destination: .note("garden.md"),
                                           format: .tidied, recording: try recording())
        let written = model.editor.text
        let requests = cleaner.requests.count
        try await until { self.jobs(model).isEmpty && model.autoLabelRunning == nil }
        XCTAssertEqual(model.editor.text, written)
        XCTAssertEqual(cleaner.requests.count, requests)
        XCTAssertNil(model.autoLabelAsk)
        XCTAssertNil(model.autoLabelLines[VoiceMemoStore.fileName(for: date)], "nothing to say")
        XCTAssertEqual(model.voiceprintStore?.load()?.me?.count, 3, "nothing learned")
    }

    // MARK: Case 4: two voices, his not recognized

    /// No voice remembered yet: never guessed. The note stays as written; the quiet notice on it
    /// offers Label Speakers…, which opens the sheet at its review step with the voices already
    /// found (no second run of the passes); closed, it is not offered again.
    func testTwoVoicesWithoutHisAskOnceAndOpenTheSheetAtReview() async throws {
        let cleaner = FakeCleaner()
        route(cleaner)
        let gate = Gate()
        let model = try await makeModel(cleaner, engine: Self.engine(voices: ["A": voiceA, "B": voiceB], gate: gate))
        _ = try await model.writeVoiceMemo(transcript: Self.words(long: false), date: date, destination: .note("garden.md"),
                                           format: .tidied, recording: try recording())
        let written = model.editor.text
        try await until { self.jobs(model).isEmpty && model.autoLabelRunning == nil }
        XCTAssertEqual(model.editor.text, written, "never guessed")
        XCTAssertNotNil(model.autoLabelAskForOpenNote)
        XCTAssertEqual(model.autoLabelLines[VoiceMemoStore.fileName(for: date)], "Two voices are in this recording. Open the note to label them.",
                       "the recording screen's line")
        XCTAssertNil(model.voiceprintStore?.load(), "nothing stored")
        XCTAssertEqual(gate.runs, 1)
        model.openAutoLabelAsk()
        let session = try XCTUnwrap(model.speakerLabels)
        XCTAssertEqual(session.stage, .review, "the voices already found")
        XCTAssertEqual(session.voices.map(\.id), ["A", "B"])
        XCTAssertEqual(gate.runs, 1, "no second run")
        XCTAssertNil(model.autoLabelAskForOpenNote, "asked once")
        // His answer teaches it his voice.
        session.me = "A"
        session.rewrite = .leave
        model.applySpeakerLabels(session)
        try await until { model.speakerLabels == nil }
        XCTAssertEqual(model.voiceprintStore?.load()?.me?.count, 1)
    }

    /// Without the voices found (a relaunch, or a second ask replaced them) the sheet starts at its
    /// first step, as today; the close button drops the offer.
    func testTheAskFallsBackToTheFirstStepAndCanBeClosed() async throws {
        let cleaner = FakeCleaner()
        route(cleaner)
        let model = try await makeModel(cleaner, engine: Self.engine(voices: ["A": voiceA, "B": voiceB]))
        _ = try await model.writeVoiceMemo(transcript: Self.words(long: false), date: date, destination: .note("garden.md"),
                                           format: .tidied, recording: try recording())
        try await until { model.autoLabelAskForOpenNote != nil }
        model.autoLabelFound = [:]
        model.openAutoLabelAsk()
        XCTAssertEqual(model.speakerLabels?.stage, .choose)
        model.closeLabelSpeakers()
        XCTAssertNil(model.autoLabelAskForOpenNote)

        let again = try await makeModelAgain(cleaner)
        _ = try await again.writeVoiceMemo(transcript: Self.words(long: false), date: date.addingTimeInterval(120), destination: .note("garden.md"),
                                           format: .tidied, recording: try recordingAt(date.addingTimeInterval(120)))
        try await until { again.autoLabelAskForOpenNote != nil }
        again.dismissAutoLabelAsk()
        XCTAssertNil(again.autoLabelAskForOpenNote)
        XCTAssertNil(again.speakerLabels)
    }

    private func makeModelAgain(_ cleaner: FakeCleaner) async throws -> AppModel {
        window?.close()
        return try await makeModel(cleaner, engine: Self.engine(voices: ["A": voiceA, "B": voiceB]))
    }

    private func recordingAt(_ start: Date) throws -> URL {
        let url = memos.appendingPathComponent(VoiceMemoStore.fileName(for: start))
        try Data().write(to: url)
        return url
    }

    /// Remember Voices off: his voice is never compared, so he is only ever asked.
    func testRememberVoicesOffOnlyAsks() async throws {
        let cleaner = FakeCleaner()
        route(cleaner)
        let model = try await makeModel(cleaner, engine: Self.engine(voices: ["A": voiceA, "B": voiceB]), remembered: me())
        model.voice.rememberMyVoice = false
        _ = try await model.writeVoiceMemo(transcript: Self.words(long: false), date: date, destination: .note("garden.md"),
                                           format: .tidied, recording: try recording())
        let written = model.editor.text
        try await until { model.autoLabelAskForOpenNote != nil }
        XCTAssertEqual(model.editor.text, written)
        XCTAssertEqual(model.voiceprintStore?.load()?.me?.count, 3, "not reinforced")
        XCTAssertTrue(VoiceprintSettingsSection.automaticFooter(remembersVoices: false).contains("Remember Voices is off"))
    }

    // MARK: The switch

    func testTheSwitchOffQueuesNothing() async throws {
        let cleaner = FakeCleaner()
        route(cleaner)
        let model = try await makeModel(cleaner, engine: Self.engine(voices: ["A": voiceA, "B": voiceB]), remembered: me())
        XCTAssertTrue(model.labelsNewRecordingsAutomatically, "on by default")
        model.labelsNewRecordingsAutomatically = false
        _ = try await model.writeVoiceMemo(transcript: Self.words(long: false), date: date, destination: .note("garden.md"),
                                           format: .tidied, recording: try recording())
        XCTAssertTrue(jobs(model).isEmpty)
        XCTAssertNil(model.autoLabelRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(model.autoLabelStore).url.path))
        XCTAssertNil(model.autoLabelLineForLastRecording)
        XCTAssertFalse(defaults.bool(forKey: VoiceMemoController.labelAutomaticallyKey), "remembered on this device")
    }

    // MARK: Guards

    /// He edits the memo while the passes run: nothing is written and the job is dropped.
    func testAMemoEditedMeanwhileIsLeftAlone() async throws {
        let cleaner = FakeCleaner()
        route(cleaner)
        let gate = Gate()
        gate.open = false
        let model = try await makeModel(cleaner, engine: Self.engine(voices: ["A": voiceA, "B": voiceB], gate: gate), remembered: me())
        _ = try await model.writeVoiceMemo(transcript: Self.words(long: false), date: date, destination: .note("garden.md"),
                                           format: .tidied, recording: try recording())
        try await until { model.autoLabelRunning != nil }
        let memo = try XCTUnwrap(model.openNoteVoiceMemo)
        model.editor.replace(NSRange(location: memo.body.location + 1, length: 0), with: "so ", selecting: NSRange(location: memo.body.location + 4, length: 0))
        let typed = model.editor.text
        gate.open = true
        try await until { model.autoLabelRunning == nil }
        XCTAssertEqual(model.editor.text, typed, "only his typing")
        XCTAssertTrue(jobs(model).isEmpty, "dropped")
        XCTAssertEqual(model.voiceprintStore?.load()?.me?.count, 3)
    }

    /// The note deleted, or the recording deleted (the 30-day rule), before the job runs: dropped quietly.
    func testANoteOrRecordingGoneDropsTheJob() async throws {
        let cleaner = FakeCleaner()
        route(cleaner)
        let gate = Gate()
        gate.open = false
        let model = try await makeModel(cleaner, engine: Self.engine(voices: ["A": voiceA, "B": voiceB], gate: gate), remembered: me())
        _ = try await model.writeVoiceMemo(transcript: Self.words(long: false), date: date, destination: .newNote(""),
                                           format: .tidied, recording: try recording())
        let path = try XCTUnwrap(model.lastVoiceMemoPath)
        try await until { gate.runs == 1 }
        try FileManager.default.removeItem(at: library.appendingPathComponent(path))
        gate.open = true
        try await until { model.autoLabelRunning == nil && self.jobs(model).isEmpty }
        XCTAssertNil(model.addToNotice)

        // The recording gone (the 30-day rule): the job is dropped as soon as it is looked at.
        let url = memos.appendingPathComponent(VoiceMemoStore.fileName(for: date.addingTimeInterval(60)))
        _ = try await model.writeVoiceMemo(transcript: Self.words(long: false), date: date.addingTimeInterval(60), destination: .note("garden.md"),
                                           format: .tidied, recording: url)
        try await until { self.jobs(model).isEmpty && model.autoLabelRunning == nil }
        XCTAssertEqual(gate.runs, 1, "the passes never ran for it")
    }

    /// One job at a time, in the order queued; none while a recording is being made (a recording
    /// that starts pauses the running job, which runs again after Stop).
    func testOneJobAtATimeInOrderAndNoneWhileRecording() async throws {
        let cleaner = FakeCleaner()
        route(cleaner)
        let gate = Gate()
        gate.open = false
        let model = try await makeModel(cleaner, engine: Self.engine(voices: ["A": voiceA], gate: gate,
                                                                     segments: [SpeakerSegment(speaker: "A", start: 0, end: 20)]), remembered: me())
        _ = try await model.writeVoiceMemo(transcript: Self.words(long: false), date: date, destination: .note("garden.md"),
                                           format: .tidied, recording: try recording())
        _ = try await model.writeVoiceMemo(transcript: Self.words(long: false), date: date.addingTimeInterval(60), destination: .newNote(""),
                                           format: .tidied, recording: try recordingAt(date.addingTimeInterval(60)))
        let queued = jobs(model)
        XCTAssertEqual(queued.map(\.path), ["garden.md", try XCTUnwrap(model.lastVoiceMemoPath)])
        try await until { model.autoLabelRunning != nil }
        XCTAssertEqual(model.autoLabelRunning?.id, queued[0].id, "the first queued first")
        XCTAssertEqual(gate.runs, 1, "one at a time")
        await model.voice.start()
        XCTAssertTrue(model.voice.isRecording)
        try await until { model.autoLabelRunning == nil }
        XCTAssertEqual(jobs(model).count, 2, "paused, not failed: still queued")
        XCTAssertEqual(jobs(model).first?.attempts, 0)
        model.runAutoLabelJobs()
        XCTAssertNil(model.autoLabelRunning, "never while recording")
        gate.open = true
        await model.voice.discard()
        try await until { self.jobs(model).isEmpty && model.autoLabelRunning == nil }
        XCTAssertEqual(gate.runs, 3, "the first again, then the second")
    }

    // MARK: The queue file

    /// The queue is a file on this device: written at queue time, read again by a new model (a
    /// relaunch) which runs the job; removed once done. Its contents hold no words.
    func testTheQueueSurvivesARelaunchAndHoldsNoWords() async throws {
        let cleaner = FakeCleaner()
        route(cleaner)
        let gate = Gate()
        gate.open = false
        let first = try await makeModel(cleaner, engine: Self.engine(voices: ["A": voiceA, "B": voiceB], gate: gate), remembered: me())
        _ = try await first.writeVoiceMemo(transcript: Self.words(long: false), date: date, destination: .note("garden.md"),
                                           format: .tidied, recording: try recording())
        let file = try XCTUnwrap(first.autoLabelStore).url
        let json = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(json.contains("hard week"), "no words")
        XCTAssertTrue(json.contains("garden.md"))
        XCTAssertEqual(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        try await until { first.autoLabelRunning != nil }
        // The app stops mid-job (a recording starting stops it and keeps it from running again here).
        await first.voice.start()
        try await until { first.autoLabelRunning == nil }
        XCTAssertEqual(jobs(first).count, 1)
        window?.close()

        let relaunched = try await makeModel(cleaner, engine: Self.engine(voices: ["A": voiceA, "B": voiceB]), reuse: defaults)
        try await until { self.jobs(relaunched).isEmpty && relaunched.autoLabelRunning == nil }
        relaunched.selectedSheet = "garden.md"
        let memo = try XCTUnwrap(VoiceNoteEngine.memo(in: try read("garden.md")))
        XCTAssertEqual(Set(memo.turns.map(\.speaker)), ["Me", "Them"], "picked up after the relaunch")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "removed once done")
    }

    /// A run that fails is tried again after the others and dropped after three failures; the
    /// manual Label Speakers stays offered.
    func testAJobIsDroppedAfterThreeFailedRuns() async throws {
        let cleaner = FakeCleaner()
        route(cleaner)
        let model = try await makeModel(cleaner, engine: Self.engine(voices: [:], failure: 7), remembered: me())
        _ = try await model.writeVoiceMemo(transcript: Self.words(long: false), date: date, destination: .note("garden.md"),
                                           format: .tidied, recording: try recording())
        try await until { model.autoLabelRunning == nil }
        // Not again in this activation; each later activation tries again.
        model.runAutoLabelJobs()
        XCTAssertNil(model.autoLabelRunning)
        for attempt in 1...2 {
            XCTAssertEqual(jobs(model).first?.attempts, attempt)
            model.retryAutoLabelJobs()
            try await until { model.autoLabelRunning == nil }
        }
        XCTAssertTrue(jobs(model).isEmpty, "dropped after \(AutoLabel.maxAttempts)")
        model.keptRecordingsCache = nil
        XCTAssertTrue(model.canLabelSpeakers, "Label Speakers… stays")
    }

    /// A run that ends the app (a crash, the system taking its memory back) reaches no catch: it
    /// is counted in the queue file when it starts, so it cannot run again at every launch.
    func testARunIsCountedBeforeItStartsAndUncountedWhenInterrupted() async throws {
        let cleaner = FakeCleaner()
        route(cleaner)
        let gate = Gate()
        gate.open = false
        let model = try await makeModel(cleaner, engine: Self.engine(voices: ["A": voiceA, "B": voiceB], gate: gate), remembered: me())
        _ = try await model.writeVoiceMemo(transcript: Self.words(long: false), date: date, destination: .note("garden.md"),
                                           format: .tidied, recording: try recording())
        try await until { model.autoLabelRunning != nil && self.jobs(model).first?.attempts == 1 }
        XCTAssertEqual(jobs(model).first?.attempts, 1, "counted while the passes run: an app that ends here leaves it counted")
        // A clean interruption (a recording starting) takes the count back.
        await model.voice.start()
        try await until { model.autoLabelRunning == nil }
        XCTAssertEqual(jobs(model).first?.attempts, 0, "an interruption is not a run that failed")

        // As if three runs had each ended the app: the job is dropped before a fourth starts.
        var waiting = jobs(model)
        waiting[0].attempts = AutoLabel.maxAttempts
        try XCTUnwrap(model.autoLabelStore).save(waiting)
        let before = try read("garden.md")
        let next = try await makeModel(cleaner, engine: Self.engine(voices: ["A": voiceA, "B": voiceB]), remembered: me())
        next.retryAutoLabelJobs()
        try await until { next.autoLabelRunning == nil && self.jobs(next).isEmpty }
        XCTAssertTrue(jobs(next).isEmpty, "dropped, not run")
        XCTAssertEqual(try read("garden.md"), before, "the note is as it was")
    }

    // MARK: The journal

    /// A memo into the journal (a day's note, under `## Voice memo · time`) is labelled the same way,
    /// rewritten as a journal entry.
    func testAJournalMemoIsLabelled() async throws {
        let cleaner = FakeCleaner()
        route(cleaner)
        let model = try await makeModel(cleaner, engine: Self.engine(long: true, voices: ["A": voiceA, "B": voiceB]), remembered: me())
        model.selectedSheet = "journal.md"
        try await until { model.openSheet?.path == "journal.md" }
        model.setCurrentNoteAsJournal(true)
        model.selectedSheet = "garden.md"
        try await until { model.openSheet?.path == "garden.md" }
        let line = try await model.writeVoiceMemo(transcript: Self.words(long: true), date: date, destination: .journal, recording: try recording())
        XCTAssertTrue(line.hasPrefix("Added to your journal"), line)
        let job = try XCTUnwrap(jobs(model).first)
        XCTAssertEqual(job.format, "journal")
        try await until { self.jobs(model).isEmpty && model.autoLabelRunning == nil }
        let text = try read(job.path)
        let memo = try XCTUnwrap(VoiceNoteEngine.memos(in: text).last)
        XCTAssertEqual(Set(memo.turns.map(\.speaker)), ["Me", "Them"])
        XCTAssertTrue(memo.heading.hasPrefix(VoiceNoteEngine.fallbackTitlePrefix))
    }

    // MARK: Logs

    /// The voice log carries counts only: no names, words or voice numbers.
    func testTheLogsCarryNoNamesWordsOrNumbers() async throws {
        let cleaner = FakeCleaner()
        route(cleaner)
        let began = Date()
        let model = try await makeModel(cleaner, engine: Self.engine(voices: ["A": voiceA, "B": voiceB]),
                                        remembered: me(people: [("Quentin", [0, 0, 0, 0, 0, 0, 1, -1])]))
        _ = try await model.writeVoiceMemo(transcript: Self.words(long: false), date: date, destination: .note("garden.md"),
                                           format: .tidied, recording: try recording())
        try await until { self.jobs(model).isEmpty && model.autoLabelRunning == nil }
        let logs = try OSLogStore(scope: .currentProcessIdentifier)
        let messages = try logs.getEntries(at: logs.position(date: began.addingTimeInterval(-1)))
            .compactMap { $0 as? OSLogEntryLog }
            .filter { $0.subsystem == "com.eddie.ecpad" && $0.category == "voice" }
            .map(\.composedMessage)
        XCTAssertTrue(messages.contains("Voice: labeled 2 speakers automatically (6 turns)."), "the log was read: \(messages)")
        let numbers = (voiceA + voiceB + voiceAAgain).map { String(format: "%.4f", $0) }
        for message in messages {
            for number in numbers { XCTAssertFalse(message.contains(number), "\(message) holds \(number)") }
            for word in ["Quentin", "hard week", "deadlines", "garden"] { XCTAssertFalse(message.contains(word), "\(message) holds \(word)") }
        }
    }

    // MARK: The pure parts

    func testTheMemoFingerprintAndTheDecision() throws {
        let note = SpeakerLabelFixture.memoNote()
        let memo = try XCTUnwrap(VoiceNoteEngine.memo(in: note))
        let source = note as NSString
        let id = AutoLabel.identity(body: source.substring(with: memo.body), fold: source.substring(with: memo.fold))
        XCTAssertEqual(id.count, 64)
        XCTAssertNotNil(AutoLabel.memo(matching: id, in: note))
        XCTAssertNil(AutoLabel.memo(matching: id, in: note.replacingOccurrences(of: "hard week", with: "long week")), "an edit")
        XCTAssertNotNil(AutoLabel.memo(matching: id, in: note + "\n## Later\n\nMore.\n"), "text after it does not matter")
        let two = note + VoiceNoteEngine.appendix(to: note, heading: "Voice memo · 5:58 PM", body: VoiceNoteEngine.body(words: "Other.", transcript: "Other words."))
        XCTAssertEqual(VoiceNoteEngine.memos(in: two).count, 2)
        XCTAssertNotNil(AutoLabel.memo(matching: id, in: two), "found among several")

        let conversation = SpeakerLabelFixture.conversation()
        let turns = SpeakerMerge.turns(conversation.runs, segments: conversation.segments)
        let result = SpeakerLabelEngine.Result(turns: turns, voices: ["A": voiceA, "B": voiceB])
        let version = SpeakerLabelFixture.FakeDiarizer.version
        let mine = me()
        XCTAssertEqual(AutoLabel.decide(SpeakerLabelEngine.Result(turns: [turns[0]], voices: ["A": voiceA]), remembered: mine, version: version,
                                        rememberVoices: true, other: "Them"), .oneVoice)
        XCTAssertEqual(AutoLabel.decide(result, remembered: nil, version: version, rememberVoices: true, other: "Them"), .ask, "nothing remembered")
        XCTAssertEqual(AutoLabel.decide(result, remembered: mine, version: version, rememberVoices: false, other: "Them"), .ask, "Remember Voices off")
        XCTAssertEqual(AutoLabel.decide(result, remembered: mine, version: "other-model", rememberVoices: true, other: "Them"), .ask, "another model")
        XCTAssertEqual(AutoLabel.decide(result, remembered: me([0, 0, 0, 0, 0, 0, 1, -1]), version: version, rememberVoices: true, other: "Them"), .ask,
                       "below the line")
        let onlyRivera = SpeakerLabelFixture.remembered(me: nil, people: [("Dr. Rivera", voiceB)])
        XCTAssertEqual(AutoLabel.decide(result, remembered: onlyRivera, version: version, rememberVoices: true, other: "Them"), .ask,
                       "someone else recognized, not him: still asked")
        let both = me(people: [("Dr. Rivera", voiceB)])
        let rivera = try XCTUnwrap(both.people.first), owner = try XCTUnwrap(both.me)
        XCTAssertEqual(AutoLabel.decide(result, remembered: both, version: version, rememberVoices: true, other: "Therapist"),
                       .label(["A": "Me", "B": "Dr. Rivera"], recognized: ["A": owner.id, "B": rivera.id]))
        XCTAssertEqual(AutoLabel.decide(result, remembered: mine, version: version, rememberVoices: true, other: "Therapist"),
                       .label(["A": "Me", "B": "Therapist"], recognized: ["A": try XCTUnwrap(mine.me).id]), "therapy, one unnamed voice")

        // Reinforced: only the recognized, nobody created.
        let reinforced = both.reinforced(["A": owner.id], embeddings: ["A": voiceA, "B": voiceB], now: Date(timeIntervalSince1970: 9))
        XCTAssertEqual(reinforced.me?.count, 4)
        XCTAssertEqual(reinforced.people.first?.count, 1, "not recognized: untouched")
        XCTAssertEqual(reinforced.voices.count, 2)
    }

    func testTheQueueStoreAndTheNotices() throws {
        let store = AutoLabelStore(url: AutoLabelStore.url(for: URL(fileURLWithPath: "/tmp/Library"), in: queues))
        XCTAssertEqual(store.load(), [])
        let job = AutoLabelJob(id: UUID(), path: "a.md", memo: "f", recording: "r.m4a", format: "summary", queued: Date(timeIntervalSince1970: 1))
        try store.save([job])
        XCTAssertEqual(store.load(), [job])
        try store.save([])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url.path), "empty: no file")
        let summary = FormattedVoiceMemo(format: .summary, title: nil, text: "", tidied: 1, parts: 1)
        XCTAssertEqual(AppModel.autoLabelNotice(count: 2, formatted: summary, formatFailed: false, title: nil),
                       "Labeled 2 speakers and rewrote the note as Summary.")
        XCTAssertEqual(AppModel.autoLabelNotice(count: 2, formatted: nil, formatFailed: true, title: "Walk"),
                       "Labeled 2 speakers in “Walk”. Couldn't rewrite it, so its text is as it was.")
        XCTAssertEqual(AppModel.autoLabelNotice(count: 2, formatted: nil, formatFailed: false, title: nil), "Labeled 2 speakers.")
    }

    // MARK: Snapshots

    private func render<V: View>(_ view: V, model: AppModel, _ name: String, dark: Bool, size: NSSize) throws {
        let host = NSHostingView(rootView: view.environment(model).environment(\.theme, .standard).environment(\.solidGlass, true))
        host.frame = NSRect(origin: .zero, size: size)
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

    /// Settings › Privacy with the switch (and remembered voices), light and dark, and its line with
    /// Remember Voices off: `settings-privacy-auto-label-{light,dark,remember-off}.png`. The quiet
    /// notice on the note: the status while the passes run and the ask with its action:
    /// `auto-label-{status,ask}-{light,dark}.png`.
    func testSnapshots() async throws {
        let cleaner = FakeCleaner()
        route(cleaner)
        let gate = Gate()
        gate.open = false
        let model = try await makeModel(cleaner, engine: Self.engine(voices: ["A": voiceA, "B": voiceB], gate: gate),
                                        remembered: me(people: [("Dr. Rivera", voiceB)]))
        model.refreshRememberedVoices()
        let settings = Theme.standard.settingsWidth
        try render(SettingsForm(panes: [.privacy], refreshesKey: false), model: model, "settings-privacy-auto-label-light", dark: false, size: NSSize(width: settings, height: 640))
        try render(SettingsForm(panes: [.privacy], refreshesKey: false), model: model, "settings-privacy-auto-label-dark", dark: true, size: NSSize(width: settings, height: 640))
        model.voice.rememberMyVoice = false
        try render(SettingsForm(panes: [.privacy], refreshesKey: false), model: model, "settings-privacy-auto-label-remember-off", dark: false, size: NSSize(width: settings, height: 640))
        model.voice.rememberMyVoice = true
        try XCTUnwrap(model.voiceprintStore).save(SpeakerLabelFixture.remembered(me: nil, people: [("Dr. Rivera", [0, 0, 0, 0, 0, 0, 1, -1])]))

        _ = try await model.writeVoiceMemo(transcript: Self.words(long: false), date: date, destination: .note("garden.md"),
                                           format: .tidied, recording: try recording())
        try await until { model.autoLabelRunning != nil }
        XCTAssertEqual(model.autoLabelStatusForOpenNote, "Telling the voices apart…")
        let notice = NSSize(width: 700, height: 120)
        try render(AddToNotice(), model: model, "auto-label-status-light", dark: false, size: notice)
        try render(AddToNotice(), model: model, "auto-label-status-dark", dark: true, size: notice)
        gate.open = true
        try await until { model.autoLabelAskForOpenNote != nil }
        try render(AddToNotice(), model: model, "auto-label-ask-light", dark: false, size: notice)
        try render(AddToNotice(), model: model, "auto-label-ask-dark", dark: true, size: notice)
    }

    // MARK: A real run (public audio only)

    /// Stop to labelled note through the app's own code on PUBLIC audio. Skipped unless given
    /// `ECPAD_AUTOLABEL_ENROLL` (a recording of the owner alone: his remembered voice is made from
    /// it), `ECPAD_AUTOLABEL_AUDIO` (a two-person recording with him in it), `ECPAD_SPEAKERS_MODELS`
    /// and optionally `ECPAD_AUTOLABEL_RTTM` with `ECPAD_AUTOLABEL_OWNER` (the reference turns and
    /// his speaker id, to check that “Me” is him). Prints one `AUTOLABEL-REAL` line.
    func testARealRunOnPublicAudio() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let enroll = environment["ECPAD_AUTOLABEL_ENROLL"], let audio = environment["ECPAD_AUTOLABEL_AUDIO"],
              let models = environment["ECPAD_SPEAKERS_MODELS"] else { throw XCTSkip("set ECPAD_AUTOLABEL_ENROLL, ECPAD_AUTOLABEL_AUDIO and ECPAD_SPEAKERS_MODELS") }
        let engine = SpeakerLabelEngine(diarizer: FluidSpeakerDiarizer(directory: URL(fileURLWithPath: models)), transcriber: SpeechTimedTranscriber())
        // His voice, from a recording of him alone (as a manual Label would have kept it).
        let solo = try await engine.run(URL(fileURLWithPath: enroll), speakers: nil) { _, _ in }
        let joined = SpeakerMerge.foldingSliver(SpeakerMerge.joiningSameVoices(solo.turns, voices: solo.voices))
        let his = try XCTUnwrap(SpeakerSummaries.summaries(joined.turns).first)
        let remembered = RememberedVoices(version: engine.diarizer.voiceModelVersion, voices: [
            RememberedVoice(id: UUID(), name: "", isMe: true, vector: VoiceprintMath.normalized(try XCTUnwrap(joined.voices[his.id])), count: 1, updated: Date())])
        let cleaner = FakeCleaner()
        route(cleaner)
        let model = try await makeModel(cleaner, engine: engine, remembered: remembered)
        let kept = memos.appendingPathComponent(VoiceMemoStore.fileName(for: date))
        try FileManager.default.copyItem(at: URL(fileURLWithPath: audio), to: kept)
        let stop = ContinuousClock.now
        _ = try await model.writeVoiceMemo(transcript: "Words of the recording.", date: date, destination: .note("garden.md"),
                                           format: .tidied, recording: kept)
        for _ in 0..<12_000 where !(jobs(model).isEmpty && model.autoLabelRunning == nil) { try await Task.sleep(for: .milliseconds(50)) }
        let seconds = Double((ContinuousClock.now - stop) / .milliseconds(1)) / 1000
        let memo = try XCTUnwrap(VoiceNoteEngine.memo(in: model.editor.text))
        let speakers = Set(memo.turns.map(\.speaker)).sorted()
        var line = String(format: "AUTOLABEL-REAL file=%@ stop_to_labelled=%.1fs", (audio as NSString).lastPathComponent, seconds)
        line += " labels=\(speakers.joined(separator: "/")) turns=\(memo.turns.count) asked=\(model.autoLabelAsk != nil) notice=\(model.addToNotice ?? "-")"
        if let rttm = environment["ECPAD_AUTOLABEL_RTTM"], let owner = environment["ECPAD_AUTOLABEL_OWNER"] {
            // Words labelled Me that the reference gives to him, over all words labelled Me.
            let reference = try SpeakerLabelRealRunTests.reference(URL(fileURLWithPath: rttm), upTo: .infinity)
            let found = try await engine.run(kept, speakers: AutoLabel.speakers) { _, _ in }
            let result = SpeakerMerge.foldingSliver(SpeakerMerge.joiningSameVoices(found.turns, voices: found.voices))
            if case .label(let labels, _) = AutoLabel.decide(result, remembered: remembered, version: engine.diarizer.voiceModelVersion, rememberVoices: true, other: "Them") {
                var mine = 0.0, his = 0.0
                for turn in result.turns where labels[turn.speaker] == "Me" {
                    var time: [String: Double] = [:]
                    for segment in reference {
                        let shared = min(turn.end, segment.end) - max(turn.start, segment.start)
                        if shared > 0 { time[segment.speaker, default: 0] += shared }
                    }
                    let total = time.values.reduce(0, +)
                    guard total > 0 else { continue }
                    mine += Double(turn.words)
                    his += Double(turn.words) * (time[owner] ?? 0) / total
                }
                line += String(format: " me_words_his=%.1f%%", mine > 0 ? his / mine * 100 : 0)
            }
        }
        print(line)
        XCTAssertTrue(jobs(model).isEmpty)
    }
}
