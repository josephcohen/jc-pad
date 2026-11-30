import Foundation

// MARK: The record

/// Which highlights went into which note (`.ecpad/highlight-notes.json`, synced with the library,
/// never in Markdown). A new file of its own: older builds rewrite `.ecpad/highlights/*.json` and
/// book states with synthesized decoders that drop keys they don't know. A highlight written
/// once (`written`) is never written again, so a quote the owner deleted stays deleted; a source
/// keeps its note through renames (`sources`, `packages`).
struct HighlightNoteRecord: Codable, Equatable, Sendable {
    static let schema = 1
    var schema = Self.schema
    /// Source key (`HighlightNotes.sourceKey`) → its note.
    var sources: [String: Source] = [:]
    /// Package id → source key: every Mark Up copy of a note goes to the note's one file.
    var packages: [String: String] = [:]
    /// `HighlightNotes.key(packageID:id:)` → what was written for it.
    var written: [String: Entry] = [:]
    /// Projects whose Highlights page got the highlights their items had before it existed
    /// (2026-11-12; only in the projects' record, `ProjectHighlightsPage.recordPath`).
    var backfilled: [String]? = nil
    /// Projects whose Highlights page had its first-format blocks (build 145) made into excerpt
    /// boxes (2026-11-13; only in the projects' record, `ProjectHighlightsPage.migration`).
    var boxed: [String]? = nil

    struct Source: Codable, Equatable, Sendable {
        /// The note's library path (followed when it moves).
        var note: String
        var title: String
    }

    struct Entry: Codable, Equatable, Sendable {
        var source: String
        /// The note the block went into.
        var note: String
        /// The exact block (its UTF-8 bytes are what removal compares).
        var block: String
        /// The block was taken out again (or found edited) when the highlight was removed; the
        /// id stays consumed either way.
        var removed: Bool? = nil
    }

    init() {}

    private enum CodingKeys: String, CodingKey { case schema, sources, packages, written, backfilled, boxed }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schema = try values.decodeIfPresent(Int.self, forKey: .schema) ?? Self.schema
        sources = try values.decodeIfPresent([String: Source].self, forKey: .sources) ?? [:]
        packages = try values.decodeIfPresent([String: String].self, forKey: .packages) ?? [:]
        written = try values.decodeIfPresent([String: Entry].self, forKey: .written) ?? [:]
        backfilled = try values.decodeIfPresent([String].self, forKey: .backfilled)
        boxed = try values.decodeIfPresent([String].self, forKey: .boxed)
    }

    /// Every note the record knows (sources' notes and every note a block went into): kept out
    /// of Claude's reading wherever the owner moved them.
    var notePaths: Set<String> {
        Set(sources.values.map(\.note)).union(written.values.map(\.note))
    }

    /// The source a highlight belongs to: its package's known source, else its own key.
    func sourceKey(for highlight: Highlight) -> String {
        packages[highlight.packageID] ?? HighlightNotes.sourceKey(highlight)
    }

    /// A note renamed or moved (or its folder, with `descendants`): sources, blocks and note
    /// sources (`note:<path>`) follow. Pure.
    mutating func remap(from: String, to: String, descendants: Bool) {
        func moved(_ path: String) -> String { HighlightStore.remapped(path, from: from, to: to, descendants: descendants) ?? path }
        func movedKey(_ key: String) -> String {
            guard key.hasPrefix(HighlightNotes.notePrefix) else { return key }
            return HighlightNotes.notePrefix + moved(String(key.dropFirst(HighlightNotes.notePrefix.count)))
        }
        sources = Dictionary(sources.map { key, source in
            (movedKey(key), Source(note: moved(source.note), title: source.title))
        }, uniquingKeysWith: { first, _ in first })
        packages = packages.mapValues(movedKey)
        written = written.mapValues { entry in
            var entry = entry
            entry.source = movedKey(entry.source)
            entry.note = moved(entry.note)
            return entry
        }
    }
}

enum HighlightNoteStore {
    static let relativePath = ".ecpad/highlight-notes.json"

    static func url(in library: URL, relativePath: String = relativePath) -> URL { library.appendingPathComponent(relativePath) }

    /// The record; an empty one when there is none. Throws while it is still downloading, and
    /// on a file it can't read (never treated as empty: that would write everything again).
    /// `relativePath`: the projects' Highlights pages keep theirs beside it (`ProjectHighlightsPage.recordPath`).
    static func load(in library: URL, relativePath: String = relativePath,
                     isDataless: (URL) -> Bool = MaterializedFile.isDataless,
                     requestDownload: (URL) -> Void = MaterializedFile.requestDownload) throws -> HighlightNoteRecord {
        switch SharedLibraryFile.read(url(in: library, relativePath: relativePath), isDataless: isDataless, requestDownload: requestDownload) {
        case .missing: return HighlightNoteRecord()
        case .downloading: throw SharedLibraryFileError.downloading
        case .available(let data):
            let record = try JSONDecoder().decode(HighlightNoteRecord.self, from: data)
            guard record.schema == HighlightNoteRecord.schema else { throw HighlightNoteError.newerRecord }
            return record
        }
    }

    static func write(_ record: HighlightNoteRecord, in library: URL, relativePath: String = relativePath) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try SharedLibraryFile.write(encoder.encode(record), to: url(in: library, relativePath: relativePath))
    }
}

enum HighlightNoteError: LocalizedError, Equatable {
    case newerRecord
    case noteBusy
    case noteDownloading

    var errorDescription: String? {
        switch self {
        case .newerRecord: "The Highlights folder record was written by a newer EC Pad. Update EC Pad on this device."
        case .noteBusy: "The highlights note can't be changed right now."
        case .noteDownloading: "The highlights note is still downloading from iCloud."
        }
    }
}

// MARK: Notes

/// One thing to write into a source's note: its exact Markdown block and, for a highlight, the
/// record key it is written under (nil for a book's margin note, tracked by `BookState.note`).
struct HighlightNoteEntry: Equatable, Sendable {
    var key: String?
    var block: String
}

/// Highlights as Markdown in the library's `Highlights/` folder: one note per source (a note,
/// an imported document, a book), `# Highlights: <title>`, a book's author, then one quote
/// block per highlight in `BookNoteExport`'s look, appended at the end and never rewriting the
/// owner's text. Blocks are matched by their UTF-8 bytes, never `String ==` (which treats
/// canonically equivalent text as equal). Pure; tested in `HighlightNoteExportTests`.
enum HighlightNotes {
    static let folder = "Highlights"
    static let notePrefix = "note:"

    /// The note's file is in the top-level `Highlights/` folder.
    static func isInFolder(_ path: String) -> Bool { path.hasPrefix(folder + "/") }

    static func key(packageID: String, id: String) -> String { "\(packageID)/\(id)" }
    static func key(_ highlight: Highlight) -> String { key(packageID: highlight.packageID, id: highlight.id) }

    /// A highlight's source: its note, its book, or its document (package).
    static func sourceKey(_ highlight: Highlight) -> String {
        if let bookID = highlight.bookID { return "book:\(bookID)" }
        if let path = highlight.notePath { return notePrefix + path }
        return "document:\(highlight.packageID)"
    }

    static func bookSourceKey(_ bookID: String) -> String { "book:\(bookID)" }

    /// The note's first line, so it reads apart from its source in every list.
    static func heading(_ title: String) -> String { "# Highlights: \(AnnotateImport.noteTitle(title))" }

    /// A new note before its first entry: the heading and a book's author.
    static func newNote(title: String, author: String) -> String {
        var text = heading(title) + "\n"
        if !author.isEmpty { text += "\n*\(author.replacingOccurrences(of: "*", with: "\\*").replacingOccurrences(of: "_", with: "\\_"))*\n" }
        return text
    }

    /// A highlight's block: `BookNoteExport`'s quote, attributed to a book's chapter, a note's
    /// paragraph (“¶3”) or a document's page (“p. 4”), and the day it was marked.
    /// A table or a picture from a note (2026-11-12) keeps the quote look (a table renders inside
    /// the quote); a picture's path is rewritten to resolve from `Highlights/`.
    static func block(_ highlight: Highlight, dateStyle: (Date) -> String = BookNoteExport.defaultDate) -> String {
        let place: String? = highlight.isBook ? highlight.chapter
            : highlight.isDocument ? "p. \(highlight.page + 1)" : highlight.paragraphLabel
        var highlight = highlight
        if !highlight.isBook, let note = highlight.notePath, case .picture(let line) = HighlightContent(highlight.quote) {
            highlight.quote = SelectionPieces.markdown(picture: line, destination: { PictureLinks.rewrite($0, from: note, to: folder + "/note.md") })
        }
        return BookNoteExport.block(.quote(id: highlight.id, text: highlight.quote, chapter: place, date: highlight.created),
                                    dateStyle: dateStyle)
    }

    /// Highlights of one source in the order they go into its note: a book's in reading order,
    /// the rest by when they were marked, then as stored.
    static func ordered(_ highlights: [Highlight]) -> [Highlight] {
        highlights.enumerated().sorted { lhs, rhs in
            let (a, b) = (lhs.element, rhs.element)
            if a.isBook, b.isBook, let x = a.anchor, let y = b.anchor, (x.spine, x.start) != (y.spine, y.start) {
                return (x.spine, x.start) < (y.spine, y.start)
            }
            if a.created != b.created { return a.created < b.created }
            if a.page != b.page { return a.page < b.page }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    // MARK: Appending

    /// What appending `entries` to a note whose text is `text` does: the text to add at its end,
    /// the entries that text writes, and the entries already there as an exact block (recorded,
    /// not written again). Entries whose key is in `consumed` are skipped: written before, here
    /// or on another device, and perhaps deleted by the owner since.
    struct Append: Equatable {
        var addition: String
        var written: [HighlightNoteEntry]
        var found: [HighlightNoteEntry]
    }

    static func append(to text: String, entries: [HighlightNoteEntry], consumed: Set<String>) -> Append {
        var result = Append(addition: "", written: [], found: [])
        var blocks: [String] = []
        for entry in entries {
            if let key = entry.key, consumed.contains(key) { continue }
            if entry.key != nil, (contains(entry.block, in: text) || blocks.contains(where: { Data($0.utf8) == Data(entry.block.utf8) })) {
                result.found.append(entry)
                continue
            }
            blocks.append(entry.block)
            result.written.append(entry)
        }
        guard !blocks.isEmpty else { return result }
        var addition = text.hasSuffix("\n") || text.isEmpty ? "" : "\n"
        for block in blocks { addition += "\n" + block }
        result.addition = addition
        return result
    }

    // MARK: Exact blocks

    /// `block` stands in `text` as its own paragraph, byte for byte.
    static func contains(_ block: String, in text: String) -> Bool { !occurrences(of: block, in: text).isEmpty }

    /// The same in `text`'s UTF-8 bytes, read once for several blocks.
    static func contains(_ block: String, inBytes bytes: [UInt8]) -> Bool { !occurrences(of: block, inBytes: bytes).isEmpty }

    /// Where `block` stands alone in `text` (UTF-8 byte offsets): starting a line after a blank
    /// line (or the start), ending a line before a blank line (or the end), with exactly its
    /// bytes. A block the owner joined to other lines, or changed by a single byte (a different
    /// Unicode form of the same words included), is not found.
    static func occurrences(of block: String, in text: String) -> [Range<Int>] {
        occurrences(of: block, inBytes: Array(text.utf8))
    }

    static func occurrences(of block: String, inBytes bytes: [UInt8]) -> [Range<Int>] {
        let needle = Array(block.utf8)
        guard !needle.isEmpty, needle.last == 0x0A, needle.count <= bytes.count else { return [] }
        let newline: UInt8 = 0x0A
        var found: [Range<Int>] = []
        var start = 0
        while start + needle.count <= bytes.count {
            let precededByBlank = start == 0 || (bytes[start - 1] == newline && (start == 1 || bytes[start - 2] == newline))
            let end = start + needle.count
            if precededByBlank, bytes[start] == needle[0], bytes[start..<end].elementsEqual(needle),
               end == bytes.count || bytes[end] == newline {
                found.append(start..<end)
            }
            guard let next = bytes[start..<bytes.count].firstIndex(of: newline) else { break }
            start = next + 1
        }
        return found
    }

    /// The range (UTF-16, for the editor) to delete to take `block` out of `text`: its last
    /// stand-alone occurrence with the blank line before it (after it, at the very start); nil
    /// when the block isn't there byte for byte (the owner edited it: it stays).
    static func removal(of block: String, in text: String) -> NSRange? {
        guard let found = occurrences(of: block, in: text).last else { return nil }
        let count = text.utf8.count
        var lower = found.lowerBound, upper = found.upperBound
        if lower > 0 { lower -= 1 } else if upper < count { upper += 1 }
        let utf8 = text.utf8
        let from = utf8.index(utf8.startIndex, offsetBy: lower), to = utf8.index(utf8.startIndex, offsetBy: upper)
        return NSRange(from..<to, in: text)
    }

    // MARK: Paths

    /// Where a source's note goes when the record has none: the first of `Highlights/<slug>.md`,
    /// `<slug>-2.md`, … that is free (`create`), or already this source's note, found by its
    /// exact heading line when the record was lost (`adopt`); `wait` while one is downloading.
    /// Paths the record gives to other sources are skipped.
    enum Place: Equatable {
        case create(String)
        case adopt(String)
        case wait
    }

    enum Occupant: Equatable { case free, sameHeading, other, downloading }

    static func place(title: String, claimed: Set<String>, occupant: (String) -> Occupant) -> Place {
        let slug = MarkdownText.slugify(title)
        for index in 1...10_000 {
            let path = "\(folder)/\(slug)\(index == 1 ? "" : "-\(index)").md"
            guard !claimed.contains(path) else { continue }
            switch occupant(path) {
            case .free: return .create(path)
            case .sameHeading: return .adopt(path)
            case .downloading: return .wait
            case .other: continue
            }
        }
        return .wait
    }

    /// The text's first line is exactly the heading a note for `title` gets.
    static func hasHeading(_ text: String, title: String) -> Bool {
        let first = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        return Data(first.utf8) == Data(heading(title).utf8)
    }
}
