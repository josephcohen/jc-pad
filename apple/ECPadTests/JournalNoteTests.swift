import AppKit
import XCTest

/// The journal designation, ⌘J's today entry, and same-day Granola merges. Synthetic notes only.
@MainActor
final class JournalNoteTests: XCTestCase {
    private var root: URL!
    private var scopeSuite: String!
    private var scopeDefaults: UserDefaults!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-journal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        scopeSuite = "ec-journal-scope-\(UUID().uuidString)"
        scopeDefaults = UserDefaults(suiteName: scopeSuite)!
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        scopeDefaults.removePersistentDomain(forName: scopeSuite)
    }

    /// Noon on 2026-10-04 in the local time zone (the command uses local days).
    private let now: Date = {
        var components = DateComponents(year: 2026, month: 10, day: 4, hour: 12)
        components.timeZone = .current
        return Calendar(identifier: .gregorian).date(from: components)!
    }()
    private let today = "2026-10-04"

    // MARK: Store

    func testStoreSetMovesClearRemapsAndSurvivesReload() throws {
        let url = root.appendingPathComponent("support/journal.json")
        let journal = try JournalNote(url: url)
        XCTAssertNil(journal.path)
        try journal.set(path: "diary.md")
        try journal.set(path: "Work/log.md")
        XCTAssertEqual(try JournalNote(url: url).path, "Work/log.md", "Only one journal: setting another moves it")
        try journal.remap(from: "Work", to: "Projects", descendants: true)
        XCTAssertEqual(journal.path, "Projects/log.md")
        try journal.remap(from: "Projects/log", to: "x.md", descendants: true)
        XCTAssertEqual(journal.path, "Projects/log.md", "Folder boundaries are respected")
        try journal.remap(from: "Projects/log.md", to: "log.md")
        XCTAssertEqual(try JournalNote(url: url).path, "log.md")
        try journal.clear()
        XCTAssertNil(try JournalNote(url: url).path)
    }

    func testDailyJournalSettingPersistsFolderStyleAndDayPathsAcrossDevices() throws {
        let library = root.appendingPathComponent("library", isDirectory: true)
        let shared = SharedLibrarySettings.url(in: library)
        let local = root.appendingPathComponent("support/journal.json")
        let journal = try JournalNote(url: local, sharedURL: shared, writeShared: writeTestFile)
        try journal.refreshSharedIfAvailable()

        try journal.makeDaily(folder: "Journal", dateStyle: .dotShortYear,
                              days: ["2026-10-03": "Journal/10.3.26.md"])

        let reopened = try JournalNote(url: root.appendingPathComponent("other/journal.json"), sharedURL: shared,
                                       writeShared: writeTestFile)
        XCTAssertTrue(reopened.isDaily)
        XCTAssertNil(reopened.path)
        XCTAssertEqual(reopened.dailyFolder, "Journal")
        XCTAssertEqual(reopened.dailyDateStyle, .dotShortYear)
        XCTAssertEqual(reopened.dailyPath(for: "2026-10-03"), "Journal/10.3.26.md")
        try reopened.recordDailyPath("Journal/10.4.26.md", day: "2026-10-04")
        XCTAssertEqual(try JournalNote(url: local, sharedURL: shared, writeShared: writeTestFile)
            .dailyPath(for: "2026-10-04"), "Journal/10.4.26.md")
    }

    func testSharedDesignationMigratesWhenEmptyAndThenWinsAcrossDevices() throws {
        let library = root.appendingPathComponent("library", isDirectory: true)
        let shared = SharedLibrarySettings.url(in: library)
        let mac = root.appendingPathComponent("mac/journal.json")
        let phone = root.appendingPathComponent("phone/journal.json")
        let legacyMac = try JournalNote(url: mac)
        try legacyMac.set(path: "Diary.md")

        let first = try JournalNote(url: mac, sharedURL: shared, writeShared: writeTestFile)
        XCTAssertEqual(first.path, "Diary.md", "an empty shared setting takes the per-device designation")
        try first.refreshSharedIfAvailable()
        let second = try JournalNote(url: phone, sharedURL: shared, writeShared: writeTestFile)
        XCTAssertEqual(second.path, "Diary.md", "another device sees the shared journal")
        XCTAssertTrue(try String(contentsOf: phone, encoding: .utf8).contains(#""sharedMigration":true"#),
                      "a real designation keeps the compatibility mirror for an older build")

        try first.remap(from: "Diary.md", to: "Archive/Diary.md")
        XCTAssertEqual(try JournalNote(url: phone, sharedURL: shared, writeShared: writeTestFile).path, "Archive/Diary.md")
        try first.clear()
        XCTAssertNil(try JournalNote(url: mac, sharedURL: shared, writeShared: writeTestFile).path,
                     "a migrated legacy path cannot resurrect a designation cleared through the shared file")
        XCTAssertTrue(try String(contentsOf: mac, encoding: .utf8).contains(#""sharedMigration":true"#))
    }

    func testSharedDesignationRequestsAnICloudPlaceholderBeforeUsingIt() throws {
        let library = root.appendingPathComponent("library", isDirectory: true)
        let shared = SharedLibrarySettings.url(in: library)
        let local = root.appendingPathComponent("support/journal.json")
        let placeholder = shared.deletingLastPathComponent().appendingPathComponent(".settings.json.icloud")
        let legacy = try JournalNote(url: local)
        try legacy.set(path: "Diary.md")
        try FileManager.default.createDirectory(at: placeholder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: placeholder)
        var requested: URL?

        let journal = try JournalNote(url: local, sharedURL: shared, requestDownload: { requested = $0 })
        XCTAssertEqual(journal.path, "Diary.md")
        XCTAssertEqual(requested, shared)
        XCTAssertFalse(FileManager.default.fileExists(atPath: shared.path))
        XCTAssertThrowsError(try journal.set(path: "Other.md"))
    }

    func testAnEmptySharedMigrationDoesNotMaterializeTheLegacySupportFolder() throws {
        let library = root.appendingPathComponent("library", isDirectory: true)
        let shared = SharedLibrarySettings.url(in: library)
        let local = library.appendingPathComponent("support/journal.json")
        var writes = 0
        let writer: (Data, URL) throws -> Void = { [self] data, url in
            writes += 1
            try writeTestFile(data, url)
        }
        let journal = try JournalNote(url: local, sharedURL: shared, writeShared: writer)

        try journal.refreshSharedIfAvailable()

        XCTAssertNil(journal.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: shared.path), "shared state stays in the hidden .ecpad folder")
        XCTAssertFalse(FileManager.default.fileExists(atPath: local.path), "there is no legacy designation to mirror")
        XCTAssertFalse(FileManager.default.fileExists(atPath: local.deletingLastPathComponent().path),
                       "migration never creates a visible folder in the library")
        XCTAssertEqual(writes, 1)

        let reopened = try JournalNote(url: local, sharedURL: shared, writeShared: writer)
        XCTAssertNil(reopened.path)
        XCTAssertEqual(writes, 1, "an existing valid shared setting is authoritative without a local migration marker")
    }

    private func writeTestFile(_ data: Data, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    func testStoreTrashRestoreAndEmptyTrash() throws {
        let url = root.appendingPathComponent("support/journal.json")
        let journal = try JournalNote(url: url)
        try journal.set(path: ".trash/ignored.md")
        XCTAssertNil(journal.path, "A trashed note cannot become the journal")
        try journal.set(path: "diary.md")
        try journal.remap(from: "diary.md", to: ".trash/diary.md")
        try journal.remap(from: ".trash/diary.md", to: "diary.md")
        XCTAssertEqual(journal.path, "diary.md", "Restore keeps the designation")
        try journal.clearTrash()
        XCTAssertEqual(journal.path, "diary.md")
        try journal.remap(from: "diary.md", to: ".trash/diary.md")
        try journal.clearTrash()
        XCTAssertNil(try JournalNote(url: url).path)
    }

    func testLibraryIdentityIsScopedAndCorruptStorageThrows() throws {
        let a = URL(fileURLWithPath: "/tmp/journal-library-a")
        XCTAssertNotEqual(JournalNote.url(for: a), JournalNote.url(for: URL(fileURLWithPath: "/tmp/journal-library-b")))
        XCTAssertTrue(JournalNote.url(for: a).path.contains("EC Pad/Journal/"))
        let corrupt = root.appendingPathComponent("bad.json")
        try Data("broken".utf8).write(to: corrupt)
        XCTAssertThrowsError(try JournalNote(url: corrupt))
    }

    private func model(files: [String: String], open path: String) async throws -> (AppModel, NSWindow) {
        for (name, content) in files { try Data(content.utf8).write(to: root.appendingPathComponent(name)) }
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in self.root.appendingPathComponent("support/connections.json") },
                             pinsURL: { _ in self.root.appendingPathComponent("support/pins.json") },
                             journalURL: { _ in self.root.appendingPathComponent("support/journal.json") },
                             scopeDefaults: scopeDefaults)
        await model.openLibrary(root, persist: false)
        model.selectedSheet = path
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        return (model, window)
    }

    private func waitForSheets(_ model: AppModel, _ count: Int) async throws {
        for _ in 0..<200 where model.snapshot.sheets.count < count { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.snapshot.sheets.count, count)
    }

    private func disk(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func testWithoutJournalNothingHappensButNoteSettingsOpen() async throws {
        let (model, window) = try await model(files: ["note.md": "# Note\n\nText.\n"], open: "note.md")
        defer { window.close(); model.libraryAI.cancel() }
        try await waitForSheets(model, 1)
        model.notePanelTab = .contents
        model.openTodaysJournalEntry(now: now)
        XCTAssertEqual(model.editor.text, "# Note\n\nText.\n")
        XCTAssertEqual(model.openSheet?.path, "note.md")
        XCTAssertTrue(model.showNoteSettings)
        XCTAssertEqual(model.notePanelTab, .contents)
        XCTAssertNotNil(model.journalStatus)
        XCTAssertEqual(try disk("note.md"), "# Note\n\nText.\n")
        model.setCurrentNoteAsJournal(true)
        XCTAssertNil(model.journalStatus)
    }

    func testDailyJournalCommandCreatesAndOpensTodaysNoteWithoutRecreatingMaster() async throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Daily"), withIntermediateDirectories: true)
        let (model, window) = try await model(files: ["other.md": "# Other\n"], open: "other.md")
        defer { window.close(); model.libraryAI.cancel() }
        try await waitForSheets(model, 1)
        try model.journalNote?.makeDaily(folder: "Daily", dateStyle: .dotShortYear, days: [:])

        model.openTodaysJournalEntry(now: now)

        XCTAssertEqual(model.openSheet?.path, "Daily/2026-10-04.md")
        XCTAssertEqual(try disk("Daily/2026-10-04.md"), "# 10.4.26\n\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("journal.md").path))
        model.openTodaysJournalEntry(now: now)
        try await waitForSheets(model, 2)   // other.md + today's daily note, once the scan lands
        XCTAssertEqual(model.snapshot.sheets.filter { $0.path.hasPrefix("Daily/") }.count, 1)
    }

    /// A new journal day is listed in whichever project lists the previous day: once, in that row's
    /// section, under the note's title. A project listing only an older day or the legacy source
    /// gets nothing, and a day taken off the project stays off (Eddie 2026-11-13).
    func testANewJournalDayJoinsTheProjectThatListsThePreviousDay() async throws {
        for folder in ["Daily", "Projects/Journal", "Projects/Older", "Projects/Legacy"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        let journalProject = "# Journal\n\n## Notes\n- [Other](../../other.md)\n\n## Thinking\n"
            + "- [10.1.26](../../Daily/2026-10-01.md)\n- [10.3.26](../../Daily/2026-10-03.md)\n"
        let older = "# Older\n\n## Notes\n- [10.1.26](../../Daily/2026-10-01.md)\n"
        let legacy = "# Legacy\n\n## Notes\n- [Journal](../../journal.md)\n"
        let (model, window) = try await model(files: [
            "journal.md": "# Journal\n", "other.md": "# Other\n",
            "Daily/2026-10-01.md": "# 10.1.26\n", "Daily/2026-10-03.md": "# 10.3.26\n",
            "Projects/Journal/project.md": journalProject, "Projects/Older/project.md": older, "Projects/Legacy/project.md": legacy,
        ], open: "other.md")
        defer { window.close(); model.libraryAI.cancel() }
        for _ in 0..<200 where model.snapshot.projects.count < 3 || model.snapshot.sheets.count < 4 {
            try await Task.sleep(for: .milliseconds(10))
        }
        try model.journalNote?.makeDaily(folder: "Daily", dateStyle: .dotShortYear,
                                         days: ["2026-10-03": "Daily/2026-10-03.md"], sources: ["journal.md"])

        model.openTodaysJournalEntry(now: now)

        XCTAssertEqual(model.openSheet?.path, "Daily/2026-10-04.md")
        let listed = journalProject + "- [10.4.26](../../Daily/2026-10-04.md)\n"
        XCTAssertEqual(try disk("Projects/Journal/project.md"), listed)
        XCTAssertEqual(try disk("Projects/Older/project.md"), older, "lists an older day, not the previous one")
        XCTAssertEqual(try disk("Projects/Legacy/project.md"), legacy, "lists the legacy source only")
        XCTAssertNil(model.errorMessage)

        model.openTodaysJournalEntry(now: now)
        XCTAssertEqual(try disk("Projects/Journal/project.md"), listed, "reopening the day adds nothing")
        model.removeFromProject(folder: "Projects/Journal", target: "Daily/2026-10-04.md")
        XCTAssertFalse(try disk("Projects/Journal/project.md").contains("2026-10-04"))
        model.openTodaysJournalEntry(now: now)
        XCTAssertFalse(try disk("Projects/Journal/project.md").contains("2026-10-04"), "a day taken off stays off")
    }

    /// The first day has no previous day: nothing is listed anywhere and nothing is reported.
    func testTheFirstJournalDayJoinsNoProject() async throws {
        for folder in ["Daily", "Projects/Journal"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        let project = "# Journal\n\n## Notes\n- [Journal](../../journal.md)\n- [Other](../../other.md)\n"
        let (model, window) = try await model(files: ["journal.md": "# Journal\n", "other.md": "# Other\n",
                                                      "Projects/Journal/project.md": project], open: "other.md")
        defer { window.close(); model.libraryAI.cancel() }
        for _ in 0..<200 where model.snapshot.projects.isEmpty || model.snapshot.sheets.count < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        try model.journalNote?.makeDaily(folder: "Daily", dateStyle: .dotShortYear, days: [:], sources: ["journal.md"])

        model.openTodaysJournalEntry(now: now)

        XCTAssertEqual(model.openSheet?.path, "Daily/2026-10-04.md")
        XCTAssertEqual(try disk("Projects/Journal/project.md"), project)
        XCTAssertNil(model.errorMessage)
    }

    func testDesignationMovesFollowsRenameAndDropsOnEmptyTrash() async throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Diary"), withIntermediateDirectories: true)
        let (model, window) = try await model(files: ["a.md": "# A\n", "b.md": "# B\n"], open: "a.md")
        defer { window.close(); model.libraryAI.cancel() }
        try await waitForSheets(model, 2)
        model.setCurrentNoteAsJournal(true)
        model.selectedSheet = "b.md"
        XCTAssertFalse(model.isCurrentNoteJournal)
        model.setCurrentNoteAsJournal(true)
        XCTAssertEqual(model.journalPath, "b.md", "Only one note is the journal")
        model.setCurrentNoteAsJournal(false)
        XCTAssertNil(model.journalPath)
        model.setCurrentNoteAsJournal(true)
        let b = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "b.md" })
        model.move(b, to: "Diary")
        for _ in 0..<200 where !model.snapshot.contains("Diary/b.md") { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.journalPath, "Diary/b.md")
        model.trash(try XCTUnwrap(model.snapshot.sheets.first { $0.path == "Diary/b.md" }))
        for _ in 0..<200 where model.snapshot.trash.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(model.journalPath, "A trashed journal is not opened by ⌘J")
        model.restore(try XCTUnwrap(model.snapshot.trash.first))
        for _ in 0..<200 where !model.snapshot.trash.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(model.journalPath, "Restore brings the designation back")
        let restored = try XCTUnwrap(model.snapshot.sheets.first { $0.path == model.journalPath })
        model.trash(restored)
        for _ in 0..<200 where model.snapshot.trash.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        model.emptyTrash()
        XCTAssertNil(model.journalNote?.path)
        XCTAssertNil(try JournalNote(url: root.appendingPathComponent("support/journal.json")).path)
    }

    // MARK: Ordinary typing

    private func type(_ string: String, in model: AppModel) throws {
        let tv = try XCTUnwrap(model.editor.textView)
        tv.insertText(string, replacementRange: tv.selectedRange())
    }

    func testOrdinaryNotesAreNeverDated() async throws {
        let text = "# Note\n\n## 2026-10-03\n\nYesterday.\n"
        let (model, window) = try await model(files: ["note.md": text, "journal.md": "# Journal\n"], open: "note.md")
        defer { window.close(); model.libraryAI.cancel() }
        try await waitForSheets(model, 2)
        try model.journalNote?.set(path: "journal.md")
        model.editor.selection = NSRange(location: 7, length: 0)
        try type("H", in: model)
        XCTAssertEqual(model.editor.text, "# Note\nH\n## 2026-10-03\n\nYesterday.\n")
    }

    // MARK: Same-day Granola merge

    func testLegacyJournalEntryPointCreatesDailyNoteAndLeavesHistoryUntouched() async throws {
        let source = "# Journal\n\n### 10.3.26\n\nYesterday.\n"
        let (model, window) = try await model(files: ["journal.md": source], open: "journal.md")
        defer { window.close(); model.libraryAI.cancel() }
        try await waitForSheets(model, 1)
        model.setCurrentNoteAsJournal(true)
        model.openTodaysJournalEntry(now: now)
        XCTAssertEqual(model.openSheet?.path, "2026-10-04.md")
        XCTAssertEqual(try disk("journal.md"), source)
        XCTAssertEqual(try disk("2026-10-04.md"), "# 2026-10-04\n\n")
        XCTAssertTrue(model.journalNote?.isDaily == true)
    }

    func testTypingInLegacyJournalNeverAddsOrMovesHeadings() async throws {
        let source = "# Journal\n\n### 10.3.26\n\nYesterday.\n"
        let (model, window) = try await model(files: ["journal.md": source], open: "journal.md")
        defer { window.close(); model.libraryAI.cancel() }
        try await waitForSheets(model, 1)
        model.setCurrentNoteAsJournal(true)
        let at = (source as NSString).range(of: "Yesterday").location
        model.editor.selection = NSRange(location: at, length: 0)
        try type("Hello ", in: model)
        model.flushSave()
        XCTAssertEqual(try disk("journal.md"), (source as NSString).replacingCharacters(in: NSRange(location: at, length: 0), with: "Hello "))
    }

    func testConvertedJournalTitlesDailyNotesInItsOwnDateStyle() throws {
        let store = LibraryStore(root: root)
        try Data("# Journal\n\n## 10.3.26\n\nOne.\n\n## 10.2.26\n\nTwo.\n".utf8).write(to: root.appendingPathComponent("journal.md"))
        let journal = try JournalNote(url: root.appendingPathComponent("support/style.json"))
        try journal.set(path: "journal.md")
        XCTAssertEqual(try journal.ensureDailyPath(for: now, store: store), "2026-10-04.md")
        XCTAssertEqual(try disk("2026-10-04.md"), "# 10.4.26\n\n")
        XCTAssertEqual(journal.dailyDateStyle, .dotShortYear)
        XCTAssertEqual(journal.legacyPaths, ["journal.md"])
    }

    func testDailyPathAdoptsCanonicalFileWithoutCreatingDuplicate() throws {
        let store = LibraryStore(root: root)
        try Data("# 10.4.26\n\nExisting.\n".utf8).write(to: root.appendingPathComponent("2026-10-04.md"))
        let journal = try JournalNote(url: root.appendingPathComponent("support/journal.json"))
        try journal.makeDaily(folder: "", dateStyle: .dotShortYear, days: [:])
        XCTAssertEqual(try journal.ensureDailyPath(for: now, store: store), "2026-10-04.md")
        XCTAssertEqual(journal.dailyPath(for: today), "2026-10-04.md")
        XCTAssertEqual(try disk("2026-10-04.md"), "# 10.4.26\n\nExisting.\n")
    }
    func testJournalImportRoutesByRecordingDateAndRecoversAcrossDays() throws {
        let store = LibraryStore(root: root)
        let journal = try JournalNote(url: root.appendingPathComponent("support/journal.json"))
        try journal.makeDaily(folder: "", dateStyle: .iso, days: [:])
        var collection = TherapyNotesCollection(store: store, ledgerURL: root.appendingPathComponent("support/imports.json"))
        collection.dailyDestination = { try journal.ensureDailyPath(for: $0, store: store) }
        collection.includesSourceLink = false
        collection.foldsTranscripts = true
        let transcript = [GranolaTranscriptEntry(text: "A spoken entry.", speaker: "Me")]
        var writes = 0
        collection.persist = { data, url in
            writes += 1
            if writes == 2 { throw TherapyNotesError.invalidLedger }
            try TherapyNotesCollection.persistLedger(data, to: url)
        }
        XCTAssertThrowsError(try collection.append(meetingID: "first", title: "Morning", date: now, sourceURL: nil,
                                                   transcript: transcript, summary: "First day."))
        XCTAssertTrue(try disk("2026-10-04.md").contains("First day."), "the write landed before its final ledger save failed")
        collection.persist = TherapyNotesCollection.persistLedger
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: now)!
        _ = try collection.append(meetingID: "second", title: "Evening", date: tomorrow, sourceURL: nil,
                                  transcript: transcript, summary: "Second day.")
        XCTAssertEqual(try collection.importedIDs(), ["first", "second"])
        XCTAssertTrue(try disk("2026-10-05.md").hasPrefix("# 2026-10-05\n\n## Evening\n"))
        XCTAssertFalse(try disk("2026-10-05.md").contains("First day."))
        XCTAssertTrue(try disk("2026-10-04.md").contains(TranscriptFold.marker))
        XCTAssertNil(try collection.append(meetingID: "first", title: "Morning", date: now, sourceURL: nil,
                                          transcript: transcript, summary: "Duplicate."))
    }

    func testJournalImportRefusesUnsavedAndChangedDailyNotes() throws {
        let store = LibraryStore(root: root)
        let journal = try JournalNote(url: root.appendingPathComponent("support/journal.json"))
        try journal.makeDaily(folder: "", dateStyle: .iso, days: [:])
        let path = try journal.ensureDailyPath(for: now, store: store)
        let before = try disk(path)
        var collection = TherapyNotesCollection(store: store, ledgerURL: root.appendingPathComponent("support/imports.json"))
        collection.dailyDestination = { try journal.ensureDailyPath(for: $0, store: store) }
        collection.canAppendDaily = { _ in false }
        XCTAssertThrowsError(try collection.insert(manualID: "memo", title: "Memo", date: now, sourceURL: nil,
                                                  transcript: [], summary: "New prose."))
        collection.canAppendDaily = { _ in true }
        collection.dailyExpectedContent = { _ in "A stale saved revision" }
        XCTAssertThrowsError(try collection.insert(manualID: "memo", title: "Memo", date: now, sourceURL: nil,
                                                  transcript: [], summary: "New prose."))
        XCTAssertEqual(try disk(path), before)
        XCTAssertTrue(try collection.importedIDs().isEmpty)
    }

}
