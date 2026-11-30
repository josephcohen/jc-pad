import AppKit
import XCTest

/// An Undo holds on every device (2026-11-13): what Claude's filing is done with (the settled list,
/// the old “Not now” dismissals) lives in the library, `.ecpad/claude-filing.json`, read on every
/// scan and just before a note is asked about or filed, written read-modify-write; conflict copies
/// merge as a union; the per-device file is migrated once. Temp libraries only; a fake Claude.
@MainActor
final class SharedFilingTests: XCTestCase {
    private var root: URL!
    private var windows: [NSWindow] = []

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-filing-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        windows.forEach { $0.close() }
        windows = []
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private var library: URL { root.appendingPathComponent("library") }
    private var shared: URL { FilingRecord.url(for: library) }
    private let deal = "Projects/Deal"

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    private func record(_ url: URL? = nil) throws -> FilingRecord {
        try JSONDecoder().decode(FilingRecord.self, from: Data(contentsOf: url ?? shared))
    }

    // MARK: The record

    func testTheRecordIsASmallSortedFileAndFollowsMoves() throws {
        var record = FilingRecord(settled: ["b.md", "a.md", "Journal.md#2026-10-16"],
                                  dismissed: [.init(path: "b.md", project: "Projects/Launch"), .init(path: "a.md", project: "Projects/Deal")],
                                  ownerMoved: ["m.md"])
        XCTAssertEqual(String(decoding: try record.data(), as: UTF8.self),
                       #"{"dismissed":[{"path":"a.md","project":"Projects\/Deal"},{"path":"b.md","project":"Projects\/Launch"}],"ownerMoved":["m.md"],"settled":["Journal.md#2026-10-16","a.md","b.md"]}"#)
        XCTAssertEqual(try JSONDecoder().decode(FilingRecord.self, from: record.data()), record)
        XCTAssertEqual(try JSONDecoder().decode(FilingRecord.self, from: Data("{}".utf8)), FilingRecord(), "an empty file reads")
        XCTAssertEqual(try JSONDecoder().decode(FilingRecord.self, from: Data(#"{"dismissed":[],"settled":["x.md"]}"#.utf8)),
                       FilingRecord(settled: ["x.md"]), "a file from before ownerMoved reads")
        var moved = FilingRecord(ownerMoved: ["m.md", "Work/n.md"])
        moved.merge(FilingRecord(ownerMoved: ["o.md"]))
        moved.remap(from: "m.md", to: "Archive/m.md", descendants: false)
        moved.remap(from: "Work", to: ".trash/Work", descendants: true)
        moved.clearTrash()
        XCTAssertEqual(moved.ownerMoved, ["Archive/m.md", "o.md"], "a union; follows moves; Empty Trash drops trashed ones")

        record.remap(from: "a.md", to: "Work/a.md", descendants: false)
        record.remap(from: "Projects/Launch", to: "Projects/Big Launch", descendants: true)
        XCTAssertEqual(record.settled, ["b.md", "Work/a.md", "Journal.md#2026-10-16"])
        XCTAssertEqual(record.dismissed, [.init(path: "b.md", project: "Projects/Big Launch"), .init(path: "Work/a.md", project: "Projects/Deal")])
        record.remap(from: "Work", to: "Office", descendants: true)
        XCTAssertTrue(record.settled.contains("Office/a.md"), "a folder renamed: its notes follow")
        record.remap(from: "b.md", to: ".trash/b.md", descendants: false)
        record.clearTrash()
        XCTAssertEqual(record.settled, ["Office/a.md", "Journal.md#2026-10-16"], "Empty Trash drops trashed ones")
        record.migrateJournal(path: "Journal.md", days: ["2026-10-16": "Journal/2026-10-16.md"])
        XCTAssertEqual(record.settled, ["Office/a.md", "Journal/2026-10-16.md"], "a passage becomes its day note")
    }

    func testReadingToleratesAbsentDownloadingAndConflictsMergedAsAUnion() throws {
        XCTAssertEqual(FilingRecord.read(shared, conflicts: { _ in [] }), .missing, "no file yet")
        try FileManager.default.createDirectory(at: shared.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FilingRecord(settled: ["a.md"]).data().write(to: shared)
        var asked: [URL] = []
        XCTAssertEqual(FilingRecord.read(shared, isDataless: { $0 == self.shared }, requestDownload: { asked.append($0) },
                                         conflicts: { _ in [] }), .downloading, "not yet downloaded")
        XCTAssertEqual(asked, [shared], "and asked for")

        // An iCloud copy beside it and a conflict version: everything any of them holds, kept.
        let copy = shared.deletingLastPathComponent().appendingPathComponent("claude-filing 2.json")
        try FilingRecord(settled: ["b.md"], dismissed: [.init(path: "d.md", project: deal)]).data().write(to: copy)
        let waiting = shared.deletingLastPathComponent().appendingPathComponent("claude-filing 3.json")
        try FilingRecord(settled: ["w.md"]).data().write(to: waiting)
        var resolved = 0
        let version = FilingRecord.Conflict(data: try FilingRecord(settled: ["c.md"]).data()) { resolved += 1 }
        let read = FilingRecord.read(shared, isDataless: { $0 == waiting }, requestDownload: { _ in }, conflicts: { _ in [version] })
        let union = FilingRecord(settled: ["a.md", "b.md", "c.md"], dismissed: [.init(path: "d.md", project: deal)])
        XCTAssertEqual(read, .available(union))
        XCTAssertEqual(try record(), union, "the union is written back")
        XCTAssertEqual(resolved, 1, "the conflict version is marked handled")
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path), "the merged copy is gone")
        XCTAssertTrue(FileManager.default.fileExists(atPath: waiting.path), "a copy still downloading waits for the next scan")
        XCTAssertEqual(FilingRecord.read(shared, isDataless: { _ in false }, requestDownload: { _ in }, conflicts: { _ in [] }),
                       .available(FilingRecord(settled: ["a.md", "b.md", "c.md", "w.md"], dismissed: [.init(path: "d.md", project: deal)])))
        // A copy that does not decode loses nothing that does.
        try Data("not json".utf8).write(to: copy)
        XCTAssertEqual(FilingRecord.read(shared, conflicts: { _ in [] }),
                       .available(FilingRecord(settled: ["a.md", "b.md", "c.md", "w.md"], dismissed: [.init(path: "d.md", project: deal)])))
    }

    // MARK: The controller

    private func legacyFolder(_ name: String, settled: [String], dismissed: [FilingRecord.Dismissal] = [],
                              answers: [String: ProjectSuggestionState.Entry] = [:]) throws -> (folder: URL, file: URL, bytes: Data) {
        let folder = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        struct Old: Encodable {
            var notes: [String: ProjectSuggestionState.Entry]
            var dismissed: [FilingRecord.Dismissal]
            var autoFileSince: Date
            var settled: [String]
        }
        let file = folder.appendingPathComponent(ProjectSuggestionState.legacyFileName)
        let bytes = try JSONEncoder().encode(Old(notes: answers, dismissed: dismissed, autoFileSince: Date(), settled: settled))
        try bytes.write(to: file)
        return (folder, file, bytes)
    }

    func testThePerDeviceFileIsMigratedOnceAndThenNeverWritten() throws {
        let answer = ProjectSuggestionState.Entry(revision: "r", projects: [deal])
        let old = try legacyFolder("mac", settled: ["undone.md"], dismissed: [.init(path: "notnow.md", project: deal)],
                                   answers: ["asked.md": answer])
        let controller = ProjectSuggestionController()
        controller.load(directory: old.folder, shared: shared)
        XCTAssertFalse(controller.filingReady, "nothing is filed before the library's record is read")
        XCTAssertTrue(controller.isSettled("undone.md"), "honoured at once")
        XCTAssertTrue(controller.isDismissed(path: "notnow.md", project: deal))
        XCTAssertEqual(controller.state.notes["asked.md"], answer, "the answers come along")
        XCTAssertFalse(FileManager.default.fileExists(atPath: shared.path), "not written before the first read")

        controller.refreshFiling(.missing)
        XCTAssertTrue(controller.filingReady)
        XCTAssertEqual(try record(), FilingRecord(settled: ["undone.md"], dismissed: [.init(path: "notnow.md", project: deal)]))
        let answers = old.folder.appendingPathComponent(ProjectSuggestionState.fileName)
        XCTAssertEqual(ProjectSuggestionState.load(answers).notes["asked.md"], answer, "answers now in their own file")

        controller.settle("filed.md")
        controller.remap(from: "filed.md", to: "Work/filed.md", descendants: false)
        XCTAssertEqual(try record().settled, ["undone.md", "Work/filed.md"])
        XCTAssertEqual(try Data(contentsOf: old.file), old.bytes, "the per-device file is never written again")

        // The next launch reads the library's record, not the old file again.
        try FilingRecord(settled: ["other-device.md"]).data().write(to: shared)
        let again = ProjectSuggestionController()
        again.load(directory: old.folder, shared: shared)
        XCTAssertFalse(again.isSettled("undone.md"), "migrated once: the old list is not read again")
        again.refreshFiling(FilingRecord.read(shared, conflicts: { _ in [] }))
        XCTAssertEqual(again.filing.settled, ["other-device.md"], "what the library holds now")
        XCTAssertEqual(again.state.notes["asked.md"], answer)
    }

    func testAChangeWhileTheRecordDownloadsIsWrittenWhenItLands() throws {
        let controller = ProjectSuggestionController()
        var downloading = true
        controller.readShared = { url in downloading ? .downloading : FilingRecord.read(url, conflicts: { _ in [] }) }
        controller.load(directory: root.appendingPathComponent("phone"), shared: shared)
        controller.refreshFiling(.downloading)
        XCTAssertFalse(controller.filingReady)
        controller.settle("undone-here.md")
        XCTAssertTrue(controller.isSettled("undone-here.md"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: shared.path))

        // It lands with what the other device wrote: both kept.
        try FileManager.default.createDirectory(at: shared.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FilingRecord(settled: ["undone-there.md"]).data().write(to: shared)
        downloading = false
        controller.refreshFiling(FilingRecord.read(shared, conflicts: { _ in [] }))
        XCTAssertEqual(try record().settled, ["undone-here.md", "undone-there.md"])
        XCTAssertEqual(controller.filing.settled, ["undone-here.md", "undone-there.md"])

        // Ready, then downloading again (a new version on its way): held, then written on top of it.
        downloading = true
        controller.settle("later.md")
        XCTAssertEqual(try record().settled, ["undone-here.md", "undone-there.md"])
        downloading = false
        controller.refreshFilingNow()
        XCTAssertEqual(try record().settled, ["later.md", "undone-here.md", "undone-there.md"])
    }

    func testTwoDevicesNeverWriteOverEachOther() throws {
        let mac = ProjectSuggestionController(), phone = ProjectSuggestionController()
        mac.load(directory: root.appendingPathComponent("mac"), shared: shared)
        phone.load(directory: root.appendingPathComponent("phone"), shared: shared)
        mac.refreshFiling(.missing)
        phone.refreshFiling(.missing)
        mac.settle("a.md")
        phone.settle("b.md")
        XCTAssertEqual(try record().settled, ["a.md", "b.md"], "each change is read-modify-written")
        XCTAssertFalse(mac.isSettled("b.md"), "until it reads again")
        mac.refreshFilingNow()
        XCTAssertTrue(mac.isSettled("b.md"))
    }

    // MARK: Two models on one library

    private func makeModel(_ fake: AutoFileTests.FakeClaude, device: String) async throws -> AppModel {
        if !FileManager.default.fileExists(atPath: library.appendingPathComponent(deal).path) {
            try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
            try Data("# Old note\n\nThe buyer, from last year.".utf8).write(to: library.appendingPathComponent("old.md"))
            try FileManager.default.createDirectory(at: library.appendingPathComponent("Work"), withIntermediateDirectories: true)
            try Data("# Kickoff\n\nFirst call.".utf8).write(to: library.appendingPathComponent("Work/kickoff.md"))
            try ProjectPageTests.writeProject(library, name: "Deal", entries: [("Work/kickoff.md", .notes)], description: "Selling the company.")
        }
        let support = root.appendingPathComponent(device)
        let suite = "ec-filing-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let ai = LibraryAIController(requestProvider: { role in role == .reading ? fake.request : nil },
                                     location: { _ in support.appendingPathComponent("index.json") }, defaults: defaults)
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") }, libraryAI: ai,
                             pinsURL: { _ in support.appendingPathComponent("p.json") },
                             journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") },
                             projectSuggestions: ProjectSuggestionController(delay: .milliseconds(30)))
        addTeardownBlock { @MainActor in ai.cancel(); model.projectSuggestions.cancel() }
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        windows.append(window)
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count >= 2 && model.projects.count == 1 && model.projectSuggestions.filingReady }
        ai.setEnabled(true)
        return model
    }

    private func edit(_ model: AppModel, _ path: String, _ text: String) async throws {
        model.selectedSheet = path
        try await until { model.openSheet?.path == path }
        let end = (model.editor.text as NSString).length
        model.editor.replace(NSRange(location: end, length: 0), with: text, selecting: NSRange(location: end + (text as NSString).length, length: 0))
        model.flushSave()
        await model.projectSuggestions.finishPending()
    }

    func testAnUndoOnOneDeviceHoldsOnTheOther() async throws {
        let macClaude = AutoFileTests.FakeClaude(), phoneClaude = AutoFileTests.FakeClaude()
        let mac = try await makeModel(macClaude, device: "mac")
        let phone = try await makeModel(phoneClaude, device: "phone")

        // Filed on the Mac, undone there.
        try await edit(mac, "old.md", " More.")
        XCTAssertTrue(mac.isInProject("old.md", deal))
        mac.undoAutoFile(try XCTUnwrap(mac.autoFileNotice(for: "old.md")?.notice))
        XCTAssertTrue(try record().settled.contains("old.md"), "the Undo is in the library")

        // The phone, open all along (its own read was before the Undo): edited there, the note is
        // read as settled just before asking, and is not asked about or filed.
        try await edit(phone, "old.md", " From the phone.")
        XCTAssertTrue(phoneClaude.inputs.isEmpty, "settled on the other device: not asked")
        XCTAssertFalse(phone.isInProject("old.md", deal))

        // Settled on the Mac while the phone's question was already on its way: not filed either.
        let other = library.appendingPathComponent("other.md")
        try Data("# Other\n\nThe buyer again.".utf8).write(to: other)
        await phone.refresh()
        phone.selectedSheet = "other.md"
        try await until { phone.openSheet?.path == "other.md" }
        let end = (phone.editor.text as NSString).length
        phone.editor.replace(NSRange(location: end, length: 0), with: " Edited.", selecting: NSRange(location: end + 8, length: 0))
        phone.flushSave()
        mac.projectSuggestions.settle("other.md")
        await phone.projectSuggestions.finishPending()
        XCTAssertFalse(phone.isInProject("other.md", deal), "the Mac's settled entry is read before filing")
        XCTAssertTrue(phoneClaude.inputs.isEmpty)
    }

    func testSettledPathsFollowAMoveAndAMigratedListHolds() async throws {
        let fake = AutoFileTests.FakeClaude()
        _ = try legacyFolder("mac", settled: ["old.md"])
        let mac = try await makeModel(fake, device: "mac")
        XCTAssertEqual(try record().settled, ["old.md"], "the per-device list is in the library after the first scan")
        try await edit(mac, "old.md", " More.")
        XCTAssertTrue(fake.inputs.isEmpty, "settled before: never asked")
        let sheet = try XCTUnwrap(mac.snapshot.sheets.first { $0.path == "old.md" })
        mac.move(sheet, to: "Work")
        try await until { mac.snapshot.sheets.contains { $0.path == "Work/old.md" } }
        XCTAssertEqual(try record().settled, ["Work/old.md"], "the settled path follows the move")
    }
}
