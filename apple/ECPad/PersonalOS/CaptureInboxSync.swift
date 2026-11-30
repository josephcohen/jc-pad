import Foundation
import OSLog

/// One unfiled capture as the backend lists it (`GET /api/captures`, oldest first).
struct CaptureInboxItem: Decodable, Equatable, Sendable {
    let id: String
    let text: String
    let url: String?
    let source: String?
    let createdAt: Date
}

/// The capture inbox side of the backend, with the app key: the unfiled captures, and telling it
/// where one was filed.
protocol CaptureInboxTransport: Sendable {
    func captures(token: String) async throws -> [CaptureInboxItem]
    func markFiled(id: String, path: String, token: String) async throws
}

enum CaptureInboxAPI {
    static let listPath = "api/captures"
    static let pageSize = 100
    /// A list larger than this is refused rather than decoded.
    static let maxReplyBytes = 4_000_000

    static func decodeList(_ data: Data) throws -> [CaptureInboxItem] {
        struct Reply: Decodable { let items: [CaptureInboxItem] }
        guard data.count <= maxReplyBytes, let reply = try? ReadLaterAPI.decoder().decode(Reply.self, from: data) else {
            throw PersonalOSCaptureError.response
        }
        return reply.items
    }
}

/// Same client, origin checks, ephemeral cookie-free session and no-redirect rule as capture.
extension PersonalOSCaptureClient: CaptureInboxTransport {
    func captures(token: String) async throws -> [CaptureInboxItem] {
        let query = [URLQueryItem(name: "limit", value: String(CaptureInboxAPI.pageSize))]
        let data = try await send(CaptureInboxAPI.listPath, body: nil, token: token, query: query, log: CaptureInboxSync.log)
        return try CaptureInboxAPI.decodeList(data)
    }

    func markFiled(id: String, path: String, token: String) async throws {
        guard ReadLaterAPI.isWellFormedID(id) else { throw PersonalOSCaptureError.response }
        struct Body: Encodable { let path: String }
        _ = try await send(CaptureInboxAPI.listPath + "/" + id + "/filed", body: JSONEncoder().encode(Body(path: path)),
                           token: token, log: CaptureInboxSync.log, kind: "filed")
    }
}

/// The captures written as notes, shared by every device that opens the library:
/// `<library>/.ecpad/captures.json` (hidden state, synced with the notes, never in note text).
/// Keyed by the capture id and recorded before the backend is told the capture was filed, so a
/// lost reply (or a second Mac) never writes a capture twice.
struct CaptureInboxLedger: Codable, Equatable, Sendable {
    static let fileName = "captures.json"

    struct Entry: Codable, Equatable, Sendable {
        /// The note's library path when it was written.
        var path: String
        var createdAt: Date
    }

    var items: [String: Entry] = [:]

    init(items: [String: Entry] = [:]) {
        self.items = items
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([String: Entry].self, forKey: .items) ?? [:]
    }

    static func url(for library: URL) -> URL {
        library.appendingPathComponent(SharedInsights.folderName, isDirectory: true).appendingPathComponent(fileName)
    }

    /// Nil while iCloud is still downloading it: the sync waits for its next run.
    static func load(for library: URL) -> CaptureInboxLedger? {
        switch SharedLibraryFile.read(url(for: library)) {
        case .available(let data): return (try? decoder().decode(CaptureInboxLedger.self, from: data)) ?? CaptureInboxLedger()
        case .missing: return CaptureInboxLedger()
        case .downloading: return nil
        }
    }

    func save(for library: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try SharedLibraryFile.write(encoder.encode(self), to: Self.url(for: library))
    }

    /// Read, change, write (the last writer of one id wins). Throws while it is downloading.
    @discardableResult
    static func update(for library: URL, _ change: (inout CaptureInboxLedger) -> Void) throws -> CaptureInboxLedger {
        guard var ledger = load(for: library) else { throw SharedLibraryFileError.downloading }
        let before = ledger
        change(&ledger)
        if ledger != before { try ledger.save(for: library) }
        return ledger
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// How a capture reads as a note: its text, then its link on a line of its own. Plain Markdown;
/// the capture id is never in it. Named after its first line, as a Read Later note is after its
/// title (`ReadLaterNote.fileName`).
enum CaptureNote {
    /// The top-level library folder every capture lands in.
    static let folder = "Captures"
    /// The file name when the text has no letters or digits to name it by.
    static let fallbackName = "Capture"

    static func isInFolder(_ path: String) -> Bool { path.hasPrefix(folder + "/") }

    static func markdown(_ item: CaptureInboxItem) -> String {
        let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let link = (item.url ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = [text, link].filter { !$0.isEmpty }
        return parts.joined(separator: "\n\n") + "\n"
    }

    /// The first line with words (heading marks dropped), else the link's host, at most 60
    /// characters, made safe by `ReadLaterNote.fileName`.
    static func fileName(_ item: CaptureInboxItem) -> String {
        var title = ""
        for line in item.text.components(separatedBy: .newlines) {
            var trimmed = line.trimmingCharacters(in: .whitespaces)
            while trimmed.hasPrefix("#") { trimmed.removeFirst() }
            trimmed = trimmed.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { title = trimmed; break }
        }
        if !title.contains(where: { $0.isLetter || $0.isNumber }) {
            title = item.url.flatMap { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines))?.host } ?? ""
        }
        guard title.contains(where: { $0.isLetter || $0.isNumber }) else { return fallbackName }
        return ReadLaterNote.fileName(String(title.prefix(60)))
    }

    /// `Captures/<name>.md`, `Captures/<name> 2.md`, …
    static func path(_ name: String, _ index: Int) -> String {
        "\(folder)/\(name)\(index == 1 ? "" : " \(index)").md"
    }
}

/// File access the inbox needs; `LibraryStore` provides it with coordinated writes.
protocol CaptureInboxFiles: Sendable {
    func presence(_ rel: String) -> LibraryStore.NotePresence
    func readIfPresent(_ rel: String) throws -> String?
    /// Writes (creating folders), returning the file URL.
    func writeFile(_ rel: String, content: String) throws -> URL
    /// Nil while the shared ledger is downloading.
    func captureInboxLedger() -> CaptureInboxLedger?
    @discardableResult
    func updateCaptureInboxLedger(_ change: (inout CaptureInboxLedger) -> Void) throws -> CaptureInboxLedger
}

extension LibraryStore: CaptureInboxFiles {
    func captureInboxLedger() -> CaptureInboxLedger? {
        withAccess { CaptureInboxLedger.load(for: root) }
    }

    @discardableResult
    func updateCaptureInboxLedger(_ change: (inout CaptureInboxLedger) -> Void) throws -> CaptureInboxLedger {
        try withAccess { try CaptureInboxLedger.update(for: root, change) }
    }
}

/// Backend captures -> library notes (Mac only; iCloud carries the notes to the iPhone and iPad).
/// Every unfiled capture becomes one new note in `Captures/`, once: the shared ledger records it
/// before `POST /api/captures/<id>/filed` tells the backend its path, so a capture whose reply was
/// lost is only told again, never written again. A note is never written twice; the owner moves,
/// edits or deletes it freely. Logs counts and error kinds only (`capture-inbox`), never text.
struct CaptureInboxSync: Sendable {
    static let log = Logger(subsystem: "com.jmc.jcpad", category: "capture-inbox")

    struct Report: Equatable, Sendable {
        var listed = 0
        /// Library paths of the notes written this run.
        var written: [String] = []
        /// Notes already in the library (a write whose ledger entry was lost) taken into the ledger.
        var adopted = 0
        /// Captures the backend was told are filed.
        var filed = 0
    }

    let transport: any CaptureInboxTransport
    let token: String
    let files: any CaptureInboxFiles

    /// Nil when the shared ledger is still downloading (nothing was done). `canContinue` is asked
    /// before each request and write; `didWrite` hears each new note's path and text.
    func run(canContinue: @escaping @Sendable () async -> Bool = { true },
             didWrite: @escaping @Sendable (String, String) async -> Void = { _, _ in }) async throws -> Report? {
        guard files.captureInboxLedger() != nil else {
            Self.log.notice("Capture inbox waiting: the shared ledger is still downloading.")
            return nil
        }
        var report = Report()
        guard await canContinue() else { return report }
        var seen = Set<String>()
        let items = try await transport.captures(token: token).filter { seen.insert($0.id).inserted }
        report.listed = items.count
        for item in items {
            guard ReadLaterAPI.isWellFormedID(item.id) else {
                Self.log.error("Capture skipped: its id is not a backend id; no request made.")
                continue
            }
            guard await canContinue() else { break }
            // Read again for each capture: another Mac may have written it while this run listed.
            guard let ledger = files.captureInboxLedger() else { throw SharedLibraryFileError.downloading }
            let path: String
            if let entry = ledger.items[item.id] {
                // Written before; only the backend's record of it is missing.
                path = entry.path
            } else {
                let content = CaptureNote.markdown(item)
                switch try place(item, content: content, ledger: ledger) {
                case .adopt(let existing):
                    path = existing
                    report.adopted += 1
                case .write(let newPath):
                    _ = try files.writeFile(newPath, content: content)
                    path = newPath
                    report.written.append(newPath)
                    await didWrite(newPath, content)
                }
                let entry = CaptureInboxLedger.Entry(path: path, createdAt: item.createdAt)
                try files.updateCaptureInboxLedger { $0.items[item.id] = entry }
            }
            guard await canContinue() else { break }
            try await transport.markFiled(id: item.id, path: path, token: token)
            report.filed += 1
        }
        return report
    }

    private enum Placement { case write(String), adopt(String) }

    /// The first free `Captures/<name>[ n].md`, or a note already there with exactly this text that
    /// no ledger entry owns (this run's own write, whose entry was not saved).
    private func place(_ item: CaptureInboxItem, content: String, ledger: CaptureInboxLedger) throws -> Placement {
        let name = CaptureNote.fileName(item)
        let owned = Set(ledger.items.values.map(\.path))
        var index = 1
        while true {
            let path = CaptureNote.path(name, index)
            index += 1
            switch files.presence(path) {
            case .absent: return .write(path)
            case .downloading: continue
            case .present:
                guard !owned.contains(path), let existing = try files.readIfPresent(path) else { continue }
                if existing == content { return .adopt(path) }
            }
        }
    }
}
