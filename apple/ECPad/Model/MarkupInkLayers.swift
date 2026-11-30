import CoreGraphics
import PencilKit

/// A page's saved marks as the two layers a highlighter needs (2026-11-20; Eddie, of a PDF he had
/// highlighted on the Duo: “mark up on a pdf worked great but when i saved it”: the words under
/// each highlight were washed out to pale yellow).
///
/// PencilKit and PaperKit draw a highlighter (`.marker`) stroke as solid yellow and leave the
/// see-through to a multiply blend with whatever is already under it. Drawn straight onto the
/// page (the live canvas) the words show through; drawn alone into a transparent picture there is
/// nothing under it, so the picture is solid yellow, and laid over the page with a plain draw it
/// hid the words. So the marks are made as two pictures, the highlighter strokes alone and
/// everything else, and every place that puts saved marks over a page lays them with `draw`:
/// the highlights first, blended (`highlightBlend`), then pen ink, shapes, text and Number badges
/// on top, as drawn.
struct MarkupInkLayers: @unchecked Sendable {   // CGImages are immutable
    /// The highlighter strokes alone (opaque yellow where they are, transparent elsewhere).
    var highlights: CGImage?
    /// Everything else: pen strokes, shapes, text boxes and Number badges.
    var marks: CGImage?

    var isEmpty: Bool { highlights == nil && marks == nil }

    /// A highlighter stroke (the markup bar's Highlighter, the Pencil tool picker's marker).
    static func isHighlighter(_ stroke: PKStroke) -> Bool { stroke.ink.inkType == .marker }

    /// How a highlight meets the page. A light page: multiply, as the canvas draws it (the yellow
    /// tints the paper, black words stay black). A dark page (`MarkupPageStyle.dark`): screen,
    /// multiply's mirror, since multiply would all but erase a highlight on dark paper: the
    /// highlight lightens the paper and the light words stay light.
    static func highlightBlend(dark: Bool) -> CGBlendMode { dark ? .screen : .multiply }

    /// The layers laid over what `context` already holds (the page) in `rect`, as Core Graphics
    /// draws an image (y up: a y-down caller flips first). Works in bitmap and PDF contexts.
    func draw(in context: CGContext, rect: CGRect, dark: Bool) {
        if let highlights {
            context.saveGState()
            context.setBlendMode(Self.highlightBlend(dark: dark))
            context.draw(highlights, in: rect)
            context.restoreGState()
        }
        if let marks { context.draw(marks, in: rect) }
    }

    /// One picture of `page` with the layers over it, `size` pixels (a page's flattened `.png`).
    func composited(over page: CGImage, size: CGSize, dark: Bool) -> CGImage? {
        let width = Int(size.width.rounded()), height = Int(size.height.rounded())
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.draw(page, in: rect)
        draw(in: context, rect: rect, dark: dark)
        return context.makeImage()
    }

    /// A PencilKit drawing's layers: `region` of its space at `scale` pixels per unit, its ink
    /// adapted to a dark page when `dark` (`MarkupExport.inkImage`).
    static func ink(_ drawing: PKDrawing, region: CGRect, scale: CGFloat, dark: Bool) -> MarkupInkLayers {
        let highlighter = drawing.strokes.filter(isHighlighter)
        let other = drawing.strokes.filter { !isHighlighter($0) }
        func picture(_ strokes: [PKStroke]) -> CGImage? {
            strokes.isEmpty ? nil : MarkupExport.inkImage(PKDrawing(strokes: strokes), region: region, scale: scale, dark: dark)
        }
        return MarkupInkLayers(highlights: picture(highlighter), marks: picture(other))
    }

    /// A page's Pencil space (`size` pixels) as layers.
    static func ink(_ drawing: PKDrawing, size: CGSize, dark: Bool) -> MarkupInkLayers {
        ink(drawing, region: CGRect(origin: .zero, size: size), scale: 1, dark: dark)
    }
}
