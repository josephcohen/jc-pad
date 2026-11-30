import CoreGraphics
import Foundation
import PencilKit

/// Print… (2026-11-17; Eddie: “build a mode that allows me to print”): the open note on paper as
/// the editor shows it. The writer's typography with Markdown hidden (the editor's own TextKit
/// stack, `MarkupOverlayRender.Stack`), always light, no labels, footer, margin notes, caret or
/// selection; the note's Pencil ink (its Mark Up ink and its handwriting) where it sits on the
/// note. The paper is the print system's (Letter or A4), the column the writer's measure (the
/// printable width when that is narrower), centred; pages are cut between lines (a table or a
/// picture is one line), and where they can be, not through ink or under a heading. Pure: the PDF
/// is made off the main actor (`NotePrintController`).
enum NotePrint {
    /// A sheet of paper (points) and the part of it a printer can reach (y down from the top left).
    struct Paper: Equatable, Sendable {
        var size: CGSize
        var printable: CGRect

        init(size: CGSize, printable: CGRect? = nil) {
            self.size = size
            self.printable = printable ?? CGRect(origin: .zero, size: size)
        }

        static let letter = Paper(size: CGSize(width: 612, height: 792))
        static let a4 = Paper(size: CGSize(width: 595, height: 842))

        /// Where US Letter is the usual paper (ISO 3166 regions); A4 everywhere else.
        static let letterRegions: Set<String> = ["US", "CA", "MX", "PR", "GT", "SV", "HN", "NI", "CR", "PA", "DO",
                                                 "CO", "VE", "CL", "PH", "BZ"]

        /// The usual paper of `region` (the device's region when the print system names none).
        static func usual(region: String?) -> Paper {
            letterRegions.contains(region?.uppercased() ?? "") ? .letter : .a4
        }
    }

    /// What Print… needs of the open note, taken on the main actor.
    struct Job: Sendable {
        var title: String
        var text: String
        var typography: TypographyPreferences
        /// The folder the note's pictures resolve against (its own).
        var imageFolder: URL?
        /// The note's ink as the editor holds it (its handwriting, then its markup), anchored on `text`.
        var ink: [HandwritingInk.Source]
        var paper: Paper
    }

    /// The page: the paper, the column at the measure (narrower when the printable part is)
    /// centred in it, at least `printMargin` of paper on every side.
    static func frame(paper: Paper, theme: Theme) -> (frame: MarkupOverlayRender.Frame, column: CGFloat) {
        let size = paper.size
        let left = max(theme.printMargin, paper.printable.minX)
        let right = size.width - max(theme.printMargin, size.width - paper.printable.maxX)
        let top = max(theme.printMargin, paper.printable.minY)
        let bottom = max(theme.printMargin, size.height - paper.printable.maxY)
        let room = max(1, right - left)
        let column = min(theme.editorMeasure, room).rounded(.down)
        let frame = MarkupOverlayRender.Frame(margin: (left + (room - column) / 2).rounded(), width: size.width,
                                              height: size.height, top: top, bottom: bottom)
        return (frame, column)
    }

    /// Creator metadata for clean note PDFs (distinct from `MarkupExport.creator`, which marks
    /// annotated markup copies that Claude's project readers skip).
    static let creator = "JC Pad"

    /// The note as a PDF on `job.paper`: vector text, pictures and ink at `printResolution`.
    static func pdf(_ job: Job) throws -> Data {
        let theme = Theme.standard.with(job.typography)
        let (frame, width) = frame(paper: job.paper, theme: theme)
        let scale = theme.printResolution / 72
        let stack = MarkupOverlayRender.Stack(text: job.text, theme: theme, width: width, imageFolder: job.imageFolder,
                                              pictureScale: scale)
        let ink = placedInk(job.ink, on: stack)
        let pages = pages(stack, ink: ink.strokes.map(\.renderBounds), textHeight: frame.textHeight)
        return try MarkupOverlayRender.pdf(stack, pages: pages, ink: ink, frame: frame, dark: false, inkScale: scale,
                                           theme: theme, title: job.title, creator: creator)
    }

    /// The ink's groups put on the printed column, as the editor puts them on its own (each
    /// follows its character, the end of the text, or the column's top).
    static func placedInk(_ sources: [HandwritingInk.Source], on stack: MarkupOverlayRender.Stack) -> PKDrawing {
        var ink = HandwritingInk(groups: sources.compactMap { source in
            guard let drawing = try? PKDrawing(data: source.data) else { return nil }
            return HandwritingGroup(anchor: source.anchor, side: source.side, drawing: drawing, data: source.data,
                                    origin: source.origin)
        })
        guard !ink.isEmpty else { return PKDrawing() }
        ink.place(on: stack.ink)
        return ink.placed
    }

    // MARK: Pages

    /// One drawn line of the column: its band, and what a cut just above it would do.
    struct Line: Equatable {
        var top: CGFloat
        var bottom: CGFloat
        /// A heading's line (a cut right below it leaves the heading alone at a page's foot).
        var heading = false
        /// Only white space (a cut is made after it, so no page starts with an empty line).
        var blank = false
        /// First / last line of its paragraph (multi-line paragraphs avoid single-line orphans/widows).
        var paragraphFirst = true
        var paragraphLast = true
    }

    /// Pages of at most `textHeight` of the laid-out note.
    static func pages(_ stack: MarkupOverlayRender.Stack, ink: [CGRect], textHeight: CGFloat) -> [MarkupOverlayRender.Page] {
        pages(lines: lines(stack), ink: ink, textHeight: textHeight)
    }

    /// Cuts go between lines (`lines[i].top`), never through one: the editor lays each table and
    /// each picture out as one line, so neither is ever cut unless it is taller than a page. The
    /// best cut fills at least half the page and leaves no heading at its foot, no ink stroke
    /// cut in two, and no single-line paragraph orphan or widow; then relaxes widow/orphan, then
    /// heading, then ink, then any line; a line taller than a page is cut where the page ends.
    static func pages(lines: [Line], ink: [CGRect], textHeight: CGFloat) -> [MarkupOverlayRender.Page] {
        /// A page ends at `fill` (its last line with something on it) and the next starts at `y`:
        /// the empty lines between are on neither (a page never starts or ends with white lines).
        struct Cut { var y: CGFloat; var fill: CGFloat; var afterHeading: Bool; var throughInk: Bool; var strandsLine: Bool }
        let inkTop = ink.map(\.minY).min() ?? .infinity
        let inkBottom = ink.map(\.maxY).max() ?? -.infinity
        var top = min(lines.first?.top ?? 0, inkTop)
        let end = max(lines.last?.bottom ?? 0, inkBottom, top + 1)
        // An empty line with ink over it is not empty.
        let empty = lines.map { line in line.blank && !ink.contains { $0.maxY > line.top && $0.minY < line.bottom } }
        var cuts: [Cut] = []
        var filled: Int?   // the last line above with something on it
        for index in lines.indices {
            let line = lines[index]
            defer { if !empty[index] { filled = index } }
            guard index > 0, !empty[index], let filled else { continue }
            let orphan = lines[filled].paragraphFirst && !lines[filled].paragraphLast
            let widow = !line.paragraphFirst && line.paragraphLast
            cuts.append(Cut(y: line.top, fill: lines[filled].bottom, afterHeading: lines[filled].heading,
                            throughInk: ink.contains { $0.minY < line.top && line.top < $0.maxY },
                            strandsLine: orphan || widow))
        }
        var pages: [MarkupOverlayRender.Page] = []
        var from = cuts.startIndex
        while end - top > textHeight {
            let limit = top + textHeight
            while from < cuts.endIndex, cuts[from].fill <= top + 0.5 { from += 1 }
            var fits: [Cut] = []
            var index = from
            while index < cuts.endIndex, cuts[index].fill <= limit + 0.5 { fits.append(cuts[index]); index += 1 }
            let half = top + textHeight / 2
            let cut = fits.last { !$0.afterHeading && !$0.throughInk && !$0.strandsLine && $0.fill >= half }
                ?? fits.last { !$0.afterHeading && !$0.throughInk && $0.fill >= half }
                ?? fits.last { !$0.throughInk && $0.fill >= half }
                ?? fits.last { !$0.afterHeading }
                ?? fits.last
            pages.append(MarkupOverlayRender.Page(top: top, bottom: cut?.fill ?? limit))
            top = cut?.y ?? limit
        }
        pages.append(MarkupOverlayRender.Page(top: top, bottom: end))
        return pages
    }

    /// The column's drawn lines in order (a folded line, drawn 0 high, is left out).
    static func lines(_ stack: MarkupOverlayRender.Stack) -> [Line] {
        let layout = stack.layout
        let text = stack.storage.string as NSString
        let all = NSRange(location: 0, length: layout.numberOfGlyphs)
        guard all.length > 0 else { return [] }
        var entries: [(line: Line, paragraphLocation: Int)] = []
        var headingParagraph: (location: Int, heading: Bool)?
        layout.enumerateLineFragments(forGlyphRange: all) { rect, _, _, glyphs, _ in
            guard rect.height >= 1 else { return }
            let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            let words = text.substring(with: characters)
            let paragraph = text.paragraphRange(for: NSRange(location: characters.location, length: 0))
            if headingParagraph?.location != paragraph.location {
                let block = stack.storage.attribute(.mdBlock, at: paragraph.location, effectiveRange: nil) as? String
                let heading = block != MarkdownHighlighter.Block.code
                    && text.substring(with: paragraph).range(of: #"^#{1,6}[ \t]"#, options: .regularExpression) != nil
                headingParagraph = (paragraph.location, heading)
            }
            // A white line inside a code panel or a quote is drawn (its panel or rule): not empty.
            let inBlock = characters.location < stack.storage.length
                && stack.storage.attribute(.mdBlock, at: characters.location, effectiveRange: nil) != nil
            entries.append((Line(top: rect.minY, bottom: rect.maxY, heading: headingParagraph?.heading == true,
                                 blank: !inBlock && words.allSatisfy(\.isWhitespace)), paragraph.location))
        }
        return entries.indices.map { i in
            var line = entries[i].line
            let para = entries[i].paragraphLocation
            line.paragraphFirst = i == 0 || entries[i - 1].paragraphLocation != para
            line.paragraphLast = i == entries.count - 1 || entries[i + 1].paragraphLocation != para
            return line
        }
    }
}
