#if os(iOS)
import PencilKit
import UIKit

/// Mark Up on the live editor (2026-11-11; iPhone, iPad): one PencilKit canvas over the note's own
/// text view. The text stays exactly as the editor shows it (read-only, no caret or selection);
/// the canvas sits in the text view's scroll content, pinned to the viewport with its own content
/// offset kept equal to the text view's, so ink scrolls with the words and the writer can write
/// anywhere, margins and the room below the last line included. Pinned rather than as tall as the
/// note: a canvas the height of a long note would need one enormous drawing surface, while a
/// viewport-sized PKCanvasView draws only what is on screen however long the note is.
///
/// The ink's truth is `groups`, anchored to the note's paragraphs (`MarkupInkAnchoring`); the
/// canvas shows them placed on the layout as it is now, and places them again whenever the
/// column's width, insets or text size change (the iPhone Duo folding, rotation, Dynamic Type).
@MainActor
final class MarkupOverlayCanvas: NSObject, PKCanvasViewDelegate, PKToolPickerObserver {
    let canvas = MarkupOverlayCanvasView()
    /// The note's numbered paragraphs (the package's; the text is read-only while marking up).
    let paragraphs: [MarkupParagraph]
    private(set) var groups: [MarkupInkGroup]
    /// The selection to give back when the mode ends.
    let selection: NSRange
    var onChange: () -> Void = {}
    var onPencil: () -> Void = {}
    var onPickerCoversTop: (Bool) -> Void = { _ in }
    /// The first Pencil touch ended (`PencilInputPolicy`: an iPhone's finger scrolls from then on).
    var sawPencil = false {
        didSet { applyPolicy() }
    }

    private let picker = PKToolPicker()
    private weak var controller: EditorController?
    private(set) weak var textView: EditorTextView?
    /// What the ink was last placed for: the column, the insets and the laid-out height.
    private struct Placement: Equatable {
        var width: CGFloat
        var left: CGFloat
        var top: CGFloat
        var height: CGFloat
    }
    private var placement: Placement?
    /// What this canvas last put on the canvas: its echo is not a stroke.
    private var placed: PKDrawing?
    private var placing = false
    /// The text view's own gestures (taps that toggle a task or open a picture, table drags) and
    /// its context menus, off while marking up; its scrolling and zooming stay.
    private var paused: [UIGestureRecognizer] = []
    private var removedInteractions: [UIInteraction] = []

    init(controller: EditorController, paragraphs: [MarkupParagraph], groups: [MarkupInkGroup], selection: NSRange) {
        self.controller = controller
        self.paragraphs = paragraphs
        self.groups = groups
        self.selection = selection
        super.init()
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.showsVerticalScrollIndicator = false
        canvas.showsHorizontalScrollIndicator = false
        canvas.delegate = self
        canvas.accessibilityIdentifier = "markup-canvas"
        canvas.addGestureRecognizer(PencilTouchDetector { [weak self] in self?.pencilSeen() })
        applyPolicy()
        picker.addObserver(canvas)
        picker.addObserver(self)
    }

    /// The editor's layout (column space).
    var layout: MarkupInkLayout? {
        guard let manager = controller?.markdownLayout, let container = manager.textContainers.first else { return nil }
        return MarkupInkLayout(layout: manager, container: container)
    }

    /// The column's width and the margin beside it now.
    var columnWidth: CGFloat { layout?.width ?? 0 }
    var margin: CGFloat { textView?.textContainerInset.left ?? 0 }

    /// Every group placed on the layout now, in column space (Highlights, tests).
    var columnInk: PKDrawing {
        guard let layout else { return PKDrawing() }
        return MarkupInkAnchoring.place(groups, paragraphs: paragraphs, layout: layout)
    }

    /// Each paragraph's top now (`MarkupOverlay.tops`).
    func tops() -> [CGFloat] {
        guard let layout else { return [] }
        return MarkupInkAnchoring.tops(paragraphs, layout: layout)
    }

    // MARK: Attaching to the text view

    /// Over `textView` (the note's view; a new one when SwiftUI makes another, as the Duo folds).
    func attach(to textView: EditorTextView) {
        if self.textView === textView, canvas.superview === textView {
            showPicker()
            return
        }
        if let old = self.textView { release(old) }
        self.textView = textView
        for recognizer in textView.gestureRecognizers ?? [] where recognizer.isEnabled
            && recognizer !== textView.panGestureRecognizer && recognizer !== textView.pinchGestureRecognizer {
            recognizer.isEnabled = false
            paused.append(recognizer)
        }
        for interaction in textView.interactions where interaction is UIContextMenuInteraction {
            textView.removeInteraction(interaction)
            removedInteractions.append(interaction)
        }
        PalmGuardRecognizer.install(on: textView)
        // Reopened ink first shows once the note has its width (entering the mode collapses the
        // iPad's columns): it never jumps from the old column to the new one on screen.
        if !settled, !groups.isEmpty { canvas.alpha = 0 }
        textView.addSubview(canvas)
        placement = nil
        layoutChanged()
        if canvas.alpha > 0 { shown() }
        showPicker()
    }

    /// This canvas shows its ink: the note's markup drawn outside the mode (`markupInk`, the same
    /// ink) steps aside, never doubled. Until then it stays, so the ink never blinks out.
    private func shown() {
        controller?.markupInk?.isShown = false
    }

    /// Off the text view: its gestures and menus back, the tool picker away.
    func detach() {
        picker.setVisible(false, forFirstResponder: canvas)
        canvas.resignFirstResponder()
        picker.removeObserver(canvas)
        picker.removeObserver(self)
        if let textView { release(textView) }
        textView = nil
    }

    private func release(_ textView: EditorTextView) {
        canvas.removeFromSuperview()
        PalmGuardRecognizer.uninstall(from: textView)
        for recognizer in paused { recognizer.isEnabled = true }
        paused = []
        for interaction in removedInteractions { textView.addInteraction(interaction) }
        removedInteractions = []
    }

    /// The canvas takes the Pencil (and the tool picker) again after a sheet over it closed.
    func refocus() { showPicker() }

    /// The tool picker for the canvas, once it is in a window (SwiftUI may insert the text view
    /// inside its own update: on the next turn).
    private func showPicker() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.canvas.window != nil else { return }
            self.picker.setVisible(true, forFirstResponder: self.canvas)
            self.canvas.becomeFirstResponder()
        }
    }

    // MARK: Following the text view

    /// The text view scrolled: the canvas stays over the viewport and shows the same content.
    func scrolled() {
        guard let textView, canvas.superview === textView else { return }
        canvas.pin(toViewportOf: textView)
        if textView.subviews.last !== canvas { textView.bringSubviewToFront(canvas) }
        // The text view moved on screen (a banner above it came or went).
        let onScreen = textView.convert(textView.bounds.origin, to: nil)
        if onScreen != lastOnScreen {
            lastOnScreen = onScreen
            scheduleRedraw()
        }
    }
    private var lastOnScreen: CGPoint?

    /// The text view laid out: when its column, insets or laid-out height changed, the ink is
    /// placed again on its paragraphs.
    func layoutChanged() {
        scrolled()
        guard let textView, let layout, canvas.superview === textView else { return }
        let now = Placement(width: layout.width, left: textView.textContainerInset.left,
                            top: textView.textContainerInset.top, height: textView.contentSize.height)
        guard now != placement else { return }
        placement = now
        place()
        scheduleRedraw()
    }

    /// PencilKit keeps tiles drawn during a transition (a sheet closing over the note, a banner
    /// arriving above it) where the canvas was then: seen on the iPhone Duo, ink reopened from
    /// the inbox sat a line below its words. Once the transition settles, the same ink is drawn
    /// again where the canvas is.
    private func scheduleRedraw() {
        redrawWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.textView != nil, self.canvas.superview != nil else { return }
            // Never under a stroke being written: after it.
            if [.began, .changed].contains(self.canvas.drawingGestureRecognizer.state) { return self.scheduleRedraw() }
            let shown = self.canvas.drawing
            self.placing = true
            self.canvas.drawing = PKDrawing()
            self.canvas.drawing = shown
            self.placing = false
            self.settled = true
            self.canvas.alpha = 1
            self.shown()
        }
        redrawWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }
    private var redrawWork: DispatchWorkItem?
    /// The layout has held still once since the mode began.
    private var settled = false

    private func place() {
        guard let textView, let layout else { return }
        placing = true
        defer { placing = false }
        // Exact positions for every paragraph (non-contiguous layout estimates the unseen ones).
        layout.ensureLayout()
        let inset = textView.textContainerInset
        let ink = MarkupInkAnchoring.place(groups, paragraphs: paragraphs, layout: layout)
        canvas.drawing = ink.transformed(using: CGAffineTransform(translationX: inset.left, y: inset.top))
        placed = canvas.drawing
        // Undo steps recorded at the old layout would put strokes back in the old places.
        canvas.undoManager?.removeAllActions()
        updateAccessibility()
    }

    // MARK: Ink

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !placing else { return }
        if let placed, canvasView.drawing == placed { return }
        placed = nil   // the writer moved on: even an undo back to it is a change
        anchorCanvas()
    }

    /// The canvas's strokes (content space) anchored again to the paragraphs as laid out now.
    private func anchorCanvas() {
        guard let textView, let layout else { return }
        let inset = textView.textContainerInset
        let column = canvas.drawing.transformed(using: CGAffineTransform(translationX: -inset.left, y: -inset.top))
        groups = MarkupInkAnchoring.anchor(column, paragraphs: paragraphs, layout: layout)
        updateAccessibility()
        onChange()
    }

    /// Replaces the ink with `drawing` (column space): tests and the UI tests' launch argument,
    /// since the Simulator has no Pencil.
    func replaceInk(_ drawing: PKDrawing) {
        guard let layout else { return }
        layout.ensureLayout()
        groups = MarkupInkAnchoring.anchor(drawing, paragraphs: paragraphs, layout: layout)
        placement = nil
        layoutChanged()
        onChange()
    }

    private func updateAccessibility() {
        canvas.accessibilityValue = "\(groups.count) marks"
    }

    // MARK: Pencil and the tool picker

    private func pencilSeen() {
        guard !sawPencil else { return }
        sawPencil = true
        onPencil()
    }

    private func applyPolicy() {
        switch PencilInputPolicy.make(isPad: UIDevice.current.userInterfaceIdiom == .pad, sawPencil: sawPencil) {
        case .anyInput: canvas.drawingPolicy = .anyInput
        case .pencilOnly: canvas.drawingPolicy = .pencilOnly
        }
    }

    func toolPickerFramesObscuredDidChange(_ toolPicker: PKToolPicker) { reportPlacement() }
    func toolPickerVisibilityDidChange(_ toolPicker: PKToolPicker) { reportPlacement() }

    /// Whether the floating palette covers the top bar (`ToolPickerPlacement`). Reported on the
    /// next turn: the palette moves while the window resizes, inside SwiftUI's update.
    private func reportPlacement() {
        guard picker.isVisible else { return }
        let covers = ToolPickerPlacement.covers(picker, over: canvas)
        DispatchQueue.main.async { [weak self] in self?.onPickerCoversTop(covers) }
    }
}

extension PKCanvasView {
    /// Pinned over `textView`'s viewport inside its scroll content, showing the same content: the
    /// same content size, insets (an offset above the content, under a bar or a bounce, is kept
    /// instead of pulled back to the top, where the ink would sit lower) and offset. Mark Up's
    /// canvas and the handwriting canvas (`HandwritingLayer`).
    func pin(toViewportOf textView: UIScrollView) {
        if frame != textView.bounds { frame = textView.bounds }
        let size = CGSize(width: textView.bounds.width, height: max(textView.contentSize.height, textView.bounds.height))
        if contentSize != size { contentSize = size }
        let inset = textView.adjustedContentInset
        if contentInset != inset { contentInset = inset }
        if contentOffset != textView.contentOffset { contentOffset = textView.contentOffset }
    }
}

extension ToolPickerPlacement {
    /// Whether `picker`, floating over `view`'s window, covers the top bar (its bottom taken as
    /// the safe area's top plus a bar's height).
    @MainActor
    static func covers(_ picker: PKToolPicker, over view: UIView) -> Bool {
        guard let window = view.window, picker.isVisible else { return false }
        let obscured = picker.frameObscured(in: view)
        let inWindow = obscured.isNull ? obscured : view.convert(obscured, to: window)
        return coversTopBar(obscured: inWindow, window: window.bounds, barBottom: window.safeAreaInsets.top + 64)
    }
}

/// The overlay's canvas keeps its own undo history: the tool picker's Undo takes back strokes,
/// never the note's earlier typing.
final class MarkupOverlayCanvasView: PKCanvasView {
    private let ownUndo = UndoManager()
    override var undoManager: UndoManager? { ownUndo }
}

extension EditorController {
    /// Mark Up starts: the keyboard goes, the text becomes read-only with no caret or selection
    /// handles, and the canvas covers the note. Nothing is written or edited.
    @discardableResult
    func beginMarkup(paragraphs: [MarkupParagraph], groups: [MarkupInkGroup]) -> MarkupOverlayCanvas {
        if let markupOverlay { return markupOverlay }
        selectionBar.dismiss()
        textView?.resignFirstResponder()
        // Styled to the end now: ink is placed on the final layout (a long note is styled in chunks).
        while storage.highlightFrontier != nil { storage.highlightNextChunk() }
        // The note's handwriting stays shown; Mark Up's canvas takes the Pencil and the palm guard.
        handwriting?.suspend()
        let overlay = MarkupOverlayCanvas(controller: self, paragraphs: paragraphs, groups: groups, selection: selection)
        markupOverlay = overlay
        if let tv = textView as? EditorTextView {
            tv.isEditable = false
            tv.isSelectable = false
            overlay.attach(to: tv)
        }
        // Margin notes stop drawing (the Pencil owns the margins); the text column stays put.
        layoutMarginNotes()
        return overlay
    }

    /// Marking up: the canvas goes to the view showing the note now, on the next turn (a new view
    /// is made inside SwiftUI's update, where moving the Pencil's first responder and the tool
    /// picker would re-render the shell mid-update).
    func markupOverlayFollowsView() {
        guard markupOverlay != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let overlay = self.markupOverlay, let tv = self.textView as? EditorTextView, tv.window != nil else { return }
            overlay.attach(to: tv)
        }
    }

    /// Mark Up ends: the canvas goes and the editor is as it was (editable, same place on screen).
    func endMarkup() {
        guard let overlay = markupOverlay else { return }
        let offset = textView?.contentOffset
        overlay.detach()
        markupOverlay = nil
        handwriting?.resume()
        // The note's markup as Done left it (the app has handed it over): shown in the same turn.
        markupInk?.isShown = true
        scheduleMarginLayout()
        guard let tv = textView else { return }
        tv.isSelectable = true
        tv.isEditable = isEditable
        if tv.selectedRange != overlay.selection, NSMaxRange(overlay.selection) <= storage.length {
            tv.selectedRange = overlay.selection
        }
        if let offset, tv.contentOffset != offset { tv.contentOffset = offset }
    }
}
#endif
