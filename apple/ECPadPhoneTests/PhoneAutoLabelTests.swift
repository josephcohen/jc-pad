import UIKit
import XCTest
@testable import EC_Pad

/// Label New Recordings Automatically on iOS (2026-11-25), hosted in the Simulator: a memo written
/// with a kept recording is queued in the job file; the app leaving the screen with no system task
/// to finish the job stops it and keeps it queued; a new model over the same folders (a relaunch)
/// picks it up and runs the voice pass. With `ECPAD_SPEAKERS_MODELS` and `ECPAD_AUTOLABEL_AUDIO`
/// (public audio only) the voice pass is FluidAudio's real one; Apple's transcriber does not run
/// in the Simulator, so the words are faked either way. Prints `PHONE-AUTOLABEL` lines, including
/// whether the system started the continued-processing task.
@MainActor
final class PhoneAutoLabelTests: XCTestCase {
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
            return runs
        }
    }

    /// Counts the voice passes and what they found.
    final class Counter: @unchecked Sendable {
        var passes = 0
        var voices = 0
        var milliseconds = 0
    }

    struct CountingDiarizer: SpeakerDiarizing {
        let inner: SpeakerDiarizing
        let counter: Counter
        var voiceModelVersion: String { inner.voiceModelVersion }
        func isModelPresent() -> Bool { inner.isModelPresent() }
        func prepareModel(progress: @escaping @Sendable (Double) -> Void) async throws { try await inner.prepareModel(progress: progress) }
        func diarize(_ url: URL, speakers: Int?, progress: @escaping @Sendable (Double) -> Void) async throws -> SpeakerDiarization {
            let began = ContinuousClock.now
            let found = try await inner.diarize(url, speakers: speakers, progress: progress)
            counter.passes += 1
            counter.voices = Set(found.segments.map(\.speaker)).count
            counter.milliseconds = Int((ContinuousClock.now - began) / .milliseconds(1))
            return found
        }
    }

    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-phone-auto-label-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func makeModel(engine: SpeakerLabelEngine) async throws -> AppModel {
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        let note = library.appendingPathComponent("garden.md")
        if !FileManager.default.fileExists(atPath: note.path) {
            try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
            try Data("# Garden\n\nTomatoes.\n".utf8).write(to: note)
        }
        let voice = VoiceMemoController(recorder: SnapshotRecorder(), transcriber: SnapshotTranscriber(),
                                        directory: { support.appendingPathComponent("voice") })
        let model = AppModel(lock: AppLock(enabled: false), voice: voice,
                             connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("pins.json") },
                             journalURL: { _ in support.appendingPathComponent("journal.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude.json") },
                             sharedClaudeNotesURL: { _ in support.appendingPathComponent("shared-claude.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        model.voiceRecordingsDirectory = { support.appendingPathComponent("voice") }
        model.voiceprintDirectory = { support.appendingPathComponent("voiceprint") }
        model.autoLabelDirectory = { support.appendingPathComponent("auto-label") }
        model.speakerLabelEngine = engine
        await model.openLibrary(library, persist: false)
        for _ in 0..<500 where model.snapshot.sheets.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        return model
    }

    func testAJobIsQueuedStopsInTheBackgroundAndRunsAfterARelaunch() async throws {
        let environment = ProcessInfo.processInfo.environment
        let counter = Counter()
        let conversation = SpeakerLabelFixture.conversation()
        let real = environment["ECPAD_SPEAKERS_MODELS"].flatMap { models in environment["ECPAD_AUTOLABEL_AUDIO"].map { (models, $0) } }
        let diarizer: SpeakerDiarizing = real.map { FluidSpeakerDiarizer(directory: URL(fileURLWithPath: $0.0)) }
            ?? SpeakerLabelFixture.FakeDiarizer(segments: conversation.segments, voices: ["A": SpeakerLabelFixture.voiceA, "B": SpeakerLabelFixture.voiceB])
        let gate = Gate()
        gate.open = false
        let first = try await makeModel(engine: SpeakerLabelEngine(diarizer: CountingDiarizer(inner: diarizer, counter: counter),
                                                                   transcriber: GatedTranscriber(runs: conversation.runs, gate: gate)))
        let date = Date()
        let voiceFolder = root.appendingPathComponent("support/voice")
        try FileManager.default.createDirectory(at: voiceFolder, withIntermediateDirectories: true)
        let recording = voiceFolder.appendingPathComponent(VoiceMemoStore.fileName(for: date))
        if let real { try FileManager.default.copyItem(at: URL(fileURLWithPath: real.1), to: recording) } else { try Data().write(to: recording) }
        // A new note (the library's last note may still be opening in the editor meanwhile).
        _ = try await first.writeVoiceMemo(transcript: SpeakerLabelFixture.allWords, date: date, destination: .newNote(""),
                                           format: .tidied, recording: recording)
        let store = try XCTUnwrap(first.autoLabelStore)
        XCTAssertEqual(store.load().count, 1, "queued in the file")
        for _ in 0..<300 where first.autoLabelRunning == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(first.autoLabelRunning)
        try await Task.sleep(for: .seconds(1))
        let continued = first.autoLabelKeepAlive?.isRunning == true
        print("PHONE-AUTOLABEL continued_task_running=\(continued)")
        // The app leaves the screen: without the system's task the job stops and stays queued.
        if !continued {
            first.sceneEnteredBackground()
            for _ in 0..<300 where first.autoLabelRunning != nil { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertNil(first.autoLabelRunning, "stopped")
            XCTAssertEqual(store.load().count, 1, "still queued")
            XCTAssertEqual(store.load().first?.attempts, 0, "not a failure")
        }
        first.libraryAI.cancel()

        // A relaunch: a new model over the same folders.
        gate.open = true
        let began = ContinuousClock.now
        let relaunched = try await makeModel(engine: SpeakerLabelEngine(diarizer: CountingDiarizer(inner: diarizer, counter: counter),
                                                                        transcriber: GatedTranscriber(runs: conversation.runs, gate: gate)))
        for _ in 0..<12_000 where !(store.load().isEmpty && relaunched.autoLabelRunning == nil) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(store.load().isEmpty, "picked up and finished after the relaunch")
        XCTAssertGreaterThanOrEqual(counter.passes, 1, "the voice pass ran")
        print("PHONE-AUTOLABEL real=\(real != nil) voice_passes=\(counter.passes) voices=\(counter.voices) diarize_ms=\(counter.milliseconds) relaunch_to_done_ms=\(Int((ContinuousClock.now - began) / .milliseconds(1))) asked=\(relaunched.autoLabelAsk != nil)")
        relaunched.libraryAI.cancel()
    }
}
