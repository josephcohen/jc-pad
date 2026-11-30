import AppKit
import PDFKit
import PencilKit
import XCTest

/// Highlights (2026-11-10): highlighter strokes on a Markup copy or an imported PDF become quotes
/// kept in `.ecpad/highlights/`. Geometry against PDFKit, extraction end to end on a rendered note
/// copy, the pure grouping rules, the store, and the sidebar row. Temp folders only.
@MainActor
final class HighlightsTests: XCTestCase {
    private var root: URL!
    private let created = Date(timeIntervalSince1970: 1_800_000_000)
    private let note = """
    # Reading notes

    The garden needs water before noon.

    Seedlings planted in September grow slowly through the first cold weeks, and the beds by the fence stay damp until spring returns.

    The lease ends in March.
    """

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-highlights-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func package(id: String = "hl-note-1") -> MarkupPackage {
        MarkupPackage.make(id: id, notePath: "Garden/reading.md", text: note, created: created)
    }

    // MARK: Geometry

    /// Pencil page space → PDF page space for every rotation, against PDFKit's own page transform.
    func testDisplayToPDFMatchesPDFKitForEveryRotation() throws {
        let document = try XCTUnwrap(PDFDocument(data: MarkupTests.pdfData(pages: 1, size: CGSize(width: 612, height: 792))))
        let page = try XCTUnwrap(document.page(at: 0))
        page.setBounds(CGRect(x: 20, y: 30, width: 500, height: 700), for: .mediaBox)
        let samples = [CGPoint(x: 21, y: 31), CGPoint(x: 100, y: 650), CGPoint(x: 519, y: 729), CGPoint(x: 300, y: 200)]
        for rotation in [0, 90, 180, 270] {
            page.rotation = rotation
            let box = page.bounds(for: .mediaBox)
            let display = MarkupExport.displaySize(of: page)
            let transform = page.transform(for: .mediaBox)
            for sample in samples {
                let up = sample.applying(transform)             // the displayed page, y up
                let down = CGPoint(x: up.x, y: display.height - up.y)
                let back = HighlightGeometry.pdfPoint(down, mediaBox: box, rotation: rotation)
                XCTAssertEqual(back.x, sample.x, accuracy: 0.01, "rotation \(rotation)")
                XCTAssertEqual(back.y, sample.y, accuracy: 0.01, "rotation \(rotation)")
            }
        }
        // Pencil pixels scale to the displayed page's points.
        let point = HighlightGeometry.displayPoint(CGPoint(x: 618, y: 800), pencilSize: CGSize(width: 1236, height: 1600),
                                                   displaySize: CGSize(width: 612, height: 792))
        XCTAssertEqual(point.x, 306, accuracy: 0.01)
        XCTAssertEqual(point.y, 396, accuracy: 0.01)
    }

    // MARK: Extraction on a rendered note copy

    /// A stroke along printed line `line` of numbered paragraph `paragraph` (0: the heading),
    /// from `fromX` to `toX` in PDF points (default: the line's own ends).
    private func stroke(paragraph: Int, line: Int = 0, of value: MarkupPackage, on page: PDFPage, fromX: CGFloat? = nil,
                        toX: CGFloat? = nil, ink: PKInk.InkType = .marker) throws -> PKStroke {
        let placement = try XCTUnwrap(MarkupDocument.layout(value).first { $0.paragraph.label == "¶\(paragraph + 1)" })
        let lines = try XCTUnwrap(page.selection(for: placement.rect)?.selectionsByLine())
        let rect = lines[line].bounds(for: page)
        return pencilStroke(from: CGPoint(x: fromX ?? rect.minX + 1, y: rect.midY),
                            to: CGPoint(x: toX ?? rect.maxX - 1, y: rect.midY), page: page, ink: ink)
    }

    /// A stroke between two PDF points (rotation 0) as Pencil page-space ink, 24 px wide.
    private func pencilStroke(from start: CGPoint, to end: CGPoint, page: PDFPage, ink: PKInk.InkType = .marker) -> PKStroke {
        let display = MarkupExport.displaySize(of: page)
        let pencil = MarkupExport.pixelSize(forPoints: display)
        let box = page.bounds(for: .mediaBox)
        func pixel(_ point: CGPoint) -> CGPoint {
            CGPoint(x: (point.x - box.minX) * pencil.width / display.width,
                    y: (box.maxY - point.y) * pencil.height / display.height)
        }
        let points = [pixel(start), pixel(end)].enumerated().map { index, location in
            PKStrokePoint(location: location, timeOffset: TimeInterval(index) * 0.1, size: CGSize(width: 24, height: 24),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(ink, color: .yellow), path: PKStrokePath(controlPoints: points, creationDate: Date()))
    }

    private func extract(_ strokes: [PKStroke], package value: MarkupPackage, pdf: PDFDocument) -> [Highlight] {
        let marks = HighlightStroke.markers(in: PKDrawing(strokes: strokes))
        return HighlightExtractor.extract(package: value, pdf: pdf, strokes: [0: marks], created: created)
    }

    func testAMarkerOverALineReadsThatLineWithoutTheParagraphNumber() throws {
        let value = package()
        let pdf = try XCTUnwrap(PDFDocument(data: MarkupDocument.render(value)))
        let page = try XCTUnwrap(pdf.page(at: 0))
        XCTAssertTrue(page.string?.contains("¶2") == true, "the gutter has numbers")

        // From the gutter (x 20, over "¶2") across the whole line.
        let found = extract([try stroke(paragraph: 1, of: value, on: page, fromX: 20, toX: 350)], package: value, pdf: pdf)
        XCTAssertEqual(found.map(\.quote), ["The garden needs water before noon."])
        let highlight = try XCTUnwrap(found.first)
        XCTAssertEqual(highlight.page, 0)
        XCTAssertEqual(highlight.notePath, "Garden/reading.md")
        XCTAssertNil(highlight.documentTitle)
        XCTAssertEqual(highlight.paragraphLabel, "¶2", "the heading is ¶1")
        XCTAssertEqual(highlight.paragraphID, value.paragraphs[1].id)
        XCTAssertEqual(highlight.created, created)
        XCTAssertEqual(highlight.id, Highlight.makeID(packageID: value.id, page: 0, quote: highlight.quote), "stable")
    }

    func testTwoStrokesOnConsecutiveLinesMergeIntoOnePassage() throws {
        let value = package()
        let pdf = try XCTUnwrap(PDFDocument(data: MarkupDocument.render(value)))
        let page = try XCTUnwrap(pdf.page(at: 0))
        let first = try stroke(paragraph: 2, of: value, on: page, fromX: 150)
        let second = try stroke(paragraph: 2, line: 1, of: value, on: page, toX: 120)
        let found = extract([second, first], package: value, pdf: pdf)
        XCTAssertEqual(found.count, 1, "\(found.map(\.quote))")
        let quote = try XCTUnwrap(found.first?.quote)
        XCTAssertFalse(quote.hasPrefix("Seedlings"), "from where the first stroke starts: \(quote)")
        XCTAssertTrue(value.paragraphs[2].text.contains(quote), "in reading order, single-spaced: \(quote)")
        XCTAssertGreaterThan(quote.split(separator: " ").count, 5, "both lines")
        XCTAssertEqual(found.first?.paragraphLabel, "¶3")
    }

    func testSeparateParagraphsStaySeparateAndPenOrBlankSpaceFindNothing() throws {
        let value = package()
        let pdf = try XCTUnwrap(PDFDocument(data: MarkupDocument.render(value)))
        let page = try XCTUnwrap(pdf.page(at: 0))
        let two = extract([try stroke(paragraph: 1, of: value, on: page), try stroke(paragraph: 3, of: value, on: page)],
                          package: value, pdf: pdf)
        XCTAssertEqual(two.map(\.quote), ["The garden needs water before noon.", "The lease ends in March."], "reading order")

        XCTAssertTrue(extract([try stroke(paragraph: 1, of: value, on: page, ink: .pen)], package: value, pdf: pdf).isEmpty,
                      "a pen stroke is a mark, not a highlight")
        let blank = pencilStroke(from: CGPoint(x: 70, y: 300), to: CGPoint(x: 330, y: 300), page: page)
        XCTAssertTrue(extract([blank], package: value, pdf: pdf).isEmpty, "nothing under the stroke")
        let footer = pencilStroke(from: CGPoint(x: 60, y: 30), to: CGPoint(x: 600, y: 30), page: page)
        XCTAssertTrue(extract([footer], package: value, pdf: pdf).isEmpty, "the footer and QR code are not the note")
    }

    /// An imported document: no clipping, the page is recorded, the document's title kept.
    func testADocumentHighlightKeepsItsPageAndTitle() throws {
        var value = package(id: "hl-doc-1")
        value.kind = .document
        value.title = "Field Guide"
        let pdf = try XCTUnwrap(PDFDocument(data: MarkupDocument.render(package(id: "hl-doc-1"))))
        let page = try XCTUnwrap(pdf.page(at: 0))
        let found = extract([try stroke(paragraph: 3, of: package(id: "hl-doc-1"), on: page)], package: value, pdf: pdf)
        XCTAssertEqual(found.map(\.quote), ["The lease ends in March."])
        XCTAssertNil(found.first?.notePath)
        XCTAssertEqual(found.first?.documentTitle, "Field Guide")
        XCTAssertNil(found.first?.paragraphLabel)
    }

    /// A turned page: the ink is drawn on the page as displayed; the words are still found.
    func testAMarkerOnATurnedPageReadsTheLineUnderIt() throws {
        var value = package(id: "hl-doc-turned")
        value.kind = .document
        let pdf = try XCTUnwrap(PDFDocument(data: MarkupDocument.render(package(id: "hl-doc-turned"))))
        let page = try XCTUnwrap(pdf.page(at: 0))
        let placement = try XCTUnwrap(MarkupDocument.layout(value).first { $0.paragraph.label == "¶4" })
        let line = try XCTUnwrap(page.selection(for: placement.rect)?.selectionsByLine().first).bounds(for: page)
        for rotation in [90, 180, 270] {
            page.rotation = rotation
            let display = MarkupExport.displaySize(of: page)
            let pencil = MarkupExport.pixelSize(forPoints: display)
            let transform = page.transform(for: .mediaBox)
            func pixel(_ point: CGPoint) -> CGPoint {
                let up = point.applying(transform)
                return CGPoint(x: up.x * pencil.width / display.width, y: (display.height - up.y) * pencil.height / display.height)
            }
            let points = [CGPoint(x: line.minX + 1, y: line.midY), CGPoint(x: line.maxX - 1, y: line.midY)].enumerated().map { index, point in
                PKStrokePoint(location: pixel(point), timeOffset: TimeInterval(index) * 0.1, size: CGSize(width: 24, height: 24),
                              opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
            }
            let mark = PKStroke(ink: PKInk(.marker, color: .yellow), path: PKStrokePath(controlPoints: points, creationDate: Date()))
            XCTAssertEqual(extract([mark], package: value, pdf: pdf).map(\.quote), ["The lease ends in March."], "rotation \(rotation)")
        }
    }

    // MARK: Pure rules

    func testQuotesJoinHyphenatedWordsCollapseSpacesAndDropParagraphNumbers() {
        let lineBreak = HighlightText.lineBreak
        XCTAssertEqual(HighlightText.clean("an exam-\(lineBreak)ple  of\n text"), "an example of text")
        XCTAssertEqual(HighlightText.clean("an exam- \(lineBreak) ple"), "an example", "spacing around the break")
        XCTAssertEqual(HighlightText.clean("well-\(lineBreak)Known"), "well- Known", "a capital after the break: a real hyphen")
        XCTAssertEqual(HighlightText.clean("two-thirds"), "two-thirds", "a hyphen inside a line stays")
        XCTAssertEqual(HighlightText.clean("one line\(lineBreak)next line"), "one line next line")
        XCTAssertEqual(HighlightText.clean("¶12 The words ¶3"), "The words")
    }

    /// Lines as character ranges: 0–15 "alpha beta gamma", 17–29 "delta epsilon", 31–34 "zeta".
    func testStrokesMergeWhenTheyTouchOrSitOnConsecutiveLinesOnly() {
        let text = "alpha beta gamma\ndelta epsilon\nzeta" as NSString
        func line(_ index: Int) -> Int { text.substring(to: index).filter { $0 == "\n" }.count }
        let lines: (Int, Int) -> Int = { line($1) - line($0) + 1 }
        let isBlank: (Range<Int>) -> Bool = { range in
            text.substring(with: NSRange(location: range.lowerBound, length: range.count)).allSatisfy(\.isWhitespace)
        }
        func span(_ word: String) -> ClosedRange<Int> {
            let found = text.range(of: word)
            return found.location...(found.location + found.length - 1)
        }
        let passages = { (spans: [ClosedRange<Int>]) in HighlightText.passages(spans, lines: lines, isBlank: isBlank) }
        XCTAssertEqual(passages([span("alpha"), span("gamma")]).count, 2, "same line, words between")
        XCTAssertEqual(passages([span("alpha"), span("beta")]), [0...9], "only a space between")
        XCTAssertEqual(passages([span("beta"), span("alpha be")]), [0...9], "overlapping, whichever came first")
        XCTAssertEqual(passages([span("delta"), span("gamma")]), [11...21], "consecutive lines, in reading order")
        XCTAssertEqual(passages([span("alpha"), span("zeta")]).count, 2, "two lines apart")
        XCTAssertTrue(passages([]).isEmpty)
    }

    // MARK: Store

    private func highlight(_ quote: String, package id: String = "hl-note-1", note: String? = "Garden/reading.md",
                           created date: Date? = nil) -> Highlight {
        Highlight(id: Highlight.makeID(packageID: id, page: 0, quote: quote), packageID: id, notePath: note,
                  documentTitle: note == nil ? "Field Guide" : nil, page: 0, paragraphLabel: note == nil ? nil : "¶2",
                  paragraphID: nil, quote: quote, created: date ?? created)
    }

    func testStoreRoundTripsAndDocumentsReplaceWhileNoteCopiesMerge() throws {
        let store = HighlightStore.root(in: root)
        let a = highlight("Alpha passage."), b = highlight("Beta passage.")
        try HighlightStore.record([a], packageID: "hl-note-1", replacing: false, in: store)
        try HighlightStore.record([b], packageID: "hl-note-1", replacing: false, in: store)
        XCTAssertEqual(try HighlightStore.load(packageID: "hl-note-1", in: store)?.highlights.map(\.quote),
                       ["Alpha passage.", "Beta passage."], "a note copy adds (its ink starts blank on reopen)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.appendingPathComponent("hl-note-1.json").path))

        let x = highlight("First.", package: "hl-doc-1", note: nil), y = highlight("Second.", package: "hl-doc-1", note: nil)
        try HighlightStore.record([x, y], packageID: "hl-doc-1", replacing: true, in: store)
        let later = highlight("Second.", package: "hl-doc-1", note: nil, created: created.addingTimeInterval(60))
        try HighlightStore.record([later], packageID: "hl-doc-1", replacing: true, in: store)
        let document = try XCTUnwrap(HighlightStore.load(packageID: "hl-doc-1", in: store))
        XCTAssertEqual(document.highlights.map(\.quote), ["Second."], "a document's ink reopens: its save replaces")
        XCTAssertEqual(document.highlights.first?.created, created, "a passage keeps its first date")

        XCTAssertEqual(Set(HighlightStore.all(in: store).map(\.packageID)), ["hl-note-1", "hl-doc-1"])
        XCTAssertNil(try HighlightStore.record([], packageID: "hl-none", replacing: true, in: store), "nothing to write")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.appendingPathComponent("hl-none.json").path))
    }

    func testARemovedHighlightStaysRemovedWhenTheSameInkIsSavedAgain() throws {
        let store = HighlightStore.root(in: root)
        let a = highlight("Alpha passage.")
        try HighlightStore.record([a], packageID: "hl-note-1", replacing: false, in: store)
        try HighlightStore.remove(id: a.id, packageID: "hl-note-1", in: store)
        try HighlightStore.record([a], packageID: "hl-note-1", replacing: false, in: store)
        let file = try XCTUnwrap(HighlightStore.load(packageID: "hl-note-1", in: store))
        XCTAssertTrue(file.highlights.isEmpty)
        XCTAssertEqual(file.removed, [a.id])
        try HighlightStore.record([a], packageID: "hl-note-1", replacing: true, in: store)
        XCTAssertTrue(try XCTUnwrap(HighlightStore.load(packageID: "hl-note-1", in: store)).highlights.isEmpty, "documents too")
    }

    func testHighlightsSurviveTheCopyBeingAppliedOrDiscardedAndFollowAMove() throws {
        let markupRoot = MarkupStore.root(in: root), store = HighlightStore.root(in: root)
        let value = package()
        try MarkupStore.write(value, in: markupRoot, coordinated: false)
        try HighlightStore.record([highlight("Alpha passage.")], packageID: value.id, replacing: false, in: store)
        var applied = value
        applied.state = .applied(created)
        try MarkupStore.update(applied, in: markupRoot, coordinated: false)
        try MarkupStore.cleanup(in: markupRoot, now: created.addingTimeInterval(31 * 86_400), coordinated: false)
        try MarkupStore.discard(id: value.id, in: markupRoot, coordinated: false)
        XCTAssertNil(MarkupStore.load(id: value.id, in: markupRoot))
        XCTAssertEqual(HighlightStore.all(in: store).flatMap(\.highlights).map(\.quote), ["Alpha passage."])

        try HighlightStore.remap(from: "Garden", to: "Archive/Garden", descendants: true, in: store)
        XCTAssertEqual(HighlightStore.all(in: store).flatMap(\.highlights).map(\.notePath), ["Archive/Garden/reading.md"])
        try HighlightStore.remap(from: "Archive/Garden/reading.md", to: "notes.md", descendants: false, in: store)
        XCTAssertEqual(HighlightStore.all(in: store).flatMap(\.highlights).map(\.notePath), ["notes.md"])
        XCTAssertNil(HighlightStore.remapped("Gardening/x.md", from: "Garden", to: "G", descendants: true), "a prefix is not a folder")
    }

    func testAnEvictedFileIsSkippedAndNeverOverwritten() throws {
        let store = HighlightStore.root(in: root)
        try HighlightStore.record([highlight("Alpha passage.")], packageID: "hl-note-1", replacing: false, in: store)
        let evicted: (URL) -> Bool = { $0.lastPathComponent == "hl-note-1.json" }
        var requested: [String] = []
        XCTAssertTrue(HighlightStore.all(in: store, isDataless: evicted, requestDownload: { requested.append($0.lastPathComponent) }).isEmpty)
        XCTAssertEqual(requested, ["hl-note-1.json"])
        XCTAssertThrowsError(try HighlightStore.load(packageID: "hl-note-1", in: store, isDataless: evicted, requestDownload: { _ in }))
    }

    func testTheControllerCapturesOffMainAndRemovesAtOnce() async throws {
        let value = package()
        let markupRoot = MarkupStore.root(in: root)
        try MarkupStore.write(value, in: markupRoot, coordinated: false)
        let pdfURL = MarkupStore.folder(id: value.id, in: markupRoot).appendingPathComponent(MarkupStore.pdfName)
        let pdf = try XCTUnwrap(PDFDocument(url: pdfURL))
        let mark = try stroke(paragraph: 3, of: value, on: try XCTUnwrap(pdf.page(at: 0)))

        let controller = HighlightsController()
        controller.open(library: root)
        await controller.waitForReload()
        XCTAssertTrue(controller.items.isEmpty)
        controller.capture(value, strokes: [0: HighlightStroke.markers(in: PKDrawing(strokes: [mark]))], pdf: pdfURL, now: created)
        await controller.waitForWrites()
        XCTAssertEqual(controller.items.map(\.quote), ["The lease ends in March."])
        controller.capture(value, strokes: [0: []], pdf: pdfURL)   // a note copy with no marker: nothing changes
        await controller.waitForWrites()
        XCTAssertEqual(controller.items.count, 1)

        controller.remove(try XCTUnwrap(controller.items.first))
        XCTAssertTrue(controller.items.isEmpty, "at once")
        await controller.waitForWrites()
        XCTAssertTrue(controller.items.isEmpty)
        XCTAssertEqual(try HighlightStore.load(packageID: value.id, in: HighlightStore.root(in: root))?.removed.count, 1)
    }

    // MARK: The app

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    /// A library with the note and one highlight of it (from a copy), plus another note open.
    private func makeModel(highlights: [Highlight]) async throws -> AppModel {
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        let notes = ["Garden/reading.md": note, "other.md": "# Other\n\nSomething else entirely."]
        for (path, text) in notes {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        for (id, group) in Dictionary(grouping: highlights, by: \.packageID) {
            try HighlightStore.write(HighlightFile(packageID: id, highlights: group), replacing: nil, in: HighlightStore.root(in: library))
        }
        let saved = UserDefaults.standard.string(forKey: "ecpad.lastSheet")
        UserDefaults.standard.set("other.md", forKey: "ecpad.lastSheet")
        addTeardownBlock { UserDefaults.standard.set(saved, forKey: "ecpad.lastSheet") }
        let suite = "ec-highlights-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") }, scopeDefaults: defaults)
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count == notes.count && model.openSheet != nil && model.highlights.items.count == highlights.count }
        return model
    }

    func testTheRowOpensThePageAndAPassageOpensItsNoteThere() async throws {
        let passage = highlight("Seedlings planted in September grow slowly")
        let model = try await makeModel(highlights: [passage])
        XCTAssertEqual(model.openSheet?.path, "other.md")
        let editorWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless],
                                    backing: .buffered, defer: false)
        editorWindow.isReleasedWhenClosed = false
        editorWindow.contentView = model.editor.makeScrollView()
        defer { editorWindow.close() }
        model.openHighlights()
        XCTAssertEqual(model.detailPage, .highlights)
        XCTAssertEqual(model.sidebarSelection, .highlights)
        XCTAssertTrue(model.showsPage)
        XCTAssertFalse(model.showsInsights)
        XCTAssertTrue(model.detailShowsContent)
        model.openInsights()
        XCTAssertEqual(model.sidebarSelection, .insights, "one page at a time")
        model.openHighlights()

        // The iPhone pushes it, and Back leaves it.
        model.usesPhoneStack = true
        model.phoneChose(.highlights)
        XCTAssertEqual(model.phonePath, [.detail])
        model.phonePath = []
        XCTAssertNil(model.detailPage, "back from Highlights")
        model.openHighlights()
        model.phonePath = [.detail]

        XCTAssertEqual(model.highlightTitle(passage), "Reading notes")
        XCTAssertTrue(model.canOpenHighlight(passage))
        model.openHighlight(passage)
        try await until { model.openSheet?.path == "Garden/reading.md" }
        XCTAssertNil(model.detailPage, "the note replaces the page")
        XCTAssertEqual(model.phonePath, [.detail])
        XCTAssertEqual((model.editor.text as NSString).substring(with: model.editor.selection), passage.quote, "at the passage")
    }

    func testAPassageWhoseWordsChangedOpensAtItsParagraphOrTheTop() {
        let value = package()
        var moved = highlight("words that are no longer there")
        moved.paragraphID = value.paragraphs[2].id
        let range = AppModel.highlightRange(moved, in: note, path: "Garden/reading.md")
        XCTAssertEqual(range, NSRange(location: value.paragraphs[2].location, length: 0))
        moved.paragraphID = "gone"
        XCTAssertEqual(AppModel.highlightRange(moved, in: note, path: "Garden/reading.md"), NSRange(location: 0, length: 0))
        let wrapped = highlight("garden needs\nwater")
        XCTAssertEqual((note as NSString).substring(with: AppModel.highlightRange(wrapped, in: note, path: "Garden/reading.md")),
                       "garden needs water", "line breaks and spaces are the same")
    }

    func testRemovingTheLastHighlightGoesHomeAndAMissingNoteIsSaid() async throws {
        let gone = highlight("A passage.", package: "hl-gone", note: "Deleted/old.md")
        let model = try await makeModel(highlights: [gone])
        XCTAssertFalse(model.highlightSourceExists(gone))
        XCTAssertFalse(model.canOpenHighlight(gone))
        XCTAssertEqual(model.highlightTitle(gone), "old", "the file name when the note is gone")
        model.openHighlight(gone)
        XCTAssertEqual(model.errorTitle, "Note Not Found")
        model.errorMessage = nil
        model.usesPhoneStack = true
        model.openHighlights()
        model.phoneChose(.highlights)
        model.removeHighlight(gone)
        XCTAssertTrue(model.highlights.items.isEmpty)
        XCTAssertNil(model.detailPage)
        XCTAssertEqual(model.sidebarSelection, .home)
        XCTAssertEqual(model.phonePath, [])
        model.openHighlights()
        XCTAssertNil(model.detailPage, "nothing to show: the row is gone")
        await model.highlights.waitForWrites()
    }

    // MARK: Sidebar

    func testTheSidebarRowAppearsWithTheFirstHighlight() {
        XCTAssertFalse(SidebarView.showsHighlightsRow(count: 0))
        XCTAssertTrue(SidebarView.showsHighlightsRow(count: 1))
        XCTAssertEqual(SidebarView.primaryRowTitles(phone: true, highlights: true), ["Home", "All Notes", "Insights", "Highlights"])
        XCTAssertEqual(SidebarView.primaryRowTitles(phone: false), ["Home", "Search", "All Notes", "Insights"])
        XCTAssertEqual(AppModel.phoneRoutes(forLayoutBecomingCompact: .highlights, detailShowing: true), [.detail])
    }
}
