import AppKit
import CoreText
import PaperKit
import PDFKit
import PencilKit
import XCTest

#if SDK27 // the markup bar's PaperKit code is only built with the 27 SDK
/// The markup bar's storage and model (2026-11-18, Eddie: “for marking up documents, i want them
/// to be like clean shot”): a page's PaperKit marks round-trip, old `.drawing` ink comes in as
/// strokes, a document with shapes is schema 2 (older builds skip it), pure ink stays schema 1,
/// shapes reach the flattened page and every exported PDF, highlighter strokes still become
/// Highlights, and the bar's edits (shapes, Number, Text, restyle, delete, Undo) do what they say.
/// Temp libraries only.
@available(macOS 27, *)
@MainActor
final class MarkupPaperTests: XCTestCase {
    /// PaperKit's marks need macOS 27 (an older system runs the class anyway: skipped).
    override func setUpWithError() throws {
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 { throw XCTSkip("macOS 27") }
    }

    private var folders: [URL] = []

    override func tearDown() {
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        folders = []
        super.tearDown()
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "timed out", file: file, line: line)
    }

    /// A Letter page (612 × 792) with “Important passage” near its top: Pencil space 1236 × 1600.
    static func pdf(pages: Int = 1) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        for _ in 0..<pages {
            context.beginPDFPage(nil)
            context.textMatrix = .identity
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Important passage", attributes: [
                .font: CTFontCreateWithName("Helvetica" as CFString, 24, nil)
            ]))
            context.textPosition = CGPoint(x: 72, y: 700)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    static func stroke(_ ink: PKInkingTool.InkType, from a: CGPoint, to b: CGPoint, width: CGFloat = 8,
                       color: NSColor = .black) -> PKStroke {
        let points = (0...10).map { step -> PKStrokePoint in
            let t = CGFloat(step) / 10
            return PKStrokePoint(location: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), timeOffset: Double(step) * 0.01,
                                 size: CGSize(width: width, height: width), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(ink, color: color), path: PKStrokePath(controlPoints: points, creationDate: Date()))
    }

    /// A library with one imported PDF, its model open.
    private func library(pages: Int = 1) async throws -> (model: AppModel, package: MarkupPackage, root: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-paper-\(UUID().uuidString)")
        folders.append(root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("Reading.pdf")
        try Self.pdf(pages: pages).write(to: source)
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/c.json") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        await model.openLibrary(root, persist: false)
        await model.markup.waitForReload()
        let package = try await model.markup.importPDF(from: source, title: "Reading", sourceFile: "Reading.pdf")
        return (model, package, root)
    }

    private func folder(_ package: MarkupPackage, _ root: URL) -> URL {
        MarkupStore.folder(id: package.id, in: MarkupStore.root(in: root))
    }

    private func sidecar(_ package: MarkupPackage, _ root: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: folder(package, root).appendingPathComponent(MarkupStore.sidecarName))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func session(_ model: AppModel, _ package: MarkupPackage, defaults: UserDefaults? = nil) async throws -> MarkupPaperSession {
        let suite = defaults ?? UserDefaults(suiteName: "ec-paper-\(UUID().uuidString)")!
        let session = MarkupPaperSession(package: package, model: model, defaults: suite)
        session.autosaveDelay = .seconds(60)
        await session.load()
        XCTAssertNil(session.loadError)
        XCTAssertTrue(session.isLoaded)
        return session
    }

    private func savedPackage(_ session: MarkupPaperSession, highlights: Bool = true) async throws -> MarkupPackage {
        let saved = await session.save(highlights: highlights)
        return try XCTUnwrap(saved)
    }

    /// The pixel at (x, y) of `image` (top-left origin) as (r, g, b).
    static func pixel(_ image: CGImage, x: Int, y: Int) -> (r: Int, g: Int, b: Int) {
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        let p = context.data!.assumingMemoryBound(to: UInt8.self)
        return (Int(p[0]), Int(p[1]), Int(p[2]))
    }

    static func isRed(_ p: (r: Int, g: Int, b: Int)) -> Bool { p.r > 180 && p.g < 110 && p.b < 110 }

    // MARK: Storage

    func testShapesTextAndBadgesRoundTripThroughTheirPaperData() async throws {
        var page = MarkupPaper.blank(size: CGSize(width: 1236, height: 1600))
        XCTAssertNotNil(MarkupPaper.insertShape(.box, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 300), color: .red, size: .medium, into: &page))
        XCTAssertNotNil(MarkupPaper.insertShape(.circle, from: CGPoint(x: 500, y: 100), to: CGPoint(x: 700, y: 300), color: .blue, size: .small, into: &page))
        XCTAssertNotNil(MarkupPaper.insertShape(.line, from: CGPoint(x: 100, y: 500), to: CGPoint(x: 600, y: 520), color: .green, size: .large, into: &page))
        XCTAssertNotNil(MarkupPaper.insertShape(.arrow, from: CGPoint(x: 100, y: 700), to: CGPoint(x: 600, y: 900), color: .black, size: .medium, into: &page))
        XCTAssertNotNil(MarkupPaper.insertNumber(1, at: CGPoint(x: 900, y: 200), color: .red, size: .medium, into: &page))
        XCTAssertNotNil(MarkupPaper.insertText("Check this", at: CGPoint(x: 800, y: 600), color: .orange, size: .large, into: &page))
        page.subelements.append(Self.stroke(.pen, from: CGPoint(x: 100, y: 1200), to: CGPoint(x: 800, y: 1250)))
        XCTAssertNil(MarkupPaper.insertShape(.box, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 12, y: 12), color: .red, size: .medium, into: &page),
                     "a click is not a box")

        let data = try await page.dataRepresentation()
        let back = try PaperMarkup(dataRepresentation: data)
        XCTAssertEqual(back.subelements.count, 7)
        XCTAssertEqual(back.subelements.strokes.count, 1)
        XCTAssertTrue(MarkupPaper.hasShapes(back))
        XCTAssertEqual(MarkupPaper.numbers(in: [back]), [1])
        let texts = back.subelements.compactMap { ($0 as? ShapeMarkup).flatMap { MarkupPaper.isTextBox($0) ? String($0.attributedText.characters) : nil } }
        XCTAssertEqual(texts, ["Check this"])
        let arrows = back.subelements.compactMap { $0 as? ShapeMarkup }.filter { $0.endLineMarker == .arrow }
        XCTAssertEqual(arrows.count, 1, "the Arrow keeps its head; the Line has none")
        let box = try XCTUnwrap(back.subelements.compactMap { $0 as? ShapeMarkup }.first { if case .rectangle = $0.shape { return $0.fillColor == nil && $0.attributedText.characters.isEmpty }; return false })
        XCTAssertEqual(box.frame, CGRect(x: 100, y: 100, width: 300, height: 200), "exactly the dragged frame")
        XCTAssertEqual(box.lineWidth, MarkupSize.medium.strokeWidth)
        XCTAssertNil(box.fillColor, "outline only")
        XCTAssertEqual(MarkupColor.matching(box.strokeColor), .red)
    }

    func testAnOldDrawingComesInAsStrokesWithItsGeometry() throws {
        let marker = Self.stroke(.marker, from: CGPoint(x: 140, y: 170), to: CGPoint(x: 600, y: 170), width: 30, color: .yellow)
        let pen = Self.stroke(.pen, from: CGPoint(x: 100, y: 400), to: CGPoint(x: 500, y: 600))
        let drawing = PKDrawing(strokes: [marker, pen])
        let page = try MarkupPaper.page(paper: nil, drawing: drawing.dataRepresentation(), size: CGSize(width: 1236, height: 1600))
        XCTAssertEqual(page.bounds.size, CGSize(width: 1236, height: 1600))
        XCTAssertEqual(page.subelements.strokes.count, 2)
        XCTAssertFalse(MarkupPaper.hasShapes(page))
        XCTAssertEqual(HighlightStroke.markers(in: MarkupPaper.strokes(page)), HighlightStroke.markers(in: drawing),
                       "the highlighter strokes Highlights read are where they were")
        XCTAssertTrue(MarkupPaper.isEmpty(try MarkupPaper.page(paper: nil, drawing: nil, size: CGSize(width: 10, height: 10))))
        XCTAssertThrowsError(try MarkupPaper.page(paper: Data([1, 2, 3]), drawing: nil, size: CGSize(width: 10, height: 10)))
    }

    func testOpeningOldInkWritesNothingUntilAMarkChanges() async throws {
        let (model, package, root) = try await library()
        let ink = PKDrawing(strokes: [Self.stroke(.pen, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 120))])
        try model.markup.savePages([0: (drawing: ink.dataRepresentation(), png: Data([1]))], for: package)
        let before = try FileManager.default.contentsOfDirectory(atPath: folder(package, root).path).sorted()
        let stamp = try FileManager.default.attributesOfItem(atPath: folder(package, root).appendingPathComponent(MarkupStore.sidecarName).path)[.modificationDate] as? Date

        let session = try await session(model, package)
        XCTAssertEqual(session.markups.first?.subelements.strokes.count, 1, "the old ink, as strokes")
        XCTAssertEqual(session.changedPages, [])
        await session.save()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder(package, root).path).sorted(), before)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: folder(package, root).appendingPathComponent(MarkupStore.sidecarName).path)[.modificationDate] as? Date, stamp,
                       "nothing rewritten")
        XCTAssertEqual(try sidecar(package, root)["schema"] as? Int, 1)
    }

    func testShapesMakeASchemaTwoPackageAndPureInkGoesBackToSchemaOne() async throws {
        let (model, package, root) = try await library(pages: 2)
        let session = try await session(model, package)
        session.settings.tool = .box
        XCTAssertTrue(session.drawShape(page: 1, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400)))
        let saved = try await savedPackage(session)
        XCTAssertEqual(saved.schema, MarkupPackage.shapesSchema)
        XCTAssertEqual(saved.paperFiles, ["page-2.paper"])
        var json = try sidecar(package, root)
        XCTAssertEqual(json["schema"] as? Int, 2, "builds before the bar load only schema 1: they skip it, never rewrite it")
        XCTAssertEqual(json["paperFiles"] as? [String], ["page-2.paper"])
        XCTAssertEqual(json["drawingFiles"] as? [String], ["page-2.drawing"], "strokes are still written for every stroke reader")
        let loaded = try XCTUnwrap(MarkupStore.load(id: package.id, in: MarkupStore.root(in: root)), "this build opens schema 2")
        XCTAssertEqual(loaded.paperFiles, ["page-2.paper"])

        // Reopened: the box is there.
        let again = try await self.session(model, loaded)
        XCTAssertTrue(MarkupPaper.hasShapes(again.markups[1]))

        // The box goes, a pen stroke stays: plain ink again, readable by every build.
        var page = again.markups[1]
        MarkupPaper.delete(MarkupPaper.ids(page), in: &page)
        page.subelements.append(Self.stroke(.pen, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 300, y: 300)))
        again.change(page: 1, to: page)
        let plain = try await savedPackage(again)
        XCTAssertEqual(plain.schema, 1)
        XCTAssertNil(plain.paperFiles)
        json = try sidecar(package, root)
        XCTAssertNil(json["paperFiles"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder(package, root).appendingPathComponent("page-2.paper").path))
        let ink = try XCTUnwrap(model.markup.savedDrawings(plain)[1].flatMap { try? PKDrawing(data: $0) })
        XCTAssertEqual(ink.strokes.count, 1)
    }

    func testANewerSchemaIsSkippedNotOpened() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-paper-\(UUID().uuidString)")
        folders.append(root)
        var package = MarkupPackage.document(title: "Future")
        package.schema = 3
        try MarkupStore.update(package, in: root, coordinated: false)
        XCTAssertNil(MarkupStore.load(id: package.id, in: root))
        package.schema = 2
        try MarkupStore.update(package, in: root, coordinated: false)
        // This class runs only where the markup bar exists (27). A system before it skips schema 2
        // as an older build does (`supportedSchemas`): its Pencil pages would save strokes over shapes.
        XCTAssertEqual(MarkupPackage.supportedSchemas, 1...2)
        XCTAssertNotNil(MarkupStore.load(id: package.id, in: root))
    }

    func testAShapeIsInTheFlattenedPageAndEveryExportedPDF() async throws {
        let (model, package, root) = try await library()
        let session = try await session(model, package)
        session.settings = MarkupToolSettings(tool: .box, color: .red, size: .large)
        // A red box whose left edge runs down x = 600 (Pencil space) from y = 800 to 1200.
        XCTAssertTrue(session.drawShape(page: 0, from: CGPoint(x: 600, y: 800), to: CGPoint(x: 1000, y: 1200)))
        let saved = try await savedPackage(session)

        // The flattened page (what Claude and the reader see).
        let png = try Data(contentsOf: folder(package, root).appendingPathComponent("page-1.png"))
        let flat = try XCTUnwrap(NSBitmapImageRep(data: png)?.cgImage)
        XCTAssertEqual(flat.width, 1236)
        XCTAssertTrue(Self.isRed(Self.pixel(flat, x: 600, y: 1000)), "\(Self.pixel(flat, x: 600, y: 1000))")
        XCTAssertFalse(Self.isRed(Self.pixel(flat, x: 800, y: 1000)), "outline only")

        // Share and Save PDF to… (one export).
        let item = try XCTUnwrap(model.markup.shareItem(saved))
        let exported = try await item.pdfData()
        let pdf = try XCTUnwrap(PDFDocument(data: exported))
        XCTAssertTrue(MarkupExport.isAnnotatedExport(pdf))
        let page = try XCTUnwrap(pdf.page(at: 0))
        // 612 pt wide: x 600 px ≈ 297 pt; y 1000 px from the top ≈ 495 pt down.
        let rendered = try XCTUnwrap(page.thumbnail(of: CGSize(width: 1236, height: 1600), for: .mediaBox).cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertTrue(Self.isRed(Self.pixel(rendered, x: 600, y: 1000)), "\(Self.pixel(rendered, x: 600, y: 1000))")
        let shared = try await model.markup.annotatedPDF(saved)
        XCTAssertNotNil(PDFDocument(url: shared))

        // Save PDF to… writes that same export into the library.
        let message = try await model.saveAnnotatedPDF(saved, to: .folder(""))
        XCTAssertFalse(message.isEmpty)
        let file = try XCTUnwrap(model.markup.latest(saved).savedPDF?.file)
        let written = try XCTUnwrap(PDFDocument(url: root.appendingPathComponent(file)))
        let writtenImage = try XCTUnwrap(written.page(at: 0)?.thumbnail(of: CGSize(width: 1236, height: 1600), for: .mediaBox).cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertTrue(Self.isRed(Self.pixel(writtenImage, x: 600, y: 1000)))
    }

    func testHighlighterStrokesStillBecomeHighlights() async throws {
        let (model, package, _) = try await library()
        let session = try await session(model, package)
        session.settings.tool = .box
        session.drawShape(page: 0, from: CGPoint(x: 600, y: 800), to: CGPoint(x: 1000, y: 1200))
        // “Important passage”: baseline 700 pt up a 792 pt page, 24 pt Helvetica → about y 150–190 px.
        var page = session.markups[0]
        page.subelements.append(MarkupPaper.stroke(through: (0...20).map { CGPoint(x: 140 + CGFloat($0) * 22, y: 172) },
                                                   tool: MarkupPaper.highlighterTool(size: .large))!)
        session.change(page: 0, to: page)
        let saved = try await savedPackage(session, highlights: true)
        let ink = try XCTUnwrap(model.markup.savedDrawings(saved)[0].flatMap { try? PKDrawing(data: $0) })
        XCTAssertEqual(ink.strokes.map(\.ink.inkType), [.marker], "the .drawing has the strokes, never the box")
        try await until { model.highlights.items.contains { $0.packageID == package.id } }
        let found = model.highlights.items.filter { $0.packageID == package.id }
        XCTAssertTrue(found.contains { $0.quote.contains("Important") }, "\(found.map(\.quote))")
    }

    // MARK: The bar's edits

    func testNumbersCountOnAcrossTheDocument() async throws {
        let (model, package, _) = try await library(pages: 2)
        let session = try await session(model, package)
        session.settings.tool = .number
        session.placeNumber(page: 0, at: CGPoint(x: 200, y: 200))
        session.placeNumber(page: 1, at: CGPoint(x: 200, y: 200))
        session.placeNumber(page: 0, at: CGPoint(x: 400, y: 400))
        XCTAssertEqual(MarkupPaper.numbers(in: session.markups).sorted(), [1, 2, 3])
        // Delete 2: the next is still the highest + 1.
        var second = session.markups[1]
        MarkupPaper.delete(MarkupPaper.ids(second), in: &second)
        session.change(page: 1, to: second)
        XCTAssertEqual(MarkupPaper.nextNumber(session.markups), 4)
        XCTAssertEqual(MarkupPaper.nextNumber([MarkupPaper.blank(size: CGSize(width: 10, height: 10))]), 1, "starting at 1")
        // A badge is a filled circle in the colour, its number centred.
        let badge = try XCTUnwrap(session.markups[0].subelements.compactMap { $0 as? ShapeMarkup }.first)
        XCTAssertEqual(MarkupColor.matching(badge.fillColor), .red)
        XCTAssertEqual(badge.frame.width, MarkupSize.medium.badgeDiameter)
        XCTAssertEqual(badge.frame.midX, 200, accuracy: 0.5)
    }

    func testTextIsPlacedTypedAndEdited() async throws {
        let (model, package, _) = try await library()
        let session = try await session(model, package)
        session.settings = MarkupToolSettings(tool: .text, color: .blue, size: .small)
        session.beginText(page: 0, at: CGPoint(x: 300, y: 300))
        XCTAssertNotNil(session.textEntry)
        session.commitText("   ")
        XCTAssertTrue(MarkupPaper.isEmpty(session.markups[0]), "no words, no box")
        session.beginText(page: 0, at: CGPoint(x: 300, y: 300))
        session.commitText("Rework this")
        let id = try XCTUnwrap(MarkupPaper.ids(session.markups[0]).first)
        XCTAssertEqual(MarkupPaper.text(of: id, in: session.markups[0]), "Rework this")
        XCTAssertEqual(MarkupPaper.style(of: id, in: session.markups[0]).color, .blue)
        XCTAssertEqual(MarkupPaper.style(of: id, in: session.markups[0]).size, .small)
        session.beginEditingText(page: 0, id: id)
        XCTAssertEqual(session.textEntry?.text, "Rework this")
        session.commitText("Cut this")
        XCTAssertEqual(MarkupPaper.text(of: id, in: session.markups[0]), "Cut this")
        XCTAssertEqual(MarkupPaper.style(of: id, in: session.markups[0]).color, .blue, "its colour kept")
    }

    func testColourAndSizeRestyleTheSelectionAndDeleteRemovesIt() async throws {
        let (model, package, _) = try await library()
        let session = try await session(model, package)
        session.settings = MarkupToolSettings(tool: .arrow, color: .red, size: .small)
        session.drawShape(page: 0, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 600, y: 500))
        var page = session.markups[0]
        page.subelements.append(MarkupPaper.stroke(through: [CGPoint(x: 700, y: 700), CGPoint(x: 900, y: 750)],
                                                   tool: MarkupPaper.highlighterTool(size: .medium))!)
        session.change(page: 0, to: page)
        let arrow = try XCTUnwrap(MarkupPaper.element(at: CGPoint(x: 350, y: 300), in: session.markups[0]), "a click on the arrow's path")
        XCTAssertNil(MarkupPaper.element(at: CGPoint(x: 550, y: 150), in: session.markups[0]), "not empty space beside it")
        let marker = try XCTUnwrap(MarkupPaper.element(at: CGPoint(x: 800, y: 725), in: session.markups[0]))
        session.choose(.select)
        session.select(page: 0, ids: [arrow, marker])
        session.choose(.blue)
        session.choose(.large)
        let shape = try XCTUnwrap(session.markups[0].subelements[arrow] as? ShapeMarkup)
        XCTAssertEqual(MarkupColor.matching(shape.strokeColor), .blue)
        XCTAssertEqual(shape.lineWidth, MarkupSize.large.strokeWidth)
        let stroke = try XCTUnwrap(session.markups[0].subelements[marker] as? PKStroke)
        XCTAssertEqual(stroke.ink.inkType, .marker)
        XCTAssertEqual(MarkupColor.cgColor(Theme.markupHighlighter), stroke.ink.color.usingColorSpace(.sRGB)?.cgColor,
                       "a highlight stays highlight yellow")
        session.deleteSelection()
        XCTAssertTrue(MarkupPaper.isEmpty(session.markups[0]))
        XCTAssertNil(session.selection)
    }

    func testUndoAndRedoStepThroughEveryEdit() async throws {
        let (model, package, _) = try await library()
        let session = try await session(model, package)
        XCTAssertFalse(session.canUndo)
        session.settings.tool = .circle
        session.drawShape(page: 0, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 300, y: 300))
        session.placeNumber(page: 0, at: CGPoint(x: 500, y: 500))
        XCTAssertEqual(session.markups[0].subelements.count, 2)
        XCTAssertTrue(session.canUndo)
        session.undo()
        XCTAssertEqual(session.markups[0].subelements.count, 1)
        session.undo()
        XCTAssertTrue(MarkupPaper.isEmpty(session.markups[0]))
        XCTAssertFalse(session.canUndo)
        XCTAssertTrue(session.canRedo)
        session.redo()
        session.redo()
        XCTAssertEqual(session.markups[0].subelements.count, 2)
        // Move and resize (the Mac's Select).
        let id = try XCTUnwrap(MarkupPaper.element(at: CGPoint(x: 200, y: 200), in: session.markups[0]))
        session.select(page: 0, ids: [id])
        session.moveSelection(by: CGVector(dx: 50, dy: 0))
        XCTAssertEqual(session.markups[0].subelements[id]?.frame.minX ?? 0, 150, accuracy: 0.5)
        session.resizeSelection(to: CGRect(x: 150, y: 100, width: 400, height: 200))
        XCTAssertEqual(session.markups[0].subelements[id]?.frame ?? .zero, CGRect(x: 150, y: 100, width: 400, height: 200))
        session.undo()
        XCTAssertEqual(session.markups[0].subelements[id]?.frame.width ?? 0, 200, accuracy: 0.5)
    }

    func testTheBarRemembersItsToolColourAndSize() {
        let defaults = UserDefaults(suiteName: "ec-paper-\(UUID().uuidString)")!
        XCTAssertEqual(MarkupToolSettings.load(defaults), MarkupToolSettings(tool: .pen, color: .red, size: .medium), "red to start")
        MarkupToolSettings(tool: .arrow, color: .green, size: .large).save(defaults)
        XCTAssertEqual(MarkupToolSettings.load(defaults), MarkupToolSettings(tool: .arrow, color: .green, size: .large))
        defaults.set("lasso", forKey: MarkupToolSettings.toolKey)
        XCTAssertEqual(MarkupToolSettings.load(defaults).tool, .pen, "an unknown tool falls back")
    }

    func testTheBarsToolsSizesAndGeometry() {
        XCTAssertEqual(MarkupTool.allCases.map(\.title), ["Select", "Box", "Circle", "Line", "Arrow", "Text", "Number", "Pen", "Highlighter"])
        XCTAssertEqual(MarkupTool.allCases.filter(\.capturesInput), [.box, .circle, .line, .arrow, .text, .number])
        XCTAssertEqual(MarkupColor.allCases.map(\.title), ["Red", "Orange", "Yellow", "Green", "Blue", "Black", "White"])
        XCTAssertEqual(MarkupSize.allCases.map(\.title), ["Small", "Medium", "Large"])
        XCTAssertLessThan(MarkupSize.small.strokeWidth, MarkupSize.medium.strokeWidth)
        XCTAssertLessThan(MarkupSize.medium.textSize, MarkupSize.large.textSize)
        XCTAssertEqual(MarkupColor.matching(MarkupColor.orange.cgColor), .orange)
        let page = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        XCTAssertEqual(MarkupGeometry.dragRect(from: CGPoint(x: 300, y: 400), to: CGPoint(x: 100, y: 200), in: page),
                       CGRect(x: 100, y: 200, width: 200, height: 200), "any drag direction")
        XCTAssertNil(MarkupGeometry.dragRect(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 13, y: 13), in: page))
        XCTAssertEqual(MarkupGeometry.dragRect(from: CGPoint(x: 900, y: 900), to: CGPoint(x: 1200, y: 1100), in: page),
                       CGRect(x: 900, y: 900, width: 100, height: 100), "kept on the page")
        XCTAssertEqual(MarkupGeometry.badgeFrame(at: CGPoint(x: 5, y: 5), diameter: 80, in: page), CGRect(x: 0, y: 0, width: 80, height: 80))
        XCTAssertEqual(MarkupGeometry.badgeNumber(" 12 "), 12)
        XCTAssertNil(MarkupGeometry.badgeNumber("A1"))
        XCTAssertEqual(MarkupGeometry.nextNumber(after: [3, 1, 7]), 8)
    }
}
#endif // SDK27
