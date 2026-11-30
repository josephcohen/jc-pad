import UIKit
import XCTest
@testable import EC_Pad

/// Mark Up on a project's Claude Code note (2026-11-12) in the host app: the note opens in the
/// editor like a note, the Pencil layer goes over it, its ink is kept on a package naming the
/// note's path, reopens from the inbox, draws Claude's pictures, and its highlighter stroke is a
/// highlight of that note on its project's Highlights page (never also in `Highlights/`, 2026-11-13).
/// Temp libraries only.
@MainActor
final class PhoneClaudeCodeMarkupTests: XCTestCase {
    private static let path = "Projects/Pricing/Claude Code/long-note.md"

    private func wait(_ what: String, timeout: TimeInterval = 20, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < end else { return XCTFail("timed out: \(what)") }
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    func testAClaudeCodeNoteIsMarkedUpLikeANote() async throws {
        UserDefaults.standard.removeObject(forKey: HighlightNotesController.autoSaveKey)
        let path = Self.path
        let note = PhoneNotes.long()
        let editor = try await PhoneEditorHarness.withModel(note, path: path)
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        let library = try XCTUnwrap(model.libraryURL)
        XCTAssertEqual(model.openSheet?.path, path)
        XCTAssertTrue(model.isClaudeCodeNoteOpen)
        XCTAssertTrue(editor.view.isEditable, "editable, not read-only")
        XCTAssertTrue(model.canMarkUpCurrentNote, "the Mark Up button is enabled")

        model.markUpCurrentNote()
        editor.settle(0.3)
        XCTAssertTrue(model.isMarkingUp)
        let overlay = try XCTUnwrap(model.editor.markupOverlay, "Mark Up is on")
        XCTAssertTrue(overlay.canvas.superview === editor.view, "over the note's own text view")
        let layout = try XCTUnwrap(overlay.layout)
        overlay.replaceInk(MarkupInkAnchoring.sampleInk(paragraphs: overlay.paragraphs, layout: layout))
        editor.settle()
        let groups = overlay.groups
        XCTAssertFalse(groups.isEmpty)

        model.doneMarkUp()
        XCTAssertFalse(model.isMarkingUp)
        await model.markup.waitForReload()
        let saved = try XCTUnwrap(model.markup.noteMarkup(for: path), "the note's markup")
        XCTAssertEqual(saved.notePath, path, "the package names the Claude Code note")
        XCTAssertTrue(model.openNoteHasMarkup)
        XCTAssertTrue(model.markup.inboxPackages.isEmpty, "opened from its note, not the inbox")
        XCTAssertEqual(model.markupPDFTitle(saved), "Long note")
        XCTAssertEqual(try String(contentsOf: library.appendingPathComponent(path), encoding: .utf8), note, "marking up writes nothing")

        // Its highlighter stroke: a highlight of this note, on the project's Highlights page only.
        await model.highlights.waitForWrites()
        let highlight = try XCTUnwrap(model.highlights.items.first { $0.packageID == saved.id }, "the highlighter stroke")
        XCTAssertEqual(highlight.notePath, path)
        XCTAssertTrue(model.highlightSourceExists(highlight))
        XCTAssertTrue(model.canOpenHighlight(highlight))
        XCTAssertEqual(model.highlightTitle(highlight), "Long note")
        let page = library.appendingPathComponent(ProjectHighlightsPage.path("Projects/Pricing"))
        try await wait("the project's Highlights page") { FileManager.default.fileExists(atPath: page.path) }
        XCTAssertTrue(try String(contentsOf: page, encoding: .utf8).contains("> [!excerpt]\n> \(highlight.quote)"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.appendingPathComponent("Highlights/long-note.md").path),
                       "a project's item is not also written to the Highlights folder")
        XCTAssertFalse(model.snapshot.sheets.contains { $0.path == path }, "still not a note of the library")

        // Marked up again: the note, in Mark Up, with its ink; Claude's pictures from it.
        model.markUpCurrentNote()
        editor.settle(0.3)
        XCTAssertEqual(model.openSheet?.path, path)
        XCTAssertEqual(model.editor.markupOverlay?.groups, groups, "the ink is back")
        let pictures = try await model.markup.overlayPictures(saved)
        XCTAssertFalse(pictures.isEmpty)
        model.doneMarkUp()
        XCTAssertFalse(model.isMarkingUp)
        XCTAssertTrue(editor.view.isEditable, "editable again")
    }
}
