import AppKit
import XCTest

/// 2026-11-14: an autosave no longer rebuilds the list column wholesale. The card catalog is keyed
/// on which notes exist and the notes projects list (a loose note's save keeps it; a listed
/// note's save patches that note's facts), the list remakes only the saved note's card, and the
/// sidebar's note rows are worked out once per pass. Each memo is checked against a fresh build
/// after the change it must follow. Temp libraries only.
@MainActor
final class ListPatchTests: XCTestCase {
    private var root: URL!
    private var library: URL { root.appendingPathComponent("library") }
    private let deal = ProjectFile.folder + "/Deal"
    private var window: NSWindow?

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-list-patch-\(UUID().uuidString)")
    }

    override func tearDown() {
        window?.close()
        window = nil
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

    /// Twelve notes; "Deal" lists two of them and names Ana Ruiz.
    private func makeModel() async throws -> AppModel {
        let support = root.appendingPathComponent("support")
        for index in 0..<10 { try write("Notes/loose-\(index).md", "# Loose \(index)\n\nWords \(index).", age: Double(index) * 3_600) }
        try write("Work/listed.md", "# Listed\n\nThe plan.", age: 600)
        try write("Work/other.md", "# Other\n\nMet Ana Ruiz.", age: 900)
        try ProjectPageTests.writeProject(library, name: "Deal", entries: [("Work/listed.md", .notes), ("Work/other.md", .notes)])
        let projectURL = library.appendingPathComponent(ProjectFile.path(folder: deal))
        let text = try String(contentsOf: projectURL, encoding: .utf8)
        try Data(ProjectFile.settingPeople([ProjectPerson(name: "Ana Ruiz", reason: "")], in: text).utf8).write(to: projectURL)
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             sharedClaudeNotesURL: { _ in support.appendingPathComponent("shared-claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count == 12 && model.projects.count == 1 }
        model.selectScope(.all)
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        self.window = window
        return model
    }

    /// Types `text` at the end of `path` and saves it, as the autosave does.
    private func save(_ model: AppModel, _ path: String, appending text: String) throws {
        model.selectedSheet = path
        let tv = try XCTUnwrap(model.editor.textView)
        tv.insertText(text, replacementRange: NSRange(location: (tv.string as NSString).length, length: 0))
        model.flushSave()
        XCTAssertEqual(model.saveState, .saved)
        XCTAssertTrue(model.snapshot.sheets.first { $0.path == path }?.content.hasSuffix(text) == true, "the save reached the snapshot")
    }

    private func assertCatalogFresh(_ model: AppModel, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        let fresh = NoteCardCatalog.make(model.visibleSheets + model.snapshot.trash, model: model)
        XCTAssertEqual(model.noteCardMetadata(), fresh, what, file: file, line: line)
    }

    /// Every field a card draws, for comparing a reused list with one made afresh.
    private func drawn(_ list: NoteCardList) -> [String] {
        list.sections.flatMap { section in
            section.items.map { [section.id, $0.id, $0.title, $0.preview, $0.date, "\($0.type)", $0.tags.joined(separator: ","),
                                 $0.people.joined(separator: ","), $0.folder ?? "-", $0.imageSource ?? "-", "\($0.claude)",
                                 $0.sheet.content].joined(separator: "|") }
        }
    }

    private func assertCardsFresh(_ model: AppModel, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        let list = model.noteList()
        let fresh = NoteCardList.make(pinned: list.pinned, sheets: list.sections.flatMap(\.sheets), metadata: model.noteCardMetadata(),
                                      context: .allNotes, copies: list.copies, claudeWritten: model.claudeWrittenPaths,
                                      handwritten: model.handwriting.paths)
        XCTAssertEqual(drawn(model.noteCards(tag: nil).cards), drawn(fresh), what, file: file, line: line)
    }

    func testALooseNoteSaveKeepsTheCatalogAndRemakesOneCard() async throws {
        let model = try await makeModel()
        _ = model.noteCards(tag: nil)
        let builds = model.noteCardMetadataBuilds, patches = model.noteCardMetadataPatches, made = model.noteCardItems.made
        try save(model, "Notes/loose-3.md", appending: " More.")
        _ = model.noteCards(tag: nil)
        XCTAssertEqual(model.noteCardMetadataBuilds, builds, "no catalog build")
        XCTAssertEqual(model.noteCardMetadataPatches, patches, "nothing to patch: no project lists it")
        XCTAssertEqual(model.noteCardItems.made, made + 1, "the saved note's card only")
        assertCatalogFresh(model, "a loose note's save")
        assertCardsFresh(model, "a loose note's save")

        // Its thumbnail follows its text.
        try save(model, "Notes/loose-3.md", appending: "\n\n![photo](assets/photo.png)\n")
        XCTAssertEqual(model.noteCards(tag: nil).cards.sections.flatMap(\.items).first { $0.path == "Notes/loose-3.md" }?.imageSource,
                       "assets/photo.png")
        assertCardsFresh(model, "an image added")
    }

    func testAListedNoteSavePatchesItsFacts() async throws {
        let model = try await makeModel()
        _ = model.noteCards(tag: nil)
        XCTAssertEqual(model.noteCardMetadata()["Work/listed.md"]?.tags, ["Raw thoughts"])
        XCTAssertEqual(model.noteCardMetadata()["Work/other.md"]?.people, ["Ana Ruiz"])
        let builds = model.noteCardMetadataBuilds, patches = model.noteCardMetadataPatches

        try save(model, "Work/listed.md", appending: "\n\nAI summary of the call with Ana.")
        _ = model.noteCards(tag: nil)
        XCTAssertEqual(model.noteCardMetadataBuilds, builds, "no full build")
        XCTAssertEqual(model.noteCardMetadataPatches, patches + 1, "one patch")
        XCTAssertEqual(model.noteCardMetadata()["Work/listed.md"]?.tags, ["AI recap"], "its tags follow its text")
        XCTAssertEqual(model.noteCardMetadata()["Work/listed.md"]?.people, ["Ana Ruiz"], "its people follow its text")
        assertCatalogFresh(model, "a listed note's save")
        assertCardsFresh(model, "a listed note's save")

        // A membership change still rebuilds.
        model.addNoteToProject(folder: deal, notePath: "Notes/loose-1.md")
        _ = model.noteCards(tag: nil)
        XCTAssertEqual(model.noteCardMetadataBuilds, builds + 1)
        assertCatalogFresh(model, "a note added to the project")
        // Claude's mark is a card fact too.
        model.markClaudeWritten("Notes/loose-1.md", true)
        assertCatalogFresh(model, "Claude's mark")
    }
}
