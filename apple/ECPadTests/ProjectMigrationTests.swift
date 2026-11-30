import AppKit
import XCTest

/// The one-time migration of folders EC Pad used as projects: the container note's Material and
/// the folder's notes become `Projects/<name>/project.md`, the container goes to the Trash, every
/// folder stays a folder, a saved project draft follows; idempotent. Temp libraries only.
@MainActor
final class ProjectMigrationTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-migration-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private var library: URL { root.appendingPathComponent("library") }
    private var support: URL { root.appendingPathComponent("support") }

    private func write(_ path: String, _ text: String, age: TimeInterval = 0) throws {
        let url = library.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
    }

    private func read(_ path: String) throws -> String {
        try String(contentsOf: library.appendingPathComponent(path), encoding: .utf8)
    }

    private func makeModel() -> AppModel {
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in self.support.appendingPathComponent("c.json") },
                             pinsURL: { _ in self.support.appendingPathComponent("p.json") },
                             journalURL: { _ in self.support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in self.support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in self.support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        return model
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    private func makeLibrary() throws {
        try write("IM 2026 Thinking/im-2026-thinking.md", """
        # IM 2026 Thinking

        My plan, in my words.

        ## Material
        - [Elsewhere](../elsewhere.md)
        - [Standup](../Granola/Team/standup.md)
        - [Market](https://example.com/market)
        - [Own note](a.md)

        ## Questions
        - [Not material](../questions.md)
        """, age: 10)
        try write("IM 2026 Thinking/a.md", "# Thoughts A\n\nFirst.", age: 300)
        try write("IM 2026 Thinking/Sub/b.md", "# Thoughts B\n\nSecond.", age: 200)
        try write("elsewhere.md", "# Elsewhere\n\nOlder.", age: 1_000)
        try write("questions.md", "# Questions\n\nOpen.", age: 1_000)
        try write("Granola/Team/standup.md", "# Standup\n\nMeeting.", age: 2_000)
        try write("Work/plan.md", "# Plan\n\nWork.", age: 50)
        // A folder whose note shares its name but has no Material list is not a project.
        try write("Other/other.md", "# Other\n\nJust a note.", age: 60)
    }

    func testThePlanIsPure() throws {
        try makeLibrary()
        let snapshot = try LibraryStore(root: library).scan()
        let plans = ProjectMigration.plans(snapshot)
        XCTAssertEqual(plans.map(\.folder), ["IM 2026 Thinking"])
        XCTAssertEqual(plans.first?.container, "IM 2026 Thinking/im-2026-thinking.md")
        XCTAssertEqual(plans.first?.items.map(\.target), ["IM 2026 Thinking/a.md", "IM 2026 Thinking/Sub/b.md", "elsewhere.md",
                                                          "Granola/Team/standup.md", "https://example.com/market"])
        XCTAssertEqual(plans.first?.items.map(\.section), [.notes, .notes, .notes, .meetings, .links])
        XCTAssertNil(ProjectMigration.materialSection("# Note\n\nNo list."))
    }

    func testFoldersUsedAsProjectsBecomeProjectsOnce() async throws {
        try makeLibrary()
        // A saved draft of the old folder project follows it.
        let drafts = support.appendingPathComponent("drafts")
        let now = Date()
        try DraftStore.save(DraftSession(id: DraftStore.id(sourcePath: "", projectPath: "IM 2026 Thinking"),
                                         sourcePath: "IM 2026 Thinking/im-2026-thinking.md", projectPath: "IM 2026 Thinking",
                                         materialLabel: "“IM 2026 Thinking”", brief: "A memo", instructions: ["A memo"], created: now, updated: now),
                            text: "# Memo", in: drafts)
        let model = makeModel()
        await model.openLibrary(library, persist: false)
        let folder = "Projects/IM 2026 Thinking"
        try await until { model.project(folder) != nil && model.snapshot.trash.count == 1 }

        let text = try read(folder + "/project.md")
        XCTAssertEqual(text, """
        # IM 2026 Thinking

        ## Notes
        - [Thoughts A](<../../IM 2026 Thinking/a.md>)
        - [Thoughts B](<../../IM 2026 Thinking/Sub/b.md>)
        - [Elsewhere](../../elsewhere.md)

        ## Links
        - [Market](https://example.com/market)

        ## Meetings
        - [Standup](../../Granola/Team/standup.md)

        """)
        XCTAssertTrue(try read(folder + "/CLAUDE.md").contains("# IM 2026 Thinking"))
        XCTAssertEqual(model.snapshot.trash.map(\.path), [".trash/im-2026-thinking.md"], "the container note, recoverable")
        XCTAssertFalse(model.snapshot.contains("IM 2026 Thinking/im-2026-thinking.md"))
        // Every folder stays a folder with its notes.
        XCTAssertEqual(Set(model.snapshot.root.groups.map(\.name)), ["Granola", "IM 2026 Thinking", "Other", "Work"])
        for path in ["IM 2026 Thinking/a.md", "IM 2026 Thinking/Sub/b.md", "Other/other.md", "Work/plan.md", "elsewhere.md"] {
            XCTAssertTrue(model.snapshot.contains(path), path)
        }
        XCTAssertEqual(try read("IM 2026 Thinking/a.md"), "# Thoughts A\n\nFirst.", "notes untouched")
        XCTAssertEqual(model.projects.map(\.name), ["IM 2026 Thinking"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: support.appendingPathComponent(ProjectMigration.markerName).path))
        let moved = try XCTUnwrap(DraftStore.load(DraftStore.id(sourcePath: "", projectPath: folder), in: drafts))
        XCTAssertEqual(moved.session.projectPath, folder)
        XCTAssertEqual(moved.session.sourcePath, folder + "/project.md")
        XCTAssertNil(DraftStore.load(DraftStore.id(sourcePath: "", projectPath: "IM 2026 Thinking"), in: drafts))

        // Again (another launch, even without the marker): nothing more happens.
        try FileManager.default.removeItem(at: support.appendingPathComponent(ProjectMigration.markerName))
        let again = makeModel()
        await again.openLibrary(library, persist: false)
        try await until { again.project(folder) != nil }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(try read(folder + "/project.md"), text)
        XCTAssertEqual(again.projects.count, 1)
        XCTAssertEqual(again.snapshot.trash.count, 1)
        XCTAssertNil(model.errorMessage)
    }
}
