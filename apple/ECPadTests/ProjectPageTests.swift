import AppKit
import UniformTypeIdentifiers
import SwiftUI
import XCTest

/// Projects (`Projects/<name>/project.md`): hidden from folders, lists, search and the AI index;
/// membership (add, remove, move between projects), links kept valid on move, rename, Trash and
/// restore; files copied in and their text read; the page's model and its offscreen snapshots.
@MainActor
final class ProjectPageTests: XCTestCase {
    private var root: URL!
    private var window: NSWindow?
    private var scopeSuite: String!
    private var scopeDefaults: UserDefaults!

    /// Pages by URL; anything else fails like a dead link.
    struct FakeFetcher: WebFetching {
        var pages: [String: WebPage]
        func page(_ url: URL) async throws -> WebPage {
            guard let page = pages[url.absoluteString] else { throw URLError(.badServerResponse) }
            return page
        }
    }

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-project-\(UUID().uuidString)")
        scopeSuite = "ec-project-scope-\(UUID().uuidString)"
        scopeDefaults = UserDefaults(suiteName: scopeSuite)!
    }

    override func tearDown() {
        window?.close()
        window = nil
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: support)
        scopeDefaults.removePersistentDomain(forName: scopeSuite)
        super.tearDown()
    }

    /// Drafts and the Claude-written ledger, outside the library.
    private var support: URL { root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-support") }

    nonisolated static let deal = "Projects/Deal"

    /// `Projects/<name>/project.md` listing `entries` (target, section) in `root`.
    nonisolated static func writeProject(_ root: URL, name: String, entries: [(String, ProjectFile.Section)] = [], description: String = "") throws {
        let folder = ProjectFile.folder + "/" + name
        let path = ProjectFile.path(folder: folder)
        var text = ProjectFile.initial(name: name) + (description.isEmpty ? "" : "\n\(description)\n")
        for (target, section) in entries {
            let title = ((target as NSString).lastPathComponent as NSString).deletingPathExtension.capitalized
            let label = section == .files ? (target as NSString).lastPathComponent : section == .links ? ProjectLinks.webTitle(target) : title
            text = ProjectFile.adding(title: label, target: target,
                                      section: section, to: text, path: path)
        }
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// A library with a "Deal" project listing two notes of the Work folder and a web page, an
    /// empty "Launch" project, a note elsewhere and a synced meeting.
    private func makeModel(extra: [(String, ProjectFile.Section)] = [], suggesting: String? = nil) async throws -> AppModel {
        let files: [(String, String, TimeInterval)] = [
            ("Work/kickoff.md", "# Kickoff\n\nFirst call.", 3_600),
            ("Work/numbers.md", "# Numbers\n\nRevenue 10m.", 60),
            ("elsewhere.md", "# Elsewhere\n\nAn older note with the history.", 86_400),
            ("Granola/Team/standup.md", "# Standup\n\nA synced meeting about the deal.", 2 * 86_400),
        ]
        try Self.writeProject(root, name: "Deal", entries: [("Work/kickoff.md", .notes), ("Work/numbers.md", .notes),
                                                            ("https://example.com/report", .links)] + extra)
        try Self.writeProject(root, name: "Launch")
        let now = Date()
        for (path, text, age) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        }
        // `suggesting`: the reading model answers every project suggestion with that project.
        let reply = suggesting.map { #"{"projects":[{"name":"\#($0)","reason":"r"}]}"# }
        let ai = LibraryAIController(requestProvider: reply.map { reply in { role in role == .reading ? { _, _ in reply } : nil } },
                                     location: { _ in self.support.appendingPathComponent("ai/index.json") })
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in self.root.appendingPathComponent("support/connections.json") },
                             libraryAI: ai,
                             pinsURL: { _ in self.root.appendingPathComponent("support/pins.json") },
                             journalURL: { _ in self.root.appendingPathComponent("support/journal.json") },
                             claudeNotesURL: { _ in self.support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in self.support.appendingPathComponent("drafts") },
                             projectSuggestions: ProjectSuggestionController(delay: .milliseconds(10)),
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
        XCTAssertEqual(model.projects.map(\.name), ["Deal", "Launch"])
        return model
    }

    private func project(_ model: AppModel, _ folder: String = ProjectPageTests.deal) throws -> String {
        try read(ProjectFile.path(folder: folder))
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    private func read(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func testSimplifiedProjectPageVisibilityRules() {
        let note = ProjectItem(type: .note, title: "Note", target: "note.md", subtitle: "", date: nil)
        let link = ProjectItem(type: .link, title: "Link", target: "https://example.com", subtitle: "", date: nil)
        XCTAssertFalse(ProjectPagePresentation(items: [], sheets: []).showsAIDoc)
        XCTAssertFalse(ProjectPagePresentation(items: [link], sheets: []).showsAIDoc)
        XCTAssertFalse(ProjectPagePresentation(items: [note], sheets: [
            SheetMeta(path: "note.md", title: "Note", excerpt: "", mtime: .now, group: "", content: "  \n")
        ]).showsAIDoc)
        XCTAssertTrue(ProjectPagePresentation(items: [note], sheets: [
            SheetMeta(path: "note.md", title: "Note", excerpt: "Words", mtime: .now, group: "", content: "Words")
        ]).showsAIDoc)
        XCTAssertFalse(ProjectPagePresentation(items: [note], sheets: []).showsReadAll)
        XCTAssertTrue(ProjectPagePresentation(items: [note, note], sheets: []).showsReadAll)
        var research = link
        research.kind = .research
        XCTAssertFalse(ProjectPagePresentation(items: [note], sheets: []).showsKindFilters)
        XCTAssertTrue(ProjectPagePresentation(items: [note, research], sheets: []).showsKindFilters)
        XCTAssertTrue(ProjectPagePresentation(items: [note], sheets: [], selectedKind: .data).showsKindFilters)
        XCTAssertFalse(ProjectPagePresentation(items: [note], sheets: []).showsTagFilters)
        XCTAssertTrue(ProjectPagePresentation(items: [note], sheets: [], people: [
            ProjectPerson(name: "Ana", reason: "Buyer"), ProjectPerson(name: "Ben", reason: "Seller")
        ]).showsTagFilters)
        XCTAssertTrue(ProjectPagePresentation(items: [note], sheets: [], selectedTag: "Urgent").showsTagFilters)
    }

    func testDisplayedItemsAndSubtitleUseTheSameFilteredArray() {
        let visible = ProjectItem(type: .note, title: "Visible", target: "visible.md", subtitle: "")
        let myDoc = ProjectItem(type: .note, title: "My Doc", target: "chosen.md", subtitle: "")
        let aiDoc = ProjectItem(type: .note, title: "AI Doc", target: "Projects/Deal/AI Doc.md", subtitle: "")
        let draft = ProjectItem(type: .note, title: "Draft", target: "draft.md", subtitle: "")
        let displayed = ProjectColumn.listedItems([visible, myDoc, aiDoc, draft], hidesTrashed: false,
                                                  myDocPath: "chosen.md", aiDocPath: "Projects/Deal/AI Doc.md",
                                                  claudeWritten: { $0 == "draft.md" })
        XCTAssertEqual(displayed.map(\.title), ["Visible"])
        XCTAssertEqual(ProjectPagePresentation(items: displayed, sheets: []).itemCount, displayed.count)
        XCTAssertEqual(ProjectColumn.countLine(items: displayed.count, updated: nil, now: .now), "1 item")
    }

    /// Waits for the rescan that follows a write to show `path` with `text` in it.
    private func waitForSnapshot(_ model: AppModel, _ path: String, containing text: String) async throws {
        for _ in 0..<300 where model.snapshot.sheets.first(where: { $0.path == path })?.content.contains(text) != true {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testProjectsAreHiddenFromFoldersListsSearchAndTheIndex() async throws {
        // A note of the writer's own in a folder named Projects stays a note; CLAUDE.md and AI Doc.md are EC Pad's.
        let model = try await makeModel()
        try Data("# Loose\n\nMine.".utf8).write(to: root.appendingPathComponent("Projects/loose.md"))
        try Data("# AI Doc\n\nClaude's.".utf8).write(to: root.appendingPathComponent("Projects/Deal/AI Doc.md"))
        try Data("Mine too.".utf8).write(to: root.appendingPathComponent("Projects/Deal/CLAUDE.md"))
        await model.refresh()
        XCTAssertEqual(model.snapshot.root.groups.map(\.name), ["Granola", "Projects", "Work"], "Projects shows only for the loose note")
        XCTAssertEqual(model.snapshot.root.groups.first { $0.name == "Projects" }?.groups.map(\.name), [], "no project folder is a folder")
        XCTAssertFalse(model.snapshot.sheets.contains { $0.path.hasPrefix("Projects/Deal/") }, "project.md is not a note")
        XCTAssertTrue(model.snapshot.contains("Projects/loose.md"))
        XCTAssertTrue(model.snapshot.search("Deal").allSatisfy { !$0.sheet.path.hasPrefix("Projects/Deal") })
        let deal = try XCTUnwrap(model.project(Self.deal))
        XCTAssertTrue(deal.hasSynthesis)
        XCTAssertTrue(deal.files.isEmpty, "CLAUDE.md, project.md and AI Doc.md are not listed")
        XCTAssertFalse(model.projectItems(Self.deal).contains { $0.title.contains("AI Doc") })

        // A new project: opening it creates My Doc as a real note, but nothing in the Folders list.
        model.newProject()
        model.prompt?.action("Big Plan")
        // The project can appear (a rescan) a moment before it is opened, which writes My Doc: wait for both.
        try await until { model.project("Projects/Big Plan") != nil && model.showsProject == "Projects/Big Plan" }
        XCTAssertEqual(try read("Projects/Big Plan/project.md"), "# Big Plan\n")
        XCTAssertTrue(try read("Projects/Big Plan/CLAUDE.md").contains(ProjectClaudeFile.startMarker + "\n# Big Plan"))
        XCTAssertEqual(try read("Projects/Big Plan/My Doc.md"), "# Big Plan\n")
        XCTAssertTrue(model.snapshot.contains("Projects/Big Plan/My Doc.md"))
        XCTAssertFalse(model.isClaudeWritten("Projects/Big Plan/My Doc.md"))
        XCTAssertTrue(model.snapshot.search("Big Plan").contains { $0.sheet.path == "Projects/Big Plan/My Doc.md" })
        XCTAssertEqual(model.showsProject, "Projects/Big Plan", "made and shown")
        XCTAssertFalse(model.snapshot.root.groups.contains { $0.name == "Big Plan" })

        // A trashed project's project.md is not a note in the Trash either.
        model.trashProject(try XCTUnwrap(model.project("Projects/Big Plan")))
        try await until { model.project("Projects/Big Plan") == nil }
        XCTAssertFalse(model.snapshot.trash.contains { $0.path.hasSuffix("project.md") })
        XCTAssertNil(model.errorMessage)
    }

    func testMembershipAddRemoveAndMoveBetweenProjects() async throws {
        let model = try await makeModel()
        XCTAssertEqual(model.projectNotes(in: Self.deal).map(\.path), ["Work/kickoff.md", "Work/numbers.md"], "oldest edit first")
        XCTAssertEqual(model.projects(containing: "Work/kickoff.md").map(\.name), ["Deal"])
        XCTAssertTrue(model.canAddToProject(path: "elsewhere.md", folder: Self.deal))
        XCTAssertFalse(model.canAddToProject(path: "Work/kickoff.md", folder: Self.deal), "already listed")
        XCTAssertFalse(model.canAddToProject(path: "missing.md", folder: Self.deal))

        model.addNoteToProject(folder: Self.deal, notePath: "elsewhere.md")
        model.addNoteToProject(folder: Self.deal, notePath: "elsewhere.md")
        model.addMeetingToProject(folder: Self.deal, entry: GranolaLedger.Entry(path: "Granola/Team/standup.md", hash: "h", title: "Standup", date: Date()))
        let text = try project(model)
        XCTAssertTrue(text.contains("## Notes\n- [Kickoff](../../Work/kickoff.md)\n- [Numbers](../../Work/numbers.md)\n- [Elsewhere](../../elsewhere.md)\n"), text)
        XCTAssertTrue(text.contains("## Meetings\n- [Standup](../../Granola/Team/standup.md)\n"), text)
        XCTAssertEqual(text.components(separatedBy: "elsewhere.md").count, 2, "once")
        XCTAssertTrue(model.isInProject("elsewhere.md", Self.deal), "the snapshot follows at once")
        XCTAssertEqual(try read("elsewhere.md"), "# Elsewhere\n\nAn older note with the history.", "the note is never touched")

        // Toggle (Add to Project ▸ with its checkmark) takes it off again.
        model.toggleProject(folder: Self.deal, notePath: "elsewhere.md")
        XCTAssertFalse(model.isInProject("elsewhere.md", Self.deal))
        model.toggleProject(folder: Self.deal, notePath: "elsewhere.md")
        XCTAssertTrue(model.isInProject("elsewhere.md", Self.deal))

        // Project → project moves the membership; Option keeps it in both.
        model.moveBetweenProjects(path: "elsewhere.md", from: Self.deal, to: "Projects/Launch", keepBoth: false)
        XCTAssertFalse(model.isInProject("elsewhere.md", Self.deal))
        XCTAssertTrue(model.isInProject("elsewhere.md", "Projects/Launch"))
        model.moveBetweenProjects(path: "Work/kickoff.md", from: Self.deal, to: "Projects/Launch", keepBoth: true)
        XCTAssertTrue(model.isInProject("Work/kickoff.md", Self.deal))
        XCTAssertTrue(model.isInProject("Work/kickoff.md", "Projects/Launch"))
        XCTAssertEqual(Set(model.projects(containing: "Work/kickoff.md").map(\.name)), ["Deal", "Launch"])

        // New Note with a project shown: in the Inbox, listed in the project.
        model.openProject(Self.deal)
        model.newSheet()
        let path = try XCTUnwrap(model.openSheet?.path)
        XCTAssertFalse(path.contains("/"), "the Inbox")
        XCTAssertTrue(model.isInProject(path, Self.deal))
        XCTAssertEqual(model.scope, .project(Self.deal), "the list still shows the project")
        // Its first title renames untitled.md: the project follows, with the title as its label.
        model.editor.replace(NSRange(location: 2, length: 0), with: "Term sheet", selecting: NSRange(location: 12, length: 0))
        model.flushSave()
        XCTAssertEqual(model.openSheet?.path, "term-sheet.md")
        XCTAssertTrue(try project(model).contains("- [Term sheet](../../term-sheet.md)"), (try? project(model)) ?? "")
        XCTAssertNil(model.errorMessage)
    }

    func testChoosingMyDocPreservesBytesFollowsRenameAndFallsBackAfterTrash() async throws {
        let model = try await makeModel()
        model.openProject(Self.deal)
        try await until { model.snapshot.contains(Self.deal + "/My Doc.md") }
        let chosen = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "Work/kickoff.md" })
        let before = try Data(contentsOf: root.appendingPathComponent(chosen.path))

        model.useAsProjectMyDoc(chosen.path, folder: Self.deal)
        try await until { model.projectMyDoc(Self.deal)?.path == chosen.path }
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(chosen.path)), before)
        XCTAssertTrue(try project(model).contains("My Doc: ../../Work/kickoff.md"))
        let displayed = ProjectColumn.listedItems(model.projectItems(Self.deal), hidesTrashed: false,
                                                  myDocPath: model.projectMyDoc(Self.deal)?.path,
                                                  aiDocPath: ProjectMasterDocs.aiPath(Self.deal),
                                                  claudeWritten: model.isClaudeWritten)
        XCTAssertFalse(displayed.contains { $0.target == chosen.path }, "the designated My Doc is not an Item")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(Self.deal + "/My Doc.md").path))
        try await until { model.snapshot.trash.contains { $0.title == "Deal" } }   // untouched generated doc is recoverable

        model.rename(chosen)
        model.prompt?.action("Owner Position")
        try await until { model.projectMyDoc(Self.deal)?.path == "Work/owner-position.md" }
        XCTAssertTrue(try project(model).contains("My Doc: ../../Work/owner-position.md"))

        let renamed = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "Work/owner-position.md" })
        model.trash(renamed)
        try await until { model.snapshot.trash.contains { $0.path.hasSuffix("owner-position.md") } }
        XCTAssertEqual(model.projectMyDoc(Self.deal)?.path, Self.deal + "/My Doc.md")
    }

    func testChoosingMyDocKeepsEditedGeneratedDocAsOrdinaryItem() async throws {
        let model = try await makeModel()
        model.openProject(Self.deal)
        try await until { model.snapshot.contains(Self.deal + "/My Doc.md") }
        try Data("# Deal\n\nA real position.\n".utf8).write(to: root.appendingPathComponent(Self.deal + "/My Doc.md"))
        await model.refresh()
        model.useAsProjectMyDoc("Work/kickoff.md", folder: Self.deal)
        try await until { model.projectMyDoc(Self.deal)?.path == "Work/kickoff.md" }
        XCTAssertTrue(model.snapshot.contains(Self.deal + "/My Doc.md"), "edited generated doc stays as a normal note")
        XCTAssertTrue(model.projectItems(Self.deal).contains { $0.target == Self.deal + "/My Doc.md" })
    }

    func testChoosingAnyNoteAddsItToTheProjectWithoutChangingIt() async throws {
        let model = try await makeModel()
        let before = try Data(contentsOf: root.appendingPathComponent("elsewhere.md"))
        model.useAsProjectMyDoc("elsewhere.md", folder: Self.deal)
        try await until { model.projectMyDoc(Self.deal)?.path == "elsewhere.md" }
        XCTAssertTrue(model.projectItems(Self.deal).contains { $0.target == "elsewhere.md" })
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("elsewhere.md")), before)
    }

    func testLinksFollowMovesRenamesTrashAndRestore() async throws {
        let model = try await makeModel()
        let kickoff = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "Work/kickoff.md" })
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Archive"), withIntermediateDirectories: true)
        await model.refresh()
        model.move(kickoff, to: "Archive")
        try await until { model.snapshot.contains("Archive/kickoff.md") }
        XCTAssertTrue(try project(model).contains("- [Kickoff](../../Archive/kickoff.md)"))
        XCTAssertTrue(model.isInProject("Archive/kickoff.md", Self.deal))

        // A folder renamed: every note in it follows.
        let work = try XCTUnwrap(model.snapshot.root.groups.first { $0.name == "Work" })
        model.rename(group: work)
        model.prompt?.action("Office")
        try await until { model.snapshot.contains("Office/numbers.md") }
        XCTAssertTrue(try project(model).contains("- [Numbers](../../Office/numbers.md)"))

        // Trash: listed as In Trash; restored: back; Empty Trash: dropped.
        let numbers = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "Office/numbers.md" })
        model.trash(numbers)
        try await until { model.snapshot.trash.contains { $0.path == ".trash/numbers.md" } }
        XCTAssertEqual(model.projectItems(Self.deal).first { $0.target == ".trash/numbers.md" }?.state, .inTrash)
        XCTAssertTrue(model.projectNotes(in: Self.deal).allSatisfy { !$0.isTrashed }, "not material while trashed")
        model.restore(path: ".trash/numbers.md")
        try await until { model.snapshot.contains("numbers.md") }
        XCTAssertTrue(try project(model).contains("- [Numbers](../../numbers.md)"))
        let again = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "numbers.md" })
        model.trash(again)
        try await until { model.snapshot.trash.contains { $0.path.hasPrefix(".trash/numbers") } }
        model.emptyTrash()
        try await until { model.snapshot.trash.isEmpty }
        XCTAssertFalse(try project(model).contains("numbers"), (try? project(model)) ?? "")

        // A note renamed: the destination and the label follow.
        let moved = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "Archive/kickoff.md" })
        model.rename(moved)
        model.prompt?.action("First call")
        try await until { model.snapshot.contains("Archive/first-call.md") }
        XCTAssertTrue(try project(model).contains("- [First call](../../Archive/first-call.md)"), (try? project(model)) ?? "")

        // A project renamed: folder, title and CLAUDE.md.
        model.renameProject(try XCTUnwrap(model.project(Self.deal)))
        model.prompt?.action("Big Deal")
        try await until { model.project("Projects/Big Deal") != nil }
        XCTAssertTrue(try read("Projects/Big Deal/project.md").hasPrefix("# Big Deal\n"))
        XCTAssertTrue(try read("Projects/Big Deal/CLAUDE.md").contains("# Big Deal"))
        XCTAssertNil(model.errorMessage)
    }

    func testFilesAreCopiedInAndTheirTextIsMaterial() async throws {
        let model = try await makeModel()
        let outside = root.deletingLastPathComponent().appendingPathComponent("\(root.lastPathComponent)-drop")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        let pdf = outside.appendingPathComponent("term sheet.pdf")
        try Self.writePDF("The valuation is twelve million dollars.", to: pdf)
        let notes = outside.appendingPathComponent("notes.txt")
        try Data("Plain notes about the deal.".utf8).write(to: notes)
        let image = outside.appendingPathComponent("photo.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: image)
        let data = outside.appendingPathComponent("market.csv")
        try Data("quarter,revenue\nQ3,12".utf8).write(to: data)
        for source in [pdf, notes, image, data] {
            var isDirectory: ObjCBool = false
            XCTAssertTrue(FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory), source.path)
            XCTAssertFalse(isDirectory.boolValue, source.path)
        }
        let synthesis = model.libraryAI.projectSynthesis
        synthesis.cancel()
        let schedules = synthesis.materialChangeSchedules
        let firstBatch = await model.addFilesToProject(folder: Self.deal, urls: [pdf, notes, image, data])
        XCTAssertEqual(firstBatch, 4)
        XCTAssertEqual(synthesis.materialChangeSchedules, schedules + 1, "one project.md update schedules one synthesis check for the batch")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("Projects/Deal/term sheet.pdf").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pdf.path), "copied, not moved")
        let text = try project(model)
        XCTAssertTrue(text.contains("## Research\n- [term sheet.pdf](<term sheet.pdf>)\n- [notes.txt](notes.txt)\n- [photo.png](photo.png)\n"), text)
        XCTAssertTrue(text.contains("## Data\n- [market.csv](market.csv)\n"), text)
        XCTAssertEqual(model.projectFileStatus[Self.deal], "Added 4 files")
        // A second drop of the same name gets its own copy.
        let collision = await model.addFilesToProject(folder: Self.deal, urls: [notes])
        XCTAssertEqual(collision, 1)
        XCTAssertTrue(try project(model).contains("- [notes 2.txt](<notes 2.txt>)"))
        XCTAssertEqual(model.projectFileStatus[Self.deal], "Added notes 2.txt")
        await model.refresh()
        XCTAssertEqual(model.project(Self.deal)?.files.count, 5)
        XCTAssertEqual(model.projectItems(Self.deal).filter { $0.type == .file }.count, 5)
        XCTAssertEqual(model.projectItems(Self.deal).first { $0.target.hasSuffix("market.csv") }?.kind, .data)
        XCTAssertEqual(model.projectItems(Self.deal).first { $0.target.hasSuffix("term sheet.pdf") }?.kind, .research)

        let material = try XCTUnwrap(model.projectMaterial(Self.deal))
        let texts = material.notes.map(\.text).joined(separator: "\n")
        XCTAssertTrue(texts.contains("twelve million"), "the PDF's text, through PDFKit")
        XCTAssertTrue(texts.contains("Plain notes about the deal."))
        XCTAssertTrue(texts.contains("Revenue 10m."), "the listed notes")
        XCTAssertFalse(texts.contains("An older note"), "a note the project does not list")
        XCTAssertEqual(material.webLinks.map(\.url), ["https://example.com/report"])
        XCTAssertEqual(ProjectFileText.text(of: image), nil)
        XCTAssertEqual(model.draftProjectLabel(Self.deal), "“Deal” (2 notes, 5 files, 1 link)")
        XCTAssertTrue(model.projectSynthesisItems(Self.deal).first { $0.link.contains("term sheet.pdf") }?.text?.contains("twelve million") == true)

        let missing = outside.appendingPathComponent("missing.pdf")
        let missingCount = await model.addFilesToProject(folder: Self.deal, urls: [missing])
        XCTAssertEqual(missingCount, 0)
        XCTAssertEqual(model.projectFileStatus[Self.deal], "Couldn't read missing.pdf")
        let huge = outside.appendingPathComponent("huge.pdf")
        _ = FileManager.default.createFile(atPath: huge.path, contents: Data())
        let handle = try FileHandle(forWritingTo: huge)
        try handle.truncate(atOffset: UInt64(200 * 1_024 * 1_024 + 1))
        try handle.close()
        let hugeCount = await model.addFilesToProject(folder: Self.deal, urls: [huge])
        XCTAssertEqual(hugeCount, 0)
        XCTAssertEqual(model.projectFileStatus[Self.deal], "huge.pdf is too large (200 MB limit)")
    }

    func testPastedFileURLsAndPDFDataBecomeProjectFiles() async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("source.pdf")
        let fileData = Data("file-provider".utf8)
        try fileData.write(to: source)
        let fileProvider = try XCTUnwrap(NSItemProvider(contentsOf: source))
        let dataProvider = NSItemProvider(item: Data("pdf-provider".utf8) as NSData,
                                          typeIdentifier: UTType.pdf.identifier)

        let imported = await ProjectFileImport.load([fileProvider, dataProvider])
        defer { ProjectFileImport.cleanUp(imported.files) }
        XCTAssertEqual(imported.files.count, 2)
        XCTAssertTrue(imported.failures.isEmpty)
        XCTAssertTrue(imported.files.contains { $0.url == source && !$0.removeAfterCopy })
        let pasted = try XCTUnwrap(imported.files.first { $0.removeAfterCopy })
        XCTAssertEqual(pasted.url.lastPathComponent, "Pasted PDF.pdf")
        XCTAssertEqual(try Data(contentsOf: pasted.url), Data("pdf-provider".utf8))
    }

    func testPromisedFileRepresentationIsCapturedBeforeProviderReclaimsIt() async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("promised.txt")
        try Data("promised-file".utf8).write(to: source)
        let captured = try ProjectFileImport.captureFileRepresentation(source, suggestedName: "promised.txt")
        defer { ProjectFileImport.cleanUp([captured]) }
        XCTAssertTrue(captured.removeAfterCopy)
        XCTAssertEqual(captured.url.lastPathComponent, "promised.txt")
        XCTAssertEqual(try Data(contentsOf: captured.url), Data("promised-file".utf8))

        let imported = await ProjectFileImport.load([NSItemProvider()])
        XCTAssertEqual(imported.failures.count, 1)
        XCTAssertTrue(imported.files.isEmpty)
    }

    func testOnlyResolvedDocumentsInboxFilesAreOwned() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ec-inbox-\(UUID().uuidString)")
        let documents = base.appendingPathComponent("Documents", isDirectory: true)
        let inbox = documents.appendingPathComponent("Inbox", isDirectory: true)
        let library = documents.appendingPathComponent("Library", isDirectory: true)
        let outside = base.appendingPathComponent("outside.pdf")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try Data().write(to: outside)
        let owned = inbox.appendingPathComponent("owned.pdf")
        try Data().write(to: owned)
        let link = inbox.appendingPathComponent("outside-link.pdf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        defer { try? FileManager.default.removeItem(at: base) }

        XCTAssertTrue(AppModel.isOwnedInboxCopy(owned, documentsURL: documents))
        XCTAssertFalse(AppModel.isOwnedInboxCopy(outside, documentsURL: documents))
        XCTAssertFalse(AppModel.isOwnedInboxCopy(library.appendingPathComponent("note.pdf"), documentsURL: documents))
        XCTAssertFalse(AppModel.isOwnedInboxCopy(link, documentsURL: documents), "a symlink out of Inbox is not app-owned")
    }

    func testIncomingFilesQueueInArrivalOrderAndRejectStaleSheetActions() async throws {
        let model = try await makeModel()
        let firstURL = root.deletingLastPathComponent().appendingPathComponent("first-\(UUID().uuidString).pdf")
        let secondURL = root.deletingLastPathComponent().appendingPathComponent("second-\(UUID().uuidString).pdf")
        try Data("first".utf8).write(to: firstURL)
        try Data("second".utf8).write(to: secondURL)
        defer {
            try? FileManager.default.removeItem(at: firstURL)
            try? FileManager.default.removeItem(at: secondURL)
        }

        model.receiveIncomingFile(firstURL, removeAfterCopy: true)
        let first = try XCTUnwrap(model.incomingProjectFile)
        model.receiveIncomingFile(secondURL, removeAfterCopy: true)
        XCTAssertEqual(model.incomingProjectFiles.map(\.url), [firstURL, secondURL])
        let second = try XCTUnwrap(model.incomingProjectFiles.last)
        model.newProjectForIncomingFile(first)
        model.prompt?.cancel()
        model.prompt = nil
        XCTAssertEqual(model.incomingProjectFile?.id, first.id, "cancelling New Project keeps the request")
        XCTAssertTrue(model.showIncomingProjectFile)
        let staleAdded = await model.addIncomingFile(second, to: Self.deal)
        XCTAssertFalse(staleAdded, "a stale/non-front sheet cannot act on another request")
        let firstAdded = await model.addIncomingFile(first, to: Self.deal)
        XCTAssertTrue(firstAdded)
        XCTAssertEqual(model.incomingProjectFile?.id, second.id)
        let secondAdded = await model.addIncomingFile(second, to: Self.deal)
        XCTAssertTrue(secondAdded)
        XCTAssertNil(model.incomingProjectFile)
        XCTAssertTrue(FileManager.default.fileExists(atPath: firstURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: secondURL.path))
    }

    func testProjectMenusShareOneFileImporterEntryPoint() async throws {
        let model = try await makeModel()
        XCTAssertFalse(model.showProjectFileImporter)
        XCTAssertNil(model.projectFileImporterFolder)

        model.chooseFilesForProject(Self.deal)
        XCTAssertTrue(model.showProjectFileImporter)
        XCTAssertEqual(model.projectFileImporterFolder, Self.deal)

        let missing = root.appendingPathComponent("missing.pdf")
        model.finishProjectFileImport(.success([missing]))
        try await until { model.projectFileStatus[Self.deal] == "Couldn't read missing.pdf" }
        XCTAssertFalse(model.showProjectFileImporter)
        XCTAssertNil(model.projectFileImporterFolder)
        XCTAssertEqual(model.projectFileStatus[Self.deal], "Couldn't read missing.pdf")
    }

    func testIncomingFileAsksForAProjectThenCopiesWithoutDeletingAnUnownedSource() async throws {
        let model = try await makeModel()
        let inbox = root.deletingLastPathComponent().appendingPathComponent("\(root.lastPathComponent)-incoming.pdf")
        try Data("incoming".utf8).write(to: inbox)
        model.receiveIncomingFile(inbox, removeAfterCopy: true)
        let request = try XCTUnwrap(model.incomingProjectFile)
        XCTAssertEqual(request.url, inbox)
        XCTAssertFalse(request.removeAfterCopy, "only a resolved Documents/Inbox path can be deleted after copying")
        XCTAssertEqual(Set(model.incomingProjectChoices.map(\.name)), ["Deal", "Launch"])
        for (newer, older) in zip(model.incomingProjectChoices, model.incomingProjectChoices.dropFirst()) {
            XCTAssertGreaterThanOrEqual(model.projectUpdated(newer.folder) ?? .distantPast,
                                        model.projectUpdated(older.folder) ?? .distantPast)
        }

        let copied = await model.addIncomingFile(request, to: Self.deal)
        XCTAssertTrue(copied)
        XCTAssertNil(model.incomingProjectFile)
        XCTAssertTrue(FileManager.default.fileExists(atPath: inbox.path), "an arbitrary outside source is never treated as EC Pad's Inbox copy")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("Projects/Deal/\(inbox.lastPathComponent)").path))

        let another = root.deletingLastPathComponent().appendingPathComponent("\(root.lastPathComponent)-new-project.pdf")
        try Data("new project".utf8).write(to: another)
        model.receiveIncomingFile(another, removeAfterCopy: true)
        let anotherRequest = try XCTUnwrap(model.incomingProjectFile)
        model.newProjectForIncomingFile(anotherRequest)
        model.prompt?.action("Research")
        try await until { model.project("Projects/Research") != nil && model.incomingProjectFile == nil }
        XCTAssertTrue(FileManager.default.fileExists(atPath: another.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("Projects/Research/\(another.lastPathComponent)").path))
    }

    func testIncomingFileStaysWhenTheProjectIndexCannotBeUpdated() async throws {
        let model = try await makeModel()
        let projectFile = root.appendingPathComponent(ProjectFile.path(folder: Self.deal))
        try FileManager.default.removeItem(at: projectFile)
        try FileManager.default.createDirectory(at: projectFile, withIntermediateDirectories: false)
        let inbox = root.deletingLastPathComponent().appendingPathComponent("\(root.lastPathComponent)-retry.pdf")
        try Data("retry".utf8).write(to: inbox)
        defer { try? FileManager.default.removeItem(at: inbox) }

        model.receiveIncomingFile(inbox, removeAfterCopy: true)
        let request = try XCTUnwrap(model.incomingProjectFile)
        let copied = await model.addIncomingFile(request, to: Self.deal)
        XCTAssertFalse(copied)

        XCTAssertNotNil(model.incomingProjectFile, "the writer can retry or choose another project")
        XCTAssertTrue(FileManager.default.fileExists(atPath: inbox.path), "the only visible source is not discarded")
        XCTAssertEqual(model.projectFileStatus[Self.deal], "Couldn't update the project")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Projects/Deal/\(inbox.lastPathComponent)").path),
                       "a failed project index write rolls back this invocation's copy")
    }

    /// A one-page PDF whose text PDFKit can read back.
    static func writePDF(_ text: String, to url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: 400, height: 200)
        guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { throw CocoaError(.fileWriteUnknown) }
        context.beginPDFPage(nil)
        let attributed = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 14)])
        let frame = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(attributed), CFRange(location: 0, length: 0),
                                             CGPath(rect: box.insetBy(dx: 20, dy: 20), transform: nil), nil)
        CTFrameDraw(frame, context)
        context.endPDFPage()
        context.closePDF()
    }

    func testOpeningAndLeavingTheProjectPage() async throws {
        let model = try await makeModel()
        model.selectedSheet = "elsewhere.md"
        model.openProject(Self.deal)
        XCTAssertEqual(model.showsProject, Self.deal)
        XCTAssertEqual(model.scope, .project(Self.deal), "the list shows the project")
        XCTAssertFalse(model.canAskAboutSelection)

        model.openInsights()
        XCTAssertNil(model.showsProject, "Insights replaces the page")
        model.openProject(Self.deal)
        XCTAssertFalse(model.showsInsights)
        model.backToNote()
        XCTAssertNil(model.showsProject, "⌘[ (Back to Note) leaves the page too")

        model.openProject(Self.deal)
        model.openProject(Self.deal)
        XCTAssertEqual(model.showsProject, Self.deal, "the selected project row is not a toggle")
        model.openFromDrawer("Work/numbers.md")
        XCTAssertNil(model.showsProject)
        XCTAssertEqual(model.scope, .project(Self.deal), "opening one of the project's notes keeps the project")
        XCTAssertEqual(model.openSheet?.path, "Work/numbers.md")
        let now = Date()
        XCTAssertEqual(ProjectColumn.countLine(items: 1, updated: nil, now: now), "1 item")
        XCTAssertTrue(ProjectColumn.countLine(items: 3, updated: now.addingTimeInterval(-7_200), now: now).hasPrefix("3 items · updated "))
        XCTAssertNotNil(model.projectUpdated(Self.deal))
    }

    func testBackToNoteIsHiddenWithoutAnOpenNote() {
        let model = AppModel(lock: AppLock(enabled: false))
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        XCTAssertFalse(model.canBackToNote)
    }

    func testAWebLinkTakesThePageTitle() async throws {
        let model = try await makeModel()
        model.webFetcher = FakeFetcher(pages: ["https://example.com/q3": WebPage(title: "Q3\n  Results [final]", text: "Revenue grew.")])
        model.addWebLink(folder: Self.deal, urlString: "  https://example.com/q3 ")
        XCTAssertTrue(try project(model).contains("- [example.com/q3](https://example.com/q3)"))
        await model.webTitleTask?.value
        XCTAssertTrue(try project(model).contains("- [Q3 Results \\[final\\]](https://example.com/q3)"), (try? project(model)) ?? "")
        XCTAssertEqual(model.projectItems(Self.deal).first { $0.target == "https://example.com/q3" }?.title, "Q3 Results [final]")

        // A page that does not load keeps the host label; a bad address says so and writes nothing.
        model.addWebLink(folder: Self.deal, urlString: "https://example.org/gone")
        await model.webTitleTask?.value
        XCTAssertTrue(try project(model).contains("- [example.org/gone](https://example.org/gone)"))
        model.addWebLink(folder: Self.deal, urlString: "example.org")
        XCTAssertEqual(model.errorTitle, "Couldn't Add Link")
        model.errorMessage = nil
        model.promptForProjectLink(folder: Self.deal)
        XCTAssertEqual(model.prompt?.title, "Add Link")
        // Removing a link takes only its line.
        let removed = try XCTUnwrap(model.projectItems(Self.deal).first { $0.target == "https://example.org/gone" })
        model.removeFromProject(folder: Self.deal, target: removed.target)
        XCTAssertFalse(try project(model).contains("example.org/gone"))
        XCTAssertTrue(try project(model).contains("example.com/q3"))
    }

    func testNotePickerListsNotesTheProjectDoesNotHave() async throws {
        let model = try await makeModel()
        let listed = Set(model.project(Self.deal)?.entries.map(\.target) ?? [])
        let all = NotePicker.candidates(model.snapshot.sheets, listed: listed, query: "")
        XCTAssertEqual(Set(all.map(\.path)), ["elsewhere.md", "Granola/Team/standup.md"])
        XCTAssertEqual(NotePicker.candidates(model.snapshot.sheets, listed: listed, query: "stand").map(\.path), ["Granola/Team/standup.md"])
        model.showNotePicker = true
        model.pickNoteForProject(folder: Self.deal, notePath: "elsewhere.md")
        XCTAssertFalse(model.showNotePicker)
        XCTAssertTrue(model.isInProject("elsewhere.md", Self.deal))
        model.granolaPickerTarget = .project(Self.deal)
        model.showGranolaPicker = true
        model.pickedGranolaMeeting(GranolaLedger.Entry(path: "Granola/Team/standup.md", hash: "h", title: "Standup", date: Date()))
        XCTAssertFalse(model.showGranolaPicker)
        XCTAssertTrue(model.isInProject("Granola/Team/standup.md", Self.deal))
        model.granolaPickerTarget = .caret
    }

    /// Draft with Claude from the page (no note needed): the project's notes and the linked page's
    /// text; a dead page skipped; kept, the draft goes to the Inbox and the project lists it.
    func testAProjectDraftReadsItsMaterial() async throws {
        let model = try await makeModel(extra: [("https://example.org/gone", .links)])
        model.webFetcher = FakeFetcher(pages: ["https://example.com/report": WebPage(title: "Q3 Report", text: "Revenue grew 12% in Q3.")])
        let fake = DraftTests.FakeStream(["# Deal Memo\n\nRevenue grew."])
        model.draft.streamProvider = { fake.stream }
        model.selectedSheet = "elsewhere.md"
        model.openProject(Self.deal)
        XCTAssertTrue(model.canDraft)
        model.openDraftPane()
        XCTAssertTrue(model.showsDraftPane)
        XCTAssertEqual(model.draftProject?.folder, Self.deal, "the page's project, not the open note's (none)")
        model.startDraft(brief: "A memo for the partners", scope: .project(Self.deal))
        XCTAssertTrue(model.draft.isPreparing, "the linked pages are read first")
        XCTAssertEqual(model.draft.preparingPages, 2)
        await model.draftPreparation?.value
        await model.draft.finish()
        let material = try XCTUnwrap(fake.sent.first?.first?.text)
        for piece in ["First call.", "Revenue 10m.", "Revenue grew 12% in Q3.", #"<page url="https://example.com/report" title="Q3 Report">"#] {
            XCTAssertTrue(material.contains(piece), piece)
        }
        XCTAssertFalse(material.contains("An older note"), "a note the project does not list")
        XCTAssertFalse(material.contains(#"<page url="https://example.org/gone""#), "a page that did not load is skipped")
        XCTAssertEqual(model.draft.materialLabel, "“Deal” (2 notes, 2 links)")
        XCTAssertEqual(model.draft.targetFolder, GroupID.inbox, "Keep as Note puts it in the Inbox")
        XCTAssertTrue(model.draft.concerns(ProjectFile.path(folder: Self.deal)))
        model.keepDraftAsNote()
        let kept = try XCTUnwrap(model.openSheet?.path)
        XCTAssertEqual(kept, "deal-memo.md")
        XCTAssertTrue(model.isClaudeWritten(kept))
        XCTAssertTrue(model.isInProject(kept, Self.deal), "listed in the project")
        try await until { model.snapshot.contains(kept) }
        XCTAssertEqual(model.projectDrafts(Self.deal).notes.map(\.path), ["deal-memo.md"], "a draft of the project")
        XCTAssertEqual(model.projectItems(Self.deal).first { $0.target == kept }?.kind, .drafts, "an item of the kind Drafts")
    }

    /// The complete project page in its wide Mac and stacked iPhone layouts, light and dark.
    func testProjectMasterDocSnapshots() async throws {
        let model = try await makeModel()
        try Data("# Deal\n\nWe should close this quarter.\n\n## Position\n\nProtect the team.".utf8)
            .write(to: root.appendingPathComponent(Self.deal + "/My Doc.md"))
        let aiDoc = """
        # Deal · AI Doc

        ## Where it stands

        The buyer is ready, but the timeline is still open.

        ## For My Doc

        - The buyer requested Friday terms ([Kickoff](../../Work/kickoff.md)).
        - Revenue evidence supports waiting ([Numbers](../../Work/numbers.md)).
        """
        try Data(aiDoc.utf8).write(to: root.appendingPathComponent(Self.deal + "/AI Doc.md"))
        await model.refresh()
        model.openProject(Self.deal)

        let macSize = NSSize(width: 760, height: 1_000)
        for dark in [false, true] {
            let mac = try XCTUnwrap(render(ProjectColumn(folder: Self.deal, previewMasterDocAI: aiDoc).environment(model)
                .frame(width: macSize.width, height: macSize.height), size: macSize, dark: dark))
            let macURL = try EditorSnapshotTests.write(mac, name: "project-page-mac-\(dark ? "dark" : "light")")
            print("snapshot: \(macURL.path)")
        }
        let phoneSize = NSSize(width: 402, height: 874)
        for dark in [false, true] {
            let phone = try XCTUnwrap(render(ProjectColumn(folder: Self.deal, previewMasterDocAI: aiDoc).environment(model).environment(\.phoneLayout, true)
                .frame(width: phoneSize.width, height: phoneSize.height), size: phoneSize, dark: dark))
            let phoneURL = try EditorSnapshotTests.write(phone, name: "project-page-iphone-\(dark ? "dark" : "light")")
            print("snapshot: \(phoneURL.path)")
        }
        let padSize = NSSize(width: 460, height: 1_000)
        for dark in [false, true] {
            let pad = try XCTUnwrap(render(ProjectColumn(folder: Self.deal, previewMasterDocAI: aiDoc).environment(model)
                .frame(width: padSize.width, height: padSize.height), size: padSize, dark: dark))
            let padURL = try EditorSnapshotTests.write(pad, name: "project-page-ipad-\(dark ? "dark" : "light")")
            print("snapshot: \(padURL.path)")
        }
    }

    /// `project-column-{light,dark}.png`: the list column with the box's suggestions open, the
    /// summary's first paragraph, Drafts (the saved session and a note Claude wrote) and the items
    /// with their folder or host and date; its drop target while a note is dragged
    /// (`project-column-drop-light`); the whole window with the project selected, its overview in
    /// the detail (`window-project-columns-*`).
    func testProjectColumnSnapshots() async throws {
        let model = try await makeModel(extra: [("elsewhere.md", .notes), ("Granola/Team/standup.md", .meetings),
                                                ("https://example.com/market/sizing", .links), ("board-memo.md", .notes)], suggesting: "Deal")
        try Data("# Board memo\n\nClaude's memo.".utf8).write(to: root.appendingPathComponent("board-memo.md"))
        try Data("# Pricing\n\nTiers.".utf8).write(to: root.appendingPathComponent("pricing.md"))
        await model.refresh()
        model.markClaudeWritten("board-memo.md", true)
        let draftsRoot = try XCTUnwrap(model.draftsRoot)
        let now = Date()
        let projectFile = ProjectFile.path(folder: Self.deal)
        try DraftStore.save(DraftSession(id: DraftStore.id(sourcePath: projectFile, projectPath: Self.deal), sourcePath: projectFile,
                                         projectPath: Self.deal, materialLabel: "“Deal”", brief: "A one-page memo for the partners",
                                         instructions: ["A one-page memo for the partners"], created: now, updated: now),
                            text: "# Memo\n\nThe buyer wants terms by Friday.", in: draftsRoot)
        await model.refresh() // Saved sessions are published by the background scan.
        let items = model.projectItems(Self.deal)
        XCTAssertEqual(Set(items.map(\.title)), ["Kickoff", "Numbers", "Elsewhere", "Standup", "example.com/market/sizing", "example.com/report", "Board memo"])
        XCTAssertEqual(items.first { $0.title == "Board memo" }?.kind, .drafts)
        let drafts = model.projectDrafts(Self.deal)
        XCTAssertEqual(drafts.session?.title, "Draft · A one-page memo for the partners")
        XCTAssertTrue(drafts.session?.detail.contains(" words · ") == true, drafts.session?.detail ?? "")
        XCTAssertEqual(drafts.notes.map(\.path), ["board-memo.md"])

        // A synthesis on disk, so the page shows it at once.
        try model.writeProjectSynthesis(Self.deal, text: "# Deal · AI Doc\n\n## Where it stands\n\nThe deal waits on the buyer's terms; [Kickoff](../../Work/kickoff.md) set the agenda and [Standup](../../Granola/Team/standup.md) the timeline.\n")
        model.selectedSheet = nil
        model.selectedSheet = "Work/kickoff.md"
        model.openProject(Self.deal)
        XCTAssertTrue(model.projectSynthesisText(Self.deal)?.contains("buyer's terms") == true)
        model.projectBoxText = "pri"
        XCTAssertEqual(model.projectBoxSuggestions(Self.deal).first?.title, "Add note “Pricing”")
        for dark in [false, true] {
            let column = try XCTUnwrap(render(ProjectColumn(folder: Self.deal, previewBoxOpen: true).environment(model),
                                              size: NSSize(width: Theme.standard.listWidth, height: 1_000), dark: dark))
            let url = try EditorSnapshotTests.write(column, name: "project-column-\(dark ? "dark" : "light")")
            print("snapshot: \(url.path)")
        }
        model.projectBoxText = ""
        for dark in [false, true] {
            let url = try EditorSnapshotTests.write(XCTUnwrap(renderWindow(model, dark: dark)), name: "window-project-columns-\(dark ? "dark" : "light")")
            print("snapshot: \(url.path)")
        }
        // A note of the project open beside its list: the footer's project chip (Claude's filing
        // line under a note: `AutoFileTests`).
        model.openProjectItem(try XCTUnwrap(model.projectItems(Self.deal).first { $0.target == "Work/kickoff.md" }))
        _ = try EditorSnapshotTests.write(XCTUnwrap(renderWindow(model, dark: false)), name: "window-project-note-light")
        model.openProject(Self.deal)
        let drop = try XCTUnwrap(render(ProjectColumn(folder: Self.deal, previewDrop: true).environment(model),
                                        size: NSSize(width: Theme.standard.listWidth, height: 1_000), dark: false))
        let dropURL = try EditorSnapshotTests.write(drop, name: "project-column-drop-light")
        print("snapshot: \(dropURL.path)")
        // The Draft pane from the page while linked pages load (no scope choice: the page's project).
        _ = model.draft.beginPreparing(pages: 1)
        let pane = try XCTUnwrap(render(DraftPane().environment(model), size: NSSize(width: 520, height: 420), dark: false))
        _ = try EditorSnapshotTests.write(pane, name: "draft-pane-project-light")
        model.draft.cancel()

        // New Draft: the pane on the project with an empty brief; the saved draft stays on disk.
        model.newProjectDraft(Self.deal)
        XCTAssertTrue(model.showsDraftPane)
        XCTAssertTrue(model.draft.turns.isEmpty)
        XCTAssertNotNil(DraftStore.load(DraftStore.id(sourcePath: "", projectPath: Self.deal), in: draftsRoot))
        // Its row reopens the saved session.
        model.closeDraftPane()
        model.openProjectDraft(Self.deal)
        XCTAssertEqual(model.draft.brief, "A one-page memo for the partners")
        XCTAssertEqual(model.draftEditor.text, "# Memo\n\nThe buyer wants terms by Friday.")
    }

    /// The three file-entry affordances, isolated from synthesis writes so they remain cheap,
    /// deterministic offscreen snapshots.
    func testProjectFileEntrySnapshots() async throws {
        let model = try await makeModel()
        model.openProject(Self.deal)
        let overviewDrop = try XCTUnwrap(render(ProjectOverview(folder: Self.deal, previewDrop: true).environment(model),
                                                size: NSSize(width: 760, height: 760), dark: true))
        let overviewDropURL = try EditorSnapshotTests.write(overviewDrop, name: "project-drop-target-dark")
        print("snapshot: \(overviewDropURL.path)")

        let addFiles = try XCTUnwrap(render(ProjectColumn(folder: Self.deal).environment(model),
                                            size: NSSize(width: Theme.standard.listWidth, height: 1_000), dark: false))
        let addFilesURL = try EditorSnapshotTests.write(addFiles, name: "project-add-files-light")
        print("snapshot: \(addFilesURL.path)")

        let incoming = IncomingProjectFileRequest(url: URL(fileURLWithPath: "/tmp/Market report.pdf"), removeAfterCopy: false)
        let openIn = try XCTUnwrap(render(IncomingProjectFileSheet(request: incoming).environment(model),
                                          size: NSSize(width: 390, height: 520), dark: false))
        let openInURL = try EditorSnapshotTests.write(openIn, name: "open-in-sheet-light")
        print("snapshot: \(openInURL.path)")
    }

    private func spin(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func render<V: View>(_ view: V, size: NSSize, dark: Bool) -> Data? {
        let host = NSHostingView(rootView: view.environment(\.theme, .standard).environment(\.solidGlass, true)
            .environment(\.snapshotBackToNoteVisible, true))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.appearance = appearance
        window.contentView = host
        spin(0.4)
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        window.close()
        return data
    }

    private func renderWindow(_ model: AppModel, dark: Bool) -> Data? {
        let size = NSSize(width: 1280, height: 800)
        let controller = NSHostingController(rootView: ContentView().environment(model).environment(\.theme, .standard).environment(\.solidGlass, true)
            .environment(\.snapshotBackToNoteVisible, true)
            .environment(\.lockAutoPrompt, false))
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.appearance = appearance
        window.contentViewController = controller
        window.setContentSize(size)
        spin(0.5)
        guard let frame = window.contentView?.superview else { return nil }
        frame.layoutSubtreeIfNeeded()
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            guard let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return }
            frame.cacheDisplay(in: frame.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        window.close()
        return data
    }
}
