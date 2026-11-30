import Foundation

/// One item of a project's list: a note from any folder, a synced meeting, a web link, a file
/// beside `project.md` or a voice note, with the muted second line (its folder, the page's host,
/// the file's kind and size), its date and its kind (the writer's, Claude's or the default).
struct ProjectItem: Identifiable, Equatable, Hashable {
    /// What it is. `passage`: one day of the journal (`<journal>#<yyyy-MM-dd>`); `synthesis`: the
    /// project's `AI Doc.md`, opened read-only (never listed).
    enum ItemType: String, Equatable, Hashable { case note, meeting, claudeCode, link, file, voice, passage, synthesis, debate }
    /// A listed note in the Trash stays (until it is restored or Trash is emptied); one gone
    /// elsewhere (moved outside EC Pad, a file deleted) is missing.
    enum State: Equatable, Hashable { case live, inTrash, missing }

    var type: ItemType
    var title: String
    /// A library path (note, meeting, voice note, file) or the address (link).
    var target: String
    var subtitle: String
    /// Edited (note, file), the meeting's date (meeting); nil for links and missing items.
    var date: Date?
    var state: State = .live
    var kind: ProjectKind = .thinking
    /// The writer chose `kind` (its section in `project.md`).
    var kindChosen = false
    /// Writer-facing automatic or confirmed tags, provenance first (at most three).
    var tags: [String] = []
    /// `project.md` has a `Tags:` line, including an explicit empty one.
    var tagsChosen = false
    /// A link's summary (its description line in `project.md`).
    var detail = ""
    /// A note's first words (its body without the title line), for the row's second line.
    var excerpt = ""
    /// The library folder a note, meeting or voice note lives in ("" is the Inbox); nil otherwise.
    var folder: String?
    /// Its file's creation date (a passage: its day); nil for links and missing items. Only a
    /// project's first Date Added comes from it (`ProjectItems.addedDates`).
    var created: Date?
    /// When the project first listed it (`ProjectOrderRecord`); set by `ProjectItems.items`.
    var added: Date?

    var id: String { type.rawValue + "\u{1}" + target }
    /// Notes, meetings, voice notes and journal passages open in the editor.
    var isNote: Bool { type == .note || type == .meeting || type == .voice || type == .passage }
}

/// One model-level policy for every project surface's conditional presentation.
struct ProjectPagePresentation: Equatable {
    let itemCount: Int
    let showsAIDoc: Bool
    let showsReadAll: Bool
    let showsKindFilters: Bool
    let showsTagFilters: Bool

    init(items: [ProjectItem], sheets: [SheetMeta], people: [ProjectPerson] = [],
         selectedKind: ProjectKind? = nil, selectedTag: String? = nil, selectedPerson: String? = nil) {
        self.init(items: items, byPath: Dictionary(sheets.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first }), people: people,
                  selectedKind: selectedKind, selectedTag: selectedTag, selectedPerson: selectedPerson)
    }

    /// The same from the notes by path (the app's `AppModel.sheetIndex`, built once per change).
    init(items: [ProjectItem], byPath: [String: SheetMeta], people: [ProjectPerson] = [],
         selectedKind: ProjectKind? = nil, selectedTag: String? = nil, selectedPerson: String? = nil) {
        itemCount = items.count
        showsAIDoc = items.contains { item in
            guard item.type == .note, let sheet = byPath[item.target], sheet.contentAvailable else { return false }
            return sheet.content.contains { !$0.isWhitespace }
        }
        showsReadAll = items.lazy.filter(\.isNote).prefix(2).count == 2
        showsKindFilters = selectedKind != nil || ProjectItems.counts(items).keys.compactMap { $0 }.count > 1
        showsTagFilters = selectedTag != nil || selectedPerson != nil
            || ProjectTags.counts(items).count + people.count >= 2
    }
}

/// A project's list (pure, tested): everything `project.md` lists plus the files beside it
/// (one copied there in the Finder shows too) and the notes in its `Claude Code/` folder
/// (`ClaudeCodeNotes`), notes Claude wrote as Drafts; in the project's order (`ProjectItemSort`:
/// Date Added, the default, newest first; Date Edited, undated items last in file order; Title).
/// Each item's kind is the one the writer chose, else Claude's, else the default by type.
enum ProjectItems {
    /// Everything a row needs to know about the library.
    struct Library {
        /// Live notes by path.
        var sheets: [String: SheetMeta]
        /// Trashed notes by path.
        var trash: [String: SheetMeta] = [:]
        var claudeWritten: Set<String> = []
        var voiceNotes: Set<String> = []
        /// Granola meeting dates by note path, or by link while the meeting is being brought in (the ledger's).
        var meetingDates: [String: Date] = [:]
        /// This device can bring pending meeting links in (a Granola key is available).
        var hasGranolaKey = false
        /// Pending meeting links Granola did not find after every try (`MeetingLinkAttempts`).
        var unfindableMeetings: Set<String> = []
        /// Claude's kinds by target.
        var kinds: [String: ProjectKind] = [:]
        /// Claude's content tags for this project, by target.
        var contentTags: [String: [String]] = [:]
        /// What the scan read of EC Pad's own project documents (Claude Code's notes), by path.
        var documents: [String: SheetMeta] = [:]
        /// The order to list in: the app passes the project's (`ProjectOrderRecord.sort`, Date
        /// Added unless chosen); Date Edited here keeps callers that only want the items as before.
        var sort: ProjectItemSort = .edited
        /// The project's recorded Date Added by target; nil before the project was first seen.
        var added: [String: Date]?
        /// The Date Added of an item the record doesn't have yet (it is recorded next).
        var now = Date()
    }

    static func items(_ project: Project, library: Library) -> [ProjectItem] {
        var items: [ProjectItem] = []
        var listedFiles = Set<String>()
        let filesOnDisk = Dictionary(project.files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        func add(_ item: ProjectItem, entry: ProjectFile.Entry? = nil, override: ProjectKind?) {
            var item = item
            let claude = library.claudeWritten.contains(item.target)
            let source = ProjectTags.source(type: item.type, target: item.target, claudeWritten: claude,
                                            aiDisclosure: library.sheets[item.target]?.hasAIDisclosure ?? false)
            item.tags = ProjectTags.resolved(override: entry?.tagsOverride, source: source,
                                             content: library.contentTags[item.target] ?? [])
            item.tagsChosen = entry?.tagsOverride != nil
            // The writer's choice, then Claude's classification, then what the tags imply, then the type's default:
            // every card now carries a source tag, so tags must not outrank a kind Claude chose.
            let classified: ProjectKind? = claude ? .drafts : library.kinds[item.target]
            item.kind = override ?? classified ?? ProjectKind.derived(from: item.tags,
                fallback: ProjectKind.default(type: item.type, target: item.target, claudeWritten: claude))
            item.kindChosen = override != nil
            items.append(item)
        }
        for entry in project.entries {
            switch entry.type {
            case .link:
                if GranolaMeetingLink.isMeeting(entry.target) {
                    let date = library.meetingDates[entry.target]
                    var item = ProjectItem(type: .meeting,
                                           title: GranolaMeetingLink.cardTitle(entry.title, address: entry.target, date: date),
                                           target: entry.target,
                                           subtitle: GranolaMeetingLink.pendingSubtitle(
                                               hasKey: library.hasGranolaKey,
                                               notFound: library.unfindableMeetings.contains(entry.target)),
                                           date: date, state: .missing)
                    item.detail = ""
                    add(item, override: entry.kindOverride)
                    continue
                }
                var item = ProjectItem(type: .link, title: entry.title.isEmpty ? ProjectLinks.webTitle(entry.target) : entry.title,
                                       target: entry.target, subtitle: host(entry.target))
                item.detail = entry.detail
                let importable = ProjectImportLink(entry.target)
                if GoogleWorkspaceLink(entry.target) != nil || importable != nil {
                    // Google's and Notion's pages are never shown: no summary (one written before
                    // 2026-11-12 / 11-13 read only Google's “enable JavaScript” notice or Notion's
                    // app shell); a Doc or Notion page keeps only why it could not be imported.
                    item.title = GoogleWorkspaceLink.plainTitle(item.title)
                    item.detail = importable?.isReason(entry.detail) == true ? entry.detail : ""
                }
                add(item, entry: entry, override: entry.kindOverride)
            case .file:
                listedFiles.insert(entry.target)
                if let file = filesOnDisk[entry.target] {
                    add(item(file), entry: entry, override: entry.kindOverride)
                } else {
                    add(ProjectItem(type: .file, title: entry.title.isEmpty ? (entry.target as NSString).lastPathComponent : entry.title,
                                    target: entry.target, subtitle: "Not found", state: .missing), entry: entry, override: entry.kindOverride)
                }
            case .claudeCode:
                add(claudeNote(entry.target, library: library), entry: entry, override: entry.kindOverride)
            case .note where JournalPassages.split(entry.target).day != nil:
                let (path, day) = JournalPassages.split(entry.target)
                let title = entry.title.isEmpty ? JournalPassages.title(day: day ?? "") : entry.title
                if let sheet = library.sheets[path] {
                    var item = ProjectItem(type: .passage, title: title, target: entry.target, subtitle: sheet.title.isEmpty ? "Journal" : sheet.title,
                                           date: day.flatMap(JournalPassages.date))
                    item.created = item.date
                    item.excerpt = day.flatMap { JournalPassages.passage(in: sheet.content, day: $0) }
                        .map { NoteRowText.flat(MarkdownText.excerpt($0.text)) } ?? ""
                    add(item, entry: entry, override: entry.kindOverride)
                } else {
                    add(ProjectItem(type: .passage, title: title, target: entry.target,
                                    subtitle: library.trash[path] != nil ? "In Trash" : "Not found",
                                    state: library.trash[path] != nil ? .inTrash : .missing), entry: entry, override: entry.kindOverride)
                }
            case .note, .meeting:
                let meeting = entry.type == .meeting
                let type: ProjectItem.ItemType = meeting ? .meeting : library.voiceNotes.contains(entry.target) ? .voice : .note
                if let sheet = library.sheets[entry.target] {
                    var item = ProjectItem(type: type, title: title(sheet, fallback: entry.title), target: entry.target,
                                           subtitle: folderName(sheet.group),
                                           date: NoteDates.named(path: sheet.path)
                                               ?? (meeting ? library.meetingDates[entry.target] : nil) ?? sheet.mtime)
                    item.excerpt = NoteRowText.firstWords(sheet)
                    item.folder = sheet.group
                    item.created = sheet.created
                    add(item, entry: entry, override: entry.kindOverride)
                } else if let sheet = library.trash[entry.target] {
                    var item = ProjectItem(type: type, title: title(sheet, fallback: entry.title), target: entry.target,
                                           subtitle: "In Trash", date: NoteDates.date(for: sheet), state: .inTrash)
                    item.created = sheet.created
                    add(item, entry: entry, override: entry.kindOverride)
                } else {
                    add(ProjectItem(type: type, title: entry.title.isEmpty ? "Untitled" : entry.title, target: entry.target,
                                    subtitle: "Not found", state: .missing), entry: entry, override: entry.kindOverride)
                }
            }
        }
        for file in project.files where !listedFiles.contains(file.path) { add(item(file), override: nil) }
        let listedNotes = Set(project.entries.filter { $0.type == .claudeCode }.map(\.target))
        for note in project.claudeNotes where !listedNotes.contains(note.path) { add(claudeNote(note.path, library: library), override: nil) }
        // One row per target, whatever lists it twice.
        var seen = Set<String>()
        var unique = items.filter { seen.insert($0.target).inserted }
        let added = addedDates(unique, recorded: library.added, now: library.now)
        for index in unique.indices { unique[index].added = added[unique[index].target] }
        return ordered(unique, by: library.sort)
    }

    /// Each item's Date Added: the recorded one; for an item the record lacks, `now` (it is new);
    /// for a project never seen before (`recorded` nil), its first order: by the files' creation
    /// dates, undated items (links, missing ones) under the oldest in file order.
    static func addedDates(_ items: [ProjectItem], recorded: [String: Date]?, now: Date) -> [String: Date] {
        guard let recorded else { return seeds(items, now: now) }
        var out: [String: Date] = [:]
        for item in items { out[item.target] = recorded[item.target] ?? now }
        return out
    }

    /// A project's first Date Added (`addedDates` with no record).
    static func seeds(_ items: [ProjectItem], now: Date) -> [String: Date] {
        let base = min(items.compactMap(\.created).min() ?? now, now)
        var out: [String: Date] = [:]
        var undated = 0
        for item in items {
            if let created = item.created { out[item.target] = min(created, now) } else {
                undated += 1
                out[item.target] = base.addingTimeInterval(-Double(undated))
            }
        }
        return out
    }

    /// `items` in `sort`'s order; ties keep their order (`project.md`'s, then the files beside
    /// it, then Claude Code's notes). Date Added reads `added` (set by `items`).
    static func ordered(_ items: [ProjectItem], by sort: ProjectItemSort) -> [ProjectItem] {
        switch sort {
        case .edited:
            return sorted(items)
        case .added:
            return items.enumerated().sorted { a, b in
                let x = a.element.added ?? .distantPast, y = b.element.added ?? .distantPast
                return x != y ? x > y : a.offset < b.offset
            }.map(\.element)
        case .title:
            return items.enumerated().sorted { a, b in
                let order = a.element.title.localizedStandardCompare(b.element.title)
                return order != .orderedSame ? order == .orderedAscending : a.offset < b.offset
            }.map(\.element)
        }
    }

    /// How many items of each kind (`nil`: all).
    static func counts(_ items: [ProjectItem]) -> [ProjectKind?: Int] {
        var out: [ProjectKind?: Int] = [nil: items.count]
        for item in items { out[item.kind, default: 0] += 1 }
        return out
    }

    /// The Items a page lists: never the master docs or the notes Claude wrote (the project's
    /// Drafts) and, where a swipe deletes (`hidesTrashed`: iPhone, iPad), never one already in the
    /// Trash, so a deleted card stays gone; Undo or Restore lists it again. The Mac keeps its muted
    /// “In Trash” card. One list for the project column, its overview and the project rail.
    static func listed(_ items: [ProjectItem], hidesTrashed: Bool, myDocPath: String? = nil,
                       aiDocPath: String? = nil, claudeWritten: (String) -> Bool) -> [ProjectItem] {
        items.filter {
            $0.target != myDocPath && $0.target != aiDocPath && !claudeWritten($0.target)
                && !(hidesTrashed && $0.state == .inTrash)
        }
    }

    /// Newest first; undated items last, in their order.
    static func sorted(_ items: [ProjectItem]) -> [ProjectItem] {
        items.enumerated().sorted { a, b in
            switch (a.element.date, b.element.date) {
            case let (x?, y?): x != y ? x > y : a.offset < b.offset
            case (.some, nil): true
            case (nil, .some): false
            case (nil, nil): a.offset < b.offset
            }
        }.map(\.element)
    }

    /// A note Claude Code saved (`ClaudeCodeNotes.card`): dated by its file; one only iCloud has
    /// yet says so; one gone is missing.
    private static func claudeNote(_ path: String, library: Library) -> ProjectItem {
        let name = (path as NSString).lastPathComponent
        guard let document = library.documents[path] else {
            return ProjectItem(type: .claudeCode, title: (name as NSString).deletingPathExtension, target: path,
                               subtitle: "Not found", state: .missing)
        }
        guard document.contentAvailable else {
            var item = ProjectItem(type: .claudeCode, title: (name as NSString).deletingPathExtension, target: path,
                                   subtitle: "In iCloud · Downloading…", date: document.mtime)
            item.excerpt = item.subtitle
            item.created = document.created
            return item
        }
        let card = ClaudeCodeNotes.card(document.content, fileName: name)
        var item = ProjectItem(type: .claudeCode, title: card.title, target: path, subtitle: ClaudeCodeNotes.source, date: document.mtime)
        item.excerpt = card.excerpt
        item.created = document.created
        return item
    }

    private static func item(_ file: Project.File) -> ProjectItem {
        var item = ProjectItem(type: .file, title: file.name, target: file.path, subtitle: fileDetail(file), date: file.modified)
        item.created = file.created
        return item
    }

    private static func title(_ sheet: SheetMeta, fallback: String) -> String {
        if sheet.contentAvailable && sheet.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return NoteRowText.emptyTitle }
        if !sheet.title.isEmpty { return sheet.title }
        if !fallback.isEmpty { return fallback }
        return ((sheet.path as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    /// The folder most of the items' notes live in (the first such on a tie); nil when none has one.
    static func commonFolder(_ items: [ProjectItem]) -> String? {
        var counts: [String: Int] = [:]
        var order: [String] = []
        for folder in items.compactMap(\.folder) {
            if counts[folder] == nil { order.append(folder) }
            counts[folder, default: 0] += 1
        }
        return order.max { counts[$0]! < counts[$1]! || (counts[$0]! == counts[$1]! && order.firstIndex(of: $0)! > order.firstIndex(of: $1)!) }
    }

    /// A row's second line, like Apple Notes' (2026-10-17: every row said “IM 2026 Thinking”):
    /// a note's first words (“No additional text” for none), its folder only when it is not
    /// `common`; a link's host, a file's kind and size, “In Trash” or “Not found”. `withDate`
    /// (the iPhone, which has no date column) puts the date first.
    static func secondLine(_ item: ProjectItem, common: String?, withDate: Bool, now: Date = Date(), calendar: Calendar = .current) -> String {
        var parts: [String] = []
        if withDate, let date = item.date { parts.append(NoteDates.short(date, now: now, calendar: calendar)) }
        switch (item.state, item.type) {
        case (.live, .note), (.live, .meeting), (.live, .voice), (.live, .passage), (.live, .claudeCode):
            parts.append(item.excerpt.isEmpty ? NoteRowText.emptyBody : item.excerpt)
            if item.type == .passage { parts.append(item.subtitle) }
            else if let folder = item.folder, folder != common, let name = GroupID.displayPath(folder) { parts.append(name) }
        default:
            if !item.subtitle.isEmpty { parts.append(item.subtitle) }
        }
        return parts.joined(separator: " · ")
    }

    /// The folder path with “ › ” between levels; “” for a note with no folder (nothing is said).
    static func folderName(_ group: String) -> String {
        GroupID.displayPath(group) ?? ""
    }

    /// “PDF · 1.2 MB”.
    static func fileDetail(_ file: Project.File) -> String {
        let ext = (file.name as NSString).pathExtension.uppercased()
        let size = ByteCountFormatter.string(fromByteCount: Int64(file.size), countStyle: .file)
        return ext.isEmpty ? size : ext + " · " + size
    }

    /// A page's host without `www.`.
    static func host(_ url: String) -> String {
        guard let host = URL(string: url)?.host else { return "" }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
