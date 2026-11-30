import AppKit
import PDFKit
import PencilKit
import SwiftUI
import XCTest

/// The screen he lands on after Done (2026-11-18): a project's PDF in the detail shows its saved
/// marks, on the page he was on, follows each save without being reopened, keeps the same
/// document through rescans, and shows the file alone again once its markup is discarded. The real
/// `PDFPreview` (as `ProjectItemPreview` and Open Beside host it) in an offscreen window; a temp library only. Snapshot:
/// `apple/build/snapshots/pdf-marks-mac.png`.
@MainActor
final class MarkedPDFPreviewTests: XCTestCase {
    private var window: NSWindow?
    private var root: URL?

    override func tearDown() {
        window?.close()
        window = nil
        root.map { try? FileManager.default.removeItem(at: $0) }
        root = nil
        super.tearDown()
    }

    private func library() async throws -> (URL, AppModel) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-marked-preview-\(UUID().uuidString)")
        self.root = root
        let deck = root.appendingPathComponent(MarkedPDFTests.file)
        try FileManager.default.createDirectory(at: deck.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("# Note\n".utf8).write(to: root.appendingPathComponent("note.md"))
        try MarkedPDFTests.deck(pages: 6).write(to: deck)
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        await model.openLibrary(root, persist: false)
        await model.markup.waitForReload()
        return (root, model)
    }

    private func host(_ model: AppModel) {
        let item = ProjectItem(type: .file, title: "Deck", target: MarkedPDFTests.file, subtitle: "")
        let view = PDFPreview(url: model.libraryFileURL(item.target)!, path: item.target)
            .environment(model).environment(\.theme, .standard)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 820), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = NSHostingView(rootView: view)
        self.window = window
    }

    private func pdfView(_ view: NSView? = nil) -> PDFView? {
        guard let view = view ?? window?.contentView else { return nil }
        if let pdf = view as? PDFView { return pdf }
        return view.subviews.lazy.compactMap { self.pdfView($0) }.first
    }

    /// Waits until the preview shows a document `condition` accepts.
    private func shows(_ what: String, timeout: Double = 10, _ condition: (PDFDocument) -> Bool) async throws -> PDFView {
        for _ in 0..<Int(timeout / 0.02) {
            if let view = pdfView(), let document = view.document, condition(document) { return view }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("never showed \(what)")
        throw CancellationError()
    }

    private func save(_ model: AppModel, _ package: MarkupPackage, pages: [Int], y: CGFloat = 300) throws {
        let ink = MarkedPDFTests.ink(y: y).dataRepresentation()
        try model.markup.savePages(Dictionary(uniqueKeysWithValues: pages.map { ($0, (drawing: ink, png: Data([1]))) }),
                                   for: model.markup.latest(package), select: false)
    }

    func testTheProjectPDFShowsItsMarksOnThePageAndFollowsEachSave() async throws {
        let (root, model) = try await library()
        defer { model.libraryAI.cancel() }
        let deck = root.appendingPathComponent(MarkedPDFTests.file)
        let before = try Data(contentsOf: deck)

        // The file alone first, as before.
        host(model)
        var view = try await shows("the file") { !MarkupExport.isAnnotatedExport($0) }
        let plain = try XCTUnwrap(view.document)
        view.go(to: try XCTUnwrap(plain.page(at: 3)))

        // Drawn on with the pen and saved (the annotator's save): the marks replace the file, on the same page.
        let package = try await model.markup.importPDF(from: deck, title: "Deck", sourceFile: MarkedPDFTests.file)
        try save(model, package, pages: [3])
        view = try await shows("the marks") { MarkupExport.isAnnotatedExport($0) }
        let marked = try XCTUnwrap(view.document)
        XCTAssertEqual(view.currentPage.map(marked.index(for:)), 3, "still on the page he was on")
        XCTAssertGreaterThan(MarkedPDFTests.inkPixels(try XCTUnwrap(marked.page(at: 3))), 1_000, "the ink is on it")
        XCTAssertEqual(MarkedPDFTests.inkPixels(try XCTUnwrap(plain.page(at: 3))), 0)
        try snapshot("pdf-marks-mac")

        // Rescans and markup reloads with nothing new: the same document, never built again.
        try Data("# Another\n".utf8).write(to: root.appendingPathComponent("another.md"))
        let revision = model.libraryContentRevision
        await model.refresh()
        XCTAssertGreaterThan(model.libraryContentRevision, revision)
        model.markup.reload()
        await model.markup.waitForReload()
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(pdfView()?.document === marked, "a rescan rebuilt the marks")

        // Saved again (a pause in drawing, Done): the new ink, without reopening, same page.
        try save(model, package, pages: [3], y: 600)
        view = try await shows("the second save") { $0 !== marked && MarkupExport.isAnnotatedExport($0) }
        let again = try XCTUnwrap(view.document)
        XCTAssertGreaterThan(MarkedPDFTests.inkPixels(try XCTUnwrap(again.page(at: 3)), y: 600), 1_000, "the new ink")
        XCTAssertEqual(view.currentPage.map(again.index(for:)), 3)

        // Discarded: the file alone, at once, still on that page.
        try model.markup.discard(model.markup.latest(package))
        view = try await shows("the file again") { !MarkupExport.isAnnotatedExport($0) }
        XCTAssertEqual(view.currentPage.flatMap { page in view.document?.index(for: page) }, 3)
        XCTAssertEqual(try Data(contentsOf: deck), before, "the file is never written")
    }

    /// While the annotator is open on the marks (its full-screen cover on iPhone and iPad), a save
    /// is built only after `MarkedPDF.coveredDelay`; once it closes the marks are there.
    func testUnderTheAnnotatorTheMarksWaitForAPause() async throws {
        let (root, model) = try await library()
        defer { model.libraryAI.cancel() }
        let deck = root.appendingPathComponent(MarkedPDFTests.file)
        let package = try await model.markup.importPDF(from: deck, title: "Deck", sourceFile: MarkedPDFTests.file)
        model.markup.selected = package
        host(model)
        _ = try await shows("the file") { !MarkupExport.isAnnotatedExport($0) }
        try save(model, package, pages: [0])
        let saved = ContinuousClock.now
        _ = try await shows("the marks") { MarkupExport.isAnnotatedExport($0) }
        XCTAssertGreaterThanOrEqual(ContinuousClock.now - saved, MarkedPDF.coveredDelay, "built during a pause in drawing")
    }

    /// The page the preview is on, as its document draws it at the view's width (PDFKit's tiled
    /// page layers are not drawn by `cacheDisplay`, so the window itself renders blank).
    private func snapshot(_ name: String) throws {
        let view = try XCTUnwrap(pdfView())
        let page = try XCTUnwrap(view.currentPage)
        let size = MarkupExport.displaySize(of: page)
        let width = view.bounds.width * 2, height = (width * size.height / size.width).rounded()
        let image = page.thumbnail(of: NSSize(width: width, height: height), for: .mediaBox)
        let rep = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let url = try EditorSnapshotTests.write(try XCTUnwrap(rep.representation(using: .png, properties: [:])), name: name)
        print("snapshot: \(url.path)")
    }
}
