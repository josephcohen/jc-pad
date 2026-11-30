import PencilKit
import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// Apple Pencil handwriting on any note (2026-11-13), in the host app on the Simulator: the
/// Pencil-only canvas over the note's own text view (fingers still edit), ink kept through leaving
/// and reopening the note, typing above it, an empty note, Mark Up on top of it, and a file that
/// can't be read left alone. No test can use a real Pencil: ink goes in through `replaceInk`
/// (strokes anchored exactly as a Pencil's would be). Temp libraries only.
@MainActor
final class PhoneHandwritingTests: XCTestCase {
    private func settle(_ seconds: Double = 0.3) async throws { try await Task.sleep(for: .seconds(seconds)) }

    private func handwritingLayer(_ model: AppModel, file: StaticString = #filePath, line: UInt = #line) async throws -> HandwritingLayer {
        for _ in 0..<300 where model.editor.handwriting == nil { try await Task.sleep(for: .milliseconds(10)) }
        return try XCTUnwrap(model.editor.handwriting, "the note's handwriting layer", file: file, line: line)
    }

    private func open(_ path: String, _ model: AppModel, text: String) async throws {
        model.selectedSheet = path
        for _ in 0..<300 where model.openSheet?.path != path || model.editor.text != text { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.editor.text, text)
    }

    private func sidecar(_ model: AppModel, _ path: String) throws -> URL {
        HandwritingStore.url(for: path, in: HandwritingStore.root(in: try XCTUnwrap(model.libraryURL)))
    }

    private func saved(_ model: AppModel) async {
        model.flushSave()
        await model.handwriting.waitForWrites()
    }

    private static let note = """
    # Field notes

    The first paragraph says where we walked this morning and what the light was like on the hill.

    Pears ripen slowly in the old orchard behind the barn, and the pickers start in September.

    A closing paragraph about the cider press and who came to help with the apples this year.
    """

    /// The canvas sits over the note's own text view, Pencil only; a finger still reaches the
    /// text (editing, caret, selection); Scribble is off on the editor; the note stays editable.
    func testThePencilLayerIsOnEveryNoteAndFingersStillEdit() async throws {
        let editor = try await PhoneEditorHarness.withModel(Self.note)
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        let layer = try await handwritingLayer(model)
        editor.settle()
        XCTAssertTrue(layer.editable)
        XCTAssertTrue(layer.canvas.superview === editor.view, "inside the editor's scroll content")
        XCTAssertEqual(layer.canvas.frame, editor.view.bounds, "over the whole viewport, margins included")
        XCTAssertEqual(layer.canvas.drawingPolicy, .pencilOnly)
        XCTAssertTrue(layer.canvas.isUserInteractionEnabled)
        XCTAssertTrue(editor.view.isEditable, "the note stays editable")
        XCTAssertTrue(editor.view.isSelectable)
        let canvasIndex = try XCTUnwrap(editor.view.subviews.firstIndex(of: layer.canvas))
        let marginIndex = try XCTUnwrap(editor.view.subviews.firstIndex(of: (editor.view as? EditorTextView)?.marginOverlay ?? UIView()))
        XCTAssertLessThan(canvasIndex, marginIndex, "under Claude's margin notes")
        // A finger (no Pencil in the event) passes through the canvas to the text.
        let point = CGPoint(x: editor.view.bounds.midX, y: editor.view.bounds.minY + 120)
        XCTAssertNil(layer.canvas.hitTest(editor.view.convert(point, to: layer.canvas), with: nil))
        XCTAssertFalse(editor.view.hitTest(point, with: nil) === layer.canvas)
        // Scribble never turns Pencil strokes on the editor into text.
        let scribble = try XCTUnwrap(editor.view.interactions.compactMap { $0 as? UIScribbleInteraction }.first)
        XCTAssertEqual(scribble.delegate?.scribbleInteraction?(scribble, shouldBeginAt: point), false)
        XCTAssertTrue((editor.view.gestureRecognizers ?? []).contains { $0 is PalmGuardRecognizer }, "a resting palm doesn't scroll")
        // Typing works as before.
        model.editor.beginEditing()
        try await settle()
        XCTAssertTrue(editor.view.isFirstResponder)
        editor.type("Hi ")
        XCTAssertTrue(model.editor.text.contains("Hi "))
        XCTAssertFalse(model.handwriting.toolsShown)
    }

    /// Ink written, the note left and opened again: the ink is back on the same words. Typing
    /// above moves it with its paragraph, and that place is what reopens.
    func testInkSurvivesLeavingAndReopeningAndFollowsTypingAbove() async throws {
        let editor = try await PhoneEditorHarness.withModel(Self.note)
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        let root = try XCTUnwrap(model.libraryURL)
        try Data("# Other\n\nAnother note.".utf8).write(to: root.appendingPathComponent("other.md"))
        await model.refresh()
        var layer = try await handwritingLayer(model)
        let layout = try XCTUnwrap(layer.layout)
        layer.replaceInk(MarkupInkAnchoring.sampleInk(paragraphs: HandwritingInk.paragraphs(model.editor.text), layout: layout))
        editor.settle()
        XCTAssertGreaterThanOrEqual(layer.ink.groups.count, 3, "on the words and in both margins")
        let shown = layer.canvas.drawing.bounds
        XCTAssertFalse(shown.isEmpty)
        await saved(model)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try sidecar(model, "note.md").path), "saved beside the library's notes")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("note.md"), encoding: .utf8), Self.note, "nothing written into the note")
        XCTAssertTrue(model.hasHandwriting("note.md"))

        try await open("other.md", model, text: "# Other\n\nAnother note.")
        XCTAssertNotEqual(model.editor.handwriting?.hasInk, true, "another note shows none of it")
        try await open("note.md", model, text: Self.note)
        layer = try await handwritingLayer(model)
        for _ in 0..<100 where !layer.hasInk { try await Task.sleep(for: .milliseconds(10)) }
        editor.settle()
        XCTAssertEqual(layer.canvas.drawing.bounds.minY, shown.minY, accuracy: 1, "reopened where it was written")
        XCTAssertEqual(layer.canvas.drawing.bounds.minX, shown.minX, accuracy: 1)

        // Typing above: the ink moves down with its paragraph at once.
        editor.placeCaret(13)
        model.editor.beginEditing()
        editor.view.selectedRange = NSRange(location: 13, length: 0)
        editor.type("\nA line typed above the ink, long enough to wrap onto the next line of the column.\n")
        editor.settle()
        let moved = layer.canvas.drawing.bounds
        XCTAssertGreaterThan(moved.minY, shown.minY + 30, "moved down with its words")
        await saved(model)
        try await open("other.md", model, text: "# Other\n\nAnother note.")
        let typed = try String(contentsOf: root.appendingPathComponent("note.md"), encoding: .utf8)
        try await open("note.md", model, text: typed)
        layer = try await handwritingLayer(model)
        for _ in 0..<100 where !layer.hasInk { try await Task.sleep(for: .milliseconds(10)) }
        editor.settle()
        XCTAssertEqual(layer.canvas.drawing.bounds.minY, moved.minY, accuracy: 1, "reopened on its words after the edit")
    }

    /// A new, empty note with only ink: kept, saved, listed as Handwritten, reopened with its ink.
    func testAnEmptyNoteWithOnlyInkIsKept() async throws {
        let editor = try await PhoneEditorHarness.withModel("# ", path: "untitled.md")
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        let root = try XCTUnwrap(model.libraryURL)
        try Data("# Other\n\nAnother note.".utf8).write(to: root.appendingPathComponent("other.md"))
        await model.refresh()
        var layer = try await handwritingLayer(model)
        func point(_ x: CGFloat, _ y: CGFloat) -> PKStrokePoint {
            PKStrokePoint(location: CGPoint(x: x, y: y), timeOffset: 0, size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        let scribble = PKStroke(ink: PKInk(.pen, color: .black),
                                path: PKStrokePath(controlPoints: [point(20, 120), point(90, 170), point(160, 120), point(230, 170)], creationDate: Date()))
        layer.replaceInk(PKDrawing(strokes: [scribble]))
        editor.settle()
        XCTAssertTrue(layer.hasInk, "ink on an empty note is kept")
        let shown = layer.canvas.drawing.bounds
        await saved(model)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("untitled.md"), encoding: .utf8), "# ", "the note itself stays empty")
        XCTAssertTrue(FileManager.default.fileExists(atPath: try sidecar(model, "untitled.md").path))
        await model.refresh()
        await model.handwriting.waitForListing()
        let card = model.noteCards(tag: nil).cards.sections.flatMap(\.items).first { $0.path == "untitled.md" }
        XCTAssertEqual(card?.preview, NoteRowText.handwritten, "listed as Handwritten, not as an empty note")

        try await open("other.md", model, text: "# Other\n\nAnother note.")
        try await open("untitled.md", model, text: "# ")
        layer = try await handwritingLayer(model)
        for _ in 0..<100 where !layer.hasInk { try await Task.sleep(for: .milliseconds(10)) }
        editor.settle()
        XCTAssertEqual(layer.canvas.drawing.bounds.minY, shown.minY, accuracy: 1, "reopened with its ink")
    }

    /// Mark Up on a note with handwriting: the handwriting stays shown, Mark Up has the Pencil,
    /// and afterwards the Pencil writes handwriting again.
    func testMarkUpStillWorksOnANoteWithHandwriting() async throws {
        let editor = try await PhoneEditorHarness.withModel(Self.note)
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        let layer = try await handwritingLayer(model)
        let layout = try XCTUnwrap(layer.layout)
        layer.replaceInk(MarkupInkAnchoring.sampleInk(paragraphs: HandwritingInk.paragraphs(model.editor.text), layout: layout))
        editor.settle()
        let handwritten = layer.canvas.drawing.bounds
        let groups = layer.ink.groups

        model.markUpCurrentNote()
        editor.settle(0.3)
        XCTAssertTrue(model.isMarkingUp)
        let overlay = try XCTUnwrap(model.editor.markupOverlay)
        XCTAssertTrue(layer.canvas.superview === editor.view, "the handwriting stays shown")
        XCTAssertEqual(layer.canvas.drawing.bounds, handwritten)
        XCTAssertFalse(layer.canvas.isUserInteractionEnabled, "Mark Up has the Pencil")
        XCTAssertTrue(editor.view.subviews.last === overlay.canvas, "Mark Up's canvas is on top")
        XCTAssertEqual((editor.view.gestureRecognizers ?? []).filter { $0 is PalmGuardRecognizer }.count, 1, "one palm guard: Mark Up's")
        let markLayout = try XCTUnwrap(overlay.layout)
        overlay.replaceInk(MarkupInkAnchoring.sampleInk(paragraphs: overlay.paragraphs, layout: markLayout))
        editor.settle()
        XCTAssertEqual(model.markup.overlay?.hasInk, true)
        XCTAssertEqual(layer.ink.groups, groups, "the handwriting is not Mark Up's ink")
        model.deleteMarkUp()
        editor.settle(0.3)
        XCTAssertFalse(model.isMarkingUp)
        XCTAssertTrue(layer.canvas.isUserInteractionEnabled, "the Pencil writes handwriting again")
        XCTAssertTrue((editor.view.gestureRecognizers ?? []).contains { $0 is PalmGuardRecognizer })
        XCTAssertEqual(layer.canvas.drawing.bounds, handwritten)
        XCTAssertTrue(editor.view.isEditable)
    }

    /// A handwriting file this build can't read (damaged, or from a newer EC Pad) shows nothing,
    /// takes no Pencil, and is never written over, whatever is typed.
    func testAnUnreadableFileIsLeftAlone() async throws {
        let editor = try await PhoneEditorHarness.withModel(Self.note)
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        let root = try XCTUnwrap(model.libraryURL)
        try Data("# Other\n\nAnother note.".utf8).write(to: root.appendingPathComponent("other.md"))
        await model.refresh()
        let target = try sidecar(model, "note.md")
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let future = Data("{\"schema\":9,\"future\":true}".utf8)
        try future.write(to: target)
        try await open("other.md", model, text: "# Other\n\nAnother note.")
        try await open("note.md", model, text: Self.note)
        try await settle(0.5)
        XCTAssertNil(model.editor.handwriting, "nothing shown, no Pencil")
        model.editor.beginEditing()
        try await settle()
        editor.type("More words. ")
        await saved(model)
        XCTAssertEqual(try Data(contentsOf: target), future, "never written over")
    }

    /// The whole app on the iPhone's screen (its bar, the note, the word count): handwriting drawn
    /// over the note in light and dark, and under Mark Up's canvas while marking up.
    func testSnapshotsOfHandwritingInTheApp() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-handwriting-app-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(Self.note.utf8).write(to: root.appendingPathComponent("note.md"))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let host = UIHostingController(rootView: ContentView().environment(model).environment(\.theme, .standard))
        window.frame = CGRect(origin: .zero, size: CGSize(width: 440, height: 956))
        host.traitOverrides.horizontalSizeClass = .compact
        window.rootViewController = host
        window.makeKeyAndVisible()
        await model.openLibrary(root, persist: false)
        for _ in 0..<300 where model.editor.text != Self.note { try await settle(0.01) }
        model.phoneShowDetail()
        try await settle(1)
        let layer = try await handwritingLayer(model)
        let layout = try XCTUnwrap(layer.layout)
        let paragraphs = HandwritingInk.paragraphs(model.editor.text)
        // A ring, margin marks and a highlighter line on the first paragraph; a scribble below the text.
        var strokes = MarkupInkAnchoring.sampleInk(paragraphs: paragraphs, layout: layout).strokes
        let end = layout.endY
        let points = [CGPoint(x: 10, y: end + 50), CGPoint(x: 70, y: end + 90), CGPoint(x: 130, y: end + 50), CGPoint(x: 190, y: end + 90)]
            .enumerated().map { index, point in
                PKStrokePoint(location: point, timeOffset: Double(index) * 0.05, size: CGSize(width: 3, height: 3), opacity: 1,
                              force: 1, azimuth: 0, altitude: .pi / 2)
            }
        strokes.append(PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date())))
        layer.replaceInk(PKDrawing(strokes: strokes))
        try await settle(1)
        XCTAssertGreaterThanOrEqual(layer.ink.groups.count, 4)
        XCTAssertEqual(layer.canvas.window, window, "on the app's screen")
        try attach(window, name: "phone-handwriting-light")
        host.overrideUserInterfaceStyle = .dark
        try await settle(1)
        try attach(window, name: "phone-handwriting-dark")
        host.overrideUserInterfaceStyle = .light
        try await settle(0.5)

        model.markUpCurrentNote()
        try await settle(0.5)
        let overlay = try XCTUnwrap(model.editor.markupOverlay)
        let last = try XCTUnwrap(overlay.paragraphs.last)
        overlay.replaceInk(MarkupInkAnchoring.sampleInk(paragraphs: [last], layout: try XCTUnwrap(overlay.layout)))
        try await settle(1)
        try attach(window, name: "phone-handwriting-markup")
        model.deleteMarkUp()
        try await settle(0.5)
        await model.handwriting.waitForWrites()
    }

    private func attach(_ window: UIWindow, name: String) throws {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let png = try XCTUnwrap(image.pngData())
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("build/snapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? png.write(to: directory.appendingPathComponent("\(name).png"))
    }
}
