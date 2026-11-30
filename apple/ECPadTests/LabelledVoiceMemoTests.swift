import XCTest

/// A voice memo after Label Speakers (2026-11-24), pure: the fold rewritten with labelled turns
/// (marker kept, body and the text after the fold untouched, labelling again), the detector on
/// labelled memos (a new note, one added to a note, three voices) while Granola meeting and therapy
/// notes stay rejected, and formatting a labelled memo again. Synthetic words only.
@MainActor
final class LabelledVoiceMemoTests: XCTestCase {
    // MARK: The fold and the detector

    static let session = SpeakerLabelFixture.lines
    static let tidied = SpeakerLabelFixture.tidied
    static var allWords: String { SpeakerLabelFixture.allWords }
    static func memoNote(title: String = "Hard week, poor sleep") -> String { SpeakerLabelFixture.memoNote(title: title) }
    static var labelled: [GranolaTranscriptEntry] { SpeakerLabelFixture.labelled }

    /// The labels go in the fold only: its marker stays, its words become the labelled turns,
    /// the body and everything after the fold keep their bytes.
    func testLabellingRewritesOnlyTheFold() throws {
        let after = "\n## Later\n\nA thought I added.\n"
        let note = Self.memoNote() + after
        let memo = try XCTUnwrap(VoiceNoteEngine.memo(in: note))
        XCTAssertFalse(memo.isLabelled)
        let edit = try XCTUnwrap(VoiceNoteEngine.rewrite(memo, in: note, body: nil, title: nil, entries: Self.labelled))
        let written = (note as NSString).replacingCharacters(in: edit.range, with: edit.text)
        let expected = VoiceNoteEngine.note(title: "Hard week, poor sleep", body: VoiceNoteEngine.body(words: Self.tidied, entries: Self.labelled)) + after
        XCTAssertEqual(written, expected)
        XCTAssertTrue(written.hasSuffix(after), "text after the fold untouched")
        XCTAssertEqual(written.components(separatedBy: TranscriptFold.marker).count, 2, "the marker kept")
        let labelled = try XCTUnwrap(VoiceNoteEngine.memo(in: written), "still a voice memo")
        XCTAssertTrue(labelled.isLabelled)
        XCTAssertEqual(labelled.entries, Self.labelled)
        XCTAssertEqual(labelled.transcript, Self.allWords)
        XCTAssertEqual((written as NSString).substring(with: labelled.body), (note as NSString).substring(with: memo.body), "body bytes")

        // With a new body: one edit from the heading line to the end of the fold; a fallback title replaced.
        let fallback = Self.memoNote(title: "Voice memo · Nov 23, 5:58 PM")
        let raw = try XCTUnwrap(VoiceNoteEngine.memo(in: fallback))
        let both = try XCTUnwrap(VoiceNoteEngine.rewrite(raw, in: fallback, body: "**Themes**\n\n- Sleep.", title: "Sleep and work", entries: Self.labelled))
        XCTAssertEqual((fallback as NSString).replacingCharacters(in: both.range, with: both.text),
                       VoiceNoteEngine.note(title: "Sleep and work", body: VoiceNoteEngine.body(words: "**Themes**\n\n- Sleep.", entries: Self.labelled)))
        // Labelling again over labels.
        let again = try XCTUnwrap(VoiceNoteEngine.rewrite(labelled, in: written, body: nil, title: nil, entries: [GranolaTranscriptEntry(text: Self.allWords, speaker: "Me")]))
        XCTAssertEqual((written as NSString).replacingCharacters(in: again.range, with: again.text), note)
    }

    /// Several labelled turns under a voice-memo heading are still a memo (a new note's `# title`,
    /// or `### Voice memo · time` added to a note), names he gave included, with or without a “Me”
    /// turn (2026-11-25); a Granola meeting note, a therapy session note and a session in a therapy
    /// collection are still not; neither is a label that is not a cleaned speaker name.
    func testTheDetectorFindsLabelledMemosAndStillRejectsMeetings() throws {
        XCTAssertNotNil(VoiceNoteEngine.memo(in: Self.memoNote()), "one Me turn")
        let labelledNote = VoiceNoteEngine.note(title: "Hard week", body: VoiceNoteEngine.body(words: Self.tidied, entries: Self.labelled))
        XCTAssertEqual(VoiceNoteEngine.memo(in: labelledNote)?.turns.count, 6)
        let appended = "# Garden\n\nTomatoes.\n" + VoiceNoteEngine.appendix(to: "# Garden\n\nTomatoes.\n", heading: "Voice memo · 5:58 PM",
                                                                             body: VoiceNoteEngine.body(words: Self.tidied, entries: Self.labelled))
        let memo = try XCTUnwrap(VoiceNoteEngine.memo(in: appended))
        XCTAssertEqual(memo.level, 3)
        XCTAssertEqual(memo.heading, "Voice memo · 5:58 PM")
        XCTAssertNil(memo.fallbackTitle)
        let three = Self.labelled + [GranolaTranscriptEntry(text: "Sorry to interrupt.", speaker: "Speaker 3")]
        XCTAssertNotNil(VoiceNoteEngine.memo(in: VoiceNoteEngine.note(title: "Group", body: VoiceNoteEngine.body(words: "Notes.", entries: three))))

        // A Granola meeting note (its fold under `## Transcript` and its own label), with and without a summary.
        let detail = try JSONDecoder().decode(GranolaNoteDetail.self, from: Data(#"{"id":"m1","title":"Weekly sync"}"#.utf8))
        let transcript = [GranolaTranscriptEntry(text: "Hello there.", speaker: "Me"), GranolaTranscriptEntry(text: "Hi, how are you?", speaker: "Them")]
        for summary in [nil, "- We met."] {
            let meeting = MeetingNoteDocument.markdown(detail: detail, date: Date(), cleanedTranscript: nil, rawTranscript: transcript, summary: summary)
            XCTAssertTrue(meeting.contains(TranscriptFold.marker))
            XCTAssertNil(VoiceNoteEngine.memo(in: meeting), "meeting note")
            XCTAssertNil(VoiceNoteEngine.memo(in: meeting.replacingOccurrences(of: "## Transcript", with: "# Transcript")), "its own label")
        }
        // A therapy session note (`# title`, date, link) and a session in a collection (`### title`, link).
        let fold = TranscriptFold.block(Self.labelled)!
        let sessionNote = "# Therapy\n\nNovember 23, 2026\n[Open in Granola](https://notes.granola.ai/d/1)\n\n**Themes**\n\n- Sleep.\n\n\(TranscriptFold.label)\n\n\(fold)\n"
        XCTAssertNil(VoiceNoteEngine.memo(in: sessionNote))
        let collection = "# Therapy\n\n## 2026-11-23\n\n### Therapy\n\n[Open in Granola](https://notes.granola.ai/d/1)\n\n- Sleep.\n\n\(TranscriptFold.label)\n\n\(fold)\n"
        XCTAssertNil(VoiceNoteEngine.memo(in: collection))
        XCTAssertNil(VoiceNoteEngine.memo(in: collection.replacingOccurrences(of: "[Open in Granola](https://notes.granola.ai/d/1)\n\n", with: "")),
                     "a level-3 heading not titled Voice memo")
        // Names he gave (2026-11-25): Me and a name, or two real names and no Me turn.
        let named = Self.labelled.map { GranolaTranscriptEntry(text: $0.text, speaker: $0.speaker == "Me" ? "Me" : "Dr. Ana Rivera") }
        let withMe = try XCTUnwrap(VoiceNoteEngine.memo(in: VoiceNoteEngine.note(title: "Call", body: VoiceNoteEngine.body(words: "Notes.", entries: named))))
        XCTAssertEqual(withMe.entries, named)
        XCTAssertTrue(withMe.isLabelled)
        let twoNames = Self.labelled.map { GranolaTranscriptEntry(text: $0.text, speaker: $0.speaker == "Me" ? "Ben" : "Ana") }
        let noMe = try XCTUnwrap(VoiceNoteEngine.memo(in: VoiceNoteEngine.note(title: "Call", body: VoiceNoteEngine.body(words: "Notes.", entries: twoNames))),
                                 "two real names and no Me turn")
        XCTAssertEqual(Set(noMe.turns.map(\.speaker)), ["Ben", "Ana"])
        XCTAssertTrue(noMe.isLabelled)
        let appendedNames = "# Garden\n\nTomatoes.\n" + VoiceNoteEngine.appendix(to: "# Garden\n\nTomatoes.\n", heading: "Voice memo · 5:58 PM",
                                                                                  body: VoiceNoteEngine.body(words: "Notes.", entries: twoNames))
        XCTAssertEqual(VoiceNoteEngine.memo(in: appendedNames)?.level, 3)
        // The same names in a Granola meeting's shapes are still rejected.
        let namedFold = TranscriptFold.block(twoNames)!
        XCTAssertNil(VoiceNoteEngine.memo(in: "# Therapy\n\nNovember 23, 2026\n[Open in Granola](https://notes.granola.ai/d/1)\n\n- Sleep.\n\n\(TranscriptFold.label)\n\n\(namedFold)\n"),
                     "a Granola link")
        XCTAssertNil(VoiceNoteEngine.memo(in: "# Call\n\n## Transcript\n\n\(TranscriptFold.meetingLabel)\n\n\(namedFold)\n"), "a meeting's own label")
        XCTAssertNil(VoiceNoteEngine.memo(in: "# Call\n\n### Session\n\n- Sleep.\n\n\(TranscriptFold.label)\n\n\(namedFold)\n"),
                     "a level-3 heading not titled Voice memo")
        XCTAssertNil(VoiceNoteEngine.memo(in: "# Call\n\n\(TranscriptFold.label)\n\n\(namedFold)\n"), "no body")
        XCTAssertTrue(VoiceNoteEngine.isVoiceMemoLabel("Speaker 12"))
        XCTAssertTrue(VoiceNoteEngine.isVoiceMemoLabel("Dr. Ana Rivera"))
        XCTAssertFalse(VoiceNoteEngine.isVoiceMemoLabel("Ana:"), "not as written")
        XCTAssertFalse(VoiceNoteEngine.isVoiceMemoLabel(""))
    }

    /// Formatting a labelled memo replaces only its body: the labelled fold keeps its bytes.
    func testReformattingALabelledMemoKeepsItsFold() throws {
        let note = VoiceNoteEngine.note(title: "Voice memo · Nov 23, 5:58 PM", body: VoiceNoteEngine.body(words: Self.tidied, entries: Self.labelled))
        let memo = try XCTUnwrap(VoiceNoteEngine.memo(in: note))
        let edit = try XCTUnwrap(VoiceNoteEngine.reformat(memo, in: note, body: "- Sleep.", title: "Sleep"))
        let written = (note as NSString).replacingCharacters(in: edit.range, with: edit.text)
        XCTAssertEqual(written, VoiceNoteEngine.note(title: "Sleep", body: VoiceNoteEngine.body(words: "- Sleep.", entries: Self.labelled)))
        XCTAssertTrue(written.hasSuffix((note as NSString).substring(with: memo.fold)))
    }
}
