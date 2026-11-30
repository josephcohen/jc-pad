import Foundation
import Observation

/// From Claude items and For You Today picks the owner dismissed on this device, by id only (no note text), beside the
/// Insights cache: `<Intelligence>/<library key>/from-claude-dismissed.json`. Dismissed items
/// are filtered from the page, never removed from the Insights state (or the Mac's shared copy).
@MainActor
@Observable
final class ClaudeNoteDismissals {
    nonisolated static let fileName = "from-claude-dismissed.json"
    private(set) var ids: Set<String>
    @ObservationIgnored private let url: URL

    /// The file beside the Insights cache at `insightsURL`.
    nonisolated static func url(besideInsights insightsURL: URL) -> URL {
        insightsURL.deletingLastPathComponent().appendingPathComponent(fileName)
    }

    init(url: URL) {
        self.url = url
        ids = Set((try? JSONDecoder().decode([String].self, from: MaterializedFile.read(url))) ?? [])
    }

    func contains(_ note: ClaudeNote) -> Bool { ids.contains(note.id) }
    /// For You Today picks share the file (their ids never collide with From Claude's).
    func contains(_ pick: DailyPick) -> Bool { ids.contains(pick.id) }

    func dismiss(_ note: ClaudeNote) throws { try dismiss(id: note.id) }
    func dismiss(_ pick: DailyPick) throws { try dismiss(id: pick.id) }

    /// Hides an item at once, then records its id (sorted ids, atomic). A failed write still hides
    /// it until the page is loaded again.
    private func dismiss(id: String) throws {
        guard ids.insert(id).inserted else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(ids.sorted()).write(to: url, options: .atomic)
    }
}
