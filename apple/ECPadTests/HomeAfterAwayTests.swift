import AppKit
import XCTest

/// 2026-11-19: the iPhone returns to Home after more than 10 minutes in the background
/// (`HomeAfterAwayAppModel.swift`). The model driven as an iPhone on the Mac, as `PhoneFoldTests`
/// does, with its clock moved instead of slept. Temp libraries only.
@MainActor
final class HomeAfterAwayTests: XCTestCase {
    private var root: URL!
    private var savedLastSheet: String?
    private var window: NSWindow?

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-home-away-\(UUID().uuidString)")
        savedLastSheet = UserDefaults.standard.string(forKey: "ecpad.lastSheet")
        UserDefaults.standard.removeObject(forKey: "ecpad.lastSheet")
    }

    override func tearDown() {
        UserDefaults.standard.set(savedLastSheet, forKey: "ecpad.lastSheet")
        window?.close()
        window = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    /// An iPhone (`phone`) with `Work/plan.md` open over its folder's list, as a row opens it.
    private func makeModel(phone: Bool = true, stack: Bool = true, lock: AppLock? = nil) async throws -> AppModel {
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        let notes = ["Work/plan.md": "# Plan", "inbox-note.md": "# Loose"]
        for (path, text) in notes {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let suite = "ec-home-away-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(lock: lock ?? AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") }, scopeDefaults: defaults)
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        model.returnsHomeAfterAway = phone
        model.usesPhoneStack = stack
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        self.window = window
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count == notes.count && model.openSheet != nil }
        model.selectScope(.folder("Work"))
        model.selectedSheet = "Work/plan.md"
        try await until { model.openSheet?.path == "Work/plan.md" }
        if stack { model.phonePath = [.list, .detail] }   // a row of the folder's list (the launch may have loaded it already)
        return model
    }

    /// In the background for `minutes`, then active again, with the clock moved.
    private func away(_ model: AppModel, minutes: Double) {
        let start = Date()
        model.clock = { start }
        model.sceneEnteredBackground()
        model.clock = { start.addingTimeInterval(minutes * 60) }
        model.sceneBecameActive()
    }

    private func file(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent("library/\(path)"), encoding: .utf8)
    }

    /// The pure rule: more than 10 minutes, on the iPhone only, and only after a background.
    func testTheRule() {
        let start = Date()
        let rule = { (phone: Bool, minutes: Double) in
            AppModel.showsHomeAfterAway(isPhone: phone, backgroundedAt: start, now: start.addingTimeInterval(minutes * 60))
        }
        XCTAssertEqual(AppSettings.homeAfterAway, 10 * 60)
        XCTAssertFalse(rule(true, 9))
        XCTAssertFalse(rule(true, 10), "more than 10 minutes, not 10")
        XCTAssertTrue(rule(true, 10.01))
        XCTAssertTrue(rule(true, 11))
        XCTAssertFalse(rule(false, 60), "the iPad and the Mac never")
        XCTAssertFalse(AppModel.showsHomeAfterAway(isPhone: true, backgroundedAt: nil, now: start), "never in the background")
    }

    func testNineMinutesAwayKeepsTheNoteOnScreen() async throws {
        let model = try await makeModel()
        XCTAssertEqual(model.phonePath, [.list, .detail])
        away(model, minutes: 9)
        XCTAssertEqual(model.phonePath, [.list, .detail], "where he was")
        XCTAssertEqual(model.openSheet?.path, "Work/plan.md")
        XCTAssertFalse(model.showsHome)
    }

    func testElevenMinutesAwayShowsHomeWithTheNoteSaved() async throws {
        let model = try await makeModel()
        model.editor.replace(NSRange(location: 6, length: 0), with: "\n\nTyped before leaving.", selecting: NSRange(location: 6, length: 0))
        XCTAssertEqual(try file("Work/plan.md"), "# Plan", "not saved yet")
        away(model, minutes: 11)
        XCTAssertEqual(model.phonePath, [], "Home is the screen")
        XCTAssertTrue(model.showsHome)
        XCTAssertEqual(model.sidebarSelection, .home)
        XCTAssertEqual(try file("Work/plan.md"), "# Plan\n\nTyped before leaving.", "saved")

        // Once: the next short absence changes nothing.
        model.selectedSheet = "inbox-note.md"
        try await until { model.openSheet?.path == "inbox-note.md" }
        XCTAssertEqual(model.phonePath, [.detail])
        away(model, minutes: 2)
        XCTAssertEqual(model.phonePath, [.detail])
    }

    func testARecordingInProgressIsNotInterrupted() async throws {
        let model = try await makeModel()
        model.phonePath = [.recording]   // Home's record button
        away(model, minutes: 30)
        XCTAssertEqual(model.phonePath, [.recording], "the recording screen stays")
        model.phonePath = [.list, .detail]
        model.showVoiceMemo = true      // a recording over the note
        away(model, minutes: 30)
        XCTAssertEqual(model.phonePath, [.list, .detail])
        XCTAssertTrue(model.showVoiceMemo)
    }

    func testASheetAskingAQuestionIsNotInterrupted() async throws {
        let model = try await makeModel()
        model.showIncomingProjectFile = true   // Open In's “Add … to…”
        away(model, minutes: 30)
        XCTAssertEqual(model.phonePath, [.list, .detail])
        XCTAssertTrue(model.showIncomingProjectFile)
        model.showIncomingProjectFile = false
        model.showAnnotateImport = true        // Import to Annotate
        away(model, minutes: 30)
        XCTAssertEqual(model.phonePath, [.list, .detail])
    }

    func testTheIPadAndTheMacNeverReset() async throws {
        let model = try await makeModel(phone: false, stack: false)
        away(model, minutes: 60)
        XCTAssertFalse(model.showsHome, "the list stays on the folder")
        XCTAssertEqual(model.openSheet?.path, "Work/plan.md")
        XCTAssertEqual(model.scope, .folder("Work"))
    }

    /// The Duo unfolded into columns: Home takes the list column, the note stays in the detail.
    func testTheDuoUnfoldedShowsHomeInTheListAndKeepsTheDetail() async throws {
        let model = try await makeModel(stack: false)
        XCTAssertFalse(model.showsHome)
        away(model, minutes: 11)
        XCTAssertTrue(model.showsHome)
        XCTAssertEqual(model.listContent, .home)
        XCTAssertEqual(model.openSheet?.path, "Work/plan.md", "the note stays in the detail")
        XCTAssertEqual(model.phonePath, [])
    }

    /// Locked on return (the lock's own rule): nothing moves behind the lock; Home once unlocked.
    func testLockedItWaitsForTheUnlock() async throws {
        let lock = AppLock(enabled: true, relockAfter: 0, authenticate: { _ in true })
        lock.unlock()
        for _ in 0..<200 where lock.isLocked { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(lock.isLocked)
        let model = try await makeModel(lock: lock)
        away(model, minutes: 11)
        XCTAssertTrue(lock.isLocked, "relocked by the lock's own rule")
        XCTAssertEqual(model.phonePath, [.list, .detail], "nothing moves behind the lock")
        lock.unlock()
        try await until { !lock.isLocked && model.phonePath.isEmpty }
        XCTAssertTrue(model.showsHome)
    }
}
