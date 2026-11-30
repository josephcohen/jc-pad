import Foundation
import XCTest

/// How well a remembered voice is recognized, measured on PUBLIC audio only (2026-11-25): two-speaker
/// recordings built from the AMI meetings IS1009a–d (the same four speakers in every meeting), each
/// once from the speakers' own headsets and once from the single far-field table microphone. Every
/// recording goes through the app's own voice pass (`FluidSpeakerDiarizer`, told 2 voices); each
/// voice found is named by the reference speaker it overlaps most. Then it reports:
///  - cosine similarity of one speaker's voice across recordings (different meetings and partners,
///    close and far microphone) against every pair of different speakers;
///  - recognition as the app does it (`VoiceprintMath`): each speaker in turn plays the owner, the
///    recordings are labelled in meeting order, he picks himself each time (a correction replaces
///    the print), and every recognition is counted right, wrong or none (asked).
/// Skipped unless `ECPAD_VOICEPRINT_MANIFEST` (the `manifest.json` written by the build script) and
/// `ECPAD_SPEAKERS_MODELS` are given (xcodebuild passes `TEST_RUNNER_…`); `ECPAD_VOICEPRINT_OUT`
/// optionally receives every voice's embedding as JSON (public audio only).
final class VoiceprintRealRunTests: XCTestCase {
    struct Recording: Decodable {
        let file, rttm, meeting, condition: String
        let speakers: [String]
    }

    struct Voice: Codable {
        let recording, meeting, condition, speaker: String
        let embedding: [Float]
    }

    func testRecognitionOnPublicAudio() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let manifestPath = environment["ECPAD_VOICEPRINT_MANIFEST"], let models = environment["ECPAD_SPEAKERS_MODELS"] else {
            throw XCTSkip("set ECPAD_VOICEPRINT_MANIFEST and ECPAD_SPEAKERS_MODELS to measure on public audio")
        }
        let manifest = URL(fileURLWithPath: manifestPath)
        let folder = manifest.deletingLastPathComponent()
        let recordings = try JSONDecoder().decode([Recording].self, from: Data(contentsOf: manifest))
        let diarizer = FluidSpeakerDiarizer(directory: URL(fileURLWithPath: models))
        var voices: [Voice] = []
        for recording in recordings {
            let found = try await diarizer.diarize(folder.appendingPathComponent(recording.file), speakers: 2) { _ in }
            let reference = try SpeakerLabelRealRunTests.reference(folder.appendingPathComponent(recording.rttm), upTo: .infinity)
            for (id, embedding) in found.voices {
                // The reference speaker this voice's stretches overlap most.
                var overlap: [String: Double] = [:]
                for segment in found.segments where segment.speaker == id {
                    for ref in reference {
                        let shared = min(segment.end, ref.end) - max(segment.start, ref.start)
                        if shared > 0 { overlap[ref.speaker, default: 0] += shared }
                    }
                }
                guard let speaker = overlap.max(by: { $0.value < $1.value })?.key else { continue }
                voices.append(Voice(recording: recording.file, meeting: recording.meeting, condition: recording.condition,
                                    speaker: speaker, embedding: embedding))
            }
            print("VOICEPRINT-RUN \(recording.file) voices=\(found.voices.count)")
        }
        if let out = environment["ECPAD_VOICEPRINT_OUT"] {
            try JSONEncoder().encode(voices).write(to: URL(fileURLWithPath: out))
        }
        XCTAssertFalse(voices.isEmpty)
        Self.reportSimilarities(voices)
        Self.reportRecognition(voices, recordings: recordings)
    }

    /// Same speaker across recordings (by microphone pairing) against different speakers.
    static func reportSimilarities(_ voices: [Voice]) {
        var groups: [String: [Double]] = [:]
        for (i, a) in voices.enumerated() {
            for b in voices[(i + 1)...] where a.recording != b.recording {
                let mics = [a.condition, b.condition].sorted().joined(separator: "-")
                let key: String
                if a.speaker == b.speaker {
                    key = "same speaker, " + (a.meeting == b.meeting ? "same meeting, " : "other meeting, ") + mics
                } else {
                    key = "different speakers, " + mics
                }
                groups[key, default: []].append(VoiceprintMath.cosine(a.embedding, b.embedding))
            }
        }
        for key in groups.keys.sorted() {
            let values = groups[key]!.sorted()
            func at(_ q: Double) -> Double { values[min(values.count - 1, Int(Double(values.count - 1) * q))] }
            print(String(format: "VOICEPRINT-SIM %@: n=%d min=%.3f p05=%.3f median=%.3f p95=%.3f max=%.3f",
                         key, values.count, values.first!, at(0.05), at(0.5), at(0.95), values.last!))
        }
    }

    /// Each speaker as the owner, recordings in meeting order, under the app's rules.
    static func reportRecognition(_ voices: [Voice], recordings: [Recording]) {
        let scenarios: [(String, (Recording) -> Bool)] = [
            ("headset only", { $0.condition == "ihm" }),
            ("far-field only", { $0.condition == "sdm" }),
            ("headset then far-field", { _ in true }),
        ]
        for (name, include) in scenarios {
            var right = 0, wrong = 0, asked = 0
            let ordered = recordings.filter(include).sorted { ($0.condition, $0.meeting, $0.file) < ($1.condition, $1.meeting, $1.file) }
            for owner in Set(voices.map(\.speaker)).sorted() {
                var print: RememberedVoice?
                for recording in ordered where recording.speakers.contains(owner) {
                    let here = voices.filter { $0.recording == recording.file }
                    guard let mine = here.first(where: { $0.speaker == owner }) else { continue }
                    var embeddings: [String: [Float]] = [:]
                    for (index, voice) in here.enumerated() { embeddings[voice.speaker + "#\(index)"] = voice.embedding }
                    let recognized = print.flatMap { print in VoiceprintMath.assign(embeddings, to: [print]).first?.key }
                    let correct = recognized.map { $0.hasPrefix(owner + "#") }
                    if print != nil {
                        switch correct {
                        case true?: right += 1
                        case false?: wrong += 1
                        case nil: asked += 1
                        }
                    }
                    print = print?.learning(mine.embedding, restart: correct == false, now: Date())
                        ?? RememberedVoice(id: UUID(), name: "", isMe: true, vector: VoiceprintMath.normalized(mine.embedding), count: 1, updated: Date())
                }
            }
            Swift.print("VOICEPRINT-RECOGNITION \(name): threshold=\(VoiceprintMath.threshold) margin=\(VoiceprintMath.margin) right=\(right) wrong=\(wrong) asked=\(asked)")
        }
    }
}
