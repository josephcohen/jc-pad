import XCTest

/// The owner's build 92 log after "Move Library to iCloud…": every sync said "Note sync stopped:
/// LibraryError, code 0" (`notFound`). The iCloud library is shared with the iPhone and iPad, and a
/// connected note trashed there leaves this Mac's connection record (device-side state, copied to
/// the iCloud library's key by the move) pointing at a path that no longer exists.
@MainActor
final class GranolaLibraryMoveTests: XCTestCase {
    private var base: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("ec-granola-move-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: base) }

    private func client() -> GranolaClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGranolaProtocol.self]
        return GranolaClient(apiKey: "test-key", session: URLSession(configuration: config))
    }

    /// A folder library moved into an iCloud-kind container (`…/iCloud~com~eddie~ecpad/Documents`),
    /// its device-side state copied to the new key exactly as `confirmMoveLibraryToICloud` does.
    private func movedLibrary() async throws -> (store: LibraryStore, connections: NoteConnections, state: URL) {
        let source = base.appendingPathComponent("Writing/Imported", isDirectory: true)
        let cloud = base.appendingPathComponent("Mobile Documents/iCloud~com~eddie~ecpad/Documents", isDirectory: true)
        let state = base.appendingPathComponent("Application Support/EC Pad", isDirectory: true)
        try FileManager.default.createDirectory(at: source.appendingPathComponent("Therapy"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        try Data("# Therapy\n\n## 2026-10-01\n\nSynthetic session.\n".utf8)
            .write(to: source.appendingPathComponent("Therapy/Sessions.md"))
        try Data("# Work log\n".utf8).write(to: source.appendingPathComponent("Work log.md"))

        let oldKey = LibraryLocation.storageKey(for: source)
        let oldConnections = try NoteConnections(url: state.appendingPathComponent("Connections/\(oldKey)/connections.json"))
        try oldConnections.connect(path: "Therapy/Sessions.md", folderID: "therapy-folder")
        try oldConnections.setStyle(.summary, path: "Therapy/Sessions.md")
        try oldConnections.connect(path: "Work log.md", folderID: "work-folder")
        // One session already imported (the owner's had 16): the sync then reads the note first.
        var sessions = TherapyNotesCollection(store: LibraryStore(root: source),
            ledgerURL: oldConnections.ledgerURL(for: try XCTUnwrap(oldConnections.record(for: "Therapy/Sessions.md"))))
        sessions.destination = "Therapy/Sessions.md"
        sessions.adoptsExisting = true
        _ = try sessions.append(meetingID: "session-1", title: "Session", date: Date(timeIntervalSince1970: 1_790_467_200),
                                sourceURL: "https://notes.granola.ai/d/session-1",
                                transcript: [.init(text: "Synthetic words.", speaker: "Me")], timeZone: TimeZone(secondsFromGMT: 0)!)

        _ = try await CloudLibraryMigration.copy(from: source, to: cloud)
        LibraryStateCopy.copy(from: oldKey, to: LibraryLocation.storageKey(for: cloud), in: state)
        let connections = try NoteConnections(url: state.appendingPathComponent(
            "Connections/\(LibraryLocation.storageKey(for: cloud))/connections.json"))
        XCTAssertEqual(connections.active.count, 2, "the move copies both connections to the iCloud library's key")
        return (LibraryStore(root: cloud), connections, state)
    }

    private func serveEmptyFolders() {
        MockGranolaProtocol.reset { request in
            request.url?.path == "/v1/notes" ? .init(json: #"{"notes":[],"hasMore":false}"#) : .init(status: 404, json: "{}")
        }
    }

    private func sync(_ controller: GranolaController, _ library: (store: LibraryStore, connections: NoteConnections, state: URL)) async {
        let snapshot = try? library.store.scan()
        await controller.sync(into: library.store, connections: library.connections,
                              libraryPaths: {
                                  (Set(snapshot?.sheets.map(\.path) ?? []), Set(snapshot?.trash.map(\.path) ?? []))
                              }) { _ in }
    }

    private func controller(_ state: URL) -> GranolaController {
        let api = client()
        return GranolaController(clientProvider: { api }, ledgerURL: state.appendingPathComponent("granola-ledger.json"),
                                 therapyLedgerURL: { _ in state.appendingPathComponent("Therapy/ledger.json") })
    }

    func testNoteTrashedOnAnotherDeviceIsFollowedIntoTheTrashAndPausedInsteadOfFailingEverySync() async throws {
        let library = try await movedLibrary()
        // The iPhone moves the connected note to the shared library's Trash; this Mac's record still
        // names the old path.
        let cloud = library.store.root
        try FileManager.default.createDirectory(at: cloud.appendingPathComponent(".trash"), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: cloud.appendingPathComponent("Therapy/Sessions.md"),
                                         to: cloud.appendingPathComponent(".trash/Sessions.md"))
        serveEmptyFolders()
        let granola = controller(library.state)

        await sync(granola, library)

        XCTAssertNotEqual(granola.noteStatuses["Therapy/Sessions.md"], LibraryError.notFound("Sheet").localizedDescription,
                          "the sync no longer throws notFound for the missing note")
        let trashed = try XCTUnwrap(library.connections.records.first { $0.path == ".trash/Sessions.md" },
                                    "the record follows its note into the Trash")
        XCTAssertEqual(trashed.folderID, "", "a trashed note's connection is paused, as a trash on this Mac pauses it")
        XCTAssertEqual(trashed.style, .summary)
        XCTAssertEqual(granola.noteStatuses[".trash/Sessions.md"], GranolaController.trashedConnectionStatus)
        XCTAssertFalse(MockGranolaProtocol.paths.contains { $0.contains("therapy-folder") },
                       "nothing is requested for the paused connection")
        XCTAssertTrue(MockGranolaProtocol.paths.contains { $0.contains("work-folder") },
                      "the other connection still syncs")
        XCTAssertEqual(granola.noteStatuses["Work log.md"]?.hasSuffix("Folder check finished · 0 meetings added"), true)

        // The next sync has nothing left to stop on.
        MockGranolaProtocol.reset { _ in .init(json: #"{"notes":[],"hasMore":false}"#) }
        await sync(granola, library)
        XCTAssertFalse(MockGranolaProtocol.paths.contains { $0.contains("therapy-folder") })
    }

    func testNoteMovedOnAnotherDeviceKeepsSyncingAtItsNewPath() async throws {
        let library = try await movedLibrary()
        let cloud = library.store.root
        try FileManager.default.createDirectory(at: cloud.appendingPathComponent("Archive"), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: cloud.appendingPathComponent("Therapy/Sessions.md"),
                                         to: cloud.appendingPathComponent("Archive/Sessions.md"))
        serveEmptyFolders()

        await sync(controller(library.state), library)

        let moved = try XCTUnwrap(library.connections.record(for: "Archive/Sessions.md"))
        XCTAssertEqual(moved.folderID, "therapy-folder", "a uniquely named move is followed, still connected")
        XCTAssertNil(library.connections.record(for: "Therapy/Sessions.md"))
        XCTAssertTrue(MockGranolaProtocol.paths.contains { $0.contains("therapy-folder") })
    }

    func testMissingNoteIsPausedWithAReconnectStatus() async throws {
        let library = try await movedLibrary()
        try FileManager.default.removeItem(at: library.store.root.appendingPathComponent("Therapy/Sessions.md"))
        serveEmptyFolders()
        let granola = controller(library.state)

        await sync(granola, library)

        let paused = try XCTUnwrap(library.connections.records.first { $0.path == "Therapy/Sessions.md" })
        XCTAssertEqual(paused.folderID, "")
        XCTAssertEqual(granola.noteStatuses["Therapy/Sessions.md"], GranolaController.missingConnectionStatus)
        XCTAssertFalse(MockGranolaProtocol.paths.contains { $0.contains("therapy-folder") })
    }

    func testStaleScanNeverPausesANoteItStillLists() async throws {
        let library = try await movedLibrary()
        let listed = try XCTUnwrap(library.store.scan())
        try FileManager.default.removeItem(at: library.store.root.appendingPathComponent("Therapy/Sessions.md"))
        serveEmptyFolders()
        let granola = controller(library.state)

        // The last scan still lists the note (iCloud may be mid-update): skipped this time, not paused.
        await granola.sync(into: library.store, connections: library.connections,
                           libraryPaths: { (Set(listed.sheets.map(\.path)), []) }) { _ in }

        XCTAssertEqual(library.connections.record(for: "Therapy/Sessions.md")?.folderID, "therapy-folder")
        XCTAssertFalse(MockGranolaProtocol.paths.contains { $0.contains("therapy-folder") })
    }

    func testErrorKindNamesTheCaseNeverThePayload() {
        XCTAssertEqual(GranolaController.errorKind(LibraryError.notFound("Private title")), "LibraryError.notFound")
        XCTAssertEqual(GranolaController.errorKind(LibraryError.invalidPath), "LibraryError.invalidPath")
        XCTAssertEqual(GranolaController.errorKind(GranolaError.http(404)), "GranolaError.http 404")
        XCTAssertEqual(GranolaController.errorKind(GranolaError.badResponse), "GranolaError.badResponse")
        XCTAssertEqual(GranolaClient.failureDescription(status: 400, path: "notes/not_abcDEF1234567890", body: Data(#"{"error":{"message":"Invalid  note id\n format"}}"#.utf8)),
                       "HTTP 400 on notes/not_…(20): Invalid note id format")
        XCTAssertEqual(GranolaClient.failureDescription(status: 404, path: "notes/7f3c2a1b-9d8e-4f00-aa11-223344556677/transcript", body: Data()),
                       "HTTP 404 on notes/uuid(36)/transcript")
        XCTAssertEqual(GranolaClient.failureDescription(status: 400, path: "notes/not_abcDEF12345678", body: Data(#"{"message":"Invalid path parameters"}"#.utf8)),
                       "HTTP 400 on notes/not_…(18): Invalid path parameters")
        XCTAssertEqual(GranolaClient.failureDescription(status: 404, path: "folders/fol_abcDEF12345678", body: Data()),
                       "HTTP 404 on folders/fol_…(18)")
        XCTAssertEqual(GranolaClient.failureDescription(status: 500, path: "folders", body: Data("<html>Private Title</html>".utf8)),
                       "HTTP 500 on folders: <html>Private Title</html>")
        XCTAssertEqual(GranolaController.errorKind(MeetingImportFailure(step: "transcript", underlying: GranolaError.http(500))),
                       "transcript GranolaError.http 500")
        XCTAssertEqual(GranolaController.errorKind(URLError(.notConnectedToInternet)), "NSURLErrorDomain -1009")
    }
}
