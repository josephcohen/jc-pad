import CryptoKit
import Foundation
import OSLog

/// What became of each Read Later item, shared by every device that opens the library:
/// `<library>/.ecpad/read-later.json` (hidden state, synced with the notes, never in note text).
/// Keyed by the Personal OS item id, so a second Mac (or a reinstall) adopts what is there instead
/// of importing it twice. An item with no article text yet waits in `waiting` and is asked for
/// again a few times (`Waiting`); an imported note is never written again.
struct ReadLaterLedger: Codable, Equatable, Sendable {
    static let fileName = "read-later.json"

    struct Entry: Codable, Equatable, Sendable {
        /// The note's library path (follows moves: `remap`, and `ReadLaterSync`'s reconcile).
        var path: String
        var savedAt: Date
        /// SHA-256 of the note as it was written (or adopted): tells our file from another.
        var hash: String
        /// The original article's address, the one thing an edited note still shares with ours.
        var url: String?
        /// Deleted or trashed by the owner: never imported again.
        var tombstone: Bool?
        /// Listed in the Read Later project once (by any device): never listed again, so an
        /// article the owner takes off the project stays off.
        var listed: Bool?

        var isTombstoned: Bool { tombstone == true }
        var isListed: Bool { listed == true }
    }

    /// The Read Later project the sync made (or adopted): recorded once, so it is never made
    /// again, not even after the owner deletes it.
    struct ProjectRecord: Codable, Equatable, Sendable {
        /// `Projects/<name>` (follows a rename: `remap`).
        var folder: String
        var createdAt: Date
        /// Seen gone (deleted or trashed by the owner); cleared if it comes back (Put Back).
        var removed: Bool?

        var isRemoved: Bool { removed == true }
    }

    /// An item Personal OS saved without the article's text: retried after 15 min, then twice as
    /// long each time (at most a day), and given up after `maxAttempts`.
    struct Waiting: Codable, Equatable, Sendable {
        static let maxAttempts = 8
        var attempts: Int
        var lastTried: Date

        var gaveUp: Bool { attempts >= Self.maxAttempts }
        func isDue(_ now: Date) -> Bool { !gaveUp && now >= lastTried.addingTimeInterval(Self.spacing(after: attempts)) }
        static func spacing(after attempts: Int) -> TimeInterval {
            min(15 * 60 * pow(2, Double(max(attempts, 1) - 1)), 24 * 60 * 60)
        }
    }

    var items: [String: Entry] = [:]
    var waiting: [String: Waiting] = [:]
    var project: ProjectRecord?

    init(items: [String: Entry] = [:], waiting: [String: Waiting] = [:], project: ProjectRecord? = nil) {
        self.items = items
        self.waiting = waiting
        self.project = project
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([String: Entry].self, forKey: .items) ?? [:]
        waiting = try c.decodeIfPresent([String: Waiting].self, forKey: .waiting) ?? [:]
        project = try c.decodeIfPresent(ProjectRecord.self, forKey: .project)
    }

    /// Paths of imported notes still in the library (not tombstoned).
    var livePaths: Set<String> { Set(items.values.filter { !$0.isTombstoned }.map(\.path)) }

    static func url(for library: URL) -> URL {
        library.appendingPathComponent(SharedInsights.folderName, isDirectory: true).appendingPathComponent(fileName)
    }

    /// Nil while iCloud is still downloading it: the sync waits for its next run.
    static func load(for library: URL) -> ReadLaterLedger? {
        switch SharedLibraryFile.read(url(for: library)) {
        case .available(let data): return (try? decoder().decode(ReadLaterLedger.self, from: data)) ?? ReadLaterLedger()
        case .missing: return ReadLaterLedger()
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
    static func update(for library: URL, _ change: (inout ReadLaterLedger) -> Void) throws -> ReadLaterLedger {
        guard var ledger = load(for: library) else { throw SharedLibraryFileError.downloading }
        let before = ledger
        change(&ledger)
        if ledger != before { try ledger.save(for: library) }
        return ledger
    }

    /// A note (or folder) moved or trashed in EC Pad, on any device: its entry follows, and so does
    /// the project (a rename).
    mutating func remap(from: String, to: String, descendants: Bool) {
        for (id, entry) in items where entry.path == from || (descendants && entry.path.hasPrefix(from + "/")) {
            items[id]?.path = to + entry.path.dropFirst(from.count)
        }
        if let folder = project?.folder, folder == from || (descendants && folder.hasPrefix(from + "/")) {
            project?.folder = to + folder.dropFirst(from.count)
        }
    }

    /// Imported articles still live and never listed in the project, oldest saved first.
    var unlisted: [(id: String, entry: Entry)] {
        items.filter { !$0.value.isTombstoned && !$0.value.isListed && !$0.value.path.hasPrefix(GroupID.trash + "/") }
            .sorted { $0.value.savedAt == $1.value.savedAt ? $0.key < $1.key : $0.value.savedAt < $1.value.savedAt }
            .map { (id: $0.key, entry: $0.value) }
    }

    static func hash(_ content: String) -> String {
        SHA256.hash(data: Data(content.utf8)).lowercaseHex
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// How an article reads as a note: `# Title`, one line of byline · site · the original link ·
/// saved date, then the article. Plain Markdown; the Personal OS id is never in it.
enum ReadLaterNote {
    /// The top-level library folder every article lands in.
    static let folder = "Read Later"

    static func isInFolder(_ path: String) -> Bool { path.hasPrefix(folder + "/") }

    static func markdown(_ article: ReadLaterArticle, timeZone: TimeZone = .current) -> String {
        let title = self.title(article)
        let byline = oneLine(article.byline, limit: 120)
        var meta = [byline]
        if let site = oneLine(article.siteName, limit: 80), site.caseInsensitiveCompare(byline ?? "") != .orderedSame {
            meta.append(site)
        }
        meta.append(originalLink(article.url))
        meta.append("Saved " + savedDate(article.savedAt, timeZone))
        let body = bodyWithoutTitle(article.markdown, title: title)
        return "# \(title)\n\n\(meta.compactMap { $0 }.joined(separator: " · "))\n\n\(body)\n"
    }

    /// `[Original](<url>)`: the one line an edited note keeps that names its article.
    static func originalLink(_ url: String) -> String { "[Original](\(linkDestination(url)))" }

    /// True when `content` is the note this sync made for the article at `url` (edited or not).
    static func identifies(_ content: String, url: String) -> Bool {
        content.hasPrefix("# ") && content.contains(originalLink(url))
    }

    /// The note's title: the article's, else its host, on one line.
    static func title(_ article: ReadLaterArticle) -> String {
        if let title = oneLine(article.title, limit: 300), title != article.url { return title }
        return URL(string: article.url)?.host ?? "Untitled article"
    }

    /// A readable file name from the title: no path separators, control characters or leading
    /// dots, at most 100 characters.
    static func fileName(_ title: String) -> String {
        let unsafe = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))
        let words = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var clean = String(String.UnicodeScalarView(words.unicodeScalars.map { unsafe.contains($0) ? "-" : $0 }))
        while clean.hasPrefix(".") { clean.removeFirst() }
        clean = String(clean.prefix(100))
        while let last = clean.last, last == "." || last == " " { clean.removeLast() }
        return clean.isEmpty ? "Untitled article" : clean
    }

    /// `Read Later/<name>.md`, `Read Later/<name> 2.md`, …
    static func path(_ name: String, _ index: Int) -> String {
        "\(folder)/\(name)\(index == 1 ? "" : " \(index)").md"
    }

    /// Spaces and parentheses encoded, so the editor's link never ends early.
    static func linkDestination(_ url: String) -> String {
        url.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "%20")
            .replacingOccurrences(of: "(", with: "%28")
            .replacingOccurrences(of: ")", with: "%29")
    }

    /// The article without a first heading that repeats the title (Personal OS keeps the page's own).
    static func bodyWithoutTitle(_ markdown: String, title: String) -> String {
        var lines = markdown.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        if let first = lines.first, let heading = first.range(of: #"^#{1,6}[ \t]+"#, options: .regularExpression),
           oneLine(String(first[heading.upperBound...]), limit: 300)?.caseInsensitiveCompare(title) == .orderedSame {
            lines.removeFirst()
            while lines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeFirst() }
        }
        return lines.joined(separator: "\n")
    }

    static func savedDate(_ date: Date, _ zone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = "MMMM d, yyyy"
        return f.string(from: date)
    }

    private static func oneLine(_ text: String?, limit: Int) -> String? {
        guard let text else { return nil }
        let line = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return line.isEmpty ? nil : String(line.prefix(limit))
    }
}

/// File access the sync needs; `LibraryStore` provides it with coordinated writes.
protocol ReadLaterFiles: Sendable {
    func presence(_ rel: String) -> LibraryStore.NotePresence
    func readIfPresent(_ rel: String) throws -> String?
    /// Writes (creating folders), returning the file URL.
    func writeFile(_ rel: String, content: String) throws -> URL
    /// Nil while the shared ledger is downloading.
    func readLaterLedger() -> ReadLaterLedger?
    @discardableResult
    func updateReadLaterLedger(_ change: (inout ReadLaterLedger) -> Void) throws -> ReadLaterLedger
}

extension LibraryStore: ReadLaterFiles {
    func presence(_ rel: String) -> NotePresence { notePresence(rel) }

    func readLaterLedger() -> ReadLaterLedger? {
        withAccess { ReadLaterLedger.load(for: root) }
    }

    @discardableResult
    func updateReadLaterLedger(_ change: (inout ReadLaterLedger) -> Void) throws -> ReadLaterLedger {
        try withAccess { try ReadLaterLedger.update(for: root, change) }
    }
}

/// One-way Personal OS Read Later -> library import (Mac only; iCloud carries the notes to the
/// iPhone and iPad). Every unarchived item becomes one note in `Read Later/`, once: the shared
/// ledger names it from then on. A note is never written twice, so the owner's edits, highlights
/// and Mark Up stay; a deleted or trashed note is tombstoned and never brought back; a note moved
/// outside EC Pad is followed when exactly one same-named note is ours. Nothing goes back to
/// Personal OS. Logs counts and error kinds only (`read-later-sync`), never titles or text.
struct ReadLaterSync: Sendable {
    static let log = Logger(subsystem: "com.eddie.ecpad", category: "read-later-sync")

    struct Report: Equatable, Sendable {
        var listed = 0
        /// Library paths of the notes written this run.
        var written: [String] = []
        /// Notes already in the library (another device's write) taken into the ledger.
        var adopted = 0
        var tombstoned = 0
        var moved = 0
        /// Items with no article text yet, retried later.
        var waiting = 0
        var gaveUp = 0
        var archived = 0
        /// Articles the ledger has imported, all told.
        var imported = 0
    }

    let transport: any ReadLaterTransport
    let token: String
    let files: any ReadLaterFiles
    var timeZone: TimeZone = .current
    /// A runaway cursor never pages forever.
    var maxPages = 500

    /// Nil when the shared ledger is still downloading (nothing was done). `libraryPaths` is the
    /// last scan: a note that left its path is only reconciled when the scan agrees it is gone.
    /// `canContinue` is asked before each request and write; `didWrite` hears each new note.
    func run(libraryPaths: (live: Set<String>, trash: Set<String>)?, now: Date = Date(),
             canContinue: @escaping @Sendable () async -> Bool = { true },
             didWrite: @escaping @Sendable (String) async -> Void = { _ in }) async throws -> Report? {
        guard var ledger = files.readLaterLedger() else {
            Self.log.notice("Read Later sync waiting: the shared ledger is still downloading.")
            return nil
        }
        var report = Report()
        try reconcile(&ledger, libraryPaths: libraryPaths, report: &report)

        // The whole unarchived queue, newest first.
        var listed: [ReadLaterSummary] = []
        var cursor: String?
        var cursors = Set<String>()
        var pages = 0
        repeat {
            guard await canContinue() else { return report }
            let page = try await transport.items(cursor: cursor, token: token)
            listed += page.items
            pages += 1
            cursor = page.nextCursor
            if let next = cursor, !cursors.insert(next).inserted { throw PersonalOSCaptureError.response }
        } while cursor != nil && pages < maxPages
        var seen = Set<String>()
        listed = listed.filter { seen.insert($0.id).inserted }
        report.listed = listed.count

        for summary in listed {
            if ledger.items[summary.id] != nil { continue }
            if let waiting = ledger.waiting[summary.id] {
                if waiting.gaveUp { continue }
                if !waiting.isDue(now) { report.waiting += 1; continue }
            }
            guard ReadLaterAPI.isWellFormedID(summary.id) else {
                Self.log.error("Read Later item skipped: its id is not a Personal OS id; no request made.")
                continue
            }
            guard await canContinue() else { break }
            let article: ReadLaterArticle
            do { article = try await transport.item(id: summary.id, token: token) }
            catch PersonalOSCaptureError.status(404) { continue }   // removed since the list
            if article.archivedAt != nil { report.archived += 1; continue }
            if article.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let attempts = (ledger.waiting[summary.id]?.attempts ?? 0) + 1
                let waiting = ReadLaterLedger.Waiting(attempts: attempts, lastTried: now)
                try files.updateReadLaterLedger { $0.waiting[summary.id] = waiting }
                ledger.waiting[summary.id] = waiting
                if waiting.gaveUp {
                    report.gaveUp += 1
                    Self.log.notice("Read Later item has no article text after \(attempts, privacy: .public) tries; giving up, no note written.")
                } else {
                    report.waiting += 1
                    Self.log.notice("Read Later item has no article text yet (try \(attempts, privacy: .public) of \(ReadLaterLedger.Waiting.maxAttempts, privacy: .public)); no note written.")
                }
                continue
            }
            // Another device may have imported it while this run listed and fetched.
            guard let fresh = files.readLaterLedger() else { throw SharedLibraryFileError.downloading }
            if fresh.items[summary.id] != nil { ledger = fresh; continue }
            guard await canContinue() else { break }
            let entry: ReadLaterLedger.Entry
            switch try place(article, ledger: fresh) {
            case .adopt(let path, let content):
                entry = .init(path: path, savedAt: article.savedAt, hash: ReadLaterLedger.hash(content), url: article.url)
                report.adopted += 1
            case .write(let path):
                let content = ReadLaterNote.markdown(article, timeZone: timeZone)
                _ = try files.writeFile(path, content: content)
                entry = .init(path: path, savedAt: article.savedAt, hash: ReadLaterLedger.hash(content), url: article.url)
                report.written.append(path)
                await didWrite(path)
            }
            ledger = try files.updateReadLaterLedger {
                $0.items[summary.id] = entry
                $0.waiting[summary.id] = nil
            }
        }
        report.imported = ledger.items.count
        return report
    }

    private enum Placement { case write(String), adopt(String, content: String) }

    /// The first free `Read Later/<title>[ n].md`, or a note already there that is this article's
    /// (another device wrote it before its ledger arrived) and no other entry owns.
    private func place(_ article: ReadLaterArticle, ledger: ReadLaterLedger) throws -> Placement {
        let name = ReadLaterNote.fileName(ReadLaterNote.title(article))
        let owned = Set(ledger.items.values.map(\.path))
        var index = 1
        while true {
            let path = ReadLaterNote.path(name, index)
            index += 1
            switch files.presence(path) {
            case .absent: return .write(path)
            case .downloading: continue
            case .present:
                guard !owned.contains(path), let content = try files.readIfPresent(path) else { continue }
                if ReadLaterNote.identifies(content, url: article.url) { return .adopt(path, content: content) }
            }
        }
    }

    /// Imported notes that left their path: a unique same-named note of ours is followed; one the
    /// owner deleted or trashed is tombstoned. A note iCloud is still downloading, or one the last
    /// scan still lists, waits for the next run.
    private func reconcile(_ ledger: inout ReadLaterLedger, libraryPaths: (live: Set<String>, trash: Set<String>)?,
                           report: inout Report) throws {
        var changes: [String: ReadLaterLedger.Entry] = [:]
        let claimed = ledger.livePaths
        for (id, entry) in ledger.items.sorted(by: { $0.key < $1.key }) where !entry.isTombstoned {
            var next = entry
            if entry.path.hasPrefix(GroupID.trash + "/") {
                next.tombstone = true
            } else {
                switch files.presence(entry.path) {
                case .present, .downloading: continue
                case .absent:
                    if libraryPaths?.live.contains(entry.path) == true { continue }
                    let name = (entry.path as NSString).lastPathComponent
                    let ours = (libraryPaths?.live ?? []).filter { candidate in
                        guard candidate != entry.path, !claimed.contains(candidate),
                              (candidate as NSString).lastPathComponent == name,
                              files.presence(candidate) == .present,
                              let content = try? files.readIfPresent(candidate) else { return false }
                        return ReadLaterLedger.hash(content) == entry.hash
                            || entry.url.map { ReadLaterNote.identifies(content, url: $0) } == true
                    }
                    if ours.count == 1, let moved = ours.first {
                        next.path = moved
                    } else if ours.count > 1 {
                        Self.log.notice("Read Later note moved to one of \(ours.count, privacy: .public) same-named notes; waiting.")
                        continue
                    } else {
                        next.tombstone = true
                    }
                }
            }
            changes[id] = next
            if next.isTombstoned { report.tombstoned += 1 } else { report.moved += 1 }
        }
        guard !changes.isEmpty else { return }
        ledger = try files.updateReadLaterLedger { shared in
            for (id, entry) in changes { shared.items[id] = entry }
        }
    }
}
