import Foundation
import Observation
import os

/// What the app still has to do in the `Highlights/` folder: highlights this device persisted
/// (or the Highlights page's Save All asked for) and record keys of removed ones.
struct HighlightNoteWork: Equatable, Sendable {
    var additions: [Highlight] = []
    var removals: [String] = []

    var isEmpty: Bool { additions.isEmpty && removals.isEmpty }
}

/// How one pass went: blocks appended, highlights found already in their note (recorded, not
/// written twice), blocks taken out, and what waits for a retry (a note or the record still
/// downloading, the open note busy).
struct HighlightNoteOutcome: Equatable, Sendable {
    var written = 0
    var found = 0
    var removed = 0
    var waiting = 0
    var failed = 0
}

/// The Highlights folder (2026-11-12): the setting, the record as last read (`HighlightNoteStore`)
/// and the notes it keeps out of Claude's reading, and the retries of work that had to wait.
/// The writing itself is the app's (`HighlightNotesAppModel.swift`), through the note-saving path.
@MainActor
@Observable
final class HighlightNotesController {
    nonisolated static let log = Logger(subsystem: "com.eddie.ecpad", category: "highlight-notes")
    nonisolated static let autoSaveKey = "ecpad.highlightNotes.autoSave"
    /// A pass that has to wait runs again this often, at most `maxAttempts` times; Save All on
    /// the Highlights page catches up anything given up on.
    nonisolated static let retryDelay: Duration = .seconds(3)
    nonisolated static let maxAttempts = 20

    /// Settings: every highlight this device persists also goes into `Highlights/` (on by default).
    var autoSave: Bool = UserDefaults.standard.object(forKey: HighlightNotesController.autoSaveKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoSave, forKey: Self.autoSaveKey) }
    }

    /// What the last Save All did (the Highlights page shows it under its header).
    var notice: String?

    /// The record as last read or written here.
    @ObservationIgnored private(set) var record = HighlightNoteRecord()
    /// Notes the record (and books' `BookState.note`) knows outside `Highlights/` included:
    /// kept out of Claude's reading wherever they are.
    @ObservationIgnored private(set) var trackedPaths: Set<String> = []
    @ObservationIgnored private var bookNotes: Set<String> = []
    @ObservationIgnored private var library: URL?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var retries: [UUID: Task<Void, Never>] = [:]
    /// After `trackedPaths` changed (the app re-runs its AI exclusions).
    @ObservationIgnored var onTrackedChanged: () -> Void = {}

    /// A library opened: the record is read at once when it is on disk (a dataless one is asked
    /// for and read by the next reload), so its notes are excluded before Library AI starts.
    func open(library: URL?) {
        cancelRetries()
        reloadTask?.cancel()
        self.library = library
        notice = nil
        bookNotes = []
        set(HighlightNoteRecord())
        guard let library else { return }
        do { set(try HighlightNoteStore.load(in: library)) }
        catch {
            // Read again by the scan's reload (`AppModel.refresh`).
            Self.log.notice("Highlights folder record not read at open: \(GranolaController.errorKind(error), privacy: .public).")
        }
    }

    /// Reads the record again (another device's change), off the main actor.
    func reload() {
        reloadTask?.cancel()
        guard let library else { return }
        reloadTask = Task { [weak self] in
            let loaded = await Task.detached(priority: .utility) { () -> Result<HighlightNoteRecord, Error> in
                Result { try HighlightNoteStore.load(in: library) }
            }.value
            guard let self, !Task.isCancelled, self.library == library else { return }
            switch loaded {
            case .success(let record): self.set(record)
            case .failure(let error):
                Self.log.notice("Highlights folder record not read: \(GranolaController.errorKind(error), privacy: .public).")
            }
        }
    }

    func waitForReload() async { await reloadTask?.value }

    /// The record this device just read or wrote.
    func set(_ record: HighlightNoteRecord) {
        self.record = record
        updateTracked()
    }

    /// The notes books' states name (`BookState.note`: a legacy book note at the root included).
    func setBookNotes(_ paths: Set<String>) {
        guard paths != bookNotes else { return }
        bookNotes = paths
        updateTracked()
    }

    private func updateTracked() {
        let next = record.notePaths.union(bookNotes)
        guard next != trackedPaths else { return }
        trackedPaths = next
        onTrackedChanged()
    }

    // MARK: Retries

    /// Runs `work` again after `retryDelay`, unless it has been tried `maxAttempts` times
    /// (logged, counted, given up: Save All catches up).
    func retry(_ work: HighlightNoteWork, attempt: Int, run: @escaping @MainActor (HighlightNoteWork, Int) -> Void) {
        guard attempt < Self.maxAttempts else {
            Self.log.error("Highlights folder gave up after \(attempt, privacy: .public) tries: \(work.additions.count, privacy: .public) to write, \(work.removals.count, privacy: .public) to remove.")
            return
        }
        let id = UUID()
        retries[id] = Task { [weak self] in
            try? await Task.sleep(for: Self.retryDelay)
            guard let self, !Task.isCancelled else { return }
            self.retries[id] = nil
            run(work, attempt + 1)
        }
    }

    var hasPendingRetries: Bool { !retries.isEmpty }

    func cancelRetries() {
        for task in retries.values { task.cancel() }
        retries = [:]
    }
}
