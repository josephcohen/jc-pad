import XCTest

/// Note lists as cards (`NoteCardList`): Apple Notes' sections, one card per file, the tag chips'
/// counts and filter, the folder chip rule, and the cost of a 500-note list. Synthetic metadata only.
final class NoteCardListTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.locale = Locale(identifier: "en_US_POSIX")
        return c
    }()

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }

    private func sheet(_ path: String, _ mtime: Date, excerpt: String = "Words.") -> SheetMeta {
        SheetMeta(path: path, title: (path as NSString).lastPathComponent, excerpt: excerpt, mtime: mtime,
                  group: (path as NSString).deletingLastPathComponent, content: "# T\n\n" + excerpt)
    }

    func testPinnedThenAppleNotesDateSectionsWithMonthAndYear() {
        let now = date(2026, 10, 18, 15)
        let list = NoteCardList.make(pinned: [sheet("pin.md", date(2026, 1, 1))], sheets: [
            sheet("today.md", date(2026, 10, 18, 9)),
            sheet("yesterday.md", date(2026, 10, 17)),
            sheet("week.md", date(2026, 10, 13)),
            sheet("month.md", date(2026, 9, 25)),
            sheet("august.md", date(2026, 8, 3)),
            sheet("old.md", date(2025, 12, 2)),
        ], metadata: [:], context: .folder, now: now, calendar: calendar)
        XCTAssertEqual(list.sections.map(\.title), ["Pinned", "Today", "Yesterday", "Previous 7 Days", "Previous 30 Days",
                                                    "August 2026", "December 2025"])
        XCTAssertEqual(list.sections.first?.pinned, true)
        XCTAssertEqual(list.paths.first, "pin.md")
        XCTAssertEqual(Set(list.sections.flatMap(\.items).map(\.id)).count, list.paths.count, "ids are unique")
    }

    /// The header says the day once (2026-11-14): under Today and Yesterday a card shows its time,
    /// under Previous 7 Days its weekday; a pinned card (no day header) keeps the weekday.
    func testCardsUnderTodayAndYesterdayShowTheirTime() {
        let now = date(2026, 10, 15, 15) // Thursday
        func plain(_ s: String) -> String { s.replacingOccurrences(of: "\u{202F}", with: " ") }
        let yesterday = sheet("yesterday.md", date(2026, 10, 14, 9))
        let list = NoteCardList.make(pinned: [sheet("pin.md", date(2026, 10, 14, 10))], sheets: [
            sheet("today.md", date(2026, 10, 15, 9)), yesterday, sheet("week.md", date(2026, 10, 13)),
        ], metadata: [:], context: .folder, now: now, calendar: calendar)
        let dates = Dictionary(uniqueKeysWithValues: list.sections.map { ($0.title ?? "", $0.items.map { plain($0.date) }) })
        XCTAssertEqual(dates["Today"], ["9:00 AM"])
        XCTAssertEqual(dates["Yesterday"], ["9:00 AM"], "not “Wed” under “Yesterday”")
        XCTAssertEqual(dates["Previous 7 Days"], ["Tue"])
        XCTAssertEqual(dates["Pinned"], ["Wed"], "no day header above a pinned card")
        let cache = NoteCardItemCache()
        let cached = NoteCardList.make(sheets: [yesterday], metadata: [:], context: .folder, now: now, calendar: calendar, cache: cache)
        XCTAssertEqual(cached.sections.flatMap(\.items).map { plain($0.date) }, ["9:00 AM"], "the cache keeps the header rule")
        let search = NoteCardList.make(sheets: [yesterday], grouped: false, metadata: [:], context: .search, now: now, calendar: calendar)
        XCTAssertEqual(search.sections.flatMap(\.items).map(\.date), ["Wed"], "an ungrouped list has no day header")
    }

    func testOneCardPerFileEvenWhenACallerRepeatsIt() {
        let now = date(2026, 10, 18, 15)
        let a = sheet("Meetings/business-pivot-thoughts.md", date(2026, 10, 18, 15))
        let list = NoteCardList.make(pinned: [a], sheets: [a, a, sheet("b.md", date(2026, 10, 18, 14)), a],
                                     metadata: [:], context: .home, now: now, calendar: calendar)
        XCTAssertEqual(list.paths, [a.path, "b.md"], "keyed by file path: a file is one card")
        let home = PhoneHomeRecents.make([a, a, sheet("b.md", date(2026, 10, 18, 14))], claudeWritten: [], now: now)
        XCTAssertEqual(home.map(\.path), [a.path, "b.md"])
    }

    func testTagCountsAndFilterUseProjectTags() {
        let now = date(2026, 10, 18, 15)
        let sheets = (1...5).map { sheet("n\($0).md", date(2026, 10, 18, 14 - $0)) }
        let metadata: [String: NoteCardMetadata] = [
            "n1.md": NoteCardMetadata(type: .note, tags: ["AI recap"]),
            "n2.md": NoteCardMetadata(type: .note, tags: ["Raw thoughts"]),
            "n3.md": NoteCardMetadata(type: .meeting, tags: ["Granola", "Questions"], people: ["Ana Ruiz"]),
            "n4.md": NoteCardMetadata(type: .note, tags: ["Raw thoughts", "Memo"]),
        ]
        let all = NoteCardList.make(sheets: sheets, metadata: metadata, context: .folder, now: now, calendar: calendar)
        XCTAssertEqual(all.tagCounts.map(\.tag), ["Raw thoughts", "AI recap", "Granola", "Questions", "Memo"])
        XCTAssertEqual(all.tagCounts.map(\.count), [2, 1, 1, 1, 1])
        XCTAssertEqual(all.total, 5)
        XCTAssertTrue(all.showsFilter)
        let recap = NoteCardList.make(sheets: sheets, metadata: metadata, context: .folder, tag: "ai RECAP", now: now, calendar: calendar)
        XCTAssertEqual(recap.paths, ["n1.md"])
        XCTAssertEqual(recap.total, 5, "All N counts the unfiltered list")
        let card = all.sections.flatMap(\.items).first { $0.path == "n3.md" }
        XCTAssertEqual(card?.type, .meeting)
        XCTAssertEqual(card?.people, ["Ana Ruiz"])
        let one = NoteCardList.make(sheets: sheets, metadata: ["n1.md": NoteCardMetadata(type: .note, tags: ["Memo"])],
                                    context: .folder, now: now, calendar: calendar)
        XCTAssertFalse(one.showsFilter, "chips need two distinct tags")
    }

    func testCardFacts() {
        let now = date(2026, 10, 18, 15)
        let card = NoteCardItem.make(sheet("Work/Clients/a.md", date(2026, 10, 18, 9), excerpt: "First words."), id: "x",
                                     metadata: nil, context: .allNotes, copy: true, now: now, calendar: calendar)
        XCTAssertEqual(card.preview, "iCloud copy · First words.")
        XCTAssertEqual(card.folder, "Clients")
        XCTAssertEqual(card.date.replacingOccurrences(of: "\u{202F}", with: " "), "9:00 AM")
        XCTAssertNil(NoteCardItem.make(sheet("a.md", now), id: "y", metadata: nil, context: .allNotes, now: now, calendar: calendar).folder,
                     "no chip for a note with no folder")
        XCTAssertNil(NoteCardItem.make(sheet("Work/a.md", now), id: "z", metadata: nil, context: .folder, now: now, calendar: calendar).folder,
                     "no chip inside the folder's own list")
    }

    func testDatedMeetingCardsUseSessionDatesAndNeverPreviewTranscript() {
        let now = date(2026, 12, 20, 15)
        let paths = ["Archive/2026-09-14-therapy.md", "Meetings/2026-10-12 Therapy.md",
                     "Journal/2026-10-05.md", "Sessions/2026-09-28-therapy.md"]
        let body = "# Therapy\n\nMonday, October 12, 2026 · 12:33 PM\n\n## Summary\n\n## Transcript\n\n**Me:** Synthetic greeting.\n"
        let sheets = paths.map {
            SheetMeta(path: $0, title: "Therapy", excerpt: MarkdownText.excerpt(body), mtime: now,
                      group: ($0 as NSString).deletingLastPathComponent, content: body)
        }
        let list = NoteCardList.make(sheets: sheets, metadata: [:], context: .allNotes, now: now, calendar: calendar)
        XCTAssertEqual(list.sections.map(\.title), ["October 2026", "September 2026"])
        XCTAssertEqual(list.sections.flatMap(\.items).map(\.date), ["Oct 12", "Oct 5", "Sep 28", "Sep 14"])
        XCTAssertTrue(list.sections.flatMap(\.items).allSatisfy { $0.preview.isEmpty })
        XCTAssertEqual(PhoneHomeRecents.make(sheets, claudeWritten: [], now: now).map(\.path), list.paths,
                       "recently imported notes sort by the same dates as their cards")
    }

    /// A 500-note folder's cards are built once per change, off the render path, well inside a frame budget.
    func testFiveHundredNoteListBuildsQuickly() {
        let now = date(2026, 10, 18, 15)
        let sheets = (0..<500).map { i in
            sheet("Folder/note-\(i).md", now.addingTimeInterval(-Double(i) * 7_200),
                  excerpt: "A few first words for note \(i), long enough to wrap across two lines of a card.")
        }
        var metadata: [String: NoteCardMetadata] = [:]
        for (i, s) in sheets.enumerated() where i % 3 == 0 {
            metadata[s.path] = NoteCardMetadata(type: .note, tags: [["Raw thoughts", "AI recap", "Memo"][i % 9 / 3]])
        }
        var list = NoteCardList.empty
        let start = Date()
        for _ in 0..<5 {
            list = NoteCardList.make(pinned: Array(sheets.prefix(3)), sheets: Array(sheets.dropFirst(3)), metadata: metadata,
                                     context: .allNotes, now: now, calendar: calendar)
        }
        let perBuild = Date().timeIntervalSince(start) / 5
        XCTAssertEqual(list.paths.count, 500)
        XCTAssertLessThan(perBuild, 0.15 * testMachineScale, "a 500-note card list builds in under 150 ms (Debug)")
        measure { _ = NoteCardList.make(sheets: sheets, metadata: metadata, context: .allNotes, now: now, calendar: calendar) }
    }
}
