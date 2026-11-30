import CoreML
import FluidAudio
import Foundation

/// One stretch of one voice in a recording, in seconds from its start.
public struct VoiceSegment: Sendable, Equatable {
    /// The diarizer's own id for the voice (stable within one run only).
    public let speaker: String
    public let start: Double
    public let end: Double

    public init(speaker: String, start: Double, end: Double) {
        self.speaker = speaker
        self.start = start
        self.end = end
    }
}

/// The voices of one recording: their stretches, and one speaker embedding per voice.
public struct VoiceSeparationResult: Sendable {
    /// Every stretch of every voice, in time order.
    public let segments: [VoiceSegment]
    /// Each voice's embedding (256 numbers), by its id in `segments`: the centroid of the
    /// pipeline's own WeSpeaker embeddings for that voice's cluster (`DiarizationResult.speakerDatabase`),
    /// so no second model pass. Raw, not normalized.
    public let voices: [String: [Float]]
}

/// The voice model: FluidAudio's Community-1 Core ML files (segmentation, filterbank, speaker
/// embedding, PLDA; about 21 MB) from `FluidInference/speaker-diarization-coreml` at the Hugging
/// Face revision FluidAudio pins for this release. Downloaded once into a folder the app chooses;
/// once they are all there, nothing touches the network.
public enum VoiceModel {
    /// The Hugging Face commit the files come from (FluidAudio's own pin, immutable).
    public static var revision: String { Repo.diarizer.revision }

    /// Where the files live inside `directory`.
    public static func folder(in directory: URL) -> URL {
        directory.appendingPathComponent(Repo.diarizer.folderName, isDirectory: true)
    }

    /// Every file the offline diarizer loads is there, from the pinned revision.
    public static func isPresent(in directory: URL) -> Bool {
        let folder = folder(in: directory)
        let fm = FileManager.default
        guard let marker = try? String(contentsOf: folder.appendingPathComponent(".fluidaudio-revision"), encoding: .utf8),
              marker.trimmingCharacters(in: .whitespacesAndNewlines) == revision else { return false }
        return ModelNames.OfflineDiarizer.requiredModels.allSatisfy { name in
            fm.fileExists(atPath: folder.appendingPathComponent(name).path)
        }
    }

    /// Downloads the files into `directory` (0…1 through `progress`, on any queue). Throws when
    /// the network or the server fails; a partial download resumes next time.
    public static func download(to directory: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        ModelHub.offlineMode = false
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try await ModelHub.download(.diarizer, to: directory, variant: "offline") { update in
            progress(update.fractionCompleted)
        }
    }
}

/// Speaker diarization of one recording on this device: FluidAudio's offline pipeline (pyannote
/// Community-1 segmentation, WeSpeaker embeddings, VBx clustering), told how many voices there
/// are when known. The audio never leaves the device. The models are loaded for one run and let
/// go after it, so their memory is held only while a recording is being separated.
public struct VoiceSeparator: Sendable {
    let modelsDirectory: URL
    let computeUnits: MLComputeUnits

    public init(modelsDirectory: URL, computeUnits: MLComputeUnits = .all) {
        self.modelsDirectory = modelsDirectory
        self.computeUnits = computeUnits
    }

    /// The voices in the file at `url` (any format AVFoundation reads; converted to 16 kHz mono in
    /// a temporary file and read from disk, not held in memory), in time order, with one embedding
    /// per voice. `speakers`: the number of voices, or nil to let the model decide. `progress` is
    /// 0…1 on any queue. Cancellable: the pipeline checks for cancellation between chunks.
    public func separate(_ url: URL, speakers: Int?, progress: @escaping @Sendable (Double) -> Void) async throws -> VoiceSeparationResult {
        // Present files: no download, no listing, no network at all.
        ModelHub.offlineMode = VoiceModel.isPresent(in: modelsDirectory)
        var config = OfflineDiarizerConfig()
        if let speakers { config = config.withSpeakers(exactly: speakers) }
        let models = try await OfflineDiarizerModels.load(
            from: modelsDirectory, configuration: MLModelConfigurationUtils.defaultConfiguration(computeUnits: computeUnits))
        try Task.checkCancellation()
        let manager = OfflineDiarizerManager(config: config)
        manager.initialize(models: models)
        let result = try await manager.process(url) { done, total in
            progress(total > 0 ? Double(done) / Double(total) : 0)
        }
        let segments = result.segments
            .map { VoiceSegment(speaker: $0.speakerId, start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds)) }
            .sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        let ids = Set(segments.map(\.speaker))
        return VoiceSeparationResult(segments: segments, voices: (result.speakerDatabase ?? [:]).filter { ids.contains($0.key) })
    }
}
