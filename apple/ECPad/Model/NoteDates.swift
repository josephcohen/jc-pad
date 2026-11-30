import Foundation

/// The dates a note carries: when its file was created and last edited. Read from the file
/// system (nothing is written into the note); shown in the footer and Note Settings.
enum NoteDates {
    /// A note's own Gregorian day, in the viewer's time zone. Accept daily journal names and
    /// both meeting filename conventions; reject rolled-over dates and partial date prefixes.
    static func named(path: String, calendar: Calendar = .current) -> Date? {
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        // Every list asks this of every note: most names are not dated, so a byte check skips
        // the regex (2026-11-14). A name it would accept starts `dddd-dd-dd` in ASCII bytes: the
        // year, month and day must parse as `Int`, which takes ASCII digits only.
        guard startsWithDigitDate(name) else { return nil }
        guard let match = name.wholeMatch(of: #/([0-9]{4})-([0-9]{2})-([0-9]{2})(?:[ -].*)?/#),
              let year = Int(match.1), let month = Int(match.2), let day = Int(match.3), year > 0 else { return nil }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let components = DateComponents(year: year, month: month, day: day)
        guard let date = gregorian.date(from: components) else { return nil }
        let actual = gregorian.dateComponents([.year, .month, .day], from: date)
        guard actual.year == year, actual.month == month, actual.day == day else { return nil }
        return date
    }

    /// The name's first ten UTF-8 bytes read `dddd-dd-dd` (ASCII digits).
    static func startsWithDigitDate(_ name: String) -> Bool {
        var bytes = name.utf8.makeIterator()
        for index in 0..<10 {
            guard let byte = bytes.next() else { return false }
            let ok = index == 4 || index == 7 ? byte == UInt8(ascii: "-") : (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
            guard ok else { return false }
        }
        return true
    }

    /// The moment a note sorts by (Home, the drawer's and lists' date sections, Claude's All-notes
    /// material). A file name gives a day, not a time: a day-named note (`2026-11-12.md`,
    /// `2026-11-12 Standup.md`) keeps its day but takes its edit time within that day. At midnight,
    /// today's journal entry sank below every note edited since and fell off Home (2026-11-13).
    /// An edit after the day (a sync, retitle or import) counts as the day's last second, so an old
    /// entry never rises above newer days; one before the day (a note made ahead) counts as its start.
    static func date(for sheet: SheetMeta, calendar: Calendar = .current) -> Date {
        guard let start = named(path: sheet.path, calendar: calendar) else { return sheet.mtime }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        guard let next = gregorian.date(byAdding: .day, value: 1, to: start) else { return start }
        return min(max(sheet.mtime, start), next.addingTimeInterval(-1))
    }

    /// A filename supplies a day, not a clock time. Never invent "12:00 AM" for today's journal.
    static func card(_ sheet: SheetMeta, underDayHeader: Bool = false, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date = named(path: sheet.path, calendar: calendar) else {
            return card(sheet.mtime, underDayHeader: underDayHeader, now: now, calendar: calendar)
        }
        return formatter(calendar.component(.year, from: date) == calendar.component(.year, from: now) ? "MMMd" : "yMMMd",
                         calendar).string(from: date)
    }

    /// "Created Oct 15, 2026 · Edited 12:05 PM": a day today shows its time, a day this year its
    /// month and day, an older one its year too. Nil created (unknown) leaves only Edited.
    /// A note Claude wrote (`writtenByClaude`) says so first: "Written by Claude · Created … · Edited …";
    /// once the writer edited it (`editedByWriter`), "Written by Claude, edited by you · …".
    static func label(created: Date?, edited: Date, writtenByClaude: Bool = false, editedByWriter: Bool = false,
                      now: Date = Date(), calendar: Calendar = .current) -> String {
        var parts: [String] = provenance(writtenByClaude: writtenByClaude, editedByWriter: editedByWriter).map { [$0] } ?? []
        if let created { parts.append("Created " + short(created, now: now, calendar: calendar)) }
        parts.append("Edited " + short(edited, now: now, calendar: calendar))
        return parts.joined(separator: " · ")
    }

    static let writtenByClaudeLabel = "Written by Claude"
    static let editedByYouLabel = "Written by Claude, edited by you"

    /// Who wrote the note, first on its date line: nil for the writer's own.
    static func provenance(writtenByClaude: Bool, editedByWriter: Bool) -> String? {
        guard writtenByClaude else { return nil }
        return editedByWriter ? editedByYouLabel : writtenByClaudeLabel
    }

    /// The footer's one date: when the note was last edited, relative ("Edited just now",
    /// "Edited 5 min ago", "Edited today 3:22 PM", "Edited Oct 15", "Edited Mar 2, 2025").
    /// A note never edited since it was made (created within a second of its last save) shows
    /// none. Created and the exact times live in the hover help and Note Settings (`label`, `detail`).
    static func footer(created: Date?, edited: Date, writtenByClaude: Bool = false, editedByWriter: Bool = false,
                       now: Date = Date(), calendar: Calendar = .current) -> String? {
        var parts: [String] = provenance(writtenByClaude: writtenByClaude, editedByWriter: editedByWriter).map { [$0] } ?? []
        let untouched = created.map { abs(edited.timeIntervalSince($0)) < 1 } ?? false
        if !untouched { parts.append("Edited " + relative(edited, now: now, calendar: calendar)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "just now" under a minute (or a clock a little ahead), "N min ago" under an hour, then
    /// "today 3:22 PM", then the day as `short` gives it.
    static func relative(_ date: Date, now: Date, calendar: Calendar) -> String {
        let age = now.timeIntervalSince(date)
        if age < 60 { return "just now" }
        if age < 3600 { return "\(Int(age / 60)) min ago" }
        if calendar.isDate(date, inSameDayAs: now) { return "today " + formatter("jmm", calendar).string(from: date) }
        return short(date, now: now, calendar: calendar)
    }

    /// The full timestamps, for a tooltip.
    static func detail(created: Date?, edited: Date, calendar: Calendar = .current) -> String {
        let f = formatter("yMMMdjmm", calendar)
        var parts: [String] = []
        if let created { parts.append("Created " + f.string(from: created)) }
        parts.append("Edited " + f.string(from: edited))
        return parts.joined(separator: "\n")
    }

    static func short(_ date: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return formatter("jmm", calendar).string(from: date) }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return formatter("MMMd", calendar).string(from: date)
        }
        return formatter("yMMMd", calendar).string(from: date)
    }

    /// A note card's date (every note list, Apple Notes style): a clock today, the weekday in the
    /// current calendar week, then the ordinary short date. Separate from footer/date-sheet copy.
    /// `underDayHeader`: the card sits under a "Today" or "Yesterday" header, which already says
    /// the day, so yesterday's card shows its time too, not the weekday again (2026-11-14).
    static func card(_ date: Date, underDayHeader: Bool = false, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return formatter("jmm", calendar).string(from: date) }
        if underDayHeader, let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return formatter("jmm", calendar).string(from: date)
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear) {
            return formatter("EEE", calendar).string(from: date)
        }
        return short(date, now: now, calendar: calendar)
    }

    private static let formatters = NSCache<NSString, DateFormatter>()

    private static func formatter(_ template: String, _ calendar: Calendar) -> DateFormatter {
        let locale = calendar.locale ?? Locale.current
        let key = "\(template)|\(calendar.identifier)|\(calendar.timeZone.identifier)|\(locale.identifier)" as NSString
        if let f = formatters.object(forKey: key) { return f }
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = locale
        f.setLocalizedDateFormatFromTemplate(template)
        formatters.setObject(f, forKey: key)
        return f
    }
}
