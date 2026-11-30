import Foundation

/// A connection in the project's own index, never in a writer's note. Handled IDs keep an
/// explicitly removed note from being added again; disabling retains that history for relinking.
struct ProjectGranolaFolder: Codable, Equatable, Sendable {
    var folderID: String
    var name: String
    var enabled = true
    var revision = UUID().uuidString
    var handledNoteIDs: Set<String> = []
    /// Fallback while this device has not yet downloaded a meeting's shared identity metadata.
    var removedPaths: Set<String> = []

    private static let prefix = "<!-- granola-folder: "
    private static let suffix = " -->"

    enum CodingKeys: String, CodingKey { case folderID, name, enabled, revision, handledNoteIDs, removedPaths }

    init(folderID: String, name: String, enabled: Bool = true, revision: String = UUID().uuidString,
         handledNoteIDs: Set<String> = [], removedPaths: Set<String> = []) {
        self.folderID = folderID; self.name = name; self.enabled = enabled
        self.revision = revision; self.handledNoteIDs = handledNoteIDs
        self.removedPaths = removedPaths
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        folderID = try values.decode(String.self, forKey: .folderID)
        name = try values.decode(String.self, forKey: .name)
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        revision = try values.decodeIfPresent(String.self, forKey: .revision) ?? folderID
        handledNoteIDs = Set(try values.decodeIfPresent([String].self, forKey: .handledNoteIDs) ?? [])
        removedPaths = Set(try values.decodeIfPresent([String].self, forKey: .removedPaths) ?? [])
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(folderID, forKey: .folderID)
        try values.encode(name, forKey: .name)
        try values.encode(enabled, forKey: .enabled)
        try values.encode(revision, forKey: .revision)
        try values.encode(handledNoteIDs.sorted(), forKey: .handledNoteIDs)
        try values.encode(removedPaths.sorted(), forKey: .removedPaths)
    }

    static func isSetting(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(prefix)
    }

    private static func preambleEnd(_ lines: [String]) -> Int {
        lines.firstIndex { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let hashes = trimmed.prefix { $0 == "#" }.count
            return (2...6).contains(hashes) && (trimmed.count == hashes || trimmed.dropFirst(hashes).first == " ")
        } ?? lines.count
    }

    static func hasSetting(in text: String) -> Bool {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        return lines[..<preambleEnd(lines)].contains(where: isSetting)
    }

    static func read(from text: String) -> Self? {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard let line = lines[..<preambleEnd(lines)].first(where: isSetting)?
            .trimmingCharacters(in: .whitespacesAndNewlines), line.hasSuffix(suffix) else { return nil }
        let json = String(line.dropFirst(prefix.count).dropLast(suffix.count))
        guard let data = json.data(using: .utf8), let value = try? JSONDecoder().decode(Self.self, from: data),
              !value.folderID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }

    static func setting(_ value: Self, in text: String) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let json = String(decoding: try encoder.encode(value), as: UTF8.self)
            .replacingOccurrences(of: "<", with: "\\u003c").replacingOccurrences(of: ">", with: "\\u003e")
        let setting = prefix + json + suffix
        let newline = text.contains("\r\n") ? "\r\n" : "\n"
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let end = preambleEnd(lines)
        let indexes = lines[..<end].indices.filter { isSetting(lines[$0]) }
        if let first = indexes.first {
            lines[first] = setting
            for index in indexes.dropFirst().reversed() { lines.remove(at: index) }
        } else {
            let title = lines[..<end].firstIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix("# ") }
            lines.insert(setting, at: title.map { $0 + 1 } ?? 0)
        }
        return lines.joined(separator: newline)
    }
}
