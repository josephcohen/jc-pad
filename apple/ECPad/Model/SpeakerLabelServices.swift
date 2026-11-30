import AVFoundation
import CoreML
import Foundation
import OSLog
import Speech
import VoiceSeparation

/// The words of a recording with when they were spoken: Apple's on-device `SpeechAnalyzer` with
/// the same transcription preset as `SpeechVoiceTranscriber`, plus `.audioTimeRange` on every run.
/// Reads the file from disk as it goes; nothing leaves the device. Cancelling the task stops the
/// analyzer.
struct SpeechTimedTranscriber: TimedTranscribing {
    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "voice")

    func transcribe(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [TimedRun] {
        let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) ?? Locale(identifier: "en_US")
        let preset = SpeechTranscriber.Preset.transcription
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: preset.transcriptionOptions,
                                           reportingOptions: preset.reportingOptions,
                                           attributeOptions: preset.attributeOptions.union([.audioTimeRange]))
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            Self.log.notice("Voice: downloading the speech model for \(locale.identifier, privacy: .public).")
            try await request.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let file = try AVAudioFile(forReading: url)
        let duration = max(1, Double(file.length) / file.processingFormat.sampleRate)
        return try await withTaskCancellationHandler {
            async let collected: [TimedRun] = {
                var runs: [TimedRun] = []
                for try await result in transcriber.results where result.isFinal {
                    let added = Self.runs(result.text, after: runs.last)
                    runs += added
                    if let end = added.last?.end { progress(min(1, end / duration)) }
                }
                return runs
            }()
            if let last = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            let runs = try await collected
            Self.log.notice("Voice: timed transcription of \(Int(duration), privacy: .public) s gave \(runs.count, privacy: .public) runs.")
            return runs
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    /// One result's runs, each with its time range (a run without one takes the end of the run
    /// before it). A space goes in front when neither side of the join has one, so two results
    /// never fuse their edge words.
    static func runs(_ text: AttributedString, after previous: TimedRun?) -> [TimedRun] {
        var runs: [TimedRun] = []
        for run in text.runs {
            var piece = String(text[run.range].characters)
            let before = runs.last ?? previous
            if runs.isEmpty, let previous, !(previous.text.last?.isWhitespace ?? true), !(piece.first?.isWhitespace ?? true) {
                piece = " " + piece
            }
            if let range = run[AttributeScopes.SpeechAttributes.TimeRangeAttribute.self] {
                runs.append(TimedRun(text: piece, start: range.start.seconds, end: range.end.seconds))
            } else {
                let at = before?.end ?? 0
                runs.append(TimedRun(text: piece, start: at, end: at))
            }
        }
        return runs
    }
}

/// The voices in a recording: FluidAudio's offline diarizer (`VoiceSeparation`, the app's one
/// outside package). The voice model (about 21 MB) is downloaded once into
/// `Application Support/EC Pad/Voice Model/`, inside the app's container, excluded from iCloud
/// and device backups; once it is there, nothing goes over the network.
struct FluidSpeakerDiarizer: SpeakerDiarizing {
    let directory: URL
    /// The CPU and the Neural Engine, not the GPU: the same voices and turns as `.all` on the
    /// 2026-11-24 public-audio runs at the same speed, with about half the peak memory (590 MB
    /// against 1,158 MB on the Mac), and nothing iOS forbids if the app goes to the background.
    var computeUnits: MLComputeUnits = .cpuAndNeuralEngine

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EC Pad/Voice Model", isDirectory: true)
    }

    init(directory: URL = Self.defaultDirectory) {
        self.directory = directory
    }

    func isModelPresent() -> Bool { VoiceModel.isPresent(in: directory) }

    func prepareModel(progress: @escaping @Sendable (Double) -> Void) async throws {
        guard !isModelPresent() else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var folder = directory
        try? folder.setResourceValues(excluded)
        try await VoiceModel.download(to: directory, progress: progress)
    }

    /// The embedding model and its pinned files: FluidAudio's Community-1 WeSpeaker embedding at
    /// the Hugging Face revision this release pins.
    var voiceModelVersion: String { "community1-wespeaker-256@" + VoiceModel.revision }

    func diarize(_ url: URL, speakers: Int?, progress: @escaping @Sendable (Double) -> Void) async throws -> SpeakerDiarization {
        let result = try await VoiceSeparator(modelsDirectory: directory, computeUnits: computeUnits).separate(url, speakers: speakers, progress: progress)
        return SpeakerDiarization(segments: result.segments.map { SpeakerSegment(speaker: $0.speaker, start: $0.start, end: $0.end) },
                                  voices: result.voices)
    }
}

/// The two on-device passes Label Speakers makes over a recording, in order: the voice model is
/// downloaded if this device has never had it, the words are read with their times, then the
/// voices are separated, and the words go to the voices (`SpeakerMerge.turns`). One pass at a time,
/// so the speech model and the voice model are never in memory together; the voice model is let go
/// when its pass ends. Logs counts, durations and failure codes only, never words.
struct SpeakerLabelEngine: Sendable {
    enum Step: Equatable, Sendable { case downloading, reading, separating }

    var diarizer: SpeakerDiarizing
    var transcriber: TimedTranscribing

    static var live: SpeakerLabelEngine {
        SpeakerLabelEngine(diarizer: FluidSpeakerDiarizer(), transcriber: SpeechTimedTranscriber())
    }

    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "voice")

    /// What the passes found: the turns, and each voice's embedding (by the turns' speaker ids).
    struct Result: Equatable, Sendable {
        var turns: [SpeakerTurn]
        var voices: [String: [Float]]
    }

    /// The turns of the recording at `url`, and its voices' embeddings. `report` hears each step
    /// and its progress (0…1).
    func run(_ url: URL, speakers: Int?, report: @escaping @Sendable (Step, Double) -> Void) async throws -> Result {
        let log = Self.log
        var began = ContinuousClock.now
        func lap() -> Int {
            let now = ContinuousClock.now
            defer { began = now }
            return Int((now - began) / .milliseconds(1))
        }
        if !diarizer.isModelPresent() {
            report(.downloading, 0)
            try await diarizer.prepareModel { report(.downloading, $0) }
            log.notice("Voice: the voice model was downloaded in \(lap(), privacy: .public) ms.")
        }
        try Task.checkCancellation()
        report(.reading, 0)
        let runs = try await transcriber.transcribe(url) { report(.reading, $0) }
        log.notice("Voice: read \(runs.count, privacy: .public) timed runs in \(lap(), privacy: .public) ms.")
        try Task.checkCancellation()
        report(.separating, 0)
        let found = try await diarizer.diarize(url, speakers: speakers) { report(.separating, $0) }
        let voices = Set(found.segments.map(\.speaker)).count
        log.notice("Voice: separated \(found.segments.count, privacy: .public) segments, \(voices, privacy: .public) voices, in \(lap(), privacy: .public) ms.")
        try Task.checkCancellation()
        return Result(turns: SpeakerMerge.turns(runs, segments: found.segments), voices: found.voices)
    }
}

extension VoiceMemoStore {
    /// The recording's start, from its name (`fileName(for:)`); nil for any other name.
    static func date(fromFileName name: String, calendar: Calendar = .current) -> Date? {
        guard name.hasSuffix(".m4a") else { return nil }
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return f.date(from: String(name.dropLast(4)))
    }

    /// The recordings kept in `directory`, newest first: start from the name, end from the file's
    /// modification date (it is written until Stop). Lengths are not read here.
    static func kept(in directory: URL) -> [KeptRecording] {
        guard let items = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
        return items.compactMap { url -> KeptRecording? in
            guard let start = date(fromFileName: url.lastPathComponent),
                  let end = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return nil }
            return KeptRecording(url: url, start: start, end: end)
        }
        .sorted { $0.start > $1.start }
    }

    /// The recording's length in seconds, from its header; nil when it cannot be read.
    nonisolated static func duration(_ url: URL) -> TimeInterval? {
        guard let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate > 0 else { return nil }
        return Double(file.length) / file.processingFormat.sampleRate
    }
}
