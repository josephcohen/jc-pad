import Foundation

/// Only identities, hashes and checkpoints are persisted here. Never journal text or credentials.
struct DatingExportState: Codable {
    struct Document: Codable, Equatable {
        var id = UUID().uuidString
        var version = 0
        var revision = ""
        var acknowledgedSegments: Set<Int> = []
        var acknowledgedRevision: String?
        var withdrawn = false
    }
    var libraryID = UUID().uuidString
    var origin = ""
    var stateID: String?
    var paused = false
    var notes: Set<String> = []
    var folders: Set<String> = []
    var excludedPaths: Set<String> = []
    var documents: [String: Document] = [:]
    var generation = 0
    var acknowledgedGeneration = 0
    var pendingManifest: DatingManifest?

    static func location(_ library: URL) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EC Pad/Dating/\(LibraryLocation.storageKey(for: library))/state.json")
    }
    static func load(_ url: URL) throws -> Self {
        guard FileManager.default.fileExists(atPath: url.path) else { return Self() }
        return try JSONDecoder().decode(Self.self, from: MaterializedFile.read(url))
    }
    func save(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
    static func eligible(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) &&
        path != "Granola" && !path.hasPrefix("Granola/")
    }
    func selected(_ path: String) -> Bool {
        Self.eligible(path) && (notes.contains(path) || folders.contains { path.hasPrefix($0 + "/") })
    }
    mutating func remap(from: String, to: String, descendants: Bool) {
        func moved(_ path: String) -> String {
            path == from || (descendants && path.hasPrefix(from + "/")) ? to + path.dropFirst(from.count) : path
        }
        notes = Set(notes.map(moved))
        folders = Set(folders.map(moved))
        excludedPaths = Set(excludedPaths.map(moved))
        for path in Array(documents.keys) where moved(path) != path {
            var document = documents.removeValue(forKey: path)!
            if document.withdrawn && !to.hasPrefix(GroupID.trash + "/") {
                // Restoring must supersede the withdrawn revision even if its bytes did not change.
                document.revision = ""
                document.acknowledgedRevision = nil
                document.acknowledgedSegments = []
            }
            document.withdrawn = to.hasPrefix(GroupID.trash + "/")
            documents[moved(path)] = document
        }
    }
    mutating func migrateJournal(path: String, days: [String: String]) {
        func moved(_ value: String) -> String? {
            let split = JournalPassages.split(value)
            guard split.path == path, let day = split.day else { return nil }
            return days[day]
        }
        func migrated(_ values: Set<String>) -> Set<String> {
            var next = Set(values.compactMap { moved($0) ?? ($0 == path ? nil : $0) })
            if values.contains(path) { next.formUnion(days.values) }
            return next
        }
        notes = migrated(notes)
        excludedPaths = migrated(excludedPaths)
        var nextDocuments: [String: Document] = [:]
        for (key, document) in documents {
            if let next = moved(key) { nextDocuments[next] = document }
            else if key != path { nextDocuments[key] = document }
        }
        if documents[path] != nil {
            for next in days.values where nextDocuments[next] == nil { nextDocuments[next] = Document() }
        }
        documents = nextDocuments
    }
    mutating func prepare(path: String, text: String) throws -> Document {
        var document = documents[path] ?? Document()
        let hash = GranolaLedger.hash(text)
        if document.revision != hash {
            guard document.version < Int(Int32.max) else { throw DatingIntakeError.storage }
            document.version += 1
            document.revision = hash
            document.acknowledgedSegments = []
            document.acknowledgedRevision = nil
        }
        document.withdrawn = false
        documents[path] = document
        return document
    }
}
