import Foundation

/// How a project's items are listed (2026-11-12, Eddie on “Olto 2027 Price”: “why does this order
/// keep changing?”, then “ok build the option so i can change the sort”). Date Added, the default,
/// never moves an item by itself: an edit, a Mark Up apply or a tool rewriting the file leaves
/// it where it is. Date Edited is the order before (newest edit first); Title is A to Z, numbers
/// in number order, any case.
enum ProjectItemSort: String, CaseIterable, Codable, Sendable {
    case added, edited, title

    /// The default for every project that has not chosen.
    static let standard = ProjectItemSort.added

    var title: String {
        switch self {
        case .added: "Date Added"
        case .edited: "Date Edited"
        case .title: "Title"
        }
    }
}

/// Each project's sort choice and its items' Date Added, kept by EC Pad in
/// `.ecpad/project-order.json` (synced with the library; never in `project.md`, so older builds,
/// which show any unknown line under a project's title as its description, see nothing).
/// Keyed by project folder, then by item target (a library path, a journal passage's
/// `path#day`, or a link's address); both follow renames and moves (`remap`). Pure; tested in
/// `ProjectOrderTests`.
///
/// Date Added is recorded, not read from the file: a note's creation date resets whenever a
/// tool rewrites it by replacing the file (Claude Code, most editors), and a note listed from
/// elsewhere in the library joined the project long after it was made.
struct ProjectOrderRecord: Codable, Equatable, Sendable {
    static let schema = 1
    static let relativePath = ".ecpad/project-order.json"

    var schema = Self.schema
    var projects: [String: Entry] = [:]

    struct Entry: Codable, Equatable, Sendable {
        /// `ProjectItemSort`'s raw value; nil (or one this build doesn't know) is the default.
        var sort: String?
        /// Target → when the project first listed it.
        var added: [String: Date] = [:]
        /// Kept for a later manual order (not written by this build; carried through its writes).
        var order: [String]?

        init(sort: String? = nil, added: [String: Date] = [:], order: [String]? = nil) {
            self.sort = sort; self.added = added; self.order = order
        }

        private enum CodingKeys: String, CodingKey { case sort, added, order }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            sort = try values.decodeIfPresent(String.self, forKey: .sort)
            added = try values.decodeIfPresent([String: Date].self, forKey: .added) ?? [:]
            order = try values.decodeIfPresent([String].self, forKey: .order)
        }
    }

    init() {}

    private enum CodingKeys: String, CodingKey { case schema, projects }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schema = try values.decodeIfPresent(Int.self, forKey: .schema) ?? Self.schema
        projects = try values.decodeIfPresent([String: Entry].self, forKey: .projects) ?? [:]
    }

    /// The project's sort: its choice, else Date Added.
    func sort(_ folder: String) -> ProjectItemSort {
        projects[folder]?.sort.flatMap(ProjectItemSort.init(rawValue:)) ?? .standard
    }

    /// Chooses `sort` for the project (the default is stored as no choice).
    mutating func setSort(_ sort: ProjectItemSort, folder: String) {
        projects[folder, default: Entry()].sort = sort == .standard ? nil : sort.rawValue
    }

    /// The Date Added the project has recorded; nil before the project was first seen.
    func added(_ folder: String) -> [String: Date]? { projects[folder]?.added }

    /// Records `dates` for the targets the project has no date for yet (a recorded date is never
    /// changed). Returns whether anything was added.
    @discardableResult
    mutating func record(folder: String, dates: [(String, Date)]) -> Bool {
        var entry = projects[folder] ?? Entry()
        var changed = projects[folder] == nil
        for (target, date) in dates where entry.added[target] == nil {
            entry.added[target] = date
            changed = true
        }
        if changed { projects[folder] = entry }
        return changed
    }

    /// A note, a folder of notes (`descendants`) or a project's folder moved or renamed: its keys
    /// follow (a moved key's date wins over one recorded meanwhile under the new path).
    mutating func remap(from: String, to: String, descendants: Bool) {
        func moved(_ key: String) -> String? {
            if key == from { return to }
            if key.hasPrefix(from + "#") || (descendants && key.hasPrefix(from + "/")) { return to + key.dropFirst(from.count) }
            return nil
        }
        var out: [String: Entry] = [:]
        for (folder, entry) in projects {
            var next = entry
            for (key, date) in entry.added {
                guard let target = moved(key) else { continue }
                next.added[key] = nil
                next.added[target] = date
            }
            next.order = entry.order?.map { moved($0) ?? $0 }
            let key = moved(folder) ?? folder
            if let existing = out[key] {
                next.added.merge(existing.added) { mine, _ in mine }
                next.sort = next.sort ?? existing.sort
            }
            out[key] = next
        }
        projects = out
    }
}

/// `.ecpad/project-order.json` on disk (`SharedLibraryFile`: never coordinated on read).
enum ProjectOrderStore {
    static func url(in library: URL) -> URL { library.appendingPathComponent(ProjectOrderRecord.relativePath) }

    /// The record; an empty one when there is none. Throws while it is still downloading, and on a
    /// file it can't read or one a newer build wrote (never treated as empty: that would date
    /// every item again).
    static func load(in library: URL, isDataless: (URL) -> Bool = MaterializedFile.isDataless,
                     requestDownload: (URL) -> Void = MaterializedFile.requestDownload) throws -> ProjectOrderRecord {
        switch SharedLibraryFile.read(url(in: library), isDataless: isDataless, requestDownload: requestDownload) {
        case .missing: return ProjectOrderRecord()
        case .downloading: throw SharedLibraryFileError.downloading
        case .available(let data):
            let record = try JSONDecoder().decode(ProjectOrderRecord.self, from: data)
            guard record.schema <= ProjectOrderRecord.schema else { throw ProjectOrderError.newerRecord }
            return record
        }
    }

    static func write(_ record: ProjectOrderRecord, in library: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try SharedLibraryFile.write(encoder.encode(record), to: url(in: library))
    }
}

enum ProjectOrderError: LocalizedError, Equatable {
    case newerRecord

    var errorDescription: String? { "The projects' order was saved by a newer EC Pad. Update EC Pad on this device." }
}
