import AppKit
import XCTest

/// Therapy sessions leave the journal (Eddie, 2026-10-25): linked sections of day notes and of
/// the collection notes become meeting notes under Granola/Therapy (unless the folder sync has
/// one), join the Granola ledger and the Therapy project; the journal keeps its writing, empty
/// entries and the collections go to the Trash, connections close. Temp libraries only.
@MainActor
final class TherapySeparationTests: XCTestCase {
    private let link = "[Open in Granola](https://notes.granola.ai/d/"

    func testSessionsAreFoundInDayNotesAndCollections() {
        let day = "# 02.16.26\n\nMy own words.\n\n## Therapy\n\n\(link)s1)\n\n**Summary (Claude)**\n\nKey points.\n\n## Later thought\n\nMine too.\n\n### Block\n\(link)s2)\nMore.\n"
        let found = TherapySeparation.sessions(inDayNote: day, day: "2026-02-16")
        XCTAssertEqual(found.map(\.id), ["s1", "s2"], "sections at any level below the title")
        XCTAssertEqual(found[0].title, "Therapy")
        XCTAssertEqual(found[0].body, "**Summary (Claude)**\n\nKey points.")
        XCTAssertEqual(found[1].body, "More.")
        XCTAssertEqual(TherapySeparation.removing(found, from: day), "# 02.16.26\n\nMy own words.\n\n## Later thought\n\nMine too.\n")
        let only = "# 02.16.26\n\n## Therapy\n\n\(link)s1)\n\nText.\n"
        XCTAssertTrue(TherapySeparation.isEmptyEntry(TherapySeparation.removing(TherapySeparation.sessions(inDayNote: only, day: "2026-02-16"), from: only)))
        // The collection's text bounds the section: writing after the import, under the same heading, stays.
        let tail = "# 09.14.26\n\n## Therapy\n\n\(link)s3)\n\nSynced already.\n\nAnd my own line after it.\n"
        let tailSessions = TherapySeparation.sessions(inDayNote: tail, day: "2026-09-14")
        XCTAssertEqual(TherapySeparation.removing(tailSessions, from: tail, canonical: ["s3": "Synced already."]), "# 09.14.26\n\nAnd my own line after it.\n")
        XCTAssertEqual(TherapySeparation.removing(tailSessions, from: tail, canonical: ["s3": "Different text."]), "# 09.14.26\n", "unmatched: the whole section goes")
        XCTAssertEqual(TherapySeparation.removing(tailSessions, from: tail), "# 09.14.26\n")
        XCTAssertFalse(TherapySeparation.isEmptyEntry("# 02.16.26\n\nA line.\n"))
        XCTAssertFalse(TherapySeparation.isEmptyEntry("# Trip notes\n"), "a real title is writing")
        let collection = "# Therapy Notes\n\n## 2025-09-29\n\n### Session\n\n\(link)s3)\n\nBody A.\n\n## 2026-01-05\n\n### Session two\n\(link)s4)\nBody B.\n\n### Untitled\n\nNo link here.\n"
        let legacy = TherapySeparation.sessions(inCollection: collection)
        XCTAssertEqual(legacy.map { ($0.id, $0.day) }.map { "\($0.0)@\($0.1)" }, ["s3@2025-09-29", "s4@2026-01-05"])
        XCTAssertEqual(TherapySeparation.path(for: legacy[0]), "Granola/Therapy/2025-09-29-session.md")
        XCTAssertEqual(TherapySeparation.meetingNote(legacy[1]), "# Session two\n\nJan 5, 2026\n[Open in Granola](https://notes.granola.ai/d/s4)\n\nBody B.\n")
        XCTAssertTrue(TherapySeparation.sessions(inDayNote: "# 02.16.26\n\n## Notes\n\nA paragraph.\n\nAnother.\n\nThird.\n\n\(link)s9)\n", day: "2026-02-16").isEmpty, "a link far below the heading is not a session")
    }

    func testTherapyLeavesTheJournal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-therapy-sep-\(UUID().uuidString)")
        let support = root.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = [
            "Inbox/2026-02-16.md": "# 02.16.26\n\nI wrote this myself.\n\n## Therapy\n\n\(link)s1)\n\n**Summary (Claude)**\n\nKey points.\n",
            "Inbox/2026-03-09.md": "# 03.09.26\n\n### Block\n\n\(link)s2)\n\nOnly the session.\n",
            "Inbox/2026-06-21.md": "# 06.21.26\n\n## Session\n\n\(link)s5)\n\nUnknown to the ledgers, but the Therapy project lists this note.\n",
            "Inbox/2026-09-14.md": "# 09.14.26\n\n## Therapy\n\n\(link)s3)\n\nSynced already.\n\nAnd my own line after it.\n",
            "Inbox/2026-10-20.md": "# 10.20.26\n\n## Standup\n\n\(link)w1)\n\nNot therapy.\n",
            "Inbox/therapy-transcripts.md": "# Therapy Notes\n\n## 2025-09-29\n\n### Session\n\n\(link)s0)\n\nThe oldest one.\n\n## 2026-02-16\n\n### Therapy\n\n\(link)s1)\n\n**Summary (Claude)**\n\nKey points, longer here with more.\n\n## 2026-09-14\n\n### Therapy\n\n\(link)s3)\n\nSynced already.\n",
            "Granola/Therapy/2026-09-14-therapy.md": "# Therapy\n\nSunday, September 14, 2026\n\(link)s3)\n\n## Summary\n\nSynced already.\n",
        ]
        for (path, text) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try ProjectPageTests.writeProject(root, name: "Therapy", entries: [("Inbox/2026-02-16.md", .notes), ("Inbox/2026-03-09.md", .notes), ("Inbox/2026-06-21.md", .notes), ("Inbox/therapy-transcripts.md", .notes)])
        try ProjectPageTests.writeProject(root, name: "2026 Journal", entries: [("Inbox/2026-02-16.md", .notes), ("Inbox/2026-03-09.md", .notes), ("Inbox/2026-09-14.md", .notes)])
        // The Granola ledger knows the synced note under Granola's note id (not the link's id s3);
        // the therapy connection's ledger knows s0, s1, s2, s3.
        var ledger = GranolaLedger()
        ledger.entries["note-id-3"] = .init(path: "Granola/Therapy/2026-09-14-therapy.md", hash: "h", title: "Therapy", date: Date())
        try ledger.save(to: support.appendingPathComponent("granola-ledger.json"))
        let connections = try NoteConnections(url: support.appendingPathComponent("c.json"))
        let record = try connections.connect(path: "Inbox/therapy-transcripts.md", folderID: "fol-therapy")
        try connections.setStyle(.summary, path: record.path)
        try Data(#"{"created":true,"imported":["s0","s1","s2","s3"]}"#.utf8).write(to: connections.ledgerURL(for: record))

        let granola = GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("granola-ledger.json"))
        let savedTherapyFolder = granola.therapyFolderID
        granola.therapyFolderID = "fol-therapy"
        defer { granola.therapyFolderID = savedTherapyFolder }
        let model = AppModel(lock: AppLock(enabled: false), granola: granola, connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        await model.openLibrary(root, persist: false)
        for _ in 0..<200 where model.snapshot.sheets.count < files.count || model.projects.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.snapshot.sheets.count, files.count)
        try model.journalNote?.makeDaily(folder: "Inbox", dateStyle: .dotShortYearPadded, days: [:])
        XCTAssertTrue(granola.isTherapy(record))

        func disk(_ path: String) throws -> String? {
            let url = root.appendingPathComponent(path)
            return FileManager.default.fileExists(atPath: url.path) ? try String(contentsOf: url, encoding: .utf8) : nil
        }
        let report = model.separateTherapyFromJournal()
        XCTAssertEqual(report, AppModel.TherapySeparationReport(sessions: 5, notesWritten: 4, entriesTrimmed: 2, notesTrashed: 3, connectionsClosed: 1))
        XCTAssertEqual(try disk("Granola/Therapy/2026-06-21-session.md"), "# Session\n\nJun 21, 2026\n\(link)s5)\n\nUnknown to the ledgers, but the Therapy project lists this note.\n")
        // Meeting notes: the fullest text of each session, in the folder sync's shape; s3 kept as is.
        XCTAssertEqual(try disk("Granola/Therapy/2025-09-29-session.md"), "# Session\n\nSep 29, 2025\n\(link)s0)\n\nThe oldest one.\n")
        XCTAssertEqual(try disk("Granola/Therapy/2026-02-16-therapy.md"), "# Therapy\n\nFeb 16, 2026\n\(link)s1)\n\n**Summary (Claude)**\n\nKey points, longer here with more.\n")
        XCTAssertEqual(try disk("Granola/Therapy/2026-03-09-block.md"), "# Block\n\nMar 9, 2026\n\(link)s2)\n\nOnly the session.\n")
        XCTAssertEqual(try disk("Granola/Therapy/2026-09-14-therapy.md"), files["Granola/Therapy/2026-09-14-therapy.md"])
        // The journal keeps its writing; the non-therapy meeting stays.
        XCTAssertEqual(try disk("Inbox/2026-02-16.md"), "# 02.16.26\n\nI wrote this myself.\n")
        XCTAssertEqual(try disk("Inbox/2026-09-14.md"), "# 09.14.26\n\nAnd my own line after it.\n")
        XCTAssertEqual(try disk("Inbox/2026-10-20.md"), files["Inbox/2026-10-20.md"])
        for _ in 0..<200 where try disk("Inbox/2026-03-09.md") != nil || disk("Inbox/therapy-transcripts.md") != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(try disk("Inbox/2026-03-09.md"), "an entry that was only its session is trashed")
        XCTAssertNil(try disk("Inbox/therapy-transcripts.md"), "the collection is trashed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(".trash").path))
        // Ledger, projects and connection.
        XCTAssertEqual(Set(granola.ledger.entries.keys), ["s0", "s1", "s2", "note-id-3", "s5"], "the synced note is matched by day and title, never duplicated")
        XCTAssertNil(try disk("Granola/Therapy/2026-09-14-therapy-2.md"))
        XCTAssertEqual(granola.ledger.entries["s1"]?.edited, true)
        XCTAssertEqual(granola.ledger.entries["s1"]?.webURL, "https://notes.granola.ai/d/s1")
        let therapy = try XCTUnwrap(try disk("Projects/Therapy/project.md"))
        for target in ["Granola/Therapy/2025-09-29-session.md", "Granola/Therapy/2026-02-16-therapy.md", "Granola/Therapy/2026-03-09-block.md", "Granola/Therapy/2026-09-14-therapy.md"] {
            XCTAssertTrue(therapy.contains(target), target)
        }
        XCTAssertFalse(therapy.contains("Inbox/2026-02-16.md"))
        XCTAssertFalse(therapy.contains("Inbox/2026-03-09.md"))
        XCTAssertFalse(therapy.contains("therapy-transcripts.md"))
        let journal = try XCTUnwrap(try disk("Projects/2026 Journal/project.md"))
        XCTAssertTrue(journal.contains("Inbox/2026-02-16.md"))
        XCTAssertTrue(journal.contains("Inbox/2026-09-14.md"))
        XCTAssertFalse(journal.contains("Inbox/2026-03-09.md"))
        // The connection is closed (and the trashed note's record follows it into the Trash).
        XCTAssertTrue(try NoteConnections(url: support.appendingPathComponent("c.json")).records.allSatisfy { $0.archived == true || $0.folderID.isEmpty || $0.path.hasPrefix(".trash/") && $0.folderID.isEmpty },
                      "no therapy folder connection stays open")
        XCTAssertFalse(try NoteConnections(url: support.appendingPathComponent("c.json")).records.contains { $0.folderID == "fol-therapy" && $0.archived != true })

        // A second pass changes nothing.
        for _ in 0..<50 where model.snapshot.sheets.contains(where: { $0.path == "Inbox/2026-03-09.md" }) { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.separateTherapyFromJournal(), AppModel.TherapySeparationReport())
        XCTAssertEqual(model.journalDominantTitleStyle(), .dotShortYearPadded)
    }

    /// Opening a library with a daily journal runs the maintenance once the open completes
    /// (the first scan happens while the library still counts as opening).
    func testMaintenanceRunsWhenTheLibraryOpens() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-therapy-open-\(UUID().uuidString)")
        let support = root.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = [
            "Inbox/2026-02-16.md": "# 2026-02-16\n\nMine.\n\n## Therapy\n\n\(link)s1)\n\nKey points.\n",
            "Inbox/2026-03-09.md": "# 03.09.26\n\nAlso mine.\n",
            "Inbox/2026-04-12.md": "# 04.12.26\n\nAnd this.\n",
        ]
        for (path, text) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".ecpad"), withIntermediateDirectories: true)
        let journal = try JournalNote(url: support.appendingPathComponent("j.json"), sharedURL: root.appendingPathComponent(".ecpad/settings.json"))
        try journal.makeDaily(folder: "Inbox", dateStyle: .dotShortYear, days: [:])
        try Data(#"{"created":true,"imported":["s1"]}"#.utf8).write(to: TherapyNotesCollection.ledgerURL(for: root))
        let granola = GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("granola-ledger.json"))
        let model = AppModel(lock: AppLock(enabled: false), granola: granola, connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        await model.openLibrary(root, persist: false)
        func disk(_ path: String) throws -> String? {
            let url = root.appendingPathComponent(path)
            return FileManager.default.fileExists(atPath: url.path) ? try String(contentsOf: url, encoding: .utf8) : nil
        }
        for _ in 0..<200 where try disk("Granola/Therapy/2026-02-16-therapy.md") == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(try disk("Granola/Therapy/2026-02-16-therapy.md"), "# Therapy\n\nFeb 16, 2026\n\(link)s1)\n\nKey points.\n")
        XCTAssertEqual(try disk("Inbox/2026-02-16.md"), "# 02.16.26\n\nMine.\n", "retitled in the dominant style, session gone")
        XCTAssertEqual(model.journalNote?.dailyDateStyle, .dotShortYearPadded)
    }


    /// A duplicate an earlier pass wrote beside the sync's note goes to the Trash, and its
    /// project rows and ledger entry move to the sync's note.
    func testDuplicateFromAnEarlierPassIsRepaired() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-therapy-dup-\(UUID().uuidString)")
        let support = root.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = [
            "Inbox/2026-09-14.md": "# 09.14.26\n\nMine.\n",
            "Granola/Therapy/2026-09-14-therapy.md": "# Therapy\n\nSunday\n\(link)s3)\n\n## Summary\n\nSynced.\n",
            "Granola/Therapy/2026-09-14-therapy-2.md": "# Therapy\n\nSep 14, 2026\n\(link)s3)\n\nSynced.\n",
        ]
        for (path, text) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try ProjectPageTests.writeProject(root, name: "Therapy", entries: [("Granola/Therapy/2026-09-14-therapy-2.md", .meetings)])
        var ledger = GranolaLedger()
        ledger.entries["note-id-3"] = .init(path: "Granola/Therapy/2026-09-14-therapy.md", hash: "h", title: "Therapy", date: Date())
        ledger.entries["s3"] = .init(path: "Granola/Therapy/2026-09-14-therapy-2.md", hash: "h2", title: "Therapy", date: Date(), edited: true, importStyle: .summary, webURL: "https://notes.granola.ai/d/s3")
        try ledger.save(to: support.appendingPathComponent("granola-ledger.json"))
        let granola = GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("granola-ledger.json"))
        let model = AppModel(lock: AppLock(enabled: false), granola: granola, connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        await model.openLibrary(root, persist: false)
        for _ in 0..<200 where model.snapshot.sheets.count < files.count || model.projects.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        try model.journalNote?.makeDaily(folder: "Inbox", dateStyle: .dotShortYearPadded, days: [:])
        _ = model.separateTherapyFromJournal()
        func disk(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) }
        for _ in 0..<200 where disk("Granola/Therapy/2026-09-14-therapy-2.md") { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(disk("Granola/Therapy/2026-09-14-therapy-2.md"), "the duplicate is trashed")
        XCTAssertTrue(disk("Granola/Therapy/2026-09-14-therapy.md"))
        let project = try String(contentsOf: root.appendingPathComponent("Projects/Therapy/project.md"), encoding: .utf8)
        XCTAssertTrue(project.contains("Granola/Therapy/2026-09-14-therapy.md"))
        XCTAssertFalse(project.contains("therapy-2.md"))
        XCTAssertEqual(Set(granola.ledger.entries.keys), ["note-id-3"])
    }

}
