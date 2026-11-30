import CryptoKit
import Foundation

/// One note's synced debate state stored at `<library>/.ecpad/debates/<key>.json`, where `<key>` is
/// the first 32 hex digits of SHA-256 of the note's library path (Unicode NFC). Syncs across Mac,
/// iPhone, and iPad via iCloud Drive so a debate started on one device can be followed live and
/// continued on another. Versioned: damaged or newer-schema files are never read as empty or overwritten.
struct DebateFile: Codable, Equatable, Sendable {
    static let schema = 1
    var schema = Self.schema
    /// The note's library path when written (NFC).
    var note: String
    /// Optional project folder the debate was run against.
    var project: String?
    /// When the writing device last updated this file.
    var modified: Date
    /// Optional angle/question entered by the writer.
    var focus: String
    /// All turns so far (in-progress turns carry `interrupted: true`).
    var turns: [DebateTurn]
    /// True while the writing device is actively streaming turns.
    var isRunning: Bool
    /// Plain-language status while `isRunning` is true (e.g. "Fable 5.2 is challenging Google Neon…").
    var statusLine: String
    /// Which debater(s) are streaming right now.
    var activeSpeakers: [DebateParticipant]
    /// Error shown if the run failed.
    var error: String?
    /// Quiet notice (e.g. stopped early).
    var notice: String?
    /// Points the writer highlighted inside this debate (synced across devices; optional for older v1 files).
    var highlights: [DebateHighlight]?
    /// Generated Conclusion Doc for this debate (synced across devices; optional for older v1 files).
    var conclusion: String?
    /// True while the writing device is streaming the Conclusion Doc.
    var isGeneratingConclusion: Bool?
    /// Ephemeral per-launch identifier of the device that wrote this file.
    var writerDeviceID: String
}

/// Result of reading a note's synced debate file.
enum DebateRead: Equatable, Sendable {
    /// No synced debate exists for this note.
    case none
    /// File is in iCloud and not materialized yet (download requested).
    case downloading
    case file(DebateFile)
    /// Damaged or from a newer schema; left untouched.
    case unreadable
}

/// Lightweight file stamp as this device last read or wrote it (judged only against the looker's
/// own stamp so self-writes never reload and remote updates always do).
enum DebateStamp: Equatable, Sendable {
    case none
    case pending
    case file(Date, Int)
}

enum DebateStore {
    static let relativeFolder = ".ecpad/debates"

    static func root(in library: URL) -> URL {
        library.appendingPathComponent(relativeFolder, isDirectory: true)
    }

    static func fileName(for path: String) -> String {
        let digest = SHA256.hash(data: Data(path.precomposedStringWithCanonicalMapping.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined() + ".json"
    }

    static func url(for path: String, in root: URL) -> URL {
        root.appendingPathComponent(fileName(for: path))
    }

    /// True when `url` lives inside `<library>/.ecpad/debates/`.
    nonisolated static func isDebateURL(_ url: URL) -> Bool {
        let parts = url.pathComponents
        guard let i = parts.firstIndex(of: ".ecpad"), i + 1 < parts.count else { return false }
        return parts[i + 1] == "debates"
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

    private struct SchemaProbe: Decodable { var schema: Int }

    /// Lightweight stat without reading bytes; call off the main actor.
    static func stamp(path: String, in root: URL,
                      isDataless: (URL) -> Bool = MaterializedFile.isDataless) -> DebateStamp {
        let target = url(for: path, in: root)
        if MaterializedFile.isPending(target, isDataless: isDataless, requestDownload: { _ in }) {
            return .pending
        }
        guard let values = try? target.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let mtime = values.contentModificationDate, let size = values.fileSize else {
            return .none
        }
        return .file(mtime, size)
    }

    /// Reads the note's synced debate file without hydrating dataless iCloud files synchronously;
    /// asks iCloud to download and returns `.downloading` instead. Call off the main actor.
    static func read(path: String, in root: URL,
                     isDataless: (URL) -> Bool = MaterializedFile.isDataless,
                     requestDownload: (URL) -> Void = MaterializedFile.requestDownload) -> DebateRead {
        let target = url(for: path, in: root)
        if MaterializedFile.isPending(target, isDataless: isDataless, requestDownload: requestDownload) {
            return .downloading
        }
        guard FileManager.default.fileExists(atPath: target.path) else { return .none }
        guard let data = try? Data(contentsOf: target) else { return .unreadable }
        return decode(data)
    }

    static func decode(_ data: Data) -> DebateRead {
        guard let probe = try? decoder.decode(SchemaProbe.self, from: data), probe.schema == DebateFile.schema,
              let file = try? decoder.decode(DebateFile.self, from: data) else {
            return .unreadable
        }
        return .file(file)
    }

    static func encode(_ file: DebateFile) throws -> Data {
        try encoder.encode(file)
    }

    /// Coordinated atomic write to `<library>/.ecpad/debates/<key>.json`.
    static func write(_ file: DebateFile, in root: URL) throws {
        try SharedLibraryFile.write(encode(file), to: url(for: file.note, in: root))
    }

    /// Coordinated removal of the debate file (or its `.icloud` placeholder), if present.
    static func remove(path: String, in root: URL) throws {
        let target = url(for: path, in: root)
        for candidate in [target, MaterializedFile.placeholderURL(for: target)]
        where FileManager.default.fileExists(atPath: candidate.path) {
            var coordination: NSError?
            var failure: Error?
            NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: candidate, options: .forDeleting, error: &coordination) { found in
                do { try FileManager.default.removeItem(at: found) } catch { failure = error }
            }
            if let error = coordination ?? failure { throw error }
        }
    }

    /// Moves a note's synced debate file when the note is renamed or moved (including a dataless placeholder).
    @discardableResult
    static func move(from: String, to: String, in root: URL) throws -> Bool {
        guard from != to else { return false }
        let source = url(for: from, in: root)
        let destination = url(for: to, in: root)
        let fm = FileManager.default
        let pair: (URL, URL)
        let materialized: Bool
        if fm.fileExists(atPath: source.path) {
            pair = (source, destination)
            materialized = !MaterializedFile.isDataless(source)
        } else {
            let placeholder = MaterializedFile.placeholderURL(for: source)
            guard fm.fileExists(atPath: placeholder.path) else { return false }
            pair = (placeholder, MaterializedFile.placeholderURL(for: destination))
            materialized = false
        }
        try remove(path: to, in: root)
        var coordination: NSError?
        var failure: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(
            writingItemAt: pair.0, options: .forMoving,
            writingItemAt: pair.1, options: .forReplacing,
            error: &coordination
        ) { currentSource, currentDestination in
            do {
                try fm.createDirectory(at: currentDestination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: currentSource, to: currentDestination)
            } catch {
                failure = error
            }
        }
        if let error = coordination ?? failure { throw error }
        // Update the stored `note` path inside when materialized so metadata stays accurate.
        if materialized, case .file(var file) = read(path: to, in: root) {
            file.note = to
            try? write(file, in: root)
        }
        return true
    }
}
