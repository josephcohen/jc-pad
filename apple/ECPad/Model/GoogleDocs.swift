import Foundation

/// A Google Doc from its link, imported once as an ordinary note: one way, nothing is written back
/// to Google. There is no Google sign-in: the Doc is fetched through Google's Markdown export,
/// which answers only for a Doc shared as "Anyone with the link" (a private Doc gets a sign-in
/// page, a 401/403 or a 404 instead of Markdown).
enum GoogleDocs {
    /// What a pasted link is.
    enum Link: Equatable {
        /// An editor, viewer or preview link: the Doc's id.
        case document(String)
        /// A "Publish to the web" link (`/d/e/<published id>/pub`): it has no Markdown export.
        case published
        /// Not a Google Docs link.
        case other
    }

    /// The Doc behind `link`: `https://docs.google.com/document/d/<ID>/edit?tab=t.0`, `/view`,
    /// `/preview`, with or without `u/0/`, a query or a fragment, or no scheme.
    static func parse(_ link: String) -> Link {
        guard let id = GoogleSlides.fileID(link, product: "document") else { return .other }
        if id == "e" { return .published }
        return GoogleSlides.isFileID(id) ? .document(id) : .other
    }

    /// The whole Doc as Markdown (Drive's documented `text/markdown` export; verified 2026-11-12
    /// against Google's public Docs API sample: a 307 to googleusercontent.com, then
    /// `text/x-markdown; charset=utf-8` with a Content-Disposition `<name>.md`). There is no tab
    /// parameter: a pasted link's `?tab=` is ignored and Google decides what a Doc with tabs exports.
    static func exportURL(documentID: String) -> URL {
        URL(string: "https://docs.google.com/document/d/\(documentID)/export?format=md")!
    }

    /// The link the note keeps to its Doc: the editor, whatever was pasted.
    static func editLink(documentID: String) -> String {
        "https://docs.google.com/document/d/\(documentID)/edit"
    }

    /// The export's Markdown and the Doc's name (from Content-Disposition, without `.md`), or the
    /// error the writer reads. A sign-in page, 401/403/404 or HTML instead of Markdown means the
    /// Doc isn't shared by link.
    static func check(_ download: GoogleSlides.Download) throws -> (markdown: String, name: String?) {
        if let host = download.finalURL?.host?.lowercased(), host.hasPrefix("accounts.") { throw AnnotateImportError.docNotShared }
        switch download.status {
        case 200: break
        case 401, 403, 404: throw AnnotateImportError.docNotShared
        default: throw AnnotateImportError.docFailed
        }
        if download.contentType?.lowercased().contains("text/html") == true { throw AnnotateImportError.docNotShared }
        guard let data = try? Data(contentsOf: download.file, options: .mappedIfSafe),
              let text = String(data: data, encoding: .utf8) else { throw AnnotateImportError.docFailed }
        let opening = text.prefix(256).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if opening.hasPrefix("<!doctype html") || opening.hasPrefix("<html") { throw AnnotateImportError.docNotShared }
        var name = GoogleSlides.fileName(contentDisposition: download.contentDisposition)
        for suffix in [".md", ".markdown"] where name?.lowercased().hasSuffix(suffix) == true {
            name = String(name!.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
        }
        return (text, name?.isEmpty == false ? name : nil)
    }

    /// What the export becomes: the note's title and the Markdown under its `# Title`.
    struct Note: Equatable, Sendable {
        var title: String
        var body: String
    }

    /// The Doc's opening heading is the title (and leaves the body); without one, the Doc's name,
    /// else "Google Doc". The body is `clean(_:)`'s.
    static func note(markdown: String, name: String?) -> Note {
        let cleaned = clean(markdown)
        var lines = cleaned.components(separatedBy: "\n")
        if let first = lines.first, let heading = headingText(first) {
            let title = plainTitle(heading)
            if !title.isEmpty {
                lines.removeFirst()
                return Note(title: title, body: lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        let fallback = name.map(plainTitle) ?? ""
        return Note(title: fallback.isEmpty ? "Google Doc" : fallback, body: cleaned)
    }

    // MARK: - Cleaning the export

    /// Google's Markdown made ordinary: embedded images (base64 `data:` reference definitions,
    /// often megabytes) become `*Image*` like a Notion-hosted image, with nothing of the data
    /// left; backslash escapes that cannot change what the line means are removed; headings,
    /// lists, links, emphasis, tables and code are kept as exported.
    static func clean(_ markdown: String) -> String {
        let text = markdown.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var lines = text.components(separatedBy: "\n")
        // `[image1]: <data:image/png;base64,…>`: the labels, and the lines gone.
        var dataLabels = Set<String>()
        lines.removeAll { line in
            guard let label = dataDefinitionLabel(line) else { return false }
            dataLabels.insert(label)
            return true
        }
        var fence: String?
        var out: [String] = []
        out.reserveCapacity(lines.count)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if trimmed.hasPrefix(open) { fence = nil }
                out.append(line)
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fence = String(trimmed.prefix(3))
                out.append(line)
                continue
            }
            // Dropped definitions leave blank runs: at most one blank line outside code.
            if trimmed.isEmpty {
                if out.last.map({ !$0.isEmpty }) ?? false { out.append("") }
                continue
            }
            out.append(unescape(replacingDataImages(line, labels: dataLabels)))
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func re(_ pattern: String) -> NSRegularExpression {
        // Patterns are literals; a failure here is a programming error.
        try! NSRegularExpression(pattern: pattern)
    }

    private static let dataDefinition = re(#"^ {0,3}\[([^\]]+)\]:\s*<?data:"#)
    private static let referenceImage = re(#"!\[([^\]]*)\]\[([^\]]*)\]"#)
    private static let inlineDataImage = re(#"!\[([^\]]*)\]\(\s*<?data:[^)]*\)"#)
    private static let heading = re(#"^ {0,3}#{1,6}\s+(.+?)\s*#*\s*$"#)

    /// The label of a reference definition whose target is a `data:` URI.
    static func dataDefinitionLabel(_ line: String) -> String? {
        // Cheap test first: most lines are text, and a data line can be megabytes long.
        guard line.contains("]:"), line.contains("data:") else { return nil }
        let ns = line as NSString
        let scan = NSRange(location: 0, length: min(ns.length, 512))
        guard let match = dataDefinition.firstMatch(in: line, range: scan) else { return nil }
        return ns.substring(with: match.range(at: 1)).lowercased()
    }

    /// `![alt][imageN]` naming a data definition, and `![alt](data:…)`, as `*Image*` / `*Image: alt*`.
    private static func replacingDataImages(_ line: String, labels: Set<String>) -> String {
        guard line.contains("![") else { return line }
        var result = line
        for (regex, isReference) in [(inlineDataImage, false), (referenceImage, true)] {
            let ns = result as NSString
            let matches = regex.matches(in: result, range: NSRange(location: 0, length: ns.length))
            for match in matches.reversed() {
                let alt = ns.substring(with: match.range(at: 1))
                if isReference {
                    let label = ns.substring(with: match.range(at: 2))
                    guard labels.contains((label.isEmpty ? alt : label).lowercased()) else { continue }
                }
                let caption = plainTitle(alt)
                result = (result as NSString).replacingCharacters(in: match.range,
                                                                  with: caption.isEmpty ? "*Image*" : "*Image: \(caption)*")
            }
        }
        return result
    }

    /// Punctuation Google escapes that can mean something only where `keepsEscape` says.
    private static let unescapable: Set<Character> = [".", "!", "-", "+", "#", ">", "(", ")", "=", "~",
                                                      "'", "\"", ",", ":", ";", "?", "/", "%", "$", "@", "{", "}", "^"]

    /// One line without the escapes that change nothing. `* _ [ ] | < & \` and backticks keep theirs
    /// everywhere; code spans are left alone.
    static func unescape(_ line: String) -> String {
        guard line.contains("\\") else { return line }
        let chars = Array(line)
        let start = contentStart(chars)
        var out = ""
        out.reserveCapacity(chars.count)
        var inCode = false
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "`" { inCode.toggle() }
            if c == "\\", !inCode, i + 1 < chars.count {
                let next = chars[i + 1]
                if unescapable.contains(next), !keepsEscape(next, at: i, in: chars, contentStart: start, written: out) {
                    out.append(next)
                } else {
                    out.append(c)
                    out.append(next)
                }
                i += 2
                continue
            }
            out.append(c)
            i += 1
        }
        return out
    }

    /// Where a line's text begins after its indent, quote markers and list marker.
    private static func contentStart(_ chars: [Character]) -> Int {
        var i = 0
        func spaces() { while i < chars.count, chars[i] == " " || chars[i] == "\t" { i += 1 } }
        spaces()
        while i < chars.count, chars[i] == ">" { i += 1; spaces() }
        let marker = i
        if i < chars.count, "-*+".contains(chars[i]), i + 1 < chars.count, chars[i + 1] == " " {
            i += 1; spaces(); return i
        }
        while i < chars.count, chars[i].isASCII, chars[i].isNumber { i += 1 }
        if i > marker, i < chars.count, chars[i] == "." || chars[i] == ")", i + 1 < chars.count, chars[i + 1] == " " {
            i += 1; spaces(); return i
        }
        return marker
    }

    /// Whether removing the backslash before `c` (at `index`) could make Markdown of plain text.
    private static func keepsEscape(_ c: Character, at index: Int, in chars: [Character], contentStart: Int,
                                    written: String) -> Bool {
        let after: Character? = index + 2 < chars.count ? chars[index + 2] : nil
        switch c {
        case "#", ">", "-", "+":
            // A heading, quote, list item or rule at the start of the text.
            return index == contentStart
        case "=", "~":
            // `==highlight==`, `~~strike~~`, a setext underline.
            if index == contentStart { return true }
            let doubled = written.last == c || after == c || (after == "\\" && index + 3 < chars.count && chars[index + 3] == c)
            return doubled
        case ".", ")":
            // `1\.` opening the text would become a numbered list.
            return index > contentStart && chars[contentStart..<index].allSatisfy { $0.isASCII && $0.isNumber }
        case "!":
            return after == "["
        case "(":
            return written.last == "]"
        default:
            return false
        }
    }

    /// An ATX heading's text, or nil.
    private static func headingText(_ line: String) -> String? {
        let ns = line as NSString
        guard let match = heading.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: match.range(at: 1))
    }

    /// Text for a title: no escapes, no inline markup, one line.
    private static func plainTitle(_ text: String) -> String {
        var plain = ""
        var escaped = false
        for c in text {
            if c == "\\", !escaped { escaped = true; continue }
            escaped = false
            plain.append(c)
        }
        return MarkdownText.plain(plain).components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
    }
}

/// A Google Docs, Sheets or Slides file link, known by its host and path (docs.google.com,
/// `/document/`, `/spreadsheets/`, `/presentation/` then `d/<id>`, `u/N/` allowed). Its page is
/// Google's JavaScript editor: read as a web page it is only Google's “enable JavaScript” notice, so
/// a project never reads it, summarizes it or shows its text (2026-11-12).
enum GoogleWorkspaceLink: Equatable {
    case document, spreadsheet, presentation

    init?(_ link: String) {
        let products: [(String, GoogleWorkspaceLink)] = [("document", .document), ("spreadsheets", .spreadsheet),
                                                         ("presentation", .presentation)]
        guard let kind = products.first(where: { GoogleSlides.fileID(link, product: $0.0) != nil })?.1 else { return nil }
        self = kind
    }

    /// A page title as Google sets it, without its “ - Google Docs” ending (Sheets, Slides too);
    /// the title unchanged when nothing would be left.
    static func plainTitle(_ title: String) -> String {
        for product in ["Docs", "Sheets", "Slides"] {
            for dash in ["-", "–", "—"] {
                let suffix = " \(dash) Google \(product)"
                guard title.hasSuffix(suffix) else { continue }
                let trimmed = String(title.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
                return trimmed.isEmpty ? title : trimmed
            }
        }
        return title
    }
}
