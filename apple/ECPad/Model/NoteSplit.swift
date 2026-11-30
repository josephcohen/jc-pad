import Foundation

/// A byte-exact plan for turning one master note into ordinary notes: one per day for a journal
/// or any note with date headings (a repeated day combines), else one per heading at the first
/// level with two. The parser only identifies ranges; opening a preview never touches the library.
struct NoteSplitPlan: Equatable, Sendable {
    struct Entry: Identifiable, Equatable, Sendable {
        let id: String
        let byteRanges: [Range<Int>]
        let exactData: Data
        let day: String?
        let title: String
        let firstLine: String
        let wordCount: Int

        var exactText: String { String(decoding: exactData, as: UTF8.self) }
    }

    let sourceData: Data
    let preambleRange: Range<Int>
    let entries: [Entry]
    let headingLevel: Int?

    var splitsByDate: Bool { entries.allSatisfy { $0.day != nil } }

    var preambleText: String { String(decoding: sourceData[preambleRange], as: UTF8.self) }

    /// The split journal's dominant writable date style. Plain date lines and Markdown date
    /// headings both participate; a journal without a writable style uses the owner's requested
    /// long weekday form for future daily notes.
    var dateStyle: NoteOutline.DateStyle {
        if let headingLevel {
            return NoteOutline.dominantDateStyle(
                of: NoteOutline.headings(in: String(decoding: sourceData, as: UTF8.self)),
                level: headingLevel
            )
        }
        var counts: [NoteOutline.DateStyle: Int] = [:]
        for entry in entries {
            let first = entry.exactText.components(separatedBy: .newlines).first?
                .trimmingCharacters(in: .whitespaces) ?? ""
            let candidate = first.hasPrefix("#")
                ? String(first.drop(while: { $0 == "#" })).trimmingCharacters(in: .whitespaces)
                : first
            if let style = NoteOutline.dateHeading(candidate)?.style { counts[style, default: 0] += 1 }
        }
        return counts.max { a, b in a.value == b.value ? a.key.rawValue > b.key.rawValue : a.value < b.value }?.key
            ?? .weekdayMonthDayYear
    }

    static func make(data: Data, isJournal: Bool = false, now: Date = Date(), calendar: Calendar = .current) -> NoteSplitPlan? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let ns = text as NSString
        let headings = NoteOutline.headings(in: text)
        let chosen = (1...3).first { level in headings.lazy.filter { $0.level == level }.prefix(2).count >= 2 }

        struct Boundary {
            let index: String.Index
            let heading: NoteHeading?
            let day: String?
            let line: String
        }

        // A journal splits by day: dates win over topic headings at every level, using the
        // journal's own parser (yearless dates, trailing titles). Topic headings stay inside
        // their day. Ordinary notes without dates keep the split by heading.
        let dateHeadings: [Boundary] = headings.compactMap { heading in
            guard let day = NoteOutline.dateKey(heading.title, today: now, calendar: calendar),
                  let range = Range(ns.lineRange(for: NSRange(location: heading.location, length: 0)), in: text) else { return nil }
            return Boundary(index: range.lowerBound, heading: heading, day: day, line: heading.title)
        }
        // Plain date lines. Beside date headings only a line that is just a date counts, so a
        // sentence that opens with a date ("October 3, 2026: the beach") stays in its day.
        var dateLines: [Boundary] = []
        var start = 0
        var fence: (marker: Character, count: Int)?
        while start < ns.length {
            let range = ns.lineRange(for: NSRange(location: start, length: 0))
            let raw = ns.substring(with: range).trimmingCharacters(in: .newlines)
            let candidate = raw.trimmingCharacters(in: .whitespaces)
            let marker = candidate.first
            let count = candidate.prefix(while: { $0 == marker }).count
            if (marker == "`" || marker == "~"), count >= 3 {
                if let open = fence {
                    if marker == open.marker, count >= open.count,
                       candidate.dropFirst(count).trimmingCharacters(in: .whitespaces).isEmpty { fence = nil }
                } else { fence = (marker!, count) }
            } else if fence == nil, candidate.first.map({ $0.isLetter || $0.isNumber }) == true,
                      !raw.hasPrefix("    "), !raw.hasPrefix("\t"),
                      let day = dateHeadings.isEmpty ? NoteOutline.dateKey(candidate, today: now, calendar: calendar)
                                                     : NoteOutline.bareDateKey(candidate, today: now, calendar: calendar),
                      let swiftRange = Range(range, in: text) {
                dateLines.append(Boundary(index: swiftRange.lowerBound, heading: nil, day: day, line: candidate))
            }
            start = NSMaxRange(range)
        }
        let dated = dateHeadings + dateLines
        let boundaries: [Boundary]
        let headingLevel: Int?
        if isJournal || !dateHeadings.isEmpty || Set(dateLines.compactMap(\.day)).count >= 2 {
            boundaries = dated.sorted { $0.index < $1.index }
            let levels = Set(dateHeadings.compactMap { $0.heading?.level })
            headingLevel = levels.count == 1 && dateLines.isEmpty ? levels.first : nil
        } else if let chosen {
            boundaries = headings.filter { $0.level == chosen }.compactMap { heading in
                guard let range = Range(ns.lineRange(for: NSRange(location: heading.location, length: 0)), in: text) else { return nil }
                return Boundary(index: range.lowerBound, heading: heading, day: nil, line: heading.title)
            }
            headingLevel = chosen
        } else { return nil }
        guard boundaries.count >= 2 else { return nil }

        func byteOffset(_ index: String.Index) -> Int { text.utf8.distance(from: text.utf8.startIndex, to: index) }
        func visibleLine(after boundary: Boundary, before end: String.Index) -> String {
            var cursor = text[boundary.index..<end].startIndex
            var skippedBoundary = false
            while cursor < end {
                let tail = text[cursor..<end]
                let newline = tail.firstIndex(where: \.isNewline) ?? end
                let line = String(text[cursor..<newline]).trimmingCharacters(in: .whitespacesAndNewlines)
                var next = newline
                while next < end, text[next].isNewline { next = text.index(after: next) }
                cursor = next
                if !skippedBoundary { skippedBoundary = true; continue }
                if boundary.day != nil, line.hasPrefix("#") { continue }
                let plain = MarkdownText.plain(line)
                if !plain.isEmpty { return plain }
            }
            return ""
        }
        func fallbackTitle(day: String?, firstLine: String) -> String {
            let prefix = day ?? "Note"
            let words = firstLine.split(whereSeparator: \.isWhitespace).prefix(8).joined(separator: " ")
            return String((words.isEmpty ? prefix : prefix + " " + words).prefix(120))
        }

        var entries: [Entry] = []
        for index in boundaries.indices {
            let boundary = boundaries[index]
            let end = index + 1 < boundaries.count ? boundaries[index + 1].index : text.endIndex
            let lower = byteOffset(boundary.index)
            let upper = byteOffset(end)
            let range = lower..<upper
            let exact = data.subdata(in: range)
            let first = visibleLine(after: boundary, before: end)
            let headingTitle = boundary.heading.map { MarkdownText.plain($0.title) }
            let dateLineTitle = boundary.heading == nil && boundary.day != nil ? boundary.line : nil
            let title = boundary.day ?? (headingTitle?.isEmpty == false ? String(headingTitle!.prefix(120))
                : dateLineTitle.map { String($0.prefix(120)) } ?? fallbackTitle(day: boundary.day, firstLine: first))
            entries.append(Entry(id: GranolaLedger.hash("\(lower):\(upper):" + exact.base64EncodedString()),
                                 byteRanges: [range], exactData: exact, day: boundary.day, title: title,
                                 firstLine: first, wordCount: MarkdownText.stats(String(decoding: exact, as: UTF8.self)).words))
        }
        // A day repeated later in the document still produces one note. Preserve every
        // source byte, including repeated date headings, in its original order within that day.
        var grouped: [Entry] = []
        for entry in entries {
            if let day = entry.day, let index = grouped.firstIndex(where: { $0.day == day }) {
                let old = grouped[index]
                let data = old.exactData + entry.exactData
                grouped[index] = Entry(id: GranolaLedger.hash(old.id + entry.id),
                    byteRanges: old.byteRanges + entry.byteRanges, exactData: data, day: day,
                    title: day, firstLine: old.firstLine.isEmpty ? entry.firstLine : old.firstLine,
                    wordCount: old.wordCount + entry.wordCount)
            } else { grouped.append(entry) }
        }
        guard grouped.count >= 2 else { return nil }
        return NoteSplitPlan(sourceData: data, preambleRange: 0..<byteOffset(boundaries[0].index),
                             entries: grouped, headingLevel: headingLevel)
    }
}

enum NoteSplitError: LocalizedError {
    case sourceChanged, noEntries, verificationFailed(String), undoConflict(String)

    var errorDescription: String? {
        switch self {
        case .sourceChanged: "The note changed after the preview. Open Split into Notes again."
        case .noEntries: "Select at least one entry to split."
        case .verificationFailed(let name): "EC Pad could not verify \(name). The master note was kept."
        case .undoConflict(let name): "Undo kept \(name) because it changed after the split."
        }
    }
}

struct NoteSplitResult: Sendable {
    struct Created: Sendable {
        let path: String
        let data: Data
        let date: Date?
        /// A pre-existing daily note was reused; Undo restores these bytes instead of deleting it.
        var originalData: Data? = nil
    }
    struct ProjectChange: Sendable {
        let path: String
        let original: Data
        let replacement: Data
    }
    let sourcePath: String
    let sourceGroup: String
    let sourceData: Data
    let trashedPath: String
    let created: [Created]
    let projects: [ProjectChange]
}

/// Journal-specific preparation, source-to-result mapping and undo around the generic file split.
@MainActor
enum JournalSplitCoordinator {
    struct Preparation {
        let before: JournalDesignation
        let folder: String
        let existingDays: [String: String]
        let dateStyle: NoteOutline.DateStyle
    }

    static func prepare(journal: JournalNote?, sourcePath: String, plan: NoteSplitPlan) -> Preparation? {
        guard let journal, plan.splitsByDate else { return nil }
        return Preparation(before: journal.designation,
                           folder: journal.dailyFolder ?? (sourcePath as NSString).deletingLastPathComponent,
                           existingDays: journal.daily?.days.filter { $0.value != sourcePath } ?? [:],
                           dateStyle: journal.dailyDateStyle ?? plan.dateStyle)
    }

    static func commit(_ preparation: Preparation, result: NoteSplitResult, plan: NoteSplitPlan,
                       selected: Set<String>, journal: JournalNote, store: LibraryStore) throws -> [String: String] {
        var days = preparation.existingDays
        let entries = plan.entries.filter { selected.contains($0.id) }
        for (entry, created) in zip(entries, result.created) {
            if let day = entry.day { days[day] = created.path }
        }
        do {
            let sources = journal.legacyPaths.union(journal.path.map { [$0] } ?? []).subtracting([result.sourcePath])
            try journal.makeDaily(folder: preparation.folder, dateStyle: preparation.dateStyle, days: days, sources: sources)
            return days
        } catch {
            try? store.undoSplit(result)
            throw error
        }
    }

    static func restore(_ designation: JournalDesignation, journal: JournalNote) throws {
        try journal.restore(path: designation.path, daily: designation.daily)
    }
}

struct NoteSplitPreview: Identifiable, Sendable {
    let id = UUID()
    let sourcePath: String
    let sourceTitle: String
    let plan: NoteSplitPlan?
    var selected: Set<String>
}

/// The quiet split offer is deliberately conservative: a long note with at least three dated
/// entries. Ordinary non-date heading collections still remain available from the note menu.
enum NoteSplitSuggestion {
    static let minimumWords = 1_500
    static let minimumEntries = 3

    static func entryCount(data: Data, wordCount: Int, now: Date = Date(), calendar: Calendar = .current) -> Int? {
        guard wordCount >= minimumWords,
              let plan = NoteSplitPlan.make(data: data, now: now, calendar: calendar) else { return nil }
        let dated = plan.entries.filter { $0.day != nil }.count
        return dated >= minimumEntries ? dated : nil
    }
}

/// Per-library app state for the offer. Markdown stays untouched: generated split notes never
/// offer another split, and closing the offer is remembered for that source path.
@MainActor
struct NoteSplitSuggestionState {
    static let fileName = "split-suggestions.json"
    private var dismissedLedger: NotePathLedger?
    private var generatedLedger: NotePathLedger?
    var dismissed: Set<String> { dismissedLedger?.paths ?? [] }
    var generated: Set<String> { generatedLedger?.paths ?? [] }

    init() {
        dismissedLedger = nil
        generatedLedger = nil
    }

    private init(dismissedLedger: NotePathLedger, generatedLedger: NotePathLedger) {
        self.dismissedLedger = dismissedLedger
        self.generatedLedger = generatedLedger
    }

    static func load(_ url: URL) -> Self {
        let dismissed = NotePathLedger(url: ledgerURL(url, suffix: "dismissed"))
        let generated = NotePathLedger(url: ledgerURL(url, suffix: "generated"))
        if let data = try? MaterializedFile.read(url), let legacy = try? JSONDecoder().decode(Legacy.self, from: data) {
            do {
                for path in legacy.dismissed { try dismissed.set(path, written: true) }
                for path in legacy.generated { try generated.set(path, written: true) }
                try FileManager.default.removeItem(at: url)
            } catch {
                // Keep the old file so the migration retries without losing either set.
            }
        }
        return Self(dismissedLedger: dismissed, generatedLedger: generated)
    }

    mutating func dismiss(_ path: String, savingTo url: URL) throws {
        ensureLedgers(url)
        try dismissedLedger?.set(path, written: true)
    }

    mutating func markGenerated(_ paths: [String], savingTo url: URL) throws {
        ensureLedgers(url)
        for path in paths { try generatedLedger?.set(path, written: true) }
    }

    mutating func unmarkGenerated(_ paths: [String], savingTo url: URL) throws {
        ensureLedgers(url)
        for path in paths { try generatedLedger?.set(path, written: false) }
    }

    mutating func remap(from: String, to: String, descendants: Bool, savingTo url: URL) throws {
        ensureLedgers(url)
        try dismissedLedger?.remap(from: from, to: to, descendants: descendants)
        try generatedLedger?.remap(from: from, to: to, descendants: descendants)
    }

    mutating func clearTrash(savingTo url: URL) throws {
        ensureLedgers(url)
        try dismissedLedger?.clearTrash()
        try generatedLedger?.clearTrash()
    }

    private mutating func ensureLedgers(_ url: URL) {
        if dismissedLedger == nil { dismissedLedger = NotePathLedger(url: Self.ledgerURL(url, suffix: "dismissed")) }
        if generatedLedger == nil { generatedLedger = NotePathLedger(url: Self.ledgerURL(url, suffix: "generated")) }
    }

    private static func ledgerURL(_ legacy: URL, suffix: String) -> URL {
        legacy.deletingPathExtension().appendingPathExtension(suffix).appendingPathExtension("json")
    }

    private struct Legacy: Codable {
        var dismissed: Set<String> = []
        var generated: Set<String> = []
    }
}
