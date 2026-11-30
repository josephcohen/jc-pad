import AppKit
import XCTest

/// Keep as Note's one rule (`KeptNote.place`, `AppModel.keepClaudeNote`): a note Claude wrote goes
/// beside its source, except when the source lives inside a project's own folder, which the library
/// never lists as a folder: then it goes to the Inbox and is listed in that project. The bug it
/// fixes: a draft kept from a project's AI Doc landed in `Projects/<name>/`, in no folder, not on
/// Home and not in the project. Synthetic notes in a temp library; fake streams.
@MainActor
final class KeptNoteTests: XCTestCase {
    private var root: URL!

    static let project = "Projects/Olto 2027 Price"
    static let aiDoc = project + "/AI Doc.md"
    static let myDoc = project + "/My Doc.md"
    static let highlights = project + "/Highlights.md"
    static let plain = "Work/plain.md"

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-kept-note-\(UUID().uuidString)")
    }

    private var library: URL { root.appendingPathComponent("library") }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    // MARK: The rule (pure)

    func testBesideTheSourceUnlessTheSourceIsInsideAProjectsFolder() {
        let projects = [Self.project, "Projects/Other"]
        XCTAssertEqual(KeptNote.place(source: Self.plain, folder: "Work", project: nil, projects: projects),
                       KeptNote.Place(folder: "Work", project: nil), "an ordinary note: beside it")
        XCTAssertEqual(KeptNote.place(source: Self.plain, folder: "Work", project: "Projects/Other", projects: projects),
                       KeptNote.Place(folder: "Work", project: "Projects/Other"), "an analysis read against a project: beside, listed")
        XCTAssertEqual(KeptNote.place(source: Self.aiDoc, folder: Self.project, project: nil, projects: projects),
                       KeptNote.Place(folder: GroupID.inbox, project: Self.project), "a project's own document: Inbox, listed")
        XCTAssertEqual(KeptNote.place(source: Self.project + "/Claude Code/notes.md", folder: Self.project + "/Claude Code",
                                      project: nil, projects: projects),
                       KeptNote.Place(folder: GroupID.inbox, project: Self.project), "any depth inside the project")
        XCTAssertEqual(KeptNote.place(source: ProjectFile.path(folder: "Projects/Other"), folder: GroupID.inbox,
                                      project: "Projects/Other", projects: projects),
                       KeptNote.Place(folder: GroupID.inbox, project: "Projects/Other"), "a project's draft: unchanged")
        XCTAssertEqual(KeptNote.place(source: "Projects/Olto 2027 Price 2/AI Doc.md", folder: "Projects/Olto 2027 Price 2",
                                      project: nil, projects: projects),
                       KeptNote.Place(folder: "Projects/Olto 2027 Price 2", project: nil), "a folder name prefix is not the project")
        XCTAssertEqual(KeptNote.place(source: "Projects/Loose/notes.md", folder: "Projects/Loose", project: nil, projects: projects),
                       KeptNote.Place(folder: "Projects/Loose", project: nil), "an ordinary folder under Projects/ is listed: beside")
    }

    // MARK: Every Keep as Note path, from a project's own document

    func testADraftKeptFromAProjectsDocumentLandsInTheInboxListedInTheProject() async throws {
        let model = try await openLibrary()
        let stream = DraftTests.FakeStream(["# Olto Price Write-up\n\nThe price holds at 2027 levels."])
        model.draft.streamProvider = { stream.stream }
        host(model.editor.makeScrollView())
        host(model.draftEditor.makeScrollView())
        model.selectedSheet = Self.aiDoc
        XCTAssertEqual(model.openSheet?.path, Self.aiDoc)
        model.openDraftPane()
        model.startDraft(brief: "A write-up of the pricing")
        await model.draft.finish()
        XCTAssertNil(model.draft.projectPath, "the bug's case: a note draft, no project carried")
        XCTAssertTrue(model.canKeepDraft)

        model.keepDraftAsNote()
        try await assertKept("olto-price-write-up.md", in: model, opened: true)
    }

    func testAnAnalysisKeptFromAProjectsDocumentLandsInTheInboxListedInTheProject() async throws {
        let model = try await openLibrary()
        let stream = DraftTests.FakeStream([NoteAnalysisTests.reply])
        model.libraryAI.noteAnalysis.streamProvider = { stream.analysis }
        addTeardownBlock { @MainActor in model.libraryAI.noteAnalysis.reset() }
        XCTAssertTrue(model.snapshot.contains(Self.myDoc), "My Doc is a library note")
        model.libraryAI.noteAnalysis.start(path: Self.myDoc, kind: .note, project: nil, input: "My Doc")
        await model.libraryAI.noteAnalysis.finish()
        XCTAssertTrue(model.canKeepAnalysis)

        model.keepAnalysisAsNote()
        try await assertKept("analysis-olto-plan.md", in: model, opened: true)
    }

    func testALiveVersionKeptFromAProjectsDocumentLandsInTheInboxListedInTheProject() async throws {
        let model = try await openLibrary()
        model.live.streamProvider = { _ in { _ in
            AsyncThrowingStream { continuation in
                continuation.yield("# Live Highlights\n\nWhat the highlights add up to.")
                continuation.finish()
            }
        } }
        host(model.draftEditor.makeScrollView())
        model.live.open(path: Self.highlights, note: "# Highlights\n\nA quote.")
        await model.live.finish()
        XCTAssertFalse(model.live.text.isEmpty)

        model.keepLiveVersionAsNote()
        try await assertKept("live-highlights.md", in: model, opened: true)
    }

    /// An ordinary note's live version still lands beside it, in no project.
    func testALiveVersionOfAnOrdinaryNoteStaysBesideIt() async throws {
        let model = try await openLibrary()
        model.live.streamProvider = { _ in { _ in
            AsyncThrowingStream { continuation in
                continuation.yield("# Plain Live\n\nShorter.")
                continuation.finish()
            }
        } }
        host(model.draftEditor.makeScrollView())
        model.live.open(path: Self.plain, note: "# Plain\n\nA note.")
        await model.live.finish()
        model.keepLiveVersionAsNote()
        let kept = "Work/plain-live.md"
        XCTAssertEqual(model.openSheet?.path, kept)
        XCTAssertTrue(model.isClaudeWritten(kept))
        try await until { model.snapshot.contains(kept) }
        XCTAssertTrue(model.snapshot.contains(kept))
        XCTAssertFalse(model.project(Self.project)?.contains(kept) ?? true)
    }

    // MARK: Helpers

    /// A note in the Inbox (the library root), listed in the project, in the snapshot, Claude's.
    private func assertKept(_ name: String, in model: AppModel, opened: Bool,
                            file: StaticString = #filePath, line: UInt = #line) async throws {
        let path = name
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.appendingPathComponent(path).path),
                      "in the Inbox: \(String(describing: model.openSheet?.path))", file: file, line: line)
        if opened { XCTAssertEqual(model.openSheet?.path, path, file: file, line: line) }
        XCTAssertTrue(model.isClaudeWritten(path), "marked Claude-written", file: file, line: line)
        try await until { model.snapshot.contains(path) && model.project(Self.project)?.contains(path) == true }
        XCTAssertTrue(model.snapshot.contains(path), "listed by the library", file: file, line: line)
        XCTAssertTrue(model.project(Self.project)?.contains(path) ?? false, "listed in the project", file: file, line: line)
        let projectText = try String(contentsOf: library.appendingPathComponent(ProjectFile.path(folder: Self.project)), encoding: .utf8)
        XCTAssertTrue(projectText.contains(path), projectText, file: file, line: line)
        let stranded = try FileManager.default.contentsOfDirectory(atPath: library.appendingPathComponent(Self.project).path)
        XCTAssertFalse(stranded.contains(name), "nothing left in the project's folder", file: file, line: line)
    }

    /// A library with an ordinary note and the "Olto 2027 Price" project with its own documents.
    private func openLibrary() async throws -> AppModel {
        let support = root.appendingPathComponent("support")
        try ProjectPageTests.writeProject(library, name: "Olto 2027 Price")
        let files = [
            Self.plain: "# Plain\n\nA note.\n",
            Self.aiDoc: "# AI Doc\n\nThe price holds.\n",
            Self.myDoc: "# Olto Plan\n\nMy own plan.\n",
            Self.highlights: "# Highlights\n\nA quote.\n",
        ]
        for (path, text) in files {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let model = meetingAppModel(support: support, granola: GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("g.json")))
        addTeardownBlock { @MainActor in model.draft.cancel() }
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.contains(Self.plain) && model.project(Self.project) != nil }
        return model
    }

    /// An offscreen, never-shown window for an editor.
    private func host(_ scroll: NSScrollView) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        addTeardownBlock { @MainActor in window.close() }
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<600 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }
}
