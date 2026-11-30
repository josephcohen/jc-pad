import PencilKit
import XCTest

/// Create Note from Highlights: the note's Markdown (pure), and on a temp library through the
/// model: the book's note in `Highlights/` with quotes, a typed note and handwriting as a picture
/// beside it; a repeat adds only what is new, at the end, and never rewrites the writer's edits.
@MainActor
final class BookNoteExportTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_762_800_000)
    private func day(_ date: Date) -> String { "11 Nov" }

    private func anchor(_ spine: Int, _ start: Int, _ quote: String) -> BookTextAnchor {
        BookTextAnchor(spine: spine, start: start, end: start + quote.count, quote: quote, prefix: "", suffix: "")
    }

    func testTheNoteIsPlainMarkdownInReadingOrder() {
        var state = BookState(bookID: "b", title: "The Mill at Evening", author: "Ada Lane")
        state.highlights = [BookHighlight(id: "h2", anchor: anchor(1, 50, "the keeper wrote"), chapter: "Chapter 2", created: date),
                            BookHighlight(id: "h1", anchor: anchor(0, 10, "a violin with no strings"), chapter: "Chapter 1", created: date)]
        state.marginNotes = [BookMarginNote(id: "n1", anchor: anchor(0, 12, "violin"), chapter: "Chapter 1", text: "Whose violin?",
                                            drawing: nil, width: 220, height: 0, created: date, modified: date)]
        let items = BookNoteExport.pending(state) { _ in nil }
        XCTAssertEqual(items.map(\.id), ["h1", "n1", "h2"], "reading order; a note after the passage it is beside")
        let entries = items.map { HighlightNoteEntry(key: nil, block: BookNoteExport.block($0, dateStyle: day)) }
        let header = HighlightNotes.newNote(title: state.title, author: state.author)
        let text = header + HighlightNotes.append(to: header, entries: entries, consumed: []).addition
        XCTAssertEqual(text, """
            # Highlights: The Mill at Evening

            *Ada Lane*

            > a violin with no strings
            >
            > — Chapter 1 · 11 Nov

            Whose violin?

            *Margin note · Chapter 1 · 11 Nov*

            > the keeper wrote
            >
            > — Chapter 2 · 11 Nov

            """)
        state.note = BookNoteRecord(path: "the-mill.md", exported: ["h1", "n1"])
        XCTAssertEqual(BookNoteExport.pending(state) { _ in nil }.map(\.id), ["h2"], "only what is new")
        XCTAssertEqual(HighlightNotes.append(to: "edited by me", entries: [], consumed: []).addition, "")
        XCTAssertTrue(HighlightNotes.append(to: "edited by me", entries: entries, consumed: []).addition.hasPrefix("\n\n> a violin"))
    }

    func testCreateThenAddOnlyWhatIsNewThroughTheModel() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("book-note-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Books"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try EPUBFixture.epub3().write(to: root.appendingPathComponent("Books/The Mill.epub"))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        defer { model.libraryAI.cancel() }
        await model.openLibrary(root, persist: false)
        let prepared = try BookStore.prepare(root.appendingPathComponent("Books/The Mill.epub"), caches: root.appendingPathComponent("caches"))
        let reader = BookReader(book: prepared.book, folder: prepared.folder, path: "Books/The Mill.epub",
                                state: BookState(bookID: prepared.book.bookID))
        reader.onSave = { model.books.save($0) }
        let text = "Chapter 1 paragraph 1. The river ran slow past the mill"
        reader.setMarginNotes([BookMarginNote(id: "n1", anchor: .make(spine: 0, start: 0, end: 9, in: text), chapter: "Chapter 1",
                                              text: "Start here", drawing: nil, width: 220, height: 0, created: date, modified: date)],
                              replacing: [])
        let stroke = PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: (0...6).map {
            PKStrokePoint(location: CGPoint(x: 10 + $0 * 10, y: 20), timeOffset: Double($0) * 0.02, size: CGSize(width: 3, height: 3),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }, creationDate: date))
        reader.setMarginNotes([BookMarginNote(id: "ink1", anchor: .make(spine: 0, start: 10, end: 20, in: text), chapter: "Chapter 1",
                                              text: nil, drawing: PKDrawing(strokes: [stroke]).dataRepresentation(), width: 220,
                                              height: 20, created: date, modified: date)], replacing: [])

        let first = try await model.saveBookNote(reader)
        XCTAssertEqual(first.added, 2)
        XCTAssertEqual(first.path, "Highlights/the-mill-at-evening.md", "the book's one note, in the Highlights folder")
        let noteURL = root.appendingPathComponent(first.path)
        var written = try String(contentsOf: noteURL, encoding: .utf8)
        XCTAssertTrue(written.hasPrefix("# Highlights: The Mill at Evening\n\n*Ada Lane*\n"))
        XCTAssertTrue(written.contains("Start here\n\n*Margin note · Chapter 1"))
        let image = try XCTUnwrap(written.range(of: #"!\[Handwritten margin note\]\(([^)]+)\)"#, options: .regularExpression))
        let name = String(written[image]).replacingOccurrences(of: "![Handwritten margin note](", with: "").dropLast()
        let stem = ((first.path as NSString).lastPathComponent as NSString).deletingPathExtension
        XCTAssertTrue(name.hasPrefix("\(stem)-image-"), "the repo's picture name: \(name)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("Highlights/\(name)").path), "the picture beside the note")
        XCTAssertEqual(reader.state.note?.exported.sorted(), ["ink1", "n1"])

        // The writer edits the note; a repeat with nothing new changes nothing.
        try (written + "\nMy own thoughts.\n").write(to: noteURL, atomically: true, encoding: .utf8)
        await model.refresh()
        let again = try await model.saveBookNote(reader)
        XCTAssertEqual(again.path, first.path)
        XCTAssertEqual(again.added, 0)
        XCTAssertTrue(try String(contentsOf: noteURL, encoding: .utf8).hasSuffix("My own thoughts.\n"))

        // A new highlight: appended after the writer's text, which stays as it was.
        let quote = BookTextAnchor.make(spine: 1, start: 0, end: 9, in: "Chapter 2 paragraph 1.")
        reader.merge({ var s = reader.state; s.highlights = [BookHighlight(id: "h9", anchor: quote, chapter: "Chapter 2", created: date)]; return s }())
        let third = try await model.saveBookNote(reader)
        XCTAssertEqual(third.added, 1)
        written = try String(contentsOf: noteURL, encoding: .utf8)
        XCTAssertTrue(written.contains("My own thoughts.\n\n> Chapter 2\n>\n> — Chapter 2"), written)
        XCTAssertEqual(written.components(separatedBy: "Start here").count, 2, "nothing written twice")
    }
}
