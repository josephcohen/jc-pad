import Foundation

/// Pure text helpers, ported line for line from `src/lib/text.ts` so both apps
/// derive the same titles, excerpts and filenames from the same file.
enum MarkdownText {
    private static func re(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
        // Patterns are literals; a failure here is a programming error.
        try! NSRegularExpression(pattern: pattern, options: options)
    }

    // JS: /^\s{0,3}#{1,6}\s+(.+?)\s*#*\s*$/m
    private static let heading = re(#"^\s{0,3}#{1,6}\s+(.+?)\s*#*\s*$"#, [.anchorsMatchLines])
    private static let image = re(#"!\[([^\]]*)\]\([^)]*\)"#)
    private static let link = re(#"\[([^\]]*)\]\([^)]*\)"#)
    private static let emphasisMarks = re(#"[*_~`]+"#)
    private static let highlight = re(#"==(?=\S)(.+?)(?<=\S)=="#)
    private static let blockMarks = re(#"^\s{0,3}(#{1,6}|>|[-+*]|\d+[.)])\s+"#, [.anchorsMatchLines])
    private static let fenceOrRule = re(#"^\s*(```|~~~|---\s*$)"#)
    private static let word = re(#"[\p{L}\p{N}][\p{L}\p{N}'’_-]*"#)

    private static func replace(_ s: String, _ r: NSRegularExpression, _ template: String) -> String {
        r.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: template)
    }

    /// Strip inline markdown markup for display.
    static func plain(_ s: String) -> String {
        var out = replace(s, image, "$1")
        out = replace(out, link, "$1")
        out = replace(out, highlight, "$1")
        out = replace(out, emphasisMarks, "")
        out = replace(out, blockMarks, "")
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Title from content: first heading, else first non-empty line, else nil.
    static func titleFromContent(_ content: String) -> String? {
        let ns = content as NSString
        if let m = heading.firstMatch(in: content, range: NSRange(location: 0, length: ns.length)) {
            let t = plain(ns.substring(with: m.range(at: 1)))
            return t.isEmpty ? nil : t
        }
        guard let line = content.components(separatedBy: "\n").first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else {
            return nil
        }
        let t = String(plain(line).prefix(120))
        return t.isEmpty ? nil : t
    }

    static func titleFor(_ content: String, filename: String) -> String {
        titleFromContent(content) ?? filename.replacingOccurrences(of: #"\.md$"#, with: "", options: [.regularExpression, .caseInsensitive])
    }

    private static func isHeadingLine(_ line: String) -> Bool {
        heading.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil
    }

    /// Body excerpt without the title line, nor the boilerplate that opens many notes (`NotePreview`).
    static func excerpt(_ content: String, max: Int = 180) -> String {
        let content = TranscriptFold.removing(from: content)
        let hasHeading = heading.firstMatch(in: content, range: NSRange(location: 0, length: (content as NSString).length)) != nil
        let title = titleFromContent(content)
        var skipped = false
        var body: [String] = []
        var length = 0
        var inExcerpts = false
        // Split on "\n" exactly like the web, line by line, stopping once there's
        // enough (a long note is never split whole).
        var lines = ExcerptLines(content)
        var lookahead: ExcerptLine?
        while let current = lines.next(cached: lookahead) {
            let l = current.raw
            if lookahead?.offset == current.offset { lookahead = nil }
            if l.wholeMatch(of: #/ {0,3}##[ \t]+(?i:Transcript)(?:[ \t]+#+)?[ \t\r]*/#) != nil { break }
            if !skipped && !l.trimmingCharacters(in: .whitespaces).isEmpty {
                // Skip the line the title came from (heading, or first non-empty line).
                if !hasHeading || isHeadingLine(l) {
                    skipped = true
                    continue
                }
            }
            if current.isFence { continue }
            let trimmed = l.trimmingCharacters(in: .whitespaces)
            if trimmed == TranscriptFold.label || trimmed == TranscriptFold.meetingLabel {
                inExcerpts = true
                continue
            }
            if inExcerpts {
                if trimmed.isEmpty || trimmed.hasPrefix(">") { continue }
                inExcerpts = false
            }
            guard let p = current.displayText else { continue }
            if p.range(of: #"^(Me|Them|Therapist):"#, options: [.regularExpression, .caseInsensitive]) != nil { continue }
            // The preview starts with the note's own words (`NotePreview`): no title repeat, date
            // or byline line, or bare “Summary” label. Done here, while the library is read, so
            // lists draw this cached excerpt and never parse a note while scrolling.
            if body.isEmpty {
                if lookahead == nil {
                    var remaining = lines
                    while let next = remaining.next() {
                        if next.displayText != nil { lookahead = next; break }
                    }
                }
                if NotePreview.isBoilerplate(line: l, plain: p, title: title,
                                             nextPlain: lookahead?.displayText) { continue }
            }
            body.append(p)
            length += p.count + (body.count > 1 ? 1 : 0)
            if length > max { break }
        }
        let text = body.joined(separator: " ")
        guard text.count > max else { return text }
        var cut = String(text.prefix(max))
        while cut.last?.isWhitespace == true { cut.removeLast() }
        return cut + "…"
    }

    private struct ExcerptLine {
        let offset: Int
        let raw: String
        let displayText: String?
        let isFence: Bool

        init(offset: Int, raw: String) {
            self.offset = offset
            self.raw = raw
            isFence = fenceOrRule.firstMatch(in: raw, range: NSRange(location: 0, length: (raw as NSString).length)) != nil
            if isFence || raw.trimmingCharacters(in: .whitespaces).hasPrefix("![") {
                displayText = nil
            } else {
                displayText = NotePreview.clean(plain(raw)).nilIfEmpty
            }
        }
    }

    /// A copyable cursor lets lookahead share line parsing without splitting a whole note.
    /// Blank lines are discarded before display filtering or lookahead.
    private struct ExcerptLines {
        let text: NSString
        var start = 0

        init(_ content: String) { text = content as NSString }

        mutating func next(cached: ExcerptLine? = nil) -> ExcerptLine? {
            while start <= text.length {
                let offset = start
                let nl = text.range(of: "\n", range: NSRange(location: start, length: text.length - start))
                let end = nl.location == NSNotFound ? text.length : nl.location
                let raw = text.substring(with: NSRange(location: start, length: end - start))
                start = end + 1
                if !raw.trimmingCharacters(in: .whitespaces).isEmpty {
                    if let cached, cached.offset == offset { return cached }
                    return ExcerptLine(offset: offset, raw: raw)
                }
            }
            return nil
        }
    }

    /// Filename slug. Same algorithm as `slugify()` in text.ts.
    static func slugify(_ title: String) -> String {
        let decomposed = title.decomposedStringWithCompatibilityMapping.unicodeScalars
            .filter { !(0x300...0x36F).contains($0.value) }
        var s = String(String.UnicodeScalarView(decomposed)).lowercased()
        s = s.replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
        s = s.replacingOccurrences(of: "^-+|-+$", with: "", options: .regularExpression)
        s = String(s.prefix(60)).replacingOccurrences(of: "-+$", with: "", options: .regularExpression)
        return s.isEmpty ? "untitled" : s
    }

    /// Words, characters and reading time. An image paragraph (`![](name.png)`) counts no words.
    static func stats(_ text: String) -> TextStats {
        let ns = text as NSString
        let counted = ns.range(of: "![").location == NSNotFound ? text : NoteImages.removingLines(from: text)
        let words = word.numberOfMatches(in: counted, range: NSRange(location: 0, length: (counted as NSString).length))
        return TextStats(words: words, chars: ns.length, readingMinutes: Int((Double(words) / 200).rounded(.up)))
    }

    static func relativeTime(_ date: Date, now: Date = Date()) -> String {
        let s = Int((now.timeIntervalSince(date)).rounded())
        if s < 45 { return "Just now" }
        let m = Int((Double(s) / 60).rounded())
        if m < 60 { return "\(m) min ago" }
        let h = Int((Double(m) / 60).rounded())
        if h < 24 { return "\(h) hr ago" }
        let d = Int((Double(h) / 24).rounded())
        if d == 1 { return "Yesterday" }
        if d < 7 { return "\(d) days ago" }
        let sameYear = Calendar.current.component(.year, from: date) == Calendar.current.component(.year, from: now)
        return date.formatted(sameYear ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year())
    }
}

/// Presentation-only cleanup for text Claude wrote before prompts switched from guillemets to
/// ordinary curly quotation marks. Unmatched marks are left alone rather than changing source
/// text that may use one intentionally.
enum ClaudeText {
    static func displayQuotes(_ text: String) -> String {
        var opens: [String.Index] = []
        var matched: Set<String.Index> = []

        for index in text.indices {
            switch text[index] {
            case "«":
                opens.append(index)
            case "»":
                guard let open = opens.popLast() else { continue }
                matched.insert(open)
                matched.insert(index)
            default:
                continue
            }
        }

        var result = ""
        result.reserveCapacity(text.count)
        for index in text.indices {
            if matched.contains(index) {
                result.append(text[index] == "«" ? "“" : "”")
            } else {
                result.append(text[index])
            }
        }
        return result
    }
}
