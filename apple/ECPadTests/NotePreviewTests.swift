import XCTest

/// Card previews start with the note's own words (`NotePreview` inside `MarkdownText.excerpt`).
/// Synthetic text only.
final class NotePreviewTests: XCTestCase {
    private func preview(_ content: String) -> String { MarkdownText.excerpt(content) }

    func testLongBlankRunsKeepTheSameFilteredLookahead() {
        let blanks = String(repeating: " \t\n", count: 10_000)
        XCTAssertEqual(preview(blanks + "# Note\n" + blanks + "Partnership Frustrations\n" + blanks
            + "![Image](image.png)\n---\nLosing patience with the repeated delays."),
            "Losing patience with the repeated delays.")
    }

    func testLongDateAndBylineLineIsSkipped() {
        XCTAssertEqual(preview("# Business pivot thoughts\n\nSunday, October 18, 2026 · 10:47 AM · Eddie Cohen\n\nJoe reached out."),
                       "Joe reached out.")
        XCTAssertEqual(preview("# Standup\n\nOctober 14, 2026 · Ana Ruiz, Ben Ode\n\nNotes went well."), "Notes went well.")
    }

    func testNumericDateStampsAreSkipped() {
        for stamp in ["10.16.26", "10.14.26", "2026-10-12", "9/14/26", "Oct 18", "## 2026-10-18"] {
            XCTAssertEqual(preview("# Journal\n\n\(stamp)\n\nWoke early."), "Woke early.", stamp)
        }
    }

    func testBareLabelsAreSkipped() {
        for label in ["Summary", "## Summary", "## Summary (Claude)", "Where we are", "Notes", "Notes:", "**Key points**",
                      "### Therapy notes (Claude)"] {
            XCTAssertEqual(preview("# Plan\n\n\(label)\n\nShip on Friday."), "Ship on Friday.", label)
        }
    }

    func testShortHeadingLikeOpeningLabelsAreSkipped() {
        XCTAssertEqual(preview("# Note\n\nPartnership Frustrations\n\nLosing patience with the repeated delays."),
                       "Losing patience with the repeated delays.")
        XCTAssertEqual(preview("# Note\n\nEmotional State and Trigger\n\nJoe reached out after months of silence."),
                       "Joe reached out after months of silence.")
    }

    func testRealOpeningSentenceWithoutPunctuationIsKept() {
        XCTAssertEqual(preview("# Note\n\nI feel stuck right now\n\nThe repeated delays are exhausting."),
                       "I feel stuck right now The repeated delays are exhausting.")
    }

    func testTitleRepeatAndDisclosureAreSkipped() {
        XCTAssertEqual(preview("# Plan\n\nPlan\n\nShip on Friday."), "Ship on Friday.", "a plain repeat of the heading")
        XCTAssertEqual(preview("Plan\nPlan.\nShip on Friday."), "Ship on Friday.", "a repeat of the first line")
        XCTAssertEqual(preview("# Talk\n\n## Summary (Claude)\n\nAI summary of this transcript.\n\nWe agreed."), "We agreed.")
        XCTAssertEqual(preview("# Sync\n\n[Open in Granola](https://notes.granola.ai/d/1)\n\nAgenda set."), "Agenda set.")
    }

    func testLocalPathsAndScreenshotNamesAreSkipped() {
        for line in ["/Users/eddie/Desktop/CleanShot 2026-10-12 at 09.41.03@2x.png", "~/Downloads/brief.pdf",
                     "CleanShot 2026-10-12 at 09.41.03.png", "Screenshot 2026-10-12 at 9.41.03 AM.png", "IMG_2041.HEIC"] {
            XCTAssertEqual(preview("# Ideas\n\n\(line)\n\nA quieter home screen."), "A quieter home screen.", line)
        }
    }

    func testMarkdownSyntaxIsRenderedOrDropped() {
        XCTAssertEqual(preview("# Today\n\n- [ ] Call Joe\n- [x] Send deck"), "☐ Call Joe ☑ Send deck")
        XCTAssertEqual(preview("# Today\n\n[ ] Call Joe"), "☐ Call Joe")
        XCTAssertEqual(preview("# Today\n\n**Bold** start with [a link](https://x.y) and [[Wiki page]]."),
                       "Bold start with a link and Wiki page.")
        XCTAssertEqual(preview("# Today\n\n      - nested item"), "nested item")
    }

    func testNothingLeftMeansNoPreview() {
        XCTAssertEqual(preview("# Plan\n\nSummary\n\n10.16.26\n"), "")
        let sheet = SheetMeta(path: "a.md", title: "Plan", excerpt: "", mtime: .now, group: "", content: "# Plan\n\nSummary")
        XCTAssertEqual(NoteCardItem.preview(sheet), "", "the card draws no preview line")
    }

    func testTranscriptHeadingEndsPreviewEvenAfterAShortSummary() {
        for heading in ["## Transcript", "  ## transcript ##"] {
            XCTAssertEqual(preview("# Meeting\n\n## Summary\n\nWe agreed to meet Friday.\n\n\(heading)\n\nA topic\n\n**Me:** Synthetic greeting."),
                           "We agreed to meet Friday.")
            XCTAssertEqual(preview("# Meeting\n\n\(heading)\n\nUnlabeled transcript words."), "")
        }
    }

    func testFoldedTranscriptsAndSpeakerLinesNeverBecomePreview() {
        let folded = TranscriptFold.appending(TranscriptFold.block([.init(text: "Synthetic raw words.", speaker: "Dana")])!,
                                              to: "# Meeting\n")
        XCTAssertEqual(preview(folded), "")
        XCTAssertEqual(preview(folded + "\nMy own reflection afterwards."), "My own reflection afterwards.")
        for speaker in ["Me:", "**Me:**", "Them:", "**Them:**", "Therapist:", "**Therapist:**"] {
            XCTAssertEqual(preview("# Session\n\n\(speaker) Synthetic greeting.\n\nMy own reflection."), "My own reflection.")
        }
        XCTAssertEqual(preview("# Session\n\n**My reflections**\n\nI made time to rest.\n\n**Supporting excerpts**\n\n> [1] Raw synthetic words.\n\nAnother reflection."),
                       "I made time to rest. Another reflection.")
    }

    func testMeetingMetadataWithSourceLinkIsSkipped() {
        XCTAssertEqual(preview("# Session\n\nMonday, October 12, 2026 · Dana Lee · [Open in Granola](https://notes.granola.ai/d/synthetic)\n\n## Summary\n\nI made time to rest."),
                       "I made time to rest.")
    }

    func testOrdinaryOpeningLinesAreKept() {
        XCTAssertEqual(preview("# Walk\n\nSunday I went to the park at 10:30."), "Sunday I went to the park at 10:30.")
        XCTAssertEqual(preview("# Walk\n\nI met Joe · 3 pm"), "I met Joe · 3 pm")
        XCTAssertEqual(preview("# Plan\n\nSummary of the trip: three cities."), "Summary of the trip: three cities.")
        XCTAssertEqual(preview("# Plan\n\nShip.\n\nSummary"), "Ship. Summary", "only leading lines are skipped")
    }
}
