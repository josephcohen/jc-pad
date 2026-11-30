import Foundation

/// A project's highlights (2026-11-12; Eddie: "a project should have a highlights page that links
/// to the page"): every highlight the store holds for the project's live items (a selection or
/// the Pencil in a note, a meeting, a voice note, a journal passage, a Claude Code note; a PDF Mark
/// Up saved into the project; a book in the project's folder), grouped by item in the project's
/// own order. What goes onto the project's page (`ProjectHighlightsPage`) and into its AI Doc.
/// Pure; tested in `ProjectHighlightsTests`.
enum ProjectHighlights {
    struct Group: Identifiable, Equatable {
        var item: ProjectItem
        /// Newest first, as the library's page orders a source's passages.
        var highlights: [Highlight]
        var id: String { item.id }
    }

    /// `items`: the project's list in its order; `highlights`: the store's, newest first;
    /// `savedPDFs`: a Mark Up document's package id → the project file it was saved as;
    /// `noteText`: a note's text by path (a journal passage keeps only the highlights inside its day).
    static func groups(items: [ProjectItem], highlights: [Highlight], savedPDFs: [String: String],
                       noteText: (String) -> String?) -> [Group] {
        var byNote: [String: [Highlight]] = [:], byFile: [String: [Highlight]] = [:]
        for highlight in highlights {
            if highlight.isBook {
                if let path = highlight.bookPath { byFile[path, default: []].append(highlight) }
            } else if let path = highlight.notePath {
                byNote[path, default: []].append(highlight)
            } else if let file = savedPDFs[highlight.packageID] {
                byFile[file, default: []].append(highlight)
            }
        }
        guard !byNote.isEmpty || !byFile.isEmpty else { return [] }
        // A journal is read once however many of its days are listed.
        var journals: [String: JournalPassages.Days] = [:]
        return items.compactMap { item -> Group? in
            guard item.state == .live else { return nil }
            var found: [Highlight] = []
            switch item.type {
            case .note, .meeting, .voice, .claudeCode:
                found = byNote[item.target] ?? []
            case .passage:
                let (path, day) = JournalPassages.split(item.target)
                guard let day, let notes = byNote[path], let days = journals[path] ?? noteText(path).map(JournalPassages.Days.init) else { break }
                journals[path] = days
                if let passage = days.text(of: day) {
                    let words = Words(passage)
                    found = notes.filter(words.contain)
                }
            case .file:
                found = byFile[item.target] ?? []
            case .link, .synthesis, .debate:
                break
            }
            return found.isEmpty ? nil : Group(item: item, highlights: found)
        }
    }

    /// A passage's text, its whitespace collapsed once for several highlights (and its Markdown
    /// left out the first time a highlight needs it).
    final class Words {
        private let text: String
        private let body: String
        private lazy var display = Words.flat(NoteHighlights.displayQuote(text))

        init(_ text: String) {
            self.text = text
            body = Words.flat(text)
        }

        private static func flat(_ s: String) -> String { s.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

        /// The highlight's words are in the text (whitespace aside): its raw anchor, else its
        /// quote, else its quote against the text with Markdown left out.
        func contain(_ highlight: Highlight) -> Bool {
            if let raw = highlight.anchor?.quote, !raw.isEmpty, body.contains(Words.flat(raw)) { return true }
            let quote = Words.flat(highlight.quote)
            guard !quote.isEmpty else { return false }
            return body.contains(quote) || display.contains(quote)
        }
    }

    static func count(_ groups: [Group]) -> Int { groups.reduce(0) { $0 + $1.highlights.count } }
}

/// The project's Highlights page (2026-11-12; Eddie: "have the page be editable as well"):
/// `Projects/<name>/Highlights.md`, EC Pad's project document like My Doc, opened and edited in the
/// note editor, kept out of the library's lists, search and every AI reader but the project's AI
/// Doc (which reads only what the owner typed on it). Each highlight on one of the project's items
/// is appended as its own block under its item's `## ` heading (made with the item's first
/// block): the quote (a table's rows, a picture as itself) then one line naming the item and the
/// day as a link to the passage. Blocks follow `HighlightNotes`' rules (exact bytes, a written id
/// never again, removal only while untouched), recorded in `.ecpad/project-highlights.json`. Pure;
/// tested in `ProjectHighlightsPageTests`.
enum ProjectHighlightsPage {
    static let fileName = "Highlights.md"
    static let recordPath = ".ecpad/project-highlights.json"

    static func path(_ folder: String) -> String { folder + "/" + fileName }

    /// `Projects/<name>/Highlights.md` (any case of the name, directly in a project's folder).
    static func isPagePath(_ path: String) -> Bool { folder(of: path) != nil }

    static func folder(of path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == Substring(ProjectFile.folder),
              parts[2].caseInsensitiveCompare(fileName) == .orderedSame else { return nil }
        return parts[0] + "/" + parts[1]
    }

    /// A new page: its title.
    static func initial(name: String) -> String { "# \(name) · Highlights\n" }

    /// The record's key for a highlight on one project's page.
    static func key(folder: String, highlight: Highlight) -> String { key(folder: folder, highlightKey: HighlightNotes.key(highlight)) }
    static func key(folder: String, highlightKey: String) -> String { folder + "|" + highlightKey }

    // MARK: Links

    /// Where a passage is, as a link from the page: the item's path relative to the page (as
    /// `project.md` writes it) and a text fragment (`#:~:text=` and the passage's first words, the
    /// web's own form), so another Markdown app opens the file and EC Pad opens it at the words.
    static func link(to target: String, from page: String, words: String) -> String {
        let destination = ProjectFile.destination(for: target, from: page)
        let fragment = TextFragment.make(words)
        guard !fragment.isEmpty else { return destination }
        if destination.hasPrefix("<"), destination.hasSuffix(">") { return String(destination.dropLast()) + "#" + fragment + ">" }
        return destination + "#" + fragment
    }

    /// The prefix every link to `target` from the page starts with (`](` and the path).
    static func linkPrefix(to target: String, from page: String) -> String {
        let destination = ProjectFile.destination(for: target, from: page)
        return "](" + (destination.hasSuffix(">") ? String(destination.dropLast()) : destination) + "#"
    }

    // MARK: Blocks

    /// One highlight's block: an excerpt box (`ExcerptBox`, as Add to… writes) holding the words,
    /// a table's header and rows, or the picture (its path rewritten to resolve from the page),
    /// then its source line `From [Item · ¶3 · Nov 12, 2026](link)` (`ExcerptBox.make`'s format).
    static func block(_ highlight: Highlight, itemTitle: String, target: String, page: String,
                      dateStyle: (Date) -> String = BookNoteExport.defaultDate) -> String {
        let body: String
        switch HighlightContent(highlight.quote) {
        case .prose(let text), .table(let text): body = text
        case .picture(let line):
            let from = highlight.notePath ?? target
            body = SelectionPieces.markdown(picture: line, destination: { PictureLinks.rewrite($0, from: from, to: page) })
        }
        let place: String? = highlight.isBook ? highlight.chapter : highlight.isDocument ? "p. \(highlight.page + 1)" : highlight.paragraphLabel
        let label = ([itemTitle, place].compactMap { $0 }.filter { !$0.isEmpty } + [dateStyle(highlight.created)]).joined(separator: " · ")
        let words = TextFragment.words(highlight.anchor?.quote ?? highlight.quote)
        return ExcerptBox.make(label: label, link: link(to: target, from: page, words: words), body: body)
    }

    // MARK: The first format

    /// A block as build 145 wrote it (the quote, a table or a picture; a blank line; `— [label](link)`;
    /// a prose quote with `> ` before its first line) made into its excerpt box (`block` today);
    /// nil for anything else, a box included.
    static func boxed(legacy block: String) -> String? {
        guard block.hasSuffix(")\n"), !ExcerptBox.isHeader(block.components(separatedBy: "\n")[0]),
              let split = block.range(of: "\n\n— [", options: .backwards) else { return nil }
        var body = String(block[..<split.lowerBound])
        let source = String(block[block.index(split.upperBound, offsetBy: -1)...].dropLast())
        let ns = source as NSString
        guard let match = legacySource.firstMatch(in: source, range: NSRange(location: 0, length: ns.length)),
              !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let label = ns.substring(with: match.range(at: 1)).replacingOccurrences(of: "\\[", with: "[").replacingOccurrences(of: "\\]", with: "]")
        if body.hasPrefix("> ") { body.removeFirst(2) }
        return ExcerptBox.make(label: label, link: ns.substring(with: match.range(at: 2)), body: body)
    }

    private static let legacySource = try! NSRegularExpression(pattern: #"^\[((?:\\.|[^\]\\])*)\]\(([^\n]+)\)$"#)

    /// What converting the page's first-format blocks does: each recorded block (`blocks`: record
    /// key → its exact text) still on the page byte for byte becomes its box, in place (`edits`);
    /// `converted`: key → the box the record now holds. An edited or deleted block is left alone.
    static func migration(text: String, blocks: [String: String]) -> (edits: [(range: NSRange, replacement: String)], converted: [String: String]) {
        var edits: [(range: NSRange, replacement: String)] = []
        var converted: [String: String] = [:]
        let utf8 = text.utf8
        for (key, block) in blocks.sorted(by: { $0.key < $1.key }) {
            guard let box = boxed(legacy: block) else { continue }
            let found = HighlightNotes.occurrences(of: block, in: text)
            guard !found.isEmpty else { continue }
            converted[key] = box
            for bytes in found {
                let range = NSRange(utf8.index(utf8.startIndex, offsetBy: bytes.lowerBound)..<utf8.index(utf8.startIndex, offsetBy: bytes.upperBound), in: text)
                if !edits.contains(where: { NSIntersectionRange($0.range, range).length > 0 }) { edits.append((range, box)) }
            }
        }
        return (edits.sorted { $0.range.location < $1.range.location }, converted)
    }

    /// One block to put on the page: the record key, its item (target, title) and its exact text.
    struct Entry: Equatable {
        var key: String
        var target: String
        var title: String
        var block: String
    }

    struct Plan {
        /// Insertions into the page's text (UTF-16 ranges of length 0) and what goes there, in order.
        var edits: [(range: NSRange, replacement: String)] = []
        var written: [Entry] = []
        var found: [Entry] = []
    }

    /// What appending `entries` to the page (text `text`, at `page`) does: each block goes at the
    /// end of its item's section (after the last line linking to that item, before the next
    /// heading) or, for an item with none yet, under a new `## Title` at the end. Skipped: keys in
    /// `consumed` (written before; perhaps deleted by the owner since) and blocks already there
    /// byte for byte (recorded, not written again). The owner's text is never rewritten or moved.
    static func plan(text: String, page: String, entries: [Entry], consumed: Set<String>) -> Plan {
        var plan = Plan()
        let ns = text as NSString
        let bytes = Array(text.utf8)
        var atOffset: [Int: [String]] = [:]
        var newItems: [(target: String, title: String, blocks: [String])] = []
        // Every block planned so far, by its bytes (never `String ==`: NFC and NFD compare equal).
        var pending = Set<Data>()
        for entry in entries where !consumed.contains(entry.key) {
            let block = Data(entry.block.utf8)
            if pending.contains(block) || HighlightNotes.contains(entry.block, inBytes: bytes) {
                plan.found.append(entry)
                continue
            }
            pending.insert(block)
            plan.written.append(entry)
            if let offset = sectionEnd(linkPrefix: linkPrefix(to: entry.target, from: page), in: ns) {
                atOffset[offset, default: []].append(entry.block)
            } else if let index = newItems.firstIndex(where: { $0.target == entry.target }) {
                newItems[index].blocks.append(entry.block)
            } else {
                newItems.append((entry.target, entry.title, [entry.block]))
            }
        }
        var offsets = atOffset.keys.sorted()
        if !newItems.isEmpty, !offsets.contains(ns.length) { offsets.append(ns.length) }
        for offset in offsets {
            var parts = atOffset[offset] ?? []
            if offset == ns.length {
                parts += newItems.map { item in
                    "## " + item.title.replacingOccurrences(of: "\n", with: " ") + "\n\n" + item.blocks.joined(separator: "\n")
                }
            }
            guard !parts.isEmpty else { continue }
            let before = ns.substring(to: offset)
            let lead = before.isEmpty ? "" : before.hasSuffix("\n\n") ? "" : before.hasSuffix("\n") ? "\n" : "\n\n"
            plan.edits.append((range: NSRange(location: offset, length: 0),
                               replacement: lead + parts.joined(separator: "\n") + (offset < ns.length ? "\n" : "")))
        }
        return plan
    }

    /// The end of the section holding the last link with `linkPrefix`: the start of the next
    /// heading line after it, else the end of the text; nil when no line links there.
    static func sectionEnd(linkPrefix: String, in text: NSString) -> Int? {
        let found = text.range(of: linkPrefix, options: [.literal, .backwards])
        guard found.location != NSNotFound else { return nil }
        var start = NSMaxRange(text.lineRange(for: found))
        while start < text.length {
            let line = text.lineRange(for: NSRange(location: start, length: 0))
            let content = text.substring(with: line)
            if content.hasPrefix("# ") || content.hasPrefix("## ") { return start }
            start = NSMaxRange(line)
        }
        return text.length
    }

    /// What the owner typed on the page: its paragraphs without headings and without excerpt
    /// boxes (the passages come from the store; text inside a box is the excerpt, outside is his).
    /// The AI Doc reads this.
    static func ownersText(_ text: String) -> String {
        let paragraphs = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .newlines) }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        var kept: [String] = []
        for paragraph in paragraphs {
            var lines = paragraph.components(separatedBy: "\n")
            // A box runs from its first line through the `>` lines after it.
            if let header = lines.firstIndex(where: ExcerptBox.isHeader) {
                var end = header + 1
                while end < lines.count, lines[end].range(of: #"^[ \t]{0,3}>"#, options: .regularExpression) != nil { end += 1 }
                lines.removeSubrange(header..<end)
            }
            lines = lines.filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
            if lines.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) { kept.append(lines.joined(separator: "\n")) }
        }
        return kept.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// A text fragment (`#:~:text=…`, the web's way to link to words in a page): the first words of
/// a passage, percent-encoded. EC Pad opens such a link at the words (`AppModel.openNoteLink`);
/// other apps open the file. Pure.
enum TextFragment {
    static let prefix = ":~:text="
    static let maxWords = 8

    /// The passage's first words, its Markdown (pipes, image syntax, emphasis) left out.
    static func words(_ raw: String) -> String {
        let plain = MarkdownText.plain(raw.replacingOccurrences(of: "|", with: " ")).replacingOccurrences(of: "---", with: " ")
        // Words and numbers as written ("3,495", "4.5"): the find matches them character for character.
        return plain.split(whereSeparator: { !$0.isLetter && !$0.isNumber && !"'’,.%$".contains($0) })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ",.")) }.filter { !$0.isEmpty }
            .prefix(maxWords).joined(separator: " ")
    }

    static func make(_ words: String) -> String {
        guard !words.isEmpty else { return "" }
        let allowed = CharacterSet.alphanumerics
        return prefix + (words.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
    }

    /// A link's destination split into its path and the words of its text fragment (nil: none).
    static func split(_ destination: String) -> (path: String, words: String?) {
        var value = destination
        if value.hasPrefix("<"), value.hasSuffix(">") { value = String(value.dropFirst().dropLast()) }
        guard let hash = value.range(of: "#") else { return (value.removingPercentEncoding ?? value, nil) }
        let path = String(value[..<hash.lowerBound]), fragment = String(value[hash.upperBound...])
        let words = fragment.hasPrefix(prefix) ? String(fragment.dropFirst(prefix.count)).removingPercentEncoding : nil
        return (path.removingPercentEncoding ?? path, words)
    }

    /// Where `words` are in `text`: as written, else with any spacing or Markdown between them.
    static func find(_ words: String, in text: String) -> NSRange? {
        let parts = words.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }
        guard !parts.isEmpty, let regex = try? NSRegularExpression(pattern: parts.joined(separator: #"[\s|*_~`>#!\[\]()=-]+"#),
                                                                    options: [.caseInsensitive]) else { return nil }
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))?.range
    }
}

/// Markdown links in a note (2026-11-12): the editor shows them styled but not live; Open Link
/// (the right-click and edit menus, ⌘-click on the Mac) follows the one at the caret. Pure.
enum NoteLinks {
    private static let link = try! NSRegularExpression(pattern: #"(?<!!)\[((?:\\.|[^\]\\\n])*)\]\((<[^>\n]+>|[^)\s]+)\)"#)

    /// The destination of the link holding `index` (or touching it at either end), as written.
    static func destination(at index: Int, in text: NSString) -> String? {
        guard index >= 0, index <= text.length else { return nil }
        let line = text.lineRange(for: NSRange(location: min(index, max(0, text.length - 1)), length: 0))
        guard text.range(of: "](", options: .literal, range: line).location != NSNotFound else { return nil }
        for match in link.matches(in: text as String, range: line) where match.range.location <= index && index <= NSMaxRange(match.range) {
            return text.substring(with: match.range(at: 2))
        }
        return nil
    }

    /// A relative destination resolved against the note at `from` (a library path); nil for a web
    /// address or one that climbs out of the library.
    static func resolve(_ path: String, from: String) -> String? {
        guard !path.isEmpty, !path.contains("://"), !path.hasPrefix("/") else { return nil }
        return DraftEngine.resolve(path, from: from)
    }
}
