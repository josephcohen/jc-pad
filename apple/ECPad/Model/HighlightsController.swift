import Foundation
import Observation
import PDFKit

/// The library's highlights for the Highlights page (`HighlightStore`). Every read, extraction and
/// write runs off the main actor, one write at a time.
@MainActor
@Observable
final class HighlightsController {
    /// Newest first.
    private(set) var items: [Highlight] = []

    @ObservationIgnored private var root: URL?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var reloadGeneration = 0
    @ObservationIgnored private var writes: Task<Void, Never>?
    @ObservationIgnored private var orphans: [String: Bool] = [:]
    /// A failed save or removal (the app reports it).
    @ObservationIgnored var onError: (Error) -> Void = { _ in }
    /// After a reload replaced `items` (another device's change, a save).
    @ObservationIgnored var onItemsChanged: () -> Void = {}
    /// Every write this device made (`HighlightStore.write`), on the main actor before the reload:
    /// the app saves what was marked into the `Highlights/` folder.
    @ObservationIgnored var onWritten: ([HighlightWrite]) -> Void = { _ in }

    func open(library: URL?) {
        root = library.map(HighlightStore.root)
        items = []
        reload()
    }

    func reload() {
        reloadTask?.cancel()
        reloadGeneration += 1
        let generation = reloadGeneration
        guard let root else { items = []; return }
        reloadTask = Task { [weak self] in
            let loaded = await Task.detached(priority: .utility) {
                Self.sorted(HighlightStore.all(in: root).flatMap(\.highlights))
            }.value
            guard !Task.isCancelled, let self, self.root == root, self.reloadGeneration == generation else { return }
            if self.items != loaded { self.items = loaded }
            self.onItemsChanged()
        }
    }

    func waitForReload() async { await reloadTask?.value }
    func waitForWrites() async { await writes?.value }

    /// Reads the highlighter strokes of a saved package (`strokes` by page, in Pencil page space)
    /// against its PDF and records what they cover: a document's replace what it had, a note
    /// copy's are added.
    func capture(_ package: MarkupPackage, strokes: [Int: [HighlightStroke]], pdf: URL, now: Date = Date()) {
        let replacing = package.isDocument
        guard replacing || strokes.values.contains(where: { !$0.isEmpty }) else { return }
        enqueue { root in
            var found: [Highlight] = []
            if strokes.values.contains(where: { !$0.isEmpty }) {
                guard let document = PDFDocument(data: try MaterializedFile.read(pdf)) else { throw MarkupError.unreadablePDF }
                found = HighlightExtractor.extract(package: package, pdf: document, strokes: strokes, created: now)
            }
            return try HighlightStore.record(found, packageID: package.id, replacing: replacing, in: root).map { [$0] } ?? []
        }
    }

    /// Records highlights already read (a live-editor markup reads its own on the main actor):
    /// `replacing` what the package had (its ink reopens) or adding to it.
    func record(_ found: [Highlight], packageID: String, replacing: Bool) {
        guard replacing || !found.isEmpty else { return }
        enqueue { root in try HighlightStore.record(found, packageID: packageID, replacing: replacing, in: root).map { [$0] } ?? [] }
    }

    /// A selection's highlight (`NoteHighlights.mark`) shows now, the ones it joined go; the
    /// files follow (the joined ids remembered as removed, so they do not return).
    func add(_ highlight: Highlight, joining joined: [Highlight]) {
        let gone = Set(joined.map(HighlightNotes.key) + [HighlightNotes.key(highlight)])
        items = Self.sorted(items.filter { !gone.contains(HighlightNotes.key($0)) } + [highlight])
        enqueue { root in try HighlightStore.add(highlight, joining: joined, in: root) }
    }

    /// Highlights whose words were edited, with their new quote and anchor (`NoteHighlights.reanchored`).
    func update(_ changed: [Highlight]) {
        guard !changed.isEmpty else { return }
        for highlight in changed {
            if let index = items.firstIndex(where: { $0.id == highlight.id && $0.packageID == highlight.packageID }) { items[index] = highlight }
        }
        enqueue { root in try HighlightStore.update(changed, in: root) }
    }

    /// Whether a selection's highlight no longer finds its words in `text` (its note's, written at
    /// `stamp`). Memoized: the Highlights pages ask on every render (2026-10-22 lesson).
    func isOrphan(_ highlight: Highlight, in text: String, stamp: Date) -> Bool {
        let key = [HighlightNotes.key(highlight), highlight.anchor?.quote ?? highlight.quote,
                   String(stamp.timeIntervalSinceReferenceDate), String(text.utf8.count)].joined(separator: "\u{1}")
        if let known = orphans[key] { return known }
        let gone = NoteHighlights.resolve(highlight, in: text) == nil
        if orphans.count > 2_000 { orphans = [:] }
        orphans[key] = gone
        return gone
    }

    /// Removes one highlight now; the file follows (and remembers it, so it does not return).
    func remove(_ highlight: Highlight) {
        items.removeAll { $0.id == highlight.id && $0.packageID == highlight.packageID }
        enqueue { root in try HighlightStore.remove(id: highlight.id, packageID: highlight.packageID, in: root).map { [$0] } ?? [] }
    }

    /// A note renamed or moved: its highlights follow it.
    func remap(from: String, to: String, descendants: Bool) {
        guard items.contains(where: { $0.notePath.map { HighlightStore.remapped($0, from: from, to: to, descendants: descendants) != nil } ?? false }) else { return }
        for index in items.indices {
            if let path = items[index].notePath,
               let moved = HighlightStore.remapped(path, from: from, to: to, descendants: descendants) {
                items[index].notePath = moved
            }
        }
        enqueue { root in try HighlightStore.remap(from: from, to: to, descendants: descendants, in: root) }
    }

    /// Runs `work` after the writes before it, off the main actor, reports what it wrote, then reloads.
    private func enqueue(_ work: @escaping @Sendable (URL) throws -> [HighlightWrite]) {
        guard let root else { return }
        let previous = writes
        writes = Task { [weak self] in
            await previous?.value
            let result = await Task.detached(priority: .utility) { Result(catching: { try work(root) }) }.value
            guard let self, self.root == root else { return }
            switch result {
            case .failure(let error): self.onError(error)
            case .success(let written): if !written.isEmpty { self.onWritten(written) }
            }
            self.reload()
            await self.reloadTask?.value
        }
    }

    /// Newest save first; one save's passages in reading order (page, then as stored).
    nonisolated static func sorted(_ highlights: [Highlight]) -> [Highlight] {
        highlights.enumerated().sorted { lhs, rhs in
            let (a, b) = (lhs.element, rhs.element)
            if a.created != b.created { return a.created > b.created }
            if a.packageID != b.packageID { return a.packageID < b.packageID }
            if a.page != b.page { return a.page < b.page }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }
}
