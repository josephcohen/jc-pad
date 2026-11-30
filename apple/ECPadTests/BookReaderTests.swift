import AppKit
import WebKit
import XCTest

/// The reader on a real WKWebView (offscreen window, temp folders only): pages, the reading
/// position kept as text through a reflow (the Duo unfolding), a Pencil-like stroke and a
/// selection becoming highlights anchored to the words, removal and undo, the book's own
/// scripts never running, and reopening at the same place.
@MainActor
final class BookReaderTests: XCTestCase {
    nonisolated static let outer = CGSize(width: 466, height: 600)
    nonisolated static let inner = CGSize(width: 951, height: 600)

    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        windows.forEach { $0.orderOut(nil) }
        windows = []
    }

    private static let style = BookPageStyle(padX: 20, padTop: 12, padBottom: 16, font: "\"Helvetica Neue\", Helvetica, sans-serif",
                                             fontSize: 18, lineHeight: 1.55, foreground: "#0d0d0d", background: "#ffffff",
                                             highlight: "#e3e3e3", selection: "#d9d9d9")

    private func prepare(_ data: Data = EPUBFixture.epub3()) throws -> (book: EPUBBook, folder: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("reader-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("book.epub")
        try data.write(to: file)
        return try BookStore.prepare(file, caches: root.appendingPathComponent("caches"))
    }

    private func open(_ prepared: (book: EPUBBook, folder: URL), state: BookState? = nil,
                      size: CGSize = outer) async throws -> (BookReader, BookPage, NSWindow) {
        let reader = BookReader(book: prepared.book, folder: prepared.folder, path: "Books/book.epub",
                                state: state ?? BookState(bookID: prepared.book.bookID))
        let page = BookPage(folder: prepared.folder, book: prepared.book)
        page.reader = reader
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = page.webView
        window.setFrameOrigin(CGPoint(x: -4000, y: -4000))
        window.orderBack(nil)
        windows.append(window)
        reader.attach(page, style: Self.style)
        try await wait("the first chapter is laid out") { reader.ready }
        return (reader, page, window)
    }

    private func wait(_ what: String, timeout: TimeInterval = 15, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < end else { return XCTFail("timed out: \(what)") }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private func number(_ value: Any?) -> Int { (value as? NSNumber)?.intValue ?? -1 }

    func testPagesAndThePlaceSurviveAReflow() async throws {
        let (reader, page, window) = try await open(try prepare())
        XCTAssertEqual(reader.spine, 0)
        XCTAssertTrue(reader.chapterText.contains("Chapter 1 paragraph 1."))
        let narrowPages = reader.pages
        XCTAssertGreaterThan(narrowPages, 3, "a phone's width takes several pages")

        reader.nextPage()
        try await wait("page 2") { reader.page == 1 && reader.state.position?.offset ?? 0 > 0 }
        reader.nextPage()
        try await wait("page 3") { reader.page == 2 && reader.currentOffset > (reader.state.position?.offset ?? 0) - 1 }
        try await wait("the position is noted") { reader.state.position?.spine == 0 && reader.currentOffset > 0 }
        let offset = reader.currentOffset
        let position = try XCTUnwrap(reader.state.position)
        XCTAssertEqual(position.offset, offset)
        XCTAssertTrue((reader.chapterText as NSString).substring(from: offset).hasPrefix(position.quote), "the words there, not a page")
        XCTAssertGreaterThan(reader.progress, 0)

        // Unfold: wider pages, fewer of them; the same words are on the page shown.
        window.setContentSize(Self.inner)
        page.webView.frame = CGRect(origin: .zero, size: Self.inner)
        reader.pageSizeChanged()
        try await wait("laid out again") { reader.pages < narrowPages }
        try await wait("settled") { reader.ready }
        try await Task.sleep(for: .milliseconds(200))
        let shownPage = number(await page.call("return ecpad.pageOfOffset(o)", ["o": offset]))
        XCTAssertEqual(shownPage, reader.page, "the remembered words are on the page shown")
        XCTAssertLessThanOrEqual(reader.currentOffset, offset)
    }

    func testAStrokeOverWordsHighlightsThemAndTheHighlightReflows() async throws {
        let (reader, page, window) = try await open(try prepare())
        // "violin" in paragraph 2: go to its page, then stroke across it.
        let text = reader.chapterText as NSString
        let paragraph = text.range(of: "Chapter 1 paragraph 2.")
        let word = text.range(of: "violin", range: NSRange(location: paragraph.location, length: text.length - paragraph.location))
        reader.open(BookTextAnchor.make(spine: 0, start: word.location, end: NSMaxRange(word), in: reader.chapterText))
        try await Task.sleep(for: .milliseconds(300))
        let found = await page.call("return ecpad.rects(s, e)", ["s": word.location, "e": NSMaxRange(word)]) as? [[String: Any]]
        let rects = try XCTUnwrap(found)
        let rect = try XCTUnwrap(rects.first)
        let x = (rect["x"] as! NSNumber).doubleValue, y = (rect["y"] as! NSNumber).doubleValue
        let w = (rect["width"] as! NSNumber).doubleValue, h = (rect["height"] as! NSNumber).doubleValue
        XCTAssertGreaterThan(x, 0); XCTAssertLessThan(x, Self.outer.width)
        // A slightly slanted stroke from a little inside the word to its end.
        let points = (0...10).map { CGPoint(x: x + 3 + (w - 6) * Double($0) / 10, y: y + h / 2 + Double($0) * 0.3) }
        let highlight = try await XCTUnwrapAsync(await reader.highlightStroke(points))
        XCTAssertEqual(highlight.anchor.quote, "violin", "the whole word under the stroke")
        XCTAssertEqual(highlight.anchor.spine, 0)
        XCTAssertEqual(highlight.chapter, "Chapter 1")
        XCTAssertEqual(reader.state.highlights.map(\.id), [highlight.id])
        let drawn = number(await page.call("return CSS.highlights.get('ecpad').size", [:]))
        XCTAssertEqual(drawn, 1, "drawn as a CSS highlight")

        // Over blank paper: nothing.
        let blank = await reader.highlightStroke([CGPoint(x: 2, y: Self.outer.height - 4), CGPoint(x: 6, y: Self.outer.height - 4)])

        XCTAssertNil(blank)

        // Unfold: the highlight is the same words at another place.
        let before = (x, y)
        window.setContentSize(Self.inner)
        page.webView.frame = CGRect(origin: .zero, size: Self.inner)
        reader.pageSizeChanged()
        try await Task.sleep(for: .milliseconds(500))
        try await wait("settled") { reader.ready }
        let range = try XCTUnwrap(BookAnchors.resolve(highlight.anchor, in: reader.chapterText))
        XCTAssertEqual(text.substring(with: range), "violin")
        reader.open(highlight.anchor)
        try await Task.sleep(for: .milliseconds(300))
        let laidOut = await page.call("return ecpad.rects(s, e)", ["s": range.location, "e": NSMaxRange(range)]) as? [[String: Any]]
        let after = try XCTUnwrap(laidOut)
        let moved = (after[0]["x"] as! NSNumber).doubleValue != before.0 || (after[0]["y"] as! NSNumber).doubleValue != before.1
        XCTAssertTrue(moved, "reflowed: the words moved on the page")
        let still = number(await page.call("return CSS.highlights.get('ecpad').size", [:]))
        XCTAssertEqual(still, 1, "still drawn after the reflow")
    }

    func testSelectionHighlightJoinsOverlapsRemovesAndUndoes() async throws {
        let (reader, page, _) = try await open(try prepare())
        let text = reader.chapterText as NSString
        let target = text.range(of: "the keeper wrote in the ledger")
        _ = await page.call("return ecpad.select(s, e)", ["s": target.location, "e": NSMaxRange(target)])
        let first = try await XCTUnwrapAsync(await reader.highlightSelection())
        XCTAssertEqual(first.anchor.quote, "the keeper wrote in the ledger")
        let selection = await page.call("return ecpad.selection()", [:]) as? [String: Any]
        XCTAssertNil(selection, "the selection is cleared")

        // An overlapping one joins it.
        let overlap = text.range(of: "ledger what the day")
        _ = await page.call("return ecpad.select(s, e)", ["s": overlap.location, "e": NSMaxRange(overlap)])
        let joined = try await XCTUnwrapAsync(await reader.highlightSelection())
        XCTAssertEqual(joined.anchor.quote, "the keeper wrote in the ledger what the day")
        XCTAssertEqual(reader.state.highlights.count, 1)
        XCTAssertEqual(joined.created, first.created, "keeps its first date")

        reader.removeHighlight(joined.id)
        XCTAssertTrue(reader.state.highlights.isEmpty)
        XCTAssertEqual(Set(reader.state.removed), [first.id, joined.id], "the passage joined into it is removed too")
        reader.undo()
        XCTAssertEqual(reader.state.highlights.map(\.id), [joined.id], "Undo puts it back")
        reader.undo()
        XCTAssertEqual(reader.state.highlights.map(\.anchor.quote), ["the keeper wrote in the ledger"], "and before that, the first")

        // Removed, then the same words marked again: a new highlight (a removed one never returns).
        let only = try XCTUnwrap(reader.state.highlights.first)
        reader.removeHighlight(only.id)
        try await Task.sleep(for: .milliseconds(5))
        _ = await page.call("return ecpad.select(s, e)", ["s": target.location, "e": NSMaxRange(target)])
        let again = try await XCTUnwrapAsync(await reader.highlightSelection())
        XCTAssertNotEqual(again.id, only.id)
        XCTAssertEqual(reader.state.highlights.map(\.id), [again.id])
        XCTAssertTrue(reader.state.removed.contains(only.id))
    }

    func testTheBooksOwnScriptsNeverRun() async throws {
        var files: [EPUBFixture.File] = [EPUBFixture.mimetype, EPUBFixture.container("p.opf")]
        files.append(EPUBFixture.File(path: "p.opf", data: Data("""
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>Scripted</dc:title></metadata>
            <manifest><item id="a" href="a.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="a"/></spine></package>
            """.utf8)))
        files.append(EPUBFixture.File(path: "a.xhtml", data: Data("""
            <html xmlns="http://www.w3.org/1999/xhtml"><head><title>a</title></head>
            <body><p>Text before.</p><script>document.body.setAttribute('data-ran', 'yes');</script>
            <p onclick="x()">Text after.</p><img src="https://example.com/tracker.png" alt=""/></body></html>
            """.utf8)))
        let (reader, page, _) = try await open(try prepare(EPUBFixture.zip(files)))
        XCTAssertTrue(reader.chapterText.contains("Text before."))
        XCTAssertFalse(reader.chapterText.contains("setAttribute"), "script text is not book text")
        let untouched = await page.call("return document.body.getAttribute('data-ran') === null", [:]) as? Bool
        XCTAssertEqual(untouched, true, "the book's script did not run")
    }

    /// A margin note is anchored to the line beside it; unfolded, it is placed beside the same
    /// words, now at another height on another page.
    func testAMarginNoteFollowsItsLineThroughAReflow() async throws {
        let (reader, page, window) = try await open(try prepare())
        reader.nextPage()
        try await wait("page 2") { reader.page == 1 }
        try await Task.sleep(for: .milliseconds(300))
        let line = await reader.line(at: 200)
        let found = try XCTUnwrap(line, "a line at 200 pt")
        XCTAssertEqual(found.anchor.spine, 0)
        XCTAssertLessThanOrEqual(abs(found.top - 200), 40)
        let note = BookMarginNote(id: "n1", anchor: found.anchor, chapter: "Chapter 1", text: "Why the violin?", drawing: nil,
                                  width: 150, height: 20, created: Date(), modified: Date())
        reader.setMarginNotes([note], replacing: [])
        let here = await reader.marginPlacements()
        XCTAssertEqual(try XCTUnwrap(here["n1"]), found.top, accuracy: 1, "beside its line")

        window.setContentSize(Self.inner)
        page.webView.frame = CGRect(origin: .zero, size: Self.inner)
        reader.pageSizeChanged()
        try await Task.sleep(for: .milliseconds(500))
        try await wait("settled") { reader.ready }
        reader.open(note.anchor)
        try await Task.sleep(for: .milliseconds(300))
        let there = await reader.marginPlacements()
        let top = try XCTUnwrap(there["n1"], "placed on the page that now holds its line")
        let range = try XCTUnwrap(BookAnchors.resolve(note.anchor, in: reader.chapterText))
        let place = await page.call("return ecpad.place(o)", ["o": range.location]) as? [String: Any]
        XCTAssertEqual((place?["top"] as? NSNumber)?.doubleValue ?? -1, top, accuracy: 0.5)
        XCTAssertEqual((place?["page"] as? NSNumber)?.intValue, reader.page)
        XCTAssertNotEqual(top, found.top, "the line moved; the note moved with it")
        XCTAssertEqual(reader.chapterMarginNotes.map(\.text), ["Why the violin?"])
    }

    func testReopeningReturnsToTheSamePlace() async throws {
        let prepared = try prepare()
        let (reader, first, _) = try await open(prepared)
        defer { withExtendedLifetime(first) {} }   // the reader holds its page weakly, as the view does
        reader.load(spine: 1, target: .start)
        try await wait("chapter 2") { reader.ready && reader.spine == 1 }
        reader.nextPage()
        try await wait("page 2 of chapter 2") { reader.page == 1 && reader.state.position?.spine == 1 && reader.currentOffset > 0 }
        try await Task.sleep(for: .milliseconds(100))
        let saved = reader.state
        let offset = reader.currentOffset

        let (again, page, _) = try await open(prepared, state: saved)
        XCTAssertEqual(again.spine, 1)
        let shown = number(await page.call("return ecpad.firstVisibleOffset()", [:]))
        XCTAssertEqual(shown, offset, "the same first word")
        XCTAssertEqual(again.page, 1)
    }
}

/// `XCTUnwrap` for an async expression's optional result.
func XCTUnwrapAsync<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) async throws -> T {
    try XCTUnwrap(value, file: file, line: line)
}
