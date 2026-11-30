import XCTest

/// Conversations on disk: one JSON file each in the given directory, nothing anywhere else.
final class ConversationStoreTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ConversationStoreTests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func conversation(_ title: String, updated: TimeInterval) -> Conversation {
        Conversation(scope: .library, title: title,
                     messages: [ChatMessage(role: .user, text: "Synthetic question about \(title)", date: Date(timeIntervalSince1970: updated))],
                     created: Date(timeIntervalSince1970: 1_000), updated: Date(timeIntervalSince1970: updated),
                     model: "test-model", personaHash: "0123456789abcdef")
    }

    func testRoundTripCreatesTheDirectory() throws {
        let directory = root.appendingPathComponent("Intelligence/key/conversations")
        let store = ConversationStore(directory: directory)
        XCTAssertTrue(store.list().isEmpty, "A missing directory lists nothing")
        var saved = conversation("First", updated: 2_000)
        saved.messages.append(ChatMessage(role: .assistant, text: "Synthetic «reply»", date: Date(timeIntervalSince1970: 2_001.5)))
        try store.save(saved)
        XCTAssertEqual(store.load(saved.id), saved)
        XCTAssertEqual(store.list(), [saved])
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(files, [saved.id + ".json"])
        let everything = try FileManager.default.subpathsOfDirectory(atPath: root.path).sorted()
        XCTAssertEqual(everything, ["Intelligence", "Intelligence/key", "Intelligence/key/conversations",
                                    "Intelligence/key/conversations/\(saved.id).json"], "Never writes anywhere else")

        saved.title = "Renamed"
        try store.save(saved)
        XCTAssertEqual(store.load(saved.id)?.title, "Renamed", "Saving again replaces the file")
        XCTAssertEqual(store.list().count, 1)
    }

    func testListIsNewestUpdatedFirst() throws {
        let store = ConversationStore(directory: root)
        let old = conversation("Old", updated: 1_000)
        let newest = conversation("Newest", updated: 3_000)
        let middle = conversation("Middle", updated: 2_000)
        for item in [old, newest, middle] { try store.save(item) }
        XCTAssertEqual(store.list().map(\.title), ["Newest", "Middle", "Old"])
    }

    func testTwoDirectoriesAreIsolated() throws {
        let first = ConversationStore(directory: root.appendingPathComponent("a/conversations"))
        let second = ConversationStore(directory: root.appendingPathComponent("b/conversations"))
        let item = conversation("Only in A", updated: 1_000)
        try first.save(item)
        XCTAssertEqual(first.list().map(\.id), [item.id])
        XCTAssertTrue(second.list().isEmpty)
        XCTAssertNil(second.load(item.id))
        try second.delete(item.id)
        XCTAssertNotNil(first.load(item.id), "Deleting in one directory leaves the other alone")
    }

    func testUnreadableFilesAreSkipped() throws {
        let store = ConversationStore(directory: root)
        let good = conversation("Readable", updated: 1_000)
        try store.save(good)
        try Data("not json".utf8).write(to: root.appendingPathComponent(UUID().uuidString + ".json"))
        try Data("{}".utf8).write(to: root.appendingPathComponent(UUID().uuidString + ".json"))
        try Data("notes".utf8).write(to: root.appendingPathComponent("readme.txt"))
        // A conversation whose file name does not match its id.
        let copied = try Data(contentsOf: root.appendingPathComponent(good.id + ".json"))
        try copied.write(to: root.appendingPathComponent(UUID().uuidString + ".json"))
        XCTAssertEqual(store.list(), [good])
    }

    func testConversationsAboutANoteFromBeforeAreSkipped() throws {
        let store = ConversationStore(directory: root)
        let library = conversation("Library", updated: 1_000)
        try store.save(library)
        // The shape the note panel's Chat tab saved until 2026-10-15.
        let id = UUID().uuidString
        let note = String(decoding: try JSONEncoder().encode(library), as: UTF8.self)
            .replacingOccurrences(of: library.id, with: id)
            .replacingOccurrences(of: #"{"kind":"library"}"#, with: #"{"kind":"note","path":"garden.md","paragraphID":"p1"}"#)
        XCTAssertTrue(note.contains(#""kind":"note""#))
        try Data(note.utf8).write(to: root.appendingPathComponent(id + ".json"))
        XCTAssertNil(store.load(id))
        XCTAssertEqual(store.list(), [library])
    }

    func testDelete() throws {
        let store = ConversationStore(directory: root)
        let keep = conversation("Keep", updated: 1_000)
        let drop = conversation("Drop", updated: 2_000)
        try store.save(keep)
        try store.save(drop)
        try store.delete(drop.id)
        XCTAssertNil(store.load(drop.id))
        XCTAssertEqual(store.list(), [keep])
        XCTAssertNoThrow(try store.delete(drop.id), "Deleting a missing conversation is a no-op")
    }

    func testIDsThatAreNotUUIDsNeverNameAFile() throws {
        let store = ConversationStore(directory: root.appendingPathComponent("conversations"))
        var item = conversation("Escape", updated: 1_000)
        item.id = "../escape"
        XCTAssertThrowsError(try store.save(item))
        XCTAssertNil(store.load("../escape"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("escape.json").path))
    }
}

/// The stored shape of a conversation's scope, byte for byte.
final class ConversationScopeTests: XCTestCase {
    private func json(_ scope: ConversationScope) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(scope), as: UTF8.self)
    }

    func testJSONIsStable() throws {
        XCTAssertEqual(try json(.library), #"{"kind":"library"}"#)
    }

    func testDecodesTheStoredShape() throws {
        let decode = { (text: String) in try JSONDecoder().decode(ConversationScope.self, from: Data(text.utf8)) }
        XCTAssertEqual(try decode(#"{"kind":"library"}"#), .library)
        XCTAssertThrowsError(try decode(#"{"kind":"note","path":"a/b.md","paragraphID":"p"}"#), "Note conversations are gone")
        XCTAssertThrowsError(try decode(#"{"kind":"folder"}"#))
    }
}
