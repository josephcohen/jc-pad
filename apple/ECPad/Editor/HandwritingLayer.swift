import PencilKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// The open note's Apple Pencil handwriting in the editor (2026-11-13, `HandwritingInk`). An
/// overlay: the text never moves for it, and nothing about it changes the text, its attributes
/// or its layout. Its groups follow their anchors through every edit (`textReplaced`, inside the
/// storage's edit, only moves numbers; the places are worked out after, `placeNow`), a reload
/// from elsewhere, and any change of width, insets or text size.
///
/// iPhone/iPad: one Pencil-only PencilKit canvas over the note's own text view, pinned to its
/// viewport with its content offset kept equal (Mark Up's arrangement), so ink scrolls with the
/// words and goes anywhere, margins and below the last line included. Fingers pass through to
/// the text (scrolling, the caret, selection, typing) except while the Pencil is writing; system
/// Scribble is off on the editor (the Pencil writes ink here, never text). The tool picker comes
/// up when a Pencil stroke ends and goes with Done or a finger in the text.
///
/// Mac: drawn read-only by the text view over its text (`draw(in:origin:view:)`).
///
/// A note's markup outside Mark Up (2026-11-17) is a second, read-only layer of the same kind
/// (`EditorController.markupInk`): its ink drawn where Mark Up draws it, following the text.
@MainActor
final class HandwritingLayer: NSObject {
    private(set) var ink: HandwritingInk
    private weak var controller: EditorController?
    /// The writer changed the ink (a stroke, an erase, the picker's Undo).
    var onChange: () -> Void = {}
    /// The Pencil writes here (iPhone/iPad, a note whose handwriting was read, not in the Trash).
    var editable: Bool {
        didSet { if editable != oldValue { applyInteraction() } }
    }
    private var placementPending = false
    /// Groups too far below the screen to place now (`HandwritingInk.place(on:through:)`).
    private var deferred = false
    /// The paragraphs as last worked out, by the storage's edit count (new strokes anchor to them).
    private var paragraphCache: (edits: Int, paragraphs: [MarkupParagraph])?

    init(controller: EditorController, ink: HandwritingInk, editable: Bool, identifier: String = "handwriting-canvas") {
        self.controller = controller
        self.ink = ink
        self.editable = editable
        super.init()
        #if os(iOS)
        canvas.accessibilityIdentifier = identifier
        configureCanvas()
        #endif
    }

    /// Shown (a note's markup is hidden while Mark Up's own canvas shows the same ink). Hidden by
    /// alpha, so the canvas keeps its drawing rendered and shows it again in the same frame.
    var isShown = true {
        didSet {
            guard isShown != oldValue else { return }
            #if os(iOS)
            canvas.alpha = isShown ? 1 : 0
            #endif
            if isShown { placeNow(force: true) }
        }
    }

    var hasInk: Bool { !ink.isEmpty }
    var sources: [HandwritingInk.Source] { ink.sources }

    /// The editor's layout (column space).
    var layout: MarkupInkLayout? {
        guard let manager = controller?.markdownLayout, let container = manager.textContainers.first else { return nil }
        return MarkupInkLayout(layout: manager, container: container)
    }

    var columnWidth: CGFloat { layout?.width ?? 0 }

    /// The groups placed on the layout now, in column space (tests, the Mac's drawing).
    var columnInk: PKDrawing { ink.placed }

    private var paragraphs: [MarkupParagraph] {
        guard let storage = controller?.storage else { return [] }
        if let cache = paragraphCache, cache.edits == storage.characterEditCount { return cache.paragraphs }
        let value = HandwritingInk.paragraphs(storage.string)
        paragraphCache = (storage.characterEditCount, value)
        return value
    }

    // MARK: Following the text

    /// Characters at `range` became `length` new ones; the text is `total` long now. Inside the
    /// storage's edit: anchors move, the places are worked out after.
    func textReplaced(_ range: NSRange, length: Int, total: Int) {
        guard !ink.isEmpty else { return }
        ink.shift(replacing: range, with: length, total: total)
        schedulePlacement()
    }

    /// The groups replaced (a reload from elsewhere read back on the new text).
    func replace(_ ink: HandwritingInk) {
        self.ink = ink
        placeNow(force: true)
    }

    /// One placement on the next turn, however many changes asked for it.
    func schedulePlacement() {
        guard !placementPending, !ink.isEmpty else { return }
        placementPending = true
        DispatchQueue.main.async { [weak self] in self?.placeNow() }
    }

    /// The writer's edit has ended: the ink goes with its words in the same turn.
    func textEdited() {
        if placementPending { placeNow() }
    }

    /// Every group to where its anchor is now; the shown ink is redrawn when one moved.
    func placeNow(force: Bool = false) {
        placementPending = false
        guard let layout else { return }
        // Placed on a copy: laying the text out calls back (`layoutCompleted`) while it runs, and
        // a callback reading `ink` during an in-place mutation is an exclusivity violation (a crash).
        var placed = ink
        let result = placed.place(on: layout, through: force ? nil : visibleLimit)
        ink = placed
        deferred = result.deferred
        if result.moved || force { show(movedByText: result.moved && !force) }
    }

    /// Replaces the ink with `drawing` (column space): tests, since no test can use a Pencil.
    func replaceInk(_ drawing: PKDrawing) {
        guard let layout else { return }
        ink = HandwritingInk.anchor(drawing, paragraphs: paragraphs, layout: layout)
        placeNow(force: true)
        onChange()
    }

    #if os(iOS)
    // MARK: - iPhone and iPad

    let canvas = HandwritingCanvasView()
    private let picker = PKToolPicker()
    private(set) weak var textView: EditorTextView?
    private var scribble: UIScribbleInteraction?
    /// Mark Up has the Pencil (its own canvas over this one); the ink stays shown.
    private(set) var suspended = false
    private var placing = false
    /// What this layer last put on the canvas: its echo is not a stroke.
    private var placed: PKDrawing?
    private var lastOnScreen: CGPoint?
    private var redrawWork: DispatchWorkItem?
    /// The tools came up or went (the toolbar's Edit reads Done while they show).
    var onToolsShown: (Bool) -> Void = { _ in }
    var onPickerCoversTop: (Bool) -> Void = { _ in }

    private func configureCanvas() {
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.showsVerticalScrollIndicator = false
        canvas.showsHorizontalScrollIndicator = false
        canvas.drawingPolicy = .pencilOnly
        let theme = controller?.theme ?? .standard
        canvas.tool = PKInkingTool(.pen, color: theme.handwritingInk.lightPlatform, width: theme.handwritingPenWidth)
        canvas.delegate = self
        // VoiceOver reads and moves through the text beneath.
        canvas.accessibilityElementsHidden = true
        let watcher = PencilStrokeWatcher()
        watcher.onLift = { [weak self] in self?.pencilLifted() }
        canvas.addGestureRecognizer(watcher)
        canvas.isWriting = { [weak watcher] in watcher?.writing == true }
        picker.addObserver(canvas)
        picker.addObserver(self)
        applyInteraction()
    }

    /// Over `textView` when it shows the note (SwiftUI makes another as the Duo folds).
    func follow(_ textView: EditorTextView) {
        guard self.textView !== textView || canvas.superview !== textView else { return layoutChanged() }
        if let old = self.textView { release(old) }
        self.textView = textView
        textView.insertSubview(canvas, belowSubview: textView.marginOverlay)
        applyInteraction()
        lastOnScreen = nil
        frame = nil
        layoutChanged()
    }

    /// Off the text view (the layer goes: another note, the library closes).
    func detach() {
        hideTools()
        redrawWork?.cancel()
        picker.removeObserver(canvas)
        picker.removeObserver(self)
        if let textView { release(textView) }
        textView = nil
    }

    private func release(_ textView: EditorTextView) {
        canvas.removeFromSuperview()
        if let scribble { textView.removeInteraction(scribble) }
        scribble = nil
        if palmGuarded { PalmGuardRecognizer.uninstall(from: textView) }
        palmGuarded = false
    }

    /// The last character that can be on screen: the viewport and one more screen below it.
    private var visibleLimit: Int? {
        guard let textView, textView.bounds.height > 0 else { return nil }
        let rect = CGRect(x: 0, y: textView.bounds.minY - textView.textContainerInset.top,
                          width: textView.textContainer.size.width, height: textView.bounds.height * 2)
        let manager = textView.layoutManager
        let glyphs = manager.glyphRange(forBoundingRect: rect, in: textView.textContainer)
        return NSMaxRange(manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))
    }

    /// The text view scrolled or laid out: the canvas stays over the viewport, under the margin
    /// notes (and under Mark Up's canvas), showing the same content.
    func scrolled() {
        guard let textView, canvas.superview === textView else { return }
        canvas.pin(toViewportOf: textView)
        if deferred { schedulePlacement() }
        if let index = textView.subviews.firstIndex(of: canvas), let margin = textView.subviews.firstIndex(of: textView.marginOverlay),
           index > margin {
            textView.insertSubview(canvas, belowSubview: textView.marginOverlay)
        }
        let onScreen = textView.convert(textView.bounds.origin, to: nil)
        if onScreen != lastOnScreen {
            lastOnScreen = onScreen
            scheduleRedraw()
        }
    }

    /// What the ink was last placed for: the column, the insets and the laid-out height.
    private struct Frame: Equatable {
        var width: CGFloat
        var left: CGFloat
        var top: CGFloat
        var height: CGFloat
    }
    private var frame: Frame?

    /// The text view laid out: when its column, insets or laid-out height changed (a rotation,
    /// the Duo folding, a text size), the ink is placed again. A scroll alone only moves the canvas.
    func layoutChanged() {
        scrolled()
        guard let textView else { return }
        let now = Frame(width: textView.textContainer.size.width, left: textView.textContainerInset.left,
                        top: textView.textContainerInset.top, height: textView.contentSize.height)
        guard now != frame else { return }
        let insetMoved = frame.map { $0.left != now.left || $0.top != now.top } ?? true
        frame = now
        // The column moved under the ink: shown again at the new insets even if no anchor moved.
        if insetMoved { placeNow(force: true) } else { schedulePlacement() }
    }

    /// The layout manager finished a piece of layout (a long note styled in chunks, a font size).
    func layoutCompleted() { schedulePlacement() }

    private func show(movedByText: Bool) {
        guard let textView, canvas.superview === textView else { return }
        placing = true
        defer { placing = false }
        let inset = textView.textContainerInset
        canvas.drawing = ink.placed.transformed(using: CGAffineTransform(translationX: inset.left, y: inset.top))
        placed = canvas.drawing
        // Undo steps recorded before the text moved the ink would put strokes back in old places.
        if movedByText { canvas.undoManager?.removeAllActions() }
    }

    /// PencilKit keeps tiles drawn during a transition (a sheet closing, a banner arriving) where
    /// the canvas was then: once it settles, the same ink is drawn again (as Mark Up does).
    private func scheduleRedraw() {
        redrawWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.textView != nil, self.canvas.superview != nil else { return }
            if [.began, .changed].contains(self.canvas.drawingGestureRecognizer.state) { return self.scheduleRedraw() }
            let shown = self.canvas.drawing
            self.placing = true
            self.canvas.drawing = PKDrawing()
            self.canvas.drawing = shown
            self.placing = false
        }
        redrawWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// The canvas's strokes (content space) anchored again on the text as laid out now.
    private func anchorCanvas() {
        guard let textView, let layout else { return }
        let inset = textView.textContainerInset
        let column = canvas.drawing.transformed(using: CGAffineTransform(translationX: -inset.left, y: -inset.top))
        ink = HandwritingInk.anchor(column, paragraphs: paragraphs, layout: layout)
        onChange()
    }

    // MARK: Mark Up and the Pencil

    /// Mark Up starts: its canvas takes the Pencil and the palm guard; this ink stays shown.
    func suspend() {
        guard !suspended else { return }
        hideTools()
        suspended = true
        applyInteraction()
    }

    /// Mark Up ended: the Pencil writes here again.
    func resume() {
        guard suspended else { return }
        suspended = false
        applyInteraction()
        placeNow(force: true)
    }

    /// This layer's palm guard is on the text view (Mark Up installs its own while it has the Pencil).
    private var palmGuarded = false

    /// The Pencil writes here only on an editable note while Mark Up is off: then the canvas takes
    /// it, the palm guard holds a resting hand and Scribble is off. A read-only layer (a note in the
    /// Trash, the note open beside) only shows its ink and leaves the text view as it was.
    private func applyInteraction() {
        let writes = editable && !suspended
        canvas.isUserInteractionEnabled = writes
        if !writes { hideTools() }
        guard let textView else { return }
        if writes, !palmGuarded {
            PalmGuardRecognizer.install(on: textView)
            palmGuarded = true
        } else if !writes, palmGuarded {
            PalmGuardRecognizer.uninstall(from: textView)
            palmGuarded = false
        }
        if editable, scribble == nil {
            let interaction = UIScribbleInteraction(delegate: self)
            textView.addInteraction(interaction)
            scribble = interaction
        } else if !editable, let interaction = scribble {
            textView.removeInteraction(interaction)
            scribble = nil
        }
    }

    /// A Pencil stroke ended: the tools come up (the keyboard goes, as in Notes).
    private func pencilLifted() {
        guard editable, !suspended, !picker.isVisible || !canvas.isFirstResponder else { return }
        showTools()
    }

    func showTools() {
        guard canvas.window != nil, editable, !suspended else { return }
        picker.setVisible(true, forFirstResponder: canvas)
        canvas.becomeFirstResponder()
    }

    /// Done: the tools go (the next Pencil stroke brings them back).
    func hideTools() {
        picker.setVisible(false, forFirstResponder: canvas)
        if canvas.isFirstResponder { canvas.resignFirstResponder() }
    }

    var toolsShown: Bool { picker.isVisible && canvas.isFirstResponder }
    #else
    // MARK: - Mac (read-only)

    private weak var textView: NSTextView?
    /// The ink as last placed (column space) and its bounds there.
    private var shown = PKDrawing()

    func follow(_ textView: NSTextView) {
        guard self.textView !== textView else { return }
        self.textView = textView
        placeNow(force: true)
    }

    func detach() {
        invalidate(shown.bounds)
        textView = nil
    }

    func layoutChanged() { schedulePlacement() }
    func layoutCompleted() { schedulePlacement() }
    private func applyInteraction() {}

    /// The last character that can be on screen: the visible part and one more screen below it.
    private var visibleLimit: Int? {
        guard let textView, let manager = textView.layoutManager, let container = textView.textContainer else { return nil }
        let visible = textView.visibleRect
        guard visible.height > 0 else { return nil }
        let rect = CGRect(x: 0, y: visible.minY - textView.textContainerOrigin.y, width: container.size.width, height: visible.height * 2)
        let glyphs = manager.glyphRange(forBoundingRect: rect, in: container)
        return NSMaxRange(manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))
    }

    private func show(movedByText: Bool) {
        let old = shown.bounds
        shown = ink.placed
        invalidate(old)
        invalidate(shown.bounds)
    }

    private func invalidate(_ column: CGRect) {
        guard let textView, !column.isNull, !column.isEmpty else { return }
        let origin = textView.textContainerOrigin
        textView.setNeedsDisplay(column.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -4, dy: -4).integral)
    }

    /// Draws the ink in `dirtyRect` (the text view's coordinates; the column starts at `origin`),
    /// in the view's appearance (black ink reads white in Dark Mode, as PencilKit shows it).
    func draw(in dirtyRect: NSRect, origin: NSPoint, view: NSView) {
        // Scrolled to ink not placed yet: placed on the next turn, and drawn again.
        if deferred { schedulePlacement() }
        guard isShown, !shown.strokes.isEmpty else { return }
        let column = dirtyRect.offsetBy(dx: -origin.x, dy: -origin.y).intersection(shown.bounds.insetBy(dx: -2, dy: -2))
        guard !column.isNull, column.width >= 1, column.height >= 1 else { return }
        let scale = view.window?.backingScaleFactor ?? 2
        var image: NSImage?
        view.effectiveAppearance.performAsCurrentDrawingAppearance { image = self.shown.image(from: column, scale: scale) }
        image?.draw(in: column.offsetBy(dx: origin.x, dy: origin.y), from: .zero, operation: .sourceOver, fraction: 1,
                    respectFlipped: true, hints: nil)
    }
    #endif
}

#if os(iOS)
extension HandwritingLayer: PKCanvasViewDelegate, PKToolPickerObserver, UIScribbleInteractionDelegate {
    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !placing else { return }
        if let placed, canvasView.drawing == placed { return }
        placed = nil   // the writer moved on: even an undo back to it is a change
        anchorCanvas()
    }

    func toolPickerVisibilityDidChange(_ toolPicker: PKToolPicker) {
        onToolsShown(toolPicker.isVisible)
        reportPlacement()
    }

    func toolPickerFramesObscuredDidChange(_ toolPicker: PKToolPicker) { reportPlacement() }

    private func reportPlacement() {
        let covers = picker.isVisible ? ToolPickerPlacement.covers(picker, over: canvas) : false
        DispatchQueue.main.async { [weak self] in self?.onPickerCoversTop(covers) }
    }

    /// The Pencil writes ink on the note, never text: system Scribble stays off on the editor.
    func scribbleInteraction(_ interaction: UIScribbleInteraction, shouldBeginAt location: CGPoint) -> Bool { false }
}

/// The handwriting canvas: Apple Pencil touches only; a finger passes through to the text beneath,
/// except while the Pencil is writing or just lifted (a resting hand) and for a palm-sized touch,
/// which land here and do nothing. Its own undo history: the picker's Undo takes back strokes,
/// never the note's typing.
final class HandwritingCanvasView: PKCanvasView {
    private let ownUndo = UndoManager()
    override var undoManager: UndoManager? { ownUndo }
    /// The Pencil is down (`PencilStrokeWatcher`).
    var isWriting: () -> Bool = { false }
    private var lifted: TimeInterval?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isUserInteractionEnabled, !isHidden, self.point(inside: point, with: event) else { return nil }
        let touches = event?.allTouches ?? []
        if touches.contains(where: { $0.type == .pencil }) { return super.hitTest(point, with: event) ?? self }
        let now = ProcessInfo.processInfo.systemUptime
        if isWriting() || lifted.map({ now - $0 < PalmScrollGuard.grace }) == true
            || touches.contains(where: { PalmScrollGuard.isPalm(radius: $0.majorRadius) }) { return self }
        return nil
    }

    /// Noted when a Pencil stroke ends (the grace a resting hand gets after it).
    func pencilLifted() { lifted = ProcessInfo.processInfo.systemUptime }
}

/// Watches Apple Pencil strokes on the canvas without taking part (it never recognizes): whether
/// the Pencil is down, and each stroke's end.
final class PencilStrokeWatcher: UIGestureRecognizer, UIGestureRecognizerDelegate {
    var onLift: () -> Void = {}
    private(set) var writing = false

    init() {
        super.init(target: nil, action: nil)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { writing = true }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { finish() }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { finish() }

    private func finish() {
        let was = writing
        writing = false
        (view as? HandwritingCanvasView)?.pencilLifted()
        state = .failed
        if was { onLift() }
    }

    override func reset() {
        super.reset()
        writing = false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
#endif
