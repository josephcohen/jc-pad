import AppKit
import XCTest

/// One title style for the daily journal (Eddie, 2026-10-25): bare date headings of any style or
/// level are rewritten, headingless entries get a title, titled entries keep theirs; the open
/// entry reloads; the journal writes new entries in that style. Temp libraries only.
@MainActor
final class JournalTitlesTests: XCTestCase {
    func testRetitleRules() {
        let padded = NoteOutline.DateStyle.dotShortYearPadded
        XCTAssertEqual(JournalEntryTitles.retitled("# 2026-03-09\n\nText.", day: "2026-03-09", style: padded), "# 03.09.26\n\nText.")
        XCTAssertEqual(JournalEntryTitles.retitled("## 9.9.26\nText.", day: "2026-09-09", style: padded), "# 09.09.26\nText.")
        XCTAssertEqual(JournalEntryTitles.retitled("\n\n# September 9, 2026\n\nText.", day: "2026-09-09", style: padded), "\n\n# 09.09.26\n\nText.")
        XCTAssertEqual(JournalEntryTitles.retitled("Block Open in Granola.\n", day: "2026-03-09", style: padded), "# 03.09.26\n\nBlock Open in Granola.\n")
        XCTAssertEqual(JournalEntryTitles.retitled("", day: "2026-03-09", style: padded), "# 03.09.26\n\n")
        XCTAssertNil(JournalEntryTitles.retitled("# 09.09.26\n\nText.", day: "2026-09-09", style: padded), "already right")
        XCTAssertNil(JournalEntryTitles.retitled("# Trip notes\n\n09.09.26", day: "2026-09-09", style: padded), "a titled entry keeps its title")
        XCTAssertNil(JournalEntryTitles.retitled("# 09.09.26 - Trip\n", day: "2026-09-09", style: padded), "a dated title with words keeps them")
        XCTAssertEqual(JournalEntryTitles.retitled("# 09.09.26\n", day: "2026-09-09", style: .iso), "# 2026-09-09\n")
        XCTAssertEqual(JournalEntryTitles.day(of: "Daily/2026-03-09.md", days: [:]), "2026-03-09")
        XCTAssertEqual(JournalEntryTitles.day(of: "Daily/sept-nine.md", days: ["2026-09-09": "Daily/sept-nine.md"]), "2026-09-09")
        XCTAssertNil(JournalEntryTitles.day(of: "Daily/other.md", days: [:]))
        XCTAssertEqual(NoteSettingsView.retitleLabel(padded, today: WrittenDate.parse("2026-10-25")!.addingTimeInterval(43_200)), "Retitle Every Entry as 10.25.26")
        XCTAssertEqual(NoteSettingsView.retitleHint(nil).hasPrefix("Every entry's title"), true)
        XCTAssertEqual(NoteSettingsView.retitleHint(JournalEntryTitles.Result(retitled: 2, entries: 5)), "2 of 5 entries retitled.")
        XCTAssertEqual(NoteSettingsView.retitleHint(JournalEntryTitles.Result(retitled: 0, entries: 5)), "Every entry already has this title style.")
    }

    func testEveryEntryTakesTheOpenEntrysStyle() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-journal-titles-\(UUID().uuidString)")
        let files = [
            "Daily/2026-09-09.md": "# 09.09.26\n\nFeeling a bit down.\n",
            "Daily/2026-03-09.md": "Block Open in Granola Summary.\n",
            "Daily/2026-02-16.md": "## 2026-02-16\n\nTherapy.\n",
            "Daily/2026-01-12.md": "# Trip notes\n\nWeekend.\n",
            "Daily/sept-ten.md": "# 9.10.26\n\nMapped by the journal.\n",
            "Daily/other.md": "# Other\n\nNot an entry.\n",
            "Work/2026-02-02.md": "# 2026-02-02\n\nAnother folder.\n",
        ]
        for (path, text) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(lock: AppLock(enabled: false), journalURL: { $0.appendingPathComponent(".test-journal.json") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { window.close() }
        await model.openLibrary(root, persist: false)
        for _ in 0..<200 where model.snapshot.sheets.count < files.count { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.snapshot.sheets.count, files.count)
        try model.journalNote?.makeDaily(folder: "Daily", dateStyle: .dotShortYear, days: ["2026-09-10": "Daily/sept-ten.md"])
        model.openFromDrawer("Daily/2026-09-09.md")
        for _ in 0..<200 where !model.editor.text.hasPrefix("# 09.09.26") { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.openSheet?.path, "Daily/2026-09-09.md")
        XCTAssertTrue(model.editor.text.hasPrefix("# 09.09.26"), "the entry is loaded")
        XCTAssertEqual(model.currentEntryDateStyle, .dotShortYearPadded, "the open entry is titled 09.09.26")

        let result = model.unifyJournalTitles()
        XCTAssertEqual(result, JournalEntryTitles.Result(retitled: 3, entries: 5))
        func disk(_ path: String) throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
        XCTAssertEqual(try disk("Daily/2026-03-09.md"), "# 03.09.26\n\nBlock Open in Granola Summary.\n")
        XCTAssertEqual(try disk("Daily/2026-02-16.md"), "# 02.16.26\n\nTherapy.\n")
        XCTAssertEqual(try disk("Daily/sept-ten.md"), "# 09.10.26\n\nMapped by the journal.\n")
        XCTAssertEqual(try disk("Daily/2026-09-09.md"), files["Daily/2026-09-09.md"], "already right")
        XCTAssertEqual(try disk("Daily/2026-01-12.md"), files["Daily/2026-01-12.md"], "a titled entry keeps its title")
        XCTAssertEqual(try disk("Daily/other.md"), files["Daily/other.md"], "not an entry")
        XCTAssertEqual(try disk("Work/2026-02-02.md"), files["Work/2026-02-02.md"], "another folder")
        XCTAssertEqual(model.journalNote?.dailyDateStyle, .dotShortYearPadded, "new entries follow")

        // A second pass changes nothing; the open note switches style with the journal.
        XCTAssertEqual(model.unifyJournalTitles().retitled, 0)
        XCTAssertEqual(model.unifyJournalTitles(style: .iso), JournalEntryTitles.Result(retitled: 4, entries: 5))
        for _ in 0..<100 where !model.editor.text.hasPrefix("# 2026-09-09") { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(model.editor.text.hasPrefix("# 2026-09-09\n"), "the open entry reloaded")
    }
}
