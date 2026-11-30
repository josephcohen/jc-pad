import CoreGraphics
import CoreTransferable
import Foundation
import PaperKit
import PDFKit
import PencilKit
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Pencil's page space and the annotated PDF a document shares.
///
/// Every page is drawn for Pencil at its displayed (rotated) box scaled so the longest side is
/// 1600 px, and ink is stored in that space (not the canvas's points), so it lands on the same
/// spot whatever width the page is shown at: the iPhone Duo folded or open, an iPad.
enum MarkupExport {
    static let pageLongSide: CGFloat = 1_600

    /// The page as it is displayed: its media box, turned by the page's rotation.
    static func displaySize(of page: PDFPage) -> CGSize {
        let bounds = page.bounds(for: .mediaBox)
        return page.rotation % 180 == 0 ? bounds.size : CGSize(width: bounds.height, height: bounds.width)
    }

    /// Pencil's page space for a page of `size` points.
    static func pixelSize(forPoints size: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return .zero }
        let scale = pageLongSide / max(size.width, size.height)
        return CGSize(width: floor(size.width * scale), height: floor(size.height * scale))
    }

    static func drawingName(page index: Int) -> String { "page-\(index + 1).drawing" }
    /// A page's PaperKit marks (2026-11-18: shapes, text, Number badges and strokes).
    static func paperName(page index: Int) -> String { "page-\(index + 1).paper" }

    /// Ink drawn on a canvas `canvasWidth` points wide, in the page's Pencil space (`pageWidth` px).
    static func pageDrawing(_ drawing: PKDrawing, canvasWidth: CGFloat, pageWidth: CGFloat) -> PKDrawing {
        guard canvasWidth > 0, pageWidth > 0 else { return drawing }
        let scale = pageWidth / canvasWidth
        return drawing.transformed(using: CGAffineTransform(scaleX: scale, y: scale))
    }

    /// Page-space ink as a canvas `canvasWidth` points wide shows it.
    static func canvasDrawing(_ drawing: PKDrawing, canvasWidth: CGFloat, pageWidth: CGFloat) -> PKDrawing {
        guard canvasWidth > 0, pageWidth > 0 else { return drawing }
        let scale = canvasWidth / pageWidth
        return drawing.transformed(using: CGAffineTransform(scaleX: scale, y: scale))
    }

    /// The saved ink files of `package` (in `folder`) by page index.
    static func savedDrawings(_ package: MarkupPackage, in folder: URL) -> [Int: Data] {
        var result: [Int: Data] = [:]
        for name in package.drawingFiles {
            guard let index = pageIndex(drawing: name),
                  let data = try? MaterializedFile.read(folder.appendingPathComponent(name)) else { continue }
            result[index] = data
        }
        return result
    }

    static func pageIndex(drawing name: String) -> Int? {
        guard name.hasPrefix("page-"), name.hasSuffix(".drawing"),
              let number = Int(name.dropFirst(5).dropLast(8)), number > 0 else { return nil }
        return number - 1
    }

    static func pageIndex(paper name: String) -> Int? {
        guard name.hasPrefix("page-"), name.hasSuffix(".paper"),
              let number = Int(name.dropFirst(5).dropLast(6)), number > 0 else { return nil }
        return number - 1
    }

    /// The saved PaperKit pages of `package` (in `folder`) by page index.
    static func savedPapers(_ package: MarkupPackage, in folder: URL) -> [Int: Data] {
        var result: [Int: Data] = [:]
        for name in package.paperFiles ?? [] {
            guard let index = pageIndex(paper: name),
                  let data = try? MaterializedFile.read(folder.appendingPathComponent(name)) else { continue }
            result[index] = data
        }
        return result
    }

    /// One PDF (`flattenedPDF`): each page of `document` at its displayed size, with
    /// `ink(index, pixelSize)` (that page's Pencil space as `MarkupInkLayers`, or nil) laid over
    /// the page's own content, highlights blended so the words under them stay readable.
    /// Every annotated PDF EC Pad writes (Share, Save PDF to…) says so in its Creator: Claude's
    /// readers of project files leave such a PDF out (`ProjectFileText`), wherever it is kept.
    static let creator = "EC Pad Annotated PDF"

    /// A PDF EC Pad flattened with its ink (`creator`).
    static func isAnnotatedExport(_ document: PDFDocument) -> Bool {
        (document.documentAttributes?[PDFDocumentAttribute.creatorAttribute] as? String) == creator
    }

    /// `dark`: the pages are a dark editor page (`MarkupInkLayers.highlightBlend`). A page's ink is
    /// asked for as that page is written and let go after it (2026-11-24: memory stays one page's
    /// pictures however long the document).
    static func flattenedPDF(_ document: PDFDocument, dark: Bool = false,
                             ink: (Int, CGSize) async throws -> MarkupInkLayers?) async throws -> Data {
        let data = NSMutableData()
        let info = [kCGPDFContextCreator as String: creator] as CFDictionary
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: nil, info) else { throw CocoaError(.fileWriteUnknown) }
        for index in 0..<document.pageCount {
            // A preview's build stops when it is no longer wanted (`MarkedPDF.build`).
            try Task.checkCancellation()
            guard let page = document.page(at: index) else { continue }
            let size = displaySize(of: page)
            let layers = try await ink(index, pixelSize(forPoints: size))
            autoreleasepool {
                var media = CGRect(origin: .zero, size: size)
                context.beginPDFPage([kCGPDFContextMediaBox as String: NSData(bytes: &media, length: MemoryLayout<CGRect>.size)] as CFDictionary)
                context.saveGState()
                page.draw(with: .mediaBox, to: context)
                context.restoreGState()
                layers?.draw(in: context, rect: media, dark: dark)
                context.endPDFPage()
            }
        }
        context.closePDF()
        return data as Data
    }

    /// The package's PDF with its saved ink, written to a fresh temporary folder as
    /// "<title> (annotated).pdf". The package itself is not changed.
    static func annotatedPDF(for package: MarkupPackage, in folder: URL, theme: Theme = .standard,
                             imageFolder: URL? = nil) async throws -> URL {
        let pdf = try await annotatedPDFData(for: package, in: folder, theme: theme, imageFolder: imageFolder)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("EC Pad Annotated \(package.id)", isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(fileName(package.displayTitle))
        try pdf.write(to: url, options: .atomic)
        return url
    }

    /// The package's PDF with its saved ink drawn over each page (Share, Save PDF to…). A note
    /// marked up on the live editor has no PDF: its text and ink are drawn now, in the writer's
    /// `theme` (`MarkupOverlayRender.pdf`).
    /// A page with PaperKit marks (`paperFiles`) is drawn from them, shapes and all; any other
    /// page from its `.drawing` ink, as always.
    static func annotatedPDFData(for package: MarkupPackage, in folder: URL, theme: Theme = .standard,
                                 imageFolder: URL? = nil) async throws -> Data {
        if package.isOverlay {
            guard let overlay = package.overlay else { throw MarkupError.unreadablePDF }
            return try MarkupOverlayRender.pdf(text: package.noteText, paragraphs: package.paragraphs, overlay: overlay,
                                               theme: theme, imageFolder: imageFolder)
        }
        let source = folder.appendingPathComponent(MarkupStore.pdfName)
        guard let document = PDFDocument(data: try MaterializedFile.read(source)) else { throw MarkupError.unreadablePDF }
        let drawings = savedDrawings(package, in: folder).compactMapValues { try? PKDrawing(data: $0) }
        let papers = savedPapers(package, in: folder)
        let dark = package.page?.dark ?? false
        // Each page's marks drawn as that page is written, never all at once.
        return try await flattenedPDF(document, dark: dark) { index, pixels in
            #if SDK27
            if #available(macOS 27, iOS 27, *), let data = papers[index],
               let markup = try? PaperMarkup(dataRepresentation: data), !MarkupPaper.isEmpty(markup) {
                return await MarkupPaper.layers(markup, size: pixels, dark: dark)
            }
            #endif
            guard let drawing = drawings[index], !drawing.strokes.isEmpty else { return nil }
            return MarkupInkLayers.ink(drawing, size: pixels, dark: dark)
        }
    }

    /// "<title> (annotated).pdf", with characters a file name can't hold replaced.
    static func fileName(_ title: String) -> String {
        "\(baseName(title)) (annotated).pdf"
    }

    /// "<title>.pdf" for Save PDF to… (the library's own folder or project).
    static func savedFileName(_ title: String) -> String {
        "\(baseName(title)).pdf"
    }

    /// The title as a file name: "/", ":" and "\\" replaced, at most 120 characters.
    static func baseName(_ title: String) -> String {
        let cleaned = title.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Document" : String(cleaned.prefix(120))
    }

    /// The ink of one page's Pencil space as the writer saw it. PencilKit adapts ink to the
    /// appearance (black ink draws white in Dark Mode): a white sheet or a light editor page
    /// renders it as on paper; a dark editor page (`dark`, `MarkupPageStyle.dark`) as on the
    /// dark canvas, so the flattened pages, Claude's page images and every exported PDF match.
    static func inkImage(_ drawing: PKDrawing, size: CGSize, dark: Bool = false) -> CGImage? {
        inkImage(drawing, region: CGRect(origin: .zero, size: size), scale: 1, dark: dark)
    }

    /// The ink in `region` of the drawing's space, `scale` pixels per unit, as `inkImage(_:size:dark:)`.
    static func inkImage(_ drawing: PKDrawing, region: CGRect, scale: CGFloat, dark: Bool) -> CGImage? {
        #if os(macOS)
        var image: NSImage?
        (NSAppearance(named: dark ? .darkAqua : .aqua) ?? NSAppearance.currentDrawing()).performAsCurrentDrawingAppearance {
            image = drawing.image(from: region, scale: scale)
        }
        var proposed = CGRect(origin: .zero, size: CGSize(width: region.width * scale, height: region.height * scale))
        return image?.cgImage(forProposedRect: &proposed, context: nil, hints: nil)
        #else
        var image: UIImage?
        UITraitCollection(userInterfaceStyle: dark ? .dark : .light).performAsCurrent {
            image = drawing.image(from: region, scale: scale)
        }
        return image?.cgImage
        #endif
    }
}

/// One page as the markup bar saves it: its strokes (`.drawing`), its flattened image (`.png`)
/// and its PaperKit marks (`.paper`, written while the document has shapes).
struct MarkupPaperPageData: Sendable {
    var drawing: Data
    var png: Data
    var paper: Data?
}

/// Who may draw on a page. iPad: Apple Pencil only, a finger scrolls. iPhone (the iPhone Duo
/// takes a Pencil): any touch draws, until the first Pencil touch of the session; from then on
/// Pencil only, so a finger scrolls the pages instead of drawing.
enum PencilInputPolicy: Equatable {
    case anyInput, pencilOnly

    static func make(isPad: Bool, sawPencil: Bool) -> PencilInputPolicy {
        isPad || sawPencil ? .pencilOnly : .anyInput
    }
}

/// When the annotator's pages must not scroll (2026-11-11: a hand resting on the screen while
/// writing scrolled them). Scrolling is a finger's job, but not while the Pencil is down or
/// hovering, for a moment after it lifts (the hand is still there between strokes), or while a
/// palm-sized touch is down. Two-finger pinch-to-zoom is blocked only while the Pencil is down;
/// an incidental palm nudge is rolled back only when it was tiny and immediate, never after an
/// intentional scroll or hold.
struct PalmScrollGuard: Equatable {
    /// A touch at least this wide (its major radius, points) is a palm, not a fingertip.
    static let palmRadius: CGFloat = 40
    /// How long after the Pencil lifts a finger still doesn't scroll (seconds).
    static let grace: TimeInterval = 0.7
    /// Only a tiny, immediate nudge before the Pencil or palm settles is rolled back.
    static let maxNudgeAge: TimeInterval = 0.25
    static let maxNudgeDistance: CGFloat = 48

    var pencilDown = false
    var hovering = false
    var palmDown = false
    var pencilLifted: TimeInterval?

    static func isPalm(radius: CGFloat) -> Bool { radius >= palmRadius }

    func blocksScroll(at now: TimeInterval) -> Bool {
        if pencilDown || hovering || palmDown { return true }
        if let pencilLifted { return now - pencilLifted < Self.grace }
        return false
    }

    /// Whether scrolling is blocked given active fingers and scroll-view state: two-finger zooming
    /// is allowed whenever the Pencil is not down, and Pencil hover alone never cancels a finger
    /// scroll that is already underway.
    func blocksScroll(at now: TimeInterval, fingerCount: Int, isZooming: Bool, isDragging: Bool) -> Bool {
        if pencilDown { return true }
        if isZooming || fingerCount >= 2 { return false }
        if palmDown { return true }
        if isDragging { return false }
        return blocksScroll(at: now)
    }

    /// Two-finger pinch-to-zoom is blocked only while the Pencil is physically on the screen.
    func blocksPinch(at now: TimeInterval) -> Bool { pencilDown }

    /// Whether a scroll offset shift from `start` to `current` after `elapsed` seconds is a brief
    /// accidental palm nudge to roll back (never an intentional scroll, a long hold, or a zoom).
    static func shouldUndoNudge(from start: CGPoint, to current: CGPoint, elapsed: TimeInterval, zooming: Bool) -> Bool {
        guard !zooming, elapsed >= 0, elapsed <= maxNudgeAge else { return false }
        let distance = hypot(current.x - start.x, current.y - start.y)
        return distance > 0.5 && distance <= maxNudgeDistance
    }
}

/// Where the annotator's actions go while PencilKit's tool picker floats (2026-11-10: on the
/// iPhone Duo's inner display the palette sat over "Revise with Claude"). A palette whose frame
/// (window space) reaches into the top bar (`barBottom`) and stays in the upper half covers it:
/// the trailing actions move to the bottom bar until it moves away. A docked bottom picker
/// never does.
enum ToolPickerPlacement {
    static func coversTopBar(obscured: CGRect, window: CGRect, barBottom: CGFloat) -> Bool {
        guard !obscured.isNull, !obscured.isEmpty, !window.isEmpty else { return false }
        return obscured.minY < barBottom && obscured.maxY < window.midY
    }
}

/// A document's annotated PDF for ShareLink, exported only when a share target asks for it.
struct AnnotatedPDFItem: Transferable {
    let package: MarkupPackage
    let folder: URL
    /// A live-editor markup is drawn in the writer's typography, with the note's pictures.
    var theme: Theme = .standard
    var imageFolder: URL?

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .pdf) { item in
            SentTransferredFile(try await MarkupExport.annotatedPDF(for: item.package, in: item.folder, theme: item.theme,
                                                                    imageFolder: item.imageFolder))
        }
    }

    /// The annotated PDF's bytes (Save PDF to…).
    func pdfData() async throws -> Data {
        try await MarkupExport.annotatedPDFData(for: package, in: folder, theme: theme, imageFolder: imageFolder)
    }
}
