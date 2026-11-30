import AppKit
import XCTest

/// A note made while a project is the context joins it (2026-11-13, Eddie: “if i create a note
/// from within a project, it should be added to that project”): every way of making a note asks
/// `newNoteProject` (the project the list shows) and lists through `listInProject`. Paths that name
/// their project themselves (the project's +, box, drops, Add to…, Granola picker, voice memo to a
/// project) are covered by their own tests. Temp libraries only.
@MainActor
final class ProjectNoteJoinTests: XCTestCase {
    private var root: URL!
    private var window: NSWindow?

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-join-\(UUID().uuidString)")
    }

    override func tearDown() {
        window?.close()
        window = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private var library: URL { root.appendingPathComponent("library") }
    private var support: URL { root.appendingPathComponent("support") }
    private let deal = "Projects/Deal"

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    private func makeModel() async throws -> AppModel {
        for (path, text) in ["Work/plan.md": "# Plan\n\nShip it.", "garden.md": "# Garden\n\nTomatoes."] {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try ProjectPageTests.writeProject(library, name: "Deal", entries: [("Work/plan.md", .thinking)])
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in self.support.appendingPathComponent("c.json") },
                             pinsURL: { _ in self.support.appendingPathComponent("p.json") },
                             journalURL: { _ in self.support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in self.support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in self.support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        self.window = window
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count == 2 && model.project(self.deal) != nil }
        return model
    }

    private func listed(_ model: AppModel) -> Set<String> { Set(model.project(deal)?.memberPaths ?? []) }

    func testNewNoteJoinsTheProjectTheListShowsAndNothingElse() async throws {
        let model = try await makeModel()
        // Home, even with the project still the remembered scope: nothing joins.
        model.openProject(deal)
        model.showHome()
        XCTAssertNil(model.newNoteProject, "Home is not the project")
        model.newSheet()
        try await until { model.openSheet.map { !["Work/plan.md", "garden.md"].contains($0.path) } ?? false }
        let fromHome = try XCTUnwrap(model.openSheet?.path)
        XCTAssertFalse(model.isInProject(fromHome, deal))

        // All and a folder: nothing joins.
        model.selectScope(.all)
        XCTAssertNil(model.newNoteProject)
        model.selectScope(.folder("Work"))
        XCTAssertNil(model.newNoteProject)

        // The project's list: the compose button, ⌘N and the project's + all join it.
        model.openProject(deal)
        XCTAssertEqual(model.newNoteProject, deal)
        model.newSheet()
        try await until { (model.openSheet?.path).map { $0 != fromHome && !["Work/plan.md", "garden.md"].contains($0) } ?? false }
        let made = try XCTUnwrap(model.openSheet?.path)
        XCTAssertTrue(model.isInProject(made, deal), "listed at creation")
        XCTAssertEqual(model.newNoteProject, deal, "the project stays the list")
        XCTAssertTrue(model.projectSuggestions.isSettled(made), "never filed anywhere else")
    }

    func testACopyMadeFromTheProjectsListJoinsIt() async throws {
        let model = try await makeModel()
        model.openProject(deal)
        XCTAssertEqual(model.copyProject(of: "Work/plan.md"), deal)
        XCTAssertNil(model.copyProject(of: "garden.md"), "a copy of a note the project does not list stays out")
        let plan = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "Work/plan.md" })
        model.duplicate(plan)
        try await until { self.listed(model).count == 2 }
        let copy = try XCTUnwrap(listed(model).first { $0 != "Work/plan.md" })
        XCTAssertTrue(copy.hasPrefix("Work/"), "the copy stays beside the original: \(copy)")

        // The same Duplicate from All: the copy is not listed.
        model.selectScope(.all)
        model.duplicate(plan)
        try await until { model.snapshot.sheets.filter { $0.path.hasPrefix("Work/") }.count == 3 }
        XCTAssertEqual(listed(model).count, 2)
    }

    func testAVoiceMemoStartedOnTheProjectsListGoesToIt() async throws {
        let model = try await makeModel()
        model.openProject(deal)
        if model.openSheet == nil {
            XCTAssertEqual(model.defaultVoiceDestination, .project(deal), "no note open: the project the list shows")
        }
        model.showsProject = deal
        XCTAssertEqual(model.defaultVoiceDestination, .project(deal), "its page: the project")
        model.showHome()
        model.showsProject = nil
        XCTAssertNotEqual(model.defaultVoiceDestination, .project(deal), "Home never")
    }

    func testNewProjectNoteAddsEvenWhenReturningFromHomeAndStaysListedAfterFirstTitleSave() async throws {
        let model = try await makeModel()
        // Regression: scope was already `.project(deal)` when Home was shown — `newProjectNote`
        // must still leave Home and list the new note in the project immediately.
        model.openProject(deal)
        model.showHome()
        XCTAssertTrue(model.listContent == .home)
        model.newProjectNote(deal)
        let created = try XCTUnwrap(model.openSheet?.path)
        XCTAssertEqual(model.listContent, .project(deal))
        XCTAssertTrue(model.isInProject(created, deal), "listed synchronously before async refresh")
        XCTAssertNotNil(model.openSheetMeta, "openSheetMeta is live immediately so the footer project chip shows")
        let liveItems = model.projectListedItems(deal, hidesTrashed: false)
        XCTAssertEqual(liveItems.first(where: { $0.target == created })?.state, .live)

        // Typing a title and saving renames untitled.md -> slug.md and keeps it listed in the project.
        let tv = try XCTUnwrap(model.editor.textView)
        tv.insertText("Deal Launch Plan", replacementRange: NSRange(location: NSNotFound, length: 0))
        model.flushSave()
        let renamed = try XCTUnwrap(model.openSheet?.path)
        XCTAssertNotEqual(renamed, created, "first titled save renames untitled.md")
        XCTAssertTrue(model.isInProject(renamed, deal), "project keeps listing the renamed note")
        XCTAssertFalse(model.isInProject(created, deal), "old untitled path replaced")
    }

    func testProjectDocumentsAndSidebarDirectProjectNotesKeepProjectContext() async throws {
        let model = try await makeModel()
        model.openProject(deal)
        model.openProjectMyDoc(deal)
        XCTAssertEqual(model.newNoteProject, deal)
        // Leaving to Insights and returning via Back to Note must not kick scope out of the project.
        model.openInsights()
        model.backToNote()
        XCTAssertEqual(model.scope, .project(deal), "My Doc stays inside project scope")
        XCTAssertEqual(model.newNoteProject, deal)

        // Direct sidebar note belonging to one project keeps that project as context; an unfiled note does not.
        model.selectScope(.all)
        model.openProjectSidebarNote("Work/plan.md", direct: true)
        XCTAssertEqual(model.newNoteProject, deal, "single-project sidebar note keeps its project")
        model.openProjectSidebarNote("garden.md", direct: true)
        XCTAssertNil(model.newNoteProject, "non-project sidebar note does not join a stale project")
    }
}
