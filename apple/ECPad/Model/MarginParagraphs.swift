import CryptoKit
import Foundation

/// A paragraph Claude may comment on beside the text (`MarginParagraphs.split`).
struct MarginParagraph: Equatable, Sendable {
    /// `SHA256(path + "\0" + normalized text)`: no offsets, so an edit elsewhere keeps it.
    let id: String
    /// Where the paragraph is in the note's text (UTF-16), from its first character to the
    /// end of its last line (no newline).
    let range: NSRange
    let text: String
}

/// What the editor shows: one comment beside the paragraph at `range` (Mac margin overlay).
struct MarginNote: Equatable, Sendable {
    let id: String
    let range: NSRange
    let comment: String
}

/// What a click on a margin note reports: the paragraph as it reads now, and the comment.
struct MarginConversation: Sendable {
    let paragraphID: String
    let range: NSRange
    let paragraph: String
    let comment: String
}

/// The note's commentable paragraphs: blank-line blocks of the writer's prose. Full
/// transcripts never count (`TranscriptFold.included`), nor do headings, fenced code, a
/// session's `[Open in Granola](…)` line or blocks under `minimumWords` words. Pure,
/// platform-free and tested (`MarginParagraphsTests`).
enum MarginParagraphs {
    static let minimumWords = 12
    static let granolaLinkPrefix = "[Open in Granola]("

    /// `minimumWords` 1 and `headings` (each ATX heading its own block) give every block of the
    /// note, as Polish's questions and margin threads anchor to them.
    static func split(_ text: String, path: String, minimumWords: Int = minimumWords, headings: Bool = false) -> [MarginParagraph] {
        let source = text as NSString
        let whole = NSRange(location: 0, length: source.length)
        var result: [MarginParagraph] = []
        var fence: Character?
        for part in TranscriptFold.included(whole, of: text) {
            let partEnd = NSMaxRange(part)
            var block: (start: Int, end: Int)?
            func flush() {
                guard let open = block else { return }
                block = nil
                let range = NSRange(location: open.start, length: open.end - open.start)
                let body = source.substring(with: range)
                guard JournalTitles.wordCount(body) >= max(1, minimumWords) else { return }
                result.append(MarginParagraph(id: id(path: path, text: body), range: range, text: body))
            }
            var lineStart = part.location
            while lineStart < partEnd {
                var next = 0
                var end = 0
                source.getLineStart(nil, end: &next, contentsEnd: &end, for: NSRange(location: lineStart, length: 0))
                end = min(end, partEnd)
                next = max(min(next, partEnd), lineStart + 1)
                defer { lineStart = next }
                let trimmed = source.substring(with: NSRange(location: lineStart, length: end - lineStart))
                    .trimmingCharacters(in: .whitespaces)
                if let open = fence {
                    if trimmed.hasPrefix(String(repeating: open, count: 3)) { fence = nil }
                    flush()
                    continue
                }
                if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                    fence = trimmed.first
                    flush()
                    continue
                }
                if trimmed.isEmpty || isHeading(trimmed) || trimmed.hasPrefix(granolaLinkPrefix) {
                    flush()
                    if headings, isHeading(trimmed) {
                        block = (lineStart, end)
                        flush()
                    }
                    continue
                }
                if let open = block { block = (open.start, end) } else { block = (lineStart, end) }
            }
            flush()
        }
        return result
    }

    /// Where paragraph `id` is now (its first match; nil when its words changed or it is gone).
    static func locate(_ id: String, in text: String, path: String) -> NSRange? {
        split(text, path: path).first { $0.id == id }?.range
    }

    /// Every block of the note (any length, headings their own), as threads and Polish see them.
    static func blocks(_ text: String, path: String) -> [MarginParagraph] {
        split(text, path: path, minimumWords: 1, headings: true)
    }

    /// The block holding character `location` (the one ending there counts: a caret after its
    /// last word), or nil (a blank line, a fence, a transcript).
    static func block(at location: Int, in text: String, path: String) -> MarginParagraph? {
        blocks(text, path: path).first { NSLocationInRange(location, $0.range) || NSMaxRange($0.range) == location }
    }

    /// Lowercase words joined by single spaces: case, whitespace and punctuation never change an id.
    static func normalized(_ s: String) -> String {
        JournalTitles.normalized(s)
    }

    static func id(path: String, text: String) -> String {
        let key = "\(path)\u{0}\(normalized(text))"
        return SHA256.hash(data: Data(key.utf8)).lowercaseHex
    }

    /// An ATX heading line (already trimmed): 1–6 `#`, then a space or the end of the line.
    private static func isHeading(_ trimmed: String) -> Bool {
        let hashes = trimmed.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return false }
        let rest = trimmed.dropFirst(hashes)
        return rest.isEmpty || rest.first == " " || rest.first == "\t"
    }

    /// `range` after the characters at `replaced` became `length` new ones: shifted when the
    /// edit is before it, stretched when the edit is inside it, unchanged when it is after.
    static func shift(_ range: NSRange, replacing replaced: NSRange, with length: Int) -> NSRange {
        let delta = length - replaced.length
        if NSMaxRange(replaced) <= range.location {
            return NSRange(location: max(0, range.location + delta), length: range.length)
        }
        if replaced.location >= NSMaxRange(range) { return range }
        let start = replaced.location < range.location ? replaced.location + length : range.location
        let end = NSMaxRange(replaced) >= NSMaxRange(range) ? replaced.location + length : NSMaxRange(range) + delta
        return NSRange(location: start, length: max(0, end - start))
    }
}
