import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension NSAttributedString.Key {
    /// On every source character in a GFM pipe table: the grid drawn in its place.
    static let mdTable = NSAttributedString.Key("ECPad.mdTable")
    /// On a drawn cell's characters: the inline markup they sit in, outermost first (`**`, `*`,
    /// `` ` ``, or `](url)` for a link), so the cell editor writes it back (`TableBlock.markdown(of:)`).
    static let mdTableSpan = NSAttributedString.Key("ECPad.mdTableSpan")
}

struct TableCellAddress: Equatable, Sendable {
    let row: Int
    let column: Int
}

struct TableCellHit {
    let block: TableBlock
    let range: NSRange
    let row: Int
    let column: Int
    let rect: CGRect
    let visibleRect: CGRect
}

struct TableHit {
    let block: TableBlock
    let range: NSRange
    let rect: CGRect
}

#if os(macOS)
struct TableScrollbarGeometry {
    let hitRect: CGRect
    let track: CGRect
    let thumb: CGRect
    let maximumOffset: CGFloat

    func offset(at x: CGFloat, grabOffset: CGFloat) -> CGFloat {
        let travel = track.width - thumb.width
        guard travel > 0 else { return 0 }
        return min(1, max(0, (x - grabOffset - track.minX) / travel)) * maximumOffset
    }
}
#endif

/// Drawing and the live editor use identical TextKit 1 stacks, attributes and text rectangles.
final class TableCellLayout: @unchecked Sendable {
    let storage: NSTextStorage
    let manager = NSLayoutManager()
    let container: NSTextContainer
    let typingAttributes: [NSAttributedString.Key: Any]

    init(text: NSAttributedString, width: CGFloat, typingAttributes: [NSAttributedString.Key: Any]) {
        storage = NSTextStorage(attributedString: text)
        container = NSTextContainer(size: CGSize(width: max(1, width), height: .greatestFiniteMagnitude))
        self.typingAttributes = typingAttributes
        setWidth(width)
        manager.usesFontLeading = false
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        manager.ensureLayout(for: container)
    }

    func setWidth(_ width: CGFloat) {
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        container.size = CGSize(width: max(1, width), height: .greatestFiniteMagnitude)
    }

    static func textRect(in cell: CGRect, theme: Theme) -> CGRect {
        cell.insetBy(dx: theme.tableCellPaddingX, dy: theme.tableCellPaddingY)
    }

    var height: CGFloat { ceil(manager.usedRect(for: container).height) }

    func draw(at origin: CGPoint) {
        let glyphs = manager.glyphRange(for: container)
        manager.drawBackground(forGlyphRange: glyphs, at: origin)
        manager.drawGlyphs(forGlyphRange: glyphs, at: origin)
    }
}

/// Immutable layout for a parsed table. The source remains in text storage; its glyphs are null
/// and the layout manager paints this block in the height reserved by the header paragraph.
final class TableBlock: NSObject, @unchecked Sendable {
    let table: MarkdownTable
    let size: CGSize
    let contentWidth: CGFloat
    let columnWidths: [CGFloat]
    let rowHeights: [CGFloat]
    let cells: [[NSAttributedString]]
    let cellLayouts: [[TableCellLayout]]
    let key: String

    var gridHeight: CGFloat { rowHeights.reduce(0, +) }

    init(table: MarkdownTable, availableWidth: CGFloat, theme: Theme, cache: TableCellCache? = nil) {
        self.table = table
        key = "\(table.range.location)|\(table.source)"
        let allRows = [table.header] + table.rows
        let tableSize = theme.tableFontSize
        let body = Theme.tabularDigits(theme.editorFont(size: tableSize))
        let strong = Theme.tabularDigits(Self.font(body, bold: true, italic: false))
        let italic = Theme.tabularDigits(Self.font(body, bold: false, italic: true))
        let code = theme.inlineCodeFont(matching: body)
        let minimum = theme.tableColumnMinWidth
        let maximum = max(minimum, availableWidth * theme.tableColumnMaxFraction)

        var attributed: [[NSAttributedString]] = []
        var defaults: [[[NSAttributedString.Key: Any]]] = []
        var keys: [[TableCellCache.Key]] = []
        for (rowIndex, row) in allRows.enumerated() {
            defaults.append([])
            keys.append(row.enumerated().map { column, cell in
                TableCellCache.Key(text: cell.text, strong: rowIndex == 0 || column == 0,
                                   alignment: table.alignments[safe: column] ?? .left, width: 0)
            })
            attributed.append(row.enumerated().map { column, cell in
                let base = rowIndex == 0 || column == 0 ? strong : body
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineBreakMode = .byWordWrapping
                paragraph.lineBreakStrategy = [.pushOut]
                paragraph.alignment = switch table.alignments[safe: column] ?? .left {
                case .left: .left
                case .center: .center
                case .right: .right
                }
                paragraph.lineSpacing = max(0, tableSize * theme.tableLineHeight - Theme.naturalLineHeight(body))
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: base,
                    .foregroundColor: theme.editorFg.platform,
                    .paragraphStyle: paragraph,
                    .ligature: 1,
                ]
                defaults[rowIndex].append(attributes)
                let value = NSMutableAttributedString(string: cell.plainText, attributes: attributes)
                for span in cell.spans where NSMaxRange(span.range) <= value.length {
                    switch span.kind {
                    case .strong:
                        value.addAttribute(.font, value: strong, range: span.range)
                    case .emphasis:
                        value.addAttribute(.font, value: italic, range: span.range)
                    case .code:
                        value.addAttributes([.font: code, .foregroundColor: theme.mdCodeFg.platform,
                                             .backgroundColor: theme.mdCodeBg.platform, .ligature: 0], range: span.range)
                    case .link:
                        value.addAttributes([.foregroundColor: theme.mdLink.platform,
                                             .underlineStyle: NSUnderlineStyle.single.rawValue,
                                             .underlineColor: theme.mdLinkUnderline.platform], range: span.range)
                    }
                }
                Self.markSpans(cell.spans, in: value)
                return value
            })
        }
        cells = attributed

        var widths: [CGFloat] = []
        for column in 0..<table.columnCount {
            let desired = attributed.indices.map { row -> CGFloat in
                guard let cell = attributed[row][safe: column] else { return minimum }
                let width = cache?.width(keys[row][column]) { cell.size().width } ?? cell.size().width
                return ceil(width) + 2 * theme.tableCellPaddingX
            }.max() ?? minimum
            widths.append(min(maximum, max(minimum, desired)))
        }
        columnWidths = widths
        contentWidth = max(1, widths.reduce(0, +))

        cellLayouts = attributed.enumerated().map { row, cells in
            cells.enumerated().map { column, cell in
                let rect = Self.textRect(width: widths[column], theme: theme)
                let make = { TableCellLayout(text: cell, width: rect.width, typingAttributes: defaults[row][column]) }
                return cache?.layout(keys[row][column].with(width: rect.width), make) ?? make()
            }
        }
        let heights = cellLayouts.map { row in
            let height = row.map { layout in
                layout.height + 2 * theme.tableCellPaddingY
            }.max() ?? theme.tableRowMinHeight
            return max(theme.tableRowMinHeight, height)
        }
        rowHeights = heights
        let visibleWidth = min(contentWidth, max(1, availableWidth))
        #if os(macOS)
        let footer = contentWidth > visibleWidth ? theme.tableScrollbarHeight : 0
        #else
        let footer: CGFloat = 0
        #endif
        size = CGSize(width: visibleWidth, height: max(1, heights.reduce(0, +)) + footer)
        super.init()
    }

    /// Reuse immutable cell shaping and geometry for an identical table at another source range.
    init(table: MarkdownTable, layout: TableBlock) {
        self.table = table
        key = "\(table.range.location)|\(table.source)"
        size = layout.size
        contentWidth = layout.contentWidth
        columnWidths = layout.columnWidths
        rowHeights = layout.rowHeights
        cells = layout.cells
        cellLayouts = layout.cellLayouts
        super.init()
    }

    /// Each character's markup (`.mdTableSpan`), outermost first, in runs.
    private static func markSpans(_ spans: [TableInlineSpan], in value: NSMutableAttributedString) {
        guard !spans.isEmpty else { return }
        var stacks = Array(repeating: [String](), count: value.length)
        for span in spans where NSMaxRange(span.range) <= value.length {
            let marker: String = switch span.kind {
            case .strong: "**"
            case .emphasis: "*"
            case .code: "`"
            case .link(let url): "](" + url + ")"
            }
            for index in span.range.location..<NSMaxRange(span.range) { stacks[index].append(marker) }
        }
        var start = 0
        while start < stacks.count {
            var end = start + 1
            while end < stacks.count, stacks[end] == stacks[start] { end += 1 }
            if !stacks[start].isEmpty {
                value.addAttribute(.mdTableSpan, value: stacks[start] as NSArray, range: NSRange(location: start, length: end - start))
            }
            start = end
        }
    }

    /// A cell's text as the cell editor holds it, as Markdown: its bold, italics, code and links
    /// (`.mdTableSpan`) written back around the words they cover. Pure.
    static func markdown(of text: NSAttributedString) -> String {
        let ns = text.string as NSString
        var out = ""
        var open: [String] = []
        func opener(_ marker: String) -> String { marker.hasPrefix("](") ? "[" : marker }
        text.enumerateAttribute(.mdTableSpan, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            let stack = value as? [String] ?? []
            var common = 0
            while common < min(open.count, stack.count), open[common] == stack[common] { common += 1 }
            for marker in open[common...].reversed() { out += marker }
            for marker in stack[common...] { out += opener(marker) }
            open = stack
            out += ns.substring(with: range)
        }
        for marker in open.reversed() { out += marker }
        return out
    }

    private static func textRect(width: CGFloat, theme: Theme) -> CGRect {
        TableCellLayout.textRect(in: CGRect(x: 0, y: 0, width: width, height: theme.tableRowMinHeight), theme: theme)
    }

    func cellRect(row: Int, column: Int) -> CGRect? {
        guard row >= 0, row < rowHeights.count, column >= 0, column < columnWidths.count else { return nil }
        return CGRect(x: columnWidths.prefix(column).reduce(0, +),
                      y: rowHeights.prefix(row).reduce(0, +),
                      width: columnWidths[column], height: rowHeights[row])
    }

    var spokenLabel: String {
        let headers = table.header.map(\.plainText)
        var parts = ["Table, \(rowHeights.count) rows, \(table.columnCount) columns"]
        parts.append("Header, " + headers.joined(separator: ", "))
        for (index, row) in table.rows.enumerated() {
            let cells = row.enumerated().map { column, cell in
                let header = headers[safe: column] ?? "Column \(column + 1)"
                return "\(header), \(cell.plainText)"
            }
            parts.append("Row \(index + 2), " + cells.joined(separator: "; "))
        }
        return parts.joined(separator: ". ") + "."
    }

    // Identity (NSObject's), on purpose: text storage uniques attribute values by `isEqual`, and a
    // block equal by table and size kept the old block, so a small table restyled in a new font
    // or size kept drawing the old one (its cells' type is in the block, not in the size).

    private static func font(_ font: PlatformFont, bold: Bool, italic: Bool) -> PlatformFont {
        #if os(macOS)
        var result = font
        if bold { result = NSFontManager.shared.convert(result, toHaveTrait: .boldFontMask) }
        if italic { result = NSFontManager.shared.convert(result, toHaveTrait: .italicFontMask) }
        return result
        #else
        var traits = font.fontDescriptor.symbolicTraits
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        return font.fontDescriptor.withSymbolicTraits(traits).map { UIFont(descriptor: $0, size: font.pointSize) } ?? font
        #endif
    }
}

/// Shaped cells by what decides their shape (the cell's Markdown, header or first-column bold,
/// alignment, text width), shared by an editor's tables: an edit re-measures and re-lays out only
/// the cells it changed, and a column whose width changed, not every cell (2026-11-16: an 8 x 60
/// table rebuilt all 488 cells, about 50 ms, on every commit, Tab after an edit and row/column
/// command). Cleared with the layouts when the width or typography changes.
final class TableCellCache {
    struct Key: Hashable {
        let text: String
        let strong: Bool
        let alignment: TableAlignment
        let width: CGFloat

        func with(width: CGFloat) -> Key { Key(text: text, strong: strong, alignment: alignment, width: width) }
    }

    private var widths: [Key: CGFloat] = [:]
    private var layouts: [Key: TableCellLayout] = [:]

    func width(_ key: Key, _ measure: () -> CGFloat) -> CGFloat {
        if let width = widths[key] { return width }
        if widths.count >= 8_192 { widths.removeAll(keepingCapacity: true) }
        let width = measure()
        widths[key] = width
        return width
    }

    func layout(_ key: Key, _ make: () -> TableCellLayout) -> TableCellLayout {
        if let layout = layouts[key] { return layout }
        if layouts.count >= 8_192 { layouts.removeAll(keepingCapacity: true) }
        let layout = make()
        layouts[key] = layout
        return layout
    }

    func removeAll() {
        widths.removeAll(keepingCapacity: true)
        layouts.removeAll(keepingCapacity: true)
    }
}

/// Per-editor table layout and horizontal scroll state.
final class EditorTables: @unchecked Sendable {
    /// The visible editor width minus its horizontal gutters, independent of the prose measure.
    var availableWidth: CGFloat = Theme.standard.editorMeasure {
        didSet {
            if availableWidth != oldValue { invalidateLayoutCache() }
        }
    }
    /// The pane's left margin a wide table keeps clear, in the editor view's coordinates: the
    /// project rail's while it shows beside this editor (`EditorController.tableLeadingReserve`),
    /// else 0. A wide table starts no further left (`MarkdownLayoutManager.tableRect`) and its
    /// room ends at the right gutter (`room`).
    var leadingReserve: CGFloat = 0

    /// `availableWidth` for a pane `width` wide whose text column is `column` wide: the pane
    /// between its gutters; with a `reserve` on the left, from there to the right gutter, never
    /// narrower than the column. Pure.
    static func room(paneWidth width: CGFloat, column: CGFloat, reserve: CGFloat, theme: Theme) -> CGFloat {
        let gutter = theme.editorHorizontalGutter(paneWidth: width)
        guard reserve > 0 else { return width - 2 * gutter }
        return max(column, width - max(reserve, gutter) - gutter)
    }
    /// Horizontal scroll by table source: a block in the storage keeps its old range after an
    /// edit above moves it (it is restyled only when touched), so a location-keyed offset was lost
    /// whenever the table was restyled (a cell committed, a line typed right above it).
    private var offsets: [String: CGFloat] = [:]
    /// The offsets of tables an edit touched, held over the touched range until it is re-parsed.
    private var carried: [(range: NSRange, offset: CGFloat)] = []
    private var parsed: [MarkdownTable] = []
    private var layouts: [String: TableBlock] = [:]
    private var dirtyRanges: [NSRange] = []

    var hasTables: Bool { !parsed.isEmpty }

    /// Keep unaffected table coordinates current without reading the document. A touched table is
    /// dropped, while its approximate new extent widens the immediately following highlight pass.
    func didReplaceCharacters(in range: NSRange, replacementLength: Int) {
        let delta = replacementLength - range.length
        let oldEnd = NSMaxRange(range)
        parsed = parsed.compactMap { table in
            let start = table.range.location
            let end = NSMaxRange(table.range)
            if range.length == 0 {
                if range.location >= start, range.location <= end {
                    touched(table, NSRange(location: start, length: max(0, table.range.length + delta)))
                    return nil
                }
                return range.location < start ? table.offsettingRange(by: delta) : table
            }
            if end <= range.location { return table }
            if start >= oldEnd { return table.offsettingRange(by: delta) }
            let newStart = min(start, range.location)
            touched(table, NSRange(location: newStart, length: max(0, table.range.length + delta)))
            return nil
        }
    }

    private func touched(_ table: MarkdownTable, _ dirty: NSRange) {
        dirtyRanges.append(dirty)
        if let offset = offsets.removeValue(forKey: table.source) { carried.append((dirty, offset)) }
    }

    func rangeForRescan(around range: NSRange) -> NSRange {
        dirtyRanges.reduce(range) { result, dirty in
            let intersects = NSIntersectionRange(result, dirty).length > 0
            let touches = NSMaxRange(result) == dirty.location || NSMaxRange(dirty) == result.location
            return intersects || touches ? NSUnionRange(result, dirty) : result
        }
    }

    func blocks(intersecting range: NSRange, touching: Bool = false) -> [MarkdownTable] {
        parsed.filter { table in
            if NSIntersectionRange(table.range, range).length > 0 { return true }
            guard touching else { return false }
            return NSMaxRange(table.range) == range.location || table.range.location == NSMaxRange(range)
        }
    }

    func hasTable(intersecting range: NSRange) -> Bool {
        parsed.contains { NSIntersectionRange($0.range, range).length > 0 }
    }

    /// Every table the highlighter has parsed, in order: current through every edit (shifted,
    /// or re-parsed in the same `processEditing`), so the editor never parses the note to find one.
    var all: [MarkdownTable] { parsed }

    /// The table holding `location` (the end of its last row included).
    func table(containing location: Int) -> MarkdownTable? {
        parsed.first { location >= $0.range.location && location <= NSMaxRange($0.range) }
    }

    /// Replace cached blocks in the rescanned windows and return all blocks touching `wanted`.
    /// The windows are paragraph-bounded, non-folded portions of the current highlight pass.
    func rescan(_ source: NSString, ranges: [NSRange], wanted: NSRange) -> [MarkdownTable] {
        for range in ranges where range.length > 0 {
            parsed.removeAll {
                NSIntersectionRange($0.range, range).length > 0 || NSMaxRange($0.range) == range.location
                    || $0.range.location == NSMaxRange(range)
            }
            let found = MarkdownTables.blocks(in: source, range: range)
            for table in found {
                // The edited table keeps its scroll (clamped to its new width when drawn).
                if let held = carried.first(where: { NSIntersectionRange($0.range, table.range).length > 0
                    || NSMaxRange($0.range) == table.range.location || $0.range.location == NSMaxRange(table.range) }) {
                    offsets[table.source] = held.offset
                }
            }
            parsed.append(contentsOf: found)
        }
        carried.removeAll { held in
            ranges.contains { range in
                NSIntersectionRange(held.range, range).length > 0 || NSMaxRange(held.range) == range.location
                    || held.range.location == NSMaxRange(range)
            }
        }
        dirtyRanges.removeAll { dirty in
            ranges.contains { range in
                NSIntersectionRange(dirty, range).length > 0 || NSMaxRange(dirty) == range.location
                    || dirty.location == NSMaxRange(range)
            }
        }
        parsed.sort { $0.range.location < $1.range.location }
        return blocks(intersecting: wanted)
    }

    /// Every table, an excerpt box's too, takes its content's width up to the pane's width between
    /// its gutters (`availableWidth`); wider content scrolls inside its grid. Where a table sits is
    /// `MarkdownLayoutManager.tableRect` (2026-11-13: a box's table is no longer held to the box).
    /// On an iPhone-width pane a box's table stays inside the box's padding (`inBox`): the box
    /// keeps the editor's gutters instead of growing to the screen's edges (2026-11-14).
    func block(for table: MarkdownTable, theme: Theme, inBox: Bool = false) -> TableBlock {
        let narrowed = inBox && theme.boxKeepsGutters(tableAvailableWidth: availableWidth)
        let key = narrowed ? "\u{1}" + table.source : table.source
        if let layout = layouts[key] { return TableBlock(table: table, layout: layout) }
        if layouts.count >= 32 { layouts.removeAll(keepingCapacity: true) }
        let width = narrowed ? max(1, availableWidth - 2 * theme.excerptPad) : availableWidth
        let block = TableBlock(table: table, availableWidth: width, theme: theme, cache: cells)
        layouts[key] = block
        return block
    }

    /// Typography and colors are embedded in the attributed cells held by a layout template.
    func invalidateLayoutCache() {
        layouts.removeAll(keepingCapacity: true)
        cells.removeAll()
    }

    private let cells = TableCellCache()

    func offset(for block: TableBlock) -> CGFloat {
        min(max(0, offsets[block.table.source] ?? 0), max(0, block.contentWidth - block.size.width))
    }

    #if os(macOS)
    func scrollbar(for block: TableBlock, in rect: CGRect, theme: Theme) -> TableScrollbarGeometry? {
        let maximum = block.contentWidth - block.size.width
        guard maximum > 0 else { return nil }
        let hitRect = CGRect(x: rect.minX, y: rect.minY + block.gridHeight,
                             width: rect.width, height: theme.tableScrollbarHeight)
        let track = CGRect(x: rect.minX + theme.tableScrollbarInset,
                           y: hitRect.midY - theme.tableScrollbarThickness / 2,
                           width: max(1, rect.width - 2 * theme.tableScrollbarInset),
                           height: theme.tableScrollbarThickness)
        let width = min(track.width, max(theme.tableScrollbarMinThumb, track.width * block.size.width / block.contentWidth))
        let thumb = CGRect(x: track.minX + (track.width - width) * offset(for: block) / maximum,
                           y: track.minY, width: width, height: track.height)
        return TableScrollbarGeometry(hitRect: hitRect, track: track, thumb: thumb, maximumOffset: maximum)
    }
    #endif

    @discardableResult
    func scroll(_ block: TableBlock, by delta: CGFloat) -> Bool {
        let old = offset(for: block)
        let next = min(max(0, old + delta), max(0, block.contentWidth - block.size.width))
        guard abs(next - old) > 0.01 else { return false }
        offsets[block.table.source] = next
        return true
    }

    @discardableResult
    func reveal(column: Int, in block: TableBlock) -> Bool {
        guard let cell = block.cellRect(row: 0, column: column) else { return false }
        let old = offset(for: block)
        var next = old
        if cell.minX < old { next = cell.minX }
        if cell.maxX > old + block.size.width { next = cell.maxX - block.size.width }
        next = min(max(0, next), max(0, block.contentWidth - block.size.width))
        guard abs(next - old) > 0.01 else { return false }
        offsets[block.table.source] = next
        return true
    }

    static func adjacentCell(row: Int, column: Int, in table: MarkdownTable, forward: Bool) -> TableCellAddress {
        let rowCount = table.rows.count + 1
        let count = max(1, rowCount * table.columnCount)
        let current = min(max(0, row * table.columnCount + column), count - 1)
        let next = forward ? (current + 1) % count : (current - 1 + count) % count
        return TableCellAddress(row: next / table.columnCount, column: next % table.columnCount)
    }

    static func addingRowAfterLastCell(in table: MarkdownTable, row: Int, column: Int) -> String? {
        guard row == table.rows.count, column == table.columnCount - 1 else { return nil }
        return table.insertingRow(at: table.rows.count + 1)
    }

    func draw(_ block: TableBlock, in rect: CGRect, theme: Theme, dimmed: Bool) {
        #if os(macOS)
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let clip = NSBezierPath(roundedRect: rect, xRadius: theme.tableRadius, yRadius: theme.tableRadius)
        #else
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let clip = UIBezierPath(roundedRect: rect, cornerRadius: theme.tableRadius)
        #endif
        let alpha = dimmed ? theme.focusChromeAlpha : 1
        let offset = offset(for: block)
        let grid = CGRect(origin: rect.origin, size: CGSize(width: rect.width, height: block.gridHeight))
        context.saveGState()
        clip.addClip()
        // Fills keep the token's own alpha (tables are outlines: both are clear), dimmed with the chrome.
        let tableFill = theme.tableBg.platform
        if tableFill.cgColor.alpha > 0 {
            tableFill.withAlphaComponent(tableFill.cgColor.alpha * alpha).setFill()
            clip.fill()
        }
        let headerFill = theme.tableHeaderBg.platform
        if headerFill.cgColor.alpha > 0, let headerHeight = block.rowHeights.first {
            headerFill.withAlphaComponent(headerFill.cgColor.alpha * alpha).setFill()
            fill(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: headerHeight))
        }

        theme.mdHr.platform.withAlphaComponent(alpha).setStroke()
        // Horizontal rules only (Bringhurst/Tufte: no vertical grid noise; firmer rule under the header).
        var y = rect.minY
        for (rowIndex, height) in block.rowHeights.dropLast().enumerated() {
            y += height
            let width = rowIndex == 0 ? theme.tableHeaderDividerWidth : theme.tableDividerWidth
            stroke(from: CGPoint(x: rect.minX, y: y), to: CGPoint(x: rect.maxX, y: y), width: width)
        }

        context.saveGState()
        context.clip(to: grid)
        // Only the cells in the area being painted: a frame showing a few rows of a 60-row table
        // typeset every cell of it (and found each cell's place by summing the rows above it).
        let painted = context.boundingBoxOfClipPath
        var top = rect.minY
        for row in block.cells.indices where row < block.rowHeights.count {
            let height = block.rowHeights[row]
            defer { top += height }
            guard top < painted.maxY else { break }
            guard top + height > painted.minY else { continue }
            var left = rect.minX - offset
            for column in block.cells[row].indices where column < block.columnWidths.count {
                let cell = CGRect(x: left, y: top, width: block.columnWidths[column], height: height)
                left += cell.width
                guard cell.intersects(painted) else { continue }
                let inset = TableCellLayout.textRect(in: cell, theme: theme)
                block.cellLayouts[row][column].draw(at: inset.origin)
            }
        }
        context.restoreGState()
        #if os(macOS)
        if let scrollbar = scrollbar(for: block, in: rect, theme: theme) {
            let radius = theme.tableScrollbarThickness / 2
            theme.tableScrollbarTrack.platform.withAlphaComponent(alpha).setFill()
            NSBezierPath(roundedRect: scrollbar.track, xRadius: radius, yRadius: radius).fill()
            theme.tableScrollbarThumb.platform.withAlphaComponent(alpha).setFill()
            NSBezierPath(roundedRect: scrollbar.thumb, xRadius: radius, yRadius: radius).fill()
        }
        #endif
        context.restoreGState()
    }

    private func fill(_ rect: CGRect) {
        #if os(macOS)
        rect.fill(using: .sourceOver)
        #else
        UIRectFillUsingBlendMode(rect, .normal)
        #endif
    }

    private func stroke(from: CGPoint, to: CGPoint, width: CGFloat) {
        #if os(macOS)
        let path = NSBezierPath()
        path.move(to: from)
        path.line(to: to)
        path.lineWidth = width
        path.stroke()
        #else
        let path = UIBezierPath()
        path.move(to: from)
        path.addLine(to: to)
        path.lineWidth = width
        path.stroke()
        #endif
    }
}

private extension Array {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
