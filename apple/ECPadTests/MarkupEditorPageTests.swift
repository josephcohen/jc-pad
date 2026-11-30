import AppKit
import PDFKit
import PencilKit
import XCTest

/// Mark Up's note copy drawn like the editor (`MarkupEditorPage`): hidden Markdown, the editor's
/// fonts and colors in the copy's appearance, quiet "¶N" labels, stored paragraph frames that
/// Highlights read, and old white-sheet copies never drawn again.
@MainActor
final class MarkupEditorPageTests: XCTestCase {
    private var root: URL!
    private let created = Date(timeIntervalSince1970: 1_800_000_000)

    /// The owner's case: headings, a hard line break inside a paragraph, emphasis, a list, a
    /// quote, code and a link, long enough for a second page.
    static let note = """
    # Structural Second-Order Effects

    When something becomes cheaper, what it used to protect becomes **scarce**. Ride sharing made a trip cheaper.
    Uber wasn't the point: *parking* was.

    ## New scarcities

    - Attention, once content is free
    - Trust, once anyone can publish
    - [ ] Check the third one

    > The obvious effect is rarely the interesting one.

    Some `inline code` and a [link](https://example.com) in passing.

    ```
    let cost = 0
    ```

    \((1...14).map { "Paragraph \($0) keeps the note going so it needs another page, with enough words to wrap across a few lines of the column." }.joined(separator: "\n\n"))
    """

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-markup-page-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func package(id: String = "page-1") -> MarkupPackage {
        MarkupPackage.make(id: id, notePath: "Ideas/effects.md", text: Self.note, created: created)
    }

    private func rendered(dark: Bool, id: String = "page-1") throws -> (MarkupPackage, PDFDocument) {
        var value = package(id: id)
        let result = try MarkupEditorPage.render(value, theme: .standard, dark: dark)
        value.page = result.page
        return (value, try XCTUnwrap(PDFDocument(data: result.pdf)))
    }

    func testThePageShowsTheWordsWithoutMarkdownAndQuietLabels() throws {
        let (value, pdf) = try rendered(dark: true)
        let page = try XCTUnwrap(value.page)
        XCTAssertGreaterThanOrEqual(pdf.pageCount, 2, "a long note takes more pages")
        XCTAssertEqual(page.pageCount, pdf.pageCount)
        XCTAssertTrue(page.dark)
        let first = try XCTUnwrap(pdf.page(at: 0))
        XCTAssertEqual(first.bounds(for: .mediaBox).width, Theme.standard.markupPageColumn + 2 * Theme.standard.markupPageGutter)
        let text = (0..<pdf.pageCount).compactMap { pdf.page(at: $0)?.string }.joined(separator: "\n")
        let normalized = text.replacingOccurrences(of: "-\n", with: "-").replacingOccurrences(of: "\n", with: " ")
        XCTAssertTrue(normalized.contains("Structural Second-Order"))
        XCTAssertTrue(text.contains("New scarcities"))
        XCTAssertTrue(text.contains("scarce"))
        XCTAssertTrue(text.contains("inline code"))
        for marker in ["# ", "##", "**", "*parking*", "`inline", "](", "> The"] {
            XCTAssertFalse(text.contains(marker), "no raw Markdown: \(marker)")
        }
        XCTAssertTrue(text.contains("¶1") && text.contains("¶2"), "the labels stay, in the gutter")
        // The source's hard line break stays a line break, as in the editor.
        let lines = (first.string ?? "").components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        XCTAssertTrue(lines.contains { $0.hasPrefix("Uber wasn't the point") }, first.string ?? "")
        XCTAssertTrue(lines.contains { $0.hasSuffix("trip cheaper.") || $0 == "cheaper." }, first.string ?? "")
    }

    func testEveryParagraphHasAStoredFrameInTheColumn() throws {
        let (value, _) = try rendered(dark: false)
        let page = try XCTUnwrap(value.page)
        let placed = Set(page.placements.map(\.label))
        for paragraph in value.paragraphs where !paragraph.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            XCTAssertTrue(placed.contains(paragraph.label), paragraph.label)
        }
        XCTAssertEqual(page.placements.first?.page, 0)
        XCTAssertGreaterThan(page.placements.map(\.page).max() ?? 0, 0)
        let column = page.bodyColumn
        for placement in page.placements {
            XCTAssertTrue(column.insetBy(dx: -1, dy: -1).contains(placement.rect), "\(placement.label) \(placement.rect)")
        }
        // Highlights' paragraph map comes from the stored frames, never a new layout.
        let layout = MarkupDocument.layout(value)
        XCTAssertEqual(layout.count, page.placements.count)
        let heading = try XCTUnwrap(layout.first)
        XCTAssertEqual(MarkupDocument.paragraph(at: CGPoint(x: heading.rect.midX, y: heading.rect.midY), page: 0, in: layout)?.label, "¶1")
        XCTAssertEqual(MarkupDocument.bodyColumn(for: value), column)
        XCTAssertEqual(MarkupDocument.bodyColumn(for: package()), MarkupDocument.bodyColumn, "an old copy keeps its sheet's column")
    }

    func testAMarkerOnTheEditorPageReadsTheWordsAndTheirParagraph() throws {
        let (value, pdf) = try rendered(dark: true)
        let page = try XCTUnwrap(pdf.page(at: 0))
        let placement = try XCTUnwrap(MarkupDocument.layout(value).first { $0.paragraph.label == "¶2" })
        let lines = try XCTUnwrap(page.selection(for: placement.rect)?.selectionsByLine())
        let line = lines[0].bounds(for: page)
        let display = MarkupExport.displaySize(of: page)
        let pencil = MarkupExport.pixelSize(forPoints: display)
        func pixel(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * pencil.width / display.width, y: (display.height - y) * pencil.height / display.height) }
        let points = [pixel(4, line.midY), pixel(line.maxX - 1, line.midY)].enumerated().map { index, location in
            PKStrokePoint(location: location, timeOffset: TimeInterval(index) * 0.1, size: CGSize(width: 24, height: 24),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        let mark = PKStroke(ink: PKInk(.marker, color: .yellow), path: PKStrokePath(controlPoints: points, creationDate: Date()))
        let found = HighlightExtractor.extract(package: value, pdf: pdf,
                                               strokes: [0: HighlightStroke.markers(in: PKDrawing(strokes: [mark]))], created: created)
        let highlight = try XCTUnwrap(found.first)
        XCTAssertTrue(highlight.quote.hasPrefix("When something becomes cheaper"), highlight.quote)
        XCTAssertFalse(highlight.quote.contains("¶"), "the gutter's label is never read")
        XCTAssertFalse(highlight.quote.contains("*"))
        XCTAssertEqual(highlight.paragraphLabel, "¶2")
    }

    func testACopyIsDrawnOnceAndAnOldCopyKeepsItsWhiteSheet() throws {
        let store = MarkupStore.root(in: root)
        // An editor-styled copy: saving a page leaves its PDF exactly as it was made.
        var value = package(id: "new-copy")
        let result = try MarkupEditorPage.render(value, theme: .standard, dark: true)
        value.page = result.page
        try MarkupStore.writeNoteCopy(value, pdf: result.pdf, in: store, coordinated: false)
        let pdfURL = MarkupStore.folder(id: value.id, in: store).appendingPathComponent(MarkupStore.pdfName)
        let made = try Data(contentsOf: pdfURL)
        try MarkupStore.savePage(Data([1]), page: 0, package: &value, in: store)
        try MarkupStore.write(value, in: store, coordinated: false)
        XCTAssertEqual(try Data(contentsOf: pdfURL), made, "never drawn again")
        XCTAssertEqual(MarkupStore.load(id: value.id, in: store)?.page, result.page, "the style round-trips")

        // A copy made before (no page style): its white sheet stays, and saving a page doesn't redraw it.
        var old = package(id: "old-copy")
        try MarkupStore.write(old, in: store, coordinated: false)
        let oldURL = MarkupStore.folder(id: old.id, in: store).appendingPathComponent(MarkupStore.pdfName)
        let sheet = try Data(contentsOf: oldURL)
        XCTAssertEqual(PDFDocument(data: sheet)?.page(at: 0)?.bounds(for: .mediaBox).width, 612, "Letter")
        try Data("not touched".utf8).write(to: oldURL)
        try MarkupStore.savePage(Data([1]), page: 0, package: &old, in: store)
        XCTAssertEqual(try Data(contentsOf: oldURL), Data("not touched".utf8))
        XCTAssertNil(MarkupStore.load(id: old.id, in: store)?.page)

        // A sidecar from build 126 decodes with no page style.
        let json = """
        {"created":"2027-01-15T08:00:00Z","drawingFiles":[],"id":"old","noteText":"# A","notePath":"a.md","pageImages":[],"paragraphs":[],"schema":1,"state":{"waiting":{}},"typedComments":[]}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertNil(try decoder.decode(MarkupPackage.self, from: Data(json.utf8)).page)
    }

    func testAHighlightOverAListItemLeavesItsInvisibleMarkdownOut() {
        let raw = "- Attention, once content is free\u{2028}- [ ] Check the third one\u{2028}```"
        XCTAssertEqual(HighlightText.clean(HighlightText.withoutHiddenMarkup(raw)),
                       "Attention, once content is free Check the third one")
        XCTAssertEqual(HighlightText.withoutHiddenMarkup("A - dash stays"), "A - dash stays")
    }

    func testInkFollowsThePagesAppearance() throws {
        let ink = MarkupTests.stroke(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 90, y: 90))
        func brightness(dark: Bool) throws -> CGFloat {
            let image = try XCTUnwrap(MarkupExport.inkImage(ink, size: CGSize(width: 100, height: 100), dark: dark))
            let rep = NSBitmapImageRep(cgImage: image)
            var best: CGFloat = dark ? 0 : 1
            for x in stride(from: 20, to: 80, by: 5) {
                guard let color = rep.colorAt(x: x, y: x), color.alphaComponent > 0.5,
                      let gray = color.usingColorSpace(.genericGray) else { continue }
                best = dark ? max(best, gray.whiteComponent) : min(best, gray.whiteComponent)
            }
            return best
        }
        XCTAssertLessThan(try brightness(dark: false), 0.3, "black ink on a light page")
        XCTAssertGreaterThan(try brightness(dark: true), 0.7, "black ink shows light on a dark page")
    }

    /// The page (only Print for Markup… and the Mac's copies since 2026-11-11): the phone-width
    /// column with "¶N" in its gutter.
    func testThePageIsThePhoneWidthColumn() throws {
        let theme = Theme.standard
        let page = MarkupEditorPage.frame(theme: theme)
        XCTAssertEqual(page.width, 468)
        XCTAssertEqual(page.column, 380)
        XCTAssertEqual(page.gutter, theme.markupPageGutter)
        let package = MarkupPackage.make(notePath: "a.md", text: "# Title\n\nA paragraph of words.\n")
        let rendered = try MarkupEditorPage.render(package, theme: theme, dark: false)
        XCTAssertEqual(rendered.page.width, 468)
    }

    /// A resting hand must not scroll the pages: no scrolling while the Pencil is down or
    /// hovering, just after it lifts, or under a palm-sized touch; a fingertip scrolls otherwise.
    func testAHandRestingWhileWritingDoesNotScrollThePages() {
        var rule = PalmScrollGuard()
        XCTAssertFalse(rule.blocksScroll(at: 10), "a finger alone scrolls")
        rule.pencilDown = true
        XCTAssertTrue(rule.blocksScroll(at: 10), "Pencil on the page")
        rule.pencilDown = false
        rule.pencilLifted = 10
        XCTAssertTrue(rule.blocksScroll(at: 10.5), "between strokes the hand is still resting")
        XCTAssertFalse(rule.blocksScroll(at: 10 + PalmScrollGuard.grace + 0.01), "then a finger scrolls again")
        rule.hovering = true
        XCTAssertTrue(rule.blocksScroll(at: 20), "Pencil hovering over the page")
        rule.hovering = false
        rule.palmDown = true
        XCTAssertTrue(rule.blocksScroll(at: 20), "a palm-sized touch")
        XCTAssertTrue(PalmScrollGuard.isPalm(radius: 55))
        XCTAssertFalse(PalmScrollGuard.isPalm(radius: 22), "a fingertip")
    }

    /// Two-finger pinch-to-zoom is blocked only while the Pencil is down, an active finger scroll
    /// is never killed by hover, and palm-nudge rollback is strictly bounded in time and distance
    /// so holding on the screen or scrolling never jumps backwards.
    func testPalmGuardAllowsTwoFingerPinchAndBoundsNudgeRollback() {
        var rule = PalmScrollGuard()
        XCTAssertFalse(rule.blocksPinch(at: 10))
        rule.hovering = true
        XCTAssertFalse(rule.blocksPinch(at: 10), "hover never blocks two-finger pinch")
        XCTAssertFalse(rule.blocksScroll(at: 10, fingerCount: 2, isZooming: false, isDragging: false), "two fingers always pan/zoom")
        XCTAssertFalse(rule.blocksScroll(at: 10, fingerCount: 1, isZooming: false, isDragging: true), "hover never kills an active finger drag")
        rule.hovering = false
        rule.pencilLifted = 10
        XCTAssertFalse(rule.blocksPinch(at: 10.2), "post-lift grace never blocks two-finger pinch")
        XCTAssertFalse(rule.blocksScroll(at: 10.2, fingerCount: 2, isZooming: false, isDragging: false))
        rule.palmDown = true
        XCTAssertFalse(rule.blocksScroll(at: 10.2, fingerCount: 2, isZooming: true, isDragging: false), "zooming stays allowed")
        rule.pencilDown = true
        XCTAssertTrue(rule.blocksPinch(at: 10.2), "Pencil down blocks pinch")
        XCTAssertTrue(rule.blocksScroll(at: 10.2, fingerCount: 2, isZooming: true, isDragging: true), "Pencil down blocks scroll")

        // Nudge rollback: only tiny immediate shifts are undone; long holds, real scrolls and zooms never jump.
        let start = CGPoint(x: 0, y: 200)
        XCTAssertTrue(PalmScrollGuard.shouldUndoNudge(from: start, to: CGPoint(x: 0, y: 218), elapsed: 0.10, zooming: false))
        XCTAssertFalse(PalmScrollGuard.shouldUndoNudge(from: start, to: CGPoint(x: 0, y: 218), elapsed: 0.40, zooming: false), "sustained hold never jumps")
        XCTAssertFalse(PalmScrollGuard.shouldUndoNudge(from: start, to: CGPoint(x: 0, y: 420), elapsed: 0.15, zooming: false), "intentional scroll never jumps")
        XCTAssertFalse(PalmScrollGuard.shouldUndoNudge(from: start, to: CGPoint(x: 0, y: 218), elapsed: 0.10, zooming: true), "pinch-zoom never jumps")
        XCTAssertFalse(PalmScrollGuard.shouldUndoNudge(from: start, to: start, elapsed: 0.05, zooming: false), "no movement, nothing to undo")
    }

    /// `PaperDocumentLayout` produces exact page frames, O(log N) visible-range queries, reading
    /// anchor preservation across width changes (fold/rotation), and horizontal centering.
    func testPaperDocumentLayoutExactFramesVisibleRangeAndFoldAnchor() {
        let sizes: [CGSize] = (0..<500).map { index in
            index.isMultiple(of: 2) ? CGSize(width: 1236, height: 1600) : CGSize(width: 1600, height: 900)
        }
        let narrow = PaperDocumentLayout(pageSizes: sizes, viewportWidth: 400, padding: 12, spacing: 20, topOffset: 40)
        XCTAssertEqual(narrow.frames.count, 500)
        XCTAssertEqual(narrow.frames[0].minX, 12)
        XCTAssertEqual(narrow.frames[0].minY, 52)
        XCTAssertEqual(narrow.frames[0].width, 376)
        XCTAssertEqual(narrow.frames[0].height, 376 * 1600 / 1236, accuracy: 0.01)
        XCTAssertEqual(narrow.frames[1].minY, narrow.frames[0].maxY + 20, accuracy: 0.01)
        XCTAssertEqual(narrow.contentSize.height, narrow.frames.last!.maxY + 12, accuracy: 0.01)

        // Binary-search range matches linear scan across arbitrary windows.
        for band in [0.0...800.0, 40_000.0...41_200.0, narrow.contentSize.height - 900...narrow.contentSize.height + 500] {
            let fast = narrow.indices(inVerticalRange: band)
            let linear = narrow.frames.indices.filter { narrow.frames[$0].maxY >= band.lowerBound && narrow.frames[$0].minY <= band.upperBound }
            XCTAssertEqual(Array(fast), linear)
        }

        // Unfolding to a wider screen preserves the centered page and fraction.
        let page200 = narrow.frames[200]
        let visible = CGRect(x: 0, y: page200.minY + page200.height * 0.25 - 400, width: 400, height: 800)
        let anchor = try! XCTUnwrap(narrow.anchor(for: visible))
        XCTAssertEqual(anchor.page, 200)
        XCTAssertEqual(anchor.yFraction, 0.25, accuracy: 0.01)

        let wide = PaperDocumentLayout(pageSizes: sizes, viewportWidth: 700, padding: 12, spacing: 20, topOffset: 40)
        let restoredY = wide.offsetY(for: anchor, viewportHeight: 900, zoomScale: 1, topInset: 50, bottomInset: 70)
        let restoredMidY = restoredY + 450
        XCTAssertEqual(restoredMidY, wide.frames[200].minY + wide.frames[200].height * 0.25, accuracy: 1)

        XCTAssertEqual(PaperDocumentLayout.contentOrigin(scaledContentSize: CGSize(width: 300, height: 800),
                                                       viewportSize: CGSize(width: 400, height: 800)), CGPoint(x: 50, y: 0))
        XCTAssertEqual(PaperDocumentLayout.contentOrigin(scaledContentSize: CGSize(width: 1200, height: 2400),
                                                       viewportSize: CGSize(width: 400, height: 800)), .zero)
    }

    /// The annotator's actions leave the top bar only while the floating palette sits over it.
    func testTheToolPickerMovesTheActionsOnlyWhenItCoversTheTopBar() {
        let window = CGRect(x: 0, y: 0, width: 669, height: 951)   // the iPhone Duo's inner display
        let bar: CGFloat = 24 + 64
        XCTAssertTrue(ToolPickerPlacement.coversTopBar(obscured: CGRect(x: 520, y: 30, width: 140, height: 300), window: window, barBottom: bar),
                      "a palette in the top-right corner, over Revise with Claude")
        XCTAssertFalse(ToolPickerPlacement.coversTopBar(obscured: CGRect(x: 0, y: 760, width: 669, height: 191), window: window, barBottom: bar),
                       "docked at the bottom")
        XCTAssertFalse(ToolPickerPlacement.coversTopBar(obscured: CGRect(x: 560, y: 130, width: 96, height: 96), window: window, barBottom: bar),
                       "minimized below the bar (what an iPad does)")
        XCTAssertFalse(ToolPickerPlacement.coversTopBar(obscured: .null, window: window, barBottom: bar), "hidden")
        XCTAssertFalse(ToolPickerPlacement.coversTopBar(obscured: CGRect(x: 0, y: 40, width: 669, height: 900), window: window, barBottom: bar),
                       "a full-height sheet is not a floating palette over the bar")
    }

    // MARK: - Snapshots (look at them beside the editor's)

    func testEditorPageSnapshotsBesideTheEditor() throws {
        for dark in [true, false] {
            let mode = dark ? "dark" : "light"
            let (_, pdf) = try rendered(dark: dark, id: "snap-\(mode)")
            for index in 0..<min(2, pdf.pageCount) {
                let page = try XCTUnwrap(pdf.page(at: index))
                let box = page.bounds(for: .mediaBox)
                let image = page.thumbnail(of: CGSize(width: box.width * 2, height: box.height * 2), for: .mediaBox)
                let rep = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
                let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                print("snapshot: \(try EditorSnapshotTests.write(png, name: "markup-editor-page-\(index + 1)-\(mode)").path)")
            }
            let editor = try XCTUnwrap(EditorSnapshotTests.render(Self.note, dark: dark, size: NSSize(width: 520, height: 1100)))
            print("snapshot: \(try EditorSnapshotTests.write(editor, name: "markup-editor-compare-\(mode)").path)")
        }
    }
}
