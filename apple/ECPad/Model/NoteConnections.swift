import Foundation
import Observation

struct NoteConnection: Codable, Equatable, Identifiable {
    var id = UUID()
    var revision = UUID()
    var path: String
    var folderID: String
    var usesTherapyLedger = false
    var archived: Bool? = nil
    var importStyle: GranolaImportStyle? = nil
    var style: GranolaImportStyle { importStyle ?? .transcript }
    var hasConnectedFolder: Bool? = nil
}

extension NoteConnection {
    private enum CodingKeys: String, CodingKey {
        case id, revision, path, folderID, usesTherapyLedger, archived, importStyle, hasConnectedFolder
    }

    /// An import style this build does not know (written by a newer build) reads as nil,
    /// i.e. Transcript, instead of failing the whole connections file.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(UUID.self, forKey: .id), revision: try c.decode(UUID.self, forKey: .revision),
                  path: try c.decode(String.self, forKey: .path), folderID: try c.decode(String.self, forKey: .folderID),
                  usesTherapyLedger: try c.decodeIfPresent(Bool.self, forKey: .usesTherapyLedger) ?? false,
                  archived: try c.decodeIfPresent(Bool.self, forKey: .archived),
                  importStyle: (try c.decodeIfPresent(String.self, forKey: .importStyle)).flatMap(GranolaImportStyle.init(rawValue:)),
                  hasConnectedFolder: try c.decodeIfPresent(Bool.self, forKey: .hasConnectedFolder))
    }
}

/// Connections and import history stay outside the user's Markdown files.
/// Disconnected records retain their IDs so reconnecting cannot duplicate imports.
@Observable
final class NoteConnections {
    private(set) var records: [NoteConnection]
    let url: URL

    init(url: URL) throws {
        self.url = url
        records = try Self.loadRecords(url)
    }

    init(url: URL, records: [NoteConnection]) {
        self.url = url
        self.records = records
    }

    static func loadRecords(_ url: URL) throws -> [NoteConnection] {
        try MaterializedFile.requireMaterialized(url)
        if FileManager.default.fileExists(atPath: url.path) {
            return try JSONDecoder().decode([NoteConnection].self, from: MaterializedFile.read(url))
        } else { return [] }
    }

    static func url(for library: URL) -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("EC Pad/Connections/\(LibraryLocation.storageKey(for: library))/connections.json")
    }

    var active: [NoteConnection] { records.filter { $0.archived != true && !$0.folderID.isEmpty && !$0.path.hasPrefix(GroupID.trash + "/") } }
    func record(for path: String) -> NoteConnection? { records.first { $0.archived != true && $0.path == path } }
    func ledgerURL(for record: NoteConnection) -> URL {
        url.deletingLastPathComponent().appendingPathComponent("\(record.id.uuidString).json")
    }

    @discardableResult
    func connect(path: String, folderID: String, usesTherapyLedger: Bool = false) throws -> NoteConnection {
        if let existing = record(for: path), existing.folderID == folderID, existing.hasConnectedFolder == true { return existing }
        var next = records
        var record = self.record(for: path) ?? NoteConnection(path: path, folderID: folderID, usesTherapyLedger: usesTherapyLedger && !records.contains(where: \.usesTherapyLedger))
        record.folderID = folderID
        record.hasConnectedFolder = true
        record.revision = UUID()
        if let index = next.firstIndex(where: { $0.id == record.id }) { next[index] = record }
        else { next.append(record) }
        try save(next)
        return record
    }

    func disconnect(path: String) throws {
        guard record(for: path) != nil else { return }
        try connect(path: path, folderID: "")
    }

    func setStyle(_ style: GranolaImportStyle, path: String, usesTherapyLedger: Bool = false, legacyFolderID: String = "") throws {
        if let existing = record(for: path), existing.style == style { return }
        var next = records
        var record = self.record(for: path) ?? NoteConnection(path: path, folderID: legacyFolderID,
            usesTherapyLedger: usesTherapyLedger && !records.contains(where: \.usesTherapyLedger), hasConnectedFolder: !legacyFolderID.isEmpty)
        record.importStyle = style
        record.revision = UUID()
        if let index = next.firstIndex(where: { $0.id == record.id }) { next[index] = record }
        else { next.append(record) }
        try save(next)
    }

    func remap(from: String, to: String, descendants: Bool = false) throws {
        let moving = records.filter { $0.archived != true && ($0.path == from || (descendants && $0.path.hasPrefix(from + "/"))) }
        let movingIDs = Set(moving.map(\.id))
        let destinations = Set(moving.map { to + $0.path.dropFirst(from.count) })
        var next = records
        for index in next.indices {
            if movingIDs.contains(next[index].id) {
                next[index].path = to + next[index].path.dropFirst(from.count)
                next[index].revision = UUID()
            } else if next[index].archived != true && destinations.contains(next[index].path) {
                // The file move already chose a free destination. Any other record
                // there belongs to a removed file, not to the note being moved.
                next[index].archived = true
                next[index].folderID = ""
                next[index].revision = UUID()
            }
        }
        if next != records { try save(next) }
    }

    /// Where a connected note went after it left its path without this device moving it: the
    /// library is shared (iCloud) and these records are not, so a note trashed, moved or split on
    /// the iPhone or iPad, or in the Finder, leaves this device's record behind.
    enum Relocation: Equatable {
        /// The only live note with the same file name, not already connected.
        case moved(String)
        /// A same-named note in the Trash (`name.md` / `name-2.md`…); nil when several match.
        case trashed(String?)
        case missing
    }

    static func relocation(of path: String, live: Set<String>, trash: Set<String>, connected: Set<String>) -> Relocation {
        let name = (path as NSString).lastPathComponent
        let moved = live.filter { $0 != path && ($0 as NSString).lastPathComponent == name && !connected.contains($0) }
        if moved.count == 1, let to = moved.first { return .moved(to) }
        let base = (name as NSString).deletingPathExtension
        let trashed = trash.filter { candidate in
            guard candidate.hasPrefix(GroupID.trash + "/"), candidate.hasSuffix(".md") else { return false }
            let stem = ((candidate as NSString).lastPathComponent as NSString).deletingPathExtension
            return stem == base || (stem.hasPrefix(base + "-") && Int(stem.dropFirst(base.count + 1)) != nil)
        }
        if !trashed.isEmpty { return .trashed(trashed.count == 1 ? trashed.first : nil) }
        return .missing
    }

    /// Applies `relocation` the way this device's own move or trash would: a move is followed and
    /// stays connected; a trashed or missing note's connection is paused (its history is kept).
    /// Returns the record's path afterwards.
    @discardableResult
    func relocate(_ record: NoteConnection, _ relocation: Relocation) throws -> String {
        switch relocation {
        case .moved(let to):
            try remap(from: record.path, to: to)
            return to
        case .trashed(let at?):
            try remap(from: record.path, to: at)
            try suspend(path: at)
            return at
        case .trashed(nil), .missing:
            try suspend(path: record.path)
            return record.path
        }
    }

    func suspend(path: String, descendants: Bool = false) throws {
        var next = records
        for index in next.indices where next[index].path == path || (descendants && next[index].path.hasPrefix(path + "/")) {
            next[index].folderID = ""
            next[index].revision = UUID()
        }
        if next != records { try save(next) }
    }

    private func save(_ records: [NoteConnection]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(records).write(to: url, options: .atomic)
        self.records = records
    }
}
