import XCTest

/// The owner's library held `Meetings/2026-10-18 Business pivot thoughts.md` and `… 2.md`: one
/// Granola meeting imported twice. A meeting is made once per library, by id, whichever request
/// or device gets there first. Synthetic meeting only; the client is the mock protocol.
@MainActor
final class MeetingImportIdempotencyTests: XCTestCase {
    private var root: URL!
    private var store: LibraryStore!
    private let path = "Meetings/2026-10-18 Business pivot thoughts.md"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-meeting-once-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = LibraryStore(root: root)
        MockGranolaProtocol.reset { request in
            switch request.url!.path {
            case "/v1/notes/not_pivot000000000":
                return .init(json: #"{"id":"not_pivot000000000","title":"Business pivot thoughts","created_at":"2026-10-18T15:00:00Z","summary_markdown":"Synthetic summary."}"#)
            case "/v1/notes/not_pivot000000000/transcript":
                return .init(json: #"{"transcript":[{"text":"Raw synthetic words.","speaker":"Me"}]}"#)
            default: return .init(status: 404, json: "{}")
            }
        }
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    /// One device: its own ledger (Application Support) holding the pending entry a picked or
    /// linked meeting starts from.
    private func device(_ name: String, materialized: Bool = false, hash: String = "") throws -> GranolaController {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGranolaProtocol.self]
        let api = GranolaClient(apiKey: "test-key", session: URLSession(configuration: config))
        let ledgerURL = root.appendingPathComponent("support-\(name)/granola.json")
        var ledger = GranolaLedger()
        ledger.entries["not_pivot000000000"] = .init(path: path, hash: hash, title: "Business pivot thoughts",
                                        date: try XCTUnwrap(GranolaSync.date("2026-10-18T15:00:00Z")),
                                        meetingNote: materialized)
        try ledger.save(to: ledgerURL)
        return GranolaController(clientProvider: { api }, ledgerURL: ledgerURL)
    }

    private func make(_ granola: GranolaController) async -> MeetingNoteMaterializer.Result? {
        await granola.materializeMeeting(id: "not_pivot000000000", into: store, request: nil, cleanupRequest: { _, _ in "**Me:** Clean synthetic words." },
                                         canUseLibrary: { true }, didWrite: { _ in })
    }

    private var meetingFiles: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Meetings").path)) ?? []).sorted()
    }

    func testTwoRequestsForOneMeetingMakeOneNote() async throws {
        let granola = try device("mac")
        // The picker's add and the sync's pass both ask while the first is still running.
        async let first = make(granola)
        async let second = make(granola)
        let results = await [first, second]

        XCTAssertEqual(meetingFiles, ["2026-10-18 Business pivot thoughts.md"], "no `… 2.md`")
        XCTAssertEqual(Set(results.compactMap { $0?.entry.path }), [path])
        XCTAssertEqual(results.compactMap { $0?.changed }, [true, true], "both callers receive the same completed import")
        XCTAssertEqual(MockGranolaProtocol.paths.filter { $0.hasSuffix("/transcript") }.count, 1, "fetched once")
    }

    func testASecondDeviceAdoptsTheNoteTheFirstMade() async throws {
        let mac = try device("mac")
        let phone = try device("phone")   // its own ledger: it has never seen the Mac's import
        _ = await make(mac)
        let fetchedByMac = MockGranolaProtocol.paths.count

        let adopted = await make(phone)

        XCTAssertEqual(meetingFiles, ["2026-10-18 Business pivot thoughts.md"])
        XCTAssertEqual(adopted?.entry.path, path)
        XCTAssertEqual(phone.ledger.entries["not_pivot000000000"]?.isMeetingNote, true)
        XCTAssertEqual(MockGranolaProtocol.paths.count, fetchedByMac, "nothing fetched: the note is already in the library")
        // The shared index lives in the library's hidden state, never in the note.
        let note = try XCTUnwrap(store.readIfPresent(path))
        XCTAssertFalse(note.contains("not_pivot000000000\""), note)
        XCTAssertTrue(FileManager.default.fileExists(atPath: SharedMeetingIndex.url(for: root).path))
    }

    func testANoteMovedOnAnotherDeviceIsFollowedNotRemade() async throws {
        let mac = try device("mac")
        _ = await make(mac)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Work"), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: root.appendingPathComponent(path),
                                         to: root.appendingPathComponent("Work/Pivot.md"))
        var index = try XCTUnwrap(SharedMeetingIndex.load(for: root))
        index.meetings["not_pivot000000000"] = "Work/Pivot.md"   // the moving device's remap
        try index.save(for: root)

        let adopted = await make(try device("phone"))

        XCTAssertEqual(adopted?.entry.path, "Work/Pivot.md")
        XCTAssertEqual(meetingFiles, [])
    }

    func testRepickRepairsAnEmptySummaryFromTheLedgerOrSharedIndex() async throws {
        for materialized in [true, false] {
            let original = "# My meeting\n\n## Summary\n\n## Transcript\n\n**Me:** Keep this saved transcript.\n"
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(original.utf8).write(to: url)
            try SharedMeetingIndex(meetings: ["not_pivot000000000": path]).save(for: root)
            let granola = try device(materialized ? "mac" : "phone", materialized: materialized,
                                     hash: GranolaLedger.hash(original))
            var writes = 0
            let result = await granola.materializeMeeting(id: "not_pivot000000000", into: store, request: nil,
                canUseLibrary: { true }, didWrite: { writes += $0.count })
            XCTAssertEqual(result?.entry.path, path)
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8),
                           original.replacingOccurrences(of: "## Summary\n\n", with: "## Summary\n\nSynthetic summary.\n\n"))
            XCTAssertEqual(writes, 1)
            let requests = MockGranolaProtocol.paths.count
            _ = await granola.materializeMeeting(id: "not_pivot000000000", into: store, request: nil,
                canUseLibrary: { true }, didWrite: { writes += $0.count })
            XCTAssertEqual(MockGranolaProtocol.paths.count, requests)
            XCTAssertEqual(writes, 1, "re-picking a summarized note leaves it untouched")
            XCTAssertEqual(meetingFiles, ["2026-10-18 Business pivot thoughts.md"])
            XCTAssertEqual(SharedMeetingIndex.load(for: root)?.meetings["not_pivot000000000"], path)
        }
    }
}
