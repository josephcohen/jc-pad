import Foundation

/// Group ids used by the UI. Mirrors `ALL_SHEETS` / `INBOX` / `TRASH` in `src/lib/types.ts`.
/// Every other id is a library-relative POSIX folder path.
enum GroupID {
    static let all = "*"
    /// The library root (the web app's `INBOX` id): notes here have no folder.
    static let inbox = ""
    static let trash = ".trash"
    /// No Inbox as a place (2026-11-13, Eddie: “why do we even have an inbox”): a note at the
    /// library root or in a top-level folder named Inbox (any case) simply has no folder. It is in
    /// All and on Home, never shown as a folder; Move to Folder › “No Folder” puts a note at the
    /// root. Nothing moves on disk.
    static let noFolderName = "No Folder"
    static let inboxFolderName = "Inbox"

    /// A note in `group` has no folder: the root, or the top-level Inbox folder.
    static func isNoFolder(_ group: String) -> Bool {
        group.isEmpty || group.caseInsensitiveCompare(inboxFolderName) == .orderedSame
    }

    /// A folder path as shown (“Research › 2026”; a folder inside Inbox without “Inbox › ”); nil
    /// for no folder.
    static func displayPath(_ group: String) -> String? {
        guard !isNoFolder(group) else { return nil }
        var parts = group.split(separator: "/").map(String.init)
        if parts.count > 1, parts[0].caseInsensitiveCompare(inboxFolderName) == .orderedSame { parts.removeFirst() }
        return parts.joined(separator: " › ")
    }

    /// Where a new sheet goes when `group` is selected (the root for All Sheets / Trash).
    static func creatable(_ group: String?) -> String {
        guard let group, group != all, group != trash else { return inbox }
        return group
    }

    static func displayName(_ group: String?) -> String {
        switch group {
        case nil, all?: "All Sheets"
        case trash?: "Trash"
        case let g?: isNoFolder(g) ? noFolderName : (g as NSString).lastPathComponent
        }
    }
}

struct GroupNode: Identifiable, Hashable, Sendable {
    var name: String
    /// "" is the library root (never shown: its notes have no folder).
    var path: String
    /// Sheets directly inside this group (same as the web app's count).
    var sheetCount: Int
    var groups: [GroupNode]

    var id: String { path }
    /// For `OutlineGroup`: nil means "leaf, no disclosure triangle".
    var children: [GroupNode]? { groups.isEmpty ? nil : groups }
    var total: Int { groups.reduce(sheetCount) { $0 + $1.total } }

    /// The tree with one note fewer in each folder of `folders` (one entry per note left out).
    func removing(_ folders: [String]) -> GroupNode {
        var node = self
        node.sheetCount -= folders.filter { $0 == path }.count
        let below = folders.filter { $0 != path }
        if !below.isEmpty {
            node.groups = groups.map { group in group.removing(below.filter { $0 == group.path || $0.hasPrefix(group.path + "/") }) }
        }
        return node
    }
}

struct SheetMeta: Identifiable, Hashable, Sendable {
    var path: String
    var title: String
    var excerpt: String
    var mtime: Date
    /// Folder the sheet lives in ("" = the root, no folder; ".trash/..." for trashed sheets).
    var group: String
    /// Kept for filtering and library-wide search.
    var content: String { didSet { hasAIDisclosure = ProjectTags.hasAIDisclosure(content) } }
    var contentAvailable = true
    /// The file's creation date (nil when unknown); a passage with no date of its own is dated by it.
    var created: Date?
    /// The text has an “AI summary of …” line (`ProjectTags.hasAIDisclosure`): a project lists the
    /// note as “AI recap”, not “Raw thoughts”. Worked out once per text, wherever the metadata is
    /// made (the scan, a save) or the text changes, never per project list (2026-11-14: every
    /// `projectItems` call split each listed note into lowercased lines). In memory only.
    private(set) var hasAIDisclosure: Bool

    init(path: String, title: String, excerpt: String, mtime: Date, group: String, content: String,
         contentAvailable: Bool = true, created: Date? = nil) {
        self.path = path
        self.title = title
        self.excerpt = excerpt
        self.mtime = mtime
        self.group = group
        self.content = content
        self.contentAvailable = contentAvailable
        self.created = created
        hasAIDisclosure = ProjectTags.hasAIDisclosure(content)
    }

    var id: String { path }
    var isTrashed: Bool { path.hasPrefix(GroupID.trash + "/") }
}

struct SearchHit: Identifiable, Hashable, Sendable {
    var sheet: SheetMeta
    var snippet: String
    var id: String { sheet.path }
}

struct LibrarySnapshot: Equatable, Sendable {
    var root: GroupNode
    /// Every sheet outside the Trash, newest first.
    var sheets: [SheetMeta]
    /// Every sheet inside `.trash/` (recursively), newest first.
    var trash: [SheetMeta]

    static let empty = LibrarySnapshot(root: GroupNode(name: "Inbox", path: "", sheetCount: 0, groups: []), sheets: [], trash: [])

    var unreadableCount = 0
    var pendingDownloads = 0
    /// Every project (`Projects/<name>/project.md`), by name; never among `sheets`.
    var projects: [Project] = []
    /// Text needed by project views, read during the background scan, never during rendering.
    var projectDocuments: [String: SheetMeta] = [:]
    /// EC Pad's container notes written again after the migration (`ProjectMigration.returnedContainers`):
    /// never among `sheets`; the Mac folds them into their project.
    var returnedContainers: [SheetMeta] = []
    /// PDFs kept in library folders (Save PDF to…), by path; never among `sheets` (not notes: not
    /// counted, searched or read by Library AI). A project's files are in `projects`.
    var folderPDFs: [Project.File] = []
    /// EPUB books in folders (2026-11-11), the same: listed after a folder's notes, never notes.
    var folderBooks: [Project.File] = []
    /// Pictures with no folder (the root's and the Inbox folder's, 2026-11-18), the same: All lists
    /// them among the notes. A note's pasted or dropped images are never among them.
    var noFolderPictures: [Project.File] = []
    /// A direct child that looks like the library the other device opened.
    var nestedLibraryCandidate: String? = nil

    var allCount: Int { sheets.count }

    func sheets(in group: String?, filter: String = "") -> [SheetMeta] {
        let base: [SheetMeta] = switch group {
        case nil, GroupID.all?: sheets
        case GroupID.trash?: trash
        case let g?: sheets.filter { $0.group == g }
        }
        let q = filter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter { $0.content.lowercased().contains(q) || $0.title.lowercased().contains(q) }
    }

    /// After the app's own save: swap in one sheet's fresh metadata (`old` is its
    /// path before the save; an untitled sheet may have been renamed in the same folder).
    /// Returns false when `old` isn't in the snapshot, so the caller rescans instead.
    @discardableResult
    mutating func upsert(_ meta: SheetMeta, replacing old: String) -> Bool {
        // A project's Highlights page (2026-11-12) is a project document, never a library note.
        if ProjectHighlightsPage.isPagePath(meta.path), old == meta.path {
            projectDocuments[meta.path] = meta
            return true
        }
        let inTrash = meta.isTrashed
        var list = inTrash ? trash : sheets
        guard let i = list.firstIndex(where: { $0.path == old }),
              list[i].group == meta.group else { return false }
        list.remove(at: i)
        list.removeAll { $0.path == meta.path }
        list.insert(meta, at: list.firstIndex { $0.mtime <= meta.mtime } ?? list.count)
        if inTrash { trash = list } else { sheets = list }
        return true
    }

    /// After the app's own save of a project's Claude Code note: its fresh metadata among the
    /// project's documents, never among `sheets`. False when the scan doesn't list it yet.
    @discardableResult
    mutating func upsertProjectDocument(_ meta: SheetMeta) -> Bool {
        guard projectDocuments[meta.path] != nil else { return false }
        projectDocuments[meta.path] = meta
        return true
    }

    func contains(_ path: String) -> Bool {
        sheets.contains { $0.path == path } || trash.contains { $0.path == path }
    }

    /// Library-wide search, same rules as `search()` in `src/lib/library.ts`: a note whose text
    /// (outside image lines) or title, lowercased, contains the query lowercased; newest first, at
    /// most `limit`. The snippet is the text around the first match. `shouldStop` ends the walk
    /// early (a search the next keystroke replaced, `AppModel.searchResultsInBackground`).
    ///
    /// 2026-11-14: an ASCII query (most) first asks a C byte search whether a note could hold it
    /// in any case (`ASCIIBytes`), so only those notes are lowercased and searched; the rest cost
    /// one pass over their bytes. Offsets are the text's own (`firstMatch`).
    func search(_ query: String, limit: Int = 50, shouldStop: () -> Bool = { false }) -> [SearchHit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        let queryLength = (q as NSString).length
        // Only ASCII letters lowercase to ASCII ones, but three characters stand in for ASCII
        // ones (as their lowercase or canonical form): the Kelvin sign for `k`, the Greek question
        // mark for `;`, the Greek varia for `` ` ``. A note with one of those is searched in full.
        let byteCheck = q.utf8.allSatisfy { $0 > 0 && $0 < 0x80 } && ASCIIBytes.foldsPlainly
        let standIns = [("k", "\u{212A}"), (";", "\u{037E}"), ("`", "\u{1FEF}")].filter { q.contains($0.0) }.map(\.1)
        var hits: [SearchHit] = []
        for m in sheets {
            if shouldStop() { break }
            let content = m.content as NSString
            let skips = byteCheck && !ASCIIBytes.mayContain(q, in: m.content) && !standIns.contains { ASCIIBytes.contains($0, in: m.content) }
            let found = skips ? nil : Self.firstMatch(of: q, in: m.content)
            if found == nil && !m.title.lowercased().contains(q) { continue }
            let at = found ?? 0
            let start = max(0, at - 60)
            let end = min(content.length, at + queryLength + 100)
            let slice = content.substring(with: NSRange(location: start, length: end - start))
            let body = MarkdownText.plain(slice).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            let snippet = (start > 0 ? "…" : "") + body + (end < content.length ? "…" : "")
            hits.append(SearchHit(sheet: m, snippet: snippet))
            if hits.count >= limit { break }
        }
        return hits
    }

    /// Where `query` (lowercased) first occurs in `text` lowercased, outside image paragraphs
    /// (`![](harbor-image-….png)` is syntax, not text), as a UTF-16 offset into `text`; nil when it
    /// does not. Lowercasing keeps every character's length but `İ`'s (`i` and a combining dot):
    /// in a note with one, offsets into the lowercased copy are moved back to the text's own
    /// (before 2026-11-14 they were used as they were, which misplaced the snippet and the
    /// image-line check after an `İ`).
    static func firstMatch(of query: String, in text: String) -> Int? {
        let lower = text.lowercased() as NSString
        let original = text as NSString
        let drifts = lower.length != original.length
        func place(_ at: Int) -> Int { drifts ? originalOffset(at, in: original) : at }
        var imageLines: [NSRange]?
        var found = lower.range(of: query)
        while found.location != NSNotFound {
            let lines = imageLines ?? (lower.range(of: "![").location == NSNotFound ? [] : NoteImages.lines(in: text).map(\.range))
            imageLines = lines
            let at = place(found.location)
            guard lines.contains(where: { NSLocationInRange(at, $0) }) else { return at }
            let next = NSMaxRange(found)
            found = lower.range(of: query, range: NSRange(location: next, length: lower.length - next))
        }
        return nil
    }

    /// The offset in `text` of the character at `lowered` in `text.lowercased()`: every `İ`
    /// (U+0130) before it took two code units there, every other one the same as in `text`.
    static func originalOffset(_ lowered: Int, in text: NSString) -> Int {
        var position = 0, offset = 0
        while offset < text.length {
            let width = text.character(at: offset) == 0x0130 ? 2 : 1
            if position + width > lowered { return offset }
            position += width
            offset += 1
        }
        return offset
    }
}

/// Byte searches that look for ASCII text without copying or lowercasing a note (search, the AI
/// disclosure check). Each answers “maybe” rather than “no” whenever it cannot be sure.
enum ASCIIBytes {
    /// The C library folds ASCII letters plainly in this process's locale (a Turkish one folds
    /// `I` to `ı`); the case-blind byte search is used only then.
    static var foldsPlainly: Bool {
        (UInt8(ascii: "A")...UInt8(ascii: "Z")).allSatisfy { (upper: UInt8) -> Bool in
            let lower: Int32 = Int32(upper | 0x20)
            return tolower(Int32(upper)) == lower && tolower(lower) == lower
        }
    }

    /// `text` may hold `needle` (ASCII, no NUL byte) in ASCII letters of any case: false only
    /// when its bytes do not (a NUL byte in `text` ends the C search early, so then true).
    static func mayContain(_ needle: String, in text: String) -> Bool {
        let count = text.utf8.count
        return text.withCString { bytes in memchr(bytes, 0, count) != nil || strcasestr(bytes, needle) != nil }
    }

    /// `text`'s UTF-8 holds `needle`'s bytes exactly.
    static func contains(_ needle: String, in text: String) -> Bool {
        var text = text, needle = needle
        return text.withUTF8 { haystack in
            needle.withUTF8 { needle in
                guard let base = haystack.baseAddress, let find = needle.baseAddress, needle.count > 0 else { return needle.isEmpty }
                return memmem(base, haystack.count, find, needle.count) != nil
            }
        }
    }
}

struct TextStats: Equatable, Sendable {
    var words = 0
    var chars = 0
    var readingMinutes = 0

    static let zero = TextStats()
}

enum LibraryError: LocalizedError {
    case invalidPath, outsideLibrary, notASheet, notFound(String), notDownloaded, nameRequired, cannotModify(String), io(String)

    var errorDescription: String? {
        switch self {
        case .invalidPath: "Invalid path"
        case .outsideLibrary: "Path is outside the library"
        case .notASheet: "Not a sheet"
        case .notFound(let what): "\(what) not found"
        case .notDownloaded: "This note is in iCloud and is downloading."
        case .nameRequired: "A name is required"
        case .cannotModify(let what): "Cannot modify \(what)"
        case .io(let msg): msg
        }
    }
}
