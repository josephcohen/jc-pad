import Foundation

/// Synthesize's quotes, checked when the synthesis ends (pure, tested). The prompt asks for every
/// quote as `“the words” ([Title](link))`, the link copied from the material. Each such quote is
/// looked up in the text of the note its link names (`sources`: link → that note's text): found
/// when every part of it (split at an ellipsis) is in that text, ignoring case, spacing,
/// typographic quotes and dashes, and Markdown emphasis. A quote not found, or cited to a link the
/// material never gave, keeps its words and gets `notFound` after its citation, so the reader sees
/// which words Claude could not show came from the note. Quotes with no citation are left as they are.
enum SynthesisQuotes {
    /// Written after the citation of a quote not found in its note.
    static let notFound = "*(not found in that note)*"

    /// A quote in curly or straight double quotes, then (after a space, a comma or a dash, and an
    /// optional opening parenthesis) a Markdown link `[Title](link)`.
    private static let cited = try! NSRegularExpression(
        pattern: #"[“"]([^”"\n]{3,800})[”"]\s*(?:[,;:—–-]\s*)?\(?\[([^\]\n]+)\]\(<?([^)\s>]+)>?\)\)?"#)

    /// `text` with `notFound` after each cited quote that its note does not hold.
    static func marked(_ text: String, sources: [String: String]) -> String {
        let source = text as NSString
        let matches = cited.matches(in: text, range: NSRange(location: 0, length: source.length))
        guard !matches.isEmpty else { return text }
        var normalizedSources: [String: String] = [:]
        let result = NSMutableString(string: text)
        for match in matches.reversed() {
            let quote = source.substring(with: match.range(at: 1))
            let link = source.substring(with: match.range(at: 3))
            let key = sources[link] != nil ? link : (link.removingPercentEncoding ?? link)
            let haystack: String?
            if let cached = normalizedSources[key] {
                haystack = cached
            } else if let raw = sources[key] {
                let normalized = normalize(raw)
                normalizedSources[key] = normalized
                haystack = normalized
            } else {
                haystack = nil
            }
            if let haystack, isFound(quote, in: haystack) { continue }
            // Already marked (a synthesis checked twice) stays as it is.
            let end = NSMaxRange(match.range)
            if source.length >= end + notFound.utf16.count + 1,
               source.substring(with: NSRange(location: end, length: notFound.utf16.count + 1)) == " " + notFound { continue }
            result.insert(" " + notFound, at: end)
        }
        return result as String
    }

    /// How many cited quotes `marked` flagged in `text`.
    static func notFoundCount(_ text: String) -> Int {
        text.components(separatedBy: notFound).count - 1
    }

    /// Every part of `quote` between ellipses (3 characters or more after normalizing) is in `haystack`.
    static func isFound(_ quote: String, in haystack: String) -> Bool {
        let parts = quote.replacingOccurrences(of: "...", with: "…").components(separatedBy: "…")
            .map(normalize).filter { $0.count >= 3 }
        return !parts.isEmpty && parts.allSatisfy { haystack.contains($0) }
    }

    private static let markdownLink = try! NSRegularExpression(pattern: #"!?\[([^\]]*)\]\([^)]*\)"#)

    /// Lowercased, Markdown links reduced to their text, emphasis marks dropped, typographic
    /// quotes, apostrophes and dashes made plain, runs of white space made one space, trimmed.
    static func normalize(_ text: String) -> String {
        let linked = markdownLink.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length),
                                                           withTemplate: "$1")
        var out = ""
        out.reserveCapacity(linked.count)
        var lastWasSpace = false
        for character in linked.lowercased() {
            let plain: Character
            switch character {
            case "*", "_", "`": continue
            case "“", "”", "„", "«", "»": plain = "\""
            case "‘", "’", "‚": plain = "'"
            case "—", "–": plain = "-"
            default: plain = character
            }
            if plain.isWhitespace {
                if !lastWasSpace { out.append(" ") }
                lastWasSpace = true
            } else {
                out.append(plain)
                lastWasSpace = false
            }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }
}
