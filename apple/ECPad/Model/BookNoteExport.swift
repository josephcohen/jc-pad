import Foundation

/// "Create Note from Highlights": a book's highlights and margin notes as blocks of an ordinary
/// EC Pad note (plain Markdown), in reading order, only what is not in the note yet. The note
/// itself (heading, author, appending) is `HighlightNotes`', shared with highlights saved
/// automatically. Pure (the caller writes files and pictures); tested in `BookNoteExportTests`.
enum BookNoteExport {
    /// One thing to write: a highlight, a typed note, or handwriting (its picture's file name).
    enum Item: Equatable {
        case quote(id: String, text: String, chapter: String?, date: Date)
        case note(id: String, text: String, chapter: String?, date: Date)
        case ink(id: String, image: String, chapter: String?, date: Date)

        var id: String {
            switch self {
            case .quote(let id, _, _, _), .note(let id, _, _, _), .ink(let id, _, _, _): id
            }
        }
    }

    /// What has not been written yet, in reading order (spine, then place in the text); a
    /// handwritten note needs its picture's name from `imageName`.
    static func pending(_ state: BookState, imageName: (BookMarginNote) -> String?) -> [Item] {
        let done = Set(state.note?.exported ?? [])
        var entries: [(spine: Int, start: Int, order: Int, item: Item)] = []
        for highlight in state.highlights where !done.contains(highlight.id) {
            entries.append((highlight.anchor.spine, highlight.anchor.start, 0,
                            .quote(id: highlight.id, text: highlight.anchor.quote, chapter: highlight.chapter, date: highlight.created)))
        }
        for note in state.marginNotes where !done.contains(note.id) {
            if let text = note.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                entries.append((note.anchor.spine, note.anchor.start, 1, .note(id: note.id, text: text, chapter: note.chapter, date: note.modified)))
            } else if note.hasInk, let image = imageName(note) {
                entries.append((note.anchor.spine, note.anchor.start, 1, .ink(id: note.id, image: image, chapter: note.chapter, date: note.modified)))
            }
        }
        return entries.sorted { ($0.spine, $0.start, $0.order) < ($1.spine, $1.start, $1.order) }.map(\.item)
    }

    /// One item as Markdown, ending with a newline.
    static func block(_ item: Item, dateStyle: (Date) -> String = defaultDate) -> String {
        switch item {
        case .quote(_, let text, let chapter, let date):
            let lines = text.components(separatedBy: .newlines).map { "> \($0)" }.joined(separator: "\n")
            return "\(lines)\n>\n> — \(attribution(chapter, date, dateStyle))\n"
        case .note(_, let text, let chapter, let date):
            return "\(text)\n\n*Margin note · \(attribution(chapter, date, dateStyle))*\n"
        case .ink(_, let image, let chapter, let date):
            return "![Handwritten margin note](\(image))\n\n*Margin note · \(attribution(chapter, date, dateStyle))*\n"
        }
    }

    private static func attribution(_ chapter: String?, _ date: Date, _ dateStyle: (Date) -> String) -> String {
        [chapter.map(escaped), dateStyle(date)].compactMap { $0 }.joined(separator: " · ")
    }

    /// Markdown emphasis markers in a name would end its italics early.
    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "*", with: "\\*").replacingOccurrences(of: "_", with: "\\_")
    }

    static func defaultDate(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .omitted) }
}
