import Foundation

/// One turn of a conversation with Claude.
struct ChatMessage: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var role: Role
    var text: String
    var date: Date
    /// Saved while Claude was still writing it (a checkpoint of a run in progress, or the
    /// writer's question it answered): true only on a Claude pane record whose run never
    /// finished. Omitted from the JSON otherwise, so older files and builds read as before.
    var interrupted: Bool?

    enum Role: String, Codable, Sendable { case user, assistant }

    init(id: UUID = UUID(), role: Role, text: String, date: Date = .now, interrupted: Bool? = nil) {
        self.id = id
        self.role = role
        self.text = text
        self.date = date
        self.interrupted = interrupted
    }
}

/// What a conversation is about. Stored with explicit keys so the JSON stays stable:
/// - `{"kind":"library"}`: the whole library (the Insights page's chat, the only scope listed there);
/// - `{"kind":"noteAnswers","path":…}`: the Claude pane's “Ask or tell Claude” about one note;
/// - `{"kind":"projectAnswers","path":…}`: the project box's answers about one project folder;
/// - `{"kind":"noteAnalysis","path":…,"session":…,"project":…}`: Analyze's analysis of one note;
/// - `{"kind":"noteSynthesis","path":…,"project":…}`: Synthesize's synthesis around one note
///   (2026-11-17; its own record, so a note keeps both; builds before it skip the file).
/// - `{"kind":"noteDebate","path":…,"project":…}`: Debate's multi-round transcript of one note
///   (2026-11-29; Fable 5.2 vs. Google Neon; builds before it skip the file).
/// The pane's records (2026-11-16) keep Claude's work across a quit or a crash; builds before them
/// cannot decode those kinds and skip the files (`ConversationStore.list`), as they skip the note
/// chat's old `{"kind":"note",…}` files (gone since 2026-10-15).
enum ConversationScope: Codable, Equatable, Hashable, Sendable {
    case library
    case noteAnswers(path: String)
    case projectAnswers(folder: String)
    case noteAnalysis(path: String, session: Bool, project: String?)
    case noteSynthesis(path: String, project: String?)
    case noteDebate(path: String, project: String?)

    private enum CodingKeys: String, CodingKey { case kind, path, session, project }
    private enum Kind: String, Codable { case library, noteAnswers, projectAnswers, noteAnalysis, noteSynthesis, noteDebate }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .library: self = .library
        case .noteAnswers: self = .noteAnswers(path: try container.decode(String.self, forKey: .path))
        case .projectAnswers: self = .projectAnswers(folder: try container.decode(String.self, forKey: .path))
        case .noteAnalysis:
            self = .noteAnalysis(path: try container.decode(String.self, forKey: .path),
                                 session: try container.decodeIfPresent(Bool.self, forKey: .session) ?? false,
                                 project: try container.decodeIfPresent(String.self, forKey: .project))
        case .noteSynthesis:
            self = .noteSynthesis(path: try container.decode(String.self, forKey: .path),
                                  project: try container.decodeIfPresent(String.self, forKey: .project))
        case .noteDebate:
            self = .noteDebate(path: try container.decode(String.self, forKey: .path),
                               project: try container.decodeIfPresent(String.self, forKey: .project))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .library:
            try container.encode(Kind.library, forKey: .kind)
        case .noteAnswers(let path):
            try container.encode(Kind.noteAnswers, forKey: .kind)
            try container.encode(path, forKey: .path)
        case .projectAnswers(let folder):
            try container.encode(Kind.projectAnswers, forKey: .kind)
            try container.encode(folder, forKey: .path)
        case .noteAnalysis(let path, let session, let project):
            try container.encode(Kind.noteAnalysis, forKey: .kind)
            try container.encode(path, forKey: .path)
            try container.encode(session, forKey: .session)
            try container.encodeIfPresent(project, forKey: .project)
        case .noteSynthesis(let path, let project):
            try container.encode(Kind.noteSynthesis, forKey: .kind)
            try container.encode(path, forKey: .path)
            try container.encodeIfPresent(project, forKey: .project)
        case .noteDebate(let path, let project):
            try container.encode(Kind.noteDebate, forKey: .kind)
            try container.encode(path, forKey: .path)
            try container.encodeIfPresent(project, forKey: .project)
        }
    }

    /// One Claude pane record per note (or project) and kind: its file's id, a UUID made from a
    /// digest of the kind and the path, so the pane finds it again without listing the folder.
    /// Nil for the library's conversations, which have ids of their own.
    var recordID: String? {
        let key: String
        switch self {
        case .library: return nil
        case .noteAnswers(let path): key = "noteAnswers\u{0}" + path
        case .projectAnswers(let folder): key = "projectAnswers\u{0}" + folder
        case .noteAnalysis(let path, _, _): key = "noteAnalysis\u{0}" + path
        case .noteSynthesis(let path, _): key = "noteSynthesis\u{0}" + path
        case .noteDebate(let path, _): key = "noteDebate\u{0}" + path
        }
        let hex = Array(GranolaLedger.hash(key).prefix(32))
        let parts = [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { String(hex[$0]) }
        return parts.joined(separator: "-").uppercased()
    }
}

/// A conversation with Claude, kept by `ConversationStore` outside the library.
struct Conversation: Codable, Equatable, Identifiable, Sendable {
    /// A UUID string; also the file name.
    var id: String
    var scope: ConversationScope
    var title: String
    var messages: [ChatMessage]
    var created: Date
    var updated: Date
    /// The model that answered, and the persona's hash (`AIPersona.hash`) when it started.
    var model: String
    var personaHash: String

    static let untitled = "New conversation"
    static let titleWords = 6

    init(id: String = UUID().uuidString, scope: ConversationScope, title: String = Conversation.untitled,
         messages: [ChatMessage] = [], created: Date = .now, updated: Date? = nil, model: String, personaHash: String) {
        self.id = id
        self.scope = scope
        self.title = title
        self.messages = messages
        self.created = created
        self.updated = updated ?? created
        self.model = model
        self.personaHash = personaHash
    }

    /// A new conversation from a seed: the opening (a From Claude item) becomes Claude's first
    /// message and gives the title.
    static func seeded(_ seed: ConversationSeed, model: String, personaHash: String, now: Date = .now) -> Conversation {
        let opening = seed.opening?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let messages = opening.isEmpty ? [] : [ChatMessage(role: .assistant, text: opening, date: now)]
        let title = title(from: opening) ?? untitled
        return Conversation(scope: seed.scope, title: title, messages: messages, created: now, model: model, personaHash: personaHash)
    }

    /// A title for an untitled conversation from the writer's first message.
    static func title(fromFirstUserMessage text: String) -> String {
        title(from: text) ?? untitled
    }

    /// The first `titleWords` words of `text`, "…" when there were more; nil when it has none.
    private static func title(from text: String) -> String? {
        let words = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty else { return nil }
        var title = words.prefix(titleWords).joined(separator: " ")
        if words.count > titleWords {
            while let last = title.last, ".,;:—–-".contains(last) { title.removeLast() }
            title += "…"
        }
        return title
    }
}

/// How a library conversation starts: Claude's opening words (From Claude's Discuss), or none.
struct ConversationSeed: Equatable, Sendable {
    var scope: ConversationScope = .library
    var opening: String?
}
