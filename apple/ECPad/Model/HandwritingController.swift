import CoreGraphics
import Foundation
import Observation
import os

/// The library's handwriting files (`HandwritingStore`): every read and write off the main actor,
/// one change at a time in the order asked (a save before a rename's move), each note's file
/// written only when what it holds changed. Remembers what this device last read or wrote of each
/// file, so only another device's change reloads the open note (never an echo of its own write).
@MainActor
@Observable
final class HandwritingController {
    /// Notes with handwriting: lists say "Handwritten" for one with no typed text.
    private(set) var paths: Set<String> = []
    /// Bumped when `paths` changes (list caches key on it).
    private(set) var revision = 0
    /// iPhone/iPad: the Pencil's tools are showing (the toolbar's Done puts them away).
    var toolsShown = false
    /// iPhone/iPad: the floating tool picker covers the top bar (the note's actions move to the
    /// bottom bar, `ToolPickerPlacement`).
    var pickerCoversTop = false

    @ObservationIgnored private(set) var root: URL?
    @ObservationIgnored private var writes: Task<Void, Never>?
    @ObservationIgnored private var listing: Task<Void, Never>?
    @ObservationIgnored private var listingGeneration = 0
    /// What this device changed while a listing was running: newer than that listing's result.
    @ObservationIgnored private var changedDuringListing: [String: Bool]?
    /// What this device last read or wrote, per note path (`HandwritingStamp`).
    @ObservationIgnored private var seen: [String: HandwritingStamp] = [:]
    /// The groups last written per note path (an unchanged save writes nothing).
    @ObservationIgnored private var written: [String: [MarkupInkGroup]] = [:]
    /// The open note's ink changed and is not saved yet.
    @ObservationIgnored private(set) var dirtyPath: String?
    /// The highlight ids last recorded from each note's handwriting this session
    /// (`recordHandwritingHighlights`: recorded again only when they change).
    @ObservationIgnored var recordedHighlights: [String: [String]] = [:]
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored var onError: (Error) -> Void = { _ in }
    /// Bumped by every load of the open note's ink: a slower read for a note left since is dropped.
    @ObservationIgnored var loadGeneration = 0

    static let log = Logger(subsystem: "com.eddie.ecpad", category: "handwriting")
    /// How long after the last stroke the ink is saved (the note's autosave pause).
    static let saveDelay: Duration = .milliseconds(600)

    func open(library: URL?) {
        root = library.map(HandwritingStore.root)
        paths = []
        revision &+= 1
        seen = [:]
        written = [:]
        changedDuringListing = nil
        listingGeneration += 1
        dirtyPath = nil
        saveTask?.cancel()
        saveTask = nil
        toolsShown = false
        pickerCoversTop = false
    }

    func waitForWrites() async { await writes?.value }
    func waitForListing() async { await listing?.value }

    // MARK: Reading

    /// The note's handwriting, read off the main actor; what was read is remembered as seen.
    func read(_ path: String) async -> HandwritingRead {
        guard let root else { return .none }
        await writes?.value
        let (read, stamp) = await Task.detached(priority: .userInitiated) {
            (HandwritingStore.read(path: path, in: root), HandwritingStore.stamp(path: path, in: root))
        }.value
        guard self.root == root else { return .none }
        seen[path] = stamp
        if case .ink(let file) = read { written[path] = file.groups }
        if case .unreadable = read {
            Self.log.error("handwriting file unreadable or from a newer version; left as it is")
        }
        return read
    }

    /// Whether the note's file changed since this device last read or wrote it.
    func changedElsewhere(_ path: String) async -> Bool {
        guard let root, dirtyPath != path else { return false }
        await writes?.value
        let now = await Task.detached(priority: .utility) { HandwritingStore.stamp(path: path, in: root) }.value
        guard self.root == root, dirtyPath != path else { return false }
        return now != (seen[path] ?? HandwritingStamp.none)
    }

    // MARK: Saving

    /// The open note's ink changed: saved after the pause (`save` then does it).
    func inkChanged(_ path: String, hasInk: Bool, save: @escaping @MainActor () -> Void) {
        dirtyPath = path
        setHasInk(path, hasInk)
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled, self != nil else { return }
            save()
        }
    }

    /// Writes `sources` frozen against `text` for `path`, after the writes before it; nothing when
    /// the groups are what was last written for it.
    func save(path: String, text: String, width: CGFloat, sources: [HandwritingInk.Source]) {
        if dirtyPath == path { dirtyPath = nil }
        saveTask?.cancel()
        saveTask = nil
        setHasInk(path, !sources.isEmpty)
        enqueue { root, written in
            let groups = HandwritingInk.freeze(sources, text: text)
            guard groups != written(path) else { return nil }
            let file = HandwritingFile(note: path, modified: Date(), width: width, groups: groups)
            try HandwritingStore.write(file, in: root)
            return Written(path: path, groups: groups, stamp: HandwritingStore.stamp(path: path, in: root))
        }
    }

    /// Drops an unsaved change (the note's file could not be read: nothing is written over it).
    func discardPending() {
        dirtyPath = nil
        saveTask?.cancel()
        saveTask = nil
    }

    /// A note renamed or moved (or a folder, every listed note under it): each note's file follows.
    func remap(_ moves: [(from: String, to: String)]) {
        let moves = moves.filter { $0.from != $0.to }
        guard !moves.isEmpty else { return }
        for move in moves {
            let had = paths.contains(move.from)
            setHasInk(move.from, false)
            if had { setHasInk(move.to, true) }
            if dirtyPath == move.from { dirtyPath = move.to }
        }
        // What was read or written for the old path moves when the file does, after any save
        // queued before it (a save just before a rename is recorded under the old path first).
        for move in moves {
            let from = move.from, to = move.to
            enqueue { root, written in
                try HandwritingStore.move(from: from, to: to, in: root)
                return Written(path: to, groups: written(from), stamp: HandwritingStore.stamp(path: to, in: root), movedFrom: from)
            }
        }
    }

    /// Notes deleted for good (Empty Trash): their files go.
    func remove(_ removed: [String]) {
        guard !removed.isEmpty else { return }
        for path in removed {
            setHasInk(path, false)
            seen[path] = nil
            written[path] = nil
        }
        for path in removed {
            enqueue { root, _ in
                try HandwritingStore.remove(path: path, in: root)
                return Written(path: path, groups: nil, stamp: .none)
            }
        }
    }

    // MARK: The list's "Handwritten"

    func setHasInk(_ path: String, _ hasInk: Bool) {
        changedDuringListing?[path] = hasInk
        if hasInk ? paths.insert(path).inserted : paths.remove(path) != nil { revision &+= 1 }
    }

    /// Which of the library's `notes` have handwriting (one directory listing, off the main actor).
    func refreshPaths(_ notes: [String]) {
        guard let root else { return }
        listingGeneration += 1
        let generation = listingGeneration
        // Kept across a listing that replaces one still running: its changes are newer than both.
        if changedDuringListing == nil { changedDuringListing = [:] }
        listing = Task { [weak self] in
            let found = await Task.detached(priority: .utility) { HandwritingStore.paths(withInk: notes, in: root) }.value
            guard let self, self.root == root, self.listingGeneration == generation else { return }
            // What this device saved, moved or removed meanwhile is newer than the listing, and
            // so is the open note's unsaved ink.
            var next = found
            for (path, hasInk) in self.changedDuringListing ?? [:] {
                if hasInk { next.insert(path) } else { next.remove(path) }
            }
            self.changedDuringListing = nil
            if let dirty = self.dirtyPath { if self.paths.contains(dirty) { next.insert(dirty) } else { next.remove(dirty) } }
            if next != self.paths {
                self.paths = next
                self.revision &+= 1
            }
        }
    }

    // MARK: One change at a time

    /// What a write leaves: the path, the groups now on disk (nil: unknown, re-read next time),
    /// the file's stamp, and for a move the path it left.
    struct Written: Sendable {
        var path: String
        var groups: [MarkupInkGroup]?
        var stamp: HandwritingStamp
        var movedFrom: String?
    }

    private func enqueue(_ work: @escaping @Sendable (URL, @Sendable (String) -> [MarkupInkGroup]?) throws -> Written?) {
        guard let root else { return }
        let previous = writes
        let known = written
        writes = Task { [weak self] in
            await previous?.value
            // What was written before this one (the write before may have changed it).
            let current = self?.written ?? known
            let result = await Task.detached(priority: .utility) {
                Result { try work(root) { current[$0] } }
            }.value
            self?.finish(result, root: root)
        }
    }

    private func finish(_ result: Result<Written?, Error>, root: URL) {
        guard self.root == root else { return }
        switch result {
        case .success(let done):
            guard let done else { return }
            if let from = done.movedFrom {
                seen[from] = nil
                written[from] = nil
            }
            seen[done.path] = done.stamp
            if let groups = done.groups { written[done.path] = groups } else { written[done.path] = nil }
        case .failure(let error):
            Self.log.error("handwriting write failed: \(String(describing: type(of: error)), privacy: .public)")
            onError(error)
        }
    }
}
