import AppKit
import XCTest

/// Hiding one margin comment (`MarginNoteHides`): the store, the controller's visible list and
/// the × on a box.
@MainActor
final class MarginHideTests: XCTestCase {
    typealias Fixture = MarginParagraphsTests

    private var directories: [URL] = []

    override func tearDown() {
        for url in directories { try? FileManager.default.removeItem(at: url) }
        directories = []
        super.tearDown()
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ec-margin-hides-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        directories.append(url)
        return url
    }

    private func comments(_ path: String = Fixture.path) -> [MarginComment] {
        let paragraphs = MarginParagraphs.split(Fixture.note, path: path)
        return [MarginComment(paragraphID: paragraphs[0].id, kind: .pattern, text: "First comment.", quote: nil),
                MarginComment(paragraphID: paragraphs[1].id, kind: .question, text: "Second comment?", quote: nil)]
    }

    func testStoreHidesByKeyAndPersists() throws {
        let url = try temporaryDirectory().appendingPathComponent("margins-hidden.json")
        let hides = MarginNoteHides(url: url)
        let all = comments()
        XCTAssertEqual(hides.visible(all), all)
        try hides.hide(paragraphID: all[0].paragraphID, text: all[0].text)
        XCTAssertTrue(hides.isHidden(all[0]))
        XCTAssertEqual(hides.visible(all), [all[1]])
        XCTAssertEqual(hides.hidden(in: all), [all[0]])
        // Another comment on the same paragraph shows.
        let reworded = MarginComment(paragraphID: all[0].paragraphID, kind: .idea, text: "Something else.", quote: nil)
        XCTAssertFalse(hides.isHidden(reworded))
        let again = MarginNoteHides(url: url)
        XCTAssertTrue(again.isHidden(all[0]), "kept on disk")
        let stored = try JSONDecoder().decode([String].self, from: Data(contentsOf: url))
        XCTAssertEqual(stored, [MarginNoteHides.key(paragraphID: all[0].paragraphID, text: all[0].text)])
        XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).contains("First comment"), "keys only, never text")
        try again.unhide(all)
        XCTAssertEqual(again.visible(all), all)
        XCTAssertEqual(MarginNoteHides(url: url).visible(all), all)
    }

    func testControllerShowsTheVisibleOnesAndRestores() throws {
        let dir = try temporaryDirectory()
        let margins = dir.appendingPathComponent("margins", isDirectory: true)
        let all = comments()
        try MarginNotesState(path: Fixture.path, fingerprint: "f", comments: all, updated: Date())
            .save(MarginNotesState.url(for: Fixture.path, in: margins))
        let controller = MarginNotesController()
        controller.configure(requestProvider: { _ in nil }, persona: { .default }, model: { "m" }, allowed: { false })
        controller.load(directory: margins)
        var changes: [String] = []
        controller.onChange = { changes.append($0) }
        controller.noteOpened(path: Fixture.path, text: Fixture.note)
        XCTAssertEqual(controller.visibleComments(Fixture.path), all)
        try controller.hide(paragraphID: all[1].paragraphID, text: all[1].text, path: Fixture.path)
        XCTAssertEqual(controller.visibleComments(Fixture.path), [all[0]])
        XCTAssertEqual(controller.hiddenComments(Fixture.path), [all[1]])
        XCTAssertEqual(controller.comments[Fixture.path], all, "the saved state keeps every comment")
        XCTAssertEqual(changes.last, Fixture.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: MarginNoteHides.url(besideMargins: margins).path))
        try controller.restoreHidden(path: Fixture.path)
        XCTAssertEqual(controller.visibleComments(Fixture.path), all)
        XCTAssertEqual(changes.count, 3)
    }

    func testTheBoxHasAHideButtonOnHoverThatReportsItsComment() throws {
        let stage = MarginOverlayTests.stage(Fixture.note)
        defer { stage.close() }
        var hidden: [(String, String)] = []
        stage.controller.onHideMarginNote = { hidden.append(($0, $1)) }
        let notes = MarginOverlayTests.notes(Fixture.note, MarginOverlayTests.comments)
        stage.controller.setMarginNotes(notes, visible: true)
        stage.layout()
        let box = try XCTUnwrap(stage.box(notes[1].id))
        XCTAssertTrue(box.hideButton.isHidden, "nothing but the comment at rest")
        let corner = NSPoint(x: box.frame.maxX - 6, y: box.frame.minY + 6)
        XCTAssertTrue(stage.overlay.hitTest(stage.overlay.convert(corner, to: stage.textView)) === box, "a click at rest opens the note")
        box.setHovering(true)
        XCTAssertFalse(box.hideButton.isHidden)
        XCTAssertTrue(stage.overlay.hitTest(stage.overlay.convert(corner, to: stage.textView)) === box.hideButton, "hovering, the corner is the ×")
        // The Mac's 20 pt floor: a 20 × 20 hit frame, centred where the 16 pt one was (the glyph stays).
        XCTAssertEqual(box.hideButton.frame.width, 20)
        XCTAssertEqual(box.hideButton.frame.height, 20)
        let pad = Theme.standard.marginNotePad, face = Theme.standard.marginNoteHideSize
        XCTAssertEqual(box.hideButton.frame.midX, box.bounds.width - pad / 2 - face / 2, accuracy: 0.01)
        XCTAssertEqual(box.hideButton.frame.midY, pad / 2 + face / 2, accuracy: 0.01)
        let edge = NSPoint(x: box.frame.minX + box.hideButton.frame.minX + 1, y: box.frame.minY + box.hideButton.frame.midY)
        XCTAssertTrue(stage.overlay.hitTest(stage.overlay.convert(edge, to: stage.textView)) === box.hideButton, "2 pt outside the old frame is still the ×")
        box.hide()
        XCTAssertEqual(hidden.count, 1)
        XCTAssertEqual(hidden.first?.0, notes[1].id)
        XCTAssertEqual(hidden.first?.1, MarginOverlayTests.comments[1])
        XCTAssertEqual(box.accessibilityCustomActions()?.map(\.name), ["Hide Comment"])
        XCTAssertEqual(box.menu(for: NSEvent())?.items.map(\.title), ["Hide Comment"])
    }
}
