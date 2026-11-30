import XCTest

/// The iPhone Home feed and its capture defaults. Synthetic metadata only; no library access.
@MainActor
final class PhoneHomeTests: XCTestCase {
    private func sheet(_ index: Int, modified: Date, path: String? = nil) -> SheetMeta {
        let path = path ?? "Folder/note-\(index).md"
        return SheetMeta(path: path, title: "Note \(index)", excerpt: "First words \(index)",
                         mtime: modified, group: (path as NSString).deletingLastPathComponent,
                         content: "# Note \(index)\n\nFirst words \(index)")
    }

    func testRecentsAreNewestFirstCappedAndExcludeClaudeAndAppFiles() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        var notes = (0..<30).map { sheet($0, modified: now.addingTimeInterval(TimeInterval(-$0))) }
        notes.append(sheet(90, modified: now.addingTimeInterval(100), path: "Projects/Launch/project.md"))
        notes.append(sheet(91, modified: now.addingTimeInterval(99), path: "Projects/Launch/Synthesis 2.md"))
        notes.append(sheet(0, modified: now.addingTimeInterval(-100), path: "Folder/note-0.md"))

        let recent = PhoneHomeRecents.make(notes.shuffled(), claudeWritten: ["Folder/note-1.md"], now: now)

        XCTAssertEqual(recent.count, 20)
        XCTAssertEqual(recent.map(\.path), ["Folder/note-0.md"] + (2...20).map { "Folder/note-\($0).md" })
        XCTAssertEqual(Set(recent.map(\.path)).count, recent.count, "one row per note")
        XCTAssertFalse(recent.contains { LibraryFiles.isOwnFile(($0.path as NSString).lastPathComponent) })
    }

    func testRecentsLeaveOutTheHighlightsFolder() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        let mine = sheet(1, modified: now.addingTimeInterval(-60))
        let highlights = sheet(2, modified: now, path: "Highlights/how-other-brands-raised-prices.md")
        let nested = sheet(3, modified: now.addingTimeInterval(-30), path: "Work/Highlights/mine.md")
        XCTAssertEqual(PhoneHomeRecents.make([mine, highlights, nested], claudeWritten: [], now: now).map(\.path),
                       [nested.path, mine.path], "only the top-level Highlights folder is left out")
    }

    func testRecentsKeepOnlyTheLast30Days() {
        let now = Date(timeIntervalSince1970: 50_000_000)
        let fresh = sheet(1, modified: now.addingTimeInterval(-29 * 86_400))
        let stale = sheet(2, modified: now.addingTimeInterval(-31 * 86_400))
        XCTAssertEqual(PhoneHomeRecents.make([stale, fresh], claudeWritten: [], now: now).map(\.path), [fresh.path])
    }

    private static let losAngeles: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }()

    private func november(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        Self.losAngeles.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    /// Tonight's journal entry is the newest card, not cut by the limit behind the notes edited since
    /// midnight (2026-11-12: an evening voice memo into the Journal "disappeared" from Home).
    func testTonightsJournalEntryRanksByItsEditTimeNotMidnight() {
        let edited = (0..<25).map { sheet($0, modified: november(12, 8).addingTimeInterval(TimeInterval($0) * 20 * 60)) } // 8 AM to 4 PM
        let entry = sheet(99, modified: november(12, 19, 29), path: "Inbox/2026-11-12.md")
        let recent = PhoneHomeRecents.make((edited + [entry]).shuffled(), claudeWritten: [], now: november(12, 21),
                                           calendar: Self.losAngeles)
        XCTAssertEqual(recent.count, PhoneHomeRecents.limit)
        XCTAssertEqual(recent.first?.path, entry.path, "tonight's entry is the newest card")
        XCTAssertEqual(recent.dropFirst().map(\.path), (6...24).reversed().map { "Folder/note-\($0).md" })
    }

    /// Yesterday's entry rewritten this morning (a sync, a retitle) stays on its day: after every note
    /// edited today, before the notes last edited yesterday morning, and in the drawer's Yesterday.
    func testAnEarlierDaysEntryRewrittenTodayStaysOnItsDay() {
        let noon = sheet(1, modified: november(12, 12))
        let early = sheet(2, modified: november(12, 8))
        let entry = sheet(3, modified: november(12, 10), path: "Inbox/2026-11-11.md")
        let morning = sheet(4, modified: november(11, 9))
        let sheets = [morning, entry, early, noon]
        let now = november(12, 21)
        XCTAssertEqual(PhoneHomeRecents.make(sheets.shuffled(), claudeWritten: [], now: now, calendar: Self.losAngeles).map(\.path),
                       [noon.path, early.path, entry.path, morning.path])
        let sections = Recents.sections(sheets.shuffled(), now: now, calendar: Self.losAngeles)
        XCTAssertEqual(sections.map(\.title), ["Today", "Yesterday"])
        XCTAssertEqual(sections.map { $0.sheets.map(\.path) }, [[noon.path, early.path], [entry.path, morning.path]])
    }

    func testCaptureAlwaysTargetsUnfiledEvenWhenAnotherContextIsLoaded() {
        let model = AppModel(lock: AppLock(enabled: false))
        XCTAssertEqual(model.homeNewNoteGroup, GroupID.inbox)
        XCTAssertEqual(model.homeVoiceDestination, .newNote(GroupID.inbox))
    }

    func testColdLaunchStartsAtHome() {
        let model = AppModel(lock: AppLock(enabled: false))
        XCTAssertTrue(model.phonePath.isEmpty)
        XCTAssertTrue(model.showsHome)
        XCTAssertEqual(model.sidebarSelection, .home)
    }

    func testFolderChipAppearsOnlyInAllNotesHomeAndSearchAndNeverForNoFolder() {
        let unfiled = sheet(1, modified: .now, path: "note.md")
        let inInbox = sheet(3, modified: .now, path: "Inbox/note.md")
        let nested = sheet(2, modified: .now, path: "Work/Clients/note.md")
        for context in [NoteRowText.Context.allNotes, .home, .search] {
            XCTAssertNil(NoteRowText.folderLine(unfiled, context: context), "no folder says nothing")
            XCTAssertNil(NoteRowText.folderLine(inInbox, context: context), "nor the Inbox folder (2026-11-13)")
            XCTAssertEqual(NoteRowText.folderLine(nested, context: context), "Clients")
        }
        XCTAssertNil(NoteRowText.folderLine(nested, context: .folder))

        let repeated = SheetMeta(path: "IM 2026 Thinking/note.md", title: "IM 2026 Thinking", excerpt: "Words",
                                 mtime: .now, group: "IM 2026 Thinking", content: "# IM 2026 Thinking\n\nWords")
        XCTAssertNil(NoteRowText.folderLine(repeated, context: .home), "a card never repeats its title as a folder chip")
    }

    func testHomeHasOnlyDatedSectionsWithoutTagFilters() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("ECPad/Views/PhoneHomeView.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        XCTAssertFalse(text.contains("Text(\"Recent\")"))
        XCTAssertFalse(text.contains("NoteTagFilterChips("))
    }

    func testDrawerChoicesPushOverHome() {
        let model = AppModel(lock: AppLock(enabled: false))
        model.phoneChose(.scope(.all))
        XCTAssertEqual(model.phonePath, [.list])
        model.phonePath = []
        model.phoneChose(.insights)
        XCTAssertEqual(model.phonePath, [.detail])
        model.phoneChose(.home)
        XCTAssertEqual(model.phonePath, [])
        XCTAssertTrue(model.showsHome)
    }
}
