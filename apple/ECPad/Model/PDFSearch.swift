import CoreGraphics
import Foundation
import Observation
import PDFKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// One match of a PDF search on a specific page, with its bounding boxes in that page's Pencil
/// space (pixels, y down, longest side 1600 px: `MarkupExport`), for annotators that render page
/// images (`PaperAnnotatorView`, `MacMarkupView`) rather than a `PDFView`.
struct PDFSearchMatch: Equatable, Identifiable, Sendable {
    let id: Int
    let pageIndex: Int
    let rects: [CGRect]
}

/// PDF page space → Pencil page space (the inverse of `HighlightGeometry`, handling every page
/// rotation). Pure; tested in `PDFSearchTests`.
enum PDFSearchGeometry {
    static func pencilRect(_ pdfRect: CGRect, on page: PDFPage) -> CGRect {
        let display = MarkupExport.displaySize(of: page)
        let pencil = MarkupExport.pixelSize(forPoints: display)
        guard display.width > 0, display.height > 0 else { return .zero }
        let transform = page.transform(for: .mediaBox)
        let transformed = pdfRect.applying(transform)
        let sx = pencil.width / display.width
        let sy = pencil.height / display.height
        // `transform(for: .mediaBox)` yields displayed page space (y up, origin bottom-left);
        // Pencil space is y down from top-left.
        return CGRect(
            x: transformed.minX * sx,
            y: (display.height - transformed.maxY) * sy,
            width: transformed.width * sx,
            height: transformed.height * sy
        )
    }

    /// Converts a `PDFSelection` into one `PDFSearchMatch` in its first page's Pencil space.
    static func match(id: Int, selection: PDFSelection, in document: PDFDocument) -> PDFSearchMatch? {
        guard let page = selection.pages.first else { return nil }
        let pageIndex = document.index(for: page)
        guard pageIndex != NSNotFound else { return nil }
        let lines = selection.selectionsByLine()
        let rawRects: [CGRect] = (lines.isEmpty ? [selection] : lines).compactMap { line in
            let bounds = line.bounds(for: page)
            return bounds.isEmpty ? nil : pencilRect(bounds, on: page)
        }
        guard !rawRects.isEmpty else { return nil }
        return PDFSearchMatch(id: id, pageIndex: pageIndex, rects: rawRects)
    }
}

/// Searches within an open PDF (`PDFView` in `PDFPreview` / `BesidePane`, or `MarkupPagePictures`
/// in `PaperAnnotatorView` / `MacMarkupView`). Supports case- and diacritic-insensitive search,
/// Previous/Next wrap-around, match count, active-match emphasis, and survival across `MarkedPDF`
/// document swaps.
@MainActor
@Observable
final class PDFSearchController {
    var isPresented = false
    var query = ""
    private(set) var matches: [PDFSelection] = []
    private(set) var pageMatches: [PDFSearchMatch] = []
    private(set) var currentIndex: Int?
    private(set) var isSearching = false
    /// Incremented whenever the search bar is explicitly opened or re-invoked (`⌘F`), so the
    /// field requests focus and selects its existing query.
    private(set) var focusToken = 0
    /// Incremented whenever the active match changes so views jump/scroll to it.
    private(set) var navigationToken = 0

    /// Debounce before running a live keystroke search (tests set `.zero` for determinism).
    @ObservationIgnored var debounce: Duration = .milliseconds(120)
    @ObservationIgnored private weak var document: PDFDocument?
    @ObservationIgnored private var pageSearch: (@Sendable (String) async -> [PDFSearchMatch])?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var searchGeneration = 0

    /// Called after matches or the current match change so a hosted `PDFView` updates highlights.
    @ObservationIgnored var onUpdate: ((_ navigate: Bool) -> Void)?

    var isPageMode: Bool { pageSearch != nil }

    var matchCount: Int { isPageMode ? pageMatches.count : matches.count }

    var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var currentSelection: PDFSelection? {
        guard !isPageMode, let index = currentIndex, matches.indices.contains(index) else { return nil }
        return matches[index]
    }

    var currentPageMatch: PDFSearchMatch? {
        guard isPageMode, let index = currentIndex, pageMatches.indices.contains(index) else { return nil }
        return pageMatches[index]
    }

    /// Page index of the current match (0-based), for jumping in either mode.
    var currentPageIndex: Int? {
        if isPageMode { return currentPageMatch?.pageIndex }
        guard let selection = currentSelection, let page = selection.pages.first, let document else { return nil }
        let index = document.index(for: page)
        return index == NSNotFound ? nil : index
    }

    /// Quiet inline status beside the field (`"3 of 14"`, `"No matches"`, `"Searching…"`).
    var statusText: String {
        guard !trimmedQuery.isEmpty else { return "" }
        if isSearching && matchCount == 0 { return "Searching…" }
        if matchCount == 0 { return "No matches" }
        let current = (currentIndex ?? 0) + 1
        return "\(current) of \(matchCount)"
    }

    /// Connects a `PDFDocument` (viewer mode). When a `MarkedPDF` replaces the bare file, re-runs
    /// an active search against the new document while preserving the current match index without
    /// jarring scroll jumps.
    func attach(document: PDFDocument?) {
        let same = self.document === document
        self.document = document
        pageSearch = nil
        guard !same else { return }
        if isPresented, !trimmedQuery.isEmpty {
            runSearch(trimmedQuery, preserveIndex: currentIndex, navigate: false)
        } else {
            clearResults(notify: false)
        }
    }

    /// Connects a page-level async searcher (annotator mode: `MarkupPagePictures`).
    func attachPageSearch(_ searcher: @escaping @Sendable (String) async -> [PDFSearchMatch]) {
        document = nil
        pageSearch = searcher
        if isPresented, !trimmedQuery.isEmpty {
            runSearch(trimmedQuery, preserveIndex: currentIndex, navigate: false)
        }
    }

    /// Opens the search bar and focuses its field; optional `seed` fills the query (e.g. `⌘E` or
    /// following a Highlights text-fragment link into a PDF).
    func present(seed: String? = nil) {
        isPresented = true
        focusToken &+= 1
        if let seed {
            let cleaned = seed.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                query = cleaned
                runSearch(cleaned, preserveIndex: nil, navigate: true)
                return
            }
        }
        if !trimmedQuery.isEmpty && matchCount == 0 {
            runSearch(trimmedQuery, preserveIndex: nil, navigate: true)
        }
    }

    /// Closes the search bar and clears search highlights on the PDF (keeps `query` so pressing
    /// `⌘F` again lets the user resume or type over it, standard macOS/iOS behavior).
    func dismiss() {
        searchTask?.cancel()
        searchTask = nil
        searchGeneration &+= 1
        isPresented = false
        isSearching = false
        clearResults(notify: true)
    }

    /// Resets everything when switching to a different PDF.
    func reset() {
        searchTask?.cancel()
        searchTask = nil
        searchGeneration &+= 1
        isPresented = false
        query = ""
        isSearching = false
        document = nil
        pageSearch = nil
        clearResults(notify: false)
    }

    /// Updates the query text and schedules a debounced search (`immediate: true` runs at once).
    func setQuery(_ value: String, immediate: Bool = false) {
        if query != value { query = value }
        searchTask?.cancel()
        searchTask = nil
        let needle = trimmedQuery
        guard !needle.isEmpty else {
            searchGeneration &+= 1
            isSearching = false
            clearResults(notify: true)
            return
        }
        if immediate || debounce == .zero {
            runSearch(needle, preserveIndex: nil, navigate: true)
        } else {
            let delay = debounce
            searchTask = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self else { return }
                self.runSearch(needle, preserveIndex: nil, navigate: true)
            }
        }
    }

    /// Jumps to the next match (wrapping from the last back to the first).
    func next() {
        guard matchCount > 0 else { return }
        currentIndex = ((currentIndex ?? -1) + 1) % matchCount
        navigationToken &+= 1
        onUpdate?(true)
    }

    /// Jumps to the previous match (wrapping from the first to the last).
    func previous() {
        guard matchCount > 0 else { return }
        let current = currentIndex ?? 0
        currentIndex = (current - 1 + matchCount) % matchCount
        navigationToken &+= 1
        onUpdate?(true)
    }

    /// All match rects on a specific page (annotator mode), distinguishing the active match.
    func pageHighlights(for pageIndex: Int) -> (others: [CGRect], current: [CGRect]) {
        guard isPresented, isPageMode, !pageMatches.isEmpty else { return ([], []) }
        var others: [CGRect] = []
        var current: [CGRect] = []
        for (index, match) in pageMatches.enumerated() where match.pageIndex == pageIndex {
            if index == currentIndex { current.append(contentsOf: match.rects) }
            else { others.append(contentsOf: match.rects) }
        }
        return (others, current)
    }

    /// Applies the current search highlights (and optionally scrolls to the active match) onto a
    /// live `PDFView`. Safe against document swaps: ignores selections not owned by `pdfView.document`.
    func apply(to pdfView: PDFView, navigate: Bool, theme: Theme = .standard) {
        guard isPresented, !isPageMode, let doc = pdfView.document, !matches.isEmpty,
              matches.first?.pages.first?.document === doc else {
            if pdfView.highlightedSelections != nil { pdfView.highlightedSelections = nil }
            return
        }
        let regularColor = theme.pdfSearchMatch.platform
        let activeColor = theme.pdfSearchCurrentMatch.platform
        for (index, selection) in matches.enumerated() {
            selection.color = (index == currentIndex) ? activeColor : regularColor
        }
        pdfView.highlightedSelections = matches
        if navigate, let active = currentSelection, active.pages.first?.document === doc {
            pdfView.setCurrentSelection(active, animate: true)
            pdfView.go(to: active)
        }
    }

    /// Synchronously searches `document` with PDFKit's standard case- and diacritic-insensitive
    /// options. Exposed for direct unit testing and shared by `MarkupPagePictures`.
    nonisolated static func findSelections(for query: String, in document: PDFDocument) -> [PDFSelection] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        return document.findString(needle, withOptions: [.caseInsensitive, .diacriticInsensitive])
    }

    // MARK: Private

    private func clearResults(notify: Bool) {
        matches = []
        pageMatches = []
        currentIndex = nil
        if notify { onUpdate?(false) }
    }

    private func runSearch(_ needle: String, preserveIndex: Int?, navigate: Bool) {
        searchGeneration &+= 1
        let generation = searchGeneration
        if let pageSearch {
            isSearching = true
            searchTask = Task { [weak self] in
                let found = await pageSearch(needle)
                guard !Task.isCancelled, let self, self.searchGeneration == generation else { return }
                self.isSearching = false
                self.pageMatches = found
                self.matches = []
                if found.isEmpty {
                    self.currentIndex = nil
                } else if let preserveIndex {
                    self.currentIndex = min(preserveIndex, found.count - 1)
                } else {
                    self.currentIndex = 0
                }
                if navigate && !found.isEmpty { self.navigationToken &+= 1 }
                self.onUpdate?(navigate)
            }
            return
        }
        guard let document else {
            isSearching = false
            clearResults(notify: true)
            return
        }
        isSearching = false
        let found = Self.findSelections(for: needle, in: document)
        matches = found
        pageMatches = []
        if found.isEmpty {
            currentIndex = nil
        } else if let preserveIndex {
            currentIndex = min(preserveIndex, found.count - 1)
        } else {
            currentIndex = 0
        }
        if navigate && !found.isEmpty { navigationToken &+= 1 }
        onUpdate?(navigate)
    }
}
