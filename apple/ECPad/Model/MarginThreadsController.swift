import Foundation
import Observation
import OSLog

/// Conversations with Claude in the margin of the open note (`MarginThread`): start one on a
/// passage (or reply to one of Claude's margin notes), send a comment, and Claude's short reply
/// streams into the card (thinking model, persona; needs only a Claude key). Each note's threads
/// are saved outside it (`MarginThreadStore`, per library) as soon as the writer sends; a thread
/// begun but never sent is not kept. Resolve hides a thread beside the text (Note Settings ›
/// Comments lists it), Delete removes it. Logs counts and durations only (category `margin-threads`).
@MainActor
@Observable
final class MarginThreadsController {
    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "margin-threads")

    /// The note whose threads these are.
    private(set) var path: String?
    /// Its saved threads, oldest first.
    private(set) var threads: [MarginThread] = []
    /// Begun, nothing sent yet (not saved).
    private(set) var pending: MarginThread?
    /// The card shown expanded (nil: every card collapsed).
    var focusedID: String?
    /// Claude's reply so far, by thread.
    private(set) var streaming: [String: String] = [:]
    /// Threads waiting on Claude.
    private(set) var replying: Set<String> = []
    /// What went wrong on a thread's last reply (a fixed message, never provider text).
    private(set) var errors: [String: String] = [:]
    /// The text being written in each card's field (dictation reads and writes it).
    var fields: [String: String] = [:]
    /// Where the open note's threads sit now (the editor follows edits; `AppModel` sets them).
    var anchors: [String: NSRange] = [:]

    /// The thinking model's stream (nil without a key).
    @ObservationIgnored var streamProvider: () -> ChatEngine.Stream? = { nil }
    @ObservationIgnored var persona: () -> AIPersona = { .default }
    /// What Claude reads beside the passage: the note as it is now and related summaries.
    @ObservationIgnored var context: (String) -> MarginThreadEngine.Context? = { _ in nil }
    /// Threads were added, removed, resolved, or a card changed size (the editor lays them out again).
    @ObservationIgnored var onChange: (() -> Void)?
    /// This library's threads folder (`LibraryAIController.threadsDirectory`), read when a note opens.
    @ObservationIgnored var directoryProvider: () -> URL? = { nil }
    @ObservationIgnored private var directory: URL?
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let now: () -> Date

    init(now: @escaping () -> Date = Date.init) { self.now = now }

    /// Every thread shown beside the text: the open ones and the one begun.
    var visible: [MarginThread] { (threads + [pending].compactMap { $0 }).filter(\.isOpen) }
    var resolved: [MarginThread] { threads.filter { $0.resolved && !$0.detached } }
    var detached: [MarginThread] { threads.filter(\.detached) }

    func thread(_ id: String) -> MarginThread? { pending?.id == id ? pending : threads.first { $0.id == id } }

    /// The note at `path` opened (nil: none) in this library: its saved threads.
    func open(_ path: String?) {
        let directory = directoryProvider()
        guard path != self.path || directory != self.directory else { return }
        self.directory = directory
        cancelAll()
        self.path = path
        threads = path.flatMap { p in directory.map { MarginThreadStore.load(p, in: $0) } } ?? []
        pending = nil
        focusedID = nil
        fields = [:]
        anchors = [:]
        onChange?()
    }

    /// The note moved or was renamed (a folder's notes too with `descendants`): its file follows.
    func remap(from: String, to: String, descendants: Bool) {
        guard let directory else { return }
        try? MarginThreadStore.remap(from: from, to: to, descendants: descendants, in: directory)
        guard let path else { return }
        if path == from { self.path = to } else if descendants, path.hasPrefix(from + "/") { self.path = to + path.dropFirst(from.count) }
    }

    /// Begins a thread beside block `paragraphID` about `quote`, its card open and focused; a
    /// `seedComment` (Claude's margin note) is its first turn. Returns its id.
    @discardableResult
    func start(paragraphID: String, quote: String, seedComment: String? = nil, seedKey: String? = nil) -> String? {
        guard path != nil else { return nil }
        if let seedKey, let existing = threads.first(where: { $0.seed == seedKey && !$0.detached }) {
            if existing.resolved { setResolved(existing.id, false) }
            focusedID = existing.id
            onChange?()
            return existing.id
        }
        let date = now()
        let turns = seedComment.map { [MarginTurn(author: .claude, text: $0, date: date)] } ?? []
        let thread = MarginThread(id: UUID().uuidString, paragraphID: paragraphID, quote: quote, turns: turns,
                                  seed: seedKey, created: date, updated: date)
        pending = thread
        focusedID = thread.id
        onChange?()
        return thread.id
    }

    /// The card lost focus: a thread begun and never sent goes away; every card collapses.
    func collapse() {
        if let pending, !pending.turns.contains(where: { $0.author == .writer }) {
            self.pending = nil
            fields[pending.id] = nil
            anchors[pending.id] = nil
        }
        focusedID = nil
        onChange?()
    }

    /// The card at `id` opens (a collapsed marker was clicked).
    func expand(_ id: String) {
        guard focusedID != id else { return }
        if focusedID != nil { collapse() }
        focusedID = id
        onChange?()
    }

    /// The writer's comment on thread `id`: saved at once, then Claude's reply streams into the card.
    func send(_ id: String, text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !replying.contains(id), var thread = thread(id) else { return }
        thread.turns.append(MarginTurn(author: .writer, text: text, date: now()))
        thread.updated = now()
        if pending?.id == id {
            pending = nil
            threads.append(thread)
        } else if let i = threads.firstIndex(where: { $0.id == id }) {
            threads[i] = thread
        }
        fields[id] = ""
        errors[id] = nil
        save()
        onChange?()
        reply(to: id)
    }

    /// A handwritten margin comment imported from a markup copy. It is a local writer turn:
    /// saving it must not contact an AI service or change the note.
    func addLocalComment(paragraphID: String, quote: String, text: String) {
        guard path != nil else { return }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let date = now()
        threads.append(MarginThread(id: UUID().uuidString, paragraphID: paragraphID, quote: quote,
                                    turns: [MarginTurn(author: .writer, text: text, date: date)],
                                    created: date, updated: date))
        save()
        onChange?()
    }

    /// Asks Claude for the next turn of thread `id` (its last turn is the writer's).
    func reply(to id: String) {
        guard let path, let thread = threads.first(where: { $0.id == id }) else { return }
        guard let stream = streamProvider() else {
            errors[id] = LibraryAIError.noKey.localizedDescription
            return
        }
        guard let context = context(path), let messages = MarginThreadEngine.messages(context: context, thread: thread) else { return }
        let system = MarginThreadEngine.system(persona: persona(), related: context.related)
        replying.insert(id)
        streaming[id] = ""
        let started = ContinuousClock.now
        tasks[id]?.cancel()
        tasks[id] = Task { [weak self] in
            do {
                for try await piece in stream(system, messages) {
                    guard let self, !Task.isCancelled else { return }
                    self.streaming[id, default: ""] += piece
                    self.onChange?()
                }
                guard let self, !Task.isCancelled else { return }
                let reply = (self.streaming[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                self.streaming[id] = nil
                self.replying.remove(id)
                self.tasks[id] = nil
                guard !reply.isEmpty else { throw LibraryAIError.invalidResponse }
                self.append(MarginTurn(author: .claude, text: reply, date: self.now()), to: id, path: path)
                let ms = Int((ContinuousClock.now - started) / .milliseconds(1))
                Self.log.notice("Margin reply: \(reply.count, privacy: .public) characters, \(ms, privacy: .public) ms.")
            } catch {
                guard let self, !(error is CancellationError), !Task.isCancelled else { return }
                self.streaming[id] = nil
                self.replying.remove(id)
                self.tasks[id] = nil
                let problem = error as? LibraryAIError
                self.errors[id] = problem?.localizedDescription ?? "Claude could not be reached. Check your connection and try again."
                self.onChange?()
                Self.log.error("Margin reply stopped: \(problem?.code ?? "connection", privacy: .public).")
            }
        }
    }

    /// Waits for every reply in flight (tests).
    func finish() async { for task in tasks.values { await task.value } }

    /// Resolve (or reopen) thread `id`.
    func setResolved(_ id: String, _ resolved: Bool) {
        guard let i = threads.firstIndex(where: { $0.id == id }) else { return }
        threads[i].resolved = resolved
        if resolved, focusedID == id { focusedID = nil }
        save()
        onChange?()
    }

    /// Deletes thread `id` (its reply in flight stops).
    func delete(_ id: String) {
        tasks[id]?.cancel()
        tasks[id] = nil
        replying.remove(id)
        streaming[id] = nil
        if pending?.id == id { pending = nil }
        threads.removeAll { $0.id == id }
        if focusedID == id { focusedID = nil }
        fields[id] = nil
        anchors[id] = nil
        save()
        onChange?()
    }

    /// The note's text as it is now: each thread follows its block (by the editor's live range when
    /// given, else by id, else by its passage); one whose block is gone is detached, one whose block
    /// is back is attached again. Changes are saved. Returns where the open threads sit.
    @discardableResult
    func anchor(text: String, live: [String: NSRange] = [:]) -> [String: NSRange] {
        guard let path else { return [:] }
        // Most notes have no conversation: no pass over their text (a 650 KB note opens as fast).
        guard !threads.isEmpty || pending != nil else {
            anchors = [:]
            return [:]
        }
        let blocks = MarginParagraphs.blocks(text, path: path)
        var changed = false
        var placed: [String: NSRange] = [:]
        for i in threads.indices {
            let block = MarginThreadAnchors.follow(threads[i], live: live[threads[i].id], in: text, path: path, blocks: blocks)
            if let block {
                if threads[i].paragraphID != block.id { threads[i].paragraphID = block.id; changed = true }
                if threads[i].detached { threads[i].detached = false; changed = true }
                if !threads[i].resolved { placed[threads[i].id] = block.range }
            } else if !threads[i].detached {
                threads[i].detached = true
                changed = true
            }
        }
        if let pending, let block = MarginThreadAnchors.follow(pending, live: live[pending.id], in: text, path: path, blocks: blocks) {
            self.pending?.paragraphID = block.id
            placed[pending.id] = block.range
        } else if pending != nil {
            self.pending = nil
        }
        if changed { save() }
        anchors = placed
        return placed
    }

    private func append(_ turn: MarginTurn, to id: String, path: String) {
        guard path == self.path, let i = threads.firstIndex(where: { $0.id == id }) else { return }
        threads[i].turns.append(turn)
        threads[i].updated = turn.date
        save()
        onChange?()
    }

    private func save() {
        guard let path, let directory else { return }
        do { try MarginThreadStore.save(threads, for: path, in: directory) }
        catch { Self.log.error("Margin threads could not be saved.") }
    }

    private func cancelAll() {
        for task in tasks.values { task.cancel() }
        tasks = [:]
        replying = []
        streaming = [:]
        errors = [:]
    }
}
