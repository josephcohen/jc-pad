import XCTest

/// Conversations with a fake stream and a temp directory: sending, streaming, saving, titles,
/// errors, cancelling, the request-only lead turn, reuse within the hour and the list per library.
/// No network and no Keychain.
@MainActor
final class ConversationsControllerTests: XCTestCase {
    private var directory: URL!
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)
    private var allowed = true
    /// What each request was sent, and the stream the test drives.
    private var sent: [(system: String, messages: [ChatMessage])] = []
    private var continuation: AsyncThrowingStream<String, Error>.Continuation?

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ec-conversations-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func controller() -> ConversationsController {
        let chats = ConversationsController(now: { [unowned self] in self.clock })
        chats.configure(stream: { [unowned self] in { system, messages in
            self.sent.append((system, messages))
            return AsyncThrowingStream { self.continuation = $0 }
        } }, persona: { .default }, model: { "test-thinking" }, allowed: { [unowned self] in self.allowed })
        chats.context = { _, _ in .library(LibraryContext(insights: "Synthetic insights text.", sources: [])) }
        chats.load(directory: directory)
        return chats
    }

    private func eventually(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    private var store: ConversationStore { ConversationStore(directory: directory) }

    func testSendStreamsThenSavesTheReplyAndTheTitle() async throws {
        let chats = controller()
        let started = chats.startConversation(seed: ConversationSeed())
        XCTAssertTrue(chats.conversations.isEmpty, "A new conversation is saved once it has a message")
        XCTAssertEqual(started.title, Conversation.untitled)

        chats.send("  Where should we start with this?  ")
        XCTAssertTrue(chats.isChatting)
        XCTAssertEqual(chats.activeConversation?.messages.map(\.text), ["Where should we start with this?"])
        XCTAssertEqual(chats.activeConversation?.title, "Where should we start with this?")
        XCTAssertEqual(store.load(started.id)?.messages.count, 1, "The writer's message is saved before the reply")

        try await eventually { continuation != nil }
        continuation?.yield("Start with")
        try await eventually { chats.streamingText == "Start with" }
        continuation?.yield(" the river.")
        try await eventually { chats.streamingText == "Start with the river." }
        clock += 5
        continuation?.finish()
        await chats.finishChat()

        XCTAssertFalse(chats.isChatting)
        XCTAssertEqual(chats.streamingText, "")
        XCTAssertNil(chats.chatError)
        let answered = try XCTUnwrap(chats.activeConversation)
        XCTAssertEqual(answered.messages.map(\.role), [.user, .assistant])
        XCTAssertEqual(answered.messages.last?.text, "Start with the river.")
        XCTAssertEqual(answered.updated, clock)
        XCTAssertEqual(answered.model, "test-thinking")
        XCTAssertEqual(store.load(started.id), answered, "The reply is saved")
        XCTAssertEqual(chats.conversations.map(\.id), [started.id])
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent[0].messages.map(\.text), ["Where should we start with this?"])
        XCTAssertTrue(sent[0].system.contains("<insights>\nSynthetic insights text.\n</insights>"), "The context is in the system prompt")

        chats.deleteConversation(answered)
        XCTAssertNil(chats.activeConversation)
        XCTAssertTrue(chats.conversations.isEmpty)
        XCTAssertNil(store.load(started.id), "Deleting removes the file")
    }

    func testAnErrorKeepsTheWritersMessage() async throws {
        let chats = controller()
        let started = chats.startConversation(seed: ConversationSeed())
        chats.send("What changed this month?")
        try await eventually { continuation != nil }
        continuation?.yield("Half a reply")
        continuation?.finish(throwing: LibraryAIError.stream("overloaded_error"))
        await chats.finishChat()
        XCTAssertFalse(chats.isChatting)
        XCTAssertEqual(chats.streamingText, "")
        XCTAssertEqual(chats.chatError, LibraryAIError.stream("overloaded_error").localizedDescription)
        XCTAssertEqual(chats.activeConversation?.messages.map(\.role), [.user])
        XCTAssertEqual(store.load(started.id)?.messages.map(\.text), ["What changed this month?"])

        // No key: nothing is sent and the message stays in the composer's hands.
        chats.streamProvider = { nil }
        chats.send("Again?")
        XCTAssertEqual(chats.chatError, LibraryAIError.noKey.localizedDescription)
        XCTAssertEqual(chats.activeConversation?.messages.count, 1)
    }

    func testCancelDropsThePartialReply() async throws {
        let chats = controller()
        chats.startConversation(seed: ConversationSeed())
        chats.send("Tell me everything.")
        try await eventually { continuation != nil }
        continuation?.yield("Partial")
        try await eventually { chats.streamingText == "Partial" }
        chats.cancelChat()
        XCTAssertFalse(chats.isChatting)
        XCTAssertEqual(chats.streamingText, "")
        continuation?.yield(" late")
        continuation?.finish()
        await chats.finishChat()
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(chats.activeConversation?.messages.map(\.role), [.user], "A stopped reply is not saved")
        XCTAssertEqual(chats.streamingText, "")
        XCTAssertNil(chats.chatError)
    }

    func testSeededConversationLeadsTheRequestWithTheWritersTurn() async throws {
        let chats = controller()
        let seeded = chats.startConversation(seed: ConversationSeed(opening: "You keep returning to the river."))
        XCTAssertEqual(store.load(seeded.id)?.messages.map(\.role), [.assistant], "A seeded conversation is saved at once")
        chats.send("Why now?")
        try await eventually { continuation != nil }
        continuation?.yield("Because.")
        continuation?.finish()
        await chats.finishChat()
        XCTAssertEqual(sent.last?.messages.map(\.role), [.user, .assistant, .user])
        XCTAssertEqual(sent.last?.messages.map(\.text), [ChatEngine.openingLead, "You keep returning to the river.", "Why now?"])
        XCTAssertEqual(chats.activeConversation?.messages.map(\.text), ["You keep returning to the river.", "Why now?", "Because."],
                       "The lead turn is sent, never stored")
        XCTAssertEqual(chats.activeConversation?.title, "You keep returning to the river.", "A seeded title stays")
    }

    func testASeedContinuesTheRecentConversation() async throws {
        let chats = controller()
        let seed = ConversationSeed(opening: "A comment.")
        let first = chats.open(seed: seed)
        clock += 30 * 60
        XCTAssertEqual(chats.open(seed: seed).id, first.id, "Under an hour: the same conversation")
        XCTAssertEqual(chats.conversations.count, 1)
        let other = chats.open(seed: ConversationSeed(opening: "Another comment."))
        XCTAssertNotEqual(other.id, first.id, "A new opening starts its own conversation")
        XCTAssertEqual(chats.open(seed: ConversationSeed()).id, other.id, "A plain seed continues the latest recent conversation")

        clock += 61 * 60
        let plain = chats.open(seed: ConversationSeed())
        XCTAssertNotEqual(plain.id, other.id, "Over an hour: a new conversation")
        XCTAssertEqual(chats.open(seed: ConversationSeed()).id, plain.id, "The empty one shown is reused")
        chats.send("Hello?")
        try await eventually { continuation != nil }
        continuation?.finish(throwing: LibraryAIError.http(500))
        await chats.finishChat()
        chats.select(first)
        clock += 59 * 60
        XCTAssertEqual(chats.open(seed: ConversationSeed()).id, plain.id, "Its last message is under an hour old")
        clock += 2 * 60
        XCTAssertNotEqual(chats.open(seed: ConversationSeed()).id, plain.id, "Over an hour: a new conversation")
        XCTAssertNotEqual(chats.open(seed: seed).id, first.id)
        XCTAssertEqual(chats.conversations.count, 4, "One list for the library; the empty one is not saved")
    }

    func testTheListFollowsTheLibraryAndALockStopsTheReply() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-conversations-library-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("first"), second = root.appendingPathComponent("second")
        for library in [first, second] {
            try FileManager.default.createDirectory(at: library.appendingPathComponent("support"), withIntermediateDirectories: true)
            try Data(#"{"enabled":true}"#.utf8).write(to: library.appendingPathComponent("support/settings.json"))
        }
        let suite = "ec-conversations-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ai = LibraryAIController(requestProvider: { nil }, location: { $0.appendingPathComponent("support/index.json") }, defaults: defaults)
        defer { ai.cancel() }
        let saved = Conversation(scope: .library, title: "Saved", messages: [ChatMessage(role: .user, text: "Hi")], model: "m", personaHash: "h")
        try ConversationStore(directory: first.appendingPathComponent("support/conversations")).save(saved)

        ai.update(sheets: [], library: first, unlocked: true)
        XCTAssertEqual(ai.conversationsDirectory?.lastPathComponent, "conversations")
        XCTAssertEqual(ai.conversations.conversations.map(\.id), [saved.id])
        ai.update(sheets: [], library: second, unlocked: true)
        XCTAssertTrue(ai.conversations.conversations.isEmpty, "Another library has its own conversations")
        ai.update(sheets: [], library: first, unlocked: true)
        XCTAssertEqual(ai.conversations.conversations.map(\.id), [saved.id])

        ai.conversations.streamProvider = { [unowned self] in { _, _ in AsyncThrowingStream { self.continuation = $0 } } }
        ai.conversations.select(saved)
        ai.conversations.send("Still there?")
        XCTAssertTrue(ai.conversations.isChatting)
        try await eventually { continuation != nil }
        ai.update(sheets: [], library: first, unlocked: false)
        XCTAssertFalse(ai.conversations.isChatting, "Locking stops the reply")
        continuation?.yield("Too late.")
        continuation?.finish()
        await ai.conversations.finishChat()
        XCTAssertEqual(ai.conversations.activeConversation?.messages.map(\.text), ["Hi", "Still there?"])
        XCTAssertTrue(ai.conversations.conversations.first?.messages.allSatisfy { $0.text != "Too late." } ?? false)
    }
}
