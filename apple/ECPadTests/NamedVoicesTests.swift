import XCTest

/// Who is speaking (2026-11-25), the review step's rules without the app: the labels written for
/// Me, named and unnamed voices (inside and outside a therapy project, three and four voices, a
/// name colliding with “Speaker 2”), when Label is available and the one line saying why not, the
/// New Person name checked once he leaves the field, and what Label remembers (only with Remember
/// Voices on; a new person added; the cap of 20). Synthetic voices only.
@MainActor
final class NamedVoicesTests: XCTestCase {
    private let a = SpeakerLabelFixture.voiceA, b = SpeakerLabelFixture.voiceB, again = SpeakerLabelFixture.voiceAAgain
    private let third: [Float] = [0.0123, 0.0571, 0.0311, 0.1047, 0.0129, 0.9113, 0.1071, 0.3711]

    // MARK: Labels (pure)

    func testLabelsForMeNamedAndUnnamedVoices() {
        // Two voices: the other is Therapist in a therapy project, else Them.
        XCTAssertEqual(SpeakerSummaries.labels(order: ["A", "B"], named: ["A": "Me"], other: "Therapist"), ["A": "Me", "B": "Therapist"])
        XCTAssertEqual(SpeakerSummaries.labels(order: ["A", "B"], named: ["B": "Me"], other: "Them"), ["B": "Me", "A": "Them"])
        // Three voices, one named: the one unnamed voice is the Therapist in a therapy project…
        XCTAssertEqual(SpeakerSummaries.labels(order: ["A", "B", "C"], named: ["A": "Me", "C": "Ana"], other: "Therapist"),
                       ["A": "Me", "B": "Therapist", "C": "Ana"])
        // …and outside one it is numbered (Them only when it is the only other voice).
        XCTAssertEqual(SpeakerSummaries.labels(order: ["A", "B", "C"], named: ["A": "Me", "C": "Ana"], other: "Them"),
                       ["A": "Me", "B": "Speaker 2", "C": "Ana"])
        // Four voices, two unnamed: numbered in order of first speech, in or out of therapy.
        for other in ["Therapist", "Them"] {
            XCTAssertEqual(SpeakerSummaries.labels(order: ["D", "A", "B", "C"], named: ["A": "Me", "B": "Ana"], other: other),
                           ["A": "Me", "B": "Ana", "D": "Speaker 2", "C": "Speaker 3"])
        }
        // A name that is already “Speaker 2” (or “Them”) is never given to an unnamed voice too.
        XCTAssertEqual(SpeakerSummaries.labels(order: ["A", "B", "C", "D"], named: ["A": "Me", "B": "speaker 2"], other: "Them"),
                       ["A": "Me", "B": "speaker 2", "C": "Speaker 3", "D": "Speaker 4"])
        XCTAssertEqual(SpeakerSummaries.labels(order: ["A", "B", "C"], named: ["A": "Me", "C": "Therapist"], other: "Therapist"),
                       ["A": "Me", "B": "Speaker 2", "C": "Therapist"])
    }

    // MARK: The review step

    private func reviewed(_ remembered: RememberedVoices? = nil, rememberVoice: Bool = true,
                          voices: [String: [Float]]? = nil) async throws -> SpeakerLabelSession {
        let session = SpeakerLabelFixture.session(therapy: false, remembered: remembered, rememberVoice: rememberVoice)
        session.label(with: SpeakerLabelFixture.engine(voices: voices ?? ["A": a, "B": b]))
        for _ in 0..<500 where session.stage != .review { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(session.stage, .review)
        return session
    }

    /// Label waits until exactly one voice is him, no person or name is given twice and every New
    /// Person has a good name; the reason is one line. A name's own message shows only once he has
    /// left its field.
    func testLabelIsDisabledWithAReason() async throws {
        let remembered = SpeakerLabelFixture.remembered(me: nil, people: [("Ana", third)])
        let ana = try XCTUnwrap(remembered.people.first)
        let session = try await reviewed(remembered)
        XCTAssertEqual(session.labelProblem, "Choose which voice is you.")
        XCTAssertFalse(session.canApply)
        session.choose(.me, for: "A")
        session.choose(.me, for: "B")
        XCTAssertEqual(session.labelProblem, "Only one voice can be you.")
        session.choose(.person(ana.id), for: "B")
        XCTAssertNil(session.labelProblem)
        XCTAssertTrue(session.canApply)
        session.choose(.person(ana.id), for: "A")
        XCTAssertEqual(session.labelProblem, "Choose which voice is you.")
        session.choose(.me, for: "A")
        session.choose(.newPerson, for: "B")
        XCTAssertEqual(session.labelProblem, "Enter a name for Voice 2, or choose Unnamed.")
        XCTAssertNil(session.shownNameProblem("B"), "not before he leaves the field")
        session.leftNames.insert("B")
        XCTAssertEqual(session.shownNameProblem("B"), "Enter a name.")
        session.newNames["B"] = "ana"
        XCTAssertEqual(session.shownNameProblem("B"), "That name is already used for another voice.")
        XCTAssertEqual(session.labelProblem, "Choose a different name for Voice 2.")
        session.newNames["B"] = "Speaker 3"
        XCTAssertEqual(session.shownNameProblem("B"), "Choose a different name: “Speaker 3” is the label for a voice without a name.")
        session.newNames["B"] = "Bea"
        XCTAssertNil(session.labelProblem)
        XCTAssertTrue(session.canApply)
        XCTAssertEqual(session.labels(), ["A": "Me", "B": "Bea"])
        session.choose(.unnamed, for: "B")
        XCTAssertNil(session.shownNameProblem("B"))
        XCTAssertEqual(session.labels(), ["A": "Me", "B": "Them"])
    }

    /// Two New People with the same name (any case): the second is told the name is taken.
    func testTwoNewPeopleCannotShareAName() async throws {
        let lines: [(String, String, Double, Double)] = SpeakerLabelFixture.lines + [("C", "Sorry I am late, the train was slow.", 14, 16)]
        let conversation = SpeakerLabelFixture.conversation(lines)
        let session = SpeakerLabelFixture.session(therapy: false)
        session.label(with: SpeakerLabelEngine(diarizer: SpeakerLabelFixture.FakeDiarizer(segments: conversation.segments, voices: ["A": a, "B": b, "C": third]),
                                               transcriber: SpeakerLabelFixture.FakeTranscriber(runs: conversation.runs)))
        for _ in 0..<500 where session.stage != .review { try await Task.sleep(for: .milliseconds(10)) }
        session.me = "A"
        session.choose(.newPerson, for: "B")
        session.choose(.newPerson, for: "C")
        session.newNames["B"] = "Ana"
        session.newNames["C"] = "ANA"
        XCTAssertEqual(session.nameProblem("C"), "That name is already used for another voice.")
        XCTAssertEqual(session.nameProblem("B"), "That name is already used for another voice.", "each field says so")
        XCTAssertEqual(session.labelProblem, "Choose a different name for Voice 2.", "the first clash, by the rows' order (B has more words than C)")
        session.newNames["C"] = "Carl"
        XCTAssertNil(session.labelProblem)
        XCTAssertEqual(session.labels(), ["A": "Me", "B": "Ana", "C": "Carl"])
    }

    /// Off: nothing compared (no row starts on a person), nothing to remember; on again: the
    /// recognized rows still Unnamed take their person.
    func testTheSwitch() async throws {
        let remembered = SpeakerLabelFixture.remembered(me: again, people: [("Ana", b)])
        let session = try await reviewed(remembered, rememberVoice: false)
        XCTAssertEqual(session.recognition, [:])
        XCTAssertNil(session.me)
        session.me = "A"
        XCTAssertNil(session.rememberedAfterLabel(), "off: nothing stored")
        session.rememberVoice = true
        XCTAssertEqual(session.choice("A"), .me)
        XCTAssertEqual(session.choice("B"), .person(try XCTUnwrap(remembered.people.first).id), "recognized, so it takes its person")
        XCTAssertEqual(session.recognizedPerson("B")?.name, "Ana")
    }

    /// Label with nothing remembered: his voice and the new person are added; with 20 already
    /// remembered the least recently updated person makes room, never him.
    func testANewPersonIsAddedAndTheListIsCapped() async throws {
        var crowd = SpeakerLabelFixture.remembered(me: again, people: (1...19).map { ("P\($0)", [Float](repeating: 0, count: 7) + [1]) })
        for index in crowd.voices.indices where !crowd.voices[index].isMe {
            crowd.voices[index].updated = Date(timeIntervalSince1970: Double(1_000 + index))
        }
        XCTAssertEqual(crowd.voices.count, RememberedVoices.limit)
        let session = try await reviewed(crowd)
        XCTAssertEqual(session.choice("A"), .me)
        session.choose(.newPerson, for: "B")
        session.newNames["B"] = "Ana"
        let now = Date(timeIntervalSince1970: 5_000)
        let set = try XCTUnwrap(session.rememberedAfterLabel(now: now))
        XCTAssertEqual(set.voices.count, RememberedVoices.limit)
        XCTAssertEqual(set.me?.count, 2, "his averaged in")
        XCTAssertEqual(set.me?.updated, now)
        XCTAssertFalse(set.voices.contains { $0.name == "P1" }, "the least recently updated person made room")
        let ana = try XCTUnwrap(set.voices.first { $0.name == "Ana" })
        XCTAssertEqual(ana.count, 1)
        XCTAssertEqual(ana.vector, VoiceprintMath.normalized(b))
        // Nothing remembered before: a new set of this model version.
        let fresh = try await reviewed()
        fresh.me = "A"
        let first = try XCTUnwrap(fresh.rememberedAfterLabel())
        XCTAssertEqual(first.version, SpeakerLabelFixture.FakeDiarizer.version)
        XCTAssertEqual(first.voices.count, 1, "the unnamed voice is not stored")
    }

    /// A set of another model version is never compared, and Label replaces it (a person chosen by
    /// name starts again under the same name).
    func testAnotherModelVersionIsReplaced() async throws {
        let old = SpeakerLabelFixture.remembered(me: again, count: 5, people: [("Ana", b)], version: "old-model")
        let session = try await reviewed(old)
        XCTAssertEqual(session.recognition, [:], "never compared")
        XCTAssertEqual(session.people.map(\.name), ["Ana"], "still offered by name")
        session.me = "A"
        let ana = try XCTUnwrap(old.people.first)
        session.choose(.person(ana.id), for: "B")
        let set = try XCTUnwrap(session.rememberedAfterLabel())
        XCTAssertEqual(set.version, SpeakerLabelFixture.FakeDiarizer.version)
        XCTAssertEqual(set.me?.count, 1)
        XCTAssertEqual(set.people.map(\.name), ["Ana"])
        XCTAssertEqual(set.people.first?.count, 1)
    }
}
