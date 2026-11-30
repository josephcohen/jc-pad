import AppKit
import PaperKit
import PDFKit
import PencilKit
import SwiftUI
import XCTest

#if SDK27 // the markup bar's PaperKit code is only built with the 27 SDK
/// Mark Up draws a document's pages as they are shown (2026-11-24; Eddie could not annotate a PDF
/// longer than 150 pages): opening one learns only its pages' sizes, each page's picture is drawn
/// when it is asked for (as before: white paper, the page at its Pencil size), a few are kept, and
/// a mark deep in a long document saves and comes back. Temp libraries only.
@available(macOS 27, *)
@MainActor
final class MarkupLazyPagesTests: XCTestCase {
    override func setUpWithError() throws {
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 { throw XCTSkip("macOS 27") }
    }

    private var folders: [URL] = []

    override func tearDown() {
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        folders = []
        super.tearDown()
    }

    /// A library with one imported PDF of `pages` pages, its model open.
    private func library(pages: Int) async throws -> (model: AppModel, package: MarkupPackage, root: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-lazy-\(UUID().uuidString)")
        folders.append(root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("Long.pdf")
        try MarkupLongDocumentFixture.pdf(pages: pages).write(to: source)
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/c.json") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        await model.openLibrary(root, persist: false)
        await model.markup.waitForReload()
        let package = try await model.markup.importPDF(from: source, title: "Long", sourceFile: "Long.pdf")
        return (model, package, root)
    }

    private func session(_ model: AppModel, _ package: MarkupPackage) async throws -> MarkupPaperSession {
        let session = MarkupPaperSession(package: package, model: model,
                                         defaults: UserDefaults(suiteName: "ec-lazy-\(UUID().uuidString)")!)
        session.autosaveDelay = .seconds(60)
        await session.load()
        XCTAssertNil(session.loadError)
        XCTAssertTrue(session.isLoaded)
        return session
    }

    private func folder(_ package: MarkupPackage, _ root: URL) -> URL {
        MarkupStore.folder(id: package.id, in: MarkupStore.root(in: root))
    }

    /// RGBA bytes of `image` drawn at its own size (sRGB, premultiplied).
    static func pixels(_ image: CGImage) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return bytes
    }

    // MARK: Opening

    func testOpeningAThousandPageDocumentDrawsOnlyTheFirstPages() async throws {
        let (model, package, _) = try await library(pages: 1_000)
        let session = try await session(model, package)
        XCTAssertEqual(session.pageSizes.count, 1_000)
        XCTAssertEqual(session.pageSizes.first, CGSize(width: 1236, height: 1600), "a Letter page's Pencil space")
        XCTAssertEqual(session.markups.count, 1_000)
        let drawnAtOpen = await session.picturesDrawn
        XCTAssertEqual(drawnAtOpen, 0, "opening draws no page")

        // The real Mac annotator in an offscreen window: the pages on screen are drawn, no more.
        model.markup.documentSession = session
        let view = MacMarkupView(package: package, preview: session).environment(model)
            .environment(\.theme, .standard).environment(\.solidGlass, true)
        let host = NSHostingView(rootView: AnyView(view))
        host.frame = NSRect(x: 0, y: 0, width: 1040, height: 860)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        for _ in 0..<400 {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            if MacMarkupViewTests.canvases(in: host).contains(where: { $0.index == 0 && $0.hasPicture }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(MacMarkupViewTests.canvases(in: host).contains { $0.index == 0 && $0.hasPicture }, "the first page shows its picture")
        try await Task.sleep(for: .milliseconds(300))
        let drawn = await session.picturesDrawn
        XCTAssertGreaterThanOrEqual(drawn, 1)
        XCTAssertLessThanOrEqual(drawn, 6, "only the pages on screen are drawn, of 1,000")
    }

    func testAPictureIsDrawnAsBeforeAndKeptPicturesStayFew() async throws {
        let data = MarkupLongDocumentFixture.pdf(pages: 60)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ec-lazy-\(UUID().uuidString).pdf")
        folders.append(url)
        try data.write(to: url)
        let opened = await MarkupPagePictures.open(url)
        let pictures = try XCTUnwrap(opened)
        let document = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(pictures.sizes.count, 60)
        for index in 0..<60 {
            let drawnPicture = await pictures.picture(index)
            let picture = try XCTUnwrap(drawnPicture)
            let page = try XCTUnwrap(document.page(at: index))
            XCTAssertEqual(picture.size, MarkupExport.pixelSize(forPoints: MarkupExport.displaySize(of: page)), "page \(index + 1)'s Pencil size")
            XCTAssertEqual(picture.size, pictures.sizes[index])
            if index == 0 || index == 59 {
                let before = try XCTUnwrap(MarkupPageImages.image(page))
                XCTAssertEqual(Self.pixels(picture.image), Self.pixels(before), "page \(index + 1) looks as it did")
            }
            let kept = await pictures.keptIndices
            XCTAssertLessThanOrEqual(kept.count, MarkupPagePictures.keptPages, "after page \(index + 1)")
            XCTAssertTrue(kept.contains(index))
        }
        let drawn = await pictures.drawnCount
        XCTAssertEqual(drawn, 60, "each page drawn once")
        let kept = await pictures.keptIndices
        XCTAssertEqual(kept, Set((60 - MarkupPagePictures.keptPages)..<60), "the latest pages kept")
        // A kept page is not drawn again; one asked for twice at once is drawn once.
        _ = await pictures.picture(58)
        async let first = pictures.picture(3)
        async let second = pictures.picture(3)
        let both = await (first, second)
        XCTAssertNotNil(both.0)
        XCTAssertNotNil(both.1)
        let after = await pictures.drawnCount
        XCTAssertEqual(after, 61, "page 3 drawn once for two requests, page 58 not again")
    }

    // MARK: Saving

    func testAMarkDeepInALongDocumentSavesAndComesBack() async throws {
        let (model, package, root) = try await library(pages: 1_000)
        let session = try await session(model, package)
        session.settings = MarkupToolSettings(tool: .box, color: .red, size: .large)
        // A red box on page 700 whose left edge runs down x = 600 from y = 800 to 1200.
        XCTAssertTrue(session.drawShape(page: 699, from: CGPoint(x: 600, y: 800), to: CGPoint(x: 1000, y: 1200)))
        let savedPackage = await session.save()
        let saved = try XCTUnwrap(savedPackage)
        XCTAssertEqual(saved.pageImages, ["page-700.png"], "only the changed page")
        XCTAssertEqual(saved.paperFiles, ["page-700.paper"])
        let drawn = await session.picturesDrawn
        XCTAssertEqual(drawn, 1, "saving drew page 700 alone")

        let png = try Data(contentsOf: folder(package, root).appendingPathComponent("page-700.png"))
        let flat = try XCTUnwrap(NSBitmapImageRep(data: png)?.cgImage)
        XCTAssertEqual(flat.width, 1236)
        XCTAssertTrue(MarkupPaperTests.isRed(MarkupPaperTests.pixel(flat, x: 600, y: 1000)), "the box is on the page's picture")
        XCTAssertFalse(MarkupPaperTests.isRed(MarkupPaperTests.pixel(flat, x: 800, y: 1000)))

        // A fresh session finds it on page 700, nowhere else.
        let again = try await self.session(model, model.markup.latest(saved))
        XCTAssertEqual(again.markups[699].subelements.count, 1)
        XCTAssertEqual(again.markups.indices.filter { !MarkupPaper.isEmpty(again.markups[$0]) }, [699])
    }

    /// The flattened page a save writes is the same, pixel for pixel, as when every page was drawn
    /// up front (build 175): the page's picture drawn the same way, the marks laid over it the same way.
    func testTheFlattenedPageIsTheSameAsWhenEveryPageWasDrawnFirst() async throws {
        let (model, package, root) = try await library(pages: 3)
        let pdf = try XCTUnwrap(PDFDocument(url: folder(package, root).appendingPathComponent(MarkupStore.pdfName)))
        // As build 175 opened it: every page's picture, then the marks over the changed one.
        let upFront = try (0..<3).map { try XCTUnwrap(MarkupPageImages.image(XCTUnwrap(pdf.page(at: $0)))) }

        let session = try await session(model, package)
        session.settings = MarkupToolSettings(tool: .arrow, color: .blue, size: .medium)
        XCTAssertTrue(session.drawShape(page: 1, from: CGPoint(x: 200, y: 300), to: CGPoint(x: 900, y: 1100)))
        session.addStroke(MarkupPaperTests.stroke(.marker, from: CGPoint(x: 140, y: 230), to: CGPoint(x: 700, y: 230), width: 24,
                                                  color: MarkupPaper.platformColor(Theme.markupHighlighter)), page: 1)
        session.addStroke(MarkupPaperTests.stroke(.pen, from: CGPoint(x: 300, y: 1300), to: CGPoint(x: 1000, y: 1350)), page: 1)
        let marks = session.markups[1]
        let savedPackage = await session.save()
        XCTAssertNotNil(savedPackage)

        let written = try Data(contentsOf: folder(package, root).appendingPathComponent("page-2.png"))
        let image = try XCTUnwrap(NSBitmapImageRep(data: written)?.cgImage)
        let composed = await MarkupPaper.image(marks, size: CGSize(width: upFront[1].width, height: upFront[1].height), page: upFront[1])
        let expectedImage = try XCTUnwrap(composed)
        let expected = try XCTUnwrap(MarkupPaper.png(expectedImage))
        XCTAssertEqual(image.width, upFront[1].width)
        XCTAssertEqual(image.height, upFront[1].height)
        let decodedExpected = try XCTUnwrap(NSBitmapImageRep(data: expected)?.cgImage)
        XCTAssertEqual(Self.pixels(image), Self.pixels(decodedExpected), "pixel-identical")
        XCTAssertEqual(written, expected, "byte-identical PNG")
    }

    // MARK: Snapshots

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, scroll.documentView != nil, scroll.frame.height > 300 { return scroll }
        for sub in view.subviews { if let found = scrollView(in: sub) { return found } }
        return nil
    }

    private func snapshot(_ view: NSView, _ name: String) throws {
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        print("snapshot: \(try EditorSnapshotTests.write(png, name: name).path)")
    }

    /// The Mac annotator on a 400-page PDF: page 1, then page 300 with a box on it; after Done, the
    /// file's own view (where he lands) shows that box on page 300. Snapshots
    /// `markup-long-mac-page-1`, `markup-long-mac-page-300`, `markup-long-mac-landing-page-300`.
    func testALongDocumentsDeepMarkShowsInTheAnnotatorAndWhereDoneLands() async throws {
        let (model, package, root) = try await library(pages: 400)
        let session = try await session(model, package)
        model.markup.documentSession = session
        model.markup.selected = package
        let view = MacMarkupView(package: package, preview: session).environment(model)
            .environment(\.theme, .standard).environment(\.solidGlass, true)
        let host = NSHostingView(rootView: AnyView(view))
        host.frame = NSRect(x: 0, y: 0, width: 1040, height: 860)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        defer { window.close() }
        func settle(until condition: () -> Bool) async throws {
            for _ in 0..<500 {
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                if condition() { return }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        try await settle { MacMarkupViewTests.canvases(in: host).contains { $0.index == 0 && $0.hasPicture } }
        try snapshot(host, "markup-long-mac-page-1")

        // A box on page 300, then the pages scrolled to it.
        session.settings = MarkupToolSettings(tool: .box, color: .red, size: .large)
        XCTAssertTrue(session.drawShape(page: 299, from: CGPoint(x: 120, y: 160), to: CGPoint(x: 700, y: 420)))
        let scroll = try XCTUnwrap(Self.scrollView(in: host))
        let document = try XCTUnwrap(scroll.documentView)
        for _ in 0..<20 {
            let canvases = MacMarkupViewTests.canvases(in: host).filter { !$0.visibleRect.isEmpty }
            if let target = canvases.first(where: { $0.index == 299 }) {
                let frame = target.convert(target.bounds, to: document)
                scroll.contentView.scroll(to: CGPoint(x: 0, y: frame.minY - 20))
                scroll.reflectScrolledClipView(scroll.contentView)
                break
            }
            guard let seen = canvases.first else { break }
            let frame = seen.convert(seen.bounds, to: document)
            let y = frame.minY + (frame.height + Theme.standard.space5) * CGFloat(299 - seen.index)
            scroll.contentView.scroll(to: CGPoint(x: 0, y: max(0, min(y, document.frame.height - scroll.contentView.bounds.height))))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await settle { MacMarkupViewTests.canvases(in: host).contains { !$0.visibleRect.isEmpty && $0.hasPicture } }
        }
        try await settle { MacMarkupViewTests.canvases(in: host).contains { $0.index == 299 && $0.hasPicture } }
        let page300 = try XCTUnwrap(MacMarkupViewTests.canvases(in: host).first { $0.index == 299 }, "page 300 on screen")
        await page300.renderNow()
        host.displayIfNeeded()
        try snapshot(host, "markup-long-mac-page-300")
        XCTAssertLessThanOrEqual(MacMarkupViewTests.canvases(in: host).filter(\.hasPicture).count, 4, "only the pages on screen hold pictures")

        // Done: saved, the annotator gone; the file's view shows the box on page 300.
        let saved = await session.save(highlights: true, select: false)
        XCTAssertNotNil(saved)
        model.markup.documentSession = nil
        model.markup.selected = nil
        window.close()
        let preview = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 820), styleMask: [.borderless], backing: .buffered, defer: false)
        preview.isReleasedWhenClosed = false
        preview.appearance = NSAppearance(named: .aqua)
        preview.contentView = NSHostingView(rootView: PDFPreview(url: root.appendingPathComponent("Long.pdf"), path: "Long.pdf")
            .environment(model).environment(\.theme, .standard))
        defer { preview.close() }
        func pdfView(_ view: NSView?) -> PDFView? {
            guard let view else { return nil }
            if let pdf = view as? PDFView { return pdf }
            return view.subviews.lazy.compactMap { pdfView($0) }.first
        }
        var shown: PDFView?
        for _ in 0..<1_500 {
            if let view = pdfView(preview.contentView), let document = view.document, MarkupExport.isAnnotatedExport(document) { shown = view; break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let marked = try XCTUnwrap(shown?.document, "the file's view shows its marks")
        XCTAssertEqual(marked.pageCount, 400)
        let page = try XCTUnwrap(marked.page(at: 299))
        shown?.go(to: page)
        let image = try XCTUnwrap(page.thumbnail(of: CGSize(width: 1236, height: 1600), for: .mediaBox)
            .cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertTrue(MarkupPaperTests.isRed(MarkupPaperTests.pixel(image, x: 120, y: 300)), "the box's left edge on page 300")
        let other = try XCTUnwrap(marked.page(at: 298)?.thumbnail(of: CGSize(width: 1236, height: 1600), for: .mediaBox)
            .cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertFalse(MarkupPaperTests.isRed(MarkupPaperTests.pixel(other, x: 120, y: 300)), "page 299 has none")
        let rep = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        print("snapshot: \(try EditorSnapshotTests.write(rep, name: "markup-long-mac-landing-page-300").path)")
    }

    // MARK: The Mac's page

    func testAMacPageIsWhitePaperUntilItsPictureArrivesAndLetsItGoOffScreen() async throws {
        let page = MacMarkupViewTests.page()
        let session = MarkupPaperSession(package: .document(title: "Quarterly review"), model: nil,
                                         defaults: UserDefaults(suiteName: "ec-lazy-\(UUID().uuidString)")!)
        session.load(pages: [page], markups: [MarkupPaper.blank(size: page.size)])
        let canvas = MacMarkupCanvas(session: session, index: 0)
        let frame = NSRect(x: 0, y: 0, width: 618, height: 800)
        canvas.frame = frame
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        defer { window.close() }

        func snapshot() throws -> CGImage {
            let rep = try XCTUnwrap(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
            canvas.cacheDisplay(in: canvas.bounds, to: rep)
            return try XCTUnwrap(rep.cgImage)
        }
        XCTAssertFalse(canvas.hasPicture)
        let blank = try snapshot()
        XCTAssertTrue(Self.pixels(blank).allSatisfy { $0 == 255 }, "blank white paper while the picture is drawn")
        for _ in 0..<200 where !canvas.hasPicture { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(canvas.hasPicture, "the page asked for its picture when drawn")
        let shown = try snapshot()
        XCTAssertFalse(Self.pixels(shown).allSatisfy { $0 == 255 }, "then the page's words")

        canvas.removeFromSuperview()
        XCTAssertFalse(canvas.hasPicture, "out of the window, the picture goes")
    }
}
#endif // SDK27
