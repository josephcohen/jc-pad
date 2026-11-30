import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Typewriter Scrolling and Focus On for the one editor view (math in Typewriter.swift).
///
/// Both run once the layout for an edit or caret move has settled (next main-loop
/// turn), so they see final line fragments. Focus On changes colors only: on the
/// Mac through `NSLayoutManager` temporary attributes, on iOS through
/// `MarkdownLayoutManager`'s drawing. Neither touches the text storage, undo or
/// the document's edited state, and no glyph ever moves.
extension EditorController {
    var markdownLayout: MarkdownLayoutManager? { storage.layoutManagers.first as? MarkdownLayoutManager }

    /// Typewriter owns scrolling: the lock is on and the writer hasn't scrolled away.
    var typewriterOwnsScrolling: Bool { typewriter.scrolling && !typewriterReleased && !isLoading }

    /// Settings changed (or a new text view): new insets, restyle, re-center.
    func applyTypewriter() {
        typewriterReleased = false
        focusStyled = false
        updateTypewriterInsets()
        scheduleSettle(recenter: true)
    }

    /// Wheel / trackpad scrolling by the writer: stop holding the caret line until the next keystroke.
    func releaseTypewriter() {
        if typewriter.scrolling { typewriterReleased = true }
    }

    /// A key went down in the text: the lock is back.
    func typewriterKeystroke() {
        typewriterReleased = false
    }

    /// After every selection change, typing included. `keyboard` is false for clicks,
    /// drags and taps: those never scroll, so clicked text stays under the pointer.
    func typewriterSelectionChanged(keyboard: Bool) {
        guard typewriter.scrolling || typewriter.focus != .off else { return }
        scheduleSettle(recenter: keyboard && !isLoading)
    }

    /// The viewport changed size: new insets, and Line focus may wrap differently.
    func typewriterViewportChanged() {
        guard typewriter.scrolling || typewriter.focus != .off else { return }
        updateTypewriterInsets()
        scheduleSettle(recenter: false)
    }

    func scheduleSettle(recenter: Bool) {
        settleRecenter = settleRecenter || recenter
        guard !settlePending else { return }
        settlePending = true
        DispatchQueue.main.async { [weak self] in self?.settleTypewriter() }
    }

    /// Restyle focus and re-center now (the scheduled pass; tests call it directly).
    func settleTypewriter() {
        settlePending = false
        let recenter = settleRecenter
        settleRecenter = false
        refreshFocus()
        if recenter && typewriterOwnsScrolling { recenterCaret(animated: true) }
    }

    /// The end of the selection that moves (the caret itself when nothing is selected).
    private var caretIndex: Int {
        let sel = selection
        return sel.length == 0 ? sel.location : NSMaxRange(sel)
    }

    /// The caret's visual line: its characters and its rect in text-container coordinates.
    func caretLine(at caret: Int) -> (chars: NSRange, rect: CGRect)? {
        guard let lm = markdownLayout, let container = lm.textContainers.first else { return nil }
        let ns = storage.nsString
        let len = ns.length
        if len == 0 || (caret >= len && Self.isNewline(ns.character(at: len - 1))) {
            // After a final newline (or in an empty note) the caret sits on the extra line fragment.
            if len == 0 { lm.ensureLayout(for: container) } else { lm.ensureLayout(forCharacterRange: NSRange(location: len - 1, length: 1)) }
            return (NSRange(location: len, length: 0), lm.extraLineFragmentRect)
        }
        let glyph = lm.glyphIndexForCharacter(at: min(caret, len - 1))
        var effective = NSRange(location: 0, length: 0)
        let rect = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &effective)
        return (lm.characterRange(forGlyphRange: effective, actualGlyphRange: nil), rect)
    }

    private static func isNewline(_ c: unichar) -> Bool { c == 10 || c == 13 || c == 0x2028 || c == 0x2029 }

    // MARK: Focus On

    /// Recompute the focused unit and recolor what changed.
    func refreshFocus() {
        guard let lm = markdownLayout else { return }
        let edits = storage.takeEdits()
        let old = lm.focusRange
        guard typewriter.focus != .off, textView != nil else {
            if old != nil {
                lm.focusRange = nil
                #if os(macOS)
                lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: storage.length))
                #endif
                redrawText()
            }
            focusStyled = false
            return
        }
        let sel = selection
        let line = typewriter.focus == .line ? caretLine(at: caretIndex)?.chars : nil
        let hidden = hiddenRuns(near: sel).map(\.range)
        let focus = Typewriter.focusRange(typewriter.focus, in: storage.nsString, selection: sel,
                                          lineFragment: line, hidden: hidden) ?? NSRange(location: 0, length: 0)
        lm.focusRange = focus
        #if os(macOS)
        if !focusStyled || edits.count > 1 {
            restyle(NSRange(location: 0, length: storage.length), focus: focus, lm)
            focusStyled = true
        } else {
            if let edited = edits.range { restyle(paragraphs(around: NSUnionRange(edited, focus)), focus: focus, lm) }
            if old != focus {
                if let old { restyle(old, focus: focus, lm) }
                restyle(focus, focus: focus, lm)
            }
        }
        #endif
        if old != focus || edits.count > 0 { redrawText() }
    }

    #if os(macOS)
    /// Re-apply the dim rule inside `window`: dim color outside `focus`, never on hidden markup.
    private func restyle(_ window: NSRange, focus: NSRange, _ lm: NSLayoutManager) {
        let w = clamped(window)
        guard w.length > 0 else { return }
        lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: w)
        let dim = theme.focusDimFg.platform
        for piece in Typewriter.dimmedRanges(whole: w, focus: focus) {
            storage.enumerateAttribute(.mdHidden, in: piece, options: .longestEffectiveRangeNotRequired) { value, r, _ in
                if value == nil { lm.addTemporaryAttribute(.foregroundColor, value: dim, forCharacterRange: r) }
            }
        }
    }
    #endif

    /// `r` plus the paragraph on each side (a new sentence or line can leave its old unit there).
    private func paragraphs(around r: NSRange) -> NSRange {
        let ns = storage.nsString
        let lo = max(0, min(r.location, ns.length) - 1)
        let hi = min(ns.length, NSMaxRange(r) + 1)
        return ns.paragraphRange(for: NSRange(location: lo, length: max(0, hi - lo)))
    }

    private func clamped(_ r: NSRange) -> NSRange {
        let len = storage.length
        let lo = min(r.location, len)
        return NSRange(location: lo, length: min(NSMaxRange(r), len) - lo)
    }

    /// Bullets, task boxes and block chrome follow the focus too: redraw what's on screen.
    private func redrawText() {
        #if os(macOS)
        if let tv = textView { tv.setNeedsDisplay(tv.visibleRect) }
        #else
        markdownLayout?.invalidateDisplay(forCharacterRange: NSRange(location: 0, length: storage.length))
        #endif
    }

    // MARK: Typewriter Scrolling

    #if os(macOS)
    func updateTypewriterInsets() {
        guard let tv = textView as? EditorTextView else { return }
        guard typewriter.scrolling, let clip = tv.enclosingScrollView?.contentView else {
            tv.setTypewriterInsets(nil)
            return
        }
        tv.setTypewriterInsets(Typewriter.insets(viewportHeight: clip.bounds.height,
                                                 fraction: typewriter.position.fraction(theme),
                                                 lineHeight: theme.editorSize * theme.editorLineHeight,
                                                 minimum: theme.editorPadTop))
    }

    /// Scroll so the caret line sits at the Typewriter position.
    func recenterCaret(animated: Bool) {
        guard let tv = textView, let scroll = tv.enclosingScrollView, let line = caretLine(at: caretIndex) else { return }
        let clip = scroll.contentView
        let origin = tv.textContainerOrigin
        let y = Typewriter.targetOffset(caretLine: line.rect.offsetBy(dx: origin.x, dy: origin.y),
                                        viewportHeight: clip.bounds.height,
                                        fraction: typewriter.position.fraction(theme),
                                        contentHeight: tv.frame.height)
        guard abs(y - clip.bounds.origin.y) >= 0.5 else { return }
        let target = NSPoint(x: clip.bounds.origin.x, y: y)
        let duration = Motion.scrollDuration(typewriterScrollDuration, animated: animated, reduced: reduceMotion())
        if duration > 0 {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = duration
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                clip.animator().setBoundsOrigin(target)
            }
        } else {
            clip.setBoundsOrigin(target)
        }
        scroll.reflectScrolledClipView(clip)
    }

    /// A click lands: finish any re-centering instantly, so nothing moves under the pointer.
    func stopTypewriterScroll() {
        guard typewriter.scrolling, let clip = textView?.enclosingScrollView?.contentView else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            clip.animator().setBoundsOrigin(clip.bounds.origin)
        }
    }
    #else
    func updateTypewriterInsets() {
        textView?.setNeedsLayout()
    }

    func recenterCaret(animated: Bool) {
        guard let tv = textView, let line = caretLine(at: caretIndex) else { return }
        let adjusted = tv.adjustedContentInset
        let visible = tv.bounds.height - adjusted.top - adjusted.bottom
        guard visible > 0 else { return }
        let top = Typewriter.targetOffset(caretLine: line.rect.offsetBy(dx: 0, dy: tv.textContainerInset.top),
                                          viewportHeight: visible,
                                          fraction: typewriter.position.fraction(theme),
                                          contentHeight: tv.contentSize.height)
        let y = top - adjusted.top
        guard abs(y - tv.contentOffset.y) >= 0.5 else { return }
        let duration = Motion.scrollDuration(typewriterScrollDuration, animated: animated, reduced: reduceMotion())
        if duration > 0 {
            UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                tv.contentOffset.y = y
            }
        } else {
            tv.contentOffset.y = y
        }
    }
    #endif
}
