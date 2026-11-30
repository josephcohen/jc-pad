import Foundation

/// A selection in a note's Markdown cut into what it holds, in document order (2026-11-12; Eddie:
/// "make sure that i am able to actually highlight a chart or table"): prose, table rows and
/// pictures, each written back as proper Markdown, never one mangled quote. Highlight makes one
/// highlight per piece; Add to… and Copy write each piece. A table is cut by whole rows (the
/// header and its separator always go with them; every body row, or none, is the whole table);
/// cells are not cut. Pure; tested in `SelectionPiecesTests`.
enum SelectionPieces {
    enum Kind: Equatable { case prose, table, picture }

    struct Piece: Equatable {
        var kind: Kind
        /// The characters it stands for in the note: prose as selected (blanks trimmed; whole
        /// paragraphs from their first line's start, hidden markers included); a table's
        /// selected body rows' lines, or the whole table; a picture's line.
        var range: NSRange
        /// A table's header and separator lines and its selected body rows' lines (all of them: `wholeTable`).
        var tableHeader: [String] = []
        var tableRows: [String] = []
        var wholeTable = false
        /// A picture's alt text and destination as written.
        var picture: NoteImages.Line?
    }

    /// The pieces of `selection` (a caret inside a table or on a picture: that whole block).
    static func pieces(_ selection: NSRange, in text: String) -> [Piece] {
        let ns = text as NSString
        let length = ns.length
        let tables = MarkdownTables.blocks(in: text)
        let images = NoteImages.lines(in: text)
        let lower = max(0, min(selection.location, length)), upper = max(lower, min(NSMaxRange(selection), length))
        if lower == upper {
            if let table = tables.first(where: { NSLocationInRange(lower, $0.range) || lower == NSMaxRange($0.range) }) {
                return [tablePiece(table, rows: nil, in: ns)]
            }
            if let image = images.first(where: { NSLocationInRange(lower, $0.range) || lower == NSMaxRange($0.range) }) {
                return [Piece(kind: .picture, range: image.range, picture: image.line)]
            }
            return []
        }
        var pieces: [Piece] = []
        var prose: NSRange?
        func flushProse() {
            guard let range = prose, let trimmed = NoteHighlights.trimmed(range, in: ns) else { prose = nil; return }
            pieces.append(Piece(kind: .prose, range: wholeParagraphs(trimmed, in: ns) ?? trimmed))
            prose = nil
        }
        var cursor = lower
        while cursor < upper {
            if let table = tables.first(where: { NSLocationInRange(cursor, $0.range) }) {
                flushProse()
                let rows = bodyRows(of: table, touching: NSRange(location: cursor, length: min(upper, NSMaxRange(table.range)) - cursor), in: ns)
                pieces.append(tablePiece(table, rows: rows, in: ns))
                cursor = NSMaxRange(table.range)
                continue
            }
            if let image = images.first(where: { NSLocationInRange(cursor, $0.range) }) {
                flushProse()
                pieces.append(Piece(kind: .picture, range: image.range, picture: image.line))
                cursor = NSMaxRange(image.range)
                continue
            }
            let next = ([upper] + tables.map(\.range.location) + images.map(\.range.location)).filter { $0 > cursor }.min() ?? upper
            let span = NSRange(location: cursor, length: next - cursor)
            prose = prose.map { NSUnionRange($0, span) } ?? span
            cursor = next
        }
        flushProse()
        return pieces
    }

    /// The piece as Markdown: whole paragraphs as written, part of one as a `>` quote, a table's
    /// header, separator and rows, a picture's line with its destination as `destination` gives it.
    /// `quotesParts`: part of a paragraph as a `>` quote (Copy); false inside an excerpt box, which
    /// already marks the words as quoted (Add to…).
    static func markdown(_ piece: Piece, in text: String, destination: (String) -> String = { $0 }, quotesParts: Bool = true) -> String {
        ExcerptBox.withoutHighlightMarkers(rawMarkdown(piece, in: text, destination: destination, quotesParts: quotesParts))
    }

    private static func rawMarkdown(_ piece: Piece, in text: String, destination: (String) -> String, quotesParts: Bool) -> String {
        let ns = text as NSString
        switch piece.kind {
        case .prose:
            // Paragraph by paragraph: a whole one as written, part of one as a quote.
            return paragraphs(of: piece.range, in: ns).map { paragraph -> String in
                if let whole = wholeParagraphs(paragraph, in: ns) { return ns.substring(with: whole) }
                guard quotesParts else { return ns.substring(with: paragraph) }
                return ns.substring(with: paragraph).components(separatedBy: "\n")
                    .map { $0.trimmingCharacters(in: .whitespaces).isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")
            }.joined(separator: "\n\n")
        case .table:
            return (piece.tableHeader + piece.tableRows).joined(separator: "\n")
        case .picture:
            guard let picture = piece.picture else { return ns.substring(with: piece.range) }
            let path = destination(picture.source)
            let written = path.contains(" ") || path.contains("(") || path.contains(")") ? "<\(path)>" : path
            return "![\(picture.alt)](\(written))"
        }
    }

    /// A picture's line as Markdown with its destination as `destination` gives it (a picture
    /// copied into an excerpt box or a Highlights page).
    static func markdown(picture: NoteImages.Line, destination: (String) -> String) -> String {
        markdown(Piece(kind: .picture, range: NSRange(location: 0, length: 0), picture: picture), in: "", destination: destination)
    }

    /// Every piece as Markdown, a blank line between (Copy, Add to…).
    static func markdown(_ selection: NSRange, in text: String, destination: (String) -> String = { $0 }) -> String {
        markdown(pieces(selection, in: text), in: text, destination: destination)
    }

    static func markdown(_ pieces: [Piece], in text: String, destination: (String) -> String = { $0 }) -> String {
        pieces.map { markdown($0, in: text, destination: destination) }.joined(separator: "\n\n")
    }

    // MARK: Pieces

    /// A table piece: `rows` (indexes of body rows, from 0) or every row; all of them is the whole table.
    private static func tablePiece(_ table: MarkdownTable, rows: [Int]?, in text: NSString) -> Piece {
        let lines = lineRanges(of: table, in: text)
        // A table in a blockquote (an excerpt box) without its markers: the table itself.
        func line(_ range: NSRange) -> String {
            let raw = text.substring(with: range)
            return table.quotePrefix.isEmpty ? raw : ExcerptBox.unquoted(raw)
        }
        let header = lines.prefix(2).map(line)
        let body = Array(lines.dropFirst(2))
        let chosen = rows.flatMap { $0.isEmpty || $0.count == body.count ? nil : $0 } ?? Array(body.indices)
        let whole = chosen.count == body.count
        let range = whole ? table.range : chosen.map { body[$0] }.reduce(body[chosen[0]]) { NSUnionRange($0, $1) }
        return Piece(kind: .table, range: range, tableHeader: header, tableRows: chosen.map { line(body[$0]) },
                     wholeTable: whole)
    }

    /// The body rows (from 0) whose lines `range` touches; none when it touches only the header.
    static func bodyRows(of table: MarkdownTable, touching range: NSRange, in text: NSString) -> [Int] {
        let body = lineRanges(of: table, in: text).dropFirst(2)
        return body.enumerated().filter { _, line in
            NSIntersectionRange(line, range).length > 0 || (range.length == 0 && NSLocationInRange(range.location, line))
        }.map(\.offset)
    }

    /// The table's lines without their breaks: header, separator, then the body rows.
    static func lineRanges(of table: MarkdownTable, in text: NSString) -> [NSRange] {
        var out: [NSRange] = []
        var start = table.range.location
        while start < NSMaxRange(table.range) {
            var next = 0, end = 0
            text.getLineStart(nil, end: &next, contentsEnd: &end, for: NSRange(location: start, length: 0))
            let line = NSRange(location: start, length: min(end, NSMaxRange(table.range)) - start)
            if text.substring(with: line).contains(where: { !$0.isWhitespace }) { out.append(line) }
            guard next > start else { break }
            start = next
        }
        return out
    }

    /// `range` cut at blank lines, each part without blanks at its ends.
    private static func paragraphs(of range: NSRange, in text: NSString) -> [NSRange] {
        var out: [NSRange] = []
        var current: NSRange?
        var start = range.location
        while start < NSMaxRange(range) {
            let line = text.lineRange(for: NSRange(location: start, length: 0))
            let part = NSIntersectionRange(line, range)
            if NoteHighlights.trimmed(part, in: text) == nil {
                if let open = current { out.append(open) }
                current = nil
            } else {
                current = current.map { NSUnionRange($0, part) } ?? part
            }
            start = NSMaxRange(line)
        }
        if let open = current { out.append(open) }
        return out.compactMap { NoteHighlights.trimmed($0, in: text) }
    }

    /// `range` as whole lines (from its first line's start, so a heading's `#` or a list marker
    /// the editor hides goes with it) when it starts at its first line's words, or right after such
    /// a marker, and ends where its last line's words end; nil for part of a line.
    private static func wholeParagraphs(_ range: NSRange, in text: NSString) -> NSRange? {
        let first = text.lineRange(for: NSRange(location: range.location, length: 0))
        let last = text.lineRange(for: NSRange(location: max(range.location, NSMaxRange(range) - 1), length: 0))
        guard let start = NoteHighlights.trimmed(first, in: text), let end = NoteHighlights.trimmed(last, in: text),
              NSMaxRange(range) == NSMaxRange(end), range.location >= start.location else { return nil }
        let before = text.substring(with: NSRange(location: start.location, length: range.location - start.location))
        let marker = before.isEmpty || before.range(of: #"^(#{1,6}|[-*+]( \[[ xX]\])?|\d+[.)]|>) ?$"#, options: .regularExpression) != nil
        return marker ? NSRange(location: start.location, length: NSMaxRange(range) - start.location) : nil
    }
}

/// The excerpt box (2026-11-12; Eddie: "it shows up on a new note in like a block box to show
/// that it is a copy from another document", then a Notion callout "without the emojis"): what
/// Add to… and the project's Highlights page append, plain Markdown that other apps read as a
/// blockquote (Obsidian as a callout):
///
///     > [!excerpt]
///     > Margin holds at the new price.
///     >
///     > | Price | Margin |
///     > | --- | --- |
///     > | 3,495 | 31% |
///     >
///     > From [Olto · ¶4 · Nov 12, 2026](<Claude Code/olto.md#:~:text=…>)
///
/// EC Pad draws it as one filled rounded box (`MarkdownHighlighter` gives its lines the box's
/// inset, `MarkdownLayoutManager` the panel): the marker line hidden (the box's top padding), the
/// content at the note's size with its structure (lists, bold, a table, a picture), the source line
/// last, small and muted. A heading inside is written bold (a quote holds no heading in the
/// editor). `==` highlight markers are left out. Pure; tested in `ExcerptBoxTests`.
enum ExcerptBox {
    static let marker = "[!excerpt]"

    /// The box for `body` (Markdown blocks, blank lines between) from the passage `label` names at `link`.
    static func make(label: String, link: String, body: String) -> String {
        let escaped = label.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
        let lines = withoutHighlightMarkers(body).replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .newlines).components(separatedBy: "\n").map { line -> String in
                let bolded = line.replacingOccurrences(of: #"^#{1,6}[ \t]+(.+?)[ \t#]*$"#, with: "**$1**", options: .regularExpression)
                return bolded.trimmingCharacters(in: .whitespaces).isEmpty ? ">" : "> " + bolded
            }
        return (["> \(marker)"] + lines + [">", "> From [\(escaped)](\(link))"]).joined(separator: "\n") + "\n"
    }

    /// `text` without `==` highlight markers: a pair's words kept, a stray half (a selection that
    /// starts or ends inside a `==…==` run) dropped. A `=` run of another length is left alone.
    static func withoutHighlightMarkers(_ text: String) -> String {
        let pairs = text.replacingOccurrences(of: #"==(?=\S)(.+?)(?<=\S)=="#, with: "$1", options: .regularExpression)
        return pairs.replacingOccurrences(of: #"(?<![=\s])==(?!=)|(?<!=)==(?![=\s])"#, with: "", options: .regularExpression)
    }

    /// The line is a box's first line.
    static func isHeader(_ line: String) -> Bool {
        line.range(of: #"^[ \t]{0,3}>[ \t]?\[!excerpt\]"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The line is a box's source line (`> From [label](link)`).
    static func isSourceLine(_ line: String) -> Bool {
        line.range(of: #"^[ \t]{0,3}>[ \t]?From \[(?:\\.|[^\]\\])*\]\([^)\n]+\)[ \t]*$"#, options: .regularExpression) != nil
    }

    /// The box holding character `index` of `text`: its first line through the last `>` line after it.
    static func range(containing index: Int, in text: NSString) -> NSRange? {
        guard text.length > 0 else { return nil }
        var start = text.lineRange(for: NSRange(location: min(index, text.length - 1), length: 0))
        func quoted(_ line: NSRange) -> Bool { text.substring(with: line).range(of: #"^[ \t]{0,3}>"#, options: .regularExpression) != nil }
        guard quoted(start) else { return nil }
        var steps = 0
        while !isHeader(text.substring(with: start)) {
            steps += 1
            guard start.location > 0, steps < 2_000 else { return nil }
            let previous = text.lineRange(for: NSRange(location: start.location - 1, length: 0))
            guard quoted(previous) else { return nil }
            start = previous
        }
        var end = start
        while NSMaxRange(end) < text.length {
            let next = text.lineRange(for: NSRange(location: NSMaxRange(end), length: 0))
            guard quoted(next), !isHeader(text.substring(with: next)) else { break }
            end = next
        }
        var whole = NSUnionRange(start, end)
        if whole.length > 0, text.character(at: NSMaxRange(whole) - 1) == 10 { whole.length -= 1 }
        return whole
    }

    /// A box's source: its label and link destination as written (its `From` line).
    static func source(_ box: String) -> (label: String, link: String)? {
        let pattern = #"^[ \t]{0,3}>[ \t]?From \[((?:\\.|[^\]\\])*)\]\((<[^>\n]+>|[^)\s]+)\)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .anchorsMatchLines) else { return nil }
        let ns = box as NSString
        guard let match = regex.matches(in: box, range: NSRange(location: 0, length: ns.length)).last else { return nil }
        let label = ns.substring(with: match.range(at: 1)).replacingOccurrences(of: "\\[", with: "[").replacingOccurrences(of: "\\]", with: "]")
        return (label, ns.substring(with: match.range(at: 2)))
    }

    /// `text` with one blockquote marker (`>` and a space) taken off each line.
    static func unquoted(_ text: String) -> String {
        text.components(separatedBy: "\n").map { line in
            line.replacingOccurrences(of: #"^[ \t]{0,3}>[ \t]?"#, with: "", options: .regularExpression)
        }.joined(separator: "\n")
    }
}
