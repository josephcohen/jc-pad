// The Changelog screen's three sections, worked out from the feedback list and the bundled
// builds. Ported from Panther's ChangelogSections; dates are Dates here, not strings.
import Foundation

/// Feedback and shipped builds, sorted into the Changelog's three sections.
/// - Needs your answer: `needs_input`, newest first.
/// - Upcoming: `in_progress`, then `planned`, then `new` (then any status this version does not
///   know), newest first within each.
/// - Done: every build in `builds` and every `done` or `wont_do` item, by day, newest first; on
///   the same day a build comes before feedback. A `done` item whose note mentions "Build N" for
///   a build in `builds` is filed under that build instead of standing on its own.
public struct ChangelogSections: Equatable, Sendable {
    public enum DoneRow: Equatable, Identifiable, Sendable {
        /// A shipped build with the finished feedback it carried.
        case build(ChangelogBuild, items: [FeedbackItem])
        case feedback(FeedbackItem)

        public var id: String {
            switch self {
            case .build(let entry, _): return "build-\(entry.build)"
            case .feedback(let item): return "feedback-\(item.id)"
            }
        }
    }

    public var needsAnswer: [FeedbackItem]
    public var upcoming: [FeedbackItem]
    public var done: [DoneRow]

    public init(items: [FeedbackItem], builds: [ChangelogBuild]) {
        needsAnswer = items.filter { $0.status == "needs_input" }.sorted(by: Self.newestFirst)
        upcoming = items
            .filter { !["needs_input", "done", "wont_do"].contains($0.status) }
            .sorted { a, b in
                let ra = Self.upcomingOrder(a.status), rb = Self.upcomingOrder(b.status)
                if ra != rb { return ra < rb }
                return Self.newestFirst(a, b)
            }

        let known = Set(builds.map(\.build))
        var tied: [Int: [FeedbackItem]] = [:]
        var loose: [FeedbackItem] = []
        for item in items.filter({ $0.status == "done" || $0.status == "wont_do" }).sorted(by: Self.newestFirst) {
            let build = item.status == "done"
                ? Self.buildsMentioned(in: item.resolution).first(where: { known.contains($0) })
                : nil
            if let build { tied[build, default: []].append(item) } else { loose.append(item) }
        }

        struct Row {
            let day: String
            /// Builds (0) before feedback (1) on the same day.
            let order: Int
            /// Larger first: the later build, or the newer item.
            let key: String
            let row: DoneRow
        }
        var rows: [Row] = []
        for entry in builds {
            rows.append(Row(day: entry.date, order: 0, key: SelfDriveJSON.pad(entry.build, 12),
                            row: .build(entry, items: tied[entry.build] ?? [])))
        }
        for item in loose {
            let stamp = SelfDriveJSON.pad(Int(item.createdAt.timeIntervalSince1970 * 1000), 16)
            rows.append(Row(day: SelfDriveJSON.day(of: item.createdAt), order: 1, key: stamp + item.id, row: .feedback(item)))
        }
        rows.sort { a, b in
            if a.day != b.day { return a.day > b.day }
            if a.order != b.order { return a.order < b.order }
            return a.key > b.key
        }
        done = rows.map(\.row)
    }

    public var isEmpty: Bool { needsAnswer.isEmpty && upcoming.isEmpty && done.isEmpty }

    private static func newestFirst(_ a: FeedbackItem, _ b: FeedbackItem) -> Bool {
        if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
        return a.id > b.id
    }

    private static func upcomingOrder(_ status: String) -> Int {
        switch status {
        case "in_progress": return 0
        case "planned": return 1
        case "new": return 2
        default: return 3
        }
    }

    /// Build numbers a note mentions as "Build 14" or "build 14", in the order they appear.
    /// ("rebuild 14", "builds 14" and "build14" are not mentions.)
    public static func buildsMentioned(in note: String?) -> [Int] {
        guard let note else { return [] }
        let chars = Array(note)
        let word = 5 // "build"
        var found: [Int] = []
        var i = 0
        while i + word < chars.count {
            let before: Character = i > 0 ? chars[i - 1] : " "
            let startsWord = !(before.isASCII && (before.isLetter || before.isNumber))
            if startsWord, String(chars[i..<(i + word)]).lowercased() == "build" {
                var j = i + word
                let gap = j
                while j < chars.count, chars[j].isWhitespace { j += 1 }
                var digits = ""
                if j > gap {
                    while j < chars.count, digits.count < 9, chars[j].isASCII, chars[j].isNumber {
                        digits.append(chars[j])
                        j += 1
                    }
                }
                if let number = Int(digits) {
                    found.append(number)
                    i = j
                    continue
                }
            }
            i += 1
        }
        return found
    }
}
