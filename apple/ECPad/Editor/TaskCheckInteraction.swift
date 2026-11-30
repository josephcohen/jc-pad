#if os(iOS)
import UIKit

/// Tap a task's box to check it on iPhone and iPad (`TaskCheck`). A tap that begins only on a
/// box (`EditorController.taskBox`: 44 pt, inside the list gutter), and the text view's own taps
/// wait for it there, so the tick never also places the caret or raises the keyboard, and the
/// keyboard stays up when it was up. A pan (swipe to indent, scrolling, selection handles) or a
/// long press (the loupe, a text drag) is never a tap; tables and pictures are not list lines.
@MainActor
final class TaskCheckInteraction: NSObject, UIGestureRecognizerDelegate {
    private weak var controller: EditorController?
    private let tap = UITapGestureRecognizer()
    /// A tick is felt as well as seen (2026-11-14).
    private let tick = UISelectionFeedbackGenerator()

    init(controller: EditorController, textView: UITextView) {
        self.controller = controller
        super.init()
        tap.addTarget(self, action: #selector(tapped(_:)))
        tap.delegate = self
        textView.addGestureRecognizer(tap)
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // A table cell's editor sits over the text: its touches are its own.
        guard let editor = controller?.tableEditing?.editor, let touched = touch.view else { return true }
        return !touched.isDescendant(of: editor)
    }

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let controller, let tv = gesture.view as? UITextView else { return false }
        // A long press already owns the touch (the loupe, a text drag).
        let pressing = (tv.gestureRecognizers ?? []).contains {
            $0 is UILongPressGestureRecognizer && ($0.state == .began || $0.state == .changed)
        }
        return !pressing && controller.taskBox(atContainerPoint: controller.containerPoint(gesture, in: tv)) != nil
    }

    /// The text view's taps (caret, word, editing) wait for this one to fail. The editor's other
    /// tap guards (excerpts, pictures, tables) already wait for every tap; never both ways.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other is UITapGestureRecognizer
            && !(other.delegate is ExcerptsTapGuard || other.delegate is ImageTapGuard || other.delegate is TableTapGuard)
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended, let controller, let tv = gesture.view as? UITextView else { return }
        if controller.toggleTask(atContainerPoint: controller.containerPoint(gesture, in: tv)) {
            tick.selectionChanged(at: gesture.location(in: tv))
        }
    }
}

extension EditorController {
    /// VoiceOver's Check Item / Uncheck Item while the caret is on a task (not in code).
    func taskAccessibilityActions() -> [UIAccessibilityCustomAction] {
        guard let box = taskOnCaretLine() else { return [] }
        return [UIAccessibilityCustomAction(name: box.actionName) { [weak self] _ in self?.toggleTask(box) ?? false }]
    }
}
#endif
