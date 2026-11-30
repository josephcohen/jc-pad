import AppKit
import SwiftUI
import XCTest

/// The project rail (`ProjectRail`, `Views/ProjectRailView.swift`): with the columns away, the open
/// item's project and its items in the detail's left margin. When it shows, its rows and the open
/// one, the room it needs, a click opening an item with the columns still away, and offscreen
/// windows (`window-project-rail-*`).
@MainActor
final class ProjectRailTests: XCTestCase {
    private var root: URL!
    private var window: NSWindow?
    private var scopeSuite: String!
    private var scopeDefaults: UserDefaults!

    static let deal = "Projects/Deal"
    private let theme = Theme.standard

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-rail-\(UUID().uuidString)")
        scopeSuite = "ec-rail-scope-\(UUID().uuidString)"
        scopeDefaults = UserDefaults(suiteName: scopeSuite)!
    }

    override func tearDown() {
        window?.close()
        window = nil
        try? FileManager.default.removeItem(at: root)
        scopeDefaults.removePersistentDomain(forName: scopeSuite)
        super.tearDown()
    }

    // MARK: Pure rules

    private func item(_ title: String, _ target: String, _ type: ProjectItem.ItemType = .note,
                      state: ProjectItem.State = .live, subtitle: String = "") -> ProjectItem {
        ProjectItem(type: type, title: title, target: target, subtitle: subtitle, state: state)
    }

    private let away = ProjectRail.Columns(hidden: true, listColumn: true)

    func testShowsOnlyWhileTheProjectListIsAway() {
        XCTAssertTrue(away.allowRail)
        XCTAssertFalse(ProjectRail.Columns(hidden: false, listColumn: true).allowRail, "the sidebar and list show")
        XCTAssertFalse(ProjectRail.Columns(hidden: true, listColumn: false).allowRail, "a sidebar note: no project list to stand in for")
        XCTAssertFalse(ProjectRail.Columns(hidden: true, listColumn: true, focus: true).allowRail, "Focus")
        XCTAssertFalse(ProjectRail.Columns(hidden: true, listColumn: true, markingUp: true).allowRail, "Mark Up")
        XCTAssertFalse(ProjectRail.Columns(hidden: true, listColumn: true, compact: true).allowRail, "an iPhone's width")
    }

    func testRowsAreTheDocsThenThePagesItemsInOrder() throws {
        let items = [item("Numbers", "Work/numbers.md"), item("Report", "https://example.com/r", .link),
                     item("Old", "Work/old.md", state: .inTrash, subtitle: "In Trash")]
        let rail = try XCTUnwrap(ProjectRail.make(columns: away, folder: Self.deal, name: "Deal", myDocPath: "Projects/Deal/My Doc.md",
                                                  showsAIDoc: true, items: items, openNote: "Work/numbers.md", preview: nil))
        XCTAssertEqual(rail.rows.map(\.title), ["My Doc", "AI Doc", "Numbers", "Report", "Old"])
        XCTAssertEqual(rail.rows.map(\.state), [nil, nil, nil, nil, "In Trash"])
        XCTAssertEqual(rail.selectedID, items[0].id)
        XCTAssertEqual(rail.name, "Deal")

        let bare = try XCTUnwrap(ProjectRail.make(columns: away, folder: Self.deal, name: "Deal", myDocPath: nil, showsAIDoc: false,
                                                  items: items, openNote: "Work/numbers.md", preview: nil))
        XCTAssertEqual(bare.rows.map(\.title), ["Numbers", "Report", "Old"], "no My Doc yet, no AI Doc offered")
        XCTAssertNil(ProjectRail.make(columns: ProjectRail.Columns(hidden: false, listColumn: true), folder: Self.deal, name: "Deal",
                                      myDocPath: nil, showsAIDoc: false, items: items, openNote: "Work/numbers.md", preview: nil))
    }

    func testTheOpenRowFollowsWhatTheDetailShows() {
        let link = item("Report", "https://example.com/r", .link)
        let passage = item("Journal · Nov 12", "Journal.md#2026-11-12", .passage)
        let claude = item("Pricing", "Projects/Deal/Claude Code/pricing.md", .claudeCode)
        let rows: [ProjectRail.Row] = [.myDoc, .aiDoc] + [item("Numbers", "Work/numbers.md"), link, passage, claude].map(ProjectRail.Row.item)
        let myDoc = "Projects/Deal/My Doc.md", ai = ProjectMasterDocs.aiPath(Self.deal)
        func selected(note: String? = nil, preview: ProjectItem? = nil) -> String? {
            ProjectRail.selected(rows, myDocPath: myDoc, aiDocPath: ai, openNote: note, preview: preview)
        }
        XCTAssertEqual(selected(note: "Work/numbers.md"), "note\u{1}Work/numbers.md")
        XCTAssertEqual(selected(note: myDoc), "my-doc")
        XCTAssertEqual(selected(preview: ProjectItem(type: .synthesis, title: "AI Doc", target: ai, subtitle: "Deal")), "ai-doc")
        XCTAssertEqual(selected(preview: link), link.id)
        XCTAssertEqual(selected(note: claude.target), claude.id, "a Claude Code note opens in the note editor")
        XCTAssertEqual(selected(note: "Journal.md"), passage.id, "a passage opens its journal")
        XCTAssertNil(selected(note: "elsewhere.md"), "a note outside the project: no rail")
        XCTAssertNil(selected(), "the overview: nothing open")
        XCTAssertNil(ProjectRail.make(columns: away, folder: Self.deal, name: "Deal", myDocPath: nil, showsAIDoc: false,
                                      items: [link], openNote: "elsewhere.md", preview: nil))
    }

    /// 208 pt of rail between two 24 pt gutters must fit left of the text column, which never moves.
    func testItFitsOnlyWhereTheMarginHoldsIt() {
        XCTAssertEqual(theme.projectRailWidth + 2 * theme.projectRailGutter, 256)
        func fits(_ page: ProjectRail.Page, _ width: CGFloat, _ theme: Theme = .standard) -> Bool {
            ProjectRail.fits(columnLeft: ProjectRail.columnLeft(page, width: width, theme: theme), theme: theme)
        }
        // The default 520 pt column: a 1280 pt window (column at 380) holds it; 1000 pt (240) does not.
        XCTAssertEqual(ProjectRail.columnLeft(.note(margins: false), width: 1280, theme: theme), 380)
        XCTAssertTrue(fits(.note(margins: false), 1280))
        XCTAssertTrue(fits(.note(margins: false), 1032), "exactly the rail and its gutters")
        XCTAssertFalse(fits(.note(margins: false), 1000))
        // Margin notes move the column left: less room.
        XCTAssertEqual(ProjectRail.columnLeft(.note(margins: true), width: 1280, theme: theme),
                       theme.editorColumnLeft(paneWidth: 1280, margins: true))
        XCTAssertTrue(fits(.note(margins: true), 1280))
        XCTAssertFalse(fits(.note(margins: true), 1100))
        // The writer's line width: Wide needs more, Full leaves none.
        var wide = TypographyPreferences.default
        wide.lineWidth = .wide
        XCTAssertFalse(fits(.note(margins: false), 1100, theme.with(wide)))
        XCTAssertTrue(fits(.note(margins: false), 1200, theme.with(wide)))
        var full = TypographyPreferences.default
        full.lineWidth = .full
        XCTAssertFalse(fits(.note(margins: false), 2400, theme.with(full)))
        XCTAssertTrue(fits(.readOnlyNote, 1280))
        XCTAssertEqual(ProjectRail.columnLeft(.card, width: 1280, theme: theme), 320)
        XCTAssertTrue(fits(.card, 1280))
        XCTAssertFalse(fits(.card, 1000))
        XCTAssertNil(ProjectRail.columnLeft(.fullBleed, width: 2000, theme: theme))
        XCTAssertFalse(fits(.fullBleed, 2000), "a PDF fills the detail")
    }

    /// A wide table's room (`EditorTables.room`): the pane between its gutters without the rail;
    /// beside it, from the rail's far gutter to the pane's right gutter, never narrower than the text.
    func testAWideTablesRoomStartsPastTheRail() {
        XCTAssertEqual(ProjectRail.reserve(theme), 256)
        XCTAssertEqual(EditorTables.room(paneWidth: 1280, column: 520, reserve: 0, theme: theme), 1280 - 2 * theme.editorPadX, "no rail: as before")
        XCTAssertEqual(EditorTables.room(paneWidth: 1280, column: 520, reserve: 256, theme: theme), 1280 - 256 - theme.editorPadX)
        XCTAssertEqual(EditorTables.room(paneWidth: 760, column: 520, reserve: 256, theme: theme), 520, "never narrower than the column")
    }

    // MARK: The model

    /// A library with a "Deal" project listing two notes and a link, a Claude Code note in its drop
    /// box, an AI Doc, and a note elsewhere.
    private func makeModel(numbers: String = "# Numbers\n\nRevenue 10m.",
                           aiDoc: String = "# Deal · AI Doc\n\n## Where it stands\n\nThe deal waits on the buyer's terms.\n") async throws -> AppModel {
        let files: [(String, String, TimeInterval)] = [
            ("Work/kickoff.md", "# Kickoff\n\nFirst call with the buyer. We walked through the timeline and the open questions on price.", 3_600),
            ("Work/numbers.md", numbers, 60),
            ("Work/a-very-long-title-for-the-diligence-checklist-that-will-not-fit.md", "# A very long title for the diligence checklist that will not fit\n\nItems.", 7_200),
            ("elsewhere.md", "# Elsewhere\n\nAn older note.", 86_400),
        ]
        try ProjectPageTests.writeProject(root, name: "Deal", entries: [
            ("Work/kickoff.md", .notes), ("Work/numbers.md", .notes),
            ("Work/a-very-long-title-for-the-diligence-checklist-that-will-not-fit.md", .notes),
            ("https://example.com/report", .links)])
        let now = Date()
        for (path, text, age) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        }
        let claude = root.appendingPathComponent(Self.deal + "/Claude Code/pricing.md")
        try FileManager.default.createDirectory(at: claude.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("# Pricing research\n\nWhy the price should move.\n\nMargin, attach rate and the competition.".utf8).write(to: claude)
        let support = root.appendingPathComponent(".support")
        let ai = LibraryAIController(requestProvider: { nil }, location: { _ in support.appendingPathComponent("ai/index.json") })
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("connections.json") },
                             libraryAI: ai,
                             pinsURL: { _ in support.appendingPathComponent("pins.json") },
                             journalURL: { _ in support.appendingPathComponent("journal.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") },
                             scopeDefaults: scopeDefaults)
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        self.window = window
        await model.openLibrary(root, persist: false)
        for _ in 0..<200 where model.snapshot.sheets.count < files.count { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.snapshot.sheets.count, files.count)
        for _ in 0..<200 where model.project(Self.deal)?.claudeNotes.isEmpty != false { try await Task.sleep(for: .milliseconds(10)) }
        try model.writeProjectSynthesis(Self.deal, text: aiDoc)
        model.useNewProjectMyDoc(Self.deal)
        await model.refresh()
        for _ in 0..<200 where model.projectMyDoc(Self.deal) == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(model.projectMyDoc(Self.deal))
        return model
    }

    private func projectItem(_ model: AppModel, _ target: String) throws -> ProjectItem {
        try XCTUnwrap(model.projectItems(Self.deal).first { $0.target == target })
    }

    /// Opens `item` as its card does and waits for a note to reach the editor.
    private func open(_ model: AppModel, _ item: ProjectItem) async throws {
        model.openProjectItem(item)
        guard item.isNote || item.type == .claudeCode else { return }
        for _ in 0..<200 where model.openSheet?.path != item.target { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.openSheet?.path, item.target)
    }

    func testTheModelOffersTheRailForTheOpenItemWithTheColumnsAway() async throws {
        let model = try await makeModel()
        model.selectScope(.project(Self.deal))
        model.drawerOpen = true
        model.isFocus = false
        let kickoff = try projectItem(model, "Work/kickoff.md")
        try await open(model, kickoff)
        XCTAssertNil(model.projectRail(compact: false), "the project's own list is on screen")

        model.drawerOpen = false
        let rail = try XCTUnwrap(model.projectRail(compact: false))
        XCTAssertEqual(rail.name, "Deal")
        // The page's own list, in its order, after My Doc, AI Doc and Debate.
        XCTAssertEqual(rail.rows.dropFirst(3).map(\.id), model.projectListedItems(Self.deal, hidesTrashed: false).map(\.id))
        XCTAssertEqual(rail.rows.prefix(3).map(\.title), ["My Doc", "AI Doc", "Debate"])
        XCTAssertTrue(rail.rows.contains { $0.title == "Pricing research" }, "Claude Code's notes are items too")
        XCTAssertEqual(rail.selectedID, kickoff.id)
        XCTAssertEqual(model.projectRailPage, .note(margins: model.marginColumn))
        XCTAssertNil(model.projectRail(compact: true), "never on an iPhone's width")

        // A click opens the next item as its card does; the columns stay away and the rail follows.
        let claude = try projectItem(model, Self.deal + "/Claude Code/pricing.md")
        try await open(model, claude)
        XCTAssertFalse(model.drawerOpen)
        XCTAssertEqual(model.projectRail(compact: false)?.selectedID, claude.id)
        XCTAssertEqual(model.projectRailPage, .note(margins: model.marginColumn), "it opens in the note editor")
        model.openProjectItem(try projectItem(model, "https://example.com/report"))
        XCTAssertEqual(model.projectRailPage, .card)
        model.openProjectSynthesis(Self.deal)
        XCTAssertEqual(model.projectRail(compact: false)?.selectedID, "ai-doc")
        model.openProjectDebate(Self.deal)
        XCTAssertEqual(model.projectRail(compact: false)?.selectedID, "debate")

        // Focus, the project's overview, a note from elsewhere: no rail.
        try await open(model, kickoff)
        model.isFocus = true
        XCTAssertNil(model.projectRail(compact: false))
        model.isFocus = false
        model.openProject(Self.deal)
        XCTAssertNil(model.projectRail(compact: false), "the overview: nothing of the list is open")
        try await open(model, ProjectItem(type: .note, title: "Elsewhere", target: "elsewhere.md", subtitle: ""))
        XCTAssertNil(model.projectRail(compact: false), "a note outside the project")
        model.selectScope(.folder("Work"))
        try await open(model, kickoff)
        XCTAssertNil(model.projectRail(compact: false), "the hidden list is a folder's, not the project's")
    }

    // MARK: Offscreen windows

    /// `window-project-rail-{light,dark}`: a project note with the columns away, the rail in the
    /// margin; `-claude-code-light`: under a Claude Code note's header line; `-narrow-light`: a
    /// 1000 pt window, no room, no rail; `-panel-light`: the note panel open, no room either.
    func testRailSnapshots() async throws {
        let model = try await makeModel()
        model.selectScope(.project(Self.deal))
        model.isFocus = false
        model.drawerOpen = false
        try await open(model, try projectItem(model, "Work/kickoff.md"))
        // The note panel (Contents) takes 280 pt: the column starts at 240 pt, too close for the rail.
        let panel = model.notePanelVisible
        defer { model.notePanelVisible = panel }
        model.notePanelVisible = true
        XCTAssertFalse(ProjectRail.fits(columnLeft: ProjectRail.columnLeft(model.projectRailPage, width: 1280 - theme.notePanelWidth,
                                                                           theme: theme), theme: theme))
        _ = try EditorSnapshotTests.write(XCTUnwrap(renderWindow(model, dark: false)), name: "window-project-rail-panel-light")
        model.notePanelVisible = false
        for dark in [false, true] {
            let url = try EditorSnapshotTests.write(XCTUnwrap(renderWindow(model, dark: dark)), name: "window-project-rail-\(dark ? "dark" : "light")")
            print("snapshot: \(url.path)")
        }
        try await open(model, try projectItem(model, Self.deal + "/Claude Code/pricing.md"))
        let claudeURL = try EditorSnapshotTests.write(XCTUnwrap(renderWindow(model, dark: false)), name: "window-project-rail-claude-code-light")
        print("snapshot: \(claudeURL.path)")
        try await open(model, try projectItem(model, "Work/numbers.md"))
        let narrowURL = try EditorSnapshotTests.write(XCTUnwrap(renderWindow(model, dark: false, size: NSSize(width: 1000, height: 700))),
                                                     name: "window-project-rail-narrow-light")
        print("snapshot: \(narrowURL.path)")
        model.drawerOpen = true
    }

    // MARK: A wide table beside the rail (2026-11-17)

    /// Eddie's screenshot ("fix this"): at 27 pt a wide table, centred on the pane, was drawn over
    /// the rail. Invented numbers, bold row labels as in his note.
    static let wideTable = """
    # Numbers

    | Type of expense | January | February | March | April | May | June | Total |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | **Payroll** | 41,000 | 41,000 | 43,500 | 43,500 | 43,500 | 46,000 | 258,500 |
    | **Vendors and other operating costs** | 12,400 | 12,400 | 12,900 | 13,100 | 13,100 | 13,600 | 77,500 |
    | **Rent, Long Island City** | 9,800 | 9,800 | 9,800 | 9,800 | 9,800 | 9,800 | 58,800 |
    | **Contingency** | 2,000 | 2,000 | 2,000 | 2,000 | 2,000 | 2,000 | 12,000 |
    | **Total** | 65,200 | 65,200 | 68,200 | 68,400 | 68,400 | 71,400 | 406,800 |

    | Small | Table |
    | --- | --- |
    | a | b |

    The end of the note.
    """

    /// The rail and its two gutters: where a wide table may start while the rail shows.
    private var railReserve: CGFloat { theme.projectRailGutter + theme.projectRailWidth + theme.projectRailGutter }

    @MainActor private struct TableGeometry {
        let view: NSTextView
        let manager: MarkdownLayoutManager
        let block: TableBlock
        /// Text-container coordinates.
        let rect: CGRect
        /// The table's left edge in the pane (the editor view's own x) and in the window.
        var paneMinX: CGFloat { rect.minX + view.textContainerOrigin.x }
        var windowMinX: CGFloat { view.convert(NSPoint(x: paneMinX, y: 0), to: nil).x }
    }

    /// The table holding `marker`'s first character in `controller`'s note, as laid out now.
    private func table(_ controller: EditorController, _ marker: String) throws -> TableGeometry {
        let view = try XCTUnwrap(controller.textView)
        let manager = try XCTUnwrap(controller.markdownLayout)
        let at = (controller.text as NSString).range(of: marker)
        XCTAssertNotEqual(at.location, NSNotFound, marker)
        let whole = try XCTUnwrap(manager.tableRange(at: at.location))
        manager.ensureLayout(forCharacterRange: whole)
        let block = try XCTUnwrap(controller.storage.attribute(.mdTable, at: whole.location, effectiveRange: nil) as? TableBlock)
        return TableGeometry(view: view, manager: manager, block: block, rect: try XCTUnwrap(manager.tableRect(for: whole, block: block)))
    }

    /// Without the rail a wide table is centred on the pane between its gutters, as before 2026-11-17.
    private func assertCentredOnThePane(_ wide: TableGeometry, _ message: String, line: UInt = #line) {
        let pane = wide.view.bounds.width
        XCTAssertEqual(wide.rect.width, min(wide.block.contentWidth, pane - 2 * theme.editorPadX), accuracy: 0.5, message, line: line)
        XCTAssertEqual(wide.paneMinX, (pane - wide.rect.width) / 2, accuracy: 0.5, message, line: line)
    }

    /// While the rail shows: the wide table starts right of it (and its gutter), ends at the
    /// pane's right gutter, and scrolls inside its grid; nothing of it is over the rail.
    private func assertRightOfTheRail(_ wide: TableGeometry, _ message: String, line: UInt = #line) {
        let pane = wide.view.bounds.width
        XCTAssertGreaterThanOrEqual(wide.paneMinX, railReserve - 0.5, message, line: line)
        XCTAssertGreaterThanOrEqual(wide.windowMinX, railReserve - 0.5, "the detail starts at the window's edge: " + message, line: line)
        XCTAssertLessThanOrEqual(wide.paneMinX + wide.rect.width, pane - theme.editorPadX + 0.5, message, line: line)
        XCTAssertGreaterThan(wide.block.contentWidth, wide.rect.width, "wider than its room: it scrolls in its grid. " + message, line: line)
    }

    func testAWideTableStartsRightOfTheRailAndCentresWithoutIt() async throws {
        // Measured on macOS 27 (the split view's column layout); macOS 26 lays it out differently (JC Pad NOTES.md, Toolchain).
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 { throw XCTSkip("macOS 27 layout") }
        let model = try await makeModel(numbers: Self.wideTable)
        let typography = model.typography
        defer { model.typography = typography }
        var big = TypographyPreferences.default
        big.size = 27  // the owner's size
        model.typography = big
        model.selectScope(.project(Self.deal))
        model.isFocus = false
        model.drawerOpen = false
        try await open(model, try projectItem(model, "Work/numbers.md"))
        let window = hostWindow(model, dark: false)
        defer { window.close() }

        let rail = try XCTUnwrap(model.projectRail(compact: false))
        XCTAssertEqual(rail.selectedID, try projectItem(model, "Work/numbers.md").id)
        let wide = try table(model.editor, "| Type of expense")
        XCTAssertEqual(wide.view.bounds.width, 1280, accuracy: 20, "the note fills the 1280 pt window")
        XCTAssertGreaterThan(wide.block.contentWidth, wide.rect.width, "wider than its room beside the rail at 27 pt")
        print("rail: wide table pane x \(wide.paneMinX), width \(wide.rect.width), right \(wide.paneMinX + wide.rect.width) of \(wide.view.bounds.width)")
        assertRightOfTheRail(wide, "columns hidden, rail showing")
        // A table that fits the text column keeps the text's left edge.
        XCTAssertEqual(try table(model.editor, "| Small").rect.minX, 0, accuracy: 0.5, "a narrow table starts with the text")

        // Clicks: the first column's new place hits row 0, column 0; the rail's area hits no table.
        let first = try XCTUnwrap(wide.manager.tableCell(at: CGPoint(x: wide.rect.minX + 4, y: wide.rect.minY + 4)))
        XCTAssertEqual(first.row, 0)
        XCTAssertEqual(first.column, 0)
        let overRail = CGPoint(x: theme.projectRailGutter + theme.projectRailWidth / 2 - wide.view.textContainerOrigin.x, y: wide.rect.minY + 4)
        XCTAssertNil(wide.manager.tableCell(at: overRail), "a click on the rail is never a table's")
        XCTAssertNil(wide.manager.table(at: overRail))

        // The columns come back (the rail goes): centred on the pane again, with no edit between.
        let text = model.editor.text
        model.drawerOpen = true
        spin(0.6)
        XCTAssertNil(model.projectRail(compact: false))
        assertCentredOnThePane(try table(model.editor, "| Type of expense"), "columns showing")
        XCTAssertEqual(try table(model.editor, "| Small").rect.minX, 0, accuracy: 0.5)
        // …and away again: right of the rail again.
        model.drawerOpen = false
        spin(0.6)
        assertRightOfTheRail(try table(model.editor, "| Type of expense"), "columns hidden again")
        // Focus at the same width: no rail, so the table is centred on the whole pane as before.
        model.isFocus = true
        spin(0.6)
        let focused = try table(model.editor, "| Type of expense")
        print("focus: wide table pane x \(focused.paneMinX), width \(focused.rect.width)")
        assertCentredOnThePane(focused, "Focus, 1280 pt, no rail")
        model.isFocus = false
        spin(0.6)
        assertRightOfTheRail(try table(model.editor, "| Type of expense"), "out of Focus")
        XCTAssertEqual(model.editor.text, text, "nothing was edited")
        model.drawerOpen = true
    }

    /// The AI Doc is a read-only editor in the detail: the same rule.
    func testTheAIDocsWideTableStartsRightOfTheRail() async throws {
        let model = try await makeModel(aiDoc: "# Deal · AI Doc\n\n" + Self.wideTable.components(separatedBy: "\n").dropFirst(2).joined(separator: "\n"))
        let typography = model.typography
        defer { model.typography = typography }
        var big = TypographyPreferences.default
        big.size = 27
        model.typography = big
        model.selectScope(.project(Self.deal))
        model.isFocus = false
        model.drawerOpen = false
        model.openProjectSynthesis(Self.deal)
        XCTAssertEqual(model.projectRailPage, .readOnlyNote)
        let window = hostWindow(model, dark: false)
        defer { window.close() }
        XCTAssertEqual(model.projectRail(compact: false)?.selectedID, "ai-doc")
        assertRightOfTheRail(try table(model.synthesisEditor, "| Type of expense"), "AI Doc, columns hidden")
        model.drawerOpen = true
        spin(0.6)
        assertCentredOnThePane(try table(model.synthesisEditor, "| Type of expense"), "AI Doc, columns showing")
    }

    /// `window-table-rail-{light,dark}`: 1280 × 800, columns hidden, 27 pt, the rail beside a wide
    /// table with bold row labels: the table starts right of the rail.
    func testWideTableBesideTheRailSnapshots() async throws {
        // Measured on macOS 27 (the split view's column layout); macOS 26 lays it out differently (JC Pad NOTES.md, Toolchain).
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 { throw XCTSkip("macOS 27 layout") }
        let model = try await makeModel(numbers: Self.wideTable)
        let typography = model.typography
        defer { model.typography = typography }
        var big = TypographyPreferences.default
        big.size = 27
        model.typography = big
        model.selectScope(.project(Self.deal))
        model.isFocus = false
        model.drawerOpen = false
        try await open(model, try projectItem(model, "Work/numbers.md"))
        for dark in [false, true] {
            let window = hostWindow(model, dark: dark)
            assertRightOfTheRail(try table(model.editor, "| Type of expense"), dark ? "dark" : "light")
            let url = try EditorSnapshotTests.write(XCTUnwrap(capture(window, dark: dark)), name: "window-table-rail-\(dark ? "dark" : "light")")
            print("snapshot: \(url.path)")
            window.close()
        }
        model.drawerOpen = true
    }

    private func spin(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    /// The real window (`ContentView`) offscreen, laid out; the caller closes it.
    private func hostWindow(_ model: AppModel, dark: Bool, size: NSSize = NSSize(width: 1280, height: 800)) -> NSWindow {
        let controller = NSHostingController(rootView: ContentView().environment(model).environment(\.theme, .standard)
            .environment(\.solidGlass, true).environment(\.lockAutoPrompt, false))
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.contentViewController = controller
        window.setContentSize(size)
        spin(0.6)
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        return window
    }

    private func capture(_ window: NSWindow, dark: Bool) -> Data? {
        guard let frame = window.contentView?.superview else { return nil }
        frame.layoutSubtreeIfNeeded()
        var data: Data?
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            guard let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return }
            frame.cacheDisplay(in: frame.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        return data
    }

    private func renderWindow(_ model: AppModel, dark: Bool, size: NSSize = NSSize(width: 1280, height: 800)) -> Data? {
        let window = hostWindow(model, dark: dark, size: size)
        defer { window.close() }
        return capture(window, dark: dark)
    }
}
