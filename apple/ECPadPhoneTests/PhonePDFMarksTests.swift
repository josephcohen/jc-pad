import PDFKit
import PencilKit
import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// The screen he lands on after Done (2026-11-18; Eddie, on the iPhone Duo: “i just annotated a
/// pdf olto price and when i saved it it disappeared”): a project's PDF, drawn on with the pen,
/// shows its ink in the project's viewer once the annotator closes, without being opened again
/// (on iOS 27 the markup bar's shapes too, build 169).
/// The real app shell; a temp library; ink goes in on the page's canvas. Snapshots:
/// `apple/build/snapshots/ios/ios-pdf-marks-<display>.png`.
@MainActor
final class PhonePDFMarksTests: XCTestCase {
    private func addDeck(_ shell: PhoneScreenShell, pages: Int = 4) async throws -> ProjectItem {
        let deck = shell.root.appendingPathComponent("Price.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 960, height: 540)).pdfData { context in
            for index in 0..<pages {
                context.beginPage()
                ("Slide \(index + 1)" as NSString).draw(at: CGPoint(x: 60, y: 420), withAttributes: [.font: UIFont.systemFont(ofSize: 36)])
            }
        }.write(to: deck)
        let paths = await shell.model.addFilesToProjectReturningPaths(folder: PhoneScreenShell.project, urls: [deck])
        let path = try XCTUnwrap(paths.first, "the deck in the project")
        for _ in 0..<300 where shell.model.projectFileMetadata(path) == nil { try await Task.sleep(for: .milliseconds(10)) }
        return ProjectItem(type: .file, title: "Price", target: path, subtitle: "")
    }

    /// The preview's PDF view (not the annotator's pages).
    private func preview(_ shell: PhoneScreenShell) -> PDFView? {
        shell.views(PDFView.self).first { $0.window != nil && $0.document != nil }
    }

    private func shows(_ shell: PhoneScreenShell, _ what: String, timeout: Double = 15,
                       _ condition: (PDFDocument) -> Bool) async throws -> PDFView {
        for _ in 0..<Int(timeout / 0.05) {
            if let view = preview(shell), let document = view.document, condition(document) { return view }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("never showed \(what)")
        throw CancellationError()
    }

    /// Where the view is: its destination's page index and point (whichever corner iOS reports,
    /// the same before and after means the same place).
    private static func position(_ view: PDFView) -> String {
        guard let destination = view.currentDestination, let page = destination.page,
              let index = view.document?.index(for: page) else { return "-" }
        return "\(index) @ \(Int(destination.point.y.rounded()))"
    }

    /// The annotator's page canvases on screen, top first.
    private func pageCanvases(_ shell: PhoneScreenShell) -> [PKCanvasView] {
        shell.views(PKCanvasView.self)
            .filter { !($0 is HandwritingCanvasView) && !($0 is MarkupOverlayCanvasView) && $0.window != nil && PhoneScreenShell.drawn($0) }
            .sorted { $0.convert(CGPoint.zero, to: shell.window).y < $1.convert(CGPoint.zero, to: shell.window).y }
    }

    /// A dark line across the first page of the open annotator, as it takes one, at `y` (a fraction
    /// of the page's height): on iOS 27 the markup bar's page (build 169) gets a Line shape, no
    /// strokes, as PaperKit reports a change; before it the Pencil canvas gets a pen stroke.
    private func drawLine(_ shell: PhoneScreenShell, y: CGFloat, _ what: String) async throws {
        #if SDK27 // the markup bar is only built with the 27 SDK
        if #available(iOS 27, *) {
            let hosts = {
                shell.views(PaperPageHost.self).filter { $0.window != nil && PhoneScreenShell.drawn($0) }
                    .sorted { $0.convert(CGPoint.zero, to: shell.window).y < $1.convert(CGPoint.zero, to: shell.window).y }
            }
            for _ in 0..<300 where hosts().isEmpty { try await shell.settle(0.05) }
            try await shell.settle(0.8)
            let host = try XCTUnwrap(hosts().first, "\(what): the first page of the markup bar")
            var markup = try XCTUnwrap(host.controller.markup)
            let size = host.pageSize
            XCTAssertNotNil(MarkupPaper.insertShape(.line, from: CGPoint(x: size.width * 0.15, y: size.height * y),
                                                    to: CGPoint(x: size.width * 0.85, y: size.height * y + 2),
                                                    color: .black, size: .large, into: &markup))
            host.controller.markup = markup
            host.controller.delegate?.paperMarkupViewControllerDidChangeMarkup(host.controller)
            return
        }
        #endif
        for _ in 0..<300 where pageCanvases(shell).isEmpty { try await shell.settle(0.05) }
        try await shell.settle(0.8)
        let canvas = try XCTUnwrap(pageCanvases(shell).first, "\(what): the first page's canvas")
        let points = [CGPoint(x: canvas.bounds.width * 0.15, y: canvas.bounds.height * y),
                      CGPoint(x: canvas.bounds.width * 0.85, y: canvas.bounds.height * y + 2)].enumerated().map { index, point in
            PKStrokePoint(location: point, timeOffset: Double(index) * 0.1, size: CGSize(width: 10, height: 10),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        canvas.drawing = PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date()))])
    }

    /// Dark pixels on a page drawn at its own size.
    private static func darkPixels(_ page: PDFPage) -> Int {
        let image = page.thumbnail(of: CGSize(width: 480, height: 270), for: .mediaBox)
        guard let cg = image.cgImage else { return 0 }
        let width = cg.width, height = cg.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        return stride(from: 0, to: bytes.count, by: 4).filter { Int(bytes[$0]) + Int(bytes[$0 + 1]) + Int(bytes[$0 + 2]) < 200 }.count
    }

    func testAfterDoneTheProjectsPDFShowsTheInk() async throws {
        for display in [PhoneScreenShell.Display.duoOuter, .duoInner] {
            let shell = try await PhoneScreenShell(display)
            defer { shell.close() }
            let item = try await addDeck(shell)
            try await PhoneScreenSnapshotTests.show(.project, in: shell, regular: display.regular)
            shell.model.openProjectItem(item)
            if display.regular { shell.model.setDrawer(open: false) }
            let plainView = try await shows(shell, "the file") { !MarkupExport.isAnnotatedExport($0) }
            let plain = try XCTUnwrap(plainView.document)
            try await shell.settle(0.3)
            let before = Self.position(plainView)
            let file = try Data(contentsOf: try XCTUnwrap(shell.model.libraryFileURL(item.target)))

            // The pen: the annotator over it; a line on the first page (a Line shape on iOS 27);
            // a pause; then Done (left).
            shell.model.annotateProjectFile(item)
            try await drawLine(shell, y: 0.46, "\(display)")
            try await shell.settle(1)
            shell.model.markup.selected = nil
            let done = ContinuousClock.now

            let view = try await shows(shell, "\(display): the ink after Done") { MarkupExport.isAnnotatedExport($0) }
            print("\(display.rawValue): marks shown \(ContinuousClock.now - done) after Done")
            let marked = try XCTUnwrap(view.document)
            XCTAssertEqual(marked.pageCount, plain.pageCount)
            try await shell.settle(0.3)
            XCTAssertEqual(Self.position(view), before, "\(display): where he was, not another page")
            let inked = Self.darkPixels(try XCTUnwrap(marked.page(at: 0))), bare = Self.darkPixels(try XCTUnwrap(plain.page(at: 0)))
            XCTAssertGreaterThan(inked, bare + 300, "\(display): the line is on the page (\(inked) vs \(bare))")
            XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(shell.model.libraryFileURL(item.target))), file, "the file is never written")
            try await shell.settle(0.6)
            shell.attach(self, name: "ios-pdf-marks-\(display.rawValue)")
        }
    }

    /// A picture drawn on with the pen: after Done its preview is its one-page PDF with the ink
    /// (Quick Look of the picture before, and once the markup is discarded).
    func testAfterDoneAPictureShowsTheInk() async throws {
        let shell = try await PhoneScreenShell(.duoInner)
        defer { shell.close() }
        let picture = shell.root.appendingPathComponent("whiteboard.png")
        try UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 900), format: {
            let format = UIGraphicsImageRendererFormat(); format.scale = 1; return format
        }()).pngData { context in
            UIColor(white: 0.96, alpha: 1).setFill(); context.fill(CGRect(x: 0, y: 0, width: 1200, height: 900))
        }.write(to: picture)
        let paths = await shell.model.addFilesToProjectReturningPaths(folder: PhoneScreenShell.project, urls: [picture])
        let path = try XCTUnwrap(paths.first)
        for _ in 0..<300 where shell.model.projectFileMetadata(path) == nil { try await Task.sleep(for: .milliseconds(10)) }
        let item = ProjectItem(type: .file, title: "whiteboard", target: path, subtitle: "")
        try await PhoneScreenSnapshotTests.show(.project, in: shell, regular: true)
        shell.model.openProjectItem(item)
        shell.model.setDrawer(open: false)
        try await shell.settle(1)
        XCTAssertNil(preview(shell), "a picture without ink: Quick Look, as before")

        shell.model.annotateProjectFile(item)
        try await drawLine(shell, y: 0.5, "the picture")
        try await shell.settle(1)
        shell.model.markup.selected = nil
        let view = try await shows(shell, "the picture's ink") { MarkupExport.isAnnotatedExport($0) }
        XCTAssertGreaterThan(Self.darkPixels(try XCTUnwrap(view.document?.page(at: 0))), 300, "the line on the picture")
        try await shell.settle(0.6)
        shell.attach(self, name: "ios-picture-marks-duo-inner")

        let package = try XCTUnwrap(shell.model.markup.documentMarkup(forFile: path))
        try shell.model.markup.discard(package)
        try await shell.settle(1)
        XCTAssertNil(preview(shell), "discarded: Quick Look of the picture again")
    }

    /// A new document in the preview (the marks arriving) stays on the page he is on.
    func testSwappingTheDocumentKeepsThePage() async throws {
        let shell = try await PhoneScreenShell(.duoInner)
        defer { shell.close() }
        func deck(_ pages: Int) throws -> PDFDocument {
            try XCTUnwrap(PDFDocument(data: UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 960, height: 540)).pdfData { context in
                for index in 0..<pages {
                    context.beginPage()
                    ("Slide \(index + 1)" as NSString).draw(at: CGPoint(x: 60, y: 60), withAttributes: [.font: UIFont.systemFont(ofSize: 36)])
                }
            }))
        }
        let view = PDFView(frame: shell.window.bounds)
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        shell.window.addSubview(view)
        defer { view.removeFromSuperview() }
        let first = try deck(36)
        view.swapDocument(first)
        view.layoutIfNeeded()
        view.go(to: try XCTUnwrap(first.page(at: 20)))
        try await shell.settle(0.3)
        XCTAssertEqual(view.currentPage.map(first.index(for:)), 20)
        // Partway down a page.
        view.go(to: PDFDestination(page: try XCTUnwrap(first.page(at: 20)), at: CGPoint(x: 0, y: 300)))
        try await shell.settle(0.3)
        let before = Self.position(view)
        let second = try deck(36)
        view.swapDocument(second)
        try await shell.settle(0.6)
        XCTAssertEqual(Self.position(view), before, "the same place, not page 1")

        // Fewer pages (the markup's copy of an older file): its last page.
        view.go(to: try XCTUnwrap(second.page(at: 20)))
        try await shell.settle(0.3)
        let short = try deck(10)
        view.swapDocument(short)
        try await shell.settle(0.6)
        XCTAssertEqual(view.currentPage.map(short.index(for:)), 9)
    }
}
