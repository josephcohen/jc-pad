import Foundation

/// Where Keep as Note puts a note Claude wrote (a draft, an analysis, a live version; the phone's
/// write-up is a draft), in one rule: beside its source note, except when the source lives inside a
/// project's own folder (`Projects/<name>/`, which the library never lists as a folder of notes):
/// then at the library root (no folder), listed in that project. A draft for a project already goes there and
/// is listed in its project; that project wins.
enum KeptNote {
    struct Place: Equatable {
        var folder: String
        var project: String?
    }

    /// `folder`: where the caller would put it (beside the source, or the root for a project's
    /// draft); `project`: the project the work was for, if any; `projects`: every project's folder.
    static func place(source: String, folder: String, project: String?, projects: [String]) -> Place {
        let home = projects.first { source.hasPrefix($0 + "/") }
        guard let home else { return Place(folder: folder, project: project) }
        return Place(folder: GroupID.inbox, project: project ?? home)
    }
}
