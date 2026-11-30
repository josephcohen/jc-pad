import Foundation

/// One title style for every daily journal entry (Eddie, 2026-10-25: "format the titles so that
/// all the titles are the same"): each entry's title becomes its day written in the journal's
/// date style, as a level-one heading on the first line. Pure text rules here;
/// `AppModel.unifyJournalTitles` applies them through the store.
enum JournalEntryTitles {
    struct Result: Equatable { var retitled = 0; var entries = 0 }

    /// `text` with its title set to `day` in `style`, or nil when nothing should change: the
    /// title is already right, or the note starts with a heading that is not a date (a titled
    /// entry keeps its title). A bare date heading of any level or style is replaced; a note with
    /// no heading at the top gets one.
    static func retitled(_ text: String, day: String, style: NoteOutline.DateStyle) -> String? {
        let title = "# " + style.heading(for: day)
        let lines = text.components(separatedBy: "\n")
        guard let index = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else {
            return title + "\n\n" + text
        }
        let first = lines[index]
        if let match = first.range(of: #"^\s{0,3}#{1,6}\s+"#, options: .regularExpression) {
            let heading = String(first[match.upperBound...]).trimmingCharacters(in: .whitespaces)
            guard NoteOutline.bareDateKey(heading) != nil else { return nil }
            guard first != title else { return nil }
            var out = lines
            out[index] = title
            return out.joined(separator: "\n")
        }
        return title + "\n\n" + text
    }

    /// The day an entry stands for: the journal's own record, else its dated file name.
    static func day(of path: String, days: [String: String]) -> String? {
        if let day = days.first(where: { $0.value == path })?.key { return day }
        return NoteDates.named(path: path).map { WrittenDate.day($0) }
    }
}

