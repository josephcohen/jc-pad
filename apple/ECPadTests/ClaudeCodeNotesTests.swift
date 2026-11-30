import XCTest

/// Claude Code's drop box: every `.md` directly inside `<project>/Claude Code/` is a project item
/// written by Claude, listed without a line in `project.md`, read by the AI Doc as Claude's
/// research, never a note of the library, and deleted to the Trash. Temp libraries only.
@MainActor
final class ClaudeCodeNotesTests: XCTestCase {
    private static let project = "Projects/Pricing"
    private static let notes = project + "/Claude Code"
    private var roots: [URL] = []

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots = []
        super.tearDown()
    }

    // MARK: Pure

    func testCardTakesTheFirstHeadingAndTheFirstLineUnderIt() {
        let text = "# Olto at 3995\r\n\r\n## Summary\r\n\r\n  **Margin** holds:   wrap attach   [rate](https://x.y) rises.  \r\nMore."
        XCTAssertEqual(ClaudeCodeNotes.card(text, fileName: "olto.md"),
                       .init(title: "Olto at 3995", excerpt: "Margin holds: wrap attach rate rises."))
        XCTAssertEqual(ClaudeCodeNotes.card("Just findings.\n", fileName: "2026-11-12 findings.md"),
                       .init(title: "2026-11-12 findings", excerpt: "Just findings."), "no heading: the file's name")
        XCTAssertEqual(ClaudeCodeNotes.card("", fileName: "empty.md"), .init(title: "empty", excerpt: ""))
        XCTAssertEqual(ClaudeCodeNotes.card("Intro line\n# Title\nBody", fileName: "x.md").title, "Title")
    }

    func testOnlyVisibleMarkdownFilesAreNotes() {
        XCTAssertTrue(ClaudeCodeNotes.isNote("pricing.md"))
        XCTAssertTrue(ClaudeCodeNotes.isNote("Pricing.MD"))
        XCTAssertFalse(ClaudeCodeNotes.isNote("pricing.txt"))
        XCTAssertFalse(ClaudeCodeNotes.isNote(".pricing.md"))
        XCTAssertEqual(ClaudeCodeNotes.placeholderNote(".pricing.md.icloud"), "pricing.md")
        XCTAssertNil(ClaudeCodeNotes.placeholderNote(".data.csv.icloud"))
        XCTAssertNil(ClaudeCodeNotes.placeholderNote("pricing.md"))
    }

    /// Listed in `project.md` and present in the folder: one item. A listed one gone: missing.
    /// One iCloud has not downloaded: “In iCloud · Downloading…”. Default kind Research.
    func testItemsComeFromTheFolderOnceEach() throws {
        let listed = Self.notes + "/listed.md", extra = Self.notes + "/extra.md"
        let pending = Self.notes + "/pending.md", gone = Self.notes + "/gone.md"
        let path = ProjectFile.path(folder: Self.project)
        var text = ProjectFile.initial(name: "Pricing")
        for target in [listed, gone] {
            text = ProjectFile.adding(title: "Old label", target: target, section: .claudeCode, to: text, path: path)
        }
        let day = Date(timeIntervalSince1970: 1_000_000)
        let project = Project(folder: Self.project, text: text, claudeNotes: [
            .init(path: extra, size: 10, modified: day), .init(path: listed, size: 10, modified: day),
            .init(path: pending, size: 0, modified: day, contentAvailable: false),
        ])
        func document(_ path: String, _ content: String, available: Bool = true) -> SheetMeta {
            SheetMeta(path: path, title: "", excerpt: "", mtime: day, group: Self.notes, content: content, contentAvailable: available)
        }
        let library = ProjectItems.Library(sheets: [:], documents: [
            listed: document(listed, "# Margin\n\nHolds at 3995."),
            extra: document(extra, "Wrap attach rate is 40%."),
            pending: document(pending, "", available: false),
        ])
        let items = ProjectItems.items(project, library: library)
        XCTAssertEqual(items.filter { $0.target == listed }.count, 1, "listed and present: shown once")
        XCTAssertEqual(Set(items.map(\.target)), [listed, extra, pending, gone])
        XCTAssertTrue(items.allSatisfy { $0.type == .claudeCode })

        let margin = try XCTUnwrap(items.first { $0.target == listed })
        XCTAssertEqual(margin.title, "Margin")
        XCTAssertEqual(margin.subtitle, "Claude Code")
        XCTAssertEqual(margin.excerpt, "Holds at 3995.")
        XCTAssertEqual(margin.date, day)
        XCTAssertEqual(margin.kind, .research)
        XCTAssertEqual(margin.kindChosen, false)
        XCTAssertEqual(margin.tags.first, "Claude Code")
        XCTAssertEqual(items.first { $0.target == extra }?.title, "extra")
        let downloading = items.first { $0.target == pending }
        XCTAssertEqual(downloading?.state, .live)
        XCTAssertEqual(downloading?.excerpt, "In iCloud · Downloading…")
        XCTAssertEqual(items.first { $0.target == gone }?.state, .missing)
        XCTAssertEqual(project.countLine, "4 items (4 Claude Code notes)")
    }

    // MARK: The scan

    /// Direct `.md` children only: no subfolders, other files or hidden files; never notes of
    /// the library, its folders or search.
    func testTheScanListsTheFolderAndKeepsItOutOfTheLibrary() throws {
        let root = try library()
        try write(Self.notes + "/sub/deeper.md", "# Deeper")
        try write(Self.notes + "/table.csv", "a,b")
        try write(Self.notes + "/.hidden.md", "# Hidden")
        try write(Self.notes + "/.later.md.icloud", "")
        let snapshot = try LibraryStore(root: root).scan()
        let project = try XCTUnwrap(snapshot.projects.first { $0.folder == Self.project })
        XCTAssertEqual(project.claudeNotes.map(\.path), [Self.notes + "/later.md", Self.notes + "/olto.md"])
        XCTAssertEqual(project.claudeNotes.map(\.contentAvailable), [false, true])
        XCTAssertTrue(project.files.isEmpty, "the folder is not a file beside project.md")
        XCTAssertEqual(snapshot.projectDocuments[Self.notes + "/olto.md"]?.content, "# Olto at 3995\n\nMargin holds.")
        XCTAssertEqual(snapshot.projectDocuments[Self.notes + "/later.md"]?.contentAvailable, false)
        XCTAssertFalse(snapshot.sheets.contains { $0.path.contains("Claude Code") }, "never a note of the library")
        XCTAssertFalse(snapshot.root.groups.contains { $0.name == ProjectFile.folder })
    }

    // MARK: The model

    /// Claude Code writes a file from outside the app: the library watcher's rescan lists it, the
    /// AI Doc and Export for Claude read it as Claude's, nothing treats it as the writer's note,
    /// and Delete moves it to the Trash (Undo puts it back).
    func testANewFileIsListedAfterARefreshAndDeletesToTheTrash() async throws {
        let root = try library()
        let model = makeModel(support: root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-support"))
        await model.openLibrary(root, persist: false)
        try await until { model.project(Self.project) != nil && model.snapshot.sheets.count == 1 }
        let path = Self.notes + "/wrap.md"
        XCTAssertFalse(model.projectItems(Self.project).contains { $0.target == path })

        let url = try write(path, "# Wrap attach rate\n\nForty percent of buyers add a wrap.")
        XCTAssertFalse(LibraryWatcher.ignores(url), "the watcher rescans for it")
        await model.refresh()
        try await until { model.projectItems(Self.project).contains { $0.target == path } }

        let item = try XCTUnwrap(model.projectItems(Self.project).first { $0.target == path })
        XCTAssertEqual(item.type, .claudeCode)
        XCTAssertEqual(item.title, "Wrap attach rate")
        XCTAssertEqual(item.excerpt, "Forty percent of buyers add a wrap.")
        XCTAssertTrue(model.projectSections(Self.project).items.contains { $0.target == path }, "an item, not a Draft")
        XCTAssertFalse(model.isClaudeWritten(path))
        XCTAssertFalse(model.snapshot.sheets.contains { $0.path == path })
        XCTAssertNil(try String(contentsOf: root.appendingPathComponent(ProjectFile.path(folder: Self.project)), encoding: .utf8)
            .range(of: "wrap.md"), "nothing is written into project.md")
        let material = try XCTUnwrap(model.projectSynthesisItems(Self.project).first { $0.title == "Wrap attach rate" })
        XCTAssertEqual(material.type, ClaudeCodeNotes.synthesisType)
        XCTAssertEqual(material.text?.contains("Forty percent"), true)
        XCTAssertTrue(model.projectExportItems(Self.project).contains { $0.title == "Wrap attach rate" })
        XCTAssertTrue(model.project(Self.project)?.countLine.contains("2 Claude Code notes") == true)
        XCTAssertEqual(model.claudeCodeNote(path)?.content, "# Wrap attach rate\n\nForty percent of buyers add a wrap.")

        let undo = UndoManager()
        model.undoManager = undo
        ProjectArtifact.RemovalAction(item).perform(model, folder: Self.project, target: path)
        XCTAssertFalse(model.projectItems(Self.project).contains { $0.target == path }, "gone at once")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(".trash/wrap.md").path))
        await model.refresh()
        XCTAssertFalse(model.projectItems(Self.project).contains { $0.target == path }, "and stays gone")
        XCTAssertNil(model.errorMessage)

        try await until { undo.canUndo }
        undo.undo()
        try await until { FileManager.default.fileExists(atPath: url.path) }
        await model.refresh()
        try await until { model.projectItems(Self.project).contains { $0.target == path && $0.state == .live } }
    }

    /// `![Title](charts/name.png)` in a note: the note editor resolves it under the note's
    /// `Claude Code/charts/` and draws it; the picture is never an item or a file of the project;
    /// Claude reads `[image]` in its place; deleting the note leaves the picture alone.
    func testChartsShowInTheNoteAndStayOutOfTheProject() async throws {
        let root = try library()
        let chart = root.appendingPathComponent(Self.notes + "/charts/margin.png")
        try FileManager.default.createDirectory(at: chart.deletingLastPathComponent(), withIntermediateDirectories: true)
        try TestImage.data(width: 1600, height: 900).write(to: chart)
        let path = Self.notes + "/margin.md"
        let text = "# Margin at 3995\n\nWhy it holds.\n\n![Margin by price](charts/margin.png)\n\nAfter the chart.\n"
        try write(path, text)
        let model = makeModel(support: root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-support"))
        await model.openLibrary(root, persist: false)
        try await until { model.project(Self.project)?.claudeNotes.count == 2 }

        let project = try XCTUnwrap(model.project(Self.project))
        XCTAssertEqual(project.claudeNotes.map(\.name), ["margin.md", "olto.md"])
        XCTAssertTrue(project.files.isEmpty)
        XCTAssertFalse(model.projectItems(Self.project).contains { $0.target.contains("charts") }, "a picture is never an item")
        XCTAssertEqual(model.projectItems(Self.project).first { $0.target == path }?.excerpt, "Why it holds.")
        let material = try XCTUnwrap(model.projectSynthesisItems(Self.project).first { $0.title == "Margin at 3995" }?.text)
        XCTAssertTrue(material.contains("[image]"), material)
        XCTAssertFalse(material.contains("charts/margin.png"), material)

        // It opens in the note editor (2026-11-12), its pictures resolving from its folder.
        model.openProjectItem(try XCTUnwrap(model.projectItems(Self.project).first { $0.target == path }))
        try await until { model.openSheet?.path == path && model.editor.text == text }
        let folder = try XCTUnwrap(model.editor.imageFolder)
        XCTAssertEqual(folder.standardizedFileURL.path, chart.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path)
        XCTAssertEqual(EditorImages.resolve("charts/margin.png", folder: folder)?.path, chart.standardizedFileURL.path)
        model.openProjectItem(try XCTUnwrap(model.projectItems(Self.project).first { $0.target == Self.notes + "/olto.md" }))
        try await until { model.editor.text == "# Olto at 3995\n\nMargin holds." }

        let item = try XCTUnwrap(model.projectItems(Self.project).first { $0.target == path })
        ProjectArtifact.RemovalAction(item).perform(model, folder: Self.project, target: path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: chart.path), "pictures may be shared: they stay")
    }

    /// The chart drawn in the editor, from the folder the model gives it (a synchronous
    /// test: thumbnails decode while the run loop spins). PNGs: `claude-code-note-chart-<light|dark>.png`.
    func testChartSnapshot() throws {
        let root = try library()
        try FileManager.default.createDirectory(at: root.appendingPathComponent(Self.notes + "/charts"), withIntermediateDirectories: true)
        try TestImage.data(width: 1600, height: 900).write(to: root.appendingPathComponent(Self.notes + "/charts/margin.png"))
        let path = Self.notes + "/margin.md"
        let text = "# Margin at 3995\n\nWhy it holds.\n\n![Margin by price](charts/margin.png)\n\nAfter the chart.\n"
        try write(path, text)
        let folder = try XCTUnwrap(LibraryStore(root: root).fileURL(path)?.deletingLastPathComponent())
        for dark in [false, true] {
            var kind: ImageBlock.Kind?
            let data = try XCTUnwrap(EditorSnapshotTests.render(text, dark: dark, size: NSSize(width: 900, height: 800), imageFolder: folder) { c in
                kind = c.storage.imageRanges().first.flatMap { c.storage.attribute(.mdImage, at: $0.location, effectiveRange: nil) as? ImageBlock }?.kind
            })
            XCTAssertEqual(kind, .image, "the chart is found and drawn, not a placeholder")
            print("snapshot: \(try EditorSnapshotTests.write(data, name: "claude-code-note-chart-" + (dark ? "dark" : "light")).path)")
        }
    }

    // MARK: Helpers

    private var root: URL { roots[0] }

    /// A library with one note and the project “Pricing” whose `Claude Code/` holds `olto.md`.
    private func library() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ecpad-claude-code-\(UUID().uuidString)", isDirectory: true)
        roots.append(root)
        roots.append(root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-support"))
        try write("Work/plan.md", "# Plan\n\nMine.")
        try write(ProjectFile.path(folder: Self.project), ProjectFile.initial(name: "Pricing"))
        try write(Self.notes + "/olto.md", "# Olto at 3995\n\nMargin holds.")
        return root
    }

    @discardableResult
    private func write(_ path: String, _ text: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func makeModel(support: URL) -> AppModel {
        AppModel(lock: AppLock(enabled: false),
                 connectionURL: { _ in support.appendingPathComponent("connections.json") },
                 pinsURL: { _ in support.appendingPathComponent("pins.json") },
                 journalURL: { _ in support.appendingPathComponent("journal.json") },
                 sharedSettingsURL: { root in root.appendingPathComponent(".ecpad/settings.json") },
                 claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                 sharedClaudeNotesURL: { root in root.appendingPathComponent(".ecpad/claude-notes.json") },
                 voiceNotesURL: { _ in support.appendingPathComponent("voice-notes.json") },
                 draftsURL: { _ in support.appendingPathComponent("drafts") },
                 saveLibraryLocation: { _, _ in }, restoreLibraryLocation: { nil }, clearLibraryLocation: {},
                 libraryStateRoot: nil, cloudLibrary: nil, automaticCloudLibrarySource: nil,
                 startsCloudOfferMonitor: false, preferenceMirror: nil)
    }

    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for model state")
    }
}
