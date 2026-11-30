import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Where margin notes go: the column right of the text, and down the page each at its
/// paragraph's first line, pushed down below the one above when they would touch. Pure
/// (`MarginLayoutTests`); the Mac's and iOS's overlays both place their boxes with it.
enum MarginLayout {
    /// The margin column right of a text column ending at `columnRight`, in a view `viewWidth`
    /// wide: its left edge, a box's width and a conversation card's width (each narrower when the
    /// room is). Boxes show only when `boxWidth >= theme.marginNoteMinWidth`.
    static func column(columnRight: CGFloat, viewWidth: CGFloat, theme: Theme) -> (x: CGFloat, boxWidth: CGFloat, cardWidth: CGFloat) {
        let x = columnRight + theme.marginNoteGap
        let room = viewWidth - x - theme.marginNoteGap
        return (x, min(theme.marginNoteWidth, room), min(theme.marginThreadWidth, room))
    }

    /// The top of each box, by id: `y = max(anchor, previous box's bottom + gap)`, in anchor order.
    static func place(_ anchors: [(id: String, minY: CGFloat, height: CGFloat)], gap: CGFloat) -> [String: CGFloat] {
        var result: [String: CGFloat] = [:]
        var bottom: CGFloat?
        let ordered = anchors.enumerated().sorted { a, b in
            a.element.minY == b.element.minY ? a.offset < b.offset : a.element.minY < b.element.minY
        }
        for (_, anchor) in ordered where result[anchor.id] == nil {
            let y = bottom.map { max(anchor.minY, $0 + gap) } ?? anchor.minY
            result[anchor.id] = y
            bottom = y + anchor.height
        }
        return result
    }
}

/// What both platforms' overlays read from the text: where each note's paragraph starts.
extension EditorController {
    /// The first line of `range`, in the text view's coordinates (nil when it is not in the text).
    func firstLineRect(of range: NSRange) -> CGRect? {
        guard let tv = textView, let lm = tv.layoutManager as NSLayoutManager?, let tc = tv.textContainer as NSTextContainer? else { return nil }
        let length = storage.length
        guard range.location < length else { return nil }
        let chars = NSRange(location: range.location, length: max(1, min(range.length, length - range.location)))
        let glyphs = lm.glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        var line = NSRange()
        _ = lm.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: &line)
        let first = NSIntersectionRange(glyphs, line)
        var rect = lm.boundingRect(forGlyphRange: first.length > 0 ? first : glyphs, in: tc)
        #if os(macOS)
        rect.origin.x += tv.textContainerOrigin.x
        rect.origin.y += tv.textContainerOrigin.y
        #else
        rect.origin.x += tv.textContainerInset.left
        rect.origin.y += tv.textContainerInset.top
        #endif
        return rect
    }

    /// The notes that can be placed now, each with its paragraph's first line: one per paragraph,
    /// none inside the table being edited, none on a folded line (collapsed excerpts are not shown,
    /// so neither are their notes). In the notes' order.
    func marginNoteLines() -> [(note: MarginNote, line: CGRect)] {
        var seen = Set<String>()
        var result: [(note: MarginNote, line: CGRect)] = []
        for note in marginNotes where !seen.contains(note.id) {
            if let range = tableEditing?.range, NSIntersectionRange(range, note.range).length > 0 { continue }
            guard let line = firstLineRect(of: note.range), line.height >= 1 else { continue }
            seen.insert(note.id)
            result.append((note, line))
        }
        return result
    }

    /// Show `notes` beside their paragraphs (`visible` false hides them: the toggle, Focus).
    /// A change of `visible` moves the text column (the writer's toggle); notes never do.
    func setMarginNotes(_ notes: [MarginNote], visible: Bool) {
        guard notes != marginNotes || visible != marginsVisible else { return }
        marginNotes = notes
        if visible != marginsVisible {
            marginsVisible = visible
            setMarginColumn(visible)
        }
        scheduleMarginLayout()
    }

    /// The writer edited the text: keep each note and each conversation on its paragraph.
    func marginTextReplaced(_ range: NSRange, length: Int) {
        guard !isLoading, !marginNotes.isEmpty || !threadRanges.isEmpty else { return }
        marginNotes = marginNotes.map {
            MarginNote(id: $0.id, range: MarginParagraphs.shift($0.range, replacing: range, with: length), comment: $0.comment)
        }
        threadRanges = threadRanges.mapValues { MarginParagraphs.shift($0, replacing: range, with: length) }
        if let active = markdownLayout?.marginThreadRange {
            markdownLayout?.marginThreadRange = MarginParagraphs.shift(active, replacing: range, with: length)
        }
        if let underline = markdownLayout?.marginThreadUnderlineRange {
            markdownLayout?.marginThreadUnderlineRange = MarginParagraphs.shift(underline, replacing: range, with: length)
        }
        scheduleMarginLayout()
    }

    /// A box's × was clicked: the comment goes to the model, which hides it for good.
    func hideMarginNote(_ id: String) {
        guard let note = marginNotes.first(where: { $0.id == id }) else { return }
        onHideMarginNote?(id, note.comment)
    }

    /// A box was clicked: report its paragraph as it reads now, and its comment.
    func openMarginNote(_ id: String) {
        guard let note = marginNotes.first(where: { $0.id == id }) else { return }
        let ns = storage.nsString
        let location = min(note.range.location, ns.length)
        let range = NSRange(location: location, length: min(note.range.length, ns.length - location))
        onOpenConversation?(MarginConversation(paragraphID: id, range: range, paragraph: ns.substring(with: range),
                                               comment: note.comment))
    }
}

#if os(macOS)
/// Margin notes on the Mac: translucent boxes right of the text column, one per commented
/// paragraph, level with its first line. The overlay is a subview of the text view, so it
/// scrolls with the document; it never touches the storage, the container, the insets or the
/// typing attributes, so the text lays out exactly as it does without it.
extension EditorController {
    /// Moves the text column for the margin; the first visible line and the caret keep their place.
    fileprivate func setMarginColumn(_ on: Bool) {
        guard let tv = textView as? EditorTextView, tv.marginColumn != on else { return }
        let anchor = viewportAnchor()
        tv.marginColumn = on
        if let anchor { restoreViewportAnchor(anchor) }
    }

    /// Show the conversations in the margin beside their blocks (`ranges` by thread id).
    func setMarginThreads(_ ranges: [String: NSRange], focusedID: String? = nil, underline: NSRange? = nil) {
        let highlight = focusedID.flatMap { ranges[$0] }
        let highlightChanged = markdownLayout?.marginThreadRange != highlight || markdownLayout?.marginThreadUnderlineRange != underline
        guard ranges != threadRanges || highlightChanged else { scheduleMarginLayout(); return }
        threadRanges = ranges
        markdownLayout?.marginThreadRange = highlight
        markdownLayout?.marginThreadUnderlineRange = highlight == nil ? nil : underline
        textView?.needsDisplay = true
        scheduleMarginLayout()
    }

    /// One relayout on the next main-loop turn, however many changes asked for it.
    func scheduleMarginLayout() {
        guard !marginLayoutPending, let overlay = marginOverlay,
              !(marginNotes.isEmpty && threadRanges.isEmpty && overlay.isEmpty) else { return }
        marginLayoutPending = true
        DispatchQueue.main.async { [weak self] in self?.layoutMarginNotes() }
    }

    /// Place the boxes now (the scheduled pass; tests call it directly).
    func layoutMarginNotes() {
        marginLayoutPending = false
        guard let tv = textView, let tc = tv.textContainer, let overlay = marginOverlay else { return }
        if overlay.frame != tv.bounds { overlay.frame = tv.bounds }
        let (x, width, cardWidth) = MarginLayout.column(columnRight: tv.textContainerOrigin.x + tc.size.width,
                                                        viewWidth: tv.frame.width, theme: theme)
        guard !marginNotes.isEmpty || !threadRanges.isEmpty else {
            overlay.keep([])
            overlay.isHidden = true
            return
        }
        guard marginsVisible, width >= theme.marginNoteMinWidth else {
            overlay.isHidden = true
            return
        }
        let rest = theme.marginNoteRestAlpha(increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
        var anchors: [(id: String, minY: CGFloat, height: CGFloat)] = []
        for (note, line) in marginNoteLines() {
            let box = overlay.box(for: note.id)
            box.configure(comment: note.comment, width: width, theme: theme, restAlpha: rest)
            box.onOpen = { [weak self] in self?.openMarginNote(note.id) }
            box.onHide = { [weak self] in self?.hideMarginNote(note.id) }
            anchors.append((note.id, line.minY, box.frame.height))
        }
        // Conversations: a card (or its one-line marker) level with its block's first line.
        if let make = makeThreadCard {
            for (id, range) in threadRanges.sorted(by: { $0.value.location < $1.value.location }) {
                if let editing = tableEditing?.range, NSIntersectionRange(editing, range).length > 0 { continue }
                guard let line = firstLineRect(of: range), line.height >= 1 else { continue }
                let card = overlay.card(for: id, make: { make(id) })
                let height = ceil(card.fittedHeight(width: cardWidth))
                if card.frame.size != NSSize(width: cardWidth, height: height) { card.setFrameSize(NSSize(width: cardWidth, height: height)) }
                anchors.append((MarginOverlayView.cardKey(id), line.minY, height))
            }
        }
        let tops = MarginLayout.place(anchors, gap: theme.marginNoteStackGap)
        overlay.keep(Set(tops.keys))
        for (id, y) in tops {
            overlay.boxes[id]?.setFrameOrigin(NSPoint(x: x, y: y))
            overlay.cards[id]?.setFrameOrigin(NSPoint(x: x, y: y))
        }
        overlay.isHidden = tops.isEmpty
    }
}

/// A conversation's card in the margin column (the view layer makes it: `MarginThreadCardHost`).
protocol MarginCard: NSView {
    /// Its height at `width`.
    func fittedHeight(width: CGFloat) -> CGFloat
}

/// The margin column's boxes and conversation cards. Covers the text view but takes no clicks of
/// its own: only a box or a card does.
final class MarginOverlayView: NSView {
    override var isFlipped: Bool { true }
    private(set) var boxes: [String: MarginBoxView] = [:]
    /// Conversation cards, by `cardKey(thread id)`.
    private(set) var cards: [String: MarginCard] = [:]

    var isEmpty: Bool { boxes.isEmpty && cards.isEmpty }

    /// A card's key among the placed ids (never a paragraph id).
    static func cardKey(_ id: String) -> String { "thread:" + id }

    /// The card for thread `id`, made on first use.
    func card(for id: String, make: () -> MarginCard) -> MarginCard {
        let key = Self.cardKey(id)
        if let card = cards[key] { return card }
        let card = make()
        cards[key] = card
        addSubview(card)
        return card
    }

    /// The box for note `id`, made on first use.
    func box(for id: String) -> MarginBoxView {
        if let box = boxes[id] { return box }
        let box = MarginBoxView()
        boxes[id] = box
        addSubview(box)
        return box
    }

    /// Drop every box and card but `ids`.
    func keep(_ ids: Set<String>) {
        for (id, box) in boxes where !ids.contains(id) {
            box.removeFromSuperview()
            boxes[id] = nil
        }
        for (id, card) in cards where !ids.contains(id) {
            card.removeFromSuperview()
            cards[id] = nil
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden else { return nil }
        let local = convert(point, from: superview)
        if let card = cards.values.first(where: { $0.frame.contains(local) }) { return card.hitTest(local) }
        return boxes.values.first { $0.frame.contains(local) }?.hitTest(local)
    }
}

/// One margin note: the comment on a translucent orange panel, half opacity until the pointer
/// is over it. A click (or VoiceOver's press) opens it; the × in its corner (shown on hover,
/// also the right-click menu and a VoiceOver action) hides the comment for good.
final class MarginBoxView: NSView {
    override var isFlipped: Bool { true }
    let label = NSTextField(wrappingLabelWithString: "")
    let hideButton = NSButton(title: "", target: nil, action: nil)
    var onOpen: (() -> Void)?
    var onHide: (() -> Void)?
    private var theme = Theme.standard
    private var restAlpha: CGFloat = 1
    private var hovering = false
    private var tracking: NSTrackingArea?

    init() {
        super.init(frame: .zero)
        label.isSelectable = false
        label.drawsBackground = false
        label.isBordered = false
        label.setAccessibilityElement(false)
        addSubview(label)
        hideButton.isBordered = false
        hideButton.imagePosition = .imageOnly
        hideButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Hide")?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        hideButton.contentTintColor = theme.marginNoteFg.platform
        hideButton.target = self
        hideButton.action = #selector(hide)
        hideButton.toolTip = "Hide this comment"
        hideButton.isHidden = true
        hideButton.setAccessibilityElement(false)
        addSubview(hideButton)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityRoleDescription("margin note")
        setAccessibilityCustomActions([NSAccessibilityCustomAction(name: "Hide Comment") { [weak self] in self?.hide(); return true }])
    }

    @objc func hide() { onHide?() }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "Hide Comment", action: #selector(hide), keyEquivalent: "").target = self
        return menu
    }

    required init?(coder: NSCoder) { nil }

    var comment: String { label.stringValue }

    func configure(comment: String, width: CGFloat, theme: Theme, restAlpha: CGFloat) {
        self.theme = theme
        self.restAlpha = restAlpha
        let shown = ClaudeText.displayQuotes(comment)
        if label.stringValue != shown {
            label.stringValue = shown
            setAccessibilityLabel(shown)
        }
        label.font = theme.uiPlatformFont(theme.marginNoteSize)
        label.textColor = theme.marginNoteFg.platform
        let pad = theme.marginNotePad
        let inner = width - 2 * pad
        label.preferredMaxLayoutWidth = inner
        let fits = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: inner, height: .greatestFiniteMagnitude)).height ?? 0
        let height = ceil(fits)
        label.frame = NSRect(x: pad, y: pad, width: inner, height: height)
        let size = NSSize(width: width, height: height + 2 * pad)
        if frame.size != size { setFrameSize(size) }
        // The 20 pt hit frame centred where the 16 pt one was, so the glyph stays put.
        let side = theme.marginNoteHideHit, inset = pad / 2 - (side - theme.marginNoteHideSize) / 2
        hideButton.frame = NSRect(x: width - side - inset, y: inset, width: side, height: side)
        hideButton.contentTintColor = theme.marginNoteFg.platform
        if !hovering { alphaValue = restAlpha }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        theme.marginNoteBg.platform.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: theme.radiusMd, yRadius: theme.radiusMd).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point) else { return nil }
        let local = convert(point, from: superview)
        return !hideButton.isHidden && hideButton.frame.contains(local) ? hideButton : self
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) { setHovering(true) }
    override func mouseExited(with event: NSEvent) { setHovering(false) }

    func setHovering(_ on: Bool) {
        hovering = on
        hideButton.isHidden = !on
        let target = on ? 1 : restAlpha
        // No fade with Reduce Motion, or offscreen (nothing to watch).
        guard !Motion.systemReduced, window?.isVisible == true else { alphaValue = target; return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = theme.marginNoteFade
            animator().alphaValue = target
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseDown(with event: NSEvent) { onOpen?() }

    override func accessibilityPerformPress() -> Bool {
        onOpen?()
        return true
    }
}
#else
/// Margin notes on iOS (2026-11-12): the Mac's boxes in the same column (`MarginLayout`), where
/// the note's pane is wide enough (an iPad, the unfolded Duo in landscape). A subview of the text
/// view, so it scrolls with the note; it moves the text column's x only (`EditorTextView.marginColumn`)
/// and never its lines. Touch instead of hover: a box rests at half opacity, a tap brings it up with
/// Reply and Hide, a tap anywhere else puts it back. Hidden in Mark Up, where the Pencil owns the
/// margins and the column stays where it was.
extension EditorController {
    /// Moves the text column for the margin (x only: every line, the caret and the scroll stay).
    fileprivate func setMarginColumn(_ on: Bool) {
        guard let tv = textView as? EditorTextView, tv.marginColumn != on else { return }
        tv.marginColumn = on
    }

    /// iOS lists conversations in the Claude sheet; ranges are kept for anchoring only.
    func setMarginThreads(_ ranges: [String: NSRange], focusedID: String? = nil, underline: NSRange? = nil) { threadRanges = ranges }

    /// One relayout on the next main-loop turn, however many changes asked for it.
    func scheduleMarginLayout() {
        guard !marginLayoutPending, let overlay = (textView as? EditorTextView)?.marginOverlay,
              !(marginNotes.isEmpty && overlay.isEmpty) else { return }
        marginLayoutPending = true
        DispatchQueue.main.async { [weak self] in self?.layoutMarginNotes() }
    }

    /// Place the boxes now (the scheduled pass; tests call it directly).
    func layoutMarginNotes() {
        marginLayoutPending = false
        guard let tv = textView as? EditorTextView else { return }
        let overlay = tv.marginOverlay
        let column = MarginLayout.column(columnRight: tv.textContainerInset.left + tv.textContainer.size.width,
                                         viewWidth: tv.bounds.width, theme: theme)
        guard !marginNotes.isEmpty else {
            overlay.keep([])
            overlay.isHidden = true
            activeMarginNote = nil
            return
        }
        guard marginsVisible, markupOverlay == nil, column.boxWidth >= theme.marginNoteMinWidth else {
            overlay.isHidden = true
            activeMarginNote = nil
            return
        }
        let rest = theme.marginNoteRestAlpha(increaseContrast: UIAccessibility.isDarkerSystemColorsEnabled)
        var anchors: [(id: String, minY: CGFloat, height: CGFloat)] = []
        for (note, line) in marginNoteLines() {
            let box = overlay.box(for: note.id)
            box.configure(comment: note.comment, width: column.boxWidth, theme: theme, restAlpha: rest, active: note.id == activeMarginNote)
            box.onTap = { [weak self] in self?.toggleMarginNote(note.id) }
            box.onReply = { [weak self] in self?.activeMarginNote = nil; self?.openMarginNote(note.id) }
            box.onHide = { [weak self] in self?.activeMarginNote = nil; self?.hideMarginNote(note.id) }
            anchors.append((note.id, line.minY, box.frame.height))
        }
        let tops = MarginLayout.place(anchors, gap: theme.marginNoteStackGap)
        overlay.keep(Set(tops.keys))
        if let active = activeMarginNote, tops[active] == nil { activeMarginNote = nil }
        let frame = CGRect(x: 0, y: 0, width: tv.bounds.width, height: max(tv.contentSize.height, tv.bounds.height))
        if overlay.frame != frame { overlay.frame = frame }
        for (id, y) in tops { overlay.boxes[id]?.frame.origin = CGPoint(x: column.x, y: y) }
        overlay.isHidden = tops.isEmpty
    }

    /// A box was tapped: it comes up with its actions (another one goes back), or goes back.
    func toggleMarginNote(_ id: String) {
        activeMarginNote = activeMarginNote == id ? nil : id
        layoutMarginNotes()
    }

    /// A tap anywhere but on a box: the box that was up goes back to rest.
    func restMarginNotes() {
        guard activeMarginNote != nil else { return }
        activeMarginNote = nil
        layoutMarginNotes()
    }

    /// The view's taps outside the boxes put an open one back to rest (they still place the
    /// caret as usual; the keyboard stays as it was).
    func installMarginTap(on tv: EditorTextView) -> MarginRestTap {
        let guardian = MarginRestTap(controller: self)
        let tap = UITapGestureRecognizer(target: guardian, action: #selector(MarginRestTap.tapped(_:)))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesEnded = false
        tap.delegate = guardian
        tv.addGestureRecognizer(tap)
        return guardian
    }
}

/// The text view's tap that puts an open box back to rest: alongside every other recognizer,
/// never on a box (a box's own tap toggles it).
final class MarginRestTap: NSObject, UIGestureRecognizerDelegate {
    weak var controller: EditorController?
    init(controller: EditorController) { self.controller = controller }

    @objc func tapped(_ recognizer: UITapGestureRecognizer) {
        controller?.restMarginNotes()
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard controller?.activeMarginNote != nil else { return false }
        return !(touch.view is MarginBoxControl || touch.view?.superview is MarginBoxControl)
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// The margin column's boxes. Covers the text but takes no touch of its own: only a box does.
final class MarginOverlayView: UIView {
    private(set) var boxes: [String: MarginBoxControl] = [:]

    var isEmpty: Bool { boxes.isEmpty }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    /// The box for note `id`, made on first use.
    func box(for id: String) -> MarginBoxControl {
        if let box = boxes[id] { return box }
        let box = MarginBoxControl()
        boxes[id] = box
        addSubview(box)
        return box
    }

    /// Drop every box but `ids`.
    func keep(_ ids: Set<String>) {
        for (id, box) in boxes where !ids.contains(id) {
            box.removeFromSuperview()
            boxes[id] = nil
        }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        !isHidden && boxes.values.contains { $0.point(inside: convert(point, to: $0), with: event) }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden else { return nil }
        for box in boxes.values {
            if let hit = box.hitTest(convert(point, to: box), with: event) { return hit }
        }
        return nil
    }
}

/// One margin note on iOS: the comment on the translucent orange panel, at `restAlpha` until
/// tapped; tapped, at full opacity with Reply and Hide (each a 44 pt target) under the comment.
/// VoiceOver: one button (the comment) whose actions are Reply and Hide Comment.
final class MarginBoxControl: UIControl {
    let label = UILabel()
    let replyButton = UIButton(type: .system)
    let hideButton = UIButton(type: .system)
    var onTap: (() -> Void)?
    var onReply: (() -> Void)?
    var onHide: (() -> Void)?
    private(set) var isActive = false
    private var theme = Theme.standard

    init() {
        super.init(frame: .zero)
        label.numberOfLines = 0
        label.isAccessibilityElement = false
        label.isUserInteractionEnabled = false
        addSubview(label)
        for (button, title, action) in [(replyButton, "Reply", #selector(reply)), (hideButton, "Hide", #selector(hide))] {
            button.setTitle(title, for: .normal)
            button.contentHorizontalAlignment = button === replyButton ? .leading : .trailing
            button.addTarget(self, action: action, for: .touchUpInside)
            button.isHidden = true
            addSubview(button)
        }
        replyButton.accessibilityLabel = "Reply to this comment"
        hideButton.accessibilityLabel = "Hide this comment"
        addTarget(self, action: #selector(tapped), for: .touchUpInside)
        layer.cornerRadius = theme.radiusMd
        clipsToBounds = true
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityHint = "Shows Reply and Hide."
        accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "Reply") { [weak self] _ in self?.reply(); return true },
            UIAccessibilityCustomAction(name: "Hide Comment") { [weak self] _ in self?.hide(); return true },
        ]
    }

    required init?(coder: NSCoder) { nil }

    var comment: String { label.text ?? "" }

    @objc private func tapped() { onTap?() }
    @objc func reply() { onReply?() }
    @objc func hide() { onHide?() }

    override func accessibilityActivate() -> Bool {
        onTap?()
        return true
    }

    /// The comment `width` wide (its height follows); `active` shows the actions at full opacity.
    func configure(comment: String, width: CGFloat, theme: Theme, restAlpha: CGFloat, active: Bool) {
        self.theme = theme
        let shown = ClaudeText.displayQuotes(comment)
        if label.text != shown {
            label.text = shown
            accessibilityLabel = shown
        }
        label.font = theme.uiPlatformFont(theme.marginNoteSize)
        label.textColor = theme.marginNoteFg.platform
        backgroundColor = theme.marginNoteBg.platform
        layer.cornerRadius = theme.radiusMd
        let pad = theme.marginNotePad
        let inner = width - 2 * pad
        let height = ceil(label.sizeThatFits(CGSize(width: inner, height: .greatestFiniteMagnitude)).height)
        label.frame = CGRect(x: pad, y: pad, width: inner, height: height)
        let target = theme.marginNoteTouchTarget
        for button in [replyButton, hideButton] {
            button.titleLabel?.font = theme.uiPlatformFont(theme.uiSize)
            button.tintColor = theme.marginNoteFg.platform
            button.setTitleColor(theme.marginNoteFg.platform, for: .normal)
            button.isHidden = !active
        }
        replyButton.frame = CGRect(x: pad, y: pad + height, width: inner / 2, height: target)
        hideButton.frame = CGRect(x: pad + inner / 2, y: pad + height, width: inner / 2, height: target)
        let size = CGSize(width: width, height: height + 2 * pad + (active ? target - pad : 0))
        if frame.size != size { frame.size = size }
        // At rest one button (the comment, with Reply and Hide Comment actions); up, its comment and
        // the two buttons themselves, so VoiceOver (and a test) reaches them directly.
        let wasActive = isActive
        isAccessibilityElement = !active
        label.isAccessibilityElement = active
        label.accessibilityLabel = shown
        accessibilityElements = active ? [label, replyButton, hideButton] : nil
        setActive(active, restAlpha: restAlpha)
        if active && !wasActive && UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .layoutChanged, argument: replyButton)
        }
    }

    private func setActive(_ active: Bool, restAlpha: CGFloat) {
        let target = active ? 1 : restAlpha
        isActive = active
        guard abs(alpha - target) > 0.001 else { return }
        // No fade with Reduce Motion, or off screen (nothing to watch).
        guard !Motion.systemReduced, window != nil else { alpha = target; return }
        UIView.animate(withDuration: theme.marginNoteFade, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.alpha = target
        }
    }

    /// At least a 44 pt target, however short the comment.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let grow = max(0, theme.marginNoteTouchTarget - bounds.height) / 2
        return bounds.insetBy(dx: 0, dy: -grow).contains(point)
    }

    /// The text view's own taps (caret, selection) never start on a box: a tap here is the box's.
    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        if recognizer.view === self || recognizer.view?.isDescendant(of: self) == true { return true }
        return recognizer is UIPanGestureRecognizer && !(recognizer is UIScreenEdgePanGestureRecognizer)
            ? super.gestureRecognizerShouldBegin(recognizer) : false
    }
}
#endif
