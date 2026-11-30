import Foundation

/// How a journal lays out its days: the heading level of its date headings. A journal
/// may write `## 10.4.26`, or `### 10.4.26` under an H1 title and `## October 2026`
/// month headings. Legacy day passages run to the next date heading, retaining topic sections. Pure.
struct JournalLayout: Equatable {
    /// The level used by the most date headings (`NoteOutline.dateKey`),
    /// ties going to the shallowest; 2 when there are none.
    let dayLevel: Int
    var titleLevel: Int { dayLevel + 1 }
    var dayMarker: String { Self.marker(dayLevel) }
    var titleMarker: String { Self.marker(titleLevel) }

    /// Ordinary connected notes and an undated journal: `## date`, `### title`.
    static let standard = JournalLayout(dayLevel: 2)

    init(dayLevel: Int) { self.dayLevel = dayLevel }

    init(text: String) { self = Self.scan(NoteOutline.headings(in: text)).layout }

    /// `#` repeated `level` times and a space.
    static func marker(_ level: Int) -> String { String(repeating: "#", count: level) + " " }

    /// The layout and its day headings (index into `headings`, `yyyy-MM-dd`) in document
    /// order, reading each heading's date once.
    static func scan(_ headings: [NoteHeading]) -> (layout: JournalLayout, days: [(index: Int, day: String)]) {
        var dated: [(index: Int, level: Int, day: String)] = []
        var counts: [Int: Int] = [:]
        for (index, heading) in headings.enumerated() {
            guard let day = NoteOutline.dateKey(heading.title) else { continue }
            dated.append((index, heading.level, day))
            counts[heading.level, default: 0] += 1
        }
        let level = counts.max { a, b in a.value != b.value ? a.value < b.value : a.key > b.key }?.key ?? 2
        return (JournalLayout(dayLevel: level), dated.map { ($0.index, $0.day) })
    }

    /// Topic headings belong to the day even when they are peers or shallower.
    static func dayEnd(after index: Int, in headings: [NoteHeading], source: NSString) -> Int {
        headings[(index + 1)...].first(where: { NoteOutline.dateKey($0.title) != nil })
            .map { source.lineRange(for: NSRange(location: $0.location, length: 0)).location } ?? source.length
    }

    /// The UTF-16 offset where the section of `headings[index]` ends: the line start of the
    /// next heading at `level` or above, else the end of the text.
    static func sectionEnd(after index: Int, level: Int, in headings: [NoteHeading], source: NSString) -> Int {
        headings[(index + 1)...].first(where: { $0.level <= level })
            .map { source.lineRange(for: NSRange(location: $0.location, length: 0)).location } ?? source.length
    }

}
