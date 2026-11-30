#if os(macOS)
import AppKit

/// Ask About / Enhance Selection: a small popover anchored to the selection's first line. Nothing
/// is drawn until it is invoked; Ask's closes on any click outside (transient), Enhance's on a
/// click in the window (semitransient).
extension EditorController {
    /// The selection's first line, in the text view's coordinates (nil without a selection).
    func selectionAnchorRect() -> NSRect? {
        guard tableEditing == nil, let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return nil }
        let range = tv.selectedRange()
        guard range.length > 0, NSMaxRange(range) <= (tv.string as NSString).length else { return nil }
        let glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        var line = NSRange()
        _ = lm.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: &line)
        let first = NSIntersectionRange(glyphs, line)
        var rect = lm.boundingRect(forGlyphRange: first.length > 0 ? first : glyphs, in: tc)
        rect.origin.x += tv.textContainerOrigin.x
        rect.origin.y += tv.textContainerOrigin.y
        let visible = rect.intersection(tv.visibleRect)
        return visible.isNull || visible.isEmpty ? nil : visible
    }

    /// Shows `content` in a popover above the selection (closing any other); false when there is
    /// none in view. `.transient` closes on any click outside; `.semitransient` (Enhance) only on a
    /// click in this window, so a rewrite in progress survives a switch to another app.
    /// `selectionPopoverClosed` runs once it closes, by whatever means.
    @discardableResult
    func showSelectionPopover(_ content: NSViewController, behavior: NSPopover.Behavior = .transient) -> Bool {
        guard let tv = textView, let rect = selectionAnchorRect() else { return false }
        selectionBar.dismiss()
        closeSelectionPopover()
        let popover = NSPopover()
        popover.behavior = behavior
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.contentViewController = content
        popover.delegate = self
        selectionPopover = popover
        popover.show(relativeTo: rect, of: tv, preferredEdge: .minY)
        return true
    }

    /// Closes the selection popover, if one is showing.
    func closeSelectionPopover() {
        guard let popover = selectionPopover else { return }
        popover.close()
        // `close()` without a window (or before it is shown) may not notify.
        if selectionPopover === popover { popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: popover)) }
    }
}

extension EditorController: NSPopoverDelegate {
    func popoverDidClose(_ notification: Notification) {
        guard let popover = notification.object as? NSPopover, popover === selectionPopover else { return }
        selectionPopover = nil
        selectionPopoverClosed?()
    }
}
#else
import UIKit

extension EditorController {
    /// The same first-line anchor used by the Mac's selection surfaces, in UITextView's
    /// content coordinates. UIKit supplies selection geometry (TextKit 1).
    func selectionAnchorRect() -> CGRect? {
        guard tableEditing == nil, let tv = textView, let selected = tv.selectedTextRange,
              !selected.isEmpty,
              let first = tv.selectionRects(for: selected).first(where: { !$0.rect.isEmpty }) else { return nil }
        let visible = first.rect.intersection(tv.bounds.inset(by: tv.adjustedContentInset))
        return visible.isNull || visible.isEmpty ? nil : visible
    }
}
#endif
