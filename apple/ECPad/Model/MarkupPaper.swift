import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PaperKit
import PencilKit
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// SDK27: set only when building with the iOS 27 / macOS 27 SDK (apple/project.yml, OTHER_SWIFT_FLAGS).
#if SDK27
/// One page's marks as PaperKit holds them (`PaperMarkup`, 2026-11-18): the shapes, text, Number
/// badges and Pencil strokes of a PDF's or a picture's page, in that page's Pencil space (pixels,
/// y down, longest side 1,600: `MarkupExport`), the same space its `.drawing` ink always used.
/// Every edit the markup bar makes, on every device, goes through here. Pure except for rendering.
@available(macOS 27, iOS 27, *)
enum MarkupPaper {
    typealias ElementID = MarkupOrderedSet.ElementID

    // MARK: Pages

    static func blank(size: CGSize) -> PaperMarkup { PaperMarkup(bounds: CGRect(origin: .zero, size: size)) }

    /// A page as stored: its `.paper` file, else its `.drawing` ink brought in as strokes (a page
    /// marked up before the bar; nothing on disk changes until a mark does), else blank.
    static func page(paper: Data?, drawing: Data?, size: CGSize) throws -> PaperMarkup {
        if let paper { return try PaperMarkup(dataRepresentation: paper) }
        var markup = blank(size: size)
        if let drawing, let ink = try? PKDrawing(data: drawing), !ink.strokes.isEmpty { markup.append(contentsOf: ink) }
        return markup
    }

    /// The page's Pencil strokes as a drawing (its `.drawing` file: what Highlights and every
    /// stroke reader see; shapes, text and badges are never in it).
    static func strokes(_ markup: PaperMarkup) -> PKDrawing {
        // Each stroke made anew from its ink, path, transform and mask: PencilKit refuses a
        // drawing of PaperKit's own marker strokes as they come (“-[__NSSetM addObject:]: object
        // cannot be nil”, macOS 27.0).
        PKDrawing(strokes: markup.subelements.strokes.map { stroke in
            PKStroke(ink: PKInk(stroke.ink.inkType, color: stroke.ink.color), path: stroke.path,
                     transform: stroke.transform, mask: stroke.mask)
        })
    }

    /// The page has something besides strokes (a package older builds must not rewrite).
    static func hasShapes(_ markup: PaperMarkup) -> Bool {
        markup.subelements.count > markup.subelements.strokes.count
    }

    static func isEmpty(_ markup: PaperMarkup) -> Bool { markup.subelements.isEmpty }

    static func ids(_ markup: PaperMarkup) -> Set<ElementID> { Set(markup.subelements.ids) }

    // MARK: Inserting

    /// Box, Circle, Line or Arrow from `start` to `end` (outline only, `color`, `size`'s stroke).
    /// Returns the new mark, or nil for a drag too short to be a shape.
    @discardableResult
    static func insertShape(_ tool: MarkupTool, from start: CGPoint, to end: CGPoint, color: MarkupColor,
                            size: MarkupSize, into markup: inout PaperMarkup) -> ElementID? {
        let before = ids(markup)
        let page = markup.bounds
        switch tool {
        case .box, .circle:
            guard let rect = MarkupGeometry.dragRect(from: start, to: end, in: page) else { return nil }
            markup.insertNewShape(configuration: ShapeConfiguration(type: tool == .box ? .rectangle : .ellipse, fillColor: nil,
                                                                    strokeColor: color.cgColor, lineWidth: size.strokeWidth),
                                  frame: rect)
        case .line, .arrow:
            guard MarkupGeometry.isDrag(from: start, to: end) else { return nil }
            markup.insertNewLine(configuration: ShapeConfiguration(type: .line, fillColor: nil, strokeColor: color.cgColor,
                                                                   lineWidth: size.strokeWidth),
                                 from: MarkupGeometry.clamp(start, to: page), to: MarkupGeometry.clamp(end, to: page),
                                 startMarker: false, endMarker: tool == .arrow)
        default:
            return nil
        }
        return ids(markup).subtracting(before).first
    }

    /// A Number badge: a filled circle in `color` with `number` in it, centred on `point`.
    @discardableResult
    static func insertNumber(_ number: Int, at point: CGPoint, color: MarkupColor, size: MarkupSize,
                             into markup: inout PaperMarkup) -> ElementID? {
        let frame = MarkupGeometry.badgeFrame(at: point, diameter: size.badgeDiameter, in: markup.bounds)
        let badge = ShapeMarkup(shape: .ellipse, frame: frame, fillColor: color.cgColor, strokeColor: nil, lineWidth: 0,
                                attributedText: badgeText(number, color: color, diameter: frame.width))
        markup.subelements.append(badge)
        return .shape(badge.id)
    }

    /// A text box with `text` in `color` at `size`'s point size (Helvetica Neue), its first line at `point`.
    @discardableResult
    static func insertText(_ text: String, at point: CGPoint, color: MarkupColor, size: MarkupSize,
                           into markup: inout PaperMarkup) -> ElementID? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let before = ids(markup)
        let attributed = textAttributes(trimmed, color: color, pointSize: size.textSize)
        let frame = MarkupGeometry.textFrame(at: point, size: size.textSize, width: textWidth(attributed, page: markup.bounds),
                                             lines: trimmed.components(separatedBy: .newlines).count, in: markup.bounds)
        markup.insertNewTextbox(attributedText: attributed, frame: frame)
        return ids(markup).subtracting(before).first
    }

    /// The text of a text box (nil for any other mark).
    static func text(of id: ElementID, in markup: PaperMarkup) -> String? {
        guard let shape = markup.subelements[id] as? ShapeMarkup, isTextBox(shape) else { return nil }
        return String(shape.attributedText.characters)
    }

    /// A text box's words replaced (its colour and size kept); empty words remove it.
    static func replaceText(of id: ElementID, with text: String, in markup: inout PaperMarkup) {
        guard var shape = markup.subelements[id] as? ShapeMarkup, isTextBox(shape) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { markup.subelements.removeElement(for: id); return }
        let color = textColor(shape) ?? .red
        let pointSize = textPointSize(shape) ?? MarkupSize.medium.textSize
        let attributed = textAttributes(trimmed, color: color, pointSize: pointSize)
        shape.attributedText = attributedString(attributed)
        var frame = shape.frame
        frame.size.width = max(frame.width, textWidth(attributed, page: markup.bounds))
        frame.size.height = max(frame.height, ceil(pointSize * 1.4) * CGFloat(trimmed.components(separatedBy: .newlines).count) + pointSize * 0.4)
        shape.frame = MarkupGeometry.fit(frame, in: markup.bounds)
        markup.subelements.updateOrAppend(shape)
    }

    // MARK: What a mark is

    /// A Number badge: a filled ellipse whose text is a number.
    static func badgeNumber(_ shape: ShapeMarkup) -> Int? {
        guard case .ellipse = shape.shape, shape.fillColor != nil else { return nil }
        return MarkupGeometry.badgeNumber(String(shape.attributedText.characters))
    }

    /// A text box: words in an unfilled rectangle.
    static func isTextBox(_ shape: ShapeMarkup) -> Bool {
        guard case .rectangle = shape.shape, shape.fillColor == nil else { return false }
        return !shape.attributedText.characters.isEmpty
    }

    /// Every Number on these pages.
    static func numbers(in pages: [PaperMarkup]) -> [Int] {
        pages.flatMap { page in page.subelements.compactMap { ($0 as? ShapeMarkup).flatMap(badgeNumber) } }
    }

    /// The next Number on the document: the highest on any of its pages + 1, starting at 1.
    static func nextNumber(_ pages: [PaperMarkup]) -> Int { MarkupGeometry.nextNumber(after: numbers(in: pages)) }

    /// The colour and size a selected mark shows in the bar (nil when it has none of the bar's).
    static func style(of id: ElementID, in markup: PaperMarkup) -> (color: MarkupColor?, size: MarkupSize?) {
        switch markup.subelements[id] {
        case let shape as ShapeMarkup:
            if badgeNumber(shape) != nil {
                return (MarkupColor.matching(shape.fillColor), MarkupSize.allCases.first { abs($0.badgeDiameter - shape.frame.width) < 1 })
            }
            if isTextBox(shape) {
                return (textColor(shape), textPointSize(shape).flatMap { size in MarkupSize.allCases.first { abs($0.textSize - size) < 0.5 } })
            }
            return (MarkupColor.matching(shape.strokeColor), MarkupSize.matching(strokeWidth: shape.lineWidth))
        case let stroke as PKStroke:
            return (MarkupColor.matching(stroke.ink.color.cgColor), nil)
        default:
            return (nil, nil)
        }
    }

    // MARK: Selecting, moving, restyling, deleting

    /// The topmost mark at `point` (`Theme.markupHitSlop` around it): a box, circle, badge or
    /// text anywhere inside its frame; a line, arrow or stroke near its path.
    static func element(at point: CGPoint, in markup: PaperMarkup) -> ElementID? {
        let slop = Theme.markupHitSlop
        for element in markup.subelements.reversed() {
            switch element {
            case let shape as ShapeMarkup:
                if case .line = shape.shape {
                    let local = CGPoint(x: point.x - shape.frame.minX, y: point.y - shape.frame.minY)
                    let hit = shape.shape.path.copy(strokingWithWidth: shape.lineWidth + slop * 2, lineCap: .round,
                                                    lineJoin: .round, miterLimit: 1)
                    if hit.contains(local) { return element.elementID }
                } else if shape.frame.insetBy(dx: -slop, dy: -slop).contains(point) {
                    return element.elementID
                }
            case let stroke as PKStroke:
                guard stroke.renderBounds.insetBy(dx: -slop, dy: -slop).contains(point) else { continue }
                for sample in stroke.path.interpolatedPoints(by: .distance(4)) {
                    let at = sample.location.applying(stroke.transform)
                    if hypot(at.x - point.x, at.y - point.y) <= max(sample.size.width, sample.size.height) / 2 + slop {
                        return element.elementID
                    }
                }
            default:
                if element.renderFrame.insetBy(dx: -slop, dy: -slop).contains(point) { return element.elementID }
            }
        }
        return nil
    }

    /// The selection's bounds (what its handles surround).
    static func frame(of selection: Set<ElementID>, in markup: PaperMarkup) -> CGRect? {
        let frames = selection.compactMap { id -> CGRect? in
            guard let element = markup.subelements[id] else { return nil }
            if let shape = element as? ShapeMarkup, case .line = shape.shape { return element.renderFrame }
            if element is ShapeMarkup { return element.frame }
            return element.renderFrame
        }
        guard let first = frames.first else { return nil }
        return frames.dropFirst().reduce(first) { $0.union($1) }
    }

    /// The selection moved by `offset` (Pencil-space pixels).
    static func move(_ selection: Set<ElementID>, by offset: CGVector, in markup: inout PaperMarkup) {
        transform(selection, by: CGAffineTransform(translationX: offset.dx, y: offset.dy), in: &markup)
    }

    /// The selection stretched from `old` to `new` (its bounds before and after a handle's drag).
    static func resize(_ selection: Set<ElementID>, from old: CGRect, to new: CGRect, in markup: inout PaperMarkup) {
        guard old.width > 0, old.height > 0, new.width >= 1, new.height >= 1 else { return }
        let sx = new.width / old.width, sy = new.height / old.height
        let map = CGAffineTransform(translationX: new.minX, y: new.minY).scaledBy(x: sx, y: sy)
            .translatedBy(x: -old.minX, y: -old.minY)
        for id in selection {
            guard var element = markup.subelements[id] else { continue }
            if var shape = element as? ShapeMarkup, !isLine(shape) {
                // A box, circle, badge or text box: its frame, its outline's width unchanged.
                var frame = shape.frame.applying(map).standardized
                if badgeNumber(shape) != nil {
                    let side = max(frame.width, frame.height)
                    frame = CGRect(x: frame.midX - side / 2, y: frame.midY - side / 2, width: side, height: side)
                }
                shape.frame = frame
                markup.subelements.updateOrAppend(shape)
            } else {
                element.applyTransform(map)
                markup.subelements.updateOrAppend(element)
            }
        }
    }

    private static func transform(_ selection: Set<ElementID>, by transform: CGAffineTransform, in markup: inout PaperMarkup) {
        for id in selection {
            guard var element = markup.subelements[id] else { continue }
            element.applyTransform(transform)
            markup.subelements.updateOrAppend(element)
        }
    }

    static func delete(_ selection: Set<ElementID>, in markup: inout PaperMarkup) {
        for id in selection { markup.subelements.removeElement(for: id) }
    }

    /// The selection in `color` and/or `size` (the bar's Colour and Size with marks selected). A
    /// highlighter stroke keeps the highlight yellow; a badge keeps its number, a text box its words.
    static func restyle(_ selection: Set<ElementID>, color: MarkupColor?, size: MarkupSize?, in markup: inout PaperMarkup) {
        for id in selection {
            switch markup.subelements[id] {
            case var shape as ShapeMarkup:
                if let number = badgeNumber(shape) {
                    let newColor = color ?? MarkupColor.matching(shape.fillColor) ?? .red
                    var frame = shape.frame
                    if let size {
                        frame = CGRect(x: frame.midX - size.badgeDiameter / 2, y: frame.midY - size.badgeDiameter / 2,
                                       width: size.badgeDiameter, height: size.badgeDiameter)
                    }
                    shape.fillColor = newColor.cgColor
                    shape.frame = MarkupGeometry.fit(frame, in: markup.bounds)
                    shape.attributedText = badgeText(number, color: newColor, diameter: shape.frame.width)
                } else if isTextBox(shape) {
                    let words = String(shape.attributedText.characters)
                    let newColor = color ?? textColor(shape) ?? .red
                    let pointSize = size?.textSize ?? textPointSize(shape) ?? MarkupSize.medium.textSize
                    let attributed = textAttributes(words, color: newColor, pointSize: pointSize)
                    shape.attributedText = attributedString(attributed)
                    if size != nil {
                        var frame = shape.frame
                        frame.size = CGSize(width: max(textWidth(attributed, page: markup.bounds), 1),
                                            height: ceil(pointSize * 1.4) * CGFloat(words.components(separatedBy: .newlines).count) + pointSize * 0.4)
                        shape.frame = MarkupGeometry.fit(frame, in: markup.bounds)
                    }
                } else {
                    if let color { shape.strokeColor = color.cgColor }
                    if let size { shape.lineWidth = size.strokeWidth }
                }
                markup.subelements.updateOrAppend(shape)
            case var stroke as PKStroke:
                guard stroke.ink.inkType != .marker, let color else { continue }
                stroke.ink = PKInk(stroke.ink.inkType, color: platformColor(color.hex))
                markup.subelements.updateOrAppend(stroke)
            default:
                continue
            }
        }
    }

    static func isLine(_ shape: ShapeMarkup) -> Bool {
        if case .line = shape.shape { return true }
        return false
    }

    // MARK: Ink tools

    /// Pen: freehand in the chosen colour and size.
    static func penTool(color: MarkupColor, size: MarkupSize) -> PKInkingTool {
        PKInkingTool(.pen, color: platformColor(color.hex), width: size.penWidth)
    }

    /// Highlighter: the marker, always the highlight yellow (its strokes become Highlights).
    static func highlighterTool(size: MarkupSize) -> PKInkingTool {
        PKInkingTool(.marker, color: platformColor(Theme.markupHighlighter), width: size.highlighterWidth)
    }

    /// A freehand stroke through `points` (Pencil space) drawn with `tool` (the Mac's mouse pen).
    static func stroke(through points: [CGPoint], tool: PKInkingTool) -> PKStroke? {
        guard let first = points.first else { return nil }
        let samples = points.count == 1 ? [first, CGPoint(x: first.x + 0.5, y: first.y)] : points
        let start = Date()
        let size = CGSize(width: tool.width, height: tool.width)
        let controlPoints = samples.enumerated().map { index, point in
            PKStrokePoint(location: point, timeOffset: Double(index) * 0.008, size: size, opacity: 1, force: 1,
                          azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(tool.inkType, color: tool.color), path: PKStrokePath(controlPoints: controlPoints, creationDate: start))
    }

    // MARK: Text

    static func textAttributes(_ text: String, color: MarkupColor, pointSize: CGFloat) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = .left
        return NSAttributedString(string: text, attributes: [
            .font: font(Theme.markupTextFont, pointSize),
            .foregroundColor: platformColor(color.hex),
            .paragraphStyle: style
        ])
    }

    static func badgeText(_ number: Int, color: MarkupColor, diameter: CGFloat) -> AttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        return attributedString(NSAttributedString(string: "\(number)", attributes: [
            .font: font(Theme.markupBadgeFont, diameter * Theme.markupBadgeTextScale),
            .foregroundColor: platformColor(color.badgeTextHex),
            .paragraphStyle: style
        ]))
    }

    static func attributedString(_ attributed: NSAttributedString) -> AttributedString {
        #if os(macOS)
        (try? AttributedString(attributed, including: \.appKit)) ?? AttributedString(attributed.string)
        #else
        (try? AttributedString(attributed, including: \.uiKit)) ?? AttributedString(attributed.string)
        #endif
    }

    /// The width a text box needs for its longest line (a little extra so nothing wraps), at most the page's.
    static func textWidth(_ attributed: NSAttributedString, page: CGRect) -> CGFloat {
        let line = CTLineCreateWithAttributedString(attributed)
        let bounds = CTLineGetBoundsWithOptions(line, [])
        var widest = bounds.width
        for part in attributed.string.components(separatedBy: .newlines) where !part.isEmpty {
            let sub = NSAttributedString(string: part, attributes: attributed.attributes(at: 0, effectiveRange: nil))
            widest = max(widest, CTLineGetBoundsWithOptions(CTLineCreateWithAttributedString(sub), []).width)
        }
        let size = (attributed.attribute(.font, at: 0, effectiveRange: nil) as? PlatformFont)?.pointSize ?? 16
        return min(ceil(widest) + size, page.width)
    }

    private static func textColor(_ shape: ShapeMarkup) -> MarkupColor? {
        let ns = NSAttributedString(shape.attributedText)
        guard ns.length > 0, let color = ns.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? PlatformColor else { return nil }
        return MarkupColor.matching(color.cgColor)
    }

    private static func textPointSize(_ shape: ShapeMarkup) -> CGFloat? {
        let ns = NSAttributedString(shape.attributedText)
        guard ns.length > 0 else { return nil }
        return (ns.attribute(.font, at: 0, effectiveRange: nil) as? PlatformFont)?.pointSize
    }

    private static func font(_ name: String, _ size: CGFloat) -> PlatformFont {
        PlatformFont(name: name, size: size) ?? PlatformFont.systemFont(ofSize: size)
    }

    static func platformColor(_ hex: UInt32) -> PlatformColor {
        PlatformColor(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                      blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    }

    // MARK: Rendering

    /// The page's marks drawn over `page` (its picture at Pencil size), `size` pixels: the
    /// flattened `.png` Claude reads. `dark`: ink as on a dark page (PencilKit's adapted colours).
    static func image(_ markup: PaperMarkup, size: CGSize, page: CGImage, dark: Bool = false) async -> CGImage? {
        await layers(markup, size: size, dark: dark).composited(over: page, size: size, dark: dark)
    }

    /// The page's marks as the two pictures a page lays them with (`MarkupInkLayers`): its
    /// highlighter strokes alone and everything else, each `size` pixels, transparent around them.
    static func layers(_ markup: PaperMarkup, size: CGSize, dark: Bool = false) async -> MarkupInkLayers {
        let (highlights, marks) = split(markup)
        return MarkupInkLayers(highlights: await picture(highlights, size: size, dark: dark),
                               marks: await picture(marks, size: size, dark: dark))
    }

    /// The page's highlighter strokes, and everything else, as two pages of marks (order kept).
    static func split(_ markup: PaperMarkup) -> (highlights: PaperMarkup, marks: PaperMarkup) {
        var highlights = markup, marks = markup
        for element in markup.subelements {
            if let stroke = element as? PKStroke, MarkupInkLayers.isHighlighter(stroke) {
                marks.subelements.removeElement(for: element.elementID)
            } else {
                highlights.subelements.removeElement(for: element.elementID)
            }
        }
        return (highlights, marks)
    }

    /// `markup` alone on a transparent picture, `size` pixels (nil when it has no marks).
    private static func picture(_ markup: PaperMarkup, size: CGSize, dark: Bool) async -> CGImage? {
        let width = Int(size.width.rounded()), height = Int(size.height.rounded())
        guard !isEmpty(markup), width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        // PaperKit draws with a top-left origin.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        await markup.draw(in: context, frame: rect, options: RenderingOptions(darkUserInterfaceStyle: dark))
        return context.makeImage()
    }

    static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
#endif // SDK27
