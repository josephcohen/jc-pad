import Foundation

/// Pure Markdown formatting commands (Format menu). Each returns one text
/// change: replace `range` with `replacement`, then select `selection`.
/// Every command toggles: applied twice, the text is back where it started.
enum MarkdownFormat {
    struct Change: Equatable {
        let range: NSRange
        let replacement: String
        let selection: NSRange
    }

    static let bold = "**"
    static let italic = "*"
    static let code = "`"
    static let strike = "~~"
    /// The pairs the commands write. `==highlight==` is not one (2026-11-12): Highlight is the
    /// note's stored highlight (`NoteHighlights`), never markers in the text; `==…==` typed by
    /// hand still renders (`MarkdownHighlighter`).
    static let pairs: Set<String> = [bold, italic, code, strike]

    // MARK: Inline pairs (bold, italic, code)

    static func toggleInline(_ marker: String, in text: NSString, selection sel: NSRange) -> Change {
        // Only the pairs above: anything else (`==`) is never wrapped around a selection.
        guard pairs.contains(marker) else { return Change(range: NSRange(location: sel.location, length: 0), replacement: "", selection: sel) }
        let k = (marker as NSString).length

        if sel.length == 0 {
            let word = wordRange(at: sel.location, in: text)
            if word.length == 0 {
                // Between an empty pair ("**|**"): remove it. Otherwise insert one.
                let p = sel.location
                if p >= k, p + k <= text.length,
                   text.substring(with: NSRange(location: p - k, length: k)) == marker,
                   text.substring(with: NSRange(location: p, length: k)) == marker {
                    return Change(range: NSRange(location: p - k, length: 2 * k), replacement: "", selection: NSRange(location: p - k, length: 0))
                }
                return Change(range: sel, replacement: marker + marker, selection: NSRange(location: p + k, length: 0))
            }
            let change = toggleInline(marker, in: text, selection: word)
            // Keep a caret a caret, at the same spot inside the word.
            let offset = sel.location - word.location
            return Change(range: change.range, replacement: change.replacement,
                          selection: NSRange(location: change.selection.location + offset, length: 0))
        }

        let selected = text.substring(with: sel)
        if selected.contains("\n") {
            return toggleInlineLines(marker, in: text, selection: sel)
        }

        let r = inlineContent(in: text, selection: sel)
        guard r.length > 0 else {
            let p = NSMaxRange(sel)
            return Change(range: NSRange(location: p, length: 0), replacement: marker + marker, selection: NSRange(location: p + k, length: 0))
        }
        let s = text.substring(with: r)
        let ch = marker.first!

        // A selection can cover only part of an already styled passage. Remove the enclosing
        // pair, preserving the selected words (also recognizes the underscore spelling).
        if let span = inlineSpan(marker, in: text, selection: r) {
            let inner = text.substring(with: span.content)
            let start = max(r.location, span.content.location) - span.open.length
            let end = min(NSMaxRange(r), NSMaxRange(span.content)) - span.open.length
            return Change(range: span.range, replacement: inner,
                          selection: NSRange(location: start, length: max(0, end - start)))
        }

        // The selection includes its own markers: "**word**" selected.
        let lead = s.prefix { $0 == ch }.count
        let trail = String(s.reversed()).prefix { $0 == ch }.count
        if s.count > 2 * k, isWrapped(marker, run: min(lead, trail)) {
            let inner = (s as NSString).substring(with: NSRange(location: k, length: (s as NSString).length - 2 * k))
            return Change(range: r, replacement: inner, selection: NSRange(location: r.location, length: (inner as NSString).length))
        }

        // The markers sit just outside the selection: "**|word|**".
        let before = count(of: ch, endingAt: r.location, in: text)
        let after = count(of: ch, startingAt: NSMaxRange(r), in: text)
        if isWrapped(marker, run: min(before, after)) {
            return Change(range: NSRange(location: r.location - k, length: r.length + 2 * k), replacement: s,
                          selection: NSRange(location: r.location - k, length: r.length))
        }

        return Change(range: r, replacement: marker + s + marker, selection: NSRange(location: r.location + k, length: r.length))
    }

    /// Does a run of `run` marker characters on each side mean this style is on?
    /// `*` alone is italic only for odd runs (1 = italic, 2 = bold, 3 = both).
    private static func isWrapped(_ marker: String, run: Int) -> Bool {
        switch marker {
        case bold: run >= 2
        case italic: run % 2 == 1
        default: run >= (marker as NSString).length
        }
    }

    // MARK: Links

    private static let linkPattern = try! NSRegularExpression(pattern: #"(!?)\[([^\]\n]*)\]\(([^)\n]*)\)"#)

    /// If the selection sits inside a link, the change that turns it back into plain text.
    static func unlink(in text: NSString, selection sel: NSRange) -> Change? {
        let para = text.paragraphRange(for: sel)
        for m in linkPattern.matches(in: text as String, range: para) where m.range(at: 1).length == 0 {
            guard sel.location >= m.range.location, NSMaxRange(sel) <= NSMaxRange(m.range) else { continue }
            let label = text.substring(with: m.range(at: 2))
            return Change(range: m.range, replacement: label,
                          selection: NSRange(location: m.range.location, length: (label as NSString).length))
        }
        return nil
    }

    /// Wrap the selection (or the word at the caret) in a link to `url`.
    static func link(_ url: String, in text: NSString, selection sel: NSRange) -> Change {
        var r = sel.length == 0 ? wordRange(at: sel.location, in: text) : trimmed(sel, in: text)
        if r.length == 0 { r = NSRange(location: sel.location, length: 0) }
        let label = r.length > 0 ? text.substring(with: r) : url
        let out = "[\(label)](\(url))"
        return Change(range: r, replacement: out, selection: NSRange(location: r.location + (out as NSString).length, length: 0))
    }

    static func looksLikeURL(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return (t.hasPrefix("https://") || t.hasPrefix("http://") || t.hasPrefix("mailto:")) && !t.contains(where: \.isWhitespace)
    }

    /// Selection bar link: preserve the label when a URL is available; otherwise place the
    /// insertion point inside the hidden empty destination without revealing Markdown.
    static func selectionLink(clipboard: String?, in text: NSString, selection: NSRange) -> Change {
        let candidate = clipboard?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let url = looksLikeURL(candidate) ? candidate : ""
        let change = link(url, in: text, selection: selection)
        let labelLength = (change.replacement as NSString).length - (url as NSString).length - 4
        let target = url.isEmpty
            ? NSRange(location: change.range.location + labelLength + 3, length: 0)
            : NSRange(location: change.range.location + 1, length: labelLength)
        return Change(range: change.range, replacement: change.replacement, selection: target)
    }

    // MARK: Headings

    private static let headingPrefix = try! NSRegularExpression(pattern: #"^[ ]{0,3}#{1,6}(?:[ \t]+|$)"#)

    static func headingLevel(in text: NSString, selection: NSRange) -> Int {
        let line = text.substring(with: ListEditing.lineRange(at: selection.location, in: text))
        guard let match = headingPrefix.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) else { return 0 }
        return (line as NSString).substring(with: match.range).filter { $0 == "#" }.count
    }

    /// Make every line in the selection a heading of `level` (0 = plain paragraph).
    /// If they all already are that level, they become plain paragraphs.
    static func setHeading(_ level: Int, in text: NSString, selection sel: NSRange) -> Change {
        let para = selectedParagraphs(in: text, selection: sel)
        var block = text.substring(with: para)
        let trailingNewline = block.hasSuffix("\n")
        if trailingNewline { block.removeLast() }
        let lines = block.components(separatedBy: "\n")

        func split(_ line: String) -> (prefix: Int, level: Int) {
            let ns = line as NSString
            guard let m = headingPrefix.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return (0, 0) }
            let hashes = ns.substring(with: m.range).filter { $0 == "#" }.count
            return ((m.range.length), hashes)
        }
        let parsed = lines.map(split)
        let target = parsed.allSatisfy({ $0.level == level }) ? 0 : level
        let newPrefix = target == 0 ? "" : String(repeating: "#", count: target) + " "

        var out: [String] = []
        var prefixes: [(location: Int, old: Int, new: Int)] = []
        var location = para.location
        for (line, p) in zip(lines, parsed) {
            let body = (line as NSString).substring(from: p.prefix)
            // Leave blank lines alone in a multi-line selection.
            let prefix = lines.count > 1 && body.isEmpty && p.level == 0 ? "" : newPrefix
            out.append(prefix + body)
            prefixes.append((location, p.prefix, (prefix as NSString).length))
            location += (line as NSString).length + 1
        }
        var replacement = out.joined(separator: "\n")
        if trailingNewline { replacement += "\n" }

        return Change(range: para, replacement: replacement, selection: mapSelection(sel, replacingPrefixes: prefixes))
    }

    /// Return with the caret at the start of a heading's text (right after its hidden `# `, where
    /// the caret rests: never before the prefix): open a line above and move the heading down whole,
    /// the caret staying at its first letter. Nil elsewhere (plain Return splits the line).
    static func newlineBeforeHeading(in text: NSString, selection sel: NSRange) -> Change? {
        guard sel.length == 0, sel.location <= text.length else { return nil }
        let line = ListEditing.lineRange(at: sel.location, in: text)
        let source = text.substring(with: line)
        guard let m = headingPrefix.firstMatch(in: source, range: NSRange(location: 0, length: (source as NSString).length)),
              sel.location == line.location + m.range.length else { return nil }
        let rest = (source as NSString).substring(from: m.range.length)
        guard !rest.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return Change(range: NSRange(location: line.location, length: 0), replacement: "\n",
                      selection: NSRange(location: sel.location + 1, length: 0))
    }

    // MARK: Helpers

    private static func toggleInlineLines(_ marker: String, in text: NSString, selection: NSRange) -> Change {
        var parts: [NSRange] = []
        var location = selection.location
        while location < NSMaxRange(selection) {
            let line = ListEditing.lineRange(at: location, in: text)
            let part = inlineContent(in: text, selection: NSIntersectionRange(line, selection))
            if part.length > 0 { parts.append(part) }
            let end = NSMaxRange(text.paragraphRange(for: NSRange(location: location, length: 0)))
            guard end > location else { break }
            location = end
        }
        let remove = parts.allSatisfy { inlineActive(marker, in: text, selection: $0) }
        let changes = parts.compactMap { part -> Change? in
            if !remove && inlineActive(marker, in: text, selection: part) { return nil }
            return toggleInline(marker, in: text, selection: part)
        }
        let region = changes.reduce(selection) { NSUnionRange($0, $1.range) }
        let result = NSMutableString(string: text.substring(with: region))
        for change in changes.reversed() {
            result.replaceCharacters(in: NSRange(location: change.range.location - region.location, length: change.range.length),
                                     with: change.replacement)
        }
        func mapped(_ point: Int, end: Bool) -> Int {
            var delta = 0
            for change in changes {
                if point < change.range.location { break }
                if point <= NSMaxRange(change.range) {
                    return (end ? NSMaxRange(change.selection) : change.selection.location) + delta
                }
                delta += (change.replacement as NSString).length - change.range.length
            }
            return point + delta
        }
        let start = mapped(selection.location, end: false)
        return Change(range: region, replacement: result as String,
                      selection: NSRange(location: start, length: max(0, mapped(NSMaxRange(selection), end: true) - start)))
    }

    enum ListKind: String, CaseIterable {
        case bullet = "Bulleted", numbered = "Numbered", task = "Task"
    }

    static func toggleList(_ kind: ListKind, in text: NSString, selection: NSRange) -> Change {
        let block = selectedParagraphs(in: text, selection: selection)
        var source = text.substring(with: block)
        let newline = source.hasSuffix("\n")
        if newline { source.removeLast() }
        let lines = source.components(separatedBy: "\n")
        let items = lines.map(ListEditing.parse)
        let remove = items.allSatisfy { item in
            guard let item else { return false }
            switch kind {
            case .bullet: return item.bullet != nil && item.task == nil
            case .numbered: return item.number != nil && item.task == nil
            case .task: return item.task != nil
            }
        }
        var prefixes: [(location: Int, old: Int, new: Int)] = []
        var location = block.location
        let output = lines.enumerated().map { index, line -> String in
            let item = items[index]
            let indent = item?.indent ?? String(line.prefix { $0 == " " || $0 == "\t" })
            let oldPrefix = item?.prefixLength ?? (indent as NSString).length
            let marker: String
            switch kind {
            case .bullet: marker = "- "
            case .numbered: marker = "\(index + 1). "
            case .task: marker = "- [ ] "
            }
            let prefix = indent + (remove ? "" : marker)
            prefixes.append((location, oldPrefix, (prefix as NSString).length))
            location += (line as NSString).length + 1
            return prefix + (line as NSString).substring(from: oldPrefix)
        }.joined(separator: "\n") + (newline ? "\n" : "")
        return Change(range: block, replacement: output, selection: mapSelection(selection, replacingPrefixes: prefixes))
    }

    /// Keep the selected passage's endpoints while prefixes change on any number of lines.
    /// An endpoint inside removed markup lands at the new visible content, never in a marker.
    private static func mapSelection(_ selection: NSRange,
                                     replacingPrefixes prefixes: [(location: Int, old: Int, new: Int)]) -> NSRange {
        func mapped(_ point: Int) -> Int {
            var delta = 0
            for prefix in prefixes {
                if point < prefix.location { break }
                if point <= prefix.location + prefix.old { return prefix.location + delta + prefix.new }
                delta += prefix.new - prefix.old
            }
            return point + delta
        }
        let start = mapped(selection.location)
        return NSRange(location: start, length: max(0, mapped(NSMaxRange(selection)) - start))
    }

    /// A selection ending at the next paragraph's start does not include that paragraph.
    /// A selection that ends just past a line break does not take in the next paragraph.
    private static func selectedParagraphs(in text: NSString, selection: NSRange) -> NSRange {
        var range = selection
        if range.length > 0, text.character(at: NSMaxRange(range) - 1) == 10 { range.length -= 1 }
        return text.paragraphRange(for: range)
    }

    private struct InlineSpan {
        var range: NSRange
        var content: NSRange
        var open: NSRange
    }

    // These patterns mirror the highlighter, including both CommonMark emphasis spellings.
    private static let inlinePatterns: [String: [NSRegularExpression]] = [
        bold: [#"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#],
        italic: [#"(?<![*\w])(\*)(?![\s*])(.+?)(?<![\s*])\1(?![*\w])"#,
                 #"(?<![_\w])(_)(?![\s_])(.+?)(?<![\s_])\1(?![_\w])"#],
        strike: [#"(~~)(?=\S)(.+?)(?<=\S)\1"#],
        code: [#"(`+)(?!`)(.+?)(?<!`)\1(?!`)"#]
    ].mapValues { $0.map { try! NSRegularExpression(pattern: $0) } }
    private static let boldItalic = try! NSRegularExpression(pattern: #"(\*\*\*|___)(?=\S)(.+?)(?<=\S)\1"#)
    private static let quotePrefix = try! NSRegularExpression(pattern: #"^[ ]{0,3}(?:>[ \t]?)+"#)

    /// Native selections include hidden paragraph prefixes between their endpoints. Inline
    /// commands style the visible words, leaving headings, lists and quotes structurally intact.
    private static func inlineContent(in text: NSString, selection: NSRange) -> NSRange {
        let line = ListEditing.lineRange(at: selection.location, in: text)
        let source = text.substring(with: line)
        let full = NSRange(location: 0, length: (source as NSString).length)
        let prefix = headingPrefix.firstMatch(in: source, range: full)?.range.length
            ?? ListEditing.parse(source)?.prefixLength
            ?? quotePrefix.firstMatch(in: source, range: full)?.range.length ?? 0
        let content = NSRange(location: line.location + prefix, length: line.length - prefix)
        let start = min(NSMaxRange(selection), max(selection.location, content.location))
        return trimmed(NSRange(location: start, length: max(0, min(NSMaxRange(selection), NSMaxRange(content)) - start)), in: text)
    }

    static func inlineActive(_ marker: String, in text: NSString, selection: NSRange) -> Bool {
        guard selection.length > 0, NSMaxRange(selection) <= text.length else { return false }
        var location = selection.location
        var found = false
        while location < NSMaxRange(selection) {
            let line = ListEditing.lineRange(at: location, in: text)
            let part = inlineContent(in: text, selection: NSIntersectionRange(line, selection))
            if part.length > 0 {
                guard inlineSpan(marker, in: text, selection: part) != nil else { return false }
                found = true
            }
            let end = NSMaxRange(text.paragraphRange(for: NSRange(location: location, length: 0)))
            guard end > location else { break }
            location = end
        }
        return found
    }

    private static func inlineSpan(_ marker: String, in text: NSString, selection: NSRange) -> InlineSpan? {
        guard let patterns = inlinePatterns[marker], selection.length > 0 else { return nil }
        let paragraph = text.paragraphRange(for: selection)
        let codes = marker == code ? [] : inlinePatterns[code]![0].matches(in: text as String, range: paragraph).map(\.range)
        var spans: [InlineSpan] = []
        if marker == bold || marker == italic {
            for match in boldItalic.matches(in: text as String, range: paragraph) {
                let width = (marker as NSString).length
                spans.append(InlineSpan(range: match.range,
                    content: NSRange(location: match.range.location + width, length: match.range.length - 2 * width),
                    open: NSRange(location: match.range.location, length: width)))
            }
        }
        for pattern in patterns {
            spans += pattern.matches(in: text as String, range: paragraph).map {
                InlineSpan(range: $0.range, content: $0.range(at: 2), open: $0.range(at: 1))
            }
        }
        return spans.first { span in
            !codes.contains(where: { NSIntersectionRange($0, span.range).length > 0 }) &&
                selection.location >= span.range.location && NSMaxRange(selection) <= NSMaxRange(span.range) &&
                NSIntersectionRange(selection, span.content).length > 0
        }
    }

    static func wordRange(at p: Int, in text: NSString) -> NSRange {
        func isWord(_ i: Int) -> Bool {
            guard i >= 0, i < text.length, let u = UnicodeScalar(text.character(at: i)) else { return false }
            return CharacterSet.alphanumerics.contains(u) || u == "'" || u == "’"
        }
        var lo = p
        var hi = p
        while isWord(lo - 1) { lo -= 1 }
        while isWord(hi) { hi += 1 }
        return NSRange(location: lo, length: hi - lo)
    }

    private static func trimmed(_ r: NSRange, in text: NSString) -> NSRange {
        var lo = r.location
        var hi = NSMaxRange(r)
        func space(_ i: Int) -> Bool { text.character(at: i) == 0x20 || text.character(at: i) == 0x09 }
        while lo < hi, space(lo) { lo += 1 }
        while hi > lo, space(hi - 1) { hi -= 1 }
        return NSRange(location: lo, length: hi - lo)
    }

    private static func count(of ch: Character, endingAt i: Int, in text: NSString) -> Int {
        let u = ch.utf16.first!
        var n = 0
        while i - n - 1 >= 0, text.character(at: i - n - 1) == u { n += 1 }
        return n
    }

    private static func count(of ch: Character, startingAt i: Int, in text: NSString) -> Int {
        let u = ch.utf16.first!
        var n = 0
        while i + n < text.length, text.character(at: i + n) == u { n += 1 }
        return n
    }
}
