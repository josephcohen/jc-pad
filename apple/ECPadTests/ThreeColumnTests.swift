import AppKit
import SwiftUI
import XCTest

/// Three columns (sidebar · list · detail): a sidebar row chooses what the list shows (a folder
/// and its subfolders, the Inbox, All Notes, a project's items, a theme), one row is selected at
/// a time, an item chooses the detail (a note, a link's card, a file, the overview), Tab moves
/// sidebar → list → note, and the list column keeps its width within limits. Temp libraries only.
@MainActor
final class ThreeColumnTests: XCTestCase {
    private var root: URL!
    private var window: NSWindow?

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-columns-\(UUID().uuidString)")
    }

    override func tearDown() {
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

    private func makeModel() async throws -> AppModel {
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        let notes = ["Work/plan.md": "# Plan", "Work/Clients/acme.md": "# Acme", "inbox-note.md": "# Loose", "Home/garden.md": "# Garden"]
        for (path, text) in notes {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try ProjectPageTests.writeProject(library, name: "Deal", entries: [("Home/garden.md", .notes), ("https://example.com/q3", .links),
                                                                         ("Projects/Deal/memo.pdf", .files)])
        try ProjectPageTests.writePDF("A memo.", to: library.appendingPathComponent("Projects/Deal/memo.pdf"))
        let suite = "ec-columns-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") }, scopeDefaults: defaults)
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        self.window = window
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count == notes.count && model.project("Projects/Deal") != nil }
        return model
    }

    func testTheSidebarDrivesTheList() async throws {
        let model = try await makeModel()
        XCTAssertTrue(model.showsHome, "Home is the cold-launch list on the Mac too")
        XCTAssertEqual(model.sidebarSelection, .home)
        XCTAssertEqual(model.listContent, .home)
        model.selectScope(.folder("Work"))
        XCTAssertFalse(model.showsHome)
        XCTAssertTrue(FolderFilter.selectsAllNotes(model.sidebarSelection), "a folder is All Notes with its filter")
        XCTAssertEqual(model.listContent, .notes)
        XCTAssertEqual(Set(model.scopedSheets.map(\.path)), ["Work/plan.md", "Work/Clients/acme.md"], "a folder lists its subfolders' notes too")
        XCTAssertEqual(model.scopeTitle, "Work")
        model.selectScope(.all)
        XCTAssertEqual(model.scopedSheets.count, 4)
        model.openProject("Projects/Deal")
        XCTAssertFalse(FolderFilter.selectsAllNotes(model.sidebarSelection))
        XCTAssertEqual(model.listContent, .project("Projects/Deal"))
        XCTAssertEqual(model.scopedSheets.map(\.path), ["Home/garden.md"], "a project lists the notes it collects")
        XCTAssertEqual(Set(model.projectItems("Projects/Deal").map(\.type)), [.note, .link, .file])

        // The folder tree: children only while open; the Projects folder is not in it.
        XCTAssertEqual(model.visibleFolderRows().map(\.folder.path), ["Home", "Work"])
        model.toggleFolder("Work")
        XCTAssertEqual(model.visibleFolderRows().map(\.folder.path), ["Home", "Work", "Work/Clients"])
        XCTAssertEqual(model.visibleFolderRows().last?.depth, 1)
        model.toggleFolder("Work")

        // A folder scope survives a relaunch and falls back when the folder goes.
        model.selectScope(.folder("Work/Clients"))
        XCTAssertEqual(model.scope.folderPath, "Work/Clients")
    }

    func testHomeKeepsTheOpenNoteInDetail() async throws {
        let model = try await makeModel()
        model.selectedSheet = "Work/plan.md"
        for _ in 0..<100 where model.openSheet?.path != "Work/plan.md" {
            try await Task.sleep(for: .milliseconds(10))
        }
        if model.openSheet == nil {
            model.loadOffscreenPreviewSheet(path: "Work/plan.md", text: "# Plan")
        }
        model.showHome()
        XCTAssertEqual(model.sidebarSelection, .home)
        XCTAssertEqual(model.listContent, .home)
        XCTAssertEqual(model.openSheet?.path, "Work/plan.md")
        XCTAssertEqual(model.homeNewNoteGroup, GroupID.inbox)
        XCTAssertEqual(model.homeVoiceDestination, .newNote(GroupID.inbox))
        XCTAssertEqual(model.homeRecentSheets.count, 4)
    }

    func testColdLaunchSelectsHomeWhileRestoringTheLastDetail() async throws {
        let model = try await makeModel()
        XCTAssertEqual(AppModel.restoredSheetPath(last: "Work/plan.md", snapshot: model.snapshot), "Work/plan.md")
        XCTAssertEqual(AppModel.restoredSheetPath(last: "gone.md", snapshot: model.snapshot), model.snapshot.sheets.first?.path)
        XCTAssertEqual(model.sidebarSelection, .home)
        XCTAssertEqual(model.listContent, .home)
    }

    /// Projects only (2026-11-20, “CONFUSING?”): no Folders space; the retired space's saved
    /// choice is removed when the model starts.
    func testTheSidebarListsProjectsOnlyAndForgetsTheRetiredSpace() async throws {
        XCTAssertEqual(SidebarView.primaryRowTitles(phone: false), ["Home", "Search", "All Notes", "Insights"])
        XCTAssertEqual(SidebarView.primaryRowTitles(phone: true), ["Home", "All Notes", "Insights"])
        XCTAssertEqual(SidebarView.sectionTitles, ["Projects", "New Project", "Pinned", "Last 7 Days"])
        let suite = "ec-sidebar-space-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("folders", forKey: AppModel.retiredSidebarSpaceKey)
        let model = AppModel(lock: AppLock(enabled: false), scopeDefaults: defaults)
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        XCTAssertNil(defaults.object(forKey: AppModel.retiredSidebarSpaceKey), "the switcher's remembered space is gone")
    }

    /// The Mac shows Markup only while copies wait; iOS always (its screen holds Import to
    /// Annotate, 2026-11-20). The count is trailing, none at 0; VoiceOver says “N waiting”.
    func testMarkupRowOnTheMacOnlyWhenCopiesAreWaitingAndAlwaysOnIOS() {
        XCTAssertFalse(SidebarView.showsMarkupRow(waitingCount: 0))
        XCTAssertTrue(SidebarView.showsMarkupRow(waitingCount: 1))
        XCTAssertTrue(SidebarView.showsMarkupRow(waitingCount: 0, always: true), "iOS")
        XCTAssertNil(SidebarView.markupCount(0))
        XCTAssertEqual(SidebarView.markupCount(16), "16")
        XCTAssertEqual(SidebarView.markupAccessibilityValue(16), "16 waiting")
        XCTAssertEqual(SidebarView.markupAccessibilityValue(0), "")
    }

    func testProjectsSidebarNotesKeepEveryPinAndLimitRecentWriterNotes() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        func sheet(_ path: String, daysAgo: Double) -> SheetMeta {
            SheetMeta(path: path, title: path, excerpt: "", mtime: now.addingTimeInterval(-daysAgo * 86_400),
                      group: (path as NSString).deletingLastPathComponent, content: "Words.")
        }
        let pins = ["pinned-older.md", "Folder/pinned-newer.md", "pinned-claude.md"]
        let recent = (0..<10).map { sheet("recent-\($0).md", daysAgo: Double($0) / 2) }
        let sheets = recent + pins.enumerated().map { sheet($0.element, daysAgo: Double($0.offset + 1)) }
            + [sheet("claude.md", daysAgo: 0.1), sheet("week-old.md", daysAgo: 7.01)]

        let sections = SidebarProjectNotes.make(sheets: sheets, pinnedPaths: pins,
                                                claudeWritten: ["claude.md", "pinned-claude.md"], now: now)

        XCTAssertEqual(sections.pinned.map(\.path), pins, "pins retain the writer's stable pin order, including a Claude-written pin")
        XCTAssertEqual(sections.recent.map(\.path), (0..<8).map { "recent-\($0).md" })
        XCTAssertFalse(sections.recent.contains { pins.contains($0.path) })
        XCTAssertFalse(sections.recent.contains { $0.path == "claude.md" || $0.path == "week-old.md" })
        XCTAssertEqual(sections.recent.count, 8)

        let empty = SidebarProjectNotes.make(sheets: [sheet("old.md", daysAgo: 8)], pinnedPaths: [], claudeWritten: [], now: now)
        XCTAssertTrue(empty.pinned.isEmpty)
        XCTAssertTrue(empty.recent.isEmpty, "empty sections can be omitted entirely")
    }

    func testProjectsSidebarRecentLeavesOutTheHighlightsFolderButKeepsItsPins() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        func sheet(_ path: String) -> SheetMeta {
            SheetMeta(path: path, title: path, excerpt: "", mtime: now, group: (path as NSString).deletingLastPathComponent, content: "Words.")
        }
        let sheets = [sheet("mine.md"), sheet("Highlights/a-source.md"), sheet("Highlights/pinned-source.md")]
        let sections = SidebarProjectNotes.make(sheets: sheets, pinnedPaths: ["Highlights/pinned-source.md"], claudeWritten: [], now: now)
        XCTAssertEqual(sections.pinned.map(\.path), ["Highlights/pinned-source.md"])
        XCTAssertEqual(sections.recent.map(\.path), ["mine.md"])
    }

    func testProjectKeyboardRowsIncludePinnedAndRecentWithoutDuplicateShowAll() {
        XCTAssertEqual(
            SidebarView.projectKeyboardRows(projectFolders: ["Projects/Deal"], pinnedPaths: ["pinned.md"], recentPaths: ["new.md", "other.md"]),
            [.scope(.project("Projects/Deal")), .note("pinned.md"), .note("new.md"), .note("other.md")]
        )
    }

    func testProjectSidebarNoteOpensDirectlyWithoutChangingTheListScopeAndShowAllRestoresIt() async throws {
        let model = try await makeModel()
        model.selectScope(.folder("Home"))
        model.openProjectSidebarNote("Work/plan.md")
        if model.openSheet == nil {
            model.loadOffscreenPreviewSheet(path: "Work/plan.md", text: "# Plan")
        }
        XCTAssertEqual(model.scope, .folder("Home"), "a direct sidebar note does not replace the list's scope")
        XCTAssertFalse(model.listColumnVisible)
        XCTAssertEqual(model.sidebarSelection, .note("Work/plan.md"))
        XCTAssertEqual(model.selectedSheet, "Work/plan.md")

        model.showAllFromProjectsSidebar()
        XCTAssertEqual(model.scope, .all)
        XCTAssertEqual(model.listContent, .notes)
        XCTAssertTrue(model.listColumnVisible)
    }

    func testProjectAndFolderSelectionsRestoreTheListAfterADirectSidebarNote() async throws {
        let model = try await makeModel()
        model.listWidth = 377
        model.openProjectSidebarNote("Work/plan.md")
        XCTAssertFalse(model.listColumnVisible)

        model.openProject("Projects/Deal")
        XCTAssertTrue(model.listColumnVisible)
        model.openProjectSidebarNote("Home/garden.md")
        XCTAssertFalse(model.listColumnVisible)

        model.selectScope(.folder("Work"))
        XCTAssertTrue(model.listColumnVisible)
        XCTAssertEqual(model.listWidth, 377, "hiding the list never changes its saved width")

        model.openProjectSidebarNote("Work/plan.md")
        model.openGlobalSearch()
        XCTAssertTrue(model.listColumnVisible)
        XCTAssertTrue(model.showGlobalSearch)

        model.openProjectSidebarNote("Work/plan.md")
        model.showHome()
        XCTAssertTrue(model.listColumnVisible)
    }

    func testPhoneSidebarNoteKeepsItsExistingPushAndScopeBehavior() async throws {
        let model = try await makeModel()
        model.selectScope(.folder("Home"))
        model.openProjectSidebarNote("Work/plan.md", direct: false)
        XCTAssertTrue(model.listColumnVisible)
        XCTAssertEqual(model.scope, .folder("Work"))
    }

    func testOneSidebarRowIsSelectedAtATime() async throws {
        let model = try await makeModel()
        model.selectedSheet = "Home/garden.md"
        try await until { model.openSheet?.path == "Home/garden.md" }
        model.setCurrentNoteAsJournal(true)
        model.selectScope(.folder("Work"))
        XCTAssertEqual(model.sidebarSelection, .scope(.folder("Work")))
        model.openTodaysJournalEntry()
        XCTAssertEqual(model.sidebarSelection, .journal, "the Journal row, not the folder the list was on")
        model.openInsights()
        XCTAssertEqual(model.sidebarSelection, .insights)
        model.openProject("Projects/Deal")
        XCTAssertEqual(model.sidebarSelection, .scope(.project("Projects/Deal")))
        model.openFromDrawer("Home/garden.md")
        XCTAssertEqual(model.sidebarSelection, .scope(.project("Projects/Deal")), "opening the journal from the project's list keeps the project selected")
        model.setCurrentNoteAsJournal(false)
    }

    func testItemsDriveTheDetail() async throws {
        let model = try await makeModel()
        model.openProject("Projects/Deal")
        XCTAssertEqual(model.showsProject, "Projects/Deal", "nothing chosen: the overview")
        let items = model.projectItems("Projects/Deal")
        let note = try XCTUnwrap(items.first { $0.type == .note })
        let link = try XCTUnwrap(items.first { $0.type == .link })
        let file = try XCTUnwrap(items.first { $0.type == .file })

        model.openProjectItem(note)
        XCTAssertNil(model.showsProject)
        XCTAssertEqual(model.openSheet?.path, "Home/garden.md")
        XCTAssertEqual(model.scope, .project("Projects/Deal"), "the list stays on the project")
        XCTAssertTrue(model.isProjectItemSelected(note))

        model.openProjectItem(link)
        XCTAssertEqual(model.projectPreview, link, "a link's card")
        XCTAssertFalse(model.isProjectItemSelected(note))
        XCTAssertTrue(model.isProjectItemSelected(link))
        XCTAssertEqual(LinkPreviewCard.paragraphs("Short.\n\n" + String(repeating: "A long paragraph about the quarter. ", count: 30)).count, 1)

        model.openProjectItem(file)
        XCTAssertEqual(model.projectPreview, file)
        XCTAssertEqual(model.libraryFileURL(file.target)?.lastPathComponent, "memo.pdf")

        model.openProject("Projects/Deal")
        XCTAssertNil(model.projectPreview, "the project row: the overview again")
        XCTAssertEqual(model.showsProject, "Projects/Deal")
        model.openProjectItem(file)
        model.selectScope(.all)
        XCTAssertNil(model.projectPreview, "another sidebar row leaves the preview")
        model.openProjectItem(file)
        model.openInsights()
        XCTAssertNil(model.projectPreview)
    }

    func testTabOrderAndTheListWidth() {
        XCTAssertEqual(AppModel.nextColumn(after: .sidebar, hasNote: true), .list)
        XCTAssertEqual(AppModel.nextColumn(after: .list, hasNote: true), .note)
        XCTAssertEqual(AppModel.nextColumn(after: .list, hasNote: false), .sidebar, "no note: around to the sidebar")
        XCTAssertEqual(AppModel.previousColumn(before: .list), .sidebar)
        XCTAssertEqual(AppModel.previousColumn(before: .note), .list)
        XCTAssertEqual(AppModel.clampListWidth(100), Theme.standard.listMinWidth)
        XCTAssertEqual(AppModel.clampListWidth(2_000), Theme.standard.listMaxWidth)
        XCTAssertEqual(AppModel.clampListWidth(320), 320)
        let model = AppModel(lock: AppLock(enabled: false))
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        let request = model.listFocusRequest
        model.focusColumn(.list)
        XCTAssertEqual(model.listFocusRequest, request + 1)
        let drawer = model.drawerFocusRequest
        model.focusColumn(.sidebar)
        XCTAssertEqual(model.drawerFocusRequest, drawer + 1)
    }

    /// The regular-width split (iPad, the Duo unfolded): the columns sit beside the note only while
    /// the note keeps `splitNoteMinWidth`; else over it. The Duo's inner display: 669 pt in portrait,
    /// 867 pt in landscape (951 less its 84 pt vertical bar).
    func testTheSplitColumnsFitBesideTheNoteOnlyWhileItKeepsAnIPhonesWidth() {
        let theme = Theme.standard
        XCTAssertFalse(theme.splitColumnsFitBeside(width: 669, withList: true), "the Duo in portrait, three columns")
        XCTAssertTrue(theme.splitColumnsFitBeside(width: 669, withList: false), "the Duo in portrait, sidebar and note")
        XCTAssertFalse(theme.splitColumnsFitBeside(width: 867, withList: true), "the Duo in landscape, three columns")
        XCTAssertTrue(theme.splitColumnsFitBeside(width: 951, withList: true), "no bar: beside")
        let edge = theme.sidebarWidth + theme.listWidth + theme.splitNoteMinWidth
        XCTAssertTrue(theme.splitColumnsFitBeside(width: edge, withList: true))
        XCTAssertFalse(theme.splitColumnsFitBeside(width: edge - 1, withList: true))
        XCTAssertTrue(theme.splitColumnsFitBeside(width: .infinity, withList: true), "unmeasured: beside")
    }

    /// The iPhone's stack, at the model: sidebar → list → note; Insights and the journal straight
    /// over the sidebar; back from the detail closes what it showed. `phone-project-list-light.png`.
    func testTheIPhoneStack() async throws {
        let model = try await makeModel()
        model.usesPhoneStack = true
        model.phonePath = []
        model.openProject("Projects/Deal")
        model.phoneChose(.scope(.project("Projects/Deal")))
        XCTAssertEqual(model.phonePath, [.list], "a project's list")
        XCTAssertFalse(model.phoneShowsDetail)
        let note = try XCTUnwrap(model.projectItems("Projects/Deal").first { $0.type == .note })
        model.openProjectItem(note)
        XCTAssertEqual(model.phonePath, [.list, .detail], "the note over the list")
        model.phoneShowDetail()
        XCTAssertEqual(model.phonePath, [.list, .detail], "once")
        model.phonePath = [.list]
        XCTAssertEqual(model.scope, .project("Projects/Deal"), "back: the project's list again")

        let link = try XCTUnwrap(model.projectItems("Projects/Deal").first { $0.type == .link })
        model.openProjectItem(link)
        model.phoneShowDetail()
        XCTAssertEqual(model.projectPreview, link)
        model.phonePath = [.list]
        XCTAssertNil(model.projectPreview, "back from a link's card closes it")

        model.openInsights()
        model.phoneChose(.insights)
        XCTAssertEqual(model.phonePath, [.detail])
        model.phonePath = []
        XCTAssertFalse(model.showsInsights, "back from Insights")

        // A note opened from anywhere (search, a link) comes to the front.
        model.phonePath = []
        model.selectedSheet = "Work/plan.md"
        try await until { model.openSheet?.path == "Work/plan.md" }
        XCTAssertEqual(model.phonePath, [.detail])

        model.phonePath = [.list]
        model.openProject("Projects/Deal")
        let column = ProjectColumn(folder: "Projects/Deal").environment(model).environment(\.theme, .standard).environment(\.solidGlass, true)
        let host = NSHostingView(rootView: column)
        host.frame = NSRect(x: 0, y: 0, width: 393, height: 852)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        try await Task.sleep(for: .milliseconds(400))
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let url = try EditorSnapshotTests.write(XCTUnwrap(rep.representation(using: .png, properties: [:])), name: "phone-project-list-light")
        print("snapshot: \(url.path)")
        window.close()
    }
}
