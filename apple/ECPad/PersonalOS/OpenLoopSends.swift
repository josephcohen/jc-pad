import Foundation
import Observation

/// Insights' Open loops (things you wrote you would do) sent to Personal OS smart capture,
/// remembered per library outside the notes so one is never sent twice. An open loop counts as
/// sent when any of its quotes was sent, so a rerun that rewords its title keeps it Sent.
/// Stored as hashes of note path + quote: no note text lands in Application Support.
@MainActor
@Observable
final class OpenLoopSends {
    private(set) var sent: [String: Date]
    @ObservationIgnored private let url: URL

    nonisolated static func url(for library: URL) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EC Pad/Open Loops Sent/\(LibraryLocation.storageKey(for: library)).json")
    }

    init(url: URL) {
        self.url = url
        sent = (try? JSONDecoder().decode([String: Date].self, from: MaterializedFile.read(url))) ?? [:]
    }

    func contains(_ item: InsightItem) -> Bool { Self.keys(item).contains { sent[$0] != nil } }

    func markSent(_ item: InsightItem, at date: Date = Date()) throws {
        var next = sent
        for key in Self.keys(item) { next[key] = date }
        guard next != sent else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: url, options: .atomic)
        sent = next
    }

    /// One key per quote: its note and exact text.
    nonisolated static func keys(_ item: InsightItem) -> [String] {
        item.quotes.map { GranolaLedger.hash($0.path + "\u{0}" + $0.quote) }
    }

    // MARK: What is sent

    /// The capture text: the open loop's title (Personal OS files it, usually as a to-do, by its
    /// first line), then each quote with the day it was written and its note. ≤ the capture limit.
    nonisolated static func captureText(_ item: InsightItem) -> String {
        let quotes = item.quotes.map { quote in
            "“\(quote.quote)” (written \(WrittenDate.display(quote.day)) in \(quote.title.isEmpty ? "Untitled" : quote.title))"
        }
        let text = ([item.title] + quotes).joined(separator: "\n")
        return String(text.prefix(PersonalOSCaptureClient.maxCharacters))
    }

    /// The source link Personal OS keeps with the capture: the note of the first quote.
    nonisolated static func sourceURL(_ item: InsightItem) -> String? {
        item.quotes.first.map { PersonalOSActivitiesAPI.sourceRef($0.path) }
    }
}
