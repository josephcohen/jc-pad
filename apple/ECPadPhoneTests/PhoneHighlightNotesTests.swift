import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// Highlights saved as Markdown (2026-11-12) in the host app on the Simulator: a highlighter
/// stroke in Mark Up on a note, and a Pencil-like stroke over a word in a book, each end up in
/// their source's note in the library's `Highlights/` folder on disk, in the shared quote look,
/// with the synced record naming them. Temp libraries only.
@MainActor
final class PhoneHighlightNotesTests: XCTestCase {
    private func wait(_ what: String, timeout: TimeInterval = 20, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < end else { return XCTFail("timed out: \(what)") }
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    private func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    func testAHighlightInMarkUpOnANoteIsSavedInTheHighlightsFolder() async throws {
        UserDefaults.standard.removeObject(forKey: HighlightNotesController.autoSaveKey)
        let note = PhoneNotes.long()
        let editor = try await PhoneEditorHarness.withModel(note)
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        let library = try XCTUnwrap(model.libraryURL)
        model.markUpCurrentNote()
        editor.settle(0.3)
        let overlay = try XCTUnwrap(model.editor.markupOverlay, "Mark Up is on")
        let layout = try XCTUnwrap(overlay.layout)
        overlay.replaceInk(MarkupInkAnchoring.sampleInk(paragraphs: overlay.paragraphs, layout: layout))
        editor.settle()
        model.doneMarkUp()   // the marks are the note's: their highlights are read
        await model.markup.waitForReload()
        await model.highlights.waitForWrites()
        let highlight = try XCTUnwrap(model.highlights.items.first { $0.notePath == "note.md" }, "the highlighter stroke")
        let label = try XCTUnwrap(highlight.paragraphLabel)

        let url = library.appendingPathComponent("Highlights/long-note.md")
        try await wait("the note in Highlights/") { read(url) != nil }
        let text = try XCTUnwrap(read(url))
        XCTAssertTrue(text.hasPrefix("# Highlights: Long note\n\n> \(highlight.quote)\n>\n> — \(label) · "), text)
        XCTAssertTrue(text.hasSuffix(" · \(BookNoteExport.defaultDate(highlight.created))\n"))
        XCTAssertEqual(try String(contentsOf: library.appendingPathComponent("note.md"), encoding: .utf8), note, "the source is unchanged")
        let record = try HighlightNoteStore.load(in: library)
        XCTAssertEqual(record.sources["note:note.md"]?.note, "Highlights/long-note.md")
        XCTAssertEqual(record.written[HighlightNotes.key(highlight)]?.note, "Highlights/long-note.md")
        XCTAssertTrue(model.isExcludedFromAI("Highlights/long-note.md"))
    }

    private func page(in view: UIView) -> BookPageContainer? {
        (view as? BookPageContainer) ?? view.subviews.lazy.compactMap { self.page(in: $0) }.first
    }

    func testAHighlightInABookIsSavedInTheBooksNoteInTheHighlightsFolder() async throws {
        UserDefaults.standard.removeObject(forKey: HighlightNotesController.autoSaveKey)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-book-highlights-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Books"), withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try Data("# A note\n\nWritten first.\n".utf8).write(to: root.appendingPathComponent("note.md"))
        let path = "Books/The Mill at Evening.epub"
        try EPUBFixture.epub3().write(to: root.appendingPathComponent(path))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        await model.openLibrary(root, persist: false)
        try await wait("the scan lists the book") { model.snapshot.folderBooks.map(\.path) == [path] }

        model.openBook(path)
        try await wait("the reader") { model.books.reader != nil }
        let reader = try XCTUnwrap(model.books.reader)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: PhoneBookReaderTests.outer)
        window.rootViewController = UIHostingController(rootView: BookReaderView(reader: reader).environment(model).environment(\.theme, .standard))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await wait("laid out") { reader.ready }
        try await Task.sleep(for: .milliseconds(400))

        let container = try XCTUnwrap(page(in: window))
        let text = reader.chapterText as NSString
        let first = reader.currentOffset
        let word = text.range(of: "ledger", range: NSRange(location: first, length: text.length - first))
        XCTAssertNotEqual(word.location, NSNotFound)
        let found = await container.page.call("return ecpad.rects(s, e)", ["s": word.location, "e": NSMaxRange(word)]) as? [[String: Any]]
        let rect = try XCTUnwrap(found?.first)
        let x = (rect["x"] as! NSNumber).doubleValue, y = (rect["y"] as! NSNumber).doubleValue
        let w = (rect["width"] as! NSNumber).doubleValue, h = (rect["height"] as! NSNumber).doubleValue
        let stroke = (0...8).map { CGPoint(x: x + 2 + (w - 4) * Double($0) / 8, y: y + h / 2) }
        let marked = await reader.highlightStroke(stroke)
        let highlight = try XCTUnwrap(marked)
        model.closeBook()
        await model.books.waitForWrites()

        let url = root.appendingPathComponent("Highlights/the-mill-at-evening.md")
        try await wait("the book's note in Highlights/") { read(url)?.contains("> ledger") == true }
        let expected = "# Highlights: The Mill at Evening\n\n*Ada Lane*\n\n"
            + BookNoteExport.block(.quote(id: highlight.id, text: "ledger", chapter: highlight.chapter, date: highlight.created))
        XCTAssertEqual(read(url), expected)
        XCTAssertEqual(highlight.chapter, "Chapter 1")
        try await wait("the book remembers its note") { model.books.state(reader.book.bookID)?.note?.path == "Highlights/the-mill-at-evening.md" }
        XCTAssertEqual(model.books.state(reader.book.bookID)?.note?.exported, [highlight.id])
        let record = try HighlightNoteStore.load(in: root)
        XCTAssertEqual(record.sources["book:\(reader.book.bookID)"]?.note, "Highlights/the-mill-at-evening.md")
    }
}
