import CryptoKit
import XCTest

/// The project controllers look only at the projects a change touched (2026-11-14): an autosave
/// of a note no project lists builds no project's material, an edit to a listed note marks exactly
/// its project, adding or removing a note marks its project; and the table hex is the formatter's.
@MainActor
final class ProjectMaterialChangeTests: XCTestCase {
    private var root: URL!
    private static let deal = ProjectPageTests.deal
    private static let other = ProjectFile.folder + "/Other"

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-material-change-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    // MARK: Pure

    func testTableHexIsTheFormattersText() {
        var bytes: [UInt8] = Array(0...255)
        XCTAssertEqual(bytes.lowercaseHex, bytes.map { String(format: "%02x", $0) }.joined())
        for text in ["", "a", "Ünïcödé · notes", String(repeating: "x", count: 10_000)] {
            let digest = SHA256.hash(data: Data(text.utf8))
            XCTAssertEqual(digest.lowercaseHex, digest.map { String(format: "%02x", $0) }.joined())
            XCTAssertEqual(digest.prefix(8).lowercaseHex, digest.prefix(8).map { String(format: "%02x", $0) }.joined())
        }
        bytes = []
        XCTAssertEqual(bytes.lowercaseHex, "")
        XCTAssertEqual(GranolaLedger.hash("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    private func sheet(_ path: String, _ text: String, mtime: TimeInterval = 0) -> SheetMeta {
        SheetMeta(path: path, title: path, excerpt: "", mtime: Date(timeIntervalSince1970: mtime), group: "", content: text)
    }

    private func project(_ folder: String, _ targets: [String]) -> Project {
        let path = ProjectFile.path(folder: folder)
        var text = ProjectFile.initial(name: (folder as NSString).lastPathComponent)
        for target in targets { text = ProjectFile.adding(title: target, target: target, section: .notes, to: text, path: path) }
        return Project(folder: folder, text: text)
    }

    func testAChangeTouchesOnlyTheProjectsListingIt() {
        let notes = [sheet("Work/kickoff.md", "a"), sheet("unrelated.md", "b"), sheet("Journal/2026.md", "c"), sheet("a.md", "d")]
        let projects = [project(Self.deal, ["Work/kickoff.md", "Journal/2026.md#2026-11-01"]), project(Self.other, ["a.md"])]
        var old = LibrarySnapshot.empty
        old.sheets = notes; old.projects = projects
        XCTAssertEqual(ProjectMaterialChange.between(.empty, old), .everything, "a first publish is everything")
        XCTAssertEqual(ProjectMaterialChange.between(old, old), .none)

        func after(_ change: (inout LibrarySnapshot) -> Void) -> ProjectMaterialChange {
            var next = old
            change(&next)
            return ProjectMaterialChange.between(old, next)
        }
        XCTAssertEqual(after { $0.sheets[1] = sheet("unrelated.md", "b2", mtime: 9) }, .none, "a note no project lists")
        XCTAssertEqual(after { $0.sheets[0] = sheet("Work/kickoff.md", "a2", mtime: 9) }, .folders([Self.deal]), "a listed note")
        XCTAssertEqual(after { $0.sheets[2] = sheet("Journal/2026.md", "c2", mtime: 9) }, .folders([Self.deal]), "a listed journal day's note")
        XCTAssertEqual(after { $0.sheets.reverse() }, .none, "order alone is no change")
        XCTAssertEqual(after { $0.sheets.remove(at: 3) }, .folders([Self.other]), "a listed note removed")
        XCTAssertEqual(after { $0.projects[1] = project(Self.other, ["a.md", "unrelated.md"]) }, .folders([Self.other]), "a note added to a project")
        XCTAssertEqual(after { $0.projects[0] = project(Self.deal, ["Work/kickoff.md"]) }, .folders([Self.deal]), "a note removed from a project")
        XCTAssertEqual(after { $0.projects.remove(at: 1) }, .folders([Self.other]), "a project removed")
        XCTAssertEqual(after { $0.projectDocuments[Self.other + "/Claude Code/notes.md"] = sheet(Self.other + "/Claude Code/notes.md", "x") },
                       .folders([Self.other]), "something in the project's folder")
        XCTAssertEqual(after { $0.sheets.append(sheet(Self.deal + "/My Doc.md", "# Deal\n")) }, .folders([Self.deal]), "My Doc in its folder")

        XCTAssertTrue(ProjectMaterialChange.everything.union(.none) == .everything)
        XCTAssertEqual(ProjectMaterialChange.folders(["a"]).union(.folders(["b"])), .folders(["a", "b"]))
        XCTAssertTrue(ProjectMaterialChange.none.isEmpty)
    }

    // MARK: The app

    private struct Fixture {
        let model: AppModel
        let window: NSWindow
        let ai: LibraryAIController
        let library: URL
        var requests: () -> [String]
        var synthesis: ProjectSynthesisController { ai.projectSynthesis }
    }

    private final class Requests { var inputs: [String] = [] }

    private func until(_ condition: () -> Bool, timeout: Int = 600, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<timeout {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    private func fixture() async throws -> Fixture {
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        let notes = [
            "Work/kickoff.md": "# Kickoff\n\nFirst call.",
            "Work/numbers.md": "# Numbers\n\nRevenue 10m.",
            "a.md": "# A\n\nOther's only note.",
            "c.md": "# C\n\nA third thought.",
            "unrelated.md": "# Unrelated\n\nNot in a project.",
        ]
        for (path, text) in notes {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try ProjectPageTests.writeProject(library, name: "Deal", entries: [("Work/kickoff.md", .notes), ("Work/numbers.md", .notes)])
        try ProjectPageTests.writeProject(library, name: "Other", entries: [("a.md", .notes)])
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let suite = "ec-material-change-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let requests = Requests()
        let reply = "# AI Doc\n\n## Where it stands\n\nIt stands somewhere, as the material says."
        let thinking: AIRequest = { _, input in requests.inputs.append(input); return reply }
        let synthesis = ProjectSynthesisController(quiet: .milliseconds(300), checkDelay: .milliseconds(10), automatic: true)
        let ai = LibraryAIController(requestProvider: { role in role == .thinking ? thinking : nil },
                                     location: { _ in support.appendingPathComponent("ai/index.json") }, defaults: defaults,
                                     projectSynthesis: synthesis, projectKinds: ProjectKindController(delay: .milliseconds(20)),
                                     projectTags: ProjectTagController(delay: .milliseconds(20)))
        let model = AppModel(lock: AppLock(enabled: false), granola: GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("g.json")),
                             connectionURL: { _ in support.appendingPathComponent("c.json") }, libraryAI: ai,
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in ai.cancel(); synthesis.cancel(); ai.projectKinds.cancel(); ai.projectTags.cancel() }
        // A hosted editor, so typing reaches the text (and the autosave).
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroll = model.editor.makeScrollView()
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count == notes.count && model.project(Self.other) != nil }
        return Fixture(model: model, window: window, ai: ai, library: library, requests: { requests.inputs })
    }

    /// Types at the end of `path` and saves (the autosave's path).
    private func edit(_ f: Fixture, _ path: String) async throws {
        f.model.selectedSheet = path
        try await until { f.model.openSheet?.path == path }
        let end = (f.model.editor.text as NSString).length
        f.model.editor.replace(NSRange(location: end, length: 0), with: "\nMore.", selecting: NSRange(location: end + 6, length: 0))
        XCTAssertTrue(f.model.editor.text.hasSuffix("\nMore."), "typed")
        f.model.flushSave()
        XCTAssertEqual(f.model.snapshot.sheets.first { $0.path == path }?.content.hasSuffix("\nMore."), true, "saved")
    }

    func testOnlyTheProjectsAChangeTouchesAreLookedAt() async throws {
        let f = try await fixture()
        // First sight: both projects have material and no AI Doc, so both are written once.
        try await until { f.requests().count == 2 }
        await f.synthesis.finishPending()
        try await until { f.synthesis.due.isEmpty }
        // The AI Docs just written are in their projects' folders: let the rescan that sees them land first.
        await f.model.refresh()
        try await Task.sleep(for: .milliseconds(400))
        await f.synthesis.finishPending()

        // An autosave of a note no project lists: no project's material is built.
        let builds = f.model.projectMaterialBuilds, checked = f.synthesis.checkedInputs
        try await edit(f, "unrelated.md")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(f.model.projectMaterialBuilds, builds, "no AI Doc, kinds or tags material for a note outside every project")
        XCTAssertEqual(f.synthesis.checkedInputs, checked)
        XCTAssertTrue(f.synthesis.due.isEmpty)
        XCTAssertEqual(f.requests().count, 2)

        // An edit to a note Deal lists: Deal alone is due, and only Deal's material is built.
        try await edit(f, "Work/kickoff.md")
        try await until { f.synthesis.due[Self.deal] != nil }
        XCTAssertGreaterThan(f.synthesis.checkedInputs[Self.deal] ?? 0, checked[Self.deal] ?? 0)
        XCTAssertEqual(f.synthesis.checkedInputs[Self.other], checked[Self.other], "Other is not looked at")
        XCTAssertNil(f.synthesis.due[Self.other])
        try await until { f.requests().count == 3 }
        XCTAssertTrue(f.requests()[2].contains("First call.\nMore."), "Deal's AI Doc reads the edit")
        await f.synthesis.finishPending()

        // Adding a note to Other marks Other; removing one from Deal marks Deal.
        f.model.addNoteToProject(folder: Self.other, notePath: "c.md")
        try await until { f.synthesis.due[Self.other] != nil }
        XCTAssertNil(f.synthesis.due[Self.deal])
        try await until { f.requests().count == 4 }
        XCTAssertTrue(f.requests()[3].contains("A third thought."))
        await f.synthesis.finishPending()
        f.model.removeFromProject(folder: Self.deal, target: "Work/numbers.md")
        try await until { f.synthesis.due[Self.deal] != nil }
        XCTAssertNil(f.synthesis.due[Self.other])
        try await until { f.requests().count == 5 }
        XCTAssertFalse(f.requests()[4].contains("Revenue 10m."), "the removed note is no longer material")
        await f.synthesis.finishPending()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(f.requests().count, 5, "nothing more while nothing changes")
    }
}
