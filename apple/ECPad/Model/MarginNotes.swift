import Foundation

/// One of Claude's comments beside a paragraph (`MarginNotesEngine.parse` checked it).
struct MarginComment: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        /// Something that recurs across his notes or over time.
        case pattern
        /// A historical or literary parallel, and why it fits.
        case history
        /// A new way of seeing what he wrote.
        case idea
        /// One sharp question.
        case question

        var title: String {
            switch self {
            case .pattern: "Pattern"
            case .history: "History"
            case .idea: "Idea"
            case .question: "Question"
            }
        }
    }

    /// `MarginParagraph.id` of the paragraph it is about.
    let paragraphID: String
    let kind: Kind
    /// At most `maxText` characters.
    let text: String
    /// An exact substring of that paragraph, or nil.
    let quote: String?

    static let maxText = 240
}

/// One note's margin comments on disk, beside the Library AI index:
/// `Intelligence/<key>/margins/<hash(path)>.json`. The fingerprint covers the note's paragraphs,
/// the reading model and the persona, so a matching one means no request.
struct MarginNotesState: Codable, Equatable, Sendable {
    var schema = Self.currentSchema
    var path: String
    var fingerprint: String
    var comments: [MarginComment]
    var updated: Date

    static let currentSchema = 1

    /// `GranolaLedger.hash` of the sorted paragraph ids, the model and the persona hash.
    static func fingerprint(paragraphIDs: [String], model: String, personaHash: String) -> String {
        GranolaLedger.hash(paragraphIDs.sorted().joined(separator: "\n") + "\u{0}" + model + "\u{0}" + personaHash)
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
