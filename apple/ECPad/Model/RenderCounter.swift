#if DEBUG
/// Debug builds only: counts body evaluations of the views that must stay quiet
/// while typing (read by `PerformanceTests`; never shown).
@MainActor
enum RenderCounter {
    private(set) static var drawer = 0
    private(set) static var statusBar = 0
    /// `NoteCard` bodies drawn (tests prove every note list renders the shared card).
    private(set) static var noteCards = 0
    /// The iPhone's Home and its library drawer, per model (nothing under an open note re-runs;
    /// a hosted test's model is told apart from the host app's own).
    private static var homes: [ObjectIdentifier: Int] = [:]
    private static var phoneDrawers: [ObjectIdentifier: Int] = [:]
    /// The sidebar's groups ("top", "projects", "pinned", "recent"): each group's view and its rows'
    /// bodies, per model (folding one group must not re-run the others).
    private static var sidebarGroups: [ObjectIdentifier: [String: Int]] = [:]
    static func sidebarGroup(_ model: AnyObject, _ group: String) -> Int { sidebarGroups[ObjectIdentifier(model)]?[group] ?? 0 }
    static func sidebarGroupBody(_ model: AnyObject, _ group: String) -> Bool {
        sidebarGroups[ObjectIdentifier(model), default: [:]][group, default: 0] += 1
        return true
    }
    static func home(_ model: AnyObject) -> Int { homes[ObjectIdentifier(model), default: 0] }
    static func phoneDrawer(_ model: AnyObject) -> Int { phoneDrawers[ObjectIdentifier(model), default: 0] }

    static func drawerBody() -> Bool { drawer += 1; return true }
    static func statusBarBody() -> Bool { statusBar += 1; return true }
    static func noteCardBody() -> Bool { noteCards += 1; return true }
    static func homeBody(_ model: AnyObject) -> Bool { homes[ObjectIdentifier(model), default: 0] += 1; return true }
    static func phoneDrawerBody(_ model: AnyObject) -> Bool { phoneDrawers[ObjectIdentifier(model), default: 0] += 1; return true }
}
#endif
