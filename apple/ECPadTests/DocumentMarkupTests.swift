import AppKit
import PDFKit
import PencilKit
import XCTest

/// One markup per library PDF (2026-11-17; Eddie: “on my duo i dont see the markups saving on a
/// pdf”): Annotate on a project's PDF imported a new, blank copy each time, so ink saved on it
/// never came back from the project. Now it opens that file's markup with its ink, follows the
/// file through a move, and a document's save stamps when its ink was saved. Temp libraries only.
@MainActor
final class DocumentMarkupTests: XCTestCase {
    private var folders: [URL] = []

    override func tearDown() {
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        folders = []
        super.tearDown()
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "timed out", file: file, line: line)
    }

    private static func pdf() -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 792, height: 612)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    func testAProjectPDFOpensItsOneMarkupWithItsInk() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-doc-markup-\(UUID().uuidString)")
        folders.append(root)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Work"), withIntermediateDirectories: true)
        try Self.pdf().write(to: root.appendingPathComponent("Deck.pdf"))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/c.json") })
        defer { model.libraryAI.cancel() }
        await model.openLibrary(root, persist: false)
        await model.markup.waitForReload()
        let item = ProjectItem(type: .file, title: "Deck", target: "Deck.pdf", subtitle: "")

        model.annotateProjectFile(item)
        try await until { model.markup.selected != nil }
        let first = try XCTUnwrap(model.markup.selected)
        XCTAssertEqual(first.sourceFile, "Deck.pdf")
        let ink = PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: [
            PKStrokePoint(location: CGPoint(x: 100, y: 100), timeOffset: 0, size: CGSize(width: 6, height: 6), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2),
            PKStrokePoint(location: CGPoint(x: 400, y: 120), timeOffset: 0.1, size: CGSize(width: 6, height: 6), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2),
        ], creationDate: Date()))])
        try model.markup.savePages([0: (drawing: ink.dataRepresentation(), png: Data([1]))], for: first)
        XCTAssertNotNil(model.markup.selected?.modified, "a document's save is stamped")
        model.markup.selected = nil
        await model.markup.waitForReload()

        // Annotate again: the same markup, with its ink; no second copy.
        model.annotateProjectFile(item)
        try await until { model.markup.selected != nil }
        let again = try XCTUnwrap(model.markup.selected)
        XCTAssertEqual(again.id, first.id, "the PDF's own markup, not a new copy")
        XCTAssertEqual(model.markup.savedDrawings(again).keys.sorted(), [0], "with its ink")
        await model.markup.waitForReload()
        XCTAssertEqual(model.markup.packages.filter(\.isDocument).count, 1)

        // The file moves: its markup still opens from it.
        let moved = try XCTUnwrap(MarkupStore.remapped(again, from: "Deck.pdf", to: "Work/Deck.pdf", descendants: false))
        XCTAssertEqual(moved.sourceFile, "Work/Deck.pdf")
        XCTAssertNil(MarkupStore.remapped(again, from: "Other.pdf", to: "Work/Other.pdf", descendants: false))
        model.markup.remap(from: "Deck.pdf", to: "Work/Deck.pdf", descendants: false)
        await model.markup.waitForReload()
        XCTAssertEqual(model.markup.documentMarkup(forFile: "Work/Deck.pdf")?.id, first.id)
        XCTAssertNil(model.markup.documentMarkup(forFile: "Deck.pdf"))
    }
}
