import AppKit
import SwiftUI
import XCTest

/// The iPhone's navigation on a library shaped like Eddie's (`PhoneFixtureLibrary`: migrated
/// “IM 2026 Thinking”, later builds' files, iCloud conflict copies and placeholders, the container
/// note written again by the phone's build 75). Temp libraries only.
/// `ECPAD_FIXTURE_OUT=<dir>` (`TEST_RUNNER_ECPAD_FIXTURE_OUT` for xcodebuild) also writes the
/// library as the iPhone's container holds it, for the Simulator.
@MainActor
final class PhoneNavigationTests: XCTestCase {
    private var fixture: PhoneFixtureLibrary?

    override func tearDown() {
        fixture?.tearDown()
        fixture = nil
        super.tearDown()
    }

    private func build() async throws -> PhoneFixtureLibrary {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-phone-nav-\(UUID().uuidString)")
        let built = try await PhoneFixtureLibrary.build(root: root)
        fixture = built
        return built
    }

    /// The fixture went through the real migration and then got what came after it; on disk the
    /// phone's debris is there (the Mac has not folded it yet).
    func testTheFixtureIsShapedLikeTheLibrary() async throws {
        let fixture = try await build()
        XCTAssertTrue(fixture.exists(PhoneFixtureLibrary.container), "written again after the migration")
        XCTAssertTrue(fixture.exists(PhoneFixtureLibrary.containerCopy))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.support.appendingPathComponent("Intelligence/" + ProjectMigration.markerName).path), "the marker")
        let snapshot = try LibraryStore(root: fixture.library).scan()
        XCTAssertEqual(snapshot.projects.first { $0.folder == PhoneFixtureLibrary.project }?.status, .active)
        XCTAssertGreaterThanOrEqual(snapshot.root.groups.count, 12)
        XCTAssertGreaterThan(snapshot.pendingDownloads, 0, "placeholders")
        if let out = ProcessInfo.processInfo.environment["ECPAD_FIXTURE_OUT"], !out.isEmpty {
            try fixture.export(to: URL(fileURLWithPath: out))
            print("fixture exported: \(out)")
        }
        try await fixture.reopen()
        let findings = Self.findings(try XCTUnwrap(fixture.model))
        print(findings.joined(separator: "\n"))
        XCTAssertTrue(findings.allSatisfy { !$0.hasPrefix("FINDING") || $0.contains("rows titled") }, findings.joined(separator: "\n"))
    }

    /// The phone's scan: EC Pad's container note (written again, and iCloud's copy of it) and its
    /// own files' copies are not notes; a copy of a whole project folder is its own project, named
    /// by its folder; a note's conflict copy stays (it is the writer's text).
    func testTheScanHidesEcPadsFiles() async throws {
        let fixture = try await build()
        let snapshot = try LibraryStore(root: fixture.library).scan()
        let paths = Set(snapshot.sheets.map(\.path))
        XCTAssertFalse(paths.contains(PhoneFixtureLibrary.container))
        XCTAssertFalse(paths.contains(PhoneFixtureLibrary.containerCopy))
        XCTAssertEqual(Set(snapshot.returnedContainers.map(\.path)), [PhoneFixtureLibrary.container, PhoneFixtureLibrary.containerCopy])
        XCTAssertTrue(paths.contains(PhoneFixtureLibrary.therapyCopy), "the writer's copy stays")
        XCTAssertFalse(paths.contains { LibraryFiles.isOwnFile(($0 as NSString).lastPathComponent) && $0.hasPrefix("Projects/") })
        XCTAssertFalse(snapshot.root.groups.contains { $0.name == ProjectFile.folder }, "nothing of Projects/ is a folder")
        let thinking = try XCTUnwrap(snapshot.root.groups.first { $0.name == PhoneFixtureLibrary.thinking })
        XCTAssertEqual(thinking.total, snapshot.sheets.filter { $0.group.hasPrefix(PhoneFixtureLibrary.thinking) }.count, "counts without the containers")
        let project = try XCTUnwrap(snapshot.projects.first { $0.folder == PhoneFixtureLibrary.project })
        XCTAssertEqual(project.files.map(\.name), ["numbers.csv"], "project 2.md, AI Doc 2.md, CLAUDE 2.md are EC Pad's")
        XCTAssertEqual(snapshot.projects.map(\.folder).sorted(), ["Projects/Home Renovation", PhoneFixtureLibrary.project,
                                                                  PhoneFixtureLibrary.conflictProject, "Projects/Pad Launch", "Projects/Reading List"])
        XCTAssertEqual(Project.displayName(folder: PhoneFixtureLibrary.conflictProject, among: snapshot.projects), "IM 2026 Thinking 2")
        XCTAssertEqual(Project.displayName(folder: PhoneFixtureLibrary.project, among: snapshot.projects), "IM 2026 Thinking")
        XCTAssertEqual(Project.displayName(folder: "Projects/Reading List", among: snapshot.projects), "Reading List", "a placeholder project.md")
    }

    /// Every list shows each note once: a pinned note only under Pinned, Claude's notes only in
    /// “Written by Claude” (All Notes and folders), never two rows drawn selected.
    func testEveryNoteIsListedOnce() async throws {
        let fixture = try await build()
        try await fixture.reopen()
        let model = try XCTUnwrap(fixture.model)
        for scope in [NoteScope.all, .folder(PhoneFixtureLibrary.thinking), .folder("Therapy")] {
            model.selectScope(scope)
            let list = model.noteList()
            let open = list.order(claudeOpen: true)
            XCTAssertEqual(open.count, Set(open).count, "\(scope): every note once")
            XCTAssertEqual(Set(open), Set(model.scopedSheets.map(\.path)), "\(scope): and none left out")
            XCTAssertTrue(Set(list.pinned.map(\.path)).isDisjoint(with: list.sections.flatMap(\.sheets).map(\.path)))
        }
        model.selectScope(.all)
        var list = model.noteList()
        XCTAssertEqual(list.pinned.map(\.path).sorted(), [PhoneFixtureLibrary.journal, PhoneFixtureLibrary.therapy, PhoneFixtureLibrary.pinnedThoughts].sorted())
        XCTAssertEqual(list.claude.map(\.path), [PhoneFixtureLibrary.claudeThoughts])
        XCTAssertFalse(list.sections.flatMap(\.sheets).contains { $0.path == PhoneFixtureLibrary.claudeThoughts })
        XCTAssertEqual(list.order(claudeOpen: false).count + 1, list.order(claudeOpen: true).count, "collapsed by default")
        XCTAssertFalse(model.claudeSectionOpen)
        XCTAssertEqual(list.copies, [PhoneFixtureLibrary.therapyCopy])
        model.selectScope(.folder(PhoneFixtureLibrary.thinking))
        list = model.noteList()
        XCTAssertEqual(list.claude.map(\.path), [PhoneFixtureLibrary.claudeThoughts], "a folder's list too")
        // One row per path, so one selected row.
        model.selectedSheet = PhoneFixtureLibrary.pinnedThoughts
        model.selectScope(.all)
        XCTAssertEqual(model.noteList().order(claudeOpen: true).filter { $0 == PhoneFixtureLibrary.pinnedThoughts }.count, 1)
    }

    /// A project's rows: one per target; Claude's note under Drafts only; the second line is the
    /// first words, the folder only where it is not the project's usual one; an empty note is
    /// “New Note”; Suggested never repeats a row.
    func testProjectRowsReadApart() async throws {
        let fixture = try await build()
        try await fixture.reopen()
        let model = try XCTUnwrap(fixture.model)
        let folder = PhoneFixtureLibrary.project
        let all = model.projectItems(folder)
        XCTAssertEqual(all.count, Set(all.map(\.target)).count)
        let sections = model.projectSections(folder)
        XCTAssertEqual(sections.drafts.map(\.target), [PhoneFixtureLibrary.claudeThoughts])
        XCTAssertFalse(sections.items.contains { $0.target == PhoneFixtureLibrary.claudeThoughts })
        let common = ProjectItems.commonFolder(all)
        XCTAssertEqual(common, PhoneFixtureLibrary.thinking)
        let lines = sections.items.map { ($0.target, ProjectItems.secondLine($0, common: common, withDate: false)) }
        for (target, line) in lines where target.hasPrefix(PhoneFixtureLibrary.thinking + "/") && !target.contains("/Sub/") {
            XCTAssertFalse(line.contains(PhoneFixtureLibrary.thinking), "\(target): \(line)")
        }
        let same = PhoneFixtureLibrary.sameHeading.compactMap { target in lines.first { $0.0 == target }?.1 }
        XCTAssertEqual(same.count, 3)
        XCTAssertEqual(Set(same).count, 3, "the same title, different second lines: \(same)")
        XCTAssertEqual(lines.first { $0.0 == "Work/plan.md" }?.1, "Ship the editor, then the phone. · Work")
        XCTAssertEqual(lines.first { $0.0 == PhoneFixtureLibrary.thinking + "/Sub/notes-from-call.md" }?.1,
                       "They liked the plain files. · IM 2026 Thinking › Sub")
        XCTAssertEqual(sections.items.first { $0.target == PhoneFixtureLibrary.thinking + "/untitled.md" }?.title, NoteRowText.emptyTitle)
        let phone = try XCTUnwrap(sections.items.first { $0.target == PhoneFixtureLibrary.thinking + "/pricing.md" })
        XCTAssertTrue(ProjectItems.secondLine(phone, common: common, withDate: true).hasSuffix(" · One price, no tiers."), "the iPhone: the date first")
    }

    /// The Mac folds EC Pad's container note when it comes back (and iCloud's copy): its Material
    /// joins the project once, the notes go to the Trash; again, nothing is listed twice.
    func testAReturnedContainerIsFoldedOnTheMac() async throws {
        let fixture = try await build()
        try await fixture.reopen()
        let model = try XCTUnwrap(fixture.model)
        try await fixture.until { !fixture.exists(PhoneFixtureLibrary.container) && !fixture.exists(PhoneFixtureLibrary.containerCopy) }
        let file = ProjectFile.path(folder: PhoneFixtureLibrary.project)
        var entries = ProjectFile.parse(try fixture.read(file), path: file).entries.map(\.target)
        XCTAssertEqual(entries.filter { $0 == PhoneFixtureLibrary.thinking + "/customers.md" }.count, 1, "listed once")
        XCTAssertTrue(entries.contains("https://example.com/market"))
        XCTAssertTrue(model.snapshot.trash.contains { ($0.path as NSString).lastPathComponent.hasPrefix("im-2026-thinking") }, "in the Trash, recoverable")
        let count = entries.count
        // The phone writes it once more: folded again, nothing listed twice.
        try fixture.write(PhoneFixtureLibrary.container, PhoneFixtureLibrary.containerText + "\n- [Risks](risks.md)\n")
        await model.refresh()
        try await fixture.until { !fixture.exists(PhoneFixtureLibrary.container) }
        entries = ProjectFile.parse(try fixture.read(file), path: file).entries.map(\.target)
        XCTAssertEqual(entries.count, count, "risks.md was listed already: idempotent")
        XCTAssertEqual(entries.count, Set(entries).count)
    }

    /// The iPhone opens at the root every cold launch: the last note is loaded, not pushed; a
    /// note opened afterwards (a row, a Shortcut, the mic) is pushed over it.
    func testTheIPhoneOpensAtTheRoot() async throws {
        let fixture = try await build()
        let model = try XCTUnwrap(fixture.model)
        let key = "ecpad.lastSheet"
        let saved = UserDefaults.standard.string(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        UserDefaults.standard.set(PhoneFixtureLibrary.therapy, forKey: key)
        model.usesPhoneStack = true
        model.phonePath = []
        try await fixture.reopen()
        try await fixture.until { model.openSheet?.path == PhoneFixtureLibrary.therapy }
        XCTAssertEqual(model.phonePath, [], "the Home root")
        XCTAssertTrue(model.showsHome)
        XCTAssertEqual(model.sidebarSelection, .home)
        XCTAssertEqual(model.openSheet?.path, PhoneFixtureLibrary.therapy, "Home leaves the restored note in detail")
        model.selectedSheet = "Work/plan.md"
        try await fixture.until { model.openSheet?.path == "Work/plan.md" }
        XCTAssertEqual(model.phonePath, [.detail], "a note opened afterwards is pushed")
        model.phonePath = []
        model.openProject(PhoneFixtureLibrary.conflictProject)
        model.phoneChose(.scope(.project(PhoneFixtureLibrary.conflictProject)))
        XCTAssertEqual(model.phonePath, [.list])
        XCTAssertEqual(model.scopeTitle, "IM 2026 Thinking 2", "the list's title (the note's back button) tells the copy apart")
    }

    /// What a reader of the lists would trip over: rows listed twice, rows that read the same,
    /// EC Pad's own files shown as notes.
    static func findings(_ model: AppModel) -> [String] {
        var out: [String] = []
        let saved = model.scope
        defer { model.selectScope(saved) }
        for scope in [NoteScope.all, .folder(PhoneFixtureLibrary.thinking), .folder("Therapy")] {
            model.selectScope(scope)
            let paths = model.pinnedSheets.map(\.path) + model.recentSections().flatMap(\.sheets).map(\.path)
            let twice = Dictionary(grouping: paths, by: { $0 }).filter { $0.value.count > 1 }.keys.sorted()
            if !twice.isEmpty { out.append("FINDING \(model.scopeTitle): listed twice \(twice)") }
            let titles = Dictionary(grouping: model.scopedSheets, by: \.title).filter { $0.value.count > 1 }
            for (title, sheets) in titles.sorted(by: { $0.key < $1.key }) {
                out.append("FINDING \(model.scopeTitle): \(sheets.count) rows titled “\(title)” (\(sheets.map(\.path)))")
            }
            let own = model.scopedSheets.filter { LibraryFiles.isOwnFile(($0.path as NSString).lastPathComponent) || $0.content.contains(ProjectLinks.materialHeading) }
            if !own.isEmpty { out.append("FINDING \(model.scopeTitle): EC Pad's files as notes \(own.map(\.path))") }
        }
        for project in model.sidebarProjects {
            let items = model.projectItems(project.folder)
            let common = ProjectItems.commonFolder(items)
            let subtitles = Dictionary(grouping: items, by: { ProjectItems.secondLine($0, common: common, withDate: false) }).mapValues(\.count).filter { $0.value > 2 }
            for (subtitle, count) in subtitles { out.append("FINDING project \(project.name): \(count) rows with the second line “\(subtitle)”") }
            let titles = Dictionary(grouping: items, by: \.title).filter { $0.value.count > 1 }
            for (title, rows) in titles { out.append("FINDING project \(project.name): \(rows.count) rows titled “\(title)”") }
            let files = items.filter { $0.type == .file && LibraryFiles.isOwnFile(($0.target as NSString).lastPathComponent) }
            if !files.isEmpty { out.append("FINDING project \(project.name): EC Pad's files as items \(files.map(\.target))") }
        }
        out.append("projects: \(model.sidebarProjects.map(\.name))")
        out.append("folders: \(model.visibleFolderRows().map(\.folder.path))")
        return out
    }
}
