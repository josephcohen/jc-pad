import Foundation

/// All Notes' folder filter (2026-11-20, Eddie on the sidebar's Projects | Folders switcher:
/// “CONFUSING?”, then “Projects only”). The sidebar lists projects only; folders and Library AI's
/// Themes are one labeled menu at the top of All Notes. Choosing one is the scope it always was
/// (`NoteScope.folder` / `.aiFolder`, so the list, its title, search and the restored scope work
/// as before): the list shows that folder's notes, the menu reads its name, and the sidebar keeps
/// All Notes selected. “All Folders” clears it. The two filters of All are exclusive on purpose:
/// “Not in a project” is offered only while no folder is chosen, and choosing a folder turns it
/// off (`scope`'s didSet).
enum FolderFilter {
    static let allTitle = "All Folders"
    static let themesTitle = "Themes"
    static let newFolderTitle = "New Folder…"

    /// The scope is All Notes or one of its filters (a folder, a theme), not a project.
    static func isAllNotes(_ scope: NoteScope) -> Bool { scope.projectPath == nil }

    /// The sidebar's All Notes row is the selected one: All itself, or All with a folder or theme.
    static func selectsAllNotes(_ selection: AppModel.SidebarSelection) -> Bool {
        switch selection {
        case .showAll: true
        case .scope(let scope): isAllNotes(scope)
        default: false
        }
    }

    /// One folder as the menu lists it: its name and note count, and its own folders beneath.
    struct Item: Equatable, Identifiable {
        var name: String
        var path: String
        var count: Int
        var children: [Item]
        var id: String { path }

        /// “Work  12” (the count the sidebar's rows showed).
        var title: String { "\(name)  \(count)" }

        init(_ node: GroupNode) {
            name = node.name
            path = node.path
            count = node.total
            children = node.groups.map(Item.init)
        }
    }

    static func items(_ tree: [GroupNode]) -> [Item] { tree.map(Item.init) }
}

extension AppModel {
    /// The folders the filter offers: the tree, the Inbox folder's own folders at the top.
    var folderFilterItems: [FolderFilter.Item] { FolderFilter.items(folderTree) }

    /// The filter's label: “All Folders”, else the chosen folder's or theme's name.
    var folderFilterTitle: String {
        switch scope {
        case .folder, .aiFolder: scopeTitle
        default: FolderFilter.allTitle
        }
    }

    /// The chosen folder (its node), for its own actions (New Note, New Folder…, Rename…, Trash).
    var folderFilterFolder: GroupNode? {
        guard case .folder(let path) = scope else { return nil }
        return allFolders.first { $0.path == path }
    }

    /// Choose a folder or theme (`.all` clears it). The list stays where it is; the sidebar keeps
    /// All Notes selected.
    func chooseFolderFilter(_ next: NoteScope) {
        guard FolderFilter.isAllNotes(next) else { return }
        selectScope(next)
    }
}

extension AppModel {
    /// The retired switcher's remembered space (`ecpad.sidebar.space`), removed at launch.
    static let retiredSidebarSpaceKey = "ecpad.sidebar.space"
}
