import XCTest

/// Granola's OpenAPI spec: note ids are `not_` + 14 ASCII letters or digits (Get Note accepts the
/// prefix in any case). The Therapy folder listing also carries 36-character ids Get Note rejects;
/// search may match such an entry to a servable id. Synthetic data only, no network, no key.
@MainActor
final class GranolaNoteIDTests: XCTestCase {
    func testWellFormedFollowsTheSpecPattern() {
        for id in ["not_abcDEF12345678", "NOT_abcDEF12345678", "Not_00000000000000", "not_ZZZZZZZZZZZZZZ"] {
            XCTAssertTrue(GranolaNoteID.isWellFormed(id), id)
        }
        for id in ["", "not_", "not_abcDEF1234567", "not_abcDEF123456789", "not-abcDEF12345678",
                   "fol_abcDEF12345678", "not_abcDEF1234567-", "not_abcdéf12345678", "not_abcde\u{301}f12345678",
                   " not_abcDEF12345678", "not_abcDEF12345678\n", "7f3c2a1b-9d8e-4f00-aa11-223344556677"] {
            XCTAssertFalse(GranolaNoteID.isWellFormed(id), id.debugDescription)
        }
    }

    func testShapeNamesTheFormNeverTheValue() {
        XCTAssertEqual(GranolaNoteID.shape("not_abcDEF12345678"), "not_…(18)")
        XCTAssertEqual(GranolaNoteID.shape("NOT_abcDEF12345678"), "not_…(18)")
        XCTAssertEqual(GranolaNoteID.shape("7f3c2a1b-9d8e-4f00-aa11-223344556677"), "uuid(36)")
        XCTAssertEqual(GranolaNoteID.shape("7F3C2A1B-9D8E-4F00-AA11-223344556677"), "uuid(36)")
        XCTAssertEqual(GranolaNoteID.shape("7f3c2a1b9d8e4f00aa11223344556677"), "other(32)")
        XCTAssertEqual(GranolaNoteID.shape("not_abcDEF1234567890"), "other(20)")
        XCTAssertEqual(GranolaNoteID.shape("Private title"), "other(13)")
        XCTAssertEqual(GranolaNoteID.shape(""), "other(0)")
    }

    func testSummaryReadsObjectLenientlyAndToleratesItsAbsence() throws {
        let decode = { (json: String) in try JSONDecoder().decode(GranolaNoteSummary.self, from: Data(json.utf8)) }
        XCTAssertEqual(try decode(#"{"id":"not_abcDEF12345678","object":"note","title":"T"}"#).object, "note")
        XCTAssertNil(try decode(#"{"id":"not_abcDEF12345678","title":"T"}"#).object)
        let odd = try decode(#"{"id":"not_abcDEF12345678","object":{"kind":"note"},"title":"T"}"#)
        XCTAssertNil(odd.object, "an unexpected shape drops the extra, never the entry")
        XCTAssertEqual(odd.title, "T")
    }

    func testUnservableDescriptionCarriesShapeNeverTitleOrID() {
        let uuid = "7f3c2a1b-9d8e-4f00-aa11-223344556677"
        let entry = GranolaNoteSummary(id: uuid, title: "Private session title", createdAt: "2026-11-02T23:30:00-05:00",
                                       webURL: "https://notes.granola.ai/d/\(uuid)",
                                       folderMembership: [GranolaFolder(id: "fol_therapy0000000", name: "Therapy")], object: "note")
        let line = entry.unservableDescription
        XCTAssertEqual(line, "Folder listing entry the API can't serve: object=note id=uuid(36) created=2026-11-03 title_chars=21 web_url=yes folders=1")
        for secret in ["Private", "Therapy", uuid, "granola.ai"] { XCTAssertFalse(line.contains(secret), secret) }
        XCTAssertEqual(GranolaNoteSummary(id: "x", title: nil, createdAt: nil, updatedAt: nil).unservableDescription,
                       "Folder listing entry the API can't serve: object=? id=other(1) created=? title_chars=0 web_url=no folders=-")
    }

    // MARK: Resolving an unservable entry through search

    private func entry(_ title: String?, created: String? = "2026-11-02T17:56:00Z") -> GranolaNoteSummary {
        GranolaNoteSummary(id: "7f3c2a1b-9d8e-4f00-aa11-223344556677", title: title, createdAt: created, updatedAt: nil)
    }

    private func hit(_ id: String, _ title: String?, _ created: String?) -> GranolaNoteSummary {
        GranolaNoteSummary(id: id, title: title, createdAt: created, updatedAt: nil)
    }

    func testMatchNeedsTheTitleAndTheCreatedSecond() {
        let session = entry("Session 14")
        let exact = hit("not_exactMatch0001", "  Session 14\n", "2026-11-02T17:56:00.400Z")
        let titleOnly = hit("not_titleOnly00001", "Session 14", "2026-11-02T17:56:01Z")
        let dateOnly = hit("not_dateOnly000001", "Session 15", "2026-11-02T17:56:00Z")
        let caseOnly = hit("not_caseOnly000001", "session 14", "2026-11-02T17:56:00Z")
        let malformed = hit("0d9e8f7a-6b5c-4d3e-8f21-0a1b2c3d4e5f", "Session 14", "2026-11-02T17:56:00Z")
        let match = GranolaController.matchFolderEntries([session], hits: [titleOnly, dateOnly, caseOnly, malformed, exact, exact])
        XCTAssertEqual(match.map(\.resolved.id), ["not_exactMatch0001"])
        XCTAssertEqual(match.first?.entry.id, session.id)
        XCTAssertTrue(GranolaController.matchFolderEntries([session], hits: [titleOnly, dateOnly, caseOnly, malformed]).isEmpty,
                      "a title-only, date-only, differently cased or malformed hit never resolves")
        let twin = hit("not_exactMatch0002", "Session 14", "2026-11-02T17:56:00Z")
        XCTAssertTrue(GranolaController.matchFolderEntries([session], hits: [exact, twin]).isEmpty, "two equal candidates are ambiguous")
        var deleted = exact
        deleted.deletedAt = "2026-11-02T18:00:00Z"
        XCTAssertTrue(GranolaController.matchFolderEntries([session], hits: [deleted]).isEmpty)
    }

    func testUndatedEntryNeedsTheOnlyHitWithItsTitle() {
        let undated = entry("Session 14", created: nil)
        let one = hit("not_exactMatch0001", "Session 14", "2026-11-02T17:56:00Z")
        let other = hit("not_exactMatch0002", "Session 14", "2026-11-09T17:56:00Z")
        XCTAssertEqual(GranolaController.matchFolderEntries([undated], hits: [one, hit("not_dateOnly000001", "Other", nil)]).map(\.resolved.id), [one.id])
        XCTAssertTrue(GranolaController.matchFolderEntries([undated], hits: [one, other]).isEmpty)
        XCTAssertTrue(GranolaController.matchFolderEntries([entry(nil), entry("  ")], hits: [one, hit("not_untitled000001", nil, "2026-11-02T17:56:00Z")]).isEmpty,
                      "an untitled entry never matches")
    }

    private func client() -> GranolaClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockGranolaProtocol.self]
        var client = GranolaClient(apiKey: "synthetic-id-test-key", session: URLSession(configuration: configuration))
        client.maxRetries = 0
        return client
    }

    private func controller() throws -> GranolaController {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-granola-ids-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let api = client()
        return GranolaController(clientProvider: { api }, ledgerURL: root.appendingPathComponent("granola.json"))
    }

    private static func json(_ object: Any) -> MockGranolaProtocol.Reply {
        .init(json: String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self))
    }

    func testSearchPostsTheWindowAndFollowsCursorsForAtMostThreePages() async throws {
        MockGranolaProtocol.reset { request in
            let page = (MockGranolaProtocol.body(request)["cursor"] as? String).flatMap { Int($0.dropFirst(5)) } ?? 0
            return Self.json(["notes": [["id": "not_page0000000000", "title": "Page \(page)"]], "hasMore": true, "cursor": "page-\(page + 1)"])
        }
        let notes = try await client().searchNotes(folderID: "fol_therapy0000000", from: Date(timeIntervalSince1970: 0),
                                                   to: Date(timeIntervalSince1970: 86_400), keywords: ["Session"])
        XCTAssertEqual(notes.map(\.title), ["Page 0", "Page 1", "Page 2"])
        let requests = MockGranolaProtocol.requests, bodies = requests.map(MockGranolaProtocol.body)
        XCTAssertEqual(bodies.map { $0["cursor"] as? String }, [nil, "page-1", "page-2"])
        XCTAssertEqual(requests.first?.httpMethod, "POST")
        XCTAssertEqual(requests.first?.url?.path, "/v1/notes/search")
        XCTAssertEqual(bodies.first?["folder_id"] as? String, "fol_therapy0000000")
        XCTAssertEqual(bodies.first?["from_date"] as? String, "1970-01-01T00:00:00Z")
        XCTAssertEqual(bodies.first?["to_date"] as? String, "1970-01-02T00:00:00Z")
        XCTAssertEqual(bodies.first?["keywords"] as? [String], ["Session"])
    }

    func testSearchThatNeedsKeywordsIsRetriedWithEachTitleAtMostFiveTimes() async throws {
        MockGranolaProtocol.reset { request in
            guard let keywords = MockGranolaProtocol.body(request)["keywords"] as? [String] else {
                return .init(status: 400, json: #"{"message":"keywords is required"}"#)
            }
            return Self.json(["notes": keywords == ["Session 3"]
                              ? [["id": "not_session0000003", "title": "Session 3", "created_at": "2026-11-03T10:00:00Z"]] : [],
                              "hasMore": false])
        }
        let entries = (1...6).map { GranolaNoteSummary(id: UUID().uuidString.lowercased(), title: "Session \($0)",
                                                       createdAt: "2026-11-0\($0)T10:00:00Z", updatedAt: nil) }
        let resolved = try await controller().resolveFolderEntries(entries, folderID: "fol_therapy0000000")
        XCTAssertEqual(resolved.map(\.resolved.id), ["not_session0000003"])
        XCTAssertEqual(resolved.first?.entry.id, entries[2].id)
        let bodies = MockGranolaProtocol.requests.map(MockGranolaProtocol.body)
        XCTAssertEqual(bodies.count, 6, "one keyword-free search over the merged window, then at most five titled ones")
        XCTAssertNil(bodies.first?["keywords"])
        XCTAssertEqual(bodies.first?["from_date"] as? String, "2026-10-31T10:00:00Z")
        XCTAssertEqual(bodies.first?["to_date"] as? String, "2026-11-07T10:00:00Z")
        XCTAssertEqual(bodies.dropFirst().compactMap { $0["keywords"] as? [String] }, (1...5).map { ["Session \($0)"] })
    }

    func testSearchFailureLeavesEntriesUnresolvedWithoutThrowing() async throws {
        for status in [500, 429, 401] {
            MockGranolaProtocol.reset { _ in .init(status: status, json: #"{"message":"Synthetic failure"}"#) }
            let resolved = try await controller().resolveFolderEntries([entry("Session 14")], folderID: "fol_therapy0000000")
            XCTAssertTrue(resolved.isEmpty, "HTTP \(status)")
            XCTAssertEqual(MockGranolaProtocol.requests.count, 1, "HTTP \(status): no keyword retry")
        }
        MockGranolaProtocol.reset { _ in Self.json(["notes": [], "hasMore": false]) }
        let none = try await controller().resolveFolderEntries([entry("Session 14")], folderID: "fol_therapy0000000")
        XCTAssertTrue(none.isEmpty, "a search with no hits resolves nothing")
        let skipped = try await controller().resolveFolderEntries([], folderID: "fol_therapy0000000")
        XCTAssertTrue(skipped.isEmpty)
        XCTAssertEqual(MockGranolaProtocol.requests.count, 1, "nothing to resolve, nothing requested")
    }
}
