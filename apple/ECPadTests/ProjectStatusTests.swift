import XCTest

/// A project's status (idea · active · on hold · done): `Status: …` under its title in
/// `project.md`, read and written without touching the rest; the sidebar puts on-hold and done
/// projects at the bottom.
@MainActor
final class ProjectStatusTests: XCTestCase {
    func testTheStatusLineReadsAndWrites() {
        let path = "Projects/Deal/project.md"
        var text = "# Deal\n\nRaising the round.\n\n## Notes\n- [A](../../a.md)\n"
        XCTAssertNil(ProjectFile.parse(text, path: path).status)
        text = ProjectFile.settingStatus(.active, in: text)
        XCTAssertEqual(text, "# Deal\n\nStatus: active\n\nRaising the round.\n\n## Notes\n- [A](../../a.md)\n")
        var parsed = ProjectFile.parse(text, path: path)
        XCTAssertEqual(parsed.status, .active)
        XCTAssertEqual(parsed.description, "Raising the round.", "the status line is not the description")
        XCTAssertEqual(parsed.entries.count, 1)
        text = ProjectFile.settingStatus(.onHold, in: text)
        XCTAssertTrue(text.contains("Status: on hold\n"))
        parsed = ProjectFile.parse(text, path: path)
        XCTAssertEqual(parsed.status, .onHold)
        XCTAssertEqual(ProjectFile.settingStatus(nil, in: text), "# Deal\n\nRaising the round.\n\n## Notes\n- [A](../../a.md)\n")
        XCTAssertEqual(ProjectFile.settingStatus(.idea, in: "# New\n"), "# New\n\nStatus: idea\n")
        XCTAssertEqual(ProjectStatus(text: " On-Hold "), .onHold)
        XCTAssertEqual(ProjectStatus(text: "DONE"), .done)
        XCTAssertNil(ProjectStatus(text: "maybe"))
        XCTAssertNil(ProjectFile.parse("# D\n\n## Notes\nStatus: done\n", path: path).status, "only under the title")
    }

    /// The chip and menu say “On Hold”; the file keeps the lowercase word it parses (2026-11-14).
    func testTheChipShowsADisplayTitleAndTheFileKeepsItsWord() {
        XCTAssertEqual(ProjectStatus.allCases.map(\.displayTitle), ["Idea", "Active", "On Hold", "Done"])
        XCTAssertEqual(ProjectStatus.allCases.map(\.title), ["idea", "active", "on hold", "done"])
        for status in ProjectStatus.allCases {
            XCTAssertEqual(ProjectStatus(text: status.displayTitle), status, "a hand-typed display title still parses")
            XCTAssertTrue(ProjectFile.settingStatus(status, in: "# P\n").contains("Status: \(status.title)\n"))
        }
    }

    func testTheSidebarPutsRestingProjectsLast() {
        let projects = [("Alpha", "done"), ("Beta", nil), ("Gamma", "on hold"), ("Delta", "active"), ("Echo", "idea")].map { name, status in
            Project(folder: "Projects/" + name, text: "# \(name)\n" + (status.map { "\nStatus: \($0)\n" } ?? ""))
        }
        XCTAssertEqual(ProjectStatus.sorted(projects).map(\.name), ["Beta", "Delta", "Echo", "Gamma", "Alpha"])
        XCTAssertTrue(ProjectStatus.done.isResting && ProjectStatus.onHold.isResting && !ProjectStatus.idea.isResting)
    }

    /// 2026-11-18 (“Projects in the sidebar should be sorted by date last edited”): newest edit
    /// first within each status group; no date after a date; equal or missing dates keep the
    /// given (scan, by name) order.
    func testTheSidebarPutsTheMostRecentlyEditedFirstWithinEachStatus() {
        let day = { (n: Double) in Date(timeIntervalSince1970: 1_800_000_000 + n * 86_400) }
        let rows: [(String, String?, Date?)] = [
            ("Alpha", nil, day(1)), ("Beta", nil, day(3)), ("Gamma", "done", day(9)), ("Delta", "on hold", day(5)),
            ("Echo", "active", nil), ("Foxtrot", nil, day(3)), ("Golf", "done", day(2)), ("Hotel", nil, nil),
        ]
        let projects = rows.map { name, status, _ in
            Project(folder: "Projects/" + name, text: "# \(name)\n" + (status.map { "\nStatus: \($0)\n" } ?? ""))
        }
        let dates = Dictionary(uniqueKeysWithValues: rows.map { ("Projects/" + $0.0, $0.2) })
        XCTAssertEqual(ProjectStatus.sorted(projects) { dates[$0.folder] ?? nil }.map(\.name),
                       ["Beta", "Foxtrot", "Alpha", "Echo", "Hotel", "Delta", "Gamma", "Golf"])
        XCTAssertEqual(ProjectStatus.sorted(projects).map(\.name), ["Alpha", "Beta", "Echo", "Foxtrot", "Hotel", "Delta", "Gamma", "Golf"],
                       "with no dates the order is the given one within each status")
        var asked = 0
        _ = ProjectStatus.sorted(projects) { _ in asked += 1; return nil }
        XCTAssertEqual(asked, projects.count, "each project's date is asked once, not per comparison")
    }

    /// What counts as an edit: `project.md`, the files beside it, Claude Code's notes, the notes it
    /// lists and My Doc once it holds more than the title line written when the project first opens.
    func testLastEditedCountsTheWritersChangesOnly() {
        let day = { (n: Double) in Date(timeIntervalSince1970: 1_800_000_000 + n * 86_400) }
        let folder = "Projects/Deal"
        func project(files: [Date] = [], claude: [Date] = [], modified: Date? = day(1)) -> Project {
            Project(folder: folder, text: "# Deal\n",
                    files: files.enumerated().map { .init(path: folder + "/f\($0.offset).pdf", size: 1, modified: $0.element) },
                    claudeNotes: claude.enumerated().map { .init(path: folder + "/Claude Code/c\($0.offset).md", size: 1, modified: $0.element) },
                    modified: modified, synthesisModified: day(30))
        }
        func myDoc(_ text: String, _ date: Date) -> SheetMeta {
            SheetMeta(path: folder + "/My Doc.md", title: "Deal", excerpt: "", mtime: date, group: folder, content: text)
        }
        XCTAssertEqual(project().lastEdited(listed: [], myDoc: nil), day(1), "project.md alone")
        XCTAssertNil(project(modified: nil).lastEdited(listed: [], myDoc: nil))
        XCTAssertEqual(project().lastEdited(listed: [day(4), day(2)], myDoc: nil), day(4), "a listed note")
        XCTAssertEqual(project(files: [day(5)]).lastEdited(listed: [day(4)], myDoc: nil), day(5), "a file beside it")
        XCTAssertEqual(project(claude: [day(6)]).lastEdited(listed: [day(4)], myDoc: nil), day(6), "a Claude Code note")
        XCTAssertEqual(project().lastEdited(listed: [], myDoc: myDoc("# Deal\n\nTerms.\n", day(7))), day(7), "My Doc, written in")
        XCTAssertEqual(project().lastEdited(listed: [], myDoc: myDoc(ProjectMasterDocs.initialMyDoc(name: "Deal"), day(8))), day(1),
                       "the title line EC Pad writes when the project first opens is not an edit")
        XCTAssertEqual(project().lastEdited(listed: [], myDoc: nil), day(1), "AI Doc (synthesisModified, day 30) never counts")
    }

    /// The real scan: dates come from disk; EC Pad's own files (AI Doc, CLAUDE.md, Highlights.md,
    /// `.history/`) do not move a project, and opening one (which writes My Doc's title line) does not.
    func testTheSidebarOrderComesFromTheLibraryAndOpeningDoesNotMoveIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-project-edited-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let base = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 30 * 86_400).rounded(.down))
        let day = { (n: Double) in base.addingTimeInterval(n * 86_400) }
        func write(_ path: String, _ text: String, _ date: Date) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
        func date(_ path: String, _ date: Date) throws {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: root.appendingPathComponent(path).path)
        }
        try write("Work/alpha.md", "# Alpha note\n", day(5))
        try ProjectPageTests.writeProject(root, name: "Alpha", entries: [("Work/alpha.md", .notes)])
        try ProjectPageTests.writeProject(root, name: "Beta")
        try ProjectPageTests.writeProject(root, name: "Gamma")
        try ProjectPageTests.writeProject(root, name: "Delta")
        for (name, n) in [("Alpha", 1.0), ("Beta", 2), ("Gamma", 3), ("Delta", 4)] { try date("Projects/\(name)/project.md", day(n)) }
        try write("Projects/Gamma/brief.pdf", "%PDF", day(6))
        for own in ["AI Doc.md", "CLAUDE.md", "Highlights.md", ".history/AI Doc/1.md"] { try write("Projects/Beta/" + own, "# Own\n", day(20)) }
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in root.appendingPathComponent(".s/c.json") },
                             pinsURL: { _ in root.appendingPathComponent(".s/p.json") }, journalURL: { _ in root.appendingPathComponent(".s/j.json") },
                             claudeNotesURL: { _ in root.appendingPathComponent(".s/claude.json") }, draftsURL: { _ in root.appendingPathComponent(".s/drafts") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        await model.openLibrary(root, persist: false)
        for _ in 0..<300 where model.projects.count < 4 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.sidebarProjects.map(\.name), ["Gamma", "Alpha", "Delta", "Beta"])
        XCTAssertEqual(model.projectUpdated("Projects/Alpha"), day(5), "its listed note")
        XCTAssertEqual(model.projectUpdated("Projects/Beta"), day(2), "EC Pad's own files never count")
        model.openProject("Projects/Delta")
        XCTAssertEqual(model.projectMyDoc("Projects/Delta")?.content, ProjectMasterDocs.initialMyDoc(name: "Delta"), "opening wrote My Doc's title line")
        XCTAssertEqual(model.sidebarProjects.map(\.name), ["Gamma", "Alpha", "Delta", "Beta"], "opening a project does not move it")
        model.setProjectStatus("Projects/Gamma", status: .onHold)
        XCTAssertEqual(model.sidebarProjects.map(\.name), ["Alpha", "Delta", "Beta", "Gamma"], "on hold still sits at the bottom")
    }

    func testStatusMenuWritesProjectMd() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-project-status-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try ProjectPageTests.writeProject(root, name: "Deal")
        try ProjectPageTests.writeProject(root, name: "Archive")
        try Data("# Note\n".utf8).write(to: root.appendingPathComponent("note.md"))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in root.appendingPathComponent(".s/c.json") },
                             pinsURL: { _ in root.appendingPathComponent(".s/p.json") }, journalURL: { _ in root.appendingPathComponent(".s/j.json") },
                             claudeNotesURL: { _ in root.appendingPathComponent(".s/claude.json") }, draftsURL: { _ in root.appendingPathComponent(".s/drafts") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        await model.openLibrary(root, persist: false)
        for _ in 0..<300 where model.projects.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.sidebarProjects.map(\.name), ["Archive", "Deal"])
        model.setProjectStatus("Projects/Archive", status: .done)
        XCTAssertEqual(model.sidebarProjects.map(\.name), ["Deal", "Archive"])
        let text = try String(contentsOf: root.appendingPathComponent("Projects/Archive/project.md"), encoding: .utf8)
        XCTAssertEqual(text, "# Archive\n\nStatus: done\n")
        XCTAssertEqual(model.projectSynthesisInput("Projects/Archive")?.status, "done")
        model.setProjectStatus("Projects/Deal", status: .active)
        model.openProject("Projects/Deal")
        let url = try EditorSnapshotTests.write(XCTUnwrap(ProjectSnapshots.window(model, dark: false)), name: "sidebar-project-status-light")
        print("snapshot: \(url.path)")
    }
}
