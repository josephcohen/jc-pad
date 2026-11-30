import AppKit
import XCTest

/// The full transcript inside a session's "Supporting excerpts" fold: turns, labels, whitespace,
/// containment of Markdown-looking speech, placement, and what the AI exclusion removes.
@MainActor
final class TranscriptFoldTests: XCTestCase {
    private func entry(_ speaker: String, _ text: String) -> GranolaTranscriptEntry { .init(text: text, speaker: speaker) }

    private func loc(_ s: String, _ needle: String) -> Int { (s as NSString).range(of: needle).location }

    private func folds(_ text: NSAttributedString) -> [NSRange] {
        HiddenMarkup.runs(in: text, string: text.string as NSString, near: NSRange(location: 0, length: text.length))
            .filter { $0.kind == .folded }.map(\.range)
    }

    private func styled(_ s: String) -> NSMutableAttributedString {
        let text = NSMutableAttributedString(string: s)
        _ = MarkdownHighlighter().highlight(text, around: NSRange(location: 0, length: text.length))
        return text
    }

    /// A therapy note as imports write it: newest first, the middle session without excerpts.
    nonisolated static let note = """
        # Therapy

        ## 2026-09-28

        ### Therapy

        [Open in Granola](https://notes.granola.ai/d/aaa)

        **Key points**

        - I will be away next week. [1]

        **Supporting excerpts**

        > [1] I'm away next week.

        > [2] Back on the sixth.

        ## 2026-09-21

        ### Therapy

        [Open in Granola](https://notes.granola.ai/d/bbb)

        Notes I wrote myself.

        ## 2026-09-14

        ### Therapy

        [Open in Granola](https://notes.granola.ai/d/ccc)

        **Key points**

        - A point. [1]

        **Supporting excerpts**

        > [1] A quote.

        """

    // MARK: Turns and labels

    func testConsecutiveEntriesFromOneSpeakerAreOneTurn() {
        let turns = TranscriptFold.turns([entry("Me", "Hi."), entry("Me", "How are you?"), entry("Them", "Good."),
                                          entry("Them", ""), entry("Them", "And you?"), entry("Me", "Fine.")], other: "Therapist")
        XCTAssertEqual(turns, [.init(speaker: "Me", text: "Hi. How are you?"), .init(speaker: "Therapist", text: "Good. And you?"),
                               .init(speaker: "Me", text: "Fine.")])
    }

    func testSpeakerLabels() {
        XCTAssertEqual(TranscriptFold.speakerLabel("Me"), "Me")
        XCTAssertEqual(TranscriptFold.speakerLabel("Them"), "Them")
        XCTAssertEqual(TranscriptFold.speakerLabel("Them", other: "Therapist"), "Therapist")
        XCTAssertEqual(TranscriptFold.speakerLabel("Dr. **Jane** [Smith]:"), "Dr. Jane Smith")
        XCTAssertEqual(TranscriptFold.speakerLabel("Ann\nLee"), "Ann Lee")
        XCTAssertEqual(TranscriptFold.speakerLabel("  **  "), "Speaker")
        XCTAssertEqual(TranscriptFold.speakerLabel(String(repeating: "x", count: 80)).count, 40)
    }

    /// Only whitespace changes: every separator (CRLF, U+2028/2029, NEL, tabs, NBSP) becomes one
    /// space, control characters go, punctuation and Markdown-looking text stay as said.
    func testWordsAreVerbatimWithWhitespaceNormalized() {
        let said = "  Line one,\r\nline two\u{2028}three\u{2029}four\u{85}five\tsix\u{A0}seven\u{0}\u{7}   *eight* `nine` ‘ten’ — ok  "
        XCTAssertEqual(TranscriptFold.normalized(said), "Line one, line two three four five six seven *eight* `nine` ‘ten’ — ok")
    }

    func testBlockShape() throws {
        let block = try XCTUnwrap(TranscriptFold.block([entry("Me", "Hello."), entry("Them", "Hi.\nWelcome.")], other: "Therapist"))
        XCTAssertEqual(block, "> **Full transcript**\n\n> **Me:** Hello.\n\n> **Therapist:** Hi. Welcome.")
        XCTAssertNil(TranscriptFold.block([entry("Me", "  "), entry("Them", "\n")]))
    }

    // MARK: Containment

    /// Speech that looks like Markdown stays inside its own quote line: no heading, fence, list,
    /// label or second transcript appears, the fold covers the block and the next session's
    /// heading is still a heading.
    func testMarkdownLookingSpeechCannotBreakOut() throws {
        let hostile = [
            "# Not a heading", "\n## 2026-01-01\n\n### Injected", "```swift\ncode", "> nested", "- a list", "1. item",
            "**Supporting excerpts**", "> **Full transcript**", "[Open in Granola](https://x.y/z)", "<script>x</script>",
            "**unclosed bold", "[link](http://a.b) and `tick", "\\", "---", "| a | b |", "~~~", "[ref]: http://ref.example"
        ]
        let block = try XCTUnwrap(TranscriptFold.block(hostile.map { entry("Speaker \($0.count)", $0) }))
        for line in block.components(separatedBy: "\n") where !line.isEmpty {
            XCTAssertTrue(line.hasPrefix("> **"), line)
        }
        let text = (Self.note as NSString).replacingCharacters(in: NSRange(location: loc(Self.note, "> [2] Back on the sixth.\n") + 25, length: 0),
                                                               with: "\n" + block + "\n")
        XCTAssertEqual(NoteOutline.headings(in: text).map(\.title), NoteOutline.headings(in: Self.note).map(\.title))
        XCTAssertEqual(TranscriptFold.ranges(in: text).count, 1)
        let t = styled(text)
        let fold = try XCTUnwrap(folds(t).first)
        let label = loc(text, TranscriptFold.label)
        XCTAssertEqual(fold.location, label + (TranscriptFold.label as NSString).length)
        let lastLine = (block as NSString).components(separatedBy: "\n").last!
        XCTAssertEqual(NSMaxRange(fold), loc(text, lastLine) + (lastLine as NSString).length + 1, "the fold ends with the transcript")
        let next = loc(text, "## 2026-09-21")
        XCTAssertNil(t.attribute(.mdHidden, at: next + 3, effectiveRange: nil), "the next heading shows")
        XCTAssertNil(t.attribute(.mdBlock, at: next + 3, effectiveRange: nil))
        t.enumerateAttribute(.mdBlock, in: NSRange(location: 0, length: t.length)) { value, _, _ in
            XCTAssertNotEqual(value as? String, MarkdownHighlighter.Block.code, "no code block opened")
        }
    }

    // MARK: Placement

    func testAppendingAfterTheLastExcerpt() {
        let summary = "**Key points**\n\n- One. [1]\n\n**Supporting excerpts**\n\n> [1] Quote.\n"
        let block = "> **Full transcript**\n\n> **Me:** Words."
        XCTAssertEqual(TranscriptFold.appending(block, to: summary),
                       "**Key points**\n\n- One. [1]\n\n**Supporting excerpts**\n\n> [1] Quote.\n\n> **Full transcript**\n\n> **Me:** Words.\n")
        XCTAssertEqual(TranscriptFold.appending(block, to: "Prose only.\n"),
                       "Prose only.\n\n**Supporting excerpts**\n\n> **Full transcript**\n\n> **Me:** Words.\n")
    }

    func testInsertionIntoEachKindOfSession() throws {
        let block = "> **Full transcript**\n\n> **Me:** Words."
        let headings = NoteOutline.headings(in: Self.note)
        // With excerpts: right after the last quote, one blank line on each side.
        let first = try XCTUnwrap(TranscriptFold.session(linkedTo: "https://notes.granola.ai/d/aaa", in: Self.note, headings: headings))
        let a = try XCTUnwrap(TranscriptFold.insertion(of: block, session: first, in: Self.note))
        XCTAssertEqual(a.location, loc(Self.note, "> [2] Back on the sixth.\n") + 25)
        XCTAssertEqual(a.text, "\n" + block + "\n")
        // Without excerpts: a new label after the session's last line.
        let second = try XCTUnwrap(TranscriptFold.session(linkedTo: "https://notes.granola.ai/d/bbb", in: Self.note, headings: headings))
        let b = try XCTUnwrap(TranscriptFold.insertion(of: block, session: second, in: Self.note))
        XCTAssertEqual(b.location, loc(Self.note, "Notes I wrote myself.\n") + 22)
        XCTAssertEqual(b.text, "\n**Supporting excerpts**\n\n" + block + "\n")
        // The last session ends the note.
        let third = try XCTUnwrap(TranscriptFold.session(linkedTo: "https://notes.granola.ai/d/ccc", in: Self.note, headings: headings))
        XCTAssertEqual(NSMaxRange(third), (Self.note as NSString).length)
        let c = try XCTUnwrap(TranscriptFold.insertion(of: block, session: third, in: Self.note))
        XCTAssertEqual(c.location, (Self.note as NSString).length)
        XCTAssertNil(TranscriptFold.session(linkedTo: "https://notes.granola.ai/d/zzz", in: Self.note))

        // A session that already has one gets nothing.
        let filled = (Self.note as NSString).replacingCharacters(in: NSRange(location: a.location, length: 0), with: a.text)
        let again = try XCTUnwrap(TranscriptFold.session(linkedTo: "https://notes.granola.ai/d/aaa", in: filled))
        XCTAssertNil(TranscriptFold.insertion(of: block, session: again, in: filled))
        XCTAssertTrue(TranscriptFold.hasTranscript(in: again, of: filled))
        XCTAssertFalse(TranscriptFold.hasTranscript(in: second, of: Self.note))
    }

    func testInsertionEdgeLines() {
        let block = "> **Full transcript**\n\n> **Me:** W."
        // The last quote has no line break: it gets one, then a blank line.
        let open = "**Supporting excerpts**\n\n> [1] q"
        let p = TranscriptFold.insertion(of: block, session: NSRange(location: 0, length: (open as NSString).length), in: open)
        XCTAssertEqual(p.map { ($0.location, $0.text) }?.0, (open as NSString).length)
        XCTAssertEqual(p?.text, "\n\n" + block + "\n")
        // Text right below the quotes keeps a blank line from the transcript (no lazy continuation).
        let tight = "**Supporting excerpts**\n\n> [1] q\nMy note.\n"
        let q = TranscriptFold.insertion(of: block, session: NSRange(location: 0, length: (tight as NSString).length), in: tight)
        XCTAssertEqual(q?.text, "\n" + block + "\n\n")
        // A label with no quotes takes the transcript right below it.
        let bare = "**Supporting excerpts**\n\nProse.\n"
        let r = TranscriptFold.insertion(of: block, session: NSRange(location: 0, length: (bare as NSString).length), in: bare)
        XCTAssertEqual(r?.location, 24)
        XCTAssertEqual(r?.text, "\n" + block + "\n")
    }

    // MARK: What AI pipelines leave out

    /// Every transcript goes in, then `removing` gives back the note exactly as it was.
    func testRemovingGivesBackTheNoteBeforeTranscripts() throws {
        var text = Self.note
        let blocks = ["aaa": "Me said one.", "bbb": "Me said two.", "ccc": "Me said three."]
        for (id, words) in blocks.sorted(by: { $0.key > $1.key }) {
            let block = try XCTUnwrap(TranscriptFold.block([entry("Me", words), entry("Them", "Reply to \(id).")], other: "Therapist"))
            let session = try XCTUnwrap(TranscriptFold.session(linkedTo: "https://notes.granola.ai/d/\(id)", in: text))
            let place = try XCTUnwrap(TranscriptFold.insertion(of: block, session: session, in: text))
            text = (text as NSString).replacingCharacters(in: NSRange(location: place.location, length: 0), with: place.text)
        }
        XCTAssertEqual(TranscriptFold.ranges(in: text).count, 3)
        XCTAssertEqual(TranscriptFold.removing(from: text), Self.note)
        let kept = TranscriptFold.removing(from: text)
        for words in ["said one", "said two", "said three", "Reply to", "Full transcript"] { XCTAssertFalse(kept.contains(words), words) }
        XCTAssertTrue(kept.contains("> [2] Back on the sixth."))
        // Included parts tile the rest of the text.
        let included = TranscriptFold.included(NSRange(location: 0, length: (text as NSString).length), of: text)
        XCTAssertEqual(included.map { (text as NSString).substring(with: $0) }.joined(), Self.note)
        XCTAssertEqual(TranscriptFold.removing(from: Self.note), Self.note)
        XCTAssertEqual(TranscriptFold.included(NSRange(location: 3, length: 10), of: Self.note), [NSRange(location: 3, length: 10)])
    }

    // MARK: Snapshots

    /// A therapy session with its transcript folded (light, dark) and unfolded (light, dark):
    /// `apple/build/snapshots/transcript-{collapsed,expanded}-{light,dark}.png`.
    func testSnapshots() throws {
        let block = try XCTUnwrap(TranscriptFold.block([
            .init(text: "I'm going to be away next week, so I wanted to plan ahead.", speaker: "Me"),
            .init(text: "Thank you for telling me. How are you feeling about the trip?", speaker: "Them"),
            .init(text: "Mostly excited.", speaker: "Me"),
            .init(text: "A little nervous about the flight, honestly.", speaker: "Me"),
            .init(text: "Let's stay with the nervous part for a moment. What comes up?", speaker: "Them"),
            .init(text: "That I won't have the routine that keeps me steady.", speaker: "Me")
        ], other: "Therapist"))
        let summary = """
            **Key points**

            - I will be away next week and want a plan for the routine. [1] [2]

            **Next steps**

            - We will meet again on the sixth. [3]

            **Supporting excerpts**

            > [1] I'm going to be away next week, so I wanted to plan ahead.

            > [2] That I won't have the routine that keeps me steady.

            > [3] Back on the sixth.

            """
        let text = "# Therapy\n\n## 2026-09-28\n\n### Therapy\n\n[Open in Granola](https://notes.granola.ai/d/aaa)\n\n"
            + TranscriptFold.appending(block, to: summary) + "\n## 2026-09-21\n\n### Therapy\n\nNotes I wrote myself.\n"
        let size = NSSize(width: 900, height: 1500)
        for dark in [false, true] {
            let collapsed = try XCTUnwrap(EditorSnapshotTests.render(text, dark: dark, size: size))
            print("snapshot: \(try EditorSnapshotTests.write(collapsed, name: "transcript-collapsed-\(dark ? "dark" : "light")").path)")
            let expanded = try XCTUnwrap(EditorSnapshotTests.render(text, dark: dark, size: size) {
                _ = $0.toggleExcerpts(at: self.loc(text, TranscriptFold.label))
            })
            print("snapshot: \(try EditorSnapshotTests.write(expanded, name: "transcript-expanded-\(dark ? "dark" : "light")").path)")
        }
    }

    func testMarkerInsideCodeIsNotATranscript() {
        let text = "```\n> **Full transcript**\n\n> **Me:** code\n```\n"
        XCTAssertEqual(TranscriptFold.ranges(in: text), [])
    }

    func testTranscriptWithoutItsLabelIsStillLeftOut() {
        let text = "Intro.\n\n> **Full transcript**\n\n> **Me:** Hidden.\n\nAfter."
        XCTAssertEqual(TranscriptFold.removing(from: text), "Intro.\n\nAfter.")
    }
}
