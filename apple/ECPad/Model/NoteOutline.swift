import Foundation

struct NoteHeading: Identifiable, Equatable {
    let level: Int
    let title: String
    /// UTF-16 offset after the ATX marker and its whitespace, for editor navigation.
    let location: Int
    var id: Int { location }
}

/// A single pass over ATX headings. Fenced and indented code never enters the outline.
enum NoteOutline {
    struct Entry: Identifiable {
        let heading: NoteHeading
        let displayLevel: Int
        var id: Int { heading.id }
    }

    /// Date sections also contain peer-level headings in older and handwritten notes.
    /// Keep source levels and offsets intact so navigation still targets the original text.
    static func entries(for headings: [NoteHeading]) -> [Entry] {
        var dateLevel: Int?
        var peerSection = false
        return headings.map { heading in
            if isDateHeading(heading.title) {
                dateLevel = heading.level
                peerSection = false
            } else if let parent = dateLevel {
                if heading.level < parent {
                    dateLevel = nil
                    peerSection = false
                } else if heading.level == parent {
                    peerSection = true
                }
            }
            return Entry(heading: heading, displayLevel: heading.level + (peerSection ? 1 : 0))
        }
    }

    /// The note panel's outline: `entries` without the leading H1 that is the note's title
    /// (the title comes from the first heading). With no other H1, the rest moves up a level.
    static func panelEntries(for headings: [NoteHeading]) -> [Entry] {
        var all = entries(for: headings)
        guard let first = all.first, first.heading.level == 1 else { return all }
        all.removeFirst()
        guard !all.contains(where: { $0.heading.level == 1 }) else { return all }
        return all.map { Entry(heading: $0.heading, displayLevel: max(1, $0.displayLevel - 1)) }
    }

    private static func isDateHeading(_ title: String) -> Bool { dateKey(title) != nil }

    /// How a date heading is written, so a new heading can follow the note's own style.
    enum DateStyle: String, CaseIterable, Codable {
        case iso = "yyyy-MM-dd"
        case monthDayYear = "MMMM d, yyyy"
        case shortMonthDayYear = "MMM d, yyyy"
        case slashYear = "M/d/yyyy"
        case slashShortYear = "M/d/yy"
        case dotShortYear = "M.d.yy"
        /// `09.09.26`: both parts zero-padded (how Eddie titles his journal entries, 2026-10-25).
        case dotShortYearPadded = "MM.dd.yy"
        case dotYear = "M.d.yyyy"
        case dayMonthYear = "d MMMM yyyy"
        case weekdayMonthDayYear = "EEEE, MMMM d, yyyy"

        /// `day` (`yyyy-MM-dd`) written in this style; the ISO day itself when unreadable.
        func heading(for day: String) -> String {
            guard self != .iso, let date = NoteOutline.isoDay.date(from: day) else { return day }
            let formatter = NoteOutline.posixFormatter(rawValue)
            return formatter.string(from: date)
        }
    }

    /// A recognized date heading: its calendar day and, when it can be written back, its style.
    struct DateHeading: Equatable {
        let day: String
        let style: DateStyle?
    }

    /// Normalized calendar day (`yyyy-MM-dd`), also used to preserve edited import sections
    /// during backfill and to order journal and connected-note sections. Accepts ISO,
    /// `yyyy/MM/dd`, `yyyy.MM.dd`, `M/d/yy(yy)`, `M.d.yy(yy)`, `M-d-yy(yy)`, `MMMM d, yyyy`,
    /// `MMM d, yyyy` (optional period), `d MMMM yyyy`, `d MMM yyyy`, an optional leading
    /// weekday, an ordinal day and a trailing title after ` - `, ` – `, ` — `, `: ` or ` · `.
    /// Year-less `October 4` / `Oct 4` / `4 October` is the latest such day not after
    /// `today` (default now) in `calendar` (default the local one). Numeric dates need their year.
    static func dateKey(_ title: String, today: Date? = nil, calendar: Calendar? = nil) -> String? {
        dateHeading(title, today: today, calendar: calendar)?.day
    }

    /// `dateKey` for a line that is only a date: no trailing title after a separator.
    static func bareDateKey(_ line: String, today: Date? = nil, calendar: Calendar? = nil) -> String? {
        guard line.utf8.contains(where: { $0 >= 48 && $0 <= 57 }) else { return nil }
        let plain = MarkdownText.plain(line).trimmingCharacters(in: .whitespaces)
        guard (plain as NSString).length <= 160 else { return nil }
        return parseDate(plain, today: today, calendar: calendar)?.day
    }

    static func dateHeading(_ title: String, today: Date? = nil, calendar: Calendar? = nil) -> DateHeading? {
        // Every recognized form has a digit: most headings stop here, before any regex.
        guard title.utf8.contains(where: { $0 >= 48 && $0 <= 57 }) else { return nil }
        let title = MarkdownText.plain(title).trimmingCharacters(in: .whitespaces)
        let ns = title as NSString
        guard ns.length <= 160 else { return nil }
        if let found = parseDate(title, today: today, calendar: calendar) { return found }
        guard let cut = titleSeparator.firstMatch(in: title, range: NSRange(location: 0, length: ns.length)),
              cut.range.location > 0 else { return nil }
        return parseDate(ns.substring(to: cut.range.location).trimmingCharacters(in: .whitespaces), today: today, calendar: calendar)
    }

    /// The style of the note's date headings at `level` (2 unless a journal's
    /// `JournalLayout.dayLevel`): the most frequent writable one, ties going to the style
    /// of the latest day among them; ISO when there is none. `excludingISO` leaves ISO
    /// headings out of the count.
    static func dominantDateStyle(in text: String) -> DateStyle { dominantDateStyle(of: headings(in: text)) }

    static func dominantDateStyle(of headings: [NoteHeading], level: Int = 2, excludingISO: Bool = false) -> DateStyle {
        var counts: [DateStyle: Int] = [:]
        var latest: [DateStyle: String] = [:]
        for heading in headings where heading.level == level {
            guard let found = dateHeading(heading.title), let style = found.style,
                  !(excludingISO && style == .iso) else { continue }
            counts[style, default: 0] += 1
            if latest[style].map({ found.day > $0 }) ?? true { latest[style] = found.day }
        }
        return counts.keys.max { a, b in
            counts[a]! != counts[b]! ? counts[a]! < counts[b]! : latest[a]! < latest[b]!
        } ?? .iso
    }

    /// Whether a heading's whole title is an ISO day (`2026-10-03`, nothing else).
    static func isExactISODay(_ title: String) -> Bool {
        isoDate.firstMatch(in: title, range: NSRange(location: 0, length: (title as NSString).length)) != nil
    }

    /// `text` with ascending, non-overlapping `edits` applied.
    static func applying(_ edits: [(range: NSRange, replacement: String)], to text: String) -> String {
        let result = NSMutableString(string: text)
        for edit in edits.reversed() { result.replaceCharacters(in: edit.range, with: edit.replacement) }
        return result as String
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // Patterns are literals; a failure is a programming error caught by the tests.
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private static let titleSeparator = regex(#"\s+[-\u2013\u2014\u00B7]\s+|:\s+"#)
    private static let weekdayPrefix = regex(#"^([a-z]+)\.?,?\s+(.+)$"#)
    private static let isoDate = regex(#"^(\d{4})-(\d{2})-(\d{2})$"#)
    private static let yearFirst = regex(#"^(\d{4})([/.])(\d{1,2})\2(\d{1,2})$"#)
    private static let monthFirstNumeric = regex(#"^(\d{1,2})([./-])(\d{1,2})\2(\d{4}|\d{2})$"#)
    private static let monthNameFirst = regex(#"^([a-z]+)(\.)?\s+(\d{1,2})(?:st|nd|rd|th)?(?:,?\s+(\d{4}))?$"#)
    private static let dayFirst = regex(#"^(\d{1,2})(?:st|nd|rd|th)?\s+([a-z]+)(\.)?(?:,?\s+(\d{4}))?$"#)

    private static let weekdays: Set<String> = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "mon", "tue", "tues", "wed", "thu", "thur", "thurs", "fri", "sat", "sun"]
    private static let fullMonths = ["january", "february", "march", "april", "may", "june", "july",
                                     "august", "september", "october", "november", "december"]
    private static let months: [String: (month: Int, full: Bool)] = {
        var map: [String: (month: Int, full: Bool)] = [:]
        for (index, name) in fullMonths.enumerated() {
            map[name] = (index + 1, true)
            if map[String(name.prefix(3))] == nil { map[String(name.prefix(3))] = (index + 1, false) }
        }
        map["sept"] = (9, false)
        return map
    }()

    /// Strict validation: gregorian, POSIX, UTC, never lenient.
    fileprivate static func posixFormatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = format
        formatter.isLenient = false
        return formatter
    }

    fileprivate static let isoDay = posixFormatter("yyyy-MM-dd")

    private static func parseDate(_ text: String, today: Date?, calendar: Calendar?) -> DateHeading? {
        let ns = text as NSString
        let whole = NSRange(location: 0, length: ns.length)
        func group(_ match: NSTextCheckingResult, _ index: Int) -> String? {
            let range = match.range(at: index)
            return range.location == NSNotFound ? nil : ns.substring(with: range)
        }
        if let m = isoDate.firstMatch(in: text, range: whole) {
            return validated(year: Int(group(m, 1)!)!, month: Int(group(m, 2)!)!, day: Int(group(m, 3)!)!, style: .iso)
        }
        if let m = yearFirst.firstMatch(in: text, range: whole) {
            return validated(year: Int(group(m, 1)!)!, month: Int(group(m, 3)!)!, day: Int(group(m, 4)!)!, style: nil)
        }
        if let m = monthFirstNumeric.firstMatch(in: text, range: whole) {
            let separator = group(m, 2)!, yearText = group(m, 4)!
            let long = yearText.count == 4
            let padded = group(m, 1)!.count == 2 && group(m, 3)!.count == 2
            let style: DateStyle? = switch separator {
            case "/": long ? .slashYear : .slashShortYear
            case ".": long ? .dotYear : padded ? .dotShortYearPadded : .dotShortYear
            default: nil
            }
            return validated(year: fullYear(yearText), month: Int(group(m, 1)!)!, day: Int(group(m, 3)!)!, style: style)
        }
        var rest = text, weekday = false
        if let m = weekdayPrefix.firstMatch(in: text, range: whole), weekdays.contains(group(m, 1)!.lowercased()) {
            rest = group(m, 2)!
            weekday = true
        }
        let restNS = rest as NSString
        let restRange = NSRange(location: 0, length: restNS.length)
        func restGroup(_ match: NSTextCheckingResult, _ index: Int) -> String? {
            let range = match.range(at: index)
            return range.location == NSNotFound ? nil : restNS.substring(with: range)
        }
        if let m = monthNameFirst.firstMatch(in: rest, range: restRange), let month = months[restGroup(m, 1)!.lowercased()] {
            let day = Int(restGroup(m, 3)!)!
            guard let yearText = restGroup(m, 4) else {
                return yearless(month: month.month, day: day, today: today, calendar: calendar)
            }
            let style: DateStyle = weekday && month.full ? .weekdayMonthDayYear : month.full ? .monthDayYear : .shortMonthDayYear
            return validated(year: Int(yearText)!, month: month.month, day: day, style: style)
        }
        if let m = dayFirst.firstMatch(in: rest, range: restRange), let month = months[restGroup(m, 2)!.lowercased()] {
            let day = Int(restGroup(m, 1)!)!
            guard let yearText = restGroup(m, 4) else {
                return yearless(month: month.month, day: day, today: today, calendar: calendar)
            }
            return validated(year: Int(yearText)!, month: month.month, day: day, style: month.full ? .dayMonthYear : nil)
        }
        return nil
    }

    /// Two-digit years as `DateFormatter` reads `yy`: 00–49 → 2000s, 50–99 → 1900s.
    private static func fullYear(_ text: String) -> Int {
        let value = Int(text)!
        guard text.count == 2 else { return value }
        return value < 50 ? 2000 + value : 1900 + value
    }

    /// A year-less heading is this year's day when it is not after today, else last year's.
    private static func yearless(month: Int, day: Int, today: Date?, calendar: Calendar?) -> DateHeading? {
        let now = (calendar ?? .current).dateComponents([.year, .month, .day], from: today ?? Date())
        guard let year = now.year, let thisMonth = now.month, let thisDay = now.day else { return nil }
        let notAfterToday = month < thisMonth || (month == thisMonth && day <= thisDay)
        return validated(year: notAfterToday ? year : year - 1, month: month, day: day, style: nil)
    }

    private static func validated(year: Int, month: Int, day: Int, style: DateStyle?) -> DateHeading? {
        guard (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day) else { return nil }
        let key = String(format: "%04d-%02d-%02d", year, month, day)
        return isoDay.date(from: key) == nil ? nil : DateHeading(day: key, style: style)
    }

    static func headings(in text: String) -> [NoteHeading] {
        let source = text as NSString
        var headings: [NoteHeading] = []
        var lineStart = 0
        var fence: (marker: unichar, length: Int)?

        while lineStart < source.length {
            var nextLine = 0
            var end = 0
            source.getLineStart(nil, end: &nextLine, contentsEnd: &end,
                                for: NSRange(location: lineStart, length: 0))
            defer { lineStart = nextLine }

            var start = lineStart
            while start < end && source.character(at: start) == 32 { start += 1 }
            guard start - lineStart <= 3, start < end else { continue }
            let first = source.character(at: start)

            if first == 96 || first == 126 {
                var markerEnd = start
                while markerEnd < end && source.character(at: markerEnd) == first { markerEnd += 1 }
                let length = markerEnd - start
                if let open = fence {
                    if first == open.marker && length >= open.length &&
                        (markerEnd..<end).allSatisfy({ isSpace(source.character(at: $0)) }) {
                        fence = nil
                    }
                } else if length >= 3 && (first != 96 ||
                    !(markerEnd..<end).contains(where: { source.character(at: $0) == 96 })) {
                    fence = (first, length)
                }
                continue
            }
            guard fence == nil, first == 35 else { continue }

            var titleStart = start
            while titleStart < end && source.character(at: titleStart) == 35 { titleStart += 1 }
            let level = titleStart - start
            guard level <= 6, titleStart < end, isSpace(source.character(at: titleStart)) else { continue }
            while titleStart < end && isSpace(source.character(at: titleStart)) { titleStart += 1 }

            var titleEnd = end
            while titleEnd > titleStart && isSpace(source.character(at: titleEnd - 1)) { titleEnd -= 1 }
            var closingStart = titleEnd
            while closingStart > titleStart && source.character(at: closingStart - 1) == 35 { closingStart -= 1 }
            if closingStart < titleEnd && (closingStart == titleStart || isSpace(source.character(at: closingStart - 1))) {
                titleEnd = closingStart
                while titleEnd > titleStart && isSpace(source.character(at: titleEnd - 1)) { titleEnd -= 1 }
            }
            guard titleEnd > titleStart else { continue }
            let title = source.substring(with: NSRange(location: titleStart, length: titleEnd - titleStart))
            headings.append(NoteHeading(level: level, title: title, location: titleStart))
        }
        return headings
    }

    private static func isSpace(_ character: unichar) -> Bool {
        character == 32 || character == 9
    }
}
