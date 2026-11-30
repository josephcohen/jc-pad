import Foundation

enum TableAlignment: Hashable, Sendable {
    case left
    case center
    case right
}

enum TableInlineKind: Equatable, Sendable {
    case strong
    case emphasis
    case code
    case link(String)
}

struct TableInlineSpan: Equatable, Sendable {
    let kind: TableInlineKind
    let range: NSRange
}

struct MarkdownTableCell: Equatable, Sendable {
    let text: String
    let plainText: String
    let spans: [TableInlineSpan]

    fileprivate init(raw: String) {
        text = Self.unescape(raw.trimmingCharacters(in: .whitespaces))
        let inline = Self.parseInline(text)
        plainText = inline.text
        spans = inline.spans
    }

    private static func unescape(_ value: String) -> String {
        var output = ""
        var escaped = false
        for character in value {
            if escaped {
                if character == "|" || character == "\\" {
                    output.append(character)
                } else {
                    output.append("\\")
                    output.append(character)
                }
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else {
                output.append(character)
            }
        }
        if escaped { output.append("\\") }
        return output
    }

    private static func parseInline(_ value: String) -> (text: String, spans: [TableInlineSpan]) {
        var output = ""
        var spans: [TableInlineSpan] = []
        var index = value.startIndex

        func appendPlain(_ string: String) {
            output.append(contentsOf: string)
        }

        while index < value.endIndex {
            let remainder = value[index...]
            if remainder.hasPrefix("**"),
               let end = value.range(of: "**", range: value.index(index, offsetBy: 2)..<value.endIndex) {
                let contentStart = value.index(index, offsetBy: 2)
                let start = (output as NSString).length
                let inner = parseInline(String(value[contentStart..<end.lowerBound]))
                appendPlain(inner.text)
                let length = (output as NSString).length - start
                spans.append(TableInlineSpan(kind: .strong, range: NSRange(location: start, length: length)))
                spans.append(contentsOf: inner.spans.map {
                    TableInlineSpan(kind: $0.kind, range: NSRange(location: start + $0.range.location, length: $0.range.length))
                })
                index = end.upperBound
                continue
            }

            if let marker = remainder.first, (marker == "*" || marker == "_"),
               let end = value[value.index(after: index)...].firstIndex(of: marker) {
                let contentStart = value.index(after: index)
                let start = (output as NSString).length
                let inner = parseInline(String(value[contentStart..<end]))
                appendPlain(inner.text)
                let length = (output as NSString).length - start
                spans.append(TableInlineSpan(kind: .emphasis, range: NSRange(location: start, length: length)))
                spans.append(contentsOf: inner.spans.map {
                    TableInlineSpan(kind: $0.kind, range: NSRange(location: start + $0.range.location, length: $0.range.length))
                })
                index = value.index(after: end)
                continue
            }

            if remainder.first == "`", let end = value[value.index(after: index)...].firstIndex(of: "`") {
                let start = (output as NSString).length
                let contentStart = value.index(after: index)
                appendPlain(String(value[contentStart..<end]))
                spans.append(TableInlineSpan(
                    kind: .code,
                    range: NSRange(location: start, length: (output as NSString).length - start)
                ))
                index = value.index(after: end)
                continue
            }

            if remainder.first == "[",
               let labelEnd = value[index...].firstIndex(of: "]"),
               labelEnd < value.endIndex {
                let openParen = value.index(after: labelEnd)
                if openParen < value.endIndex, value[openParen] == "(",
                   let closeParen = value[openParen...].firstIndex(of: ")") {
                    let start = (output as NSString).length
                    let labelStart = value.index(after: index)
                    let label = parseInline(String(value[labelStart..<labelEnd]))
                    appendPlain(label.text)
                    let urlStart = value.index(after: openParen)
                    spans.append(TableInlineSpan(
                        kind: .link(String(value[urlStart..<closeParen])),
                        range: NSRange(location: start, length: (output as NSString).length - start)
                    ))
                    // The label's own bold, italics or code, so an edited cell writes them back.
                    spans.append(contentsOf: label.spans.map {
                        TableInlineSpan(kind: $0.kind, range: NSRange(location: start + $0.range.location, length: $0.range.length))
                    })
                    index = value.index(after: closeParen)
                    continue
                }
            }

            appendPlain(String(value[index]))
            index = value.index(after: index)
        }
        return (output, spans)
    }
}

struct MarkdownTable: Equatable, Sendable {
    let range: NSRange
    let source: String
    let header: [MarkdownTableCell]
    let rows: [[MarkdownTableCell]]
    let alignments: [TableAlignment]
    let hasOuterPipes: Bool

    fileprivate let storedRows: [StoredRow]
    fileprivate let delimiterCells: [String]
    /// A table inside a blockquote (2026-11-12, an excerpt box): `> ` before every line. Its
    /// source keeps the markers; edits write them back (`render`).
    var quotePrefix = ""

    var columnCount: Int { header.count }

    static func == (lhs: MarkdownTable, rhs: MarkdownTable) -> Bool {
        lhs.range == rhs.range && lhs.source == rhs.source
    }

    func markdown() -> String { source }

    func replacingRange(_ newRange: NSRange) -> MarkdownTable {
        MarkdownTable(
            range: newRange,
            source: source,
            header: header,
            rows: rows,
            alignments: alignments,
            hasOuterPipes: hasOuterPipes,
            storedRows: storedRows,
            delimiterCells: delimiterCells,
            quotePrefix: quotePrefix
        )
    }

    func offsettingRange(by offset: Int) -> MarkdownTable {
        replacingRange(NSRange(location: range.location + offset, length: range.length))
    }

    func normalizedMarkdown() -> String {
        render(rows: materializedRows(), delimiters: materializedDelimiters())
    }

    func replacingCell(row: Int, column: Int, with value: String) -> String {
        guard row >= 0, row < storedRows.count, column >= 0, column < columnCount else {
            return source
        }
        let escaped = MarkdownTables.escapeCell(value)
        if let contentRange = storedRows[row].cells[safe: column]?.contentRange {
            return (source as NSString).replacingCharacters(in: contentRange, with: escaped)
        }

        var tableRows = materializedRows()
        tableRows[row][column] = " " + escaped + " "
        return render(rows: tableRows, delimiters: materializedDelimiters())
    }

    func insertingRow(at index: Int) -> String {
        var tableRows = materializedRows()
        let insertion = min(max(index, 1), tableRows.count)
        tableRows.insert(Array(repeating: blankCell, count: columnCount), at: insertion)
        return render(rows: tableRows, delimiters: materializedDelimiters())
    }

    func deletingRow(at index: Int) -> String {
        var tableRows = materializedRows()
        guard index > 0, index < tableRows.count else { return source }
        tableRows.remove(at: index)
        return render(rows: tableRows, delimiters: materializedDelimiters())
    }

    func insertingColumn(at index: Int) -> String {
        let insertion = min(max(index, 0), columnCount)
        var tableRows = materializedRows()
        for row in tableRows.indices { tableRows[row].insert(blankCell, at: insertion) }
        var delimiters = materializedDelimiters()
        delimiters.insert(" --- ", at: insertion)
        return render(rows: tableRows, delimiters: delimiters)
    }

    func deletingColumn(at index: Int) -> String {
        guard columnCount > 2, index >= 0, index < columnCount else { return source }
        var tableRows = materializedRows()
        for row in tableRows.indices { tableRows[row].remove(at: index) }
        var delimiters = materializedDelimiters()
        delimiters.remove(at: index)
        return render(rows: tableRows, delimiters: delimiters)
    }

    func settingAlignment(_ alignment: TableAlignment, column: Int) -> String {
        guard column >= 0, column < columnCount else { return source }
        var delimiters = materializedDelimiters()
        let marker: String
        switch alignment {
        case .left: marker = ":---"
        case .center: marker = ":---:"
        case .right: marker = "---:"
        }
        delimiters[column] = " " + marker + " "
        return render(rows: materializedRows(), delimiters: delimiters)
    }

    private func materializedRows() -> [[String]] {
        storedRows.map { row in
            var cells = (0..<columnCount).map { row.cells[safe: $0]?.raw ?? blankCell }
            if !hasOuterPipes, row.originalCount < columnCount, row.originalCount > 0,
               !cells[row.originalCount - 1].hasSuffix(" ") {
                cells[row.originalCount - 1].append(" ")
            }
            return cells
        }
    }

    private func materializedDelimiters() -> [String] {
        (0..<columnCount).map { delimiterCells[safe: $0] ?? " --- " }
    }

    private func render(rows: [[String]], delimiters: [String]) -> String {
        guard let header = rows.first else { return "" }
        var lines = [renderLine(header), renderLine(delimiters)]
        lines.append(contentsOf: rows.dropFirst().map(renderLine))
        return lines.joined(separator: "\n")
    }

    private func renderLine(_ cells: [String]) -> String {
        if hasOuterPipes { return quotePrefix + "|" + cells.joined(separator: "|") + "|" }
        return quotePrefix + cells.joined(separator: "|")
    }

    private var blankCell: String { hasOuterPipes ? "  " : " " }
}

private struct StoredCell: Equatable, Sendable {
    let raw: String
    let contentRange: NSRange?
}

private struct StoredRow: Equatable, Sendable {
    let cells: [StoredCell]
    let originalCount: Int
}

enum MarkdownTables {
    struct Insertion: Equatable {
        let range: NSRange
        let replacement: String
        let firstCell: NSRange
    }

    private struct Line {
        /// The line without its break and without a blockquote marker (`quote`).
        let text: String
        let range: NSRange
        let hasNewline: Bool
        /// Where the line starts (its blockquote marker included) and the marker itself ("" when none).
        var start = 0
        var quote = ""
    }

    private struct SplitCell {
        let raw: String
        let rawRange: NSRange
        let contentRange: NSRange
    }

    private struct SplitRow {
        let cells: [SplitCell]
        let hasOuterPipes: Bool
    }

    static func blocks(in source: String) -> [MarkdownTable] {
        let lines = lines(in: source)
        var blocks: [MarkdownTable] = []
        var lineIndex = 0
        var fence: Character?
        var fenceCount = 0

        while lineIndex < lines.count {
            let trimmed = lines[lineIndex].text.trimmingCharacters(in: .whitespaces)
            if let marker = fenceMarker(trimmed) {
                if fence == nil {
                    fence = marker.character
                    fenceCount = marker.count
                } else if fence == marker.character, marker.count >= fenceCount {
                    fence = nil
                    fenceCount = 0
                }
                lineIndex += 1
                continue
            }
            guard fence == nil, lineIndex + 1 < lines.count,
                  lines[lineIndex].quote.isEmpty == lines[lineIndex + 1].quote.isEmpty,
                  let header = split(lines[lineIndex].text),
                  let delimiter = split(lines[lineIndex + 1].text),
                  header.cells.count >= 2,
                  delimiter.cells.count == header.cells.count,
                  delimiter.cells.allSatisfy({ alignment(for: $0.raw) != nil }) else {
                lineIndex += 1
                continue
            }

            var endIndex = lineIndex + 1
            var body: [SplitRow] = []
            var candidate = lineIndex + 2
            while candidate < lines.count {
                let text = lines[candidate].text
                guard lines[candidate].quote.isEmpty == lines[lineIndex].quote.isEmpty,
                      !text.trimmingCharacters(in: .whitespaces).isEmpty,
                      let row = split(text),
                      row.cells.count >= 2 || row.hasOuterPipes else { break }
                body.append(row)
                endIndex = candidate
                candidate += 1
            }

            let blockStart = lines[lineIndex].start
            let blockEnd = NSMaxRange(lines[endIndex].range)
            let blockRange = NSRange(location: blockStart, length: blockEnd - blockStart)
            let tableSource = (source as NSString).substring(with: blockRange)
            let allRows = [header] + body
            let stored = allRows.enumerated().map { offset, row in
                let line = lines[offset == 0 ? lineIndex : lineIndex + offset + 1]
                return StoredRow(
                    cells: (0..<header.cells.count).map { column in
                        guard let cell = row.cells[safe: column] else {
                            return StoredCell(raw: header.hasOuterPipes ? "  " : " ", contentRange: nil)
                        }
                        return StoredCell(
                            raw: cell.raw,
                            contentRange: NSRange(
                                location: line.range.location - blockStart + cell.contentRange.location,
                                length: cell.contentRange.length
                            )
                        )
                    },
                    originalCount: row.cells.count
                )
            }
            let publicRows = allRows.map { row in
                (0..<header.cells.count).map { column in
                    MarkdownTableCell(raw: row.cells[safe: column]?.raw ?? "")
                }
            }
            blocks.append(MarkdownTable(
                range: blockRange,
                source: tableSource,
                header: publicRows[0],
                rows: Array(publicRows.dropFirst()),
                alignments: delimiter.cells.compactMap { alignment(for: $0.raw)?.alignment },
                hasOuterPipes: header.hasOuterPipes,
                storedRows: stored,
                delimiterCells: delimiter.cells.map(\.raw),
                quotePrefix: lines[lineIndex].quote.isEmpty ? "" : "> "
            ))
            lineIndex = endIndex + 1
        }
        return blocks
    }

    /// Parse only `range`, returning document-coordinate blocks. Editor highlighting uses this
    /// overload so a local edit never copies or scans the rest of a large note.
    static func blocks(in source: NSString, range: NSRange) -> [MarkdownTable] {
        let clipped = NSIntersectionRange(range, NSRange(location: 0, length: source.length))
        guard clipped.length > 0,
              source.range(of: "|", options: .literal, range: clipped).location != NSNotFound else { return [] }
        return blocks(in: source.substring(with: clipped)).map { $0.offsettingRange(by: clipped.location) }
    }

    static func insertion(in source: NSString, replacing range: NSRange) -> Insertion {
        let table = "| Header 1 | Header 2 | Header 3 |\n| --- | --- | --- |\n|  |  |  |\n|  |  |  |"
        let (prefix, suffix) = blockBreaks(in: source, replacing: range)
        let replacement = prefix + table + suffix
        let cellOffset = (prefix as NSString).length + 2
        return Insertion(
            range: range,
            replacement: replacement,
            firstCell: NSRange(location: range.location + cellOffset, length: 8)
        )
    }

    /// A pasted table put in place of `range` as its own block (a blank line before and after
    /// it), with the caret at the start of the line after its blank line; at the note's end that
    /// line is added, so typing goes on below the table instead of into its last row.
    static func pasteInsertion(_ table: String, in source: NSString, replacing range: NSRange) -> (replacement: String, caret: Int) {
        var (prefix, suffix) = blockBreaks(in: source, replacing: range)
        let atEnd = NSMaxRange(range) >= source.length
        if atEnd { suffix = "\n\n" }
        let replacement = prefix + table + suffix
        let end = range.location + (replacement as NSString).length
        return (replacement, atEnd ? end : end + 2 - (suffix as NSString).length)
    }

    /// The line breaks that make text put in place of `range` a block of its own.
    private static func blockBreaks(in source: NSString, replacing range: NSRange) -> (prefix: String, suffix: String) {
        let prefix: String
        if range.location == 0 {
            prefix = ""
        } else {
            let before = source.substring(with: NSRange(location: 0, length: range.location))
            prefix = before.hasSuffix("\n\n") ? "" : (before.hasSuffix("\n") ? "\n" : "\n\n")
        }
        let end = NSMaxRange(range)
        let suffix: String
        if end >= source.length {
            suffix = ""
        } else {
            let after = source.substring(from: end)
            suffix = after.hasPrefix("\n\n") ? "" : (after.hasPrefix("\n") ? "\n" : "\n\n")
        }
        return (prefix, suffix)
    }

    fileprivate static func escapeCell(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "|", with: "\\|")
    }

    private static func lines(in source: String) -> [Line] {
        let ns = source as NSString
        var result: [Line] = []
        var position = 0
        while position < ns.length {
            let fullRange = ns.lineRange(for: NSRange(location: position, length: 0))
            var contentRange = fullRange
            while contentRange.length > 0 {
                let last = ns.character(at: NSMaxRange(contentRange) - 1)
                guard last == 10 || last == 13 else { break }
                contentRange.length -= 1
            }
            // A blockquote's line: its marker set apart, so a table in a quote reads as a table.
            var text = ns.substring(with: contentRange)
            var quote = ""
            if let marker = text.range(of: #"^[ \t]{0,3}>[ \t]?"#, options: .regularExpression) {
                quote = String(text[marker])
                text.removeSubrange(marker)
            }
            let skip = (quote as NSString).length
            result.append(Line(
                text: text,
                range: NSRange(location: contentRange.location + skip, length: contentRange.length - skip),
                hasNewline: contentRange.length != fullRange.length,
                start: contentRange.location,
                quote: quote
            ))
            position = NSMaxRange(fullRange)
        }
        if source.isEmpty || source.hasSuffix("\n") {
            result.append(Line(text: "", range: NSRange(location: ns.length, length: 0), hasNewline: false, start: ns.length))
        }
        return result
    }

    private static func fenceMarker(_ text: String) -> (character: Character, count: Int)? {
        guard let first = text.first, first == "`" || first == "~" else { return nil }
        let count = text.prefix(while: { $0 == first }).count
        return count >= 3 ? (first, count) : nil
    }

    private static func split(_ line: String) -> SplitRow? {
        let ns = line as NSString
        var pipeLocations: [Int] = []
        var escaped = false
        var inCode = false
        // A backtick opens a code span only when another follows it on the line: a lone one (an
        // apostrophe typed as a backtick) kept every later pipe from dividing cells.
        var lastBacktick = -1
        var index = 0
        while index < ns.length {
            let scalar = ns.character(at: index)
            if escaped { escaped = false } else if scalar == 92 { escaped = true } else if scalar == 96 { lastBacktick = index }
            index += 1
        }
        escaped = false
        index = 0
        while index < ns.length {
            let scalar = ns.character(at: index)
            if escaped {
                escaped = false
            } else if scalar == 92 {
                escaped = true
            } else if scalar == 96 {
                if inCode || index < lastBacktick { inCode.toggle() }
            } else if scalar == 124, !inCode {
                pipeLocations.append(index)
            }
            index += 1
        }
        guard !pipeLocations.isEmpty else { return nil }

        let leadingTrimmed = line.trimmingCharacters(in: .whitespaces)
        let outerStart = leadingTrimmed.hasPrefix("|")
        let outerEnd = leadingTrimmed.hasSuffix("|") && !leadingTrimmed.hasSuffix("\\|")
        let bounds = [-1] + pipeLocations + [ns.length]
        var cellRanges = zip(bounds, bounds.dropFirst()).map {
            NSRange(location: $0.0 + 1, length: $0.1 - $0.0 - 1)
        }
        if outerStart, !cellRanges.isEmpty { cellRanges.removeFirst() }
        if outerEnd, !cellRanges.isEmpty { cellRanges.removeLast() }
        guard !cellRanges.isEmpty else { return nil }

        // Half of a surrogate pair (an emoji, a rare CJK character) is no scalar: never whitespace.
        // It was force-unwrapped, so a cell starting or ending with one crashed the app.
        func isBlank(_ unit: unichar) -> Bool {
            UnicodeScalar(unit).map { CharacterSet.whitespacesAndNewlines.contains($0) } ?? false
        }
        let cells = cellRanges.map { rawRange -> SplitCell in
            let raw = ns.substring(with: rawRange)
            let rawNS = raw as NSString
            var lower = 0
            var upper = rawNS.length
            while lower < upper, isBlank(rawNS.character(at: lower)) {
                lower += 1
            }
            while upper > lower, isBlank(rawNS.character(at: upper - 1)) {
                upper -= 1
            }
            return SplitCell(
                raw: raw,
                rawRange: rawRange,
                contentRange: NSRange(location: rawRange.location + lower, length: upper - lower)
            )
        }
        return SplitRow(cells: cells, hasOuterPipes: outerStart && outerEnd)
    }

    private static func alignment(for raw: String) -> (alignment: TableAlignment, explicitLeft: Bool)? {
        let marker = raw.trimmingCharacters(in: .whitespaces)
        guard marker.count >= 3 else { return nil }
        let left = marker.hasPrefix(":")
        let right = marker.hasSuffix(":")
        let core = marker.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
        guard core.count >= 3, core.allSatisfy({ $0 == "-" }) else { return nil }
        if left && right { return (.center, true) }
        if right { return (.right, false) }
        return (.left, left)
    }
}

enum MarkdownTablePaste {
    /// What a paste brings as a GFM table: the pasteboard's HTML table first (`public.html`),
    /// else its plain text's tab- or comma-separated rows; nil pastes as usual.
    static func table(html: String?, text: String?) -> String? {
        html.flatMap(Self.html) ?? text.flatMap(delimited)
    }

    static func isMarkdownTable(_ text: String) -> Bool {
        guard let block = MarkdownTables.blocks(in: text).first else { return false }
        return block.range.location == 0 && block.range.length == (text as NSString).length
    }

    /// A copied HTML table (Google Sheets, a web page, Cocoa's HTML for an RTF table) as GFM; nil
    /// when the HTML holds no table or holds text outside it (a web selection with prose around a
    /// table pastes as text, never as the table alone). Merged cells keep their columns: the text
    /// in the first cell, blanks in the cells it covers.
    static func html(_ html: String) -> String? {
        guard html.range(of: "<table", options: [.caseInsensitive]) != nil else { return nil }
        // Stylesheets, scripts, the head and comments are never text (Sheets puts its CSS there).
        let stripped = html.replacingOccurrences(
            of: "(?is)<!--.*?-->|<(style|script|title|head)\\b[^>]*>.*?</\\1\\s*>", with: "", options: .regularExpression)
        // A tag ends at a `>` outside its quoted attributes (Sheets' formulas hold `>`).
        let pattern = "(?is)<(?:[^>\"']|\"[^\"]*\"|'[^']*')*>|[^<]+"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = stripped as NSString
        let matches = regex.matches(in: stripped, range: NSRange(location: 0, length: ns.length))
        var rows: [[String]] = []
        var row: [String] = []
        var cell: String?
        var span = (columns: 1, rows: 1)
        /// Column → rows still covered by a cell merged down from above.
        var coveredBelow: [Int: Int] = [:]
        var tableDepth = 0
        var activeLink: String?

        func skipCovered() {
            while let left = coveredBelow[row.count], left > 0 {
                coveredBelow[row.count] = left - 1
                row.append("")
            }
        }
        func closeCell() {
            guard let value = cell else { return }
            cell = nil
            let column = row.count
            row.append(cleanCell(value))
            row.append(contentsOf: Array(repeating: "", count: span.columns - 1))
            if span.rows > 1 {
                for covered in column..<(column + span.columns) { coveredBelow[covered] = span.rows - 1 }
            }
        }

        for match in matches {
            let token = ns.substring(with: match.range)
            if token.hasPrefix("<") {
                let lowered = token.lowercased()
                let name = tagName(lowered)
                let closing = lowered.hasPrefix("</")
                switch name {
                case "table":
                    tableDepth += closing ? -1 : 1
                case "tr":
                    if closing {
                        closeCell()
                        skipCovered()
                        if !row.isEmpty { rows.append(row); row = [] }
                    }
                case "td", "th":
                    closeCell()
                    if !closing {
                        skipCovered()
                        cell = ""
                        span = (min(max(Int(attribute("colspan", in: token) ?? "") ?? 1, 1), 100),
                                min(max(Int(attribute("rowspan", in: token) ?? "") ?? 1, 1), 1000))
                    }
                case "strong", "b":
                    if cell != nil { cell?.append(closing ? "**" : "**") }
                case "em", "i":
                    if cell != nil { cell?.append(closing ? "*" : "*") }
                case "code":
                    if cell != nil { cell?.append("`") }
                case "a":
                    if cell != nil {
                        if closing {
                            if let link = activeLink { cell?.append("](" + link + ")") }
                            activeLink = nil
                        } else if let href = attribute("href", in: token) {
                            activeLink = href
                            cell?.append("[")
                        }
                    }
                case "br", "div", "p":
                    if cell != nil, closing || name == "br" { cell?.append(" ") }
                default:
                    break
                }
            } else if cell != nil {
                cell?.append(decodeEntities(token))
            } else if tableDepth == 0,
                      !decodeEntities(token).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return nil
            }
        }
        closeCell()
        if !row.isEmpty { rows.append(row) }
        return markdown(rows: rows)
    }

    /// Tab-separated rows (Numbers, Sheets, Excel) or a CSV file's text as GFM. A cell wrapped in
    /// double quotes may hold line breaks and tabs. Comma-separated text counts only when it
    /// reads like a file, not prose: the same number of fields on every line, none starting with
    /// a space (prose puts one after its commas), and a header of names, not numbers (a column
    /// of 1,234-style amounts).
    static func delimited(_ text: String) -> String? {
        if isMarkdownTable(text) { return nil }
        if text.contains("\t") { return markdown(rows: fields(text, separator: "\t")) }
        guard text.contains(",") else { return nil }
        let rows = trimmingEmptyRows(fields(text, separator: ","))
        guard let header = rows.first,
              rows.allSatisfy({ $0.count == header.count }),
              !rows.joined().contains(where: { $0.first?.isWhitespace == true }),
              !header.contains(where: isNumber) else { return nil }
        return markdown(rows: rows)
    }

    /// The first row is the header. A table needs two rows and two columns; rows and columns
    /// that are empty at the edges (a selection run past the data) are dropped first, ragged
    /// rows are padded, and a column whose every filled body cell is a number is right-aligned.
    private static func markdown(rows raw: [[String]]) -> String? {
        let rows = trimmingEmptyRows(raw).map { $0.map(cleanCell) }
        guard rows.count >= 2, rows.allSatisfy({ $0.count >= 2 }) else { return nil }
        let width = rows.map(\.count).max() ?? 0
        let padded = rows.map { $0 + Array(repeating: "", count: width - $0.count) }
        let filled = (0..<width).filter { column in padded.contains { !$0[column].isEmpty } }
        guard let first = filled.first, let last = filled.last, last > first else { return nil }
        let table = padded.map { Array($0[first...last]) }
        let delimiters = (0...(last - first)).map { column -> String in
            let body = table.dropFirst().map { $0[column] }.filter { !$0.isEmpty }
            return !body.isEmpty && body.allSatisfy(isNumber) ? "---:" : "---"
        }
        func line(_ row: [String]) -> String {
            "| " + row.map(MarkdownTables.escapeCell).joined(separator: " | ") + " |"
        }
        return ([line(table[0]), line(delimiters)] + table.dropFirst().map(line)).joined(separator: "\n")
    }

    private static func trimmingEmptyRows(_ rows: [[String]]) -> [[String]] {
        func isEmpty(_ row: [String]) -> Bool { row.allSatisfy { cleanCell($0).isEmpty } }
        guard let first = rows.firstIndex(where: { !isEmpty($0) }),
              let last = rows.lastIndex(where: { !isEmpty($0) }) else { return [] }
        return Array(rows[first...last])
    }

    /// `$1,234.50`, `12.5%`, `-3`, `(1,000.00)`: what a spreadsheet right-aligns.
    private static func isNumber(_ value: String) -> Bool {
        value.range(of: #"^\(?[-+−]?[$€£¥]?(\d{1,3}(,\d{3})+|\d+)(\.\d+)?%?\)?$"#, options: .regularExpression) != nil
    }

    /// Rows of fields split at `separator` and line breaks. A field that starts with a double
    /// quote runs to its closing quote (`""` is a quote), line breaks and separators included;
    /// a quote that never closes is read as an ordinary character instead.
    private static func fields(_ text: String, separator: Character, quotes: Bool = true) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var fieldStart = true
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            if quoted {
                if character != "\"" {
                    field.append(character)
                } else if next < text.endIndex, text[next] == "\"" {
                    field.append("\"")
                    index = next
                } else {
                    quoted = false
                }
                fieldStart = false
            } else if character == "\"", quotes, fieldStart {
                quoted = true
                fieldStart = false
            } else if character == separator || character.isNewline {
                row.append(field)
                field = ""
                fieldStart = true
                if character != separator {
                    rows.append(row)
                    row = []
                }
            } else {
                field.append(character)
                fieldStart = false
            }
            index = text.index(after: index)
        }
        if quoted { return fields(text, separator: separator, quotes: false) }
        row.append(field)
        rows.append(row)
        return rows
    }

    private static func tagName(_ tag: String) -> String {
        tag.drop(while: { $0 == "<" || $0 == "/" || $0.isWhitespace })
            .prefix(while: { $0.isLetter || $0.isNumber })
            .lowercased()
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        let pattern = "(?i)\\b" + NSRegularExpression.escapedPattern(for: name) + "\\s*=\\s*(?:([\"'])(.*?)\\1|([^\\s\"'>]+))"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: tag, range: NSRange(location: 0, length: (tag as NSString).length)),
              match.numberOfRanges > 3 else { return nil }
        let value = match.range(at: 2).location != NSNotFound ? match.range(at: 2) : match.range(at: 3)
        return decodeEntities((tag as NSString).substring(with: value))
    }

    private static func cleanCell(_ value: String) -> String {
        value.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeEntities(_ value: String) -> String {
        var result = value
            .replacingOccurrences(of: "&nbsp;", with: " ", options: .caseInsensitive)
            .replacingOccurrences(of: "&amp;", with: "&", options: .caseInsensitive)
            .replacingOccurrences(of: "&lt;", with: "<", options: .caseInsensitive)
            .replacingOccurrences(of: "&gt;", with: ">", options: .caseInsensitive)
            .replacingOccurrences(of: "&quot;", with: "\"", options: .caseInsensitive)
            .replacingOccurrences(of: "&#39;", with: "'", options: .caseInsensitive)
        if let regex = try? NSRegularExpression(pattern: "&#(x?[0-9a-fA-F]+);" ) {
            let matches = regex.matches(in: result, range: NSRange(location: 0, length: (result as NSString).length)).reversed()
            for match in matches {
                let token = (result as NSString).substring(with: match.range(at: 1))
                let radix = token.lowercased().hasPrefix("x") ? 16 : 10
                let digits = radix == 16 ? String(token.dropFirst()) : token
                if let value = UInt32(digits, radix: radix), let scalar = UnicodeScalar(value) {
                    result = (result as NSString).replacingCharacters(in: match.range, with: String(scalar))
                }
            }
        }
        return result
    }
}

private extension Array {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
