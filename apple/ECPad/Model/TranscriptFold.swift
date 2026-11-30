import Foundation

/// A session's full Granola transcript, kept inside its "Supporting excerpts" fold so it opens
/// collapsed with the excerpts and expands with the same chevron (`MarkdownHighlighter`): a
/// `> **Full transcript**` line, then one quote line per speaker turn (`> **Me:** …`), a blank
/// line between lines, right after the session's last excerpt. A session without excerpts gets a
/// `**Supporting excerpts**` label holding only the transcript.
///
/// Every transcript line starts with `> **`, so nothing a speaker said can start a heading, list,
/// fence, HTML block or link definition, end the quote, or reach the next line: inline marks stay
/// inside their own turn. The words are verbatim; only whitespace is normalized (and control
/// characters dropped), so a turn is always exactly one line.
///
/// The same lines are what Claude and Personal OS never see (`ranges(in:)`, `removing(from:)`):
/// they read the summary and the excerpts. Pure, platform-free and tested (`TranscriptFoldTests`).
enum TranscriptFold {
    /// The first line of a transcript part.
    static let marker = "> **Full transcript**"
    /// The fold's label line (`MarkdownHighlighter.excerptsLabel`).
    static let label = "**Supporting excerpts**"
    /// Meeting notes name the same private-source fold directly; therapy notes keep `label`.
    static let meetingLabel = "**Full transcript**"
    /// Granola's name for the other side of the room when it has none of its own.
    static let room = "Them"

    struct Turn: Equatable {
        let speaker: String
        let text: String
    }

    // MARK: Writing

    /// Consecutive entries from one speaker merged into one turn, in order; entries with no
    /// words dropped. `other` replaces Granola's "Them" (e.g. "Therapist").
    static func turns(_ entries: [GranolaTranscriptEntry], other: String = room) -> [Turn] {
        var turns: [Turn] = []
        for entry in entries {
            let text = normalized(entry.text)
            guard !text.isEmpty else { continue }
            let speaker = speakerLabel(entry.speaker, other: other)
            if let last = turns.last, last.speaker == speaker {
                turns[turns.count - 1] = Turn(speaker: speaker, text: last.text + " " + text)
            } else {
                turns.append(Turn(speaker: speaker, text: text))
            }
        }
        return turns
    }

    /// One line: every run of whitespace (line and paragraph separators included) becomes one
    /// space, control characters go, the ends are trimmed. Nothing else changes.
    static func normalized(_ text: String) -> String {
        var kept = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar.properties.generalCategory == .control && !scalar.properties.isWhitespace { continue }
            kept.append(scalar)
        }
        return String(kept).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// A plain speaker name: Markdown marks and brackets removed, one line, at most 40
    /// characters; Granola's "Them" becomes `other`; empty → "Speaker".
    static func speakerLabel(_ raw: String, other: String = room) -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines) == room ? other : raw
        let marks = "*_`[]<>#\\|".unicodeScalars
        let cleaned = normalized(String(String.UnicodeScalarView(name.unicodeScalars.filter { !marks.contains($0) })))
        var label = String(cleaned.prefix(40)).trimmingCharacters(in: .whitespaces)
        while label.hasSuffix(":") { label.removeLast() }
        label = label.trimmingCharacters(in: .whitespaces)
        return label.isEmpty ? "Speaker" : label
    }

    /// The transcript part: the marker, then `> **Speaker:** words` per turn, a blank line
    /// between lines, no trailing line break. Nil when nobody said anything.
    static func block(_ entries: [GranolaTranscriptEntry], other: String = room) -> String? {
        let turns = turns(entries, other: other)
        guard !turns.isEmpty else { return nil }
        return ([marker] + turns.map { "> **\($0.speaker):** \($0.text)" }).joined(separator: "\n\n")
    }

    /// A Claude summary body (`TranscriptSummaryEngine.render`: it ends with the excerpts) with
    /// `block` after its last excerpt, in the same fold; a body without an excerpts block at its end
    /// gets a label holding only the transcript. Ends with one line break, like the summary.
    static func appending(_ block: String, to summary: String) -> String {
        var body = summary
        while let last = body.unicodeScalars.last, CharacterSet.whitespacesAndNewlines.contains(last) {
            body.unicodeScalars.removeLast()
        }
        guard !body.isEmpty else { return label + "\n\n" + block + "\n" }
        let whole = NSRange(location: 0, length: (body as NSString).length)
        guard let place = insertion(of: block, session: whole, in: body) else { return body + "\n" }
        return (body as NSString).replacingCharacters(in: NSRange(location: place.location, length: 0), with: place.text)
    }

    /// Where `block` goes in the session `session` (UTF-16 range) of `text`, and the text to
    /// insert there: right after the last quote of the session's last excerpts block (after its
    /// label when no quote follows it), else a new label after the session's last line. One
    /// blank line separates it from the line above and from a line right below. Nil when the
    /// session already holds a transcript.
    static func insertion(of block: String, session: NSRange, in text: String) -> (location: Int, text: String)? {
        let source = text as NSString
        var lastContentEnd: Int?
        var blockEnd: Int?        // end of the last excerpts block's label or last quote
        var inExcerpts = false
        var fence: Character?
        for line in lines(of: source, in: session) {
            let trimmed = line.text.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if trimmed.hasPrefix(String(repeating: open, count: 3)) { fence = nil }
                lastContentEnd = line.end
                inExcerpts = false
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fence = trimmed.first
                lastContentEnd = line.end
                inExcerpts = false
                continue
            }
            if trimmed == marker { return nil }
            if trimmed.isEmpty { continue }
            lastContentEnd = line.end
            if trimmed == label {
                inExcerpts = true
                blockEnd = line.end
            } else if inExcerpts && isQuote(line.text) {
                blockEnd = line.end
            } else {
                inExcerpts = false
            }
        }
        if let end = blockEnd {
            return (end, around(block, at: end, in: source))
        }
        let end = lastContentEnd ?? session.location
        return (end, around(label + "\n\n" + block, at: end, in: source))
    }

    /// `body` with a blank line above it (completing an unterminated line first) and a line
    /// break after it, plus a blank line when text follows directly.
    private static func around(_ body: String, at location: Int, in source: NSString) -> String {
        let unterminated = location > 0 && !isLineBreak(source.character(at: location - 1))
        var result = (unterminated ? "\n\n" : (location > 0 ? "\n" : "")) + body + "\n"
        if location < source.length {
            let next = source.lineRange(for: NSRange(location: location, length: 0))
            if !source.substring(with: next).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result += "\n" }
        }
        return result
    }

    // MARK: Reading

    /// Each transcript part with what was added around it, in order: from the end of the last
    /// line above its blank gap (above its label too, when that label holds nothing but the
    /// transcript) to the end of its last quote line. Removing these gives the text as it was
    /// before the transcript went in. Lines inside code fences are never transcripts.
    static func ranges(in text: String) -> [NSRange] {
        let source = text as NSString
        guard source.range(of: "**Full transcript**", options: .literal).location != NSNotFound else { return [] }
        var result: [NSRange] = []
        var contentEnd = 0          // end of the last non-blank line so far
        var beforeLabel: Int?       // end of the non-blank line above the last line, when that line is a label
        var current: (start: Int, end: Int)?
        var fence: Character?
        for line in lines(of: source, in: NSRange(location: 0, length: source.length)) {
            let trimmed = line.text.trimmingCharacters(in: .whitespaces)
            if var open = current {
                if trimmed.isEmpty { continue }
                if isQuote(line.text) {
                    open.end = line.end
                    current = open
                    contentEnd = line.end
                    continue
                }
                result.append(NSRange(location: open.start, length: open.end - open.start))
                current = nil
            }
            if let open = fence {
                if trimmed.hasPrefix(String(repeating: open, count: 3)) { fence = nil }
                if !trimmed.isEmpty { beforeLabel = nil; contentEnd = line.end }
                continue
            }
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fence = trimmed.first
            } else if trimmed == marker {
                current = (beforeLabel ?? contentEnd, line.end)
                beforeLabel = nil
                contentEnd = line.end
                continue
            }
            beforeLabel = trimmed == label || trimmed == meetingLabel ? contentEnd : nil
            contentEnd = line.end
        }
        if let open = current { result.append(NSRange(location: open.start, length: open.end - open.start)) }
        return result
    }

    /// `text` without its transcript parts (`ranges(in:)`); unchanged when it has none.
    static func removing(from text: String) -> String {
        let ranges = ranges(in: text)
        guard !ranges.isEmpty else { return text }
        let result = NSMutableString(string: text)
        for range in ranges.reversed() { result.deleteCharacters(in: range) }
        return result as String
    }

    /// The parts of `range` of `text` outside every transcript part, in order (`range` itself
    /// when the text has none).
    static func included(_ range: NSRange, of text: String) -> [NSRange] {
        let excluded = ranges(in: text)
        guard !excluded.isEmpty else { return [range] }
        var result: [NSRange] = []
        var start = range.location
        for cut in excluded where NSMaxRange(cut) > start && cut.location < NSMaxRange(range) {
            if cut.location > start { result.append(NSRange(location: start, length: cut.location - start)) }
            start = max(start, NSMaxRange(cut))
        }
        if start < NSMaxRange(range) { result.append(NSRange(location: start, length: NSMaxRange(range) - start)) }
        return result
    }

    // MARK: Sessions in a note

    /// The session whose `[Open in Granola](…)` line holds `url`: from that line to the next
    /// heading (or the end). Nil when no such line is in the note.
    static func session(linkedTo url: String, in text: String, headings: [NoteHeading]? = nil) -> NSRange? {
        guard !url.isEmpty else { return nil }
        let source = text as NSString
        var from = 0
        while from < source.length {
            let found = source.range(of: url, options: .literal, range: NSRange(location: from, length: source.length - from))
            guard found.location != NSNotFound else { return nil }
            let line = source.lineRange(for: found)
            if source.substring(with: line).trimmingCharacters(in: .whitespaces).hasPrefix("[Open in Granola](") {
                let next = (headings ?? NoteOutline.headings(in: text)).first { $0.location > NSMaxRange(line) - 1 }
                let end = next.map { source.lineRange(for: NSRange(location: $0.location, length: 0)).location } ?? source.length
                return NSRange(location: line.location, length: max(0, end - line.location))
            }
            from = NSMaxRange(found)
        }
        return nil
    }

    /// True when `range` of `text` holds a transcript part's first line.
    static func hasTranscript(in range: NSRange, of text: String) -> Bool {
        let source = text as NSString
        let found = source.range(of: marker, options: .literal, range: range)
        guard found.location != NSNotFound else { return false }
        return lines(of: source, in: range).contains { $0.text.trimmingCharacters(in: .whitespaces) == marker }
    }

    // MARK: Lines

    private struct Line {
        let text: String
        /// After the line's terminator.
        let end: Int
    }

    private static func lines(of source: NSString, in range: NSRange) -> [Line] {
        var result: [Line] = []
        var start = range.location
        let limit = NSMaxRange(range)
        while start < limit {
            var lineEnd = 0
            var contentsEnd = 0
            source.getLineStart(nil, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: start, length: 0))
            let end = min(lineEnd, limit)
            result.append(Line(text: source.substring(with: NSRange(location: start, length: max(0, min(contentsEnd, end) - start))), end: end))
            start = end
        }
        return result
    }

    /// A blockquote line (up to three spaces, then `>`), as the highlighter reads it.
    private static func isQuote(_ line: String) -> Bool {
        var spaces = 0
        for character in line {
            if character == " " || character == "\t" { spaces += 1; if spaces > 3 { return false }; continue }
            return character == ">"
        }
        return false
    }

    private static func isLineBreak(_ c: unichar) -> Bool { c == 0x0A || c == 0x0D || c == 0x2028 || c == 0x2029 || c == 0x85 }
}
