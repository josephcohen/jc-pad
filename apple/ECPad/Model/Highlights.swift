import CryptoKit
import Foundation
import PDFKit
import PencilKit
import Vision

/// A passage the writer marked with Pencil's highlighter in Mark Up on a note, on an imported
/// PDF or in a book, or a selection's Highlight in any note (2026-11-12, `NoteHighlights`). Kept
/// in the library's `.ecpad/highlights/` (synced, one file per package); every write there
/// (`HighlightStore.write`) is also reported to the app, which saves what this device marked as
/// Markdown in the `Highlights/` folder (`HighlightNotes`, 2026-11-12): one note per source,
/// appended to, never rewritten. Neither the passages nor those notes are read by Library AI,
/// Insights, Personal OS or any other request, with one exception: a project's AI Doc request
/// reads that project's highlights (`ProjectSynthesisEngine.highlightsBlock`).
struct Highlight: Codable, Equatable, Sendable, Identifiable {
    /// Stable for the same passage of the same package (`makeID`), so a re-save finds it again.
    var id: String
    var packageID: String
    /// The note a note copy was made from (library path); nil for an imported document.
    var notePath: String?
    /// An imported document's title; nil for a note copy.
    var documentTitle: String?
    /// The page of the package's PDF, from 0.
    var page: Int
    /// A note copy's numbered paragraph ("¶3") and its id (`MarginParagraph.id`).
    var paragraphLabel: String?
    var paragraphID: String?
    var quote: String
    var created: Date
    /// A book's passage (2026-11-11, `BookState.mirroredHighlights`): the book, where it was last
    /// opened from, its chapter and its anchor in the text. Optional, so older builds decode it
    /// (they show it as a PDF they can no longer find).
    var bookID: String? = nil
    var bookPath: String? = nil
    var chapter: String? = nil
    /// Where the passage is in its text: a book's chapter, or (2026-11-12) a note's raw Markdown
    /// for a selection's highlight (spine 0). Stored under `bookAnchor`, the key builds 133 and
    /// later already keep when they rewrite the file; a build that drops it leaves the quote,
    /// which still finds the words (`NoteHighlights.resolve`).
    var anchor: BookTextAnchor? = nil

    private enum CodingKeys: String, CodingKey {
        case id, packageID, notePath, documentTitle, page, paragraphLabel, paragraphID, quote, created, bookID, bookPath, chapter
        case anchor = "bookAnchor"
    }

    var isDocument: Bool { notePath == nil }
    var isBook: Bool { bookID != nil }
    /// A selection's highlight in a note: kept in the note's own package (`note-…`), drawn in the
    /// editor behind its words.
    var isNoteSelection: Bool { notePath != nil && packageID.hasPrefix(NoteHighlights.packagePrefix) }

    static func makeID(packageID: String, page: Int, quote: String) -> String {
        let digest = SHA256.hash(data: Data("\(packageID)\u{0}\(page)\u{0}\(quote)".utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: Strokes and geometry

/// One highlighter stroke in its page's Pencil space (pixels, y down; `MarkupExport`): the
/// centre line and half the tip's width.
struct HighlightStroke: Equatable, Sendable {
    var points: [CGPoint]
    var halfWidth: CGFloat

    /// The highlighter (marker) strokes of one page's ink; pen, pencil and the rest are not highlights.
    static func markers(in drawing: PKDrawing) -> [HighlightStroke] {
        drawing.strokes.compactMap { stroke in
            guard stroke.ink.inkType == .marker else { return nil }
            var points: [CGPoint] = []
            var width: CGFloat = 0
            for point in stroke.path.interpolatedPoints(by: .distance(4)) {
                points.append(point.location.applying(stroke.transform))
                width = max(width, min(point.size.width, point.size.height))
            }
            guard !points.isEmpty else { return nil }
            return HighlightStroke(points: points, halfWidth: max(width, 1) / 2)
        }
    }
}

/// Pencil page space → PDF page space. Pure.
enum HighlightGeometry {
    /// A point of the page's Pencil space (`pencilSize` pixels, y down) in the displayed page's points.
    static func displayPoint(_ point: CGPoint, pencilSize: CGSize, displaySize: CGSize) -> CGPoint {
        guard pencilSize.width > 0, pencilSize.height > 0 else { return point }
        return CGPoint(x: point.x * displaySize.width / pencilSize.width,
                       y: point.y * displaySize.height / pencilSize.height)
    }

    /// A point of the displayed page (points, y down, the page turned by `rotation`) in PDF page
    /// space, for a media box (x0, y0, W, H).
    static func pdfPoint(_ display: CGPoint, mediaBox box: CGRect, rotation: Int) -> CGPoint {
        let (u, v) = (display.x, display.y)
        switch ((rotation % 360) + 360) % 360 {
        case 90: return CGPoint(x: box.minX + v, y: box.minY + u)
        case 180: return CGPoint(x: box.minX + box.width - u, y: box.minY + v)
        case 270: return CGPoint(x: box.minX + box.width - v, y: box.minY + box.height - u)
        default: return CGPoint(x: box.minX + u, y: box.minY + box.height - v)
        }
    }
}

// MARK: Text under the strokes

/// How strokes become passages, and a passage's words. Pure and tested (`HighlightsTests`).
enum HighlightText {
    /// Passages in reading order from each stroke's span of characters (PDFKit's character
    /// indexes): spans that overlap, touch (only spacing between, `isBlank`) or sit on
    /// consecutive lines (`lines(a, b)`: how many lines characters a through b take) become one.
    static func passages(_ spans: [ClosedRange<Int>], lines: (Int, Int) -> Int,
                         isBlank: (Range<Int>) -> Bool) -> [ClosedRange<Int>] {
        var result: [ClosedRange<Int>] = []
        for span in spans.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            guard let last = result.last else { result.append(span); continue }
            let touches = span.lowerBound <= last.upperBound + 1
                || isBlank((last.upperBound + 1)..<span.lowerBound)
            if touches || lines(last.upperBound, span.lowerBound) == 2 {
                result[result.count - 1] = last.lowerBound...max(last.upperBound, span.upperBound)
            } else {
                result.append(span)
            }
        }
        return result
    }

    /// Marks where one printed line ends and the next begins (`clean` joins or spaces it).
    static let lineBreak = "\u{2028}"

    /// An editor-styled page's lines without the Markdown it keeps as invisible text (a list's
    /// `- ` / `- [ ] ` before its drawn bullet or box, code fence lines). Pure.
    static func withoutHiddenMarkup(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: "(^|\\u2028)[ \\t]*```[^\\u2028]*", with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: "(^|\\u2028)[ \\t]*[-*+][ \\t]+(\\[[ xX]\\][ \\t]+)?", with: "$1",
                                         options: .regularExpression)
        return text
    }

    /// A passage's words from its printed lines: a word hyphenated across lines is joined,
    /// whitespace collapses, "¶N" labels never appear. Pure.
    static func clean(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: "(\\p{L})-[ \\t\\u2028]*\\u2028[ \\t\\u2028]*(\\p{Ll})", with: "$1$2",
                                            options: .regularExpression)
        text = text.replacingOccurrences(of: "¶\\s*\\d+", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "[\\s\\u2028]+", with: " ", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Highlights from a package's ink: each page's marker strokes over the package's own PDF.
/// Synchronous PDFKit work: call it off the main actor.
enum HighlightExtractor {
    static func extract(package: MarkupPackage, pdf: PDFDocument, strokes: [Int: [HighlightStroke]],
                        created: Date) -> [Highlight] {
        let placements = package.isDocument ? [] : MarkupDocument.layout(package)
        var result: [Highlight] = []
        for pageIndex in strokes.keys.sorted() {
            guard let marks = strokes[pageIndex], !marks.isEmpty, let page = pdf.page(at: pageIndex) else { continue }
            let column = package.isDocument ? nil : MarkupDocument.bodyColumn(for: package)
            let spans = marks.compactMap { span(of: $0, on: page, bodyColumn: column) }
            let passages = HighlightText.passages(spans, lines: { lines(page, $0...$1) }, isBlank: { range in
                range.isEmpty || (text(page, range.lowerBound...(range.upperBound - 1)) ?? "").allSatisfy(\.isWhitespace)
            })
            for passage in passages {
                guard let raw = lineText(page, passage) else { continue }
                let quote = HighlightText.clean(package.page == nil ? raw : HighlightText.withoutHiddenMarkup(raw))
                guard !quote.isEmpty else { continue }
                let anchor = page.characterBounds(at: passage.lowerBound)
                let paragraph = MarkupDocument.paragraph(at: CGPoint(x: anchor.midX, y: anchor.midY), page: pageIndex, in: placements)
                result.append(Highlight(id: Highlight.makeID(packageID: package.id, page: pageIndex, quote: quote),
                                        packageID: package.id,
                                        notePath: package.isDocument ? nil : package.notePath,
                                        documentTitle: package.isDocument ? package.displayTitle : nil,
                                        page: pageIndex, paragraphLabel: paragraph?.label, paragraphID: paragraph?.id,
                                        quote: quote, created: created))
            }
            // Fallback for scanned / image-only PDFs with no selectable text layer: run on-device
            // Vision OCR over the highlighted stroke regions so Pencil highlights still extract.
            if passages.isEmpty, package.isDocument, (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                for quote in ocrQuotes(for: marks, on: page, bodyColumn: column) {
                    result.append(Highlight(id: Highlight.makeID(packageID: package.id, page: pageIndex, quote: quote),
                                            packageID: package.id,
                                            notePath: nil,
                                            documentTitle: package.displayTitle,
                                            page: pageIndex, paragraphLabel: nil, paragraphID: nil,
                                            quote: quote, created: created))
                }
            }
        }
        return result
    }

    /// The characters under one stroke (indexes of the page's text, as `selection(for: NSRange)`
    /// takes them), nil over blank paper. The stroke's centre line is read in short pieces, each
    /// a thin band of `band` points horizontally and up to ~4.5 pt vertically (proportional to the
    /// highlighter tip), so a slightly off-center Pencil stroke still catches the line cleanly
    /// without grabbing adjacent lines. A note copy is read only in its body column
    /// (`MarkupDocument.bodyColumn(for:)`), never "¶N".
    static func span(of stroke: HighlightStroke, on page: PDFPage, bodyColumn: CGRect?, band: CGFloat = 2) -> ClosedRange<Int>? {
        let display = MarkupExport.displaySize(of: page)
        let pencil = MarkupExport.pixelSize(forPoints: display)
        let box = page.bounds(for: .mediaBox)
        let pdfHalfWidth = stroke.halfWidth * display.height / max(pencil.height, 1)
        // Probe up to 65% of the highlighter's half-width (capped at 6.5 pt) so a naturally drawn
        // Pencil highlight slightly above or below a line's midline still hits the glyphs; if a
        // horizontal segment happens to touch two tightly-spaced lines, keep only the line closest
        // to the stroke's centerline.
        let verticalBand = max(band, min(pdfHalfWidth * 0.65, 6.5))
        let line = stroke.points.map {
            HighlightGeometry.pdfPoint(HighlightGeometry.displayPoint($0, pencilSize: pencil, displaySize: display),
                                       mediaBox: box, rotation: page.rotation)
        }
        var low = Int.max, high = Int.min
        for (start, end) in zip(line, line.dropFirst().isEmpty ? line[...] : line.dropFirst()) {
            var rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                              width: abs(end.x - start.x), height: abs(end.y - start.y)).insetBy(dx: -band, dy: -verticalBand)
            if let bodyColumn { rect = rect.intersection(bodyColumn) }
            guard !rect.isEmpty, let found = page.selection(for: rect) else { continue }
            let chosen: PDFSelection
            let lineSelections = found.selectionsByLine()
            if lineSelections.count > 1, abs(end.y - start.y) <= max(abs(end.x - start.x), 4) {
                let segMidY = (start.y + end.y) / 2
                chosen = lineSelections.min { abs($0.bounds(for: page).midY - segMidY) < abs($1.bounds(for: page).midY - segMidY) } ?? found
            } else {
                chosen = found
            }
            for index in 0..<chosen.numberOfTextRanges(on: page) {
                let range = chosen.range(at: index, on: page)
                guard range.location != NSNotFound, range.length > 0,
                      page.selection(for: range)?.string?.contains(where: { !$0.isWhitespace }) == true else { continue }
                low = min(low, range.location)
                high = max(high, NSMaxRange(range) - 1)
            }
        }
        return low <= high ? low...high : nil
    }

    /// On-device Vision OCR over highlighted regions of a rasterized/scanned PDF page.
    static func ocrQuotes(for marks: [HighlightStroke], on page: PDFPage, bodyColumn: CGRect?) -> [String] {
        let display = MarkupExport.displaySize(of: page)
        let pencil = MarkupExport.pixelSize(forPoints: display)
        let box = page.bounds(for: .mediaBox)
        guard display.width > 0, display.height > 0, pencil.width > 0, pencil.height > 0 else { return [] }
        // Build PDF-space bounding rects per stroke, then merge overlapping/touching strokes.
        let scale = display.height / pencil.height
        var rects: [CGRect] = marks.compactMap { stroke in
            let pts = stroke.points.map {
                HighlightGeometry.pdfPoint(HighlightGeometry.displayPoint($0, pencilSize: pencil, displaySize: display),
                                           mediaBox: box, rotation: page.rotation)
            }
            guard let first = pts.first else { return nil }
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for p in pts.dropFirst() {
                minX = min(minX, p.x); maxX = max(maxX, p.x)
                minY = min(minY, p.y); maxY = max(maxY, p.y)
            }
            let pad = max(stroke.halfWidth * scale, 8)
            var rect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
                .insetBy(dx: -pad * 0.5, dy: -pad * 1.1)
                .intersection(box)
            if let bodyColumn { rect = rect.intersection(bodyColumn) }
            return rect.width >= 4 && rect.height >= 4 ? rect : nil
        }
        guard !rects.isEmpty else { return [] }
        // Sort top-to-bottom (higher Y first in PDF space), then left-to-right; merge nearby rects.
        rects.sort { abs($0.midY - $1.midY) > 6 ? $0.midY > $1.midY : $0.minX < $1.minX }
        var merged: [CGRect] = []
        for rect in rects {
            if let last = merged.last, last.insetBy(dx: -8, dy: -8).intersects(rect) {
                merged[merged.count - 1] = last.union(rect)
            } else {
                merged.append(rect)
            }
        }
        let renderScale: CGFloat = 2.5
        var quotes: [String] = []
        for region in merged {
            let pxW = Int((region.width * renderScale).rounded())
            let pxH = Int((region.height * renderScale).rounded())
            guard pxW >= 8, pxH >= 8, pxW <= 4096, pxH <= 4096,
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(data: nil, width: pxW, height: pxH, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { continue }
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: pxW, height: pxH))
            ctx.scaleBy(x: renderScale, y: renderScale)
            ctx.translateBy(x: -region.minX, y: -region.minY)
            page.draw(with: .mediaBox, to: ctx)
            guard let image = ctx.makeImage() else { continue }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            guard (try? handler.perform([request])) != nil,
                  let observations = request.results, !observations.isEmpty else { continue }
            let ordered = observations.sorted { a, b in
                if abs(a.boundingBox.midY - b.boundingBox.midY) > 0.03 { return a.boundingBox.midY > b.boundingBox.midY }
                return a.boundingBox.minX < b.boundingBox.minX
            }
            let raw = ordered.compactMap { $0.topCandidates(1).first?.string }.joined(separator: HighlightText.lineBreak)
            let cleaned = HighlightText.clean(raw)
            if !cleaned.isEmpty { quotes.append(cleaned) }
        }
        return quotes
    }

    private static func selection(_ page: PDFPage, _ range: ClosedRange<Int>) -> PDFSelection? {
        page.selection(for: NSRange(location: range.lowerBound, length: range.count))
    }

    private static func text(_ page: PDFPage, _ range: ClosedRange<Int>) -> String? {
        selection(page, range)?.string
    }

    private static func lines(_ page: PDFPage, _ range: ClosedRange<Int>) -> Int {
        selection(page, range)?.selectionsByLine().count ?? 0
    }

    /// The passage line by line, each printed line break marked (`HighlightText.lineBreak`).
    private static func lineText(_ page: PDFPage, _ range: ClosedRange<Int>) -> String? {
        guard let selection = selection(page, range) else { return nil }
        let lines = selection.selectionsByLine().compactMap(\.string)
        return lines.isEmpty ? selection.string : lines.joined(separator: HighlightText.lineBreak)
    }
}

/// Highlights from a note marked up on the live editor (2026-11-11): each marker stroke reads the
/// characters under it straight from the note's layout (the editor's own on screen), so there is
/// no PDF text to search: exact characters, hidden Markdown left out, the paragraph known.
enum OverlayHighlightExtractor {
    /// `ink` is the placed drawing in column space (`MarkupInkAnchoring.place`). Main actor on
    /// screen (the editor's layout manager), any thread offscreen.
    static func extract(package: MarkupPackage, ink: PKDrawing, layout: MarkupInkLayout, created: Date) -> [Highlight] {
        guard let storage = layout.layout.textStorage, storage.length > 0 else { return [] }
        let text = storage.string as NSString
        let spans: [ClosedRange<Int>] = HighlightStroke.markers(in: ink).compactMap { stroke in
            var low = Int.max, high = Int.min
            for point in stroke.points {
                guard let character = layout.character(under: point, band: max(2, stroke.halfWidth / 2)),
                      !isHidden(character, in: storage, text: text) else { continue }
                low = min(low, character)
                high = max(high, character)
            }
            return low <= high ? low...high : nil
        }
        let passages = HighlightText.passages(spans, lines: { layout.lineCount(from: $0, to: $1) }, isBlank: { range in
            range.isEmpty || text.substring(with: NSRange(location: range.lowerBound, length: range.count))
                .allSatisfy(\.isWhitespace)
        })
        return passages.compactMap { passage in
            var raw = ""
            for index in passage where !isHidden(index, in: storage, text: text) {
                raw += text.substring(with: NSRange(location: index, length: 1))
            }
            let quote = HighlightText.clean(raw)
            guard !quote.isEmpty else { return nil }
            let paragraph = package.paragraphs.last { $0.location <= passage.lowerBound }
            return Highlight(id: Highlight.makeID(packageID: package.id, page: 0, quote: quote), packageID: package.id,
                             notePath: package.notePath, documentTitle: nil, page: 0,
                             paragraphLabel: paragraph?.label, paragraphID: paragraph?.id, quote: quote, created: created)
        }
    }

    /// Markdown the editor hides (`**`, a heading's `#`, a list's `- `).
    private static func isHidden(_ index: Int, in storage: NSTextStorage, text: NSString) -> Bool {
        storage.attribute(.mdHidden, at: index, effectiveRange: nil) != nil
    }
}

// MARK: Storage

/// One package's highlights: `.ecpad/highlights/<package id>.json`. `removed` keeps a removed
/// highlight from coming back when the same ink is saved again.
struct HighlightFile: Codable, Equatable, Sendable {
    static let schema = 1
    var schema = Self.schema
    var packageID: String
    var highlights: [Highlight]
    var removed: [String] = []
}

/// One package's highlights as a write left them: the file before and after. What this device
/// persisted is `added`. A passage merely missing after a write is not a removal (the writer
/// may hold a stale copy); removals are the file's `removed` ids (and a book's `BookState.removed`).
struct HighlightWrite: Equatable, Sendable {
    var before: HighlightFile?
    var after: HighlightFile

    var packageID: String { after.packageID }

    /// Passages this write added, in the file's order.
    var added: [Highlight] {
        let old = Set(before?.highlights.map(\.id) ?? [])
        return after.highlights.filter { !old.contains($0.id) }
    }
}

enum HighlightStore {
    static let relativeFolder = ".ecpad/highlights"

    static func root(in library: URL) -> URL {
        library.appendingPathComponent(relativeFolder, isDirectory: true)
    }

    static func url(packageID: String, in root: URL) -> URL {
        root.appendingPathComponent("\(packageID).json")
    }

    /// The package's file; nil when there is none. Throws while it is still downloading.
    static func load(packageID: String, in root: URL,
                     isDataless: (URL) -> Bool = MaterializedFile.isDataless,
                     requestDownload: (URL) -> Void = MaterializedFile.requestDownload) throws -> HighlightFile? {
        let url = url(packageID: packageID, in: root)
        switch SharedLibraryFile.read(url, isDataless: isDataless, requestDownload: requestDownload) {
        case .missing: return nil
        case .downloading: throw SharedLibraryFileError.downloading
        case .available(let data): return try decode(data)
        }
    }

    /// Every readable file; files still in iCloud are asked for and skipped.
    static func all(in root: URL,
                    isDataless: (URL) -> Bool = MaterializedFile.isDataless,
                    requestDownload: (URL) -> Void = MaterializedFile.requestDownload) -> [HighlightFile] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.sorted().compactMap { name -> HighlightFile? in
            if name.hasPrefix("."), name.hasSuffix(".json.icloud") {
                requestDownload(root.appendingPathComponent(String(name.dropFirst().dropLast(".icloud".count))))
                return nil
            }
            guard name.hasSuffix(".json"), !name.hasPrefix(".") else { return nil }
            guard case .available(let data) = SharedLibraryFile.read(root.appendingPathComponent(name),
                                                                     isDataless: isDataless,
                                                                     requestDownload: requestDownload) else { return nil }
            return try? decode(data)
        }
    }

    /// What a save leaves: a document's highlights are replaced by what its ink shows now (its
    /// ink reopens); a note copy's are added to (its ink starts blank when reopened). Removed
    /// passages stay removed; a passage seen before keeps its first date. Pure.
    static func merged(_ existing: HighlightFile?, found: [Highlight], packageID: String, replacing: Bool) -> HighlightFile {
        let removed = Set(existing?.removed ?? [])
        let known = Dictionary((existing?.highlights ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        let fresh = found.filter { !removed.contains($0.id) && seen.insert($0.id).inserted }.map { found -> Highlight in
            var value = found
            if let earlier = known[found.id] { value.created = earlier.created }
            return value
        }
        let kept = replacing ? [] : (existing?.highlights ?? []).filter { !seen.contains($0.id) }
        return HighlightFile(packageID: packageID, highlights: kept + fresh, removed: existing?.removed ?? [])
    }

    /// Records what a save found; writes nothing when there was no file and nothing was found
    /// or nothing changed (nil).
    @discardableResult
    static func record(_ found: [Highlight], packageID: String, replacing: Bool, in root: URL) throws -> HighlightWrite? {
        let existing = try load(packageID: packageID, in: root)
        guard existing != nil || !found.isEmpty else { return nil }
        let file = merged(existing, found: found, packageID: packageID, replacing: replacing)
        guard file != existing else { return nil }
        return try write(file, replacing: existing, in: root)
    }

    @discardableResult
    static func remove(id: String, packageID: String, in root: URL) throws -> HighlightWrite? {
        guard let existing = try load(packageID: packageID, in: root) else { return nil }
        var file = existing
        file.highlights.removeAll { $0.id == id }
        if !file.removed.contains(id) { file.removed.append(id) }
        return try write(file, replacing: existing, in: root)
    }

    /// A selection's highlight (`NoteHighlights.mark`): added to its package, and the highlights
    /// it joined removed for good (their ids tombstoned, in whichever package holds them), one
    /// write per package.
    @discardableResult
    static func add(_ highlight: Highlight, joining joined: [Highlight], in root: URL) throws -> [HighlightWrite] {
        var others = Dictionary(grouping: joined.filter { $0.id != highlight.id }, by: \.packageID).mapValues { $0.map(\.id) }
        let own = Set(others.removeValue(forKey: highlight.packageID) ?? [])
        let existing = try load(packageID: highlight.packageID, in: root)
        var file = existing ?? HighlightFile(packageID: highlight.packageID, highlights: [])
        file.highlights.removeAll { own.contains($0.id) || $0.id == highlight.id }
        file.removed += own.filter { !file.removed.contains($0) }.sorted()
        file.removed.removeAll { $0 == highlight.id }
        file.highlights.append(highlight)
        var writes = [try write(file, replacing: existing, in: root)]
        for (packageID, ids) in others.sorted(by: { $0.key < $1.key }) {
            for id in ids {
                if let removal = try remove(id: id, packageID: packageID, in: root) { writes.append(removal) }
            }
        }
        return writes
    }

    /// Highlights whose words were edited (`NoteHighlights.reanchored`): the same ids with their
    /// new quote and anchor. One no longer in its file (removed meanwhile) stays out.
    @discardableResult
    static func update(_ changed: [Highlight], in root: URL) throws -> [HighlightWrite] {
        var writes: [HighlightWrite] = []
        for (packageID, list) in Dictionary(grouping: changed, by: \.packageID).sorted(by: { $0.key < $1.key }) {
            guard let existing = try load(packageID: packageID, in: root) else { continue }
            var file = existing
            for highlight in list {
                if let index = file.highlights.firstIndex(where: { $0.id == highlight.id }) { file.highlights[index] = highlight }
            }
            if file != existing { writes.append(try write(file, replacing: existing, in: root)) }
        }
        return writes
    }

    /// A note renamed or moved (or its folder, with `descendants`): its highlights follow.
    @discardableResult
    static func remap(from: String, to: String, descendants: Bool, in root: URL) throws -> [HighlightWrite] {
        var writes: [HighlightWrite] = []
        for existing in all(in: root) {
            var file = existing
            for index in file.highlights.indices {
                guard let path = file.highlights[index].notePath,
                      let moved = remapped(path, from: from, to: to, descendants: descendants) else { continue }
                file.highlights[index].notePath = moved
            }
            if file != existing { writes.append(try write(file, replacing: existing, in: root)) }
        }
        return writes
    }

    static func remapped(_ path: String, from: String, to: String, descendants: Bool) -> String? {
        if path == from { return to }
        guard descendants, path.hasPrefix(from + "/") else { return nil }
        return to + path.dropFirst(from.count)
    }

    /// The one place a package's highlights are stored: `file` replaces `existing` (what the
    /// caller read) and the write says what changed, so the app can follow every UI path
    /// (Mark Up on a note, a document, a book; removals) from one place.
    @discardableResult
    static func write(_ file: HighlightFile, replacing existing: HighlightFile?, in root: URL) throws -> HighlightWrite {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try SharedLibraryFile.write(encoder.encode(file), to: url(packageID: file.packageID, in: root))
        return HighlightWrite(before: existing, after: file)
    }

    private static func decode(_ data: Data) throws -> HighlightFile? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let file = try decoder.decode(HighlightFile.self, from: data)
        return file.schema == HighlightFile.schema ? file : nil
    }
}

// MARK: A selection's highlight in a note

/// Highlight from a selection in any note (2026-11-12; Eddie, a paragraph selected in a project's
/// Claude Code note: "from here i should be able to highlight"): the Mac's context menu and
/// Edit › Highlight (⇧⌘H), the iOS edit menu. An ordinary `Highlight` in the note's own package
/// (`note-<id>.json`, found by the note's path), its words anchored like a book's
/// (`BookTextAnchor`: offsets, the raw Markdown quoted, 32 characters either side), so it follows
/// them through edits around them, a rename or move (`HighlightStore.remap`) and a Claude Code
/// rewrite that keeps them; when they are gone it is kept but not drawn (an orphan the Highlights
/// page shows). The note's file is never touched. Pure; tested in `NoteHighlightTests`.
enum NoteHighlights {
    static let packagePrefix = "note-"

    static func newPackageID() -> String { packagePrefix + MarkupPackage.newID() }

    /// One marking's id: the same words marked again after a removal are a new highlight (removed
    /// ids never come back, 2026-11-11 lesson).
    static func makeID(packageID: String, anchor: BookTextAnchor, stamp: Date) -> String {
        let key = "\(packageID)\u{0}\(anchor.start)\u{0}\(anchor.quote)\u{0}\(stamp.timeIntervalSinceReferenceDate)"
        return SHA256.hash(data: Data(key.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// The words as the Highlights page, the Highlights folder and the AI Doc show them: the
    /// Markdown the editor hides left out, whitespace collapsed.
    static func displayQuote(_ raw: String) -> String { HighlightText.clean(ExcerptBox.withoutHighlightMarkers(MarkdownText.plain(raw))) }

    /// Where `highlight` is in `text` now; nil when its words are gone. An anchor dropped by an
    /// older build leaves the quote, found as written or with its words rewrapped.
    static func resolve(_ highlight: Highlight, in text: String) -> NSRange? {
        let found = highlight.anchor.map { BookAnchors.resolve($0, in: text) }
            ?? BookAnchors.resolve(BookTextAnchor(spine: 0, start: -1, end: -1, quote: highlight.quote, prefix: "", suffix: ""), in: text)
        guard let found, found.length > 0 else { return nil }
        return found
    }

    /// What Highlight does to a selection: the new highlight and the ones it joined.
    struct Marking: Equatable {
        var highlight: Highlight
        var joined: [Highlight]
        /// Where the new highlight is in the text.
        var range: NSRange
    }

    /// Highlight over `selection` of the note at `path` (its text `text`): one highlight per piece
    /// of it (`SelectionPieces`: prose without blanks at either end, as the book reader's selection
    /// Highlight; whole table rows; a picture; a caret in a table or on a picture: that whole
    /// block), in document order, each joined with every highlight of the note it overlaps or
    /// touches, spacing aside (`existing`, each where it is now). A joined passage keeps the
    /// earliest date. Empty when nothing but blanks is selected.
    static func mark(_ selection: NSRange, in text: String, path: String, existing: [(highlight: Highlight, range: NSRange)],
                     packageID: String, now: Date) -> [Marking] {
        let source = text as NSString
        func blank(_ from: Int, _ to: Int) -> Bool {
            from <= to && source.substring(with: NSRange(location: from, length: to - from)).allSatisfy(\.isWhitespace)
        }
        var used = Set<String>()
        var result: [Marking] = []
        var paragraphs: [MarkupParagraph]?
        for (index, piece) in SelectionPieces.pieces(selection, in: text).enumerated() {
            let lower = piece.range.location, upper = NSMaxRange(piece.range)
            // Overlapping, or touching with nothing but spacing between (as Pencil passages join).
            let overlapping = existing.filter {
                !used.contains($0.highlight.id) && (($0.range.location <= upper && NSMaxRange($0.range) >= lower)
                    || (piece.kind == .prose && (blank(NSMaxRange($0.range), lower) || blank(upper, $0.range.location))))
            }
            var union = piece.range
            for item in overlapping { union = NSUnionRange(union, item.range) }
            // The joined range read again as one piece of the same kind (a table's rows, a picture).
            let joined = union == piece.range ? piece : (SelectionPieces.pieces(union, in: text).first { $0.kind == piece.kind } ?? piece)
            let range = joined.kind == .prose ? union : joined.range
            let anchor = BookTextAnchor.make(spine: 0, start: range.location, end: NSMaxRange(range), in: text)
            let quote = Self.quote(joined, raw: anchor.quote, in: text)
            guard !quote.isEmpty else { continue }
            used.formUnion(overlapping.map(\.highlight.id))
            let numbered = paragraphs ?? Self.paragraphs(in: text, path: path)
            paragraphs = numbered
            let paragraph = paragraph(at: range.location, in: numbered)
            let highlight = Highlight(id: makeID(packageID: packageID, anchor: anchor, stamp: now.addingTimeInterval(Double(index) / 1000)),
                                      packageID: packageID, notePath: path, documentTitle: nil, page: 0,
                                      paragraphLabel: paragraph?.label, paragraphID: paragraph?.id, quote: quote,
                                      created: overlapping.map(\.highlight.created).min() ?? now, anchor: anchor)
            result.append(Marking(highlight: highlight, joined: overlapping.map(\.highlight), range: range))
        }
        return result
    }

    /// What a highlight of `range` shows and carries: prose's words without the Markdown the
    /// editor hides; a table's header, separator and rows; a picture's `![alt](path)` as written.
    static func quote(for range: NSRange, in text: String) -> String {
        guard let piece = SelectionPieces.pieces(range, in: text).first else {
            return displayQuote((text as NSString).substring(with: range))
        }
        return quote(piece, raw: (text as NSString).substring(with: range), in: text)
    }

    private static func quote(_ piece: SelectionPieces.Piece, raw: String, in text: String) -> String {
        piece.kind == .prose ? displayQuote(raw) : SelectionPieces.markdown(piece, in: text)
    }

    /// Highlights whose words were edited where they are drawn (`ranges`, kept through typing by the
    /// editor): the same highlight with its new anchor, quote and paragraph. Only those whose
    /// words changed; one whose words are all gone is left as it was (an orphan, never deleted).
    static func reanchored(_ drawn: [(highlight: Highlight, range: NSRange)], in text: String, path: String) -> [Highlight] {
        let length = (text as NSString).length
        var paragraphs: [MarkupParagraph]?
        return drawn.compactMap { item in
            let range = item.range
            guard range.length > 0, NSMaxRange(range) <= length else { return nil }
            let anchor = BookTextAnchor.make(spine: 0, start: range.location, end: NSMaxRange(range), in: text)
            guard anchor.quote != item.highlight.anchor?.quote else { return nil }
            let words = Self.quote(for: range, in: text)
            guard !words.isEmpty else { return nil }
            var updated = item.highlight
            let numbered = paragraphs ?? Self.paragraphs(in: text, path: path)
            paragraphs = numbered
            let paragraph = paragraph(at: range.location, in: numbered)
            updated.anchor = anchor
            updated.quote = words
            updated.paragraphLabel = paragraph?.label
            updated.paragraphID = paragraph?.id
            return updated
        }
    }

    /// `range` without blanks at either end (as the book reader trims a selection); nil when
    /// nothing else is in it.
    static func trimmed(_ range: NSRange, in text: NSString) -> NSRange? {
        let (lower, upper) = BookReader.trimmed(range.location, NSMaxRange(range), in: text)
        return upper > lower ? NSRange(location: lower, length: upper - lower) : nil
    }

    /// The highlight (of `ranges`, by id) a selection is in: a selection wholly inside one (blanks
    /// at its ends aside), a caret inside one or at either end of it. Nil otherwise, so a selection
    /// reaching past a highlight is Highlight (it joins), not Remove Highlight.
    static func containing(_ selection: NSRange, ranges: [String: NSRange], text: NSString) -> String? {
        let target: NSRange
        if selection.length == 0 { target = selection } else {
            guard let trimmed = trimmed(selection, in: text) else { return nil }
            target = trimmed
        }
        return ranges.filter { $0.value.length > 0 && $0.value.location <= target.location && NSMaxRange(target) <= NSMaxRange($0.value) }
            .min { ($0.value.location, $0.key) < ($1.value.location, $1.key) }?.key
    }

    /// The numbered paragraph (“¶3”, as Mark Up and the Highlights folder number them) holding `location`.
    static func paragraph(at location: Int, in text: String, path: String) -> MarkupParagraph? {
        paragraph(at: location, in: paragraphs(in: text, path: path))
    }

    /// The note's numbered paragraphs, built once for several `paragraph(at:in:)` lookups.
    static func paragraphs(in text: String, path: String) -> [MarkupParagraph] {
        MarkupParagraph.numbered(MarginParagraphs.blocks(text, path: path))
    }

    static func paragraph(at location: Int, in paragraphs: [MarkupParagraph]) -> MarkupParagraph? {
        paragraphs.last { $0.location <= location }
    }
}

/// What a highlight holds, read from its quote (so every build's copy says the same): a picture
/// (`![alt](path)` alone), a Markdown table, or prose.
enum HighlightContent: Equatable {
    case prose(String)
    case table(String)
    case picture(NoteImages.Line)

    init(_ quote: String) {
        if !quote.contains("\n"), let line = NoteImages.parse(quote) { self = .picture(line); return }
        if quote.hasPrefix("|") || quote.contains("\n"), let table = MarkdownTables.blocks(in: quote).first,
           table.range.location == 0, NSMaxRange(table.range) >= (quote as NSString).length - 1 {
            self = .table(quote)
            return
        }
        self = .prose(quote)
    }

    /// What Claude reads of it (the AI Doc): a table's rows, a picture's title and file name
    /// (pictures are never sent, as `[image]` elsewhere), prose as it is.
    var promptText: String {
        switch self {
        case .prose(let text), .table(let text): text
        case .picture(let line):
            "[image: " + ([line.alt, (line.source as NSString).lastPathComponent].filter { !$0.isEmpty }.joined(separator: ", ")) + "]"
        }
    }

    /// One line for lists that show text only (the library's Highlights page): a picture's title.
    var plain: String {
        switch self {
        case .prose(let text), .table(let text): text
        case .picture(let line): line.alt.isEmpty ? (line.source as NSString).lastPathComponent : line.alt
        }
    }
}

/// A picture's destination as another document sees it (2026-11-12): written relative to the
/// note at `from`, rewritten relative to the document at `to`. Web addresses and absolute paths
/// stay as they are. Pure.
enum PictureLinks {
    static func rewrite(_ destination: String, from: String, to: String) -> String {
        guard !destination.contains("://"), !destination.hasPrefix("/") else { return destination }
        let decoded = destination.removingPercentEncoding ?? destination
        var parts = (from as NSString).deletingLastPathComponent.split(separator: "/").map(String.init)
        for part in decoded.split(separator: "/").map(String.init) {
            if part == ".." { if !parts.isEmpty { parts.removeLast() } } else if part != "." { parts.append(part) }
        }
        let relative = GranolaSync.relativeLink(from: to, to: parts.joined(separator: "/"))
        return relative.hasPrefix("<") && relative.hasSuffix(">") ? String(relative.dropFirst().dropLast()) : relative
    }
}
