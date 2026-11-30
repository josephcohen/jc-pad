import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Tap or click a task's box to check it (2026-10-31): `- [ ] milk` ↔ `- [x] milk`, one
/// character inside the hidden prefix, so nothing reflows and only the drawn box changes. Pure:
/// which box a line has and the edit. The hit target is `MarkdownLayoutManager.taskBox`, the
/// iOS tap `TaskCheckInteraction`, the Mac click `EditorTextView.mouseDown`.
enum TaskCheck {
    struct Box: Equatable {
        /// The one character between the brackets: " ", "x" or "X".
        var range: NSRange
        var checked: Bool

        /// What goes between the brackets instead (an uppercase X unchecks too).
        var replacement: String { checked ? " " : "x" }
        /// The undo step's name and the VoiceOver action's.
        var actionName: String { checked ? "Uncheck Item" : "Check Item" }
    }

    /// The box of the task item (bullet or numbered, any depth) on the line holding `location`;
    /// nil on any other line. Whether the line is in a code block is the editor's to check.
    static func box(onLineAt location: Int, in text: NSString) -> Box? {
        guard location >= 0, location <= text.length else { return nil }
        let line = ListEditing.lineRange(at: location, in: text)
        guard let item = ListEditing.parse(text.substring(with: line)), let mark = item.task else { return nil }
        // The prefix ends with the box and its spacing: its last "[" opens the box.
        let prefix = text.substring(with: NSRange(location: line.location, length: item.prefixLength)) as NSString
        let open = prefix.range(of: "[", options: .backwards)
        guard open.location != NSNotFound else { return nil }
        return Box(range: NSRange(location: line.location + open.location + 1, length: 1), checked: mark != " ")
    }
}

extension EditorController {
    /// The target a press must land in: the box plus a few points for a pointer, 44 pt for a finger.
    private var taskTarget: CGSize {
        #if os(iOS)
        CGSize(width: theme.taskBoxTouchTarget, height: theme.taskBoxTouchTarget)
        #else
        .zero
        #endif
    }

    /// The task whose box is under `point` (text-container coordinates), when this editor can check it.
    func taskBox(atContainerPoint point: CGPoint) -> TaskCheck.Box? {
        guard textView?.isEditable == true, tableEditing == nil,
              let box = markdownLayout?.taskBox(atContainerPoint: point, minimumTarget: taskTarget), isCheckable(box) else { return nil }
        return box
    }

    /// The task on the caret's line (VoiceOver's Check / Uncheck Item).
    func taskOnCaretLine() -> TaskCheck.Box? {
        guard textView?.isEditable == true, let box = TaskCheck.box(onLineAt: selection.location, in: storage.nsString),
              isCheckable(box) else { return nil }
        return box
    }

    @discardableResult
    func toggleTask(atContainerPoint point: CGPoint) -> Bool {
        guard let box = taskBox(atContainerPoint: point) else { return false }
        return toggleTask(box)
    }

    /// Checks or unchecks `box` as one undo step (“Check Item” / “Uncheck Item”); the selection
    /// and the viewport stay where they are. False when it is no longer a task there, or in code.
    @discardableResult
    func toggleTask(_ box: TaskCheck.Box) -> Bool {
        guard let tv = textView, tv.isEditable, NSMaxRange(box.range) <= storage.length,
              TaskCheck.box(onLineAt: box.range.location, in: storage.nsString) == box, isCheckable(box) else { return false }
        let kept = selection
        #if os(macOS)
        let clip = tv.enclosingScrollView?.contentView
        let origin = clip?.bounds.origin
        replace(box.range, with: box.replacement, selecting: kept, undoName: box.actionName)
        if let clip, let origin, clip.bounds.origin != origin { clip.scroll(to: origin) }
        #else
        let offset = tv.contentOffset
        replace(box.range, with: box.replacement, selecting: kept, undoName: box.actionName)
        if tv.contentOffset != offset { tv.setContentOffset(offset, animated: false) }
        #endif
        return true
    }

    /// List syntax inside a fenced code block is code.
    private func isCheckable(_ box: TaskCheck.Box) -> Bool {
        box.range.location < storage.length
            && storage.attribute(.mdBlock, at: box.range.location, effectiveRange: nil) as? String != MarkdownHighlighter.Block.code
    }
}

#if os(macOS)
extension EditorTextView {
    /// Whether the pointer at `point` (text-container coordinates) is on a task's box.
    func isPointingAtTaskBox(_ point: CGPoint) -> Bool {
        controller?.taskBox(atContainerPoint: point) != nil
    }

    /// The arrow, not the I-beam, over a task's box (a click there ticks it, it never selects).
    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let p = convert(event.locationInWindow, from: nil)
        if isPointingAtTaskBox(CGPoint(x: p.x - textContainerOrigin.x, y: p.y - textContainerOrigin.y)) { NSCursor.arrow.set() }
    }

    /// VoiceOver: Check Item / Uncheck Item while the caret is on a task.
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        let own = super.accessibilityCustomActions() ?? []
        guard let box = controller?.taskOnCaretLine() else { return own.isEmpty ? nil : own }
        return own + [NSAccessibilityCustomAction(name: box.actionName) { [weak self] in
            self?.controller?.toggleTask(box) ?? false
        }]
    }
}
#endif
