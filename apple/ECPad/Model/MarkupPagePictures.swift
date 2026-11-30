import CoreGraphics
import Foundation
import PDFKit

/// A document's page pictures for Mark Up, drawn when a page is shown (2026-11-24; Eddie could
/// not annotate a PDF longer than 150 pages: opening one drew every page up front, ~7.9 MB each
/// for a Letter page at 1600 px). The PDF stays open for the annotator's life; its pages' sizes
/// are read once at open (no drawing), and each picture is drawn on request, exactly as before
/// (`MarkupPageImages.image`: white paper, the page's media box at its Pencil size). A small set
/// of the latest pictures is kept; older ones are let go (a page on screen holds its own).
///
/// An actor: PDFKit is not safe to use from two threads on one document, so every use of it is
/// here, one at a time. `picture(_:)` never suspends, so two requests for one page are drawn
/// once: the second finds the first's picture.
actor MarkupPagePictures {
    /// Pictures kept: the pages on screen and a neighbour or two each way (8 Letter pages ≈ 63 MB).
    static let keptPages = 8

    /// Each page's Pencil-space size (`MarkupExport.pixelSize`), the size its picture is drawn at.
    nonisolated let sizes: [CGSize]
    private let document: PDFDocument?
    /// Pictures given rather than drawn (`MarkupPaperSession.load(pages:markups:)`): always kept.
    private let given: [MarkupPageImage]
    private var kept: [Int: MarkupPageImage] = [:]
    /// Kept pages, least recently asked for first.
    private var order: [Int] = []
    /// Pictures drawn so far (tests).
    private(set) var drawnCount = 0

    private init(document: PDFDocument?, sizes: [CGSize], given: [MarkupPageImage]) {
        self.document = document
        self.sizes = sizes
        self.given = given
    }

    /// Pages already drawn (tests, and documents given their pictures).
    init(pictures: [MarkupPageImage]) {
        self.init(document: nil, sizes: pictures.map(\.size), given: pictures)
    }

    /// The PDF at `url` with its pages' sizes, read off the main actor; nil for a file still
    /// downloading (never a partial document), unreadable or without pages.
    static func open(_ url: URL) async -> MarkupPagePictures? {
        await Task.detached(priority: .userInitiated) {
            guard !MaterializedFile.isPending(url), let document = PDFDocument(url: url), document.pageCount > 0 else { return nil }
            var sizes: [CGSize] = []
            sizes.reserveCapacity(document.pageCount)
            for index in 0..<document.pageCount {
                guard let page = document.page(at: index) else { return nil }
                sizes.append(MarkupExport.pixelSize(forPoints: MarkupExport.displaySize(of: page)))
            }
            return MarkupPagePictures(document: document, sizes: sizes, given: [])
        }.value
    }

    /// Page `index`'s picture: kept, else drawn now (nil when the caller no longer wants it).
    func picture(_ index: Int) -> MarkupPageImage? {
        if given.indices.contains(index) { return given[index] }
        if let picture = kept[index] {
            order.removeAll { $0 == index }
            order.append(index)
            return picture
        }
        guard !Task.isCancelled, let document, let page = document.page(at: index) else { return nil }
        let drawn = autoreleasepool { MarkupPageImages.image(page) }
        drawnCount += 1
        guard let drawn else { return nil }
        let picture = MarkupPageImage(image: drawn)
        kept[index] = picture
        order.append(index)
        while order.count > Self.keptPages { kept[order.removeFirst()] = nil }
        return picture
    }

    /// Pages whose pictures are kept now (tests).
    var keptIndices: Set<Int> { Set(kept.keys) }

    /// Searches the open PDF off the main actor and returns every match's page index and Pencil-space rects.
    func search(_ query: String) -> [PDFSearchMatch] {
        guard let document else { return [] }
        let selections = PDFSearchController.findSelections(for: query, in: document)
        return selections.enumerated().compactMap { index, selection in
            PDFSearchGeometry.match(id: index, selection: selection, in: document)
        }
    }
}
