import XCTest

/// 2026-11-14: `projectItems` is memoized per project. A redraw reuses the list; a change to any
/// value the build reads (a listed note's text, Claude's notes, Claude's kinds and tags, the sort,
/// a pending Trash move, `project.md`) rebuilds it, and the memoized list always equals one built
/// afresh (`projectItemsUncached`). A note's change rebuilds only the projects that list it.
@MainActor
final class ProjectItemsMemoTests: XCTestCase {
    private var root: URL!
    private var library: URL { root.appendingPathComponent("library") }
    private let deal = ProjectFile.folder + "/Deal", launch = ProjectFile.folder + "/Launch"

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-items-memo-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    private func write(_ path: String, _ text: String, age: TimeInterval) throws {
        let url = library.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
    }

    private func makeModel() async throws -> AppModel {
        let support = root.appendingPathComponent("support")
        try write("Work/alpha.md", "# Alpha\n\nFirst thoughts.", age: 300)
        try write("Work/beta.md", "# Beta\n\nNumbers.", age: 200)
        try write("Work/gamma.md", "# Gamma\n\nThe launch.", age: 100)
        try write("elsewhere.md", "# Elsewhere\n\nOlder.", age: 86_400)
        try ProjectPageTests.writeProject(library, name: "Deal", entries: [("Work/alpha.md", .notes), ("Work/beta.md", .notes),
                                                                           ("https://example.com/report", .links)])
        try ProjectPageTests.writeProject(library, name: "Launch", entries: [("Work/gamma.md", .notes)])
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             sharedClaudeNotesURL: { _ in support.appendingPathComponent("shared-claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count == 4 && model.projects.count == 2 }
        return model
    }

    private func assertFresh(_ model: AppModel, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        for folder in [deal, launch] {
            XCTAssertEqual(model.projectItems(folder), model.projectItemsUncached(folder), "\(what): \(folder)", file: file, line: line)
        }
    }

    private func item(_ model: AppModel, _ target: String, in folder: String? = nil) -> ProjectItem? {
        model.projectItems(folder ?? deal).first { $0.target == target }
    }

    func testRedrawsReuseTheListAndANoteRebuildsOnlyItsProjects() async throws {
        let model = try await makeModel()
        let before = model.projectItemsBuilds
        for _ in 0..<3 { _ = model.projectItems(deal); _ = model.projectItemCount(deal); _ = model.projectItems(launch) }
        XCTAssertEqual(model.projectItemsBuilds, before + 2, "one build per project, then redraws reuse it")

        let unchanged = model.projectItemsBuilds
        try write("Work/gamma.md", "# Gamma\n\nThe launch, revised.", age: 10)
        await model.refresh()
        try await until { model.snapshot.sheets.contains { $0.content.contains("revised") } }
        for _ in 0..<3 { _ = model.projectItems(deal); _ = model.projectItems(launch) }
        XCTAssertEqual(model.projectItemsBuilds, unchanged + 1, "only the project listing the note rebuilds, once (the rescan's own reads included)")
        XCTAssertEqual(item(model, "Work/gamma.md", in: launch)?.excerpt.contains("revised"), true)
        assertFresh(model, "a note's text")
    }

    func testEveryInputItReadsRebuildsIt() async throws {
        let model = try await makeModel()
        assertFresh(model, "first build")
        XCTAssertEqual(item(model, "Work/alpha.md")?.tags.first, "Raw thoughts")

        // A listed note's text: its disclosure line makes it an AI recap.
        try write("Work/alpha.md", "# Alpha\n\nAI summary of the call.", age: 5)
        await model.refresh()
        try await until { model.snapshot.sheets.contains { $0.hasAIDisclosure } }
        XCTAssertEqual(item(model, "Work/alpha.md")?.tags.first, "AI recap", "the note's text")
        assertFresh(model, "the note's text")

        // Claude's notes.
        model.markClaudeWritten("Work/beta.md", true)
        XCTAssertEqual(item(model, "Work/beta.md")?.kind, .drafts, "Claude wrote it")
        assertFresh(model, "Claude's notes")

        // Claude's kinds and content tags (their files, as Library AI loads them).
        let kinds = root.appendingPathComponent("support/kinds.json")
        try ProjectKindState(items: ["Work/alpha.md": .init(fingerprint: "f", kind: .research)]).save(kinds)
        model.libraryAI.projectKinds.load(kinds)
        XCTAssertEqual(item(model, "Work/alpha.md")?.kind, .research, "Claude's kind")
        assertFresh(model, "Claude's kinds")
        let tags = root.appendingPathComponent("support/tags.json")
        try ProjectTagState(projects: [deal: ["Work/alpha.md": .init(fingerprint: "f", tags: ["Plan"])]]).save(tags)
        model.libraryAI.projectTags.load(tags)
        XCTAssertEqual(item(model, "Work/alpha.md")?.tags.contains("Plan"), true, "Claude's tags")
        assertFresh(model, "Claude's tags")

        // The project's sort.
        model.setProjectSort(deal, .title)
        XCTAssertEqual(model.projectItems(deal).map(\.title), model.projectItems(deal).map(\.title).sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        assertFresh(model, "the sort")

        // project.md.
        model.addNoteToProject(folder: deal, notePath: "elsewhere.md")
        XCTAssertNotNil(item(model, "elsewhere.md"), "a new entry")
        assertFresh(model, "project.md")

        // An app-initiated Trash move hides the note until its rescan, then lists it as in the Trash.
        let gamma = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "Work/gamma.md" })
        _ = model.projectItems(launch)
        model.moveToTrash(gamma)
        XCTAssertTrue(model.pendingRemovals.contains("Work/gamma.md"))
        XCTAssertNil(item(model, "Work/gamma.md", in: launch), "pending removal")
        assertFresh(model, "a pending Trash move")
        try await until { model.pendingRemovals.isEmpty }
        XCTAssertEqual(model.projectItems(launch).map(\.state), [.inTrash], "the Trash")
        assertFresh(model, "the Trash")
    }

    func testMyDocAndMentionsReadTheSharedIndex() async throws {
        let model = try await makeModel()
        let path = ProjectMasterDocs.generatedPath(deal)
        XCTAssertNil(model.projectMyDoc(deal), "none yet")
        model.openProject(deal)
        try await until { model.projectMyDoc(deal) != nil }
        XCTAssertEqual(model.projectMyDoc(deal)?.path, path)
        XCTAssertEqual(model.sheetIndex.livePaths, Set(model.snapshot.sheets.map(\.path)))
        XCTAssertEqual(model.sheetIndex.live.count, model.snapshot.sheets.count)
    }
}
