import XCTest

/// Serves canned Granola responses and records every request. No network, no key.
final class MockGranolaProtocol: URLProtocol, @unchecked Sendable {
    struct Reply { var status = 200; var json: String; var headers: [String: String] = [:] }
    nonisolated(unsafe) static var handler: ((URLRequest) -> Reply)?
    nonisolated(unsafe) static var requests: [URLRequest] = []
    private static let lock = NSLock()

    static func reset(_ handler: @escaping (URLRequest) -> Reply) {
        lock.lock(); defer { lock.unlock() }
        self.handler = handler
        requests = []
    }

    static var paths: [String] {
        lock.lock(); defer { lock.unlock() }
        return requests.compactMap { $0.url.map { $0.path + ($0.query.map { "?" + $0 } ?? "") } }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    /// A POST body as JSON. URLSession hands URLProtocol the body as a stream; `startLoading`
    /// reads it into `httpBody` before handlers and `requests` see the request.
    static func body(_ request: URLRequest) -> [String: Any] {
        request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    override func startLoading() {
        var request = self.request
        if request.httpBody == nil, let stream = request.httpBodyStream {
            var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            stream.open()
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(buffer, count: count) }
            stream.close()
            request.httpBody = data
        }
        Self.lock.lock()
        Self.requests.append(request)
        let reply = Self.handler?(request) ?? Reply(status: 404, json: "{}")
        Self.lock.unlock()
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class GranolaSyncTests: XCTestCase {
    private var root: URL!
    private var store: LibraryStore!
    private let utc = TimeZone(identifier: "UTC")!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-granola-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = LibraryStore(root: root)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func client(sleeps: SleepLog? = nil) -> GranolaClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGranolaProtocol.self]
        var c = GranolaClient(apiKey: "test-key", session: URLSession(configuration: config))
        if let sleeps { c.sleep = { await sleeps.add($0) } }
        return c
    }

    actor SleepLog {
        var waits: [TimeInterval] = []
        func add(_ t: TimeInterval) { waits.append(t) }
    }

    private func sync(transcripts: Bool = true, allowed: Set<String> = ["fol_A", "fol_C"]) -> GranolaSync {
        GranolaSync(client: client(), files: store,
                    options: .init(allowedFolderIDs: allowed, includeTranscripts: transcripts, timeZone: utc))
    }

    // MARK: Fixtures (shapes from im-product-dashboard's client.ts)

    private var updatedN1 = "2026-09-20T15:30:00Z"
    private var summaryN1 = "Decided to ship."

    private func fixtures(_ request: URLRequest) -> MockGranolaProtocol.Reply {
        let path = request.url!.path
        let query = request.url!.query ?? ""
        switch path {
        case "/v1/notes":
            if query.contains("cursor=c1") {
                return .init(json: #"{"notes":[{"id":"n3","title":"Two folders","created_at":"2026-09-21T10:00:00Z","updated_at":"2026-09-21T11:00:00Z"}],"hasMore":false,"cursor":null}"#)
            }
            return .init(json: """
            {"notes":[{"id":"n1","title":"Weekly Sync","created_at":"2026-09-20T15:05:00Z","updated_at":"\(updatedN1)"},
                      {"id":"n2","title":"Private","created_at":"2026-09-19T09:00:00Z","updated_at":"2026-09-19T10:00:00Z"}],
             "hasMore":true,"cursor":"c1"}
            """)
        case "/v1/notes/n1":
            return .init(json: """
            {"id":"n1","title":"Weekly Sync","created_at":"2026-09-20T15:05:00Z","updated_at":"\(updatedN1)",
             "web_url":"https://notes.granola.ai/d/n1","attendees":[{"name":"Dana Lee","email":"d@x.com"},{"name":"Sam"}],
             "folder_membership":[{"id":"fol_A","name":"Team: Weekly"}],"summary_text":"\(summaryN1)"}
            """)
        case "/v1/notes/n2":
            return .init(json: #"{"id":"n2","title":"Private","created_at":"2026-09-19T09:00:00Z","folder_membership":[{"id":"fol_B","name":"Therapy"}],"summary_text":"secret"}"#)
        case "/v1/notes/n3":
            return .init(json: #"{"id":"n3","title":"Two folders","created_at":"2026-09-21T10:00:00Z","updated_at":"2026-09-21T11:00:00Z","folder_membership":[{"id":"fol_B","name":"Therapy"},{"id":"fol_C","name":"Clients"},{"id":"fol_A","name":"Team: Weekly"}],"summary_text":"Both."}"#)
        case "/v1/notes/n1/transcript", "/v1/notes/n3/transcript":
            return .init(json: #"{"transcript":[{"text":"Morning.","start_time":"0","speaker":{"source":"microphone","attribution":"me"}},{"text":"Hi!","speaker":{"source":"speaker","attribution":"other"}},{"text":"Ready?","speaker":{"source":"speaker"}},{"text":"Yes.","speaker":{"source":"speaker","name":"Dana Lee"}}]}"#)
        default:
            return .init(status: 404, json: "{}")
        }
    }

    // MARK: Tests

    func testFoldersIncludeLaterPagesAndPreserveOpaqueCursor() async throws {
        MockGranolaProtocol.reset { request in
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "cursor" }?.value
            if cursor == nil {
                return .init(json: #"{"folders":[{"id":"work","name":"Companies"}],"hasMore":true,"cursor":"next+/="}"#)
            }
            XCTAssertEqual(cursor, "next+/=")
            return .init(json: #"{"folders":[{"id":"therapy","name":"Therapy"}],"hasMore":false,"cursor":null}"#)
        }
        let folders = try await client().folders()
        XCTAssertEqual(folders.map(\.name), ["Companies", "Therapy"])
        XCTAssertEqual(MockGranolaProtocol.requests.count, 2)
    }

    func testTranscriptIncludesEveryPageInOrderWithoutRemovingRepeatedWords() async throws {
        MockGranolaProtocol.reset { request in
            if request.url!.query == nil {
                return .init(json: #"{"transcript":[{"speaker":"Me","text":"Yes."}],"hasMore":true,"cursor":"next"}"#)
            }
            return .init(json: #"{"transcript":[{"speaker":"Me","text":"Yes."},{"speaker":"Them","text":"End of session."}],"hasMore":false}"#)
        }
        let transcript = try await client().transcript("n1")
        XCTAssertEqual(transcript.map(\.text), ["Yes.", "Yes.", "End of session."])
        XCTAssertEqual(MockGranolaProtocol.requests.count, 2)
    }

    func testPaginationRejectsMissingAndRepeatedCursors() async throws {
        for (path, key) in [("folders", "folders"), ("notes/n1/transcript", "transcript")] {
            for cursor in ["null", "\"repeated\""] {
                MockGranolaProtocol.reset { _ in
                    .init(json: "{\"\(key)\":[],\"hasMore\":true,\"cursor\":\(cursor)}")
                }
                do {
                    if path == "folders" { _ = try await client().folders() }
                    else { _ = try await client().transcript("n1") }
                    XCTFail("Must reject incomplete or looping pagination")
                } catch { XCTAssertEqual(error as? GranolaError, .badResponse) }
                XCTAssertLessThanOrEqual(MockGranolaProtocol.requests.count, 2)
            }
        }
    }

    func testSecondPageFailureDoesNotReturnPartialTranscript() async throws {
        MockGranolaProtocol.reset { request in
            if request.url!.query == nil {
                return .init(json: #"{"transcript":[{"speaker":"Me","text":"Start only."}],"hasMore":true,"cursor":"next"}"#)
            }
            return .init(status: 503, json: "{}")
        }
        do { _ = try await client().transcript("n1"); XCTFail("Partial transcripts must not be marked imported") }
        catch { XCTAssertEqual(error as? GranolaError, .http(503)) }
    }

    func testMissingPageCollectionIsNotTreatedAsEmptySuccess() async throws {
        MockGranolaProtocol.reset { _ in .init(json: #"{"hasMore":false}"#) }
        do { _ = try await client().folders(); XCTFail("Missing folders") }
        catch { XCTAssertEqual(error as? GranolaError, .badResponse) }
        do { _ = try await client().transcript("n1"); XCTFail("Missing transcript") }
        catch { XCTAssertEqual(error as? GranolaError, .badResponse) }
    }

    func testPaginationAndAllowListBeforeTranscript() async throws {
        MockGranolaProtocol.reset(fixtures)
        var ledger = GranolaLedger()
        let report = try await sync().run(ledger: &ledger, now: GranolaSync.date("2026-09-26T12:00:00Z")!)
        let paths = MockGranolaProtocol.paths
        XCTAssertEqual(paths.filter { $0.hasPrefix("/v1/notes?") }.count, 2, "both pages fetched")
        XCTAssertTrue(paths.first!.contains("created_after=2026-07-28"), "60-day lookback")
        XCTAssertTrue(paths.contains("/v1/notes/n2"), "detail is how membership is checked")
        XCTAssertFalse(paths.contains("/v1/notes/n2/transcript"), "never a transcript for a disallowed note")
        XCTAssertTrue(paths.contains("/v1/notes/n1/transcript"))
        XCTAssertEqual(report.written.count, 2)
        XCTAssertNil(ledger.entries["n2"], "disallowed notes leave no trace")
        // A note in two allowed folders lands once, in its first allowed folder.
        XCTAssertEqual(ledger.entries["n3"]?.path, "Granola/Clients/2026-09-21-two-folders.md")
        let all = FileManager.default.enumerator(atPath: root.path)!.compactMap { $0 as? String }.filter { $0.hasSuffix(".md") }
        XCTAssertEqual(Set(all), ["Granola/Team- Weekly/2026-09-20-weekly-sync.md", "Granola/Clients/2026-09-21-two-folders.md"])
        XCTAssertFalse(all.joined().localizedCaseInsensitiveContains("private"))
        for request in MockGranolaProtocol.requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")
        }
    }

    func testNoAllowListSyncsNothing() async throws {
        MockGranolaProtocol.reset(fixtures)
        var ledger = GranolaLedger()
        let report = try await sync(allowed: []).run(ledger: &ledger)
        XCTAssertEqual(report, GranolaSync.Report())
        XCTAssertTrue(MockGranolaProtocol.paths.isEmpty, "not even a list request")
    }

    func testCollectionFolderExcludedEvenWhenAlsoInIndividualFolder() async throws {
        MockGranolaProtocol.reset(fixtures)
        var ledger = GranolaLedger()
        let importer = GranolaSync(client: client(), files: store,
            options: .init(allowedFolderIDs: ["fol_A", "fol_C"], includeTranscripts: true, excludedFolderIDs: ["fol_B"]))
        let report = try await importer.run(ledger: &ledger)
        XCTAssertEqual(report.written.count, 1)
        XCTAssertNil(ledger.entries["n3"])
        XCTAssertFalse(MockGranolaProtocol.paths.contains("/v1/notes/n3/transcript"))
    }

    func testSpeakerObjectParsing() throws {
        let json = #"""
        [{"text":" a ","speaker":{"source":"microphone","attribution":"me"}},
         {"text":"b","speaker":{"source":"speaker","attribution":"other"}},
         {"text":"c","speaker":{"source":"speaker","name":"Dana Lee"}},
         {"text":"d","speaker":"Robin"},
         {"text":"e","speaker":"microphone"},
         {"text":"f"}]
        """#
        let entries = try JSONDecoder().decode([GranolaTranscriptEntry].self, from: Data(json.utf8))
        XCTAssertEqual(entries.map(\.speaker), ["Me", "Them", "Dana Lee", "Robin", "Me", "Them"])
        XCTAssertEqual(entries.first?.text, "a")
    }

    func testFileLayoutAndMarkdown() async throws {
        MockGranolaProtocol.reset(fixtures)
        var ledger = GranolaLedger()
        _ = try await sync().run(ledger: &ledger, now: GranolaSync.date("2026-09-26T12:00:00Z")!)
        let text = try XCTUnwrap(store.readIfPresent("Granola/Team- Weekly/2026-09-20-weekly-sync.md"))
        XCTAssertEqual(text, """
        # Weekly Sync

        Sunday, September 20, 2026 · 3:05 PM · Dana Lee, Sam
        [Open in Granola](https://notes.granola.ai/d/n1)

        ## Summary

        Decided to ship.

        ## Transcript

        **Me:** Morning.

        **Them:** Hi! Ready?

        **Dana Lee:** Yes.

        """)
        XCTAssertFalse(text.hasPrefix("---"), "no front matter")
        // Without transcripts: no transcript request and no section.
        MockGranolaProtocol.reset(fixtures)
        let root2 = root.appendingPathComponent("second")
        let store2 = LibraryStore(root: root2)
        try FileManager.default.createDirectory(at: root2, withIntermediateDirectories: true)
        var ledger2 = GranolaLedger()
        _ = try await GranolaSync(client: client(), files: store2,
                                  options: .init(allowedFolderIDs: ["fol_A"], includeTranscripts: false, timeZone: utc))
            .run(ledger: &ledger2, now: GranolaSync.date("2026-09-26T12:00:00Z")!)
        XCTAssertFalse(MockGranolaProtocol.paths.contains { $0.hasSuffix("/transcript") })
        let plain = try XCTUnwrap(store2.readIfPresent("Granola/Team- Weekly/2026-09-20-weekly-sync.md"))
        XCTAssertFalse(plain.contains("## Transcript"))
    }

    func testLedgerOverwritesUntouchedPreservesEditedTombstonesDeleted() async throws {
        let now = GranolaSync.date("2026-09-26T12:00:00Z")!
        MockGranolaProtocol.reset(fixtures)
        var ledger = GranolaLedger()
        _ = try await sync().run(ledger: &ledger, now: now)
        let n1 = try XCTUnwrap(ledger.entries["n1"]?.path)
        let n3 = try XCTUnwrap(ledger.entries["n3"]?.path)

        // Unchanged remote: nothing fetched beyond the list, nothing written.
        MockGranolaProtocol.reset(fixtures)
        var report = try await sync().run(ledger: &ledger, now: now)
        XCTAssertEqual(report.written, [])
        XCTAssertFalse(MockGranolaProtocol.paths.contains("/v1/notes/n1"))

        // 1. Untouched + remote update -> overwritten.
        updatedN1 = "2026-09-22T09:00:00Z"
        summaryN1 = "Decided to ship Friday."
        MockGranolaProtocol.reset(fixtures)
        report = try await sync().run(ledger: &ledger, now: now)
        XCTAssertEqual(report.written.map(\.lastPathComponent), [(n1 as NSString).lastPathComponent])
        XCTAssertTrue(try XCTUnwrap(store.readIfPresent(n1)).contains("Decided to ship Friday."))

        // 2. Owner edits it -> preserved from then on.
        _ = try store.writeFile(n1, content: "# Weekly Sync\n\nMy own notes.\n")
        updatedN1 = "2026-09-23T09:00:00Z"
        MockGranolaProtocol.reset(fixtures)
        report = try await sync().run(ledger: &ledger, now: now)
        XCTAssertEqual(report.preserved, 1)
        XCTAssertEqual(try store.readIfPresent(n1), "# Weekly Sync\n\nMy own notes.\n")
        XCTAssertEqual(ledger.entries["n1"]?.edited, true)

        // 3. Owner deletes one -> tombstone, never recreated.
        try FileManager.default.removeItem(at: root.appendingPathComponent(n3))
        MockGranolaProtocol.reset(fixtures)
        report = try await sync().run(ledger: &ledger, now: now)
        XCTAssertEqual(report.tombstoned, 1)
        XCTAssertEqual(ledger.entries["n3"]?.tombstone, true)
        XCTAssertNil(try store.readIfPresent(n3))
        MockGranolaProtocol.reset(fixtures)
        _ = try await sync().run(ledger: &ledger, now: now)
        XCTAssertNil(try store.readIfPresent(n3))
        XCTAssertFalse(MockGranolaProtocol.paths.contains("/v1/notes/n3"))

        // The ledger round-trips through disk.
        let url = root.appendingPathComponent("support/ledger.json")
        try ledger.save(to: url)
        XCTAssertEqual(GranolaLedger.load(from: url), ledger)
    }

    /// One Granola meeting is one file, keyed by its id: listed twice in a page and synced again,
    /// it is never imported a second time (a duplicate card would be two files).
    func testSameMeetingListedTwiceAndSyncedAgainIsOneFile() async throws {
        let now = GranolaSync.date("2026-09-26T12:00:00Z")!
        let updated = updatedN1
        let handler: (URLRequest) -> MockGranolaProtocol.Reply = { [self] request in
            guard request.url!.path == "/v1/notes" else { return fixtures(request) }
            return .init(json: """
            {"notes":[{"id":"n1","title":"Weekly Sync","created_at":"2026-09-20T15:05:00Z","updated_at":"\(updated)"},
                      {"id":"n1","title":"Weekly Sync","created_at":"2026-09-20T15:05:00Z","updated_at":"\(updated)"}],
             "hasMore":false,"cursor":null}
            """)
        }
        var ledger = GranolaLedger()
        MockGranolaProtocol.reset(handler)
        let first = try await sync().run(ledger: &ledger, now: now)
        MockGranolaProtocol.reset(handler)
        let second = try await sync().run(ledger: &ledger, now: now)
        XCTAssertEqual(first.written.count, 1)
        XCTAssertEqual(second.written, [])
        XCTAssertEqual(ledger.entries.count, 1)
        let folder = root.appendingPathComponent(GranolaSync.rootFolder)
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "md" } ?? []
        XCTAssertEqual(files.count, 1, "one meeting, one file")
    }

    func testBacksOffOn429() async throws {
        var calls = 0
        MockGranolaProtocol.reset { _ in
            calls += 1
            if calls == 1 { return .init(status: 429, json: "{}", headers: ["Retry-After": "3"]) }
            if calls == 2 { return .init(status: 429, json: "{}") }
            return .init(json: #"{"folders":[{"id":"fol_A","name":"Team"}]}"#)
        }
        let log = SleepLog()
        let folders = try await client(sleeps: log).folders()
        XCTAssertEqual(folders.map(\.id), ["fol_A"])
        let waits = await log.waits
        XCTAssertEqual(waits, [3, 2], "Retry-After first, then exponential")
        XCTAssertEqual(MockGranolaProtocol.paths, ["/v1/folders", "/v1/folders", "/v1/folders"])

        MockGranolaProtocol.reset { _ in .init(status: 429, json: "{}") }
        var c = client(sleeps: SleepLog())
        c.maxRetries = 2
        do { _ = try await c.folders(); XCTFail("should give up") } catch { XCTAssertEqual(error as? GranolaError, .rateLimited) }
    }

    func testRelativeLink() {
        XCTAssertEqual(GranolaSync.relativeLink(from: "Work/plan.md", to: "Granola/Clients/2026-09-21-x.md"), "../Granola/Clients/2026-09-21-x.md")
        XCTAssertEqual(GranolaSync.relativeLink(from: "plan.md", to: "Granola/Team- Weekly/a.md"), "<Granola/Team- Weekly/a.md>")
        XCTAssertEqual(GranolaSync.relativeLink(from: "Granola/Clients/b.md", to: "Granola/Clients/a.md"), "a.md")
    }

    func testJournalIndividualFileHasJournalHeadingAndNoTranscript() {
        let detail = GranolaNoteDetail(id: "journal", title: "Morning walk",
            webURL: "https://notes.granola.ai/d/journal", summaryMarkdown: "Granola's own summary.")
        var options = GranolaSync.Options(allowedFolderIDs: [], includeTranscripts: true)
        options.importStyle = .journal
        let text = GranolaSync.markdown(title: "Morning walk", date: .distantPast, detail: detail,
            transcript: [.init(text: "I walked to the river.", speaker: "Me")], options: options,
            generatedSummary: "I walked to the river. [1]")
        XCTAssertTrue(text.contains("## Journal entry (Claude)\n\nI walked to the river. [1]"))
        XCTAssertFalse(text.contains("## Transcript"))
        XCTAssertFalse(text.contains("## Summary"))
        XCTAssertFalse(text.contains("Granola's own summary."))
    }

    func testBlankMarkdownUsesPlainTextSummary() {
        let detail = GranolaNoteDetail(id: "meeting", title: "Session",
                                      summaryText: "Saved summary.", summaryMarkdown: " \n")
        let text = GranolaSync.markdown(title: "Session", date: .distantPast, detail: detail, transcript: [],
                                       options: .init(allowedFolderIDs: [], includeTranscripts: false))
        XCTAssertTrue(text.contains("## Summary\n\nSaved summary."))
    }
}
