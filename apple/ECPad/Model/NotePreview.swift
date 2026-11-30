import Foundation

/// What a card's preview leaves out at the start of a note (pure, tested): the preview begins with
/// the note's own words. `MarkdownText.excerpt` applies it while the library is read, so lists draw
/// the cached excerpt and never parse a note while scrolling.
///
/// Skipped while no body text has been kept yet: a repeat of the title (a plain line or a heading),
/// a date or byline line (“Sunday, October 18, 2026 · 10:47 AM · Eddie Cohen”, “2026-10-18”,
/// “10.16.26”, “October 14, 2026 · Ana Ruiz, Ben Ode”), a bare section label (“Summary”,
/// “## Summary (Claude)”, “**Key points**”, “Where we are”, “Notes:”), a local file path or
/// screenshot name (“/Users/eddie/Desktop/CleanShot 2…”), the AI disclosure line and Granola's
/// “Open in Granola” link. Kept lines lose leftover Markdown (`clean`): task boxes read ☐ / ☑.
enum NotePreview {
    /// Section labels that never say anything on their own (lowercased, without “(Claude)” or “:”).
    static let labels: Set<String> = [
        "summary", "ai summary", "overview", "notes", "meeting notes", "my notes", "key points", "tl;dr", "tldr",
        "transcript", "entry", "journal entry", "therapy notes", "highlights", "recap", "details", "agenda",
        "action items", "next steps", "takeaways", "key takeaways", "context", "background", "decisions",
        "open questions", "themes", "notes from today", "raw thoughts", "where we are", "where it stands",
        "where things stand", "status", "update", "todo", "to do", "tasks", "ideas", "thoughts",
    ]

    /// A leading line the preview skips. `line` is the raw Markdown line, `plain` its display text.
    static func isBoilerplate(line: String, plain: String, title: String?, nextPlain: String? = nil) -> Bool {
        let text = plain.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return false }
        if let title, sameWords(text, title) { return true }
        if isLabel(text) { return true }
        if isShortHeadingLabel(text, followedBy: nextPlain) { return true }
        if isDateOrByline(text) { return true }
        // Older Granola imports put the source link on the same line as the date and attendees.
        if text.contains("Open in Granola") {
            let metadata = text.replacingOccurrences(of: "Open in Granola", with: "")
                .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "·|")))
            if metadata.isEmpty || isDateOrByline(metadata) { return true }
        }
        if text.hasPrefix("AI summary of ") { return true }
        if isFileReference(text) { return true }
        let raw = line.trimmingCharacters(in: .whitespaces)
        if raw.hasPrefix("["), raw.hasSuffix(")"), text.hasPrefix("Open in ") { return true }
        return false
    }

    /// A compact title-cased line before a sentence is a section label, not the note's first
    /// words. Requiring title case keeps sentence fragments such as “I feel stuck right now”.
    static func isShortHeadingLabel(_ text: String, followedBy next: String?) -> Bool {
        let terminal = CharacterSet(charactersIn: ".!?:;,–—")
        guard !text.unicodeScalars.contains(where: terminal.contains),
              let next = next?.trimmingCharacters(in: .whitespaces),
              let last = next.last, ".!?".contains(last) else { return false }
        let words = text.split(whereSeparator: \.isWhitespace)
        guard (1...5).contains(words.count) else { return false }
        let connectors: Set<String> = ["a", "an", "and", "at", "by", "for", "in", "of", "on", "or", "the", "to", "with"]
        return words.enumerated().allSatisfy { index, word in
            let cleaned = word.trimmingCharacters(in: .punctuationCharacters)
            guard !cleaned.isEmpty else { return false }
            if index > 0, connectors.contains(cleaned.lowercased()) { return true }
            return cleaned.first?.isUppercase == true
        }
    }

    /// “Summary”, “Summary (Claude)”, “Key points:” — a label with nothing after it.
    static func isLabel(_ text: String) -> Bool {
        var label = text.trimmingCharacters(in: .whitespaces).lowercased()
        if label.hasSuffix(":") { label.removeLast() }
        if label.hasSuffix("(claude)") { label = String(label.dropLast("(claude)".count)) }
        label = label.trimmingCharacters(in: .whitespaces)
        return labels.contains(label) || TranscriptSummaryStyle.allCases.contains { style in
            style.categories.contains { $0.caseInsensitiveCompare(label) == .orderedSame }
        }
    }

    /// A line made only of dates, times and names, with at least one date or time:
    /// “Sunday, October 18, 2026 · 10:47 AM · Eddie Cohen”, “Oct 18”, “2026-10-18”, “9/14/26”.
    static func isDateOrByline(_ text: String) -> Bool {
        guard text.count <= 160 else { return false }
        let segments = text.components(separatedBy: " · ").flatMap { $0.components(separatedBy: " | ") }
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !segments.isEmpty else { return false }
        var dated = false
        for segment in segments {
            if isDateOrTime(segment) { dated = true } else if !isNames(segment) { return false }
        }
        return dated
    }

    private static let weekdays: Set<String> = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "mon", "tue", "tues", "wed", "thu", "thur", "thurs", "fri", "sat", "sun",
    ]
    private static let months: Set<String> = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october",
        "november", "december", "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
    ]
    private static let joiners: Set<String> = ["at", "on", "am", "pm", "a.m", "p.m", "-", "–", "—", "to"]

    /// Every word a weekday, month, number, clock time or ISO/slash date, and at least one digit.
    private static func isDateOrTime(_ segment: String) -> Bool {
        guard segment.contains(where: \.isNumber) else { return false }
        let words = segment.split(whereSeparator: { $0 == " " || $0 == "," }).map { word in
            word.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        }
        guard !words.isEmpty else { return false }
        return words.allSatisfy { word in
            weekdays.contains(word) || months.contains(word) || joiners.contains(word) || isNumeric(word)
        }
    }

    /// 2026, 18, 18th, 10:47, 10:47am, 2026-10-18, 9/14/26.
    private static func isNumeric(_ word: String) -> Bool {
        var core = Substring(word)
        for suffix in ["st", "nd", "rd", "th", "am", "pm"] where core.hasSuffix(suffix) && core.count > suffix.count {
            core = core.dropLast(suffix.count)
            break
        }
        guard core.first?.isNumber == true, core.count <= 10 else { return false }
        return core.allSatisfy { $0.isNumber || $0 == ":" || $0 == "-" || $0 == "/" || $0 == "." }
    }

    /// “Eddie Cohen”, “By Eddie Cohen”, “Ana Ruiz, Ben Ode”: short capitalized names, no digits.
    private static func isNames(_ segment: String) -> Bool {
        var text = segment
        for prefix in ["By ", "by ", "With ", "with "] where text.hasPrefix(prefix) { text.removeFirst(prefix.count) }
        let names = text.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        return names.allSatisfy { name in
            let words = name.split(separator: " ")
            guard (1...4).contains(words.count) else { return false }
            return words.allSatisfy { word in
                guard let first = word.first, first.isUppercase, first.isLetter else { return false }
                return !word.contains(where: \.isNumber)
            }
        }
    }

    /// A local path or a screenshot's file name on its own line: “/Users/eddie/Desktop/CleanShot 2026-…”,
    /// “~/Downloads/a.pdf”, “file:///…”, “Screenshot 2026-10-12 at 9.41.03 AM.png”.
    static func isFileReference(_ text: String) -> Bool {
        let lowered = text.lowercased()
        if ["/users/", "/volumes/", "/private/", "/var/", "~/", "file://"].contains(where: lowered.hasPrefix) { return true }
        if lowered.hasPrefix("cleanshot ") || lowered.hasPrefix("screenshot ") || lowered.hasPrefix("screen shot ") { return true }
        let ext = (lowered as NSString).pathExtension
        return !lowered.contains(" ") && ["png", "jpg", "jpeg", "heic", "gif", "pdf", "mov", "mp4", "m4a"].contains(ext)
    }

    /// A kept line's display text without leftover Markdown: “- [ ] Buy” → “☐ Buy”, “[x] Done” →
    /// “☑ Done”, nested “- ” / “> ” markers and “[[wiki]]” brackets dropped.
    static func clean(_ plain: String) -> String {
        var text = plain.trimmingCharacters(in: .whitespaces)
        var changed = true
        while changed {
            changed = false
            for marker in ["- ", "* ", "+ ", "> ", "#"] where text.hasPrefix(marker) {
                text = String(text.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
                changed = true
            }
        }
        if text.hasPrefix("[ ]") { text = "☐" + text.dropFirst(3) }
        else if text.hasPrefix("[x]") || text.hasPrefix("[X]") { text = "☑" + text.dropFirst(3) }
        return text.replacingOccurrences(of: "[[", with: "").replacingOccurrences(of: "]]", with: "")
    }

    private static func sameWords(_ a: String, _ b: String) -> Bool {
        let trim = CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".:!?"))
        let left = a.trimmingCharacters(in: trim), right = b.trimmingCharacters(in: trim)
        return !left.isEmpty && left.caseInsensitiveCompare(right) == .orderedSame
    }
}
