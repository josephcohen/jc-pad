import Foundation
import CoreGraphics
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Swipe to indent (iPhone and iPad, 2026-10-31): a horizontal swipe on a list line nests it
/// (right) or un-nests it (left), as Tab / Shift-Tab do. Pure: which pans qualify, when one
/// commits, how far the line follows the finger, and the `MarkdownFormat.Change` itself
/// (`ListEditing.indent` does the editing). The recognizer is `ListSwipeInteraction` (iOS).
enum ListSwipe {
    enum Direction: Equatable {
        case indent, outdent

        var outdent: Bool { self == .outdent }
        /// The VoiceOver action's name and the undo step's.
        var actionName: String { self == .indent ? "Indent" : "Outdent" }
    }

    /// Finger travel (pt) before a pan can be a swipe (UIKit begins a pan after about 4 pt), and
    /// how much wider than tall it must be.
    static let threshold: CGFloat = 3
    static let dominance: CGFloat = 2.5
    /// No swipe starts this close (pt) to the window's or the editor's leading edge: the
    /// system back swipe and the iPad's restore-sidebar swipe start there.
    static let leadingEdge: CGFloat = 32
    /// Room (pt) around the caret and the selection's ends, where a drag moves them instead.
    static let caretReach: CGFloat = 22
    /// Travel that commits a swipe, or a shorter flick at least this fast (pt/s).
    static let commitDistance: CGFloat = 36
    static let flickDistance: CGFloat = 12
    static let flickVelocity: CGFloat = 600
    /// The line settling into its new indent (or back) after the finger lifts, in seconds.
    static let settleDuration: TimeInterval = 0.2

    /// A pan that has travelled past the threshold, clearly sideways (else it is a scroll).
    static func isSwipe(dx: CGFloat, dy: CGFloat) -> Bool {
        abs(dx) >= threshold && abs(dx) > dominance * abs(dy)
    }

    /// Where a finger lands near the caret or a selection end (`rect`, view coordinates).
    static func protectedZone(around rect: CGRect) -> CGRect {
        rect.insetBy(dx: -caretReach, dy: -caretReach)
    }

    /// A touch may start a swipe: away from the leading edges (`windowX`, `viewX`: its distance
    /// from the window's and the editor's leading edge) and outside every protected zone.
    static func mayStart(windowX: CGFloat, viewX: CGFloat, at point: CGPoint, avoiding zones: [CGRect]) -> Bool {
        windowX >= leadingEdge && viewX >= leadingEdge && !zones.contains { $0.contains(point) }
    }

    /// The swipe's result when the finger lifts: far enough, or a quick flick, in the direction
    /// it travelled; nil (settle back) when short and slow or flicked back the other way.
    static func outcome(dx: CGFloat, velocityX: CGFloat) -> Direction? {
        guard dx != 0 else { return nil }
        let sign: CGFloat = dx > 0 ? 1 : -1
        let along = velocityX * sign
        let commits = (abs(dx) >= commitDistance && along > -flickVelocity) || (abs(dx) >= flickDistance && along >= flickVelocity)
        return commits ? (dx > 0 ? .indent : .outdent) : nil
    }

    /// How far (pt) the line follows a finger `dx` along: about half the travel at first, then
    /// easing toward one nesting `step`; a third of that when the item can't go that way.
    static func follow(dx: CGFloat, step: CGFloat, movable: Bool) -> CGFloat {
        let limit = movable ? step : step / 3
        guard limit > 0 else { return 0 }
        return (dx < 0 ? -1 : 1) * limit * tanh(abs(dx) / (2 * limit))
    }

    /// The edit for a swipe on `line` (its range, line break excluded). When the line is in the
    /// selection's lines it is exactly Tab / Shift-Tab on the selection; otherwise only that line
    /// moves and the selection is carried onto the same text. Nil off a list, or when the item
    /// can't move that way (the first item can't nest, a top-level one can't un-nest).
    static func change(in text: NSString, line: NSRange, selection: NSRange, direction: Direction) -> MarkdownFormat.Change? {
        guard NSMaxRange(line) <= text.length, ListEditing.parse(text.substring(with: line)) != nil else { return nil }
        let selected = text.paragraphRange(for: selection)
        if NSLocationInRange(line.location, selected) || line.location == selected.location,
           let change = ListEditing.indent(in: text, selection: selection, outdent: direction.outdent) {
            return moves(change, in: text) ? change : nil
        }
        guard let change = ListEditing.indent(in: text, selection: NSRange(location: line.location, length: 0), outdent: direction.outdent),
              moves(change, in: text) else { return nil }
        let start = map(selection.location, through: change, in: text)
        let end = map(NSMaxRange(selection), through: change, in: text)
        return MarkdownFormat.Change(range: change.range, replacement: change.replacement,
                                     selection: NSRange(location: start, length: max(0, end - start)))
    }

    /// False for `ListEditing`'s “nothing to do” change.
    private static func moves(_ change: MarkdownFormat.Change, in text: NSString) -> Bool {
        text.substring(with: change.range) != change.replacement
    }

    /// `location` after `change`, which rewrites each line of its range in place (indent and
    /// number only): a position keeps its place in the text after the line's changed prefix.
    static func map(_ location: Int, through change: MarkdownFormat.Change, in text: NSString) -> Int {
        let range = change.range
        let new = change.replacement as NSString
        if location < range.location { return location }
        if location >= NSMaxRange(range) { return location + new.length - range.length }
        let old = text.substring(with: range) as NSString
        var oldLine = old.paragraphRange(for: NSRange(location: 0, length: 0))
        var newLine = new.paragraphRange(for: NSRange(location: 0, length: 0))
        let offset = location - range.location
        while NSMaxRange(oldLine) <= offset, NSMaxRange(oldLine) < old.length, NSMaxRange(newLine) < new.length {
            oldLine = old.paragraphRange(for: NSRange(location: NSMaxRange(oldLine), length: 0))
            newLine = new.paragraphRange(for: NSRange(location: NSMaxRange(newLine), length: 0))
        }
        let a = old.substring(with: oldLine) as NSString, b = new.substring(with: newLine) as NSString
        var suffix = 0
        while suffix < a.length, suffix < b.length, a.character(at: a.length - 1 - suffix) == b.character(at: b.length - 1 - suffix) { suffix += 1 }
        let column = offset - oldLine.location
        let newColumn = column >= a.length - suffix ? column + b.length - a.length : min(column, b.length - suffix)
        return range.location + newLine.location + newColumn
    }
}

extension NSLayoutManager {
    /// The paragraph (its range, line break excluded) whose laid-out lines hold `point`'s height
    /// (text-container coordinates): the margin beside a line belongs to it. Nil above or below
    /// the text, or in the empty last line.
    func paragraph(atContainerPoint point: CGPoint, in container: NSTextContainer) -> NSRange? {
        guard let storage = textStorage, storage.length > 0, numberOfGlyphs > 0 else { return nil }
        let glyph = glyphIndex(for: CGPoint(x: max(0, point.x), y: point.y), in: container)
        guard glyph < numberOfGlyphs else { return nil }
        let fragment = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        guard point.y >= fragment.minY, point.y < fragment.maxY else { return nil }
        return ListEditing.lineRange(at: characterIndexForGlyph(at: glyph), in: storage.uncopiedString)
    }
}

extension EditorController {
    /// The list item (line break excluded) at `point`, in text-container coordinates; nil off
    /// the text, on any other line, in a code block or a table.
    func listLine(atContainerPoint point: CGPoint) -> NSRange? {
        guard let manager = markdownLayout, let container = manager.textContainers.first,
              manager.tableCell(at: point) == nil,
              let line = manager.paragraph(atContainerPoint: point, in: container), line.length > 0,
              storage.attribute(.mdBlock, at: line.location, effectiveRange: nil) as? String != MarkdownHighlighter.Block.code,
              ListEditing.parse(storage.nsString.substring(with: line)) != nil else { return nil }
        return line
    }

    /// Whether a swipe on `line` would move anything.
    func canSwipeList(line: NSRange, direction: ListSwipe.Direction) -> Bool {
        textView?.isEditable == true && ListSwipe.change(in: storage.nsString, line: line, selection: selection, direction: direction) != nil
    }

    /// The swipe's edit: one undo step named Indent / Outdent; the selection stays on its text
    /// and the viewport does not move. False when nothing changed.
    @discardableResult
    func swipeList(line: NSRange, direction: ListSwipe.Direction) -> Bool {
        guard let tv = textView, tv.isEditable,
              let change = ListSwipe.change(in: storage.nsString, line: line, selection: selection, direction: direction) else { return false }
        #if os(macOS)
        let clip = tv.enclosingScrollView?.contentView
        let origin = clip?.bounds.origin
        replace(change.range, with: change.replacement, selecting: change.selection, undoName: direction.actionName)
        if let clip, let origin, clip.bounds.origin != origin { clip.scroll(to: origin) }
        #else
        let offset = tv.contentOffset
        replace(change.range, with: change.replacement, selecting: change.selection, undoName: direction.actionName)
        if tv.contentOffset != offset { tv.setContentOffset(offset, animated: false) }
        #endif
        return true
    }
}
