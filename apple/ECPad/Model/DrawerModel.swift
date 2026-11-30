import Foundation

/// What the list column shows: every note, one folder (and its subfolders) or one Library AI
/// theme (All Notes with its folder filter, 2026-11-20), or one project (`Projects/<name>`: what
/// it lists). There is no Inbox scope
/// (2026-11-13): a saved one decodes as nothing and falls back to All.
enum NoteScope: Codable, Equatable, Hashable, Sendable {
    case all
    case folder(String)
    case project(String)
    case aiFolder(String)

    static let defaultsKey = "ecpad.scope"

    static func load(_ defaults: UserDefaults) -> NoteScope {
        guard let data = defaults.data(forKey: defaultsKey),
              let scope = try? JSONDecoder().decode(NoteScope.self, from: data) else { return .all }
        return scope
    }

    func save(_ defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    var projectPath: String? {
        guard case .project(let path) = self else { return nil }
        return path
    }

    /// The disk folder a scope shows, nil for the rest.
    var folderPath: String? {
        guard case .folder(let path) = self else { return nil }
        return path
    }

    var aiFolderID: String? {
        guard case .aiFolder(let id) = self else { return nil }
        return id
    }
}

/// Pure helpers behind the drawer: date-bucketed recents and the folder filter.
enum Recents {
    struct Section: Identifiable, Equatable {
        let title: String
        let sheets: [SheetMeta]
        var id: String { title }
    }

    /// Apple Notes' sections: "Today", "Yesterday", "Previous 7 Days", "Previous 30 Days", then
    /// month and year ("August 2026", "May 2024"). A dated filename outranks the file's edit time.
    static func sections(_ sheets: [SheetMeta], now: Date = Date(), calendar: Calendar = .current) -> [Section] {
        grouped(sheets.map { (item: $0, date: NoteDates.date(for: $0, calendar: calendar), path: $0.path) }, now: now, calendar: calendar)
            .map { Section(title: $0.title, sheets: $0.items) }
    }

    /// The same sections for anything dated (a list's notes and files, 2026-11-18): newest first,
    /// a tie by path.
    static func grouped<Item>(_ dated: [(item: Item, date: Date, path: String)], now: Date = Date(),
                              calendar: Calendar = .current) -> [(title: String, items: [Item])] {
        var order: [String] = []
        var buckets: [String: [Item]] = [:]
        for entry in dated.sorted(by: {
            $0.date != $1.date ? $0.date > $1.date : $0.path.localizedStandardCompare($1.path) == .orderedAscending
        }) {
            let title = bucket(for: entry.date, now: now, calendar: calendar)
            if buckets[title] == nil { order.append(title) }
            buckets[title, default: []].append(entry.item)
        }
        return order.map { ($0, buckets[$0] ?? []) }
    }

    static func bucket(for date: Date, now: Date, calendar: Calendar) -> String {
        let today = calendar.startOfDay(for: now)
        let day = calendar.startOfDay(for: date)
        let days = calendar.dateComponents([.day], from: day, to: today).day ?? 0
        switch days {
        case ..<1: return "Today"
        case 1: return "Yesterday"
        case 2...7: return "Previous 7 Days"
        case 8...30: return "Previous 30 Days"
        default:
            return monthFormatter(calendar).string(from: date)
        }
    }

    /// One month-and-year formatter per calendar (making one per row cost ~11 ms per drawer render).
    private static let formatters = NSCache<NSString, DateFormatter>()

    private static func monthFormatter(_ calendar: Calendar) -> DateFormatter {
        let locale = calendar.locale ?? Locale.current
        let key = "\(calendar.identifier)|\(calendar.timeZone.identifier)|\(locale.identifier)" as NSString
        if let f = formatters.object(forKey: key) { return f }
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = locale
        f.setLocalizedDateFormatFromTemplate("MMMMy")
        formatters.setObject(f, forKey: key)
        return f
    }

    /// Sheets shown for a drawer folder filter: everything, the Trash, or a folder and its subfolders.
    static func sheets(in snapshot: LibrarySnapshot, folder: String?) -> [SheetMeta] {
        switch folder {
        case nil, GroupID.all?: snapshot.sheets
        case GroupID.trash?: snapshot.trash
        case GroupID.inbox?: snapshot.sheets.filter { $0.group.isEmpty }
        case let f?: snapshot.sheets.filter { $0.group == f || $0.group.hasPrefix(f + "/") }
        }
    }
}
