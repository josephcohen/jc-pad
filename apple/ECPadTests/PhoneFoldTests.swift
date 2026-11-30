import XCTest

/// iPhone Duo (2026-11-06): folding or unfolding resizes the scene across the size class, so
/// `ContentView` swaps `PhoneShell` (compact, outer display) for the split (regular, inner display)
/// mid-session. The writer's place moves with it: the stack is rebuilt from what the split showed,
/// `usesPhoneStack` follows the shell, and a recording or history moves between its two forms.
/// Temp libraries only.
@MainActor
final class PhoneFoldTests: XCTestCase {
    private var root: URL!
    private var savedLastSheet: String?

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-fold-\(UUID().uuidString)")
        // A cold launch restores the last note (else the first): these tests open their own.
        savedLastSheet = UserDefaults.standard.string(forKey: "ecpad.lastSheet")
        UserDefaults.standard.removeObject(forKey: "ecpad.lastSheet")
    }

    override func tearDown() {
        UserDefaults.standard.set(savedLastSheet, forKey: "ecpad.lastSheet")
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

    /// A library like the split's: a note is always open (the last one, else the first), so the
    /// rebuilt stack always ends on the detail; the list-only and Home rows are the pure rule's.
    private func makeModel() async throws -> AppModel {
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        let notes = ["Work/plan.md": "# Plan", "inbox-note.md": "# Loose", "Home/garden.md": "# Garden"]
        for (path, text) in notes {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let suite = "ec-fold-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") }, scopeDefaults: defaults)
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count == notes.count && model.openSheet != nil }
        return model
    }

    private func open(_ path: String, in model: AppModel) async throws {
        model.selectedSheet = path
        try await until { model.openSheet?.path == path }
    }

    /// The pure rule: the detail stays on top, over the list only when a scope chose it.
    func testTheRoutesForEachState() {
        let routes = AppModel.phoneRoutes(forLayoutBecomingCompact:detailShowing:)
        XCTAssertEqual(routes(.scope(.folder("Work")), true), [.list, .detail], "a note over a folder's list")
        XCTAssertEqual(routes(.scope(.all), true), [.list, .detail])
        XCTAssertEqual(routes(.home, true), [.detail], "a note opened from search with Home selected")
        XCTAssertEqual(routes(.insights, true), [.detail], "Insights, as phoneChose")
        XCTAssertEqual(routes(.journal, true), [.detail])
        XCTAssertEqual(routes(.note("Work/plan.md"), true), [.detail], "a sidebar note")
        XCTAssertEqual(routes(.scope(.all), false), [.list], "a list with nothing in the detail")
        XCTAssertEqual(routes(.home, false), [], "nothing: Home")
    }

    /// Closing the phone on a note in a folder: Back goes to the folder's list, then Home.
    func testClosingOnANoteInAFolderKeepsTheNote() async throws {
        let model = try await makeModel()
        model.selectScope(.folder("Work"))
        try await open("Work/plan.md", in: model)
        XCTAssertEqual(model.phonePath, [], "the split never pushes")
        model.layoutBecameCompact()
        XCTAssertTrue(model.usesPhoneStack)
        XCTAssertEqual(model.phonePath, [.list, .detail])
        XCTAssertEqual(model.openSheet?.path, "Work/plan.md")
        XCTAssertTrue(model.phoneShowsDetail)
    }

    /// A note opened from search while Home is selected goes straight over Home.
    func testClosingOnANoteFromSearchGoesOverHome() async throws {
        let model = try await makeModel()
        XCTAssertEqual(model.sidebarSelection, .home)
        let sheet = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "Home/garden.md" })
        model.reveal(sheet)
        try await until { model.openSheet?.path == "Home/garden.md" }
        model.layoutBecameCompact()
        XCTAssertEqual(model.phonePath, [.detail])
    }

    func testClosingOnInsightsKeepsInsights() async throws {
        let model = try await makeModel()
        model.openInsights()
        model.layoutBecameCompact()
        XCTAssertEqual(model.phonePath, [.detail])
        XCTAssertTrue(model.showsInsights, "rebuilding the stack does not close what it shows")
    }

    /// `usesPhoneStack` follows the shell: after the compact shell is left, the split's direct
    /// sidebar note hides the list again and opening a note no longer pushes.
    func testUsesPhoneStackFollowsTheShell() async throws {
        let model = try await makeModel()
        model.usesPhoneStack = true   // PhoneShell.onAppear on the outer display
        model.layoutBecameRegular()
        XCTAssertFalse(model.usesPhoneStack)
        model.openProjectSidebarNote("Work/plan.md")
        try await until { model.openSheet?.path == "Work/plan.md" }
        XCTAssertFalse(model.listColumnVisible, "a Pinned/Last 7 Days note opens as sidebar | note")
        XCTAssertEqual(model.phonePath, [], "opening a note on the split pushes nothing")
        model.layoutBecameCompact()
        XCTAssertTrue(model.usesPhoneStack)
        XCTAssertTrue(model.listColumnVisible, "the phone always navigates by stack")
        XCTAssertEqual(model.phonePath, [.detail])
    }

    /// Unfolding mid-recording: Home's pushed recording screen becomes the full-screen cover;
    /// folding keeps the cover above the shell, and closing it closes it.
    func testARecordingMovesBetweenTheRouteAndTheCover() async throws {
        let model = try await makeModel()
        model.usesPhoneStack = true
        model.phonePath = [.recording]   // recordVoiceMemoFromHome
        model.layoutBecameRegular()
        XCTAssertFalse(model.phonePath.contains(.recording))
        XCTAssertTrue(model.showVoiceMemo, "the inner display's cover")
        model.layoutBecameCompact()
        XCTAssertTrue(model.showVoiceMemo, "the cover stays above PhoneShell")
        XCTAssertFalse(model.phonePath.contains(.recording), "never both")
        model.dismissVoiceMemo()
        XCTAssertFalse(model.showVoiceMemo)
    }

    /// History pushed on the phone becomes the split's sheet (same versions), and back.
    func testHistoryMovesBetweenThePushAndTheSheet() async throws {
        let model = try await makeModel()
        try await open("Work/plan.md", in: model)
        model.showHome()
        model.usesPhoneStack = true
        model.phonePath = [.detail, .history, .historyVersion("v1")]
        model.layoutBecameRegular()
        XCTAssertTrue(model.showHistorySheet)
        XCTAssertEqual(model.phonePath, [.historyVersion("v1")], "the sheet's own stack")
        model.layoutBecameCompact()
        XCTAssertFalse(model.showHistorySheet)
        XCTAssertEqual(model.phonePath, [.detail, .history, .historyVersion("v1")])
    }
}
