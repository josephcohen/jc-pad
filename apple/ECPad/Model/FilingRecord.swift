import Foundation

/// What Claude's filing is done with, shared by every device that opens the library (2026-11-13,
/// so an Undo on the Mac holds on the iPhone): `<library>/.ecpad/claude-filing.json`, a plain small
/// file, `{"dismissed": [{"path", "project"}], "ownerMoved": [paths], "settled": [paths]}`, sorted.
/// `settled`: notes filing never touches again (filed once, kept or undone, or listed in a project
/// any other way); `dismissed`: the old “Not now” answers (note + project); `ownerMoved`: notes he
/// moved himself (Move to Folder, a drag, No Folder), which Claude never moves again (they may
/// still be filed in a project). Files without `ownerMoved` read as empty. Paths follow moves, renames and Trash
/// (`remap`); Empty Trash drops trashed ones. Never in note text.
///
/// Every change is a read-modify-write of the file (`ProjectSuggestionController.commit`), so one
/// device never writes over what another added; two writes iCloud could not order leave a conflict
/// version, which the next scan's read merges as a union (`read`): a settled entry is never lost.
struct FilingRecord: Equatable, Sendable {
    struct Dismissal: Codable, Equatable, Hashable, Sendable {
        var path: String
        var project: String
    }

    static let fileName = "claude-filing.json"

    var settled: Set<String> = []
    var dismissed: Set<Dismissal> = []
    var ownerMoved: Set<String> = []

    var isEmpty: Bool { settled.isEmpty && dismissed.isEmpty && ownerMoved.isEmpty }

    static func url(for library: URL) -> URL {
        library.appendingPathComponent(SharedInsights.folderName, isDirectory: true).appendingPathComponent(fileName)
    }

    /// Everything either side holds.
    mutating func merge(_ other: FilingRecord) {
        settled.formUnion(other.settled)
        dismissed.formUnion(other.dismissed)
        ownerMoved.formUnion(other.ownerMoved)
    }

    mutating func remap(from: String, to: String, descendants: Bool) {
        func moved(_ path: String) -> String {
            if path == from { return to }
            if (descendants && path.hasPrefix(from + "/")) || path.hasPrefix(from + "#") { return to + path.dropFirst(from.count) }
            return path
        }
        settled = Set(settled.map(moved))
        dismissed = Set(dismissed.map { Dismissal(path: moved($0.path), project: moved($0.project)) })
        ownerMoved = Set(ownerMoved.map(moved))
    }

    mutating func clearTrash() {
        settled = settled.filter { !$0.hasPrefix(GroupID.trash + "/") }
        ownerMoved = ownerMoved.filter { !$0.hasPrefix(GroupID.trash + "/") }
        dismissed = dismissed.filter { !$0.path.hasPrefix(GroupID.trash + "/") }
    }

    /// A legacy journal split into days: its passages (`path#day`) become the day notes.
    mutating func migrateJournal(path: String, days: [String: String]) {
        func moved(_ value: String) -> String {
            let split = JournalPassages.split(value)
            guard split.path == path, let day = split.day, let next = days[day] else { return value }
            return next
        }
        settled = Set(settled.map(moved))
        dismissed = Set(dismissed.map { Dismissal(path: moved($0.path), project: $0.project) })
    }
}

extension FilingRecord: Codable {
    private enum CodingKeys: String, CodingKey { case settled, dismissed, ownerMoved }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        settled = Set(try container.decodeIfPresent([String].self, forKey: .settled) ?? [])
        dismissed = Set(try container.decodeIfPresent([Dismissal].self, forKey: .dismissed) ?? [])
        ownerMoved = Set(try container.decodeIfPresent([String].self, forKey: .ownerMoved) ?? [])
    }

    /// Sorted, so the same record is the same bytes on every device.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(settled.sorted(), forKey: .settled)
        try container.encode(dismissed.sorted { ($0.path, $0.project) < ($1.path, $1.project) }, forKey: .dismissed)
        try container.encode(ownerMoved.sorted(), forKey: .ownerMoved)
    }

    func data() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }
}

extension FilingRecord {
    enum Read: Equatable, Sendable {
        case available(FilingRecord)
        /// Still coming from iCloud: nothing may be filed or written until it lands.
        case downloading
        /// No file yet (a library no device has filed in): an empty record.
        case missing
    }

    /// An iCloud conflict version of the file: its bytes, and how to mark it handled.
    struct Conflict {
        var data: Data?
        var resolve: () -> Void
    }

    /// The unresolved conflict versions iCloud keeps for `url`.
    static func fileVersionConflicts(_ url: URL) -> [Conflict] {
        (NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? []).map { version in
            Conflict(data: try? Data(contentsOf: version.url)) { version.isResolved = true }
        }
    }

    /// The record as this device can read it. With `resolvingConflicts` (the scan's read, off the
    /// main thread) every conflict version and iCloud copy beside it (`claude-filing 2.json`) is
    /// merged in as a union, the merged record written back, and the conflicts then marked handled
    /// and the copies removed; a copy still downloading is left for the next scan. A file that
    /// does not decode reads as empty (its entries are not this build's to lose: it is rewritten
    /// only by a change, which merges what decodes).
    static func read(_ url: URL, resolvingConflicts: Bool = true,
                     isDataless: (URL) -> Bool = MaterializedFile.isDataless,
                     requestDownload: (URL) -> Void = MaterializedFile.requestDownload,
                     conflicts: (URL) -> [Conflict] = FilingRecord.fileVersionConflicts) -> Read {
        var record: FilingRecord?
        switch SharedLibraryFile.read(url, isDataless: isDataless, requestDownload: requestDownload) {
        case .downloading: return .downloading
        case .missing: record = nil
        case .available(let data): record = (try? JSONDecoder().decode(FilingRecord.self, from: data)) ?? FilingRecord()
        }
        guard resolvingConflicts else { return record.map(Read.available) ?? .missing }

        let folder = url.deletingLastPathComponent()
        let copies = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0 != fileName && LibraryFiles.conflictOriginal(of: $0) == fileName && !$0.hasPrefix(".") }
            .map { folder.appendingPathComponent($0) }
        let versions = conflicts(url)
        guard !copies.isEmpty || !versions.isEmpty else { return record.map(Read.available) ?? .missing }

        var merged = record ?? FilingRecord()
        var mergedCopies: [URL] = []
        for copy in copies {
            guard case .available(let data) = SharedLibraryFile.read(copy, isDataless: isDataless, requestDownload: requestDownload)
            else { continue }
            if let other = try? JSONDecoder().decode(FilingRecord.self, from: data) { merged.merge(other) }
            mergedCopies.append(copy)
        }
        for version in versions {
            if let data = version.data, let other = try? JSONDecoder().decode(FilingRecord.self, from: data) { merged.merge(other) }
        }
        do {
            if merged != record { try SharedLibraryFile.write(merged.data(), to: url) }
            for version in versions { version.resolve() }
            if !versions.isEmpty { try? NSFileVersion.removeOtherVersionsOfItem(at: url) }
            for copy in mergedCopies { SharedLibraryFile.remove(copy) }
        } catch {
            // Not written: the conflicts stay for the next scan; this device still honours the union.
        }
        return .available(merged)
    }
}
