import Foundation

/// Claude's reading of one note (`ReadingEngine.parse` checked it): what the note is circling,
/// questions worth sitting with, and connections to the writer's other notes.
struct ClaudeReading: Codable, Equatable, Sendable {
    /// 1–3 sentences in second person, at most `maxReflection` characters.
    var reflection: String
    /// At most `maxQuestions`, each at most `maxQuestion` characters.
    var questions: [String]
    /// At most `maxConnections`, each to a different note.
    var connections: [ReadingConnection]

    static let maxReflection = 400
    static let maxQuestions = 3
    static let maxQuestion = 160
    static let maxConnections = 5
    static let maxWhy = 120
}

/// Another note the open one speaks to: its path (one of the candidates sent), a line quoted
/// exactly from it, and why it connects.
struct ReadingConnection: Codable, Equatable, Sendable {
    var path: String
    var quote: String
    var why: String
}

/// A note Claude may connect the open one to: a related note the index knows, or one the note
/// links to. `excerpt` is the beginning of its text (so a quote can be exact); `digest` keys the cache.
struct ReadingCandidate: Equatable, Sendable {
    var path: String
    var title: String
    var summary: String?
    var excerpt: String?
    var digest: String
}

/// One note's reading on disk, beside the Library AI index: `Intelligence/<key>/reading/<hash(path)>.json`.
/// The fingerprint covers the note's text, the candidates' texts, the reading model and the persona,
/// so a matching one means no request.
struct ReadingState: Codable, Equatable, Sendable {
    var schema = Self.currentSchema
    var path: String
    var fingerprint: String
    var reading: ClaudeReading
    var updated: Date

    static let currentSchema = 1

    /// `GranolaLedger.hash` of the note's text digest, the candidates (path and digest, sorted),
    /// the model and the persona hash.
    static func fingerprint(text: String, candidates: [ReadingCandidate], model: String, personaHash: String) -> String {
        let others = candidates.map { $0.path + "\u{1}" + $0.digest }.sorted().joined(separator: "\n")
        return GranolaLedger.hash(GranolaLedger.hash(text) + "\u{0}" + others + "\u{0}" + model + "\u{0}" + personaHash)
    }

    /// The file for the note at `path` in `directory`.
    static func url(for path: String, in directory: URL) -> URL {
        directory.appendingPathComponent(GranolaLedger.hash(path) + ".json")
    }

    /// The saved state for `path`, or nil (missing, unreadable, another schema or another note).
    static func load(_ url: URL, path: String) -> Self? {
        guard let data = try? MaterializedFile.read(url),
              let state = try? JSONDecoder().decode(Self.self, from: data),
              state.schema == currentSchema, state.path == path else { return nil }
        return state
    }

    func save(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}
