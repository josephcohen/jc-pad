import AppKit
import UniformTypeIdentifiers
import XCTest

/// Dragging notes: onto a folder moves the file, onto a project lists it, from one project's list
/// onto another moves the membership (Option keeps both), and the drag item carries where it came
/// from. Temp libraries only.
@MainActor
final class ProjectDragTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-drag-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    private func makeModel() async throws -> AppModel {
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        for (path, text) in ["Work/plan.md": "# Plan", "idea.md": "# Idea", "Home/garden.md": "# Garden"] {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try ProjectPageTests.writeProject(library, name: "Deal", entries: [("Work/plan.md", .notes)])
        try ProjectPageTests.writeProject(library, name: "Launch")
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count == 3 && model.projects.count == 2 }
        return model
    }

    private func data(from provider: NSItemProvider, type: String) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }

    /// Crosses a private AppKit pasteboard instead of handing the source provider straight to the
    /// destination. This is the boundary a real drag crosses before `DropInfo` vends providers.
    private func pasteboardRoundTrip(_ sources: [NSItemProvider], types: Set<String>? = nil) async throws -> [NSItemProvider] {
        let pasteboard = NSPasteboard(name: .init("ecpad-tests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        var written: [NSPasteboardItem] = []
        for source in sources {
            let item = NSPasteboardItem()
            for identifier in source.registeredTypeIdentifiers where types?.contains(identifier) != false {
                if let representation = await data(from: source, type: identifier) {
                    item.setData(representation, forType: .init(identifier))
                }
            }
            written.append(item)
        }
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects(written))
        return try XCTUnwrap(pasteboard.pasteboardItems).map { item in
            let provider = NSItemProvider()
            for type in item.types {
                guard let representation = item.data(forType: type) else { continue }
                provider.registerDataRepresentation(forTypeIdentifier: type.rawValue, visibility: .all) { completion in
                    completion(representation, nil)
                    return nil
                }
            }
            return provider
        }
    }

    private func plainTextProvider(_ text: String) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: UTType.plainText.identifier, visibility: .all) { completion in
            completion(Data(text.utf8), nil)
            return nil
        }
        return provider
    }

    private func dataProvider(_ data: Data, type: UTType = .data) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { completion in
            completion(data, nil)
            return nil
        }
        return provider
    }

    private func provider(_ representations: [(UTType, Data)]) -> NSItemProvider {
        let provider = NSItemProvider()
        for (type, data) in representations {
            provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { completion in
                completion(data, nil)
                return nil
            }
        }
        return provider
    }

    func testTheDragItemSaysWhereItCameFrom() throws {
        let plain = NoteDragItem(path: "idea.md", title: "Idea")
        let fromProject = NoteDragItem(path: "Work/plan.md", title: "Plan", project: "Projects/Deal")
        for item in [plain, fromProject] {
            XCTAssertEqual(try JSONDecoder().decode(NoteDragItem.self, from: JSONEncoder().encode(item)), item)
        }
        let older = try JSONDecoder().decode(NoteDragItem.self, from: Data(#"{"path":"idea.md","title":"Idea"}"#.utf8))
        XCTAssertEqual(older, plain, "a drag without a project still reads")
        XCTAssertEqual(UTType.ecPadNote.identifier, "com.eddie.ecpad.note")
    }

    func testNoteDragTypeIsExportedByAppInfoPlist() throws {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let plist = tests.deletingLastPathComponent().appendingPathComponent("ECPad/Resources/Info.plist")
        let object = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any]
        let declarations = try XCTUnwrap(object?["UTExportedTypeDeclarations"] as? [[String: Any]])
        let note = try XCTUnwrap(declarations.first { $0["UTTypeIdentifier"] as? String == UTType.ecPadNote.identifier })
        XCTAssertEqual(note["UTTypeConformsTo"] as? [String], [UTType.data.identifier])
    }

    func testSharedProvidersDecodeOneOrManyNotesInOrder() async {
        let expected = [
            NoteDragItem(path: "idea.md", title: "Idea"),
            NoteDragItem(path: "Home/garden.md", title: "Garden")
        ]
        let decoded = await NoteDropProvider.items(from: expected.map { $0.itemProvider() })
        XCTAssertEqual(decoded, expected)
    }

    func testSharedDecoderClassifiesPathTextAndFileURLsAgainstTheLibrary() async throws {
        let model = try await makeModel()
        let noteURL = root.appendingPathComponent("library/Home/garden.md")
        let outsideURL = root.appendingPathComponent("outside.pdf")
        try Data("pdf".utf8).write(to: outsideURL)
        let noteFile = try XCTUnwrap(NSItemProvider(contentsOf: noteURL))
        let outsideFile = try XCTUnwrap(NSItemProvider(contentsOf: outsideURL))

        let payload = await NoteDropProvider.decode(
            [plainTextProvider("idea.md\nHome/garden.md"), noteFile, outsideFile,
             plainTextProvider("not a note")], model: model
        )

        XCTAssertEqual(payload.notes.map(\.path), ["idea.md", "Home/garden.md", "Home/garden.md"])
        XCTAssertEqual(payload.externalFiles, [outsideURL])
    }

    func testSharedDecoderPrefersTypedThenFileURLThenPlainTextRepresentations() async throws {
        let model = try await makeModel()
        let typed = NoteDragItem(path: "Work/plan.md", title: "Plan", project: "Projects/Deal")
        let typedAndText = provider([
            (.ecPadNote, try JSONEncoder().encode(typed)),
            (.plainText, Data("idea.md".utf8))
        ])
        let noteURL = root.appendingPathComponent("library/Home/garden.md")
        let fileAndText = provider([
            (.fileURL, Data(noteURL.absoluteString.utf8)),
            (.plainText, Data("idea.md".utf8))
        ])

        let payload = await NoteDropProvider.decode([typedAndText, fileAndText], model: model)

        XCTAssertEqual(payload.notes, [typed, NoteDragItem(path: "Home/garden.md", title: "Garden")])
        XCTAssertTrue(payload.externalFiles.isEmpty)
    }

    func testBuild89NoteDragSurvivesPasteboardAndReachesEveryProjectDropTargetWithoutCreatingTextTxt() async throws {
        try await assertEveryProjectTargetAccepts { sheet in
            let card = NoteCardItem.make(sheet, id: "drag/idea.md", metadata: nil, context: .allNotes)
            return NoteCardRow.dragItem(for: card).itemProvider()
        }
    }

    func testSidebarNoteProviderReachesEveryProjectDropTargetWithoutMovingTheFile() async throws {
        try await assertEveryProjectTargetAccepts { sheet in
            SidebarProjectNoteRow.dragItem(for: sheet).itemProvider()
        }
    }

    func testBuild89PlainPasteboardFallbackAddsTheNoteInsteadOfImportingTextTxt() async throws {
        let model = try await makeModel()
        let source = NoteDragItem(path: "idea.md", title: "Idea").itemProvider()
        let providers = try await pasteboardRoundTrip([source], types: [UTType.plainText.identifier])

        let performed = await ProjectDropHandler.perform(providers, on: .itemsArea, model: model,
                                                         folder: "Projects/Deal", keepBoth: false)

        XCTAssertTrue(performed)
        XCTAssertTrue(model.isInProject("idea.md", "Projects/Deal"))
        XCTAssertFalse(model.projectItems("Projects/Deal").contains { $0.type == .file })
        XCTAssertTrue(model.snapshot.contains("idea.md"), "the source note must not move")
    }

    func testPlainPathListFromPasteboardAddsExistingNotes() async throws {
        let model = try await makeModel()
        let providers = try await pasteboardRoundTrip([plainTextProvider("idea.md\nHome/garden.md")])

        let performed = await ProjectDropHandler.perform(providers, on: .dropZone, model: model,
                                                         folder: "Projects/Launch", keepBoth: false)

        XCTAssertTrue(performed)
        XCTAssertTrue(model.isInProject("idea.md", "Projects/Launch"))
        XCTAssertTrue(model.isInProject("Home/garden.md", "Projects/Launch"))
        XCTAssertFalse(model.projectItems("Projects/Launch").contains { $0.type == .file })
    }

    func testPlainTextThatIsNotANotePathWritesNothing() async throws {
        let model = try await makeModel()
        let project = root.appendingPathComponent("library/Projects/Deal")
        let before = try Set(FileManager.default.contentsOfDirectory(atPath: project.path))
        let providers = try await pasteboardRoundTrip([plainTextProvider("This is ordinary dropped text.")])

        let performed = await ProjectDropHandler.perform(providers, on: .sidebarProjectRow, model: model,
                                                         folder: "Projects/Deal", keepBoth: false)

        XCTAssertFalse(performed)
        XCTAssertEqual(try Set(FileManager.default.contentsOfDirectory(atPath: project.path)), before)
        XCTAssertFalse(model.projectItems("Projects/Deal").contains { $0.type == .file })
    }

    func testArbitraryDataFromPasteboardWritesNothing() async throws {
        let model = try await makeModel()
        let project = root.appendingPathComponent("library/Projects/Deal")
        let before = try Set(FileManager.default.contentsOfDirectory(atPath: project.path))
        let providers = try await pasteboardRoundTrip([dataProvider(Data([0x00, 0x01, 0x02]))])

        let performed = await ProjectDropHandler.perform(providers, on: .dropZone, model: model,
                                                         folder: "Projects/Deal", keepBoth: false)

        XCTAssertFalse(performed)
        XCTAssertEqual(try Set(FileManager.default.contentsOfDirectory(atPath: project.path)), before)
        XCTAssertFalse(model.projectItems("Projects/Deal").contains { $0.type == .file })
    }

    func testMultipleNoteProvidersJoinAProjectInOneDropWithoutMovingEitherFile() async throws {
        let model = try await makeModel()
        let paths = ["idea.md", "Home/garden.md"]
        let providers = paths.compactMap { path in
            model.snapshot.sheets.first { $0.path == path }.map {
                NoteDragItem(path: $0.path, title: NoteRowText.title($0)).itemProvider()
            }
        }

        let performed = await ProjectDropHandler.perform(providers, on: .itemsArea, model: model,
                                                         folder: "Projects/Launch", keepBoth: false)
        XCTAssertTrue(performed)
        XCTAssertTrue(paths.allSatisfy { model.isInProject($0, "Projects/Launch") })
        XCTAssertTrue(paths.allSatisfy { model.snapshot.contains($0) }, "multi-note project drops only add memberships")
    }

    func testMixedNoteAndOutsideFileProvidersBothReachTheProject() async throws {
        let model = try await makeModel()
        let outside = root.appendingPathComponent("mixed.pdf")
        try Data("mixed-pdf".utf8).write(to: outside)
        let file = try XCTUnwrap(NSItemProvider(contentsOf: outside))

        let performed = await ProjectDropHandler.perform(
            [NoteDragItem(path: "idea.md", title: "Idea").itemProvider(), file],
            on: .itemsArea, model: model, folder: "Projects/Deal", keepBoth: false
        )

        XCTAssertTrue(performed)
        XCTAssertTrue(model.isInProject("idea.md", "Projects/Deal"))
        XCTAssertTrue(model.projectItems("Projects/Deal").contains { $0.type == .file && $0.title == "mixed.pdf" })
    }

    private func assertEveryProjectTargetAccepts(provider: (SheetMeta) -> NSItemProvider,
                                                 file: StaticString = #filePath, line: UInt = #line) async throws {
        let model = try await makeModel()
        let sheet = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "idea.md" }, file: file, line: line)
        let original = try Data(contentsOf: root.appendingPathComponent("library/idea.md"))
        for target in ProjectDropTarget.allCases {
            let providers = try await pasteboardRoundTrip([provider(sheet)])
            let performed = await ProjectDropHandler.perform(providers, on: target, model: model,
                                                             folder: "Projects/Deal", keepBoth: false)
            XCTAssertTrue(performed, "\(target) must accept the source provider", file: file, line: line)
            XCTAssertTrue(model.isInProject("idea.md", "Projects/Deal"), file: file, line: line)
            XCTAssertTrue(model.snapshot.contains("idea.md"), "a project drop never moves the note", file: file, line: line)
            XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("library/idea.md")), original, file: file, line: line)
            XCTAssertFalse(model.projectItems("Projects/Deal").contains { $0.type == .file },
                           "a note drop must not create text.txt or another file", file: file, line: line)
            model.removeFromProject(folder: "Projects/Deal", target: "idea.md")
            XCTAssertFalse(model.isInProject("idea.md", "Projects/Deal"), file: file, line: line)
        }
    }

    func testAProjectDropAcceptsNotesOrFinderFiles() {
        XCTAssertTrue(ProjectDropHandler.accepts([.ecPadNote]))
        XCTAssertTrue(ProjectDropHandler.accepts([.fileURL]))
        XCTAssertTrue(ProjectDropHandler.accepts([.plainText]))
        XCTAssertTrue(ProjectDropHandler.accepts([.ecPadNote, .fileURL]))
        XCTAssertFalse(ProjectDropHandler.accepts([.pdf]))
        XCTAssertFalse(ProjectDropHandler.accepts([.item]))
    }

    func testDropsOnProjects() async throws {
        let model = try await makeModel()
        let deal = "Projects/Deal", launch = "Projects/Launch"
        let idea = NoteDragItem(path: "idea.md", title: "Idea")
        XCTAssertEqual(model.projectDropOperation(idea, onto: deal, keepBoth: false), .add, "from a list: added")
        XCTAssertNil(model.projectDropOperation(NoteDragItem(path: "Work/plan.md", title: "Plan"), onto: deal, keepBoth: false), "already there")
        XCTAssertNil(model.projectDropOperation(NoteDragItem(path: "gone.md", title: "Gone"), onto: deal, keepBoth: false))
        XCTAssertTrue(model.dropOnProject([idea], folder: deal, keepBoth: false))
        XCTAssertTrue(model.isInProject("idea.md", deal))
        XCTAssertTrue(model.snapshot.contains("idea.md"), "the file stays where it is")

        // From Deal's list onto Launch: moved; with Option: in both.
        let plan = NoteDragItem(path: "Work/plan.md", title: "Plan", project: deal)
        XCTAssertEqual(model.projectDropOperation(plan, onto: launch, keepBoth: false), .move(from: deal))
        XCTAssertEqual(model.projectDropOperation(plan, onto: launch, keepBoth: true), .add)
        XCTAssertTrue(model.dropOnProject([plan], folder: launch, keepBoth: false))
        XCTAssertFalse(model.isInProject("Work/plan.md", deal))
        XCTAssertTrue(model.isInProject("Work/plan.md", launch))
        let ideaFromDeal = NoteDragItem(path: "idea.md", title: "Idea", project: deal)
        XCTAssertTrue(model.dropOnProject([ideaFromDeal], folder: launch, keepBoth: true))
        XCTAssertTrue(model.isInProject("idea.md", deal))
        XCTAssertTrue(model.isInProject("idea.md", launch))
        XCTAssertFalse(model.dropOnProject([ideaFromDeal], folder: launch, keepBoth: false), "already there: nothing")
        XCTAssertNil(model.errorMessage)
    }

    func testDropsOnFoldersMoveTheFile() async throws {
        let model = try await makeModel()
        XCTAssertTrue(model.canMoveNote(path: "idea.md", toFolder: "Work"))
        XCTAssertFalse(model.canMoveNote(path: "idea.md", toFolder: GroupID.inbox), "already in the Inbox")
        XCTAssertFalse(model.canMoveNote(path: "idea.md", toFolder: "Nowhere"))
        let providers = try await pasteboardRoundTrip(
            [NoteDragItem(path: "idea.md", title: "Idea").itemProvider()], types: [UTType.plainText.identifier]
        )
        let performed = await FolderDropHandler.perform(providers, model: model, group: "Work")
        XCTAssertTrue(performed)
        try await until { model.snapshot.contains("Work/idea.md") }
        // A note a project lists keeps its place in the project when its file moves.
        XCTAssertTrue(model.dropOnFolder([NoteDragItem(path: "Work/plan.md", title: "Plan")], group: "Home"))
        try await until { model.snapshot.contains("Home/plan.md") }
        XCTAssertTrue(model.isInProject("Home/plan.md", "Projects/Deal"))
        XCTAssertTrue(model.dropOnFolder([NoteDragItem(path: "Home/plan.md", title: "Plan")], group: GroupID.inbox))
        try await until { model.snapshot.contains("plan.md") }
    }

    func testFolderDropMovesAnInLibraryNoteFileURLAfterPasteboardRoundTrip() async throws {
        let model = try await makeModel()
        let note = root.appendingPathComponent("library/Home/garden.md")
        let source = try XCTUnwrap(NSItemProvider(contentsOf: note))
        let providers = try await pasteboardRoundTrip([source])

        let performed = await FolderDropHandler.perform(providers, model: model, group: "Work")

        XCTAssertTrue(performed)
        try await until { model.snapshot.contains("Work/garden.md") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: note.path))
    }

    func testFinderFileProviderStillAddsToAProject() async throws {
        let model = try await makeModel()
        let outside = root.appendingPathComponent("outside.pdf")
        try Data("finder-pdf".utf8).write(to: outside)
        let source = try XCTUnwrap(NSItemProvider(contentsOf: outside))
        let providers = try await pasteboardRoundTrip([source])

        let performed = await ProjectDropHandler.perform(providers, on: .dropZone, model: model,
                                                         folder: "Projects/Deal", keepBoth: false)
        XCTAssertTrue(performed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path), "Finder drops copy; they never move the source")
        XCTAssertTrue(model.projectItems("Projects/Deal").contains { $0.type == .file && $0.title == "outside.pdf" })
    }

    func testLibraryFileURLForANoteAddsMembershipWithoutImportingACopy() async throws {
        let model = try await makeModel()
        let noteURL = root.appendingPathComponent("library/Home/garden.md")
        let source = try XCTUnwrap(NSItemProvider(contentsOf: noteURL))
        let providers = try await pasteboardRoundTrip([source])

        let performed = await ProjectDropHandler.perform(providers, on: .itemsArea, model: model,
                                                         folder: "Projects/Deal", keepBoth: false)

        XCTAssertTrue(performed)
        XCTAssertTrue(model.isInProject("Home/garden.md", "Projects/Deal"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: noteURL.path), "the note must stay in its folder")
        XCTAssertFalse(model.projectItems("Projects/Deal").contains { $0.type == .file && $0.title == "garden.md" })
    }
}
