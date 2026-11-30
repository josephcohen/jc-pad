import AppKit
import PaperKit
import SwiftUI
import XCTest

#if SDK27 // the markup bar's PaperKit code is only built with the 27 SDK
/// “pad markup doesnt work after the first item on a pdf” (2026-11-19, build 170), on the Mac:
/// the real window (`ContentView`) with a project's PDF in the detail (its marked preview under the
/// sheet), Mark Up, the sheet's own page canvas, then marks before and after the pause's save and a
/// library reload, with one tool and another. Every mark is drawn, saved and kept; the sheet keeps
/// its canvas and session through the saves. In-process events to the canvas in an offscreen
/// window (never the desktop); a temp library only.
@available(macOS 27, *)
@MainActor
final class MarkupAfterFirstMarkTests: XCTestCase {
    private var window: NSWindow?
    private var root: URL?

    override func setUpWithError() throws {
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 { throw XCTSkip("macOS 27") }
    }

    override func tearDown() {
        window?.close()
        window = nil
        root.map { try? FileManager.default.removeItem(at: $0) }
        root = nil
        super.tearDown()
    }

    private func library() async throws -> AppModel {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-after-first-\(UUID().uuidString)")
        self.root = root
        let deck = root.appendingPathComponent(MarkedPDFTests.file)
        try FileManager.default.createDirectory(at: deck.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("# Note\n".utf8).write(to: root.appendingPathComponent("note.md"))
        try MarkedPDFTests.deck(pages: 3).write(to: deck)
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        await model.openLibrary(root, persist: false)
        await model.markup.waitForReload()
        return model
    }

    private func savedMarks(_ model: AppModel, _ package: MarkupPackage, page: Int) throws -> Int {
        guard let data = model.markup.savedPapers(model.markup.latest(package))[page] else { return 0 }
        return try PaperMarkup(dataRepresentation: data).subelements.count
    }

    private func canvases() -> [MacMarkupCanvas] {
        NSApp.windows.compactMap { $0.contentView?.superview ?? $0.contentView }
            .flatMap { MacMarkupViewTests.canvases(in: $0) }.filter { $0.window != nil }
    }

    private func mouse(_ type: NSEvent.EventType, _ point: CGPoint, on canvas: MacMarkupCanvas) {
        let event = NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                                       windowNumber: canvas.window?.windowNumber ?? 0, context: nil, eventNumber: 0,
                                       clickCount: 1, pressure: 1)!
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        default: canvas.mouseUp(with: event)
        }
    }

    private func drag(on canvas: MacMarkupCanvas, from a: CGPoint, to b: CGPoint) {
        mouse(.leftMouseDown, a, on: canvas)
        for step in 1...8 {
            let t = CGFloat(step) / 8
            mouse(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), on: canvas)
        }
        mouse(.leftMouseUp, b, on: canvas)
    }

    func testMarksAfterTheFirstAreMadeAndKeptInTheMacsSheet() async throws {
        let model = try await library()
        defer { model.libraryAI.cancel() }
        let controller = NSHostingController(rootView: ContentView().environment(model).environment(\.theme, .standard)
            .environment(\.solidGlass, true).environment(\.lockAutoPrompt, false))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 860),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        self.window = window
        let item = ProjectItem(type: .file, title: "Deck", target: MarkedPDFTests.file, subtitle: "")
        model.openProjectItem(item)
        try await Task.sleep(for: .milliseconds(400))
        model.annotateProjectFile(item)
        for _ in 0..<300 where canvases().isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(400))
        let canvas = try XCTUnwrap(canvases().first, "the sheet's first page")
        let package = try XCTUnwrap(model.markup.selected)
        let session = try XCTUnwrap(model.markup.documentSession as? MarkupPaperSession)

        session.choose(.box)
        drag(on: canvas, from: CGPoint(x: 40, y: 40), to: CGPoint(x: 140, y: 100))
        XCTAssertEqual(session.markups[0].subelements.count, 1, "the first box")
        // The pause's save, the marked preview under the sheet rebuilding, a library reload.
        try await Task.sleep(for: .milliseconds(1_800))
        model.markup.reload()
        await model.markup.waitForReload()
        try await Task.sleep(for: .milliseconds(1_200))
        XCTAssertEqual(try savedMarks(model, package, page: 0), 1)
        XCTAssertTrue(canvases().first === canvas, "the sheet keeps its page")
        XCTAssertTrue(model.markup.documentSession === session, "and its session")
        XCTAssertEqual(model.markup.selected?.id, package.id, "still open")
        XCTAssertEqual(session.settings.tool, .box, "the tool stays chosen")

        drag(on: canvas, from: CGPoint(x: 160, y: 40), to: CGPoint(x: 260, y: 100))
        session.choose(.arrow)
        drag(on: canvas, from: CGPoint(x: 40, y: 150), to: CGPoint(x: 260, y: 200))
        session.choose(.pen)
        drag(on: canvas, from: CGPoint(x: 40, y: 250), to: CGPoint(x: 260, y: 260))
        XCTAssertEqual(session.markups[0].subelements.count, 4, "two boxes, an arrow and a stroke")
        try await Task.sleep(for: .milliseconds(1_800))
        XCTAssertEqual(try savedMarks(model, package, page: 0), 4, "every mark saved on the pause")
        XCTAssertEqual(model.markup.latest(package).schema, MarkupPackage.shapesSchema)
        model.markup.selected = nil
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(try savedMarks(model, package, page: 0), 4, "kept after Done")
    }
}
#endif // SDK27
