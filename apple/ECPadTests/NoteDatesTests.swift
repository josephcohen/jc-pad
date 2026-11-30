import XCTest

final class NoteDatesTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.locale = Locale(identifier: "en_US")
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }

    /// Formatter output uses narrow no-break spaces before AM/PM; compare on plain spaces.
    private func plain(_ s: String) -> String { s.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ") }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ min: Int = 5) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    func testTodayShowsTimeThisYearTheDayOlderTheYear() {
        let now = date(2026, 10, 15, 14, 0)
        XCTAssertEqual(plain(NoteDates.label(created: date(2026, 10, 15, 12, 5), edited: date(2026, 10, 15, 12, 5), now: now, calendar: calendar)),
                       "Created 12:05 PM · Edited 12:05 PM")
        XCTAssertEqual(NoteDates.label(created: date(2025, 3, 2), edited: date(2026, 10, 14), now: now, calendar: calendar),
                       "Created Mar 2, 2025 · Edited Oct 14")
        XCTAssertEqual(NoteDates.label(created: nil, edited: date(2026, 1, 1), now: now, calendar: calendar), "Edited Jan 1",
                       "an unknown creation date leaves only Edited")
    }

    func testCardDateShowsTimeTodayWeekdayThisWeekAndDateOtherwise() {
        let now = date(2026, 10, 15, 14, 0) // Thursday
        XCTAssertEqual(plain(NoteDates.card(date(2026, 10, 15, 9, 5), now: now, calendar: calendar)), "9:05 AM")
        XCTAssertEqual(NoteDates.card(date(2026, 10, 13), now: now, calendar: calendar), "Tue")
        XCTAssertEqual(NoteDates.card(date(2026, 10, 10), now: now, calendar: calendar), "Oct 10")
        XCTAssertEqual(NoteDates.card(date(2025, 12, 30), now: now, calendar: calendar), "Dec 30, 2025")
        XCTAssertEqual(NoteDates.card(date(2026, 10, 14, 9, 5), now: now, calendar: calendar), "Wed")
        XCTAssertEqual(plain(NoteDates.card(date(2026, 10, 14, 9, 5), underDayHeader: true, now: now, calendar: calendar)), "9:05 AM",
                       "under a Yesterday header the card shows its time")
        XCTAssertEqual(NoteDates.card(date(2026, 10, 13), underDayHeader: true, now: now, calendar: calendar), "Tue")
    }

    func testDatedFilenamesUseLocalGregorianDaysAndRejectInvalidDates() {
        for path in ["2026-10-12-therapy.md", "Archive/2026-10-12 Therapy.md", "Journal/2026-10-12.md"] {
            let sheet = SheetMeta(path: path, title: "Session", excerpt: "", mtime: date(2026, 10, 20),
                                  group: "", content: "# Session")
            let card = NoteCardItem.make(sheet, id: path, metadata: nil, context: .allNotes,
                                         now: date(2026, 10, 20), calendar: calendar)
            XCTAssertEqual(card.date, "Oct 12")
            XCTAssertEqual(Recents.sections([sheet], now: date(2026, 10, 20), calendar: calendar).first?.title,
                           "Previous 30 Days")
        }
        for path in ["2026-02-30-invalid.md", "2025-02-29-invalid.md", "2026-13-01.md", "2026-10-123.md",
                     "Archive/2026-10-12/undated.md", "notes-2026-10-12.md"] {
            let sheet = SheetMeta(path: path, title: "Session", excerpt: "", mtime: date(2026, 10, 15, 9, 5),
                                  group: "", content: "# Session")
            XCTAssertEqual(plain(NoteCardItem.make(sheet, id: path, metadata: nil, context: .allNotes,
                now: date(2026, 10, 15), calendar: calendar).date), "9:05 AM")
        }
    }

    /// A file name gives a day, not a time: a day-named note sorts by its edit time, held within its
    /// own day (2026-11-13: tonight's journal entry sorted at midnight and fell off Home).
    func testADayNamedNoteSortsByItsEditTimeWithinItsDay() {
        func sheet(_ path: String, _ edited: Date) -> SheetMeta {
            SheetMeta(path: path, title: "Entry", excerpt: "", mtime: edited, group: "", content: "# Entry")
        }
        func sortDate(_ path: String, edited: Date, in calendar: Calendar? = nil) -> Date {
            NoteDates.date(for: sheet(path, edited), calendar: calendar ?? self.calendar)
        }
        let evening = date(2026, 11, 12, 19, 29)
        XCTAssertEqual(sortDate("plain.md", edited: evening), evening, "no day in the name: its edit time")
        XCTAssertEqual(sortDate("Inbox/2026-11-12.md", edited: evening), evening, "edited within its day: its edit time")
        XCTAssertEqual(sortDate("2026-11-12 Standup.md", edited: date(2026, 11, 10, 9, 0)), date(2026, 11, 12, 0, 0),
                       "made before its day: the day's start")
        XCTAssertEqual(sortDate("Inbox/2026-11-12.md", edited: date(2026, 11, 13, 8, 0)),
                       date(2026, 11, 12, 23, 59).addingTimeInterval(59), "rewritten after its day: the day's last second")
        XCTAssertEqual(sortDate("Inbox/2026-11-01.md", edited: date(2026, 11, 3)), date(2026, 11, 1, 23, 59).addingTimeInterval(59),
                       "the 25-hour day daylight saving time ends on still ends at its own midnight")
        var utc = calendar
        utc.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(sortDate("Inbox/2026-11-12.md", edited: date(2026, 11, 13, 8, 0), in: utc),
                       utc.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: 23, minute: 59, second: 59)),
                       "the day is the calendar's own")
        // Its card still shows the day, never a clock time (lists show cards; `card(_ sheet:)`).
        let card = NoteCardItem.make(sheet("Inbox/2026-11-12.md", evening), id: "j", metadata: nil, context: .home,
                                     now: date(2026, 11, 12, 21, 0), calendar: calendar)
        XCTAssertEqual(card.date, "Nov 12")
    }

    func testDetailHasFullTimestamps() {
        let detail = plain(NoteDates.detail(created: date(2025, 3, 2, 9, 30), edited: date(2026, 10, 14, 18, 45), calendar: calendar))
        XCTAssertEqual(detail, "Created Mar 2, 2025 at 9:30 AM\nEdited Oct 14, 2026 at 6:45 PM")
    }

    /// The footer says only when the note was last edited, relative to now.
    func testFooterSaysEditedRelativeToNow() {
        let now = date(2026, 10, 16, 15, 22)
        let created = date(2026, 3, 2)
        func footer(_ edited: Date) -> String? { NoteDates.footer(created: created, edited: edited, now: now, calendar: calendar).map(plain) }
        XCTAssertEqual(footer(now.addingTimeInterval(-20)), "Edited just now")
        XCTAssertEqual(footer(now.addingTimeInterval(5)), "Edited just now", "a clock a little ahead")
        XCTAssertEqual(footer(now.addingTimeInterval(-60)), "Edited 1 min ago")
        XCTAssertEqual(footer(now.addingTimeInterval(-5 * 60 - 30)), "Edited 5 min ago")
        XCTAssertEqual(footer(now.addingTimeInterval(-59 * 60)), "Edited 59 min ago")
        XCTAssertEqual(footer(date(2026, 10, 16, 9, 5)), "Edited today 9:05 AM")
        XCTAssertEqual(footer(date(2026, 10, 15, 15, 22)), "Edited Oct 15")
        XCTAssertEqual(footer(date(2025, 12, 30)), "Edited Dec 30, 2025")
        XCTAssertEqual(NoteDates.footer(created: nil, edited: date(2026, 10, 1), now: now, calendar: calendar), "Edited Oct 1",
                       "an unknown creation date still shows Edited")
    }

    /// A new note (created and edited together) shows no date; a note Claude wrote still says so.
    func testFooterOfANewNoteShowsNoDate() {
        let now = date(2026, 10, 16, 15, 22)
        let made = now.addingTimeInterval(-30)
        XCTAssertNil(NoteDates.footer(created: made, edited: made.addingTimeInterval(0.4), now: now, calendar: calendar))
        XCTAssertEqual(NoteDates.footer(created: made, edited: made, writtenByClaude: true, now: now, calendar: calendar), "Written by Claude")
        XCTAssertEqual(NoteDates.footer(created: made, edited: now, writtenByClaude: true, now: now, calendar: calendar),
                       "Written by Claude · Edited just now")
    }

    /// Saving replaces the file atomically; the note keeps the day it was first written.
    func testWritesKeepTheFilesCreationDate() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ecpad-created-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let store = LibraryStore(root: root)
        let path = try store.createSheet(in: "", content: "# Harbor\n\nFirst.", title: "Harbor")
        let url = root.appendingPathComponent(path)
        let born = Date(timeIntervalSince1970: 1_760_500_000) // Oct 15, 2025
        try fm.setAttributes([.creationDate: born, .modificationDate: born], ofItemAtPath: url.path)
        func created() throws -> Date { try XCTUnwrap(fm.attributesOfItem(atPath: url.path)[.creationDate] as? Date) }
        func modified() throws -> Date { try XCTUnwrap(fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) }

        XCTAssertEqual(try store.writeSheet(path, content: "# Harbor\n\nSecond."), path)
        let afterFirst = try modified()
        XCTAssertEqual(try created().timeIntervalSince1970, born.timeIntervalSince1970, accuracy: 1)
        XCTAssertGreaterThan(afterFirst, born.addingTimeInterval(60), "the modification date advances")
        Thread.sleep(forTimeInterval: 0.02)
        _ = try store.writeSheet(path, content: "# Harbor\n\nThird.")
        XCTAssertEqual(try created().timeIntervalSince1970, born.timeIntervalSince1970, accuracy: 1, "written twice, still born then")
        XCTAssertGreaterThanOrEqual(try modified(), afterFirst)
        // The guarded writers (sync, Claude's titles) and the folder-making writer keep it too.
        _ = try store.updateFile(path) { ($0 ?? "") + "\nFourth." }
        _ = try store.writeCreatingFolders(path, content: "# Harbor\n\nFifth.")
        _ = try store.renameSheet(path, to: "Harbor Lights")
        let renamed = root.appendingPathComponent("harbor-lights.md")
        let renamedCreated = try XCTUnwrap(fm.attributesOfItem(atPath: renamed.path)[.creationDate] as? Date)
        XCTAssertEqual(renamedCreated.timeIntervalSince1970, born.timeIntervalSince1970, accuracy: 1, "rename writes and moves")
        // The footer and Note Settings read it from the file.
        let meta = try XCTUnwrap(store.metadata("harbor-lights.md", content: "# Harbor Lights\n\nFifth."))
        XCTAssertEqual(try XCTUnwrap(meta.created).timeIntervalSince1970, born.timeIntervalSince1970, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(try store.scan().sheets.first { $0.path == "harbor-lights.md" }?.created).timeIntervalSince1970,
                       born.timeIntervalSince1970, accuracy: 1)
    }
}
