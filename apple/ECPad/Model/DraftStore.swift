import Foundation

/// One Draft with Claude session on disk (`session.json` beside `draft.md`): what it was drafted
/// from and asked so far. Never Claude's text beyond the draft file, never the material.
struct DraftSession: Codable, Equatable, Sendable {
    var id: String
    var sourcePath: String
    var projectPath: String?
    var materialLabel: String
    var brief: String
    /// Every instruction so far, the brief first.
    var instructions: [String]
    var created: Date
    var updated: Date
    /// A Polish session's reading, questions and answers (nil for a Draft with Claude brief).
    var polish: PolishSession?
}

/// A Live Version saved beside its generated Markdown. It deliberately contains only the source
/// path and scheduling state; the source note itself remains in the library and is read afresh.
struct LiveStoredSession: Codable, Equatable, Sendable {
    var id: String
    var sourcePath: String
    var model: LiveModel
    var requestStarts: [Date]
    var updated: Date
}

/// Where drafts live while Claude and the owner work on them: outside the library, at
/// `Application Support/EC Pad/Drafts/<library key>/<id>/` (`draft.md` + `session.json`), so a
/// draft is never a note until Keep as Note. One per source: `id` is a digest of the source
/// note's path (note scope) or the project folder (project scope). Pruned 30 days after the
/// session was last touched, like voice memos.
enum DraftStore {
    static let draftFile = "draft.md"
    static let sessionFile = "session.json"
    static let liveFile = "live.json"
    /// A draft no one reopened is deleted after this long.
    static let keepFor: TimeInterval = 30 * 24 * 3600

    static func directory(for library: URL) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EC Pad/Drafts/\(LibraryLocation.storageKey(for: library))", isDirectory: true)
    }

    /// The session id for a source note, or for a project when `projectPath` is given.
    static func id(sourcePath: String, projectPath: String?) -> String {
        if let projectPath { return GranolaLedger.hash("project\u{0}" + projectPath) }
        return GranolaLedger.hash("note\u{0}" + sourcePath)
    }

    /// A Polish session's id for the note at `sourcePath`: its own, so a Draft with Claude session
    /// on the same note is never replaced by one.
    static func polishID(sourcePath: String) -> String { GranolaLedger.hash("polish\u{0}" + sourcePath) }

    /// Live Version has its own folder, never replacing Draft or Polish for the same note.
    static func liveID(sourcePath: String) -> String { GranolaLedger.hash("live\u{0}" + sourcePath) }

    static func folder(_ id: String, in root: URL) -> URL { root.appendingPathComponent(id, isDirectory: true) }
    static func draftURL(_ id: String, in root: URL) -> URL { folder(id, in: root).appendingPathComponent(draftFile) }

    /// The saved session `id` and its draft's text, or nil (missing or unreadable).
    static func load(_ id: String, in root: URL) -> (session: DraftSession, text: String)? {
        let folder = folder(id, in: root)
        guard let data = try? MaterializedFile.read(folder.appendingPathComponent(sessionFile)),
              let session = try? decoder.decode(DraftSession.self, from: data), session.id == id,
              let text = try? MaterializedFile.string(folder.appendingPathComponent(draftFile), encoding: .utf8) else { return nil }
        return (session, text)
    }

    /// Writes the draft's text and its session (both atomic).
    static func save(_ session: DraftSession, text: String, in root: URL) throws {
        let folder = folder(session.id, in: root)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: folder.appendingPathComponent(draftFile), options: .atomic)
        try encoder.encode(session).write(to: folder.appendingPathComponent(sessionFile), options: .atomic)
    }

    static func loadLive(_ id: String, in root: URL) -> (session: LiveStoredSession, text: String)? {
        let folder = folder(id, in: root)
        guard let data = try? MaterializedFile.read(folder.appendingPathComponent(liveFile)),
              let session = try? decoder.decode(LiveStoredSession.self, from: data), session.id == id,
              let text = try? MaterializedFile.string(folder.appendingPathComponent(draftFile), encoding: .utf8) else { return nil }
        return (session, text)
    }

    static func saveLive(_ session: LiveStoredSession, text: String, in root: URL) throws {
        let folder = folder(session.id, in: root)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: folder.appendingPathComponent(draftFile), options: .atomic)
        try encoder.encode(session).write(to: folder.appendingPathComponent(liveFile), options: .atomic)
    }

    /// Deletes the draft `id` (Keep as Note, Discard Draft).
    static func remove(_ id: String, in root: URL) {
        try? FileManager.default.removeItem(at: folder(id, in: root))
    }

    /// Deletes every draft in `root` whose session was last touched more than `keepFor` ago
    /// (an unreadable session: its folder's modification date). Nothing else.
    static func prune(_ root: URL, now: Date = Date()) {
        guard let folders = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey]) else { return }
        for folder in folders where (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            guard !MaterializedFile.isPending(folder.appendingPathComponent(sessionFile)),
                  !MaterializedFile.isPending(folder.appendingPathComponent(liveFile)) else { continue }
            let touched = (try? MaterializedFile.read(folder.appendingPathComponent(sessionFile)))
                .flatMap { try? decoder.decode(DraftSession.self, from: $0) }?.updated
                ?? (try? MaterializedFile.read(folder.appendingPathComponent(liveFile)))
                    .flatMap { try? decoder.decode(LiveStoredSession.self, from: $0) }?.updated
                ?? (try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            guard let touched, now.timeIntervalSince(touched) > keepFor else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()
    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
