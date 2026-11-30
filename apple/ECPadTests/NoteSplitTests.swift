import AppKit
import XCTest

@MainActor
final class NoteSplitTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots.removeAll()
        super.tearDown()
    }

    private func library() throws -> (URL, LibraryStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-split-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        roots.append(root)
        return (root, LibraryStore(root: root))
    }
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.locale = Locale(identifier: "en_US_POSIX")
        value.timeZone = TimeZone(secondsFromGMT: -5 * 3600)!
        return value
    }

    private var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 10, day: 18, hour: 12))!
    }

    private func requireCoordinatedLibrary() throws {
        if ProcessInfo.processInfo.environment["ECPAD_DIRECT_XCTEST"] == "1" {
            throw XCTSkip("Direct XCTest cannot obtain NSFileCoordinator sandbox extensions; normal xcodebuild runs this integration.")
        }
    }

    func testChoosesFirstHeadingLevelWithAtLeastTwoEntries() throws {
        let source = "# Index\nIntro\n## Oct 1, 2026\nOne\n## Oct 8, 2026\nTwo\n### Detail\n"
        let plan = try XCTUnwrap(NoteSplitPlan.make(data: Data(source.utf8), now: now, calendar: calendar))
        XCTAssertEqual(plan.headingLevel, 2)
        XCTAssertEqual(plan.preambleText, "# Index\nIntro\n")
        XCTAssertEqual(plan.entries.map(\.exactText), ["## Oct 1, 2026\nOne\n", "## Oct 8, 2026\nTwo\n### Detail\n"])
    }

    func testJournalDaysKeepPeerAndNestedTopicHeadingsAndPreviewProse() throws {
        let before = "# 2026 Journal\r\nIntro.\r\n## March\r\n"
        let first = "### 3.02.26 · 3 words\r\n\r\n### Personal Growth & Life Philosophy\r\nThree opening words.\r\n## Current Life Assessment\r\nMore words stay here.\r\n"
        let second = "## 2026-03-03\r\n### Reflections\r\nAnother day.\r\n"
        let plan = try XCTUnwrap(NoteSplitPlan.make(data: Data((before + first + second).utf8), now: now, calendar: calendar))
        XCTAssertTrue(plan.splitsByDate)
        XCTAssertEqual(plan.preambleText, before)
        XCTAssertEqual(plan.entries.map(\.title), ["2026-03-02", "2026-03-03"])
        XCTAssertEqual(plan.entries.map(\.exactText), [first, second])
        XCTAssertEqual(plan.entries[0].firstLine, "Three opening words.")
        XCTAssertEqual(plan.entries[0].wordCount, MarkdownText.stats(first).words)
    }

    func testPlainDatesAndMixedHeadingLevelsUseTheSameDateBoundaries() throws {
        let text = "Preface\n10.18.26\n## Topic\nFirst.\n# Oct 17\n## Another topic\nSecond.\n##### 2026-10-16\nLast.\n"
        let plan = try XCTUnwrap(NoteSplitPlan.make(data: Data(text.utf8), now: now, calendar: calendar))
        XCTAssertEqual(plan.entries.map(\.day), ["2026-10-18", "2026-10-17", "2026-10-16"])
        XCTAssertEqual(plan.entries.map(\.firstLine), ["First.", "Second.", "Last."])
        XCTAssertEqual(plan.preambleText, "Preface\n")
    }

    func testDuplicateDatesProduceOneEntryWithEverySourceByte() throws {
        let a = "## 10.18.26\nMorning.\n"
        let b = "### 10.17.26\nYesterday.\n"
        let c = "## 2026-10-18\nEvening.\n"
        let plan = try XCTUnwrap(NoteSplitPlan.make(data: Data((a + b + c).utf8), now: now, calendar: calendar))
        XCTAssertEqual(plan.entries.count, 2)
        XCTAssertEqual(plan.entries[0].exactText, a + c)
        XCTAssertEqual(plan.entries[0].byteRanges.count, 2)
        for entry in plan.entries {
            XCTAssertEqual(entry.exactData, entry.byteRanges.reduce(into: Data()) { $0.append(plan.sourceData.subdata(in: $1)) })
        }
    }

    func testOrdinaryNotesStillSplitByHeadingAndUndatedJournalsDoNot() throws {
        let data = Data("# Book\nIntro\n## One\n### Nested\nText.\n## Two\nMore.\n".utf8)
        let plan = try XCTUnwrap(NoteSplitPlan.make(data: data))
        XCTAssertFalse(plan.splitsByDate)
        XCTAssertEqual(plan.entries.map(\.title), ["One", "Two"])
        XCTAssertTrue(plan.entries[0].exactText.contains("### Nested"))
        XCTAssertNil(NoteSplitPlan.make(data: data, isJournal: true))
        XCTAssertNil(NoteSplitPlan.make(data: Data("## 10.18.26\n## A\n## B\n".utf8)))
    }

    func testASentenceOpeningWithADateStaysInsideItsDay() throws {
        let first = "## October 3, 2026\nMorning.\nOctober 4, 2026: the beach trip is planned.\n"
        let second = "## October 5, 2026\nLater.\nOctober 6, 2026\nA bare date line still starts a day.\n"
        let plan = try XCTUnwrap(NoteSplitPlan.make(data: Data((first + second).utf8), now: now, calendar: calendar))
        XCTAssertEqual(plan.entries.map(\.day), ["2026-10-03", "2026-10-05", "2026-10-06"])
        XCTAssertEqual(plan.entries[0].exactText, first)
    }

    func testOneStrayDateLineKeepsAnOrdinaryNoteSplittingByHeading() throws {
        let source = "# Plan\n## Goals\n2026-10-03 — kickoff with the team\n## Risks\nNone yet.\n"
        let plan = try XCTUnwrap(NoteSplitPlan.make(data: Data(source.utf8), now: now, calendar: calendar))
        XCTAssertFalse(plan.splitsByDate)
        XCTAssertEqual(plan.entries.map(\.title), ["Goals", "Risks"])
        XCTAssertNil(NoteSplitPlan.make(data: Data(source.utf8), isJournal: true, now: now, calendar: calendar),
                     "A journal never splits by topic")
    }

    func testDateDetectionIgnoresNestedFencesAndQuotedDates() throws {
        let source = "## 10.18.26\nA\n````\n```\n10.17.26\n## 10.16.26\n````\n> 10.15.26\n    10.14.26\n## 10.13.26\nB\n"
        let plan = try XCTUnwrap(NoteSplitPlan.make(data: Data(source.utf8), now: now, calendar: calendar))
        XCTAssertEqual(plan.entries.map(\.day), ["2026-10-18", "2026-10-13"])
    }

    func testDateLinesUseExistingDateParserAndPreserveExactBytes() throws {
        let source = "Index\r\nSunday, October 12, 2026\r\nA café  \r\n10.19.26\r\nSecond"
        let plan = try XCTUnwrap(NoteSplitPlan.make(data: Data(source.utf8), now: now, calendar: calendar))
        XCTAssertNil(plan.headingLevel)
        XCTAssertEqual(plan.preambleText, "Index\r\n")
        XCTAssertEqual(plan.entries.map(\.day), ["2026-10-12", "2026-10-19"])
        XCTAssertEqual(plan.entries.map(\.exactText), ["Sunday, October 12, 2026\r\nA café  \r\n", "10.19.26\r\nSecond"])
        XCTAssertEqual(plan.entries[0].firstLine, "A café")
        XCTAssertEqual(plan.entries[0].wordCount, 6)
    }

    func testDateLineSplittingCoversTheExistingNumericAndNamedFormats() throws {
        let source = """
        2026-10-12
        ISO
        Oct 13, 2026
        Short month
        Sunday, October 14, 2026
        Weekday
        10.15.26
        Dots
        2026/10/16
        Slashes
        10-17-26
        Dashes
        """
        let plan = try XCTUnwrap(NoteSplitPlan.make(data: Data(source.utf8), now: now, calendar: calendar))
        XCTAssertEqual(plan.entries.map(\.day),
                       ["2026-10-12", "2026-10-13", "2026-10-14", "2026-10-15", "2026-10-16", "2026-10-17"])
    }

    func testHeadingDateAndTitleMetadataAreStable() throws {
        let source = "## 2026-10-12 — Looking forward\nFirst body line.\n## Oct 5, 2026\nAnother thought here."
        let a = try XCTUnwrap(NoteSplitPlan.make(data: Data(source.utf8), now: now, calendar: calendar))
        let b = try XCTUnwrap(NoteSplitPlan.make(data: Data(source.utf8), now: now, calendar: calendar))
        XCTAssertEqual(a.entries.map(\.id), b.entries.map(\.id))
        XCTAssertEqual(a.entries.map(\.title), ["2026-10-12", "2026-10-05"])
        XCTAssertEqual(a.entries.map(\.day), ["2026-10-12", "2026-10-05"])
    }

    func testYearlessDatesAreFrozenToPreviewNow() throws {
        let source = "October 20\nFuture uses last year.\nOctober 3\nThis year."
        let plan = try XCTUnwrap(NoteSplitPlan.make(data: Data(source.utf8), now: now, calendar: calendar))
        XCTAssertEqual(plan.entries.map(\.day), ["2025-10-20", "2026-10-03"])
    }

    func testDoesNotSplitHeadingsInsideCode() {
        let source = "```\n## 2026-10-01\n```\n    ## 2026-10-02\nBody"
        XCTAssertNil(NoteSplitPlan.make(data: Data(source.utf8), now: now, calendar: calendar))
    }

    func testRequiresTwoEntries() {
        XCTAssertNil(NoteSplitPlan.make(data: Data("## One\nBody".utf8), now: now, calendar: calendar))
    }

    func testPreviewLoadsTheFullFileInsteadOfTheTruncatedSnapshot() async throws {
        let (root, _) = try library()
        let filler = Array(repeating: "word", count: 128_000).joined(separator: " ")
        let full = filler + "\n## First\nOne\n## Second\nTwo\n"
        try Data(full.utf8).write(to: root.appendingPathComponent("long.md"))
        let model = AppModel(lock: AppLock(enabled: false))
        await model.openLibrary(root, persist: false)
        let snapshot = SheetMeta(path: "long.md", title: "Long", excerpt: "", mtime: .now,
                                 group: "", content: String(full.prefix(1_000)))

        model.prepareSplit(snapshot)

        XCTAssertEqual(model.noteSplitPreview?.plan?.sourceData.count, Data(full.utf8).count)
        XCTAssertEqual(model.noteSplitPreview?.plan?.entries.map(\.title), ["First", "Second"])
    }

    func testPreviewExistsAndSaysNothingToSplitWhenThereAreNoEntries() async throws {
        let (root, _) = try library()
        try Data("One ordinary note.".utf8).write(to: root.appendingPathComponent("one.md"))
        let model = AppModel(lock: AppLock(enabled: false))
        await model.openLibrary(root, persist: false)
        let sheet = SheetMeta(path: "one.md", title: "One", excerpt: "", mtime: .now,
                              group: "", content: "partial")

        model.prepareSplit(sheet)

        XCTAssertNotNil(model.noteSplitPreview)
        XCTAssertNil(model.noteSplitPreview?.plan)
    }

    func testNoteMenusHaveTheRequestedOrder() {
        XCTAssertEqual(NoteMenuPolicy.actions(rowExtras: false, mac: true).map(\.title),
                       ["Pin Note", "Add to Project", "Move to Folder", "Rename…", "Split into Notes…", "Share", "Show History…", "Move to Trash"])
        XCTAssertEqual(NoteMenuPolicy.actions(rowExtras: true, mac: true).map(\.title),
                       ["Open Beside", "Pin Note", "Add to Project", "Move to Folder", "Rename…", "Duplicate", "Split into Notes…", "Share", "Show History…", "Move to Trash"])
        XCTAssertEqual(NoteMenuPolicy.share(mac: true).map(\.title), ["Share PDF…", "Send to Notion…", "Send to Personal OS", "Print…", "Print for Markup…", "Export…"])
        XCTAssertEqual(NoteMenuPolicy.share(mac: false).map(\.title), ["Share PDF…", "Send to Notion…", "Send to Personal OS", "Print…", "Export…"],
                       "iOS: Mark Up is the note bar's button, not a second entry under Share")
        XCTAssertFalse(NoteMenuPolicy.share(mac: false).contains { $0.action == .markup })
        XCTAssertEqual(NoteMenuPolicy.actions(rowExtras: false, mac: true).last?.role, .destructive)
        // iOS: the row menu offers Open Beside only where two documents fit (iPad, the unfolded Duo),
        // first, as on the Mac; the open note's “…” never does (it would be the note itself).
        XCTAssertEqual(NoteMenuPolicy.actions(rowExtras: true, mac: false).map(\.title).first, "Pin Note", "iPhone: never")
        XCTAssertEqual(NoteMenuPolicy.actions(rowExtras: true, mac: false, beside: true).map(\.title),
                       ["Open Beside", "Pin Note", "Add to Project", "Move to Folder", "Rename…", "Duplicate", "Split into Notes…", "Share", "Show History…", "Move to Trash"])
        XCTAssertFalse(NoteMenuPolicy.actions(rowExtras: false, mac: false, beside: true).contains { $0.action == .openBeside })
    }

    func testSuggestionRequiresThreeDatedEntriesAndFifteenHundredWords() throws {
        let prose = Array(repeating: "word", count: 500).joined(separator: " ")
        let source = "Oct 1, 2026\n\(prose)\nOct 2, 2026\n\(prose)\nOct 3, 2026\n\(prose)"
        XCTAssertEqual(NoteSplitSuggestion.entryCount(data: Data(source.utf8), wordCount: 1_500, now: now, calendar: calendar), 3)
        XCTAssertNil(NoteSplitSuggestion.entryCount(data: Data(source.replacingOccurrences(of: "word ", with: "").utf8),
                                                     wordCount: 3, now: now, calendar: calendar))
        XCTAssertNil(NoteSplitSuggestion.entryCount(data: Data(("Oct 1, 2026\n\(prose)\nOct 2, 2026\n" + prose).utf8),
                                                     wordCount: 1_500, now: now, calendar: calendar))
    }

    func testSuggestionStatePersistsDismissedAndGeneratedPathsAndFollowsMoves() throws {
        let url = rootForState().appendingPathComponent("split-state.json")
        var state = NoteSplitSuggestionState.load(url)
        try state.dismiss("Journal/2026.md", savingTo: url)
        try state.markGenerated(["Journal/Oct 1.md", "Journal/Oct 2.md"], savingTo: url)

        var loaded = NoteSplitSuggestionState.load(url)
        XCTAssertTrue(loaded.dismissed.contains("Journal/2026.md"))
        XCTAssertTrue(loaded.generated.contains("Journal/Oct 1.md"))
        try loaded.remap(from: "Journal", to: "Archive/Journal", descendants: true, savingTo: url)
        XCTAssertTrue(NoteSplitSuggestionState.load(url).generated.contains("Archive/Journal/Oct 1.md"))
    }

    func testSuggestionStateMigratesTheLegacySplitFileOnceIntoPathLedgers() throws {
        let root = rootForState()
        let url = root.appendingPathComponent("split-suggestions.json")
        try Data(#"{"dismissed":["Journal.md"],"generated":["Journal/Oct 1.md"]}"#.utf8).write(to: url)

        let state = NoteSplitSuggestionState.load(url)

        XCTAssertEqual(state.dismissed, Set(["Journal.md"]))
        XCTAssertEqual(state.generated, Set(["Journal/Oct 1.md"]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "the old file is removed only after both ledgers persist")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("split-suggestions.dismissed.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("split-suggestions.generated.json").path))
    }

    private func rootForState() -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-split-state-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        roots.append(root)
        return root
    }

    func testTransactionWritesExactBytesDatesProjectsAndTrashesSource() throws {
        try requireCoordinatedLibrary()
        let (root, store) = try library()
        _ = try store.createGroup(in: "", name: "Therapy")
        _ = try store.createProject(name: "Healing")
        let source = "Index\r\nOct 12, 2026\r\nA café  \r\n10.19.26\r\nSecond"
        let path = try store.createSheet(in: "Therapy", content: source, title: "Master")
        let projectPath = "Projects/Healing/project.md"
        _ = try store.updateFile(projectPath) { text in
            ProjectFile.adding(title: "Master", target: path, section: .notes, to: text ?? "# Healing\n", path: projectPath)
        }
        let plan = try XCTUnwrap(NoteSplitPlan.make(data: Data(source.utf8), now: now, calendar: calendar))
        let result = try store.splitSheet(path, plan: plan, entryIDs: Set(plan.entries.map(\.id)), projectPaths: [projectPath], calendar: calendar)

        XCTAssertEqual(result.created.count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(result.trashedPath).path))
        for (created, entry) in zip(result.created, plan.entries) {
            XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(created.path)), entry.exactData)
            let attributes = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(created.path).path)
            let made = try XCTUnwrap(attributes[.creationDate] as? Date)
            XCTAssertEqual(WrittenDate.day(made, calendar.timeZone), entry.day)
        }
        let project = try String(contentsOf: root.appendingPathComponent(projectPath), encoding: .utf8)
        XCTAssertFalse(ProjectFile.parse(project, path: projectPath).entries.contains { $0.target == path })
        XCTAssertEqual(Set(ProjectFile.parse(project, path: projectPath).entries.map(\.target)), Set(result.created.map(\.path)))
    }

    func testTransactionRejectsAStalePreviewWithoutWriting() throws {
        try requireCoordinatedLibrary()
        let (root, store) = try library()
        let source = "Oct 1, 2026\nOne\nOct 2, 2026\nTwo"
        let path = try store.createSheet(in: "", content: source, title: "Master")
        let plan = try XCTUnwrap(NoteSplitPlan.make(data: Data(source.utf8), now: now, calendar: calendar))
        _ = try store.writeSheet(path, content: source + " changed")
        XCTAssertThrowsError(try store.splitSheet(path, plan: plan, entryIDs: Set(plan.entries.map(\.id)), projectPaths: [], calendar: calendar))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8), source + " changed")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".md") }, ["master.md"])
    }

    func testUndoRestoresMasterAndRemovesUnchangedCreatedNotes() throws {
        try requireCoordinatedLibrary()
        let (root, store) = try library()
        let source = "Oct 1, 2026\nOne\nOct 2, 2026\nTwo"
        let path = try store.createSheet(in: "", content: source, title: "Master")
        let plan = try XCTUnwrap(NoteSplitPlan.make(data: Data(source.utf8), now: now, calendar: calendar))
        let result = try store.splitSheet(path, plan: plan, entryIDs: Set(plan.entries.map(\.id)), projectPaths: [], calendar: calendar)
        try store.undoSplit(result)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(path)), Data(source.utf8))
        XCTAssertTrue(result.created.allSatisfy { !FileManager.default.fileExists(atPath: root.appendingPathComponent($0.path).path) })
    }

    func testFailureAfterCreatingEntriesRollsBackAndKeepsTheMaster() throws {
        try requireCoordinatedLibrary()
        let (root, store) = try library()
        let source = "Oct 1, 2026\nOne\nOct 2, 2026\nTwo"
        let path = try store.createSheet(in: "", content: source, title: "Master")
        let plan = try XCTUnwrap(NoteSplitPlan.make(data: Data(source.utf8), now: now, calendar: calendar))
        XCTAssertThrowsError(try store.splitSheet(path, plan: plan, entryIDs: Set(plan.entries.map(\.id)),
                                                  projectPaths: ["Projects/Missing/project.md"], calendar: calendar))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(path)), Data(source.utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".md") }, ["master.md"])
    }

    func testASecondYearlyJournalAddsDaysToTheDailyFolderWithoutDuplicateDays() throws {
        try requireCoordinatedLibrary()
        let (root, store) = try library()
        _ = try store.createGroup(in: "", name: "Daily")
        let firstText = "## 10.1.26\nFirst.\n## 10.2.26\nSecond.\n"
        let firstPath = try store.createSheet(in: "", content: firstText, title: "2026 Journal")
        let firstPlan = try XCTUnwrap(NoteSplitPlan.make(data: Data(firstText.utf8), now: now, calendar: calendar))
        let first = try store.splitSheet(firstPath, plan: firstPlan, entryIDs: Set(firstPlan.entries.map(\.id)),
                                         projectPaths: [], calendar: calendar, destinationGroup: "Daily")
        let days = Dictionary(uniqueKeysWithValues: zip(firstPlan.entries, first.created).compactMap { entry, item in
            entry.day.map { ($0, item.path) }
        })

        let secondText = "## 10.2.26\nSecond.\n## 10.3.26\nThird.\n"
        let secondPath = try store.createSheet(in: "", content: secondText, title: "Older Journal")
        let secondPlan = try XCTUnwrap(NoteSplitPlan.make(data: Data(secondText.utf8), now: now, calendar: calendar))
        let second = try store.splitSheet(secondPath, plan: secondPlan, entryIDs: Set(secondPlan.entries.map(\.id)),
                                          projectPaths: [], calendar: calendar, destinationGroup: "Daily", existingDays: days)

        XCTAssertEqual(second.created.first?.path, days["2026-10-02"], "the existing day is reused")
        let daily = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Daily").path)
            .filter { $0.hasSuffix(".md") }
        XCTAssertEqual(daily.count, 3, "one file per distinct day")
    }

    func testDailySplitReusesCanonicalNamesAndUndoRestoresExistingNotesAndDesignation() throws {
        try requireCoordinatedLibrary()
        let (root, store) = try library()
        _ = try store.createGroup(in: "", name: "Daily")
        let existing = "# 10.18.26\n\nAlready written.\n"
        _ = try store.writeFile("Daily/2026-10-18.md", content: existing)
        let source = "# Old Journal\n## 10.18.26\n## Topic\nMore writing.\n## 10.17.26\nEarlier.\n"
        let sourcePath = try store.createSheet(in: "", content: source, title: "Old Journal")
        let journal = try JournalNote(url: root.appendingPathComponent("support/journal.json"))
        try journal.makeDaily(folder: "Daily", dateStyle: .dotShortYear, days: [:])
        let before = journal.designation
        let plan = try XCTUnwrap(NoteSplitPlan.make(data: Data(source.utf8), now: now, calendar: calendar))
        let preparation = try XCTUnwrap(JournalSplitCoordinator.prepare(journal: journal, sourcePath: sourcePath, plan: plan))
        let selected = Set(plan.entries.map(\.id))
        let result = try store.splitSheet(sourcePath, plan: plan, entryIDs: selected, projectPaths: [],
            calendar: calendar, destinationGroup: preparation.folder, existingDays: preparation.existingDays,
            dailyDateStyle: preparation.dateStyle)
        _ = try JournalSplitCoordinator.commit(preparation, result: result, plan: plan, selected: selected, journal: journal, store: store)
        XCTAssertEqual(result.created.map(\.path), ["Daily/2026-10-18.md", "Daily/2026-10-17.md"])
        XCTAssertEqual(try journal.ensureDailyPath(for: now, store: store, calendar: calendar), "Daily/2026-10-18.md")
        XCTAssertTrue(try store.read("Daily/2026-10-18.md").content.contains("## Topic\nMore writing."))
        try store.undoSplit(result)
        try JournalSplitCoordinator.restore(before, journal: journal)
        XCTAssertEqual(journal.designation, before)
        XCTAssertEqual(try store.read("Daily/2026-10-18.md").content, existing)
        XCTAssertEqual(try store.read(sourcePath).content, source)
        XCTAssertNil(try store.readIfPresent("Daily/2026-10-17.md"))
    }

    func testStoredJournalDayKeysMigrateToDailyNotePaths() {
        let days = ["2026-10-01": "Daily/10.1.26.md", "2026-10-02": "Daily/10.2.26.md"]
        var suggestions = ProjectSuggestionState(notes: [
            "Journal.md#2026-10-01": .init(revision: "r", projects: ["Projects/A"])
        ])
        suggestions.migrateJournal(path: "Journal.md", days: days)
        XCTAssertNotNil(suggestions.notes["Daily/10.1.26.md"])

        let quote = InsightQuote(chunkID: "old", quote: "Exact", day: "2026-10-02", path: "Journal.md", title: "Journal")
        var insights = InsightsState(recent: [.init(label: "This week", title: "T", body: "B", quotes: [quote])])
        insights.migrateJournal(path: "Journal.md", days: days)
        XCTAssertEqual(insights.recent[0].quotes[0].path, "Daily/10.2.26.md")

        var dating = DatingExportState(notes: ["Journal.md"], documents: ["Journal.md": .init()])
        dating.migrateJournal(path: "Journal.md", days: days)
        XCTAssertEqual(dating.notes, Set(days.values))
        XCTAssertEqual(Set(dating.documents.keys), Set(days.values))
    }

    @MainActor
    func testSplittingConfiguredJournalSwitchesTheAppToDailyMode() async throws {
        try requireCoordinatedLibrary()
        let (root, _) = try library()
        let text = "## 10.1.26\nFirst.\n## 10.2.26\nSecond.\n## 10.3.26\nThird.\n"
        try Data(text.utf8).write(to: root.appendingPathComponent("2026-journal.md"))
        let model = AppModel(lock: AppLock(enabled: false),
                             journalURL: { _ in root.appendingPathComponent("support/journal.json") },
                             sharedSettingsURL: { _ in root.appendingPathComponent(".ecpad/settings.json") },
                             claudeNotesURL: { _ in root.appendingPathComponent("support/claude.json") },
                             sharedClaudeNotesURL: { _ in root.appendingPathComponent(".ecpad/claude.json") })
        defer { model.libraryAI.cancel() }
        await model.openLibrary(root, persist: false)
        for _ in 0..<200 where model.snapshot.sheets.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let sheet = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "2026-journal.md" })
        model.selectedSheet = sheet.path
        model.setCurrentNoteAsJournal(true)
        model.prepareSplit(sheet)
        XCTAssertTrue(model.splitPreviewMakesDailyJournal)

        model.confirmSplit()
        for _ in 0..<200 where model.journalNote?.isDaily != true { try await Task.sleep(for: .milliseconds(10)) }

        XCTAssertTrue(model.journalNote?.isDaily == true)
        XCTAssertNil(model.journalPath)
        XCTAssertEqual(model.journalNote?.daily?.days.count, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(".trash/2026-journal.md").path))
    }

    /// A dated note that is not the journal splits by day beside itself; the designated journal,
    /// its folder and its existing day notes are untouched.
    func testSplittingAnotherDatedNoteLeavesTheJournalAlone() async throws {
        try requireCoordinatedLibrary()
        let (root, _) = try library()
        let journalText = "## 10.1.26\nMine.\n## 10.2.26\nAlso mine.\n"
        let otherText = "# Meetings\n## 10.1.26\nStandup.\n## 10.2.26\nReview.\n"
        try Data(journalText.utf8).write(to: root.appendingPathComponent("journal.md"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Work"), withIntermediateDirectories: true)
        try Data(otherText.utf8).write(to: root.appendingPathComponent("Work/meetings.md"))
        let model = AppModel(lock: AppLock(enabled: false),
                             journalURL: { _ in root.appendingPathComponent("support/journal.json") },
                             sharedSettingsURL: { _ in root.appendingPathComponent(".ecpad/settings.json") },
                             claudeNotesURL: { _ in root.appendingPathComponent("support/claude.json") },
                             sharedClaudeNotesURL: { _ in root.appendingPathComponent(".ecpad/claude.json") })
        defer { model.libraryAI.cancel() }
        await model.openLibrary(root, persist: false)
        for _ in 0..<200 where model.snapshot.sheets.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        model.selectedSheet = "journal.md"
        model.setCurrentNoteAsJournal(true)
        let other = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "Work/meetings.md" })
        model.prepareSplit(other)
        XCTAssertEqual(model.noteSplitPreview?.plan?.entries.map(\.title), ["2026-10-01", "2026-10-02"])
        XCTAssertFalse(model.splitPreviewMakesDailyJournal)

        model.confirmSplit()
        let first = root.appendingPathComponent("Work/2026-10-01.md")
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: first.path) { try await Task.sleep(for: .milliseconds(10)) }

        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "## 10.1.26\nStandup.\n")
        XCTAssertEqual(model.journalPath, "journal.md")
        XCTAssertFalse(model.journalNote?.isDaily == true)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("journal.md"), encoding: .utf8), journalText)
    }

    /// The "Split into notes" banner keeps its count while he types in a qualifying note, through
    /// keystrokes and pauses (2026-11-14: the count was cleared on every keystroke and came back
    /// 500 ms after each pause, so the banner blinked and the text under it jumped); opening
    /// another note clears it.
    func testTypingInAQualifyingNoteNeverHidesTheSplitBanner() async throws {
        try requireCoordinatedLibrary()
        let (root, _) = try library()
        let prose = Array(repeating: "word", count: 520).joined(separator: " ")
        try Data("Oct 1, 2026\n\(prose)\nOct 2, 2026\n\(prose)\nOct 3, 2026\n\(prose)\n".utf8)
            .write(to: root.appendingPathComponent("days.md"))
        try Data("A short note.\n".utf8).write(to: root.appendingPathComponent("short.md"))
        let model = AppModel(lock: AppLock(enabled: false),
                             journalURL: { _ in root.appendingPathComponent("support/journal.json") },
                             sharedSettingsURL: { _ in root.appendingPathComponent(".ecpad/settings.json") },
                             claudeNotesURL: { _ in root.appendingPathComponent("support/claude.json") },
                             sharedClaudeNotesURL: { _ in root.appendingPathComponent(".ecpad/claude.json") },
                             splitSuggestionsURL: { _ in root.appendingPathComponent("support/split.json") })
        defer { model.libraryAI.cancel() }
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        window.contentView = scroll
        defer { window.close() }
        await model.openLibrary(root, persist: false)
        for _ in 0..<200 where model.snapshot.sheets.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        model.selectedSheet = "days.md"
        for _ in 0..<300 where model.splitSuggestionEntryCount == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.splitSuggestionEntryCount, 3)

        let tv = try XCTUnwrap(model.editor.textView)
        let end = (model.editor.text as NSString).length
        for (i, key) in Array("more words here, and more").enumerated() {
            tv.insertText(String(key), replacementRange: NSRange(location: end + i, length: 0))
            XCTAssertEqual(model.splitSuggestionEntryCount, 3, "right after key \(i)")
            // Quick keys, and every fourth a pause longer than the suggestion's 500 ms wait.
            try await Task.sleep(for: .milliseconds(i % 4 == 3 ? 700 : 20))
            XCTAssertEqual(model.splitSuggestionEntryCount, 3, "after key \(i)")
        }

        model.selectedSheet = "short.md"
        XCTAssertNil(model.splitSuggestionEntryCount, "another note never shows this one's banner")
    }
}
