import Foundation
#if os(iOS)
@testable import EC_Pad
#endif

/// Label Speakers' synthetic session and fake passes, shared by the Mac tests and the iPhone's
/// hosted snapshots: a short two-voice conversation with times, a diarizer and a transcriber that
/// answer from it (or hold a pass open, for the progress step), and sessions at each step.
enum SpeakerLabelFixture {
    static let lines: [(String, String, Double, Double)] = [
        ("A", "I had a hard week at work.", 0, 2.5),
        ("B", "What made it hard for you?", 3, 4.6),
        ("A", "The deadlines, mostly. And I slept badly most nights.", 5, 8),
        ("B", "Mm.", 8.2, 8.5),
        ("A", "So I felt tired all the time and short with everyone.", 8.8, 11),
        ("B", "Tell me more about the sleep.", 11.5, 13.5),
    ]

    /// Words with times, one run per word (a leading space on all but the first), and the segments
    /// of the voices that spoke them: `(speaker, sentence, start, end)`, the words spread evenly.
    static func conversation(_ lines: [(String, String, Double, Double)] = lines) -> (runs: [TimedRun], segments: [SpeakerSegment]) {
        var runs: [TimedRun] = [], segments: [SpeakerSegment] = []
        for (speaker, sentence, start, end) in lines {
            let words = sentence.split(separator: " ").map(String.init)
            let step = (end - start) / Double(words.count)
            for (index, word) in words.enumerated() {
                runs.append(TimedRun(text: (runs.isEmpty ? "" : " ") + word, start: start + step * Double(index), end: start + step * Double(index + 1)))
            }
            segments.append(SpeakerSegment(speaker: speaker, start: start - 0.05, end: end + 0.05))
        }
        return (runs, segments)
    }

    static let tidied = "I had a hard week at work. The deadlines, mostly.\n\nSo I felt tired."
    static var allWords: String { lines.map(\.1).joined(separator: " ") }
    static func memoNote(title: String = "Hard week, poor sleep") -> String {
        VoiceNoteEngine.note(title: title, body: VoiceNoteEngine.body(words: tidied, transcript: allWords))
    }

    /// The conversation's turns as Label Speakers writes them, A as Me and B as Therapist.
    static var labelled: [GranolaTranscriptEntry] {
        lines.map { GranolaTranscriptEntry(text: $0.1, speaker: $0.0 == "A" ? "Me" : "Therapist") }
    }

    struct FakeDiarizer: SpeakerDiarizing {
        var present = true
        var segments: [SpeakerSegment]
        var failure: Int?
        /// Each voice's embedding (none by default).
        var voices: [String: [Float]] = [:]
        var voiceModelVersion = FakeDiarizer.version
        static let version = "fake-voices-1"
        func isModelPresent() -> Bool { present }
        func prepareModel(progress: @escaping @Sendable (Double) -> Void) async throws { progress(1) }
        func diarize(_ url: URL, speakers: Int?, progress: @escaping @Sendable (Double) -> Void) async throws -> SpeakerDiarization {
            if let failure { throw NSError(domain: "Fake", code: failure) }
            progress(0.5)
            await Task.yield()
            progress(1)
            return SpeakerDiarization(segments: segments, voices: voices)
        }
    }

    /// Synthetic 8-number "voices": A (the owner), B (someone else, far from A), and A heard
    /// another day (close to A). Unit length is not assumed anywhere.
    static let voiceA: [Float] = [0.9137, 0.1071, 0.3113, 0.0047, 0.2071, 0.1031, 0.0023, 0.1013]
    static let voiceB: [Float] = [0.1171, 0.8237, 0.0031, 0.4147, 0.0029, 0.2113, 0.3071, 0.0011]
    static let voiceAAgain: [Float] = [0.8537, 0.1517, 0.3271, 0.0213, 0.1837, 0.1019, 0.0513, 0.1003]

    /// The engine over the conversation with voice embeddings for A and B.
    static func engine(voices: [String: [Float]], version: String = FakeDiarizer.version) -> SpeakerLabelEngine {
        let conversation = conversation()
        return SpeakerLabelEngine(diarizer: FakeDiarizer(segments: conversation.segments, voices: voices, voiceModelVersion: version),
                                  transcriber: FakeTranscriber(runs: conversation.runs))
    }

    /// Answers with `runs`; with `hold`, reports `hold` and waits until cancelled (the progress step).
    struct FakeTranscriber: TimedTranscribing {
        var runs: [TimedRun]
        var hold: Double?
        func transcribe(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [TimedRun] {
            if let hold {
                progress(hold)
                try await Task.sleep(for: .seconds(3600))
            }
            progress(1)
            return runs
        }
    }

    static func engine(hold: Double? = nil) -> SpeakerLabelEngine {
        let conversation = conversation()
        return SpeakerLabelEngine(diarizer: FakeDiarizer(segments: conversation.segments),
                                  transcriber: FakeTranscriber(runs: conversation.runs, hold: hold))
    }
}
