import Foundation

/// A project's own file, `Projects/<name>/project.md` (pure, tested). It is EC Pad's file, not a
/// note (hidden from the lists, search and the AI index), and plain Markdown that reads well by
/// itself, every link relative to the file:
///
///     # IM 2026 Thinking
///
///     What the project is for (optional).
///
///     ## Notes
///     - [Kickoff](../../Deal/kickoff.md)
///
///     ## Links
///     - [Q3 report](https://example.com/q3)
///
///     ## Meetings
///     - [Standup](../../Granola/Team/standup.md)
///
///     ## Files
///     - [report.pdf](report.pdf)
///
/// Edits touch only the lines they are about (an entry goes at the end of its section, a missing
/// section is made in this order, a moved note's destination is rewritten in place); everything
/// else written by hand stays.
enum ProjectFile {
    /// The library-level folder that holds every project.
    static let folder = "Projects"
    static let fileName = "project.md"

    /// Where an entry is listed: by what it is (Notes, Links, Meetings, Files: EC Pad files it
    /// there; its kind is Claude's or the default) or by the kind the writer chose for it
    /// (`## Thinking`, `## Conversations`, `## Research`, `## Data`, `## Drafts`).
    enum Section: String, CaseIterable, Sendable {
        case notes = "Notes", links = "Links", meetings = "Meetings", claudeCode = "Claude Code", files = "Files"
        case thinking = "Thinking", conversations = "Conversations", research = "Research", data = "Data", drafts = "Drafts"

        init?(heading: String) {
            guard let match = Self.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(heading) == .orderedSame }) else { return nil }
            self = match
        }

        init(kind: ProjectKind) {
            switch kind {
            case .thinking: self = .thinking
            case .conversations: self = .conversations
            case .research: self = .research
            case .data: self = .data
            case .drafts: self = .drafts
            }
        }

        /// The kind the writer chose by listing an item here; nil for the sections by type.
        var kind: ProjectKind? {
            switch self {
            case .notes, .links, .meetings, .claudeCode, .files: nil
            case .thinking: .thinking
            case .conversations: .conversations
            case .research: .research
            case .data: .data
            case .drafts: .drafts
            }
        }

        /// The section a library path belongs in: Claude Code's notes, Granola's meetings, files
        /// beside `project.md`, notes.
        static func of(path: String, project folder: String) -> Section {
            if path.hasPrefix(folder + "/" + ClaudeCodeNotes.folderName + "/") { return .claudeCode }
            if path.hasPrefix(folder + "/") { return .files }
            return path.hasPrefix(GranolaSync.rootFolder + "/") ? .meetings : .notes
        }

        /// The section by type for an entry of `type`.
        init(type: EntryType) {
            switch type {
            case .note: self = .notes
            case .meeting: self = .meetings
            case .claudeCode: self = .claudeCode
            case .link: self = .links
            case .file: self = .files
            }
        }
    }

    /// What an entry points at, whatever section lists it: a web page, a file beside `project.md`,
    /// a synced meeting, else a note (a journal passage is a note with `#day`).
    enum EntryType: String, Sendable {
        case note, meeting, link, claudeCode, file

        static func of(target: String, project folder: String) -> EntryType {
            if ProjectLinks.webURL(target) != nil { return .link }
            if target.hasPrefix(folder + "/" + ClaudeCodeNotes.folderName + "/") { return .claudeCode }
            if target.hasPrefix(folder + "/") { return .file }
            return target.hasPrefix(GranolaSync.rootFolder + "/") ? .meeting : .note
        }
    }

    /// The heading of the project's people (`## People`, one `- Name — why` per line); always last.
    static let peopleHeading = "People"

    /// One listed item: its section, label and target (a library path for notes, meetings and
    /// files; the address for links), what it is, the description lines under it (a link's
    /// summary), and its line in the file.
    struct Entry: Equatable, Sendable {
        var section: Section
        var title: String
        var target: String
        var line: Int
        var type: EntryType = .note
        var detail: String = ""
        /// The writer-confirmed tags from an indented `Tags:` line. Nil means automatic; an
        /// empty array means the writer explicitly removed every automatic tag.
        var tagsOverride: [String]? = nil

        /// The kind the writer chose (its section), nil when EC Pad or Claude decides.
        var kindOverride: ProjectKind? { section.kind }
    }

    struct Parsed: Equatable, Sendable {
        /// The `# ` title, nil when the file has none.
        var name: String?
        /// The text between the title and the first section, trimmed (the status line left out).
        var description: String
        var entries: [Entry]
        /// `Status: active` under the title; nil when there is none.
        var status: ProjectStatus? = nil
        /// `My Doc: <relative path>` in the preamble; nil uses the generated project note.
        var myDocPath: String? = nil
        var granolaFolder: ProjectGranolaFolder? = nil
    }

    /// `Status: <value>` (any case), read only between the title and the first section.
    private static func status(_ line: String) -> ProjectStatus? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("status:") else { return nil }
        return ProjectStatus(text: String(trimmed.dropFirst("status:".count)))
    }

    private static func myDocDestination(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("my doc:") else { return nil }
        let value = String(trimmed.dropFirst("my doc:".count)).trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    static func settingMyDoc(_ target: String?, in text: String, path: String) -> String {
        var body = lines(text)
        let firstSection = body.firstIndex { heading($0).map { $0.level >= 2 } ?? false } ?? body.count
        if let index = body[..<firstSection].firstIndex(where: { myDocDestination($0) != nil }) {
            if let target { body[index] = "My Doc: " + destination(for: target, from: path) }
            else { body.remove(at: index) }
            return body.joined(separator: "\n")
        }
        guard let target else { return text }
        let title = body[..<firstSection].firstIndex { heading($0)?.level == 1 }
        let statusIndex = body[..<firstSection].firstIndex { status($0) != nil }
        body.insert("My Doc: " + destination(for: target, from: path), at: statusIndex.map { $0 + 1 } ?? title.map { $0 + 1 } ?? 0)
        return body.joined(separator: "\n")
    }

    /// `text` with its status line set to `status` (nil removes it), right under the title.
    static func settingStatus(_ status: ProjectStatus?, in text: String) -> String {
        var body = lines(text)
        let firstSection = body.firstIndex { heading($0).map { $0.level >= 2 } ?? false } ?? body.count
        if let index = body[..<firstSection].firstIndex(where: { Self.status($0) != nil }) {
            if let status { body[index] = "Status: " + status.title } else {
                body.remove(at: index)
                if index < body.count, body[index].trimmingCharacters(in: .whitespaces).isEmpty,
                   index > 0, body[index - 1].trimmingCharacters(in: .whitespaces).isEmpty { body.remove(at: index) }
            }
            return body.joined(separator: "\n")
        }
        guard let status else { return text }
        let title = body[..<firstSection].firstIndex { heading($0)?.level == 1 }
        let at = title.map { $0 + 1 } ?? 0
        body.insert(contentsOf: (title == nil ? [] : [""]) + ["Status: " + status.title], at: at)
        if at + (title == nil ? 1 : 2) < body.count, !body[at + (title == nil ? 1 : 2)].trimmingCharacters(in: .whitespaces).isEmpty {
            body.insert("", at: at + (title == nil ? 1 : 2))
        }
        return body.joined(separator: "\n")
    }

    /// `<folder>/project.md`.
    static func path(folder: String) -> String { folder + "/" + fileName }

    /// A new project's file: its title only.
    static func initial(name: String) -> String { "# \(name)\n" }

    /// `[title](destination)`: escaped brackets in the title, `<…>` destinations may hold `)` and spaces.
    private static let link = try! NSRegularExpression(pattern: #"\[((?:\\.|[^\]\\\n])*)\]\((<[^>\n]+>|[^)\n]+)\)"#)
    private static let listItem = try! NSRegularExpression(pattern: #"^\s{0,3}[-*+]\s+"#)

    private static func lines(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    }

    /// A heading's level and text, nil for other lines.
    private static func heading(_ line: String) -> (level: Int, text: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("#") else { return nil }
        let level = trimmed.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(level) else { return nil }
        let rest = trimmed.dropFirst(level)
        guard rest.isEmpty || rest.first == " " else { return nil }
        return (level, rest.trimmingCharacters(in: .whitespaces))
    }

    /// The first link of a list-item line: its label (unescaped), destination (as written, without
    /// `<>`) and the destination's range in the line.
    private static func item(_ line: String) -> (title: String, destination: String, range: NSRange)? {
        let ns = line as NSString
        let whole = NSRange(location: 0, length: ns.length)
        guard listItem.firstMatch(in: line, range: whole) != nil, let match = link.firstMatch(in: line, range: whole) else { return nil }
        let title = ns.substring(with: match.range(at: 1)).replacingOccurrences(of: "\\[", with: "[")
            .replacingOccurrences(of: "\\]", with: "]").trimmingCharacters(in: .whitespaces)
        var destination = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
        if destination.hasPrefix("<"), destination.hasSuffix(">") { destination = String(destination.dropFirst().dropLast()) }
        return (title, destination, match.range(at: 2))
    }

    /// What a destination written in `path` points at: an http(s) address as is, else the library
    /// path it resolves to (relative to the file; percent escapes read); nil when it leaves the library.
    static func target(of destination: String, from path: String) -> String? {
        if let url = ProjectLinks.webURL(destination) { return url }
        guard !destination.contains("://"), !destination.lowercased().hasPrefix("mailto:") else { return nil }
        return DraftEngine.resolve(destination.removingPercentEncoding ?? destination, from: path).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// How `target` is written in the file at `path`: the address, or the relative path.
    static func destination(for target: String, from path: String) -> String {
        ProjectLinks.webURL(target) ?? GranolaSync.relativeLink(from: path, to: target)
    }

    /// A description line under an entry: indented (two spaces or a tab), not a list item.
    private static func isDetail(_ line: String) -> Bool {
        guard line.hasPrefix("  ") || line.hasPrefix("\t") else { return false }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return !trimmed.isEmpty && listItem.firstMatch(in: trimmed, range: NSRange(location: 0, length: (trimmed as NSString).length)) == nil
    }

    /// An indented `Tags: A, B` metadata line (including an empty `Tags:` override).
    private static func tags(_ line: String) -> [String]? {
        guard line.hasPrefix("  ") || line.hasPrefix("\t") else { return nil }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("tags:") else { return nil }
        return ProjectTags.normalized(String(trimmed.dropFirst("tags:".count)).components(separatedBy: ","))
    }

    static func parse(_ text: String, path: String) -> Parsed {
        var name: String?
        var description: [String] = []
        var preamble = true
        var section: Section?
        var entries: [Entry] = []
        var found: ProjectStatus?
        var myDocPath: String?
        let folder = (path as NSString).deletingLastPathComponent
        let all = lines(text)
        for (index, line) in all.enumerated() {
            if let heading = heading(line) {
                if heading.level == 1 && name == nil && preamble && entries.isEmpty {
                    name = heading.text
                    continue
                }
                preamble = false
                if heading.level <= 2 { section = heading.level == 2 ? Section(heading: heading.text) : nil }
                continue
            }
            if preamble {
                if ProjectGranolaFolder.isSetting(line) { continue }
                if found == nil, let value = status(line) { found = value; continue }
                if myDocPath == nil, let destination = myDocDestination(line) {
                    myDocPath = target(of: destination, from: path)
                    continue
                }
                if name != nil || !line.trimmingCharacters(in: .whitespaces).isEmpty { description.append(line) }
                continue
            }
            guard let section, let item = item(line), let target = target(of: item.destination, from: path) else { continue }
            let type = EntryType.of(target: target, project: folder)
            // Listed by type, an address is a link wherever it is; a kind section keeps what it lists.
            let listed: Section = section.kind != nil ? section : type == .link ? .links : (section == .links ? .notes : section)
            guard !entries.contains(where: { $0.target == target }) else { continue }
            var detail: [String] = []
            var tagOverride: [String]?
            var next = index + 1
            while next < all.count, isDetail(all[next]) {
                if let tags = tags(all[next]) { tagOverride = tags }
                else { detail.append(all[next].trimmingCharacters(in: .whitespaces)) }
                next += 1
            }
            entries.append(Entry(section: listed, title: item.title, target: target, line: index, type: type,
                                 detail: detail.joined(separator: " "), tagsOverride: tagOverride))
        }
        let about = description.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return Parsed(name: name?.isEmpty == true ? nil : name, description: about, entries: entries,
                      status: found, myDocPath: myDocPath, granolaFolder: ProjectGranolaFolder.read(from: text))
    }

    /// The lines an entry takes: its own and its description lines.
    private static func span(of entry: Entry, in body: [String]) -> Range<Int> {
        var end = entry.line + 1
        while end < body.count, isDetail(body[end]) { end += 1 }
        return entry.line..<end
    }

    /// `text` with `- [title](destination)` at the end of `section` (made, in the canonical order,
    /// when missing); unchanged when `target` is already listed.
    static func adding(title: String, target: String, section: Section, to text: String, path: String) -> String {
        guard !parse(text, path: path).entries.contains(where: { $0.target == target }) else { return text }
        let entry = ProjectLinks.line(title: title.isEmpty ? "Untitled" : title, destination: destination(for: target, from: path))
        return inserting([entry], into: section, of: lines(text))
    }

    /// Replaces one listed note with generated notes at exactly its position. Its hand-written
    /// detail and Tags override follow every replacement; the old target is gone.
    static func replacing(target: String, with replacements: [(title: String, target: String)],
                          in text: String, path: String) -> String {
        var body = lines(text)
        guard let entry = parse(text, path: path).entries.first(where: { $0.target == target }) else { return text }
        let old = span(of: entry, in: body)
        let detail = Array(body[old].dropFirst())
        var newLines: [String] = []
        for replacement in replacements {
            newLines.append(ProjectLinks.line(title: replacement.title.isEmpty ? "Untitled" : replacement.title,
                                              destination: destination(for: replacement.target, from: path)))
            newLines.append(contentsOf: detail)
        }
        body.replaceSubrange(old, with: newLines)
        return body.joined(separator: "\n")
    }

    /// `lines` (an entry and its description) at the end of `section` in `input` (the section
    /// made, in the canonical order and before `## People`, when missing).
    private static func inserting(_ lines: [String], into section: Section, of input: [String]) -> String {
        var body = input
        while body.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { body.removeLast() }
        let headings = body.enumerated().compactMap { index, line -> (index: Int, section: Section?, people: Bool)? in
            guard let heading = heading(line), heading.level <= 2 else { return nil }
            return (index, heading.level == 2 ? Section(heading: heading.text) : nil,
                    heading.level == 2 && heading.text.caseInsensitiveCompare(peopleHeading) == .orderedSame)
        }
        if let start = headings.first(where: { $0.section == section })?.index {
            var end = headings.first(where: { $0.index > start })?.index ?? body.count
            while end > start + 1, body[end - 1].trimmingCharacters(in: .whitespaces).isEmpty { end -= 1 }
            body.insert(contentsOf: lines, at: end)
        } else {
            let order = Section.allCases
            let later = headings.first { heading in
                if heading.people { return true }
                guard let other = heading.section else { return false }
                return order.firstIndex(of: other)! > order.firstIndex(of: section)!
            }
            if let later {
                body.insert(contentsOf: ["## " + section.rawValue] + lines + [""], at: later.index)
            } else {
                if !body.isEmpty { body.append("") }
                body += ["## " + section.rawValue] + lines
            }
        }
        return body.joined(separator: "\n") + "\n"
    }

    /// `text` with the entry for `target` listed under `kind`'s section (the writer's choice), or
    /// back under its section by type when `kind` is nil; its description goes with it.
    static func settingKind(_ kind: ProjectKind?, target: String, in text: String, path: String) -> String {
        guard let entry = parse(text, path: path).entries.first(where: { $0.target == target }) else { return text }
        let section = kind.map(Section.init(kind:)) ?? Section(type: entry.type)
        guard section != entry.section else { return text }
        var body = lines(text)
        let range = span(of: entry, in: body)
        let moved = Array(body[range])
        body.removeSubrange(range)
        let without = tidied(body)
        return inserting(moved, into: section, of: lines(without))
    }

    /// `text` with `detail` as the description line under the entry for `target` (replacing any;
    /// empty removes it).
    static func describing(target: String, detail: String, in text: String, path: String) -> String {
        guard let entry = parse(text, path: path).entries.first(where: { $0.target == target }) else { return text }
        var body = lines(text)
        let range = span(of: entry, in: body)
        let flat = detail.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        let metadata = range.dropFirst().compactMap { index in tags(body[index]).map { _ in body[index] } }
        body.replaceSubrange(range.dropFirst(), with: metadata + (flat.isEmpty ? [] : ["  " + flat]))
        return body.joined(separator: "\n")
    }

    /// `text` with the writer-confirmed tags for one entry. Nil returns to automatic by removing
    /// only its `Tags:` line; an empty array writes `Tags:` so removing all automatic tags sticks.
    static func settingTags(_ value: [String]?, target: String, in text: String, path: String) -> String {
        guard let entry = parse(text, path: path).entries.first(where: { $0.target == target }) else { return text }
        let clean = value.map { Array(ProjectTags.normalized($0).prefix(ProjectTags.maxPerItem)) }
        var body = lines(text)
        let range = span(of: entry, in: body)
        let existing = range.dropFirst().first { tags(body[$0]) != nil }
        if let existing {
            if let clean { body[existing] = "  Tags:" + (clean.isEmpty ? "" : " " + clean.joined(separator: ", ")) }
            else { body.remove(at: existing) }
        } else if let clean {
            body.insert("  Tags:" + (clean.isEmpty ? "" : " " + clean.joined(separator: ", ")), at: entry.line + 1)
        } else { return text }
        return body.joined(separator: "\n")
    }

    /// Renames a writer-confirmed tag on every item, touching no descriptions or other prose.
    static func renamingTag(_ old: String, to new: String, in text: String, path: String) -> String {
        guard let old = ProjectTags.normalized(old), let new = ProjectTags.normalized(new),
              old.caseInsensitiveCompare(new) != .orderedSame else { return text }
        var result = text
        for entry in parse(text, path: path).entries where entry.tagsOverride?.contains(where: {
            $0.caseInsensitiveCompare(old) == .orderedSame
        }) == true {
            let next = entry.tagsOverride?.map { $0.caseInsensitiveCompare(old) == .orderedSame ? new : $0 }
            result = settingTags(next, target: entry.target, in: result, path: path)
        }
        return result
    }

    /// `text` without the entries pointing at `target` (a section left empty goes too).
    static func removing(target: String, from text: String, path: String) -> String {
        dropping(parse(text, path: path).entries.filter { $0.target == target }, from: text)
    }

    /// `text` without `entries` (their description lines too).
    private static func dropping(_ entries: [Entry], from text: String) -> String {
        guard !entries.isEmpty else { return text }
        let body = lines(text)
        let doomed = Set(entries.flatMap { span(of: $0, in: body) })
        return tidied(body.enumerated().filter { !doomed.contains($0.offset) }.map(\.element))
    }

    /// `text` with every entry whose target is `from` (or, with `descendants`, inside the folder
    /// `from`) pointing at the same item under `to`; the labels stay. Unchanged when none does.
    static func remapping(from: String, to: String, descendants: Bool, in text: String, path: String) -> String {
        let parsed = parse(text, path: path)
        var source = text
        if let selected = parsed.myDocPath {
            if selected == from { source = settingMyDoc(to, in: source, path: path) }
            else if descendants && selected.hasPrefix(from + "/") {
                source = settingMyDoc(to + selected.dropFirst(from.count), in: source, path: path)
            }
        }
        if var connection = parsed.granolaFolder {
            let moved = Set(connection.removedPaths.map { target in
                if target == from { return to }
                if (descendants && target.hasPrefix(from + "/")) || target.hasPrefix(from + "#") {
                    return to + target.dropFirst(from.count)
                }
                return target
            })
            if moved != connection.removedPaths {
                connection.removedPaths = moved
                source = (try? ProjectGranolaFolder.setting(connection, in: source)) ?? source
            }
        }
        var body = lines(source)
        var changed = source != text
        for entry in parse(source, path: path).entries where entry.type != .link {
            let moved: String
            if entry.target == from { moved = to }
            else if (descendants && entry.target.hasPrefix(from + "/")) || entry.target.hasPrefix(from + "#") { moved = to + entry.target.dropFirst(from.count) }
            else { continue }
            guard let item = item(body[entry.line]) else { continue }
            body[entry.line] = (body[entry.line] as NSString).replacingCharacters(in: item.range, with: destination(for: moved, from: path))
            changed = true
        }
        return changed ? body.joined(separator: "\n") : text
    }

    /// `text` without the entries in the Trash (Empty Trash deleted them).
    static func droppingTrashed(in text: String, path: String) -> String {
        dropping(parse(text, path: path).entries.filter { $0.target.hasPrefix(GroupID.trash + "/") }, from: text)
    }

    /// `text` with an entry's label set to `title` (a link's page title once it loads).
    static func relabelling(target: String, title: String, in text: String, path: String) -> String {
        guard let entry = parse(text, path: path).entries.first(where: { $0.target == target }) else { return text }
        var body = lines(text)
        body[entry.line] = ProjectLinks.line(title: title, destination: destination(for: target, from: path))
        return body.joined(separator: "\n")
    }

    /// `text` with its title set to `name` (added on top when it has none).
    static func renamed(_ name: String, in text: String) -> String {
        var body = lines(text)
        if let index = body.firstIndex(where: { heading($0)?.level == 1 }) {
            body[index] = "# " + name
            return body.joined(separator: "\n")
        }
        return "# \(name)\n\n" + text
    }

    private static func blank(_ line: String) -> Bool { line.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Known sections left without an entry go; runs of blank lines become one; one newline at the end.
    private static func tidied(_ input: [String]) -> String {
        var body = input
        var index = 0
        while index < body.count {
            if let found = heading(body[index]), found.level == 2, Section(heading: found.text) != nil {
                var next = index + 1
                while next < body.count, blank(body[next]) { next += 1 }
                if next == body.count || heading(body[next]).map({ $0.level <= 2 }) == true {
                    body.removeSubrange(index..<next)
                    continue
                }
            }
            index += 1
        }
        var out: [String] = []
        for line in body {
            if blank(line), out.last.map(blank) ?? true { continue }
            out.append(line)
        }
        while out.last.map(blank) == true { out.removeLast() }
        return out.joined(separator: "\n") + "\n"
    }
}

/// Where a project stands, `Status: …` under its title in `project.md`.
enum ProjectStatus: String, CaseIterable, Sendable {
    case idea, active, onHold, done

    var title: String {
        switch self {
        case .idea: "idea"
        case .active: "active"
        case .onHold: "on hold"
        case .done: "done"
        }
    }

    /// What the chip and the Status menu say ("Idea", "Active", "On Hold", "Done"); the file keeps
    /// `title`, the lowercase word it parses.
    var displayTitle: String {
        switch self {
        case .idea: "Idea"
        case .active: "Active"
        case .onHold: "On Hold"
        case .done: "Done"
        }
    }

    /// “on hold”, “On-Hold”, “onhold”…; nil for anything else.
    init?(text: String) {
        let key = text.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
        guard let match = Self.allCases.first(where: { $0.title == key || $0.title.replacingOccurrences(of: " ", with: "") == key }) else { return nil }
        self = match
    }

    /// On hold and done sit at the bottom of the sidebar, dimmed.
    var isResting: Bool { self == .onHold || self == .done }

    /// Projects in the sidebar: idea, active and unset first, then on hold, then done. Within each,
    /// the most recently edited first (2026-11-18, Eddie: “Projects in the sidebar should be sorted
    /// by date last edited”; `edited` is `Project.lastEdited`, asked once per project); a project
    /// with no known date after those with one; equal or unknown dates keep the given order (the
    /// scan's: by name).
    static func sorted(_ projects: [Project], edited: (Project) -> Date? = { _ in nil }) -> [Project] {
        func rank(_ project: Project) -> Int { project.status == .done ? 2 : project.status == .onHold ? 1 : 0 }
        let keys = projects.map { (rank: rank($0), edited: edited($0) ?? .distantPast) }
        return projects.indices.sorted { a, b in
            if keys[a].rank != keys[b].rank { return keys[a].rank < keys[b].rank }
            if keys[a].edited != keys[b].edited { return keys[a].edited > keys[b].edited }
            return a < b
        }.map { projects[$0] }
    }
}

/// A project as the scan reads it: its folder (`Projects/<name>`), `project.md` parsed, the
/// files beside it and the notes Claude Code saved in its `Claude Code/` folder.
struct Project: Identifiable, Equatable, Hashable, Sendable {
    /// One file beside `project.md` (a PDF, an image, any file): its library path, size and date.
    struct File: Equatable, Hashable, Sendable {
        var path: String
        var size: Int
        var modified: Date?
        var contentAvailable = true
        /// Its creation date (a project's first Date Added, `ProjectItems.seeds`).
        var created: Date?
        var name: String { (path as NSString).lastPathComponent }
    }

    /// `Projects/<name>`.
    var folder: String
    var text: String
    var files: [File]
    /// The Markdown files directly inside `Claude Code/` (`ClaudeCodeNotes`), listed without a line in `project.md`.
    var claudeNotes: [File]
    /// `project.md`'s modification date.
    var modified: Date?
    /// When `AI Doc.md` (Claude's; never listed or read as material) was last written; nil without one.
    var synthesisModified: Date?
    private(set) var parsed: ProjectFile.Parsed
    /// `## People`: who matters and why.
    private(set) var people: [ProjectPerson]

    init(folder: String, text: String, files: [File] = [], claudeNotes: [File] = [], modified: Date? = nil, synthesisModified: Date? = nil) {
        self.folder = folder
        self.text = text
        self.files = files
        self.claudeNotes = claudeNotes
        self.modified = modified
        self.synthesisModified = synthesisModified
        parsed = ProjectFile.parse(text, path: ProjectFile.path(folder: folder))
        people = ProjectFile.people(in: text)
    }

    var id: String { folder }
    /// `Projects/<name>/project.md`.
    var filePath: String { ProjectFile.path(folder: folder) }
    /// `Projects/<name>/AI Doc.md`.
    var synthesisPath: String { folder + "/" + ProjectClaudeFile.synthesisFileName }
    var chosenMyDocPath: String? { parsed.myDocPath }
    var generatedMyDocPath: String { ProjectMasterDocs.generatedPath(folder) }
    var hasSynthesis: Bool { synthesisModified != nil }
    /// The title, else the folder's name.
    var name: String { parsed.name ?? (folder as NSString).lastPathComponent }
    var description: String { parsed.description }
    var entries: [ProjectFile.Entry] { parsed.entries }
    /// Master docs are anchored above the collection even if an older project file listed one.
    var itemEntries: [ProjectFile.Entry] {
        entries.filter { $0.target != synthesisPath && !(chosenMyDocPath == nil && $0.target == generatedMyDocPath) }
    }
    var status: ProjectStatus? { parsed.status }
    var granolaFolder: ProjectGranolaFolder? { parsed.granolaFolder }

    /// The name its rows show among `projects`: its title, or its folder's name when another
    /// project has the same title and this folder is not named so (an iCloud copy of the folder).
    static func displayName(folder: String, among projects: [Project]) -> String {
        let folderName = (folder as NSString).lastPathComponent
        guard let project = projects.first(where: { $0.folder == folder }) else { return folderName }
        guard folderName != project.name, projects.contains(where: { $0.folder != folder && $0.name == project.name }) else { return project.name }
        return folderName
    }

    /// Notes and meetings it lists (library paths), in order.
    var memberPaths: [String] { itemEntries.filter { $0.type == .note || $0.type == .meeting }.map(\.target) }

    /// Claude Code's notes: the ones listed in `project.md`, then the rest of `Claude Code/`, once each.
    var claudeNotePaths: [String] {
        var seen = Set<String>()
        return (itemEntries.filter { $0.type == .claudeCode }.map(\.target) + claudeNotes.map(\.path)).filter { seen.insert($0).inserted }
    }

    func contains(_ path: String) -> Bool { entries.contains { $0.type != .link && $0.target == path } }

    /// When the writer last edited the project: the newest date among `project.md`, the files
    /// beside it, its `Claude Code/` notes, the notes and meetings it lists (`listed`: their dates,
    /// from the scan) and My Doc (`myDoc`), unless My Doc is still the title line EC Pad writes the
    /// first time the project opens (`ProjectMasterDocs.initialMyDoc`), so opening a project never
    /// counts. EC Pad's own files (AI Doc, `CLAUDE.md`, `Highlights.md`, `.history/`) are never in
    /// `files`, so they never count. nil when no date is known. Pure; `ProjectStatusTests`.
    func lastEdited(listed: [Date], myDoc: SheetMeta?) -> Date? {
        var newest = modified
        func take(_ date: Date?) { if let date { newest = max(newest ?? date, date) } }
        for date in listed { take(date) }
        for file in files { take(file.modified) }
        for note in claudeNotes { take(note.modified) }
        if let myDoc, !ProjectMasterDocs.isInitialMyDoc(myDoc.content, name: name) { take(myDoc.mtime) }
        return newest
    }

    /// A copy with `text` as its file.
    func with(text: String) -> Project {
        Project(folder: folder, text: text, files: files, claudeNotes: claudeNotes, modified: Date(), synthesisModified: synthesisModified)
    }

    /// “12 items (5 notes, 3 meetings, 2 links, 2 files)”: what it lists plus the files beside it
    /// and Claude Code's notes.
    var countLine: String {
        let listedFiles = Set(itemEntries.filter { $0.type == .file }.map(\.target))
        let extraFiles = files.filter { !listedFiles.contains($0.path) }.count
        let counts: [(Int, String)] = [
            (itemEntries.filter { $0.type == .note }.count, "note"), (itemEntries.filter { $0.type == .meeting }.count, "meeting"),
            (claudeNotePaths.count, "Claude Code note"),
            (itemEntries.filter { $0.type == .link }.count, "link"), (listedFiles.count + extraFiles, "file"),
        ]
        let total = counts.reduce(0) { $0 + $1.0 }
        let parts = counts.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }
        return "\(total) \(total == 1 ? "item" : "items")" + (parts.isEmpty ? "" : " (" + parts.joined(separator: ", ") + ")")
    }

    /// The generated part of its `CLAUDE.md`.
    var claudeFile: String {
        ProjectClaudeFile.generated(name: name, description: description, synthesis: synthesisModified, counts: countLine)
    }

    func hash(into hasher: inout Hasher) { hasher.combine(folder); hasher.combine(text) }
}

/// The project folder's `CLAUDE.md` (pure, tested), so the folder works as a Claude Code or Claude
/// project: EC Pad keeps a short generated part between `startMarker` and `endMarker` (what the
/// project is, where its material is listed, which files belong to it); whatever the writer adds
/// outside the markers is kept as it is.
enum ProjectClaudeFile {
    static let fileName = "CLAUDE.md"
    /// Claude's living synthesis of the project (`ProjectSynthesisController`): never listed,
    /// never read as the owner's material.
    static let synthesisFileName = ProjectMasterDocs.aiFileName
    static let startMarker = "<!-- ec-pad:start -->"
    static let endMarker = "<!-- ec-pad:end -->"

    /// EC Pad's own files in a project folder, hidden from its lists.
    static func isReserved(_ name: String) -> Bool {
        [ProjectFile.fileName, fileName, synthesisFileName, ProjectMasterDocs.legacyAIFileName, ProjectHighlightsPage.fileName]
            .contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// The generated part, markers included: what the folder is, where its material is listed,
    /// the item counts and the synthesis's date.
    static func generated(name: String, description: String, synthesis: Date? = nil, counts: String? = nil) -> String {
        var lines = [startMarker, "# \(name)", ""]
        if !description.isEmpty { lines += [description, ""] }
        lines += [
            "This folder is the EC Pad project “\(name)”, kept in a library of Markdown notes.",
            "",
            "- `\(ProjectFile.fileName)` lists the project's material: notes, meetings, links and files, each a Markdown link relative to this folder. The notes live elsewhere in the library (two folders up); read them through those links.",
            "- `\(ProjectMasterDocs.myFileName)` is the writer's position — edit only when asked.",
            "- `\(synthesisFileName)` is generated by EC Pad.",
            "- Files beside `\(ProjectFile.fileName)` (PDFs, images, documents) are part of the project.",
            "- Save research and findings as separate Markdown notes in `\(ClaudeCodeNotes.folderName)/`: one topic per file, a `# Title` first line; charts as PNGs in `\(ClaudeCodeNotes.folderName)/charts/`, shown in a note as `![Title](charts/name.png)`. EC Pad lists them in the project automatically; do not edit `\(ProjectFile.fileName)` for this. The writer may edit these notes and apply handwritten markup in EC Pad: read a note again just before changing it and keep their edits.",
        ]
        if let counts { lines.append("- Items: \(counts).") }
        if let day = ProjectSynthesisEngine.day(synthesis) {
            lines.append("- `\(synthesisFileName)` is Claude's AI Doc for everything here, updated \(day); earlier versions are in `\(ProjectSynthesisHistory.folder)/`.")
        } else {
            lines.append("- `\(synthesisFileName)`, when present, is Claude's latest AI Doc for the project.")
        }
        lines.append(endMarker)
        return lines.joined(separator: "\n")
    }

    /// `existing` (nil: a new file) with its generated part replaced by `generated` (put on top when
    /// it has none); everything outside the markers stays.
    static func merged(_ existing: String?, generated: String) -> String {
        guard let existing, !existing.isEmpty else { return generated + "\n" }
        if let start = existing.range(of: startMarker), let end = existing.range(of: endMarker, range: start.upperBound..<existing.endIndex) {
            return String(existing[..<start.lowerBound]) + generated + String(existing[end.upperBound...])
        }
        return generated + "\n\n" + existing
    }
}
