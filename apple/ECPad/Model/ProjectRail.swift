import SwiftUI

/// The project rail (2026-11-12; Eddie, on a project's item with the sidebar closed: "would be cool
/// to see a list of other notes so i can quickly navigate while the sidebar is closed"): the open
/// item's project and its items, one quiet line each, in the detail's empty left margin
/// (`Views/ProjectRailView.swift`). Pure and tested: when it shows, which rows, which one is open,
/// and whether the margin beside the text holds it. It never moves or narrows the text.
struct ProjectRail: Equatable {
    /// One line: My Doc, AI Doc, the project's Highlights (2026-11-12, with their count, only when
    /// there are some), or one of the items the project's own list shows.
    enum Row: Equatable, Identifiable {
        case myDoc, aiDoc, debate
        case highlights(Int)
        case item(ProjectItem)

        var id: String {
            switch self {
            case .myDoc: "my-doc"
            case .aiDoc: "ai-doc"
            case .debate: "debate"
            case .highlights: "highlights"
            case .item(let item): item.id
            }
        }

        var title: String {
            switch self {
            case .myDoc: "My Doc"
            case .aiDoc: "AI Doc"
            case .debate: "Debate"
            case .highlights: "Highlights"
            case .item(let item): item.title.isEmpty ? "Untitled" : item.title
            }
        }

        /// After the title, muted: the Highlights' count; “In Trash” / “Not found” for an item
        /// that is not live, as its card says; nil otherwise.
        var state: String? {
            if case .highlights(let count) = self { return count > 0 ? String(count) : nil }
            guard case .item(let item) = self, item.state != .live else { return nil }
            return item.subtitle
        }
    }

    /// What the detail shows, for the room left of its text.
    enum Page: Equatable {
        /// The writer's editor; margin notes move its column left (`Theme.editorColumnLeft`).
        case note(margins: Bool)
        /// AI Doc: a read-only editor, its column centred.
        case readOnlyNote
        /// A link's card or a meeting's status: `insightsMeasure` wide, centred.
        case card
        /// A PDF, Quick Look, a missing item, My Doc beside AI Doc: nothing to sit beside.
        case fullBleed
    }

    /// The columns: the rail stands in for the project's list only while that list is away and
    /// the writer has not asked for the note alone (Focus, Mark Up), never on an iPhone's width.
    struct Columns: Equatable {
        /// `columnVisibility == .detailOnly`.
        var hidden: Bool
        /// `listColumnVisible`: the columns, when they return, bring the project's list back
        /// (not a Pinned / Last 7 Days note opened from the sidebar).
        var listColumn: Bool
        var focus = false
        var markingUp = false
        var compact = false

        var allowRail: Bool { hidden && listColumn && !focus && !markingUp && !compact }
    }

    let folder: String
    let name: String
    let rows: [Row]
    /// The open row: the rail shows only while the detail shows one of its rows.
    let selectedID: String

    /// The rail for `folder`'s project while the detail shows `openNote` (the note in the editor,
    /// nil when the detail shows something else) or `preview` (a link, file, AI Doc, Claude Code
    /// note); nil when it has no place: the columns are showing, or nothing of the project is open.
    /// Docs come first, as on the project's page (its Highlights page after them, with `highlights`
    /// as its count, when `showsHighlights`); `items` is the page's own list, in its order.
    static func make(columns: Columns, folder: String, name: String, myDocPath: String?, showsAIDoc: Bool,
                     showsDebate: Bool = false, showsHighlights: Bool = false, highlights: Int = 0, items: [ProjectItem], openNote: String?,
                     preview: ProjectItem?) -> ProjectRail? {
        guard columns.allowRail else { return nil }
        let rows = (myDocPath == nil ? [] : [Row.myDoc]) + (showsAIDoc ? [Row.aiDoc] : [])
            + (showsDebate ? [Row.debate] : []) + (showsHighlights ? [Row.highlights(highlights)] : []) + items.map(Row.item)
        guard let selected = selected(rows, myDocPath: myDocPath, aiDocPath: ProjectMasterDocs.aiPath(folder),
                                      debatePath: ProjectMasterDocs.debatePath(folder),
                                      highlightsPath: ProjectHighlightsPage.path(folder), openNote: openNote, preview: preview) else { return nil }
        return ProjectRail(folder: folder, name: name, rows: rows, selectedID: selected)
    }

    /// The row the detail shows, as the project's list highlights it (`AppModel.isProjectItemSelected`);
    /// a journal passage opened at its day matches its journal when no row is that exact note.
    static func selected(_ rows: [Row], myDocPath: String?, aiDocPath: String, debatePath: String? = nil, highlightsPath: String? = nil, openNote: String?,
                         preview: ProjectItem?) -> String? {
        if preview == nil, let openNote, openNote == highlightsPath { return rows.first { $0.id == "highlights" }?.id }
        if let preview {
            if preview.type == .synthesis { return preview.target == aiDocPath && rows.contains(.aiDoc) ? Row.aiDoc.id : nil }
            if preview.type == .debate { return preview.target == debatePath && rows.contains(.debate) ? Row.debate.id : nil }
            return rows.first { $0.id == preview.id }?.id
        }
        guard let openNote else { return nil }
        if openNote == myDocPath, rows.contains(.myDoc) { return Row.myDoc.id }
        let items = rows.compactMap { if case .item(let item) = $0 { item } else { nil } }
        // A Claude Code note opens in the note editor too (`AppModel.isProjectItemSelected`).
        let exact = items.first { ($0.isNote || $0.type == .claudeCode) && $0.target == openNote }
        let passage = items.first { $0.type == .passage && JournalPassages.split($0.target).path == openNote }
        return (exact ?? passage).map(Row.item)?.id
    }

    /// The text column's left edge in a detail `width` wide showing `page`; nil: no free margin.
    /// `theme` carries the writer's typography (line width).
    static func columnLeft(_ page: Page, width: CGFloat, theme: Theme) -> CGFloat? {
        switch page {
        case .note(let margins): theme.editorColumnLeft(paneWidth: width, margins: margins)
        case .readOnlyNote: theme.editorColumnInset(paneWidth: width)
        case .card: (width - min(theme.insightsMeasure, width - 2 * theme.space6)) / 2
        case .fullBleed: nil
        }
    }

    /// The rail fits left of a text column starting at `columnLeft`: a gutter, the rail, a gutter.
    static func fits(columnLeft: CGFloat?, theme: Theme) -> Bool {
        guard let columnLeft else { return false }
        return columnLeft >= reserve(theme)
    }

    /// The detail's left margin the rail takes, its gutters included (256 pt): the text never
    /// starts left of it, and while the rail shows a wide table doesn't either (`EditorTables.leadingReserve`).
    static func reserve(_ theme: Theme) -> CGFloat { theme.projectRailWidth + 2 * theme.projectRailGutter }
}

extension AppModel {
    /// The rail for what the detail shows now (before the width check, `ProjectRail.fits`); nil
    /// unless the project's list is the one the hidden columns hold and one of its rows is open.
    /// Cheap checks first: nothing is listed while the columns show.
    func projectRail(compact: Bool) -> ProjectRail? {
        let columns = ProjectRail.Columns(hidden: columnVisibility == .detailOnly, listColumn: listColumnVisible,
                                          focus: isFocus, markingUp: isMarkingUp, compact: compact || usesPhoneStack)
        guard columns.allowRail, case .project(let folder) = listContent, let project = project(folder),
              detailPage == nil, showsProject == nil, projectReadAllFolder == nil,
              openSheet != nil || projectPreview != nil else { return nil }
        #if os(iOS)
        let hidesTrashed = true
        #else
        let hidesTrashed = false
        #endif
        let items = projectListedItems(folder, hidesTrashed: hidesTrashed)
        // AI Doc as the page offers it, and only once Claude has written it (its row there would start a request).
        let showsAIDoc = project.hasSynthesis && ProjectPagePresentation(items: items, byPath: sheetIndex.live).showsAIDoc
        let highlights = ProjectHighlights.count(projectHighlightGroups(folder, items: items))
        return ProjectRail.make(columns: columns, folder: folder, name: projectName(folder),
                                myDocPath: projectMyDoc(folder)?.path, showsAIDoc: showsAIDoc,
                                showsDebate: true,
                                showsHighlights: showsProjectHighlights(folder, count: highlights), highlights: highlights, items: items,
                                openNote: projectPreview == nil ? openSheet?.path : nil, preview: projectPreview)
    }

    /// The rail on screen in a detail `width` wide, or nil: `projectRail(compact:)` where the margin
    /// left of the text holds it. The one answer to "is the rail showing": `DetailColumn` draws this
    /// rail and gives the editors beside it the same answer (`detailTableReserve`), so a wide table
    /// never runs under it (2026-11-17).
    func projectRailShown(width: CGFloat, compact: Bool, theme: Theme) -> ProjectRail? {
        guard let rail = projectRail(compact: compact),
              ProjectRail.fits(columnLeft: ProjectRail.columnLeft(projectRailPage, width: width, theme: theme.with(typography)),
                               theme: theme) else { return nil }
        return rail
    }

    /// What the detail shows, for the rail's room (`DetailColumn`'s choice of view).
    var projectRailPage: ProjectRail.Page {
        if let projectPreview {
            switch projectPreview.type {
            case .synthesis, .debate: return .readOnlyNote
            // A link's card; a meeting's status (pending or missing) in the same centred column.
            case .link, .meeting: return .card
            default: return .fullBleed
            }
        }
        if let folder = masterDocsSideBySideFolder, openSheet?.path == projectMyDoc(folder)?.path { return .fullBleed }
        return .note(margins: marginColumn)
    }
}
