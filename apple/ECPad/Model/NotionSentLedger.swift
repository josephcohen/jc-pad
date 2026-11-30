import Foundation

final class NotionSentLedger {
    struct Record: Codable, Equatable { var pageID: String; var url: String }
    let url: URL
    static var defaultURL: URL {
        if NSClassFromString("XCTestCase") != nil {
            return FileManager.default.temporaryDirectory.appendingPathComponent("ECPadTests-Notion/sent.json")
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return support.appendingPathComponent("Notion/sent.json")
    }
    private var records: [String: Record]
    init(url: URL) { self.url = url; records = (try? MaterializedFile.read(url)).flatMap { try? JSONDecoder().decode([String: Record].self, from: $0) } ?? [:] }
    func record(for path: String) -> Record? { records[path] }
    func set(_ record: Record, for path: String) throws { records[path] = record; try save() }
    func remap(from: String, to: String, descendants: Bool = false) throws {
        let prefix = from + "/"; for key in records.keys.sorted() where key == from || (descendants && key.hasPrefix(prefix)) { let suffix = key == from ? "" : String(key.dropFirst(from.count)); records[to + suffix] = records.removeValue(forKey: key) }
        try save()
    }
    private func save() throws { try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true); try JSONEncoder().encode(records).write(to: url, options: .atomic) }
}
