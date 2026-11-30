import CoreGraphics
import CryptoKit
import Foundation
import ImageIO

// MARK: Anchors

/// A place in a book's text, independent of pages: the spine item, character offsets into its
/// text (the document's text nodes in order, as the reader's script counts them), the quoted
/// characters and a little context either side. A layout change (the Duo folding, rotation, a
/// text size) never moves it; a different edition of the text re-finds it by quote and context.
struct BookTextAnchor: Codable, Equatable, Hashable, Sendable {
    var spine: Int
    var start: Int
    var end: Int
    var quote: String
    var prefix: String
    var suffix: String

    static let contextLength = 32

    /// The anchor of `start..<end` in `text`. Pure.
    static func make(spine: Int, start: Int, end: Int, in text: String) -> BookTextAnchor {
        let characters = text as NSString
        let lower = max(0, min(start, characters.length)), upper = max(lower, min(end, characters.length))
        let before = max(0, lower - contextLength), after = min(characters.length, upper + contextLength)
        return BookTextAnchor(spine: spine, start: lower, end: upper,
                              quote: characters.substring(with: NSRange(location: lower, length: upper - lower)),
                              prefix: characters.substring(with: NSRange(location: before, length: lower - before)),
                              suffix: characters.substring(with: NSRange(location: upper, length: after - upper)))
    }
}

/// Re-finding anchors in a spine item's text. Pure; tested in `BookAnchorTests`.
enum BookAnchors {
    /// Where `anchor` is in `text` now: its offsets when the quote is still there, else the
    /// occurrence of the quote whose context matches best (nearest to the old offset on a tie),
    /// else, for a quote with its words rewrapped, a whitespace-tolerant match, else (2026-11-12,
    /// a note's words edited inside the passage) what lies between its context when most of its
    /// words are still there (`bracketed`); nil when gone. Books and notes' selection highlights
    /// share it (`NoteHighlights.resolve`).
    static func resolve(_ anchor: BookTextAnchor, in text: String) -> NSRange? {
        let characters = text as NSString
        let length = (anchor.quote as NSString).length
        if anchor.start >= 0, anchor.start + length <= characters.length,
           characters.substring(with: NSRange(location: anchor.start, length: length)) == anchor.quote {
            return NSRange(location: anchor.start, length: length)
        }
        guard !anchor.quote.isEmpty else { return nil }
        var best: (range: NSRange, score: Int, distance: Int)?
        var search = NSRange(location: 0, length: characters.length)
        while search.length > 0 {
            let found = characters.range(of: anchor.quote, options: .literal, range: search)
            guard found.location != NSNotFound else { break }
            let score = contextScore(found, anchor: anchor, in: characters)
            let distance = abs(found.location - anchor.start)
            if best == nil || score > best!.score || (score == best!.score && distance < best!.distance) {
                best = (found, score, distance)
            }
            let next = found.location + 1
            search = NSRange(location: next, length: characters.length - next)
        }
        if let best { return best.range }
        let words = anchor.quote.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }
        guard !words.isEmpty, let regex = try? NSRegularExpression(pattern: words.joined(separator: "\\s+")) else { return nil }
        if let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: characters.length))?.range { return match }
        return bracketed(anchor, in: characters)
    }

    /// Characters of context that must still stand either side of an edited passage.
    static let bracketContext = 12

    /// The passage between the anchor's context (the last `bracketContext` characters before it
    /// and the first after it, or the start / end of the text where it was), nearest its old
    /// offset, no longer than twice the quote and 64 characters more, and holding at least half of
    /// the quote's words: words typed or deleted inside a highlight keep it; a passage rewritten
    /// into other words between the same context does not.
    private static func bracketed(_ anchor: BookTextAnchor, in text: NSString) -> NSRange? {
        let prefix = anchor.prefix as NSString, suffix = anchor.suffix as NSString
        let before: String? = prefix.length >= bracketContext ? prefix.substring(from: prefix.length - bracketContext) : (anchor.start == prefix.length ? prefix as String : nil)
        let after: String = suffix.length >= bracketContext ? suffix.substring(to: bracketContext) : suffix as String
        guard let before, !(before.isEmpty && after.isEmpty) else { return nil }
        let quoteLength = (anchor.quote as NSString).length
        let span = quoteLength * 2 + 64
        var starts: [Int] = []
        if before.isEmpty { starts = [0] } else {
            var search = NSRange(location: 0, length: text.length)
            while search.length > 0 {
                let found = text.range(of: before, options: .literal, range: search)
                guard found.location != NSNotFound else { break }
                starts.append(NSMaxRange(found))
                search = NSRange(location: found.location + 1, length: text.length - found.location - 1)
            }
        }
        var best: (range: NSRange, distance: Int)?
        for start in starts {
            let end: Int
            if after.isEmpty {
                // The passage ran to the end of the text: it still must.
                guard suffix.length == 0, text.length - start <= span else { continue }
                end = text.length
            } else {
                let window = NSRange(location: start, length: min(span + (after as NSString).length, text.length - start))
                let found = text.range(of: after, options: .literal, range: window)
                guard found.location != NSNotFound else { continue }
                end = found.location
            }
            let distance = abs(start - anchor.start)
            if best == nil || distance < best!.distance { best = (NSRange(location: start, length: end - start), distance) }
        }
        guard let range = best?.range, range.length > 0 else { return nil }
        let (lower, upper) = BookReader.trimmed(range.location, NSMaxRange(range), in: text as String)
        guard upper > lower else { return nil }
        let found = NSRange(location: lower, length: upper - lower)
        return keepsMostWords(of: anchor.quote, in: text.substring(with: found)) ? found : nil
    }

    /// At least half of `quote`'s words (letters and digits, any case) are still in `text`.
    private static func keepsMostWords(of quote: String, in text: String) -> Bool {
        func words(_ s: String) -> [String] {
            s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        }
        let wanted = words(quote)
        guard !wanted.isEmpty else { return false }
        let present = Set(words(text))
        return wanted.filter(present.contains).count * 2 >= wanted.count
    }

    /// How many characters of the stored context agree with the text around `range`.
    private static func contextScore(_ range: NSRange, anchor: BookTextAnchor, in text: NSString) -> Int {
        let prefix = anchor.prefix as NSString, suffix = anchor.suffix as NSString
        var score = 0
        var index = 1
        while index <= prefix.length, range.location - index >= 0,
              text.character(at: range.location - index) == prefix.character(at: prefix.length - index) {
            score += 1; index += 1
        }
        index = 0
        while index < suffix.length, NSMaxRange(range) + index < text.length,
              text.character(at: NSMaxRange(range) + index) == suffix.character(at: index) {
            score += 1; index += 1
        }
        return score
    }
}

// MARK: State

/// Where the reader was: a spine item and the first character on its page (never a page
/// number), with the words there to re-find it.
struct BookPosition: Codable, Equatable, Sendable {
    var spine: Int
    var offset: Int
    var quote: String

    var anchor: BookTextAnchor {
        BookTextAnchor(spine: spine, start: offset, end: offset + (quote as NSString).length, quote: quote, prefix: "", suffix: "")
    }
}

/// A passage marked in a book (Pencil over the text, or a selection's Highlight).
struct BookHighlight: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var anchor: BookTextAnchor
    var chapter: String?
    var created: Date

    /// One marking's id: the same words marked again after a removal are a new highlight (a
    /// removed id never comes back, on the Highlights page or here).
    static func makeID(bookID: String, anchor: BookTextAnchor, created: Date) -> String {
        let key = "\(bookID)\u{0}\(anchor.spine)\u{0}\(anchor.start)\u{0}\(anchor.quote)\u{0}\(created.timeIntervalSinceReferenceDate)"
        return SHA256.hash(data: Data(key.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

/// A note in the margin beside a line of the book: typed text, Pencil ink, or both. The ink is
/// kept in its own stable space: x from the margin's leading edge, y from the top of the line
/// it was written beside (`anchor`), at the margin width it was written in (`width`); shown
/// again beside that line wherever the text reflows, scaled down only if the margin is narrower.
struct BookMarginNote: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: String
    var anchor: BookTextAnchor
    var chapter: String?
    var text: String?
    /// A `PKDrawing`'s data, in the note's space (top-left at the line's top, the margin's edge).
    var drawing: Data?
    var width: Double
    var height: Double
    var created: Date
    var modified: Date

    var hasInk: Bool { drawing?.isEmpty == false }
}

/// What "Create Note from Highlights" made: the note and what it already holds, so a repeat
/// appends only what is new (`BookNoteExport`).
struct BookNoteRecord: Codable, Equatable, Sendable {
    var path: String
    var exported: [String]
}

/// One book's reading state in the library: `.ecpad/books/<book id>.json`. Synced with the
/// library (iCloud), never in Markdown, never read by Library AI. Unknown keys from later builds
/// are ignored and every key but the id may be missing.
struct BookState: Codable, Equatable, Sendable {
    static let schema = 1
    var schema = Self.schema
    var bookID: String
    var title: String = ""
    var author: String = ""
    /// The library path it was last opened from.
    var path: String?
    var position: BookPosition?
    /// 0…1 through the book at `position`, for its card.
    var progress: Double?
    var highlights: [BookHighlight] = []
    var marginNotes: [BookMarginNote] = []
    /// Highlights removed (here or on the Highlights page): never brought back.
    var removed: [String] = []
    var note: BookNoteRecord?
    var opened: Date?

    init(bookID: String, title: String = "", author: String = "", path: String? = nil) {
        self.bookID = bookID
        self.title = title
        self.author = author
        self.path = path
    }

    private enum CodingKeys: String, CodingKey {
        case schema, bookID, title, author, path, position, progress, highlights, marginNotes, removed, note, opened
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schema = try values.decodeIfPresent(Int.self, forKey: .schema) ?? Self.schema
        bookID = try values.decode(String.self, forKey: .bookID)
        title = try values.decodeIfPresent(String.self, forKey: .title) ?? ""
        author = try values.decodeIfPresent(String.self, forKey: .author) ?? ""
        path = try values.decodeIfPresent(String.self, forKey: .path)
        position = try? values.decodeIfPresent(BookPosition.self, forKey: .position)
        progress = try values.decodeIfPresent(Double.self, forKey: .progress)
        highlights = (try? values.decodeIfPresent([BookHighlight].self, forKey: .highlights)) ?? []
        marginNotes = (try? values.decodeIfPresent([BookMarginNote].self, forKey: .marginNotes)) ?? []
        removed = try values.decodeIfPresent([String].self, forKey: .removed) ?? []
        note = try? values.decodeIfPresent(BookNoteRecord.self, forKey: .note)
        opened = try values.decodeIfPresent(Date.self, forKey: .opened)
    }

    /// The Highlights page's copy of this book's passages (`.ecpad/highlights/book-<id>.json`):
    /// ordinary `Highlight`s an older build can read (it lists them as a PDF it can't find).
    var mirroredHighlights: [Highlight] {
        highlights.map { highlight in
            Highlight(id: highlight.id, packageID: BookStore.highlightPackageID(bookID), notePath: nil, documentTitle: title,
                      page: highlight.anchor.spine, paragraphLabel: nil, paragraphID: nil, quote: highlight.anchor.quote,
                      created: highlight.created, bookID: bookID, bookPath: path, chapter: highlight.chapter,
                      anchor: highlight.anchor)
        }
    }
}

// MARK: Storage

/// Books' reading state in the library (`.ecpad/books/`), their highlights' mirror for the
/// Highlights page, where imported books go (`Books/`), and the unpacked copy the reader serves
/// (this device's Caches, never synced).
enum BookStore {
    static let relativeFolder = ".ecpad/books"
    /// Imported books (Import to Annotate…, Open In): an ordinary library folder, so they sync.
    static let importFolder = "Books"

    static func root(in library: URL) -> URL { library.appendingPathComponent(relativeFolder, isDirectory: true) }

    static func url(bookID: String, in root: URL) -> URL { root.appendingPathComponent("\(bookID).json") }

    static func highlightPackageID(_ bookID: String) -> String { "book-\(bookID)" }

    static func isBookFile(_ name: String) -> Bool { name.lowercased().hasSuffix(".epub") }

    /// The book's state; nil when there is none. Throws while it is still downloading.
    static func load(bookID: String, in root: URL,
                     isDataless: (URL) -> Bool = MaterializedFile.isDataless,
                     requestDownload: (URL) -> Void = MaterializedFile.requestDownload) throws -> BookState? {
        switch SharedLibraryFile.read(url(bookID: bookID, in: root), isDataless: isDataless, requestDownload: requestDownload) {
        case .missing: return nil
        case .downloading: throw SharedLibraryFileError.downloading
        case .available(let data): return decode(data)
        }
    }

    /// Every readable state (cards show progress); files still in iCloud are asked for and skipped.
    static func all(in root: URL) -> [BookState] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.sorted().compactMap { name in
            if name.hasPrefix("."), name.hasSuffix(".json.icloud") {
                MaterializedFile.requestDownload(root.appendingPathComponent(String(name.dropFirst().dropLast(".icloud".count))))
                return nil
            }
            guard name.hasSuffix(".json"), !name.hasPrefix("."),
                  case .available(let data) = SharedLibraryFile.read(root.appendingPathComponent(name)) else { return nil }
            return decode(data)
        }
    }

    static func write(_ state: BookState, in root: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try SharedLibraryFile.write(encoder.encode(state), to: url(bookID: state.bookID, in: root))
    }

    static func decode(_ data: Data) -> BookState? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let state = try? decoder.decode(BookState.self, from: data), state.schema == BookState.schema else { return nil }
        return state
    }

    /// Writes the book's highlights where the Highlights page reads them, keeping what was
    /// removed there; returns the ids removed there (an older build's page can remove too) and
    /// the write, if anything changed (`HighlightStore.write`). A passage the file has and this
    /// state lacks stays unless the state removed it (`removed`: tapped, undone, joined into
    /// another): a device whose state is behind never drops another device's highlight.
    @discardableResult
    static func mirror(_ state: BookState, highlightsRoot: URL) throws -> (removed: [String], write: HighlightWrite?) {
        let packageID = highlightPackageID(state.bookID)
        let existing = try? HighlightStore.load(packageID: packageID, in: highlightsRoot)
        let removed = existing?.removed ?? []
        let tombstones = Set(state.removed)
        var file = HighlightStore.merged(existing, found: state.mirroredHighlights, packageID: packageID, replacing: false)
        file.highlights.removeAll { tombstones.contains($0.id) }
        guard existing != nil || !state.highlights.isEmpty, file != existing else { return (removed, nil) }
        return (removed, try HighlightStore.write(file, replacing: existing, in: highlightsRoot))
    }

    // MARK: Unpacked copies

    /// This device's unpacked copy of the book at `source`: `Caches/Books/<book id>/<stamp>/`,
    /// unpacked again only when the file changes (its size and date name the stamp).
    static func unpackedFolder(bookID: String, source: URL, caches: URL) -> URL {
        let attributes = try? FileManager.default.attributesOfItem(atPath: source.path)
        let size = (attributes?[.size] as? Int) ?? 0
        let date = (attributes?[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
        let stamp = SHA256.hash(data: Data("\(source.lastPathComponent)\u{0}\(size)\u{0}\(date)".utf8)).prefix(6)
            .map { String(format: "%02x", $0) }.joined()
        return caches.appendingPathComponent("Books/\(bookID)/\(stamp)", isDirectory: true)
    }

    static var cachesFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    }

    /// Parses the book at `url` and unpacks it for the reader (a folder book is read in place).
    /// Off the main actor.
    static func prepare(_ url: URL, caches: URL = cachesFolder) throws -> (book: EPUBBook, folder: URL) {
        let book = try EPUBParser.parse(url: url)
        var isFolder: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue { return (book, url) }
        let folder = unpackedFolder(bookID: book.bookID, source: url, caches: caches)
        let done = folder.appendingPathComponent(".unpacked")
        if !FileManager.default.fileExists(atPath: done.path) {
            let parent = folder.deletingLastPathComponent()
            try? FileManager.default.removeItem(at: parent)   // older copies of this book
            do {
                try ZipArchive(url: url).extract(to: folder)
            } catch let failure as ZipArchive.Failure {
                try? FileManager.default.removeItem(at: parent)
                throw EPUBError.from(failure)
            }
            FileManager.default.createFile(atPath: done.path, contents: Data())
        }
        return (book, folder)
    }

    /// A file name for an imported book: its title, made safe, `.epub`.
    static func importName(title: String, fallback: String) -> String {
        let cleaned = title.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>\n\r\t")).joined(separator: " ")
            .collapsingWhitespace
        let base = cleaned.isEmpty ? fallback : String(cleaned.prefix(120))
        return base + ".epub"
    }
}

// MARK: Cards

/// What a book's card shows, read once per file version off the main actor and kept in memory:
/// title, author, cover thumbnail and the book's id (its progress comes from its state).
struct BookCardInfo: Sendable {
    var bookID: String
    var title: String
    var author: String
    var cover: CGImage?
    var error: String?
}

actor BookCatalog {
    static let shared = BookCatalog()
    private var cache: [String: BookCardInfo] = [:]

    func info(_ url: URL, modified: Date?, thumbnailHeight: CGFloat) -> BookCardInfo {
        let key = "\(url.path)|\(modified?.timeIntervalSinceReferenceDate ?? 0)"
        if let cached = cache[key] { return cached }
        let info = Self.read(url, thumbnailHeight: thumbnailHeight)
        cache[key] = info
        return info
    }

    static func read(_ url: URL, thumbnailHeight: CGFloat) -> BookCardInfo {
        let fallback = url.deletingPathExtension().lastPathComponent
        do {
            var isFolder: ObjCBool = false
            let source: EPUBSource
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue {
                source = EPUBFolder(root: url)
            } else {
                source = try ZipArchive(url: url)
            }
            let book = try EPUBParser.parse(source, fallbackTitle: fallback)
            var cover: CGImage?
            if let path = book.coverPath, let data = try? source.read(path),
               let image = CGImageSourceCreateWithData(data as CFData, nil) {
                let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                kCGImageSourceThumbnailMaxPixelSize: Int(thumbnailHeight * 3),
                                                kCGImageSourceCreateThumbnailWithTransform: true]
                cover = CGImageSourceCreateThumbnailAtIndex(image, 0, options as CFDictionary)
            }
            return BookCardInfo(bookID: book.bookID, title: book.title, author: book.author, cover: cover)
        } catch {
            return BookCardInfo(bookID: "", title: fallback, author: "", cover: nil, error: error.localizedDescription)
        }
    }
}
