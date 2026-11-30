import Foundation

/// What changed, as the project controllers (AI Doc synthesis, kinds, tags) read it (2026-11-14):
/// everything (a new library, the lock lifting, a change nobody placed) or some projects. A
/// project is touched when its `project.md` or anything in its folder changed, or a note it lists
/// did (a journal passage counts for its note); a note no project lists touches none, so an
/// autosave outside every project builds no project's material (pure, tested).
enum ProjectMaterialChange: Equatable, Sendable {
    case everything
    case folders(Set<String>)

    static let none = ProjectMaterialChange.folders([])

    var isEmpty: Bool { self == .none }

    func contains(_ folder: String) -> Bool {
        switch self {
        case .everything: true
        case .folders(let folders): folders.contains(folder)
        }
    }

    func union(_ other: ProjectMaterialChange) -> ProjectMaterialChange {
        switch (self, other) {
        case (.folders(let a), .folders(let b)): .folders(a.union(b))
        default: .everything
        }
    }

    /// The projects a snapshot change touches (`everything` when the library was empty before).
    static func between(_ old: LibrarySnapshot, _ new: LibrarySnapshot) -> ProjectMaterialChange {
        if old.sheets.isEmpty && old.trash.isEmpty && old.projects.isEmpty { return .everything }
        var paths = changedPaths(old.sheets, new.sheets).union(changedPaths(old.trash, new.trash))
        if old.projectDocuments != new.projectDocuments {
            for key in Set(old.projectDocuments.keys).union(new.projectDocuments.keys) where old.projectDocuments[key] != new.projectDocuments[key] {
                paths.insert(key)
            }
        }
        return .folders(touched(previous: old.projects, projects: new.projects, paths: paths))
    }

    /// Paths added, removed or changed between two lists of notes (order ignored).
    static func changedPaths(_ old: [SheetMeta], _ new: [SheetMeta]) -> Set<String> {
        if old == new { return [] }
        let previous = Dictionary(old.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        var out = Set<String>()
        var present = Set<String>()
        for sheet in new {
            present.insert(sheet.path)
            if previous[sheet.path] != sheet { out.insert(sheet.path) }
        }
        for sheet in old where !present.contains(sheet.path) { out.insert(sheet.path) }
        return out
    }

    /// The folders of projects added, removed or changed (`project.md`, its files), or touched
    /// by a changed path: one inside the folder, a listed target's note, or the chosen My Doc.
    static func touched(previous: [Project], projects: [Project], paths: Set<String>) -> Set<String> {
        let old = Dictionary(previous.map { ($0.folder, $0) }, uniquingKeysWith: { first, _ in first })
        var out = Set<String>()
        for project in projects {
            if old[project.folder] != project { out.insert(project.folder); continue }
            guard !paths.isEmpty else { continue }
            let prefix = project.folder + "/"
            if paths.contains(where: { $0.hasPrefix(prefix) })
                || project.chosenMyDocPath.map(paths.contains) == true
                || project.entries.contains(where: { paths.contains(JournalPassages.split($0.target).path) }) {
                out.insert(project.folder)
            }
        }
        let current = Set(projects.map(\.folder))
        for folder in old.keys where !current.contains(folder) { out.insert(folder) }
        return out
    }
}
