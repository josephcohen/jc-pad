import CoreGraphics
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A note copy for Mark Up drawn the way the editor shows the note (2026-11-10, Eddie: "i want it
/// to look like the editor"): the editor's own TextKit stack (`MarkdownTextStorage` +
/// `MarkdownHighlighter` + `MarkdownLayoutManager`, the writer's typography) lays the whole note
/// out in a phone-width column, so Markdown stays hidden, headings are bold and large, lists,
/// quotes and code draw as in the editor, and lines break where the editor breaks them. The page
/// is the editor's background in the appearance the copy is made in (dark or light), drawn once;
/// "¶N" stays in the left gutter in `textMuted` at `markupLabelSize` (Revise with Claude ties each
/// mark to the printed label), with a quiet footer (and the QR code for Scan Markup on a light page).
enum MarkupEditorPage {
    struct Rendered {
        var pdf: Data
        var page: MarkupPageStyle
    }

    /// The page: the phone-width column with "¶N" in its left gutter (2026-11-11: only the Mac's
    /// Print for Markup… and its inbox copies; iPhone and iPad mark up the live editor).
    static func frame(theme: Theme) -> (width: CGFloat, column: CGFloat, gutter: CGFloat) {
        (theme.markupPageColumn + 2 * theme.markupPageGutter, theme.markupPageColumn, theme.markupPageGutter)
    }

    static func render(_ package: MarkupPackage, theme: Theme, dark: Bool) throws -> Rendered {
        let (width, column, gutter) = frame(theme: theme)
        let height = (width * theme.markupPageAspect).rounded()
        let textHeight = height - theme.markupPageTop - theme.markupPageBottom

        let storage = MarkdownTextStorage(highlighter: MarkdownHighlighter(theme: theme))
        storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: package.noteText)
        let layout = MarkdownLayoutManager(theme: theme)
        let container = NSTextContainer(size: CGSize(width: column, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        // Hidden Markdown draws no glyph at all (the editor draws it clear and 0.01 pt wide), so
        // the PDF's text is the writer's words only: Highlights and shared PDFs never pick up `#` or `*`.
        let hiding = HiddenGlyphs(inner: layout)
        layout.delegate = hiding
        layout.ensureLayout(for: container)

        let pages = paginate(layout, textHeight: textHeight)
        let pageCount = max(1, pages.count)
        let placed = place(package.paragraphs, layout: layout, container: container, pages: pages, height: height, gutter: gutter, theme: theme)
        let style = MarkupPageStyle(dark: dark, width: width, height: height, gutter: gutter,
                                    top: theme.markupPageTop, bottom: theme.markupPageBottom, pageCount: pageCount,
                                    placements: placed.placements)

        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: nil, nil) else { throw CocoaError(.fileWriteUnknown) }
        let media = CGRect(x: 0, y: 0, width: width, height: height)
        inAppearance(dark: dark) {
            for index in 0..<pageCount {
                var box = media
                context.beginPDFPage([kCGPDFContextMediaBox as String: NSData(bytes: &box, length: MemoryLayout<CGRect>.size)] as CFDictionary)
                context.setFillColor(theme.editorBg.platform.cgColor)
                context.fill(media)
                // TextKit draws top-down: flip the page once.
                context.saveGState()
                context.translateBy(x: 0, y: height)
                context.scaleBy(x: 1, y: -1)
                pushContext(context)
                if pages.indices.contains(index) {
                    let piece = pages[index]
                    context.saveGState()
                    context.clip(to: CGRect(x: 0, y: theme.markupPageTop - 2, width: width, height: piece.bottom - piece.top + 4))
                    let origin = CGPoint(x: gutter, y: theme.markupPageTop - piece.top)
                    layout.drawBackground(forGlyphRange: piece.glyphs, at: origin)
                    layout.drawGlyphs(forGlyphRange: piece.glyphs, at: origin)
                    context.restoreGState()
                    drawLabels(placed.labels[index] ?? [], gutter: gutter, theme: theme)
                }
                drawFooter("JC Pad markup · \(package.id) · page \(index + 1)/\(pageCount)",
                           at: CGPoint(x: gutter, y: height - theme.markupPageBottom / 2 - 5), theme: theme)
                popContext()
                context.restoreGState()
                // A printed light copy can come back through Scan Markup; a dark page is for the screen.
                if !dark {
                    MarkupDocument.drawQRCode(id: package.id, in: CGRect(x: width - gutter + 4 - 36, y: 6, width: 36, height: 36),
                                              context: context)
                }
                context.endPDFPage()
            }
        }
        context.closePDF()
        return Rendered(pdf: data as Data, page: style)
    }

    // MARK: Pages

    /// One page's slice of the laid-out note: its line fragments' glyphs and their top and bottom
    /// in container space.
    struct Piece {
        var glyphs: NSRange
        var top: CGFloat
        var bottom: CGFloat
    }

    /// Whole line fragments, as many as fit in `textHeight` per page (a taller one gets a page alone).
    static func paginate(_ layout: NSLayoutManager, textHeight: CGFloat) -> [Piece] {
        var pages: [Piece] = []
        let all = NSRange(location: 0, length: layout.numberOfGlyphs)
        guard all.length > 0 else { return [] }
        layout.enumerateLineFragments(forGlyphRange: all) { rect, _, _, glyphs, _ in
            if var last = pages.last, rect.maxY - last.top <= textHeight || last.glyphs.length == 0 {
                last.glyphs = NSUnionRange(last.glyphs, glyphs)
                last.bottom = max(last.bottom, rect.maxY)
                pages[pages.count - 1] = last
            } else {
                pages.append(Piece(glyphs: glyphs, top: rect.minY, bottom: rect.maxY))
            }
        }
        return pages
    }

    /// Each paragraph's frame on each page it reaches (page space, y up), and its "¶N" label's
    /// baseline (page space, y down) at the first line it has on that page.
    private static func place(_ paragraphs: [MarkupParagraph], layout: NSLayoutManager, container: NSTextContainer,
                              pages: [Piece], height: CGFloat, gutter: CGFloat, theme: Theme)
        -> (placements: [MarkupPageStyle.Placement], labels: [Int: [(text: String, y: CGFloat)]]) {
        var placements: [MarkupPageStyle.Placement] = []
        var labels: [Int: [(text: String, y: CGFloat)]] = [:]
        let length = layout.textStorage?.length ?? 0
        for paragraph in paragraphs {
            let characters = NSIntersectionRange(paragraph.range, NSRange(location: 0, length: length))
            guard characters.length > 0 else { continue }
            let glyphs = layout.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
            for (index, piece) in pages.enumerated() {
                let shared = NSIntersectionRange(glyphs, piece.glyphs)
                guard shared.length > 0, let first = firstVisibleGlyph(in: shared, layout: layout) else { continue }
                let bounds = layout.boundingRect(forGlyphRange: shared, in: container)
                guard bounds.height >= 1 else { continue }   // folded away
                let topDown = theme.markupPageTop + bounds.minY - piece.top
                placements.append(.init(label: paragraph.label, page: index, x: gutter + bounds.minX,
                                        y: height - topDown - bounds.height, width: bounds.width, height: bounds.height))
                let line = layout.lineFragmentRect(forGlyphAt: first, effectiveRange: nil)
                let baseline = line.minY + layout.location(forGlyphAt: first).y
                labels[index, default: []].append((paragraph.label, theme.markupPageTop + baseline - piece.top))
            }
        }
        return (placements, labels)
    }

    /// The first glyph of `range` that draws (not hidden Markdown, not a folded line).
    static func firstVisibleGlyph(in range: NSRange, layout: NSLayoutManager) -> Int? {
        guard let storage = layout.textStorage else { return nil }
        for glyph in range.location..<NSMaxRange(range) {
            let character = layout.characterIndexForGlyph(at: glyph)
            guard character < storage.length else { continue }
            if storage.attribute(.mdHidden, at: character, effectiveRange: nil) != nil { continue }
            let scalar = (storage.string as NSString).character(at: character)
            if scalar == 0x0A || scalar == 0x20 || scalar == 0x09 { continue }
            return glyph
        }
        return nil
    }

    // MARK: Drawing

    static func labelAttributes(_ theme: Theme) -> [NSAttributedString.Key: Any] {
        [.font: PlatformFont(name: "Helvetica Neue", size: theme.markupLabelSize) ?? PlatformFont.systemFont(ofSize: theme.markupLabelSize),
         .foregroundColor: theme.textMuted.platform]
    }

    /// "¶N" right-aligned in the left gutter on its paragraph's first line (flipped context).
    private static func drawLabels(_ labels: [(text: String, y: CGFloat)], gutter: CGFloat, theme: Theme) {
        let attributes = labelAttributes(theme)
        let font = attributes[.font] as? PlatformFont
        for label in labels {
            let text = NSAttributedString(string: label.text, attributes: attributes)
            let size = text.size()
            text.draw(at: CGPoint(x: gutter - 10 - size.width, y: label.y - (font?.ascender ?? 7)))
        }
    }

    private static func drawFooter(_ text: String, at point: CGPoint, theme: Theme) {
        NSAttributedString(string: text, attributes: labelAttributes(theme)).draw(at: point)
    }

    /// Dynamic theme colors (and PencilKit-free TextKit drawing) resolve in the copy's appearance.
    static func inAppearance(dark: Bool, _ body: () -> Void) {
        #if os(macOS)
        (NSAppearance(named: dark ? .darkAqua : .aqua) ?? NSAppearance.currentDrawing()).performAsCurrentDrawingAppearance(body)
        #else
        UITraitCollection(userInterfaceStyle: dark ? .dark : .light).performAsCurrent(body)
        #endif
    }

    static func pushContext(_ context: CGContext) {
        #if os(macOS)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        #else
        UIGraphicsPushContext(context)
        #endif
    }

    static func popContext() {
        #if os(macOS)
        NSGraphicsContext.restoreGraphicsState()
        #else
        UIGraphicsPopContext()
        #endif
    }
}

/// The page's layout delegate: hidden Markdown inside a line of words (`#`, `*`, backticks, link
/// brackets and addresses) becomes a null glyph, so it draws no text into the PDF and Highlights
/// or copy/paste never read a `#` or `*`; the editor draws it clear and 0.01 pt wide, so the lines
/// break the same. A hidden list prefix (the drawn bullet or box is placed by its glyphs), wholly
/// hidden lines (fences, rules, folds: their height comes from those glyphs), and each pipe table's
/// single anchor glyph keep the editor's own glyphs while every other table source glyph is null.
final class HiddenGlyphs: NSObject, NSLayoutManagerDelegate {
    let inner: MarkdownLayoutManager
    private var wholeLineHidden: [Int: Bool] = [:]
    init(inner: MarkdownLayoutManager) { self.inner = inner }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties props: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes charIndexes: UnsafePointer<Int>,
                       font aFont: PlatformFont, forGlyphRange glyphRange: NSRange) -> Int {
        guard let storage = layoutManager.textStorage, glyphRange.length > 0 else { return 0 }
        let out = UnsafeMutablePointer<NSLayoutManager.GlyphProperty>.allocate(capacity: glyphRange.length)
        defer { out.deallocate() }
        var changed = false
        var hiddenRun = NSRange(location: NSNotFound, length: 0)
        var hiddenKind: String?
        var tableRun = NSRange(location: NSNotFound, length: 0)
        var tableBlock: TableBlock?
        for index in 0..<glyphRange.length {
            out[index] = props[index]
            // Never null out control characters (newlines/tabs): preserving paragraph breaks keeps
            // long folded blocks (e.g. collapsed meeting transcripts) from collapsing into a single
            // >65k-glyph paragraph that sends NSATSTypesetter into an infinite NSRangeException loop
            // (matches ECFoldedGlyphs.m).
            if props[index].contains(.controlCharacter) { continue }
            let character = charIndexes[index]
            guard character < storage.length else { continue }
            if !NSLocationInRange(character, hiddenRun) {
                hiddenKind = storage.attribute(.mdHidden, at: character, effectiveRange: &hiddenRun) as? String
            }
            guard let kind = hiddenKind else { continue }
            if kind == HiddenKind.folded.rawValue { out[index] = .null; changed = true; continue }
            if kind == HiddenKind.table.rawValue {
                if !NSLocationInRange(character, tableRun) {
                    tableBlock = storage.attribute(.mdTable, at: character, effectiveRange: &tableRun) as? TableBlock
                }
                let isTableAnchor: Bool
                if let block = tableBlock, character == tableRun.location {
                    let before = character > 0 ? storage.attribute(.mdTable, at: character - 1, effectiveRange: nil) as? TableBlock : nil
                    isTableAnchor = before.map { !$0.isEqual(block) } ?? true
                } else {
                    isTableAnchor = false
                }
                if !isTableAnchor {
                    out[index] = .null
                    changed = true
                }
                continue
            }
            guard storage.attribute(.mdListMarker, at: character, effectiveRange: nil) == nil,
                  !isWholeLineHidden(storage, at: character) else { continue }
            out[index] = .null
            changed = true
        }
        guard changed else { return 0 }
        layoutManager.setGlyphs(glyphs, properties: out, characterIndexes: charIndexes, font: aFont, forGlyphRange: glyphRange)
        return glyphRange.length
    }

    /// Every character of the line holding `character` (its newline aside) is hidden Markdown.
    private func isWholeLineHidden(_ storage: NSTextStorage, at character: Int) -> Bool {
        let line = (storage.string as NSString).lineRange(for: NSRange(location: character, length: 0))
        if let known = wholeLineHidden[line.location] { return known }
        var hidden = true
        let text = storage.string as NSString
        for index in line.location..<NSMaxRange(line) {
            let unit = text.character(at: index)
            if unit == 0x0A || unit == 0x0D { continue }
            if storage.attribute(.mdHidden, at: index, effectiveRange: nil) == nil { hidden = false; break }
        }
        wholeLineHidden[line.location] = hidden
        return hidden
    }
}
