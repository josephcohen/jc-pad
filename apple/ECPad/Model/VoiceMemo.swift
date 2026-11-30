import AVFoundation
import Foundation
import Observation
import OSLog
import Speech

/// What a recording reports while it runs, on the main actor.
struct VoiceRecordingEvents {
    /// The input level, 0 (silence) … 1, about ten times a second.
    var level: @MainActor (Float) -> Void = { _ in }
    /// The live transcription: everything final so far, then the words still being recognized.
    var speech: @MainActor (_ finalized: String, _ volatile: String) -> Void = { _, _ in }
    /// The live transcription could not run (the file is transcribed after Stop instead).
    var speechFailed: @MainActor () -> Void = {}
    /// The system took the microphone (a call, Siri): the recording is paused.
    var interrupted: @MainActor () -> Void = {}
    /// The interruption ended; true means the system says recording may resume automatically.
    var interruptionEnded: @MainActor (_ shouldResume: Bool) -> Void = { _ in }
    /// The system stopped the audio (a media services reset, an engine that could not restart
    /// after a configuration change): the recording is paused until Resume.
    var stoppedBySystem: @MainActor () -> Void = {}
}

/// The iOS audio session is a lease held for the whole recording. Injected so lifecycle behavior
/// can be tested without touching the device's real microphone or audio session.
@MainActor
protocol VoiceAudioSession: AnyObject {
    func activate(events: VoiceRecordingEvents) async throws
    func reactivate() throws
    func deactivate()
}

@MainActor
final class SystemVoiceAudioSession: VoiceAudioSession {
    nonisolated private static let log = Logger(subsystem: "com.eddie.ecpad", category: "voice")
    private var observers: [NSObjectProtocol] = []

    func activate(events: VoiceRecordingEvents) async throws {
        try await MicrophoneAccess.request()
        #if os(iOS)
        removeObservers()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { note in
            let info = note.userInfo
            let type = info?[AVAudioSessionInterruptionTypeKey] as? UInt
            let reason = info?[AVAudioSessionInterruptionReasonKey] as? UInt
            let options = info?[AVAudioSessionInterruptionOptionKey] as? UInt
            Self.log.notice("Voice: \(Self.interruptionSummary(type: type, reason: reason, options: options), privacy: .public)")
            guard let type, let kind = AVAudioSession.InterruptionType(rawValue: type) else { return }
            MainActor.assumeIsolated {
                switch kind {
                case .began: events.interrupted()
                case .ended: events.interruptionEnded(Self.shouldResume(options))
                @unknown default: break
                }
            }
        })
        // Logged only: the engine follows a new route through its configuration change.
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { note in
            let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Self.log.notice("Voice: the audio route changed (reason \(reason.map(String.init) ?? "none", privacy: .public)).")
        })
        #endif
    }
    func reactivate() throws {
        #if os(iOS)
        // After a media services reset the category is gone too: set it again before activating.
        try MicrophoneAccess.configureSession()
        #endif
    }
    func deactivate() {
        removeObservers()
        MicrophoneAccess.release()
    }

    private func removeObservers() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    nonisolated static func shouldResume(_ rawOptions: UInt?) -> Bool {
        #if os(iOS)
        AVAudioSession.InterruptionOptions(rawValue: rawOptions ?? 0).contains(.shouldResume)
        #else
        // `shouldResume` is bit zero; AVAudioSession itself is unavailable on macOS.
        (rawOptions ?? 0) & 1 == 1
        #endif
    }

    /// The log line for an interruption notification, from its raw values (type 1 began, 0 ended;
    /// the reason as iOS gives it: 0 default, 2 built-in mic muted, 4 route disconnected …).
    nonisolated static func interruptionSummary(type: UInt?, reason: UInt?, options: UInt?) -> String {
        let reasonText = reason.map { "reason \($0)" } ?? "no reason"
        switch type {
        case 1: return "interruption began (\(reasonText))."
        case 0: return "interruption ended (\(reasonText), should resume: \(shouldResume(options)))."
        default: return "interruption of unknown type \(type.map(String.init) ?? "none") (\(reasonText))."
        }
    }
}

/// Records the microphone to a file and transcribes it live. `EngineVoiceRecorder` in the app; a
/// fake in tests.
@MainActor
protocol VoiceRecording: AnyObject {
    /// Starts recording to `url` (asks for microphone access the first time); `events` hears the
    /// level and the live transcription as they come.
    func start(to url: URL, events: VoiceRecordingEvents) async throws
    func pause()
    func resume() throws
    /// Stops; the file at the started url is complete when this returns. The live
    /// transcription's final words, or nil when it failed, never got going or missed a stretch
    /// in the background (the file is transcribed instead).
    func stop() async -> String?
    /// The app left the foreground while recording (iOS: the iPhone locked, another app in front).
    func applicationDidEnterBackground()
    /// The app is back in front: the seconds of audio written to the file while it was away, or
    /// nil when this recorder cannot say.
    func applicationWillEnterForeground() -> TimeInterval?
}

extension VoiceRecording {
    func applicationDidEnterBackground() {}
    func applicationWillEnterForeground() -> TimeInterval? { nil }
}

/// The words on the recording screen as they are spoken (pure): what the transcriber has
/// finalized (ink), then the words it is still recognizing (muted). `revision` changes with every
/// change; the screen scrolls to `endID` on it.
struct LiveTranscript: Equatable {
    static let endID = "voice-transcript-end"
    private(set) var finalized = ""
    private(set) var volatile = ""
    /// The live transcription could not run: the file is transcribed after Stop.
    private(set) var failed = false
    private(set) var revision = 0

    mutating func update(finalized: String, volatile: String) {
        guard finalized != self.finalized || volatile != self.volatile else { return }
        self.finalized = finalized
        self.volatile = volatile
        revision += 1
    }

    mutating func fail() { failed = true }

    /// Everything heard, trimmed.
    var text: String { (finalized + volatile).trimmingCharacters(in: .whitespacesAndNewlines) }
    var isEmpty: Bool { text.isEmpty }

    /// What the screen draws: the finalized words, then the tail, the outer spaces trimmed.
    var display: (finalized: String, volatile: String) {
        let head = String(finalized.drop(while: \.isWhitespace))
        var tail = head.isEmpty ? String(volatile.drop(while: \.isWhitespace)) : volatile
        while tail.last?.isWhitespace == true { tail.removeLast() }
        return tail.isEmpty ? (head.trimmingCharacters(in: .whitespacesAndNewlines), "") : (head, tail)
    }
}

/// The level meter's last `count` readings, newest last (pure).
struct VoiceLevels: Equatable {
    static let count = 24
    private(set) var values = [Float](repeating: 0, count: count)

    mutating func append(_ level: Float) {
        values.removeFirst()
        values.append(min(1, max(0, level)))
    }

    /// A buffer's RMS as a meter reading: -50 dB and below is silence, 0 dB full.
    static func level(rms: Float) -> Float {
        guard rms > 0 else { return 0 }
        return min(1, max(0, (20 * log10(rms) + 50) / 50))
    }
}

/// Turns a recording into text, on this device (when the live transcription could not). `SpeechVoiceTranscriber`
/// in the app; a fake in tests.
protocol VoiceTranscribing: Sendable {
    func transcribe(_ url: URL) async throws -> String
}

enum VoiceMemoError: LocalizedError {
    case microphoneDenied, speechUnavailable, nothingHeard, noJournal
    /// Neither recorder could start: the step and the system's code, so a report says where.
    case couldNotStart(step: String, code: Int)

    var errorDescription: String? {
        switch self {
        #if os(macOS)
        case .microphoneDenied: "EC Pad needs the microphone. Allow it in System Settings › Privacy & Security › Microphone."
        case .speechUnavailable: "On-device transcription isn't available for your language on this Mac."
        #else
        case .microphoneDenied: "EC Pad needs the microphone. Allow it in Settings › Privacy & Security › Microphone."
        case .speechUnavailable: "On-device transcription isn't available for your language on this device."
        #endif
        case .nothingHeard: "Nothing was heard in the recording."
        case .couldNotStart(let step, let code): "The recording couldn't start (\(step), error \(code)). Try again; if it keeps happening, restart EC Pad."
        case .noJournal: "Choose a journal first: open the note and turn on “Use this note as my journal” in Note Settings."
        }
    }
}

/// Where recordings live: `Application Support/EC Pad/Voice Memos/<library key>/`, one dated
/// `.m4a` per memo; outside the library, so notes stay plain Markdown.
enum VoiceMemoStore {
    static func directory(for library: URL) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EC Pad/Voice Memos/\(LibraryLocation.storageKey(for: library))", isDirectory: true)
    }

    /// Recordings are a safety net for a bad transcription, kept this long, then deleted.
    static let keepFor: TimeInterval = 30 * 24 * 3600

    /// Deletes recordings in `directory` older than `keepFor` (by modification date); nothing else.
    static func prune(_ directory: URL, now: Date = Date()) {
        guard let items = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for item in items where item.pathExtension == "m4a" {
            guard let modified = try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  now.timeIntervalSince(modified) > keepFor else { continue }
            try? FileManager.default.removeItem(at: item)
        }
    }

    /// "2026-10-15 13.52.07.m4a" (local time, sortable, no colons).
    static func fileName(for date: Date, calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return f.string(from: date) + ".m4a"
    }
}

/// The microphone through one `AVAudioEngine` input tap, so one input records and transcribes
/// without two clients on the microphone: each buffer is written to the file (`VoiceFileWriter`),
/// measured for the level meter and fed to `LiveSpeech` for the live transcript. Nothing leaves
/// the device.
///
/// Away from the foreground (iOS: the iPhone locked) only the file matters: the analyzer is not
/// fed, so nothing piles up and nothing depends on `SpeechAnalyzer` running in the background,
/// and Stop drops the live words for the file's (`VoiceMemoController.stop`). An engine the
/// system stops (`AVAudioEngineConfigurationChange`: a new microphone or route) is rebuilt on the
/// current input; a media services reset, or a rebuild that fails, pauses the recording
/// (`stoppedBySystem`) until Resume. Logs seconds, counts and codes (category `voice`).
@MainActor
final class EngineVoiceRecorder: VoiceRecording {
    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "voice")
    private var engine: AVAudioEngine?
    private var writer: VoiceFileWriter?
    private var speech: LiveSpeech?
    private var speechStart: Task<Void, Never>?
    private var speechReady = false
    /// The live transcription stopped part way (its words are incomplete: the file is transcribed).
    private var speechBroke = false
    /// A background stretch happened: the live words miss it.
    private var wasAway = false
    /// Seconds written when the app last left the foreground (nil: in front).
    private var writtenWhenAway: TimeInterval?
    /// Paused by the writer, an interruption or the system (a rebuilt engine stays stopped).
    private var isPaused = false
    private let speechGate = SpeechGate()
    private var events = VoiceRecordingEvents()
    /// When the engine was last rebuilt after a configuration change (a rebuild that keeps
    /// changing the configuration stops after `maxRebuilds` in `rebuildWindow`).
    private var rebuilds: [Date] = []
    private static let maxRebuilds = 3, rebuildWindow: TimeInterval = 10
    /// The engine's configuration change; iOS's media services reset.
    private var engineObserver: NSObjectProtocol?
    private var resetObserver: NSObjectProtocol?
    private let audioSession: VoiceAudioSession

    init(audioSession: VoiceAudioSession) {
        self.audioSession = audioSession
    }

    func start(to url: URL, events: VoiceRecordingEvents) async throws {
        try await audioSession.activate(events: events)
        do { try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true) }
        catch { audioSession.deactivate(); throw error }
        let engine = AVAudioEngine()
        let natural = engine.inputNode.outputFormat(forBus: 0)
        guard natural.sampleRate > 0, natural.channelCount > 0 else {
            audioSession.deactivate()
            throw VoiceMemoError.microphoneDenied
        }
        let writer: VoiceFileWriter
        do { writer = try VoiceFileWriter(url: url, input: natural) }
        catch { audioSession.deactivate(); throw error }
        let speech = LiveSpeech(onChange: { finalized, volatile in events.speech(finalized, volatile) },
                                onFailure: { [weak self] in self?.liveSpeechBroke() })
        self.events = events
        self.writer = writer
        self.speech = speech
        speechReady = false
        speechBroke = false
        wasAway = false
        writtenWhenAway = nil
        isPaused = false
        rebuilds = []
        speechGate.isOpen = true
        do {
            try startEngine(engine)
        } catch {
            writer.close()
            self.writer = nil
            self.speech = nil
            audioSession.deactivate()
            throw error
        }
        #if os(iOS)
        resetObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.mediaServicesWereReset() }
        }
        #endif
        // The model may still be downloading: the audio waits in the sink, the file is written meanwhile.
        speechStart = Task { [weak self] in
            do {
                try await speech.start(from: writer.format)
                self?.speechReady = true
            } catch {
                guard !Task.isCancelled else { return }
                Self.log.error("Voice: live transcription unavailable: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
                events.speechFailed()
            }
        }
    }

    /// Taps `engine`'s input (the file follows a changed input format) and starts it.
    private func startEngine(_ engine: AVAudioEngine) throws {
        guard let writer, let speech else { return }
        let natural = engine.inputNode.outputFormat(forBus: 0)
        guard natural.sampleRate > 0, natural.channelCount > 0 else { throw VoiceMemoError.microphoneDenied }
        try writer.follow(input: natural)
        let sink = speech.sink, level = events.level, gate = speechGate
        engine.inputNode.installTap(onBus: 0, bufferSize: 4_096, format: natural) { buffer, _ in
            guard let mono = writer.write(buffer) else { return }
            let reading = VoiceLevels.level(rms: VoiceFileWriter.rms(mono))
            DispatchQueue.main.async { MainActor.assumeIsolated { level(reading) } }
            if gate.isOpen { sink.yield(SpeechBuffer(mono)) }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            engine.inputNode.removeTap(onBus: 0)
            throw error
        }
        self.engine = engine
        engineObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.engineConfigurationChanged() }
        }
    }

    /// Stops listening to and lets go of the engine (nil: none).
    private func dropEngine() {
        if let engineObserver { NotificationCenter.default.removeObserver(engineObserver) }
        engineObserver = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    /// The system stopped the engine (a new input or route, the sample rate changed): a new engine
    /// on the current input, unless paused (Resume builds it then).
    private func engineConfigurationChanged() {
        guard engine != nil else { return }
        Self.log.notice("Voice: the audio configuration changed (\(self.writer?.secondsWritten ?? 0, format: .fixed(precision: 1), privacy: .public) s written).")
        dropEngine()
        guard !isPaused else { return }
        let now = Date()
        rebuilds = rebuilds.filter { now.timeIntervalSince($0) < Self.rebuildWindow } + [now]
        guard rebuilds.count <= Self.maxRebuilds else {
            Self.log.error("Voice: the audio configuration keeps changing (\(self.rebuilds.count, privacy: .public) times in \(Int(Self.rebuildWindow), privacy: .public) s); paused.")
            isPaused = true
            events.stoppedBySystem()
            return
        }
        do {
            try startEngine(AVAudioEngine())
            Self.log.notice("Voice: the engine restarted after the configuration change.")
        } catch {
            Self.log.error("Voice: the engine could not restart: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public); paused.")
            isPaused = true
            events.stoppedBySystem()
        }
    }

    /// Every audio object is gone (iOS `mediaServicesWereResetNotification`): paused until Resume
    /// sets the session up again and builds a new engine.
    private func mediaServicesWereReset() {
        guard writer != nil else { return }
        Self.log.error("Voice: the system's media services were reset (\(self.writer?.secondsWritten ?? 0, format: .fixed(precision: 1), privacy: .public) s written); paused until Resume.")
        if let engineObserver { NotificationCenter.default.removeObserver(engineObserver) }
        engineObserver = nil
        engine = nil   // dead after a reset: not touched again
        isPaused = true
        events.stoppedBySystem()
    }

    private func liveSpeechBroke() {
        guard speech != nil, !speechBroke else { return }
        speechBroke = true
        events.speechFailed()
    }

    func pause() {
        engine?.pause()
        isPaused = true
    }

    func resume() throws {
        #if os(iOS)
        try audioSession.reactivate()
        #endif
        if let engine { try engine.start() } else if writer != nil { try startEngine(AVAudioEngine()) }
        isPaused = false
    }

    func applicationDidEnterBackground() {
        guard let writer else { return }
        speechGate.isOpen = false
        wasAway = true
        writtenWhenAway = writer.secondsWritten
        Self.log.notice("Voice: in the background with \(writer.secondsWritten, format: .fixed(precision: 1), privacy: .public) s written (engine running: \(self.engine?.isRunning ?? false, privacy: .public), paused: \(self.isPaused, privacy: .public)).")
    }

    func applicationWillEnterForeground() -> TimeInterval? {
        guard let writer, let before = writtenWhenAway else { return nil }
        writtenWhenAway = nil
        speechGate.isOpen = true
        let away = max(0, writer.secondsWritten - before)
        Self.log.notice("Voice: back in front; \(away, format: .fixed(precision: 1), privacy: .public) s written while away, \(writer.failures, privacy: .public) write failures so far (engine running: \(self.engine?.isRunning ?? false, privacy: .public)).")
        return away
    }

    func stop() async -> String? {
        dropEngine()
        if let resetObserver { NotificationCenter.default.removeObserver(resetObserver) }
        resetObserver = nil
        if let writer {
            writer.close()
            Self.log.notice("Voice: the file holds \(writer.secondsWritten, format: .fixed(precision: 1), privacy: .public) s (\(writer.failures, privacy: .public) write failures).")
        }
        writer = nil
        defer {
            speech = nil
            speechStart = nil
            audioSession.deactivate()
        }
        guard let speech else { return nil }
        // Live words that miss a stretch are not the memo: the whole file is transcribed instead,
        // so nothing waits on what the analyzer still holds.
        guard speechReady, !wasAway, !speechBroke else {
            if wasAway || speechBroke {
                Self.log.notice("Voice: live words set aside (\(self.wasAway ? "a background stretch" : "the live transcription stopped", privacy: .public)); the file is transcribed.")
            }
            speechStart?.cancel()
            await speech.cancel()
            return nil
        }
        return await speech.finish()
    }
}

/// Whether the tap feeds the live analyzer (closed while the app is away), read on the audio thread.
final class SpeechGate: @unchecked Sendable {
    private let lock = NSLock()
    private var open = true
    var isOpen: Bool {
        get { lock.withLock { open } }
        set { lock.withLock { open = newValue } }
    }
}

/// The app's recorder: the engine (live words, level meter) and, when the engine cannot start on
/// this device, a plain file recorder (`FileVoiceRecorder`; the words come from the file after Stop).
/// A start that fails both ways names the step and the code (`VoiceMemoError.couldNotStart`).
@MainActor
final class FallbackVoiceRecorder: VoiceRecording {
    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "voice")
    private let primary: VoiceRecording
    private let fallback: VoiceRecording
    private var active: VoiceRecording?

    init(primary: VoiceRecording, fallback: VoiceRecording) {
        self.primary = primary
        self.fallback = fallback
    }

    /// The engine first, the file recorder when it cannot start.
    convenience init() {
        let session = SystemVoiceAudioSession()
        self.init(primary: EngineVoiceRecorder(audioSession: session), fallback: FileVoiceRecorder(audioSession: session))
    }

    func start(to url: URL, events: VoiceRecordingEvents) async throws {
        do {
            try await primary.start(to: url, events: events)
            active = primary
            return
        } catch VoiceMemoError.microphoneDenied {
            throw VoiceMemoError.microphoneDenied
        } catch {
            let first = error as NSError
            Self.log.error("Voice: the engine could not start (\(first.domain, privacy: .public) \(first.code, privacy: .public)); recording to a file instead.")
            try? FileManager.default.removeItem(at: url)
            do {
                try await fallback.start(to: url, events: events)
                events.speechFailed()
                active = fallback
            } catch VoiceMemoError.microphoneDenied {
                throw VoiceMemoError.microphoneDenied
            } catch {
                let second = error as NSError
                Self.log.error("Voice: the file recorder could not start either (\(second.domain, privacy: .public) \(second.code, privacy: .public)).")
                throw VoiceMemoError.couldNotStart(step: "engine \(first.code), file", code: second.code)
            }
        }
    }

    func pause() { active?.pause() }
    func resume() throws { try active?.resume() }
    func applicationDidEnterBackground() { active?.applicationDidEnterBackground() }
    func applicationWillEnterForeground() -> TimeInterval? { active?.applicationWillEnterForeground() }

    func stop() async -> String? {
        defer { active = nil }
        return await active?.stop()
    }
}

/// The plain recorder (`AVAudioRecorder`, AAC 44.1 kHz mono) with metering for the level bars and no
/// live words: the fallback when the engine cannot start.
@MainActor
final class FileVoiceRecorder: VoiceRecording {
    private var recorder: AVAudioRecorder?
    private var meter: Timer?
    private let audioSession: VoiceAudioSession

    init(audioSession: VoiceAudioSession) {
        self.audioSession = audioSession
    }

    func start(to url: URL, events: VoiceRecordingEvents) async throws {
        try await audioSession.activate(events: events)
        do { try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true) }
        catch { audioSession.deactivate(); throw error }
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ]
        let recorder: AVAudioRecorder
        do {
            recorder = try AVAudioRecorder(url: url, settings: settings)
        } catch {
            audioSession.deactivate()
            throw error
        }
        recorder.isMeteringEnabled = true
        guard recorder.record() else {
            audioSession.deactivate()
            throw VoiceMemoError.couldNotStart(step: "file recorder", code: -1)
        }
        self.recorder = recorder
        let level = events.level
        meter = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak recorder] _ in
            MainActor.assumeIsolated {
                guard let recorder, recorder.isRecording else { return }
                recorder.updateMeters()
                // dB (-160 … 0) to 0 … 1, the same scale the engine's RMS reading uses.
                let power = recorder.averagePower(forChannel: 0)
                level(VoiceLevels.level(rms: pow(10, power / 20)))
            }
        }
    }

    func pause() { recorder?.pause() }

    func resume() throws {
        #if os(iOS)
        try audioSession.reactivate()
        #endif
        guard recorder?.record() == true else { throw VoiceMemoError.couldNotStart(step: "resume", code: -1) }
    }

    func stop() async -> String? {
        meter?.invalidate()
        meter = nil
        recorder?.stop()
        recorder = nil
        audioSession.deactivate()
        return nil
    }
}

/// The recording's file: AAC, mono, at the input's sample rate (at most 48 kHz). Written from the
/// audio thread, one buffer at a time. Counts what it wrote and what it could not (the first
/// failure of a recording is logged with its code; the counts at each step of the lifecycle).
final class VoiceFileWriter: @unchecked Sendable {
    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "voice")
    /// Mono Float32 at the file's rate: what is written, measured and transcribed.
    let format: AVAudioFormat
    private let file: AVAudioFile
    /// The tap's format, and its converter to `format` (nil when it already is `format`); changed
    /// only by `follow(input:)`, under `lock` (a tap block may still be running when the engine's
    /// tap is removed, so `write` takes its own copy of the converter under the lock).
    private var input: AVAudioFormat
    private var converter: PCMConverter?
    private let lock = NSLock()
    private var framesWritten: AVAudioFramePosition = 0
    private var failed = 0

    init(url: URL, input: AVAudioFormat) throws {
        let rate = min(input.sampleRate, 48_000)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false) else {
            throw VoiceMemoError.microphoneDenied
        }
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ]
        self.input = input
        converter = try Self.converter(from: input, to: format)
        file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        self.format = format
    }

    private static func converter(from input: AVAudioFormat, to format: AVAudioFormat) throws -> PCMConverter? {
        guard input != format else { return nil }
        guard let converter = PCMConverter(from: input, to: format) else { throw VoiceMemoError.microphoneDenied }
        return converter
    }

    /// The input changed (a new microphone or route after the engine's configuration change): later
    /// buffers come in `input` and are converted into the same file.
    func follow(input: AVAudioFormat) throws {
        guard input != lock.withLock({ self.input }) else { return }
        let next = try Self.converter(from: input, to: format)
        lock.withLock {
            converter = next
            self.input = input
        }
        Self.log.notice("Voice: the input is now \(input.sampleRate, format: .fixed(precision: 0), privacy: .public) Hz, \(input.channelCount, privacy: .public) channels.")
    }

    /// Writes a tap's buffer; returns it as a mono buffer of its own (for the meter and the analyzer).
    func write(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let converter = lock.withLock { self.converter }
        guard let mono = converter.map({ $0.convert(buffer) }) ?? SpeechBuffer.copy(buffer) else {
            if converter?.lastFailed == true { fail(step: "convert", NSError(domain: NSOSStatusErrorDomain, code: -1)) }
            return nil
        }
        do {
            try file.write(from: mono)
            lock.withLock { framesWritten += AVAudioFramePosition(mono.frameLength) }
        } catch {
            fail(step: "write", error as NSError)
        }
        return mono
    }

    private func fail(step: String, _ error: NSError) {
        let count = lock.withLock { failed += 1; return failed }
        guard count == 1 else { return }
        Self.log.error("Voice: a buffer could not be written (\(step, privacy: .public): \(error.domain, privacy: .public) \(error.code, privacy: .public)); counting the rest.")
    }

    /// Seconds of audio in the file so far.
    var secondsWritten: TimeInterval { Double(lock.withLock { framesWritten }) / format.sampleRate }
    /// Buffers that could not be converted or written.
    var failures: Int { lock.withLock { failed } }

    func close() { file.close() }

    /// The root mean square of a mono buffer's samples.
    static func rms(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<Int(buffer.frameLength) { sum += samples[i] * samples[i] }
        return (sum / Float(buffer.frameLength)).squareRoot()
    }
}

/// Apple's on-device speech (`SpeechAnalyzer`, macOS 26 and iOS 26): nothing leaves the device.
/// The language model for the user's locale is downloaded by the system the first time.
struct SpeechVoiceTranscriber: VoiceTranscribing {
    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "voice")

    func transcribe(_ url: URL) async throws -> String {
        let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) ?? Locale(identifier: "en_US")
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            Self.log.notice("Voice: downloading the speech model for \(locale.identifier, privacy: .public).")
            try await request.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let file = try AVAudioFile(forReading: url)
        async let collected: String = {
            var text = ""
            for try await result in transcriber.results where result.isFinal {
                text += String(result.text.characters)
            }
            return text
        }()
        if let last = try await analyzer.analyzeSequence(from: file) {
            try await analyzer.finalizeAndFinish(through: last)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        let text = try await collected.trimmingCharacters(in: .whitespacesAndNewlines)
        Self.log.notice("Voice: transcribed \(text.count, privacy: .public) characters.")
        return text
    }
}

/// One voice memo at a time: record (the words appear live, transcribed on this device), then
/// hand them to the model, which writes them where `destination` says (read when the words are
/// ready, so the writer may change it while recording): the journal as today's entry (the way a
/// Granola recording arrives), the end of a note, or a new note. The live transcript is the memo's
/// words; only when the live transcription failed or heard nothing is the file transcribed after
/// Stop. Logs counts, codes and durations only; never the words.
@MainActor
@Observable
final class VoiceMemoController {
    static let log = Logger(subsystem: "com.eddie.ecpad", category: "voice")

    enum Stage: Equatable {
        case idle, recording, transcribing, writing, done, failed(String)
    }

    private(set) var stage: Stage = .idle { didSet { if stage != oldValue { onStageChange?(stage) } } }
    /// Told of every change of stage (Label New Recordings Automatically waits while one records).
    @ObservationIgnored var onStageChange: ((Stage) -> Void)?
    /// When the recording started (the memo's date).
    private(set) var startedAt: Date?
    /// The recording's file, from the moment it starts.
    private(set) var recordingURL: URL?
    /// The line about what was written, once it is.
    private(set) var result: String?
    /// Where the words go (the sheet's menu; `AppModel.openVoiceMemo` sets the default).
    var destination: VoiceDestination = .journal
    /// How the words are written (the Format menu; not for the journal): set for each recording
    /// (`AppModel.prepareVoiceMemo`), read with `destination` when the words are ready.
    var format: VoiceFormat = VoiceFormat.initial
    /// The writer picked `format` in the menu for this recording, so a destination chosen later
    /// does not preselect another (`AppModel.chooseVoiceDestination`). Cleared by `reset`.
    private(set) var formatChosen = false
    /// Recording, but paused (Pause, a call, the iPhone app leaving the foreground).
    private(set) var isPaused = false
    /// The app returned after a stretch where live speech may have stopped; audio never stopped.
    private(set) var isCatchingUp = false
    /// The file did not get all of the time away (the recorder wrote less than the clock ran):
    /// said on the recording screen so a lost stretch is never found only after Stop.
    private(set) var missedTimeAway = false
    /// The words so far, live.
    private(set) var transcript = LiveTranscript()
    /// The level meter.
    private(set) var levels = VoiceLevels()

    /// Called with the transcript, when it started, the audio file and the destination; writes
    /// the memo and returns a line for the sheet (throws to fail).
    @ObservationIgnored var onTranscript: ((String, Date, URL, VoiceDestination) async throws -> String)?
    @ObservationIgnored private let recorder: VoiceRecording
    @ObservationIgnored private let transcriber: VoiceTranscribing
    @ObservationIgnored private let directory: () -> URL?
    @ObservationIgnored private let now: () -> Date
    /// Where the last format picked is remembered (this device).
    @ObservationIgnored private let defaults: UserDefaults
    /// Recorded time before the current run (pauses excluded), and when that run began (nil: paused or stopped).
    @ObservationIgnored private var recordedBefore: TimeInterval = 0
    @ObservationIgnored private var runningSince: Date?
    /// Events from an earlier recording are ignored.
    @ObservationIgnored private var generation = 0
    /// A background stretch makes the complete audio file authoritative at Stop.
    @ObservationIgnored private var hasBackgroundSpeechGap = false
    /// Only an interruption-triggered pause auto-resumes on `.shouldResume`.
    @ObservationIgnored private var pausedForInterruption = false
    /// Recorded time when the app left the foreground (nil: in front).
    @ObservationIgnored private var elapsedWhenAway: TimeInterval?

    init(recorder: VoiceRecording, transcriber: VoiceTranscribing, directory: @escaping () -> URL?, now: @escaping () -> Date = Date.init,
         defaults: UserDefaults = .standard) {
        self.recorder = recorder
        self.transcriber = transcriber
        self.directory = directory
        self.now = now
        self.defaults = defaults
    }

    /// The format this device last picked (Summary before any).
    var rememberedFormat: VoiceFormat { VoiceFormat.remembered(defaults) }

    /// Label Speakers' Remember Voices on This Device (on until he turns it off; this device only). The
    /// key is the one Remember My Voice used (build 180), so his choice carries over.
    static let rememberMyVoiceKey = "ecpad.voice.rememberMyVoice"
    var rememberMyVoice: Bool {
        get { defaults.object(forKey: Self.rememberMyVoiceKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Self.rememberMyVoiceKey) }
    }

    /// Settings › Privacy › Label New Recordings Automatically (on until he turns it off; this device only).
    static let labelAutomaticallyKey = "ecpad.voice.labelAutomatically"
    var labelsNewRecordingsAutomatically: Bool {
        get { defaults.object(forKey: Self.labelAutomaticallyKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Self.labelAutomaticallyKey) }
    }

    /// The Format menu: this recording's format, remembered for the next one.
    func chooseFormat(_ format: VoiceFormat) {
        self.format = format
        formatChosen = true
        defaults.set(format.rawValue, forKey: VoiceFormat.defaultsKey)
    }

    var isBusy: Bool { stage == .transcribing || stage == .writing }
    var isRecording: Bool { stage == .recording }

    /// Time recorded so far, pauses excluded (frozen once stopped).
    func elapsed() -> TimeInterval {
        recordedBefore + (runningSince.map { max(0, now().timeIntervalSince($0)) } ?? 0)
    }

    /// "1:52".
    static func clock(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    /// Forgets a finished or failed memo so the sheet shows Record again.
    func reset() {
        guard !isBusy, stage != .recording else { return }
        stage = .idle
        startedAt = nil
        recordingURL = nil
        result = nil
        formatChosen = false
        clearRecording()
    }

    private func clearRecording() {
        isPaused = false
        isCatchingUp = false
        missedTimeAway = false
        elapsedWhenAway = nil
        transcript = LiveTranscript()
        levels = VoiceLevels()
        recordedBefore = 0
        runningSince = nil
        hasBackgroundSpeechGap = false
        pausedForInterruption = false
    }

    func start() async {
        guard stage == .idle || stage == .done || { if case .failed = stage { return true } else { return false } }() else { return }
        guard let directory = directory() else { return }
        let date = now()
        VoiceMemoStore.prune(directory, now: date)
        let url = directory.appendingPathComponent(VoiceMemoStore.fileName(for: date))
        generation += 1
        let token = generation
        clearRecording()
        result = nil
        var events = VoiceRecordingEvents()
        events.level = { [weak self] level in
            guard let self, self.generation == token, !self.isPaused else { return }
            self.levels.append(level)
        }
        events.speech = { [weak self] finalized, volatile in
            guard let self, self.generation == token else { return }
            self.transcript.update(finalized: finalized, volatile: volatile)
        }
        events.speechFailed = { [weak self] in
            guard let self, self.generation == token else { return }
            self.transcript.fail()
        }
        events.interrupted = { [weak self] in
            guard let self, self.generation == token else { return }
            guard !self.isPaused else { return }
            self.pausedForInterruption = true
            self.pause()
        }
        events.interruptionEnded = { [weak self] shouldResume in
            guard let self, self.generation == token, self.pausedForInterruption else { return }
            self.pausedForInterruption = false
            if shouldResume {
                Self.log.notice("Voice: the interruption ended; resuming.")
                self.resume()
            } else {
                Self.log.notice("Voice: the interruption ended without resume; paused until Resume.")
            }
        }
        events.stoppedBySystem = { [weak self] in
            guard let self, self.generation == token else { return }
            self.pausedForInterruption = false
            self.pause()
        }
        do {
            try await recorder.start(to: url, events: events)
            startedAt = date
            recordingURL = url
            runningSince = now()
            stage = .recording
            Self.log.notice("Voice: recording started.")
        } catch {
            stage = .failed(error.localizedDescription)
            Self.log.error("Voice: recording could not start: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
        }
    }

    /// Pause (the file and the transcript wait; the elapsed time stops).
    func pause() {
        guard stage == .recording, !isPaused else { return }
        recorder.pause()
        recordedBefore = elapsed()
        runningSince = nil
        isPaused = true
        Self.log.notice("Voice: paused.")
    }

    func resume() {
        guard stage == .recording, isPaused else { return }
        do {
            try recorder.resume()
            runningSince = now()
            isPaused = false
            Self.log.notice("Voice: resumed.")
        } catch {
            Self.log.error("Voice: could not resume: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
        }
    }

    /// Audio capture continues under iOS's audio background mode. SpeechAnalyzer is not relied on
    /// while away (the recorder stops feeding it); Stop transcribes the complete continuously
    /// written file in original order. Paused too: a resume while away records unseen.
    func applicationDidEnterBackground() {
        guard stage == .recording else { return }
        hasBackgroundSpeechGap = true
        elapsedWhenAway = elapsed()
        recorder.applicationDidEnterBackground()
        Self.log.notice("Voice: recording continued in the background (paused: \(self.isPaused, privacy: .public)).")
    }

    func applicationWillEnterForeground() {
        guard stage == .recording, let before = elapsedWhenAway else { return }
        elapsedWhenAway = nil
        isCatchingUp = true
        let ran = max(0, elapsed() - before)
        guard let written = recorder.applicationWillEnterForeground() else { return }
        if Self.missedTime(ran: ran, written: written) {
            missedTimeAway = true
            Self.log.error("Voice: \(Int(written), privacy: .public) s of \(Int(ran), privacy: .public) s away were written to the file.")
        }
    }

    /// The file is missing part of a stretch that ran `ran` seconds when only `written` reached
    /// it (beyond 2 s or a tenth, whichever is more: buffers in flight, the clock's rounding). Pure.
    nonisolated static func missedTime(ran: TimeInterval, written: TimeInterval) -> Bool {
        ran - written > max(2, ran / 10)
    }

    /// Stops the recording and writes the live words (the file transcribed only when the live
    /// transcription failed or heard nothing).
    func stop() async {
        guard stage == .recording, let url = recordingURL, let started = startedAt else { return }
        generation += 1
        recordedBefore = elapsed()
        runningSince = nil
        isPaused = false
        let live = await recorder.stop()
        Self.log.notice("Voice: recording stopped after \(Int(self.recordedBefore), privacy: .public) s.")
        if let live { transcript.update(finalized: live, volatile: "") } else { transcript.fail() }
        var step = "transcription"
        do {
            var text = (live ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty || hasBackgroundSpeechGap {
                stage = .transcribing
                let began = ContinuousClock.now
                text = try await transcriber.transcribe(url).trimmingCharacters(in: .whitespacesAndNewlines)
                Self.log.notice("Voice: the file was transcribed in \(Int((ContinuousClock.now - began) / .milliseconds(1)), privacy: .public) ms.")
                transcript.update(finalized: text, volatile: "")
                isCatchingUp = false
            } else {
                Self.log.notice("Voice: the live transcript is the memo (\(text.count, privacy: .public) characters).")
            }
            guard !text.isEmpty else { throw VoiceMemoError.nothingHeard }
            step = "writing"
            stage = .writing
            guard let onTranscript else { throw VoiceMemoError.noJournal }
            result = try await onTranscript(text, started, url, destination)
            stage = .done
        } catch {
            stage = .failed(error.localizedDescription)
            Self.log.error("Voice: memo failed at \(step, privacy: .public): \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
        }
    }

    /// Drops a recording in progress without writing it (the file is deleted).
    func discard() async {
        guard stage == .recording, let url = recordingURL else { return }
        generation += 1
        _ = await recorder.stop()
        try? FileManager.default.removeItem(at: url)
        stage = .idle
        startedAt = nil
        recordingURL = nil
        clearRecording()
    }
}
