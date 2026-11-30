import CoreGraphics
import Foundation

/// The markup bar's nine tools on PDFs and pictures (2026-11-18, Eddie: “for marking up documents,
/// i want them to be like clean shot … super useful”), in the bar's order. Every one is labeled.
/// Box, Circle, Line and Arrow draw what is dragged; Text and Number are placed with a click or
/// tap; Pen and Highlighter are freehand; Select moves, resizes, restyles and deletes. Pure.
enum MarkupTool: String, CaseIterable, Codable, Sendable {
    case select, box, circle, line, arrow, text, number, pen, highlighter

    var title: String {
        switch self {
        case .select: "Select"
        case .box: "Box"
        case .circle: "Circle"
        case .line: "Line"
        case .arrow: "Arrow"
        case .text: "Text"
        case .number: "Number"
        case .pen: "Pen"
        case .highlighter: "Highlighter"
        }
    }

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .box: "rectangle"
        case .circle: "circle"
        case .line: "line.diagonal"
        case .arrow: "arrow.up.right"
        case .text: "textformat"
        case .number: "1.circle"
        case .pen: "pencil.tip"
        case .highlighter: "highlighter"
        }
    }

    /// Drawn by dragging: the drag's start and end are the shape's corners (a line's ends).
    var dragsShape: Bool { [.box, .circle, .line, .arrow].contains(self) }
    /// Placed where the page is clicked or tapped.
    var placesOnTap: Bool { self == .text || self == .number }
    /// EC Pad takes the page's input itself (a drag or a tap) instead of the drawing engine.
    var capturesInput: Bool { dragsShape || placesOnTap }
    /// Freehand ink (PencilKit strokes: what Highlights and the stroke readers see).
    var inks: Bool { self == .pen || self == .highlighter }
}

/// The bar's colours, Red first (the starting colour). Each is labeled.
enum MarkupColor: String, CaseIterable, Codable, Sendable {
    case red, orange, yellow, green, blue, black, white

    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    var hex: UInt32 {
        switch self {
        case .red: Theme.markupRed
        case .orange: Theme.markupOrange
        case .yellow: Theme.markupYellow
        case .green: Theme.markupGreen
        case .blue: Theme.markupBlue
        case .black: Theme.markupBlack
        case .white: Theme.markupWhite
        }
    }

    var cgColor: CGColor { Self.cgColor(hex) }

    /// A Number badge's digits on this colour: white, black on the light ones.
    var badgeTextHex: UInt32 { self == .yellow || self == .white ? Theme.markupBlack : Theme.markupBadgeText }

    static func cgColor(_ hex: UInt32) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    }

    /// The bar's colour nearest to `color` (a mark's), or nil when it is none of them.
    static func matching(_ color: CGColor?) -> MarkupColor? {
        guard let color, let srgb = color.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
              let parts = srgb.components, parts.count >= 3 else { return nil }
        let rgb = (UInt32((parts[0] * 255).rounded()) << 16) | (UInt32((parts[1] * 255).rounded()) << 8) | UInt32((parts[2] * 255).rounded())
        return allCases.first { $0.hex == rgb }
    }
}

/// Small, Medium, Large: a shape's and the pen's stroke, text's point size, a badge's diameter.
enum MarkupSize: String, CaseIterable, Codable, Sendable {
    case small, medium, large

    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    private var index: Int { Self.allCases.firstIndex(of: self) ?? 1 }

    var strokeWidth: CGFloat { Theme.markupStrokeWidths[index] }
    var penWidth: CGFloat { Theme.markupPenWidths[index] }
    var highlighterWidth: CGFloat { Theme.markupHighlighterWidths[index] }
    var textSize: CGFloat { Theme.markupTextSizes[index] }
    var badgeDiameter: CGFloat { Theme.markupBadgeDiameters[index] }

    /// The size whose stroke is `width` (a shape's), else nil.
    static func matching(strokeWidth width: CGFloat) -> MarkupSize? {
        allCases.first { abs($0.strokeWidth - width) < 0.5 }
    }
}

/// The chosen tool, colour and size, remembered across launches (`ecpad.markup.*`).
struct MarkupToolSettings: Equatable, Sendable {
    var tool: MarkupTool = .pen
    var color: MarkupColor = .red
    var size: MarkupSize = .medium

    static let toolKey = "ecpad.markup.tool"
    static let colorKey = "ecpad.markup.color"
    static let sizeKey = "ecpad.markup.size"

    static func load(_ defaults: UserDefaults = .standard) -> MarkupToolSettings {
        var settings = MarkupToolSettings()
        if let tool = defaults.string(forKey: toolKey).flatMap(MarkupTool.init(rawValue:)) { settings.tool = tool }
        if let color = defaults.string(forKey: colorKey).flatMap(MarkupColor.init(rawValue:)) { settings.color = color }
        if let size = defaults.string(forKey: sizeKey).flatMap(MarkupSize.init(rawValue:)) { settings.size = size }
        return settings
    }

    func save(_ defaults: UserDefaults = .standard) {
        defaults.set(tool.rawValue, forKey: Self.toolKey)
        defaults.set(color.rawValue, forKey: Self.colorKey)
        defaults.set(size.rawValue, forKey: Self.sizeKey)
    }
}

/// Where a drag or a tap puts a mark, in a page's Pencil space. Pure.
enum MarkupGeometry {
    /// The rectangle a drag from `start` to `end` spans, kept inside `page`; nil for a drag too
    /// short to be a shape (`Theme.markupMinimumDrag`).
    static func dragRect(from start: CGPoint, to end: CGPoint, in page: CGRect) -> CGRect? {
        guard isDrag(from: start, to: end) else { return nil }
        let a = clamp(start, to: page), b = clamp(end, to: page)
        let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        return rect.width < 1 && rect.height < 1 ? nil : rect
    }

    static func isDrag(from start: CGPoint, to end: CGPoint) -> Bool {
        hypot(end.x - start.x, end.y - start.y) >= Theme.markupMinimumDrag
    }

    static func clamp(_ point: CGPoint, to page: CGRect) -> CGPoint {
        CGPoint(x: min(max(point.x, page.minX), page.maxX), y: min(max(point.y, page.minY), page.maxY))
    }

    /// A Number badge of `diameter` centred on `point`, moved fully onto `page`.
    static func badgeFrame(at point: CGPoint, diameter: CGFloat, in page: CGRect) -> CGRect {
        fit(CGRect(x: point.x - diameter / 2, y: point.y - diameter / 2, width: diameter, height: diameter), in: page)
    }

    /// A text box for `lines` lines of `size` points whose first line starts at `point` (its top
    /// left a little above the point, as a caret's), `width` wide, moved onto `page`.
    static func textFrame(at point: CGPoint, size: CGFloat, width: CGFloat, lines: Int = 1, in page: CGRect) -> CGRect {
        let height = ceil(size * 1.4) * CGFloat(max(1, lines)) + size * 0.4
        return fit(CGRect(x: point.x, y: point.y - size * 0.7, width: width, height: height), in: page)
    }

    /// `rect` moved (never resized below the page) so it lies on `page`.
    static func fit(_ rect: CGRect, in page: CGRect) -> CGRect {
        var result = rect
        result.size.width = min(rect.width, page.width)
        result.size.height = min(rect.height, page.height)
        result.origin.x = min(max(result.minX, page.minX), page.maxX - result.width)
        result.origin.y = min(max(result.minY, page.minY), page.maxY - result.height)
        return result
    }

    /// The next Number: one more than the highest already on the document, starting at 1.
    static func nextNumber(after numbers: [Int]) -> Int { (numbers.max() ?? 0) + 1 }

    /// A badge's text as its number ("12" → 12); anything but digits is not a badge.
    static func badgeNumber(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 4, trimmed.allSatisfy(\.isASCII), trimmed.allSatisfy(\.isNumber) else { return nil }
        return Int(trimmed)
    }

    /// The outline a drag shows while it lasts, in the canvas's own points: a box, an ellipse, a
    /// line, or a line with a head `headLength` long.
    static func previewPath(_ tool: MarkupTool, from a: CGPoint, to b: CGPoint, headLength: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        switch tool {
        case .box: path.addRect(rect)
        case .circle: path.addEllipse(in: rect)
        case .line, .arrow:
            path.move(to: a)
            path.addLine(to: b)
            if tool == .arrow {
                let angle = atan2(b.y - a.y, b.x - a.x)
                for turn in [CGFloat.pi * 0.85, -CGFloat.pi * 0.85] {
                    path.move(to: b)
                    path.addLine(to: CGPoint(x: b.x + headLength * cos(angle + turn), y: b.y + headLength * sin(angle + turn)))
                }
            }
        default: break
        }
        return path
    }
}

/// Exact page frames for the iOS document annotator's zooming scroll view (`PaperAnnotatorView`).
/// Computing every page's frame up front from `pageSizes` gives exact total height for documents
/// of any length (no lazy-stack height-estimation jumps) and O(log N) visible-page lookup. Pure.
struct PaperDocumentLayout: Equatable, Sendable {
    static let minimumZoom: CGFloat = 1
    static let maximumZoom: CGFloat = 5

    let frames: [CGRect]
    let contentSize: CGSize

    /// Lays out `pageSizes` vertically inside `viewportWidth` with `padding` around the stack and
    /// `spacing` between pages (plus `topOffset` for any header above the first page).
    init(pageSizes: [CGSize], viewportWidth: CGFloat, padding: CGFloat, spacing: CGFloat, topOffset: CGFloat = 0) {
        let width = max(viewportWidth - padding * 2, 1)
        var y = padding + topOffset
        var result: [CGRect] = []
        result.reserveCapacity(pageSizes.count)
        for size in pageSizes {
            let height = size.width > 0 ? width * size.height / size.width : width
            result.append(CGRect(x: padding, y: y, width: width, height: height))
            y += height + spacing
        }
        if !pageSizes.isEmpty { y -= spacing }
        self.frames = result
        self.contentSize = CGSize(width: max(viewportWidth, 1), height: max(y + padding, 1))
    }

    /// Indices of pages whose vertical span intersects `range`, in O(log N).
    func indices(inVerticalRange range: ClosedRange<CGFloat>) -> Range<Int> {
        guard !frames.isEmpty, range.lowerBound <= range.upperBound else { return 0..<0 }
        var lo = 0, hi = frames.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if frames[mid].maxY < range.lowerBound { lo = mid + 1 } else { hi = mid }
        }
        let start = lo
        hi = frames.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if frames[mid].minY <= range.upperBound { lo = mid + 1 } else { hi = mid }
        }
        return start..<lo
    }

    /// The page index and normalized vertical position at the center of `visibleRect` (content
    /// coordinates), so resizing (fold/unfold, rotation) returns to the same reading spot.
    func anchor(for visibleRect: CGRect) -> (page: Int, yFraction: CGFloat)? {
        guard !frames.isEmpty else { return nil }
        let midY = visibleRect.midY
        let index = indices(inVerticalRange: midY...midY).first
            ?? (midY < frames[0].minY ? 0 : frames.count - 1)
        let frame = frames[index]
        let fraction = frame.height > 0 ? (midY - frame.minY) / frame.height : 0
        return (index, min(max(fraction, 0), 1))
    }

    /// Content offset `y` placing `anchor` at the vertical center of a viewport `viewportHeight`
    /// tall at `zoomScale`, clamped to `[minY, maxY]`.
    func offsetY(for anchor: (page: Int, yFraction: CGFloat), viewportHeight: CGFloat,
                 zoomScale: CGFloat, topInset: CGFloat, bottomInset: CGFloat) -> CGFloat {
        guard frames.indices.contains(anchor.page) else { return -topInset }
        let frame = frames[anchor.page]
        let contentY = (frame.minY + frame.height * anchor.yFraction) * zoomScale
        let raw = contentY - viewportHeight / 2
        let minY = -topInset
        let maxY = max(minY, contentSize.height * zoomScale + bottomInset - viewportHeight)
        return min(max(raw, minY), maxY)
    }

    /// Origin of the zoomed content view inside `viewportSize` so a document narrower than the
    /// viewport stays horizontally centered.
    static func contentOrigin(scaledContentSize: CGSize, viewportSize: CGSize) -> CGPoint {
        let x = scaledContentSize.width < viewportSize.width ? (viewportSize.width - scaledContentSize.width) / 2 : 0
        return CGPoint(x: max(x, 0), y: 0)
    }
}
