import Foundation
import Observation

/// The Granola picker's list ("Add Granola Meeting" / "Insert Granola Meeting"): the account's
/// meetings straight from the API, a page at a time, newest first, not only the ones a folder sync
/// already brought in. Loaded pages stay in memory for the session, so reopening is instant (the
/// first page is refreshed quietly). The title search filters the loaded pages; Load More fetches
/// the next. Meeting titles are shown, never logged.
@MainActor
@Observable
final class GranolaMeetingBrowser {
    enum State: Equatable {
        case idle, loading, ready, noKey
        case failed(String)
    }

    struct Row: Identifiable, Equatable {
        let id: String
        let title: String
        let date: Date?
        /// The Granola folder when the API names one, else the imported note's library folder.
        let folder: String?
        /// Already a note in the library: picking it links or adds that note.
        let isImported: Bool
    }

    private(set) var meetings: [GranolaNoteSummary] = []
    private(set) var nextCursor: String?
    private(set) var state: State = .idle
    private(set) var isLoadingMore = false
    /// A Load More that failed while earlier pages are shown.
    private(set) var moreError: String?
    @ObservationIgnored private var seenCursors = Set<String>()

    var hasMore: Bool { nextCursor != nil }

    /// Opening the picker: the cached pages at once (and a quiet refresh of the first), else the
    /// first page. No client means no key.
    func open(client: GranolaClient?) async {
        guard let client else { state = .noKey; return }
        if !meetings.isEmpty {
            state = .ready
            if let page = try? await client.notes(createdAfter: nil, cursor: nil) { merge(page.notes) }
            return
        }
        state = .loading
        do {
            let page = try await client.notes(createdAfter: nil, cursor: nil)
            meetings = Self.newestFirst(page.notes)
            seenCursors = []
            nextCursor = advance(page.cursor)
            state = .ready
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func loadMore(client: GranolaClient?) async {
        guard let client, let cursor = nextCursor, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        moreError = nil
        do {
            let page = try await client.notes(createdAfter: nil, cursor: cursor)
            merge(page.notes)
            nextCursor = advance(page.cursor)
        } catch {
            moreError = error.localizedDescription
        }
    }

    /// The loaded meetings whose title contains every word of `query`, each marked with its
    /// library note when one exists.
    func rows(query: String, ledger: GranolaLedger) -> [Row] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        return meetings.compactMap { summary in
            let title = summary.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "Untitled meeting"
            let lower = title.lowercased()
            guard words.allSatisfy({ lower.contains($0) }) else { return nil }
            let entry = ledger.entries[summary.id].flatMap { Self.isInLibrary($0) ? $0 : nil }
            let libraryFolder = entry.map { ($0.path as NSString).deletingLastPathComponent }
                .map(ProjectItems.folderName)
            return Row(id: summary.id, title: title, date: GranolaSync.date(summary.createdAt),
                       folder: summary.folderMembership?.first?.name.nilIfEmpty ?? libraryFolder, isImported: entry != nil)
        }
    }

    /// A ledger entry whose note exists: written by a sync or the meeting import. A link that was
    /// resolved but not yet written (no hash) is not one; picking it imports it.
    static func isInLibrary(_ entry: GranolaLedger.Entry) -> Bool {
        !entry.tombstone && (entry.isMeetingNote || !entry.hash.isEmpty)
    }

    private func merge(_ notes: [GranolaNoteSummary]) {
        var byID = Dictionary(meetings.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for note in notes { byID[note.id] = note }
        meetings = Self.newestFirst(Array(byID.values))
    }

    /// A repeated cursor ends the listing instead of looping.
    private func advance(_ cursor: String?) -> String? {
        guard let cursor, !cursor.isEmpty, seenCursors.insert(cursor).inserted else { return nil }
        return cursor
    }

    private static func newestFirst(_ notes: [GranolaNoteSummary]) -> [GranolaNoteSummary] {
        notes.sorted { ($0.createdAt ?? "", $0.id) > ($1.createdAt ?? "", $1.id) }
    }
}
