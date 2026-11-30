import XCTest

/// Book anchors (text, never pages), book state on disk, the Highlights page's mirror, and what
/// older builds decode. Pure; temp folders only.
final class BookAnchorTests: XCTestCase {
    private let text = "The river ran slow past the mill. The keeper wrote in the ledger. The river ran slow past the gate."

    func testAnAnchorResolvesWhereItWas() {
        let start = (text as NSString).range(of: "keeper wrote").location
        let anchor = BookTextAnchor.make(spine: 2, start: start, end: start + 12, in: text)
        XCTAssertEqual(anchor.quote, "keeper wrote")
        XCTAssertEqual(anchor.prefix, (text as NSString).substring(with: NSRange(location: start - 32, length: 32)))
        XCTAssertTrue(anchor.suffix.hasPrefix(" in the ledger."))
        XCTAssertEqual(BookAnchors.resolve(anchor, in: text), NSRange(location: start, length: 12))
    }

    func testMovedTextIsFoundByItsContext() {
        // The second "The river ran slow past the" (before "gate"), then the text gains a preface.
        let second = (text as NSString).range(of: "The river ran slow past the", options: .backwards).location
        let anchor = BookTextAnchor.make(spine: 0, start: second, end: second + 27, in: text)
        let edited = "A preface. " + text
        let found = BookAnchors.resolve(anchor, in: edited)
        XCTAssertEqual(found?.location, second + 11, "the occurrence whose context matches, not the first")
        let first = BookTextAnchor.make(spine: 0, start: 0, end: 27, in: text)
        XCTAssertEqual(BookAnchors.resolve(first, in: edited)?.location, 11)
    }

    func testRewrappedWordsStillResolveAndGoneTextDoesNot() {
        let anchor = BookTextAnchor(spine: 0, start: 40, end: 60, quote: "wrote in the ledger", prefix: "", suffix: "")
        XCTAssertNotNil(BookAnchors.resolve(anchor, in: "The keeper wrote in\nthe   ledger today."))
        XCTAssertNil(BookAnchors.resolve(anchor, in: "Nothing of the sort."))
    }

    func testTrimmingSelectionsAndStrokes() {
        XCTAssertTrue(BookReader.trimmed(0, 6, in: "  ab  ") == (2, 4))
        XCTAssertTrue(BookReader.trimmed(3, 3, in: "abc def") == (3, 3))
        XCTAssertTrue(BookReader.trimmed(-5, 99, in: "abc") == (0, 3))
    }

    // MARK: State on disk

    func testStateRoundTripsAndToleratesMissingKeys() throws {
        let root = try temporaryFolder()
        var state = BookState(bookID: "abc123", title: "The Mill", author: "Ada Lane", path: "Books/The Mill.epub")
        state.position = BookPosition(spine: 1, offset: 420, quote: "The keeper wrote")
        state.progress = 0.4
        let anchor = BookTextAnchor.make(spine: 1, start: 4, end: 9, in: text)
        state.highlights = [BookHighlight(id: "h1", anchor: anchor, chapter: "Chapter 2", created: Date(timeIntervalSince1970: 1_000))]
        state.marginNotes = [BookMarginNote(id: "m1", anchor: anchor, chapter: nil, text: "Remember this", drawing: Data([1, 2, 3]),
                                            width: 220, height: 40, created: Date(timeIntervalSince1970: 1_000),
                                            modified: Date(timeIntervalSince1970: 2_000))]
        try BookStore.write(state, in: root)
        XCTAssertEqual(try BookStore.load(bookID: "abc123", in: root), state)
        XCTAssertEqual(BookStore.all(in: root), [state])

        // A file from a later build with fewer (or more) keys still reads.
        let sparse = Data(#"{"bookID":"zz","schema":1,"future":true}"#.utf8)
        let decoded = try XCTUnwrap(BookStore.decode(sparse))
        XCTAssertEqual(decoded.bookID, "zz")
        XCTAssertTrue(decoded.highlights.isEmpty)
        XCTAssertNil(BookStore.decode(Data(#"{"bookID":"zz","schema":2}"#.utf8)), "another schema is left alone")
    }

    /// The Highlights page reads a book's passages from `.ecpad/highlights/book-<id>.json`; a
    /// build from before books (no book fields in `Highlight`) decodes the same file.
    func testTheMirrorIsReadableByTheHighlightsPageAndOlderBuilds() throws {
        let root = try temporaryFolder()
        var state = BookState(bookID: "abc123", title: "The Mill", author: "Ada Lane", path: "Books/The Mill.epub")
        let anchor = BookTextAnchor.make(spine: 1, start: 4, end: 9, in: text)
        state.highlights = [BookHighlight(id: "h1", anchor: anchor, chapter: "Chapter 2", created: Date(timeIntervalSince1970: 1_000))]
        let removed = try BookStore.mirror(state, highlightsRoot: root).removed
        XCTAssertEqual(removed, [])
        let file = try XCTUnwrap(HighlightStore.load(packageID: "book-abc123", in: root))
        XCTAssertEqual(file.highlights.count, 1)
        let mirrored = file.highlights[0]
        XCTAssertTrue(mirrored.isBook)
        XCTAssertEqual(mirrored.documentTitle, "The Mill")
        XCTAssertEqual(mirrored.chapter, "Chapter 2")
        XCTAssertEqual(mirrored.anchor, anchor)
        XCTAssertEqual(mirrored.quote, anchor.quote)
        XCTAssertEqual(HighlightSource.footer(mirrored), "\(mirrored.created.formatted(date: .abbreviated, time: .omitted)) · Chapter 2")

        // Build ≤ 130's `Highlight` (the same keys minus the book ones) decodes it.
        struct OldHighlight: Codable { var id, packageID: String; var notePath, documentTitle: String?; var page: Int
            var paragraphLabel, paragraphID: String?; var quote: String; var created: Date }
        struct OldFile: Codable { var schema: Int; var packageID: String; var highlights: [OldHighlight]; var removed: [String] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let old = try decoder.decode(OldFile.self, from: Data(contentsOf: HighlightStore.url(packageID: "book-abc123", in: root)))
        XCTAssertEqual(old.highlights.first?.quote, anchor.quote)
        XCTAssertNil(old.highlights.first?.notePath, "an older build lists it as a document")

        // Removed on the page (any build): the next save reports it, so the book forgets it.
        try HighlightStore.remove(id: "h1", packageID: "book-abc123", in: root)
        XCTAssertEqual(try BookStore.mirror(state, highlightsRoot: root).removed, ["h1"])
        XCTAssertTrue(try XCTUnwrap(HighlightStore.load(packageID: "book-abc123", in: root)).highlights.isEmpty,
                      "a removed passage never comes back")
    }

    func testImportNamesAndBookFiles() {
        XCTAssertEqual(BookStore.importName(title: "Letters: A/B \"Novel\"", fallback: "x"), "Letters A B Novel.epub")
        XCTAssertEqual(BookStore.importName(title: "  ", fallback: "file"), "file.epub")
        XCTAssertTrue(BookStore.isBookFile("Books/The Mill.EPUB"))
        XCTAssertFalse(BookStore.isBookFile("notes.md"))
    }

    func testCardLine() {
        XCTAssertEqual(FolderBookCard.meta(progress: nil, opening: false, available: true), "Not started")
        XCTAssertEqual(FolderBookCard.meta(progress: 0.341, opening: false, available: true), "34% read")
        XCTAssertEqual(FolderBookCard.meta(progress: 0.001, opening: false, available: true), "1% read")
        XCTAssertEqual(FolderBookCard.meta(progress: 1, opening: false, available: true), "Finished")
        XCTAssertEqual(FolderBookCard.meta(progress: 0.5, opening: true, available: true), "Opening…")
        XCTAssertEqual(FolderBookCard.meta(progress: 0.5, opening: false, available: false), "Downloading from iCloud…")
        XCTAssertEqual(BookTapZone.of(x: 10, width: 400), .previous)
        XCTAssertEqual(BookTapZone.of(x: 390, width: 400), .next)
        XCTAssertEqual(BookTapZone.of(x: 200, width: 400), .middle)
        let origin = CGPoint(x: 200, y: 300)
        XCTAssertEqual(BookTurnGesture.classify(from: origin, to: CGPoint(x: 203, y: 302), duration: 0.1), .tap(CGPoint(x: 203, y: 302)))
        XCTAssertEqual(BookTurnGesture.classify(from: origin, to: CGPoint(x: 120, y: 310), duration: 0.2), .swipe(forward: true))
        XCTAssertEqual(BookTurnGesture.classify(from: origin, to: CGPoint(x: 280, y: 290), duration: 0.2), .swipe(forward: false))
        XCTAssertNil(BookTurnGesture.classify(from: origin, to: origin, duration: 0.6), "a long press selects, never turns")
        XCTAssertNil(BookTurnGesture.classify(from: origin, to: CGPoint(x: 250, y: 400), duration: 0.2), "mostly down: not a turn")
    }

    func testTheSchemeServesOnlyTheBook() {
        let url = BookSchemeHandler.url("OEBPS/text/chapter 1.xhtml")
        XCTAssertEqual(url?.absoluteString, "ecpad-book://book/OEBPS/text/chapter%201.xhtml")
        XCTAssertEqual(url.flatMap(BookSchemeHandler.path), "OEBPS/text/chapter 1.xhtml")
        XCTAssertNil(BookSchemeHandler.path(of: URL(string: "ecpad-book://book/../../etc/passwd")!))
        XCTAssertNil(BookSchemeHandler.path(of: URL(string: "https://book/OEBPS/a.xhtml")!))
        XCTAssertEqual(BookSchemeHandler.mimeType("a/b.xhtml"), "application/xhtml+xml")
        XCTAssertEqual(BookSchemeHandler.mimeType("a/b.css"), "text/css")
        XCTAssertTrue(BookSchemeHandler.policy.contains("default-src 'none'"), "no script, no network")
        XCTAssertFalse(BookSchemeHandler.policy.contains("script-src"))
    }

    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("books-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}
