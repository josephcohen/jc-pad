import CryptoKit
import Foundation

/// A verbatim section of a note. Locations use the editor's UTF-16 coordinates.
struct AIChunk: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let path: String
    let title: String
    let location: Int
    let text: String
    /// When the passage was written (`WrittenDate.passageDay`), derived, never in the id.
    var writtenDay: String?
    /// Where the day changes inside the passage (offsets are UTF-16 into `text`; the first is 0).
    var dayRuns: [DayRun] = []

    struct DayRun: Equatable, Sendable {
        let offset: Int
        let day: String
    }
    /// Requests encode the passage itself; dates are derived metadata.
    enum CodingKeys: String, CodingKey { case id, path, title, location, text }
    /// The passage itself: its dates are derived from the note around it and its file.
    static func == (a: Self, b: Self) -> Bool {
        a.id == b.id && a.path == b.path && a.title == b.title && a.location == b.location && a.text == b.text
    }

    /// The written day at `offset` (UTF-16 into `text`).
    func day(atOffset offset: Int) -> String? {
        dayRuns.last { $0.offset <= offset }?.day ?? writtenDay
    }
    /// The written day of the first occurrence of `quote` in this passage.
    func day(of quote: String) -> String? {
        let found = (text as NSString).range(of: quote, options: .literal)
        return found.location == NSNotFound ? writtenDay : day(atOffset: found.location)
    }
}

enum AICorpus {
    /// Covers every nonblank part of every live note, retaining source order, except full
    /// transcripts in excerpts folds and Claude's session analysis (`AIMaterial.included`): Claude
    /// reads a session's summary and excerpts, never its transcript nor its own analysis as the
    /// owner's words; and image paragraphs (`NoteImages.included`).
    /// A passage never spans a left-out part, so its text is exactly the note's text at its location.
    /// The limit counts extended grapheme clusters, not bytes or model tokens.
    /// Whitespace-only sections are omitted; retained sections are never trimmed.
    /// Each passage carries its written day (`WrittenDate`): `today` resolves year-less headings.
    static func chunks(from sheets: [SheetMeta], maxCharacters: Int = 6000, today: Date? = nil) -> [AIChunk] {
        let limit = max(1, maxCharacters)
        var result: [AIChunk] = []
        for sheet in sheets where !sheet.isTrashed && sheet.contentAvailable {
            let text = sheet.content
            let marks = WrittenDate.marks(in: text, today: today)
            let fallback = WrittenDate.noteDay(text: text, title: sheet.title, created: sheet.created, modified: sheet.mtime, today: today)
            let whole = NSRange(location: 0, length: (text as NSString).length)
            for part in AIMaterial.included(whole, of: text).flatMap({ NoteImages.included($0, of: text) }) {
                let segment = part == whole ? text : (text as NSString).substring(with: part)
                var start = segment.startIndex
                var location = part.location
                while start < segment.endIndex {
                    let end = boundary(in: segment, from: start, limit: limit)
                    let body = String(segment[start..<end])
                    if body.contains(where: { !$0.isWhitespace }) {
                        // Delimit fields so different paths/offsets cannot alias by concatenation.
                        let key = "\(sheet.path)\u{0}\(location)\u{0}\(body)"
                        let id = SHA256.hash(data: Data(key.utf8)).lowercaseHex
                        let length = body.utf16.count
                        let runs = WrittenDate.runs(from: location, to: location + length, marks: marks, fallback: fallback)
                        result.append(AIChunk(id: id, path: sheet.path, title: String(sheet.title.prefix(200)), location: location, text: body,
                                              writtenDay: WrittenDate.passageDay(body, runs: runs), dayRuns: runs))
                    }
                    location += body.utf16.count
                    start = end
                }
            }
        }
        return result
    }

    /// Finds a literal occurrence closest to the hint, preferring the earlier
    /// occurrence on ties. Overlapping occurrences are considered as well.
    static func locate(quote: String, in text: String, near location: Int) -> NSRange? {
        guard !quote.isEmpty else { return nil }
        let source = text as NSString
        let hint = min(max(0, location), source.length)
        var start = 0
        var best: NSRange?
        var bestDistance = Int.max
        while start < source.length {
            let found = source.range(of: quote, options: .literal, range: NSRange(location: start, length: source.length - start))
            guard found.location != NSNotFound else { break }
            let distance = abs(found.location - hint)
            if distance < bestDistance {
                best = found
                bestDistance = distance
            }
            start = found.location + 1
        }
        return best
    }

    private static func boundary(in text: String, from start: String.Index, limit: Int) -> String.Index {
        var cursor = start
        var count = 0
        var lineEnd: String.Index?
        var paragraphEnd: String.Index?
        var afterNewline = false
        while cursor < text.endIndex && count < limit {
            let character = text[cursor]
            cursor = text.index(after: cursor)
            count += 1
            if character.isNewline {
                if count >= max(1, limit / 2) {
                    lineEnd = cursor
                    if afterNewline { paragraphEnd = cursor }
                }
                afterNewline = true
            } else if !character.isWhitespace {
                afterNewline = false
            }
        }
        if cursor == text.endIndex { return cursor }
        return paragraphEnd ?? lineEnd ?? cursor
    }
}
