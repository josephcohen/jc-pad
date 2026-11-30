import AppKit
import PaperKit
import PDFKit
import PencilKit
import XCTest

#if SDK27 // the markup bar's PaperKit code is only built with the 27 SDK
/// A PDF shows its saved marks (`MarkedPDF`) with the markup bar's marks too (build 169): a page
/// may hold only shapes, text or Number badges (`page-N.paper`, schema 2) and no strokes; the
/// preview draws them, builds again when a `.paper` file changes or arrives from another device,
/// and shows the file alone while one is still in iCloud. Temp libraries only.
@available(macOS 27, *)
@MainActor
final class MarkedPaperTests: XCTestCase {
    override func setUpWithError() throws {
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 { throw XCTSkip("macOS 27") }
    }

    private var folders: [URL] = []

    override func tearDown() {
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        folders = []
        super.tearDown()
    }

    private func library() throws -> (library: URL, markup: URL, deck: URL) {
        let library = FileManager.default.temporaryDirectory.appendingPathComponent("ec-marked-paper-\(UUID().uuidString)")
        folders.append(library)
        let deck = library.appendingPathComponent(MarkedPDFTests.file)
        try FileManager.default.createDirectory(at: deck.deletingLastPathComponent(), withIntermediateDirectories: true)
        try MarkedPDFTests.deck(pages: 3).write(to: deck)
        return (library, MarkupStore.root(in: library), deck)
    }

    /// A page's PaperKit marks: a black Line shape across where `MarkedPDFTests.inkPixels` looks
    /// (300 px down the 1600 × 900 page), and a Box when `box`; no strokes.
    private static func paper(box: Bool = false) async throws -> Data {
        var page = MarkupPaper.blank(size: CGSize(width: 1600, height: 900))
        XCTAssertNotNil(MarkupPaper.insertShape(.line, from: CGPoint(x: 240, y: 300), to: CGPoint(x: 1360, y: 302),
                                                color: .black, size: .large, into: &page))
        if box {
            XCTAssertNotNil(MarkupPaper.insertShape(.box, from: CGPoint(x: 200, y: 500), to: CGPoint(x: 600, y: 800),
                                                    color: .red, size: .medium, into: &page))
        }
        XCTAssertEqual(page.subelements.strokes.count, 0, "shapes only")
        return try await page.dataRepresentation()
    }

    /// The deck's markup with only `.paper` marks on page 2 (no `.drawing` written), schema 2.
    private static func annotateShapes(_ deck: URL, root: URL, paper: Data) throws -> MarkupPackage {
        var package = try MarkupStore.importPDF(from: deck, title: "Deck", sourceFile: MarkedPDFTests.file, in: root, coordinated: false)
        package.schema = MarkupPackage.shapesSchema
        try MarkupStore.saveAnnotation(paper, name: MarkupExport.paperName(page: 1), package: &package, in: root)
        package.modified = Date()
        try MarkupStore.update(package, in: root, coordinated: false)
        return package
    }

    func testAPageWithOnlyShapesShowsThem() async throws {
        let (_, root, deck) = try library()
        let package = try Self.annotateShapes(deck, root: root, paper: try await Self.paper())
        XCTAssertTrue(package.drawingFiles.isEmpty, "no strokes, no .drawing")
        let marks = try XCTUnwrap(MarkedPDF.marks(forFile: MarkedPDFTests.file, packages: [package], root: root),
                                  "shapes alone are marks")
        let markedData = await marks.data()
        let shown = try XCTUnwrap(markedData.flatMap(PDFDocument.init(data:)))
        let plain = try XCTUnwrap(PDFDocument(data: try Data(contentsOf: deck)))
        let marked = MarkedPDFTests.inkPixels(try XCTUnwrap(shown.page(at: 1)))
        let bare = MarkedPDFTests.inkPixels(try XCTUnwrap(plain.page(at: 1)))
        XCTAssertGreaterThan(marked, bare + 500, "the Line is drawn on its page (\(bare) → \(marked) dark pixels)")
        XCTAssertEqual(MarkedPDFTests.inkPixels(try XCTUnwrap(shown.page(at: 0))), MarkedPDFTests.inkPixels(try XCTUnwrap(plain.page(at: 0))),
                       "a page without marks is as it was")
    }

    func testTheStampChangesWhenAPaperFileChangesOrArrivesAndAPendingOneShowsTheFileAlone() async throws {
        let (_, root, deck) = try library()
        let package = try Self.annotateShapes(deck, root: root, paper: try await Self.paper())
        let folder = MarkupStore.folder(id: package.id, in: root)
        let file = folder.appendingPathComponent(MarkupExport.paperName(page: 1))
        let first = MarkedPDF.stamp(package, in: folder)
        func key(_ stamp: String) throws -> String {
            try XCTUnwrap(MarkedPDF.marks(forFile: MarkedPDFTests.file, packages: [package], root: root, stamps: [package.id: stamp])).key
        }

        // Another device changed the page's shapes (the sidecar unchanged): rebuilt.
        try await Self.paper(box: true).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: file.path)
        let changed = MarkedPDF.stamp(package, in: folder)
        XCTAssertNotEqual(changed, first)
        XCTAssertNotEqual(try key(changed), try key(first))

        // Only iCloud's placeholder is here: the file is shown alone, not half its marks.
        let saved = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        try Data().write(to: MaterializedFile.placeholderURL(for: file))
        let pending = MarkedPDF.stamp(package, in: folder)
        XCTAssertTrue(pending.hasSuffix("icloud"), pending)
        let marks = try XCTUnwrap(MarkedPDF.marks(forFile: MarkedPDFTests.file, packages: [package], root: root))
        let whilePending = await marks.data()
        XCTAssertNil(whilePending, "the file alone until the page arrives")

        // It arrives: a new stamp, a new key, and the marks.
        try FileManager.default.removeItem(at: MaterializedFile.placeholderURL(for: file))
        try saved.write(to: file)
        let arrived = MarkedPDF.stamp(package, in: folder)
        XCTAssertNotEqual(arrived, pending)
        XCTAssertNotEqual(try key(arrived), try key(pending))
        let afterArrival = await marks.data()
        XCTAssertNotNil(afterArrival)
    }

    /// The controller's reload stamps a shapes-only document too (its preview follows its files).
    func testTheMarkupListStampsAShapesOnlyDocument() async throws {
        let (library, root, deck) = try library()
        let package = try Self.annotateShapes(deck, root: root, paper: try await Self.paper())
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/c.json") })
        defer { model.libraryAI.cancel() }
        await model.openLibrary(library, persist: false)
        await model.markup.waitForReload()
        XCTAssertNotNil(model.markup.documentStamps[package.id])
        XCTAssertEqual(model.markup.marks(forFile: MarkedPDFTests.file)?.package.id, package.id)
    }
}
#endif // SDK27
