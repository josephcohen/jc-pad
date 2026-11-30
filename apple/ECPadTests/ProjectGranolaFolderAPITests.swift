import XCTest

/// Folder backfills use an isolated ledger and URLProtocol responses, never live credentials.
@MainActor
final class ProjectGranolaFolderAPITests: XCTestCase {
    private let sourceID = "folder-selected"

    private func controller(hasClient: Bool = true) throws -> GranolaController {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ec-project-granola-api-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockGranolaProtocol.self]
        let session = URLSession(configuration: configuration)
        var client = GranolaClient(apiKey: "synthetic-project-test-key", session: session)
        client.maxRetries = 0
        addTeardownBlock {
            session.invalidateAndCancel()
            try? FileManager.default.removeItem(at: root)
        }
        return GranolaController(clientProvider: { hasClient ? client : nil },
                                 ledgerURL: root.appendingPathComponent("granola.json"))
    }

    nonisolated private static func query(_ request: URLRequest) -> [URLQueryItem] {
        request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
    }

    func testBackfillFollowsEmptyPagesDeduplicatesAndKeepsTheFolderBoundary() async throws {
        MockGranolaProtocol.reset { request in
            guard request.url?.path == "/v1/notes" else { return .init(status: 404, json: "{}") }
            switch Self.query(request).first(where: { $0.name == "cursor" })?.value {
            case nil:
                return .init(json: #"{"notes":[{"id":"historical","title":"First historical copy","created_at":"2011-01-01T10:00:00Z"},{"id":"second","title":"Second"},{"id":"historical","title":"Duplicate on the first page"}],"hasMore":true,"cursor":"middle"}"#)
            case "middle":
                return .init(json: #"{"notes":[],"hasMore":true,"cursor":"last"}"#)
            case "last":
                return .init(json: #"{"notes":[{"id":"second","title":"Duplicate on another page"},{"id":"later","title":"Later arrival","deleted_at":null},{"id":"deleted","title":"Removed in Granola","deleted_at":"2026-01-01T10:00:00Z"},{"id":"","title":"Missing identity"}],"hasMore":false}"#)
            default:
                return .init(status: 404, json: "{}")
            }
        }
        let granola = try controller()

        let notes = try await granola.notes(inFolder: sourceID)

        XCTAssertEqual(notes.map(\.id), ["historical", "second", "later"])
        XCTAssertEqual(notes.first?.title, "First historical copy")
        XCTAssertEqual(notes.first?.createdAt, "2011-01-01T10:00:00Z", "Backfill includes old meetings.")
        XCTAssertTrue(notes.allSatisfy { $0.deletedAt == nil })
        let requests = MockGranolaProtocol.requests
        XCTAssertEqual(requests.count, 3, "An empty page with another cursor must not truncate backfill.")
        XCTAssertEqual(requests.map { Self.query($0).first(where: { $0.name == "cursor" })?.value },
                       [nil, "middle", "last"])
        for request in requests {
            XCTAssertEqual(request.url?.path, "/v1/notes")
            let query = Self.query(request)
            XCTAssertEqual(query.filter { $0.name == "folder_id" }.map(\.value), [sourceID])
            XCTAssertFalse(query.contains { $0.name == "created_after" }, "A project backfill has no date cutoff.")
        }
        XCTAssertTrue(granola.ledger.entries.isEmpty, "Listing candidates must not import or rewrite notes.")
    }

    func testRepeatedCursorThrowsInsteadOfLoopingOrReturningPartialNotes() async throws {
        MockGranolaProtocol.reset { _ in
            .init(json: #"{"notes":[{"id":"one","title":"Synthetic"}],"hasMore":true,"cursor":"repeated"}"#)
        }
        let granola = try controller()
        do {
            _ = try await granola.notes(inFolder: sourceID)
            XCTFail("A repeated pagination cursor must fail the complete backfill.")
        } catch {
            XCTAssertEqual(error as? GranolaError, .badResponse)
        }
        XCTAssertEqual(MockGranolaProtocol.requests.count, 2, "Reject the repeated cursor before issuing another request.")
    }

    func testMorePagesWithoutAUsableCursorThrowsInsteadOfTruncating() async throws {
        for response in [
            #"{"notes":[{"id":"one"}],"hasMore":true}"#,
            #"{"notes":[{"id":"one"}],"hasMore":true,"cursor":""}"#
        ] {
            MockGranolaProtocol.reset { _ in .init(json: response) }
            let granola = try controller()
            do {
                _ = try await granola.notes(inFolder: sourceID)
                XCTFail("A missing or empty next cursor cannot count as a successful backfill.")
            } catch {
                XCTAssertEqual(error as? GranolaError, .badResponse)
            }
            XCTAssertEqual(MockGranolaProtocol.requests.count, 1)
        }
    }

    func testMissingClientReportsNoKeyWithoutMakingARequest() async throws {
        MockGranolaProtocol.reset { _ in .init(status: 500, json: "{}") }
        let granola = try controller(hasClient: false)
        do {
            _ = try await granola.notes(inFolder: sourceID)
            XCTFail("A folder listing needs the configured Granola client.")
        } catch {
            XCTAssertEqual(error as? GranolaError, .noKey)
        }
        XCTAssertTrue(MockGranolaProtocol.requests.isEmpty)
    }

    func testDisabledConnectionRoundTripsIdempotentlyWithCRLF() throws {
        let text = "# Forward\r\n\r\nKeep this description.\r\n\r\n## Research\r\n- [Chosen label](../../Work/keep.md)\r\n  Tags: Chosen\r\n"
        let connection = ProjectGranolaFolder(folderID: sourceID, name: "Forward --> archive", enabled: false,
                                              revision: "stable-revision", handledNoteIDs: ["b", "a"])
        let changed = try ProjectGranolaFolder.setting(connection, in: text)
        XCTAssertEqual(ProjectGranolaFolder.read(from: changed), connection)
        XCTAssertEqual(try ProjectGranolaFolder.setting(connection, in: changed), changed)
        XCTAssertFalse(changed.replacingOccurrences(of: "\r\n", with: "").contains("\n"),
                       "Writing connection metadata must preserve the index's line endings.")
        let project = Project(folder: "Projects/Forward", text: changed)
        XCTAssertEqual(project.description, "Keep this description.")
        XCTAssertEqual(project.entries.first?.title, "Chosen label")
        XCTAssertEqual(project.entries.first?.tagsOverride, ["Chosen"])
        XCTAssertEqual(project.granolaFolder?.enabled, false)
        XCTAssertEqual(project.granolaFolder?.handledNoteIDs, ["a", "b"])
    }

    func testMalformedSettingRemainsHiddenAndCountsAsAnExplicitSetting() {
        for malformed in [
            "<!-- granola-folder: {broken JSON} -->",
            #"<!-- granola-folder: {"folderID":"","name":"Empty identity"} -->"#,
            #"<!-- granola-folder: {"folderID":17,"name":"Wrong identity type"} -->"#,
            #"<!-- granola-folder: {"folderID":"source","name":"Unclosed comment"}"#
        ] {
            let text = "# Forward\n\(malformed)\n\nKeep this description.\n\n## Notes\n- [Chosen label](../../Work/keep.md)\n"
            let project = Project(folder: "Projects/Forward", text: text)
            XCTAssertNil(project.granolaFolder)
            XCTAssertTrue(ProjectGranolaFolder.hasSetting(in: text),
                          "An invalid explicit setting must still override legacy automatic linking.")
            XCTAssertEqual(project.description, "Keep this description.")
            XCTAssertEqual(project.entries.first?.title, "Chosen label")
        }
    }
}
