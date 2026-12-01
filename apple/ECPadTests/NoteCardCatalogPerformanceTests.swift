import XCTest

/// 2026-10-22: dropping a note on a project beachballed the list. Every `project.md` write
/// invalidated the note-card catalog, whose rebuild ran a freshly compiled regex per person and
/// item over each listed note's whole text on the main thread. Mentions are now cached per item
/// and the patterns compiled once. Temp libraries only.
@MainActor
final class NoteCardCatalogPerformanceTests: XCTestCase {
    private var root: URL!
    private let people = ["Ana Ruiz", "Ben Ode", "Carla Diaz", "Dmitri Volkov", "Eve", "Farah Khan"]

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-card-catalog-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<1_000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    /// 400 notes of about 20 KB, 60 of them listed in "Deal", which names six people.
    private func makeModel() async throws -> AppModel {
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        let filler = String(repeating: "The quarterly numbers moved again and the plan changed with them. ", count: 300)
        var listed: [(String, ProjectFile.Section)] = []
        for index in 0..<400 {
            let path = "Work/note-\(index).md"
            let mention = index % 7 == 0 ? "Met \(people[index % people.count]) today." : index % 11 == 0 ? "ana said hi." : ""
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("# Note \(index)\n\n\(filler)\n\(mention)\n".utf8).write(to: url)
            if index < 60 { listed.append((path, .notes)) }
        }
        try ProjectPageTests.writeProject(library, name: "Deal", entries: listed)
        let projectURL = library.appendingPathComponent(ProjectFile.path(folder: ProjectFile.folder + "/Deal"))
        let text = try String(contentsOf: projectURL, encoding: .utf8)
        try Data(ProjectFile.settingPeople(people.map { ProjectPerson(name: $0, reason: "") }, in: text).utf8).write(to: projectURL)
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count == 400 && model.projects.count == 1 }
        return model
    }

    /// The pre-2026-10-22 scan, per person and item, as the reference.
    private func naiveMentions(_ model: AppModel, folder: String) -> [String: [String]] {
        let names = ProjectPeople.visible(model.project(folder)?.people ?? []).map(\.name)
        let sheets = Dictionary(model.snapshot.sheets.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        var out: [String: [String]] = [:]
        for item in model.projectItems(folder) {
            let text = model.noteItemText(item.target, sheets: sheets) ?? item.title
            let found = names.filter { name in
                if text.range(of: name, options: .caseInsensitive) != nil { return true }
                guard let first = name.split(separator: " ").first, first.count >= 3, first.count < name.count else { return false }
                return text.range(of: #"\b"# + NSRegularExpression.escapedPattern(for: String(first)) + #"\b"#,
                                  options: [.regularExpression, .caseInsensitive]) != nil
            }
            if !found.isEmpty { out[item.target] = found }
        }
        return out
    }

    func testMatcherAgreesWithPerPersonRule() {
        let matcher = ProjectPeople.Matcher(people)
        for text in ["Spoke with ana today.", "Banana bread.", "BEN said", "Benjamin", "eve", "Evening", "carla diaz", "Farah.", ""] {
            XCTAssertEqual(matcher.names(in: text), people.filter { ProjectPeople.mentions(text, person: $0) }, text)
        }
        XCTAssertEqual(matcher.names(in: "Spoke with ana and farah"), ["Ana Ruiz", "Farah Khan"])
    }

    func testImageCheckFindsTheMarkerAnywhere() {
        XCTAssertTrue(NoteImages.mayContainImage("![](a.png)"))
        XCTAssertTrue(NoteImages.mayContainImage("Café ☕️ then ![](a.png)"))
        XCTAssertTrue(NoteImages.mayContainImage("ends with ![" ))
        XCTAssertFalse(NoteImages.mayContainImage("No pictures! [link](x)"))
        XCTAssertFalse(NoteImages.mayContainImage("!"))
        XCTAssertFalse(NoteImages.mayContainImage(""))
        XCTAssertTrue(NoteImages.mayContainImage(NSString(string: "bridged ![](b.png)") as String))
    }

    func testProjectCardFactsIgnoreBookkeepingButFollowItemChanges() throws {
        let folder = "Projects/Deal", path = folder + "/project.md"
        let text = ProjectFile.adding(title: "Note", target: "Work/note.md", section: .notes,
                                      to: ProjectFile.initial(name: "Deal"), path: path)
        let before = Project(folder: folder, text: text)
        let status = ProjectFile.settingStatus(.onHold, in: text)
        let source = ProjectGranolaFolder(folderID: "fol_test", name: "Source", handledNoteIDs: ["one", "two"])
        let bookkeeping = try ProjectGranolaFolder.setting(source, in: status)
        XCTAssertEqual(NoteCardProjectStamp(before), NoteCardProjectStamp(before.with(text: bookkeeping)))

        let tagged = ProjectFile.settingTags(["Research"], target: "Work/note.md", in: bookkeeping, path: path)
        XCTAssertNotEqual(NoteCardProjectStamp(before), NoteCardProjectStamp(before.with(text: tagged)))
        let added = ProjectFile.adding(title: "New", target: "Work/new.md", section: .notes, to: bookkeeping, path: path)
        XCTAssertNotEqual(NoteCardProjectStamp(before), NoteCardProjectStamp(before.with(text: added)))
        let myDoc = ProjectFile.settingMyDoc("Work/note.md", in: bookkeeping, path: path)
        XCTAssertNotEqual(NoteCardProjectStamp(before), NoteCardProjectStamp(before.with(text: myDoc)))
        let person = ProjectFile.settingPeople([ProjectPerson(name: "Someone", reason: "Context")], in: bookkeeping)
        XCTAssertNotEqual(NoteCardProjectStamp(before), NoteCardProjectStamp(before.with(text: person)))
    }

    func testMentionsMatchTheReferenceScan() async throws {
        let model = try await makeModel()
        let folder = try XCTUnwrap(model.projects.first?.folder)
        let expected = naiveMentions(model, folder: folder)
        XCTAssertFalse(expected.isEmpty, "the fixture mentions people")
        XCTAssertEqual(model.projectMentions(folder), expected)
        XCTAssertEqual(model.projectMentions(folder), expected, "cached answers are the same")
    }

    func testCatalogRebuildAfterAnUnrelatedProjectWriteScansNothing() async throws {
        let model = try await makeModel()
        let folder = try XCTUnwrap(model.projects.first?.folder)
        _ = model.noteCards(tag: nil)
        let scans = model.mentionScans
        let builds = model.noteCardMetadataBuilds
        XCTAssertGreaterThanOrEqual(scans, 60, "the first build reads every listed note")

        model.setProjectStatus(folder, status: .onHold)
        XCTAssertEqual(model.project(folder)?.status, .onHold, "the write landed")
        let elapsed = ContinuousClock().measure { _ = model.noteCards(tag: nil) }
        XCTAssertEqual(model.mentionScans, scans, "a status write rescans no note text")
        XCTAssertEqual(model.noteCardMetadataBuilds, builds, "a bookkeeping write reuses the catalog")
        XCTAssertLessThan(elapsed, .milliseconds(100) * testMachineScale, "rebuild took \(elapsed)")

        let connection = ProjectGranolaFolder(folderID: "fol_source", name: "Source", enabled: false, handledNoteIDs: ["one"])
        try model.updateProjectFile(folder) { text, _ in try ProjectGranolaFolder.setting(connection, in: text) }
        _ = model.noteCards(tag: nil)
        XCTAssertEqual(model.noteCardMetadataBuilds, builds, "connector history is not a card fact")

        try model.updateProjectFile(folder) { text, path in
            ProjectFile.settingTags(["Research"], target: "Work/note-1.md", in: text, path: path)
        }
        _ = model.noteCards(tag: nil)
        XCTAssertEqual(model.noteCardMetadataBuilds, builds + 1, "changing a card's tags rebuilds its facts")
        XCTAssertTrue(model.noteCardMetadata()["Work/note-1.md"]?.tags.contains("Research") == true)

        // A listed note that changes is rescanned (and only that one).
        let edited = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "Work/note-1.md" })
        let url = try XCTUnwrap(model.libraryURL).appendingPathComponent(edited.path)
        try Data("# Note 1\n\nNow with Dmitri.\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url.path)
        await model.refresh()
        try await until { model.snapshot.sheets.first { $0.path == edited.path }?.content.contains("Dmitri") == true }
        XCTAssertEqual(model.projectMentions(folder)["Work/note-1.md"], ["Dmitri Volkov"])
        XCTAssertEqual(model.mentionScans, scans + 1)
    }

    func testProjectMembershipUpdatesScopedCardsWithoutChangingNotes() async throws {
        let model = try await makeModel()
        let folder = try XCTUnwrap(model.projects.first?.folder)
        let path = "Work/note-80.md"
        model.selectScope(.project(folder))
        XCTAssertFalse(model.noteCards(tag: nil).cards.paths.contains(path))
        model.addNoteToProject(folder: folder, notePath: path)
        XCTAssertTrue(model.noteCards(tag: nil).cards.paths.contains(path))
        model.removeFromProject(folder: folder, target: path)
        XCTAssertFalse(model.noteCards(tag: nil).cards.paths.contains(path))
        XCTAssertTrue(model.snapshot.sheets.contains { $0.path == path })
    }
}

