import AVFoundation
import Foundation
import Observation
import OSLog
import Speech

/// Live speech-to-text into a field. `LiveDictation` in the app (on the device); a fake in tests.
@MainActor
protocol DictationTranscribing: AnyObject {
    /// Starts listening (asks for the microphone the first time); `onText` gets everything heard
    /// so far, the words still being recognized included, each time it changes.
    func start(onText: @escaping @MainActor (String) -> Void) async throws
    /// Stops listening; returns the final text.
    func stop() async -> String
}

/// Dictation into the project page's box or the Claude tab's field: press the mic to listen, the
/// words appear in the field as they come (after what was already typed), press again or pause
/// for `silence` to stop; then the field is ordinary typed text (the box shows its suggestions,
/// Return asks). Esc cancels and puts the field back. Audio never leaves the device and nothing
/// is kept. Logs counts and codes only (category `voice`).
@MainActor
@Observable
final class DictationController {
    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "voice")

    /// The field: the project box, the Claude tab's, a Polish answer (question id), a margin thread's (thread id).
    enum Target: Hashable { case projectBox, claudeField, questionAnswer, polishAnswer(Int), thread(String) }

    /// The field being dictated into, while listening.
    private(set) var target: Target?
    /// Why the last dictation could not run (a fixed message), nil after a good one.
    private(set) var error: String?

    /// Reads and writes a field (`AppModel`: the box's text, the Claude field).
    @ObservationIgnored var read: (Target) -> String = { _ in "" }
    @ObservationIgnored var write: (Target, String) -> Void = { _, _ in }

    @ObservationIgnored private let transcriber: DictationTranscribing
    @ObservationIgnored private let silence: Duration
    @ObservationIgnored private var base = ""
    @ObservationIgnored private var heard = ""
    @ObservationIgnored private var lastHeard: ContinuousClock.Instant?
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    init(transcriber: DictationTranscribing, silence: Duration = .seconds(2)) {
        self.transcriber = transcriber
        self.silence = silence
    }

    func isListening(_ target: Target) -> Bool { self.target == target }

    /// The mic button: listens into `target`, or stops when it already is.
    func toggle(_ target: Target) async {
        if self.target == target { await stop(); return }
        if self.target != nil { await stop() }
        await start(target)
    }

    private func start(_ target: Target) async {
        generation += 1
        let token = generation
        self.target = target
        error = nil
        base = read(target).trimmingCharacters(in: .whitespacesAndNewlines)
        heard = ""
        lastHeard = nil
        do {
            try await transcriber.start { [weak self] text in
                guard let self, self.generation == token, self.target == target else { return }
                self.heard = text.trimmingCharacters(in: .whitespacesAndNewlines)
                self.lastHeard = .now
                self.write(target, Self.joined(self.base, self.heard))
            }
            guard generation == token else { return }
            Self.log.notice("Dictation started.")
            watchForSilence(token)
        } catch {
            guard generation == token else { return }
            self.target = nil
            self.error = (error as? VoiceMemoError)?.localizedDescription ?? "Dictation isn't available right now."
            Self.log.error("Dictation could not start: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
        }
    }

    /// Stops listening; the field keeps what was heard.
    func stop() async {
        guard let target else { return }
        generation += 1
        watcher?.cancel()
        watcher = nil
        self.target = nil
        let final = await transcriber.stop().trimmingCharacters(in: .whitespacesAndNewlines)
        let words = final.isEmpty ? heard : final
        write(target, Self.joined(base, words))
        Self.log.notice("Dictation: \(words.split(whereSeparator: \.isWhitespace).count, privacy: .public) words.")
    }

    /// Esc: stops listening and puts the field back as it was.
    func cancel() async {
        guard let target else { return }
        generation += 1
        watcher?.cancel()
        watcher = nil
        self.target = nil
        _ = await transcriber.stop()
        write(target, base)
    }

    /// Waits for the silence watcher (tests).
    func finishWatching() async { await watcher?.value }

    /// Stops once `silence` passes with nothing new heard after something was.
    private func watchForSilence(_ token: Int) {
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, self.generation == token else { return }
                if let last = self.lastHeard, ContinuousClock.now - last >= self.silence {
                    await self.stop()
                    return
                }
            }
        }
    }

    /// What was typed, then what was said, one space between.
    static func joined(_ base: String, _ heard: String) -> String {
        base.isEmpty ? heard : heard.isEmpty ? base : base + " " + heard
    }
}

/// Dictation: the microphone (`AVAudioEngine`) into `LiveSpeech`, so words show while they are
/// spoken. The audio is never written or sent anywhere.
@MainActor
final class LiveDictation: DictationTranscribing {
    private var engine: AVAudioEngine?
    private var speech: LiveSpeech?

    func start(onText: @escaping @MainActor (String) -> Void) async throws {
        try await MicrophoneAccess.request()
        let engine = AVAudioEngine()
        let natural = engine.inputNode.outputFormat(forBus: 0)
        let speech = LiveSpeech { finalized, volatile in onText(finalized + volatile) }
        try await speech.start(from: natural)
        let sink = speech.sink
        engine.inputNode.installTap(onBus: 0, bufferSize: 4_096, format: natural) { buffer, _ in
            if let copy = SpeechBuffer.copy(buffer) { sink.yield(SpeechBuffer(copy)) }
        }
        engine.prepare()
        try engine.start()
        self.engine = engine
        self.speech = speech
    }

    func stop() async -> String {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        let text = await speech?.finish() ?? ""
        speech = nil
        MicrophoneAccess.release()
        return text
    }
}

/// Microphone permission (asked the first time) and, on iOS, the recording audio session.
enum MicrophoneAccess {
    @MainActor
    static func request() async throws {
        #if os(macOS)
        var allowed = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        if !allowed, AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            allowed = await AVCaptureDevice.requestAccess(for: .audio)
        }
        guard allowed else { throw VoiceMemoError.microphoneDenied }
        #else
        var allowed = AVAudioApplication.shared.recordPermission == .granted
        if !allowed, AVAudioApplication.shared.recordPermission == .undetermined {
            allowed = await AVAudioApplication.requestRecordPermission()
        }
        guard allowed else { throw VoiceMemoError.microphoneDenied }
        try configureSession()
        #endif
    }

    #if os(iOS)
    /// Play-and-record, as Apple's SpeechAnalyzer sample configures it: an AVAudioEngine input tap
    /// under the record-only category failed on a real iPhone with OSStatus -50 (2026-10-16),
    /// while the Simulator accepted it. Also a resume's: a media services reset clears the category.
    static func configureSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .spokenAudio, options: [.defaultToSpeaker])
        try session.setActive(true)
    }
    #endif

    /// iOS: lets other audio resume.
    static func release() {
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }
}

/// One microphone buffer on its way from the audio thread to the analyzer.
struct SpeechBuffer: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
    init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }

    /// A copy of a tap's buffer (the engine reuses its own once the tap returns).
    nonisolated static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard buffer.frameLength > 0,
              let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return nil }
        copy.frameLength = buffer.frameLength
        let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
        let target = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (from, to) in zip(source, target) {
            guard let bytes = from.mData, let into = to.mData else { continue }
            memcpy(into, bytes, Int(min(from.mDataByteSize, to.mDataByteSize)))
        }
        return copy
    }
}

/// Apple's on-device speech (`SpeechAnalyzer` + `SpeechTranscriber` with volatile results) fed
/// live: buffers sent to `sink` (from the audio thread, in the format given to `start`) are
/// converted to the analyzer's format and analyzed; `onChange` gets everything final so far and
/// the words still being recognized, each time they change. Buffers sent before `start` finishes
/// (the speech model may still be downloading) wait in `sink`, so the first words are not lost.
/// Shared by Dictation and the voice memo recorder. Nothing leaves the device. Results that stop
/// with an error are logged (domain and code) and reported to `onFailure`.
@MainActor
final class LiveSpeech {
    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "voice")
    nonisolated let sink: AsyncStream<SpeechBuffer>.Continuation
    private let source: AsyncStream<SpeechBuffer>
    private let onChange: @MainActor (_ finalized: String, _ volatile: String) -> Void
    private let onFailure: @MainActor () -> Void
    private var analyzer: SpeechAnalyzer?
    private var results: Task<Void, Never>?
    private var pump: Task<Void, Never>?
    private(set) var finalized = ""
    private(set) var volatile = ""

    init(onChange: @escaping @MainActor (_ finalized: String, _ volatile: String) -> Void,
         onFailure: @escaping @MainActor () -> Void = {}) {
        (source, sink) = AsyncStream<SpeechBuffer>.makeStream(bufferingPolicy: .unbounded)
        self.onChange = onChange
        self.onFailure = onFailure
    }

    /// Readies the model for the user's language (downloaded by the system the first time) and
    /// starts analyzing what `sink` receives in `natural`'s format.
    func start(from natural: AVAudioFormat) async throws {
        let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) ?? Locale(identifier: "en_US")
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        try Task.checkCancellation()
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]),
              let converter = PCMConverter(from: natural, to: format) else { throw VoiceMemoError.speechUnavailable }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        try await analyzer.prepareToAnalyze(in: format)
        try Task.checkCancellation()
        results = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    guard let self else { return }
                    let text = String(result.text.characters)
                    if result.isFinal { self.finalized += text; self.volatile = "" } else { self.volatile = text }
                    self.onChange(self.finalized, self.volatile)
                }
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                Self.log.error("Voice: the live transcription stopped: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
                self?.onFailure()
            }
        }
        let (input, feed) = AsyncStream<AnalyzerInput>.makeStream()
        let source = self.source
        pump = Task.detached {
            for await item in source {
                if let converted = converter.convert(item.buffer) { feed.yield(AnalyzerInput(buffer: converted)) }
            }
            feed.finish()
        }
        self.analyzer = analyzer
        try await analyzer.start(inputSequence: input)
    }

    /// No more audio: analyzes what is left; returns everything heard.
    func finish() async -> String {
        sink.finish()
        await pump?.value
        pump = nil
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
        analyzer = nil
        await results?.value
        results = nil
        return finalized + volatile
    }

    /// Drops the audio and the analysis (a `start` still in progress is the caller's to cancel).
    func cancel() async {
        sink.finish()
        pump?.cancel()
        pump = nil
        await analyzer?.cancelAndFinishNow()
        analyzer = nil
        results?.cancel()
        results = nil
    }
}

/// Buffers from one PCM format into another (the analyzer's, the recording's), on one thread at a time.
final class PCMConverter: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let format: AVAudioFormat
    private let ratio: Double
    /// The last `convert` failed (an error, not a resampler holding its first frames back).
    private(set) var lastFailed = false

    init?(from natural: AVAudioFormat, to format: AVAudioFormat) {
        guard let converter = AVAudioConverter(from: natural, to: format) else { return nil }
        self.converter = converter
        self.format = format
        ratio = format.sampleRate / natural.sampleRate
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 1
        guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var supplied = false
        var error: NSError?
        converter.convert(to: converted, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        lastFailed = error != nil
        return error == nil && converted.frameLength > 0 ? converted : nil
    }
}
