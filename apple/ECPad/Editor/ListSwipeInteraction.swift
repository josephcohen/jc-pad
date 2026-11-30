#if os(iOS)
import UIKit

/// Swipe to indent on iPhone and iPad (`ListSwipe` decides). A one-finger pan on the editor
/// that takes a touch only when it lands on a list line, away from the leading edge (the back
/// swipe) and the caret / selection ends (dragging those moves them), and begins only when
/// clearly sideways. Only for those touches the scroll view and the screens' pans wait for it,
/// so scrolling, selection and the back swipe behave as before everywhere else.
/// While it moves, the line (a snapshot over a cover of the note's background) follows the
/// finger a little; on release the edit lands as one undo step with one light haptic and the
/// snapshot settles into the new indent. Reduce Motion: no slide, just the change.
@MainActor
final class ListSwipeInteraction: NSObject, UIGestureRecognizerDelegate {
    private weak var controller: EditorController?
    private weak var textView: UITextView?
    private let pan = UIPanGestureRecognizer()
    /// The list line under the touch, from touch-down to the end of the swipe.
    private var line: NSRange?
    /// Whether the line can go each way (the follow resists where it can't).
    private var movable: (indent: Bool, outdent: Bool) = (false, false)
    private var lifted: (line: UIView, cover: UIView)?
    private var haptic: UIImpactFeedbackGenerator?

    init(controller: EditorController, textView: UITextView) {
        self.controller = controller
        self.textView = textView
        super.init()
        pan.addTarget(self, action: #selector(panned(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        textView.addGestureRecognizer(pan)
    }

    /// One nesting level on screen (`MarkdownHighlighter`'s list gutter).
    private var step: CGFloat {
        guard let theme = controller?.theme else { return 0 }
        return theme.editorSize * theme.listIndent
    }

    // MARK: UIGestureRecognizerDelegate

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard pan.state == .possible, pan.numberOfTouches == 0 else { return false }
        line = nil
        guard let controller, let tv = textView, tv.isEditable, controller.tableEditing == nil,
              let window = tv.window else { return false }
        let point = touch.location(in: tv)
        guard ListSwipe.mayStart(windowX: touch.location(in: window).x, viewX: point.x - tv.bounds.minX,
                                 at: point, avoiding: protectedZones(tv)) else { return false }
        line = controller.listLine(atContainerPoint: controller.containerPoint(of: point, in: tv))
        return line != nil
    }

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard line != nil, let tv = textView else { return false }
        let t = pan.translation(in: tv)
        guard ListSwipe.isSwipe(dx: t.x, dy: t.y) else { return false }
        // A long press already owns the touch (the loupe, a text drag).
        return !(tv.gestureRecognizers ?? []).contains {
            $0 is UILongPressGestureRecognizer && ($0.state == .began || $0.state == .changed)
        }
    }

    /// On a list line (the only touches it takes), the text view's scroll and the pans of the
    /// screens around the editor (the content back swipe, drawers) wait for the swipe to fail.
    /// The edge back swipe never waits: no swipe starts at the edge.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        guard let tv = textView, let view = other.view else { return false }
        if other === tv.panGestureRecognizer { return true }
        return other is UIPanGestureRecognizer && !(other is UIScreenEdgePanGestureRecognizer)
            && view !== tv && tv.isDescendant(of: view)
    }

    private func protectedZones(_ tv: UITextView) -> [CGRect] {
        guard tv.isFirstResponder, let range = tv.selectedTextRange else { return [] }
        let ends = range.isEmpty ? [range.start] : [range.start, range.end]
        return ends.map { ListSwipe.protectedZone(around: tv.caretRect(for: $0)) }
    }

    // MARK: The swipe

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        guard let controller, let tv = textView, let line else { settle(nil); return }
        let dx = gesture.translation(in: tv).x
        switch gesture.state {
        case .began:
            controller.selectionBar.dismiss()
            movable = (controller.canSwipeList(line: line, direction: .indent), controller.canSwipeList(line: line, direction: .outdent))
            let feedback = UIImpactFeedbackGenerator(style: .light, view: tv)
            feedback.prepare()
            haptic = feedback
            if !controller.reduceMotion() { lift(line, in: tv, controller: controller) }
            follow(dx)
        case .changed:
            follow(dx)
        case .ended:
            let outcome = ListSwipe.outcome(dx: dx, velocityX: gesture.velocity(in: tv).x)
            settle(outcome.flatMap { controller.swipeList(line: line, direction: $0) ? $0 : nil })
        default:
            settle(nil)
        }
    }

    /// The moving lines: the selection's when the swiped line is in it (they all move), else the line.
    private func movingRange(_ line: NSRange, in controller: EditorController) -> NSRange {
        let selection = controller.selection
        let selected = controller.storage.nsString.paragraphRange(for: selection)
        return NSLocationInRange(line.location, selected) && selection.length > 0 ? selected : line
    }

    /// Covers the moving lines with the note's background and puts their picture on top.
    private func lift(_ line: NSRange, in tv: UITextView, controller: EditorController) {
        guard let manager = controller.markdownLayout else { return }
        let glyphs = manager.glyphRange(forCharacterRange: movingRange(line, in: controller), actualCharacterRange: nil)
        var rect = CGRect.null
        manager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, _, _ in rect = rect.union(fragment) }
        guard !rect.isNull else { return }
        let frame = CGRect(x: tv.bounds.minX, y: rect.minY + tv.textContainerInset.top,
                           width: tv.bounds.width, height: rect.height).integral
        guard let picture = tv.resizableSnapshotView(from: frame, afterScreenUpdates: false, withCapInsets: .zero) else { return }
        let cover = UIView(frame: frame)
        cover.backgroundColor = tv.backgroundColor
        for view in [cover, picture] {
            view.frame = frame
            view.isUserInteractionEnabled = false
            tv.addSubview(view)
        }
        lifted = (picture, cover)
    }

    private func follow(_ dx: CGFloat) {
        guard let lifted else { return }
        let offset = ListSwipe.follow(dx: dx, step: step, movable: dx > 0 ? movable.indent : movable.outdent)
        lifted.line.transform = CGAffineTransform(translationX: offset, y: 0)
    }

    /// Committed: the haptic, and the picture slides one level and fades into the edited text.
    /// Not: it slides back.
    private func settle(_ committed: ListSwipe.Direction?) {
        if committed != nil { haptic?.impactOccurred() }
        haptic = nil
        line = nil
        guard let lifted else { return }
        self.lifted = nil
        let target: CGFloat = committed == .indent ? step : committed == .outdent ? -step : 0
        UIView.animate(withDuration: ListSwipe.settleDuration, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            lifted.line.transform = CGAffineTransform(translationX: target, y: 0)
            if committed != nil {
                lifted.line.alpha = 0
                lifted.cover.alpha = 0
            }
        } completion: { _ in
            lifted.line.removeFromSuperview()
            lifted.cover.removeFromSuperview()
        }
    }
}

extension EditorController {
    /// A point in the text view in text-container coordinates.
    func containerPoint(of point: CGPoint, in tv: UITextView) -> CGPoint {
        CGPoint(x: point.x - tv.textContainerInset.left, y: point.y - tv.textContainerInset.top)
    }

    /// VoiceOver's Indent / Outdent actions while the caret is in a list item (not in code).
    func listAccessibilityActions() -> [UIAccessibilityCustomAction] {
        guard let tv = textView, tv.isEditable, storage.length > 0 else { return [] }
        let at = min(selection.location, storage.length - 1)
        guard storage.attribute(.mdBlock, at: at, effectiveRange: nil) as? String != MarkdownHighlighter.Block.code else { return [] }
        return EditorAccessibility.listActions(in: storage.nsString, selection: selection).map { direction in
            UIAccessibilityCustomAction(name: direction.actionName) { [weak self] _ in
                self?.indentList(outdent: direction.outdent) ?? false
            }
        }
    }
}

extension EditorTextView {
    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get {
            (super.accessibilityCustomActions ?? []) + (controller?.listAccessibilityActions() ?? [])
                + (controller?.taskAccessibilityActions() ?? [])
        }
        set { super.accessibilityCustomActions = newValue }
    }
}
#endif
