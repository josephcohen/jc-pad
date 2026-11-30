import Foundation

/// Label Speakers (2026-11-24, Eddie: a two-person session recorded on one iPhone microphone should
/// say who said what). Two on-device passes over a kept recording: Apple's `SpeechAnalyzer` gives the
/// words with when they were spoken (`TimedTranscribing`), FluidAudio's offline diarizer gives the
/// stretches of each voice (`SpeakerDiarizing`, the app's one outside package); `SpeakerMerge` puts
/// each run of words with the voice that overlaps it most and makes turns. Everything here is pure
/// and tested with fakes; nothing leaves the device.

/// One stretch of one voice, seconds from the recording's start. `speaker` is the diarizer's id.
struct SpeakerSegment: Equatable, Sendable {
    let speaker: String
    let start: Double
    let end: Double
}

/// A run of words (a word, or a few) and when it was spoken. `text` keeps its own spacing; the
/// runs of a recording, joined, are its whole transcript.
struct TimedRun: Equatable, Sendable {
    let text: String
    let start: Double
    let end: Double
}

/// A recording's voices: their stretches, and one speaker embedding per voice (by speaker id;
/// plain numbers, comparable with `VoiceprintMath.cosine` only within one `SpeakerDiarizing.voiceModelVersion`).
struct SpeakerDiarization: Equatable, Sendable {
    var segments: [SpeakerSegment]
    var voices: [String: [Float]] = [:]
}

/// Separates the voices in a recording. FluidAudio's offline pipeline in the app; a fake in tests.
protocol SpeakerDiarizing: Sendable {
    /// Names the model that makes the voice embeddings: a stored voiceprint from another model is
    /// never compared (`Voiceprint.version`).
    var voiceModelVersion: String { get }
    /// The voice model is on this device (no download needed).
    func isModelPresent() -> Bool
    /// Downloads the voice model when it is missing (`progress` 0…1, any queue); nothing when present.
    func prepareModel(progress: @escaping @Sendable (Double) -> Void) async throws
    /// The voices in the file, in time order, with each voice's embedding. `speakers`: how many,
    /// or nil to let the model decide.
    func diarize(_ url: URL, speakers: Int?, progress: @escaping @Sendable (Double) -> Void) async throws -> SpeakerDiarization
}

/// The words of a recording with their times. `SpeechTimedTranscriber` in the app; a fake in tests.
protocol TimedTranscribing: Sendable {
    func transcribe(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [TimedRun]
}

/// One speaker's consecutive words.
struct SpeakerTurn: Equatable, Sendable {
    let speaker: String
    var text: String
    var start: Double
    var end: Double

    var words: Int { text.split(whereSeparator: \.isWhitespace).count }
}

/// Words to voices (pure).
enum SpeakerMerge {
    /// A turn this short (words and seconds) inside one sentence of the other voice is folded into
    /// it (`absorbShortTurns`).
    static let shortTurnWords = 2
    static let shortTurnSeconds = 1.0

    /// The speaker each run goes to: the voice whose segments overlap it longest (a run with no
    /// length counts the segments it falls in); with no overlap, the nearest segment in time (a
    /// tie goes to the earlier one). Empty when there are no segments.
    static func assign(_ runs: [TimedRun], to segments: [SpeakerSegment]) -> [String] {
        guard !segments.isEmpty else { return [] }
        let sorted = segments.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        let starts = sorted.map(\.start)
        let longest = sorted.map { $0.end - $0.start }.max() ?? 0
        // The segment with the latest end among the first i + 1 (for the nearest one before a run).
        var latestEnd: [Int] = []
        for index in sorted.indices {
            latestEnd.append(index == 0 || sorted[index].end > sorted[latestEnd[index - 1]].end ? index : latestEnd[index - 1])
        }
        return runs.map { run in
            let start = min(run.start, run.end), end = max(run.start, run.end)
            // Segments that start before the run ends; only those starting after `start - longest` can reach it.
            let upper = firstIndex(in: starts) { $0 > end }
            var overlap: [String: Double] = [:]
            var index = upper - 1
            while index >= 0, sorted[index].start >= start - longest {
                let segment = sorted[index]
                let shared = min(end, segment.end) - max(start, segment.start)
                if shared > 0 || (end == start && segment.start <= start && start <= segment.end) {
                    overlap[segment.speaker, default: 0] += max(shared, 0)
                }
                index -= 1
            }
            if let best = overlap.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }) { return best.key }
            // Nearest: the latest-ending segment before, or the first one after.
            let after = upper < sorted.count ? sorted[upper] : nil
            let before = upper > 0 ? sorted[latestEnd[upper - 1]] : nil
            switch (before, after) {
            case let (before?, after?): return start - before.end <= after.start - end ? before.speaker : after.speaker
            case let (before?, nil): return before.speaker
            case let (nil, after?): return after.speaker
            case (nil, nil): return sorted[0].speaker
            }
        }
    }

    /// The first index whose value satisfies `above` (values ascending), or the count.
    private static func firstIndex(in values: [Double], where above: (Double) -> Bool) -> Int {
        var low = 0, high = values.count
        while low < high {
            let mid = (low + high) / 2
            if above(values[mid]) { high = mid } else { low = mid + 1 }
        }
        return low
    }

    /// The runs as whole words: a run that continues the word before it (no whitespace between
    /// them) joins that run, and a run of only whitespace joins the run before it, so a change of
    /// speaker can only fall between words. The joined text is unchanged; times are united.
    static func wordRuns(_ runs: [TimedRun]) -> [TimedRun] {
        var result: [TimedRun] = []
        for run in runs {
            guard let last = result.last else {
                result.append(run)
                continue
            }
            let continues = !(last.text.last?.isWhitespace ?? true) && !(run.text.first?.isWhitespace ?? true)
            if continues || run.text.allSatisfy(\.isWhitespace) || last.text.allSatisfy(\.isWhitespace) {
                result[result.count - 1] = TimedRun(text: last.text + run.text, start: min(last.start, run.start), end: max(last.end, run.end))
            } else {
                result.append(run)
            }
        }
        return result
    }

    /// The runs as turns, in spoken order: consecutive runs of one speaker are one turn (their text
    /// joined as it came, whitespace normalized), then short turns inside the other voice's
    /// sentence are absorbed. Every word is kept once, in order: the turns' texts joined by a space
    /// are the runs' text, normalized. Empty without segments.
    static func turns(_ runs: [TimedRun], segments: [SpeakerSegment]) -> [SpeakerTurn] {
        let runs = wordRuns(runs)
        let speakers = assign(runs, to: segments)
        guard speakers.count == runs.count else { return [] }
        var turns: [SpeakerTurn] = []
        for (run, speaker) in zip(runs, speakers) {
            if let last = turns.last, last.speaker == speaker {
                turns[turns.count - 1].text += run.text
                turns[turns.count - 1].end = max(last.end, run.end)
            } else {
                turns.append(SpeakerTurn(speaker: speaker, text: run.text, start: run.start, end: run.end))
            }
        }
        for index in turns.indices { turns[index].text = TranscriptFold.normalized(turns[index].text) }
        return absorbShortTurns(turns.filter { !$0.text.isEmpty })
    }

    /// The short-turn rule. Diarization errors cluster in interjections of a second or less
    /// (2026-11-24 trial), and a one- or two-word turn cut out of the other voice's sentence breaks
    /// that sentence in two. So a turn of at most `shortTurnWords` words lasting at most
    /// `shortTurnSeconds`, with the same other voice on both sides and no sentence end (`.`, `?`,
    /// `!`) before it, goes back into that voice's turn, which joins with the next. A short turn
    /// after a sentence end (“Right.” between two of the other voice's sentences) stays its own:
    /// that is how a real interjection reads. Words are never dropped, only their label changes.
    static func absorbShortTurns(_ turns: [SpeakerTurn]) -> [SpeakerTurn] {
        var result: [SpeakerTurn] = []
        var index = 0
        while index < turns.count {
            let turn = turns[index]
            if let previous = result.last, index + 1 < turns.count, turns[index + 1].speaker == previous.speaker,
               turn.speaker != previous.speaker, isShort(turn), !endsSentence(previous.text) {
                let next = turns[index + 1]
                result[result.count - 1].text = TranscriptFold.normalized(previous.text + " " + turn.text + " " + next.text)
                result[result.count - 1].end = max(previous.end, next.end)
                index += 2
                continue
            }
            result.append(turn)
            index += 1
        }
        return result
    }

    static func isShort(_ turn: SpeakerTurn) -> Bool {
        turn.words <= shortTurnWords && turn.end - turn.start <= shortTurnSeconds
    }

    // MARK: One person, one voice

    /// Two voices whose embeddings are at least this alike (cosine) are one person: told “2
    /// speakers”, the diarizer splits a recording of one person into two clusters (2026-11-25,
    /// Eddie: “i did a recording just me but it suggested 2 people”). Set from public audio
    /// (2026-11-25, `SpeakerLabelRealRunTests.testSameVoiceOnPublicAudio`, table in `tasks/todo.md`):
    /// one speaker told 2 (16 recordings: seven AMI speakers, men and women, headset and far-field
    /// microphone, and two LibriSpeech readers): every half holding 8 % of the words or more scored
    /// 0.735 or higher; two people in one recording (18 AMI pairs, both microphones, told 2 or not
    /// sure) never above 0.421, and different people across recordings never above 0.576 (the
    /// voiceprint measurement). The line sits between. Slivers of 1–4 % of one speaker's words
    /// scored 0.28–0.60 and stay apart: no line could join them without risking two people.
    static let sameVoice = 0.65

    /// The voices that are one person joined (`sameVoice`, transitively: A like B and B like C is one
    /// voice). Only voices with words and an embedding take part. Each group keeps the id of its
    /// member with the most words (ties: the one heard first) and, as its embedding, the members'
    /// unit embeddings averaged by words and renormalized. The turns are relabelled, then
    /// consecutive turns of one voice become one: every word kept once, in order.
    static func joiningSameVoices(_ turns: [SpeakerTurn], voices: [String: [Float]],
                                  threshold: Double = sameVoice) -> SpeakerLabelEngine.Result {
        var order: [String] = []
        var words: [String: Int] = [:]
        for turn in turns {
            if words[turn.speaker] == nil { order.append(turn.speaker) }
            words[turn.speaker, default: 0] += turn.words
        }
        let candidates = order.filter { words[$0, default: 0] > 0 && !(voices[$0] ?? []).isEmpty }
        // Union–find over the candidates (by index).
        var parent = Array(candidates.indices)
        func root(_ index: Int) -> Int {
            var index = index
            while parent[index] != index { index = parent[index] }
            return index
        }
        for i in candidates.indices {
            for j in candidates.indices where j > i && VoiceprintMath.cosine(voices[candidates[i]]!, voices[candidates[j]]!) >= threshold {
                parent[root(j)] = root(i)
            }
        }
        var groups: [Int: [String]] = [:]
        for index in candidates.indices { groups[root(index), default: []].append(candidates[index]) }
        var keeper: [String: String] = [:]
        var joined = voices
        for members in groups.values where members.count > 1 {
            // Members are in first-heard order, so `max` keeps the first of equals.
            let kept = members.reduce(members[0]) { words[$1]! > words[$0]! ? $1 : $0 }
            var sum = [Double](repeating: 0, count: voices[kept]!.count)
            for member in members {
                let unit = VoiceprintMath.normalized(voices[member]!)
                guard unit.count == sum.count else { continue }
                for index in sum.indices { sum[index] += Double(unit[index]) * Double(words[member]!) }
                if member != kept { joined[member] = nil }
                keeper[member] = kept
            }
            joined[kept] = VoiceprintMath.normalized(sum.map { Float($0) })
        }
        guard !keeper.isEmpty else { return SpeakerLabelEngine.Result(turns: turns, voices: voices) }
        return SpeakerLabelEngine.Result(turns: relabelled(turns, keeper: keeper), voices: joined)
    }

    /// The turns with each voice in `keeper` renamed to the voice that keeps it, then consecutive
    /// turns of one voice made one: every word kept once, in order.
    private static func relabelled(_ turns: [SpeakerTurn], keeper: [String: String]) -> [SpeakerTurn] {
        var result: [SpeakerTurn] = []
        for turn in turns {
            let speaker = keeper[turn.speaker] ?? turn.speaker
            if let last = result.last, last.speaker == speaker {
                result[result.count - 1].text = TranscriptFold.normalized(last.text + " " + turn.text)
                result[result.count - 1].start = min(last.start, turn.start)
                result[result.count - 1].end = max(last.end, turn.end)
            } else {
                result.append(SpeakerTurn(speaker: speaker, text: turn.text, start: turn.start, end: turn.end))
            }
        }
        return result
    }

    /// When exactly two voices are left and one holds less than this share of the words, the small
    /// one is a sliver of the other, not a second person. Set from the same public audio as
    /// `sameVoice` (2026-11-25): one speaker told “2 speakers” left a second voice of 1 %, 2 %, 2 %
    /// and 4 % of the words in 4 of 16 recordings, and a sliver's few seconds give an embedding too
    /// noisy to compare (0.28–0.60 against its own speaker, inside the range two people score); in
    /// 18 recordings of two people told 2, the quieter person never held less than 14 %. A real
    /// second person who says under 5 % of the words is folded too: the one-voice result's
    /// Back returns to the first step and the next run keeps the voices apart.
    static let sliverShare = 0.05

    /// `result` with a sliver folded into the other voice (`sliverShare`): only when exactly two
    /// voices have words. The larger voice keeps its id and its embedding; the sliver's words stay
    /// where they were spoken. Otherwise `result` unchanged.
    static func foldingSliver(_ result: SpeakerLabelEngine.Result, share: Double = sliverShare) -> SpeakerLabelEngine.Result {
        var words: [String: Int] = [:]
        for turn in result.turns { words[turn.speaker, default: 0] += turn.words }
        let spoken = words.filter { $0.value > 0 }
        let total = spoken.values.reduce(0, +)
        guard spoken.count == 2, total > 0,
              let small = spoken.min(by: { ($0.value, $1.key) < ($1.value, $0.key) }),
              let large = spoken.first(where: { $0.key != small.key }),
              Double(small.value) < share * Double(total) else { return result }
        var voices = result.voices
        voices[small.key] = nil
        return SpeakerLabelEngine.Result(turns: relabelled(result.turns, keeper: [small.key: large.key]), voices: voices)
    }

    /// The text ends a sentence (`.`, `?`, `!`, `…`, before any closing quote or bracket).
    static func endsSentence(_ text: String) -> Bool {
        let closing: Set<Character> = ["\"", "'", "”", "’", "»", ")", "]"]
        guard let last = text.reversed().first(where: { !$0.isWhitespace && !closing.contains($0) }) else { return true }
        return [".", "?", "!", "…"].contains(last)
    }
}

/// One voice found in a recording, for “Who is speaking?”.
struct SpeakerSummary: Equatable, Identifiable, Sendable {
    /// The diarizer's id.
    let id: String
    /// Its share of the words, 0…1.
    let share: Double
    /// A few of its longer turns, in spoken order, each cut to `SpeakerSummaries.excerptLength`.
    let excerpts: [String]
}

/// The voices, the labels and the transcript fold (pure).
enum SpeakerSummaries {
    static let excerptLength = 160
    static let excerptCount = 3

    /// Every voice with words, most words first (ties by first turn).
    static func summaries(_ turns: [SpeakerTurn]) -> [SpeakerSummary] {
        let total = max(1, turns.reduce(0) { $0 + $1.words })
        var order: [String] = []
        var words: [String: Int] = [:]
        for turn in turns {
            if words[turn.speaker] == nil { order.append(turn.speaker) }
            words[turn.speaker, default: 0] += turn.words
        }
        let ranked = order.enumerated().sorted { (words[$0.element]!, -$0.offset) > (words[$1.element]!, -$1.offset) }.map(\.element)
        return ranked.map { speaker in
            let own = turns.enumerated().filter { $0.element.speaker == speaker }
            let longest = own.sorted { ($0.element.words, -$0.offset) > ($1.element.words, -$1.offset) }.prefix(excerptCount)
            let excerpts = longest.sorted { $0.offset < $1.offset }.map { excerpt($0.element.text) }
            return SpeakerSummary(id: speaker, share: Double(words[speaker]!) / Double(total), excerpts: excerpts)
        }
    }

    /// Whole percentages of the shares that add up to 100 (largest remainders get the rounding).
    static func percentages(_ summaries: [SpeakerSummary]) -> [Int] {
        let exact = summaries.map { $0.share * 100 }
        var whole = exact.map { Int($0.rounded(.down)) }
        let order = exact.indices.sorted { (exact[$0] - Double(whole[$0]), -$0) > (exact[$1] - Double(whole[$1]), -$1) }
        for index in order.prefix(max(0, 100 - whole.reduce(0, +))) { whole[index] += 1 }
        return whole
    }

    /// `text` cut at a word boundary to at most `excerptLength` characters, with “…” when cut.
    static func excerpt(_ text: String) -> String {
        guard text.count > excerptLength else { return text }
        var cut = String(text.prefix(excerptLength))
        if let space = cut.lastIndex(of: " ") { cut = String(cut[..<space]) }
        return cut.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters)) + "…"
    }

    /// The label of each voice (2026-11-25): `named` holds “Me” and the names he gave (a remembered
    /// person's or a New Person's); the voices left unnamed get, when only one is unnamed, `other`
    /// in a therapy project (`other` is then “Therapist”) or when it is the only other voice
    /// (“Them”), else “Speaker 2”, “Speaker 3”… in `order` (first speech), never a label a named
    /// voice already has (compared without case).
    static func labels(order: [String], named: [String: String], other: String) -> [String: String] {
        var labels = named
        var used = Set(named.values.map { $0.lowercased() })
        let unnamed = order.filter { named[$0] == nil }
        if unnamed.count == 1, other != TranscriptFold.room || order.count == 2, !used.contains(other.lowercased()) {
            labels[unnamed[0]] = other
            return labels
        }
        var number = 2
        for id in unnamed {
            while used.contains("speaker \(number)") { number += 1 }
            labels[id] = "Speaker \(number)"
            used.insert("speaker \(number)")
            number += 1
        }
        return labels
    }

    /// The turns as transcript entries under their labels, for `TranscriptFold.block`.
    static func entries(_ turns: [SpeakerTurn], labels: [String: String]) -> [GranolaTranscriptEntry] {
        turns.map { GranolaTranscriptEntry(text: $0.text, speaker: labels[$0.speaker] ?? "Speaker") }
    }

    /// How alike two transcripts' words are, 0…1: the words they share (counted with repeats,
    /// lowercased, punctuation dropped) over the longer one's count. The live transcript and the
    /// recording's own transcription differ a little; another recording's words share far fewer.
    static func overlap(_ a: String, _ b: String) -> Double {
        func counts(_ text: String) -> (counts: [String: Int], total: Int) {
            var counts: [String: Int] = [:], total = 0
            for word in text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" }) {
                counts[String(word), default: 0] += 1
                total += 1
            }
            return (counts, total)
        }
        let left = counts(a), right = counts(b)
        guard max(left.total, right.total) > 0 else { return 1 }
        let shared = left.counts.reduce(0) { $0 + min($1.value, right.counts[$1.key] ?? 0) }
        return Double(shared) / Double(max(left.total, right.total))
    }

    /// Below this overlap the sheet warns that the recording may not be this note's.
    static let likelySameRecording = 0.5
}

// MARK: Matching a note to its recording

/// A recording this device keeps (`VoiceMemoStore`): its file, when it started (from the name),
/// when it was last written (the end of the recording), and its length once read.
struct KeptRecording: Equatable, Identifiable, Sendable {
    let url: URL
    let start: Date
    let end: Date
    var duration: TimeInterval?
    var id: URL { url }

    /// “Nov 23, 2026 at 5:58 PM · 48 min”.
    var label: String {
        let date = start.formatted(date: .abbreviated, time: .shortened)
        guard let duration else { return date }
        return date + " · " + Self.length(duration)
    }

    /// “48 min”, “1 h 5 min”, “40 s”.
    static func length(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds.rounded())
        if whole < 60 { return "\(whole) s" }
        let minutes = (whole + 30) / 60
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
    }
}

/// Which kept recording a voice memo came from (pure). The recordings are per device and kept 30
/// days; nothing in the note names its file, so it is worked out from what the note does say:
///  - a heading still titled “Voice memo · …” names the minute the recording started (a new note's
///    fallback title with the date, `### Voice memo · time` on a memo added to a note): the one
///    recording whose start gives that same title is certain;
///  - a new note (`# title`, since retitled by Claude) was created as the recording was written,
///    a few minutes after it ended (transcribing and formatting): the one recording that ended
///    within `writingWindow` before the note's file was created (or `clockSlack` after) is certain;
///  - otherwise he picks from the recordings that could be it (any for a memo added to a note;
///    those started before a new note was created), newest first. Never guessed silently.
enum RecordingMatch: Equatable {
    case certain(KeptRecording)
    case choose([KeptRecording])
    case none

    static let writingWindow: TimeInterval = 20 * 60
    static let clockSlack: TimeInterval = 60

    var candidates: [KeptRecording] {
        switch self {
        case .certain(let recording): [recording]
        case .choose(let recordings): recordings
        case .none: []
        }
    }

    /// `title`/`level`: the memo's heading; `created`: the note file's creation date. `fallbackTitle`
    /// and `appendedTitle` give a start date's titles (`VoiceNoteEngine.fallbackTitle`,
    /// `GranolaController.voiceMemoTitle`).
    @MainActor
    static func match(title: String, level: Int, created: Date?, recordings: [KeptRecording],
                      fallbackTitle: ((Date) -> String)? = nil, appendedTitle: ((Date) -> String)? = nil) -> RecordingMatch {
        let newest = recordings.sorted { $0.start > $1.start }
        if title.hasPrefix(VoiceNoteEngine.fallbackTitlePrefix) {
            let titled = level == 1 ? fallbackTitle ?? { VoiceNoteEngine.fallbackTitle($0) } : appendedTitle ?? { GranolaController.voiceMemoTitle($0) }
            let named = newest.filter { titled($0.start) == title }
            if named.count == 1 { return .certain(named[0]) }
        }
        let possible: [KeptRecording]
        if level == 1, let created {
            let justBefore = newest.filter { created.timeIntervalSince($0.end) >= -clockSlack && created.timeIntervalSince($0.end) <= writingWindow }
            if justBefore.count == 1 { return .certain(justBefore[0]) }
            possible = newest.filter { $0.start <= created.addingTimeInterval(clockSlack) }
        } else {
            possible = newest
        }
        return possible.isEmpty ? .none : .choose(possible)
    }
}
