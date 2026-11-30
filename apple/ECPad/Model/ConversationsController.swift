import Foundation
import Observation
import OSLog

/// Conversations with Claude about the library (Mac, the Insights page): the list, the one shown,
/// and its streamed reply. One `ConversationStore` per library (`Intelligence/<key>/conversations/`),
/// reloaded on a library change. Replies stream on the thinking model through `ChatEngine`; the
/// context (the library's Insights and passages) comes from `context`, built by `AppModel`.
/// Owned by `LibraryAIController`, which cancels the reply on a library change, lock or Library
/// AI turned off. One reply streams at a time. Logs counts, codes and durations only.
@MainActor
@Observable
final class ConversationsController {
    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "ai-chat")
    /// A seed continues the latest conversation when that conversation's last
    /// message is newer than this; otherwise a new one starts.
    static let reuseWindow: TimeInterval = 60 * 60

    /// Every saved conversation of this library, most recently updated first.
    private(set) var conversations: [Conversation] = []
    /// The conversation shown; a new one stays unsaved until it has a message.
    private(set) var activeConversation: Conversation?
    /// Claude's reply so far, while it streams.
    private(set) var streamingText = ""
    private(set) var isChatting = false
    /// Why the last reply failed (a fixed message, never provider text); nil after a success.
    private(set) var chatError: String?

    /// The streaming transport (the thinking model's `AIClient.stream`; a fake in tests); nil without a key.
    @ObservationIgnored var streamProvider: () -> ChatEngine.Stream? = { nil }
    /// What Claude sees besides the conversation, built for its latest message. The closure
    /// says whether the reply is still wanted (it may make requests of its own).
    @ObservationIgnored var context: @MainActor (Conversation, @escaping () -> Bool) async throws -> ChatContext = { _, _ in
        .library(LibraryContext(insights: "", sources: []))
    }
    @ObservationIgnored private var persona: () -> AIPersona = { .default }
    @ObservationIgnored private var model: () -> String = { AIModels.standard.thinking }
    @ObservationIgnored private var allowed: () -> Bool = { false }
    @ObservationIgnored private var store: ConversationStore?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var chatting: Task<Void, Never>?
    @ObservationIgnored private let now: () -> Date

    init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    /// The transport, the persona, the thinking model's name and whether a reply may be asked
    /// for now (Library AI on and unlocked, with a library).
    func configure(stream: @escaping () -> ChatEngine.Stream?, persona: @escaping () -> AIPersona,
                   model: @escaping () -> String, allowed: @escaping () -> Bool) {
        streamProvider = stream
        self.persona = persona
        self.model = model
        self.allowed = allowed
    }

    /// A new library (`Intelligence/<key>/conversations`, or nil): stops the reply, lists its conversations.
    func load(directory: URL?) {
        cancelChat()
        store = directory.map(ConversationStore.init)
        // The Claude pane's records share the folder; only the library's conversations are listed.
        conversations = store?.list().filter { $0.scope == .library } ?? []
        activeConversation = nil
        chatError = nil
    }

    /// A new conversation from `seed`, shown; saved once it has a message (a seed's opening is one).
    @discardableResult
    func startConversation(seed: ConversationSeed) -> Conversation {
        cancelChat()
        let conversation = Conversation.seeded(seed, model: model(), personaHash: persona().hash, now: now())
        activeConversation = conversation
        chatError = nil
        if !conversation.messages.isEmpty { publish(conversation) }
        return conversation
    }

    /// The conversation a seed opens: the latest when its last message is under `reuseWindow`
    /// old (and, for a seed with an opening, it began with that opening), else a new one.
    @discardableResult
    func open(seed: ConversationSeed) -> Conversation {
        if let recent = reusable(for: seed) {
            select(recent)
            return recent
        }
        return startConversation(seed: seed)
    }

    private func reusable(for seed: ConversationSeed) -> Conversation? {
        let opening = seed.opening?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let active = activeConversation, active.messages.isEmpty, opening.isEmpty { return active }
        guard let recent = conversations.first,
              now().timeIntervalSince(recent.messages.last?.date ?? recent.updated) < Self.reuseWindow else { return nil }
        guard opening.isEmpty || (recent.messages.first?.role == .assistant && recent.messages.first?.text == opening) else { return nil }
        return recent
    }

    /// Shows `conversation`; another conversation's reply in progress stops.
    func select(_ conversation: Conversation) {
        if activeConversation?.id != conversation.id { cancelChat() }
        activeConversation = conversations.first { $0.id == conversation.id } ?? conversation
        chatError = nil
    }

    /// The writer's message: added to the shown conversation and saved, then Claude's reply
    /// streams into `streamingText` and is saved as the next message. A conversation still
    /// called "New conversation" is titled from the writer's first message. On a failure the
    /// writer's message stays and `chatError` says what happened.
    func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isChatting, var conversation = activeConversation, allowed() else { return }
        guard let transport = streamProvider() else {
            chatError = LibraryAIError.noKey.localizedDescription
            return
        }
        let sent = now()
        conversation.messages.append(ChatMessage(role: .user, text: text, date: sent))
        conversation.updated = sent
        conversation.model = model()
        if conversation.title == Conversation.untitled, let title = ChatEngine.titleSuggestion(for: conversation) {
            conversation.title = title
        }
        publish(conversation)
        chatError = nil
        streamingText = ""
        isChatting = true
        generation += 1
        let token = generation
        let asked = conversation
        let persona = persona()
        let engine = ChatEngine(stream: transport)
        let started = ContinuousClock.now
        chatting = Task { [weak self] in
            do {
                guard let self else { return }
                let context = try await self.context(asked, { [weak self] in self?.isCurrent(token) == true })
                guard self.isCurrent(token), !Task.isCancelled else { return }
                for try await piece in engine.reply(to: asked, context: context, persona: persona) {
                    guard self.isCurrent(token) else { return }
                    self.streamingText += piece
                }
                guard self.isCurrent(token), !Task.isCancelled else { return }
                let reply = self.streamingText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !reply.isEmpty else { throw LibraryAIError.invalidResponse }
                var answered = asked
                let date = self.now()
                answered.messages.append(ChatMessage(role: .assistant, text: reply, date: date))
                answered.updated = date
                self.publish(answered)
                self.streamingText = ""
                self.isChatting = false
                let ms = Int((ContinuousClock.now - started) / .milliseconds(1))
                Self.log.notice("Chat reply: \(answered.messages.count, privacy: .public) messages, \(reply.count, privacy: .public) characters, \(ms, privacy: .public) ms.")
            } catch {
                guard let self, self.isCurrent(token), !(error is CancellationError) else { return }
                self.streamingText = ""
                self.isChatting = false
                let problem = error as? LibraryAIError
                self.chatError = problem?.localizedDescription ?? "Claude could not be reached. Check your connection and try again."
                Self.log.error("Chat reply stopped: \(problem?.code ?? "connection", privacy: .public).")
            }
        }
    }

    /// Stops the reply in progress; what had arrived is dropped (the writer's message stays).
    func cancelChat() {
        generation += 1
        chatting?.cancel()
        chatting = nil
        isChatting = false
        streamingText = ""
    }

    /// Removes a conversation for good (its file too).
    func deleteConversation(_ conversation: Conversation) {
        if activeConversation?.id == conversation.id {
            cancelChat()
            activeConversation = nil
        }
        conversations.removeAll { $0.id == conversation.id }
        do { try store?.delete(conversation.id) } catch {
            Self.log.error("Conversation not deleted: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
        }
    }

    /// Waits for the reply in progress (tests).
    func finishChat() async { await chatting?.value }

    private func isCurrent(_ token: Int) -> Bool { generation == token && allowed() }

    /// Shows and saves `conversation` as the most recently updated.
    private func publish(_ conversation: Conversation) {
        if activeConversation == nil || activeConversation?.id == conversation.id { activeConversation = conversation }
        conversations.removeAll { $0.id == conversation.id }
        conversations.insert(conversation, at: 0)
        do { try store?.save(conversation) } catch {
            chatError = "This conversation could not be saved."
            Self.log.error("Conversation not saved: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
        }
    }
}
