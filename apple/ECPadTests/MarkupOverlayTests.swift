import AppKit
import PDFKit
import PencilKit
import XCTest

/// Mark Up on the live editor (2026-11-11): ink anchored to paragraphs that follows the words when
/// the column changes width (the iPhone Duo folding 466 ↔ 669 pt), the package that keeps it (and
/// what builds before it do with one), Claude's pictures and the exported PDF, and highlights read
/// from the layout. The editor's own TextKit stack, laid out offscreen.
@MainActor
final class MarkupOverlayTests: XCTestCase {
    private var root: URL!
    private let created = Date(timeIntervalSince1970: 1_800_000_000)
    private let theme = Theme.standard

    nonisolated static let note = """
    # Notes on the plan

    The first paragraph has enough words to wrap across a couple of lines in the column, so that it reflows.

    Second paragraph: the quick brown fox jumps over the lazy dog, and then some more words follow here to fill the line.

    - a list item with a few words
    - another list item

    **Bold words** open the last paragraph, which closes the note.
    """

    /// The text column on the iPhone Duo's outer (466 pt) and inner (669 pt) displays.
    private var narrow: CGFloat { 466 - 2 * theme.editorColumnInset(paneWidth: 466) }
    private var wide: CGFloat { 669 - 2 * theme.editorColumnInset(paneWidth: 669) }

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-overlay-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private var paragraphs: [MarkupParagraph] {
        MarkupParagraph.numbered(MarginParagraphs.blocks(Self.note, path: "plan.md"))
    }

    private func stack(_ width: CGFloat, text: String = MarkupOverlayTests.note) -> MarkupOverlayRender.Stack {
        MarkupOverlayRender.Stack(text: text, theme: theme, width: width)
    }

    private func stroke(_ points: [CGPoint], marker: Bool = false, width: CGFloat = 3) -> PKStroke {
        let path = points.enumerated().map { index, point in
            PKStrokePoint(location: point, timeOffset: Double(index) * 0.02, size: CGSize(width: width, height: width),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        let ink = PKInk(marker ? .marker : .pen, color: marker ? NSColor.systemYellow : NSColor.black)
        return PKStroke(ink: ink, path: PKStrokePath(controlPoints: path, creationDate: created))
    }

    /// The rect of `word` (its first occurrence) in the stack's layout, column space.
    private func rect(of word: String, in stack: MarkupOverlayRender.Stack, text: String = MarkupOverlayTests.note) -> CGRect {
        let range = (text as NSString).range(of: word)
        let glyphs = stack.layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        return stack.layout.boundingRect(forGlyphRange: glyphs, in: stack.container)
    }

    private func ring(around box: CGRect) -> PKStroke {
        stroke((0...24).map { step in
            let angle = Double(step) / 24 * 2 * .pi
            return CGPoint(x: box.midX + (box.width / 2 + 8) * cos(angle), y: box.midY + (box.height / 2 + 6) * sin(angle))
        })
    }

    /// A ring round "quick", a bracket in the trailing margin beside the first paragraph, a cross
    /// in the leading margin beside the last, and a stroke in the blank between the second
    /// paragraph and the list (nearer the list).
    private func ink(on stack: MarkupOverlayRender.Stack) -> PKDrawing {
        let quick = rect(of: "quick", in: stack)
        let first = stack.ink.line(of: paragraphs[1].location)
        let last = stack.ink.line(of: paragraphs[4].location)
        let list = stack.ink.line(of: paragraphs[3].location)
        let width = stack.container.size.width
        return PKDrawing(strokes: [
            ring(around: quick),
            stroke([CGPoint(x: width + 6, y: first.minY + 2), CGPoint(x: width + 14, y: first.minY + 2),
                    CGPoint(x: width + 14, y: first.maxY + 10), CGPoint(x: width + 6, y: first.maxY + 10)]),
            stroke([CGPoint(x: -14, y: last.midY - 5), CGPoint(x: -4, y: last.midY + 5)]),
            stroke([CGPoint(x: 40, y: list.minY - 2), CGPoint(x: 90, y: list.minY - 2)])
        ])
    }

    private func center(_ data: Data) throws -> CGPoint {
        let bounds = try PKDrawing(data: data).bounds
        return CGPoint(x: bounds.midX, y: bounds.midY)
    }

    // MARK: Anchoring

    func testInkIsAnchoredToTheParagraphItSitsOn() throws {
        let narrowStack = stack(narrow)
        let groups = MarkupInkAnchoring.anchor(ink(on: narrowStack), paragraphs: paragraphs, layout: narrowStack.ink)
        guard groups.count == 4 else { return XCTFail("each mark its own group: \(groups.map(\.paragraph))") }
        let ring = groups[0], margin = groups[1], cross = groups[2], gap = groups[3]
        XCTAssertEqual(ring.paragraph, paragraphs[2].id, "the ring is on the second paragraph")
        XCTAssertEqual(ring.side, .text)
        let quick = (paragraphs[2].text as NSString).range(of: "quick")
        XCTAssertTrue(NSLocationInRange(ring.character, NSRange(location: quick.location - 1, length: quick.length + 2)),
                      "anchored on its word (\(ring.character))")
        XCTAssertEqual(margin.paragraph, paragraphs[1].id, "the margin bracket beside the first paragraph")
        XCTAssertEqual(margin.side, .trailing)
        XCTAssertEqual(cross.paragraph, paragraphs[4].id)
        XCTAssertEqual(cross.side, .leading)
        XCTAssertEqual(gap.paragraph, paragraphs[3].id, "a mark in the blank goes to the nearer paragraph")
        XCTAssertEqual(paragraphs.map(\.label), ["¶1", "¶2", "¶3", "¶4", "¶5"], "the heading, three paragraphs and the list")
    }

    /// Unfold (466 → 669 pt) and fold back: the ring stays round its word, margin ink keeps its
    /// distance from its edge, and nothing drifts on the way back.
    func testInkFollowsItsParagraphAcrossTheDuosFold() throws {
        let narrowStack = stack(narrow), wideStack = stack(wide)
        XCTAssertNotEqual(narrow, wide)
        let drawn = ink(on: narrowStack)
        let groups = MarkupInkAnchoring.anchor(drawn, paragraphs: paragraphs, layout: narrowStack.ink)

        let opened = MarkupInkAnchoring.place(groups, paragraphs: paragraphs, layout: wideStack.ink)
        let ring = opened.strokes[0].renderBounds
        let underRing = wideStack.ink.character(nearest: CGPoint(x: ring.midX, y: ring.midY))
        let quick = (Self.note as NSString).range(of: "quick")
        XCTAssertTrue(NSLocationInRange(underRing, NSRange(location: quick.location - 1, length: quick.length + 2)),
                      "the ring is round “quick” at \(wide) pt")
        XCTAssertEqual(ring.midX, rect(of: "quick", in: wideStack).midX, accuracy: 2)
        let bracketNarrow = drawn.strokes[1].renderBounds, bracketWide = opened.strokes[1].renderBounds
        XCTAssertEqual(bracketWide.minX - wide, bracketNarrow.minX - narrow, accuracy: 0.5, "same distance from the trailing edge")
        XCTAssertEqual(opened.strokes[2].renderBounds.maxX, drawn.strokes[2].renderBounds.maxX, accuracy: 0.5,
                       "same distance from the leading edge")
        let lastWide = wideStack.ink.line(of: paragraphs[4].location)
        XCTAssertEqual(opened.strokes[2].renderBounds.midY, lastWide.midY, accuracy: 4, "beside the last paragraph")

        // Folded again, from the groups (unchanged) and after anchoring again at the wide column.
        let closed = MarkupInkAnchoring.place(groups, paragraphs: paragraphs, layout: narrowStack.ink)
        for (before, after) in zip(drawn.strokes, closed.strokes) {
            XCTAssertEqual(after.renderBounds.minX, before.renderBounds.minX, accuracy: 0.5)
            XCTAssertEqual(after.renderBounds.minY, before.renderBounds.minY, accuracy: 0.5)
        }
        let again = MarkupInkAnchoring.anchor(opened, paragraphs: paragraphs, layout: wideStack.ink)
        let back = MarkupInkAnchoring.place(again, paragraphs: paragraphs, layout: narrowStack.ink)
        XCTAssertEqual(back.strokes[0].renderBounds.midX, drawn.strokes[0].renderBounds.midX, accuracy: 1)
        XCTAssertEqual(back.strokes[0].renderBounds.midY, drawn.strokes[0].renderBounds.midY, accuracy: 1)
    }

    /// Reopened after the note changed: ink stays on its paragraph by its words; ink whose
    /// paragraph is gone keeps its place relative to the nearest paragraph left.
    func testInkFollowsItsWordsWhenTheNoteChangedSinceItWasSaved() throws {
        let before = stack(narrow)
        let groups = MarkupInkAnchoring.anchor(ink(on: before), paragraphs: paragraphs, layout: before.ink)
        let overlay = MarkupOverlay(width: narrow, margin: 20, dark: false,
                                    tops: MarkupInkAnchoring.tops(paragraphs, layout: before.ink), groups: groups)
        // A new paragraph above, the first paragraph deleted.
        let edited = Self.note
            .replacingOccurrences(of: "The first paragraph has enough words to wrap across a couple of lines in the column, so that it reflows.\n\n", with: "")
            .replacingOccurrences(of: "# Notes on the plan\n\n", with: "# Notes on the plan\n\nA new opening paragraph written later.\n\n")
        let now = MarkupParagraph.numbered(MarginParagraphs.blocks(edited, path: "plan.md"))
        let rebased = MarkupInkAnchoring.rebase(overlay, from: paragraphs, to: now)
        XCTAssertEqual(rebased.count, groups.count)
        XCTAssertEqual(rebased[0].paragraph, now[2].id, "the ring stays on its paragraph, now ¶3")
        XCTAssertEqual(rebased[0].character, groups[0].character)
        XCTAssertTrue(now.contains { $0.id == rebased[1].paragraph }, "the bracket's paragraph is gone: it moves to one that is left")
        let after = stack(narrow, text: edited)
        let placed = MarkupInkAnchoring.place(rebased, paragraphs: now, layout: after.ink)
        let quick = (edited as NSString).range(of: "quick")
        let ring = placed.strokes[0].renderBounds
        XCTAssertTrue(NSLocationInRange(after.ink.character(nearest: CGPoint(x: ring.midX, y: ring.midY)),
                                        NSRange(location: quick.location - 1, length: quick.length + 2)))
        XCTAssertEqual(placed.strokes[1].renderBounds.minX, ink(on: before).strokes[1].renderBounds.minX, accuracy: 1,
                       "still beside the trailing edge")
    }

    // MARK: The package

    func testAnOverlayPackageRoundTripsAndOlderPackagesDecodeUnchanged() throws {
        let narrowStack = stack(narrow)
        var package = MarkupPackage.overlay(id: "overlay-1", notePath: "plan.md", text: Self.note, created: created)
        package.overlay = MarkupOverlay(width: narrow, margin: 20, dark: true,
                                        tops: MarkupInkAnchoring.tops(paragraphs, layout: narrowStack.ink),
                                        groups: MarkupInkAnchoring.anchor(ink(on: narrowStack), paragraphs: paragraphs,
                                                                          layout: narrowStack.ink))
        let markup = MarkupStore.root(in: root)
        try MarkupStore.saveOverlay(&package, in: markup)
        XCTAssertEqual(MarkupStore.load(id: package.id, in: markup), package)
        XCTAssertFalse(FileManager.default.fileExists(atPath: MarkupStore.folder(id: package.id, in: markup)
            .appendingPathComponent(MarkupStore.pdfName).path), "no PDF is made")
        try MarkupStore.cleanup(in: markup)
        XCTAssertNotNil(MarkupStore.load(id: package.id, in: markup), "a waiting markup is kept")

        // A note copy as earlier builds wrote it decodes with no overlay, and writes none.
        let copy = MarkupPackage.make(id: "copy-1", notePath: "plan.md", text: Self.note, created: created)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let json = try XCTUnwrap(String(data: encoder.encode(copy), encoding: .utf8))
        XCTAssertFalse(json.contains("overlay"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertNil(try decoder.decode(MarkupPackage.self, from: Data(json.utf8)).overlay)

        // What builds 126–129 (and the Mac's before) do: their package type knows only
        // `kind: document`, so an overlay package fails to decode and is skipped whole.
        let sidecar = try Data(contentsOf: MarkupStore.folder(id: package.id, in: markup).appendingPathComponent(MarkupStore.sidecarName))
        XCTAssertThrowsError(try decoder.decode(OlderBuildPackage.self, from: sidecar), "an older build skips it")
        XCTAssertNoThrow(try decoder.decode(OlderBuildPackage.self, from: Data(json.utf8)), "and still reads copies")

        // A later overlay version is skipped here the same way.
        package.overlay?.version = MarkupOverlay.version + 1
        try MarkupStore.update(package, in: markup)
        XCTAssertNil(MarkupStore.load(id: package.id, in: markup))
    }

    /// Builds 126–129's `MarkupPackage` (the fields they decode).
    private struct OlderBuildPackage: Decodable {
        enum Kind: String, Decodable { case document }
        var schema: Int
        var id: String
        var notePath: String
        var noteText: String
        var paragraphs: [MarkupParagraph]
        var created: Date
        var state: MarkupState
        var pageImages: [String]
        var drawingFiles: [String]
        var typedComments: [String]
        var kind: Kind?
        var title: String?
        var sourceURL: String?
        var savedPDF: MarkupSavedPDF?
        var page: MarkupPageStyle?
    }

    // MARK: Pictures and the PDF

    private func overlay(_ drawing: (MarkupOverlayRender.Stack) -> PKDrawing, dark: Bool = false,
                         text: String = MarkupOverlayTests.note) -> (MarkupOverlay, [MarkupParagraph]) {
        let paragraphs = MarkupParagraph.numbered(MarginParagraphs.blocks(text, path: "plan.md"))
        let narrowStack = stack(narrow, text: text)
        let groups = MarkupInkAnchoring.anchor(drawing(narrowStack), paragraphs: paragraphs, layout: narrowStack.ink)
        return (MarkupOverlay(width: narrow, margin: 20, dark: dark,
                              tops: MarkupInkAnchoring.tops(paragraphs, layout: narrowStack.ink), groups: groups), paragraphs)
    }

    private func image(_ png: Data) throws -> NSBitmapImageRep {
        try XCTUnwrap(NSBitmapImageRep(data: png))
    }

    /// Dark pixels in a rect of the picture (pixels, y down).
    private func darkPixels(_ rep: NSBitmapImageRep, in rect: CGRect) -> Int {
        var count = 0
        for y in stride(from: Int(rect.minY), to: Int(rect.maxY), by: 1) {
            for x in stride(from: Int(rect.minX), to: Int(rect.maxX), by: 1) {
                if let color = rep.colorAt(x: x, y: y), color.brightnessComponent < 0.6 { count += 1 }
            }
        }
        return count
    }

    func testClaudesPicturesShowTheTextTheInkAndTheLabelsAtSixteenHundredPixels() throws {
        let long = Self.note + "\n\n" + (1...24).map { "Paragraph \($0) keeps the note going so it needs another page, with enough words to wrap across a few lines." }
            .joined(separator: "\n\n")
        let (value, paragraphs) = overlay({ stack in
            // Rings round "quick" and the last paragraph's number (no margin ink, so the left
            // margin holds just the labels): marks on the first and last pages only.
            PKDrawing(strokes: [ring(around: rect(of: "quick", in: stack, text: long)),
                                ring(around: rect(of: "Paragraph 24", in: stack, text: long))])
        }, text: long)
        let labelled = MarkupOverlayRender.pictures(text: long, paragraphs: paragraphs, overlay: value, theme: theme)
        let plain = MarkupOverlayRender.pictures(text: long, paragraphs: paragraphs, overlay: value, theme: theme, labels: false)
        XCTAssertEqual(labelled.count, 2, "the two pages with marks")
        XCTAssertEqual(labelled.count, plain.count)
        for (index, png) in labelled.enumerated() {
            let rep = try image(png)
            XCTAssertEqual(max(rep.pixelsWide, rep.pixelsHigh), 1600, "page \(index + 1): longest side 1600 px")
            print("snapshot: \(try EditorSnapshotTests.write(png, name: "markup-overlay-claude-\(index + 1)").path)")
        }
        let first = try image(labelled[0]), firstPlain = try image(plain[0])
        let frame = MarkupOverlayRender.frame(column: narrow, margin: 20, ink: .null, theme: theme)
        let scale = CGFloat(first.pixelsWide) / frame.width
        let gutter = CGRect(x: 0, y: 0, width: (frame.margin - 4) * scale, height: CGFloat(first.pixelsHigh))
        XCTAssertGreaterThan(darkPixels(first, in: gutter), 40, "“¶N” in the left margin")
        XCTAssertEqual(darkPixels(firstPlain, in: gutter), 0, "nothing there without labels")
        let column = CGRect(x: frame.margin * scale, y: 0, width: narrow * scale, height: CGFloat(first.pixelsHigh))
        XCTAssertGreaterThan(darkPixels(first, in: column), 2000, "the text")

        // Every page after the first starts at a paragraph (or a heading, a list, a blank).
        let laid = stack(narrow, text: long)
        let pages = MarkupOverlayRender.pages(laid, paragraphs: paragraphs, ink: .null, textHeight: frame.textHeight)
        XCTAssertGreaterThan(pages.count, 2, "a long note takes several pages; the unmarked ones aren't sent")
        for page in pages.dropFirst() {
            let character = laid.ink.lineStart(atY: page.top + 0.5)
            XCTAssertTrue(paragraphs.contains { $0.location == character } || !paragraphs.contains {
                $0.location < character && character < NSMaxRange($0.range)
            }, "page at \(page.top) starts mid-paragraph")
            XCTAssertLessThanOrEqual(page.height, frame.textHeight + 0.5)
        }
    }

    /// Margin ink beyond the editor's margin widens the picture so it is never cut off.
    func testMarginInkIsNeverCutOff() throws {
        let frame = MarkupOverlayRender.frame(column: 400, margin: 20, ink: CGRect(x: -70, y: 0, width: 520, height: 20), theme: theme)
        XCTAssertGreaterThanOrEqual(frame.margin, 78)
        XCTAssertEqual(frame.width, 400 + 2 * frame.margin)
        let quiet = MarkupOverlayRender.frame(column: 400, margin: 300, ink: .null, theme: theme)
        XCTAssertEqual(quiet.margin, theme.markupPageMargin, "a wide screen's margin is capped when nothing is written in it")
    }

    func testTheExportedPDFHasTheWordsTheInkNoLabelsAndTheScreensAppearance() throws {
        for dark in [false, true] {
            let (value, paragraphs) = overlay({ ink(on: $0) }, dark: dark)
            let data = try MarkupOverlayRender.pdf(text: Self.note, paragraphs: paragraphs, overlay: value, theme: theme)
            let document = try XCTUnwrap(PDFDocument(data: data))
            XCTAssertTrue(MarkupExport.isAnnotatedExport(document), "Claude's readers leave it out")
            let page = try XCTUnwrap(document.page(at: 0))
            let text = page.string ?? ""
            XCTAssertTrue(text.contains("quick brown fox"))
            XCTAssertTrue(text.contains("Bold words"))
            XCTAssertFalse(text.contains("¶"), "no labels")
            XCTAssertFalse(text.contains("**") || text.contains("# "), "no Markdown")
            let thumbnail = page.thumbnail(of: CGSize(width: 400, height: 600), for: .mediaBox)
            let rep = try XCTUnwrap(thumbnail.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            let corner = try XCTUnwrap(rep.colorAt(x: 4, y: 4))
            if dark { XCTAssertLessThan(corner.brightnessComponent, 0.3, "dark, as it was shown") }
            else { XCTAssertGreaterThan(corner.brightnessComponent, 0.9) }
            if let png = rep.representation(using: .png, properties: [:]) {
                print("snapshot: \(try EditorSnapshotTests.write(png, name: "markup-overlay-export-\(dark ? "dark" : "light")").path)")
            }
        }
    }

    // MARK: Highlights

    func testHighlighterStrokesReadTheWordsUnderThemFromTheLayout() throws {
        let narrowStack = stack(narrow)
        let fox = rect(of: "quick brown fox", in: narrowStack).insetBy(dx: 2, dy: 0)
        let bold = rect(of: "Bold words", in: narrowStack).insetBy(dx: 2, dy: 0)
        let drawing = PKDrawing(strokes: [
            stroke([CGPoint(x: fox.minX, y: fox.midY), CGPoint(x: fox.maxX, y: fox.midY)], marker: true, width: 14),
            stroke([CGPoint(x: bold.minX, y: bold.midY), CGPoint(x: bold.maxX, y: bold.midY)], marker: true, width: 14),
            stroke([CGPoint(x: 10, y: fox.midY), CGPoint(x: 40, y: fox.midY)])   // a pen stroke is not a highlight
        ])
        let package = MarkupPackage.overlay(id: "overlay-2", notePath: "plan.md", text: Self.note, created: created)
        let found = OverlayHighlightExtractor.extract(package: package, ink: drawing, layout: narrowStack.ink, created: created)
        XCTAssertEqual(found.map(\.quote), ["quick brown fox", "Bold words"])
        XCTAssertEqual(found.first?.paragraphLabel, "¶3")
        XCTAssertEqual(found.first?.paragraphID, paragraphs[2].id)
        XCTAssertEqual(found.first?.notePath, "plan.md")
        XCTAssertFalse(found.contains { $0.quote.contains("*") }, "hidden Markdown is left out")
        // The Highlights page opens the note at the passage.
        XCTAssertEqual(AppModel.highlightRange(try XCTUnwrap(found.last), in: Self.note, path: "plan.md"),
                       (Self.note as NSString).range(of: "Bold words"))
    }

    /// A highlight across words in the exported PDF lets them show through, on the light page and
    /// the dark one (`MarkupInkLayers`), as the editor showed them (2026-11-20: the highlight's
    /// picture used to cover them).
    func testAHighlightLetsTheWordsUnderItShowThroughInTheExportedPDF() throws {
        let words = rect(of: "quick brown fox", in: stack(narrow))
        let yellow = Theme.markupHighlighter
        let color = NSColor(srgbRed: CGFloat((yellow >> 16) & 0xff) / 255, green: CGFloat((yellow >> 8) & 0xff) / 255,
                            blue: CGFloat(yellow & 0xff) / 255, alpha: 1)
        let highlight = PKStroke(ink: PKInk(.marker, color: color), path: PKStrokePath(controlPoints: (0...20).map { step in
            PKStrokePoint(location: CGPoint(x: words.minX + words.width * CGFloat(step) / 20, y: words.midY),
                          timeOffset: Double(step) * 0.02, size: CGSize(width: words.height * 1.2, height: words.height * 1.2),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }, creationDate: created))
        let frame = MarkupOverlayRender.frame(column: narrow, margin: 20, ink: .null, theme: theme)
        let scale: CGFloat = 3
        // The words on the exported page (pixels, y down).
        let box = CGRect(x: (frame.margin + words.minX) * scale, y: (frame.top + words.minY) * scale,
                         width: words.width * scale, height: words.height * scale).insetBy(dx: 2, dy: 2)
        for dark in [false, true] {
            func wordPixels(_ drawing: PKDrawing) throws -> Int {
                let (value, paragraphs) = overlay({ _ in drawing }, dark: dark)
                let data = try MarkupOverlayRender.pdf(text: Self.note, paragraphs: paragraphs, overlay: value, theme: theme)
                let page = try XCTUnwrap(PDFDocument(data: data)?.page(at: 0))
                let size = page.bounds(for: .mediaBox).size
                XCTAssertEqual(size.width, frame.width, accuracy: 0.5, "the page the box was measured on")
                let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                                         pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                         bytesPerRow: 0, bitsPerPixel: 0))
                let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep)?.cgContext)
                context.scaleBy(x: scale, y: scale)
                page.draw(with: .mediaBox, to: context)
                if !drawing.strokes.isEmpty, let png = rep.representation(using: .png, properties: [:]) {
                    print("snapshot: \(try EditorSnapshotTests.write(png, name: "highlighter-overlay-\(dark ? "dark" : "light")").path)")
                }
                // The words' ink: dark pixels on the light page, light ones on the dark page.
                var count = 0
                for y in Int(box.minY)..<Int(box.maxY) {
                    for x in Int(box.minX)..<Int(box.maxX) {
                        guard let brightness = rep.colorAt(x: x, y: y)?.brightnessComponent else { continue }
                        if dark ? brightness > 0.6 : brightness < 0.4 { count += 1 }
                    }
                }
                return count
            }
            let plain = try wordPixels(PKDrawing())
            let highlighted = try wordPixels(PKDrawing(strokes: [highlight]))
            print("HIGHLIGHT overlay \(dark ? "dark" : "light"): \(highlighted) of \(plain) word pixels show under the highlight")
            XCTAssertGreaterThan(plain, 100, "the words are there (\(dark ? "dark" : "light"))")
            XCTAssertGreaterThanOrEqual(Double(highlighted), Double(plain) * 0.8,
                                        "\(dark ? "dark" : "light"): \(highlighted) of \(plain) word pixels still show under the highlight")
        }
    }
}
