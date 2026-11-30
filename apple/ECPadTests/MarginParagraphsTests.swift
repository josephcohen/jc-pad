import XCTest

/// Margin notes' paragraphs (`MarginParagraphs`) and box placement (`MarginLayout`): pure.
final class MarginParagraphsTests: XCTestCase {
    static let path = "Work/margins.md"

    static let first = "The harbor was quiet this morning, and I walked the long way round to watch the boats come in."
    static let second = "I keep coming back to the same question about work: what would I build if nobody were watching me?"
    static let third = "Dinner with Sam ran late. We talked about moving, about money, and about how tired we both are lately."

    static let note = """
    # Margins

    \(first)

    ## A heading that is long enough to have twelve words in it if it were prose

    \(second)

    Too short to comment on.

    ```
    let code = "a fenced block with more than twelve words in it so it would count if it were prose"
    ```

    [Open in Granola](https://notes.granola.ai/d/abc)

    \(third)
    """

    func testSplitKeepsProseAndSkipsHeadingsFencesLinksAndShortBlocks() {
        let paragraphs = MarginParagraphs.split(Self.note, path: Self.path)
        XCTAssertEqual(paragraphs.map(\.text), [Self.first, Self.second, Self.third])
        let ns = Self.note as NSString
        for p in paragraphs {
            XCTAssertEqual(ns.substring(with: p.range), p.text, "A paragraph is exactly the note's text at its range")
            XCTAssertEqual(p.id, MarginParagraphs.id(path: Self.path, text: p.text))
            XCTAssertEqual(p.id.count, 64)
        }
    }

    func testBlankLineBlocksSpanLinesAndHeadingsSplitThem() {
        let text = "\(Self.first)\nand the same paragraph goes on after a soft line break.\n# Title\n\(Self.second)"
        let paragraphs = MarginParagraphs.split(text, path: Self.path)
        XCTAssertEqual(paragraphs.map(\.text), ["\(Self.first)\nand the same paragraph goes on after a soft line break.", Self.second])
        XCTAssertFalse(MarginParagraphs.split("#hashtag \(Self.first)", path: Self.path).isEmpty, "#word is not a heading")
        XCTAssertTrue(MarginParagraphs.split("~~~\n\(Self.first)\n~~~", path: Self.path).isEmpty, "Tilde fences count too")
    }

    func testFullTranscriptsNeverCount() {
        let secret = "zanzibarquokka"
        let turn = "I said \(secret) again and again, many more words than twelve, so it would surely count as a paragraph."
        let text = """
        \(Self.first)

        **Supporting excerpts**

        > [1] A short quote.

        > **Full transcript**

        > **Me:** \(turn)

        > **Them:** \(turn)
        """
        XCTAssertFalse(TranscriptFold.ranges(in: text).isEmpty)
        let paragraphs = MarginParagraphs.split(text, path: Self.path)
        XCTAssertEqual(paragraphs.map(\.text), [Self.first])
        XCTAssertFalse(paragraphs.contains { $0.text.contains(secret) })
        // Without the transcript marker the same turn is ordinary prose.
        XCTAssertTrue(MarginParagraphs.split("> **Me:** \(turn)", path: Self.path).contains { $0.text.contains(secret) })
    }

    func testIDsSurviveEditsElsewhereAndLocateFollowsThem() throws {
        let before = MarginParagraphs.split(Self.note, path: Self.path)
        let inserted = "A brand new opening paragraph, written above everything else, with plenty of words to count.\n\n"
        let edited = inserted + Self.note.replacingOccurrences(of: "Too short to comment on.", with: "Short.")
        let after = MarginParagraphs.split(edited, path: Self.path)
        XCTAssertEqual(after.count, before.count + 1)
        XCTAssertEqual(Array(after.dropFirst()).map(\.id), before.map(\.id), "Offsets never enter the id")
        let id = before[1].id
        let range = try XCTUnwrap(MarginParagraphs.locate(id, in: edited, path: Self.path))
        XCTAssertEqual((edited as NSString).substring(with: range), Self.second)
        XCTAssertEqual(range.location, before[1].range.location + (inserted as NSString).length)
        XCTAssertNil(MarginParagraphs.locate(id, in: edited.replacingOccurrences(of: "build", with: "make"), path: Self.path),
                     "A paragraph whose words changed is a new paragraph")
        XCTAssertNotEqual(MarginParagraphs.split(Self.note, path: "Other/note.md")[0].id, before[0].id, "The path is part of the id")
    }

    func testNormalizedIgnoresCaseWhitespaceAndPunctuation() {
        XCTAssertEqual(MarginParagraphs.normalized("  The Harbor,\n was   QUIET. "), "the harbor was quiet")
        XCTAssertEqual(MarginParagraphs.id(path: Self.path, text: "The harbor  was quiet."),
                       MarginParagraphs.id(path: Self.path, text: "the harbor\nwas quiet"))
    }

    func testShiftKeepsARangeOnItsParagraph() {
        let range = NSRange(location: 10, length: 20)
        XCTAssertEqual(MarginParagraphs.shift(range, replacing: NSRange(location: 2, length: 0), with: 5), NSRange(location: 15, length: 20))
        XCTAssertEqual(MarginParagraphs.shift(range, replacing: NSRange(location: 10, length: 0), with: 1), NSRange(location: 11, length: 20),
                       "Return at the paragraph's start pushes it down")
        XCTAssertEqual(MarginParagraphs.shift(range, replacing: NSRange(location: 2, length: 4), with: 0), NSRange(location: 6, length: 20))
        XCTAssertEqual(MarginParagraphs.shift(range, replacing: NSRange(location: 15, length: 0), with: 3), NSRange(location: 10, length: 23))
        XCTAssertEqual(MarginParagraphs.shift(range, replacing: NSRange(location: 30, length: 0), with: 3), range)
        XCTAssertEqual(MarginParagraphs.shift(range, replacing: NSRange(location: 40, length: 5), with: 0), range)
        XCTAssertEqual(MarginParagraphs.shift(range, replacing: NSRange(location: 5, length: 10), with: 2), NSRange(location: 7, length: 15))
        XCTAssertEqual(MarginParagraphs.shift(range, replacing: NSRange(location: 0, length: 50), with: 0).length, 0)
    }
}

final class MarginLayoutTests: XCTestCase {
    func testBoxesSitAtTheirAnchorsAndStackOnCollision() {
        let tops = MarginLayout.place([(id: "c", minY: 400, height: 50),
                                       (id: "a", minY: 100, height: 80),
                                       (id: "b", minY: 120, height: 40)], gap: 6)
        XCTAssertEqual(tops["a"], 100)
        XCTAssertEqual(tops["b"], 186, "Pushed below a, one gap apart")
        XCTAssertEqual(tops["c"], 400, "Room again: back at its anchor")
    }

    func testAChainOfCollisionsKeepsPushing() {
        let tops = MarginLayout.place([(id: "a", minY: 0, height: 100), (id: "b", minY: 10, height: 100), (id: "c", minY: 20, height: 10)], gap: 5)
        XCTAssertEqual(tops["b"], 105)
        XCTAssertEqual(tops["c"], 210)
        XCTAssertTrue(MarginLayout.place([], gap: 6).isEmpty)
    }

    /// The margin column right of the text column, as both platforms' overlays place it; it holds a
    /// box exactly when `Theme.marginColumnFits` says the pane is wide enough, at every line width.
    func testTheColumnSitsRightOfTheTextAndFitsExactlyWhereThePaneDoes() {
        var theme = Theme.standard
        let at1000 = MarginLayout.column(columnRight: 142 + 520, viewWidth: 1000, theme: theme)
        XCTAssertEqual(at1000.x, 142 + 520 + theme.marginNoteGap)
        XCTAssertEqual(at1000.boxWidth, theme.marginNoteWidth)
        XCTAssertEqual(at1000.cardWidth, theme.marginThreadWidth)
        let squeezed = MarginLayout.column(columnRight: theme.editorPadXCompact + 520, viewWidth: 732, theme: theme)
        XCTAssertEqual(squeezed.boxWidth, 732 - (theme.editorPadXCompact + 520) - 2 * theme.marginNoteGap)
        XCTAssertEqual(theme.marginPaneSqueezed, 732, "Medium line width")
        for width in TypographyPreferences.LineWidth.allCases {
            theme.typography.lineWidth = width
            for pane in stride(from: CGFloat(500), through: 1600, by: 0.5) {
                let left = theme.editorColumnLeft(paneWidth: pane, margins: true)
                let measure = pane - 2 * theme.editorColumnInset(paneWidth: pane)
                let box = MarginLayout.column(columnRight: left + measure, viewWidth: pane, theme: theme).boxWidth
                XCTAssertEqual(box >= theme.marginNoteMinWidth, theme.marginColumnFits(paneWidth: pane), "\(width) at \(pane)")
            }
        }
    }
}
