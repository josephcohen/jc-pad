import Foundation

/// The Contents outline as a collapsible tree (pure, tested). A row's children are the
/// entries after it with a deeper `displayLevel`, up to the next one at its level or above.
/// Collapse state is keyed by `key(for:)` (level, title, occurrence) rather than UTF-16
/// offsets, so it survives typing above a heading; it lives in memory per note, never in the file.
enum OutlineTree {
    struct Row: Identifiable, Equatable {
        let entry: NoteOutline.Entry
        let key: String
        let hasChildren: Bool
        let collapsed: Bool
        var id: String { key }

        static func == (a: Row, b: Row) -> Bool {
            a.key == b.key && a.entry.heading == b.entry.heading && a.entry.displayLevel == b.entry.displayLevel
                && a.hasChildren == b.hasChildren && a.collapsed == b.collapsed
        }
    }

    /// One stable key per entry: `level|title|n`, n counting earlier entries with the same level and title.
    static func keys(for entries: [NoteOutline.Entry]) -> [String] {
        var seen: [String: Int] = [:]
        return entries.map { entry in
            let base = "\(entry.heading.level)|\(entry.heading.title)"
            let n = seen[base, default: 0]
            seen[base] = n + 1
            return "\(base)|\(n)"
        }
    }

    /// Whether each entry has at least one child.
    static func hasChildren(_ entries: [NoteOutline.Entry]) -> [Bool] {
        entries.indices.map { i in i + 1 < entries.count && entries[i + 1].displayLevel > entries[i].displayLevel }
    }

    /// The collapsed set: every section starts expanded (journal included); the writer's own
    /// choices (`overrides`: key → collapsed) fold rows.
    static func collapsed(overrides: [String: Bool]) -> Set<String> {
        Set(overrides.filter(\.value).keys)
    }

    /// The rows to show: everything not inside a collapsed row.
    static func rows(_ entries: [NoteOutline.Entry], collapsed: Set<String>) -> [Row] {
        let keys = keys(for: entries)
        let parents = hasChildren(entries)
        var rows: [Row] = []
        var hiddenBelow: Int?
        for (i, entry) in entries.enumerated() {
            if let level = hiddenBelow {
                if entry.displayLevel > level { continue }
                hiddenBelow = nil
            }
            let isCollapsed = parents[i] && collapsed.contains(keys[i])
            rows.append(Row(entry: entry, key: keys[i], hasChildren: parents[i], collapsed: isCollapsed))
            if isCollapsed { hiddenBelow = entry.displayLevel }
        }
        return rows
    }

    /// Option-click: the keys of `key`'s siblings with children (same parent, same level), itself included.
    static func siblings(of key: String, in entries: [NoteOutline.Entry]) -> [String] {
        let keys = keys(for: entries)
        let parents = hasChildren(entries)
        guard let index = keys.firstIndex(of: key) else { return [] }
        func parent(_ i: Int) -> Int? {
            var j = i - 1
            while j >= 0 {
                if entries[j].displayLevel < entries[i].displayLevel { return j }
                j -= 1
            }
            return nil
        }
        let level = entries[index].displayLevel
        let own = parent(index)
        return entries.indices.filter { parents[$0] && entries[$0].displayLevel == level && parent($0) == own }.map { keys[$0] }
    }
}
