import Foundation
import Observation

/// The library's books: their reading state (`.ecpad/books/`, for cards and the reader), the book
/// open in the reader, and every write (state + the Highlights page's mirror), one at a time
/// off the main actor.
@MainActor
@Observable
final class BooksController {
    /// By book id.
    private(set) var states: [String: BookState] = [:]
    /// The book open in the reader.
    var reader: BookReader?
    /// The library path being opened (its card shows it is working).
    private(set) var opening: String?

    @ObservationIgnored private(set) var root: URL?
    @ObservationIgnored private var highlightsRoot: URL?
    @ObservationIgnored private var writes: Task<Void, Never>?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored var onError: (Error) -> Void = { _ in }
    /// A save changed what the Highlights page lists.
    @ObservationIgnored var onHighlightsChanged: () -> Void = {}
    /// The mirror's write (`HighlightStore.write`), on the main actor: the same sink as the
    /// Highlights page's own writes.
    @ObservationIgnored var onHighlightsWritten: ([HighlightWrite]) -> Void = { _ in }
    /// The states were read again (a library opening, another device's change).
    @ObservationIgnored var onStatesLoaded: () -> Void = {}

    func open(library: URL?) {
        reader = nil
        root = library.map(BookStore.root)
        highlightsRoot = library.map(HighlightStore.root)
        states = [:]
        reload()
    }

    /// Reads every book's state (another device's change, a library opening).
    func reload() {
        reloadTask?.cancel()
        guard let root else { return }
        reloadTask = Task { [weak self] in
            let loaded = await Task.detached(priority: .utility) { BookStore.all(in: root) }.value
            guard let self, !Task.isCancelled, self.root == root else { return }
            let states = Dictionary(loaded.map { ($0.bookID, $0) }, uniquingKeysWith: { first, _ in first })
            if self.states != states { self.states = states }  // a rescan with nothing new redraws nothing
            if let reader = self.reader, let stored = self.states[reader.state.bookID] { reader.merge(stored) }
            self.onStatesLoaded()
        }
    }

    func waitForReload() async { await reloadTask?.value }
    func waitForWrites() async {
        await closing?.value
        await writes?.value
    }

    func state(_ bookID: String) -> BookState? { states[bookID] }

    /// Saves a book's state and its highlights' mirror; highlights removed on the Highlights page
    /// (by any build) stay removed here.
    func save(_ state: BookState) {
        states[state.bookID] = state
        guard let root, let highlightsRoot else { return }
        let previous = writes
        writes = Task { [weak self] in
            await previous?.value
            let result = await Task.detached(priority: .utility) { () -> Result<(gone: [String], write: HighlightWrite?), Error> in
                Result {
                    var state = state
                    let mirrored = try BookStore.mirror(state, highlightsRoot: highlightsRoot)
                    let gone = Set(mirrored.removed).intersection(state.highlights.map(\.id))
                    if !gone.isEmpty {
                        state.highlights.removeAll { gone.contains($0.id) }
                        state.removed = Array(Set(state.removed).union(gone)).sorted()
                    }
                    try BookStore.write(state, in: root)
                    return (Array(gone), mirrored.write)
                }
            }.value
            guard let self, self.root == root else { return }
            switch result {
            case .failure(let error): self.onError(error)
            case .success(let saved):
                if let write = saved.write { self.onHighlightsWritten([write]) }
                if !saved.gone.isEmpty { self.reload() }
                self.onHighlightsChanged()
            }
        }
    }

    /// The Highlights page removed one of a book's passages: the book forgets it too.
    func removeHighlight(id: String, bookID: String) {
        if let reader, reader.state.bookID == bookID {
            reader.removeHighlight(id)
            reader.saveNow()
            return
        }
        guard var state = states[bookID] else { return }
        state.highlights.removeAll { $0.id == id }
        if !state.removed.contains(id) { state.removed.append(id) }
        save(state)
    }

    /// Opens the book at `url` (library path `path`) in the reader, at its saved place or at
    /// `anchor`. Parsing and unpacking run off the main actor.
    func openBook(at url: URL, path: String, anchor: BookTextAnchor? = nil) async throws {
        if let reader, reader.path == path {
            if let anchor { reader.open(anchor) }
            return
        }
        opening = path
        defer { opening = nil }
        let prepared = try await Task.detached(priority: .userInitiated) { try BookStore.prepare(url) }.value
        let bookID = prepared.book.bookID
        var stored = states[bookID]
        if let root, stored == nil {
            stored = await Task.detached(priority: .userInitiated) { try? BookStore.load(bookID: bookID, in: root) }.value ?? nil
        }
        let reader = BookReader(book: prepared.book, folder: prepared.folder, path: path,
                                state: stored ?? BookState(bookID: bookID), opening: anchor)
        reader.onSave = { [weak self] in self?.save($0) }
        self.reader = reader
    }

    /// The book's note and what it holds (`BookState.note`): the reader's state when it is
    /// open, else the stored one, saved either way. Ids already recorded stay.
    func recordNote(bookID: String, path: String, exported: [String]) {
        let known = (reader?.state.bookID == bookID ? reader?.state.note : states[bookID]?.note)
        let ids = Array(Set(known?.exported ?? []).union(exported)).sorted()
        let record = BookNoteRecord(path: path, exported: ids)
        guard known != record else { return }
        if let reader, reader.state.bookID == bookID {
            reader.recordNote(record)
            return
        }
        guard var state = states[bookID] else { return }
        state.note = record
        save(state)
    }

    /// The reader closed: the margin's last ink is kept, then its place and marks are saved.
    func closeReader() {
        guard let reader else { return }
        self.reader = nil
        let previous = closing
        closing = Task { @MainActor in
            await previous?.value
            await reader.flushMargin?()
            reader.saveNow()
        }
    }

    @ObservationIgnored private var closing: Task<Void, Never>?

    /// A book renamed or moved in the library: its state follows (cards find it by id anyway).
    func remap(from: String, to: String, descendants: Bool) {
        for state in states.values {
            guard let path = state.path, let moved = HighlightStore.remapped(path, from: from, to: to, descendants: descendants) else { continue }
            var updated = state
            updated.path = moved
            save(updated)
        }
        if let reader, let moved = HighlightStore.remapped(reader.path, from: from, to: to, descendants: descendants) { reader.path = moved }
    }
}
