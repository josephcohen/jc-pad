import AppKit
import XCTest

@MainActor
final class ProjectGranolaFolderTests: XCTestCase {
    private let folder = "Projects/Forward"
    private let source = GranolaFolder(id: "fol_source", name: "Forward")
    private var models: [AppModel] = []
    private var roots: [URL] = []

    override func tearDown() {
        for model in models { model.projectGranolaFolders.cancelAll(); model.libraryAI.cancel() }
        for root in roots { try? FileManager.default.removeItem(at: root) }
        models = []; roots = []
        super.tearDown()
    }

    private func client() -> GranolaClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockGranolaProtocol.self]
        var client = GranolaClient(apiKey: "synthetic-key", session: URLSession(configuration: configuration))
        client.maxRetries = 0
        return client
    }

    private func fixture(existing: Bool = false, locked: Bool = false, connection: ProjectGranolaFolder? = nil) async throws -> (AppModel, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-project-granola-\(UUID().uuidString)")
        let support = root.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        var text = "# Forward\n\nMy project description.\n\n## People\n- Someone — context.\n"
        if let connection { text = try ProjectGranolaFolder.setting(connection, in: text) }
        try Data(text.utf8).write(to: root.appendingPathComponent(folder + "/project.md"))
        var ledger = GranolaLedger()
        if existing {
            let path = "Granola/Forward/existing.md"
            try FileManager.default.createDirectory(at: root.appendingPathComponent("Granola/Forward"), withIntermediateDirectories: true)
            try Data("# Existing\n\nMy edited synthetic note.\n".utf8).write(to: root.appendingPathComponent(path))
            ledger.entries["not_existing000000"] = .init(path: path, hash: "original-import-hash", title: "Existing", date: .distantPast, edited: true)
        }
        try ledger.save(to: support.appendingPathComponent("granola.json"))
        let api = client()
        let granola = GranolaController(clientProvider: { api }, ledgerURL: support.appendingPathComponent("granola.json"))
        let model = meetingAppModel(support: support, granola: granola, lock: AppLock(enabled: locked))
        models.append(model); roots.append(root)
        await model.openLibrary(root, persist: false)
        await model.refresh()
        return (model, root)
    }

    /// A listing entry whose id Get Note rejects (the Therapy folder's 36-character ids), and the
    /// servable id search finds for it with the same title and created_at, if any.
    private struct Unservable {
        var id: String
        var created = "2026-11-02T17:56:00Z"
        var found: String?
        var title: String { "Typed \(id.prefix(4))" }
    }

    /// As Granola does, Get Note answers 400 for an unservable id, and asking fails the test.
    /// Search lists the `found` notes whose created_at lies in the body's from/to window.
    private func serve(_ ids: [String], pages: Bool = false, unservable: [Unservable] = []) {
        MockGranolaProtocol.reset { request in
            let path = request.url!.path
            if path == "/v1/folders" { return .init(json: #"{"folders":[{"id":"fol_source","name":"Forward"}],"hasMore":false}"#) }
            if path == "/v1/notes/search" {
                XCTAssertEqual(request.httpMethod, "POST")
                let body = MockGranolaProtocol.body(request)
                let iso = ISO8601DateFormatter()
                guard body["folder_id"] as? String == "fol_source", let from = (body["from_date"] as? String).flatMap(iso.date(from:)),
                      let to = (body["to_date"] as? String).flatMap(iso.date(from:)) else { return .init(status: 400, json: "{}") }
                let hits = unservable.compactMap { entry in
                    entry.found.flatMap { id in iso.date(from: entry.created).map { (from...to).contains($0) } == true
                        ? ["id": id, "title": entry.title, "created_at": entry.created] : nil }
                }
                return .init(json: String(decoding: try! JSONSerialization.data(withJSONObject: ["notes": hits, "hasMore": false]), as: UTF8.self))
            }
            if path == "/v1/notes" {
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                guard query.contains(where: { $0.name == "folder_id" && $0.value == "fol_source" }) else {
                    return .init(json: #"{"notes":[],"hasMore":false}"#)
                }
                let second = query.contains { $0.name == "cursor" }
                let listed = pages ? (second ? Array(ids.dropFirst()) : Array(ids.prefix(1))) : ids
                let notes = listed.map { ["id": $0, "title": "Synthetic \($0)", "created_at": "2020-01-01T10:00:00Z"] }
                    + (second ? [] : unservable.map { ["id": $0.id, "object": "note", "title": $0.title, "created_at": $0.created] })
                var body: [String: Any] = ["notes": notes, "hasMore": pages && !second]
                if pages && !second { body["cursor"] = "second" }
                return .init(json: String(decoding: try! JSONSerialization.data(withJSONObject: body), as: UTF8.self))
            }
            for id in ids + unservable.compactMap(\.found) where path == "/v1/notes/" + id {
                return .init(json: String(decoding: try! JSONSerialization.data(withJSONObject: [
                    "id": id, "title": "Synthetic \(id)", "created_at": "2020-01-01T10:00:00Z",
                    "folder_membership": [["id": "fol_source", "name": "Forward"]],
                    "summary_markdown": "## Key points\n\nSynthetic meeting summary."
                ]), as: UTF8.self))
            }
            let segments = path.split(separator: "/")
            if segments.count >= 3, segments[1] == "notes", !GranolaNoteID.isWellFormed(String(segments[2])) {
                XCTFail("Get Note was asked for a malformed id: \(path)")
                return .init(status: 400, json: #"{"message":"Invalid path parameters"}"#)
            }
            if path.hasSuffix("/transcript") { return .init(json: #"{"transcript":[],"hasMore":false}"#) }
            return .init(status: 404, json: "{}")
        }
    }

    func testSettingRoundTripsWithoutChangingProjectMaterial() throws {
        let text = "# Forward\n\nMy description.\n\n## Research\n- [My label](../../Work/keep.md)\n  Tags: Chosen\n\n## People\n- Someone — context.\n"
        let setting = ProjectGranolaFolder(folderID: source.id, name: "Name --> 日本語", handledNoteIDs: ["z", "a"])
        let changed = try ProjectGranolaFolder.setting(setting, in: text)
        XCTAssertEqual(ProjectGranolaFolder.read(from: changed), setting)
        XCTAssertEqual(try ProjectGranolaFolder.setting(setting, in: changed), changed)
        let project = Project(folder: folder, text: changed)
        XCTAssertEqual(project.description, "My description.")
        XCTAssertEqual(project.entries.first?.title, "My label")
        XCTAssertEqual(project.entries.first?.tagsOverride, ["Chosen"])
        XCTAssertEqual(project.granolaFolder, setting)
        XCTAssertTrue(changed.contains("Someone — context."))
        XCTAssertFalse(changed.contains("Name -->"), "a folder name must not close the metadata comment")
    }

    func testLinkBackfillsAllPagesAndReusesExistingNoteBytes() async throws {
        serve(["not_existing000000", "not_old00000000000"], pages: true)
        let (model, root) = try await fixture(existing: true)
        let path = root.appendingPathComponent("Granola/Forward/existing.md")
        let bytes = try Data(contentsOf: path)
        let beforeAllowList = model.granola.allowedFolderIDs
        try model.updateProjectFile(folder) { text, path in
            let linked = ProjectFile.adding(title: "My chosen label", target: "Granola/Forward/existing.md", section: .research, to: text, path: path)
            return ProjectFile.settingTags(["Chosen"], target: "Granola/Forward/existing.md", in: linked, path: path)
        }
        await model.linkProjectToGranolaFolder(folder, source: source)?.value
        let project = try XCTUnwrap(model.project(folder))
        XCTAssertEqual(project.entries.count, 2)
        XCTAssertTrue(project.contains("Granola/Forward/existing.md"))
        XCTAssertEqual(project.entries.first { $0.target == "Granola/Forward/existing.md" }?.section, .research)
        XCTAssertEqual(project.entries.first { $0.target == "Granola/Forward/existing.md" }?.title, "My chosen label")
        XCTAssertEqual(project.entries.first { $0.target == "Granola/Forward/existing.md" }?.tagsOverride, ["Chosen"])
        XCTAssertEqual(project.granolaFolder?.handledNoteIDs, ["not_existing000000", "not_old00000000000"])
        XCTAssertEqual(try Data(contentsOf: path), bytes)
        XCTAssertFalse(MockGranolaProtocol.paths.contains("/v1/notes/not_existing000000/transcript"))
        XCTAssertEqual(model.granola.allowedFolderIDs, beforeAllowList)
        let listing = MockGranolaProtocol.paths.filter { $0.hasPrefix("/v1/notes?") }
        XCTAssertTrue(listing.contains { $0.contains("cursor=second") })
        XCTAssertTrue(listing.allSatisfy { $0.contains("folder_id=fol_source") && !$0.contains("created_after") })
        XCTAssertTrue(project.text.contains("My project description."))
        XCTAssertTrue(project.text.contains("Someone — context."))
    }

    func testLaterNotesAreAddedOnceAndManualRemovalStaysRemoved() async throws {
        serve(["not_existing000000"])
        let (model, _) = try await fixture(existing: true)
        await model.linkProjectToGranolaFolder(folder, source: source)?.value
        model.removeFromProject(folder: folder, target: "Granola/Forward/existing.md")
        serve(["not_existing000000", "not_new00000000000"])
        for task in model.syncProjectGranolaFolders(force: true) { await task.value }
        XCTAssertEqual(model.project(folder)?.entries.count, 1)
        XCTAssertFalse(model.project(folder)?.contains("Granola/Forward/existing.md") ?? true)
        let text = try XCTUnwrap(model.project(folder)?.text)
        for task in model.syncProjectGranolaFolders(force: true) { await task.value }
        XCTAssertEqual(model.project(folder)?.text, text)
        XCTAssertEqual(model.granola.ledger.entries.count, 2)
    }

    func testUnlinkKeepsNotesAndPreventsFurtherRequests() async throws {
        serve(["not_existing000000"])
        let (model, root) = try await fixture(existing: true)
        await model.linkProjectToGranolaFolder(folder, source: source)?.value
        model.unlinkProjectGranolaFolder(folder)
        serve(["not_existing000000", "not_new00000000000"])
        for task in model.syncProjectGranolaFolders(force: true) { await task.value }
        XCTAssertTrue(MockGranolaProtocol.paths.isEmpty)
        XCTAssertEqual(model.project(folder)?.granolaFolder?.enabled, false)
        XCTAssertTrue(model.project(folder)?.contains("Granola/Forward/existing.md") == true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("Granola/Forward/existing.md").path))
    }

    func testTwoProjectsShareOneImportedFileAndNormalRefreshIsThrottled() async throws {
        serve(["not_shared00000000"])
        let (model, root) = try await fixture()
        let other = "Projects/Other"
        try FileManager.default.createDirectory(at: root.appendingPathComponent(other), withIntermediateDirectories: true)
        try Data(ProjectFile.initial(name: "Other").utf8).write(to: root.appendingPathComponent(other + "/project.md"))
        await model.refresh()
        await model.linkProjectToGranolaFolder(folder, source: source)?.value
        await model.linkProjectToGranolaFolder(other, source: source)?.value
        let first = try XCTUnwrap(model.project(folder)?.entries.first?.target)
        XCTAssertEqual(model.project(other)?.entries.map(\.target), [first])
        XCTAssertEqual(model.granola.ledger.entries.count, 1)
        XCTAssertEqual(MockGranolaProtocol.paths.filter { $0 == "/v1/notes/not_shared00000000" }.count, 1)
        MockGranolaProtocol.reset { _ in .init(status: 500, json: "{}") }
        XCTAssertTrue(model.syncProjectGranolaFolders().isEmpty)
        XCTAssertTrue(MockGranolaProtocol.paths.isEmpty)
    }

    func testMissingImportedFileCanArriveLaterWithoutBeingRecreatedOrForgotten() async throws {
        serve(["not_late0000000000"])
        let (model, root) = try await fixture()
        let path = "Granola/Forward/late.md"
        try model.granola.adopt(entries: ["not_late0000000000": .init(path: path, hash: "owned", title: "Late", date: .distantPast)])
        await model.linkProjectToGranolaFolder(folder, source: source)?.value
        XCTAssertTrue(model.project(folder)?.entries.isEmpty == true)
        XCTAssertFalse(model.project(folder)?.granolaFolder?.handledNoteIDs.contains("not_late0000000000") ?? true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Granola/Forward"), withIntermediateDirectories: true)
        let bytes = Data("# Late\n\nSynthetic late iCloud arrival.\n".utf8)
        try bytes.write(to: root.appendingPathComponent(path))
        for task in model.syncProjectGranolaFolders(force: true) { await task.value }
        XCTAssertTrue(model.project(folder)?.contains(path) == true)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(path)), bytes)
        XCTAssertFalse(MockGranolaProtocol.paths.contains("/v1/notes/not_late0000000000/transcript"))
    }

    func testTombstonedMeetingStaysDeleted() async throws {
        serve(["not_gone0000000000"])
        let (model, root) = try await fixture()
        let path = "Granola/Forward/gone.md"
        try model.granola.adopt(entries: ["not_gone0000000000": .init(path: path, hash: "owned", title: "Gone", date: .distantPast, tombstone: true)])
        await model.linkProjectToGranolaFolder(folder, source: source)?.value
        XCTAssertTrue(model.project(folder)?.entries.isEmpty == true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path))
        XCTAssertTrue(model.granola.ledger.entries["not_gone0000000000"]?.tombstone == true)
        XCTAssertFalse(MockGranolaProtocol.paths.contains("/v1/notes/not_gone0000000000"))
    }

    func testMacBackgroundConnectionRunsWhileLocked() async throws {
        serve(["not_existing000000"])
        let setting = ProjectGranolaFolder(folderID: source.id, name: source.name)
        let (model, _) = try await fixture(existing: true, locked: true, connection: setting)
        for task in model.syncProjectGranolaFolders(force: true) { await task.value }
        XCTAssertTrue(model.lock.isLocked)
        XCTAssertTrue(model.project(folder)?.contains("Granola/Forward/existing.md") == true)
    }

    func testFailedNewImportSurvivesLegacySyncAndCanBeRetried() async throws {
        serve(["not_retry000000000"])
        let working = try XCTUnwrap(MockGranolaProtocol.handler)
        MockGranolaProtocol.reset { request in
            request.url!.path.hasSuffix("/transcript") ? .init(status: 500, json: "{}") : working(request)
        }
        let (model, root) = try await fixture()
        await model.linkProjectToGranolaFolder(folder, source: source)?.value
        XCTAssertTrue(model.project(folder)?.entries.isEmpty == true)
        XCTAssertEqual(model.granola.ledger.entries["not_retry000000000"]?.hash, "")
        XCTAssertFalse(model.project(folder)?.granolaFolder?.handledNoteIDs.contains("not_retry000000000") ?? true)

        var ledger = model.granola.ledger
        _ = try await GranolaSync(client: client(), files: LibraryStore(root: root),
                                 options: .init(allowedFolderIDs: [source.id], includeTranscripts: false)).run(ledger: &ledger)
        XCTAssertFalse(ledger.entries["not_retry000000000"]?.tombstone ?? true)
        try ledger.save(to: root.appendingPathComponent("support/granola.json"))
        serve(["not_retry000000000"])
        let api = client()
        let controller = GranolaController(clientProvider: { api }, ledgerURL: root.appendingPathComponent("support/granola.json"))
        let reopened = meetingAppModel(support: root.appendingPathComponent("support/reopened"), granola: controller)
        models.append(reopened)
        await reopened.openLibrary(root, persist: false)
        for task in reopened.syncProjectGranolaFolders(force: true) { await task.value }
        XCTAssertEqual(reopened.project(folder)?.entries.count, 1)
        XCTAssertTrue(controller.ledger.entries["not_retry000000000"]?.isMeetingNote == true)
    }

    func testMalformedListingIDsNeverReachGetNoteAndStayUnhandled() async throws {
        let uuid = "7f3c2a1b-9d8e-4f00-aa11-223344556677"
        serve(["not_new00000000000"], unservable: [.init(id: uuid), .init(id: "short-id")])
        let (model, _) = try await fixture()
        await model.linkProjectToGranolaFolder(folder, source: source)?.value
        XCTAssertFalse(MockGranolaProtocol.paths.contains { $0.contains(uuid) || $0.contains("short-id") })
        XCTAssertEqual(model.project(folder)?.granolaFolder?.handledNoteIDs, ["not_new00000000000"],
                       "an entry the API can't serve is not handled: a later Granola fix must still import it")
        XCTAssertEqual(model.project(folder)?.entries.count, 1, "the well-formed note imports as before")
        XCTAssertEqual(model.projectGranolaFolders.statuses[folder], "2 notes in this folder can't be read through Granola's API")
    }

    func testUnreadableStatusCountsNotes() {
        XCTAssertEqual(ProjectGranolaFolderSync.unreadableStatus(1), "1 note in this folder can't be read through Granola's API")
        XCTAssertEqual(ProjectGranolaFolderSync.unreadableStatus(3), "3 notes in this folder can't be read through Granola's API")
    }

    func testOtherFailedImportsKeepTheTryAgainStatus() async throws {
        serve(["not_retry000000000"], unservable: [.init(id: "7f3c2a1b-9d8e-4f00-aa11-223344556677")])
        let working = try XCTUnwrap(MockGranolaProtocol.handler)
        MockGranolaProtocol.reset { request in
            request.url!.path.hasSuffix("/transcript") ? .init(status: 500, json: "{}") : working(request)
        }
        let (model, _) = try await fixture()
        await model.linkProjectToGranolaFolder(folder, source: source)?.value
        XCTAssertEqual(model.projectGranolaFolders.statuses[folder], "Some notes couldn't be added. Try Sync Now.")
    }

    func testSearchFailureIsNotASyncFailure() async throws {
        let uuid = "7f3c2a1b-9d8e-4f00-aa11-223344556677"
        serve(["not_new00000000000"], unservable: [.init(id: uuid, found: "not_resolved000001")])
        let working = try XCTUnwrap(MockGranolaProtocol.handler)
        MockGranolaProtocol.reset { request in
            request.url!.path == "/v1/notes/search" ? .init(status: 500, json: #"{"message":"Synthetic outage"}"#) : working(request)
        }
        let (model, _) = try await fixture()
        await model.linkProjectToGranolaFolder(folder, source: source)?.value
        XCTAssertEqual(model.project(folder)?.granolaFolder?.handledNoteIDs, ["not_new00000000000"])
        XCTAssertEqual(model.project(folder)?.entries.count, 1)
        XCTAssertEqual(model.projectGranolaFolders.statuses[folder], ProjectGranolaFolderSync.unreadableStatus(1))
    }

    func testEntryResolvedThroughSearchImportsUnderItsServableIDAndIsNotResolvedAgain() async throws {
        let resolvable = "7f3c2a1b-9d8e-4f00-aa11-223344556677", unresolvable = "0d9e8f7a-6b5c-4d3e-8f21-0a1b2c3d4e5f"
        serve(["not_new00000000000"], unservable: [.init(id: resolvable, found: "not_resolved000001"),
                                                   .init(id: unresolvable, created: "2026-10-01T10:00:00Z")])
        let (model, _) = try await fixture()
        await model.linkProjectToGranolaFolder(folder, source: source)?.value

        let project = try XCTUnwrap(model.project(folder))
        XCTAssertEqual(project.granolaFolder?.handledNoteIDs, ["not_new00000000000", "not_resolved000001", resolvable],
                       "both the servable id and the listing's own id are handled; the unresolved one is not")
        XCTAssertEqual(project.entries.count, 2)
        XCTAssertTrue(model.granola.ledger.entries["not_resolved000001"]?.isMeetingNote == true)
        XCTAssertNil(model.granola.ledger.entries[resolvable])
        XCTAssertEqual(model.projectGranolaFolders.statuses[folder], ProjectGranolaFolderSync.unreadableStatus(1))
        let searches = MockGranolaProtocol.requests.filter { $0.url?.path == "/v1/notes/search" }
        XCTAssertEqual(searches.count, 2, "one search per separate ±1-day window")
        for search in searches {
            let body = MockGranolaProtocol.body(search)
            XCTAssertNil(body["keywords"], "the first search carries no keywords")
            XCTAssertEqual(body["page_size"] as? Int, 30)
            XCTAssertEqual(search.value(forHTTPHeaderField: "Content-Type"), "application/json")
        }
        XCTAssertEqual(Set(searches.compactMap { MockGranolaProtocol.body($0)["from_date"] as? String }),
                       ["2026-11-01T17:56:00Z", "2026-09-30T10:00:00Z"])

        let text = project.text, before = MockGranolaProtocol.requests.count
        for task in model.syncProjectGranolaFolders(force: true) { await task.value }
        let second = MockGranolaProtocol.requests.dropFirst(before)
        XCTAssertEqual(second.filter { $0.url?.path == "/v1/notes/search" }.compactMap { MockGranolaProtocol.body($0)["from_date"] as? String },
                       ["2026-09-30T10:00:00Z"], "a resolved entry is handled: the next pass searches only for the unresolved one")
        XCTAssertFalse(second.contains { $0.url?.path == "/v1/notes/not_resolved000001" })
        XCTAssertEqual(model.project(folder)?.text, text)
    }

    func testEntryResolvedToAnAlreadyListedNoteOnlyAddsItsListingID() async throws {
        let uuid = "7f3c2a1b-9d8e-4f00-aa11-223344556677"
        serve(["not_new00000000000"], unservable: [.init(id: uuid, found: "not_new00000000000")])
        let (model, _) = try await fixture()
        await model.linkProjectToGranolaFolder(folder, source: source)?.value
        XCTAssertEqual(model.project(folder)?.granolaFolder?.handledNoteIDs, ["not_new00000000000", uuid])
        XCTAssertEqual(model.project(folder)?.entries.count, 1, "the same note is never added twice")
        XCTAssertNil(model.projectGranolaFolders.statuses[folder], "nothing left unresolved")
        XCTAssertEqual(MockGranolaProtocol.paths.filter { $0 == "/v1/notes/not_new00000000000" }.count, 1)
    }

    func testExplicitlyDisabledTherapyConnectionOverridesLegacyCatchUp() async throws {
        serve([])
        let connection = ProjectGranolaFolder(folderID: source.id, name: source.name, enabled: false)
        let (model, root) = try await fixture(connection: connection)
        let path = "Granola/Therapy/session.md"
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Granola/Therapy"), withIntermediateDirectories: true)
        try Data("# Session\n\nSynthetic text.\n".utf8).write(to: root.appendingPathComponent(path))
        try model.granola.adopt(entries: ["session": .init(path: path, hash: "owned", title: "Session", date: .distantPast)])
        try model.updateProjectFile(folder) { text, _ in ProjectFile.renamed("Therapy", in: text) }
        await model.refresh()
        XCTAssertTrue(model.project(folder)?.entries.isEmpty == true)
        XCTAssertTrue(MockGranolaProtocol.paths.isEmpty)

        // Control: without the explicit setting this is precisely the legacy catch-up case.
        try model.updateProjectFile(folder) { text, _ in
            text.components(separatedBy: "\n").filter { !ProjectGranolaFolder.isSetting($0) }.joined(separator: "\n")
        }
        await model.refresh()
        XCTAssertTrue(model.project(folder)?.contains(path) == true)
    }
}
