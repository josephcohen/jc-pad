import AVFoundation
import XCTest

/// Voice memos: the controller with a fake recorder and transcriber, and the memo written into
/// the journal as today's entry through the Granola import path.
@MainActor
final class VoiceMemoTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-voice-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    /// Writes a stand-in file; `events` lets a test speak and meter; `stop` returns `live` (nil:
    /// the live transcription failed; "" heard nothing); back in front it reports `writtenAway`.
    @MainActor
    final class FakeRecorder: VoiceRecording {
        var started: [URL] = []
        var stops = 0, pauses = 0, resumes = 0, backgrounds = 0, foregrounds = 0
        var fails = false
        var live: String? = ""
        var writtenAway: TimeInterval?
        var events = VoiceRecordingEvents()
        func applicationDidEnterBackground() { backgrounds += 1 }
        func applicationWillEnterForeground() -> TimeInterval? { foregrounds += 1; return writtenAway }
        func start(to url: URL, events: VoiceRecordingEvents) async throws {
            if fails { throw VoiceMemoError.microphoneDenied }
            started.append(url)
            self.events = events
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("audio".utf8).write(to: url)
        }
        func pause() { pauses += 1 }
        func resume() throws { resumes += 1 }
        func stop() async -> String? {
            stops += 1
            return live
        }
    }

    /// A recorder whose start fails with a given error (the engine on Eddie's iPhone: OSStatus -50).
    @MainActor
    final class FailingRecorder: VoiceRecording {
        let error: Error
        init(_ error: Error) { self.error = error }
        func start(to url: URL, events: VoiceRecordingEvents) async throws { throw error }
        func pause() {}
        func resume() throws {}
        func stop() async -> String? { nil }
    }

    /// The engine failing to start falls back to the file recorder (the words come from the file after
    /// Stop); both failing names the step and the code; a denied microphone is never retried.
    func testTheEngineFailingFallsBackToTheFileRecorder() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ec-voice-fallback-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("memo.m4a")
        let paramErr = NSError(domain: NSOSStatusErrorDomain, code: -50)

        let file = FakeRecorder()
        let recorder = FallbackVoiceRecorder(primary: FailingRecorder(paramErr), fallback: file)
        var failed = 0
        var events = VoiceRecordingEvents()
        events.speechFailed = { failed += 1 }
        try await recorder.start(to: url, events: events)
        XCTAssertEqual(file.started, [url], "the file recorder took over")
        XCTAssertEqual(failed, 1, "no live words: the file is transcribed after Stop")
        recorder.pause()
        XCTAssertEqual(file.pauses, 1)
        _ = await recorder.stop()
        XCTAssertEqual(file.stops, 1)

        let neither = FallbackVoiceRecorder(primary: FailingRecorder(paramErr), fallback: FailingRecorder(NSError(domain: NSOSStatusErrorDomain, code: -50)))
        do {
            try await neither.start(to: url, events: VoiceRecordingEvents())
            XCTFail("both failed")
        } catch let error as VoiceMemoError {
            XCTAssertEqual(error.errorDescription, "The recording couldn't start (engine -50, file, error -50). Try again; if it keeps happening, restart EC Pad.")
        }

        let denied = FakeRecorder()
        let guarded = FallbackVoiceRecorder(primary: FailingRecorder(VoiceMemoError.microphoneDenied), fallback: denied)
        do {
            try await guarded.start(to: url, events: VoiceRecordingEvents())
            XCTFail("denied")
        } catch VoiceMemoError.microphoneDenied {
            XCTAssertTrue(denied.started.isEmpty, "no second try after the microphone was refused")
        }
    }

    /// The live words are the memo: a second pass over the file is a failure.
    struct UnusedTranscriber: VoiceTranscribing {
        func transcribe(_ url: URL) async throws -> String {
            XCTFail("the live transcript is used; the file is not transcribed again")
            return ""
        }
    }

    struct FakeTranscriber: VoiceTranscribing {
        var text: String
        func transcribe(_ url: URL) async throws -> String {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "transcribes the finished file")
            return text
        }
    }

    func testRecordStopTranscribeWrite() async throws {
        let recorder = FakeRecorder()
        let t0 = Date(timeIntervalSince1970: 1_792_000_000)
        var clock = t0
        let controller = VoiceMemoController(recorder: recorder, transcriber: FakeTranscriber(text: "  I walked to the harbor. "),
                                             directory: { self.root }, now: { clock })
        var delivered: [(String, Date, URL)] = []
        controller.destination = .note("garden.md")
        controller.onTranscript = { text, date, url, destination in
            XCTAssertEqual(destination, .note("garden.md"), "the destination chosen when the words are written")
            delivered.append((text, date, url))
            return "Added to your journal under 2026-10-15."
        }
        XCTAssertEqual(controller.stage, .idle)
        await controller.start()
        XCTAssertEqual(controller.stage, .recording)
        XCTAssertEqual(recorder.started.count, 1)
        XCTAssertEqual(recorder.started.first?.lastPathComponent, VoiceMemoStore.fileName(for: t0))
        XCTAssertTrue(recorder.started.first?.lastPathComponent.hasSuffix(".m4a") == true)
        XCTAssertFalse(recorder.started.first!.lastPathComponent.contains(":"))
        clock = t0.addingTimeInterval(42)
        await controller.stop()
        XCTAssertEqual(recorder.stops, 1)
        XCTAssertEqual(controller.stage, .done)
        XCTAssertEqual(delivered.count, 1)
        XCTAssertEqual(delivered.first?.0, "I walked to the harbor.")
        XCTAssertEqual(delivered.first?.1, t0, "dated when the recording started")
        XCTAssertEqual(controller.result, "Added to your journal under 2026-10-15.")
        XCTAssertTrue(FileManager.default.fileExists(atPath: delivered.first!.2.path), "the recording is kept")
        controller.reset()
        XCTAssertEqual(controller.stage, .idle)
    }

    /// Finalized words in ink, the volatile tail muted, the outer spaces trimmed; a revision per
    /// change for the scroll anchor; the meter keeps the last 24 readings.
    func testTheLiveTranscriptModel() {
        var live = LiveTranscript()
        XCTAssertTrue(live.isEmpty)
        XCTAssertEqual(live.revision, 0)
        live.update(finalized: "", volatile: " I walked")
        XCTAssertEqual(live.display.finalized, "")
        XCTAssertEqual(live.display.volatile, "I walked", "nothing final yet: all muted")
        XCTAssertEqual(live.revision, 1)
        live.update(finalized: " I walked to the harbor.", volatile: " And the light")
        XCTAssertEqual(live.display.finalized, "I walked to the harbor.")
        XCTAssertEqual(live.display.volatile, " And the light", "the tail keeps its separating space")
        XCTAssertEqual(live.text, "I walked to the harbor. And the light")
        XCTAssertEqual(live.revision, 2)
        live.update(finalized: " I walked to the harbor.", volatile: " And the light")
        XCTAssertEqual(live.revision, 2, "no change, no scroll")
        live.update(finalized: " I walked to the harbor. And the light was low. ", volatile: " ")
        XCTAssertEqual(live.display.finalized, "I walked to the harbor. And the light was low.")
        XCTAssertEqual(live.display.volatile, "")
        XCTAssertEqual(live.revision, 3)
        XCTAssertFalse(live.failed)
        live.fail()
        XCTAssertTrue(live.failed)
        XCTAssertEqual(LiveTranscript.endID, "voice-transcript-end")

        var levels = VoiceLevels()
        XCTAssertEqual(levels.values.count, 24)
        levels.append(0.5)
        levels.append(2)
        XCTAssertEqual(levels.values.suffix(2), [0.5, 1], "newest last, clamped")
        XCTAssertEqual(levels.values.count, 24)
        XCTAssertEqual(VoiceLevels.level(rms: 0), 0)
        XCTAssertEqual(VoiceLevels.level(rms: 1), 1, accuracy: 0.001)
        XCTAssertEqual(VoiceLevels.level(rms: 0.001), 0, accuracy: 0.001, "-60 dB is silence")
        XCTAssertEqual(VoiceLevels.level(rms: pow(10, -25.0 / 20)), 0.5, accuracy: 0.01)
        XCTAssertEqual(VoiceMemoController.clock(112), "1:52")
    }

    /// The words on screen while recording are the memo: Stop writes them with no second pass;
    /// pauses do not count toward the time.
    func testStopWritesTheLiveTranscript() async throws {
        let recorder = FakeRecorder()
        let t0 = Date(timeIntervalSince1970: 1_792_000_000)
        var clock = t0
        let controller = VoiceMemoController(recorder: recorder, transcriber: UnusedTranscriber(), directory: { self.root }, now: { clock })
        var delivered: [String] = []
        controller.onTranscript = { text, _, _, _ in delivered.append(text); return "Saved." }
        await controller.start()
        recorder.events.level(0.7)
        recorder.events.speech(" I walked to the harbor.", " And the")
        XCTAssertEqual(controller.transcript.display.finalized, "I walked to the harbor.")
        XCTAssertEqual(controller.transcript.display.volatile, " And the")
        XCTAssertEqual(controller.levels.values.last, 0.7)
        clock = t0.addingTimeInterval(30)
        controller.pause()
        XCTAssertTrue(controller.isPaused)
        XCTAssertEqual(recorder.pauses, 1)
        recorder.events.level(0.9)
        XCTAssertEqual(controller.levels.values.last, 0.7, "a paused meter stays still")
        clock = t0.addingTimeInterval(90)
        XCTAssertEqual(controller.elapsed(), 30, "a pause stops the clock")
        controller.resume()
        XCTAssertFalse(controller.isPaused)
        XCTAssertEqual(recorder.resumes, 1)
        clock = t0.addingTimeInterval(112)
        XCTAssertEqual(controller.elapsed(), 52)
        recorder.live = " I walked to the harbor. And the light was low."
        await controller.stop()
        XCTAssertEqual(controller.stage, .done)
        XCTAssertEqual(delivered, ["I walked to the harbor. And the light was low."], "the live words, final")
        XCTAssertEqual(controller.transcript.display.finalized, "I walked to the harbor. And the light was low.")
        XCTAssertEqual(controller.transcript.display.volatile, "")
        XCTAssertEqual(controller.elapsed(), 52, "frozen once stopped")
        recorder.events.speech("late words", "")
        XCTAssertEqual(controller.transcript.text, "I walked to the harbor. And the light was low.", "a finished recording ignores late events")
    }

    /// When the live transcription failed (or heard nothing), the file is transcribed as before.
    func testStopFallsBackToTheFileWhenTheLiveTranscriptionFailed() async throws {
        let recorder = FakeRecorder()
        let controller = VoiceMemoController(recorder: recorder, transcriber: FakeTranscriber(text: "From the file."), directory: { self.root })
        var delivered: [String] = []
        controller.onTranscript = { text, _, _, _ in delivered.append(text); return "Saved." }
        await controller.start()
        recorder.events.speechFailed()
        XCTAssertTrue(controller.transcript.failed)
        recorder.live = nil
        await controller.stop()
        XCTAssertEqual(delivered, ["From the file."])
        XCTAssertEqual(controller.transcript.text, "From the file.", "the file's words shown")

        recorder.live = "   "
        controller.reset()
        XCTAssertFalse(controller.transcript.failed, "a new memo starts clean")
        await controller.start()
        await controller.stop()
        XCTAssertEqual(delivered, ["From the file.", "From the file."], "heard nothing live: the file")
    }

    func testBackgroundTransitionKeepsRecorderRunningAndUsesTheCompleteFileTranscript() async throws {
        let recorder = FakeRecorder()
        recorder.live = "Before background. After background."
        let controller = VoiceMemoController(
            recorder: recorder,
            transcriber: FakeTranscriber(text: "Before background. Words while away. After background."),
            directory: { self.root }
        )
        var delivered: [String] = []
        controller.onTranscript = { text, _, _, _ in delivered.append(text); return "Saved." }

        await controller.start()
        recorder.events.speech("Before background.", "")
        controller.applicationDidEnterBackground()
        XCTAssertEqual(recorder.pauses, 0, "leaving the app must not pause audio capture")
        XCTAssertFalse(controller.isPaused)
        controller.applicationWillEnterForeground()
        XCTAssertTrue(controller.isCatchingUp)

        await controller.stop()
        XCTAssertEqual(delivered, ["Before background. Words while away. After background."],
                       "the continuously written file is authoritative after a background speech gap")
        XCTAssertFalse(controller.isCatchingUp)
    }

    /// The recorder hears the app leave and return (it stops feeding the live analyzer meanwhile);
    /// a stretch away that the file did not get is said on the screen, a full one is not; a memo
    /// paused when the app left still counts as away (a resume there records unseen).
    func testTheRecorderHearsTheBackgroundAndAMissedStretchIsSaid() async throws {
        let recorder = FakeRecorder()
        let t0 = Date(timeIntervalSince1970: 1_792_000_000)
        var clock = t0
        let controller = VoiceMemoController(recorder: recorder, transcriber: FakeTranscriber(text: "From the file."),
                                             directory: { self.root }, now: { clock })
        await controller.start()
        clock = t0.addingTimeInterval(10)
        controller.applicationDidEnterBackground()
        XCTAssertEqual(recorder.backgrounds, 1)
        clock = t0.addingTimeInterval(70)
        recorder.writtenAway = 59.5
        controller.applicationWillEnterForeground()
        XCTAssertEqual(recorder.foregrounds, 1)
        XCTAssertTrue(controller.isCatchingUp)
        XCTAssertFalse(controller.missedTimeAway, "the minute away is in the file")
        controller.applicationWillEnterForeground()
        XCTAssertEqual(recorder.foregrounds, 1, "one return per stretch away")

        clock = t0.addingTimeInterval(100)
        controller.applicationDidEnterBackground()
        clock = t0.addingTimeInterval(400)
        recorder.writtenAway = 50
        controller.applicationWillEnterForeground()
        XCTAssertTrue(controller.missedTimeAway, "50 s of 300 s away reached the file")
        var delivered: [String] = []
        controller.onTranscript = { text, _, _, _ in delivered.append(text); return "Saved." }
        await controller.stop()
        XCTAssertEqual(delivered, ["From the file."])
        controller.reset()
        XCTAssertFalse(controller.missedTimeAway, "a new memo starts clean")

        await controller.start()
        controller.pause()
        controller.applicationDidEnterBackground()
        XCTAssertEqual(recorder.backgrounds, 3, "paused, the recorder still hears it")
        recorder.writtenAway = 0
        clock = clock.addingTimeInterval(600)
        controller.applicationWillEnterForeground()
        XCTAssertFalse(controller.missedTimeAway, "paused the whole time: nothing was due")
        await controller.discard()
    }

    func testMissedTimeAwayAllowsBuffersInFlight() {
        XCTAssertFalse(VoiceMemoController.missedTime(ran: 0, written: 0))
        XCTAssertFalse(VoiceMemoController.missedTime(ran: 5, written: 3.5), "within 2 s")
        XCTAssertTrue(VoiceMemoController.missedTime(ran: 5, written: 2.5))
        XCTAssertFalse(VoiceMemoController.missedTime(ran: 600, written: 545), "within a tenth")
        XCTAssertTrue(VoiceMemoController.missedTime(ran: 600, written: 530))
        XCTAssertFalse(VoiceMemoController.missedTime(ran: 60, written: 61), "more than ran is fine")
    }

    /// The system stopping the audio (a media services reset, an engine that could not restart)
    /// pauses the memo visibly; it waits for Resume, even if an interruption then ends.
    func testTheSystemStoppingTheAudioPausesUntilResume() async throws {
        let recorder = FakeRecorder()
        let controller = VoiceMemoController(recorder: recorder, transcriber: FakeTranscriber(text: "Words."), directory: { self.root })
        await controller.start()
        recorder.events.stoppedBySystem()
        XCTAssertTrue(controller.isPaused, "said on the screen: Paused — tap to resume")
        XCTAssertEqual(recorder.pauses, 1)
        recorder.events.interruptionEnded(true)
        XCTAssertTrue(controller.isPaused, "not an interruption's pause: no automatic resume")
        XCTAssertEqual(recorder.resumes, 0)
        controller.resume()
        XCTAssertFalse(controller.isPaused)
        XCTAssertEqual(recorder.resumes, 1)

        recorder.events.interrupted()
        recorder.events.stoppedBySystem()
        recorder.events.interruptionEnded(true)
        XCTAssertTrue(controller.isPaused, "a system stop during an interruption also waits for Resume")
        await controller.discard()
    }

    /// The app's recorder passes the app leaving and returning to the recorder in use.
    func testTheFallbackRecorderPassesTheBackgroundOn() async throws {
        let url = root.appendingPathComponent("memo.m4a")
        let file = FakeRecorder()
        file.writtenAway = 12
        let recorder = FallbackVoiceRecorder(primary: FailingRecorder(NSError(domain: NSOSStatusErrorDomain, code: -50)), fallback: file)
        XCTAssertNil(recorder.applicationWillEnterForeground(), "nothing recording yet")
        try await recorder.start(to: url, events: VoiceRecordingEvents())
        recorder.applicationDidEnterBackground()
        XCTAssertEqual(file.backgrounds, 1)
        XCTAssertEqual(recorder.applicationWillEnterForeground(), 12)
        _ = await recorder.stop()
    }

    /// The interruption log line: the type, iOS's reason and the resume option, from raw values.
    func testInterruptionLogLineNamesTheReason() {
        XCTAssertEqual(SystemVoiceAudioSession.interruptionSummary(type: 1, reason: 0, options: nil), "interruption began (reason 0).")
        XCTAssertEqual(SystemVoiceAudioSession.interruptionSummary(type: 1, reason: nil, options: nil), "interruption began (no reason).")
        XCTAssertEqual(SystemVoiceAudioSession.interruptionSummary(type: 0, reason: 2, options: 1),
                       "interruption ended (reason 2, should resume: true).")
        XCTAssertEqual(SystemVoiceAudioSession.interruptionSummary(type: 0, reason: nil, options: 0),
                       "interruption ended (no reason, should resume: false).")
        XCTAssertEqual(SystemVoiceAudioSession.interruptionSummary(type: nil, reason: nil, options: nil),
                       "interruption of unknown type none (no reason).")
    }

    func testInterruptionPausesVisiblyAndResumesWhenTheSystemSaysItShould() async throws {
        let recorder = FakeRecorder()
        let controller = VoiceMemoController(recorder: recorder, transcriber: FakeTranscriber(text: "Words."), directory: { self.root })
        await controller.start()

        recorder.events.interrupted()
        XCTAssertTrue(controller.isPaused)
        XCTAssertEqual(recorder.pauses, 1)
        recorder.events.interruptionEnded(true)
        XCTAssertFalse(controller.isPaused)
        XCTAssertEqual(recorder.resumes, 1)

        recorder.events.interrupted()
        recorder.events.interruptionEnded(false)
        XCTAssertTrue(controller.isPaused, "without shouldResume the writer must tap Resume")
        XCTAssertEqual(recorder.resumes, 1)
    }

    func testAudioSessionDecodesInterruptionResumeOptionOnce() {
        XCTAssertFalse(SystemVoiceAudioSession.shouldResume(nil))
        XCTAssertTrue(SystemVoiceAudioSession.shouldResume(1))
        XCTAssertFalse(SystemVoiceAudioSession.shouldResume(2))
    }

    func testIOSInfoPlistDeclaresAudioBackgroundMode() throws {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let project = tests.deletingLastPathComponent().appendingPathComponent("project.yml")
        let source = try String(contentsOf: project, encoding: .utf8)
        XCTAssertTrue(source.contains("UIBackgroundModes:"))
        XCTAssertTrue(source.contains("- audio"))
    }

    /// The engine recorder's file and buffers, with synthetic audio (never the microphone): a
    /// mono 48 kHz input is written as is, a stereo 96 kHz one converted to mono 48 kHz; the file is
    /// a readable AAC `.m4a` of the right length; the returned buffers are the analyzer's and the
    /// meter's (an RMS of a 0.5 sine is about 0.35).
    func testTheRecordingFileIsWrittenFromTapBuffers() throws {
        func sine(_ format: AVAudioFormat, seconds: Double) throws -> AVAudioPCMBuffer {
            let frames = AVAudioFrameCount(format.sampleRate * seconds)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
            buffer.frameLength = frames
            for channel in 0..<Int(format.channelCount) {
                let samples = try XCTUnwrap(buffer.floatChannelData?[channel])
                for i in 0..<Int(frames) { samples[i] = 0.5 * sin(2 * .pi * 440 * Float(i) / Float(format.sampleRate)) }
            }
            return buffer
        }
        for (rate, channels) in [(48_000.0, AVAudioChannelCount(1)), (96_000.0, AVAudioChannelCount(2))] {
            let input = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: false))
            let url = root.appendingPathComponent("\(Int(rate))-\(channels).m4a")
            let writer = try VoiceFileWriter(url: url, input: input)
            XCTAssertEqual(writer.format.channelCount, 1)
            XCTAssertEqual(writer.format.sampleRate, 48_000)
            var frames: AVAudioFramePosition = 0
            for _ in 0..<10 {
                let mono = try XCTUnwrap(writer.write(try sine(input, seconds: 0.1)))
                XCTAssertEqual(mono.format.channelCount, 1)
                XCTAssertEqual(VoiceFileWriter.rms(mono), 0.354, accuracy: 0.03)
                frames += AVAudioFramePosition(mono.frameLength)
            }
            writer.close()
            let file = try AVAudioFile(forReading: url)
            XCTAssertEqual(file.fileFormat.settings[AVFormatIDKey] as? UInt32, kAudioFormatMPEG4AAC)
            XCTAssertEqual(Double(file.length) / file.fileFormat.sampleRate, 1, accuracy: 0.1, "about a second of audio")
            XCTAssertGreaterThan(frames, 40_000)
        }
        let speech = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true))
        let mono = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false))
        let converter = try XCTUnwrap(PCMConverter(from: mono, to: speech))
        var converted = 0
        for _ in 0..<10 { converted += Int(try XCTUnwrap(converter.convert(try sine(mono, seconds: 0.1))).frameLength) }
        XCTAssertEqual(Double(converted), 16_000, accuracy: 400, "a second at the analyzer's rate (less the resampler's latency)")
    }

    /// What reached the file is counted (the log says how much was written while away); a buffer
    /// that cannot be written is counted, not silently dropped; a new input format (a microphone
    /// plugged in, the route changed) keeps writing into the same file. Synthetic audio only.
    func testTheWriterCountsWhatItWroteAndFollowsANewInput() throws {
        func tone(_ format: AVAudioFormat, seconds: Double) throws -> AVAudioPCMBuffer {
            let frames = AVAudioFrameCount(format.sampleRate * seconds)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
            buffer.frameLength = frames
            for channel in 0..<Int(format.channelCount) {
                let samples = try XCTUnwrap(buffer.floatChannelData?[channel])
                for i in 0..<Int(frames) { samples[i] = 0.25 * sin(2 * .pi * 220 * Float(i) / Float(format.sampleRate)) }
            }
            return buffer
        }
        let first = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false))
        let second = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 2, interleaved: false))
        let url = root.appendingPathComponent("follow.m4a")
        let writer = try VoiceFileWriter(url: url, input: first)
        XCTAssertEqual(writer.secondsWritten, 0)
        for _ in 0..<10 { _ = writer.write(try tone(first, seconds: 0.1)) }
        XCTAssertEqual(writer.secondsWritten, 1, accuracy: 0.001)
        try writer.follow(input: second)
        XCTAssertEqual(writer.format.sampleRate, 48_000, "the file keeps its rate")
        for _ in 0..<10 { XCTAssertNotNil(writer.write(try tone(second, seconds: 0.1))) }
        XCTAssertEqual(writer.secondsWritten, 2, accuracy: 0.05, "the new input converted into the same file")
        XCTAssertEqual(writer.failures, 0)
        writer.close()
        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(Double(file.length) / file.fileFormat.sampleRate, 2, accuracy: 0.1)

        // A write the file refuses (here: after it was closed) is counted; the buffer still feeds the meter.
        XCTAssertNotNil(writer.write(try tone(second, seconds: 0.1)))
        _ = writer.write(try tone(second, seconds: 0.1))
        XCTAssertEqual(writer.failures, 2)
        XCTAssertEqual(writer.secondsWritten, 2, accuracy: 0.05, "nothing more counted as written")
    }

    func testRecordingsOlderThanThirtyDaysArePruned() throws {
        let old = root.appendingPathComponent("2026-09-01 10.00.00.m4a"), fresh = root.appendingPathComponent("2026-10-14 10.00.00.m4a")
        let other = root.appendingPathComponent("notes.txt")
        for url in [old, fresh, other] { try Data("x".utf8).write(to: url) }
        let now = Date()
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-31 * 24 * 3600)], ofItemAtPath: old.path)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-31 * 24 * 3600)], ofItemAtPath: other.path)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-29 * 24 * 3600)], ofItemAtPath: fresh.path)
        VoiceMemoStore.prune(root, now: now)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path), "only recordings")
        XCTAssertEqual(VoiceMemoStore.keepFor, 30 * 24 * 3600)
    }

    func testFailuresAndDiscard() async throws {
        let recorder = FakeRecorder()
        let silent = VoiceMemoController(recorder: recorder, transcriber: FakeTranscriber(text: " \n"), directory: { self.root })
        silent.onTranscript = { _, _, _, _ in XCTFail("nothing to write"); return "" }
        await silent.start()
        await silent.stop()
        XCTAssertEqual(silent.stage, .failed(VoiceMemoError.nothingHeard.localizedDescription))

        let denied = FakeRecorder()
        denied.fails = true
        let noMic = VoiceMemoController(recorder: denied, transcriber: FakeTranscriber(text: "x"), directory: { self.root })
        await noMic.start()
        XCTAssertEqual(noMic.stage, .failed(VoiceMemoError.microphoneDenied.localizedDescription))

        let dropped = VoiceMemoController(recorder: recorder, transcriber: FakeTranscriber(text: "x"), directory: { self.root })
        await dropped.start()
        let url = try XCTUnwrap(dropped.recordingURL)
        await dropped.discard()
        XCTAssertEqual(dropped.stage, .idle)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "a discarded recording is deleted")

        let noJournal = VoiceMemoController(recorder: recorder, transcriber: FakeTranscriber(text: "words"), directory: { self.root })
        noJournal.onTranscript = { _, _, _, _ in throw VoiceMemoError.noJournal }
        await noJournal.start()
        await noJournal.stop()
        XCTAssertEqual(noJournal.stage, .failed(VoiceMemoError.noJournal.localizedDescription))
        XCTAssertEqual(AppShortcut.voiceMemo.display, "⌃⌘R")
    }

    /// The memo lands in the journal like a Granola recording: today's day heading, a
    /// `### Voice memo · time` title, Claude's entry, the transcript folded under it; never twice.
    /// A new day joins the project that lists the previous day.
    func testMemoBecomesTodaysJournalEntry() async throws {
        try Data("# Journal\n\n## 2026-10-01\n\nAn older day.\n".utf8).write(to: root.appendingPathComponent("journal.md"))
        let project = root.appendingPathComponent("Projects/Days/project.md")
        try FileManager.default.createDirectory(at: project.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("# Days\n\n## Notes\n- [2026-10-15](../../2026-10-15.md)\n".utf8).write(to: project)
        let ai = LibraryAIController(requestProvider: { _ in { system, input in
            let chunk = try XCTUnwrap(try JSONDecoder().decode([AIChunk].self, from: Data(input.utf8)).first)
            XCTAssertTrue(system.contains("spoken journal entry"), "the journal style, as Granola's Journal folder uses")
            let river = chunk.text.contains("beside the river")
            let point = TranscriptSummaryEngine.Point(category: "Entry",
                text: river ? "I walked beside the river and chose the next step." : "I walked to the harbor and felt clear.",
                evidence: [.init(chunkID: chunk.id, quote: river ? "walked beside the river" : "walked to the harbor")])
            return String(decoding: try JSONEncoder().encode(["points": [point]]), as: UTF8.self)
        } }, location: { $0.appendingPathComponent("support/index.json") })
        defer { ai.cancel() }
        let granola = GranolaController(clientProvider: { nil }, ledgerURL: root.appendingPathComponent("support/granola.json"))
        let model = AppModel(lock: AppLock(enabled: false), granola: granola,
                             connectionURL: { _ in self.root.appendingPathComponent("support/connections.json") }, libraryAI: ai,
                             pinsURL: { _ in self.root.appendingPathComponent("support/pins.json") })
        await model.openLibrary(root, persist: false)
        for _ in 0..<200 where model.snapshot.sheets.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(model.canRecordVoiceMemo, "a memo can go elsewhere without a journal")
        XCTAssertNotEqual(model.defaultVoiceDestination, .journal, "no journal yet")
        model.selectedSheet = "journal.md"
        model.setCurrentNoteAsJournal(true)
        XCTAssertEqual(model.journalPath, "journal.md")
        XCTAssertEqual(model.defaultVoiceDestination, .journal, "the journal open: the journal")
        model.flushSave()

        let date = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 15, hour: 13, minute: 52))!
        let line = try await model.importVoiceMemo(transcript: "So today I walked to the harbor and felt clear about the plan.", date: date)
        XCTAssertEqual(line, "Added to your journal under 2026-10-15.")
        let journal = try String(contentsOf: root.appendingPathComponent("2026-10-15.md"), encoding: .utf8)
        XCTAssertTrue(journal.hasPrefix("# 2026-10-15\n\n## Voice memo · "), journal)
        XCTAssertTrue(journal.contains("I walked to the harbor and felt clear."), "Claude's entry, in his words")
        XCTAssertTrue(journal.contains("**Me:** So today I walked to the harbor and felt clear about the plan."), "the transcript, folded")
        XCTAssertTrue(journal.contains(TranscriptFold.marker))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("journal.md"), encoding: .utf8), "# Journal\n\n## 2026-10-01\n\nAn older day.\n")
        let again = try await model.importVoiceMemo(transcript: "So today I walked to the harbor and felt clear about the plan.", date: date)
        XCTAssertEqual(again, "Already in your journal.")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("2026-10-15.md"), encoding: .utf8), journal)
        XCTAssertTrue(FileManager.default.fileExists(atPath: GranolaController.voiceLedgerURL(root).path))
        XCTAssertTrue(AppShortcut.voiceMemo.macOnly)
        XCTAssertEqual(GranolaController.voiceMemoTitle(Date(timeIntervalSince1970: 0), calendar: {
            var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 0)!; c.locale = Locale(identifier: "en_US"); return c
        }()).replacingOccurrences(of: "\u{202F}", with: " "), "Voice memo · 12:00 AM")

        try model.journalNote?.makeDaily(folder: "", dateStyle: .dotShortYear,
                                         days: ["2026-10-15": "2026-10-15.md"])
        let nextDay = calendarDate(year: 2026, month: 10, day: 16, hour: 9)
        _ = try await model.importVoiceMemo(transcript: "This morning I walked beside the river and chose the next step.", date: nextDay)
        let dailyPath = try XCTUnwrap(model.journalNote?.dailyPath(for: "2026-10-16"))
        XCTAssertNotEqual(dailyPath, "journal.md")
        XCTAssertTrue(try String(contentsOf: root.appendingPathComponent(dailyPath), encoding: .utf8)
            .contains("This morning I walked beside the river"), "voice Journal writes today's daily note")
        XCTAssertEqual(try String(contentsOf: project, encoding: .utf8),
                       "# Days\n\n## Notes\n- [2026-10-15](../../2026-10-15.md)\n- [10.16.26](../../\(dailyPath))\n",
                       "the new day joins the project that lists the previous day")
    }

    private func calendarDate(year: Int, month: Int, day: Int, hour: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }
}
