import Foundation
#if os(macOS)
import AppKit
typealias PlatformTableCellEditor = TableCellTextView
typealias TableCellClipView = NSView
#else
import UIKit
typealias PlatformTableCellEditor = TableCellTextView
typealias TableCellClipView = UIView
#endif

enum TableCommand: Equatable {
    case insertRowAbove
    case insertRowBelow
    case insertColumnLeft
    case insertColumnRight
    case deleteRow
    case deleteColumn
    case alignLeft
    case alignCenter
    case alignRight
    case deleteTable
    case copyMarkdown
    case editMarkdown
}

/// Insert Table in the iPhone's edit menu (2026-11-16): the iPhone's one way in (the Mac and iPad
/// have Format › Insert Table ⌥⌘T, the iPad also its shortcut bar's Table). Offered only at a caret
/// in a note that can be edited, never inside a table. Pure.
enum InsertTableEntry {
    static let title = "Insert Table"
    static let symbol = "tablecells"

    static func offered(phone: Bool, editable: Bool, selection: NSRange, inTable: Bool) -> Bool {
        phone && editable && selection.length == 0 && !inTable
    }
}

final class TableEditingSession {
    var range: NSRange
    let row: Int
    let column: Int
    let originalPlainText: String
    let editor: PlatformTableCellEditor
    let clipView: TableCellClipView
    let layout: TableCellLayout
    var isPositioning = false

    init(range: NSRange, row: Int, column: Int, originalPlainText: String, editor: PlatformTableCellEditor,
         clipView: TableCellClipView, layout: TableCellLayout) {
        self.range = range
        self.row = row
        self.column = column
        self.originalPlainText = originalPlainText
        self.editor = editor
        self.clipView = clipView
        self.layout = layout
    }
}

@MainActor
extension EditorController {
    @discardableResult
    func insertTable() -> Bool {
        guard let textView, textView.isEditable else { return false }
        endTableCellEditing(commit: true)
        let edit = MarkdownTables.insertion(in: storage.nsString, replacing: selection)
        replace(edit.range, with: edit.replacement, selecting: NSRange(location: edit.range.location, length: 0),
                undoName: "Insert Table")
        let start = edit.range.location + (edit.replacement as NSString).range(of: "|").location
        guard let table = currentTable(at: start), table.range.location == start else { return true }
        // "Header 1" selected, so typing replaces the placeholder (the caret sat before it).
        beginTableCellEditing(range: table.range, row: 0, column: 0, selectAll: true)
        return true
    }

    @discardableResult
    func replaceTableCell(tableRange: NSRange, row: Int, column: Int, value: String) -> Bool {
        guard let table = currentTable(at: tableRange.location), table.range.location == tableRange.location,
              row >= 0, row <= table.rows.count, column >= 0, column < table.columnCount else { return false }
        let replacement = table.replacingCell(row: row, column: column, with: value)
        guard replacement != table.source else { return true }
        replace(table.range, with: replacement,
                selecting: NSRange(location: table.range.location, length: 0), undoName: "Edit Table Cell")
        return true
    }

    func beginTableCellEditing(atContainerPoint point: CGPoint) -> Bool {
        guard textView?.isEditable == true, let hit = markdownLayout?.tableCell(at: point) else { return false }
        beginTableCellEditing(range: hit.range, row: hit.row, column: hit.column, click: point)
        return tableEditing != nil
    }

    func beginTableCellEditing(range: NSRange, row: Int, column: Int, selectAll: Bool = false, click: CGPoint? = nil) {
        guard let textView, textView.isEditable, let manager = markdownLayout else { return }
        // Committing the previous cell can change the table's range, rows and scroll key.
        let oldLength = storage.length
        let followsPrevious = tableEditing.map { NSMaxRange($0.range) <= range.location } ?? false
        endTableCellEditing(commit: true)
        let location = range.location + (followsPrevious ? storage.length - oldLength : 0)
        guard let table = currentTable(at: location) else { return }
        manager.ensureLayout(forCharacterRange: table.range)
        guard let hit = manager.tableCell(in: table.range, row: row, column: column, reveal: click == nil) else { return }
        let layout = hit.block.cellLayouts[row][column]
        let label = "Row \(row + 1), \(table.header[column].plainText)"
        let cellLayout = TableCellLayout(text: layout.storage, width: layout.container.size.width,
                                        typingAttributes: layout.typingAttributes)
        let clipView = TableCellClipView(frame: .zero)
        let editor = TableCellTextView(frame: CGRect(origin: .zero, size: hit.rect.size), textContainer: cellLayout.container)
        editor.tableController = self
        #if os(macOS)
        editor.isRichText = false
        editor.isVerticallyResizable = false
        editor.isHorizontallyResizable = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.usesFindBar = false
        editor.isIncrementalSearchingEnabled = false
        editor.textStorage?.setAttributedString(layout.storage)
        editor.backgroundColor = (row == 0 ? theme.tableHeaderBg : theme.tableBg).platform
        editor.insertionPointColor = theme.editorCaret.platform
        editor.selectedTextAttributes = [.backgroundColor: theme.editorSelection.platform]
        editor.setAccessibilityLabel(label)
        editor.wantsLayer = true
        clipView.wantsLayer = true
        clipView.layer?.masksToBounds = true
        editor.layer?.borderWidth = theme.focusRingWidth
        editor.layer?.borderColor = theme.editorCaret.platform.cgColor
        closeSelectionPopover()
        onTextClick?()
        #else
        editor.isScrollEnabled = true
        editor.smartQuotesType = .no
        editor.smartDashesType = .no
        editor.textStorage.setAttributedString(layout.storage)
        editor.backgroundColor = (row == 0 ? theme.tableHeaderBg : theme.tableBg).platform
        editor.tintColor = theme.editorCaret.platform
        editor.accessibilityLabel = label
        editor.layer.borderWidth = theme.focusRingWidth
        editor.layer.borderColor = theme.editorCaret.platform.cgColor
        clipView.clipsToBounds = true
        #endif
        editor.typingAttributes = layout.typingAttributes
        clipView.addSubview(editor)
        textView.addSubview(clipView)
        tableEditing = TableEditingSession(range: table.range, row: row, column: column,
                                           originalPlainText: layout.storage.string, editor: editor,
                                           clipView: clipView, layout: cellLayout)
        manager.editingTableRange = table.range
        clearTableCellHighlights(in: table.range)
        repositionTableCellEditor(reveal: false)
        #if os(macOS)
        layoutMarginNotes()
        textView.window?.makeFirstResponder(editor)
        if let click {
            let local = CGPoint(x: click.x - hit.rect.minX, y: click.y - hit.rect.minY)
            editor.setSelectedRange(NSRange(location: editor.characterIndexForInsertion(at: local), length: 0))
        } else {
            editor.setSelectedRange(NSRange(location: 0, length: selectAll ? cellLayout.storage.length : 0))
        }
        #else
        editor.becomeFirstResponder()
        if let click, let position = editor.closestPosition(to: CGPoint(x: click.x - hit.rect.minX, y: click.y - hit.rect.minY)) {
            editor.selectedTextRange = editor.textRange(from: position, to: position)
        } else {
            editor.selectedRange = NSRange(location: 0, length: selectAll ? cellLayout.storage.length : 0)
        }
        #endif
    }

    /// Drop transient selection/find paint before moving or removing the overlay.
    private func clearTableCellHighlights(in range: NSRange) {
        let valid = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
        #if os(macOS)
        if valid.length > 0 { markdownLayout?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: valid) }
        #else
        if valid.length > 0 { storage.removeAttribute(.backgroundColor, range: valid) }
        #endif
        if let editor = tableEditing?.editor {
            #if os(macOS)
            editor.layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: (editor.string as NSString).length))
            editor.setSelectedRange(NSRange(location: 0, length: 0))
            #else
            editor.selectedRange = NSRange(location: 0, length: 0)
            #endif
        }
        #if os(macOS)
        textView?.needsDisplay = true
        #else
        textView?.setNeedsDisplay()
        #endif
    }

    func endTableCellEditing(commit: Bool) {
        guard let session = tableEditing else { return }
        clearTableCellHighlights(in: session.range)
        tableEditing = nil
        markdownLayout?.editingTableRange = nil
        let value = editedCellMarkdown(session)
        session.editor.removeFromSuperview()
        session.clipView.removeFromSuperview()
        if commit, let value {
            _ = replaceTableCell(tableRange: session.range, row: session.row, column: session.column, value: value)
        }
        if let textView {
            #if os(macOS)
            textView.window?.makeFirstResponder(textView)
            layoutMarginNotes()
            #else
            textView.becomeFirstResponder()
            #endif
        }
    }

    /// The open cell's words as Markdown, its bold, italics, code and links written back
    /// (`TableBlock.markdown(of:)`), or nil while they are unchanged.
    private func editedCellMarkdown(_ session: TableEditingSession) -> String? {
        #if os(macOS)
        let text = session.editor.attributedString()
        #else
        let text = session.editor.attributedText ?? NSAttributedString()
        #endif
        return text.string == session.originalPlainText ? nil : TableBlock.markdown(of: text)
    }

    /// The note as a save must write it while a cell is open: the cell's edit in place (nil when
    /// no cell is open or its words are unchanged). The note's text itself changes only when the
    /// cell commits; a save before a note switch, an outside reload or quitting would otherwise
    /// write the note without the words and then drop them with the overlay.
    var textWithOpenCell: String? {
        guard let session = tableEditing, let value = editedCellMarkdown(session),
              let table = currentTable(at: session.range.location), table.range.location == session.range.location else { return nil }
        let cell = table.replacingCell(row: session.row, column: session.column, with: value)
        return storage.nsString.replacingCharacters(in: table.range, with: cell)
    }

    /// The cell editor's words changed: an edit of the note (autosave runs; an outside change
    /// waits for the save instead of reloading over them).
    func tableCellTextChanged() {
        resizeTableCellEditor()
        guard !isLoading else { return }
        onChange?()
    }

    func resizeTableCellEditor() {
        // The row stays fixed until commit; typing never changes its text width or grows an overlay over the next row.
        repositionTableCellEditor(reveal: false)
    }

    /// Full cell geometry drives text layout; only the clipping view follows the visible portion.
    func repositionTableCellEditor(reveal: Bool = true) {
        guard let session = tableEditing, !session.isPositioning, let textView, let manager = markdownLayout else { return }
        session.isPositioning = true
        defer { session.isPositioning = false }
        manager.ensureLayout(forCharacterRange: session.range)
        guard let hit = manager.tableCell(in: session.range, row: session.row, column: session.column, reveal: reveal),
              !hit.visibleRect.isNull, !hit.visibleRect.isEmpty else {
            session.clipView.isHidden = true
            return
        }
        #if os(macOS)
        // Fractional layout can leave a subpixel intersection at a column boundary.
        guard hit.visibleRect.width > theme.tableDividerWidth, hit.visibleRect.height > theme.tableDividerWidth else {
            session.clipView.isHidden = true
            return
        }
        let origin = textView.textContainerOrigin
        #else
        let origin = CGPoint(x: textView.textContainerInset.left, y: textView.textContainerInset.top)
        #endif
        let visible = hit.visibleRect.offsetBy(dx: origin.x, dy: origin.y)
        session.clipView.isHidden = false
        session.clipView.frame = visible
        let frame = hit.rect.offsetBy(dx: origin.x - visible.minX, dy: origin.y - visible.minY)
        session.editor.frame = frame
        let textRect = TableCellLayout.textRect(in: CGRect(origin: .zero, size: frame.size), theme: theme)
        #if os(macOS)
        session.editor.textContainerInset = NSSize(width: textRect.minX, height: textRect.minY)
        #else
        session.editor.textContainerInset = UIEdgeInsets(top: textRect.minY, left: textRect.minX,
                                                         bottom: frame.height - textRect.maxY, right: frame.width - textRect.maxX)
        #endif
        session.layout.setWidth(textRect.width)
    }

    func moveTableCell(forward: Bool) {
        guard let session = tableEditing, let before = currentTable(at: session.range.location) else { return }
        let next = EditorTables.adjacentCell(row: session.row, column: session.column, in: before, forward: forward)
        let location = session.range.location
        endTableCellEditing(commit: true)
        guard let table = currentTable(at: location) else { return }
        beginTableCellEditing(range: table.range, row: next.row, column: next.column, selectAll: true)
    }

    func moveTableCellVertically(forward: Bool) {
        guard let session = tableEditing, let before = currentTable(at: session.range.location) else { return }
        let target = session.row + (forward ? 1 : -1)
        let location = session.range.location
        if target < 0 || target > before.rows.count {
            endTableCellEditing(commit: true)
            selection = NSRange(location: forward ? NSMaxRange(currentTable(at: location)?.range ?? before.range) : location,
                                length: 0)
            return
        }
        endTableCellEditing(commit: true)
        if let table = currentTable(at: location) {
            beginTableCellEditing(range: table.range, row: target, column: min(session.column, table.columnCount - 1))
        }
    }

    func enterTableFromCaret(forward: Bool) -> Bool {
        guard tableEditing == nil, textView?.isEditable == true else { return false }
        let caret = selection.location
        let ns = storage.nsString
        let paragraph = ns.length > 0
            ? ns.paragraphRange(for: NSRange(location: min(caret, ns.length - 1), length: 0))
            : NSRange(location: 0, length: 0)
        // Every Up and Down arrow asks: only the nearest table, from the storage's index, with
        // nothing but blank lines between (it parsed the whole note on every arrow key).
        let tables = storage.tables.all
        let nearest = forward ? tables.first { $0.range.location >= NSMaxRange(paragraph) }
            : tables.last { NSMaxRange($0.range) <= paragraph.location }
        guard let table = nearest else { return false }
        let gap = forward ? NSRange(location: NSMaxRange(paragraph), length: table.range.location - NSMaxRange(paragraph))
            : NSRange(location: NSMaxRange(table.range), length: paragraph.location - NSMaxRange(table.range))
        guard ns.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, options: [], range: gap).location == NSNotFound else {
            return false
        }
        // Only from the paragraph's last line going down (its first going up): Down on the first
        // line of a wrapped paragraph jumped into the table past the paragraph's other lines.
        if let manager = markdownLayout, ns.length > 0 {
            let edge = forward ? max(paragraph.location, NSMaxRange(paragraph) - 1) : paragraph.location
            var line = NSRange(location: 0, length: 0)
            manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: min(caret, ns.length - 1)), effectiveRange: &line)
            guard NSLocationInRange(manager.glyphIndexForCharacter(at: min(edge, ns.length - 1)), line) else { return false }
        }
        beginTableCellEditing(range: table.range, row: forward ? 0 : table.rows.count, column: 0)
        return tableEditing != nil
    }

    /// Return only has table meaning in the final body cell; elsewhere it remains multiline.
    func returnInTableCell() -> Bool {
        guard let session = tableEditing, let before = currentTable(at: session.range.location),
              EditorTables.addingRowAfterLastCell(in: before, row: session.row, column: session.column) != nil else { return false }
        let location = session.range.location
        endTableCellEditing(commit: true)
        guard let table = currentTable(at: location),
              let replacement = EditorTables.addingRowAfterLastCell(in: table, row: table.rows.count, column: table.columnCount - 1) else {
            return true
        }
        replace(table.range, with: replacement, selecting: NSRange(location: table.range.location, length: 0), undoName: "Insert Table Row")
        if let updated = currentTable(at: location) {
            beginTableCellEditing(range: updated.range, row: updated.rows.count, column: 0)
        }
        return true
    }

    func performTableCommand(_ command: TableCommand, hit: TableCellHit) {
        endTableCellEditing(commit: true)
        guard let table = currentTable(at: hit.range.location) else { return }
        let replacement: String?
        switch command {
        case .insertRowAbove: replacement = table.insertingRow(at: max(1, hit.row))
        case .insertRowBelow: replacement = table.insertingRow(at: min(table.rows.count + 1, hit.row + 1))
        case .insertColumnLeft: replacement = table.insertingColumn(at: hit.column)
        case .insertColumnRight: replacement = table.insertingColumn(at: hit.column + 1)
        case .deleteRow: replacement = hit.row == 0 ? nil : table.deletingRow(at: hit.row)
        case .deleteColumn: replacement = table.columnCount > 2 ? table.deletingColumn(at: hit.column) : nil
        case .alignLeft: replacement = table.settingAlignment(.left, column: hit.column)
        case .alignCenter: replacement = table.settingAlignment(.center, column: hit.column)
        case .alignRight: replacement = table.settingAlignment(.right, column: hit.column)
        case .deleteTable: replacement = ""
        case .copyMarkdown:
            #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(table.source, forType: .string)
            #else
            UIPasteboard.general.string = table.source
            #endif
            return
        case .editMarkdown:
            editTableAsMarkdown(table.range)
            return
        }
        guard let replacement else { return }
        replace(table.range, with: replacement, selecting: NSRange(location: table.range.location, length: 0),
                undoName: command == .deleteTable ? "Delete Table" : "Edit Table")
    }

    func editTableAsMarkdown(_ range: NSRange) {
        endTableCellEditing(commit: true)
        rawTableRange = range
        storage.setRawTable(range)
        selection = NSRange(location: min(range.location + 1, storage.length), length: 0)
    }

    func tableSelectionChanged() {
        guard let range = rawTableRange else { return }
        let caret = selection.location
        guard caret < range.location || caret >= NSMaxRange(range) else { return }
        rawTableRange = nil
        storage.setRawTable(nil)
    }

    @discardableResult
    func pasteTable(html: String?, text plain: String?) -> Bool {
        guard textView?.isEditable == true else { return false }
        guard let markdown = MarkdownTablePaste.table(html: html, text: plain) else { return false }
        let target = selection
        let paste = MarkdownTables.pasteInsertion(markdown, in: storage.nsString, replacing: target)
        replace(target, with: paste.replacement, selecting: NSRange(location: paste.caret, length: 0),
                undoName: "Paste Table")
        return true
    }

    /// From the storage's table index (every Tab, Return, commit and command used to copy and
    /// parse the whole note four times over: 180 ms a Tab in a 3,000-line note with ten tables).
    private func currentTable(at location: Int) -> MarkdownTable? {
        storage.tables.table(containing: location)
    }
}

#if os(macOS)
struct TableScrollbarDrag {
    let range: NSRange
    let key: String
    let grabOffset: CGFloat
}

@MainActor
extension EditorController {
    /// Shared by both event entry points, including the cell editor's forwarded wheel events.
    /// A table owns its whole viewport even at either scroll end or without any overflow.
    func table(under event: NSEvent) -> TableHit? {
        guard let view = textView else { return nil }
        let local = view.convert(event.locationInWindow, from: nil)
        let origin = view.textContainerOrigin
        return markdownLayout?.table(at: CGPoint(x: local.x - origin.x, y: local.y - origin.y))
    }

    /// Apply every horizontal delta; let predominantly vertical events also scroll the note.
    /// Horizontal intent is consumed even when clamping leaves the offset unchanged.
    @discardableResult
    func scrollTable(_ hit: TableHit, with event: NSEvent) -> Bool {
        let delta = event.scrollingDeltaX != 0 ? -event.scrollingDeltaX
            : (event.modifierFlags.contains(.shift) ? -event.scrollingDeltaY : 0)
        guard delta != 0 else { return false }
        scrollTable(hit.block, range: hit.range, by: delta)
        return event.modifierFlags.contains(.shift) || abs(event.scrollingDeltaX) >= abs(event.scrollingDeltaY)
    }

    func scrollTable(_ block: TableBlock, range: NSRange, by delta: CGFloat) {
        guard storage.tables.scroll(block, by: delta) else { return }
        markdownLayout?.invalidateDisplay(forCharacterRange: range)
        textView?.needsDisplay = true
        repositionTableCellEditor(reveal: false)
    }

    func tableScrollbar(in range: NSRange, key: String) -> (TableBlock, TableScrollbarGeometry)? {
        guard range.location >= 0, NSMaxRange(range) <= storage.length,
              let block = storage.attribute(.mdTable, at: range.location, effectiveRange: nil) as? TableBlock,
              block.key == key, let rect = markdownLayout?.tableRect(for: range, block: block),
              let geometry = storage.tables.scrollbar(for: block, in: rect, theme: theme) else { return nil }
        return (block, geometry)
    }

    @discardableResult
    func beginTableScrollbarDrag(at point: CGPoint) -> Bool {
        guard let hit = markdownLayout?.table(at: point),
              let geometry = storage.tables.scrollbar(for: hit.block, in: hit.rect, theme: theme),
              geometry.hitRect.contains(point) else { return false }
        let onThumb = point.x >= geometry.thumb.minX && point.x <= geometry.thumb.maxX
        tableScrollbarDrag = TableScrollbarDrag(range: hit.range, key: hit.block.key,
                                                grabOffset: onThumb ? point.x - geometry.thumb.minX : geometry.thumb.width / 2)
        dragTableScrollbar(to: point)
        return true
    }

    func dragTableScrollbar(to point: CGPoint) {
        guard let drag = tableScrollbarDrag else { return }
        guard let (block, geometry) = tableScrollbar(in: drag.range, key: drag.key) else {
            tableScrollbarDrag = nil
            return
        }
        let offset = geometry.offset(at: point.x, grabOffset: drag.grabOffset)
        scrollTable(block, range: drag.range, by: offset - storage.tables.offset(for: block))
    }
}

/// A stable accessibility child for the grid-drawn control; it shares the mouse/trackpad offset.
@MainActor
final class TableScrollbarAccessibilityElement: NSAccessibilityElement {
    private weak var controller: EditorController?
    private let range: NSRange
    private let key: String

    init(controller: EditorController, range: NSRange, key: String) {
        self.controller = controller
        self.range = range
        self.key = key
        super.init()
        setAccessibilityParent(controller.textView)
        setAccessibilityRole(.scrollBar)
        setAccessibilityLabel("Scroll table horizontally")
        setAccessibilityOrientation(.horizontal)
        setAccessibilityMinValue(NSNumber(value: 0))
        setAccessibilityMaxValue(NSNumber(value: 1))
        setAccessibilityEnabled(true)
    }

    override func accessibilityFrame() -> NSRect {
        guard let controller, let view = controller.textView, let window = view.window,
              let (_, geometry) = controller.tableScrollbar(in: range, key: key) else { return .zero }
        let origin = view.textContainerOrigin
        let local = geometry.hitRect.offsetBy(dx: origin.x, dy: origin.y)
        return window.convertToScreen(view.convert(local, to: nil))
    }

    override func accessibilityValue() -> Any? {
        guard let controller, let (block, geometry) = controller.tableScrollbar(in: range, key: key) else { return nil }
        return NSNumber(value: Double(controller.storage.tables.offset(for: block) / geometry.maximumOffset))
    }

    override func setAccessibilityValue(_ value: Any?) {
        guard let number = value as? NSNumber, number.doubleValue.isFinite,
              let controller, let (block, geometry) = controller.tableScrollbar(in: range, key: key) else { return }
        let offset = min(1, max(0, CGFloat(number.doubleValue))) * geometry.maximumOffset
        controller.scrollTable(block, range: range, by: offset - controller.storage.tables.offset(for: block))
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    override func accessibilityPerformIncrement() -> Bool { step(forward: true) }
    override func accessibilityPerformDecrement() -> Bool { step(forward: false) }

    private func step(forward: Bool) -> Bool {
        guard let controller, let (block, _) = controller.tableScrollbar(in: range, key: key) else { return false }
        controller.scrollTable(block, range: range, by: (forward ? 1 : -1) * block.size.width / 10)
        NSAccessibility.post(element: self, notification: .valueChanged)
        return true
    }

    override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        selector == #selector(setAccessibilityValue(_:)) || super.isAccessibilitySelectorAllowed(selector)
    }
}

final class TableCellTextView: NSTextView {
    weak var tableController: EditorController?

    override var textContainerOrigin: NSPoint { NSPoint(x: textContainerInset.width, y: textContainerInset.height) }

    override func scrollWheel(with event: NSEvent) {
        if let view = tableController?.textView { view.scrollWheel(with: event) }
        else { super.scrollWheel(with: event) }
    }

    override func insertTab(_ sender: Any?) { tableController?.moveTableCell(forward: true) }
    override func insertBacktab(_ sender: Any?) { tableController?.moveTableCell(forward: false) }
    override func insertNewline(_ sender: Any?) {
        if tableController?.returnInTableCell() != true { super.insertNewline(sender) }
    }
    override func moveDown(_ sender: Any?) { tableController?.moveTableCellVertically(forward: true) }
    override func moveUp(_ sender: Any?) { tableController?.moveTableCellVertically(forward: false) }
    override func cancelOperation(_ sender: Any?) { tableController?.endTableCellEditing(commit: true) }
    override func didChangeText() {
        super.didChangeText()
        tableController?.tableCellTextChanged()
    }

    /// A plain-text view keeps the typing attributes it was given: words typed inside a bold
    /// word or a link would be neither, and the commit would split the markup around them. Type
    /// with the attributes of the character before the caret (the first one at the start).
    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        guard !stillSelecting, let storage = textStorage, storage.length > 0 else { return }
        let caret = selectedRange().location
        typingAttributes = storage.attributes(at: min(max(0, caret - 1), storage.length - 1), effectiveRange: nil)
    }
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "\r" {
            tableController?.endTableCellEditing(commit: true)
        } else {
            super.keyDown(with: event)
        }
    }
}
#else
final class TableCellTextView: UITextView {
    weak var tableController: EditorController?

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        // Every change of the words (typing, dictation, paste, autocorrection) is an edit of the note.
        NotificationCenter.default.addObserver(self, selector: #selector(textChanged),
                                               name: UITextView.textDidChangeNotification, object: self)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func textChanged() { tableController?.tableCellTextChanged() }

    @discardableResult override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        tableController?.tableCellFocusChanged()
        return became
    }

    @discardableResult override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        tableController?.tableCellFocusChanged()
        return resigned
    }

    override func insertText(_ text: String) {
        if text == "\n", tableController?.returnInTableCell() == true { return }
        super.insertText(text)
    }

    override var keyCommands: [UIKeyCommand]? {
        [
            UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(nextCell)),
            UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(previousCell)),
            UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(endCellEditing)),
            UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(endCellEditing)),
            UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(nextRow)),
            UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(previousRow)),
        ]
    }

    @objc private func nextCell() { tableController?.moveTableCell(forward: true) }
    @objc private func previousCell() { tableController?.moveTableCell(forward: false) }
    @objc private func nextRow() { tableController?.moveTableCellVertically(forward: true) }
    @objc private func previousRow() { tableController?.moveTableCellVertically(forward: false) }
    @objc private func endCellEditing() { tableController?.endTableCellEditing(commit: true) }
}
#endif

private extension Array {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
