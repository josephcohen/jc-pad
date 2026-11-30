import XCTest

/// Suspends a real URLSession response after the pending ledger entry exists, without a network.
private final class DeferredProjectGranolaProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var pending: DeferredProjectGranolaProtocol?
    private var stopped = false

    static var isWaiting: Bool {
        lock.lock(); defer { lock.unlock() }
        return pending != nil
    }

    static func release() {
        lock.lock(); let held = pending; pending = nil; lock.unlock()
        held?.respond(#"{"transcript":[],"hasMore":false}"#)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        if url.path == "/v1/notes/not_old00000000000/transcript" {
            Self.lock.lock(); Self.pending = self; Self.lock.unlock()
            return
        }
        if url.path == "/v1/notes" {
            let other = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .contains { $0.name == "folder_id" && $0.value == "fol_other" } == true
            let id = other ? "not_new00000000000" : "not_old00000000000"
            respond("{\"notes\":[{\"id\":\"\(id)\",\"title\":\"\(id)\",\"created_at\":\"2020-01-01T10:00:00Z\"}],\"hasMore\":false}")
        } else if url.path.hasSuffix("/transcript") {
            respond(#"{"transcript":[],"hasMore":false}"#)
        } else {
            let id = url.lastPathComponent
            let folder = id == "not_new00000000000" ? "fol_other" : "fol_source"
            respond("{\"id\":\"\(id)\",\"title\":\"\(id)\",\"created_at\":\"2020-01-01T10:00:00Z\",\"folder_membership\":[{\"id\":\"\(folder)\",\"name\":\"Forward\"}],\"summary_markdown\":\"## Summary\\n\\nSynthetic text.\"}")
        }
    }

    private func respond(_ json: String) {
        Self.lock.lock(); let cancelled = stopped; Self.lock.unlock()
        guard !cancelled else { return }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        Self.lock.lock(); stopped = true; Self.lock.unlock()
    }
}

@MainActor
final class ProjectGranolaFolderInflightTests: XCTestCase {
    private let folder = "Projects/Forward"
    private let source = GranolaFolder(id: "fol_source", name: "Forward")
    private var roots: [URL] = []
    private var models: [AppModel] = []

    override func tearDown() {
        DeferredProjectGranolaProtocol.release()
        for model in models { model.projectGranolaFolders.cancelAll(); model.libraryAI.cancel() }
        for root in roots { try? FileManager.default.removeItem(at: root) }
        super.tearDown()
    }

    private func makeLibrary(_ name: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-folder-inflight-\(UUID().uuidString)")
        roots.append(root)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        try Data(ProjectFile.initial(name: name).utf8).write(to: root.appendingPathComponent(folder + "/project.md"))
        return root
    }

    private func fixture() async throws -> (AppModel, URL) {
        let root = try makeLibrary("Forward")
        let support = root.appendingPathComponent("support")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DeferredProjectGranolaProtocol.self]
        var api = GranolaClient(apiKey: "test-only", session: URLSession(configuration: config))
        api.maxRetries = 0
        let client = api
        let granola = GranolaController(clientProvider: { client }, ledgerURL: support.appendingPathComponent("granola.json"))
        let model = meetingAppModel(support: support, granola: granola)
        models.append(model)
        await model.openLibrary(root, persist: false)
        await model.refresh()
        return (model, root)
    }

    private func waitForTranscript() async throws {
        for _ in 0..<300 {
            if DeferredProjectGranolaProtocol.isWaiting { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("The synthetic transcript request never reached its suspension point")
    }

    func testUnlinkDuringTranscriptPreventsTheNoteWrite() async throws {
        let (model, root) = try await fixture()
        let linking = model.linkProjectToGranolaFolder(folder, source: source)
        try await waitForTranscript()
        let proposed = try XCTUnwrap(model.granola.ledger.entries["not_old00000000000"]?.path)
        model.unlinkProjectGranolaFolder(folder)
        DeferredProjectGranolaProtocol.release()
        await linking?.value
        XCTAssertTrue(model.project(folder)?.entries.isEmpty == true)
        XCTAssertEqual(model.project(folder)?.granolaFolder?.enabled, false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(proposed).path))
        XCTAssertFalse(model.granola.isSyncing)
    }

    func testChangingFolderDuringTranscriptOnlyAddsTheReplacementSource() async throws {
        let (model, root) = try await fixture()
        let old = model.linkProjectToGranolaFolder(folder, source: source)
        try await waitForTranscript()
        let proposed = try XCTUnwrap(model.granola.ledger.entries["not_old00000000000"]?.path)
        let replacement = model.linkProjectToGranolaFolder(folder, source: .init(id: "fol_other", name: "Other"))
        DeferredProjectGranolaProtocol.release()
        await old?.value
        await replacement?.value
        XCTAssertEqual(model.project(folder)?.granolaFolder?.folderID, "fol_other")
        XCTAssertEqual(model.project(folder)?.granolaFolder?.handledNoteIDs, ["not_new00000000000"])
        XCTAssertEqual(model.project(folder)?.entries.count, 1)
        XCTAssertTrue(model.granola.ledger.entries["not_new00000000000"]?.isMeetingNote == true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(proposed).path))
    }

    func testSwitchingLibraryDuringTranscriptDoesNotWriteIntoEitherLibrary() async throws {
        let (model, root) = try await fixture()
        let linking = model.linkProjectToGranolaFolder(folder, source: source)
        try await waitForTranscript()
        let proposed = try XCTUnwrap(model.granola.ledger.entries["not_old00000000000"]?.path)
        let other = try makeLibrary("Other library")
        await model.openLibrary(other, persist: false)
        DeferredProjectGranolaProtocol.release()
        await linking?.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(proposed).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.appendingPathComponent(proposed).path))
        XCTAssertEqual(model.project(folder)?.text, "# Other library\n")
    }
}
