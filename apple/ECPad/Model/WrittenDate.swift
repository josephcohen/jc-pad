import Foundation

/// When a passage was written, as a calendar day (`yyyy-MM-dd`). Precedence:
/// 1. the date heading it sits under (`NoteOutline.dateKey`: any level, any recognized format);
///    a day runs until the next date heading or a heading shallower than it, so peer headings
///    inside a day (older notes) stay in that day, as in the Contents outline;
/// 2. else a date in the note's first line or title;
/// 3. else the file's creation date, else its modification date.
/// Pure: derived from the text and file dates, never written into notes.
enum WrittenDate {
    /// From `location` (UTF-16 line start of a heading) on, text belongs to `day`
    /// (nil: no day heading in effect, so the note's own date applies).
    struct Mark: Equatable, Sendable {
        let location: Int
        let day: String?
    }

    /// Where days start and end in `text`, in document order. Fenced code never counts.
    static func marks(in text: String, today: Date? = nil) -> [Mark] {
        let source = text as NSString
        var marks: [Mark] = []
        var level: Int?
        for heading in NoteOutline.headings(in: text) {
            let lineStart = source.lineRange(for: NSRange(location: heading.location, length: 0)).location
            if let day = NoteOutline.dateKey(heading.title, today: today) {
                marks.append(Mark(location: lineStart, day: day))
                level = heading.level
            } else if let current = level, heading.level < current {
                marks.append(Mark(location: lineStart, day: nil))
                level = nil
            }
        }
        return marks
    }

    /// The note's own date: a date in its first nonblank line or its title, else the file's
    /// creation date, else its modification date (local calendar day).
    static func noteDay(text: String, title: String, created: Date?, modified: Date,
                        today: Date? = nil, timeZone: TimeZone = .current) -> String {
        let firstLine = text.split(whereSeparator: \.isNewline)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
        let stripped = firstLine.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
        if let day = NoteOutline.dateKey(stripped, today: today) ?? NoteOutline.dateKey(title, today: today) { return day }
        return day(created ?? modified, timeZone)
    }

    /// The day in effect at `location` (UTF-16), or `fallback` outside every day.
    static func day(at location: Int, marks: [Mark], fallback: String) -> String {
        var current: String?
        for mark in marks {
            guard mark.location <= location else { break }
            current = mark.day
        }
        return current ?? fallback
    }

    /// `[start, end)` (UTF-16) cut where the day changes: (offset from `start`, day) runs, the first at 0.
    static func runs(from start: Int, to end: Int, marks: [Mark], fallback: String) -> [AIChunk.DayRun] {
        var runs = [AIChunk.DayRun(offset: 0, day: day(at: start, marks: marks, fallback: fallback))]
        for mark in marks where mark.location > start && mark.location < end {
            let day = mark.day ?? fallback
            if runs.last?.day == day { continue }
            runs.append(AIChunk.DayRun(offset: mark.location - start, day: day))
        }
        return runs
    }

    /// A passage's one date: the day of its first line that is neither blank nor a heading
    /// (so a title or date heading at the top of a passage gives way to the day its text is in);
    /// the first run's day when it has no such line.
    static func passageDay(_ text: String, runs: [AIChunk.DayRun]) -> String? {
        let source = text as NSString
        var lineStart = 0
        while lineStart < source.length {
            let line = source.lineRange(for: NSRange(location: lineStart, length: 0))
            let content = source.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines)
            if !content.isEmpty && !content.hasPrefix("#") {
                return runs.last { $0.offset <= lineStart }?.day
            }
            lineStart = NSMaxRange(line)
        }
        return runs.first?.day
    }

    /// `yyyy-MM-dd` in `timeZone`.
    static func day(_ date: Date, _ timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 1, c.month ?? 1, c.day ?? 1)
    }

    /// `yyyy-MM` of a day.
    static func month(_ day: String) -> String { String(day.prefix(7)) }

    /// "Oct 5, 2026" for a `yyyy-MM-dd` day (the day itself when unreadable).
    static func display(_ day: String) -> String {
        guard let date = parse(day) else { return day }
        return displayFormatter.string(from: date)
    }

    /// Midnight UTC of a `yyyy-MM-dd` day.
    static func parse(_ day: String) -> Date? { isoFormatter.date(from: day) }

    /// The `yyyy-MM-dd` day `days` after `day` (before, when negative); nil when unreadable.
    static func day(byAdding days: Int, to day: String) -> String? {
        guard let date = parse(day) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(byAdding: .day, value: days, to: date).map { Self.day($0, calendar.timeZone) }
    }

    private static let isoFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd"
        f.isLenient = false
        return f
    }()
    private static let displayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "MMM d, yyyy"
        return f
    }()
}
