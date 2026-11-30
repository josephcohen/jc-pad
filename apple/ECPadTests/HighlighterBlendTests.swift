import AppKit
import PaperKit
import PDFKit
import PencilKit
import XCTest

#if SDK27 // the markup bar's PaperKit code is only built with the 27 SDK
/// The highlighter on saved pages (2026-11-20; Eddie, build 172 on the Duo: “mark up on a pdf
/// worked great but when i saved it”: the words under each highlight were washed out to pale
/// yellow). PencilKit and PaperKit make a highlighter stroke solid yellow and multiply it with
/// what is under it; drawn alone into a transparent picture and laid over the page, it covered
/// the words. Every renderer that lays saved marks over a page is checked here, pixel by pixel,
/// on a light and a dark page, at each of the Highlighter's three sizes: words under a highlight
/// keep their luminance, the highlight on white paper is the canvas's yellow, and pen ink over a
/// highlight stays on top. Offscreen, temp libraries only; snapshots in
/// `apple/build/snapshots/highlighter-*.png`.
@available(macOS 27, *)
@MainActor
final class HighlighterBlendTests: XCTestCase {
    override func setUpWithError() throws {
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 { throw XCTSkip("macOS 27") }
    }

    private var folders: [URL] = []

    override func tearDown() {
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        folders = []
        super.tearDown()
    }

    // MARK: The page

    /// A Letter page: Pencil space 1236 × 1600.
    nonisolated static let pagePoints = CGSize(width: 612, height: 792)
    nonisolated static var pixels: CGSize { MarkupExport.pixelSize(forPoints: pagePoints) }
    static var scale: CGFloat { pixels.height / pagePoints.height }
    /// Two rows of bars standing in for words (10 pt wide, 10 pt apart, 8 pt tall, PDF space):
    /// the first is highlighted, the second never is.
    static let barsY: CGFloat = 600, plainBarsY: CGFloat = 400, barHeight: CGFloat = 8
    /// A dark editor page (`MarkupPageStyle.dark`): light words on dark paper.
    static let darkPaper: CGFloat = 0.12, darkWords: CGFloat = 0.92

    static func pdf(dark: Bool = false) -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: pagePoints)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(gray: dark ? darkPaper : 1, alpha: 1))
        context.fill(box)
        context.setFillColor(CGColor(gray: dark ? darkWords : 0, alpha: 1))
        for y in [barsY, plainBarsY] {
            for k in 0..<24 { context.fill(CGRect(x: 72 + CGFloat(k) * 20, y: y, width: 10, height: barHeight)) }
        }
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    /// Pencil space (y down) for a point in PDF space.
    static func pencil(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: x * scale, y: (pagePoints.height - y) * scale)
    }

    static var barUnder: CGPoint { pencil(72 + 20 * 10 + 5, barsY + barHeight / 2) }
    static var paperUnder: CGPoint { pencil(72 + 20 * 10 + 15, barsY + barHeight / 2) }
    static var barPlain: CGPoint { pencil(72 + 20 * 10 + 5, plainBarsY + barHeight / 2) }
    static var paperPlain: CGPoint { pencil(72 + 20 * 10 + 15, plainBarsY + barHeight / 2) }
    /// Where the pen stroke of `testPenInkOverAHighlightStaysOnTop` crosses the highlight.
    static var crossing: CGPoint { pencil(72 + 20 * 15 + 15, barsY + barHeight / 2) }

    /// A Highlighter stroke `width` pixels wide along the first row of bars.
    static func highlight(width: CGFloat) -> PKStroke {
        let tool = MarkupPaper.highlighterTool(size: .small)
        return stroke(tool.inkType, color: tool.color, from: pencil(80, barsY + barHeight / 2), to: pencil(560, barsY + barHeight / 2),
                      width: width)
    }

    /// A Large blue Pen stroke straight down through the first row, at `crossing`.
    static func penAcross() -> PKStroke {
        let tool = MarkupPaper.penTool(color: .blue, size: .large)
        let x = crossing.x
        return stroke(tool.inkType, color: tool.color, from: CGPoint(x: x, y: crossing.y - 60), to: CGPoint(x: x, y: crossing.y + 60),
                      width: tool.width)
    }

    static func stroke(_ ink: PKInkingTool.InkType, color: NSColor, from a: CGPoint, to b: CGPoint, width: CGFloat) -> PKStroke {
        let points = (0...40).map { step -> PKStrokePoint in
            let t = CGFloat(step) / 40
            return PKStrokePoint(location: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), timeOffset: Double(step) * 0.01,
                                 size: CGSize(width: width, height: width), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(ink, color: color), path: PKStrokePath(controlPoints: points, creationDate: Date()))
    }

    static func markup(_ strokes: [PKStroke]) -> PaperMarkup {
        var markup = MarkupPaper.blank(size: pixels)
        markup.append(contentsOf: PKDrawing(strokes: strokes))
        return markup
    }

    // MARK: Pixels

    struct RGB: CustomStringConvertible {
        var r, g, b: CGFloat
        var luminance: CGFloat { 0.2126 * r + 0.7152 * g + 0.0722 * b }
        var description: String { String(format: "rgb(%.0f, %.0f, %.0f) L %.3f", r * 255, g * 255, b * 255, luminance) }
    }

    /// An opaque picture's pixels, read at Pencil-space points (scaled to the picture's size).
    struct Pixels {
        let width: Int, height: Int
        let bytes: [UInt8]

        init(_ image: CGImage) {
            width = image.width; height = image.height
            var buffer = [UInt8](repeating: 0, count: width * height * 4)
            let (w, h) = (width, height)
            buffer.withUnsafeMutableBytes { raw in
                let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                context.setFillColor(CGColor(gray: 1, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: w, height: h))
                context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            bytes = buffer
        }

        func at(_ point: CGPoint) -> RGB {
            let x = Int(point.x * CGFloat(width) / HighlighterBlendTests.pixels.width)
            let y = Int(point.y * CGFloat(height) / HighlighterBlendTests.pixels.height)
            let i = (y * width + x) * 4
            return RGB(r: CGFloat(bytes[i]) / 255, g: CGFloat(bytes[i + 1]) / 255, b: CGFloat(bytes[i + 2]) / 255)
        }
    }

    /// A PDF's page drawn at Pencil size.
    static func rasterise(_ pdf: Data, page index: Int = 0) throws -> CGImage {
        let page = try XCTUnwrap(PDFDocument(data: pdf)?.page(at: index))
        let context = try XCTUnwrap(CGContext(data: nil, width: Int(pixels.width), height: Int(pixels.height), bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: pixels))
        context.scaleBy(x: pixels.width / pagePoints.width, y: pixels.height / pagePoints.height)
        page.draw(with: .mediaBox, to: context)
        return try XCTUnwrap(context.makeImage())
    }

    static func write(_ image: CGImage, _ name: String) throws {
        let png = try XCTUnwrap(MarkupPaper.png(image))
        print("snapshot: \(try EditorSnapshotTests.write(png, name: name).path)")
    }

    /// The words under the highlight keep their luminance (within 10% of black on a light page;
    /// at least 90% of the plain words' on a dark one), and the highlight still shows: on white
    /// paper it is the canvas's yellow (`Theme.markupHighlighter`), on dark paper a clearly
    /// lighter, yellow cast.
    func assertSeeThrough(_ image: CGImage, dark: Bool, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let px = Pixels(image)
        let bar = px.at(Self.barUnder), paper = px.at(Self.paperUnder)
        let plainBar = px.at(Self.barPlain), plainPaper = px.at(Self.paperPlain)
        print("HIGHLIGHT \(label): words under \(bar) · paper under \(paper) · words \(plainBar) · paper \(plainPaper)")
        if dark {
            XCTAssertGreaterThanOrEqual(bar.luminance, plainBar.luminance * 0.9, "\(label): light words stay light under it", file: file, line: line)
            XCTAssertGreaterThan(paper.luminance - plainPaper.luminance, 0.15, "\(label): the highlight shows on dark paper", file: file, line: line)
            XCTAssertGreaterThan(paper.r - paper.b, 0.25, "\(label): and it is yellow", file: file, line: line)
            XCTAssertGreaterThan(bar.luminance - paper.luminance, 0.3, "\(label): the words stand out from it", file: file, line: line)
        } else {
            XCTAssertLessThanOrEqual(bar.luminance, 0.1, "\(label): black words stay black under it", file: file, line: line)
            let yellow = Theme.markupHighlighter
            let expected = RGB(r: CGFloat((yellow >> 16) & 0xff) / 255, g: CGFloat((yellow >> 8) & 0xff) / 255, b: CGFloat(yellow & 0xff) / 255)
            for (got, want) in [(paper.r, expected.r), (paper.g, expected.g), (paper.b, expected.b)] {
                XCTAssertEqual(got, want, accuracy: 6 / 255, "\(label): the canvas's yellow on white (\(paper) vs \(expected))", file: file, line: line)
            }
            XCTAssertLessThanOrEqual(plainBar.luminance, 0.02, file: file, line: line)
            XCTAssertGreaterThanOrEqual(plainPaper.luminance, 0.98, file: file, line: line)
        }
    }

    // MARK: Every renderer

    /// The flattened PDF (Share, Save PDF to…, the PDF the note view shows) from a page's
    /// `.drawing` and from its PaperKit marks, and the page's flattened `.png` (Claude's picture).
    func testEveryRendererKeepsTheWordsUnderAHighlight() async throws {
        for dark in [false, true] {
            let pdf = Self.pdf(dark: dark)
            let document = try XCTUnwrap(PDFDocument(data: pdf))
            let page = try Self.rasterise(pdf)
            for width in Theme.markupHighlighterWidths {
                let tag = "\(dark ? "dark" : "light")-\(Int(width))"
                let drawing = PKDrawing(strokes: [Self.highlight(width: width)])
                let markup = Self.markup([Self.highlight(width: width)])

                let fromDrawing = try Self.rasterise(await MarkupExport.flattenedPDF(document, dark: dark) { _, size in
                    MarkupInkLayers.ink(drawing, size: size, dark: dark)
                })
                assertSeeThrough(fromDrawing, dark: dark, "PDF from .drawing \(tag)")
                try Self.write(fromDrawing, "highlighter-pdf-drawing-\(tag)")

                let layers = await MarkupPaper.layers(markup, size: Self.pixels, dark: dark)
                XCTAssertNotNil(layers.highlights)
                XCTAssertNil(layers.marks, "a highlight alone is only in the highlight layer")
                let fromPaper = try Self.rasterise(await MarkupExport.flattenedPDF(document, dark: dark) { _, _ in layers })
                assertSeeThrough(fromPaper, dark: dark, "PDF from .paper \(tag)")

                let flattened = await MarkupPaper.image(markup, size: Self.pixels, page: page, dark: dark)
                let png = try XCTUnwrap(flattened)
                assertSeeThrough(png, dark: dark, "page .png \(tag)")
                try Self.write(png, "highlighter-png-\(tag)")
            }
        }
    }

    /// The whole way, as the owner did it: a PDF in a temp library highlighted at each size, saved,
    /// then the page's `.png`, the shared PDF and the marked PDF the note view shows. Pure ink
    /// (only `.drawing` files) and with a shape (`.paper` files) both.
    func testASavedDocumentShowsTheWordsUnderItsHighlights() async throws {
        for withShape in [false, true] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-highlighter-\(UUID().uuidString)")
            folders.append(root)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let source = root.appendingPathComponent("Costs.pdf")
            try Self.pdf().write(to: source)
            let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/c.json") })
            addTeardownBlock { @MainActor in model.libraryAI.cancel() }
            await model.openLibrary(root, persist: false)
            await model.markup.waitForReload()
            let package = try await model.markup.importPDF(from: source, title: "Costs", sourceFile: "Costs.pdf")
            let session = MarkupPaperSession(package: package, model: model,
                                             defaults: UserDefaults(suiteName: "ec-highlighter-\(UUID().uuidString)")!)
            session.autosaveDelay = .seconds(60)
            await session.load()
            XCTAssertTrue(session.isLoaded)
            for width in Theme.markupHighlighterWidths {
                let tag = "\(withShape ? "paper" : "drawing")-\(Int(width))"
                var page = Self.markup([Self.highlight(width: width)])
                if withShape {
                    MarkupPaper.insertShape(.box, from: CGPoint(x: 200, y: 1000), to: CGPoint(x: 500, y: 1200), color: .red,
                                            size: .medium, into: &page)
                }
                session.change(page: 0, to: page)
                let result = await session.save(highlights: false)
                let saved = try XCTUnwrap(result)
                XCTAssertEqual(saved.paperFiles?.isEmpty == false, withShape, "\(tag): which files the marks are drawn from")

                let folder = MarkupStore.folder(id: package.id, in: MarkupStore.root(in: root))
                let png = try Data(contentsOf: folder.appendingPathComponent("page-1.png"))
                let flat = try XCTUnwrap(NSBitmapImageRep(data: png)?.cgImage)
                assertSeeThrough(flat, dark: false, "saved page-1.png \(tag)")

                let item = try XCTUnwrap(model.markup.shareItem(saved))
                let shared = try await item.pdfData()
                assertSeeThrough(try Self.rasterise(shared), dark: false, "Share / Save PDF to… \(tag)")

                let marks = try XCTUnwrap(MarkedPDF.marks(forFile: "Costs.pdf", packages: [saved], root: MarkupStore.root(in: root)))
                let data = await marks.data()
                let shown = try Self.rasterise(try XCTUnwrap(data))
                assertSeeThrough(shown, dark: false, "the note view's marked PDF \(tag)")
                try Self.write(shown, "highlighter-note-view-\(tag)")
            }
        }
    }

    /// The Mac's markup canvas lays the page's marks the same way, and its outline while a
    /// highlight is dragged is the stroke it will be.
    func testTheMacCanvasShowsTheWordsUnderAHighlight() async throws {
        let session = MarkupPaperSession(package: .document(title: "Costs"), model: nil,
                                         defaults: UserDefaults(suiteName: "ec-highlighter-\(UUID().uuidString)")!)
        let page = MarkupPageImage(image: try Self.rasterise(Self.pdf()))
        session.load(pages: [page], markups: [Self.markup([Self.highlight(width: Theme.markupHighlighterWidths[1])])])
        let canvas = MacMarkupCanvas(session: session, index: 0)
        let frame = NSRect(x: 0, y: 0, width: 618, height: 618 * Self.pixels.height / Self.pixels.width)
        canvas.frame = frame
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        defer { window.close() }
        await canvas.renderNow()
        let rep = try XCTUnwrap(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
        canvas.cacheDisplay(in: canvas.bounds, to: rep)
        let image = try XCTUnwrap(rep.cgImage)
        assertSeeThrough(image, dark: false, "Mac canvas")
        try Self.write(image, "highlighter-mac-canvas")
    }

    /// Pen ink crossing a highlight stays the pen's colour, whichever was drawn first: the
    /// highlights are the bottom layer (on every renderer, as `MarkupInkLayers` lays them).
    func testPenInkOverAHighlightStaysOnTop() async throws {
        let pdf = Self.pdf()
        let document = try XCTUnwrap(PDFDocument(data: pdf))
        let page = try Self.rasterise(pdf)
        let blue = MarkupColor.blue.hex
        let want = RGB(r: CGFloat((blue >> 16) & 0xff) / 255, g: CGFloat((blue >> 8) & 0xff) / 255, b: CGFloat(blue & 0xff) / 255)
        // The pen first, the highlight over it (the order least kind to the pen).
        let strokes = [Self.penAcross(), Self.highlight(width: Theme.markupHighlighterWidths[2])]
        let drawing = PKDrawing(strokes: strokes), markup = Self.markup(strokes)
        let fromDrawing = try Self.rasterise(await MarkupExport.flattenedPDF(document) { _, size in MarkupInkLayers.ink(drawing, size: size, dark: false) })
        let paperLayers = await MarkupPaper.layers(markup, size: Self.pixels)
        XCTAssertNotNil(paperLayers.marks)
        XCTAssertNotNil(paperLayers.highlights)
        let fromPaper = try Self.rasterise(await MarkupExport.flattenedPDF(document) { _, _ in paperLayers })
        let flattened = await MarkupPaper.image(markup, size: Self.pixels, page: page)
        let png = try XCTUnwrap(flattened)
        for (label, image) in [("PDF from .drawing", fromDrawing), ("PDF from .paper", fromPaper), ("page .png", png)] {
            let got = Pixels(image).at(Self.crossing)
            XCTAssertEqual(got.r, want.r, accuracy: 8 / 255, "\(label): \(got) is the pen's blue")
            XCTAssertEqual(got.g, want.g, accuracy: 8 / 255, "\(label): \(got) is the pen's blue")
            XCTAssertEqual(got.b, want.b, accuracy: 8 / 255, "\(label): \(got) is the pen's blue")
            assertSeeThrough(image, dark: false, "\(label) with pen")
        }
        try Self.write(png, "highlighter-pen-over")
    }

    /// The split keeps every mark exactly once, in order, each on its own side.
    func testSplittingAPageKeepsEveryMarkOnce() {
        var markup = Self.markup([Self.penAcross(), Self.highlight(width: 20), Self.highlight(width: 48)])
        MarkupPaper.insertShape(.box, from: CGPoint(x: 200, y: 1000), to: CGPoint(x: 500, y: 1200), color: .red, size: .medium, into: &markup)
        let (highlights, marks) = MarkupPaper.split(markup)
        XCTAssertEqual(highlights.subelements.strokes.map(\.ink.inkType), [.marker, .marker])
        XCTAssertEqual(highlights.subelements.count, 2)
        XCTAssertEqual(marks.subelements.strokes.map(\.ink.inkType), [.pen])
        XCTAssertEqual(marks.subelements.count, 2, "the pen stroke and the box")
        XCTAssertEqual(MarkupPaper.ids(highlights).union(MarkupPaper.ids(marks)), MarkupPaper.ids(markup))
        XCTAssertTrue(MarkupPaper.ids(highlights).isDisjoint(with: MarkupPaper.ids(marks)))
    }
}
#endif // SDK27
