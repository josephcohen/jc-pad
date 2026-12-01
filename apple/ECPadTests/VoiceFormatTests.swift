import CryptoKit
import XCTest

/// Voice notes in the summary presets (pure parts): the engine's voice-note instruction (off, the
/// prompt is byte for byte what it was), the formats and the 120-word floor, the remembered choice,
/// the voice memo detector on raw, tidied and formatted bodies, the one edit that formats a memo
/// again, the “…” menu's policy, and the detector's cost on a 75 KB note. Synthetic words only.
@MainActor
final class VoiceFormatTests: XCTestCase {
    // MARK: Fixtures

    private static let vocabulary = ["so", "um", "the", "plan", "for", "this", "week", "is", "to", "rest", "uh", "and", "I",
                                     "think", "we", "should", "talk", "about", "work", "again", "because", "it", "felt", "really",
                                     "hard", "like", "honestly", "therapist", "remember", "um", "probably", "something", "uh", "morning"]
    private static let fillers: Set<String> = ["um", "uh", "like"]

    /// `count` words of dictated speech on one line, fillers included, a period every eleventh word.
    static func speech(words count: Int) -> String {
        var words: [String] = [], index = 0
        while words.count < count {
            let word = vocabulary[(index * 7 + index / vocabulary.count) % vocabulary.count]
            index += 1
            words.append(word + ((words.count + 1) % 11 == 0 ? "." : ""))
        }
        return words.joined(separator: " ")
    }

    /// One part tidied: fillers dropped, a capital first letter.
    static func tidied(_ part: String) -> String {
        let kept = part.split(whereSeparator: \.isWhitespace).filter { !fillers.contains($0.trimmingCharacters(in: .punctuationCharacters)) }
        let text = kept.joined(separator: " ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// The owner's 2026-11-23 note's shape: a fallback-titled new note, five tidied parts joined by
    /// blank lines (about 33,000 characters) above a fold whose one Me turn is about 37,000.
    static func longTidiedNote(title: String) -> (note: String, transcript: String, body: String) {
        let transcript = speech(words: 6_850)
        let body = VoiceNoteEngine.parts(transcript).map(tidied).joined(separator: "\n\n")
        return (VoiceNoteEngine.note(title: title, body: VoiceNoteEngine.body(words: body, transcript: transcript)), transcript, body)
    }

    /// A valid reply to a summary request: the allowed categories from `system` (at most two), a
    /// point each, quoting a run of words from the supplied passages; the second point also cites
    /// the first quote, so one excerpt is shared.
    static func summaryReply(system: String, input: String) -> String? {
        guard let chunks = try? JSONDecoder().decode([AIChunk].self, from: Data(input.utf8)), let first = chunks.first,
              let line = system.components(separatedBy: "\n").first(where: { $0.contains("Allowed categories: ") }) else { return nil }
        let categories = String(line.components(separatedBy: "Allowed categories: ")[1].dropLast()).components(separatedBy: ", ")
        func quote(_ chunk: AIChunk, from: Int = 2) -> String {
            chunk.text.split(whereSeparator: \.isWhitespace).dropFirst(from).prefix(7).joined(separator: " ")
        }
        let last = chunks.last ?? first
        let points: [[String: Any]] = [
            ["category": categories[0], "text": "I said the plan is to rest this week.",
             "evidence": [["chunkID": first.id, "quote": quote(first)]]],
            ["category": categories.count > 1 ? categories[1] : categories[0], "text": "I came back to work at the end.",
             "evidence": [["chunkID": last.id, "quote": quote(last, from: 9)], ["chunkID": first.id, "quote": quote(first)]]],
        ]
        let data = try! JSONSerialization.data(withJSONObject: ["points": points])
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: The engine's voice-note instruction

    /// The system prompt each style sends, captured from a summary of a short transcript.
    private func prompt(_ style: TranscriptSummaryStyle, singleMicrophone: Bool? = nil) async throws -> String {
        let session = TranscriptSections.Session(title: "Voice memo", text: "**Me:** I walked to the shop and thought about the plan for May.",
                                                 insertion: 0, level: 2, needsTranscriptHeading: false, source: .transcript)
        var captured = ""
        let request: AIRequest = { system, input in
            captured = system
            return Self.summaryReply(system: system, input: input) ?? ""
        }
        let engine = TranscriptSummaryEngine(request: request)
        if let singleMicrophone {
            _ = try await engine.summarize(session, style: style, firstPerson: true, singleMicrophone: singleMicrophone, isCurrent: { true })
        } else {
            _ = try await engine.summarize(session, style: style, firstPerson: true, isCurrent: { true })
        }
        return captured
    }

    private func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Off (the default, and every caller but voice notes), each style's prompt is byte for byte
    /// what it was before the parameter existed (hashes taken on 2c956aec); on, it is that prompt
    /// with the single-microphone instruction after it, naming the style's first category.
    func testThePromptIsUnchangedWithTheVoiceInstructionOff() async throws {
        let before: [TranscriptSummaryStyle: String] = [
            .general: "1972d54032a723ee216afa0d7fb2f0ef3a5b1e535de8eed03d2ae46d7099a81b",
            .therapy: "19d77780ff148cace6c3256649de8c38dee9d3fceebc7ee23b152c274315d27f",
            .journal: "416c7c382299e0558e9f68739c659b9e664b2e99e99a1bd62ed74d78b26500af",
        ]
        for style in TranscriptSummaryStyle.allCases {
            let plain = try await prompt(style)
            XCTAssertEqual(sha256(plain), before[style], "\(style)")
            let off = try await prompt(style, singleMicrophone: false)
            XCTAssertEqual(off, plain, "\(style): off is the default")
            XCTAssertFalse(plain.contains("single-microphone"))
            let on = try await prompt(style, singleMicrophone: true)
            let marker = "\nSummarize all supplied passages"
            let halves = plain.components(separatedBy: marker)
            XCTAssertEqual(halves.count, 2)
            XCTAssertEqual(on, halves[0] + "\n" + TranscriptSummaryEngine.singleMicrophoneRules(style) + marker + halves[1],
                           "\(style): one instruction added, nothing else")
            XCTAssertTrue(TranscriptSummaryEngine.singleMicrophoneRules(style).contains("use \(style.categories[0]) and keep the wording neutral"))
        }
        XCTAssertTrue(TranscriptSummaryEngine.singleMicrophoneRules(.therapy).contains("the Me label covers every voice in the room"))
        XCTAssertTrue(TranscriptSummaryEngine.singleMicrophoneRules(.therapy).contains("for example my therapist"))
    }

    // MARK: Formats

    func testTheFormatsTheirNamesAndPresets() {
        XCTAssertEqual(VoiceFormat.allCases.map(\.title), ["Summary", "Therapy Notes", "Journal Entry", "Tidied Words"])
        XCTAssertEqual(VoiceFormat.allCases.map(\.style), [.general, .therapy, .journal, nil])
        XCTAssertEqual(VoiceFormat.initial, .summary)
        XCTAssertFalse(VoiceDestination.journal.offersFormat, "the journal writes a journal entry: no menu")
        XCTAssertTrue(VoiceDestination.note("garden.md").offersFormat)
        XCTAssertTrue(VoiceDestination.project("Projects/Deal").offersFormat)
        XCTAssertTrue(VoiceDestination.newNote("").offersFormat)
    }

    /// Under 120 words a new recording is Tidied Words whatever is chosen.
    func testAShortMemoIsAlwaysTidiedWords() {
        XCTAssertEqual(VoiceFormat.minimumWords, 120)
        for format in VoiceFormat.allCases {
            XCTAssertEqual(VoiceFormat.effective(format, transcript: Self.speech(words: 119)), .tidied, "\(format)")
            XCTAssertEqual(VoiceFormat.effective(format, transcript: Self.speech(words: 120)), format, "\(format)")
        }
        XCTAssertEqual(VoiceFormat.effective(.therapy, transcript: "  "), .tidied)
    }

    /// The menu's choice is this device's (UserDefaults): Summary before any, then the last picked.
    func testTheChoiceIsRememberedOnTheDevice() throws {
        let suite = "ec-voice-format-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(VoiceFormat.remembered(defaults), .summary)
        let voice = VoiceMemoController(recorder: VoiceMemoTests.FakeRecorder(), transcriber: VoiceMemoTests.UnusedTranscriber(),
                                        directory: { nil }, defaults: defaults)
        XCTAssertEqual(voice.rememberedFormat, .summary)
        XCTAssertFalse(voice.formatChosen)
        voice.chooseFormat(.journal)
        XCTAssertEqual(voice.format, .journal)
        XCTAssertTrue(voice.formatChosen)
        XCTAssertEqual(defaults.string(forKey: VoiceFormat.defaultsKey), "journal")
        XCTAssertEqual(VoiceFormat.remembered(defaults), .journal)
        voice.reset()
        XCTAssertFalse(voice.formatChosen, "a new recording starts unchosen")
        defaults.set("nonsense", forKey: VoiceFormat.defaultsKey)
        XCTAssertEqual(VoiceFormat.remembered(defaults), .summary)
    }

    // MARK: The detector

    private let spoken = "um the price is fine uh we should ship in may and you know ask ana about the contract"
    private let date = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 23, hour: 17, minute: 58))!

    private func newNote(title: String, body: String, transcript: String) -> String {
        VoiceNoteEngine.note(title: title, body: VoiceNoteEngine.body(words: body, transcript: transcript))
    }

    private func text(_ range: NSRange?, in text: String) -> String? {
        range.map { (text as NSString).substring(with: $0) }
    }

    /// The fold exactly as `body(words:transcript:)` writes it from its marker line.
    private func foldText(_ transcript: String) -> String {
        TranscriptFold.block([GranolaTranscriptEntry(text: transcript, speaker: "Me")])! + "\n"
    }

    /// A preset's notes as the engine renders them (lists, label, excerpts).
    private let notes = """
    **Key points**

    - I said the price is fine. [1]
    - I want to ask Ana about the contract. [2] [1]

    **Supporting excerpts**

    > [1] the price is fine

    > [2] ask ana about the contract

    """

    func testARawMemoIsFoundWithItsFallbackTitle() throws {
        let title = VoiceNoteEngine.fallbackTitle(date)
        let note = newNote(title: title, body: spoken, transcript: spoken)
        let memo = try XCTUnwrap(VoiceNoteEngine.memo(in: note))
        XCTAssertEqual(text(memo.body, in: note), "\n" + spoken + "\n\n" + TranscriptFold.label + "\n\n", "the words and the label above the fold")
        XCTAssertEqual(text(memo.fold, in: note), foldText(spoken))
        XCTAssertEqual(NSMaxRange(memo.fold), (note as NSString).length)
        XCTAssertEqual(memo.transcript, spoken)
        XCTAssertEqual(text(memo.fallbackTitle, in: note), title)

        let titled = newNote(title: "Pricing on the walk home", body: spoken, transcript: spoken)
        XCTAssertNil(try XCTUnwrap(VoiceNoteEngine.memo(in: titled)).fallbackTitle, "Claude's title is kept")
    }

    /// Tidied words (the 2026-11-23 note's shape) and a preset's output are memos too.
    func testTidiedAndFormattedMemosAreFound() throws {
        let long = Self.longTidiedNote(title: VoiceNoteEngine.fallbackTitle(date))
        XCTAssertGreaterThan(long.transcript.count, 35_000)
        XCTAssertLessThan(long.transcript.count, 39_000)
        XCTAssertGreaterThan(long.body.count, 31_000)
        XCTAssertLessThan(long.body.count, 35_000)
        XCTAssertEqual(long.body.components(separatedBy: "\n\n").count, 5, "five tidied parts")
        let memo = try XCTUnwrap(VoiceNoteEngine.memo(in: long.note))
        XCTAssertEqual(text(memo.body, in: long.note), "\n" + long.body + "\n\n" + TranscriptFold.label + "\n\n")
        XCTAssertEqual(memo.transcript, long.transcript)
        XCTAssertNotNil(memo.fallbackTitle)

        let formatted = newNote(title: "Pricing", body: notes, transcript: spoken)
        XCTAssertEqual(formatted.components(separatedBy: TranscriptFold.label).count, 2, "one label: the fold joins the excerpts")
        let found = try XCTUnwrap(VoiceNoteEngine.memo(in: formatted))
        XCTAssertEqual(text(found.body, in: formatted), "\n" + notes + "\n", "the lists, label and excerpts")
        XCTAssertEqual(text(found.fold, in: formatted), foldText(spoken))
    }

    /// A memo at the end of a note: under its `### Voice memo · time`, never the note's title.
    func testAMemoAddedToANoteIsFoundUnderItsHeading() throws {
        let heading = GranolaController.voiceMemoTitle(date)
        let start = "# Garden\n\nTomatoes."
        let note = start + VoiceNoteEngine.appendix(to: start, heading: heading, body: VoiceNoteEngine.body(words: notes, transcript: spoken))
        let memo = try XCTUnwrap(VoiceNoteEngine.memo(in: note))
        XCTAssertNil(memo.fallbackTitle, "a ### heading is not the note's title")
        XCTAssertEqual(text(memo.body, in: note), "\n" + notes + "\n")
        // Two memos: the last one.
        let two = note + VoiceNoteEngine.appendix(to: note, heading: heading, body: VoiceNoteEngine.body(words: "Second.", transcript: "second"))
        XCTAssertEqual(try XCTUnwrap(VoiceNoteEngine.memo(in: two)).transcript, "second")
    }

    func testOtherFoldsAndNotesAreNotMemos() {
        let title = VoiceNoteEngine.fallbackTitle(date)
        XCTAssertNil(VoiceNoteEngine.memo(in: "# \(title)\n\n\(spoken)\n"), "no fold")
        XCTAssertNil(VoiceNoteEngine.memo(in: ""))
        // A Granola session's fold, with another speaker: its `[Open in Granola](…)` line, or a
        // meeting note's own “Full transcript” label. (Since Label Speakers, 2026-11-24, a `# title`
        // over a Me/Them fold with neither is read as a labelled voice memo: nothing in the text
        // alone tells the two apart, and no Granola import writes that shape.)
        let block = TranscriptFold.block([GranolaTranscriptEntry(text: spoken, speaker: "Me"),
                                          GranolaTranscriptEntry(text: "sounds good", speaker: "Them")])!
        XCTAssertNil(VoiceNoteEngine.memo(in: "# Standup\n\n[Open in Granola](https://notes.granola.ai/d/x)\n\n" + TranscriptFold.appending(block, to: spoken)))
        XCTAssertNil(VoiceNoteEngine.memo(in: "# Standup\n\n\(spoken)\n\n\(TranscriptFold.meetingLabel)\n\n\(block)\n"))
        XCTAssertNotNil(VoiceNoteEngine.memo(in: "# Standup\n\n" + TranscriptFold.appending(block, to: spoken)))
        // The fold's words inside a code fence are not a fold.
        XCTAssertNil(VoiceNoteEngine.memo(in: "# \(title)\n\n```\n\(spoken)\n\n" + TranscriptFold.marker + "\n\n> **Me:** \(spoken)\n```\n"))
        // No body between the heading and the fold.
        XCTAssertNil(VoiceNoteEngine.memo(in: "# \(title)\n\n" + VoiceNoteEngine.body(words: "", transcript: spoken)))
        // A meeting note's `## Transcript` (one speaker) and a Granola session are not memos.
        XCTAssertNil(VoiceNoteEngine.memo(in: "# Walk\n\n## Transcript\n\n" + VoiceNoteEngine.body(words: spoken, transcript: spoken)))
        XCTAssertNil(VoiceNoteEngine.memo(in: "## 2026-11-23\n\n### Voice memo · 5:58 PM\n\n[Open in Granola](https://notes.granola.ai/d/x)\n\n"
                                          + VoiceNoteEngine.body(words: notes, transcript: spoken)))
    }

    // MARK: Formatting again

    /// Formatting replaces the body exactly once, from the line under the heading to the fold's
    /// marker line: format twice and the note has one excerpts block, one fold with the same bytes,
    /// and the text after the fold untouched.
    func testFormattingAgainReplacesTheBodyOnce() throws {
        let long = Self.longTidiedNote(title: VoiceNoteEngine.fallbackTitle(date))
        let after = "\n## Later\n\nMore of my own words.\n"
        var note = long.note + after
        let fold = try XCTUnwrap(text(VoiceNoteEngine.memo(in: note)?.fold, in: note))
        func apply(_ body: String, title: String?) throws {
            let memo = try XCTUnwrap(VoiceNoteEngine.memo(in: note))
            let edit = try XCTUnwrap(VoiceNoteEngine.reformat(memo, in: note, body: body, title: title))
            note = (note as NSString).replacingCharacters(in: edit.range, with: edit.text)
        }
        try apply(notes, title: "Rest and work")
        XCTAssertEqual(note, "# Rest and work\n\n" + notes + "\n" + fold + after)
        XCTAssertEqual(note, newNote(title: "Rest and work", body: notes, transcript: long.transcript) + after,
                       "laid out exactly as a new note in that format")
        try apply(notes.replacingOccurrences(of: "price", with: "cost"), title: "Ignored")
        XCTAssertTrue(note.hasPrefix("# Rest and work\n\n**Key points**"), "a title that is no longer a fallback stays")
        XCTAssertEqual(note.components(separatedBy: TranscriptFold.label).count, 2, "one excerpts label")
        XCTAssertEqual(note.components(separatedBy: TranscriptFold.marker).count, 2, "one fold")
        XCTAssertEqual(note.components(separatedBy: "> [1] ").count, 2, "one excerpts block")
        XCTAssertEqual(text(VoiceNoteEngine.memo(in: note)?.fold, in: note), fold, "the fold's bytes")
        XCTAssertTrue(note.hasSuffix(fold + after), "everything after the fold untouched")
        // Back to tidied words: the label returns above the fold, once.
        try apply(long.body, title: nil)
        XCTAssertEqual(note, long.note.replacingOccurrences(of: VoiceNoteEngine.fallbackTitle(date), with: "Rest and work") + after)
    }

    /// An appended memo: only its body changes; the note above and the `###` heading stay.
    func testFormattingAnAppendedMemoKeepsTheNoteAboveIt() throws {
        let heading = GranolaController.voiceMemoTitle(date)
        let start = "# Garden\n\nTomatoes."
        let note = start + VoiceNoteEngine.appendix(to: start, heading: heading, body: VoiceNoteEngine.body(words: spoken, transcript: spoken))
        let memo = try XCTUnwrap(VoiceNoteEngine.memo(in: note))
        let edit = try XCTUnwrap(VoiceNoteEngine.reformat(memo, in: note, body: notes, title: "Not used"))
        let result = (note as NSString).replacingCharacters(in: edit.range, with: edit.text)
        XCTAssertEqual(result, start + VoiceNoteEngine.appendix(to: start, heading: heading, body: VoiceNoteEngine.body(words: notes, transcript: spoken)))
    }

    // MARK: The menu

    /// Format Voice Note is one entry (a submenu), first, only in the open note's own “…”: the Mac's
    /// and iOS's counts are the same as with Clean Up Voice Note before it.
    func testTheMenuOffersOneFormatEntryForTheOpenNotesMemo() {
        XCTAssertFalse(NoteMenuPolicy.actions(rowExtras: false, mac: true).contains { $0.action == .formatVoice })
        let mac = NoteMenuPolicy.actions(rowExtras: false, mac: true, voiceFormat: true)
        XCTAssertEqual(mac.map(\.title), ["Format Voice Note", "Pin Note", "Add to Project", "Move to Folder", "Rename…",
                                          "Split into Notes…", "Share", "Show History…", "Move to Trash"])
        XCTAssertLessThanOrEqual(mac.count, 9)
        let phone = NoteMenuPolicy.actions(rowExtras: false, mac: false, voiceFormat: true)
        XCTAssertEqual(phone.first?.title, "Format Voice Note", "iOS too")
        XCTAssertEqual(phone.count, NoteMenuPolicy.actions(rowExtras: false, mac: false).count + 1)
        XCTAssertLessThanOrEqual(phone.count, 9)
        XCTAssertFalse(NoteMenuPolicy.actions(rowExtras: true, mac: true, voiceFormat: true).contains { $0.action == .formatVoice },
                       "never in a row's menu")
        XCTAssertFalse(NoteMenuPolicy.actions(rowExtras: true, mac: false, beside: true, voiceFormat: true).contains { $0.action == .formatVoice })
    }

    // MARK: Cost

    /// The menu asks for the memo once per text edit: on a 75 KB voice note the detector stays in
    /// the range of the raw-only one it replaced, which also compared the words to the fold
    /// (measured side by side on this note, 2026-11-24, Debug: 1.2 ms against 6.7 ms).
    func testTheDetectorOnA75KBNoteIsCheap() throws {
        let transcript = Self.speech(words: 8_000)
        let body = VoiceNoteEngine.parts(transcript).map(Self.tidied).joined(separator: "\n\n")
        let note = "# A long walk\n\n" + body + "\n\n" + TranscriptFold.label + "\n\n" + foldText(transcript)
        XCTAssertGreaterThan((note as NSString).length, 75_000)
        XCTAssertNotNil(VoiceNoteEngine.memo(in: note))
        let runs = 20
        let clock = ContinuousClock()
        let each = clock.measure { for _ in 0..<runs { _ = VoiceNoteEngine.memo(in: note) } } / runs
        print("voice memo detector on \((note as NSString).length) characters: \(each)")
        XCTAssertLessThan(each, .milliseconds(20) * testMachineScale)
    }
}
