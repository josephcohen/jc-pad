import CryptoKit
import Foundation

/// Where synced meetings land, and how EC Pad remembers which files it owns.
///
/// Ownership ledger (Application Support, never the library): note id ->
/// relative path + content hash at write time. A resync overwrites a file only
/// while its hash is unchanged (the owner hasn't edited it). An edited file is
/// never touched again; a deleted one becomes a tombstone and is never recreated.
struct GranolaLedger: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var path: String
        var hash: String
        var title: String
        var date: Date
        var updatedAt: String?
        /// The owner edited the file: hands off for good.
        var edited = false
        /// The owner deleted the file: never recreate it.
        var tombstone = false
        var importStyle: GranolaImportStyle? = nil
        /// A readable meeting document has replaced the original generated import.
        var meetingNote: Bool? = nil
        /// Earlier generated paths for this same Granola id, used to rewrite/dedupe projects.
        var legacyPaths: [String]? = nil
        /// Context-menu destination. It is private ledger metadata, never rendered into the note.
        var webURL: String? = nil

        var isMeetingNote: Bool { meetingNote == true }
        var allPaths: Set<String> { Set(legacyPaths ?? []).union([path]) }
    }

    var entries: [String: Entry] = [:]

    static func load(from url: URL) -> GranolaLedger {
        guard let data = try? MaterializedFile.read(url) else { return GranolaLedger() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(GranolaLedger.self, from: data)) ?? GranolaLedger()
    }

    func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(self).write(to: url, options: [.atomic])
    }

    /// Default location: ~/Library/Application Support/<container>/EC Pad/granola-ledger.json
    static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("EC Pad", isDirectory: true).appendingPathComponent("granola-ledger.json")
    }

    /// Meetings that can be linked from a note (live files only), newest first.
    var linkable: [(id: String, entry: Entry)] {
        entries.filter { !$0.value.tombstone }.map { ($0.key, $0.value) }.sorted { $0.entry.date > $1.entry.date }
    }

    static func hash(_ content: String) -> String {
        SHA256.hash(data: Data(content.utf8)).lowercaseHex
    }
}

/// File access the sync needs; `LibraryStore` provides it with coordinated writes.
protocol GranolaFileAccess: Sendable {
    func readIfPresent(_ rel: String) throws -> String?
    /// Writes (creating folders), returning the file URL so the caller can register the write.
    func writeFile(_ rel: String, content: String) throws -> URL
    /// Nil while shared identity metadata is downloading; an empty map means none is present.
    func importedMeetingPaths() -> [String: String]?
}

extension GranolaFileAccess {
    func importedMeetingPaths() -> [String: String]? { [:] }
}

/// One-way Granola -> library sync (Mac only). Privacy: a note is written, cached
/// or recorded only when its folder membership intersects the allow-list, and that
/// check happens before any transcript request. Nothing is logged.
struct GranolaSync: Sendable {
    struct Options: Sendable {
        var allowedFolderIDs: Set<String>
        var includeTranscripts: Bool
        var lookbackDays = AppSettings.granolaLookbackDays
        var timeZone: TimeZone = .current
        var locale = Locale(identifier: "en_US_POSIX")
        var excludedFolderIDs: Set<String> = []
        var importStyle: GranolaImportStyle? = nil
    }

    struct Report: Equatable, Sendable {
        var written: [URL] = []
        var unchanged = 0
        var preserved = 0
        var tombstoned = 0
    }

    static let rootFolder = "Granola"

    let client: GranolaClient
    let files: GranolaFileAccess
    let options: Options
    var importContext: GranolaImportContext? = nil

    func run(ledger: inout GranolaLedger, now: Date = Date()) async throws -> Report {
        var report = Report()
        guard !options.allowedFolderIDs.isEmpty else { return report }

        let files = files
        guard let shared = await Task.detached(priority: .utility, operation: { files.importedMeetingPaths() }).value else { return report }
        // EC Pad moves shared identity with a note before this device's ownership ledger is
        // refreshed. Follow that path before deciding an absent old filename was a deletion.
        for (id, entry) in ledger.entries where !entry.tombstone {
            guard let path = shared[id] else { continue }
            var moved = entry
            if path != entry.path {
                moved.legacyPaths = entry.allPaths.subtracting([path]).sorted()
                moved.path = path
            }
            moved.meetingNote = true
            if path.hasPrefix(GroupID.trash + "/") { moved.tombstone = true; report.tombstoned += 1 }
            ledger.entries[id] = moved
        }

        // Owner deletions since last time.
        for (id, entry) in ledger.entries where !entry.tombstone && !entry.edited
            && (entry.isMeetingNote || !entry.hash.isEmpty) && shared[id] == nil {
            if try files.readIfPresent(entry.path) == nil {
                ledger.entries[id]?.tombstone = true
                report.tombstoned += 1
            }
        }

        // Notes are filed into folders after creation: always look back the full window.
        let since = now.addingTimeInterval(-Double(options.lookbackDays) * 86_400)
        var cursor: String?
        var seen = Set<String>()
        repeat {
            let page = try await client.notes(createdAfter: since, cursor: cursor)
            for summary in page.notes where seen.insert(summary.id).inserted {
                try await sync(summary, shared: shared, ledger: &ledger, report: &report)
            }
            cursor = page.cursor
        } while cursor != nil
        return report
    }

    private func sync(_ summary: GranolaNoteSummary, shared: [String: String], ledger: inout GranolaLedger, report: inout Report) async throws {
        // Another device already imported it. Project meeting imports adopt its identity; the
        // legacy renderer must not create a second file while its local ledger catches up.
        if ledger.entries[summary.id] == nil, shared[summary.id] != nil { report.unchanged += 1; return }
        if let entry = ledger.entries[summary.id] {
            if entry.tombstone || entry.edited { return }
            // A resolved/picked meeting with no hash has never been written. Its materializer
            // owns that pending path; a normal folder sync must not take it over or tombstone it.
            if entry.hash.isEmpty && !entry.isMeetingNote { report.unchanged += 1; return }
            // Meeting documents are maintained by `MeetingNoteMaterializer`; the legacy importer
            // must never replace their cleaned transcript with its old raw rendering.
            if entry.isMeetingNote { report.unchanged += 1; return }
            if let updated = summary.updatedAt, updated == entry.updatedAt { report.unchanged += 1; return }
        }
        let detail = try await client.note(summary.id)
        // A collection owns these sessions, even if they also belong to a normal import folder.
        guard !(detail.folderMembership ?? []).contains(where: { options.excludedFolderIDs.contains($0.id) }) else { return }
        // THE privacy gate: first allowed folder in the note's own order, or nothing at all.
        guard let folder = detail.folderMembership?.first(where: { options.allowedFolderIDs.contains($0.id) }) else { return }

        var rendering = options
        // An existing file keeps its original import format on later updates.
        if let entry = ledger.entries[summary.id] { rendering.importStyle = entry.importStyle }
        let date = Self.date(detail.createdAt ?? summary.createdAt) ?? Date()
        let title = (detail.title ?? summary.title)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "Untitled meeting"
        if rendering.importStyle != nil { rendering.includeTranscripts = true }
        let transcript = rendering.includeTranscripts ? try await client.transcript(detail.id) : []
        if rendering.importStyle != nil
            && transcript.allSatisfy({ $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            throw GranolaImportError.noTranscript
        }
        var generatedSummary: String?
        if let style = rendering.importStyle, style.usesClaude {
            guard let importContext else { throw GranolaImportError.noClaude }
            generatedSummary = try await importContext.summarize(title: title, transcript: transcript, style: style)
        }
        try await importContext?.check()
        let content = Self.markdown(title: title, date: date, detail: detail, transcript: transcript,
                                    options: rendering, generatedSummary: generatedSummary)

        if let entry = ledger.entries[summary.id] {
            guard let current = try files.readIfPresent(entry.path) else {
                ledger.entries[summary.id]?.tombstone = true
                report.tombstoned += 1
                return
            }
            guard GranolaLedger.hash(current) == entry.hash else {
                ledger.entries[summary.id]?.edited = true
                report.preserved += 1
                return
            }
            ledger.entries[summary.id]?.updatedAt = detail.updatedAt ?? summary.updatedAt
            ledger.entries[summary.id]?.title = title
            guard current != content else { report.unchanged += 1; return }
            report.written.append(try files.writeFile(entry.path, content: content))
            ledger.entries[summary.id]?.hash = GranolaLedger.hash(content)
            return
        }

        let path = try freePath(folder: folder.name, date: date, title: title)
        report.written.append(try files.writeFile(path, content: content))
        ledger.entries[summary.id] = .init(path: path, hash: GranolaLedger.hash(content), title: title, date: date,
                                           updatedAt: detail.updatedAt ?? summary.updatedAt, importStyle: rendering.importStyle)
    }

    /// `Granola/<Folder>/<yyyy-mm-dd-title-slug>.md`, never over an existing file.
    private func freePath(folder: String, date: Date, title: String) throws -> String {
        let dir = "\(Self.rootFolder)/\(Self.folderName(folder))"
        let base = MarkdownText.slugify("\(Self.day(date, options.timeZone)) \(title)")
        var i = 1
        while true {
            let rel = "\(dir)/\(base)\(i == 1 ? "" : "-\(i)").md"
            if try files.readIfPresent(rel) == nil { return rel }
            i += 1
        }
    }

    /// Markdown link destination from the note at `from` to the library file `to`
    /// (both library-relative). Angle brackets keep spaces legal.
    static func relativeLink(from: String, to: String) -> String {
        relativeLink(fromFolder: (from as NSString).deletingLastPathComponent, to: to)
    }

    /// The same from the folder `folder` (a pasted picture's path from the note's folder).
    static func relativeLink(fromFolder folder: String, to: String) -> String {
        let fromDir = folder.split(separator: "/").map(String.init)
        let target = to.split(separator: "/").map(String.init)
        var common = 0
        while common < fromDir.count, common < target.count - 1, fromDir[common] == target[common] { common += 1 }
        let parts = Array(repeating: "..", count: fromDir.count - common) + target[common...]
        let path = parts.joined(separator: "/")
        return path.contains(" ") || path.contains("(") || path.contains(")") ? "<\(path)>" : path
    }

    // MARK: Rendering

    static func markdown(title: String, date: Date, detail: GranolaNoteDetail, transcript: [GranolaTranscriptEntry], options: Options, generatedSummary: String? = nil) -> String {
        var lines = ["# \(title)", ""]
        var meta = Self.longDate(date, options)
        let names = (detail.attendees ?? []).compactMap { $0.name?.trimmingCharacters(in: .whitespaces).nilIfEmpty }
        if !names.isEmpty { meta += " · " + names.joined(separator: ", ") }
        lines.append(meta)
        if let url = detail.webURL?.nilIfEmpty { lines.append("[Open in Granola](\(url))") }
        let summary = options.importStyle == .transcript ? ""
            : (generatedSummary ?? detail.savedSummary)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let heading = options.importStyle.flatMap { $0.usesClaude ? $0.summaryStyle.heading : nil } ?? "Summary"
        if !summary.isEmpty { lines += ["", "## " + heading, "", summary] }
        let spoken = transcript.filter { !$0.text.isEmpty }
        if options.includeTranscripts, options.importStyle?.usesClaude != true, !spoken.isEmpty {
            lines += ["", "## Transcript", ""]
            // Consecutive lines from one speaker read as one paragraph.
            var merged: [(String, String)] = []
            for e in spoken {
                if let last = merged.last, last.0 == e.speaker { merged[merged.count - 1].1 += " " + e.text }
                else { merged.append((e.speaker, e.text)) }
            }
            lines += merged.map { "**\($0.0):** \($0.1)" }.flatMap { [$0, ""] }.dropLast()
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func folderName(_ name: String) -> String {
        var n = name.replacingOccurrences(of: #"[/\\:\u0000]"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while n.hasPrefix(".") { n.removeFirst() }
        return n.isEmpty ? "Untitled folder" : String(n.prefix(120))
    }

    static func date(_ iso: String?) -> Date? {
        guard let iso else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: iso) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: iso)
    }

    static func day(_ date: Date, _ zone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    /// "Tuesday, September 22, 2026 · 3:05 PM"
    static func longDate(_ date: Date, _ options: Options) -> String {
        let f = DateFormatter()
        f.locale = options.locale
        f.timeZone = options.timeZone
        f.dateFormat = "EEEE, MMMM d, yyyy '·' h:mm a"
        return f.string(from: date)
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

extension LibraryStore: GranolaFileAccess {
    func importedMeetingPaths() -> [String: String]? {
        withAccess { SharedMeetingIndex.load(for: root)?.meetings }
    }

    func readIfPresent(_ rel: String) throws -> String? {
        do { return try read(rel).content } catch LibraryError.notFound { return nil }
    }

    func writeFile(_ rel: String, content: String) throws -> URL {
        try writeCreatingFolders(rel, content: content)
    }
}
