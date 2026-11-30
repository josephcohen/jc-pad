import Foundation
import Observation
import OSLog

/// "Ask or tell Claude" on the note panel's Claude tab (Mac): one question at a time about the
/// open note, the answer streaming into one block. A follow-up continues the same exchange (the
/// earlier question/answer pairs go as history, `ChatEngine.history` caps). Each note's exchange
/// is kept as it is produced (2026-11-16: "if the app stalls or quits, i have to rewrite the claude
/// analysis") in a `ConversationStore` record (`store`, `recordScope`): the question when it is
/// sent, what has arrived at most every `checkpointInterval` while it streams (marked
/// interrupted), the finished turns when the answer ends. Opening the note again, after another
/// note or a relaunch, brings back its last block; a run that never finished comes back as its
/// question and the words that had arrived, marked as stopped, with Try Again. The project box
/// uses the same class for a project folder. A margin note can seed it: its comment becomes the
/// block (and Claude's first turn), its paragraph goes into the context. Thinking model, persona
/// voice. Owned by `LibraryAIController`, which stops the answer on a library change or lock.
/// Logs counts and durations only (category `reading`).
@MainActor
@Observable
final class ReadingExchange {
    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "reading")

    /// What a margin note seeded: its paragraph as it read then, and Claude's comment.
    struct Seed: Equatable {
        var passage: String
        var comment: String
    }

    /// The note the exchange is about.
    private(set) var path: String?
    /// Finished turns of this note's session, oldest first (a seed's comment first, then pairs).
    private(set) var turns: [ChatMessage] = []
    /// The block: the question asked (nil for a seed), and its finished answer (or the seed's comment).
    private(set) var question: String?
    private(set) var answer: String?
    /// Claude's answer so far, while it streams.
    private(set) var streamingText = ""
    private(set) var isAnswering = false
    /// Why the last answer failed (a fixed message, never provider text).
    private(set) var error: String?
    /// The last question could not be sent for want of a Claude key.
    private(set) var needsKey = false
    /// Over a seed's block: “Claude's margin note on “first words…””.
    private(set) var caption: String?
    private(set) var seed: Seed?
    /// The block's answer stopped before it finished (the app quit or crashed while it streamed):
    /// the words that had arrived, shown under the question with `interruptedMessage`, never as an
    /// answer (no Add to Note).
    private(set) var interruptedText: String?

    static let interruptedMessage = "Claude's answer stopped before it finished."
    /// How often an answer streaming in is written to its record (and once at its first words).
    static let checkpointInterval: Duration = .seconds(1)

    /// Where each note's exchange is kept (`Intelligence/<key>/conversations`); nil: memory only.
    @ObservationIgnored var store: () -> ConversationStore? = { nil }
    /// The record a path's exchange is kept in: a note's answers (the project box: a project's).
    @ObservationIgnored var recordScope: (String) -> ConversationScope = { .noteAnswers(path: $0) }
    /// The finished turns as the record holds them: a question in flight is written after them,
    /// so an Ask Again that never finishes leaves the answer it was replacing on disk.
    @ObservationIgnored private var savedTurns: [ChatMessage] = []
    /// The store of the answer in flight (taken when it was asked: a library change meanwhile
    /// never writes it into the new library's folder), and when it was last written.
    @ObservationIgnored private var runStore: ConversationStore?
    @ObservationIgnored private var lastCheckpoint: ContinuousClock.Instant?

    /// The thinking model's stream (nil without a key); read only when a question is sent.
    @ObservationIgnored var streamProvider: () -> ChatEngine.Stream? = { nil }
    @ObservationIgnored var persona: () -> AIPersona = { .default }
    /// What Claude sees besides the exchange: the note (`AppModel`), with the seed when there is one.
    @ObservationIgnored var context: (_ path: String, _ seed: Seed?) -> ChatContext = { _, _ in
        .note(NoteContext(title: "", text: ""))
    }
    /// Whether an answer may be asked for now (unlocked, with a library).
    @ObservationIgnored var allowed: () -> Bool = { true }
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    static let captionWords = 6

    /// The note at `path` opened: another note's exchange is put away and this one's saved
    /// exchange, if any, comes back.
    func noteOpened(path: String) {
        guard path != self.path else { return }
        reset()
        self.path = path
        restore(path)
    }

    /// A page showing `path`'s answers appeared (the project box): its saved exchange comes back,
    /// unless an answer is on its way (for this page or another, which goes on).
    func show(path: String) {
        guard path != self.path, !isAnswering else { return }
        noteOpened(path: path)
    }

    /// A note was moved or renamed (its first titled save): its record follows it, and so does
    /// the exchange when it is this note's.
    func noteMoved(from old: String, to new: String) {
        do { try store()?.moveRecord(recordScope(old), to: recordScope(new)) } catch {
            Self.log.error("Claude answers not moved: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
        }
        if path == old { path = new }
    }

    /// The saved exchange of `path`: its finished turns, and the block as it was left (the last
    /// question and answer, or a question whose answer never finished).
    private func restore(_ path: String) {
        guard let record = store()?.record(recordScope(path)) else { return }
        let finished = record.messages.filter { $0.interrupted != true }
        let pending = record.messages.filter { $0.interrupted == true }
        turns = finished
        savedTurns = finished
        if let asked = pending.last(where: { $0.role == .user }) {
            question = asked.text
            interruptedText = pending.last(where: { $0.role == .assistant })?.text
            error = Self.interruptedMessage
        } else if let last = finished.last, last.role == .assistant {
            answer = last.text
            let before = finished.dropLast().last
            question = before?.role == .user ? before?.text : nil
        }
    }

    /// Forgets everything (no note, another note, another library).
    func reset() {
        cancel()
        path = nil
        turns = []
        question = nil
        answer = nil
        error = nil
        needsKey = false
        caption = nil
        seed = nil
        interruptedText = nil
        savedTurns = []
    }

    /// A margin note was clicked: the block shows Claude's comment, which opens the next turn; the
    /// note's earlier answers stay as history (and in its record) before it.
    func start(path: String, seed: Seed) {
        reset()
        self.path = path
        self.seed = seed
        let comment = seed.comment.trimmingCharacters(in: .whitespacesAndNewlines)
        savedTurns = store()?.record(recordScope(path))?.messages.filter { $0.interrupted != true } ?? []
        turns = savedTurns + [ChatMessage(role: .assistant, text: comment)]
        answer = comment
        caption = "Claude's margin note on “\(Self.firstWords(seed.passage))”"
    }

    /// Sends `text` about the note at `path`: the block shows it and the answer streams in. A
    /// question while one is being answered, or without a key, sends nothing.
    func ask(_ text: String, path: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isAnswering, allowed() else { return }
        noteOpened(path: path)
        caption = nil
        question = text
        answer = nil
        error = nil
        interruptedText = nil
        guard let transport = streamProvider() else {
            needsKey = true
            error = LibraryAIError.noKey.message(for: .anthropic)
            Announcer.shared.announce(error ?? "")
            return
        }
        needsKey = false
        let asked = turns + [ChatMessage(role: .user, text: text)]
        let context = context(path, seed)
        let persona = persona()
        streamingText = ""
        isAnswering = true
        generation += 1
        let token = generation
        let started = ContinuousClock.now
        // The question is kept at once, so a quit before the first words still leaves it.
        runStore = store()
        lastCheckpoint = nil
        writePending(question: text, partial: nil)
        task = Task { [weak self] in
            // The pieces reach `streamingText` in batches (`StreamPacer`): the block re-renders
            // (and parses its Markdown) about 14 times a second, not once per piece.
            let pacer = StreamPacer { [weak self] batch in
                guard let self, self.isCurrent(token) else { return }
                self.streamingText += batch
                self.checkpoint(question: text)
            }
            do {
                for try await piece in ChatEngine(stream: transport).reply(messages: asked, context: context, persona: persona) {
                    guard let self, self.isCurrent(token) else { return }
                    pacer.add(piece)
                }
                pacer.flush()
                guard let self, self.isCurrent(token), !Task.isCancelled else { return }
                let reply = self.streamingText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !reply.isEmpty else { throw LibraryAIError.invalidResponse }
                self.turns = asked + [ChatMessage(role: .assistant, text: reply)]
                self.answer = reply
                self.streamingText = ""
                self.isAnswering = false
                self.writeFinished()
                Announcer.shared.announce("Claude answered")
                let ms = Int((ContinuousClock.now - started) / .milliseconds(1))
                Self.log.notice("Claude answer: \(asked.count, privacy: .public) turns sent, \(reply.count, privacy: .public) characters, \(ms, privacy: .public) ms.")
            } catch {
                guard let self, self.isCurrent(token), !(error is CancellationError) else { return }
                // The record keeps the question and the last words written: shown as stopped later.
                self.runStore = nil
                self.streamingText = ""
                self.isAnswering = false
                let problem = error as? LibraryAIError
                self.error = problem?.localizedDescription ?? "Claude could not be reached. Check your connection and try again."
                Announcer.shared.announce(self.error ?? "")
                Self.log.error("Claude answer stopped: \(problem?.code ?? "connection", privacy: .public).")
            }
        }
    }

    /// The block's question again: its answer leaves the history and a new one streams in.
    func askAgain() {
        guard let path, let question, !isAnswering else { return }
        if let answer, turns.count >= 2, turns[turns.count - 1].text == answer, turns[turns.count - 2].text == question {
            turns.removeLast(2)
        }
        ask(question, path: path)
    }

    /// Stops the answer in progress; what had arrived is dropped (the question stays in the block),
    /// and the record goes back to the finished turns.
    func cancel() {
        generation += 1
        task?.cancel()
        task = nil
        if isAnswering, let store = runStore, let path { write(savedTurns, to: store, path: path) }
        runStore = nil
        isAnswering = false
        streamingText = ""
    }

    // MARK: The record

    /// At most the turns `ChatEngine.history` could ever send, so a record never grows past them.
    private static func kept(_ turns: [ChatMessage]) -> [ChatMessage] { Array(turns.suffix(ChatEngine.maxMessages)) }

    /// The answer streaming in: written at its first words, then at most every `checkpointInterval`.
    private func checkpoint(question: String) {
        let now = ContinuousClock.now
        if let last = lastCheckpoint, now - last < Self.checkpointInterval { return }
        lastCheckpoint = now
        writePending(question: question, partial: streamingText)
    }

    /// The finished turns, then the question in flight and what has arrived, both marked interrupted.
    private func writePending(question: String, partial: String?) {
        guard let store = runStore, let path else { return }
        var messages = Self.kept(savedTurns) + [ChatMessage(role: .user, text: question, interrupted: true)]
        if let partial, !partial.isEmpty { messages.append(ChatMessage(role: .assistant, text: partial, interrupted: true)) }
        write(messages, to: store, path: path)
    }

    /// The answer finished: the record is the turns, the question and its answer last.
    private func writeFinished() {
        defer { runStore = nil }
        guard let store = runStore, let path else { return }
        savedTurns = Self.kept(turns)
        write(savedTurns, to: store, path: path)
    }

    private func write(_ messages: [ChatMessage], to store: ConversationStore, path: String) {
        do { try store.saveRecord(recordScope(path), messages: messages) } catch {
            Self.log.error("Claude answers not saved: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
        }
    }

    /// Waits for the answer in progress (tests).
    func finish() async { await task?.value }

    private func isCurrent(_ token: Int) -> Bool { generation == token && allowed() }

    /// The first `captionWords` words of a paragraph, "…" when there were more.
    static func firstWords(_ text: String) -> String {
        let words = text.split(whereSeparator: \.isWhitespace)
        let head = words.prefix(captionWords).joined(separator: " ")
        return words.count > captionWords ? head + "…" : head
    }

    /// The answer as inserted at `location` of `text`: a blank line before and after it where
    /// the text around does not already give one (none before at the very start; one newline
    /// at the very end), and where the caret goes after it (UTF-16 offset of the answer's end).
    static func insertion(_ answer: String, in text: NSString, at location: Int) -> (text: String, caret: Int) {
        let body = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        let newline = unichar(10)
        func isNewline(_ index: Int) -> Bool { index >= 0 && index < text.length && text.character(at: index) == newline }
        let before = location <= 0 ? "" : isNewline(location - 1) ? (isNewline(location - 2) ? "" : "\n") : "\n\n"
        let after = location >= text.length ? "\n" : isNewline(location) ? (isNewline(location + 1) ? "" : "\n") : "\n\n"
        return (before + body + after, ((before + body) as NSString).length)
    }
}
