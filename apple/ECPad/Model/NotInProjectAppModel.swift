import Foundation

/// “Not in a project” (2026-11-13, Eddie: “why do we even have an inbox. shouldnt that just be all
/// and then we using other tagging to get it into projects”): the one job the Inbox did, as one
/// filter on All. A note is in a project when any project lists it (`project.md`) or keeps it as
/// its My Doc, wherever its file lives.
enum NotInProject {
    static let title = "Not in a project"

    /// `sheets` without the ones `listed` names.
    static func filter(_ sheets: [SheetMeta], listed: Set<String>) -> [SheetMeta] {
        sheets.filter { !listed.contains($0.path) }
    }
}

extension AppModel {
    /// Every library path a project lists (notes, meetings, files; a journal passage by its key)
    /// or keeps as its chosen My Doc.
    var projectListedPaths: Set<String> {
        var out = Set<String>()
        for project in projects {
            for entry in project.entries where entry.type != .link { out.insert(entry.target) }
            if let myDoc = project.chosenMyDocPath { out.insert(myDoc) }
        }
        return out
    }

    static func notInProject(_ sheets: [SheetMeta], listed: Set<String>) -> [SheetMeta] {
        NotInProject.filter(sheets, listed: listed)
    }

    /// All's notes that no project lists, whatever the filter shows.
    var notInProjectSheets: [SheetMeta] {
        Self.notInProject(visibleSheets.filter { !HighlightNotes.isInFolder($0.path) }, listed: projectListedPaths)
    }

    /// The filter is offered only when it would narrow All: some notes are in a project and some
    /// are not (hidden when every note is in one, or none is).
    var showsNotInProjectFilter: Bool {
        let count = notInProjectSheets.count
        return count > 0 && count < visibleSheets.filter { !HighlightNotes.isInFolder($0.path) }.count
    }

    /// All shows only the notes no project lists.
    var notInProjectActive: Bool { notInProjectOnly && scope == .all && showsNotInProjectFilter }

    /// The filter's control: on, or back to every note.
    func setNotInProjectOnly(_ on: Bool) {
        guard scope == .all else { return }
        notInProjectOnly = on
    }
}
