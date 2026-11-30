import Foundation

/// One project's existing notes presented as a virtual document. It owns no text and performs no
/// I/O: sections point at the cached `SheetMeta.content` already held by the library snapshot.
struct ProjectReadAllDocument: Equatable, Sendable {
    struct Section: Identifiable, Equatable, Sendable {
        let path: String
        let title: String
        let day: String
        let date: Date
        let content: String
        var id: String { path }
    }

    struct Month: Identifiable, Equatable, Sendable {
        let key: String
        let title: String
        let firstPath: String
        var id: String { key }
    }

    let sections: [Section]
    let months: [Month]

    static func make(items: [ProjectItem], sheets: [SheetMeta], oldestFirst: Bool,
                     timeZone: TimeZone = .current) -> ProjectReadAllDocument {
        let cached = Dictionary(sheets.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var sections: [Section] = []
        for item in items where item.state == .live && item.type != .passage
            && (item.type == .note || item.type == .meeting || item.type == .voice) {
            guard seen.insert(item.target).inserted, let sheet = cached[item.target], sheet.contentAvailable else { continue }
            let day = WrittenDate.noteDay(text: sheet.content, title: sheet.title, created: sheet.created,
                                          modified: sheet.mtime, timeZone: timeZone)
            guard let date = date(day, timeZone: timeZone) else { continue }
            sections.append(.init(path: sheet.path, title: sheet.title.isEmpty ? item.title : sheet.title,
                                  day: day, date: date, content: sheet.content))
        }
        sections.sort { a, b in
            if a.date != b.date { return oldestFirst ? a.date < b.date : a.date > b.date }
            let title = a.title.localizedCaseInsensitiveCompare(b.title)
            return title == .orderedSame ? a.path < b.path : title == .orderedAscending
        }

        var months: [Month] = []
        var keys = Set<String>()
        for section in sections {
            let key = monthKey(section.date, timeZone: timeZone)
            if keys.insert(key).inserted {
                months.append(.init(key: key, title: monthTitle(section.date, timeZone: timeZone), firstPath: section.path))
            }
        }
        return ProjectReadAllDocument(sections: sections, months: months)
    }

    private static func date(_ day: String, timeZone: TimeZone) -> Date? {
        let values = day.split(separator: "-").compactMap { Int($0) }
        guard values.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.date(from: DateComponents(year: values[0], month: values[1], day: values[2], hour: 12))
    }

    private static func monthKey(_ date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let values = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", values.year ?? 0, values.month ?? 0)
    }

    private static func monthTitle(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate("MMMM yyyy")
        return formatter.string(from: date)
    }
}

enum ProjectReadAllPreference {
    static func key(library: URL, project: String) -> String {
        "ecpad.readAll.oldest.\(LibraryLocation.storageKey(for: library)).\(GranolaLedger.hash(project))"
    }
}
