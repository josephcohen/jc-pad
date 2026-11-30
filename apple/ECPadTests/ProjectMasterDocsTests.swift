import XCTest

final class ProjectMasterDocsTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-master-docs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func testMyDocIsARealSearchableNoteButNeverAProjectFileOrFolderRow() throws {
        let store = LibraryStore(root: root)
        let folder = try store.createProject(name: "Deal")
        XCTAssertNotNil(try store.ensureProjectMyDoc(folder: folder, name: "Deal"))
        XCTAssertNil(try store.ensureProjectMyDoc(folder: folder, name: "Changed"), "first open is idempotent")

        let snapshot = try store.scan()
        let path = folder + "/My Doc.md"
        XCTAssertEqual(snapshot.sheets.first { $0.path == path }?.content, "# Deal\n")
        XCTAssertFalse(snapshot.root.groups.contains { $0.name == "Projects" }, "Projects stays out of Folders")
        XCTAssertTrue(snapshot.search("Deal").contains { $0.sheet.path == path })
        XCTAssertTrue(AICorpus.chunks(from: snapshot.sheets).contains { $0.path == path })
        XCTAssertFalse(snapshot.projects[0].files.contains { $0.name == "My Doc.md" })
        XCTAssertEqual(snapshot.projects[0].countLine, "0 items")
    }

    func testLegacyAINameAndHistoryMigrateOnce() throws {
        let store = LibraryStore(root: root)
        let folder = try store.createProject(name: "Deal")
        let dir = root.appendingPathComponent(folder)
        try Data("old".utf8).write(to: dir.appendingPathComponent("Synthesis.md"))
        let history = dir.appendingPathComponent(".history")
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
        try Data("older".utf8).write(to: history.appendingPathComponent("Synthesis-2026-10-17-120000.md"))

        XCTAssertEqual(try store.migrateProjectMasterDocs(), .init(projects: 1, documents: 1, history: 1, conflicts: 0))
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("AI Doc.md"), encoding: .utf8), "old")
        XCTAssertTrue(FileManager.default.fileExists(atPath: history.appendingPathComponent("AI Doc-2026-10-17-120000.md").path))
        XCTAssertEqual(try store.migrateProjectMasterDocs(), .init(projects: 1, documents: 0, history: 0, conflicts: 0))
    }

    func testCardsBadgeAndHeadingSyncArePure() {
        let ai = "# Deal · AI Doc\n\n## For My Doc\n\n- New [fact](a)\n- Contradiction [here](b)\n\n## Sources\n"
        XCTAssertEqual(ProjectMasterDocs.forMyDocCount(ai), 2)
        XCTAssertEqual(ProjectMasterDocs.forMyDocCount("## For My Doc\n\nMy Doc is up to date"), 0)
        XCTAssertNil(ProjectMasterDocs.suggestionsLabel(0))
        XCTAssertEqual(ProjectMasterDocs.suggestionsLabel(1), "1 suggestion")
        XCTAssertEqual(ProjectMasterDocs.suggestionsLabel(6), "6 suggestions")
        XCTAssertEqual(ProjectMasterDocs.preview("# Deal\n\nMy **current** view."), "My current view.")
        XCTAssertEqual(ProjectMasterDocs.preview("# Deal · AI Doc\n\n## Where it stands\n\nA [cited](note.md) view.\n\n## For My Doc\n\n- Later"),
                       "A cited view.")
        XCTAssertEqual(ProjectMasterDocs.preview("# Deal · Highlights\n", empty: "Highlights appear here, or paste notes…"),
                       "Highlights appear here, or paste notes…")
        XCTAssertEqual(ProjectMasterDocs.preview("""
            # Deal · Highlights

            ## Kickoff

            > [!excerpt]
            > Built the best robot.
            >
            > From [Kickoff · ¶1 · Nov 28, 2026](../../Work/kickoff.md#:~:text=Built)
            """), "Built the best robot.")
        XCTAssertEqual(ProjectMasterDocs.cardColumns(width: 700, phone: false), 2)
        XCTAssertEqual(ProjectMasterDocs.cardColumns(width: 700, phone: true), 1)
        XCTAssertTrue(ProjectMasterDocs.isInitialMyDoc("# Deal\n", name: "Deal"))
        XCTAssertFalse(ProjectMasterDocs.isInitialMyDoc("# Deal\n\nA position.\n", name: "Deal"))
        let mine = "# Deal\n\n## Decision\n\nMine"
        let theirs = "# Deal · AI Doc\n\n## Decision\n\nTheirs"
        XCTAssertEqual(ProjectMasterDocs.syncedIndex(from: mine, index: 22, to: theirs), 17)
    }

    func testMyDocChoiceRoundTripsAsOneRelativePreambleLine() {
        let path = "Projects/Deal/project.md"
        let original = "# Deal\n\nStatus: active\n\nA careful description.\n\n## Notes\n- [Memo](../../Work/memo.md)\n"
        let chosen = ProjectFile.settingMyDoc("Work/memo.md", in: original, path: path)
        XCTAssertTrue(chosen.contains("My Doc: ../../Work/memo.md\n"), chosen)
        XCTAssertEqual(ProjectFile.parse(chosen, path: path).myDocPath, "Work/memo.md")
        XCTAssertEqual(ProjectFile.settingMyDoc(nil, in: chosen, path: path), original)

        let outside = ProjectFile.settingMyDoc("elsewhere.md", in: original, path: path)
        let listed = ProjectFile.adding(title: "Elsewhere", target: "elsewhere.md", section: .notes, to: outside, path: path)
        XCTAssertEqual(ProjectFile.parse(listed, path: path).myDocPath, "elsewhere.md")
        XCTAssertTrue(ProjectFile.parse(listed, path: path).entries.contains { $0.target == "elsewhere.md" },
                      "Any Note becomes a project item as well as My Doc")

        let moved = ProjectFile.remapping(from: "Work/memo.md", to: "Archive/new-memo.md", descendants: false,
                                          in: chosen, path: path)
        XCTAssertEqual(ProjectFile.parse(moved, path: path).myDocPath, "Archive/new-memo.md")
        XCTAssertEqual(ProjectMasterDocs.myDocPath(project: Project(folder: "Projects/Deal", text: moved),
                                                   livePaths: ["Archive/new-memo.md"]), "Archive/new-memo.md")
        XCTAssertEqual(ProjectMasterDocs.myDocPath(project: Project(folder: "Projects/Deal", text: moved), livePaths: []),
                       "Projects/Deal/My Doc.md", "a missing or trashed choice falls back")
    }

    func testProjectSectionsAndMasterDocBreakpoint() {
        XCTAssertEqual(ProjectColumn.sectionOrder, ["title", "count", "docs", "items", "ask"])
        XCTAssertEqual(ProjectMasterDocs.cardColumns(width: 519, phone: false), 1)
        XCTAssertEqual(ProjectMasterDocs.cardColumns(width: 520, phone: false), 2)
        XCTAssertEqual(ProjectMasterDocs.cardColumns(width: 800, phone: true), 1)
    }

    func testNoMyDocConsumerBypassesTheResolver() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("ECPad")
        let files = try FileManager.default.subpathsOfDirectory(atPath: source.path).filter { $0.hasSuffix(".swift") }
        for file in files {
            let text = try String(contentsOf: source.appendingPathComponent(file), encoding: .utf8)
            XCTAssertFalse(text.contains("ProjectMasterDocs.myPath("), "legacy direct path in \(file)")
            XCTAssertFalse(text.contains("project.myDocPath"), "project consumers must use ProjectMasterDocs.myDocPath(project:livePaths:) in \(file)")
        }
    }
}
