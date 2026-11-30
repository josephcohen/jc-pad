import CoreGraphics
import Foundation
import ImageIO
import PaperKit
import PDFKit
import PencilKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Direct Apple Pencil highlighting on a viewed PDF (`PDFPreview`): converts `PDFPage`-space
/// stroke points into the page's Pencil space (`MarkupExport.pixelSize`, y down, any rotation),
/// builds real `.marker` `PKStroke`s matching the markup bar's Highlighter, saves them into the
/// PDF's markup package (preserving any existing ink or PaperKit shapes), and immediately extracts
/// the highlighted passages into Highlights. Pure geometry helpers + `AppModel` orchestration.
enum PDFPencilHighlight {
    /// Converts points in `PDFPage` coordinate space (as `PDFView.convert(_:to:)` returns them)
    /// into Pencil page space (pixels, y down, longest side 1600 px) for any page rotation.
    static func pencilPoints(_ pdfPoints: [CGPoint], on page: PDFPage) -> [CGPoint] {
        let display = MarkupExport.displaySize(of: page)
        let pencil = MarkupExport.pixelSize(forPoints: display)
        guard display.width > 0, display.height > 0 else { return [] }
        let transform = page.transform(for: .mediaBox)
        let sx = pencil.width / display.width
        let sy = pencil.height / display.height
        return pdfPoints.map { point in
            let displayed = point.applying(transform)
            return CGPoint(
                x: min(max(displayed.x * sx, 0), pencil.width),
                y: min(max((display.height - displayed.y) * sy, 0), pencil.height)
            )
        }
    }

    /// Builds a PencilKit highlighter (`.marker`) stroke in Pencil page space matching the markup
    /// bar's Highlighter (`Theme.markupHighlighter`).
    static func markerStroke(pencilPoints: [CGPoint], width: CGFloat = MarkupSize.medium.highlighterWidth) -> PKStroke? {
        guard let first = pencilPoints.first else { return nil }
        let samples = pencilPoints.count == 1 ? [first, CGPoint(x: first.x + 0.5, y: first.y)] : pencilPoints
        let now = Date()
        let size = CGSize(width: width, height: width)
        let controlPoints = samples.enumerated().map { index, point in
            PKStrokePoint(location: point, timeOffset: Double(index) * 0.008, size: size, opacity: 1, force: 1,
                          azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(.marker, color: MarkupPaperColor.platform(Theme.markupHighlighter)),
                        path: PKStrokePath(controlPoints: controlPoints, creationDate: now))
    }

    /// Appends `strokes` to an existing saved `.drawing` blob (or a fresh drawing when nil).
    static func mergedDrawing(existing: Data?, adding strokes: [PKStroke]) -> PKDrawing {
        let base = existing.flatMap { try? PKDrawing(data: $0) } ?? PKDrawing()
        return PKDrawing(strokes: base.strokes + strokes)
    }

    /// Renders one flattened page PNG (the page's PDF content + its saved ink layers), off the main actor.
    nonisolated static func flattenedPNG(page: PDFPage, drawing: PKDrawing, dark: Bool = false) -> Data? {
        guard let base = MarkupPageImages.image(page) else { return nil }
        let size = CGSize(width: base.width, height: base.height)
        let layers = MarkupInkLayers.ink(drawing, size: size, dark: dark)
        guard let composited = layers.composited(over: base, size: size, dark: dark) else { return nil }
        return pngData(composited)
    }

    nonisolated private static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

extension AppModel {
    /// Opens a library PDF at `filePath` in `PDFPreview` (project item or standalone listed PDF)
    /// and queues a jump to `page` and/or `query` once the document loads. Returns false if the
    /// file is no longer in the library.
    @discardableResult
    func openPDFFile(at filePath: String, page: Int? = nil, query: String? = nil) -> Bool {
        guard isUsable, filePath.lowercased().hasSuffix(".pdf") else { return false }
        let nav = PDFNavigationTarget(path: filePath, page: page, query: query)
        for project in snapshot.projects {
            if let item = projectItems(project.folder).first(where: { $0.target == filePath }) {
                pendingPDFNavigation = nav
                openProjectItem(item)
                return true
            }
        }
        if let meta = projectFileMetadata(filePath) {
            pendingPDFNavigation = nav
            openProjectItem(folderPDFItem(meta))
            return true
        }
        return false
    }

    /// Records direct Apple Pencil highlighter strokes drawn on a viewed PDF: persists them into
    /// the PDF's markup package (preserving any existing ink and PaperKit shapes so `MarkedPDF`
    /// and Mark Up stay in sync) and immediately extracts the highlighted passages into Highlights
    /// (both the library Highlights page and the project's `Highlights.md` if applicable).
    /// Returns the number of newly added highlights.
    @discardableResult
    func addPDFPencilHighlights(_ strokesByPage: [Int: [PKStroke]], forFile path: String, title: String, url: URL) async -> Int {
        let nonEmpty = strokesByPage.filter { !$0.value.isEmpty }
        guard isUsable, !nonEmpty.isEmpty else { return 0 }
        do {
            let package: MarkupPackage
            if let existing = markup.documentMarkup(forFile: path) {
                package = existing
            } else {
                package = try await markup.importPDF(from: url, title: title, sourceFile: path)
            }
            guard let pdfURL = markup.pdfURL(package) else { return 0 }
            let existingDrawings = markup.savedDrawings(package)
            let beforeIDs = Set(highlights.items.filter { $0.packageID == package.id }.map(\.id))

            var allDrawings: [Int: PKDrawing] = existingDrawings.compactMapValues { try? PKDrawing(data: $0) }
            let saved: MarkupPackage

            // The markup bar's pages (PaperKit shapes) exist only in builds made with the 27 SDK (SDK27).
            #if SDK27
            let paperPages: Bool
            if #available(macOS 27, iOS 27, *) { paperPages = package.paperFiles?.isEmpty == false } else { paperPages = false }
            #else
            // Always false here (no shapes schema without SDK27), but not a literal: no dead-code warning.
            let paperPages = MarkupPackage.supportedSchemas.contains(MarkupPackage.shapesSchema) && package.paperFiles?.isEmpty == false
            #endif
            if paperPages {
                #if SDK27
                guard #available(macOS 27, iOS 27, *) else { preconditionFailure("paperPages needs macOS/iOS 27") }
                let existingPapers = markup.savedPapers(package)
                let dark = package.page?.dark ?? false
                let pageData = try await Task.detached(priority: .userInitiated) { () throws -> [Int: (data: MarkupPaperPageData, drawing: PKDrawing)] in
                    guard let doc = PDFDocument(data: try MaterializedFile.read(pdfURL)) else { throw MarkupError.unreadablePDF }
                    var result: [Int: (data: MarkupPaperPageData, drawing: PKDrawing)] = [:]
                    for (pageIndex, newStrokes) in nonEmpty {
                        guard let pdfPage = doc.page(at: pageIndex) else { continue }
                        let pixelSize = MarkupExport.pixelSize(forPoints: MarkupExport.displaySize(of: pdfPage))
                        var paperMarkup = try MarkupPaper.page(paper: existingPapers[pageIndex], drawing: existingDrawings[pageIndex], size: pixelSize)
                        for stroke in newStrokes { paperMarkup.subelements.append(stroke) }
                        let paperData = try await paperMarkup.dataRepresentation()
                        let combinedDrawing = MarkupPaper.strokes(paperMarkup)
                        guard let pageImage = MarkupPageImages.image(pdfPage),
                              let flattened = await MarkupPaper.image(paperMarkup, size: pixelSize, page: pageImage, dark: dark),
                              let png = MarkupPaper.png(flattened) else { throw CocoaError(.fileWriteUnknown) }
                        result[pageIndex] = (
                            MarkupPaperPageData(drawing: combinedDrawing.dataRepresentation(), png: png, paper: paperData),
                            combinedDrawing
                        )
                    }
                    return result
                }.value
                for (index, entry) in pageData { allDrawings[index] = entry.drawing }
                saved = try await markup.savePaperPages(pageData.mapValues(\.data), hasShapes: true, for: package, select: false)
                #else
                preconditionFailure("paperPages is false without the 27 SDK")
                #endif
            } else {
                let dark = package.page?.dark ?? false
                let pagesToSave = try await Task.detached(priority: .userInitiated) { () throws -> [Int: (drawing: Data, png: Data, merged: PKDrawing)] in
                    guard let doc = PDFDocument(data: try MaterializedFile.read(pdfURL)) else { throw MarkupError.unreadablePDF }
                    var result: [Int: (drawing: Data, png: Data, merged: PKDrawing)] = [:]
                    for (pageIndex, newStrokes) in nonEmpty {
                        guard let pdfPage = doc.page(at: pageIndex) else { continue }
                        let merged = PDFPencilHighlight.mergedDrawing(existing: existingDrawings[pageIndex], adding: newStrokes)
                        guard let png = PDFPencilHighlight.flattenedPNG(page: pdfPage, drawing: merged, dark: dark) else {
                            throw CocoaError(.fileWriteUnknown)
                        }
                        result[pageIndex] = (merged.dataRepresentation(), png, merged)
                    }
                    return result
                }.value
                for (index, entry) in pagesToSave { allDrawings[index] = entry.merged }
                try markup.savePages(pagesToSave.mapValues { (drawing: $0.drawing, png: $0.png) }, for: package, select: false)
                saved = markup.latest(package)
            }

            captureHighlights(saved, drawings: allDrawings)
            await highlights.waitForWrites()
            let afterIDs = Set(highlights.items.filter { $0.packageID == saved.id }.map(\.id))
            return afterIDs.subtracting(beforeIDs).count
        } catch {
            MarkupController.log.error("direct PDF Pencil highlight failed: \(error.localizedDescription, privacy: .public)")
            report(error, title: "Couldn't Save Highlight")
            return 0
        }
    }
}
