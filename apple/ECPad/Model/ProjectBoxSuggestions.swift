import Foundation

/// One row under the project page's box: what Return (or a click) does with the typed text.
struct ProjectBoxSuggestion: Identifiable, Equatable {
    enum Action: Equatable {
        /// Opens the Draft pane on the project with the text as its brief, and starts it.
        case draft(String)
        /// Adds an http(s) page as material.
        case addLink(String)
        /// Links a library note from elsewhere (its path).
        case addNote(String)
        /// Links a synced Granola meeting (its note's path).
        case addMeeting(String)
        /// Asks Claude about the project.
        case ask(String)
        /// The one-click pickers, offered while the field is empty.
        case browseNotes, browseMeetings
    }

    var action: Action
    var title: String
    var id: String { title }
}

/// The project page's box (pure, tested): what the typed text can do, in order, at most
/// `maxRows`, the first being Return's default. A web address adds the page; text that starts
/// a note's title (or one of its words) links that note; text that starts a meeting's title links
/// the meeting; “write …” / “draft …” offers a draft first; asking Claude is always offered (last,
/// or first when nothing else matches). With the field empty: Browse notes… / Browse meetings….
enum ProjectBox {
    static let maxRows = 5
    static let maxNotes = 3
    static let maxMeetings = 3

    /// A meeting the box can link: its note's path, title and date (`GranolaLedger.linkable`).
    struct Meeting: Equatable {
        var path: String
        var title: String
        var date: Date
    }

    static func suggestions(for raw: String, notes: [SheetMeta], meetings: [Meeting], folder: String, linked: Set<String>,
                            canDraft: Bool, now: Date = Date(), calendar: Calendar = .current) -> [ProjectBoxSuggestion] {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return [ProjectBoxSuggestion(action: .browseNotes, title: "Browse notes…"),
                    ProjectBoxSuggestion(action: .browseMeetings, title: "Browse meetings…")]
        }
        var rows: [ProjectBoxSuggestion] = []
        if canDraft, isDraftRequest(text) {
            rows.append(ProjectBoxSuggestion(action: .draft(text), title: "Draft: " + text))
        }
        if let url = ProjectLinks.webURL(text) {
            rows.append(ProjectBoxSuggestion(action: .addLink(url), title: "Add link " + ProjectLinks.webTitle(url)))
        } else {
            let matching = notes.filter { sheet in
                !sheet.isTrashed && !sheet.path.hasPrefix(folder + "/") && !sheet.path.hasPrefix(GranolaSync.rootFolder + "/")
                    && !linked.contains(sheet.path) && matches(text, title: sheet.title)
            }
            // Titles that start with the text first, then the rest, each newest first (the snapshot's order).
            let starts = matching.filter { $0.title.range(of: text, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil }
            let noteRows = (starts + matching.filter { sheet in !starts.contains { $0.path == sheet.path } }).prefix(maxNotes)
            rows += noteRows.map { ProjectBoxSuggestion(action: .addNote($0.path), title: "Add note “\($0.title)”") }
            let meetingRows = meetings.filter { !linked.contains($0.path) && matches(text, title: $0.title) }
                .sorted { $0.date > $1.date }.prefix(maxMeetings)
            rows += meetingRows.map {
                ProjectBoxSuggestion(action: .addMeeting($0.path),
                                     title: "Add meeting “\($0.title)” · " + NoteDates.short($0.date, now: now, calendar: calendar))
            }
        }
        rows = Array(rows.prefix(maxRows - 1))
        rows.append(ProjectBoxSuggestion(action: .ask(text), title: "Ask Claude: " + text))
        return rows
    }

    /// The first word is “write” or “draft” (any case).
    static func isDraftRequest(_ text: String) -> Bool {
        let first = text.split(whereSeparator: { $0.isWhitespace || $0.isPunctuation }).first.map { $0.lowercased() }
        return first == "write" || first == "draft"
    }

    /// `text` begins the title, or the title from one of its words on (case- and diacritic-insensitive).
    static func matches(_ text: String, title: String) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .anchored]
        var start = title.startIndex
        while start < title.endIndex {
            if title.range(of: text, options: options, range: start..<title.endIndex) != nil { return true }
            // The next word: past this one, then past the separators after it.
            guard let gap = title[start...].firstIndex(where: isSeparator),
                  let next = title[gap...].firstIndex(where: { !isSeparator($0) }) else { return false }
            start = next
        }
        return false
    }

    private static func isSeparator(_ c: Character) -> Bool { c.isWhitespace || "-_(/".contains(c) }
}
