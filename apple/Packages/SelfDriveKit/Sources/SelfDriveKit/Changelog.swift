// The changelog bundled with the app (selfdrive/Changelog.json, a resource of the main bundle):
// one entry per build, newest first. The Changelog screen files finished feedback under these
// builds; the ship pipeline refuses a build without an entry (selfdrive/check-changelog.sh), and
// ChangelogValidator applies the same rules in the app's tests.
import Foundation

/// One build's entry: `{"build": 12, "date": "2026-11-30", "items": ["Plain line", …]}`.
public struct ChangelogBuild: Codable, Equatable, Hashable, Identifiable, Sendable {
    /// The build number (CFBundleVersion) the changes shipped in.
    public let build: Int
    /// The day the build was made, as yyyy-MM-dd.
    public let date: String
    /// Short lines in plain words.
    public let items: [String]

    public init(build: Int, date: String, items: [String]) {
        self.build = build
        self.date = date
        self.items = items
    }

    public var id: Int { build }

    /// The date as a day (midnight UTC), or nil when it is not a real yyyy-MM-dd day.
    public var day: Date? { Self.parseDay(date) }

    /// "30 November 2026", in the reader's language; the raw string when it does not parse.
    public var dateText: String {
        guard let day else { return date }
        var style = Date.FormatStyle(date: .long, time: .omitted)
        style.timeZone = .gmt
        return day.formatted(style)
    }

    /// Parses exactly yyyy-MM-dd (ten characters, digits and dashes) and rejects days that do
    /// not exist, such as 2026-02-31, which DateComponents would roll over.
    public static func parseDay(_ text: String) -> Date? {
        let chars = Array(text)
        guard chars.count == 10, chars[4] == "-", chars[7] == "-" else { return nil }
        for (index, char) in chars.enumerated() where index != 4 && index != 7 {
            guard char.isASCII, char.isNumber else { return nil }
        }
        guard let year = Int(String(chars[0..<4])), let month = Int(String(chars[5..<7])),
              let dayOfMonth = Int(String(chars[8..<10])) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let wanted = DateComponents(year: year, month: month, day: dayOfMonth)
        guard let made = calendar.date(from: wanted) else { return nil }
        let back = calendar.dateComponents([.year, .month, .day], from: made)
        guard back.year == year, back.month == month, back.day == dayOfMonth else { return nil }
        return made
    }
}

/// Why a changelog was refused.
public enum ChangelogValidationError: Error, Equatable, Sendable, CustomStringConvertible {
    /// No entries at all.
    case empty
    /// A build number that is not below the one before it (the file is newest first).
    case notDescending(build: Int, previous: Int)
    /// A date that is not a real yyyy-MM-dd day.
    case invalidDate(build: Int, date: String)
    /// An entry without items.
    case noItems(build: Int)
    /// An item that is empty or only whitespace.
    case emptyItem(build: Int)
    /// An item longer than `ChangelogValidator.maxItemLength` characters.
    case itemTooLong(build: Int, length: Int)
    /// An item with a line break in it (each item is one line).
    case lineBreak(build: Int)

    public var description: String {
        switch self {
        case .empty: return "The changelog is empty."
        case .notDescending(let build, let previous): return "Build \(build) is not below build \(previous) (newest first)."
        case .invalidDate(let build, let date): return "Build \(build) has the date \"\(date)\", not yyyy-MM-dd."
        case .noItems(let build): return "Build \(build) has no items."
        case .emptyItem(let build): return "Build \(build) has an empty item."
        case .itemTooLong(let build, let length): return "Build \(build) has an item of \(length) characters (at most \(ChangelogValidator.maxItemLength))."
        case .lineBreak(let build): return "Build \(build) has an item with a line break."
        }
    }
}

/// The changelog rules, the same as selfdrive/check-changelog.sh (without its next-build check,
/// which depends on project.yml).
public enum ChangelogValidator {
    public static let maxItemLength = 140

    /// Throws the first rule `builds` breaks: non-empty; strictly descending build numbers;
    /// every date a real yyyy-MM-dd day; at least one item per build; every item non-empty, one
    /// line, and at most 140 characters (counted as Unicode scalars, as the script's Python does).
    public static func validate(builds: [ChangelogBuild]) throws {
        guard !builds.isEmpty else { throw ChangelogValidationError.empty }
        var previous: Int?
        for entry in builds {
            if let previous, entry.build >= previous {
                throw ChangelogValidationError.notDescending(build: entry.build, previous: previous)
            }
            previous = entry.build
            guard ChangelogBuild.parseDay(entry.date) != nil else {
                throw ChangelogValidationError.invalidDate(build: entry.build, date: entry.date)
            }
            guard !entry.items.isEmpty else { throw ChangelogValidationError.noItems(build: entry.build) }
            for item in entry.items {
                guard !item.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw ChangelogValidationError.emptyItem(build: entry.build)
                }
                let length = item.unicodeScalars.count
                guard length <= maxItemLength else {
                    throw ChangelogValidationError.itemTooLong(build: entry.build, length: length)
                }
                guard !item.contains(where: { $0.isNewline }) else {
                    throw ChangelogValidationError.lineBreak(build: entry.build)
                }
            }
        }
    }
}

/// Reading the bundled changelog and the running build.
public enum SelfDriveChangelog {
    /// The entries in `bundle`'s Changelog.json, newest first; empty when the file is missing or
    /// unreadable (the Changelog screen then shows feedback only).
    public static func bundled(in bundle: Bundle = .main) -> [ChangelogBuild] {
        guard let url = bundle.url(forResource: "Changelog", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let builds = try? JSONDecoder().decode([ChangelogBuild].self, from: data) else { return [] }
        return builds.sorted { $0.build > $1.build }
    }

    /// The running build (CFBundleVersion), or 0 when it is not a number.
    public static func runningBuild(in bundle: Bundle = .main) -> Int {
        (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap { Int($0) } ?? 0
    }

    /// The builds the Changelog lists: the running build and earlier ones, newest first. Entries
    /// for builds newer than the running one (written before the build number is raised) are not
    /// shown. An unknown running build (0) shows everything.
    public static func shown(_ builds: [ChangelogBuild], running: Int) -> [ChangelogBuild] {
        builds.filter { running <= 0 || $0.build <= running }.sorted { $0.build > $1.build }
    }
}
