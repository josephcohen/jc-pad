import Foundation
import Observation

/// The sidebar's titled groups (2026-11-20, the HIG pass): below the untitled top group (Home,
/// Search, All Notes, Insights, Highlights, Markup) come Projects, Pinned and Recent, each folding
/// under its header. Two levels only: a group, then its rows.
enum SidebarGroup: String, CaseIterable {
    case projects, pinned, recent

    var title: String {
        switch self {
        case .projects: "Projects"
        case .pinned: "Pinned"
        case .recent: "Last 7 Days"
        }
    }

    /// What VoiceOver says of a group header's state.
    static func accessibilityValue(collapsed: Bool) -> String { collapsed ? "Collapsed" : "Expanded" }

    /// A group with no rows shows nothing, not even its header. The one exception is Projects on
    /// iOS: its header's + is the only way to make the first project there (the Mac has File ›
    /// New Project…).
    static func shows(_ group: SidebarGroup, rows: Int, headerIsOnlyWayToAdd: Bool = SidebarGroup.addsOnlyFromHeader) -> Bool {
        rows > 0 || (group == .projects && headerIsOnlyWayToAdd)
    }

    #if os(iOS)
    static let addsOnlyFromHeader = true
    #else
    static let addsOnlyFromHeader = false
    #endif

    /// The rows a group draws: all of them, or folded only the highlighted one, so the row that
    /// says where the writer is never hides.
    static func visible<Row>(_ rows: [Row], collapsed: Bool, highlighted: (Row) -> Bool) -> [Row] {
        collapsed ? rows.filter(highlighted) : rows
    }
}

/// Which groups are folded, remembered per group across launches (`ecpad.sidebar.collapsed.<group>`).
/// One stored property per group, so folding one re-renders only that group's views.
@Observable
final class SidebarFolds {
    private(set) var projects: Bool
    private(set) var pinned: Bool
    private(set) var recent: Bool
    @ObservationIgnored private let defaults: UserDefaults

    static func key(_ group: SidebarGroup) -> String { "ecpad.sidebar.collapsed.\(group.rawValue)" }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        projects = defaults.bool(forKey: Self.key(.projects))
        pinned = defaults.bool(forKey: Self.key(.pinned))
        recent = defaults.bool(forKey: Self.key(.recent))
    }

    func isCollapsed(_ group: SidebarGroup) -> Bool {
        switch group {
        case .projects: projects
        case .pinned: pinned
        case .recent: recent
        }
    }

    func setCollapsed(_ group: SidebarGroup, _ collapsed: Bool) {
        guard isCollapsed(group) != collapsed else { return }
        switch group {
        case .projects: projects = collapsed
        case .pinned: pinned = collapsed
        case .recent: recent = collapsed
        }
        if collapsed { defaults.set(true, forKey: Self.key(group)) } else { defaults.removeObject(forKey: Self.key(group)) }
    }

    func toggle(_ group: SidebarGroup) { setCollapsed(group, !isCollapsed(group)) }
}

/// One row of the sidebar that can be the highlighted one.
enum SidebarRow: Hashable {
    case home, allNotes, insights, highlights
    case project(String)
    case pinned(String)
    case recent(String)
}

/// Exactly one sidebar row is highlighted at all times, showing where the writer is (pure).
/// - Home, Insights and Highlights are their own rows.
/// - All Notes: All itself, and All with a folder or theme filter on (any scope that is not a project).
/// - A project: its row; a project no longer listed falls back to All Notes (what the list then shows).
/// - A note opened from the sidebar: its Pinned row, else its Recent row. A note in both groups is
///   highlighted once, in Pinned (the upper one; `SidebarProjectNotes` never lists a pinned note
///   under Recent anyway). A note in neither falls back to All Notes.
/// - Today's journal entry: its note's row as above when it has one, else the row of the list's scope.
/// The lists are autoclosures so a view reads them (and depends on them) only when the rule needs them.
enum SidebarHighlight {
    static func row(selection: AppModel.SidebarSelection, scope: @autoclosure () -> NoteScope,
                    openNotePath: @autoclosure () -> String?, projects: @autoclosure () -> [String],
                    pinned: @autoclosure () -> [String], recent: @autoclosure () -> [String]) -> SidebarRow {
        func note(_ path: String) -> SidebarRow? {
            if pinned().contains(path) { return .pinned(path) }
            if recent().contains(path) { return .recent(path) }
            return nil
        }
        func forScope(_ scope: NoteScope) -> SidebarRow {
            if let folder = scope.projectPath, projects().contains(folder) { return .project(folder) }
            return .allNotes
        }
        switch selection {
        case .home: return .home
        case .insights: return .insights
        case .highlights: return .highlights
        case .showAll: return .allNotes
        case .scope(let scope): return forScope(scope)
        case .note(let path): return note(path) ?? .allNotes
        case .journal: return openNotePath().flatMap(note) ?? forScope(scope())
        }
    }
}

/// A row's trailing count: the number in muted monospaced digits, none at zero.
enum SidebarCount {
    static func text(_ count: Int) -> String? { count > 0 ? "\(count)" : nil }
}
