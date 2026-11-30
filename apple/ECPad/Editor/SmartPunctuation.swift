import Foundation

/// Markdown-safe smart punctuation while typing: converts straight quotes to curly quotes
/// (`“ ” ‘ ’`), `--` to an em dash (`—`) and `...` to an ellipsis (`…`) in prose, while leaving
/// fenced code blocks, inline code spans, link destinations, autolinks, pipe tables and
/// line-leading rules (`---`) untouched. Pure; every substitution carries its `undoOriginal`
/// so an immediate Backspace reverts to the raw ASCII punctuation.
enum SmartPunctuation {
    struct Edit: Equatable, Sendable {
        /// Range in the document before the keystroke that should be replaced.
        let range: NSRange
        /// Smart typographic replacement to insert.
        let replacement: String
        /// Raw ASCII sequence to restore if the writer immediately presses Backspace.
        let undoOriginal: String
    }

    /// Returns a smart-punctuation replacement for a single typed character at `selection`, or nil
    /// when native insertion should run unchanged.
    static func edit(for typed: String, at selection: NSRange, in text: NSString, inCodeBlock: Bool) -> Edit? {
        guard !inCodeBlock, selection.length == 0, selection.location >= 0, selection.location <= text.length,
              typed.count == 1 else { return nil }
        let para = text.paragraphRange(for: NSRange(location: selection.location, length: 0))
        let prefix = text.substring(with: NSRange(location: para.location, length: selection.location - para.location))
        if shouldSkip(prefix: prefix) { return nil }

        switch typed {
        case "\"":
            let quote = isOpeningContext(prefix: prefix) ? "\u{201C}" : "\u{201D}"
            return Edit(range: selection, replacement: quote, undoOriginal: "\"")
        case "'":
            let quote = isOpeningContext(prefix: prefix) ? "\u{2018}" : "\u{2019}"
            return Edit(range: selection, replacement: quote, undoOriginal: "'")
        case "-":
            guard selection.location >= para.location + 1,
                  text.character(at: selection.location - 1) == 0x2D else { return nil }
            // Never turn line-leading `-` / `--` / `---` (list items, thematic breaks) into an em dash.
            if prefix.allSatisfy({ $0 == " " || $0 == "\t" || $0 == ">" || $0 == "-" }) { return nil }
            // Leave an existing run of 3+ hyphens alone (e.g. ASCII rules inside prose).
            if selection.location >= para.location + 2, text.character(at: selection.location - 2) == 0x2D { return nil }
            return Edit(range: NSRange(location: selection.location - 1, length: 1),
                        replacement: "\u{2014}", undoOriginal: "--")
        case ".":
            guard selection.location >= para.location + 2,
                  text.character(at: selection.location - 1) == 0x2E,
                  text.character(at: selection.location - 2) == 0x2E else { return nil }
            if selection.location >= para.location + 3, text.character(at: selection.location - 3) == 0x2E { return nil }
            return Edit(range: NSRange(location: selection.location - 2, length: 2),
                        replacement: "\u{2026}", undoOriginal: "...")
        default:
            return nil
        }
    }

    /// True when the caret sits inside a Markdown construct where ASCII punctuation is syntax.
    private static func shouldSkip(prefix: String) -> Bool {
        let trimmed = prefix.drop(while: { $0 == " " || $0 == "\t" })
        // Code fence line (``` or ~~~) or pipe table row (| … or > | …).
        if trimmed.hasPrefix("`") || trimmed.hasPrefix("~") { return true }
        let afterQuotes = trimmed.drop(while: { $0 == ">" || $0 == " " || $0 == "\t" })
        if afterQuotes.hasPrefix("|") { return true }
        // Inside an unclosed inline code span: odd number of backtick runs before the caret.
        if insideInlineCode(prefix) { return true }
        // Inside a Markdown link destination `](…` or autolink `<http…`.
        if let openLink = prefix.range(of: "](", options: .backwards) {
            let after = prefix[openLink.upperBound...]
            if !after.contains(")") { return true }
        }
        if let openAuto = prefix.range(of: "<http", options: [.backwards, .caseInsensitive]) {
            let after = prefix[openAuto.upperBound...]
            if !after.contains(">") && !after.contains(" ") { return true }
        }
        return false
    }

    /// True when `prefix` ends inside an open `` `…` `` span (handles multi-backtick fences too).
    private static func insideInlineCode(_ prefix: String) -> Bool {
        var openCount: Int?
        var i = prefix.startIndex
        while i < prefix.endIndex {
            if prefix[i] == "`" {
                var end = i
                var count = 0
                while end < prefix.endIndex, prefix[end] == "`" {
                    end = prefix.index(after: end)
                    count += 1
                }
                if let expected = openCount {
                    if count == expected { openCount = nil }
                } else {
                    openCount = count
                }
                i = end
            } else {
                i = prefix.index(after: i)
            }
        }
        return openCount != nil
    }

    /// True when a quote typed at the end of `prefix` opens a quotation (rather than closing one
    /// or acting as an apostrophe).
    private static func isOpeningContext(prefix: String) -> Bool {
        // Strip trailing inline emphasis / link-text openers (`**`, `*`, `_`, `~~`, `[`) so
        // `**"word` or `["word` still opens with a left curly quote.
        var trimmed = prefix
        while let last = trimmed.last, last == "*" || last == "_" || last == "~" || last == "[" {
            trimmed.removeLast()
        }
        guard let prev = trimmed.last else { return true }
        return prev.isWhitespace || "([{\u{2014}\u{2013}\u{201C}\u{2018}".contains(prev)
    }
}
