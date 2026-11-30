import XCTest

final class NoteConnectionsTests: XCTestCase {
    func testConnectionsPersistAndFollowPathsWithoutCopyingHistory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("connections.json")
        let connections = try NoteConnections(url: url)
        let first = try connections.connect(path: "Work/note.md", folderID: "one")
        try connections.connect(path: "other.md", folderID: "one")
        try connections.disconnect(path: "Work/note.md")
        XCTAssertEqual(connections.record(for: "Work/note.md")?.folderID, "")
        let again = try connections.connect(path: "Work/note.md", folderID: "two")
        XCTAssertEqual(first.id, again.id)
        XCTAssertNotEqual(first.revision, again.revision)
        try connections.remap(from: "Work", to: "Personal", descendants: true)
        let loaded = try NoteConnections(url: url)
        XCTAssertNil(loaded.record(for: "Work/note.md"))
        XCTAssertEqual(loaded.record(for: "Personal/note.md")?.id, first.id)
        XCTAssertEqual(loaded.active.count, 2)
        XCTAssertNil(loaded.record(for: "Personal/note-copy.md"))
        try loaded.suspend(path: "Personal", descendants: true)
        XCTAssertEqual(loaded.active.map(\.path), ["other.md"])
    }

    func testUnknownImportStyleReadsAsTranscriptWithoutLosingConnections() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("connections.json")
        let a = UUID(), b = UUID(), c = UUID()
        let fixture = """
        [{"id":"\(a)","revision":"\(UUID())","path":"journal.md","folderID":"j","usesTherapyLedger":false,"importStyle":"Journal entry","hasConnectedFolder":true},
         {"id":"\(b)","revision":"\(UUID())","path":"future.md","folderID":"f","usesTherapyLedger":false,"importStyle":"A style from a newer build"},
         {"id":"\(c)","revision":"\(UUID())","path":"old.md","folderID":"o"}]
        """
        try Data(fixture.utf8).write(to: url)
        let loaded = try NoteConnections(url: url)
        XCTAssertEqual(loaded.records.map(\.id), [a, b, c])
        XCTAssertEqual(loaded.record(for: "journal.md")?.importStyle, .journal)
        XCTAssertNil(loaded.record(for: "future.md")?.importStyle)
        XCTAssertEqual(loaded.record(for: "future.md")?.style, .transcript)
        XCTAssertEqual(loaded.record(for: "future.md")?.folderID, "f")
        XCTAssertEqual(loaded.record(for: "old.md")?.usesTherapyLedger, false)
        XCTAssertEqual(loaded.active.count, 3)
        // Round trip keeps the known style.
        let encoded = try JSONEncoder().encode(loaded.records)
        XCTAssertEqual(try JSONDecoder().decode([NoteConnection].self, from: encoded), loaded.records)
    }

    func testUnchangedFolderAndStyleKeepConnectionRevision() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let connections = try NoteConnections(url: root.appendingPathComponent("connections.json"))
        let connected = try connections.connect(path: "note.md", folderID: "folder")
        XCTAssertEqual(try connections.connect(path: "note.md", folderID: "folder"), connected)
        try connections.setStyle(.summary, path: "note.md")
        let styled = connections.record(for: "note.md")
        try connections.setStyle(.summary, path: "note.md")
        XCTAssertEqual(connections.record(for: "note.md"), styled)
        try connections.setStyle(.transcript, path: "note.md")
        XCTAssertNotEqual(connections.record(for: "note.md")?.revision, styled?.revision)
    }

    func testMoveOntoRetainedDestinationKeepsMovingHistory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let connections = try NoteConnections(url: root.appendingPathComponent("connections.json"))
        let old = try connections.connect(path: "A/note.md", folderID: "old")
        try connections.disconnect(path: "A/note.md")
        let moving = try connections.connect(path: "B/note.md", folderID: "current")
        try connections.remap(from: "B", to: "A", descendants: true)
        XCTAssertEqual(connections.record(for: "A/note.md")?.id, moving.id)
        XCTAssertEqual(connections.active.map(\.id), [moving.id])
        XCTAssertTrue(connections.records.contains { $0.id == old.id }, "Keep archived history metadata")
    }

    func testCorruptConfigNeverBecomesEmptyAndFailedSaveDoesNotPublish() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("connections.json")
        try Data("not json".utf8).write(to: url)
        XCTAssertThrowsError(try NoteConnections(url: url))
        let blocked = root.appendingPathComponent("block")
        try Data().write(to: blocked)
        let connections = try NoteConnections(url: blocked.appendingPathComponent("settings.json"))
        XCTAssertThrowsError(try connections.connect(path: "note.md", folderID: "folder"))
        XCTAssertTrue(connections.active.isEmpty)
    }
}
