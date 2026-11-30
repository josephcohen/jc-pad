import AppKit
import XCTest

/// The Mac's background jobs keep running and on schedule while the App Lock is engaged; the
/// lock still hides everything; a note changed behind the lock shows on unlock with the writer's
/// edits kept. Synthetic notes in a temporary library only.
@MainActor
final class BackgroundWhileLockedTests: XCTestCase {
    private var root: URL!
    private var support: URL { root.appendingPathComponent("support") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-locked-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// Locked at launch; `unlock()` succeeds without a system prompt; away for 0 s re-locks.
    private func testLock() -> AppLock {
        AppLock(enabled: true, relockAfter: 0, authenticate: { _ in true })
    }

    private func model(lock: AppLock, granola: GranolaController? = nil, ai: LibraryAIController? = nil,
                       dating: DatingExportController? = nil, activities: PersonalOSActivitiesController? = nil) -> AppModel {
        AppModel(lock: lock, granola: granola ?? GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("granola.json")),
                 connectionURL: { _ in self.support.appendingPathComponent("connections.json") },
                 libraryAI: ai ?? LibraryAIController(requestProvider: { nil }, location: { _ in self.support.appendingPathComponent("index.json") }),
                 datingExport: dating ?? DatingExportController(location: { _ in self.support.appendingPathComponent("dating.json") },
                                                                readToken: { _ in nil }, saveToken: { _, _ in false }),
                 personalOSActivities: activities ?? PersonalOSActivitiesController(location: { _ in self.support.appendingPathComponent("activities.json") },
                                                                                     readToken: { nil }),
                 pinsURL: { _ in self.support.appendingPathComponent("pins.json") },
                 journalURL: { _ in self.support.appendingPathComponent("journal.json") })
    }

    private func waitForSheets(_ model: AppModel, _ count: Int) async throws {
        for _ in 0..<200 where model.snapshot.sheets.count < count { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.snapshot.sheets.count, count)
    }

    private func unlock(_ model: AppModel) async throws {
        model.lock.unlock()
        for _ in 0..<200 where model.lock.isLocked { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(model.lock.isLocked)
    }

    /// As the app does: resign active (saves), then become active after `relockAfter` (0 here).
    private func relock(_ model: AppModel) {
        model.appWentAway()
        model.appCameBack()
        XCTAssertTrue(model.lock.isLocked)
    }

    func testBackgroundJobsRunAndKeepTheirScheduleWhileLocked() async throws {
        try Data("# Meeting notes\n\nSynthetic fixture.\n".utf8).write(to: root.appendingPathComponent("meetings.md"))
        try Data("# Other\n\nSynthetic fixture.\n".utf8).write(to: root.appendingPathComponent("other.md"))
        _ = try NoteConnections(url: support.appendingPathComponent("connections.json")).connect(path: "meetings.md", folderID: "folder-1")
        var granolaRuns = 0
        let granola = GranolaController(clientProvider: { granolaRuns += 1; return nil },
                                        ledgerURL: support.appendingPathComponent("granola.json"),
                                        therapyLedgerURL: { _ in self.support.appendingPathComponent("therapy.json") })
        let ai = LibraryAIController(requestProvider: { nil }, location: { _ in self.support.appendingPathComponent("index.json") })
        let activities = PersonalOSActivitiesController(location: { _ in self.support.appendingPathComponent("activities.json") },
                                                        readToken: { nil }, debounce: .zero)
        let model = model(lock: testLock(), granola: granola, ai: ai, activities: activities)
        defer { ai.cancel(); activities.cancel() }
        XCTAssertTrue(model.lock.isLocked, "Locked at launch")
        await model.openLibrary(root, persist: false)
        try await waitForSheets(model, 2)

        // The UI stays locked...
        XCTAssertFalse(model.isUsable)
        XCTAssertFalse(model.canFormat)
        // ...while every background job may run.
        XCTAssertTrue(AppModel.backgroundWorkIgnoresLock)
        XCTAssertTrue(model.backgroundWorkAllowed)
        XCTAssertTrue(ai.isUnlocked, "Library AI and Insights are not held back by the lock")
        // JC Pad never starts EC Pad's own Personal OS workflows: no dating export, no note activities.
        XCTAssertEqual(model.datingExport.status, "Not connected", "The dating export never starts")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(activities.finishedRuns, 0, "Note activities never run")
        XCTAssertEqual(activities.state, NoteActivitiesState(), "Note activities never read their saved state")

        // Granola syncs at launch and on schedule, locked.
        model.startBackgroundSync()
        XCTAssertTrue(granola.isTimerScheduled)
        for _ in 0..<200 where granolaRuns < 1 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(granolaRuns, 1, "A locked launch syncs Granola")
        XCTAssertEqual(granola.lastError, GranolaError.noKey.localizedDescription)

        // Unlocked, then locked again after time away: the schedule and the jobs carry on.
        try await unlock(model)
        relock(model)
        XCTAssertTrue(granola.isTimerScheduled, "Locking never stops the periodic sync")
        for _ in 0..<200 where granolaRuns < 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(granolaRuns, 2, "Coming back syncs even when that return locked the app")
        XCTAssertTrue(ai.isUnlocked)
        XCTAssertEqual(model.datingExport.status, "Not connected")
        model.syncGranola()
        for _ in 0..<200 where granolaRuns < 3 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(granolaRuns, 3, "A timer tick while locked syncs")
        XCTAssertFalse(model.isUsable)
    }

    func testLockingClosesWhatShowsText() async throws {
        try Data("# Note\n\nSynthetic fixture.\n".utf8).write(to: root.appendingPathComponent("note.md"))
        let model = model(lock: testLock())
        await model.openLibrary(root, persist: false)
        try await waitForSheets(model, 1)
        try await unlock(model)
        model.selectedSheet = "note.md"
        model.showGlobalSearch = true
        model.showNoteSettings = true
        relock(model)
        XCTAssertFalse(model.showGlobalSearch)
        XCTAssertFalse(model.showNoteSettings)
        XCTAssertFalse(model.isUsable)
        XCTAssertEqual(model.openSheet?.path, "note.md", "The note stays open behind the lock, unrendered")
    }

    func testUnlockShowsANoteChangedWhileLockedWithTheWritersEditsKept() async throws {
        let original = "# Note\n\nFirst line."
        try Data(original.utf8).write(to: root.appendingPathComponent("note.md"))
        let model = model(lock: testLock())
        await model.openLibrary(root, persist: false)
        try await waitForSheets(model, 1)
        try await unlock(model)
        model.selectedSheet = "note.md"
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = model.editor.makeScrollView()
        let tv = try XCTUnwrap(model.editor.textView)
        model.editor.selection = NSRange(location: (original as NSString).length, length: 0)
        tv.insertText(" Typed before locking.", replacementRange: tv.selectedRange())
        XCTAssertEqual(model.saveState, .unsaved)

        // Locking saves the writer's pending edit first.
        relock(model)
        let saved = original + " Typed before locking."
        XCTAssertEqual(model.saveState, .saved)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("note.md"), encoding: .utf8), saved)

        // The lock screen replaces the window's content: the editor has no view while locked.
        window.contentView = nil
        // A background writer appends to the saved note (as a Granola import does), behind the lock.
        let imported = saved + "\n\n## 2026-10-05\n\nImported while locked.\n"
        try Data(imported.utf8).write(to: root.appendingPathComponent("note.md"))
        await model.refresh()
        XCTAssertEqual(model.editor.text, imported, "Reconciled at once, never rendered while locked")
        XCTAssertFalse(model.isUsable)

        try await unlock(model)
        XCTAssertEqual(model.editor.text, imported)
        window.contentView = model.editor.makeScrollView()
        XCTAssertEqual(model.editor.textView?.string, imported, "The unlocked editor shows the import and the writer's edit")
        XCTAssertEqual(model.saveState, .saved)
    }

    /// Reads never prompt (background jobs read keys while locked) and still read: a throwaway
    /// item, never one of EC Pad's keys, removed afterwards.
    func testKeychainReadIsNonInteractiveAndStillReads() {
        let item = KeychainItem(service: "com.jmc.jcpad.tests.\(UUID().uuidString)", account: "synthetic")
        defer { item.save("") }
        XCTAssertNil(item.read(), "Missing reads as nil")
        XCTAssertTrue(item.save("synthetic-secret"))
        XCTAssertEqual(item.read(), "synthetic-secret")
        XCTAssertTrue(item.save(""))
        XCTAssertNil(item.read())
    }

    /// The test host runs inside EC Pad beside the owner's real keys: they read as missing and are
    /// never overwritten (a test once reached Personal OS with the real capture token).
    func testTheAppsOwnKeysAreShieldedFromTests() {
        XCTAssertTrue(KeychainItem.isTestHost)
        for item in [KeychainItem.libraryAIKey, .granolaKey, .personalOSCaptureToken] {
            XCTAssertNil(item.read(), item.service)
            XCTAssertFalse(item.save("synthetic"), item.service)
        }
    }
}
