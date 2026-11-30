import XCTest

@MainActor
final class ProjectGranolaFolderSafetyTests: XCTestCase {
    private let folder = "Projects/Forward"
    private let source = GranolaFolder(id: "fol_source", name: "Forward")
    private var models: [AppModel] = []
    private var roots: [URL] = []

    override func tearDown() {
        for model in models { model.projectGranolaFolders.cancelAll(); model.libraryAI.cancel() }
        for root in roots { try? FileManager.default.removeItem(at: root) }
        super.tearDown()
    }

    private func api() -> GranolaClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGranolaProtocol.self]
        var api = GranolaClient(apiKey: "test-only", session: URLSession(configuration: config))
        api.maxRetries = 0
        return api
    }

    private func write(_ text: String, path: String, root: URL) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func fixture(entries: [String: GranolaLedger.Entry] = [:], files: [String: String] = [:], listed: String? = nil) async throws -> (AppModel, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-granola-safety-\(UUID().uuidString)")
        let support = root.appendingPathComponent("support")
        var text = ProjectFile.initial(name: "Forward")
        if let listed { text = ProjectFile.adding(title: "My label", target: listed, section: .research, to: text, path: folder + "/project.md") }
        try write(text, path: folder + "/project.md", root: root)
        for (path, content) in files { try write(content, path: path, root: root) }
        var ledger = GranolaLedger(); ledger.entries = entries
        try ledger.save(to: support.appendingPathComponent("granola.json"))
        let client = api()
        let granola = GranolaController(clientProvider: { client }, ledgerURL: support.appendingPathComponent("granola.json"))
        let model = meetingAppModel(support: support, granola: granola)
        roots.append(root); models.append(model)
        await model.openLibrary(root, persist: false)
        await model.refresh()
        return (model, root)
    }

    private func serve(id: String = "not_meeting0000000") {
        MockGranolaProtocol.reset { request in
            switch request.url!.path {
            case "/v1/notes":
                return .init(json: "{\"notes\":[{\"id\":\"\(id)\",\"title\":\"Meeting\",\"created_at\":\"2020-01-01T10:00:00Z\"}],\"hasMore\":false}")
            case "/v1/notes/" + id:
                return .init(json: "{\"id\":\"\(id)\",\"title\":\"Meeting\",\"created_at\":\"2020-01-01T10:00:00Z\",\"summary_markdown\":\"## Summary\\n\\nSynthetic summary.\"}")
            case "/v1/notes/" + id + "/transcript": return .init(json: #"{"transcript":[],"hasMore":false}"#)
            default: return .init(status: 404, json: "{}")
            }
        }
    }

    func testMovedSharedIdentityWinsOverAReusedOldFilename() async throws {
        serve()
        let old = "Granola/Forward/old.md", moved = "Archive/moved.md"
        let entry = GranolaLedger.Entry(path: old, hash: "original-hash", title: "Meeting", date: .distantPast, edited: true)
        let (model, root) = try await fixture(entries: ["not_meeting0000000": entry], files: [old: "# Unrelated replacement\n", moved: "# My edited meeting\n"])
        try SharedMeetingIndex.update(for: root) { $0.meetings["not_meeting0000000"] = moved }

        await model.linkProjectToGranolaFolder(folder, source: source)?.value

        XCTAssertTrue(model.project(folder)?.contains(moved) == true)
        XCTAssertFalse(model.project(folder)?.contains(old) ?? true)
        XCTAssertEqual(model.granola.ledger.entries["not_meeting0000000"]?.path, moved)
        XCTAssertFalse(MockGranolaProtocol.paths.contains("/v1/notes/not_meeting0000000/transcript"))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(old), encoding: .utf8), "# Unrelated replacement\n")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(moved), encoding: .utf8), "# My edited meeting\n")
    }

    func testMovedUneditedMeetingSurvivesNormalSyncBeforeFolderLink() async throws {
        serve()
        let old = "Granola/Forward/old.md", moved = "Archive/moved.md"
        let entry = GranolaLedger.Entry(path: old, hash: "owned", title: "Meeting", date: .distantPast, meetingNote: true)
        let (model, root) = try await fixture(entries: ["not_meeting0000000": entry], files: [moved: "# My meeting\n"])
        try SharedMeetingIndex.update(for: root) { $0.meetings["not_meeting0000000"] = moved }
        var ledger = model.granola.ledger
        let sync = GranolaSync(client: api(), files: LibraryStore(root: root),
                               options: .init(allowedFolderIDs: [source.id], includeTranscripts: false))
        _ = try await sync.run(ledger: &ledger)
        XCTAssertFalse(ledger.entries["not_meeting0000000"]?.tombstone ?? true)
        XCTAssertEqual(ledger.entries["not_meeting0000000"]?.path, moved)
        try model.granola.drop(entryIDs: ["not_meeting0000000"])
        try model.granola.adopt(entries: ledger.entries)
        await model.linkProjectToGranolaFolder(folder, source: source)?.value
        XCTAssertTrue(model.project(folder)?.contains(moved) == true)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(moved), encoding: .utf8), "# My meeting\n")
    }

    func testRemovingASharedMeetingWhileBackfillWaitsDoesNotAddItAgain() async throws {
        serve()
        let path = "Granola/Forward/shared.md"
        let (model, root) = try await fixture(files: [path: "# Shared edited meeting\n"], listed: path)
        try SharedMeetingIndex.update(for: root) { $0.meetings["not_meeting0000000"] = path }
        let lease = try await model.granola.beginProjectFolderSync(canUseLibrary: { true })
        let linking = model.linkProjectToGranolaFolder(folder, source: source)
        model.removeFromProject(folder: folder, target: path)
        model.granola.endProjectFolderSync(lease)
        await linking?.value

        XCTAssertFalse(model.project(folder)?.contains(path) ?? true)
        XCTAssertTrue(model.project(folder)?.granolaFolder?.handledNoteIDs.contains("not_meeting0000000") == true)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8), "# Shared edited meeting\n")
    }

    func testRemovalWaitsForIdentityMetadataWithoutBeingLost() async throws {
        serve()
        let path = "Granola/Forward/shared.md"
        let (model, root) = try await fixture(files: [path: "# Shared meeting\n"], listed: path)
        let lease = try await model.granola.beginProjectFolderSync(canUseLibrary: { true })
        let linking = model.linkProjectToGranolaFolder(folder, source: source)
        model.removeFromProject(folder: folder, target: path)
        XCTAssertTrue(model.project(folder)?.granolaFolder?.removedPaths.contains(path) == true)
        try SharedMeetingIndex.update(for: root) { $0.meetings["not_meeting0000000"] = path }
        model.granola.endProjectFolderSync(lease)
        await linking?.value
        XCTAssertFalse(model.project(folder)?.contains(path) ?? true)
        XCTAssertTrue(model.project(folder)?.granolaFolder?.handledNoteIDs.contains("not_meeting0000000") == true)
    }

    func testTrashingAProjectCancelsItsJobBeforeTheRescan() async throws {
        serve()
        let (model, _) = try await fixture()
        let lease = try await model.granola.beginProjectFolderSync(canUseLibrary: { true })
        let linking = model.linkProjectToGranolaFolder(folder, source: source)
        XCTAssertTrue(model.projectGranolaFolders.isSyncing(folder))
        model.trashProject(try XCTUnwrap(model.project(folder)))
        XCTAssertFalse(model.projectGranolaFolders.isSyncing(folder), "the on-disk deletion invalidates the job synchronously")
        model.granola.endProjectFolderSync(lease)
        await linking?.value
        XCTAssertFalse(MockGranolaProtocol.paths.contains("/v1/notes/not_meeting0000000"))
        XCTAssertTrue(model.granola.ledger.entries.isEmpty)
    }

    func testLegacySyncDoesNotClaimOrTombstoneANeverWrittenPendingMeeting() async throws {
        serve()
        let pending = GranolaLedger.Entry(path: "Granola/Forward/pending.md", hash: "", title: "Meeting", date: .distantPast)
        let (_, root) = try await fixture()
        var ledger = GranolaLedger(); ledger.entries["not_meeting0000000"] = pending
        let sync = GranolaSync(client: api(), files: LibraryStore(root: root), options: .init(allowedFolderIDs: [source.id], includeTranscripts: false))

        let report = try await sync.run(ledger: &ledger)

        XCTAssertFalse(try XCTUnwrap(ledger.entries["not_meeting0000000"]).tombstone, "there was never a file for the owner to delete")
        XCTAssertEqual(ledger.entries["not_meeting0000000"]?.hash, "")
        XCTAssertTrue(report.written.isEmpty)
        XCTAssertFalse(MockGranolaProtocol.paths.contains("/v1/notes/not_meeting0000000"), "the meeting importer owns pending entries")
    }

    func testChangingTheFolderInvalidatesAQueuedOldJob() async throws {
        serve(id: "not_new00000000000")
        let (model, _) = try await fixture()
        let lease = try await model.granola.beginProjectFolderSync(canUseLibrary: { true })
        let old = model.linkProjectToGranolaFolder(folder, source: source)
        let replacement = model.linkProjectToGranolaFolder(folder, source: .init(id: "fol_other", name: "Other"))
        model.granola.endProjectFolderSync(lease)
        await old?.value
        await replacement?.value
        XCTAssertEqual(model.project(folder)?.granolaFolder?.folderID, "fol_other")
        XCTAssertEqual(model.project(folder)?.entries.count, 1)
        XCTAssertFalse(MockGranolaProtocol.paths.contains { $0.contains("folder_id=fol_source") })
        XCTAssertTrue(MockGranolaProtocol.paths.contains { $0.contains("folder_id=fol_other") })
    }

    func testSwitchingLibrariesRejectsQueuedOldWork() async throws {
        serve()
        let (model, _) = try await fixture()
        let lease = try await model.granola.beginProjectFolderSync(canUseLibrary: { true })
        let linking = model.linkProjectToGranolaFolder(folder, source: source)
        let other = FileManager.default.temporaryDirectory.appendingPathComponent("ec-other-library-\(UUID().uuidString)")
        roots.append(other)
        try write("# New library\n", path: folder + "/project.md", root: other)
        await model.openLibrary(other, persist: false)
        model.granola.endProjectFolderSync(lease)
        await linking?.value
        XCTAssertTrue(MockGranolaProtocol.paths.isEmpty)
        XCTAssertEqual(model.project(folder)?.text, "# New library\n")
        XCTAssertTrue(model.granola.ledger.entries.isEmpty)
    }

    func testPathFallbackRemovalFollowsAMoveWithoutNeedingNoteContents() throws {
        let source = ProjectGranolaFolder(folderID: "fol_source", name: "Forward", removedPaths: ["Granola/Forward/old.md"])
        let text = try ProjectGranolaFolder.setting(source, in: "# Forward\n")
        let moved = ProjectFile.remapping(from: "Granola/Forward", to: "Archive", descendants: true, in: text, path: folder + "/project.md")
        XCTAssertEqual(ProjectGranolaFolder.read(from: moved)?.removedPaths, ["Archive/old.md"])
    }
}
