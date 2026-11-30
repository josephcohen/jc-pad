import Foundation

/// A note's card facts from the project Items it belongs to: its kind and the same resolved tags
/// and people project Items show. Built once per library or project change
/// (`AppModel.noteCardMetadata`), so a list never scans projects while it draws.
struct NoteCardMetadata: Equatable {
    var type: ProjectItem.ItemType
    var tags: [String] = []
    var people: [String] = []
}

/// Only project facts that can change a note's card. Status, description and connector history
/// are bookkeeping; changing them must not rebuild every card in a large library.
struct NoteCardProjectStamp: Equatable {
    let folder: String
    let name: String
    let entries: [ProjectFile.Entry]
    let people: [ProjectPerson]
    let files: [Project.File]
    let myDocPath: String?

    init(_ project: Project) {
        folder = project.folder
        name = project.name
        entries = project.entries.map { entry in
            var facts = entry
            facts.line = 0 // A preamble setting can move lines without changing the item.
            return facts
        }
        people = project.people
        files = project.files
        myDocPath = project.chosenMyDocPath
    }
}

/// Everything one note card draws (pure): built off the render path, so a card's body only lays
/// out text. `id` is unique within its list (a pinned note and its dated twin never collide).
struct NoteCardItem: Identifiable {
    let id: String
    let sheet: SheetMeta
    let title: String
    let preview: String
    let date: String
    let type: ProjectItem.ItemType
    let tags: [String]
    let people: [String]
    /// The note's folder, in lists that do not already name one (All Notes, Home, search).
    let folder: String?
    /// The first image's Markdown source, for the card's thumbnail.
    let imageSource: String?
    /// Claude's ledger marks it (a kept draft, a saved answer, “Written by Claude”).
    let claude: Bool
    /// The writer edited it in the editor since (the edited ledger, 2026-11-17).
    let edited: Bool

    var path: String { sheet.path }

    /// Who wrote it, as the card shows (`NoteProvenance.card`: gray, orange, or blue once edited).
    var provenance: CardProvenance { NoteProvenance.card(type, writtenByClaude: claude, editedByWriter: edited) }

    /// The cached excerpt, one line of words (the card wraps it to two); empty when nothing is left
    /// after the boilerplate (the card then has no preview line). “In iCloud” for a note not
    /// downloaded; an iCloud copy says so first. A note with Apple Pencil handwriting and no words
    /// of its own reads “Handwritten” (`handwritten`: it has ink, `HandwritingController.paths`).
    static func preview(_ sheet: SheetMeta, copy: Bool = false, handwritten: Bool = false) -> String {
        guard sheet.contentAvailable else { return "In iCloud" }
        var words = NoteRowText.flat(sheet.excerpt)
        if words.isEmpty, handwritten { words = NoteRowText.handwritten }
        guard copy else { return words }
        return words.isEmpty ? "iCloud copy" : "iCloud copy · " + words
    }

    static func make(_ sheet: SheetMeta, id: String, metadata: NoteCardMetadata?, context: NoteRowText.Context,
                     copy: Bool = false, claude: Bool = false, edited: Bool = false, stripsAITag: Bool = false,
                     title: String? = nil, preview: String? = nil, date: String? = nil, handwritten: Bool = false,
                     underDayHeader: Bool = false, now: Date = Date(), calendar: Calendar = .current) -> NoteCardItem {
        let baseTitle = title ?? NoteRowText.title(sheet)
        return NoteCardItem(id: id, sheet: sheet,
                            title: stripsAITag ? NoteRowText.withoutAITag(baseTitle) : baseTitle,
                            preview: preview ?? Self.preview(sheet, copy: copy, handwritten: handwritten),
                            date: date ?? NoteDates.card(sheet, underDayHeader: underDayHeader, now: now, calendar: calendar),
                            type: metadata?.type ?? .note, tags: metadata?.tags ?? [], people: metadata?.people ?? [],
                            folder: NoteRowText.folderLine(sheet, context: context),
                            imageSource: NoteImages.mayContainImage(sheet.content) ? NoteImages.lines(in: sheet.content).first?.line.source : nil,
                            claude: claude, edited: edited)
    }
}

/// One run of cards under an optional header (“Pinned”, “Today”, “Previous 7 Days”, “September”).
struct NoteCardSection: Identifiable {
    let id: String
    let title: String?
    var pinned = false
    /// Its notes.
    let items: [NoteCardItem]
    /// Its rows in order: the notes and, in a list that shows files, the files among them by date.
    let rows: [NoteCardEntry]

    init(id: String, title: String?, pinned: Bool = false, items: [NoteCardItem], rows: [NoteCardEntry]? = nil) {
        self.id = id
        self.title = title
        self.pinned = pinned
        self.items = items
        self.rows = rows ?? items.map(NoteCardEntry.note)
    }
}

/// A row of a note list: a note's card, or a file listed among the notes (`ListedFile`).
enum NoteCardEntry: Identifiable {
    case note(NoteCardItem)
    case file(ListedFile)

    var id: String {
        switch self {
        case .note(let item): item.id
        case .file(let file): file.id
        }
    }
}

/// A note list as cards (pure, tested): Pinned, then Apple Notes' date sections (`Recents.sections`:
/// Today, Yesterday, Previous 7 Days, Previous 30 Days, months, years), or one ungrouped run (search
/// keeps relevance order). `tagCounts` feed the filter chips (“All 5 · Raw thoughts 4 · …”), the
/// same counts project Items use; `tag` keeps only the cards with that tag.
struct NoteCardList {
    var sections: [NoteCardSection]
    var tagCounts: [ProjectTags.Count]
    /// Notes before the tag filter (the “All N” chip).
    var total: Int

    /// The chip row shows from two distinct tags.
    var showsFilter: Bool { tagCounts.count >= 2 }
    var isEmpty: Bool { sections.allSatisfy(\.items.isEmpty) }
    /// The cards' paths in display order (↑/↓).
    var paths: [String] { sections.flatMap { $0.items.map(\.path) } }

    static let empty = NoteCardList(sections: [], tagCounts: [], total: 0)

    /// `files` (`ListedFiles`) go among the dated sections' notes by date (none while a tag
    /// filters, and never under Pinned); they are not counted in `total`.
    static func make(pinned: [SheetMeta] = [], sheets: [SheetMeta], files: [ListedFile] = [], grouped: Bool = true,
                     metadata: [String: NoteCardMetadata], context: NoteRowText.Context,
                     copies: Set<String> = [], claudeWritten: Set<String> = [], claudeEdited: Set<String> = [],
                     stripsAITag: Bool = false,
                     tag: String? = nil, idPrefix: String = "", handwritten: Set<String> = [],
                     now: Date = Date(), calendar: Calendar = .current, cache: NoteCardItemCache? = nil) -> NoteCardList {
        let counts = ProjectTags.counts(tagLists: (pinned + sheets).map { metadata[$0.path]?.tags ?? [] })
        let keep: (SheetMeta) -> Bool = { sheet in
            guard let tag else { return true }
            return metadata[sheet.path]?.tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame } == true
        }
        // `underDayHeader`: the cards under Today and Yesterday show a time, as the header says the day.
        func cards(_ sheets: [SheetMeta], _ key: String, underDayHeader: Bool = false) -> [NoteCardItem] {
            sheets.filter(keep).map { sheet in
                let id = idPrefix + key + "/" + sheet.path
                if let cache {
                    return cache.item(id: id, inputs: .init(sheet: sheet, metadata: metadata[sheet.path], context: context,
                                                            copy: copies.contains(sheet.path), claude: claudeWritten.contains(sheet.path),
                                                            edited: claudeEdited.contains(sheet.path), stripsAITag: stripsAITag, handwritten: handwritten.contains(sheet.path),
                                                            underDayHeader: underDayHeader),
                                      now: now, calendar: calendar)
                }
                return NoteCardItem.make(sheet, id: id, metadata: metadata[sheet.path],
                                         context: context, copy: copies.contains(sheet.path),
                                         claude: claudeWritten.contains(sheet.path), edited: claudeEdited.contains(sheet.path),
                                         stripsAITag: stripsAITag,
                                         handwritten: handwritten.contains(sheet.path), underDayHeader: underDayHeader,
                                         now: now, calendar: calendar)
            }
        }
        cache?.dated(calendar.startOfDay(for: now), calendar: calendar)
        // Keyed by file path: a file is one card, however often a caller passes it.
        var seen = Set<String>()
        let pinned = pinned.filter { seen.insert($0.path).inserted }
        let sheets = sheets.filter { seen.insert($0.path).inserted }
        var sections: [NoteCardSection] = []
        let pinnedCards = cards(pinned, "pinned")
        if !pinnedCards.isEmpty { sections.append(NoteCardSection(id: idPrefix + "pinned", title: "Pinned", pinned: true, items: pinnedCards)) }
        if grouped && (files.isEmpty || tag != nil) {
            for section in Recents.sections(sheets.filter(keep), now: now, calendar: calendar) {
                sections.append(NoteCardSection(id: idPrefix + "dated/" + section.title, title: section.title,
                                                items: cards(section.sheets, "dated", underDayHeader: true)))
            }
        } else if grouped {
            enum Dated { case note(SheetMeta), file(ListedFile) }
            let dated = sheets.map { (item: Dated.note($0), date: NoteDates.date(for: $0, calendar: calendar), path: $0.path) }
                + files.map { (item: Dated.file($0), date: $0.date, path: $0.path) }
            for section in Recents.grouped(dated, now: now, calendar: calendar) {
                let notes = section.items.compactMap { if case .note(let sheet) = $0 { sheet } else { nil } }
                var made = cards(notes, "dated", underDayHeader: true).makeIterator()
                let rows = section.items.compactMap { entry -> NoteCardEntry? in
                    switch entry {
                    case .note: made.next().map(NoteCardEntry.note)
                    case .file(let file): .file(file)
                    }
                }
                sections.append(NoteCardSection(id: idPrefix + "dated/" + section.title, title: section.title,
                                                items: rows.compactMap { if case .note(let item) = $0 { item } else { nil } }, rows: rows))
            }
        } else {
            let items = cards(sheets, "notes")
            if !items.isEmpty { sections.append(NoteCardSection(id: idPrefix + "notes", title: nil, items: items)) }
        }
        return NoteCardList(sections: sections, tagCounts: counts, total: pinned.count + sheets.count)
    }
}

/// Reuses a list's cards between builds (`AppModel.noteCards`, 2026-11-14): a card is made again
/// only when something it draws from changed (its note, its catalog facts, its flags, the day it
/// is dated against), so an autosave makes the saved note's card, not every card. Holds the cards
/// of the last build only (`finish`). The main actor's (`AppModel`).
final class NoteCardItemCache {
    /// Everything `NoteCardItem.make` reads for a list card but the day and calendar (`dated`).
    struct Inputs: Equatable {
        let sheet: SheetMeta
        let metadata: NoteCardMetadata?
        let context: NoteRowText.Context
        let copy: Bool, claude: Bool, edited: Bool, stripsAITag: Bool, handwritten: Bool
        var underDayHeader = false
    }

    private var items: [String: (inputs: Inputs, item: NoteCardItem)] = [:]
    private var used: [String: (inputs: Inputs, item: NoteCardItem)] = [:]
    private var day: (start: Date, calendar: Calendar)?
    /// Cards made rather than reused (tests).
    private(set) var made = 0

    /// The day and calendar the cards are dated against: the date line depends on `now` only
    /// through its day (`NoteDates.card`: today's clock, this week's weekday, this year's date).
    /// Another day or calendar makes every card again.
    func dated(_ start: Date, calendar: Calendar) {
        guard day?.start != start || day?.calendar != calendar else { return }
        day = (start, calendar)
        items = [:]
        used = [:]
    }

    func item(id: String, inputs: Inputs, now: Date, calendar: Calendar) -> NoteCardItem {
        if let hit = items[id] ?? used[id], hit.inputs == inputs {
            used[id] = hit
            return hit.item
        }
        made &+= 1
        let item = NoteCardItem.make(inputs.sheet, id: id, metadata: inputs.metadata, context: inputs.context, copy: inputs.copy,
                                     claude: inputs.claude, edited: inputs.edited, stripsAITag: inputs.stripsAITag, handwritten: inputs.handwritten,
                                     underDayHeader: inputs.underDayHeader, now: now, calendar: calendar)
        used[id] = (inputs, item)
        return item
    }

    /// One build is done: keep the cards it used, drop the rest.
    func finish() {
        items = used
        used = [:]
    }
}

/// Builds `NoteCardMetadata` for every note from the library's projects (kind, resolved tags,
/// people), the source project Items read. `AppModel.noteCardMetadata` memoizes it, and patches
/// the notes a project lists when only their text changed (`patch`).
@MainActor
enum NoteCardCatalog {
    static func make(_ sheets: [SheetMeta], model: AppModel) -> [String: NoteCardMetadata] {
        var result: [String: NoteCardMetadata] = [:]
        result.reserveCapacity(sheets.count)
        let voice = model.voiceNotePaths
        for sheet in sheets { result[sheet.path] = base(sheet.path, voice: voice) }
        apply(model.projects, model: model, to: &result, only: nil)
        return result
    }

    /// `paths`' facts worked out again, the rest kept: each note's facts come from its own path,
    /// the voice ledger and the project items with it as their target (and their mentions), so
    /// this equals a full `make` when only these notes changed.
    static func patch(_ result: inout [String: NoteCardMetadata], paths: Set<String>, model: AppModel) {
        let voice = model.voiceNotePaths
        let paths = paths.filter { result[$0] != nil }
        guard !paths.isEmpty else { return }
        for path in paths { result[path] = base(path, voice: voice) }
        apply(model.projects, model: model, to: &result, only: paths)
    }

    private static func base(_ path: String, voice: Set<String>) -> NoteCardMetadata {
        NoteCardMetadata(type: path.hasPrefix(GranolaSync.rootFolder + "/") ? .meeting : voice.contains(path) ? .voice : .note)
    }

    private static func apply(_ projects: [Project], model: AppModel, to result: inout [String: NoteCardMetadata], only: Set<String>?) {
        for project in projects {
            let items = model.projectItems(project.folder).filter { result[$0.target] != nil && only?.contains($0.target) != false }
            guard !items.isEmpty else { continue }
            let mentions = model.projectMentions(project.folder, items: items)
            for item in items {
                guard var value = result[item.target] else { continue }
                value.type = item.type
                appendUnique(item.tags, to: &value.tags)
                appendUnique(mentions[item.target] ?? [], to: &value.people)
                result[item.target] = value
            }
        }
    }

    private static func appendUnique(_ values: [String], to output: inout [String]) {
        for value in values where !output.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) {
            output.append(value)
        }
    }
}
