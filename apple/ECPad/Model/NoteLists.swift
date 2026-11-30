import Foundation

/// iCloud Drive's conflict copies (`name 2.md`) and EC Pad's own files (pure, tested).
enum LibraryFiles {
    private static let copy = try! NSRegularExpression(pattern: #"^(.+) ([0-9]+)(\.[^./ ]+)?$"#)

    /// `project 2.md` → `project.md`, `IM 2026 Thinking 2` → `IM 2026 Thinking`; nil for any other name.
    static func conflictOriginal(of name: String) -> String? {
        let ns = name as NSString
        guard let match = copy.firstMatch(in: name, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let ext = match.range(at: 3).location == NSNotFound ? "" : ns.substring(with: match.range(at: 3))
        return ns.substring(with: match.range(at: 1)) + ext
    }

    /// EC Pad's own file in a project folder (`project.md`, `CLAUDE.md`, `AI Doc.md`) or an iCloud copy of one.
    static func isOwnFile(_ name: String) -> Bool {
        ProjectClaudeFile.isReserved(name) || conflictOriginal(of: name).map(ProjectClaudeFile.isReserved) == true
    }

    /// An EC Pad artifact below any `Projects/<name>/` in the library, even when `Projects/`
    /// is below the opened root. Generated files sit directly in the project folder; every file
    /// below its `.history/` is generated history. Ordinary Markdown elsewhere keeps being a note.
    static func isOwnProjectPath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        for index in parts.indices where parts[index] == Substring(ProjectFile.folder) {
            let project = parts.index(after: index)
            guard project < parts.endIndex else { continue }
            let artifact = parts.index(after: project)
            guard artifact < parts.endIndex else { continue }
            if parts[artifact] == Substring(ProjectSynthesisHistory.folder) { return true }
            if parts.index(after: artifact) == parts.endIndex, isOwnFile(String(parts[artifact])) { return true }
        }
        return false
    }

    /// The note at `path` is an iCloud copy of another note in its folder (`therapy-notes 2.md` beside `therapy-notes.md`).
    static func isConflictCopy(_ path: String, existing: Set<String>) -> Bool {
        let name = (path as NSString).lastPathComponent
        guard let original = conflictOriginal(of: name) else { return false }
        let folder = (path as NSString).deletingLastPathComponent
        return existing.contains(folder.isEmpty ? original : folder + "/" + original)
    }
}

/// A note with nothing to show (pure, tested; 2026-11-20): Home and the sidebar's Recent leave it
/// out, since a card for it says only its file's name (“untitled-3”, or a project's name for an
/// untouched My Doc). Every other list still shows it.
enum BlankNotes {
    /// Its text is here and has no visible character, or it is a project's My Doc
    /// (`Projects/<name>/My Doc.md`) still holding only its one `# …` heading line
    /// (`ProjectMasterDocs.initialMyDoc`, written when the project is first opened). A note still
    /// downloading is never blank, and any other note that is only a heading is a title someone wrote.
    /// `content` is the note's whole text: this stops at its first visible character (and, for a
    /// My Doc, at the first one after the heading), so it never walks a long note.
    static func isBlank(_ sheet: SheetMeta) -> Bool {
        guard sheet.contentAvailable else { return false }
        let text = sheet.content
        guard let first = text.firstIndex(where: { !$0.isWhitespace }) else { return true }
        guard text[first] == "#", isGeneratedMyDoc(sheet.path) else { return false }
        let heading = text[first...].prefix(while: { !$0.isNewline })
        // `# Name` (a level-1 heading), not `## …` or `#tag`.
        guard heading.dropFirst().first.map(\.isWhitespace) ?? true else { return false }
        return !text[heading.endIndex...].contains(where: { !$0.isWhitespace })
    }

    /// `Projects/<name>/My Doc.md`, also with `Projects/` below the opened root.
    static func isGeneratedMyDoc(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        return parts.count >= 3 && parts[parts.count - 1] == Substring(ProjectMasterDocs.myFileName)
            && parts[parts.count - 3] == Substring(ProjectFile.folder)
    }
}

/// Home's one flat feed: the latest notes across the library, never EC Pad's own project files,
/// notes recorded as Claude-written, or blank notes (`BlankNotes`). Sorting here keeps Home
/// independent of the current scope.
enum PhoneHomeRecents {
    /// Home's Recent: at most 20 cards from the last 30 days, then “See All Notes”.
    static let limit = 20
    static let window: TimeInterval = 30 * 24 * 60 * 60

    static func make(_ sheets: [SheetMeta], claudeWritten: Set<String>, limit: Int = limit, now: Date = Date(),
                     calendar: Calendar = .current) -> [SheetMeta] {
        var seen = Set<String>()
        let cutoff = now.addingTimeInterval(-window)
        return sheets
            .filter { $0.mtime >= cutoff && !claudeWritten.contains($0.path) && !LibraryFiles.isOwnFile(($0.path as NSString).lastPathComponent) }
            // Highlights live on the Highlights page and in their folder, not among his notes (2026-11-13).
            .filter { !HighlightNotes.isInFolder($0.path) }
            // A note with nothing in it is not a card (2026-11-20); before the cap, so it takes no slot.
            .filter { !BlankNotes.isBlank($0) }
            // Recently imported/edited notes remain eligible, but order matches their card dates.
            .map { (sheet: $0, date: NoteDates.date(for: $0, calendar: calendar)) }
            .sorted { left, right in
                if left.date != right.date { return left.date > right.date }
                return left.sheet.path.localizedStandardCompare(right.sheet.path) == .orderedAscending
            }
            .map(\.sheet)
            .filter { seen.insert($0.path).inserted }
            .prefix(max(0, limit))
            .map { $0 }
    }
}

/// The two note sections that make the Projects space useful even with only one project.
/// Pins keep their writer-defined order. Recent notes are writer-authored, unpinned edits from
/// the trailing seven days, newest first and capped so projects remain the primary content.
/// The Highlights folder's notes and blank notes (`BlankNotes`) are never recent (a pinned one stays pinned).
struct SidebarProjectNotes: Equatable {
    static let recentLimit = 8
    static let recentInterval: TimeInterval = 7 * 24 * 60 * 60

    var pinned: [SheetMeta]
    var recent: [SheetMeta]

    static func make(sheets: [SheetMeta], pinnedPaths: [String], claudeWritten: Set<String>,
                     now: Date = Date()) -> SidebarProjectNotes {
        let byPath = Dictionary(sheets.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        let pinned = pinnedPaths.compactMap { byPath[$0] }.filter { seen.insert($0.path).inserted }
        let cutoff = now.addingTimeInterval(-recentInterval)
        let recent = sheets
            .filter { $0.mtime >= cutoff && !seen.contains($0.path) && !claudeWritten.contains($0.path) && !HighlightNotes.isInFolder($0.path) }
            .filter { !BlankNotes.isBlank($0) }
            .sorted {
                if $0.mtime != $1.mtime { return $0.mtime > $1.mtime }
                return $0.path.localizedStandardCompare($1.path) == .orderedAscending
            }
            .prefix(recentLimit)
        return SidebarProjectNotes(pinned: pinned, recent: Array(recent))
    }
}

/// A list column's notes (pure, tested), like Apple Notes: Pinned on top, then the date sections
/// (Today, Yesterday, …) without the pinned notes, then the notes Claude wrote in one collapsed
/// section at the bottom (“Written by Claude”). Every note is listed once.
struct NoteList: Equatable {
    var pinned: [SheetMeta] = []
    var sections: [Recents.Section] = []
    /// Claude's notes (the ledger), newest first; empty where they are not set apart.
    var claude: [SheetMeta] = []
    /// iCloud copies of another note in the same folder (their rows say so).
    var copies: Set<String> = []

    /// `pinned` in pin order (only those in `scoped`), the rest of `scoped` by date; Claude's notes
    /// apart when `separatesClaude` (a pinned one stays under Pinned).
    static func make(_ scoped: [SheetMeta], pinned pinOrder: [String], claudeWritten: Set<String>, separatesClaude: Bool,
                     now: Date = Date(), calendar: Calendar = .current) -> NoteList {
        let byPath = Dictionary(scoped.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        let pinned = pinOrder.compactMap { byPath[$0] }.filter { seen.insert($0.path).inserted }
        var rest: [SheetMeta] = []
        var claude: [SheetMeta] = []
        for sheet in scoped where seen.insert(sheet.path).inserted {
            if separatesClaude && claudeWritten.contains(sheet.path) { claude.append(sheet) } else { rest.append(sheet) }
        }
        let paths = Set(byPath.keys)
        let copies = Set(scoped.map(\.path).filter { LibraryFiles.isConflictCopy($0, existing: paths) })
        return NoteList(pinned: pinned, sections: Recents.sections(rest, now: now, calendar: calendar),
                        claude: Recents.sections(claude, now: now, calendar: calendar).flatMap(\.sheets), copies: copies)
    }

    /// Every listed path, top to bottom (Claude's only while their section is open).
    func order(claudeOpen: Bool) -> [String] {
        pinned.map(\.path) + sections.flatMap(\.sheets).map(\.path) + (claudeOpen ? claude.map(\.path) : [])
    }

    static let claudeTitle = "Written by Claude"
}

/// What a note's row says (pure, tested): its title and, on the iPhone, a second line like Apple
/// Notes' (“Oct 15 · the first words of the body”).
enum NoteRowText {
    enum Context: Equatable {
        case allNotes, home, search, folder, project
    }

    static let emptyTitle = "New Note"
    static let emptyBody = "No additional text"
    /// A note with Apple Pencil handwriting and no words of its own (2026-11-13).
    static let handwritten = "Handwritten"

    /// The title; an empty note (named only by its file) is “New Note”.
    static func title(_ sheet: SheetMeta) -> String {
        // Stops at the first visible character: no copy of a long note per row.
        if sheet.contentAvailable && !sheet.content.contains(where: { !$0.isWhitespace }) { return emptyTitle }
        return sheet.title.isEmpty ? emptyTitle : sheet.title
    }

    /// A title without the trailing “[AI]” some of Claude's notes carry (display only; the file keeps its name).
    static func withoutAITag(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasSuffix("[ai]") else { return title }
        let stripped = String(trimmed.dropLast(4)).trimmingCharacters(in: .whitespaces)
        return stripped.isEmpty ? title : stripped
    }

    /// The first words of the body (the title line left out), one line.
    static func firstWords(_ sheet: SheetMeta) -> String {
        guard sheet.contentAvailable else { return "In iCloud" }
        return flat(sheet.excerpt)
    }

    /// “<date> · <first words>” (“No additional text” for none); `copy` adds “iCloud copy”.
    static func secondLine(_ sheet: SheetMeta, copy: Bool = false, now: Date = Date(), calendar: Calendar = .current) -> String {
        let words = firstWords(sheet)
        return ([NoteDates.short(NoteDates.date(for: sheet, calendar: calendar), now: now, calendar: calendar)] + (copy ? ["iCloud copy"] : [])
                + [words.isEmpty ? emptyBody : words]).joined(separator: " · ")
    }

    /// A card's folder chip, only where it says something: in lists that do not already name a
    /// folder (All Notes, Home, search), and never for a note with no folder (the root or the
    /// Inbox folder, `GroupID.isNoFolder`).
    static func folderLine(_ sheet: SheetMeta, context: Context) -> String? {
        guard context == .allNotes || context == .home || context == .search else { return nil }
        let folder = sheet.group.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !GroupID.isNoFolder(folder) else { return nil }
        guard let name = folder.split(separator: "/").last.map(String.init),
              name.caseInsensitiveCompare(title(sheet).trimmingCharacters(in: .whitespacesAndNewlines)) != .orderedSame else { return nil }
        return name
    }

    /// A search snippet, one line, without the note's own title in front: the card's title already
    /// says it (“Sleep log Insomnia notes: …” under “Sleep log” reads “Insomnia notes: …”).
    static func snippet(_ text: String, title: String) -> String {
        let words = flat(text)
        let name = flat(title)
        guard !name.isEmpty, let range = words.range(of: name, options: [.anchored, .caseInsensitive]) else { return words }
        let rest = words[range.upperBound...]
        guard rest.isEmpty || rest.first == " " else { return words }
        return rest.trimmingCharacters(in: .whitespaces)
    }

    static func flat(_ text: String) -> String {
        text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }
}
