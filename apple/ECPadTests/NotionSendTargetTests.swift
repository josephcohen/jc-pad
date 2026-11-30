import XCTest

/// File › Send to Notion… sends what the detail shows, and a project file's draft is the file.
@MainActor
final class NotionSendTargetTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-notion-target-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private static let deal = "Projects/Deal"
    private static let claudeNote = "Projects/Deal/Claude Code/pricing.md"

    /// The note rule: the open library note unless trashed, else the open Claude Code note.
    func testTheNoteToSendIsTheOpenNoteOrTheClaudeCodeNoteNeverOneInTheTrash() {
        func note(_ path: String) -> SheetMeta {
            SheetMeta(path: path, title: "T", excerpt: "", mtime: .distantPast, group: "", content: "")
        }
        let plan = note("Work/plan.md"), trashed = note(GroupID.trash + "/plan.md"), claude = note(Self.claudeNote)
        XCTAssertEqual(AppModel.notionNote(sheet: plan, claudeCode: nil)?.path, "Work/plan.md")
        XCTAssertEqual(AppModel.notionNote(sheet: nil, claudeCode: claude)?.path, Self.claudeNote, "a Claude Code note has no library sheet")
        XCTAssertNil(AppModel.notionNote(sheet: trashed, claudeCode: nil), "a note in the Trash is never sent")
        XCTAssertNil(AppModel.notionNote(sheet: trashed, claudeCode: claude))
        XCTAssertNil(AppModel.notionNote(sheet: nil, claudeCode: nil), "nothing open")
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    func testTheCommandSendsTheNoteTheFileOrTheAIDocShown() async throws {
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        try ProjectPageTests.writeProject(library, name: "Deal", entries: [("Work/plan.md", .notes), ("https://example.com/report", .links)])
        for (path, data) in [("Work/plan.md", Data("# Plan\n\nThe plan.".utf8)),
                             (Self.deal + "/Board Deck.pdf", Data("%PDF-1.4 deck".utf8)),
                             (Self.deal + "/AI Doc.md", Data("# AI Doc\n\n## Where it stands\n\nClose to a deal.".utf8)),
                             (Self.claudeNote, Data("# Pricing research\n\nWhy the price should move.\n\n![](chart.png)".utf8))] {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        await model.openLibrary(library, persist: false)
        try await until { model.projects.count == 1 && model.projectItems(Self.deal).contains { $0.type == .file }
            && model.projectSynthesisText(Self.deal) != nil && model.snapshot.sheets.contains { $0.path == "Work/plan.md" }
            && model.claudeCodeNote(Self.claudeNote) != nil }

        let missing = ProjectItem(type: .file, title: "Gone", target: Self.deal + "/gone.pdf", subtitle: "", state: .missing)
        XCTAssertFalse(ProjectArtifact.sendsToNotion(missing))
        model.sendProjectFileToNotion(missing)
        model.sendProjectFileToNotion(ProjectItem(type: .file, title: "Gone", target: Self.deal + "/gone.pdf", subtitle: ""))
        XCTAssertNil(model.notionDraft, "a file not in the library makes no draft")

        model.openNote("Work/plan.md")
        try await until { model.openSheetMeta?.path == "Work/plan.md" }
        XCTAssertEqual(model.notionSendTarget, .note)

        let file = try XCTUnwrap(model.projectItems(Self.deal).first { $0.type == .file })
        XCTAssertEqual(file.target, Self.deal + "/Board Deck.pdf")
        XCTAssertTrue(ProjectArtifact.sendsToNotion(file))
        model.openProjectItem(file)
        XCTAssertEqual(model.projectPreview?.target, file.target)
        XCTAssertEqual(model.notionSendTarget, .file(file))
        model.sendToNotion()
        let url = try XCTUnwrap(model.libraryFileURL(file.target))
        XCTAssertEqual(model.notionDraft, AppModel.NotionDraft(path: Self.deal + "/Board Deck.pdf", title: "Board Deck",
                                                                body: .file(url, name: "Board Deck.pdf")))
        XCTAssertTrue(model.showNotionSend)

        model.showNotionSend = false
        model.openProjectSynthesis(Self.deal)
        XCTAssertEqual(model.notionSendTarget, .synthesis(folder: Self.deal))
        model.sendToNotion()
        let project = try XCTUnwrap(model.project(Self.deal))
        XCTAssertEqual(model.notionDraft?.path, project.synthesisPath)
        XCTAssertEqual(model.notionDraft?.title, "Deal · AI Doc")
        guard case .markdown(let text, _) = model.notionDraft?.body else { return XCTFail("the AI Doc goes as Markdown") }
        XCTAssertTrue(text.contains("Close to a deal."))

        let link = try XCTUnwrap(model.projectItems(Self.deal).first { $0.type == .link })
        XCTAssertFalse(ProjectArtifact.sendsToNotion(link))
        model.openProjectItem(link)
        XCTAssertNil(model.notionSendTarget, "a link shown: nothing to send, the item is off")

        // A project's Claude Code note, open in the editor (no library sheet): sent as a note.
        model.openNote(Self.claudeNote)
        try await until { model.isClaudeCodeNoteOpen && model.editor.text.contains("Why the price") }
        XCTAssertNil(model.openSheetMeta)
        XCTAssertEqual(model.openNotionNote?.path, Self.claudeNote)
        XCTAssertEqual(model.notionSendTarget, .note)
        model.showNotionSend = false
        model.sendToNotion()
        XCTAssertTrue(model.showNotionSend)
        XCTAssertEqual(model.notionDraft?.path, Self.claudeNote, "remembered under its own path")
        XCTAssertEqual(model.notionDraft?.title, "Pricing research")
        guard case .markdown(let note, let folder) = model.notionDraft?.body else { return XCTFail("a note goes as Markdown") }
        XCTAssertTrue(note.contains("Why the price should move."))
        XCTAssertEqual(folder?.standardizedFileURL, library.appendingPathComponent(Self.deal + "/Claude Code").standardizedFileURL,
                       "its own folder holds its images")
    }
}
