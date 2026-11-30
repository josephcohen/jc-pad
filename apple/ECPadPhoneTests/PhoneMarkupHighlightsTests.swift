import PencilKit
import UIKit
import XCTest
@testable import EC_Pad

/// Apple Pencil highlighter strokes always reach Highlights (2026-11-17; Eddie: “i want to make
/// sure that highlights with apple pencil get saved to the highlights area”): Mark Up's ink is
/// saved as it is drawn, so its highlights are recorded when the app leaves mid-Mark Up and read
/// from ink that was saved but never reached Done (the app killed) when the library is next
/// read; the handwriting layer's highlighter (its tool picker offers one) records them too.
/// Temp libraries only; ink goes in through `replaceInk` (no test can use a Pencil).
@MainActor
final class PhoneMarkupHighlightsTests: XCTestCase {
    private func settle(_ seconds: Double = 0.3) async throws { try await Task.sleep(for: .seconds(seconds)) }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "timed out", file: file, line: line)
    }

    /// The app goes to the background mid-Mark Up (the scene going inactive: `flushSave`) after
    /// the ink was saved: its highlights are recorded then, without Done; Done after adds none.
    func testHighlightsAreRecordedWhenTheAppLeavesMidMarkUp() async throws {
        let note = PhoneNotes.long()
        let editor = try await PhoneEditorHarness.withModel(note)
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        model.markUpCurrentNote()
        editor.settle(0.3)
        let overlay = try XCTUnwrap(model.editor.markupOverlay)
        overlay.replaceInk(MarkupInkAnchoring.sampleInk(paragraphs: overlay.paragraphs, layout: try XCTUnwrap(overlay.layout)))
        try await settle(1)   // saved as drawn
        let id = try XCTUnwrap(model.markup.overlay?.package.id)
        XCTAssertNotNil(MarkupStore.load(id: id, in: MarkupStore.root(in: try XCTUnwrap(model.libraryURL))), "the ink is saved")
        XCTAssertFalse(model.highlights.items.contains { $0.packageID == id })

        model.flushSave()   // the app leaving
        await model.highlights.waitForWrites()
        await model.highlights.waitForReload()
        let recorded = model.highlights.items.filter { $0.packageID == id }
        XCTAssertFalse(recorded.isEmpty, "the highlighter stroke is in Highlights without Done")
        XCTAssertTrue(recorded.allSatisfy { note.contains($0.quote) && $0.notePath == "note.md" })
        XCTAssertTrue(model.isMarkingUp, "still marking up")
        let library = try XCTUnwrap(model.libraryURL)
        try await until { MarkupStore.load(id: id, in: MarkupStore.root(in: library))?.highlightsRead == true }

        model.doneMarkUp()
        await model.highlights.waitForWrites()
        await model.highlights.waitForReload()
        XCTAssertEqual(model.highlights.items.filter { $0.packageID == id }.map(\.id), recorded.map(\.id), "Done adds no copy")
    }

    /// Ink saved as it was drawn, then the app is gone (killed or crashed before Done or the
    /// background): the next launch reads its highlights from the saved ink, once.
    func testInkSavedButNeverDoneHasItsHighlightsAfterARelaunch() async throws {
        let note = PhoneNotes.long()
        let editor = try await PhoneEditorHarness.withModel(note)
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        let library = try XCTUnwrap(model.libraryURL)
        model.markUpCurrentNote()
        editor.settle(0.3)
        let overlay = try XCTUnwrap(model.editor.markupOverlay)
        overlay.replaceInk(MarkupInkAnchoring.sampleInk(paragraphs: overlay.paragraphs, layout: try XCTUnwrap(overlay.layout)))
        try await settle(1)
        let id = try XCTUnwrap(model.markup.overlay?.package.id)
        XCTAssertNil(try HighlightStore.load(packageID: id, in: HighlightStore.root(in: library)), "nothing recorded yet")

        // The app is gone; another launch on the library.
        let relaunched = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        addTeardownBlock { @MainActor in relaunched.libraryAI.cancel() }
        await relaunched.openLibrary(library, persist: false)
        try await until { relaunched.highlights.items.contains { $0.packageID == id } }
        let found = relaunched.highlights.items.filter { $0.packageID == id }
        XCTAssertTrue(found.allSatisfy { note.contains($0.quote) && $0.notePath == "note.md" && $0.paragraphLabel != nil })
        try await until { MarkupStore.load(id: id, in: MarkupStore.root(in: library))?.highlightsRead == true }
        let file = try HighlightStore.load(packageID: id, in: HighlightStore.root(in: library))
        relaunched.markup.reload()
        await relaunched.markup.waitForReload()
        try await settle(0.5)
        XCTAssertEqual(try HighlightStore.load(packageID: id, in: HighlightStore.root(in: library)), file, "read once")
        model.endMarkUp()
    }

    /// The handwriting layer's highlighter: its strokes over words are highlights of the note
    /// (recorded when the ink is saved), erased ones go; pen-only ink records nothing.
    func testHandwritingHighlighterStrokesAreHighlights() async throws {
        let note = """
        # Field notes

        The first paragraph says where we walked this morning and what the light was like on the hill.

        Pears ripen slowly in the old orchard behind the barn, and the pickers start in September.
        """
        let editor = try await PhoneEditorHarness.withModel(note)
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        for _ in 0..<300 where model.editor.handwriting == nil { try await settle(0.01) }
        let layer = try XCTUnwrap(model.editor.handwriting)
        let layout = try XCTUnwrap(layer.layout)
        let paragraphs = HandwritingInk.paragraphs(note)
        let ink = MarkupInkAnchoring.sampleInk(paragraphs: paragraphs, layout: layout)
        let pen = PKDrawing(strokes: ink.strokes.filter { $0.ink.inkType != .marker })
        XCTAssertLessThan(pen.strokes.count, ink.strokes.count, "the sample has a highlighter stroke")

        // Pen only: nothing.
        layer.replaceInk(pen)
        model.flushSave()
        await model.highlights.waitForWrites()
        XCTAssertFalse(model.highlights.items.contains { $0.notePath == "note.md" })

        // With the highlighter stroke: a highlight of the note's words.
        layer.replaceInk(ink)
        model.flushSave()
        await model.highlights.waitForWrites()
        await model.highlights.waitForReload()
        let recorded = model.highlights.items.filter { $0.notePath == "note.md" }
        XCTAssertEqual(recorded.count, 1)
        let highlight = try XCTUnwrap(recorded.first)
        XCTAssertTrue(highlight.packageID.hasPrefix(HandwritingStore.highlightsPrefix))
        XCTAssertTrue(note.contains(highlight.quote), "“\(highlight.quote)” is the note's words")
        XCTAssertNotNil(highlight.paragraphLabel)

        // Saved again unchanged: no second write; erased: gone.
        model.handwritingInkChanged()
        model.flushSave()
        await model.highlights.waitForWrites()
        XCTAssertEqual(model.highlights.items.filter { $0.notePath == "note.md" }.map(\.id), [highlight.id])
        layer.replaceInk(pen)
        model.flushSave()
        await model.highlights.waitForWrites()
        await model.highlights.waitForReload()
        XCTAssertFalse(model.highlights.items.contains { $0.notePath == "note.md" }, "the erased stroke's passage went")
    }
}
