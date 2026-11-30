import AppKit
import XCTest

/// Every iOS removal route hides the pending live path before SwiftUI renders the swiped row again,
/// while the filesystem rescan remains the snapshot source of truth. Tests use only temp libraries.
@MainActor
final class NoteRemovalTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots = []
        super.tearDown()
    }

    func testSnapshotUpsertRemainsLimitedToWritesWithinOneFolder() throws {
        let live = SheetMeta(path: "Work/note.md", title: "Note", excerpt: "Words", mtime: .now,
                             group: "Work", content: "# Note\n\nWords", contentAvailable: false)
        var snapshot = LibrarySnapshot(root: .init(name: "", path: "", sheetCount: 1, groups: []),
                                       sheets: [live], trash: [])
        var moved = live
        moved.path = ".trash/note.md"
        moved.group = GroupID.trash

        XCTAssertFalse(snapshot.upsert(moved, replacing: live.path))
        XCTAssertEqual(snapshot.sheets.map(\.path), [live.path])
        XCTAssertTrue(snapshot.trash.isEmpty)

        var saved = live
        saved.title = "Saved"
        saved.content = "# Saved"
        XCTAssertTrue(snapshot.upsert(saved, replacing: live.path))
        XCTAssertEqual(snapshot.sheets.map(\.title), ["Saved"])
    }

    func testCardDeleteImmediatelyLeavesEveryLiveNoteList() async throws {
        let (model, _) = try await makeModel()
        let path = "Work/delete-me.md"
        let sheet = try XCTUnwrap(model.snapshot.sheets.first { $0.path == path })
        let undo = UndoManager()
        model.undoManager = undo
        model.togglePin(sheet)

        // Warm the memoized All/folder/project cards and metadata before the swipe.
        for scope in [NoteScope.all, .folder("Work"), .project(Self.project)] {
            model.selectScope(scope)
            XCTAssertTrue(model.noteCards(tag: nil).cards.paths.contains(path))
        }
        XCTAssertNotNil(model.noteCardMetadata()[path])
        XCTAssertTrue(model.homeRecentSheets.contains { $0.path == path })
        XCTAssertTrue(model.projectSidebarNotes().pinned.contains { $0.path == path })

        model.moveToTrash(sheet)

        XCTAssertTrue(model.pendingRemovals.contains(path))
        XCTAssertTrue(model.snapshot.sheets.contains { $0.path == path }, "the rescan remains snapshot source of truth")
        XCTAssertFalse(model.searchResults("Delete me").contains { $0.sheet.path == path })
        XCTAssertFalse(model.homeRecentSheets.contains { $0.path == path })
        XCTAssertFalse(model.projectSidebarNotes().pinned.contains { $0.path == path })
        for scope in [NoteScope.all, .folder("Work"), .project(Self.project)] {
            model.selectScope(scope)
            XCTAssertFalse(model.noteCards(tag: nil).cards.paths.contains(path), "\(scope)")
        }
        XCTAssertNil(model.noteCardMetadata()[path])
        XCTAssertFalse(model.projectItems(Self.project).contains { $0.target == path })
        XCTAssertFalse(model.projectItems(Self.project).contains { $0.target.hasSuffix("delete-me.md") })

        try await until { model.snapshot.trash.contains { $0.path.hasSuffix("delete-me.md") } }
        XCTAssertTrue(model.pendingRemovals.isEmpty)
        XCTAssertTrue(model.projectItems(Self.project).contains { $0.state == .inTrash })

        try await until { undo.canUndo }
        undo.undo()
        try await until { model.snapshot.sheets.contains { $0.path == path } }
        XCTAssertTrue(model.snapshot.sheets.contains { $0.path == path })
        XCTAssertTrue(model.noteCards(tag: nil).cards.paths.contains(path))
    }

    func testProjectRemoveImmediatelyDropsItsItemWithoutDeletingTheNote() async throws {
        let (model, root) = try await makeModel()
        let item = try XCTUnwrap(model.projectItems(Self.project).first { $0.target == "Work/keep-me.md" })

        ProjectArtifact.RemovalAction(item).perform(model, folder: Self.project, target: item.target)

        XCTAssertFalse(model.projectItems(Self.project).contains { $0.target == item.target })
        XCTAssertTrue(model.snapshot.sheets.contains { $0.path == item.target })
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(item.target).path))
    }

    /// The iPhone/iPad project page: a swiped Delete leaves the page at once and stays gone after the
    /// rescan publishes the note as In Trash (the Mac page keeps its muted In Trash card); Undo
    /// lists it again.
    func testProjectPageDeleteStaysGoneAfterTheRescan() async throws {
        let (model, _) = try await makeModel()
        let path = "Work/delete-me.md"
        let sheet = try XCTUnwrap(model.snapshot.sheets.first { $0.path == path })
        let undo = UndoManager()
        model.undoManager = undo
        func listed(phone: Bool) -> [ProjectItem] {
            ProjectColumn.listedItems(model.projectItems(Self.project), hidesTrashed: phone, claudeWritten: model.isClaudeWritten)
        }
        XCTAssertTrue(listed(phone: true).contains { $0.target == path })

        model.moveToTrash(sheet)

        XCTAssertFalse(listed(phone: true).contains { $0.title == "Delete me" }, "gone at once")
        try await until { model.snapshot.trash.contains { $0.path.hasSuffix("delete-me.md") } }
        XCTAssertFalse(listed(phone: true).contains { $0.title == "Delete me" }, "and after the rescan")
        XCTAssertTrue(listed(phone: false).contains { $0.state == .inTrash }, "the Mac's In Trash card")
        XCTAssertTrue(listed(phone: true).contains { $0.target == "Work/keep-me.md" })

        try await until { undo.canUndo }
        undo.undo()
        try await until { listed(phone: true).contains { $0.target == path } }
    }

    /// A project's copied file's card Delete: off the page at once, to the Trash, its entry gone;
    /// a rescan does not bring it back; Undo puts it back where it was and lists it again.
    func testProjectFileDeleteLeavesThePageAtOnceAndUndoBringsItBack() async throws {
        let (model, root) = try await makeModel()
        let file = Self.project + "/numbers.csv"
        let undo = UndoManager()
        model.undoManager = undo
        let item = try XCTUnwrap(model.projectItems(Self.project).first { $0.target == file })
        XCTAssertEqual(NoteCardSwipeAction.context(projectItem: item, hasNote: false), .projectFile)
        let original = try Data(contentsOf: root.appendingPathComponent(file))

        ProjectArtifact.RemovalAction(item).perform(model, folder: Self.project, target: file)

        XCTAssertFalse(model.projectItems(Self.project).contains { $0.target == file }, "gone at once")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(file).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(".trash/numbers.csv").path))
        XCTAssertFalse(model.project(Self.project)?.entries.contains { $0.target == file } ?? true, "its entry left project.md")
        await model.refresh()
        XCTAssertFalse(model.projectItems(Self.project).contains { $0.target == file }, "and stays gone")
        XCTAssertNil(model.errorMessage)

        try await until { undo.canUndo }
        undo.undo()
        try await until { model.projectItems(Self.project).contains { $0.target == file && $0.state == .live } }
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(file).path))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(file)), original, "Undo restores the file bytes")
        XCTAssertEqual(model.project(Self.project)?.entries.first { $0.target == file }?.section, .data, "listed where it was")
    }

    func testProjectFileCardCanDeleteAFileDiscoveredWithoutAListEntry() async throws {
        let (model, root) = try await makeModel()
        let path = Self.project + "/text.txt"
        let bytes = Data("hello world!\n".utf8)
        try bytes.write(to: root.appendingPathComponent(path))
        await model.refresh()
        try await until { model.projectItems(Self.project).contains { $0.target == path } }
        let item = try XCTUnwrap(model.projectItems(Self.project).first { $0.target == path })
        XCTAssertFalse(model.project(Self.project)?.entries.contains { $0.target == path } ?? true)

        ProjectArtifact.RemovalAction(item).perform(model, folder: Self.project, target: path)

        XCTAssertFalse(model.projectItems(Self.project).contains { $0.target == path })
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(".trash/text.txt")), bytes)
        await model.refresh()
        XCTAssertFalse(model.projectItems(Self.project).contains { $0.target == path }, "a scan must not add it back")
        XCTAssertTrue(model.projectItems(Self.project).contains { $0.target == Self.project + "/numbers.csv" })
    }

    /// Remove on a link or a missing item takes only its line; the notes stay.
    func testProjectRemoveDropsALinkAtOnce() async throws {
        let (model, _) = try await makeModel()
        let link = try XCTUnwrap(model.projectItems(Self.project).first { $0.type == .link })
        XCTAssertEqual(NoteCardSwipeAction.context(projectItem: link, hasNote: false), .projectItem)

        model.removeFromProject(folder: Self.project, target: link.target)

        XCTAssertFalse(model.projectItems(Self.project).contains { $0.target == link.target })
        await model.refresh()
        XCTAssertFalse(model.projectItems(Self.project).contains { $0.target == link.target })
        XCTAssertEqual(model.projectItems(Self.project).filter(\.isNote).count, 2)
    }

    func testMenuDeleteUsesTheSameImmediatePathForAnICloudLibrary() async throws {
        let container = try temporaryDirectory("cloud-container")
        let documents = container.appendingPathComponent("Documents", isDirectory: true)
        try writeLibrary(at: documents)
        let model = makeAppModel(support: container.appendingPathComponent("support"),
                                 cloud: CloudLibrary(containerURL: { container }))
        model.bootstrap()
        try await until { model.libraryLocationKind == .iCloud && model.snapshot.sheets.count == 2 }
        let sheet = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "Work/delete-me.md" })
        _ = model.noteCards(tag: nil)
        XCTAssertTrue(model.projectSidebarNotes().recent.contains { $0.path == sheet.path })

        model.moveToTrash(sheet)

        XCTAssertEqual(model.libraryLocationKind, .iCloud)
        XCTAssertTrue(model.snapshot.sheets.contains { $0.path == sheet.path })
        XCTAssertFalse(model.noteCards(tag: nil).cards.paths.contains(sheet.path))
        XCTAssertFalse(model.projectSidebarNotes().recent.contains { $0.path == sheet.path })
        XCTAssertNil(model.errorMessage)
    }

    func testFailedMoveReportsAnErrorAndKeepsTheRow() async throws {
        let (model, root) = try await makeModel()
        let sheet = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "Work/delete-me.md" })
        _ = model.noteCards(tag: nil)
        try FileManager.default.removeItem(at: root.appendingPathComponent(sheet.path))

        model.moveToTrash(sheet)

        XCTAssertEqual(model.errorTitle, "Couldn't Move to Trash")
        XCTAssertNotNil(model.errorMessage)
        XCTAssertTrue(model.pendingRemovals.isEmpty)
        XCTAssertTrue(model.snapshot.sheets.contains { $0.path == sheet.path })
        XCTAssertTrue(model.noteCards(tag: nil).cards.paths.contains(sheet.path))
    }

    private static let project = "Projects/Delete Test"

    private func makeModel() async throws -> (AppModel, URL) {
        let root = try temporaryDirectory("library")
        try writeLibrary(at: root)
        let model = makeAppModel(support: root.appendingPathComponent("support"))
        await model.openLibrary(root, persist: false)
        try await until { model.snapshot.sheets.count == 2 && model.project(Self.project) != nil }
        return (model, root)
    }

    private func makeAppModel(support: URL, cloud: CloudLibrary? = nil) -> AppModel {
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
                 libraryStateRoot: nil, cloudLibrary: cloud, automaticCloudLibrarySource: nil,
                 startsCloudOfferMonitor: false, preferenceMirror: nil)
    }

    private func writeLibrary(at root: URL) throws {
        let files = [
            ("Work/delete-me.md", "# Delete me\n\nThis card must disappear."),
            ("Work/keep-me.md", "# Keep me\n\nThis note remains."),
        ]
        for (path, text) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let projectPath = ProjectFile.path(folder: Self.project)
        var project = ProjectFile.initial(name: "Delete Test")
        for path in files.map({ $0.0 }) {
            project = ProjectFile.adding(title: (path as NSString).lastPathComponent, target: path,
                                         section: .notes, to: project, path: projectPath)
        }
        let numbers = Self.project + "/numbers.csv"
        project = ProjectFile.adding(title: "numbers.csv", target: numbers, section: .data, to: project, path: projectPath)
        project = ProjectFile.adding(title: "Market", target: "https://example.com/market", section: .links, to: project, path: projectPath)
        let projectURL = root.appendingPathComponent(projectPath)
        try FileManager.default.createDirectory(at: projectURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(project.utf8).write(to: projectURL)
        try Data("quarter,revenue\nQ3,12\n".utf8).write(to: root.appendingPathComponent(numbers))
    }

    private func temporaryDirectory(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ecpad-remove-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        roots.append(url)
        return url
    }

    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for model state")
    }
}
