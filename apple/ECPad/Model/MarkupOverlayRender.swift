import CoreGraphics
import Foundation
import ImageIO
import PencilKit
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Pictures and PDFs of a note marked up on the live editor (`MarkupOverlay`), made when they are
/// asked for: Revise with Claude's page images (light, "¶N" in the left margin, longest side
/// 1600 px) and Share / Save PDF to…'s PDF (no labels, the appearance it was shown in). Both lay
/// the note out with the editor's own TextKit stack at the column width the ink was anchored at,
/// place each ink group on its paragraph, and cut pages between paragraphs. The Mac makes the
/// same from a package's stored data.
enum MarkupOverlayRender {
    /// The note laid out offscreen the way the editor lays it out (`MarkupEditorPage`'s stack:
    /// `MarkdownTextStorage` + `MarkdownLayoutManager`, hidden Markdown as null glyphs so a PDF's
    /// text has no `#` or `*`), in a column `width` points wide.
    final class Stack {
        let storage: MarkdownTextStorage
        let layout: MarkdownLayoutManager
        let container: NSTextContainer
        private let hiding: HiddenGlyphs

        /// `pictureScale`: pictures are decoded as they are drawn, at least this many pixels per
        /// point (Print…); nil draws a picture not decoded yet as its placeholder.
        init(text: String, theme: Theme, width: CGFloat, imageFolder: URL? = nil, pictureScale: CGFloat? = nil) {
            storage = MarkdownTextStorage(highlighter: MarkdownHighlighter(theme: theme))
            storage.images.folder = imageFolder
            storage.images.inlineScale = pictureScale
            storage.images.columnWidth = width
            storage.tables.availableWidth = width
            // Styled at once (a load styles a long note in background chunks).
            storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: text)
            layout = MarkdownLayoutManager(theme: theme)
            container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
            hiding = HiddenGlyphs(inner: layout)
            layout.delegate = hiding
            layout.ensureLayout(for: container)
        }

        var ink: MarkupInkLayout { MarkupInkLayout(layout: layout, container: container) }
    }

    /// One page's slice of the note (column space): from `top` to `bottom`.
    struct Page: Equatable {
        var top: CGFloat
        var bottom: CGFloat
        var height: CGFloat { bottom - top }
    }

    /// The page geometry around the column (points).
    struct Frame: Equatable {
        var margin: CGFloat
        var width: CGFloat
        var height: CGFloat
        var top: CGFloat
        var bottom: CGFloat
        var textHeight: CGFloat { height - top - bottom }
    }

    /// Room either side of the column: the editor's margin (at most `markupPageMargin`, at least
    /// the "¶N" gutter) or as much as the ink in it needs.
    static func frame(column: CGFloat, margin: CGFloat, ink: CGRect, theme: Theme) -> Frame {
        var side = max(theme.markupPageGutter, min(margin, theme.markupPageMargin))
        if !ink.isNull {
            side = max(side, -ink.minX + 8, ink.maxX - column + 8)
        }
        side = min(side.rounded(.up), 600)
        let width = column + 2 * side
        return Frame(margin: side, width: width, height: (width * theme.markupPageAspect).rounded(),
                     top: theme.markupPageTop, bottom: theme.markupPageBottom)
    }

    /// Pages of at most `textHeight`, cut between paragraphs where one fits (a paragraph taller
    /// than a page is cut between its lines), covering the text and every stroke above or below it.
    static func pages(_ stack: Stack, paragraphs: [MarkupParagraph], ink: CGRect, textHeight: CGFloat) -> [Page] {
        var lines: [(rect: CGRect, character: Int)] = []
        let layout = stack.layout
        let all = NSRange(location: 0, length: layout.numberOfGlyphs)
        if all.length > 0 {
            layout.enumerateLineFragments(forGlyphRange: all) { rect, _, _, glyphs, _ in
                guard rect.height >= 1 else { return }   // a folded line
                lines.append((rect, layout.characterIndexForGlyph(at: glyphs.location)))
            }
        }
        let starts = Set(paragraphs.map(\.location))
        func inside(_ character: Int) -> Bool {
            paragraphs.contains { $0.location < character && character < NSMaxRange($0.range) }
        }
        var pages: [Page] = []
        var top = min(lines.first?.rect.minY ?? 0, ink.isNull ? .infinity : ink.minY)
        var cut: CGFloat?
        for line in lines {
            if line.rect.maxY - top > textHeight, line.rect.minY > top {
                let at = cut ?? line.rect.minY
                pages.append(Page(top: top, bottom: at))
                top = at
                cut = nil
            }
            if line.rect.minY > top, starts.contains(line.character) || !inside(line.character) { cut = line.rect.minY }
        }
        var bottom = max(lines.last?.rect.maxY ?? textHeight, ink.isNull ? -.infinity : ink.maxY)
        bottom = max(bottom, top + 1)
        while bottom - top > textHeight {
            pages.append(Page(top: top, bottom: top + textHeight))
            top += textHeight
        }
        pages.append(Page(top: top, bottom: bottom))
        return pages
    }

    /// The highlights of a saved markup's ink, read from its stored text laid out at the width it
    /// was anchored at (as Done reads them from the editor's layout). None without a highlighter
    /// stroke (nothing is laid out). Any thread.
    static func highlights(_ package: MarkupPackage, theme: Theme, imageFolder: URL? = nil) -> [Highlight] {
        guard let overlay = package.overlay,
              overlay.groups.contains(where: { group in
                  (try? PKDrawing(data: group.drawing)).map { !HighlightStroke.markers(in: $0).isEmpty } == true
              }) else { return [] }
        let stack = Stack(text: package.noteText, theme: theme, width: overlay.width, imageFolder: imageFolder)
        let ink = MarkupInkAnchoring.place(overlay.groups, paragraphs: package.paragraphs, layout: stack.ink)
        return OverlayHighlightExtractor.extract(package: package, ink: ink, layout: stack.ink, created: package.lastSaved)
    }

    /// Revise with Claude's page images: light pages (dark ink on the editor's light page reads
    /// best, whatever the screen shows), "¶N" beside each paragraph, longest side 1600 px; the
    /// pages that carry marks (all of them when none do).
    static func pictures(text: String, paragraphs: [MarkupParagraph], overlay: MarkupOverlay, theme: Theme,
                         imageFolder: URL? = nil, labels: Bool = true) -> [Data] {
        let stack = Stack(text: text, theme: theme, width: overlay.width, imageFolder: imageFolder)
        let ink = MarkupInkAnchoring.place(overlay.groups, paragraphs: paragraphs, layout: stack.ink)
        let frame = frame(column: overlay.width, margin: overlay.margin, ink: ink.strokes.isEmpty ? .null : ink.bounds, theme: theme)
        let scale = MarkupExport.pageLongSide / max(frame.width, frame.height)
        let size = CGSize(width: (frame.width * scale).rounded(), height: (frame.height * scale).rounded())
        let all = pages(stack, paragraphs: paragraphs, ink: ink.strokes.isEmpty ? .null : ink.bounds, textHeight: frame.textHeight)
        // Only the pages with marks on them: Claude has every paragraph's words as text already,
        // and a long note's unmarked pages would only cost time and tokens.
        let strokes = ink.strokes.map(\.renderBounds)
        let marked = all.filter { page in strokes.contains { $0.maxY > page.top && $0.minY < page.bottom } }
        return (marked.isEmpty ? all : marked).compactMap { page in
            bitmap(size: size, scale: scale) { context in
                draw(page, stack: stack, paragraphs: paragraphs, ink: ink, frame: frame, labels: labels,
                     dark: false, inkScale: scale, theme: theme, context: context)
            }
        }
    }

    /// Share and Save PDF to…: the note with its ink in the appearance it was shown in, no labels.
    static func pdf(text: String, paragraphs: [MarkupParagraph], overlay: MarkupOverlay, theme: Theme,
                    imageFolder: URL? = nil) throws -> Data {
        let stack = Stack(text: text, theme: theme, width: overlay.width, imageFolder: imageFolder)
        let ink = MarkupInkAnchoring.place(overlay.groups, paragraphs: paragraphs, layout: stack.ink)
        let inkBounds = ink.strokes.isEmpty ? CGRect.null : ink.bounds
        let frame = frame(column: overlay.width, margin: overlay.margin, ink: inkBounds, theme: theme)
        return try pdf(stack, pages: pages(stack, paragraphs: paragraphs, ink: inkBounds, textHeight: frame.textHeight),
                       ink: ink, frame: frame, dark: overlay.dark, inkScale: 3, theme: theme)
    }

    /// `pages` of a laid-out note and its ink (column space) as one PDF, each page `frame` big:
    /// vector text, the ink as pictures `inkScale` pixels per point. Share and Save PDF to… (a
    /// page fitted to the column) and Print… / Share PDF… (the paper, `NotePrint`).
    static func pdf(_ stack: Stack, pages: [Page], ink: PKDrawing, frame: Frame, dark: Bool, inkScale: CGFloat,
                    theme: Theme, title: String? = nil, creator: String = MarkupExport.creator) throws -> Data {
        let data = NSMutableData()
        var info: [String: Any] = [kCGPDFContextCreator as String: creator]
        if let title { info[kCGPDFContextTitle as String] = title }
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: nil, info as CFDictionary) else { throw CocoaError(.fileWriteUnknown) }
        for page in pages {
            if Task.isCancelled {
                context.closePDF()
                throw CancellationError()
            }
            autoreleasepool {
                var media = CGRect(x: 0, y: 0, width: frame.width, height: frame.height)
                context.beginPDFPage([kCGPDFContextMediaBox as String: NSData(bytes: &media, length: MemoryLayout<CGRect>.size)] as CFDictionary)
                context.saveGState()
                context.translateBy(x: 0, y: frame.height)
                context.scaleBy(x: 1, y: -1)
                draw(page, stack: stack, paragraphs: [], ink: ink, frame: frame, labels: false,
                     dark: dark, inkScale: inkScale, theme: theme, context: context)
                context.restoreGState()
                context.endPDFPage()
            }
        }
        context.closePDF()
        return data as Data
    }

    // MARK: Drawing

    /// One page into a flipped (y down) context in points: the page colour, the lines of
    /// `page`, its ink, and the labels.
    private static func draw(_ page: Page, stack: Stack, paragraphs: [MarkupParagraph], ink: PKDrawing, frame: Frame,
                             labels: Bool, dark: Bool, inkScale: CGFloat, theme: Theme, context: CGContext) {
        MarkupEditorPage.inAppearance(dark: dark) {
            let paper = CGRect(x: 0, y: 0, width: frame.width, height: frame.height)
            context.setFillColor(theme.editorBg.platform.cgColor)
            context.fill(paper)
            let band = CGRect(x: 0, y: frame.top, width: frame.width, height: page.height)
            MarkupEditorPage.pushContext(context)
            context.saveGState()
            context.clip(to: band)
            let glyphs = stack.layout.glyphRange(forBoundingRect: CGRect(x: 0, y: page.top, width: stack.container.size.width,
                                                                       height: page.height), in: stack.container)
            if glyphs.length > 0 {
                let origin = CGPoint(x: frame.margin, y: frame.top - page.top)
                stack.layout.drawBackground(forGlyphRange: glyphs, at: origin)
                stack.layout.drawGlyphs(forGlyphRange: glyphs, at: origin)
                #if os(macOS)
                // The Mac's text view draws tables after its text (iOS draws them with the glyphs).
                stack.layout.drawTables(in: band, at: origin)
                #endif
            }
            // Only the part of the page with ink is made a picture (a whole page at print
            // resolution would be tens of megabytes).
            let region = CGRect(x: -frame.margin, y: page.top, width: frame.width, height: page.height)
            let inked = ink.strokes.isEmpty ? .null : ink.bounds.insetBy(dx: -2, dy: -2).intersection(region).integral
            if !inked.isNull, !inked.isEmpty {
                let layers = MarkupInkLayers.ink(ink, region: inked, scale: inkScale, dark: dark)
                let target = CGRect(x: frame.margin + inked.minX, y: frame.top + inked.minY - page.top,
                                    width: inked.width, height: inked.height)
                // A CGImage draws bottom-up: flip it into the page's y-down space. Highlights are
                // blended over the words (`MarkupInkLayers`).
                context.saveGState()
                context.translateBy(x: target.minX, y: target.maxY)
                context.scaleBy(x: 1, y: -1)
                layers.draw(in: context, rect: CGRect(origin: .zero, size: target.size), dark: dark)
                context.restoreGState()
            }
            context.restoreGState()
            if labels, glyphs.length > 0 { drawLabels(page, stack: stack, paragraphs: paragraphs, glyphs: glyphs, frame: frame, theme: theme) }
            MarkupEditorPage.popContext()
        }
    }

    /// "¶N" right-aligned in the left margin on the first line each paragraph has on the page.
    private static func drawLabels(_ page: Page, stack: Stack, paragraphs: [MarkupParagraph], glyphs: NSRange,
                                   frame: Frame, theme: Theme) {
        let attributes = MarkupEditorPage.labelAttributes(theme)
        let font = attributes[.font] as? PlatformFont
        let length = stack.storage.length
        for paragraph in paragraphs {
            let characters = NSIntersectionRange(paragraph.range, NSRange(location: 0, length: length))
            guard characters.length > 0 else { continue }
            let own = stack.layout.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
            let shared = NSIntersectionRange(own, glyphs)
            guard shared.length > 0, let first = MarkupEditorPage.firstVisibleGlyph(in: shared, layout: stack.layout) else { continue }
            let line = stack.layout.lineFragmentRect(forGlyphAt: first, effectiveRange: nil)
            guard line.minY >= page.top - 0.5, line.maxY <= page.bottom + 0.5, line.height >= 1 else { continue }
            let baseline = frame.top + line.minY + stack.layout.location(forGlyphAt: first).y - page.top
            let text = NSAttributedString(string: paragraph.label, attributes: attributes)
            let size = text.size()
            text.draw(at: CGPoint(x: frame.margin - 10 - size.width, y: baseline - (font?.ascender ?? 7)))
        }
    }

    /// A PNG of `size` pixels drawn by `body` in points (`scale` pixels each), y down.
    private static func bitmap(size: CGSize, scale: CGFloat, _ body: (CGContext) -> Void) -> Data? {
        guard size.width >= 1, size.height >= 1,
              let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: scale, y: -scale)
        body(context)
        guard let image = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
