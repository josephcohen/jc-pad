import XCTest

/// Label Speakers' engine (2026-11-24), pure: timed words to voices (overlap, gaps, order, every
/// word once, never a split word, the short-turn rule, more than two voices), the labels, each
/// voice's share and longer turns, and matching a note to a recording this device keeps.
/// Synthetic words only.
@MainActor
final class SpeakerMergeTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-speaker-merge-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    static func conversation(_ lines: [(String, String, Double, Double)]) -> (runs: [TimedRun], segments: [SpeakerSegment]) {
        SpeakerLabelFixture.conversation(lines)
    }
    static let session = SpeakerLabelFixture.lines

    private func normalizedWords(_ runs: [TimedRun]) -> String { TranscriptFold.normalized(runs.map(\.text).joined()) }

    // MARK: The merge

    func testEachRunGoesToTheVoiceThatOverlapsItMost() {
        let (runs, segments) = Self.conversation(Self.session)
        let turns = SpeakerMerge.turns(runs, segments: segments)
        XCTAssertEqual(turns.map(\.speaker), ["A", "B", "A", "B", "A", "B"])
        XCTAssertEqual(turns.map(\.text), Self.session.map(\.1))
        // A run straddling two segments goes to the one it shares more time with.
        let straddle = [TimedRun(text: "word", start: 1.0, end: 2.0)]
        XCTAssertEqual(SpeakerMerge.assign(straddle, to: [SpeakerSegment(speaker: "A", start: 0, end: 1.3),
                                                           SpeakerSegment(speaker: "B", start: 1.3, end: 3)]), ["B"])
        // Overlapping segments of two voices: the longer shared time wins; a point run counts the segment it is in.
        XCTAssertEqual(SpeakerMerge.assign([TimedRun(text: "x", start: 5, end: 5)],
                                           to: [SpeakerSegment(speaker: "A", start: 0, end: 4), SpeakerSegment(speaker: "B", start: 4.5, end: 6)]), ["B"])
    }

    func testARunInAGapGoesToTheNearestVoice() {
        let segments = [SpeakerSegment(speaker: "A", start: 0, end: 2), SpeakerSegment(speaker: "B", start: 5, end: 7)]
        let runs = [TimedRun(text: "early", start: 2.2, end: 2.5), TimedRun(text: " late", start: 4.4, end: 4.8),
                    TimedRun(text: " before", start: -1, end: -0.5), TimedRun(text: " after", start: 9, end: 9.5)]
        XCTAssertEqual(SpeakerMerge.assign(runs, to: segments), ["A", "B", "A", "B"])
        // A long segment that ends after shorter ones started is still the nearest one before.
        let long = [SpeakerSegment(speaker: "A", start: 0, end: 10), SpeakerSegment(speaker: "B", start: 1, end: 2)]
        XCTAssertEqual(SpeakerMerge.assign([TimedRun(text: "x", start: 10.5, end: 11)], to: long), ["A"])
        XCTAssertEqual(SpeakerMerge.assign(runs, to: []), [], "no voices, nothing assigned")
        XCTAssertEqual(SpeakerMerge.turns(runs, segments: []), [])
    }

    /// Every word once, in spoken order, whatever the voices: the turns joined are the words.
    func testNoWordIsLostDuplicatedOrMoved() {
        var runs: [TimedRun] = [], segments: [SpeakerSegment] = []
        let speakers = ["A", "B", "C"]
        for index in 0..<2_000 {
            let start = Double(index) * 0.4
            runs.append(TimedRun(text: (index == 0 ? "" : " ") + "w\(index)" + (index % 13 == 0 ? "." : ""), start: start, end: start + 0.3))
            if index % 9 == 0 { segments.append(SpeakerSegment(speaker: speakers[(index / 9 * 7) % 3], start: start, end: start + 9 * 0.4 - 0.1)) }
        }
        let turns = SpeakerMerge.turns(runs, segments: segments)
        XCTAssertEqual(turns.map(\.text).joined(separator: " "), normalizedWords(runs))
        XCTAssertEqual(turns.reduce(0) { $0 + $1.words }, 2_000)
        XCTAssertEqual(Set(turns.map(\.speaker)), Set(speakers), "three voices")
        for (left, right) in zip(turns, turns.dropFirst()) { XCTAssertNotEqual(left.speaker, right.speaker, "consecutive turns are different voices") }
    }

    /// A change of voice never splits a word: a run that continues the word before it (no space)
    /// stays with it, and whitespace-only runs join their neighbor.
    func testAVoiceChangeNeverSplitsAWord() {
        let runs = [TimedRun(text: "I", start: 0, end: 0.2), TimedRun(text: " don", start: 0.2, end: 0.5),
                    TimedRun(text: "'t", start: 3.0, end: 3.1), TimedRun(text: " ", start: 3.1, end: 3.1),
                    TimedRun(text: "know.", start: 3.1, end: 3.5)]
        XCTAssertEqual(SpeakerMerge.wordRuns(runs).map(\.text), ["I", " don't ", "know."])
        let turns = SpeakerMerge.turns(runs, segments: [SpeakerSegment(speaker: "A", start: 0, end: 0.6), SpeakerSegment(speaker: "B", start: 2.9, end: 4)])
        XCTAssertEqual(turns.map(\.text).joined(separator: " "), "I don't know.")
        XCTAssertFalse(turns.contains { $0.text == "'t" })
    }

    /// The short-turn rule: one or two words, a second or less, inside the other voice's sentence,
    /// go back into it (the words kept); after a sentence end they stay a turn of their own.
    func testShortTurnsInsideASentenceAreAbsorbedAndRealInterjectionsKept() {
        let inside = Self.conversation([("A", "I think that", 0, 1.2), ("B", "you", 1.3, 1.5), ("A", "know is right.", 1.6, 2.8)])
        let absorbed = SpeakerMerge.turns(inside.runs, segments: inside.segments)
        XCTAssertEqual(absorbed.map(\.speaker), ["A"])
        XCTAssertEqual(absorbed.map(\.text), ["I think that you know is right."])

        let after = Self.conversation([("A", "I think that is right.", 0, 2), ("B", "Yeah.", 2.1, 2.4), ("A", "And then we left.", 2.6, 4)])
        XCTAssertEqual(SpeakerMerge.turns(after.runs, segments: after.segments).map(\.speaker), ["A", "B", "A"], "a real interjection stays")

        let long = Self.conversation([("A", "I think that", 0, 1.2), ("B", "you really do", 1.3, 2.2), ("A", "know it.", 2.3, 2.8)])
        XCTAssertEqual(SpeakerMerge.turns(long.runs, segments: long.segments).map(\.speaker), ["A", "B", "A"], "three words: kept")

        let slow = Self.conversation([("A", "I think that", 0, 1.2), ("B", "well no", 1.3, 2.6), ("A", "it is.", 2.7, 3.2)])
        XCTAssertEqual(SpeakerMerge.turns(slow.runs, segments: slow.segments).map(\.speaker), ["A", "B", "A"], "over a second: kept")

        let edge = Self.conversation([("B", "So", 0, 0.3), ("A", "I went home and slept.", 0.5, 2)])
        XCTAssertEqual(SpeakerMerge.turns(edge.runs, segments: edge.segments).map(\.speaker), ["B", "A"], "nothing on one side: kept")
        XCTAssertTrue(SpeakerMerge.endsSentence("Right?”"))
        XCTAssertFalse(SpeakerMerge.endsSentence("and then"))
    }

    // MARK: Labels and voices

    func testLabelsAreMeThenTherapistOrThemOrNumberedSpeakers() {
        let (runs, segments) = Self.conversation(Self.session)
        let turns = SpeakerMerge.turns(runs, segments: segments)
        let voices = SpeakerSummaries.summaries(turns)
        XCTAssertEqual(voices.map(\.id), ["A", "B"], "most words first")
        XCTAssertEqual(SpeakerSummaries.labels(order: ["A", "B"], named: ["A": "Me"], other: "Therapist"), ["A": "Me", "B": "Therapist"])
        XCTAssertEqual(SpeakerSummaries.labels(order: ["A", "B"], named: ["B": "Me"], other: TranscriptFold.room), ["B": "Me", "A": "Them"])
        // More voices unnamed: numbered in order of first speech (2026-11-25; was by share).
        XCTAssertEqual(SpeakerSummaries.labels(order: ["x", "y", "z"], named: ["y": "Me"], other: "Therapist"),
                       ["y": "Me", "x": "Speaker 2", "z": "Speaker 3"])
        let entries = SpeakerSummaries.entries(turns, labels: ["A": "Me", "B": "Therapist"])
        XCTAssertEqual(TranscriptFold.block(entries), ([TranscriptFold.marker] + zip(Self.session, turns).map { line, _ in
            "> **\(line.0 == "A" ? "Me" : "Therapist"):** \(line.1)" }).joined(separator: "\n\n"))
    }

    func testEachVoiceShowsItsShareAndLongerTurns() {
        let (runs, segments) = Self.conversation(Self.session)
        let voices = SpeakerSummaries.summaries(SpeakerMerge.turns(runs, segments: segments))
        let me = try! XCTUnwrap(voices.first)
        XCTAssertEqual(me.share, 27.0 / 40.0, accuracy: 0.001)
        XCTAssertEqual(me.excerpts, [Self.session[0].1, Self.session[2].1, Self.session[4].1], "three longest, in spoken order")
        XCTAssertEqual(voices[1].excerpts.count, 3)
        XCTAssertEqual(SpeakerSummaries.percentages(voices), [68, 32], "27/40 and 13/40: whole numbers adding up to 100")
        XCTAssertEqual(SpeakerSummaries.percentages([SpeakerSummary(id: "a", share: 1 / 3, excerpts: []), SpeakerSummary(id: "b", share: 1 / 3, excerpts: []),
                                                     SpeakerSummary(id: "c", share: 1 / 3, excerpts: [])]), [34, 33, 33])
        let long = String(repeating: "word ", count: 60)
        let cut = SpeakerSummaries.excerpt(long)
        XCTAssertTrue(cut.hasSuffix("…"))
        XCTAssertLessThanOrEqual(cut.count, SpeakerSummaries.excerptLength + 1)
        XCTAssertGreaterThan(SpeakerSummaries.overlap("I had a hard week at work", "i had a hard week, at work."), 0.99)
        XCTAssertLessThan(SpeakerSummaries.overlap("I had a hard week at work", "the garden needs water today"), SpeakerSummaries.likelySameRecording)
    }

    // MARK: One person, one voice (2026-11-25)

    /// One person split into two clusters: the halves become one voice, kept under the id with the
    /// most words; consecutive turns join; every word stays, once, in order.
    func testTwoHalvesOfOneVoiceBecomeOne() throws {
        let (runs, segments) = Self.conversation(Self.session)
        let turns = SpeakerMerge.turns(runs, segments: segments)
        XCTAssertGreaterThan(VoiceprintMath.cosine(SpeakerLabelFixture.voiceA, SpeakerLabelFixture.voiceAAgain), SpeakerMerge.sameVoice)
        let joined = SpeakerMerge.joiningSameVoices(turns, voices: ["A": SpeakerLabelFixture.voiceA, "B": SpeakerLabelFixture.voiceAAgain])
        XCTAssertEqual(joined.turns.count, 1)
        let turn = try XCTUnwrap(joined.turns.first)
        XCTAssertEqual(turn.speaker, "A", "the id with the most words")
        XCTAssertEqual(turn.text, Self.session.map(\.1).joined(separator: " "), "every word, once, in order")
        XCTAssertEqual(turn.start, turns.first?.start)
        XCTAssertEqual(turn.end, turns.last?.end)
        XCTAssertEqual(Array(joined.voices.keys), ["A"])
        XCTAssertEqual(SpeakerSummaries.summaries(joined.turns).count, 1)
    }

    /// Told “2 speakers”, one person can leave a second voice of a few words whose embedding is
    /// too noisy to compare: under 5 % of the words beside one other voice, it is folded into it.
    func testASliverBesideOneVoiceIsFolded() throws {
        func turn(_ speaker: String, _ count: Int, at start: Double) -> SpeakerTurn {
            SpeakerTurn(speaker: speaker, text: Array(repeating: speaker.lowercased(), count: count).joined(separator: " "), start: start, end: start + 1)
        }
        // 2 of 102 words: a sliver.
        let turns = [turn("A", 60, at: 0), turn("B", 2, at: 1), turn("A", 40, at: 2)]
        let voices = ["A": SpeakerLabelFixture.voiceA, "B": SpeakerLabelFixture.voiceB]
        let folded = SpeakerMerge.foldingSliver(SpeakerLabelEngine.Result(turns: turns, voices: voices))
        XCTAssertEqual(folded.turns.count, 1)
        let only = try XCTUnwrap(folded.turns.first)
        XCTAssertEqual(only.speaker, "A")
        XCTAssertEqual(only.text, turns.map(\.text).joined(separator: " "), "every word, once, where it was spoken")
        XCTAssertEqual(folded.voices, ["A": SpeakerLabelFixture.voiceA], "the larger voice keeps its own embedding")

        // The quieter of two people held 14 % or more in every measured recording: not a sliver.
        let two = [turn("A", 86, at: 0), turn("B", 14, at: 1)]
        XCTAssertEqual(SpeakerMerge.foldingSliver(SpeakerLabelEngine.Result(turns: two, voices: voices)).turns, two)
        // Exactly at the line (5 of 100) stays apart: under 5 % only.
        let edge = [turn("A", 95, at: 0), turn("B", 5, at: 1)]
        XCTAssertEqual(SpeakerMerge.foldingSliver(SpeakerLabelEngine.Result(turns: edge, voices: voices)).turns, edge)
        // Three voices are never folded by this rule.
        let three = [turn("A", 60, at: 0), turn("B", 2, at: 1), turn("C", 38, at: 2)]
        XCTAssertEqual(SpeakerMerge.foldingSliver(SpeakerLabelEngine.Result(turns: three, voices: voices)).turns, three)
    }

    /// Two different people stay two, untouched.
    func testDifferentVoicesStayApart() {
        let (runs, segments) = Self.conversation(Self.session)
        let turns = SpeakerMerge.turns(runs, segments: segments)
        let voices = ["A": SpeakerLabelFixture.voiceA, "B": SpeakerLabelFixture.voiceB]
        XCTAssertLessThan(VoiceprintMath.cosine(SpeakerLabelFixture.voiceA, SpeakerLabelFixture.voiceB), SpeakerMerge.sameVoice)
        let joined = SpeakerMerge.joiningSameVoices(turns, voices: voices)
        XCTAssertEqual(joined.turns, turns)
        XCTAssertEqual(joined.voices, voices)
        // A voice without an embedding, or with no words, never joins.
        XCTAssertEqual(SpeakerMerge.joiningSameVoices(turns, voices: ["A": SpeakerLabelFixture.voiceA]).turns, turns)
        XCTAssertEqual(SpeakerMerge.joiningSameVoices(turns, voices: ["A": SpeakerLabelFixture.voiceA, "B": SpeakerLabelFixture.voiceB,
                                                                     "Z": SpeakerLabelFixture.voiceAAgain]).turns, turns)
    }

    /// Three voices, two of them one person (C is A again): A's turns go to C (more words), adjacent
    /// turns join, B stays; the joined embedding is the members' unit vectors averaged by words.
    func testThreeVoicesTwoOfThemOnePerson() throws {
        let lines: [(String, String, Double, Double)] = [
            ("A", "I had a hard week at work.", 0, 2.5),
            ("C", "The deadlines, mostly.", 2.6, 4),
            ("B", "What made it hard for you?", 4.5, 6),
            ("A", "I slept badly.", 6.5, 7.5),
            ("B", "Tell me more.", 8, 9),
            ("C", "So I felt tired all the time and short with everyone.", 9.5, 12),
        ]
        let (runs, segments) = Self.conversation(lines)
        let turns = SpeakerMerge.turns(runs, segments: segments)
        XCTAssertEqual(turns.map(\.speaker), ["A", "C", "B", "A", "B", "C"])
        let a = SpeakerLabelFixture.voiceA, c = SpeakerLabelFixture.voiceAAgain
        let joined = SpeakerMerge.joiningSameVoices(turns, voices: ["A": a, "B": SpeakerLabelFixture.voiceB, "C": c])
        XCTAssertEqual(joined.turns.map(\.speaker), ["C", "B", "C", "B", "C"], "C has the most words (14 against A's 10)")
        XCTAssertEqual(joined.turns.map(\.text), ["I had a hard week at work. The deadlines, mostly.", "What made it hard for you?",
                                                  "I slept badly.", "Tell me more.", "So I felt tired all the time and short with everyone."])
        XCTAssertEqual(joined.turns.map(\.text).joined(separator: " "), lines.map(\.1).joined(separator: " "))
        XCTAssertEqual(joined.turns[0].start, turns[0].start)
        XCTAssertEqual(joined.turns[0].end, turns[1].end)
        XCTAssertEqual(Set(joined.voices.keys), ["B", "C"])
        let unitA = VoiceprintMath.normalized(a), unitC = VoiceprintMath.normalized(c)
        let expected = VoiceprintMath.normalized(zip(unitA, unitC).map { $0 * 10 + $1 * 14 })
        for (x, y) in zip(try XCTUnwrap(joined.voices["C"]), expected) { XCTAssertEqual(x, y, accuracy: 1e-6) }
        XCTAssertEqual(joined.voices["B"], SpeakerLabelFixture.voiceB)
    }

    /// Alike is transitive: X like Y and Y like Z make one voice even when X and Z are not alike.
    func testSameVoiceIsTransitive() {
        let degrees: [Double] = [0, 30, 60]
        let vectors = degrees.map { [Float(cos($0 * .pi / 180)), Float(sin($0 * .pi / 180))] }
        let lines: [(String, String, Double, Double)] = [("X", "One two three.", 0, 2), ("Y", "Four five.", 3, 4), ("Z", "Six.", 5, 6)]
        let (runs, segments) = Self.conversation(lines)
        let turns = SpeakerMerge.turns(runs, segments: segments)
        let threshold = cos(35 * Double.pi / 180)
        XCTAssertLessThan(VoiceprintMath.cosine(vectors[0], vectors[2]), threshold)
        let joined = SpeakerMerge.joiningSameVoices(turns, voices: ["X": vectors[0], "Y": vectors[1], "Z": vectors[2]], threshold: threshold)
        XCTAssertEqual(joined.turns.map(\.speaker), ["X"])
        XCTAssertEqual(joined.turns.first?.text, "One two three. Four five. Six.")
    }

    // MARK: Matching a note to its recording

    private func recording(_ start: Date, minutes: Double) -> KeptRecording {
        KeptRecording(url: URL(fileURLWithPath: "/tmp/\(VoiceMemoStore.fileName(for: start))"), start: start, end: start.addingTimeInterval(minutes * 60))
    }

    func testARecordingIsMatchedOnlyWhenItIsCertain() {
        let calendar = Calendar(identifier: .gregorian)
        let session = calendar.date(from: DateComponents(year: 2026, month: 11, day: 23, hour: 17, minute: 58))!
        let walk = calendar.date(from: DateComponents(year: 2026, month: 11, day: 21, hour: 9, minute: 5))!
        let later = calendar.date(from: DateComponents(year: 2026, month: 11, day: 24, hour: 8, minute: 0))!
        let kept = [recording(walk, minutes: 4), recording(session, minutes: 48), recording(later, minutes: 2)]
        let longEnd = session.addingTimeInterval(48 * 60)

        // The fallback title names the minute (and the day).
        XCTAssertEqual(RecordingMatch.match(title: VoiceNoteEngine.fallbackTitle(session), level: 1, created: nil, recordings: kept), .certain(kept[1]))
        // A memo added to a note: `### Voice memo · time`.
        XCTAssertEqual(RecordingMatch.match(title: GranolaController.voiceMemoTitle(walk), level: 3, created: nil, recordings: kept), .certain(kept[0]))
        // Retitled by Claude: the note was created a few minutes after the recording ended.
        XCTAssertEqual(RecordingMatch.match(title: "Hard week, poor sleep", level: 1, created: longEnd.addingTimeInterval(150), recordings: kept),
                       .certain(kept[1]))
        // Created long after: he picks, from those started before it, newest first (never a later one).
        XCTAssertEqual(RecordingMatch.match(title: "Hard week, poor sleep", level: 1, created: longEnd.addingTimeInterval(3 * 3600), recordings: kept),
                       .choose([kept[1], kept[0]]))
        // Two recordings ending in the window: not certain.
        let twin = recording(session.addingTimeInterval(47 * 60), minutes: 2)
        XCTAssertEqual(RecordingMatch.match(title: "Hard week", level: 1, created: longEnd.addingTimeInterval(60), recordings: kept + [twin]),
                       .choose([kept[1], twin, kept[0]].sorted { $0.start > $1.start }))
        // A memo added to a note whose time matches nothing: any recording.
        XCTAssertEqual(RecordingMatch.match(title: "Voice memo · 3:33 AM", level: 3, created: nil, recordings: kept).candidates.count, 3)
        // None kept, or all made after the note: nothing to offer.
        XCTAssertEqual(RecordingMatch.match(title: "Hard week", level: 1, created: longEnd, recordings: []), .none)
        XCTAssertEqual(RecordingMatch.match(title: "Old note", level: 1, created: walk.addingTimeInterval(-86_400), recordings: kept), .none)
    }

    func testKeptRecordingsAreReadFromTheirNames() throws {
        let date = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 23, hour: 17, minute: 58, second: 7))!
        XCTAssertEqual(VoiceMemoStore.date(fromFileName: VoiceMemoStore.fileName(for: date)), date)
        XCTAssertNil(VoiceMemoStore.date(fromFileName: "notes.txt"))
        let directory = root.appendingPathComponent("memos")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(VoiceMemoStore.fileName(for: date))
        try Data().write(to: file)
        let end = date.addingTimeInterval(48 * 60)
        try FileManager.default.setAttributes([.modificationDate: end], ofItemAtPath: file.path)
        try Data().write(to: directory.appendingPathComponent("other.m4a"))
        let kept = VoiceMemoStore.kept(in: directory)
        XCTAssertEqual(kept.map(\.start), [date])
        XCTAssertEqual(try XCTUnwrap(kept.first).end.timeIntervalSince1970, end.timeIntervalSince1970, accuracy: 1)
        XCTAssertNil(VoiceMemoStore.duration(file), "an empty file has no length")
        XCTAssertEqual(KeptRecording.length(48 * 60 + 10), "48 min")
        XCTAssertEqual(KeptRecording.length(40), "40 s")
        XCTAssertEqual(KeptRecording.length(65 * 60), "1 h 5 min")
    }
}
