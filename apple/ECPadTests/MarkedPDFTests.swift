import AppKit
import PDFKit
import PencilKit
import XCTest

/// A PDF shows its saved marks wherever EC Pad shows it (2026-11-18; Eddie: “i just annotated a
/// pdf olto price and when i saved it it disappeared”): the ink was saved in the file's markup,
/// but the project's viewer he landed on after Done showed the file without it. The marks are the
/// file's markup's ink over the markup's own pages (`MarkedPDF`, Share's composer); the file is
/// never changed. Temp libraries only.
@MainActor
final class MarkedPDFTests: XCTestCase {
    private var folders: [URL] = []

    override func tearDown() {
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        folders = []
        super.tearDown()
    }

    static let file = "Projects/Price/Deck.pdf"
    /// A 16:9 slide: 960 × 540 pt, Pencil's page space 1600 × 900 px.
    static let slide = CGSize(width: 960, height: 540)

    // MARK: Fixtures

    /// A deck of `pages` slides: a title on each, away from where the ink goes; `heavy` adds a
    /// photo-like picture per slide (an 8 MB-ish deck at 36 slides).
    static func deck(pages: Int, heavy: Bool = false) -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: slide)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        var generator = SystemRandomNumberGenerator()
        for index in 0..<pages {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(box)
            let title = NSAttributedString(string: "Slide \(index + 1)", attributes: [.font: NSFont.systemFont(ofSize: 36)])
            context.textPosition = CGPoint(x: 60, y: 470)
            CTLineDraw(CTLineCreateWithAttributedString(title), context)
            context.setFillColor(CGColor(gray: 0.85, alpha: 1))
            context.fill(CGRect(x: 60, y: 60, width: 840, height: 40))
            if heavy {
                let side = (w: 420, h: 236)
                var bytes = [UInt8](repeating: 0, count: side.w * side.h * 4)
                for i in stride(from: 0, to: bytes.count, by: 4) {
                    let v = UInt8.random(in: 150...255, using: &generator)
                    bytes[i] = v; bytes[i + 1] = v; bytes[i + 2] = UInt8.random(in: 150...255, using: &generator); bytes[i + 3] = 255
                }
                let image = CGContext(data: &bytes, width: side.w, height: side.h, bitsPerComponent: 8, bytesPerRow: side.w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
                context.draw(image, in: CGRect(x: 480, y: 120, width: 420, height: 236))
            }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    /// A pen line across a page's Pencil space at `y` px from the top.
    nonisolated static func ink(y: CGFloat = 300) -> PKDrawing {
        let points = [CGPoint(x: 240, y: y), CGPoint(x: 800, y: y + 2), CGPoint(x: 1360, y: y)].enumerated().map { index, point in
            PKStrokePoint(location: point, timeOffset: Double(index) * 0.05, size: CGSize(width: 24, height: 24),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date()))])
    }

    /// A library with the deck at `file` and its markup root.
    private func library(pages: Int = 3, heavy: Bool = false) throws -> (library: URL, markup: URL, deck: URL) {
        let library = FileManager.default.temporaryDirectory.appendingPathComponent("ec-marked-pdf-\(UUID().uuidString)")
        folders.append(library)
        let deck = library.appendingPathComponent(Self.file)
        try FileManager.default.createDirectory(at: deck.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.deck(pages: pages, heavy: heavy).write(to: deck)
        return (library, MarkupStore.root(in: library), deck)
    }

    /// The deck's markup with `ink` saved on the given pages (a save stamps `modified`, as the annotator's).
    @discardableResult
    static func annotate(_ deck: URL, root: URL, pages: [Int], ink: PKDrawing = MarkedPDFTests.ink(),
                         modified: Date = Date(), package existing: MarkupPackage? = nil) throws -> MarkupPackage {
        var package = try existing ?? MarkupStore.importPDF(from: deck, title: "Deck", sourceFile: file, in: root, coordinated: false)
        for index in pages {
            try MarkupStore.saveAnnotation(ink.dataRepresentation(), name: MarkupExport.drawingName(page: index), package: &package, in: root)
        }
        package.modified = modified
        try MarkupStore.update(package, in: root, coordinated: false)
        return package
    }

    /// Dark pixels where the ink line goes (300 px down a 900 px page, its middle stretch), the
    /// page drawn at its own size in points.
    static func inkPixels(_ page: PDFPage, y: CGFloat = 300) -> Int {
        let size = MarkupExport.displaySize(of: page)
        let width = Int(size.width), height = Int(size.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        page.draw(with: .mediaBox, to: context)
        // Row 0 of the buffer is the top of the page.
        let row = Int(y / 900 * size.height)
        var dark = 0
        for r in max(0, row - 6)...min(height - 1, row + 6) {
            for x in Int(size.width * 0.25)..<Int(size.width * 0.75) {
                let i = (r * width + x) * 4
                if Int(bytes[i]) + Int(bytes[i + 1]) + Int(bytes[i + 2]) < 200 { dark += 1 }
            }
        }
        return dark
    }

    // MARK: What is shown

    func testAMarkedPageShowsItsInkOverTheMarkupsPagesAndTheFileIsUnchanged() async throws {
        let (_, root, deck) = try library()
        let before = try Data(contentsOf: deck)
        try Self.annotate(deck, root: root, pages: [1])

        let marks = try XCTUnwrap(MarkedPDF.marks(forFile: Self.file, packages: MarkupStore.all(in: root), root: root))
        let markedData = await marks.data()
        let shown = try XCTUnwrap(markedData.flatMap(PDFDocument.init(data:)), "the marked document")
        let plain = try XCTUnwrap(PDFDocument(url: deck))
        XCTAssertEqual(shown.pageCount, 3)
        XCTAssertGreaterThan(Self.inkPixels(try XCTUnwrap(shown.page(at: 1))), 1_000, "the ink is on the marked page")
        XCTAssertEqual(Self.inkPixels(try XCTUnwrap(plain.page(at: 1))), 0, "the file has no ink there")
        XCTAssertEqual(Self.inkPixels(try XCTUnwrap(shown.page(at: 0))), 0, "a page without ink shows none")
        XCTAssertEqual(MarkupExport.displaySize(of: try XCTUnwrap(shown.page(at: 1))), Self.slide, "the page keeps its size")
        XCTAssertEqual(try Data(contentsOf: deck), before, "the file is never written")
    }

    func testWithoutSavedInkTheFileIsShownAlone() async throws {
        let (_, root, deck) = try library()
        XCTAssertNil(MarkedPDF.marks(forFile: Self.file, packages: [], root: root), "no markup")

        // A markup opened but never drawn on.
        var package = try MarkupStore.importPDF(from: deck, title: "Deck", sourceFile: Self.file, in: root, coordinated: false)
        XCTAssertNil(MarkedPDF.marks(forFile: Self.file, packages: MarkupStore.all(in: root), root: root), "no ink saved")

        package = try Self.annotate(deck, root: root, pages: [0], package: package)
        XCTAssertNotNil(MarkedPDF.marks(forFile: Self.file, packages: [package], root: root))
        XCTAssertNil(MarkedPDF.marks(forFile: "Projects/Price/Other.pdf", packages: [package], root: root), "another file's markup")
        var discarded = package; discarded.state = .discarded
        XCTAssertNil(MarkedPDF.marks(forFile: Self.file, packages: [discarded], root: root), "discarded")
        var applied = package; applied.state = .applied(Date())
        XCTAssertNil(MarkedPDF.marks(forFile: Self.file, packages: [applied], root: root), "applied")
        var copy = package; copy.kind = nil
        XCTAssertNil(MarkedPDF.marks(forFile: Self.file, packages: [copy], root: root), "a note's copy is not the file's")

        // Ink still in iCloud (its placeholder only), or the markup's PDF gone: nothing to draw,
        // the file alone, and no download waited on.
        let folder = MarkupStore.folder(id: package.id, in: root)
        let drawing = folder.appendingPathComponent(MarkupExport.drawingName(page: 0))
        let saved = try Data(contentsOf: drawing)
        try FileManager.default.removeItem(at: drawing)
        try Data().write(to: MaterializedFile.placeholderURL(for: drawing))
        let pending = try XCTUnwrap(MarkedPDF.marks(forFile: Self.file, packages: [package], root: root))
        let stillInICloud = await pending.data()
        XCTAssertNil(stillInICloud, "ink still in iCloud")
        try FileManager.default.removeItem(at: MaterializedFile.placeholderURL(for: drawing))
        try saved.write(to: drawing)
        let arrived = await pending.data()
        XCTAssertNotNil(arrived, "the ink arrived")
        try FileManager.default.removeItem(at: folder.appendingPathComponent(MarkupStore.pdfName))
        let unreadable = await pending.data()
        XCTAssertNil(unreadable, "the markup's pages unreadable")
    }

    func testTheKeyChangesWithEachSaveTheNewestMarkupAndInkArrivingAfterItsSidecar() async throws {
        let (library, root, deck) = try library()
        let first = try Self.annotate(deck, root: root, pages: [0], modified: Date(timeIntervalSinceNow: -60))
        let markup = MarkupController()
        markup.open(library: library)
        await markup.waitForReload()
        let one = try XCTUnwrap(markup.marks(forFile: Self.file))
        XCTAssertEqual(one.package.id, first.id)

        markup.reload()
        await markup.waitForReload()
        XCTAssertEqual(markup.marks(forFile: Self.file), one, "nothing changed: the same key (no rebuild)")

        // Saved again.
        let second = try Self.annotate(deck, root: root, pages: [1], modified: Date(timeIntervalSinceNow: -30), package: first)
        markup.reload()
        await markup.waitForReload()
        let two = try XCTUnwrap(markup.marks(forFile: Self.file))
        XCTAssertEqual(two.package.id, first.id)
        XCTAssertNotEqual(two.key, one.key, "a save changes it")
        XCTAssertEqual(two.package.drawingFiles, second.drawingFiles)

        // Another device's ink lands after its sidecar: the same sidecar, a new ink file.
        let drawing = MarkupStore.folder(id: first.id, in: root).appendingPathComponent(MarkupExport.drawingName(page: 1))
        try Self.ink(y: 600).dataRepresentation().write(to: drawing)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 5)], ofItemAtPath: drawing.path)
        markup.reload()
        await markup.waitForReload()
        let three = try XCTUnwrap(markup.marks(forFile: Self.file))
        XCTAssertEqual(three.package, two.package, "the sidecar is the same")
        XCTAssertNotEqual(three.key, two.key, "the ink file that arrived changes it")

        // A second markup of the same file, newer: it is the one shown (the pen's).
        let newer = try Self.annotate(deck, root: root, pages: [2])
        markup.reload()
        await markup.waitForReload()
        let four = try XCTUnwrap(markup.marks(forFile: Self.file))
        XCTAssertEqual(four.package.id, newer.id)
        XCTAssertEqual(markup.documentMarkup(forFile: Self.file)?.id, newer.id, "the same markup the pen opens")
        XCTAssertNotEqual(four.key, three.key)

        // Discarded: the older one again; both gone: nothing.
        try markup.discard(newer)
        XCTAssertEqual(markup.marks(forFile: Self.file)?.package.id, first.id)
        try markup.discard(second)
        XCTAssertNil(markup.marks(forFile: Self.file))
    }

    /// Eddie's deck: 36 slides, 16:9, a picture on each, ink on half. Made off the main actor in
    /// well under the bound (about 1–2 s on a Mac for his real 8 MB deck), the main actor free
    /// meanwhile, and a build no longer wanted stops early.
    func testAThirtySixSlideDeckIsMarkedQuicklyAndOffTheMainActor() async throws {
        let (_, root, deck) = try library(pages: 36, heavy: true)
        let inked = Array(stride(from: 0, to: 36, by: 2))
        try Self.annotate(deck, root: root, pages: inked)
        let marks = try XCTUnwrap(MarkedPDF.marks(forFile: Self.file, packages: MarkupStore.all(in: root), root: root))
        let size = try FileManager.default.attributesOfItem(atPath: deck.path)[.size] as? Int ?? 0
        print("marked deck: \(size / 1_000) kB, \(inked.count) inked of 36")

        var ticks = 0
        let ticker = Task { @MainActor in
            while !Task.isCancelled { ticks += 1; try? await Task.sleep(for: .milliseconds(5)) }
        }
        let started = ContinuousClock.now
        let data = await MarkedPDF.build(marks)
        let elapsed = ContinuousClock.now - started
        ticker.cancel()
        print("marked deck built in \(elapsed), main actor ticked \(ticks) times")

        let shown = try XCTUnwrap(data.flatMap(PDFDocument.init(data:)))
        XCTAssertEqual(shown.pageCount, 36)
        XCTAssertLessThan(elapsed, .seconds(8) * testMachineScale, "a 36-slide deck must not take this long")
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        XCTAssertGreaterThan(Double(ticks), seconds / 0.005 * 0.3, "the main actor was held while the marks were made")
        for index in [0, 16, 34] { XCTAssertGreaterThan(Self.inkPixels(try XCTUnwrap(shown.page(at: index))), 1_000, "slide \(index + 1) inked") }
        for index in [1, 35] { XCTAssertEqual(Self.inkPixels(try XCTUnwrap(shown.page(at: index))), 0, "slide \(index + 1) not inked") }

        // Cancelled (a newer save, the preview gone): it stops between pages.
        let cancelled = Task { await MarkedPDF.build(marks) }
        try await Task.sleep(for: .milliseconds(20))
        let cancelledAt = ContinuousClock.now
        cancelled.cancel()
        let result = await cancelled.value
        print("cancelled build returned after \(ContinuousClock.now - cancelledAt)")
        XCTAssertNil(result, "a cancelled build gives nothing")
    }

    /// A picture drawn on with the pen (its markup's page is a one-page PDF of it): the preview
    /// shows that page with the ink; the picture itself is never written.
    func testAPictureDrawnOnShowsItsInk() async throws {
        let (library, root, _) = try library()
        let picture = library.appendingPathComponent("Projects/Price/whiteboard.png")
        let image = NSImage(size: NSSize(width: 1600, height: 900), flipped: false) { rect in
            NSColor(white: 0.96, alpha: 1).setFill(); rect.fill(); return true
        }
        let png = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]))
        try png.write(to: picture)
        var package = try MarkupStore.importPicture(from: picture, title: "whiteboard", sourceFile: "Projects/Price/whiteboard.png",
                                                    in: root, coordinated: false)
        XCTAssertNil(MarkedPDF.marks(forFile: "Projects/Price/whiteboard.png", packages: [package], root: root), "no ink yet: the picture")
        try MarkupStore.saveAnnotation(Self.ink().dataRepresentation(), name: MarkupExport.drawingName(page: 0), package: &package, in: root)
        let marks = try XCTUnwrap(MarkedPDF.marks(forFile: "Projects/Price/whiteboard.png", packages: [package], root: root))
        let markedData = await marks.data()
        let shown = try XCTUnwrap(markedData.flatMap(PDFDocument.init(data:)))
        XCTAssertEqual(shown.pageCount, 1)
        XCTAssertGreaterThan(Self.inkPixels(try XCTUnwrap(shown.page(at: 0))), 1_000, "the ink on the picture")
        XCTAssertEqual(try Data(contentsOf: picture), png, "the picture is never written")
    }

    // MARK: Swapping keeps the page

    func testSwappingTheDocumentKeepsThePageAndSpot() throws {
        // Measured on macOS 27 (PDFKit's scroll positions); macOS 26 lays it out differently (JC Pad NOTES.md, Toolchain).
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 { throw XCTSkip("macOS 27 layout") }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 800), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = PDFView(frame: window.contentLayoutRect)
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        window.contentView = view
        let plain = try XCTUnwrap(PDFDocument(data: Self.deck(pages: 36)))
        view.swapDocument(plain)
        view.layoutDocumentView()
        view.go(to: try XCTUnwrap(plain.page(at: 20)))
        XCTAssertEqual(view.currentPage.map(plain.index(for:)), 20)
        let spot = try XCTUnwrap(view.currentDestination?.point)

        let marked = try XCTUnwrap(PDFDocument(data: Self.deck(pages: 36)))
        view.swapDocument(marked)
        XCTAssertTrue(view.document === marked)
        XCTAssertEqual(view.currentPage.map(marked.index(for:)), 20, "the same page, not page 1")
        let after = try XCTUnwrap(view.currentDestination?.point)
        XCTAssertEqual(after.y, spot.y, accuracy: 2, "the same spot on it")

        // Fewer pages (the markup's copy of an older file): its last page.
        let short = try XCTUnwrap(PDFDocument(data: Self.deck(pages: 10)))
        view.swapDocument(short)
        XCTAssertEqual(view.currentPage.map(short.index(for:)), 9)
    }
}
