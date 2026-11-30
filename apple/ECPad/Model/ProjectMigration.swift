import Foundation
import OSLog

/// Folders EC Pad used as projects before 2026-10-16 (pure planning, tested): every top-level
/// folder stays a folder, untouched. One that holds EC Pad's container note (`<folder>/<slug>.md`,
/// `ProjectLinks.notePath`, with a `## Material` heading) also becomes a project: `Projects/<folder
/// name>/project.md` listing every note in the folder (subfolders included) and every item of the
/// container's Material list; the container note then goes to the Trash (recoverable). The app
/// runs it once per library (`AppModel.migrateProjectFolders`, Mac), logs counts only, and never
/// deletes anything else.
enum ProjectMigration {
    static let log = Logger(subsystem: "com.eddie.ecpad", category: "projects")
    /// The marker beside the library's other EC Pad files (Application Support), written once done.
    static let markerName = "projects-migration.json"

    struct Item: Equatable {
        var title: String
        var target: String
        var section: ProjectFile.Section
    }

    struct Plan: Equatable {
        /// The top-level folder (its name is the project's).
        var folder: String
        /// The container note that goes to the Trash.
        var container: String
        var items: [Item]
    }

    static func plans(_ snapshot: LibrarySnapshot) -> [Plan] {
        var plans: [Plan] = []
        for group in snapshot.root.groups where group.name != GranolaSync.rootFolder && group.name != ProjectFile.folder && !group.name.hasPrefix(".") {
            let container = ProjectLinks.notePath(folder: group.path, name: group.name)
            guard let note = snapshot.sheets.first(where: { $0.path == container }), materialSection(note.content) != nil else { continue }
            var items: [Item] = []
            var seen = Set<String>()
            // The folder's notes, oldest edit first (the order they were written in).
            for sheet in Recents.sheets(in: snapshot, folder: group.path).sorted(by: { $0.mtime < $1.mtime })
            where sheet.path != container && !isContainerCopy(sheet, of: container) && seen.insert(sheet.path).inserted {
                items.append(Item(title: title(sheet), target: sheet.path, section: .notes))
            }
            for item in materialItems(path: container, text: note.content, folder: group.path, sheets: snapshot.sheets)
            where seen.insert(item.target).inserted {
                items.append(item)
            }
            plans.append(Plan(folder: group.path, container: container, items: items))
        }
        return plans
    }

    /// After the migration: EC Pad's container note written again (the iPhone's build 75 still
    /// saved it) or iCloud's copy of it (`<slug> 2.md`), in a top-level folder that has a project of
    /// its name, with a `## Material` heading. The scan hides it like the one the migration
    /// trashed; the Mac folds its Material into the project and trashes it (`AppModel.foldReturnedContainers`).
    static func returnedContainers(_ sheets: [SheetMeta], projects: [Project]) -> [SheetMeta] {
        let names = Set(projects.map(\.name))
        guard !names.isEmpty else { return [] }
        return sheets.filter { sheet in
            let folder = sheet.group
            guard !folder.isEmpty, !folder.contains("/"), folder != GranolaSync.rootFolder, names.contains(folder) else { return false }
            let file = (sheet.path as NSString).lastPathComponent
            let container = (ProjectLinks.notePath(folder: folder, name: folder) as NSString).lastPathComponent
            guard file == container || LibraryFiles.conflictOriginal(of: file) == container else { return false }
            return materialSection(sheet.content) != nil
        }
    }

    /// iCloud's copy of the container note (`<slug> 2.md` with its Material), not a note of the folder.
    private static func isContainerCopy(_ sheet: SheetMeta, of container: String) -> Bool {
        sheet.group == (container as NSString).deletingLastPathComponent
            && LibraryFiles.conflictOriginal(of: (sheet.path as NSString).lastPathComponent) == (container as NSString).lastPathComponent
            && materialSection(sheet.content) != nil
    }

    /// The Material items of a container note at `path` in `folder` (links to notes, meetings and pages).
    static func materialItems(path: String, text: String, folder: String, sheets: [SheetMeta]) -> [Item] {
        guard let material = materialSection(text) else { return [] }
        let library = Set(sheets.map(\.path))
        var seen = Set<String>()
        return ProjectLinks.links(in: [(path: path, text: material)], folder: folder, library: library).compactMap { link in
            guard seen.insert(link.destination).inserted else { return nil }
            let section: ProjectFile.Section = switch link.kind {
            case .web: .links
            case .meeting: .meetings
            case .note: .notes
            }
            let fallback = link.kind == .web ? ProjectLinks.webTitle(link.destination)
                : sheets.first { $0.path == link.destination }.map(title) ?? "Untitled"
            return Item(title: link.title.isEmpty ? fallback : link.title, target: link.destination, section: section)
        }
    }

    /// The lines of the note's `## Material` section (to the next heading of level 1 or 2), nil when it has none.
    static func materialSection(_ text: String) -> String? {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == ProjectLinks.materialHeading }) else { return nil }
        let rest = lines[(start + 1)...]
        let end = rest.firstIndex { $0.range(of: #"^#{1,2}\s"#, options: .regularExpression) != nil } ?? lines.count
        return lines[(start + 1)..<end].joined(separator: "\n")
    }

    /// `project.md` text for `plan`, added to `existing` (a project already made under that name).
    static func projectText(_ plan: Plan, name: String, existing: String?, path: String) -> String {
        var text = existing ?? ProjectFile.initial(name: name)
        for item in plan.items {
            text = ProjectFile.adding(title: item.title, target: item.target, section: item.section, to: text, path: path)
        }
        return text
    }

    private static func title(_ sheet: SheetMeta) -> String {
        sheet.title.isEmpty ? ((sheet.path as NSString).lastPathComponent as NSString).deletingPathExtension : sheet.title
    }
}
