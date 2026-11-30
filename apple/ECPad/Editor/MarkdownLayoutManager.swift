import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// TextKit 1 layout manager that paints what the attribute system can't express:
/// the rounded panel behind fenced code blocks, the left rule beside blockquotes
/// (`.mdBlock`), and list bullets / task boxes in place of hidden list prefixes
/// (`.mdListMarker`), the fold chevron beside a "Supporting excerpts" label
/// (`.mdExcerpts`), and pictures in image paragraphs (`.mdImage`). All of it follows the
/// text; none of it depends on the caret, except Focus On dimming, which only ever changes
/// colors, and a selected picture's tint.
final class MarkdownLayoutManager: NSLayoutManager {
    /// Replaced when the writer's text preferences change (`EditorController.setTypography`).
    var theme: Theme {
        didSet { bodyFont = theme.editorFont(size: theme.editorSize) }
    }
    private var bodyFont: PlatformFont
    /// Wide-pane optical margins: top-level bullets, task boxes, fold chevrons and plain
    /// blockquote rules hang in the left margin (`x < 0` in container coordinates).
    var outdentMargins = false
    /// Maximum leftward reach (pt) painted into the left optical margin, for dirty-rect expansion.
    var opticalMarginReach: CGFloat {
        outdentMargins ? (max(bodyFont.pointSize * theme.listIndent, theme.space4 + theme.quoteRuleWidth) + theme.space3).rounded(.up) : 0
    }
    /// Focus On: the characters that keep full color (nil = no dimming). Everything
    /// else draws in `focusDimFg`: glyphs (on iOS here; on the Mac via temporary
    /// attributes set by `EditorController`), bullets, task boxes and block chrome.
    var focusRange: NSRange?
    /// After each finished piece of layout (the Mac's margin notes follow the lines).
    var onLayoutCompleted: (() -> Void)?
    /// The text view's selection (kept by `EditorController`): a picture it covers draws tinted.
    var selectedRange = NSRange(location: 0, length: 0)
    /// The open margin conversation's block and exact quoted passage. Collapsed threads set both
    /// to nil, so their text keeps no persistent block treatment.
    var marginThreadRange: NSRange?
    var editingTableRange: NSRange?
    var marginThreadUnderlineRange: NSRange?
    #if os(iOS)
    /// True while `super.drawGlyphs` draws a dimmed piece (read by `showCGGlyphs`).
    private var dimsGlyphs = false
    /// The text container's x in its view (`textContainerInset.left`, kept by the view's layout):
    /// the Mac asks its view (`textContainerOrigin`), UIKit's container has none to ask.
    var containerLeft: CGFloat = 0
    #endif

    /// True when `chars` lies wholly outside the focused unit.
    func isDimmed(_ chars: NSRange) -> Bool {
        guard let focus = focusRange else { return false }
        if focus.length == 0 { return true }
        return NSIntersectionRange(chars, focus).length == 0
    }

    init(theme: Theme) {
        self.theme = theme
        bodyFont = theme.editorFont(size: theme.editorSize)
        super.init()
        delegate = self
    }

    required init?(coder: NSCoder) {
        theme = .standard
        bodyFont = Theme.standard.editorFont(size: Theme.standard.editorSize)
        super.init(coder: coder)
        delegate = self
    }

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        guard let storage = textStorage else { return super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin) }
        let chars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        #if os(iOS)
        if let focus = focusRange {
            // No temporary attributes on iOS: draw the focused piece as is and the
            // pieces around it dimmed (colors only; glyph positions are untouched).
            let lit = NSIntersectionRange(chars, focus)
            var pieces = Typewriter.dimmedRanges(whole: chars, focus: focus).map { ($0, true) }
            if lit.length > 0 { pieces.append((lit, false)) }
            for (range, dim) in pieces {
                dimsGlyphs = dim
                super.drawGlyphs(forGlyphRange: glyphRange(forCharacterRange: range, actualCharacterRange: nil), at: origin)
            }
            dimsGlyphs = false
        } else {
            super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
        }
        #else
        super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
        #endif
        storage.enumerateAttribute(.mdListMarker, in: chars, options: .longestEffectiveRangeNotRequired) { value, range, _ in
            guard let kind = value as? String, let marker = listMarker(range) else { return }
            #if os(macOS)
            if outdentMargins, marker.center.x < 0 { return }
            #endif
            drawListMarker(kind, prefix: range, marker: marker, origin: origin, dimmed: isDimmed(range))
        }
        storage.enumerateAttribute(.mdImage, in: chars, options: []) { value, range, _ in
            guard let block = value as? ImageBlock, let whole = imageRange(at: range.location),
                  let rect = imageRect(for: whole, block: block) else { return }
            let selected = NSIntersectionRange(selectedRange, whole).length == whole.length
            drawImage(block, in: rect.offsetBy(dx: origin.x, dy: origin.y), selected: selected, dimmed: isDimmed(whole))
        }
        #if os(iOS)
        drawTables(inCharacterRange: chars, at: origin)
        #endif
        storage.enumerateAttribute(.mdExcerpts, in: chars, options: .longestEffectiveRangeNotRequired) { value, range, _ in
            guard let state = value as? String, range.length > 0, let center = excerptsChevronCenter(for: range) else { return }
            #if os(macOS)
            if outdentMargins, center.x < 0 { return }
            #endif
            drawChevron(expanded: state == MarkdownHighlighter.Excerpts.expanded,
                        at: CGPoint(x: origin.x + center.x, y: origin.y + center.y), dimmed: isDimmed(range))
        }
    }

    // MARK: Pictures

    /// The whole image paragraph (its characters) holding character `index`, if any.
    func imageRange(at index: Int) -> NSRange? {
        // Most characters are no picture's: answer from the one attribute before any range work.
        guard let storage = textStorage, index >= 0, index < storage.length,
              storage.attribute(.mdImage, at: index, effectiveRange: nil) is ImageBlock else { return nil }
        let para = storage.uncopiedString.paragraphRange(for: NSRange(location: index, length: 0))
        var whole = NSRange(location: 0, length: 0)
        guard storage.attribute(.mdImage, at: index, longestEffectiveRange: &whole, in: para) is ImageBlock else { return nil }
        return whole
    }

    /// Where the picture of the image paragraph `range` is drawn (text-container coordinates):
    /// at its line's left edge (in a quote, an excerpt box, `excerptPad` in, the box's inner edge),
    /// `editorImageSpacing` below the line's top, `block.size` (narrowed to the room left when the
    /// column shrank since it was styled).
    func imageRect(for range: NSRange, block: ImageBlock) -> CGRect? {
        guard let storage = textStorage, let container = textContainers.first, range.length > 0 else { return nil }
        let glyph = glyphIndexForCharacter(at: range.location)
        guard glyph < numberOfGlyphs else { return nil }
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let inset = storage.attribute(.mdBlock, at: range.location, effectiveRange: nil) as? String == MarkdownHighlighter.Block.quote
            ? theme.excerptPad : 0
        var size = block.size
        let room = max(1, container.size.width - line.minX - 2 * inset)
        if size.width > room { size = CGSize(width: room, height: (size.height * room / size.width).rounded()) }
        return CGRect(x: line.minX + inset, y: line.minY + theme.editorImageSpacing, width: size.width, height: size.height)
    }

    /// The caret right before or after a picture (`index` at an image paragraph's start or end):
    /// beside it, as tall as it (container coordinates). Nil anywhere else.
    func imageCaretRect(at index: Int, width: CGFloat) -> CGRect? {
        guard let storage = textStorage else { return nil }
        for (i, before) in [(index, true), (index - 1, false)] {
            guard let whole = imageRange(at: i), before ? whole.location == index : NSMaxRange(whole) == index,
                  let block = storage.attribute(.mdImage, at: whole.location, effectiveRange: nil) as? ImageBlock,
                  let rect = imageRect(for: whole, block: block) else { continue }
            let x = before ? rect.minX - theme.editorImageCaretGap - width : rect.maxX + theme.editorImageCaretGap
            return CGRect(x: x, y: rect.minY, width: width, height: rect.height)
        }
        return nil
    }

    private var images: EditorImages? { (textStorage as? MarkdownTextStorage)?.images }
    private var tables: EditorTables? { (textStorage as? MarkdownTextStorage)?.tables }

    // MARK: Tables

    private func drawTables(inCharacterRange chars: NSRange, at origin: CGPoint) {
        guard let storage = textStorage else { return }
        drawWideBoxes(inCharacterRange: chars, at: origin)
        var drawn = Set<Int>()
        storage.enumerateAttribute(.mdTable, in: chars, options: []) { value, range, _ in
            guard let block = value as? TableBlock, let whole = tableRange(at: range.location),
                  drawn.insert(whole.location).inserted,
                  let rect = tableRect(for: whole, block: block) else { return }
            drawTableTints(whole, at: origin)
            tables?.draw(block, in: rect.offsetBy(dx: origin.x, dy: origin.y), theme: theme, dimmed: isDimmed(whole))
        }
    }

    // MARK: Excerpt boxes

    /// The excerpt box (`ExcerptBox`: its `> [!excerpt]` line through its last `>` line) holding `index`.
    func excerptRun(at index: Int) -> NSRange? {
        guard let box = boxIndex?.box(containing: index), !isCode(box) else { return nil }
        return box
    }

    /// Every excerpt box of the text (one written in a fenced code block is code, not a box).
    func excerptBoxes() -> [NSRange] { (boxIndex?.boxes ?? []).filter { !isCode($0) } }

    /// The excerpt boxes overlapping `range` or holding its location (code ones left out).
    func excerptBoxes(touching range: NSRange) -> [NSRange] { (boxIndex?.boxes(touching: range) ?? []).filter { !isCode($0) } }

    /// Where the text's boxes are, from the characters alone (`ExcerptBoxIndex`, kept by the storage
    /// through every edit), never per drawn line. Styling is never part of that answer: a long note
    /// is styled in background chunks after its first draw (`MarkdownTextStorage.load`), and an answer
    /// that required styled lines kept the first draw's (2026-11-12, build 146: the 20 boxes past a
    /// 35 KB Highlights page's first chunk drew as plain quotes, a rule through their tables). The
    /// panel itself is drawn only behind quote-styled lines (`drawBackground`).
    private var boxIndex: ExcerptBoxIndex? { (textStorage as? MarkdownTextStorage)?.excerptBoxes }

    /// The box's first line is styled as fenced code (asked live: a line not styled yet is not code).
    private func isCode(_ box: NSRange) -> Bool {
        guard let storage = textStorage, box.location < storage.length else { return true }
        return storage.attribute(.mdBlock, at: box.location, effectiveRange: nil) as? String == MarkdownHighlighter.Block.code
    }

    /// The panel behind an excerpt box (text-container coordinates): its lines, across the column.
    func excerptPanel(_ run: NSRange) -> CGRect? {
        guard let container = textContainers.first, let lines = tableLineSpan(run) else { return nil }
        return CGRect(x: 0, y: lines.minY, width: container.size.width, height: lines.height)
    }

    /// `rect` with its top and bottom on whole points. A box's panel is filled by more than one
    /// pass (the background pass once per quote run and per drawn range, a grown box's sides with
    /// the grid); an edge row only partly covered darkened with every fill, so the column's part
    /// of a grown box's top edge was brighter than its sides on black (46 against 24).
    static func wholeRows(_ rect: CGRect) -> CGRect {
        let top = rect.minY.rounded()
        return CGRect(x: rect.minX, y: top, width: rect.width, height: rect.maxY.rounded() - top)
    }

    /// A box holding a table wider than its padding (2026-11-13: such a table takes its own width,
    /// up to the pane): the box grown round the grid, its padding on both sides (text-container
    /// coordinates); nil for a box whose tables fit, which keeps the column.
    func widePanel(_ box: NSRange) -> CGRect? {
        guard let storage = textStorage, let container = textContainers.first, let panel = excerptPanel(box) else { return nil }
        var wide: CGRect?
        for table in wholeTables(in: box) {
            guard let block = storage.attribute(.mdTable, at: table.location, effectiveRange: nil) as? TableBlock,
                  let grid = tableRect(for: table, block: block), grid.width > container.size.width - 2 * theme.excerptPad else { continue }
            let band = CGRect(x: grid.minX - theme.excerptPad, y: panel.minY, width: grid.width + 2 * theme.excerptPad, height: panel.height)
            wide = wide.map { $0.union(band) } ?? band
        }
        return wide.map { $0.union(panel) }
    }

    /// A grown box's parts past the text column, before the grid, in the pass that may paint past
    /// the column (the column's part is the background pass's, square-cornered): the rounded grown
    /// panel, clipped to either side of the column.
    private func drawWideBoxes(inCharacterRange chars: NSRange, at origin: CGPoint) {
        guard let container = textContainers.first else { return }
        for box in excerptBoxes(touching: chars) where NSIntersectionRange(box, chars).length > 0 || NSLocationInRange(chars.location, box) {
            guard let wide = widePanel(box) else { continue }
            #if os(macOS)
            guard let context = NSGraphicsContext.current?.cgContext else { continue }
            #else
            guard let context = UIGraphicsGetCurrentContext() else { continue }
            #endif
            context.saveGState()
            // Clipped by x only (a clip edge on the panel's own edge would thin its antialiased row).
            let left = CGRect(x: wide.minX - 1, y: wide.minY - 1, width: max(0, 1 - wide.minX), height: wide.height + 2)
            let right = CGRect(x: container.size.width, y: wide.minY - 1, width: max(0, wide.maxX + 1 - container.size.width), height: wide.height + 2)
            context.clip(to: [left.offsetBy(dx: origin.x, dy: origin.y), right.offsetBy(dx: origin.x, dy: origin.y)])
            theme.excerptBg.platform.withAlphaComponent(isDimmed(box) ? theme.focusChromeAlpha : 1).setFill()
            path(roundedRect: Self.wholeRows(wide.offsetBy(dx: origin.x, dy: origin.y)), radius: theme.glassBlockRadius).fill()
            context.restoreGState()
        }
    }

    /// Behind a table's grid (whose fills are clear), in the pass that may paint past the text
    /// column: the note's highlights on its rows and, on the Mac, the selection's rows, each
    /// across the grid's full drawn width (2026-11-12). iOS draws its selection itself
    /// (`EditorTextView.selectionRects(for:)` gives it the same rows).
    private func drawTableTints(_ whole: NSRange, at origin: CGPoint) {
        if let markdown = textStorage as? MarkdownTextStorage {
            for range in markdown.noteHighlights.values where NSIntersectionRange(range, whole).length > 0 {
                theme.mdHighlightBg.platform.withAlphaComponent(isDimmed(whole) ? theme.focusChromeAlpha : 1).setFill()
                for row in tableRowRects(for: NSIntersectionRange(range, whole)) { fillRounded(row.offsetBy(dx: origin.x, dy: origin.y)) }
            }
        }
        #if os(macOS)
        let selection = NSIntersectionRange(selectedRange, whole)
        guard selection.length > 0, let view = textContainers.first?.textView else { return }
        let active = view.window?.isKeyWindow == true && view.window?.firstResponder === view
        let color = active ? (view.selectedTextAttributes[.backgroundColor] as? NSColor ?? theme.editorSelection.platform)
            : NSColor.unemphasizedSelectedTextBackgroundColor
        color.setFill()
        for row in tableRowRects(for: selection) { row.offsetBy(dx: origin.x, dy: origin.y).fill(using: .sourceOver) }
        #endif
    }

    #if os(macOS)
    /// Paint optical margin chrome that hangs left of the text container (`x < 0`: hanging highlight
    /// strips, plain blockquote rules, level-0 bullets/checkboxes/numbers and fold chevrons) after
    /// AppKit's container clip is restored.
    func drawOutdentedChrome(in dirtyRect: CGRect, at origin: CGPoint) {
        guard outdentMargins, let storage = textStorage, let container = textContainers.first else { return }
        let band = CGRect(x: 0, y: dirtyRect.minY - origin.y,
                          width: container.size.width, height: dirtyRect.height)
        let glyphs = glyphRange(forBoundingRect: band, in: container)
        guard glyphs.length > 0 else { return }
        let chars = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)

        // 1. Left-margin slices of highlights that wrap outdented list markers.
        let stored = (storage as? MarkdownTextStorage).map { Array($0.noteHighlights.values) } ?? []
        let whole = NSRange(location: 0, length: storage.length)
        var ranges = stored
        storage.enumerateAttribute(.mdHighlight, in: chars, options: []) { value, range, _ in
            guard value != nil else { return }
            var run = range
            _ = storage.attribute(.mdHighlight, at: range.location, longestEffectiveRange: &run, in: whole)
            if !ranges.contains(run) { ranges.append(run) }
        }
        for range in ranges {
            guard NSIntersectionRange(NSIntersectionRange(range, whole), chars).length > 0,
                  tableRange(at: range.location) == nil, imageRange(at: range.location) == nil else { continue }
            theme.mdHighlightBg.platform.withAlphaComponent(isDimmed(range) ? theme.focusChromeAlpha : 1).setFill()
            for rect in highlightRects(for: range) where rect.minX < 0 {
                let leftSlice = CGRect(x: origin.x + rect.minX, y: origin.y + rect.minY,
                                       width: min(rect.width, -rect.minX), height: rect.height)
                leftSlice.fill(using: .sourceOver)
            }
        }

        // 2. Plain blockquote vertical rules (ExcerptBoxes keep their card inside the column).
        storage.enumerateAttribute(.mdBlock, in: chars) { value, range, _ in
            guard (value as? String) == MarkdownHighlighter.Block.quote else { return }
            let text = storage.uncopiedString
            var plain = [range]
            for box in excerptBoxes(touching: range) {
                let lines = text.paragraphRange(for: box)
                guard NSIntersectionRange(lines, range).length > 0 else { continue }
                plain = plain.flatMap { Self.subtracting(lines, from: $0) }
            }
            let alpha = isDimmed(range) ? theme.focusChromeAlpha : 1
            for piece in plain { drawPlainQuoteRule(for: piece, origin: origin, alpha: alpha) }
        }

        // 3. Outdented level-0 list markers (bullets, task boxes, ordered numbers).
        storage.enumerateAttribute(.mdListMarker, in: chars, options: .longestEffectiveRangeNotRequired) { value, range, _ in
            guard let kind = value as? String, let marker = listMarker(range), marker.center.x < 0 else { return }
            drawListMarker(kind, prefix: range, marker: marker, origin: origin, dimmed: isDimmed(range))
        }

        // 4. Outdented fold chevrons.
        storage.enumerateAttribute(.mdExcerpts, in: chars, options: .longestEffectiveRangeNotRequired) { value, range, _ in
            guard let state = value as? String, range.length > 0,
                  let center = excerptsChevronCenter(for: range), center.x < 0 else { return }
            drawChevron(expanded: state == MarkdownHighlighter.Excerpts.expanded,
                        at: CGPoint(x: origin.x + center.x, y: origin.y + center.y), dimmed: isDimmed(range))
        }
    }

    /// Paint the full table viewport with the view's clip after native prose drawing,
    /// including redraws confined to either prose margin.
    func drawTables(in dirtyRect: CGRect, at origin: CGPoint) {
        guard tables?.hasTables == true, let container = textContainers.first else { return }
        let band = CGRect(x: 0, y: dirtyRect.minY - origin.y,
                          width: container.size.width, height: dirtyRect.height)
        let glyphs = glyphRange(forBoundingRect: band, in: container)
        drawTables(inCharacterRange: characterRange(forGlyphRange: glyphs, actualGlyphRange: nil), at: origin)
    }
    #endif

    func tableRange(at index: Int) -> NSRange? {
        // Outside a table the longest-range walk below would cross every attribute run of the note.
        guard let storage = textStorage, index >= 0, index < storage.length,
              storage.attribute(.mdTable, at: index, effectiveRange: nil) is TableBlock else { return nil }
        var whole = NSRange(location: 0, length: 0)
        guard storage.attribute(.mdTable, at: index, longestEffectiveRange: &whole,
                                in: NSRange(location: 0, length: storage.length)) is TableBlock else { return nil }
        return whole
    }

    /// Wide grids bleed equally beyond the text measure; small grids keep the text's left edge.
    /// While the project rail shows in the pane's left margin, a wide grid starts no further left
    /// than the rail's far gutter (`EditorTables.leadingReserve`, 2026-11-17: it was drawn over it).
    /// Every consumer (drawing, interaction, cell overlays and accessibility) uses this viewport.
    func tableRect(for range: NSRange, block: TableBlock) -> CGRect? {
        guard range.length > 0, let container = textContainers.first else { return nil }
        let glyph = glyphIndexForCharacter(at: range.location)
        guard glyph < numberOfGlyphs else { return nil }
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let centeredLeft = line.minX - max(0, (block.size.width - container.size.width) / 2)
        let reserve = tables?.leadingReserve ?? 0
        #if os(macOS)
        var left = container.textView.map { view in
            guard block.size.width > container.size.width else { return line.minX }
            // The prose can shift for margin notes; the wide table stays centered on the pane.
            let centered = (view.bounds.width - block.size.width) / 2
            return (reserve > 0 ? max(centered, reserve) : centered) - view.textContainerOrigin.x
        } ?? centeredLeft
        #else
        var left = reserve > 0 && block.size.width > container.size.width ? max(centeredLeft, reserve - containerLeft) : centeredLeft
        #endif
        // In an excerpt box (a highlight) a table that fits inside the box's padding starts at its
        // inner left, as the box's text does; a wider one is as wide as its content (up to the
        // pane, `EditorTables.block`) and centered on the box, past the column on the pane as
        // above, so it grows evenly past both of the box's edges (2026-11-13).
        if excerptRun(at: range.location) != nil, block.size.width <= container.size.width {
            let inner = container.size.width - 2 * theme.excerptPad
            left = block.size.width <= inner ? line.minX + theme.excerptPad
                : line.minX + (container.size.width - block.size.width) / 2
        }
        return CGRect(x: left, y: line.minY + theme.tableSpacing,
                      width: block.size.width, height: block.size.height)
    }

    /// Hidden source glyphs have no useful accessibility/text-input bounds of their own.
    func tableRect(containing range: NSRange) -> CGRect? {
        guard let storage = textStorage, let whole = tableRange(at: range.location),
              NSMaxRange(range) <= NSMaxRange(whole),
              let block = storage.attribute(.mdTable, at: whole.location, effectiveRange: nil) as? TableBlock else { return nil }
        ensureLayout(forCharacterRange: whole)
        return tableRect(for: whole, block: block)
    }

    /// Where the table rows `range` touches are drawn (text-container coordinates): one rect per
    /// row across the grid's full drawn width (wider than the text column when the table is), the
    /// header and its separator line as the first row. Empty when `range` touches no table. A
    /// selection or a highlight over a table fills these, never the column's line fragments.
    func tableRowRects(for range: NSRange) -> [CGRect] {
        guard let storage = textStorage as? MarkdownTextStorage else { return [] }
        let text = storage.uncopiedString
        var out: [CGRect] = []
        for whole in wholeTables(in: NSRange(location: range.location, length: max(range.length, 1)))
        where NSIntersectionRange(whole, range).length > 0 || (range.length == 0 && NSLocationInRange(range.location, whole)) {
            guard let block = storage.attribute(.mdTable, at: whole.location, effectiveRange: nil) as? TableBlock,
                  let rect = tableRect(for: whole, block: block) else { continue }
            let lines = SelectionPieces.lineRanges(of: block.table.replacingRange(whole), in: text)
            var rows = IndexSet()
            for (index, line) in lines.enumerated() where NSIntersectionRange(NSRange(location: line.location, length: line.length + 1), range).length > 0 {
                rows.insert(max(0, index - 1))
            }
            var y = rect.minY
            for (row, height) in block.rowHeights.enumerated() {
                if rows.contains(row) { out.append(CGRect(x: rect.minX, y: y, width: rect.width, height: height)) }
                y += height
            }
        }
        return out
    }

    /// `rects` with every band of `spans` cut out (a rect over several lines keeps what is above
    /// and below a table). Pure.
    static func cutting(_ spans: [CGRect], from rects: [CGRect]) -> [CGRect] {
        var pieces = rects
        for span in spans {
            pieces = pieces.flatMap { rect -> [CGRect] in
                guard rect.maxY > span.minY + 1.5, rect.minY < span.maxY - 1.5 else { return [rect] }
                var out: [CGRect] = []
                if span.minY - rect.minY > 0.5 { out.append(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: span.minY - rect.minY)) }
                if rect.maxY - span.maxY > 0.5 { out.append(CGRect(x: rect.minX, y: span.maxY, width: rect.width, height: rect.maxY - span.maxY)) }
                return out
            }
        }
        return pieces
    }

    /// `range` without the characters of `cut`: up to two pieces, the empty ones left out. Pure.
    static func subtracting(_ cut: NSRange, from range: NSRange) -> [NSRange] {
        guard NSIntersectionRange(cut, range).length > 0 else { return [range] }
        let before = NSRange(location: range.location, length: max(0, cut.location - range.location))
        let after = NSRange(location: NSMaxRange(cut), length: max(0, NSMaxRange(range) - NSMaxRange(cut)))
        return [before, after].filter { $0.length > 0 }
    }

    /// Every table `range` touches, each whole (the storage's runs are clipped to the range asked).
    func wholeTables(in range: NSRange) -> [NSRange] {
        guard let storage = textStorage as? MarkdownTextStorage else { return [] }
        var seen = Set<Int>()
        return storage.tableRanges(in: range).compactMap { tableRange(at: $0.location) }.filter { seen.insert($0.location).inserted }
    }

    /// The vertical span of a table's own lines (the space above and below its grid included): the
    /// column's selection rects inside it are replaced by the grid's rows. An excerpt box's panel
    /// spans its lines the same way (`excerptPanel`).
    func tableLineSpan(_ whole: NSRange) -> CGRect? {
        let glyphs = glyphRange(forCharacterRange: whole, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        var span = CGRect.null
        enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, _ in span = span.union(rect) }
        return span.isNull ? nil : span
    }

    /// The tables (whole) whose lines are laid out at `y` (text-container coordinates): a table's
    /// first line is as tall as its grid (`tableParagraph`), so a point on a grid is on that line.
    /// Only those lines' characters are asked: a hit test on every scroll-wheel event and every
    /// touch never walks the note's tables (2026-11-14).
    private func tableRanges(atContainerY y: CGFloat) -> [NSRange] {
        guard tables?.hasTables == true, let container = textContainers.first, numberOfGlyphs > 0 else { return [] }
        let glyphs = glyphRange(forBoundingRect: CGRect(x: 0, y: y, width: max(1, container.size.width), height: 1), in: container)
        guard glyphs.length > 0 else { return [] }
        return wholeTables(in: characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))
    }

    func tableCell(at point: CGPoint) -> TableCellHit? {
        guard let storage = textStorage, let tables else { return nil }
        for range in tableRanges(atContainerY: point.y) {
            guard let block = storage.attribute(.mdTable, at: range.location, effectiveRange: nil) as? TableBlock,
                  let rect = tableRect(for: range, block: block), rect.contains(point) else { continue }
            let local = CGPoint(x: point.x - rect.minX + tables.offset(for: block), y: point.y - rect.minY)
            var y: CGFloat = 0
            for row in block.rowHeights.indices {
                let bottom = y + block.rowHeights[row]
                if local.y >= y, local.y < bottom {
                    var x: CGFloat = 0
                    for column in block.columnWidths.indices {
                        let right = x + block.columnWidths[column]
                        if local.x >= x, local.x < right, let cell = block.cellRect(row: row, column: column) {
                            let visible = cell.offsetBy(dx: rect.minX - tables.offset(for: block), dy: rect.minY)
                            let grid = CGRect(origin: rect.origin, size: CGSize(width: rect.width, height: block.gridHeight))
                            return TableCellHit(block: block, range: range, row: row, column: column,
                                                rect: visible, visibleRect: visible.intersection(grid))
                        }
                        x = right
                    }
                }
                y = bottom
            }
        }
        return nil
    }

    /// Includes the scrollbar footer and empty portions of a cell, regardless of scrollability.
    func table(at point: CGPoint) -> TableHit? {
        guard let storage = textStorage as? MarkdownTextStorage else { return nil }
        for range in tableRanges(atContainerY: point.y) {
            guard let block = storage.attribute(.mdTable, at: range.location, effectiveRange: nil) as? TableBlock,
                  let rect = tableRect(for: range, block: block), rect.contains(point) else { continue }
            return TableHit(block: block, range: range, rect: rect)
        }
        return nil
    }

    func tableCell(in range: NSRange, row: Int, column: Int, reveal: Bool = true) -> TableCellHit? {
        guard let storage = textStorage, let tables,
              let block = storage.attribute(.mdTable, at: range.location, effectiveRange: nil) as? TableBlock,
              let rect = tableRect(for: range, block: block),
              let cell = block.cellRect(row: row, column: column) else { return nil }
        if reveal, tables.reveal(column: column, in: block) { invalidateDisplay(forCharacterRange: range) }
        let full = cell.offsetBy(dx: rect.minX - tables.offset(for: block), dy: rect.minY)
        let grid = CGRect(origin: rect.origin, size: CGSize(width: rect.width, height: block.gridHeight))
        return TableCellHit(block: block, range: range, row: row, column: column,
                            rect: full, visibleRect: full.intersection(grid))
    }

    /// The picture (or its muted placeholder box with its words) in `rect`, rounded like a drawer
    /// row; Focus On fades it like block chrome; a selected one is tinted with the selection color.
    private func drawImage(_ block: ImageBlock, in rect: CGRect, selected: Bool, dimmed: Bool) {
        let alpha = dimmed ? theme.focusChromeAlpha : 1
        let shape = path(roundedRect: rect, radius: theme.drawerRowRadius)
        #if os(macOS)
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        #else
        guard let context = UIGraphicsGetCurrentContext() else { return }
        #endif
        let scale = max(1, abs(context.userSpaceToDeviceSpaceTransform.a).rounded(.up))
        context.saveGState()
        if block.kind == .image, let image = images?.thumbnail(for: block, scale: scale) {
            shape.addClip()
            #if os(macOS)
            NSImage(cgImage: image, size: rect.size).draw(in: rect, from: .zero, operation: .sourceOver, fraction: alpha,
                                                          respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
            #else
            UIImage(cgImage: image).draw(in: rect, blendMode: .normal, alpha: alpha)
            #endif
        } else {
            theme.mdImagePlaceholderBg.platform.withAlphaComponent(alpha).setFill()
            shape.fill()
            if let words = block.placeholderText { drawPlaceholderText(words, in: rect, alpha: alpha) }
        }
        if selected {
            theme.editorSelection.platform.withAlphaComponent(theme.editorImageSelectedAlpha).setFill()
            shape.fill()
        }
        context.restoreGState()
    }

    private func drawPlaceholderText(_ words: String, in rect: CGRect, alpha: CGFloat) {
        let font = theme.uiPlatformFont(theme.uiSize)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingMiddle
        let text = NSAttributedString(string: words, attributes: [.font: font, .paragraphStyle: style,
                                                                  .foregroundColor: theme.mdImagePlaceholderFg.platform.withAlphaComponent(alpha)])
        #if os(macOS)
        let lineHeight = font.ascender - font.descender + font.leading
        #else
        let lineHeight = font.lineHeight
        #endif
        let box = CGRect(x: rect.minX + theme.space4, y: (rect.midY - lineHeight / 2).rounded(),
                         width: max(1, rect.width - 2 * theme.space4), height: lineHeight.rounded(.up))
        text.draw(in: box)
    }

    /// Center of the fold chevron beside a "Supporting excerpts" / "Full transcript" label (container coordinates).
    private func excerptsChevronCenter(for range: NSRange) -> CGPoint? {
        guard let storage = textStorage, range.length > 0 else { return nil }
        let start = storage.uncopiedString.paragraphRange(for: NSRange(location: range.location, length: 0)).location
        let glyph = glyphIndexForCharacter(at: start)
        guard glyph < numberOfGlyphs else { return nil }
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let loc = location(forGlyphAt: glyph)
        let gutter = bodyFont.pointSize * theme.listIndent
        return CGPoint(x: line.minX + loc.x - gutter * theme.listMarkerCenter,
                       y: line.minY + loc.y - bodyFont.xHeight / 2)
    }

    /// A small filled triangle: pointing right when the block is folded, down when open.
    private func drawChevron(expanded: Bool, at c: CGPoint, dimmed: Bool) {
        let side = bodyFont.pointSize * theme.foldChevronSize
        let depth = side * 0.87
        (dimmed ? theme.focusDimFg : theme.mdListMarker).platform.setFill()
        let p = path()
        if expanded {
            p.move(to: CGPoint(x: c.x - side / 2, y: c.y - depth / 2))
            p.addLineTo(CGPoint(x: c.x + side / 2, y: c.y - depth / 2))
            p.addLineTo(CGPoint(x: c.x, y: c.y + depth / 2))
        } else {
            p.move(to: CGPoint(x: c.x - depth / 2, y: c.y - side / 2))
            p.addLineTo(CGPoint(x: c.x + depth / 2, y: c.y))
            p.addLineTo(CGPoint(x: c.x - depth / 2, y: c.y + side / 2))
        }
        p.close()
        p.fill()
    }

    #if os(iOS)
    override func showCGGlyphs(_ glyphs: UnsafePointer<CGGlyph>, positions: UnsafePointer<CGPoint>, count glyphCount: Int,
                               font: UIFont, textMatrix: CGAffineTransform, attributes: [NSAttributedString.Key: Any] = [:],
                               in context: CGContext) {
        // Hidden markup is drawn clear and must stay invisible.
        guard dimsGlyphs, let fg = attributes[.foregroundColor] as? UIColor, fg.cgColor.alpha > 0 else {
            return super.showCGGlyphs(glyphs, positions: positions, count: glyphCount, font: font,
                                      textMatrix: textMatrix, attributes: attributes, in: context)
        }
        let dim = theme.focusDimFg.platform
        var dimmed = attributes
        dimmed[.foregroundColor] = dim
        context.setFillColor(dim.cgColor)
        super.showCGGlyphs(glyphs, positions: positions, count: glyphCount, font: font,
                           textMatrix: textMatrix, attributes: dimmed, in: context)
    }
    #endif

    // MARK: List markers and task boxes

    /// Where a list prefix's drawn marker sits (text-container coordinates): its center, where the
    /// item's text starts, and the item's first line fragment (rect and glyphs). `prefix` is the
    /// item's `.mdListMarker` run (or its end). Drawing and hit-testing both use this.
    private struct ListMarkerGeometry {
        var center: CGPoint
        var textX: CGFloat
        var baseline: CGFloat
        var line: CGRect
        var lineGlyphs: NSRange
        var level: Int
    }

    private func listMarker(_ prefix: NSRange) -> ListMarkerGeometry? {
        guard let storage = textStorage, prefix.length > 0, NSMaxRange(prefix) <= storage.length else { return nil }
        // The prefix is zero-width, so its last glyph sits exactly where the item's text starts.
        let glyph = glyphIndexForCharacter(at: NSMaxRange(prefix) - 1)
        guard glyph < numberOfGlyphs else { return nil }
        var lineGlyphs = NSRange(location: 0, length: 0)
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: &lineGlyphs)
        let loc = location(forGlyphAt: glyph)
        let textX = line.minX + loc.x
        // An item with no text yet has only hidden (0.01 pt) glyphs, whose baseline TextKit
        // puts low in the line; the marker sits where the item's first word would.
        let next = NSMaxRange(prefix)
        let ns = storage.uncopiedString
        let empty = next >= ns.length || ns.character(at: next) == 0x0A || ns.character(at: next) == 0x0D
        let baseline = line.minY + (empty ? bodyFont.ascender : loc.y)
        let gutter = bodyFont.pointSize * theme.listIndent
        let inExcerpt = storage.attribute(.mdExcerptInset, at: prefix.location, effectiveRange: nil) != nil
        let inset = inExcerpt ? theme.excerptPad : 0
        let level: Int
        if gutter > 0 {
            let steps = Int(((textX - inset) / gutter).rounded())
            level = max(0, (outdentMargins && !inExcerpt) ? steps : steps - 1)
        } else {
            level = 0
        }
        return ListMarkerGeometry(center: CGPoint(x: textX - gutter * theme.listMarkerCenter, y: baseline - bodyFont.xHeight / 2),
                                  textX: textX, baseline: baseline, line: line, lineGlyphs: lineGlyphs, level: level)
    }

    /// The task box drawn around `c` (whole points).
    private func taskBoxRect(center c: CGPoint) -> CGRect {
        let side = (bodyFont.pointSize * theme.taskBoxSize).rounded()
        return CGRect(x: (c.x - side / 2).rounded(), y: (c.y - side / 2).rounded(), width: side, height: side)
    }

    /// The whole list prefix starting paragraph `para`, when it draws one of `kinds`.
    private func listPrefix(of para: NSRange, kinds: Set<String>) -> NSRange? {
        guard let storage = textStorage, para.length > 0 else { return nil }
        var prefix = NSRange(location: 0, length: 0)
        guard let kind = storage.attribute(.mdListMarker, at: para.location, longestEffectiveRange: &prefix, in: para) as? String,
              kinds.contains(kind) else { return nil }
        return prefix
    }

    private static let taskKinds: Set<String> = [MarkdownHighlighter.ListMarker.task, MarkdownHighlighter.ListMarker.done]
    private static let markerKinds = taskKinds.union([MarkdownHighlighter.ListMarker.bullet])

    /// The drawn box of the task item on the line holding `location` (container coordinates).
    func taskBoxRect(onLineAt location: Int) -> CGRect? {
        guard let storage = textStorage, location >= 0, location < storage.length else { return nil }
        let para = storage.uncopiedString.paragraphRange(for: NSRange(location: location, length: 0))
        guard let prefix = listPrefix(of: para, kinds: Self.taskKinds), let marker = listMarker(prefix) else { return nil }
        return taskBoxRect(center: marker.center)
    }

    /// The task whose box a click or tap at `point` (text-container coordinates) is on. The target
    /// is the drawn box grown by `taskBoxClickSlop`, or to `minimumTarget` (a finger's 44 pt),
    /// centered on it, but never over the item's text, never onto its own wrapped lines and onto a
    /// neighbouring line only where that line has no text in the box's column (another list item
    /// indented at least as far): a tap there would otherwise place the caret. Nearest box wins.
    func taskBox(atContainerPoint point: CGPoint, minimumTarget: CGSize) -> TaskCheck.Box? {
        guard let storage = textStorage, let container = textContainers.first, storage.length > 0, numberOfGlyphs > 0 else { return nil }
        let ns = storage.uncopiedString
        let reach = max(minimumTarget.height, bodyFont.pointSize * 2)
        let band = CGRect(x: 0, y: point.y - reach, width: max(1, container.size.width), height: 2 * reach)
        let glyphs = glyphRange(forBoundingRect: band, in: container)
        guard glyphs.length > 0 else { return nil }
        let chars = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var best: (box: TaskCheck.Box, distance: CGFloat)?
        var location = ns.paragraphRange(for: NSRange(location: chars.location, length: 0)).location
        while location < NSMaxRange(chars), location < ns.length {
            let para = ns.paragraphRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(para)
            guard let prefix = listPrefix(of: para, kinds: Self.taskKinds), let marker = listMarker(prefix) else { continue }
            let box = taskBoxRect(center: marker.center)
            guard taskTarget(box, marker: marker, paragraph: para, minimum: minimumTarget).contains(point),
                  let hit = TaskCheck.box(onLineAt: para.location, in: ns) else { continue }
            let distance = hypot(point.x - box.midX, point.y - box.midY)
            if best.map({ distance < $0.distance }) ?? true { best = (hit, distance) }
        }
        return best?.box
    }

    private func taskTarget(_ box: CGRect, marker: ListMarkerGeometry, paragraph: NSRange, minimum: CGSize) -> CGRect {
        let slop = theme.taskBoxClickSlop
        let width = max(box.width + 2 * slop, minimum.width), height = max(box.height + 2 * slop, minimum.height)
        let right = min(box.midX + width / 2, marker.textX)
        let left = min(box.midX - width / 2, right - width)
        var top = max(box.midY - height / 2, marker.line.minY)
        var bottom = min(box.midY + height / 2, marker.line.maxY)
        if box.midY - height / 2 < marker.line.minY, marker.lineGlyphs.location > 0,
           let above = clearLine(atGlyph: marker.lineGlyphs.location - 1, outside: paragraph, from: right) {
            top = max(box.midY - height / 2, above.minY)
        }
        if box.midY + height / 2 > marker.line.maxY, NSMaxRange(marker.lineGlyphs) < numberOfGlyphs,
           let below = clearLine(atGlyph: NSMaxRange(marker.lineGlyphs), outside: paragraph, from: right) {
            bottom = min(box.midY + height / 2, below.maxY)
        }
        return CGRect(x: left, y: top, width: max(0, right - left), height: max(0, bottom - top))
    }

    /// The line fragment holding `glyph` when it belongs to another paragraph that is a bullet or
    /// task item whose text starts at or right of `x` (nothing to tap in that column there).
    private func clearLine(atGlyph glyph: Int, outside paragraph: NSRange, from x: CGFloat) -> CGRect? {
        guard let storage = textStorage else { return nil }
        let index = characterIndexForGlyph(at: glyph)
        guard index < storage.length, !NSLocationInRange(index, paragraph) else { return nil }
        let para = storage.uncopiedString.paragraphRange(for: NSRange(location: index, length: 0))
        guard let prefix = listPrefix(of: para, kinds: Self.markerKinds), let marker = listMarker(prefix),
              marker.textX >= x - 0.5 else { return nil }
        return lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
    }

    private func drawListMarker(_ kind: String, prefix: NSRange, marker: ListMarkerGeometry, origin: CGPoint, dimmed: Bool) {
        let c = CGPoint(x: origin.x + marker.center.x, y: origin.y + marker.center.y)
        let em = bodyFont.pointSize
        let color = (dimmed ? theme.focusDimFg : theme.mdListMarker).platform
        color.setFill()
        color.setStroke()
        switch kind {
        case MarkdownHighlighter.ListMarker.bullet:
            switch marker.level {
            case 0:
                let d = em * theme.listBulletSize
                path(ovalIn: CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d)).fill()
            case 1:
                color.withAlphaComponent(theme.listBulletNestedAlpha).setStroke()
                let d = em * theme.listBulletNestedSize
                let ring = path(ovalIn: CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d)
                    .insetBy(dx: theme.listBulletStroke / 2, dy: theme.listBulletStroke / 2))
                ring.lineWidth = theme.listBulletStroke
                ring.stroke()
            default:
                color.withAlphaComponent(theme.listBulletDeepAlpha).setFill()
                let side = em * theme.listBulletDeepSize
                path(roundedRect: CGRect(x: c.x - side / 2, y: c.y - side / 2, width: side, height: side), radius: 1).fill()
            }
        case MarkdownHighlighter.ListMarker.task, MarkdownHighlighter.ListMarker.done:
            let box = taskBoxRect(center: c)
            let side = box.width
            if kind == MarkdownHighlighter.ListMarker.task {
                let outline = path(roundedRect: box.insetBy(dx: theme.taskBoxStroke / 2, dy: theme.taskBoxStroke / 2), radius: theme.radiusSm / 2)
                outline.lineWidth = theme.taskBoxStroke
                outline.stroke()
            } else {
                path(roundedRect: box, radius: theme.radiusSm / 2).fill()
                let check = path()
                check.move(to: CGPoint(x: box.minX + side * 0.24, y: box.midY + side * 0.02))
                check.addLineTo(CGPoint(x: box.minX + side * 0.43, y: box.maxY - side * 0.26))
                check.addLineTo(CGPoint(x: box.maxX - side * 0.22, y: box.minY + side * 0.28))
                check.lineWidth = theme.taskBoxStroke * 1.2
                check.lineCapStyle = .round
                check.lineJoinStyle = .round
                theme.editorBg.platform.setStroke()
                check.stroke()
            }
        default:
            break
        }
    }

    #if os(macOS)
    private func path() -> NSBezierPath { NSBezierPath() }
    private func path(ovalIn r: CGRect) -> NSBezierPath { NSBezierPath(ovalIn: r) }
    private func path(roundedRect r: CGRect, radius: CGFloat) -> NSBezierPath { NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius) }
    #else
    private func path() -> UIBezierPath { UIBezierPath() }
    private func path(ovalIn r: CGRect) -> UIBezierPath { UIBezierPath(ovalIn: r) }
    private func path(roundedRect r: CGRect, radius: CGFloat) -> UIBezierPath { UIBezierPath(roundedRect: r, cornerRadius: radius) }
    #endif

    // MARK: Block backgrounds

    #if os(macOS)
    /// Where `drawBackground` is drawing (the selection's rects arrive in view coordinates).
    private var backgroundOrigin = CGPoint.zero

    /// The selection highlight never paints an image paragraph's line (a sliver for the hidden
    /// syntax, a band beside the picture): a selected picture is tinted instead (`drawImage`).
    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int,
                                          forCharacterRange charRange: NSRange, color: NSColor) {
        guard let storage = textStorage as? MarkdownTextStorage, rectCount > 0 else {
            return super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
        }
        let images = storage.imageRanges(in: NSRange(location: charRange.location, length: charRange.length + 1))
        // A table drawn wider than the column (2026-11-12, Eddie's screenshot: only a strip of it
        // looked selected): no fill in the column here; `drawTableTints` fills its touched rows
        // across the grid.
        let tables = wholeTables(in: charRange).compactMap { tableLineSpan($0)?.offsetBy(dx: backgroundOrigin.x, dy: backgroundOrigin.y) }
        guard !images.isEmpty || !tables.isEmpty else {
            return super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
        }
        let lines = images.map { lineFragmentRect(forGlyphAt: glyphIndexForCharacter(at: $0.location), effectiveRange: nil)
            .offsetBy(dx: backgroundOrigin.x, dy: backgroundOrigin.y) }
        // The rects come pixel-aligned: allow a point either way.
        let kept = Self.cutting(tables, from: (0..<rectCount).map { rectArray[$0] }).filter { r in
            !lines.contains { r.minY >= $0.minY - 1.5 && r.maxY <= $0.maxY + 1.5 }
        }
        // The table's own rows are filled with its grid, past the column's clip (`drawTableTints`).
        guard !kept.isEmpty else { return }
        kept.withUnsafeBufferPointer { buffer in
            super.fillBackgroundRectArray(buffer.baseAddress!, count: kept.count, forCharacterRange: charRange, color: color)
        }
    }
    #endif

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        #if os(macOS)
        backgroundOrigin = origin
        #endif
        guard let storage = textStorage, let container = textContainers.first else {
            super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
            return
        }
        let chars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)

        if let range = marginThreadRange, NSIntersectionRange(range, chars).length > 0,
           editingTableRange.map({ NSIntersectionRange($0, range).length == 0 }) ?? true {
            drawMarginThreadPassage(range, underline: marginThreadUnderlineRange ?? range, origin: origin)
        }
        drawHighlights((storage as? MarkdownTextStorage).map { Array($0.noteHighlights.values) } ?? [], in: chars, origin: origin)
        drawInlineCode(in: chars, origin: origin, excerptOnly: false)
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)

        storage.enumerateAttribute(.mdBlock, in: chars) { value, range, _ in
            guard let kind = value as? String else { return }
            let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var rect = CGRect.null
            var used = CGRect.null
            enumerateLineFragments(forGlyphRange: glyphs) { lineRect, usedRect, _, _, _ in
                rect = rect.union(lineRect)
                used = used.union(usedRect)
            }
            guard !rect.isNull else { return }
            rect = rect.offsetBy(dx: origin.x, dy: origin.y)
            used = used.offsetBy(dx: origin.x, dy: origin.y)
            let alpha = isDimmed(range) ? theme.focusChromeAlpha : 1

            switch kind {
            case MarkdownHighlighter.Block.code:
                let panel = CGRect(x: origin.x, y: rect.minY, width: container.size.width, height: rect.height)
                theme.mdCodeblockBg.platform.withAlphaComponent(alpha).setFill()
                #if os(macOS)
                NSBezierPath(roundedRect: panel, xRadius: theme.radiusMd, yRadius: theme.radiusMd).fill()
                #else
                UIBezierPath(roundedRect: panel, cornerRadius: theme.radiusMd).fill()
                #endif
            case MarkdownHighlighter.Block.quote:
                // An excerpt box (`ExcerptBox`): one quiet panel over all its lines, no rule. Any
                // other quoted lines of the run (a plain quote right above a box) keep the rule.
                let text = storage.uncopiedString
                var plain = [range]
                for box in excerptBoxes(touching: range) {
                    let lines = text.paragraphRange(for: box)
                    guard NSIntersectionRange(lines, range).length > 0 else { continue }
                    if let panel = excerptPanel(box) {
                        theme.excerptBg.platform.withAlphaComponent(alpha).setFill()
                        if let wide = widePanel(box) {
                            // Grown round a wide table: the column's part of the grown panel here,
                            // the rest with the grid (`drawWideBoxes`).
                            #if os(macOS)
                            let context = NSGraphicsContext.current?.cgContext
                            #else
                            let context = UIGraphicsGetCurrentContext()
                            #endif
                            context?.saveGState()
                            context?.clip(to: panel.insetBy(dx: 0, dy: -1).offsetBy(dx: origin.x, dy: origin.y))
                            path(roundedRect: Self.wholeRows(wide.offsetBy(dx: origin.x, dy: origin.y)), radius: theme.glassBlockRadius).fill()
                            context?.restoreGState()
                        } else {
                            path(roundedRect: Self.wholeRows(panel.offsetBy(dx: origin.x, dy: origin.y)), radius: theme.glassBlockRadius).fill()
                        }
                    }
                    plain = plain.flatMap { Self.subtracting(lines, from: $0) }
                }
                #if os(macOS)
                if !outdentMargins {
                    for piece in plain { drawPlainQuoteRule(for: piece, origin: origin, alpha: alpha) }
                }
                #else
                for piece in plain { drawPlainQuoteRule(for: piece, origin: origin, alpha: alpha) }
                #endif
            case MarkdownHighlighter.Block.rule:
                theme.mdHr.platform.withAlphaComponent(alpha).setFill()
                let y = (used.midY - theme.hrWidth / 2).rounded()
                let line = CGRect(x: origin.x, y: y, width: container.size.width, height: theme.hrWidth)
                #if os(macOS)
                line.fill(using: .sourceOver)
                #else
                UIRectFillUsingBlendMode(line, .normal)
                #endif
            default:
                break
            }
        }
        drawInlineCode(in: chars, origin: origin, excerptOnly: true)
    }

    /// Rounded vertical rule beside a plain blockquote (in the left optical margin on wide panes).
    private func drawPlainQuoteRule(for piece: NSRange, origin: CGPoint, alpha: CGFloat) {
        var top = CGFloat.greatestFiniteMagnitude
        var bottom = CGFloat.leastNormalMagnitude
        let glyphs = glyphRange(forCharacterRange: piece, actualCharacterRange: nil)
        let textHeight = bodyFont.ascender - bodyFont.descender
        enumerateLineFragments(forGlyphRange: glyphs) { lineRect, _, _, _, _ in
            // Line 1's first glyph is the hidden `> ` prefix (0.01 pt), so measure against
            // the prose font's ascender–descender span rather than that hidden glyph's baseline.
            let lineTop = lineRect.minY + 1
            let lineBottom = min(lineRect.maxY, lineRect.minY + textHeight)
            top = min(top, lineTop)
            bottom = max(bottom, lineBottom)
        }
        guard top < bottom else { return }
        theme.mdQuoteRule.platform.withAlphaComponent(alpha).setFill()
        let x = outdentMargins ? origin.x - (theme.space4 + theme.quoteRuleWidth) : origin.x
        let rule = CGRect(x: x, y: top + origin.y, width: theme.quoteRuleWidth, height: max(theme.quoteRuleWidth, bottom - top))
        path(roundedRect: rule, radius: theme.quoteRuleWidth / 2).fill()
    }

    /// Rounded pill behind each inline code span (`.mdInlineCode`): trimmed vertically to the code
    /// font's ascender/descender with subtle optical padding so it breathes without shifting layout.
    private func drawInlineCode(in chars: NSRange, origin: CGPoint, excerptOnly: Bool) {
        guard let storage = textStorage, let container = textContainers.first else { return }
        storage.enumerateAttribute(.mdInlineCode, in: chars, options: []) { value, range, _ in
            guard value != nil, range.length > 0 else { return }
            let inExcerpt = storage.attribute(.mdExcerptInset, at: range.location, effectiveRange: nil) != nil
            guard inExcerpt == excerptOnly else { return }
            if excerptOnly, NSIntersectionRange(selectedRange, range).length > 0 { return }
            let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? PlatformFont
                ?? theme.inlineCodeFont(matching: bodyFont)
            let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return }
            theme.mdCodeBg.platform.withAlphaComponent(isDimmed(range) ? theme.focusChromeAlpha : 1).setFill()
            enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, lineGlyphs, _ in
                let piece = NSIntersectionRange(glyphs, lineGlyphs)
                guard piece.length > 0 else { return }
                let bounds = self.boundingRect(forGlyphRange: piece, in: container)
                guard bounds.width > 0 else { return }
                let baseline = fragment.minY + self.location(forGlyphAt: piece.location).y
                let top = max(fragment.minY, baseline - font.ascender - self.theme.inlineCodePadY)
                let bottom = min(fragment.maxY, baseline - font.descender + self.theme.inlineCodePadY)
                let pill = CGRect(
                    x: origin.x + bounds.minX - self.theme.inlineCodePadX,
                    y: origin.y + top,
                    width: bounds.width + 2 * self.theme.inlineCodePadX,
                    height: max(1, bottom - top)
                )
                self.path(roundedRect: pill, radius: self.theme.radiusSm).fill()
            }
        }
    }

    /// Every highlight in the text (2026-11-12): a note's stored ones (`MarkdownTextStorage.noteHighlights`)
    /// and `==text==` (`.mdHighlight`), in highlighter yellow (`mdHighlightBg`) behind the glyphs, under
    /// the selection, one shape each (`highlightRects`). A stored table's rows are tinted with its
    /// grid (`drawTableTints`); a picture gets the tint around it. Drawing only: no attribute, no layout.
    private func drawHighlights(_ stored: [NSRange], in chars: NSRange, origin: CGPoint) {
        guard let storage = textStorage else { return }
        let whole = NSRange(location: 0, length: storage.length)
        var ranges = stored
        storage.enumerateAttribute(.mdHighlight, in: chars, options: []) { value, range, _ in
            guard value != nil else { return }
            var run = range
            _ = storage.attribute(.mdHighlight, at: range.location, longestEffectiveRange: &run, in: whole)
            if !ranges.contains(run) { ranges.append(run) }
        }
        for range in ranges {
            let visible = NSIntersectionRange(NSIntersectionRange(range, whole), chars)
            guard visible.length > 0 else { continue }
            theme.mdHighlightBg.platform.withAlphaComponent(isDimmed(range) ? theme.focusChromeAlpha : 1).setFill()
            if tableRange(at: range.location) != nil { continue }
            if let picture = imageRange(at: range.location),
               let block = storage.attribute(.mdImage, at: picture.location, effectiveRange: nil) as? ImageBlock,
               let rect = imageRect(for: picture, block: block) {
                fillRounded(rect.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -theme.space2, dy: -theme.space2))
                continue
            }
            for rect in highlightRects(for: range) {
                let box = rect.offsetBy(dx: origin.x, dy: origin.y)
                #if os(macOS)
                box.fill(using: .sourceOver)
                #else
                UIRectFillUsingBlendMode(box, .normal)
                #endif
            }
        }
    }

    /// Where a highlight of `range` is filled (text-container coordinates), one rect per line, in
    /// whole points so lines meet without a hairline: each line from its first highlighted character
    /// to its last (never to the column's edge); a list item highlighted from its first word takes
    /// in its bullet, number or box, every line of it from the marker's edge; a wrapped line starts
    /// at the item's or paragraph's text edge; the first line's top and the last line's bottom hug
    /// the text (a heading's space above is left out).
    func highlightRects(for range: NSRange) -> [CGRect] {
        guard let storage = textStorage, range.length > 0 else { return [] }
        let text = storage.uncopiedString
        let gutter = bodyFont.pointSize * theme.listIndent
        var out: [CGRect] = []
        var location = range.location
        while location < NSMaxRange(range), location < text.length {
            let paragraph = text.paragraphRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(paragraph)
            var part = NSIntersectionRange(paragraph, range)
            while part.length > 0, let last = UnicodeScalar(text.character(at: NSMaxRange(part) - 1)),
                  CharacterSet.newlines.contains(last) { part.length -= 1 }
            guard part.length > 0 else { continue }
            let line = text.substring(with: paragraph).trimmingCharacters(in: .newlines)
            let style = storage.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle
            var markerLeft: CGFloat?
            if let item = ListEditing.parse(line) {
                let contentStart = paragraph.location + item.prefixLength
                // From the item's first visible word (hidden `==`, `**` before it count as nothing).
                var hiddenBefore = part.location > contentStart
                var index = contentStart
                while hiddenBefore, index < part.location {
                    if storage.attribute(.mdHidden, at: index, effectiveRange: nil) == nil { hiddenBefore = false }
                    index += 1
                }
                if part.location <= contentStart || hiddenBefore {
                    part = NSRange(location: contentStart, length: max(0, NSMaxRange(part) - contentStart))
                    let inExcerpt = storage.attribute(.mdExcerptInset, at: paragraph.location, effectiveRange: nil) != nil
                    let drawnMarker = storage.attribute(.mdListMarker, at: paragraph.location, effectiveRange: nil) != nil
                    let head = style?.headIndent ?? (outdentMargins && !inExcerpt && drawnMarker ? 0 : gutter)
                    markerLeft = (outdentMargins && !inExcerpt && drawnMarker) ? head - gutter : max(0, head - gutter)
                }
            }
            guard part.length > 0 else { continue }
            let glyphs = glyphRange(forCharacterRange: part, actualCharacterRange: nil)
            var lines: [(rect: CGRect, fragment: CGRect, used: CGRect)] = []
            enumerateLineFragments(forGlyphRange: glyphs) { fragment, used, container, lineGlyphs, _ in
                let piece = NSIntersectionRange(glyphs, lineGlyphs)
                guard piece.length > 0 else { return }
                let rect = self.boundingRect(forGlyphRange: piece, in: container)
                guard rect.width > 0 else { return }
                lines.append((rect, fragment, used))
            }
            for (index, line) in lines.enumerated() {
                var left = line.rect.minX
                if let markerLeft { left = markerLeft } else if index > 0 { left = min(left, style?.headIndent ?? left) }
                let top = index == 0 ? max(line.fragment.minY, line.used.minY) : line.fragment.minY
                let bottom = index == lines.count - 1 ? min(line.fragment.maxY, max(line.used.maxY, line.rect.maxY)) : line.fragment.maxY
                let rect = CGRect(x: floor(left), y: floor(top), width: ceil(line.rect.maxX) - floor(left), height: ceil(bottom) - floor(top))
                out.append(rect)
            }
        }
        return out
    }

    private func fillRounded(_ rect: CGRect) {
        path(roundedRect: rect, radius: theme.radiusSm).fill()
    }

    /// A quiet per-line wash ties the open card to the passage without making it look selected;
    /// the orange underline marks the writer's exact quoted text within that block.
    private func drawMarginThreadPassage(_ range: NSRange, underline: NSRange, origin: CGPoint) {
        func fragments(of characters: NSRange, _ draw: @escaping (CGRect) -> Void) {
            guard characters.length > 0 else { return }
            let glyphs = glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
            enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, lineGlyphs, _ in
                let piece = NSIntersectionRange(glyphs, lineGlyphs)
                guard piece.length > 0 else { return }
                var rect = self.boundingRect(forGlyphRange: piece, in: self.textContainers[0])
                rect = rect.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -2, dy: -1)
                draw(rect)
            }
        }
        theme.marginThreadPassage.platform.setFill()
        fragments(of: range) { rect in
            #if os(macOS)
            NSBezierPath(roundedRect: rect, xRadius: self.theme.marginThreadPassageRadius,
                         yRadius: self.theme.marginThreadPassageRadius).fill()
            #else
            UIBezierPath(roundedRect: rect, cornerRadius: self.theme.marginThreadPassageRadius).fill()
            #endif
        }
        theme.marginNoteFg.platform.setFill()
        fragments(of: underline) { rect in
            let line = CGRect(x: rect.minX + 2, y: rect.maxY - self.theme.marginThreadRuleWidth,
                              width: max(0, rect.width - 4), height: self.theme.marginThreadRuleWidth)
            #if os(macOS)
            line.fill(using: .sourceOver)
            #else
            UIRectFillUsingBlendMode(line, .normal)
            #endif
        }
    }
}

/// Folded excerpts (a session's quotes and full transcript) are not typeset or drawn: their
/// glyphs are null (`ECFoldedGlyphProperties`), their line breaks stay, and each folded line
/// is `foldedLineHeight` tall, so a collapsed 70k-character transcript adds no height and
/// almost no layout. Unfolding restyles the block, which regenerates its glyphs.
extension MarkdownLayoutManager: NSLayoutManagerDelegate {
    func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties props: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes charIndexes: UnsafePointer<Int>,
                       font aFont: PlatformFont, forGlyphRange glyphRange: NSRange) -> Int {
        guard let storage = layoutManager.textStorage, glyphRange.length > 0 else { return 0 }
        let foldedOut = UnsafeMutablePointer<NSLayoutManager.GlyphProperty>.allocate(capacity: glyphRange.length)
        defer { foldedOut.deallocate() }
        let folded = ECFoldedGlyphProperties(storage, NSAttributedString.Key.mdHidden.rawValue, HiddenKind.folded.rawValue,
                                             props, charIndexes, glyphRange.length, foldedOut)
        let afterFold = folded ? UnsafePointer(foldedOut) : props
        guard let markdown = storage as? MarkdownTextStorage, markdown.tables.hasTables else {
            guard folded else { return 0 }
            layoutManager.setGlyphs(glyphs, properties: foldedOut, characterIndexes: charIndexes,
                                    font: aFont, forGlyphRange: glyphRange)
            return glyphRange.length
        }
        let firstCharacter = charIndexes[0]
        let lastCharacter = charIndexes[glyphRange.length - 1]
        let characters = NSRange(location: min(firstCharacter, lastCharacter),
                                 length: abs(lastCharacter - firstCharacter) + 1)
        guard markdown.tables.hasTable(intersecting: characters) else {
            guard folded else { return 0 }
            layoutManager.setGlyphs(glyphs, properties: foldedOut, characterIndexes: charIndexes,
                                    font: aFont, forGlyphRange: glyphRange)
            return glyphRange.length
        }
        let tableOut = UnsafeMutablePointer<NSLayoutManager.GlyphProperty>.allocate(capacity: glyphRange.length)
        defer { tableOut.deallocate() }
        let table = ECFoldedGlyphProperties(storage, NSAttributedString.Key.mdHidden.rawValue, HiddenKind.table.rawValue,
                                            afterFold, charIndexes, glyphRange.length, tableOut)
        guard folded || table else { return 0 }
        if table {
            // One attribute lookup per run, not a walk over every run of the table per character.
            var run = NSRange(location: NSNotFound, length: 0)
            var runBlock: TableBlock?
            for index in 0..<glyphRange.length {
                let character = charIndexes[index]
                guard character < storage.length else { continue }
                if !NSLocationInRange(character, run) {
                    runBlock = storage.attribute(.mdTable, at: character, effectiveRange: &run) as? TableBlock
                }
                guard let block = runBlock, character == run.location else { continue }
                // A table's first character: the one before it is not the same table's (what the
                // longest effective range's start says).
                let before = character > 0 ? storage.attribute(.mdTable, at: character - 1, effectiveRange: nil) as? TableBlock : nil
                if before.map({ !$0.isEqual(block) }) ?? true {
                    // One clear 0.01-pt glyph anchors the tall paragraph. Every other source
                    // glyph is null, so long pipe rows cannot wrap or widen the page.
                    tableOut[index] = props[index]
                }
            }
        }
        layoutManager.setGlyphs(glyphs, properties: table ? tableOut : foldedOut,
                                characterIndexes: charIndexes, font: aFont, forGlyphRange: glyphRange)
        return glyphRange.length
    }

    func layoutManager(_ layoutManager: NSLayoutManager, didCompleteLayoutFor textContainer: NSTextContainer?, atEnd layoutFinishedFlag: Bool) {
        onLayoutCompleted?()
    }
}

#if os(macOS)
private extension NSBezierPath {
    func addLineTo(_ p: CGPoint) { line(to: p) }
}
#else
private extension UIBezierPath {
    func addLineTo(_ p: CGPoint) { addLine(to: p) }
}
#endif
