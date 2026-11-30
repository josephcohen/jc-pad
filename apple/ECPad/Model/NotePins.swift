import Foundation
import Observation

/// Favorites are library-local metadata; Markdown stays untouched.
@MainActor
@Observable
final class NotePins {
    private(set) var paths: [String]
    @ObservationIgnored private let url: URL

    nonisolated static func url(for library: URL) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EC Pad/Pins/\(LibraryLocation.storageKey(for: library)).json")
    }

    init(url: URL) throws {
        self.url = url
        if FileManager.default.fileExists(atPath: url.path) {
            let stored = try JSONDecoder().decode([String].self, from: MaterializedFile.read(url))
            var seen = Set<String>()
            paths = stored.filter { seen.insert($0).inserted }
        } else { paths = [] }
    }

    func contains(_ path: String) -> Bool { paths.contains(path) }

    func toggle(_ path: String) throws {
        guard !path.hasPrefix(GroupID.trash + "/") else { return }
        try save(contains(path) ? paths.filter { $0 != path } : [path] + paths)
    }

    func remap(from: String, to: String, descendants: Bool = false) throws {
        let next = paths.map { path in
            if path == from { return to }
            if descendants && path.hasPrefix(from + "/") { return to + path.dropFirst(from.count) }
            return path
        }
        try save(next)
    }

    func clearTrash() throws { try save(paths.filter { !$0.hasPrefix(GroupID.trash + "/") }) }

    private func save(_ next: [String]) throws {
        var seen = Set<String>()
        let unique = next.filter { seen.insert($0).inserted }
        guard unique != paths else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(unique).write(to: url, options: .atomic)
        paths = unique
    }
}
