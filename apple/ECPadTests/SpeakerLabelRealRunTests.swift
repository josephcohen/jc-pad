import Foundation
import XCTest
#if os(iOS)
@testable import EC_Pad
#endif

/// One REAL Label Speakers pass through the app's own code (`SpeakerLabelEngine.live`'s parts:
/// FluidAudio's diarizer from the `VoiceSeparation` package and `SpeechAnalyzer` with time
/// ranges, then `SpeakerMerge`), on PUBLIC audio only. Skipped unless the runner is given:
///   `ECPAD_SPEAKERS_AUDIO`  a recording (an `.m4a` like the app's own),
///   `ECPAD_SPEAKERS_MODELS` a folder holding `speaker-diarization-coreml/` (else the app's own
///                           Application Support folder, downloading the model if missing),
///   `ECPAD_SPEAKERS_RTTM`   optional: the reference speaker turns, to measure agreement,
///   `ECPAD_SPEAKERS_COUNT`  optional: the number of voices (default 2; 0 = not sure),
///   `ECPAD_SPEAKERS_OFFSET` optional: where the clip starts in the reference's recording (s),
///   `ECPAD_SPEAKERS_PRINT`  optional: print the turns (public audio only).
/// (xcodebuild passes `TEST_RUNNER_ECPAD_SPEAKERS_…` through.) Prints one `SPEAKERS-REAL` line:
/// voices, turns, words, time per pass, peak memory footprint, and agreement with the reference;
/// and one `SPEAKERS-SIM` line: the voices' pairwise similarity before the same-person join
/// (`SpeakerMerge.joiningSameVoices`) and how many voices remain after it.
/// `testSameVoiceOnPublicAudio` does the `SPEAKERS-SIM` part for many recordings in one run:
///   `ECPAD_SAMEVOICE_LIST`  a text file, one recording per line: `<count> <path> [<rttm>]` (count 0 =
///                           not sure; with an RTTM, each voice's reference speaker is printed too),
/// with `ECPAD_SPEAKERS_MODELS` as above.
/// Shared by the Mac tests and the iPhone Simulator's hosted tests.
final class SpeakerLabelRealRunTests: XCTestCase {
    func testARealRecording() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let audio = environment["ECPAD_SPEAKERS_AUDIO"] else { throw XCTSkip("set ECPAD_SPEAKERS_AUDIO to run on real audio") }
        let url = URL(fileURLWithPath: audio)
        let models = environment["ECPAD_SPEAKERS_MODELS"].map { URL(fileURLWithPath: $0) } ?? FluidSpeakerDiarizer.defaultDirectory
        let count = environment["ECPAD_SPEAKERS_COUNT"].flatMap(Int.init) ?? 2
        var diarizer = FluidSpeakerDiarizer(directory: models)
        switch environment["ECPAD_SPEAKERS_UNITS"] {
        case "ane": diarizer.computeUnits = .cpuAndNeuralEngine
        case "all": diarizer.computeUnits = .all
        case "cpu": diarizer.computeUnits = .cpuOnly
        case "gpu": diarizer.computeUnits = .cpuAndGPU
        default: break
        }
        let engine = SpeakerLabelEngine(diarizer: diarizer, transcriber: SpeechTimedTranscriber())
        let hadModel = diarizer.isModelPresent()

        let clock = StepClock()
        let sampler = FootprintSampler()
        let before = FootprintSampler.now()
        sampler.start()
        let began = Date()
        let result = try await engine.run(url, speakers: count == 0 ? nil : count) { step, _ in clock.mark(step) }
        let turns = result.turns
        let total = Date().timeIntervalSince(began)
        let peak = sampler.stop()
        clock.mark(nil)

        let voices = SpeakerSummaries.summaries(turns)
        print(Self.similarityLine(result, file: url.lastPathComponent, told: count))
        let words = turns.reduce(0) { $0 + $1.words }
        let duration = VoiceMemoStore.duration(url) ?? 0
        var line = "SPEAKERS-REAL file=\(url.lastPathComponent) length=\(Int(duration))s told=\(count) units=\(environment["ECPAD_SPEAKERS_UNITS"] ?? "ane") model=\(hadModel ? "present" : "downloaded")"
        line += " voices=\(voices.count) turns=\(turns.count) words=\(words)"
        line += " shares=\(voices.map { String(format: "%.2f", $0.share) }.joined(separator: "/"))"
        line += " " + clock.summary + String(format: " total=%.1fs", total)
        line += String(format: " footprint_before=%.0fMB peak=%.0fMB", FootprintSampler.megabytes(before), FootprintSampler.megabytes(peak))
        if let rttm = environment["ECPAD_SPEAKERS_RTTM"] {
            let offset = environment["ECPAD_SPEAKERS_OFFSET"].flatMap(Double.init) ?? 0
            let reference = try Self.reference(URL(fileURLWithPath: rttm), from: offset, upTo: duration)
            let agreement = Self.agreement(turns, reference: reference)
            line += String(format: " agreement=%.1f%% covered_words=%.0f", agreement.share * 100, agreement.covered)
            line += " ref_turns=\(Self.referenceTurns(reference)) ref_voices=\(Set(reference.map(\.speaker)).count)"
        }
        print(line)
        // Public audio only: its turns may be printed to compare by eye.
        if environment["ECPAD_SPEAKERS_PRINT"] != nil {
            for turn in turns { print(String(format: "SPEAKERS-TURN %7.1f-%7.1f %@: %@", turn.start, turn.end, turn.speaker, turn.text)) }
        }
        XCTAssertGreaterThan(words, 0)
        XCTAssertGreaterThanOrEqual(voices.count, 1)
        XCTAssertEqual(turns.map(\.text).joined(separator: " "), TranscriptFold.normalized(turns.map(\.text).joined(separator: " ")))
    }

    func testSameVoiceOnPublicAudio() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let list = environment["ECPAD_SAMEVOICE_LIST"] else { throw XCTSkip("set ECPAD_SAMEVOICE_LIST to measure on public audio") }
        let models = environment["ECPAD_SPEAKERS_MODELS"].map { URL(fileURLWithPath: $0) } ?? FluidSpeakerDiarizer.defaultDirectory
        let engine = SpeakerLabelEngine(diarizer: FluidSpeakerDiarizer(directory: models), transcriber: SpeechTimedTranscriber())
        for line in try String(contentsOfFile: list, encoding: .utf8).split(separator: "\n") {
            let fields = line.split(separator: " ").map(String.init)
            guard fields.count >= 2, let count = Int(fields[0]) else { continue }
            let url = URL(fileURLWithPath: fields[1])
            let result = try await engine.run(url, speakers: count == 0 ? nil : count) { _, _ in }
            var printed = Self.similarityLine(result, file: url.lastPathComponent, told: count)
            if fields.count >= 3 {
                // Each voice's reference speaker: the one its turns overlap most.
                let reference = try Self.reference(URL(fileURLWithPath: fields[2]), upTo: .infinity)
                var overlap: [String: [String: Double]] = [:]
                for turn in result.turns {
                    for segment in reference {
                        let shared = min(turn.end, segment.end) - max(turn.start, segment.start)
                        if shared > 0 { overlap[turn.speaker, default: [:]][segment.speaker, default: 0] += shared }
                    }
                }
                printed += " refs=" + overlap.keys.sorted().map { id in
                    "\(id)=\(overlap[id]!.max { $0.value < $1.value }!.key)" }.joined(separator: ",")
            }
            print(printed)
        }
    }

    /// The voices with words before the same-person join, their shares, every pair's cosine
    /// similarity, and the number of voices after the join as the sheet applies it.
    static func similarityLine(_ result: SpeakerLabelEngine.Result, file: String, told: Int) -> String {
        let voices = SpeakerSummaries.summaries(result.turns)
        let spoken = voices.map(\.id).filter { !(result.voices[$0] ?? []).isEmpty }
        var pairs: [String] = []
        for (i, a) in spoken.enumerated() {
            for b in spoken[(i + 1)...] {
                pairs.append(String(format: "%@-%@:%.3f", a, b, VoiceprintMath.cosine(result.voices[a]!, result.voices[b]!)))
            }
        }
        let joined = SpeakerMerge.joiningSameVoices(result.turns, voices: result.voices)
        return "SPEAKERS-SIM file=\(file) told=\(told) voices=\(voices.count)"
            + " shares=\(voices.map { String(format: "%.2f", $0.share) }.joined(separator: "/"))"
            + " pairs=\(pairs.joined(separator: ",")) after=\(SpeakerSummaries.summaries(joined.turns).count) threshold=\(SpeakerMerge.sameVoice)"
    }

    /// When each pass began, and each pass's own peak footprint.
    final class StepClock: @unchecked Sendable {
        private let lock = NSLock()
        private var marks: [(name: String, at: Date)] = []
        private var peaks: [UInt64] = []
        private var sampler: FootprintSampler?

        func mark(_ step: SpeakerLabelEngine.Step?) {
            lock.lock()
            defer { lock.unlock() }
            let name = step.map { "\($0)" } ?? "end"
            guard marks.last?.name != name else { return }
            if let sampler { peaks.append(sampler.stop()) }
            marks.append((name, Date()))
            sampler = step == nil ? nil : FootprintSampler()
            sampler?.start()
        }

        var summary: String {
            lock.lock()
            defer { lock.unlock() }
            return zip(zip(marks, marks.dropFirst()), peaks).map { pair, peak in
                String(format: "%@=%.1fs/%.0fMB", pair.0.name, pair.1.at.timeIntervalSince(pair.0.at), FootprintSampler.megabytes(peak))
            }.joined(separator: " ")
        }
    }

    /// The reference's speaker segments inside the clip that starts `offset` seconds into the
    /// reference's recording and lasts `limit` seconds, in the clip's time, cut at its edges.
    static func reference(_ url: URL, from offset: Double = 0, upTo limit: Double) throws -> [SpeakerSegment] {
        try String(contentsOf: url, encoding: .utf8).split(separator: "\n").compactMap { line -> SpeakerSegment? in
            let fields = line.split(separator: " ")
            guard fields.count >= 8, fields[0] == "SPEAKER", let start = Double(fields[3]), let length = Double(fields[4]),
                  start - offset < limit, start + length - offset > 0 else { return nil }
            return SpeakerSegment(speaker: String(fields[7]), start: max(0, start - offset), end: min(limit, start + length - offset))
        }
    }

    /// Reference turns: consecutive segments of one speaker merged.
    static func referenceTurns(_ reference: [SpeakerSegment]) -> Int {
        let sorted = reference.sorted { $0.start < $1.start }
        return zip(sorted, sorted.dropFirst()).filter { $0.speaker != $1.speaker }.count + (sorted.isEmpty ? 0 : 1)
    }

    /// The share of words (each turn's words spread evenly over its time) whose voice, under the
    /// best one-to-one naming of voices to reference speakers, is the reference speaker speaking
    /// then; words where the reference has nobody are left out (`covered`: the words counted).
    static func agreement(_ turns: [SpeakerTurn], reference: [SpeakerSegment]) -> (share: Double, covered: Double) {
        var weight: [String: [String: Double]] = [:]
        var covered = 0.0
        for turn in turns {
            let span = max(0.001, turn.end - turn.start)
            var shares: [String: Double] = [:]
            for segment in reference {
                let shared = min(turn.end, segment.end) - max(turn.start, segment.start)
                if shared > 0 { shares[segment.speaker, default: 0] += shared }
            }
            let heard = shares.values.reduce(0, +)
            guard heard > 0 else { continue }
            let words = Double(turn.words) * min(1, heard / span)
            covered += words
            for (speaker, time) in shares { weight[turn.speaker, default: [:]][speaker, default: 0] += words * time / heard }
        }
        let hypotheses = Array(weight.keys), references = Array(Set(reference.map(\.speaker)))
        var best = 0.0
        func search(_ index: Int, _ used: Set<String>, _ sum: Double) {
            guard index < hypotheses.count else { best = max(best, sum); return }
            search(index + 1, used, sum)
            for name in references where !used.contains(name) {
                search(index + 1, used.union([name]), sum + (weight[hypotheses[index]]?[name] ?? 0))
            }
        }
        search(0, [], 0)
        return (covered > 0 ? best / covered : 0, covered)
    }
}
