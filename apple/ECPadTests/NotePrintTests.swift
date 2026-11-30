import AppKit
import PDFKit
import PencilKit
import XCTest

/// Print… (2026-11-17; Eddie: “build a mode that allows me to print”): the note as the editor
/// shows it on the print system's paper: the PDF maker (`NotePrint`, pure, the editor's TextKit
/// stack), its pages and its ink (the app's way in: `NotePrintAppTests`). Nothing here prints.
/// Temp folders only; page snapshots in `apple/build/snapshots/print-*.png`.
@MainActor
final class NotePrintTests: XCTestCase {
    private var windows: [NSWindow] = []
    private var folders: [URL] = []

    override func tearDown() {
        windows.forEach { $0.close() }
        windows = []
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        folders = []
        super.tearDown()
    }

    private let theme = Theme.standard

    static let typical = """
    # Orchard report

    The pickers came early this year, and the **pears** were *ready* a week before the apples.

    ## What we picked

    - Pears from the old trees behind the barn
    - Apples from the new rows by the road
    - [ ] Quinces, if the frost holds off

    > The best fruit is always on the branch you can't reach.

    ```
    total = pears + apples
    print(total)
    ```

    | Fruit | Crates | Picked |
    | --- | --- | --- |
    | Pears | 42 | Early September |
    | Apples | 67 | Late September |

    Use `cider press` settings from last year, and keep the yard clear for the trucks.
    """

    /// A paragraph of about three lines in the print column, numbered.
    static func paragraph(_ number: Int) -> String {
        String(format: "Paragraph %03d ", number)
            + "starts the morning with the orchard gate, the ladders, the crates stacked by the barn and the long list of rows still to pick before the weather turns cold again."
    }

    static func long(_ count: Int) -> String {
        "# A long note\n\n" + (1...count).map(paragraph).joined(separator: "\n\n")
    }

    private func job(_ text: String, paper: NotePrint.Paper = .letter, ink: [HandwritingInk.Source] = [],
                     imageFolder: URL? = nil, title: String = "Orchard report") -> NotePrint.Job {
        NotePrint.Job(title: title, text: text, typography: TypographyPreferences(), imageFolder: imageFolder, ink: ink, paper: paper)
    }

    private func document(_ job: NotePrint.Job) throws -> PDFDocument {
        try XCTUnwrap(PDFDocument(data: try NotePrint.pdf(job)))
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ec-print-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        folders.append(url)
        return url
    }

    /// A page drawn into a bitmap `scale` pixels per point, over black (so an unpainted page shows).
    private struct Bitmap {
        let width: Int, height: Int, scale: CGFloat
        let bytes: [UInt8]

        /// The pixel at `point` (page points, y down from the top).
        func color(at point: CGPoint) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
            let x = min(max(Int(point.x * scale), 0), width - 1), y = min(max(Int(point.y * scale), 0), height - 1)
            let i = (y * width + x) * 4
            return (CGFloat(bytes[i]) / 255, CGFloat(bytes[i + 1]) / 255, CGFloat(bytes[i + 2]) / 255)
        }

        /// Pixels in `rect` (page points) that `matches`.
        func count(in rect: CGRect, _ matches: ((r: CGFloat, g: CGFloat, b: CGFloat)) -> Bool) -> Int {
            var found = 0
            var y = rect.minY
            while y < rect.maxY {
                var x = rect.minX
                while x < rect.maxX {
                    if matches(color(at: CGPoint(x: x, y: y))) { found += 1 }
                    x += 1 / scale
                }
                y += 1 / scale
            }
            return found
        }
    }

    private func bitmap(_ page: PDFPage, scale: CGFloat = 2) throws -> (Bitmap, CGImage) {
        let box = page.bounds(for: .mediaBox)
        let width = Int(box.width * scale), height = Int(box.height * scale)
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: context)
        let image = try XCTUnwrap(context.makeImage())
        let data = try XCTUnwrap(context.data)
        let bytes = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height * 4))
        return (Bitmap(width: width, height: height, scale: scale, bytes: bytes), image)
    }

    @discardableResult
    private func snapshot(_ image: CGImage, _ name: String) throws -> URL {
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        let url = try EditorSnapshotTests.write(png, name: name)
        print("snapshot: \(url.path)")
        return url
    }

    /// A PNG picture `size` pixels, one colour.
    private func picture(_ size: CGSize, in folder: URL, name: String = "barn.png") throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.55, blue: 0.3, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage())).representation(using: .png, properties: [:]))
        try png.write(to: folder.appendingPathComponent(name))
    }

    // MARK: Paper and pages

    /// Each page is the paper passed in (Letter, A4, a printer's own), whatever the note.
    func testThePageIsThePaper() throws {
        for paper in [NotePrint.Paper.letter, .a4, NotePrint.Paper(size: CGSize(width: 500, height: 700))] {
            let pdf = try document(job(Self.long(40), paper: paper))
            XCTAssertGreaterThan(pdf.pageCount, 1)
            for index in 0..<pdf.pageCount {
                XCTAssertEqual(try XCTUnwrap(pdf.page(at: index)).bounds(for: .mediaBox).size, paper.size)
            }
        }
        XCTAssertEqual(NotePrint.Paper.usual(region: "US"), .letter)
        XCTAssertEqual(NotePrint.Paper.usual(region: "CA"), .letter)
        XCTAssertEqual(NotePrint.Paper.usual(region: "GB"), .a4)
        XCTAssertEqual(NotePrint.Paper.usual(region: "DE"), .a4)
        XCTAssertEqual(NotePrint.Paper.usual(region: nil), .a4)
    }

    /// The column: the writer's measure centred on the paper, the printable width when narrower,
    /// at least `printMargin` from every edge and clear of what the printer can't reach.
    func testTheColumnIsTheMeasureCentredInsideTheMargins() {
        var wide = TypographyPreferences()
        wide.lineWidth = .narrow
        let narrow = Theme.standard.with(wide)
        let (frame, column) = NotePrint.frame(paper: NotePrint.Paper(size: CGSize(width: 842, height: 595)), theme: narrow)
        XCTAssertEqual(column, narrow.editorMeasure, "a landscape sheet: the measure")
        XCTAssertEqual(frame.margin, ((842 - column) / 2).rounded(), "centred")
        let (letter, letterColumn) = NotePrint.frame(paper: .letter, theme: theme)
        XCTAssertEqual(letterColumn, 612 - 2 * theme.printMargin, "Letter is narrower than the measure")
        XCTAssertEqual(letter.margin, theme.printMargin)
        XCTAssertEqual(letter.top, theme.printMargin)
        XCTAssertEqual(letter.textHeight, 792 - 2 * theme.printMargin)
        let reach = NotePrint.Paper(size: CGSize(width: 612, height: 792), printable: CGRect(x: 80, y: 70, width: 452, height: 652))
        let (tight, tightColumn) = NotePrint.frame(paper: reach, theme: theme)
        XCTAssertGreaterThanOrEqual(tight.margin, 80)
        XCTAssertLessThanOrEqual(tight.margin + tightColumn, 532)
        XCTAssertEqual(tight.top, 70)
        XCTAssertEqual(tight.bottom, 70)
    }

    /// Folded quotes print as Share / Save PDF to… draw them: the note is laid out afresh, so a
    /// “Supporting excerpts” or “Full transcript” block is folded as on opening (its label only),
    /// whatever the editor shows now.
    func testFoldedExcerptsPrintFoldedAsOnOpening() throws {
        let note = "# Session\n\nWhat we talked about.\n\n**Supporting excerpts**\n\n> The orchard quote nobody should see.\n\nAfter the excerpts."
        let text = try XCTUnwrap(try document(job(note)).string)
        XCTAssertTrue(text.contains("Supporting excerpts"))
        XCTAssertTrue(text.contains("After the excerpts"))
        XCTAssertFalse(text.contains("orchard quote"), "folded")
    }

    /// A short note is one page; a long one is many, and every paragraph's words are printed
    /// once, in order (read back from the PDF's text).
    func testEveryParagraphIsPrintedOnceInOrder() throws {
        let short = try document(job(Self.paragraph(1)))
        XCTAssertEqual(short.pageCount, 1)
        XCTAssertTrue(short.string?.contains("Paragraph 001") == true)

        let count = 260
        let pdf = try document(job(Self.long(count)))
        XCTAssertGreaterThanOrEqual(pdf.pageCount, 20, "about thirty pages")
        var numbers: [Int] = []
        let pattern = try NSRegularExpression(pattern: #"Paragraph\s+(\d{3})"#)
        for index in 0..<pdf.pageCount {
            let text = try XCTUnwrap(pdf.page(at: index)?.string)
            for match in pattern.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) {
                numbers.append(Int((text as NSString).substring(with: match.range(at: 1))) ?? 0)
            }
            XCTAssertFalse(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "page \(index + 1) has words")
        }
        XCTAssertEqual(numbers, Array(1...count), "each paragraph once, in order")
    }

    /// The editor's Markdown stays hidden on paper: no `#`, `*` or backtick in the printed text
    /// of a note with headings, emphasis and code; its words are there.
    func testNoMarkdownIsPrinted() throws {
        let note = """
        # Harvest plan

        The **first** crates go to the *market* on Saturday, and `crates.count` must be checked.

        ## Second heading

        More words with ***both*** kinds and a [link](https://example.com) at the end.
        """
        let text = try XCTUnwrap(try document(job(note)).string)
        for word in ["Harvest plan", "first", "market", "crates.count", "Second heading", "both", "link"] {
            XCTAssertTrue(text.contains(word), word)
        }
        for marker in ["#", "*", "`", "](", "https://"] {
            XCTAssertFalse(text.contains(marker), "\(marker) in \(text)")
        }
    }

    /// Where a table and a picture are drawn: their lines, their grid, their picture.
    private func drawnBands(_ stack: MarkupOverlayRender.Stack) -> [CGRect] {
        let layout = stack.layout, storage = stack.storage
        var bands: [CGRect] = []
        func band(_ range: NSRange, _ drawn: CGRect?) {
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            bands.append(layout.boundingRect(forGlyphRange: glyphs, in: stack.container).union(drawn ?? .null))
        }
        var seen = Set<Int>()
        let all = NSRange(location: 0, length: storage.length)
        storage.enumerateAttribute(.mdTable, in: all, options: []) { value, range, _ in
            guard let block = value as? TableBlock, let whole = layout.tableRange(at: range.location),
                  seen.insert(whole.location).inserted else { return }
            band(whole, layout.tableRect(for: whole, block: block))
        }
        storage.enumerateAttribute(.mdImage, in: all, options: []) { value, range, _ in
            guard let block = value as? ImageBlock, let whole = layout.imageRange(at: range.location),
                  seen.insert(whole.location).inserted else { return }
            band(whole, layout.imageRect(for: whole, block: block))
        }
        return bands
    }

    /// Pages are cut between lines, never through a table or a picture: the note is printed with
    /// more and more lines before them, and no cut ever falls inside one (some would have).
    func testATableAndAPictureAreNeverCutAcrossPages() throws {
        let folder = try temporaryDirectory()
        try picture(CGSize(width: 900, height: 600), in: folder)
        let table = "| Row | Fruit | Crates |\n| --- | --- | --- |\n" + (1...8).map { "| \($0) | Pears | \($0 * 3) |" }.joined(separator: "\n")
        let print = Theme.standard.with(TypographyPreferences())
        let (frame, column) = NotePrint.frame(paper: .letter, theme: print)
        var straddled = 0
        for filler in stride(from: 8, through: 30, by: 1) {
            let lines = (1...filler).map { "Line \($0) of the filler." }.joined(separator: "\n\n")
            let note = "\(lines)\n\n\(table)\n\n![The barn](barn.png)\n\n" + lines
            let stack = MarkupOverlayRender.Stack(text: note, theme: print, width: column, imageFolder: folder, pictureScale: 2)
            let keep = drawnBands(stack)
            XCTAssertEqual(keep.count, 2, "the table and the picture")
            let pages = NotePrint.pages(stack, ink: [], textHeight: frame.textHeight)
            XCTAssertGreaterThan(pages.count, 1)
            for page in pages {
                XCTAssertLessThanOrEqual(page.height, frame.textHeight + 0.5, "fits the page")
            }
            for cut in pages.dropLast().map(\.bottom) {
                for band in keep {
                    XCTAssertFalse(band.minY + 0.5 < cut && cut < band.maxY - 0.5, "filler \(filler): cut at \(cut) through \(band)")
                }
            }
            // The first page's own end would have cut one of them.
            let naive = pages[0].top + frame.textHeight
            if keep.contains(where: { $0.minY < naive && naive < $0.maxY }) { straddled += 1 }
        }
        XCTAssertGreaterThan(straddled, 3, "the test reached the cases that matter")
    }

    /// A heading is never left alone at a page's foot, and a cut goes round a stroke of ink when
    /// one fits; a band taller than a page is cut where the page ends.
    func testCutsKeepAHeadingWithItsTextAndInkWhole() {
        func lines(_ count: Int, heading: Int? = nil, blank: Set<Int> = []) -> [NotePrint.Line] {
            (0..<count).map { NotePrint.Line(top: CGFloat($0) * 20, bottom: CGFloat($0 + 1) * 20, heading: $0 == heading, blank: blank.contains($0)) }
        }
        // 10 lines a page; line 9 a heading: the cut goes above it.
        XCTAssertEqual(NotePrint.pages(lines: lines(15, heading: 9), ink: [], textHeight: 200).map(\.bottom).first, 180)
        // A blank line after the heading changes nothing.
        XCTAssertEqual(NotePrint.pages(lines: lines(15, heading: 8, blank: [9]), ink: [], textHeight: 200).map(\.bottom).first, 160)
        // No heading: the page is full.
        XCTAssertEqual(NotePrint.pages(lines: lines(15), ink: [], textHeight: 200).map(\.bottom).first, 200)
        // A stroke across 190–215: the cut goes above it.
        XCTAssertEqual(NotePrint.pages(lines: lines(15), ink: [CGRect(x: 0, y: 190, width: 40, height: 25)], textHeight: 200)
            .map(\.bottom).first, 180)
        // A page never starts or ends on an empty line: the one between is on neither.
        let around = NotePrint.pages(lines: lines(15, blank: [10]), ink: [], textHeight: 200)
        XCTAssertEqual(around.first?.bottom, 200)
        XCTAssertEqual(around[1].top, 220)
        // Unless there is ink on it.
        let inked = NotePrint.pages(lines: lines(15, blank: [10]), ink: [CGRect(x: 0, y: 204, width: 40, height: 10)], textHeight: 200)
        XCTAssertEqual(inked.first?.bottom, 200)
        XCTAssertEqual(inked[1].top, 200, "the inked line starts the next page")
        // One tall band (a picture of 500): cut where the page ends.
        let tall = [NotePrint.Line(top: 0, bottom: 500)]
        XCTAssertEqual(NotePrint.pages(lines: tall, ink: [], textHeight: 200).count, 3)
    }

    // MARK: How it looks

    /// Always light: a white page with dark words, even when the app shows dark.
    func testADarkAppStillPrintsAWhitePage() throws {
        var pdf: PDFDocument?
        try XCTUnwrap(NSAppearance(named: .darkAqua)).performAsCurrentDrawingAppearance {
            pdf = try? document(job(Self.typical))
        }
        let page = try XCTUnwrap(pdf?.page(at: 0))
        let (bitmap, image) = try bitmap(page)
        let corner = bitmap.color(at: CGPoint(x: 6, y: 6))
        XCTAssertGreaterThan(min(corner.r, corner.g, corner.b), 0.98, "white paper")
        let text = bitmap.count(in: CGRect(x: theme.printMargin, y: theme.printMargin, width: 400, height: 40)) { max($0.r, $0.g, $0.b) < 0.3 }
        XCTAssertGreaterThan(text, 50, "the title is dark on it")
        try snapshot(image, "print-typical")
        XCTAssertEqual(pdf?.pageCount, 2)
        XCTAssertTrue(pdf?.page(at: 1)?.string?.contains("cider press") == true, "the last paragraph, after the table, on page 2")
    }

    /// The note's handwriting and its markup ink both print, where they sit on the note.
    func testHandwritingAndMarkupInkArePrintedWhereTheySit() throws {
        let text = Self.typical
        let paragraphs = HandwritingInk.paragraphs(text)
        let print = Theme.standard.with(TypographyPreferences())
        let (frame, column) = NotePrint.frame(paper: .letter, theme: print)
        // Anchored on the editor's own layout at a different width, as the app holds them.
        let editor = EditorController()
        let scroll = editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        windows.append(window)
        editor.load(text, editable: true)
        let manager = try XCTUnwrap(editor.markdownLayout)
        let layout = MarkupInkLayout(layout: manager, container: try XCTUnwrap(manager.textContainers.first))
        layout.ensureLayout()
        func stroke(_ y: CGFloat, color: NSColor) -> PKDrawing {
            let points = stride(from: 10.0, through: 160.0, by: 10).enumerated().map { index, x in
                PKStrokePoint(location: CGPoint(x: x, y: y), timeOffset: Double(index) * 0.02, size: CGSize(width: 6, height: 6),
                              opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
            }
            return PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: color), path: PKStrokePath(controlPoints: points, creationDate: Date()))])
        }
        let second = layout.usedLine(of: paragraphs[1].location + 4)
        let quote = layout.usedLine(of: (text as NSString).range(of: "best fruit").location)
        let handwriting = HandwritingInk.anchor(stroke(second.midY, color: NSColor(red: 1, green: 0, blue: 0, alpha: 1)),
                                                paragraphs: paragraphs, layout: layout)
        let markup = HandwritingInk.anchor(stroke(quote.midY, color: NSColor(red: 0, green: 0, blue: 1, alpha: 1)),
                                           paragraphs: paragraphs, layout: layout)
        XCTAssertFalse(handwriting.isEmpty || markup.isEmpty)
        let sources = handwriting.sources + markup.sources

        // Where each lands in the printed column.
        let stack = MarkupOverlayRender.Stack(text: text, theme: print, width: column)
        let placed = NotePrint.placedInk(sources, on: stack).strokes.map(\.renderBounds)
        XCTAssertEqual(placed.count, 2)
        let printed = try document(job(text, ink: sources))
        let page = try XCTUnwrap(printed.page(at: 0))
        let (bitmap, image) = try bitmap(page)
        try snapshot(image, "print-ink")
        let red = placed[0].offsetBy(dx: frame.margin, dy: frame.top - 0)
        let blue = placed[1].offsetBy(dx: frame.margin, dy: frame.top - 0)
        XCTAssertGreaterThan(bitmap.count(in: red) { $0.r > 0.7 && $0.g < 0.35 && $0.b < 0.35 }, 40, "the handwriting at \(red)")
        XCTAssertGreaterThan(bitmap.count(in: blue) { $0.b > 0.7 && $0.r < 0.35 && $0.g < 0.35 }, 40, "the markup at \(blue)")
        XCTAssertEqual(bitmap.count(in: CGRect(x: 0, y: 0, width: 612, height: 792)) { $0.r > 0.7 && $0.g < 0.35 && $0.b < 0.35 },
                       bitmap.count(in: red.insetBy(dx: -4, dy: -4)) { $0.r > 0.7 && $0.g < 0.35 && $0.b < 0.35 },
                       "no red anywhere else")
    }

    /// Pictures print (decoded at print resolution as the page is drawn), never their grey box.
    func testAPictureIsPrintedNotItsPlaceholder() throws {
        let folder = try temporaryDirectory()
        try picture(CGSize(width: 1200, height: 800), in: folder)
        let pdf = try document(job("# Barn\n\n![The barn](barn.png)\n\nAfter the picture.", imageFolder: folder))
        let (bitmap, _) = try bitmap(try XCTUnwrap(pdf.page(at: 0)))
        let green = bitmap.count(in: CGRect(x: 0, y: 0, width: 612, height: 792)) { $0.g > 0.45 && $0.r < 0.3 && $0.b < 0.4 }
        XCTAssertGreaterThan(green, 20_000, "the picture's own pixels")
    }

    /// Page 2 of a long note (snapshot to look at).
    func testLongNoteSecondPageSnapshot() throws {
        let pdf = try document(job(Self.long(80)))
        XCTAssertGreaterThan(pdf.pageCount, 2)
        let (bitmap, image) = try bitmap(try XCTUnwrap(pdf.page(at: 1)))
        try snapshot(image, "print-long-page2")
        let top = bitmap.count(in: CGRect(x: theme.printMargin, y: theme.printMargin, width: 300, height: 30)) { max($0.r, $0.g, $0.b) < 0.3 }
        XCTAssertGreaterThan(top, 20, "page 2 starts with words at its top margin, not an empty line")
    }
}
