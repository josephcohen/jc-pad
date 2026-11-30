import Foundation
import Observation

/// A set of library paths kept outside the notes: the notes Claude wrote (`ClaudeNoteLedger`:
/// a draft kept with Keep as Note, an answer saved from a project's box, one the owner marked
/// “Written by Claude”), the ones of those the owner has since edited (`editedURL`, 2026-11-17)
/// and the voice notes
/// (`NotePathLedger.voiceURL`: notes a recording made). `{"paths": [...]}`. Claude's ledgers are
/// shared in `<library>/.ecpad`; voice provenance remains per device. Paths follow renames,
/// moves, Trash and restore (`remap`); Empty Trash drops trashed ones.
@MainActor
@Observable
final class NotePathLedger {
    nonisolated static let fileName = "claude-notes.json"
    nonisolated static let editedFileName = "claude-notes-edited.json"
    nonisolated static let voiceFileName = "voice-notes.json"
    private(set) var paths: Set<String>
    @ObservationIgnored private let url: URL
    @ObservationIgnored private let legacyURL: URL?
    /// Synced in `<library>/.ecpad` (coordinated writes, `refreshSharedIfAvailable`), with or
    /// without a per-device mirror (`legacyURL`).
    @ObservationIgnored private let isShared: Bool
    @ObservationIgnored private let requestDownload: (URL) -> Void
    @ObservationIgnored private let writeShared: (Data, URL) throws -> Void
    @ObservationIgnored private var sharedReady = true
    @ObservationIgnored private var sharedMigration = false
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var loaded = true

    private struct File: Codable, Sendable {
        var paths: [String]
        var sharedMigration: Bool?

        init(paths: [String], sharedMigration: Bool? = nil) {
            self.paths = paths
            self.sharedMigration = sharedMigration
        }
    }

    /// The notes Claude wrote, synced with the notes: `<library>/.ecpad/claude-notes.json`.
    nonisolated static func url(for library: URL) -> URL {
        library.appendingPathComponent(SharedInsights.folderName, isDirectory: true).appendingPathComponent(fileName)
    }

    /// The pre-sync per-device location, retained as a compatibility mirror after migration.
    nonisolated static func legacyURL(for library: URL) -> URL {
        LibraryAIController.defaultURL(for: library).deletingLastPathComponent().appendingPathComponent(fileName)
    }

    /// The voice notes, beside it: `…/Intelligence/<library key>/voice-notes.json`.
    nonisolated static func voiceURL(for library: URL) -> URL {
        LibraryAIController.defaultURL(for: library).deletingLastPathComponent().appendingPathComponent(voiceFileName)
    }

    /// Claude's notes the owner has edited, beside Claude's shared ledger (`sharedURL`):
    /// `<library>/.ecpad/claude-notes-edited.json`.
    nonisolated static func editedURL(besideShared sharedURL: URL) -> URL {
        sharedURL.deletingLastPathComponent().appendingPathComponent(editedFileName)
    }

    /// Reads the ledger; a missing or unreadable file is an empty one.
    init(url: URL, deferLoading: Bool = false) {
        self.url = url
        legacyURL = nil
        isShared = false
        requestDownload = MaterializedFile.requestDownload
        writeShared = SharedLibraryFile.write
        paths = deferLoading ? [] : Set(Self.readFile(url)?.paths ?? [])
        loaded = !deferLoading
        if deferLoading { loadInBackground() }
    }

    /// Opens the shared ledger and merges an unmigrated per-device ledger once. Afterwards the
    /// per-device file is a marked mirror, so a mark removed on another device stays removed.
    init(
        url: URL,
        merging legacyURL: URL,
        requestDownload: @escaping (URL) -> Void = MaterializedFile.requestDownload,
        writeShared: @escaping (Data, URL) throws -> Void = SharedLibraryFile.write,
        deferLoading: Bool = false
    ) {
        self.url = url
        self.legacyURL = legacyURL
        isShared = true
        self.requestDownload = requestDownload
        self.writeShared = writeShared
        if deferLoading {
            paths = []
            loaded = false
            sharedReady = false
            loadInBackground()
            return
        }
        let legacy = Self.readFile(legacyURL)
        paths = Set(legacy?.paths ?? [])
        sharedMigration = legacy?.sharedMigration == true

        switch SharedLibraryFile.read(url, requestDownload: requestDownload) {
        case .downloading:
            sharedReady = false
        case .available(let data):
            if let shared = try? JSONDecoder().decode(File.self, from: data) {
                paths = sharedMigration ? Set(shared.paths) : paths.union(shared.paths)
            }
            try? persistSharedAndLegacy(paths)
        case .missing:
            // AppModel completes this after its first scan, so creating `.ecpad` cannot hide a
            // nested-library offer by making the picked parent look like an established library.
            break
        }
    }

    /// A ledger that only ever lived in `<library>/.ecpad` (no per-device copy to merge): the
    /// shared file is the whole truth, so a mark removed on another device stays removed.
    init(
        sharedURL url: URL,
        requestDownload: @escaping (URL) -> Void = MaterializedFile.requestDownload,
        writeShared: @escaping (Data, URL) throws -> Void = SharedLibraryFile.write,
        deferLoading: Bool = false
    ) {
        self.url = url
        legacyURL = nil
        isShared = true
        self.requestDownload = requestDownload
        self.writeShared = writeShared
        sharedMigration = true
        paths = []
        if deferLoading {
            loaded = false
            loadInBackground()
            return
        }
        switch SharedLibraryFile.read(url, requestDownload: requestDownload) {
        case .downloading: sharedReady = false
        case .available(let data): paths = Set((try? JSONDecoder().decode(File.self, from: data))?.paths ?? [])
        case .missing: break
        }
    }

    func contains(_ path: String) -> Bool { paths.contains(path) }

    private func loadInBackground() {
        guard loading == nil, !loaded else { return }
        let url = url, legacyURL = legacyURL
        loading = Task { [weak self] in
            let state = await Task.detached(priority: .utility) {
                let localURL = legacyURL ?? url
                let pending = MaterializedFile.isPending(localURL)
                return (Self.readFile(localURL), legacyURL.map { _ in SharedLibraryFile.read(url) }, pending)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.loading = nil
            guard !state.2 else { return }
            self.paths = Set(state.0?.paths ?? [])
            if legacyURL != nil { self.sharedMigration = state.0?.sharedMigration == true }
            self.loaded = true
            if case .available(let data)? = state.1,
               let shared = try? JSONDecoder().decode(File.self, from: data) {
                self.paths = self.sharedMigration ? Set(shared.paths) : self.paths.union(shared.paths)
                self.sharedReady = true
            }
        }
    }

    func waitForLoad() async {
        if !loaded { loadInBackground() }
        await loading?.value
    }

    /// Adds `path` (`written`) or takes it out.
    func set(_ path: String, written: Bool) throws {
        var next = paths
        if written { next.insert(path) } else { next.remove(path) }
        try save(next)
    }

    /// A note (or, with `descendants`, a folder's notes) moved from `from` to `to`.
    func remap(from: String, to: String, descendants: Bool = false) throws {
        try save(Set(paths.map { path in
            if path == from { return to }
            if descendants && path.hasPrefix(from + "/") { return to + path.dropFirst(from.count) }
            return path
        }))
    }

    /// Empty Trash: the trashed notes are gone.
    func clearTrash() throws { try save(paths.filter { !$0.hasPrefix(GroupID.trash + "/") }) }

    /// Picks up a copy another device changed, or completes a migration once its placeholder lands.
    func refreshSharedIfAvailable(read: SharedLibraryFile.ReadResult? = nil) throws {
        guard loaded else { loadInBackground(); return }
        guard isShared else { return }
        switch read ?? SharedLibraryFile.read(url, requestDownload: requestDownload) {
        case .downloading:
            sharedReady = false
        case .available(let data):
            sharedReady = true
            guard let shared = try? JSONDecoder().decode(File.self, from: data) else {
                try persistSharedAndLegacy(paths)
                return
            }
            let next = sharedMigration ? Set(shared.paths) : paths.union(shared.paths)
            if sharedMigration {
                let changed = next != paths
                paths = next
                if changed { try persistLegacy(next) }
            } else {
                try persistSharedAndLegacy(next)
            }
        case .missing:
            sharedReady = true
            // A shared-only ledger with no marks writes nothing until its first mark, so an empty
            // file never stands in for another device's that iCloud has not listed yet.
            guard legacyURL != nil || !paths.isEmpty else { return }
            try persistSharedAndLegacy(paths)
        }
    }

    /// Sorted paths. Shared ledgers coordinate an atomic write, then update the marked legacy mirror.
    private func save(_ next: Set<String>) throws {
        guard loaded else { throw SharedLibraryFileError.downloading }
        try MaterializedFile.requireMaterialized(url)
        guard next != paths else { return }
        if isShared {
            guard sharedReady else { throw SharedLibraryFileError.downloading }
            try persistSharedAndLegacy(next)
        } else {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(File(paths: next.sorted())).write(to: url, options: .atomic)
            paths = next
        }
    }

    nonisolated private static func readFile(_ url: URL) -> File? {
        guard let data = try? MaterializedFile.read(url) else { return nil }
        return try? JSONDecoder().decode(File.self, from: data)
    }

    private func persistSharedAndLegacy(_ next: Set<String>) throws {
        let data = try JSONEncoder().encode(File(paths: next.sorted()))
        try writeShared(data, url)
        paths = next
        try persistLegacy(next)
    }

    private func persistLegacy(_ next: Set<String>) throws {
        guard let legacyURL else { return }
        try FileManager.default.createDirectory(at: legacyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(File(paths: next.sorted(), sharedMigration: true)).write(to: legacyURL, options: .atomic)
        sharedMigration = true
    }
}

/// The notes Claude wrote (the ledger every reader checks through `NoteProvenance`).
typealias ClaudeNoteLedger = NotePathLedger

/// Who a card says wrote its note (`NoteProvenance.card`): the writer (the grays), Claude
/// (`claudeCard*`, orange) or Claude with the writer's edits since (`claudeEditedCard*`, blue).
enum CardProvenance: Hashable, Sendable {
    case writer, claude, edited

    /// Claude made it, edited or not.
    var isClaude: Bool { self != .writer }
}

/// Where a note's words come from, for everything that reads notes as the owner's thinking.
/// The one check every reader uses (as `Granola/` imports are checked by path).
enum NoteProvenance {
    /// Claude wrote the note, or it holds highlights (other people's words: `Highlights/`, or a
    /// highlights note the record tracks elsewhere): Library AI's index (folders, Insights, From
    /// Claude), margin notes, Claude's reading and its candidates, related notes, project draft
    /// and synthesis material (My Doc included), session and all-notes analysis, project
    /// suggestions, note activities, the dating export and open loops leave it out. Text search,
    /// browsing and editing still have it. Only the ledger marks a note as Claude's. A project's
    /// Claude Code note (open in the editor since 2026-11-12) is left out the same way; the AI
    /// Doc alone reads it, as the project's research. A project's Highlights page (2026-11-12) the
    /// same: the AI Doc alone reads what the owner typed on it.
    @MainActor
    static func isExcludedFromAI(_ path: String, ledger: ClaudeNoteLedger?, highlightNotes: Set<String> = []) -> Bool {
        ledger?.contains(path) == true || isHighlightNote(path, tracked: highlightNotes) || ClaudeCodeNotes.isNotePath(path)
            || ProjectHighlightsPage.isPagePath(path)
    }

    /// A card Claude made, drawn in the `claudeCard*` orange (owner, 2026-11-16: "claude generated
    /// documents should be a different color from human generated"): a project's Claude Code note,
    /// the AI Doc, or a note the ledger marks as Claude's (`writtenByClaude`). Never a highlights
    /// note (other people's words, kept by the writer) or the writer's own note, with or without an
    /// AI-disclosure line. The one check every card uses (`NoteCard`, `ProjectArtifactCard`).
    static func isClaudeMade(_ type: ProjectItem.ItemType, writtenByClaude: Bool = false) -> Bool {
        writtenByClaude || type == .claudeCode || type == .synthesis
    }

    /// What a card says of who wrote the note (owner, 2026-11-17: "if i edit a claude written note,
    /// it should mark that and be a different color"): Claude-made (`isClaudeMade`) and edited by the
    /// owner in the editor since (`editedByWriter`, the edited ledger) is `.edited`, the blue card;
    /// Claude-made otherwise `.claude`, the orange; anything else the writer's. The AI Doc is
    /// read-only and regenerated, so never edited.
    static func card(_ type: ProjectItem.ItemType, writtenByClaude: Bool = false, editedByWriter: Bool = false) -> CardProvenance {
        guard isClaudeMade(type, writtenByClaude: writtenByClaude) else { return .writer }
        return editedByWriter && type != .synthesis ? .edited : .claude
    }

    /// A highlights note: in the top-level `Highlights/` folder, or one `tracked` names (moved
    /// elsewhere by the owner, a book's earlier note at the root).
    static func isHighlightNote(_ path: String, tracked: Set<String>) -> Bool {
        HighlightNotes.isInFolder(path) || tracked.contains(path)
    }
}
