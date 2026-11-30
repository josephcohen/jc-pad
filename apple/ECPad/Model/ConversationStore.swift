import Foundation

/// Conversations with Claude, one JSON file per conversation (`<id>.json`) in one directory:
/// `Intelligence/<library key>/conversations/`, which the caller derives beside the AI state.
/// Never in the library and never shared; nothing here writes outside `directory`. Besides the
/// library's conversations it keeps the Claude pane's records (`record`, `saveRecord`): a note's
/// answers, a project's answers and a note's analysis, one file each under a fixed id.
struct ConversationStore: Sendable {
    let directory: URL

    init(directory: URL) {
        self.directory = directory
    }

    /// Every readable conversation, most recently updated first. Unreadable files, and files whose
    /// name does not match the conversation inside, are skipped.
    func list() -> [Conversation] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { load($0.deletingPathExtension().lastPathComponent) }
            .sorted { $0.updated == $1.updated ? $0.id < $1.id : $0.updated > $1.updated }
    }

    func load(_ id: String) -> Conversation? {
        guard let url = url(for: id), let data = try? MaterializedFile.read(url),
              let conversation = try? JSONDecoder().decode(Conversation.self, from: data),
              conversation.id == id else { return nil }
        return conversation
    }

    /// Writes atomically, creating the directory when needed.
    func save(_ conversation: Conversation) throws {
        guard let url = url(for: conversation.id) else { throw CocoaError(.fileWriteInvalidFileName) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(conversation).write(to: url, options: .atomic)
    }

    /// Removes the conversation's file; a missing one is already deleted.
    func delete(_ id: String) throws {
        guard let url = url(for: id), FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    // MARK: The Claude pane's records (one per note or project and kind)

    /// The saved record for `scope` (a note's answers, a project's answers, a note's analysis), or
    /// nil (none, unreadable, or another note's).
    func record(_ scope: ConversationScope) -> Conversation? {
        guard let id = scope.recordID, let record = load(id), Self.sameRecord(record.scope, scope) else { return nil }
        return record
    }

    /// Writes `messages` as the record for `scope` (atomically: a crash leaves the last whole
    /// file); no messages removes it.
    func saveRecord(_ scope: ConversationScope, messages: [ChatMessage], now: Date = .now) throws {
        guard let id = scope.recordID else { return }
        guard !messages.isEmpty else { return try delete(id) }
        let created = load(id)?.created ?? now
        let title = messages.first { $0.role == .user }.map { Conversation.title(fromFirstUserMessage: $0.text) } ?? Conversation.untitled
        try save(Conversation(id: id, scope: scope, title: title, messages: messages, created: created, updated: now, model: "", personaHash: ""))
    }

    /// The record for `scope` follows its note (or project) to `to`: written under the new path's
    /// id, the old file removed.
    func moveRecord(_ scope: ConversationScope, to moved: ConversationScope) throws {
        guard let record = record(scope), let id = scope.recordID, moved.recordID != id else { return }
        try saveRecord(moved, messages: record.messages, now: record.updated)
        try delete(id)
    }

    /// The same note (or project) and kind: an analysis (or a synthesis) matches whatever its kind and project.
    private static func sameRecord(_ a: ConversationScope, _ b: ConversationScope) -> Bool {
        switch (a, b) {
        case (.noteAnalysis(let x, _, _), .noteAnalysis(let y, _, _)): x == y
        case (.noteSynthesis(let x, _), .noteSynthesis(let y, _)): x == y
        case (.noteDebate(let x, _), .noteDebate(let y, _)): x == y
        default: a == b
        }
    }

    /// Only UUID ids name a file, so an id can never reach outside `directory`.
    private func url(for id: String) -> URL? {
        guard UUID(uuidString: id) != nil else { return nil }
        return directory.appendingPathComponent(id + ".json")
    }
}
