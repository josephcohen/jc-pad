import AppKit
import CoreText
import PaperKit
import PDFKit
import PencilKit
import SwiftUI
import XCTest

#if SDK27 // the markup bar's PaperKit code is only built with the 27 SDK
/// The Mac's markup mode (2026-11-18): the bar across the top of a document's pages, every tool
/// driven with the mouse on the page's canvas (in-process events to an offscreen window, never the
/// desktop), Undo/Redo, Delete, and the ways in (Mark Up on a file, Open in the inbox). Snapshots
/// to `apple/build/snapshots/`. Temp libraries only.
@available(macOS 27, *)
@MainActor
final class MacMarkupViewTests: XCTestCase {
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

    /// A Letter page with a heading and a few lines, as the annotator draws it (Pencil space).
    static func page() -> MarkupPageImage {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        context.textMatrix = .identity
        func line(_ text: String, size: CGFloat, y: CGFloat, bold: Bool = false) {
            let font = CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, size, nil)
            context.textPosition = CGPoint(x: 72, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font])), context)
        }
        line("Quarterly review", size: 26, y: 700, bold: true)
        line("Revenue grew 18% on the year, led by the new plan.", size: 13, y: 660)
        line("Churn held at 2.1% while onboarding time halved.", size: 13, y: 640)
        line("Next: pricing page, partner program, hiring two engineers.", size: 13, y: 620)
        context.endPDFPage()
        context.closePDF()
        let document = PDFDocument(data: data as Data)!
        return MarkupPageImage(image: MarkupPageImages.image(document.page(at: 0)!)!)
    }

    private func session(defaults: UserDefaults? = nil) -> MarkupPaperSession {
        let session = MarkupPaperSession(package: .document(title: "Quarterly review"), model: nil,
                                         defaults: defaults ?? UserDefaults(suiteName: "ec-mac-markup-\(UUID().uuidString)")!)
        let page = Self.page()
        session.load(pages: [page], markups: [MarkupPaper.blank(size: page.size)])
        return session
    }

    /// A canvas in an offscreen (never ordered-in) window, `width` points wide.
    private func canvas(_ session: MarkupPaperSession, width: CGFloat = 618) -> (MacMarkupCanvas, NSWindow) {
        let size = session.pageSizes[0]
        let canvas = MacMarkupCanvas(session: session, index: 0)
        let frame = NSRect(x: 0, y: 0, width: width, height: width * size.height / size.width)
        canvas.frame = frame
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        return (canvas, window)
    }

    /// A mouse event at `point` (the canvas's flipped points), sent to the canvas itself.
    private func mouse(_ type: NSEvent.EventType, _ point: CGPoint, on canvas: MacMarkupCanvas, clicks: Int = 1, shift: Bool = false) {
        let inWindow = canvas.convert(point, to: nil)
        let event = NSEvent.mouseEvent(with: type, location: inWindow, modifierFlags: shift ? [.shift] : [], timestamp: 0,
                                       windowNumber: canvas.window?.windowNumber ?? 0, context: nil, eventNumber: 0,
                                       clickCount: clicks, pressure: 1)!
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

    private func click(on canvas: MacMarkupCanvas, at point: CGPoint, clicks: Int = 1, shift: Bool = false) {
        mouse(.leftMouseDown, point, on: canvas, clicks: clicks, shift: shift)
        mouse(.leftMouseUp, point, on: canvas, clicks: clicks, shift: shift)
    }

    private func key(_ code: UInt16, on canvas: MacMarkupCanvas) {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                     characters: "\u{8}", charactersIgnoringModifiers: "\u{8}", isARepeat: false, keyCode: code)!
        canvas.keyDown(with: event)
    }

    func testTheMouseDrawsEveryToolOnThePage() throws {
        let session = session()
        let (canvas, window) = canvas(session)
        defer { window.close() }
        let scale = canvas.bounds.width / session.pageSizes[0].width   // 618 / 1236 = 0.5

        session.choose(.box)
        drag(on: canvas, from: CGPoint(x: 50, y: 300), to: CGPoint(x: 250, y: 400))
        let box = try XCTUnwrap(session.markups[0].subelements.first as? ShapeMarkup)
        XCTAssertEqual(box.frame.minX, 50 / scale, accuracy: 0.5, "exactly where it was dragged, in page space")
        XCTAssertEqual(box.frame.width, 200 / scale, accuracy: 0.5)
        XCTAssertEqual(session.settings.tool, .box, "the tool stays chosen")

        session.choose(.arrow)
        drag(on: canvas, from: CGPoint(x: 300, y: 300), to: CGPoint(x: 500, y: 420))
        session.choose(.line)
        drag(on: canvas, from: CGPoint(x: 300, y: 500), to: CGPoint(x: 500, y: 500))
        session.choose(.circle)
        drag(on: canvas, from: CGPoint(x: 60, y: 500), to: CGPoint(x: 200, y: 600))
        session.choose(.number)
        click(on: canvas, at: CGPoint(x: 560, y: 60))
        click(on: canvas, at: CGPoint(x: 560, y: 130))
        XCTAssertEqual(MarkupPaper.numbers(in: session.markups).sorted(), [1, 2])
        session.choose(.pen)
        drag(on: canvas, from: CGPoint(x: 40, y: 700), to: CGPoint(x: 400, y: 720))
        session.choose(.highlighter)
        drag(on: canvas, from: CGPoint(x: 36, y: 92), to: CGPoint(x: 300, y: 92))
        XCTAssertEqual(session.markups[0].subelements.strokes.map(\.ink.inkType), [.pen, .marker])
        session.choose(.text)
        click(on: canvas, at: CGPoint(x: 330, y: 560))
        XCTAssertNotNil(session.textEntry, "Text asks for its words")
        session.commitText("Ship it")
        XCTAssertEqual(session.markups[0].subelements.count, 9)
        // A click with a shape tool draws nothing.
        session.choose(.box)
        click(on: canvas, at: CGPoint(x: 400, y: 650))
        XCTAssertEqual(session.markups[0].subelements.count, 9)
    }

    func testSelectMovesResizesDeletesAndUndoes() throws {
        let session = session()
        let (canvas, window) = canvas(session)
        defer { window.close() }
        session.choose(.box)
        drag(on: canvas, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 200, y: 200))
        session.choose(.select)
        click(on: canvas, at: CGPoint(x: 150, y: 150))
        let id = try XCTUnwrap(session.selection?.ids.first)
        drag(on: canvas, from: CGPoint(x: 150, y: 150), to: CGPoint(x: 250, y: 150))
        XCTAssertEqual(session.markups[0].subelements[id]?.frame.minX ?? 0, 400, accuracy: 0.5, "moved 100 pt = 200 px")
        // The bottom-right handle (view points) stretches it.
        drag(on: canvas, from: CGPoint(x: 300, y: 200), to: CGPoint(x: 350, y: 260))
        XCTAssertEqual(session.markups[0].subelements[id]?.frame ?? .zero, CGRect(x: 400, y: 200, width: 300, height: 320))
        canvas.undo(nil)
        XCTAssertEqual(session.markups[0].subelements[id]?.frame.width ?? 0, 200, accuracy: 0.5, "⌘Z: the resize undone")
        XCTAssertTrue(canvas.validateUserInterfaceItem(NSMenuItem(title: "Redo", action: #selector(MacMarkupCanvas.redo(_:)), keyEquivalent: "")))
        canvas.redo(nil)
        XCTAssertEqual(session.markups[0].subelements[id]?.frame.width ?? 0, 300, accuracy: 0.5)
        click(on: canvas, at: CGPoint(x: 250, y: 200))
        XCTAssertNotNil(session.selection)
        key(51, on: canvas)
        XCTAssertTrue(MarkupPaper.isEmpty(session.markups[0]), "Delete removes the selected mark")
        canvas.undo(nil)
        XCTAssertEqual(session.markups[0].subelements.count, 1)
        click(on: canvas, at: CGPoint(x: 580, y: 760))
        XCTAssertNil(session.selection, "a click on nothing deselects")
    }

    func testDoubleClickingTextEditsIt() throws {
        let session = session()
        let (canvas, window) = canvas(session)
        defer { window.close() }
        session.choose(.text)
        click(on: canvas, at: CGPoint(x: 100, y: 300))
        session.commitText("First words")
        session.choose(.select)
        let id = try XCTUnwrap(MarkupPaper.ids(session.markups[0]).first)
        let frame = try XCTUnwrap(session.markups[0].subelements[id]?.frame)
        click(on: canvas, at: CGPoint(x: frame.midX / 2, y: frame.midY / 2), clicks: 2)
        XCTAssertEqual(session.textEntry?.text, "First words")
        session.commitText("Second words")
        XCTAssertEqual(MarkupPaper.text(of: id, in: session.markups[0]), "Second words")
    }

    func testTheMarkupViewSnapshotsLightAndDark() async throws {
        for dark in [false, true] {
            let session = session()
            let page = session.pageSizes[0]
            var marks = session.markups[0]
            // A box round the heading, an arrow to it, a numbered point, a note, a highlight, a scribble.
            MarkupPaper.insertShape(.box, from: CGPoint(x: 120, y: 120), to: CGPoint(x: 600, y: 240), color: .red, size: .medium, into: &marks)
            MarkupPaper.insertShape(.arrow, from: CGPoint(x: 820, y: 420), to: CGPoint(x: 580, y: 230), color: .red, size: .medium, into: &marks)
            MarkupPaper.insertNumber(1, at: CGPoint(x: 90, y: 300), color: .blue, size: .medium, into: &marks)
            MarkupPaper.insertNumber(2, at: CGPoint(x: 90, y: 470), color: .blue, size: .medium, into: &marks)
            MarkupPaper.insertText("Lead with this", at: CGPoint(x: 700, y: 480), color: .red, size: .large, into: &marks)
            MarkupPaper.insertShape(.circle, from: CGPoint(x: 260, y: 360), to: CGPoint(x: 420, y: 420), color: .green, size: .small, into: &marks)
            marks.subelements.append(MarkupPaper.stroke(through: (0...24).map { CGPoint(x: 150 + CGFloat($0) * 26, y: 330) },
                                                        tool: MarkupPaper.highlighterTool(size: .medium))!)
            marks.subelements.append(MarkupPaper.stroke(through: (0...30).map { CGPoint(x: 150 + CGFloat($0) * 14, y: 600 + sin(CGFloat($0) / 3) * 20) },
                                                        tool: MarkupPaper.penTool(color: .black, size: .small))!)
            session.change(page: 0, to: marks)
            session.choose(.select)
            if let box = MarkupPaper.element(at: CGPoint(x: 340, y: 150), in: session.markups[0]) { session.select(page: 0, ids: [box]) }
            XCTAssertGreaterThan(page.width, 0)

            let view = MacMarkupView(package: session.package, preview: session).environment(AppModel(lock: AppLock(enabled: false),
                connectionURL: { $0.appendingPathComponent("support/c.json") }))
            let host = NSHostingView(rootView: AnyView(view.environment(\.theme, .standard).environment(\.solidGlass, true)))
            host.frame = NSRect(x: 0, y: 0, width: 1040, height: 860)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            for _ in 0..<50 where Self.canvases(in: host).isEmpty {
                try await Task.sleep(for: .milliseconds(20))
                host.layoutSubtreeIfNeeded()
            }
            let canvases = Self.canvases(in: host)
            XCTAssertFalse(canvases.isEmpty, "the page's canvas")
            for canvas in canvases { await canvas.renderNow() }
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            print("snapshot: \(try EditorSnapshotTests.write(png, name: "markup-mac-annotator-\(dark ? "dark" : "light")").path)")
            window.close()
        }
    }

    static func canvases(in view: NSView) -> [MacMarkupCanvas] {
        ((view as? MacMarkupCanvas).map { [$0] } ?? []) + view.subviews.flatMap { canvases(in: $0) }
    }

    func testTheInboxOpensADocumentOnceItsSheetHasGone() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-mac-markup-\(UUID().uuidString)")
        folders.append(root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/c.json") })
        defer { model.libraryAI.cancel() }
        await model.openLibrary(root, persist: false)
        let document = MarkupPackage.document(title: "Deck")
        model.markup.showInbox = true
        model.openMarkup(document)
        XCTAssertFalse(model.markup.showInbox)
        XCTAssertNil(model.markup.selected, "not over the closing inbox")
        model.markup.openAfterInbox()
        XCTAssertEqual(model.markup.selected?.id, document.id)
        model.markup.openAfterInbox()
        XCTAssertEqual(model.markup.selected?.id, document.id, "once")
    }

    func testThePagesFitTheWindowAndPinchZooms() {
        let theme = Theme.standard
        XCTAssertEqual(MacMarkupLayout.pageWidth(available: 1040, zoom: 1, theme: theme), theme.markupMacPageMax)
        XCTAssertEqual(MacMarkupLayout.pageWidth(available: 600, zoom: 1, theme: theme), 600 - theme.space5 * 2)
        XCTAssertEqual(MacMarkupLayout.pageWidth(available: 1040, zoom: 2, theme: theme), theme.markupMacPageMax * 2)
        XCTAssertEqual(MacMarkupLayout.clampZoom(10), 3)
        XCTAssertEqual(MacMarkupLayout.clampZoom(0.1), 0.5)
        XCTAssertEqual(MacMarkupCanvas.resized(CGRect(x: 0, y: 0, width: 100, height: 100), handle: .bottomRight, to: CGPoint(x: 150, y: 120)),
                       CGRect(x: 0, y: 0, width: 150, height: 120))
        XCTAssertEqual(MacMarkupCanvas.resized(CGRect(x: 0, y: 0, width: 100, height: 100), handle: .left, to: CGPoint(x: 150, y: 0)),
                       CGRect(x: 100, y: 0, width: 50, height: 100), "dragged past the other side: flipped, never negative")
    }

    func testMarkUpSitsAtTheTopRightOfAFile() throws {
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/c.json") })
        defer { model.libraryAI.cancel() }
        let file = ProjectItem(type: .file, title: "Deck", target: "Projects/Pivot/Deck.pdf", subtitle: "")
        for dark in [false, true] {
            let corner = HStack { Spacer(); MacMarkUpButton(file: file) }
                .frame(width: 360, height: 60)
                .background(Theme.standard.mainBg.color)
                .environment(model)
            let (png, _) = try MarkupToolBarTests.render(corner, size: NSSize(width: 360, height: 60), dark: dark)
            print("snapshot: \(try EditorSnapshotTests.write(png, name: "markup-mac-mark-up-button-\(dark ? "dark" : "light")").path)")
        }
        XCTAssertTrue(MacMarkUpButton.isAvailable)
    }
}
#endif // SDK27
