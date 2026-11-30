import AppKit
import PDFKit
import SwiftUI
import XCTest

/// An open PDF keeps its document and page through a library rescan (it is read again only when
/// its file's date or size changes), and one that could not be read yet is retried by the next
/// rescan even when its bytes arrive without a new date (an iCloud download).
@MainActor
final class PDFPreviewReloadTests: XCTestCase {
    private var window: NSWindow?

    override func tearDown() {
        window?.close()
        window = nil
        super.tearDown()
    }

    private func threePagePDF() -> Data {
        let document = PDFDocument()
        for number in 1...3 {
            let image = NSImage(size: NSSize(width: 300, height: 400), flipped: false) { rect in
                NSColor.white.setFill(); rect.fill()
                ("Page \(number)" as NSString).draw(at: NSPoint(x: 40, y: 200), withAttributes: [.font: NSFont.systemFont(ofSize: 40)])
                return true
            }
            document.insert(try! XCTUnwrap(PDFPage(image: image)), at: document.pageCount)
        }
        return document.dataRepresentation()!
    }

    private func library() async throws -> (URL, AppModel) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-pdf-preview-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("# Note\n".utf8).write(to: root.appendingPathComponent("note.md"))
        try threePagePDF().write(to: root.appendingPathComponent("Reading.pdf"))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        await model.openLibrary(root, persist: false)
        return (root, model)
    }

    private func host(_ url: URL, _ model: AppModel) {
        let view = PDFPreview(url: url).environment(model).environment(\.theme, .standard)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 800), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        self.window = window
    }

    private func pdfView(_ view: NSView?) -> PDFView? {
        guard let view else { return nil }
        if let pdf = view as? PDFView { return pdf }
        return view.subviews.lazy.compactMap(pdfView).first
    }

    private func shown() async throws -> PDFView {
        for _ in 0..<200 {
            if let view = pdfView(window?.contentView), view.document != nil { return view }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("the PDF never showed")
        throw CancellationError()
    }

    /// A change elsewhere in the library, so the rescan publishes (and bumps the preview revision).
    private func rescanWithAChange(_ root: URL, _ model: AppModel) async throws {
        let revision = model.libraryContentRevision
        try Data("# Another \(UUID().uuidString)\n".utf8).write(to: root.appendingPathComponent("another-\(UUID().uuidString).md"))
        await model.refresh()
        XCTAssertGreaterThan(model.libraryContentRevision, revision)
        try await Task.sleep(for: .milliseconds(400))
    }

    func testOpenPDFKeepsItsDocumentAndPageThroughARescan() async throws {
        let (root, model) = try await library()
        defer { try? FileManager.default.removeItem(at: root) }
        host(root.appendingPathComponent("Reading.pdf"), model)
        let view = try await shown()
        let document = try XCTUnwrap(view.document)
        XCTAssertEqual(document.pageCount, 3)
        view.go(to: try XCTUnwrap(document.page(at: 2)))
        XCTAssertEqual(view.currentPage.map(document.index(for:)), 2)

        try await rescanWithAChange(root, model)

        XCTAssertTrue(pdfView(window?.contentView)?.document === document, "the rescan replaced the open PDF")
        XCTAssertEqual(view.currentPage.map(document.index(for:)), 2, "the rescan sent the PDF back to its first page")

        // The PDF itself changes: it is read again.
        let changed = threePagePDF() + Data("\n%%".utf8)
        try changed.write(to: root.appendingPathComponent("Reading.pdf"), options: .atomic)
        try await rescanWithAChange(root, model)
        XCTAssertFalse(pdfView(window?.contentView)?.document === document, "a changed PDF was not read again")
    }

    func testAPDFThatCouldNotBeReadIsRetriedByTheNextRescan() async throws {
        let (root, model) = try await library()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("Reading.pdf").path
        // Unreadable for now; its date and size will not change when it becomes readable.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
        host(URL(fileURLWithPath: path), model)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(pdfView(window?.contentView)?.document)

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
        try await rescanWithAChange(root, model)
        let view = try await shown()
        XCTAssertEqual(view.document?.pageCount, 3)
    }
}
