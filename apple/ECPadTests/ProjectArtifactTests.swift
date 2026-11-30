import AppKit
import SwiftUI
import XCTest

/// A project's items as artifacts (2026-10-17): the cards' text by type, one or two to a row, the
/// arrows across the grid, kind chips only for kinds that have items; the “+” (New Text Note in
/// the real Inbox folder when there is one, Add Files…); Unfiled; the note's first line beside
/// the list. Temp libraries only.
@MainActor
final class ProjectArtifactTests: XCTestCase {
    private var fixture: PhoneFixtureLibrary?

    override func tearDown() {
        fixture?.tearDown()
        fixture = nil
        super.tearDown()
    }

    private func model() async throws -> AppModel {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-artifacts-\(UUID().uuidString)")
        let built = try await PhoneFixtureLibrary.build(root: root)
        fixture = built
        try await built.reopen()
        return try XCTUnwrap(built.model)
    }

    private let now = Date(timeIntervalSince1970: 1_792_000_000)

    func testCardTextByType() {
        var note = ProjectItem(type: .note, title: "Plan", target: "Work/plan.md", subtitle: "Work", date: now)
        note.excerpt = "Ship the editor."
        XCTAssertEqual(ProjectArtifact.text(note, sheet: nil, now: now).preview, "Ship the editor.")
        var voice = note
        voice.type = .voice
        XCTAssertEqual(ProjectArtifact.text(voice, sheet: nil, now: now).preview, "Ship the editor.")
        var meeting = note
        meeting.type = .meeting
        let content = "# Standup\n\nOctober 14, 2026 · Ana Ruiz, Ben Ode\n\n## Summary\n\nNotes."
        let sheet = SheetMeta(path: "Granola/a.md", title: "Standup", excerpt: MarkdownText.excerpt(content), mtime: now,
                              group: "Granola", content: content)
        XCTAssertEqual(ProjectArtifact.text(meeting, sheet: sheet, now: now).preview, "Notes.", "meeting boilerplate is not preview copy")
        var link = ProjectItem(type: .link, title: "Checklist", target: "https://example.com/x", subtitle: "example.com")
        link.detail = "A checklist."
        XCTAssertEqual(ProjectArtifact.text(link, sheet: nil, now: now), ProjectArtifact.Text(preview: "A checklist.", meta: "example.com"))
        // No summary: the address once (2026-11-14), never “example.com/report”, its URL and its host.
        var bare = ProjectItem(type: .link, title: "example.com/report", target: "https://example.com/report", subtitle: "example.com")
        bare.added = now
        let addedDate = NoteDates.card(now, now: now)
        XCTAssertEqual(ProjectArtifact.text(bare, sheet: nil, now: now), ProjectArtifact.Text(preview: "", meta: addedDate))
        bare.title = "Quarterly report"
        XCTAssertEqual(ProjectArtifact.text(bare, sheet: nil, now: now), ProjectArtifact.Text(preview: "example.com", meta: addedDate),
                       "a page title keeps the host, once")
        bare.added = nil
        XCTAssertEqual(ProjectArtifact.text(bare, sheet: nil, now: now), ProjectArtifact.Text(preview: "", meta: "example.com"))
        let pdf = ProjectItem(type: .file, title: "kit.pdf", target: "Projects/A/kit.pdf", subtitle: "PDF · 2 KB", date: now)
        XCTAssertEqual(ProjectArtifact.text(pdf, sheet: nil, pdfPages: 3, now: now).preview, "PDF · 3 pages")
        XCTAssertEqual(ProjectArtifact.text(pdf, sheet: nil, now: now).preview, "PDF · 2 KB")
        let gone = ProjectItem(type: .note, title: "Gone", target: "x.md", subtitle: "Not found", state: .missing)
        XCTAssertEqual(ProjectArtifact.text(gone, sheet: nil, now: now).preview, "Not found")
        XCTAssertEqual(ProjectArtifact.synthesisPreview("# AI Doc\n\n## Where it stands\n\nA **calm** tool.\n\n## Sources\n- [a](b)"), "A calm tool.")
    }

    /// iPhone/iPad project Items swipe like every note list (2026-10-19, Eddie: “I should have the
    /// same interactions”): a note gets its own swipes plus Remove; a copied file Delete; the rest
    /// Remove. A journal passage never offers the journal's Delete, Move or Pin.
    func testProjectItemsExposeTheNoteSwipesPlusRemove() {
        func titles(_ context: NoteCardSwipeAction.Context, _ edge: HorizontalEdge) -> [String] {
            NoteCardSwipeAction.actions(context, edge: edge).map(\.title)
        }
        XCTAssertEqual(titles(.projectNote, .leading), titles(.note, .leading))
        XCTAssertEqual(titles(.projectNote, .trailing), ["Delete", "Remove", "Move", "Pin"], "Delete first: the full swipe")
        XCTAssertEqual(Set(titles(.projectNote, .trailing)), Set(titles(.note, .trailing) + ["Remove"]))
        XCTAssertEqual(titles(.projectFile, .trailing), ["Delete"])
        XCTAssertEqual(titles(.projectItem, .trailing), ["Remove"])
        XCTAssertEqual(titles(.projectFile, .leading), [])
        XCTAssertEqual(titles(.projectItem, .leading), [])

        func context(_ type: ProjectItem.ItemType, _ state: ProjectItem.State = .live, hasNote: Bool = true) -> NoteCardSwipeAction.Context {
            NoteCardSwipeAction.context(projectItem: ProjectItem(type: type, title: "T", target: "a.md", subtitle: "", state: state),
                                        hasNote: hasNote)
        }
        XCTAssertEqual(context(.note), .projectNote)
        XCTAssertEqual(context(.meeting), .projectNote)
        XCTAssertEqual(context(.voice), .projectNote)
        XCTAssertEqual(context(.note, hasNote: false), .projectItem, "a note not (or no longer) in the library")
        XCTAssertEqual(context(.note, .inTrash), .projectItem)
        XCTAssertEqual(context(.note, .missing), .projectItem)
        XCTAssertEqual(context(.passage), .projectItem, "never the whole journal")
        XCTAssertEqual(context(.file), .projectFile)
        XCTAssertEqual(context(.file, .missing), .projectItem, "a listed file gone elsewhere: Remove its entry")
        XCTAssertEqual(context(.link), .projectItem)
        XCTAssertEqual(context(.claudeCode), .projectFile, "a Claude Code note lives in the project's folder: Delete")
        XCTAssertEqual(context(.claudeCode, .missing), .projectItem)
    }

    func testTheGrid() {
        XCTAssertEqual(ProjectArtifact.columns(width: 300, phone: false), 1)
        XCTAssertEqual(ProjectArtifact.columns(width: 340, phone: false), 2)
        XCTAssertEqual(ProjectArtifact.columns(width: 600, phone: true), 1, "the iPhone: one column")
        XCTAssertEqual(ProjectArtifact.step(from: nil, key: .downArrow, columns: 2, count: 5), 0)
        XCTAssertEqual(ProjectArtifact.step(from: nil, key: .upArrow, columns: 2, count: 5), 4)
        XCTAssertEqual(ProjectArtifact.step(from: 0, key: .rightArrow, columns: 2, count: 5), 1)
        XCTAssertEqual(ProjectArtifact.step(from: 1, key: .downArrow, columns: 2, count: 5), 3)
        XCTAssertEqual(ProjectArtifact.step(from: 3, key: .downArrow, columns: 2, count: 5), 4, "the last card, not past it")
        XCTAssertEqual(ProjectArtifact.step(from: 3, key: .upArrow, columns: 2, count: 5), 1)
        XCTAssertEqual(ProjectArtifact.step(from: 0, key: .leftArrow, columns: 2, count: 5), 0)
        XCTAssertNil(ProjectArtifact.step(from: nil, key: .downArrow, columns: 2, count: 0))
    }

    func testCopiedFileRemovalUsesDeleteAndMissingFilesUseUnlink() {
        let live = ProjectItem(type: .file, title: "text.txt", target: "Projects/Test/text.txt", subtitle: "TXT · 13 bytes")
        let deletion = ProjectArtifact.RemovalAction(live)
        XCTAssertEqual(deletion, .trash)
        XCTAssertEqual(deletion.title, "Delete")
        XCTAssertEqual(deletion.role, .destructive)

        for state in [ProjectItem.State.missing, .inTrash] {
            var gone = live
            gone.state = state
            XCTAssertEqual(ProjectArtifact.RemovalAction(gone), .unlink, "a missing file only has its list entry removed")
        }
        for type in [ProjectItem.ItemType.note, .meeting, .voice, .link, .passage] {
            var linked = live
            linked.type = type
            let removal = ProjectArtifact.RemovalAction(linked)
            XCTAssertEqual(removal, .unlink, "removing a \(type) must preserve its source")
            XCTAssertEqual(removal.title, "Remove from Project")
            XCTAssertNil(removal.role)
        }
    }

    func testKindChipsOnlyForKindsWithItems() {
        var a = ProjectItem(type: .note, title: "A", target: "a.md", subtitle: "")
        a.kind = .thinking
        var b = a
        b.target = "b.md"
        XCTAssertFalse(ProjectKindChips.shows([a, b], selected: nil), "one kind: no chips")
        b.kind = .research
        XCTAssertTrue(ProjectKindChips.shows([a, b], selected: nil))
        XCTAssertEqual(ProjectKindChips.kinds([a, b], selected: nil), [.thinking, .research], "no “Conversations 0”")
        XCTAssertEqual(ProjectKindChips.kinds([a], selected: .data), [.thinking, .data], "the chosen one stays to clear it")
    }

    /// New Text Note goes into the library's own Inbox folder when there is one (else the root), is
    /// listed in the project and opened; Add Files… copies the picked files in; a note with no
    /// folder is shown with none.
    func testThePlusAndNoFolder() async throws {
        let model = try await model()
        let folder = "Projects/Pad Launch"
        XCTAssertEqual(model.projectNoteFolder, GroupID.inbox, "no Inbox folder: the root")
        try fixture?.write("Inbox/loose.md", "# Loose\n\nA note in the real Inbox folder.")
        await model.refresh()
        // A refresh already under way can coalesce this one; wait for the scan that sees the folder.
        try await fixture?.until { model.projectNoteFolder == "Inbox" }
        model.newProjectNote(folder)
        try await fixture?.until { model.openSheet?.path.hasPrefix("Inbox/") == true }
        let made = try XCTUnwrap(model.openSheet?.path)
        XCTAssertTrue(model.isInProject(made, folder), "listed in the project")
        XCTAssertEqual(model.scopeTitle, "Pad Launch")
        XCTAssertEqual(ProjectItems.folderName(""), "", "no folder: nothing said")
        XCTAssertEqual(ProjectItems.folderName("Inbox"), "")

        model.requestAddFiles(toProject: folder)
        XCTAssertTrue(model.showProjectFileImporter)
        XCTAssertEqual(model.projectFileImporterFolder, folder)
        let picked = try XCTUnwrap(fixture?.root.appendingPathComponent("picked.csv"))
        try Data("a,b\n1,2\n".utf8).write(to: picked)
        model.finishProjectFileImport(.success([picked]))
        XCTAssertFalse(model.showProjectFileImporter)
        try await fixture?.until { model.project(folder)?.entries.contains { $0.target == folder + "/picked.csv" } == true }
    }

    /// Beside the sidebar and list the note starts level with the list's title; alone, lower.
    func testTheNoteLinesUpWithTheList() async throws {
        let model = try await model()
        model.setDrawer(open: true)
        model.isFocus = false
        model.alignEditorTop()
        XCTAssertEqual(model.editor.firstLineTop, Theme.standard.editorPadTopBesideList)
        model.isFocus = true
        XCTAssertNil(model.editor.firstLineTop)
        model.isFocus = false
        XCTAssertEqual(model.editor.firstLineTop, Theme.standard.editorPadTopBesideList)
    }
}
