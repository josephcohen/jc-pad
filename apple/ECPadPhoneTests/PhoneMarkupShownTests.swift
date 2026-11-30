import PencilKit
import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// A note's markup stays on the note after Done (2026-11-17; Eddie, on the iPhone Duo with build
/// 159: “when i press done the markups disappear and only show up when i go back into mark up
/// mode”): drawn read-only over the note where Mark Up drew it, following typing, never doubled
/// when Mark Up opens again, gone with Delete Markup or the last mark erased, on its words through
/// the Duo folding, and shown after a fresh launch without entering Mark Up. Real text views and
/// PencilKit canvases in the host app; temp libraries only.
@MainActor
final class PhoneMarkupShownTests: XCTestCase {
    private func settle(_ seconds: Double = 0.3) async throws { try await Task.sleep(for: .seconds(seconds)) }

    private func overlayCanvas(_ model: AppModel) throws -> MarkupOverlayCanvas {
        try XCTUnwrap(model.editor.markupOverlay, "Mark Up is on")
    }

    /// Canvases over `view` that show ink now (not hidden, not transparent, with strokes).
    private func inkShown(on view: UIView) -> [PKCanvasView] {
        view.subviews.compactMap { $0 as? PKCanvasView }.filter { !$0.isHidden && $0.alpha > 0.01 && !$0.drawing.strokes.isEmpty }
    }

    /// Done: the marks stay on the note, read-only, exactly where Mark Up showed them, in the
    /// same turn; typing above them moves them with their words; Mark Up again shows them once
    /// (the read-only ink steps aside only once Mark Up's canvas shows them: never none, never
    /// two); erasing every mark or Delete Markup takes them away.
    func testMarksStayOnTheNoteAfterDone() async throws {
        let note = PhoneNotes.long()
        let editor = try await PhoneEditorHarness.withModel(note)
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        XCTAssertNil(model.editor.markupInk, "no markup: no layer")
        model.markUpCurrentNote()
        editor.settle(0.3)
        let overlay = try overlayCanvas(model)
        overlay.replaceInk(MarkupInkAnchoring.sampleInk(paragraphs: overlay.paragraphs, layout: try XCTUnwrap(overlay.layout)))
        try await settle(1)   // autosaved
        let content = overlay.canvas.drawing.bounds
        let column = overlay.columnInk.bounds

        model.doneMarkUp()
        // The same turn: the ink is on the note, where it was.
        let layer = try XCTUnwrap(model.editor.markupInk, "the marks stay on the note")
        XCTAssertTrue(layer.isShown)
        XCTAssertEqual(layer.canvas.alpha, 1)
        XCTAssertTrue(layer.canvas.superview === editor.view, "over the note's own text view")
        XCTAssertEqual(layer.columnInk.bounds.minX, column.minX, accuracy: 0.5)
        XCTAssertEqual(layer.columnInk.bounds.minY, column.minY, accuracy: 0.5)
        XCTAssertEqual(layer.columnInk.bounds.width, column.width, accuracy: 0.5)
        XCTAssertEqual(layer.canvas.drawing.bounds.minX, content.minX, accuracy: 0.5, "on screen where Mark Up drew it")
        XCTAssertEqual(layer.canvas.drawing.bounds.minY, content.minY, accuracy: 0.5)
        XCTAssertNil(overlay.canvas.superview, "Mark Up's canvas went")
        editor.settle(0.5)
        XCTAssertEqual(inkShown(on: editor.view).count, 1, "shown once")
        XCTAssertEqual(layer.canvas.frame, editor.view.bounds)
        XCTAssertEqual(layer.canvas.contentOffset, editor.view.contentOffset, "scrolls with the text")
        // Read-only: no touch lands on it; the text is editable and takes the caret.
        XCTAssertFalse(layer.canvas.isUserInteractionEnabled)
        let point = CGPoint(x: editor.view.bounds.midX, y: editor.view.bounds.minY + 120)
        XCTAssertFalse(editor.view.hitTest(point, with: nil) === layer.canvas)
        XCTAssertTrue(editor.view.isEditable)
        XCTAssertFalse(model.editor.handwriting?.canvas === layer.canvas, "not the Pencil handwriting layer")

        // Typing above the marks moves them down with their words.
        model.editor.beginEditing()
        try await settle()
        editor.view.selectedRange = NSRange(location: (note as NSString).range(of: "\n\n").location, length: 0)
        editor.type("\n\nA line typed above the marks.")
        editor.settle(0.2)
        XCTAssertGreaterThan(layer.columnInk.bounds.minY, column.minY + 10, "moved down with the text")
        editor.view.resignFirstResponder()
        editor.settle(0.2)
        let typed = layer.canvas.drawing.bounds

        // Mark Up again: the same ink, once; before Mark Up's canvas shows, the note's still does.
        model.markUpCurrentNote()
        let again = try overlayCanvas(model)
        XCTAssertTrue(layer.isShown || again.canvas.alpha > 0.01, "never no ink")
        XCTAssertFalse(layer.isShown && again.canvas.alpha > 0.01, "never two")
        for _ in 0..<60 where again.canvas.alpha < 1 {
            XCTAssertTrue(layer.isShown, "the note's ink stays until Mark Up's shows")
            try await settle(0.05)
        }
        XCTAssertEqual(again.canvas.alpha, 1)
        XCTAssertFalse(layer.isShown, "the note's ink stepped aside")
        XCTAssertEqual(layer.canvas.alpha, 0)
        XCTAssertEqual(inkShown(on: editor.view).count, 1, "never doubled")
        XCTAssertEqual(again.canvas.drawing.bounds.minY, typed.minY, accuracy: 1, "Mark Up opens it where the note showed it")
        XCTAssertEqual(again.canvas.drawing.bounds.minX, typed.minX, accuracy: 1)

        // The last mark erased: no markup, nothing on the note after Done.
        again.replaceInk(PKDrawing())
        model.doneMarkUp()
        XCTAssertNil(model.editor.markupInk, "erased: gone")
        editor.settle(0.2)
        XCTAssertTrue(inkShown(on: editor.view).isEmpty)

        // Drawn again, then Delete Markup.
        model.markUpCurrentNote()
        editor.settle(0.3)
        let third = try overlayCanvas(model)
        third.replaceInk(MarkupInkAnchoring.sampleInk(paragraphs: third.paragraphs, layout: try XCTUnwrap(third.layout)))
        model.doneMarkUp()
        XCTAssertNotNil(model.editor.markupInk)
        model.markUpCurrentNote()
        editor.settle(0.3)
        model.deleteMarkUp()
        XCTAssertNil(model.editor.markupInk, "deleted: gone")
        editor.settle(0.2)
        XCTAssertTrue(inkShown(on: editor.view).isEmpty)
    }

    /// Another note shows none of it, and the note shows it again when opened; a markup arriving
    /// from another device shows without Mark Up.
    func testEachNoteShowsItsOwnMarkupAndOneFromAnotherDevice() async throws {
        let note = PhoneNotes.long()
        let editor = try await PhoneEditorHarness.withModel(note)
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        let library = try XCTUnwrap(model.libraryURL)
        let other = "# Second note\n\nA different paragraph, written on its own and long enough to mark.\n"
        try Data(other.utf8).write(to: library.appendingPathComponent("second.md"))
        await model.refresh()
        model.markUpCurrentNote()
        editor.settle(0.3)
        let overlay = try overlayCanvas(model)
        overlay.replaceInk(MarkupInkAnchoring.sampleInk(paragraphs: overlay.paragraphs, layout: try XCTUnwrap(overlay.layout)))
        model.doneMarkUp()
        XCTAssertNotNil(model.editor.markupInk)

        model.selectedSheet = "second.md"
        for _ in 0..<200 where model.editor.text != other { try await settle(0.01) }
        editor.settle(0.3)
        XCTAssertNil(model.editor.markupInk, "the second note has none")

        // Another device marks up the second note (written into the library, the list read again).
        let paragraphs = MarkupParagraph.numbered(MarginParagraphs.blocks(other, path: "second.md"))
        let layout = MarkupInkLayout(layout: try XCTUnwrap(model.editor.markdownLayout),
                                     container: try XCTUnwrap(model.editor.markdownLayout?.textContainers.first))
        var package = MarkupPackage.overlay(notePath: "second.md", text: other)
        package.paragraphs = paragraphs
        package.modified = Date()
        package.overlay = MarkupOverlay(width: layout.width, margin: 0, dark: false, tops: MarkupInkAnchoring.tops(paragraphs, layout: layout),
                                        groups: MarkupInkAnchoring.anchor(MarkupInkAnchoring.sampleInk(paragraphs: paragraphs, layout: layout),
                                                                          paragraphs: paragraphs, layout: layout))
        try MarkupStore.saveOverlay(&package, in: MarkupStore.root(in: library))
        model.markup.reload()
        await model.markup.waitForReload()
        try await settle(0.2)
        XCTAssertNotNil(model.editor.markupInk, "shown as it arrives")
        XCTAssertEqual(inkShown(on: editor.view).count, 1)

        model.selectedSheet = "note.md"
        for _ in 0..<200 where model.editor.text != note { try await settle(0.01) }
        editor.settle(0.3)
        let back = try XCTUnwrap(model.editor.markupInk, "its own markup again")
        XCTAssertEqual(back.ink.groups.count, overlay.groups.count)
    }

    /// The iPhone Duo (the real shell; a new text view at each fold): after Done on the outer
    /// display the marks stay on their words when it unfolds and folds back; a fresh launch shows
    /// them on the note without entering Mark Up.
    func testDuoMarkupStaysOnItsWordsThroughFoldsAndARelaunch() async throws {
        let note = PhoneNotes.long()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-markup-shown-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(note.utf8).write(to: root.appendingPathComponent("note.md"))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let lastSheet = UserDefaults.standard.object(forKey: "ecpad.lastSheet")
        defer { UserDefaults.standard.set(lastSheet, forKey: "ecpad.lastSheet") }
        var shells: [UIWindow] = []

        func launch() async throws -> (AppModel, UIWindow, @MainActor (CGSize, UIUserInterfaceSizeClass) -> Void) {
            let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
            addTeardownBlock { @MainActor in model.libraryAI.cancel() }
            let window = UIWindow(windowScene: scene)
            shells.append(window)
            let host = UIHostingController(rootView: ContentView().environment(model).environment(\.theme, .standard))
            let display: @MainActor (CGSize, UIUserInterfaceSizeClass) -> Void = { size, sizeClass in
                window.frame = CGRect(origin: .zero, size: size)
                host.traitOverrides.horizontalSizeClass = sizeClass
                host.traitOverrides.verticalSizeClass = .regular
            }
            display(PhoneFoldEditorTests.outer, .compact)
            window.rootViewController = host
            window.makeKeyAndVisible()
            await model.openLibrary(root, persist: false)
            for _ in 0..<300 where model.editor.text != note { try await settle(0.01) }
            model.phoneShowDetail()
            try await settle(1)
            return (model, window, display)
        }
        defer {
            for shell in shells {
                shell.isHidden = true
                shell.rootViewController = nil
            }
        }
        /// The ring's word and the trailing mark's distance from the column's edge.
        func measure(_ model: AppModel) throws -> (word: Int, edge: CGFloat, ring: CGRect) {
            let layer = try XCTUnwrap(model.editor.markupInk, "the note's markup is shown")
            let layout = try XCTUnwrap(layer.layout)
            let pens = layer.columnInk.strokes.filter { $0.ink.inkType == .pen }.map(\.renderBounds)
            let ring = pens.first ?? .null
            let bracket = pens.first { $0.minX > layout.width } ?? .null
            return (layout.character(nearest: CGPoint(x: ring.midX, y: ring.midY)), bracket.minX - layout.width, ring)
        }

        let (first, window, display) = try await launch()
        first.markUpCurrentNote()
        try await settle(0.5)
        let overlay = try overlayCanvas(first)
        overlay.replaceInk(MarkupInkAnchoring.sampleInk(paragraphs: overlay.paragraphs, layout: try XCTUnwrap(overlay.layout)))
        try await settle(1)
        first.doneMarkUp()
        try await settle(0.5)
        let outer = try measure(first)
        // The whole app on the outer display after Done, light and dark (a bare harness window
        // doesn't show PencilKit ink in `drawHierarchy`; the app's window does).
        try snapshot(window, name: "phone-markup-shown-light")
        window.rootViewController?.overrideUserInterfaceStyle = .dark
        try await settle(0.8)
        try snapshot(window, name: "phone-markup-shown-dark")
        window.rootViewController?.overrideUserInterfaceStyle = .unspecified
        try await settle(0.5)
        let phoneView = try XCTUnwrap(first.editor.textView)
        XCTAssertTrue(first.editor.markupInk?.canvas.superview === phoneView)

        display(PhoneFoldEditorTests.inner, .regular)
        try await settle(1.2)
        let splitView = try XCTUnwrap(first.editor.textView)
        XCTAssertFalse(splitView === phoneView, "the split made its own view")
        XCTAssertTrue(first.editor.markupInk?.canvas.superview === splitView, "the marks moved to it")
        XCTAssertTrue(first.editor.markupInk?.canvas.window === window)
        let inner = try measure(first)
        XCTAssertLessThan(abs(inner.word - outer.word), 4, "round the same word (\(outer.word) → \(inner.word))")
        XCTAssertEqual(inner.edge, outer.edge, accuracy: 0.5, "margin ink keeps its distance from the edge")
        XCTAssertEqual(inkShown(on: splitView).count, 1)

        display(PhoneFoldEditorTests.outer, .compact)
        try await settle(1.2)
        let back = try measure(first)
        XCTAssertTrue(first.editor.markupInk?.canvas.superview === first.editor.textView)
        XCTAssertEqual(back.ring.minX, outer.ring.minX, accuracy: 0.5, "folded back: where it was")
        XCTAssertEqual(back.ring.minY, outer.ring.minY, accuracy: 0.5)

        // A fresh launch: on the note at once, no Mark Up.
        window.isHidden = true
        let (second, _, _) = try await launch()
        for _ in 0..<300 where second.editor.markupInk == nil { try await settle(0.01) }
        XCTAssertFalse(second.isMarkingUp)
        let relaunched = try measure(second)
        XCTAssertEqual(relaunched.ring.minX, outer.ring.minX, accuracy: 0.5, "where it was drawn")
        XCTAssertEqual(relaunched.ring.minY, outer.ring.minY, accuracy: 0.5)
        XCTAssertTrue(second.editor.markupInk?.canvas.superview === second.editor.textView)
    }

    private func snapshot(_ window: UIWindow, name: String) throws {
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
