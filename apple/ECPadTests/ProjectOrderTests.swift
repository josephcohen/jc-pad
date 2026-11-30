import AppKit
import SwiftUI
import XCTest

/// A project's item order (2026-11-12, “why does this order keep changing?”): the three sorts,
/// Date Added recorded once and kept through edits, saves, Mark Up, a tool's atomic rewrite and
/// moves (`ProjectOrderRecord`), the default for an unset project, the stored choice, the page
/// and the rail agreeing, and the Items header's menu offscreen.
@MainActor
final class ProjectOrderTests: XCTestCase {
    private var root: URL!
    private var window: NSWindow?

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-order-\(UUID().uuidString)")
    }

    override func tearDown() {
        window?.close()
        window = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private let day: TimeInterval = 86_400
    private let base = Date(timeIntervalSince1970: 1_790_000_000)

    private func item(_ title: String, _ target: String, edited: Date?, added: Date? = nil) -> ProjectItem {
        var item = ProjectItem(type: .note, title: title, target: target, subtitle: "", date: edited)
        item.added = added
        return item
    }

    // MARK: The sorts

    func testEachSortOrdersItsWayAndTiesKeepTheirOrder() {
        let items = [
            item("note 10", "a.md", edited: base, added: base.addingTimeInterval(day)),
            item("Note 2", "b.md", edited: base.addingTimeInterval(3 * day), added: base),
            item("alpha", "c.md", edited: base.addingTimeInterval(day), added: base.addingTimeInterval(day)),
            item("Beta", "https://example.com", edited: nil, added: base.addingTimeInterval(2 * day)),
            item("alpha", "d.md", edited: base.addingTimeInterval(day), added: base.addingTimeInterval(-day)),
        ]
        XCTAssertEqual(ProjectItems.ordered(items, by: .added).map(\.target),
                       ["https://example.com", "a.md", "c.md", "b.md", "d.md"], "newest added first; a tie keeps file order")
        XCTAssertEqual(ProjectItems.ordered(items, by: .edited).map(\.target),
                       ["b.md", "c.md", "d.md", "a.md", "https://example.com"], "as before: newest edit first, undated last")
        XCTAssertEqual(ProjectItems.ordered(items, by: .title).map(\.target),
                       ["c.md", "d.md", "https://example.com", "b.md", "a.md"], "A to Z, any case, 2 before 10; a tie keeps file order")
        XCTAssertEqual(ProjectItemSort.allCases.map(\.title), ["Date Added", "Date Edited", "Title"])
        XCTAssertEqual(ProjectItemSort.standard, .added)
    }

    // MARK: Date Added

    /// The pure list: a project's first order comes from its files' creation dates (undated items
    /// under them, in file order); after that an edit, a save, a rewrite that resets the creation
    /// date, or a move changes nothing; a new item goes on top.
    func testDateAddedIsRecordedOnceAndNothingAboutTheFileMovesIt() throws {
        let path = ProjectFile.path(folder: "Projects/Olto")
        var text = ProjectFile.initial(name: "Olto")
        for (title, target, section) in [("Price", "Work/price.md", ProjectFile.Section.notes),
                                         ("Report", "https://example.com/report", .links),
                                         ("Margin", "Work/margin.md", .notes)] {
            text = ProjectFile.adding(title: title, target: target, section: section, to: text, path: path)
        }
        func sheet(_ path: String, edited: Date, created: Date) -> SheetMeta {
            SheetMeta(path: path, title: (path as NSString).lastPathComponent, excerpt: "", mtime: edited, group: "Work",
                      content: "# x\n\ny", created: created)
        }
        let claudeNote = "Projects/Olto/Claude Code/competitors.md"
        var sheets = ["Work/price.md": sheet("Work/price.md", edited: base, created: base.addingTimeInterval(-10 * day)),
                      "Work/margin.md": sheet("Work/margin.md", edited: base.addingTimeInterval(-day), created: base.addingTimeInterval(-3 * day))]
        var documents = [claudeNote: sheet(claudeNote, edited: base, created: base.addingTimeInterval(-5 * day))]
        var project = Project(folder: "Projects/Olto", text: text,
                              claudeNotes: [Project.File(path: claudeNote, size: 10, modified: base)])
        func list(_ added: [String: Date]?, now: Date) -> [ProjectItem] {
            var library = ProjectItems.Library(sheets: sheets, documents: documents)
            library.sort = .added
            library.added = added
            library.now = now
            return ProjectItems.items(project, library: library)
        }

        let first = list(nil, now: base)
        XCTAssertEqual(first.map(\.target), ["Work/margin.md", claudeNote, "Work/price.md", "https://example.com/report"],
                       "first sight: by creation date, the undated link under them")
        var record = ProjectOrderRecord()
        XCTAssertTrue(record.record(folder: project.folder, dates: first.compactMap { item in item.added.map { (item.target, $0) } }))
        XCTAssertEqual(list(record.added(project.folder), now: base.addingTimeInterval(day)).map(\.target), first.map(\.target),
                       "recorded: the same order")
        let order = first.map(\.target)

        // An edit, a save from the editor and a Mark Up apply all change the text and its date.
        sheets["Work/price.md"]?.mtime = base.addingTimeInterval(2 * day)
        sheets["Work/price.md"]?.content = "# x\n\ny\n\nMore."
        // Claude Code (or any tool) rewrites its note by replacing the file: a new creation date too.
        documents[claudeNote]?.mtime = base.addingTimeInterval(3 * day)
        documents[claudeNote]?.created = base.addingTimeInterval(3 * day)
        var later = list(record.added(project.folder), now: base.addingTimeInterval(4 * day))
        XCTAssertEqual(later.map(\.target), order, "edits and rewrites never move an item")
        XCTAssertNotEqual(ProjectItems.ordered(later, by: .edited).map(\.target), order, "they would under Date Edited")

        // A rename or a move: `project.md` and the record follow.
        project = Project(folder: project.folder, text: ProjectFile.remapping(from: "Work/margin.md", to: "Archive/margin-2027.md",
                                                                               descendants: false, in: project.text, path: path),
                          claudeNotes: project.claudeNotes)
        sheets["Archive/margin-2027.md"] = sheets.removeValue(forKey: "Work/margin.md").map {
            var moved = $0; moved.path = "Archive/margin-2027.md"; return moved
        }
        record.remap(from: "Work/margin.md", to: "Archive/margin-2027.md", descendants: false)
        later = list(record.added(project.folder), now: base.addingTimeInterval(5 * day))
        XCTAssertEqual(later.map(\.target), ["Archive/margin-2027.md"] + order.dropFirst(), "a moved note keeps its place")

        // A note added now goes on top, and stays there once recorded.
        project = Project(folder: project.folder, text: ProjectFile.adding(title: "New", target: "Work/new.md", section: .notes,
                                                                           to: project.text, path: path),
                          claudeNotes: project.claudeNotes)
        sheets["Work/new.md"] = sheet("Work/new.md", edited: base.addingTimeInterval(-30 * day), created: base.addingTimeInterval(-30 * day))
        later = list(record.added(project.folder), now: base.addingTimeInterval(6 * day))
        XCTAssertEqual(later.first?.target, "Work/new.md", "however old the note is, it joined the project now")
        record.record(folder: project.folder, dates: later.compactMap { item in item.added.map { (item.target, $0) } })
        XCTAssertEqual(record.added(project.folder)?["Work/new.md"], base.addingTimeInterval(6 * day))
        XCTAssertEqual(list(record.added(project.folder), now: base.addingTimeInterval(9 * day)).map(\.target), later.map(\.target))
    }

    func testTheRecordNeverRedatesAndFollowsMovesOfNotesFoldersAndProjects() throws {
        var record = ProjectOrderRecord()
        record.record(folder: "Projects/Olto", dates: [("Work/a.md", base), ("Journal.md#2026-11-01", base), ("https://x.com", base)])
        XCTAssertFalse(record.record(folder: "Projects/Olto", dates: [("Work/a.md", base.addingTimeInterval(day))]), "a date is never changed")
        XCTAssertEqual(record.added("Projects/Olto")?["Work/a.md"], base)
        record.setSort(.title, folder: "Projects/Olto")
        record.projects["Projects/Olto"]?.order = ["Work/a.md"]

        record.remap(from: "Work", to: "Office", descendants: true)
        record.remap(from: "Journal.md", to: "Diary.md", descendants: false)
        XCTAssertEqual(Set(record.added("Projects/Olto").map { Array($0.keys) } ?? []), ["Office/a.md", "Diary.md#2026-11-01", "https://x.com"])
        XCTAssertEqual(record.projects["Projects/Olto"]?.order, ["Office/a.md"], "a later manual order follows too")
        record.remap(from: "Projects/Olto", to: "Projects/Olto 2027", descendants: true)
        XCTAssertNil(record.projects["Projects/Olto"])
        XCTAssertEqual(record.sort("Projects/Olto 2027"), .title, "a renamed project keeps its sort")
        XCTAssertEqual(record.added("Projects/Olto 2027")?["Office/a.md"], base)
        // Recorded under the new path meanwhile: the moved (older) date wins.
        record.record(folder: "Projects/Olto 2027", dates: [("Archive/a.md", base.addingTimeInterval(9 * day))])
        record.remap(from: "Office/a.md", to: "Archive/a.md", descendants: false)
        XCTAssertEqual(record.added("Projects/Olto 2027")?["Archive/a.md"], base)
    }

    // MARK: The stored choice

    func testTheDefaultTheStoredChoiceAndOlderOrNewerRecords() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        XCTAssertEqual(try ProjectOrderStore.load(in: root), ProjectOrderRecord(), "no file: an empty record")
        XCTAssertEqual(ProjectOrderRecord().sort("Projects/Any"), .added, "a project that never chose: Date Added")

        var record = ProjectOrderRecord()
        record.setSort(.edited, folder: "Projects/A")
        record.setSort(.title, folder: "Projects/B")
        record.setSort(.added, folder: "Projects/C")
        XCTAssertNil(record.projects["Projects/C"]?.sort, "the default is stored as no choice")
        record.record(folder: "Projects/A", dates: [("n.md", base)])
        try ProjectOrderStore.write(record, in: root)
        let read = try ProjectOrderStore.load(in: root)
        XCTAssertEqual(read, record)
        XCTAssertEqual([read.sort("Projects/A"), read.sort("Projects/B"), read.sort("Projects/C")], [.edited, .title, .added])

        // A choice a later build adds, and keys it adds, read as the default without losing them.
        let url = ProjectOrderStore.url(in: root)
        try Data(#"{"schema":1,"projects":{"Projects/A":{"sort":"manual","order":["n.md"],"added":{}},"Projects/B":{}}}"#.utf8).write(to: url)
        var later = try ProjectOrderStore.load(in: root)
        XCTAssertEqual(later.sort("Projects/A"), .added)
        XCTAssertEqual(later.projects["Projects/A"]?.order, ["n.md"])
        later.record(folder: "Projects/A", dates: [("m.md", base)])
        try ProjectOrderStore.write(later, in: root)
        let reread = try ProjectOrderStore.load(in: root)
        XCTAssertEqual(reread.projects["Projects/A"]?.sort, "manual", "kept through this build's write")
        XCTAssertEqual(reread.projects["Projects/A"]?.order, ["n.md"])

        try Data(#"{"schema":2,"projects":{}}"#.utf8).write(to: url)
        XCTAssertThrowsError(try ProjectOrderStore.load(in: root)) { XCTAssertEqual($0 as? ProjectOrderError, .newerRecord) }
        try Data("not json".utf8).write(to: url)
        XCTAssertThrowsError(try ProjectOrderStore.load(in: root), "never read as empty: every item would be dated again")
    }

    // MARK: The app

    /// A library with an “Olto” project listing two notes (made 10 and 3 days ago) and a link, a
    /// Claude Code note (made 5 days ago) and a note outside it.
    private func makeModel() async throws -> AppModel {
        let folder = "Projects/Olto"
        let notes: [(String, String, TimeInterval)] = [
            ("Work/price.md", "# Price\n\nWhere the price lands.\n", 10),
            ("Work/margin.md", "# Margin\n\nAttach rate.\n", 3),
            ("Work/later.md", "# Later\n\nAn old note added later.\n", 40),
        ]
        let path = ProjectFile.path(folder: folder)
        var text = ProjectFile.initial(name: "Olto")
        text = ProjectFile.adding(title: "Price", target: "Work/price.md", section: .notes, to: text, path: path)
        text = ProjectFile.adding(title: "Report", target: "https://example.com/report", section: .links, to: text, path: path)
        text = ProjectFile.adding(title: "Margin", target: "Work/margin.md", section: .notes, to: text, path: path)
        try write(path, text)
        let now = Date()
        for (path, text, age) in notes {
            try write(path, text)
            try FileManager.default.setAttributes([.creationDate: now.addingTimeInterval(-age * day),
                                                   .modificationDate: now.addingTimeInterval(-age * day)],
                                                  ofItemAtPath: root.appendingPathComponent(path).path)
        }
        let claude = folder + "/Claude Code/competitors.md"
        try write(claude, "# Competitors\n\nWho else sells at this price.\n")
        try FileManager.default.setAttributes([.creationDate: now.addingTimeInterval(-5 * day), .modificationDate: now.addingTimeInterval(-5 * day)],
                                              ofItemAtPath: root.appendingPathComponent(claude).path)
        let support = root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-support")
        addTeardownBlock { try? FileManager.default.removeItem(at: support) }
        let ai = LibraryAIController(requestProvider: { _ in nil }, location: { _ in support.appendingPathComponent("ai/index.json") },
                                     projectSynthesis: ProjectSynthesisController(automatic: false))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") }, libraryAI: ai,
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude.json") }, draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in ai.cancel() }
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        self.window = window
        await model.openLibrary(root, persist: false)
        try await until { model.snapshot.sheets.count >= notes.count && model.project(folder)?.claudeNotes.isEmpty == false }
        await model.refresh()
        return model
    }

    private func write(_ path: String, _ text: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    private func listed(_ model: AppModel) -> [String] {
        model.projectListedItems("Projects/Olto", hidesTrashed: false).map(\.target)
    }

    func testTheAppKeepsTheOrderThroughEditsSavesMarkUpRewritesAndMoves() async throws {
        let model = try await makeModel()
        let folder = "Projects/Olto", claude = folder + "/Claude Code/competitors.md"
        let projectBytes = try Data(contentsOf: root.appendingPathComponent(ProjectFile.path(folder: folder)))
        XCTAssertEqual(model.projectSort(folder), .added, "an unset project: Date Added")
        let order = ["Work/margin.md", claude, "Work/price.md", "https://example.com/report"]
        XCTAssertEqual(listed(model), order, "the first order: by creation date, the link under them")
        let record = try ProjectOrderStore.load(in: root)
        XCTAssertEqual(Set(record.added(folder).map { Array($0.keys) } ?? []), Set(order), "recorded on the first scan")

        // An edit from elsewhere (new text, new date).
        try write("Work/price.md", "# Price\n\nWhere the price lands.\n\nEdited elsewhere.\n")
        await model.refresh()
        XCTAssertEqual(listed(model), order)
        // A save from the editor, and a Mark Up apply (the same path: the editor's text, then a save).
        model.selectedSheet = "Work/margin.md"
        try await until { model.openSheet?.path == "Work/margin.md" }
        let end = (model.editor.text as NSString).length
        model.editor.replace(NSRange(location: end, length: 0), with: "\nTyped.\n", selecting: NSRange(location: end, length: 0))
        model.flushSave()
        let rate = (model.editor.text as NSString).range(of: "Attach rate")
        model.editor.replace(rate, with: "Attach rate, 40%", selecting: NSRange(location: rate.location, length: 0), undoName: "Apply Markup")
        model.flushSave()
        XCTAssertTrue(try String(contentsOf: root.appendingPathComponent("Work/margin.md"), encoding: .utf8).contains("40%"))
        await model.refresh()
        XCTAssertEqual(listed(model), order)
        // Claude Code rewrites its note by replacing the file: a new creation date.
        let url = root.appendingPathComponent(claude)
        let created = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: url.path)[.creationDate] as? Date)
        // Written to a temporary file, then renamed over the note, as many tools save.
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".competitors.md.tmp")
        try Data("# Competitors\n\nWho else sells at this price, rewritten.\n".utf8).write(to: temporary)
        XCTAssertEqual(rename(temporary.path, url.path), 0)
        let recreated = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: url.path)[.creationDate] as? Date)
        XCTAssertGreaterThan(recreated.timeIntervalSince(created), day, "the creation date does not survive an atomic rewrite")
        await model.refresh()
        XCTAssertEqual(listed(model), order, "the record keeps its place")
        XCTAssertNotEqual(ProjectItems.ordered(model.projectItems(folder), by: .edited).map(\.target), order,
                          "Date Edited would have reshuffled it")

        // A rename (move) of a listed note: it keeps its place.
        let margin = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "Work/margin.md" })
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Archive"), withIntermediateDirectories: true)
        await model.refresh()
        model.move(margin, to: "Archive")
        try await until { model.snapshot.contains("Archive/margin.md") }
        XCTAssertEqual(listed(model), ["Archive/margin.md"] + order.dropFirst())
        XCTAssertNotNil(try ProjectOrderStore.load(in: root).added(folder)?["Archive/margin.md"])

        // An old note added now goes on top.
        model.addNoteToProject(folder: folder, notePath: "Work/later.md")
        try await until { model.projectItems(folder).contains { $0.target == "Work/later.md" } }
        XCTAssertEqual(listed(model).first, "Work/later.md")
        XCTAssertNotNil(try ProjectOrderStore.load(in: root).added(folder)?["Work/later.md"], "recorded as it was added")
        let added = listed(model)
        await model.refresh()
        XCTAssertEqual(listed(model), added)

        // The choice: Title, everywhere the list shows; project.md untouched; read again by a new model.
        let beforeSort = try Data(contentsOf: root.appendingPathComponent(ProjectFile.path(folder: folder)))
        model.setProjectSort(folder, .title)
        XCTAssertEqual(model.projectSort(folder), .title)
        XCTAssertEqual(model.projectListedItems(folder, hidesTrashed: false).map(\.title), ["Competitors", "Later", "Margin", "Price", "Report"])
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(ProjectFile.path(folder: folder))), beforeSort,
                       "the sort is never written into project.md")
        XCTAssertNotEqual(beforeSort, projectBytes, "(project.md did change for the move and the add)")
        XCTAssertEqual(try ProjectOrderStore.load(in: root).sort(folder), .title)
        model.setProjectSort(folder, .edited)
        XCTAssertEqual(listed(model).first, claude, "newest edit first, as before (Claude Code's rewrite)")
        model.setProjectSort(folder, .added)
        XCTAssertEqual(listed(model), added, "back to Date Added: the same order as before")
        XCTAssertNil(try ProjectOrderStore.load(in: root).projects[folder]?.sort)
        XCTAssertNil(model.errorMessage)
    }

    /// The rail lists the page's items in the page's order, whatever the sort.
    func testTheRailAndThePageAgree() async throws {
        let model = try await makeModel()
        let folder = "Projects/Olto"
        model.selectScope(.project(folder))
        model.isFocus = false
        model.drawerOpen = false
        model.selectedSheet = "Work/price.md"
        try await until { model.openSheet?.path == "Work/price.md" }
        for sort in ProjectItemSort.allCases {
            model.setProjectSort(folder, sort)
            let rail = try XCTUnwrap(model.projectRail(compact: false))
            let listed = model.projectListedItems(folder, hidesTrashed: false).map(\.id)
            XCTAssertEqual(rail.rows.map(\.id).filter(Set(listed).contains), listed, "\(sort)")
        }
    }

    // MARK: Snapshots

    /// `project-sort-{light,dark}` (the Mac's list column) and `phone-project-sort-light`: the
    /// sort beside “Items”.
    func testSortMenuSnapshots() async throws {
        let model = try await makeModel()
        let folder = "Projects/Olto"
        model.openProject(folder)
        for dark in [false, true] {
            let data = try XCTUnwrap(ProjectSnapshots.view(ProjectColumn(folder: folder).environment(model),
                                                           size: NSSize(width: 340, height: 640), dark: dark))
            let url = try EditorSnapshotTests.write(data, name: "project-sort-\(dark ? "dark" : "light")")
            print("snapshot: \(url.path)")
        }
        model.setProjectSort(folder, .title)
        let phone = try XCTUnwrap(ProjectSnapshots.view(ProjectColumn(folder: folder).environment(model).environment(\.phoneLayout, true),
                                                        size: NSSize(width: 390, height: 760), dark: false))
        let url = try EditorSnapshotTests.write(phone, name: "phone-project-sort-light")
        print("snapshot: \(url.path)")
    }
}
