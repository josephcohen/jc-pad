import XCTest

final class NoteOutlineTests: XCTestCase {
    func testDatesContainPeerSectionsAndResetAtNextDateOrHigherHeading() {
        let text = "# Notes\n## 2.16.26\n## Career\n### Details\n## Relationships\n## 2.23.26\n## Reflections\n# Other\n## Appendix"
        let headings = NoteOutline.headings(in: text)
        let entries = NoteOutline.entries(for: headings)
        XCTAssertEqual(entries.map(\.displayLevel), [1, 2, 3, 4, 3, 2, 3, 1, 2])
        XCTAssertEqual(entries.map(\.heading), headings, "Source levels and navigation offsets must stay intact")
    }

    func testPanelOmitsTheTitleHeading() {
        let titled = NoteOutline.headings(in: "# Harbor Notes\n## Second\n### Third\n## Fourth")
        let panel = NoteOutline.panelEntries(for: titled)
        XCTAssertEqual(panel.map(\.heading.title), ["Second", "Third", "Fourth"])
        XCTAssertEqual(panel.map(\.displayLevel), [1, 2, 1], "the rest moves up a level")
        XCTAssertTrue(NoteOutline.panelEntries(for: NoteOutline.headings(in: "# Only a title\nText.")).isEmpty)
        // Another H1 keeps levels; a note whose first heading is not an H1 keeps everything.
        let twoTops = NoteOutline.headings(in: "# Title\n## A\n# Appendix\n## B")
        XCTAssertEqual(NoteOutline.panelEntries(for: twoTops).map(\.displayLevel), [2, 1, 2])
        let untitled = NoteOutline.headings(in: "Intro.\n## A\n# B")
        XCTAssertEqual(NoteOutline.panelEntries(for: untitled).count, 2)
    }

    func testProperlyNestedSectionsAndOrdinaryOutlinesKeepTheirLevels() {
        let text = "# Notes\n## 2026-02-16\n### Session\n#### Summary\n## February 23, 2026\n### Session\n# Appendix\n## Topic\n### Details"
        let headings = NoteOutline.headings(in: text)
        XCTAssertEqual(NoteOutline.entries(for: headings).map(\.displayLevel), headings.map(\.level))
    }

    func testDateRecognitionRequiresACompleteValidDate() {
        for title in ["2.16.2026", "02/16/2026", "**2.16.26**"] {
            let headings = NoteOutline.headings(in: "## \(title)\n## Topic")
            XCTAssertEqual(NoteOutline.entries(for: headings).map(\.displayLevel), [2, 3])
        }
        for title in ["Version 2.16.26", "2.30.26", "13.16.26", "2026-02-30", "February reflections"] {
            let headings = NoteOutline.headings(in: "## \(title)\n## Topic")
            XCTAssertEqual(NoteOutline.entries(for: headings).map(\.displayLevel), [2, 2])
        }
    }

    /// Noon on 2026-10-04 in the local calendar, for year-less headings.
    private let today: Date = {
        var components = DateComponents(year: 2026, month: 10, day: 4, hour: 12)
        components.timeZone = .current
        return Calendar(identifier: .gregorian).date(from: components)!
    }()

    private func key(_ title: String) -> String? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return NoteOutline.dateKey(title, today: today, calendar: calendar)
    }

    func testDateKeyReadsHandwrittenFormats() {
        let cases: [(String, String)] = [
            ("2026-10-04", "2026-10-04"), ("October 4, 2026", "2026-10-04"), ("Oct 4, 2026", "2026-10-04"),
            ("Oct. 4, 2026", "2026-10-04"), ("Sept 4, 2026", "2026-09-04"), ("October 4 2026", "2026-10-04"),
            ("10/4/2026", "2026-10-04"), ("10/4/26", "2026-10-04"), ("10.4.26", "2026-10-04"), ("10.04.2026", "2026-10-04"),
            ("10-4-2026", "2026-10-04"), ("10-4-26", "2026-10-04"), ("2026/10/04", "2026-10-04"), ("2026.10.4", "2026-10-04"),
            ("4 October 2026", "2026-10-04"), ("4 Oct 2026", "2026-10-04"), ("4th October 2026", "2026-10-04"),
            ("Saturday, October 4, 2026", "2026-10-04"), ("Sat Oct 4, 2026", "2026-10-04"), ("Sun, Oct. 4, 2026", "2026-10-04"),
            ("Thursday 1 October 2026", "2026-10-01"), ("October 4th, 2026", "2026-10-04"), ("Oct 1st, 2026", "2026-10-01"),
            ("October 2nd 2026", "2026-10-02"), ("October 3rd, 2026", "2026-10-03"),
            ("October 4, 2026 — Date with Natasha", "2026-10-04"), ("10/4/26 - Run", "2026-10-04"),
            ("2026-10-04 – Walk", "2026-10-04"), ("October 4, 2026: Notes", "2026-10-04"), ("Oct 4, 2026 · Dinner", "2026-10-04"),
            ("**October 4, 2026**", "2026-10-04"), ("12.25.99", "1999-12-25"), ("2.29.24", "2024-02-29"),
            // Year-less: the latest such day not after today (2026-10-04).
            ("October 4", "2026-10-04"), ("Oct 3", "2026-10-03"), ("4 October", "2026-10-04"), ("October 5", "2025-10-05"),
            ("Dec 25", "2025-12-25"), ("January 2", "2026-01-02"), ("Saturday, October 3 — Hike", "2026-10-03")
        ]
        for (title, day) in cases { XCTAssertEqual(key(title), day, title) }
    }

    func testDateKeyRejectsWhatIsNotADay() {
        for title in ["2026-13-01", "Version 2.3.4", "Meeting notes", "10/4", "10/4 - Walk", "October 32, 2026",
                      "Feb 29, 2026", "2.30.26", "Notes — 10/4/2026", "Chapter 4", "Mayday 4, 2026", "Funday, October 4, 2026",
                      "2026-1-4", "4 Octember 2026", "10/4/202", "October 4, 26", "Feb 29", "Step 2: 10 minutes", ""] {
            XCTAssertNil(key(title), title)
        }
        // A year-less Feb 29 needs this year (2026) or last year to be a leap year.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        XCTAssertEqual(NoteOutline.dateKey("Feb 29", today: calendar.date(from: DateComponents(year: 2024, month: 3, day: 1, hour: 12)),
                                           calendar: calendar), "2024-02-29")
    }

    func testDateStylesRoundTripAndUnwritableFormsHaveNone() {
        XCTAssertEqual(NoteOutline.DateStyle.allCases.map { $0.heading(for: "2026-10-04") },
                       ["2026-10-04", "October 4, 2026", "Oct 4, 2026", "10/4/2026", "10/4/26", "10.4.26", "10.04.26", "10.4.2026",
                        "4 October 2026", "Sunday, October 4, 2026"])
        for style in NoteOutline.DateStyle.allCases {
            let heading = NoteOutline.dateHeading(style.heading(for: "2026-10-04"))
            XCTAssertEqual(heading, NoteOutline.DateHeading(day: "2026-10-04", style: style), style.rawValue)
        }
        XCTAssertEqual(NoteOutline.dateHeading("October 4th, 2026 — Walk")?.style, .monthDayYear)
        XCTAssertEqual(NoteOutline.dateHeading("Oct. 4, 2026")?.style, .shortMonthDayYear)
        XCTAssertEqual(NoteOutline.dateHeading("Sat Oct 4, 2026")?.style, .shortMonthDayYear)
        for title in ["2026/10/04", "10-4-2026", "4 Oct 2026", "October 4"] {
            XCTAssertNotNil(NoteOutline.dateHeading(title), title)
            XCTAssertNil(NoteOutline.dateHeading(title)?.style, title)
        }
    }

    func testDominantDateStyleCountsLevelTwoDatesAndBreaksTiesByTheLatestDay() {
        XCTAssertEqual(NoteOutline.dominantDateStyle(in: "# Journal\n\nNo days.\n"), .iso)
        XCTAssertEqual(NoteOutline.dominantDateStyle(in: "## October 3, 2026 — Walk\n## October 1, 2026\n## 2026-10-02\n"), .monthDayYear)
        XCTAssertEqual(NoteOutline.dominantDateStyle(in: "## October 1, 2026\n## 10/3/26\n"), .slashShortYear, "Tie: the latest day's style")
        XCTAssertEqual(NoteOutline.dominantDateStyle(in: "### 10/3/26\n### 10/2/26\n## October 1, 2026\n"), .monthDayYear, "Level 2 only")
        XCTAssertEqual(NoteOutline.dominantDateStyle(in: "## 2026/10/03\n## 2026/10/02\n## October 1\n"), .iso, "Nothing writable")
    }

    func testDateKeyStaysFastOnOrdinaryHeadings() {
        let titles = (0..<2_000).map { $0 % 2 == 0 ? "Meeting notes \($0)" : "Reflections and plans" } + ["October 4, 2026 — Walk"]
        let start = Date()
        var found = 0
        for title in titles where NoteOutline.dateKey(title) != nil { found += 1 }
        XCTAssertEqual(found, 1)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5 * testMachineScale)
    }

    func testHeadingLevelsAndVisibleTextLocations() {
        let text = "# One\n ## Two\n  ### Three\n   #### Four\n##### Five\n###### Six"
        let headings = NoteOutline.headings(in: text)
        XCTAssertEqual(headings.map(\.level), [1, 2, 3, 4, 5, 6])
        XCTAssertEqual(headings.map(\.title), ["One", "Two", "Three", "Four", "Five", "Six"])
        for heading in headings {
            XCTAssertEqual(heading.location, (text as NSString).range(of: heading.title).location)
        }
    }

    func testRejectsPlainTextIndentedCodeAndInvalidHeadingPrefixes() {
        let text = "Paragraph\nTitle\n=====\n####### Too deep\n#No space\n    # Code\n\t# Code\n #\n## \t\n### ###\n# Real"
        XCTAssertEqual(NoteOutline.headings(in: text).map(\.title), ["Real"])
    }

    func testClosingHashesRequireWhitespaceAndTrimTrailingWhitespace() {
        let text = "# One ### \t\n## Two#\n### Three ## words\n#\t  Four\t##"
        let headings = NoteOutline.headings(in: text)
        XCTAssertEqual(headings.map(\.title), ["One", "Two#", "Three ## words", "Four"])
        XCTAssertEqual(headings.last?.location, (text as NSString).range(of: "Four").location)
    }

    func testBacktickFenceRequiresMatchingCharacterAndSufficientLength() {
        let text = "# Before\n````swift\n# Hidden\n```\n## Still hidden\n~~~~\n### Also hidden\n````` \t\n# After"
        XCTAssertEqual(NoteOutline.headings(in: text).map(\.title), ["Before", "After"])
    }

    func testTildeFenceAndInvalidClosingInfoString() {
        let text = "   ~~~ markdown\n# Hidden\n~~~ nope\n## Still hidden\n  ~~~\n# Visible\n~~~\n# Unclosed"
        XCTAssertEqual(NoteOutline.headings(in: text).map(\.title), ["Visible"])
    }

    func testIndentedFenceDoesNotStartBlockAndBacktickInfoCannotContainBackticks() {
        let text = "    ```\n# First\n```not`a`fence\n# Second"
        XCTAssertEqual(NoteOutline.headings(in: text).map(\.title), ["First", "Second"])
    }

    func testDuplicateTitlesKeepDistinctUTF16PositionsAcrossLineEndings() {
        let text = "😀 intro\r\n# Same\r## Same\n### Café 👩🏽‍💻"
        let headings = NoteOutline.headings(in: text)
        XCTAssertEqual(headings.map(\.title), ["Same", "Same", "Café 👩🏽‍💻"])
        XCTAssertEqual(headings.map(\.location), [12, 20, 29])
        XCTAssertEqual(Set(headings.map(\.id)).count, 3)
    }

    func testEmptyAndTrailingNewlineProduceNoPhantomHeadings() {
        XCTAssertEqual(NoteOutline.headings(in: ""), [])
        XCTAssertEqual(NoteOutline.headings(in: "\n\r\n"), [])
        XCTAssertEqual(NoteOutline.headings(in: "# Title\n"), [NoteHeading(level: 1, title: "Title", location: 2)])
    }

    func testPaddedDotDatesKeepTheirPadding() {
        XCTAssertEqual(NoteOutline.dateHeading("09.09.26"), NoteOutline.DateHeading(day: "2026-09-09", style: .dotShortYearPadded))
        XCTAssertEqual(NoteOutline.dateHeading("9.9.26"), NoteOutline.DateHeading(day: "2026-09-09", style: .dotShortYear))
        XCTAssertEqual(NoteOutline.dateHeading("10.04.26")?.style, .dotShortYearPadded)
        XCTAssertEqual(NoteOutline.dateHeading("10.4.26")?.style, .dotShortYear)
        XCTAssertEqual(NoteOutline.DateStyle.dotShortYearPadded.heading(for: "2026-09-09"), "09.09.26")
        XCTAssertEqual(NoteOutline.DateStyle.dotShortYear.heading(for: "2026-09-09"), "9.9.26")
        XCTAssertEqual(NoteOutline.dominantDateStyle(in: "## 09.09.26\n\na\n\n## 09.16.26\n\nb\n\n## 9.1.26\n\nc"), .dotShortYearPadded)
    }

}
