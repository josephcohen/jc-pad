import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
import Quartz
typealias PlatformTextView = NSTextView
#else
import QuickLook
import UIKit
typealias PlatformTextView = UITextView
#endif

/// A command on the selected passage, from the editor's right-click menu.
/// The main editor's commands on a selection (its right-click menu, iOS's edit menu, the selection bar).
/// `highlight` / `removeHighlight`: a note's selection highlight (2026-11-12, `NoteHighlights`).
/// `addTo`: Add to… (a copy of the selection in another document); `openLink`: the link at the caret.
enum SelectionCommand { case enhance, ask, comment, highlight, removeHighlight, addTo, openLink }

/// Owns the one `MarkdownTextStorage` and the native text view that displays it
/// (NSTextView on macOS, UITextView on iOS, both TextKit 1 with
/// `MarkdownLayoutManager`). The app model talks to the editor only through here.
@MainActor
final class EditorController: NSObject {
    /// The editor's tokens, with the writer's text preferences (`setTypography`).
    private(set) var theme = Theme.standard
    /// True when the pane has enough clear left margin and the writer enabled optical margins.
    private(set) var opticalMarginsActive = false
    /// True when the editor view is currently in Dark Mode (adds subtle optical prose tracking).
    private(set) var darkAppearanceActive = false
    let storage = MarkdownTextStorage()
    private(set) weak var textView: PlatformTextView?
    /// Called after every user edit (not after programmatic loads).
    var onChange: (() -> Void)?
    /// A real viewport scroll (used only to keep paired project master docs aligned).
    var onViewportChange: (() -> Void)?
    #if os(iOS)
    /// Whether the note viewport is resting at its end (the phone's dictation mic visibility).
    var onViewportRestingAtEndChange: ((Bool) -> Void)?
    #endif
    /// Separate undo history for a secondary editor in the same window (the Mac's Draft pane;
    /// Open Beside on the Mac and wide iOS).
    var ownUndoManager: UndoManager?
    #if os(macOS)
    var selectionPopover: NSPopover?
    var selectionPopoverClosed: (() -> Void)?
    #endif
    lazy var selectionBar = EditorSelectionBar(controller: self)
    var selectionBarFocusMode = false {
        didSet { if selectionBarFocusMode { selectionBar.dismiss() } }
    }
    /// The right-click menu's Enhance / Ask About Selection items (the main editor only: nil elsewhere).
    var onSelectionCommand: ((SelectionCommand) -> Void)?
    /// Whether a selection command can run now (its menu item is dimmed otherwise).
    var canRunSelectionCommand: (SelectionCommand) -> Bool = { _ in true }
    /// After every selection change (Highlight / Remove Highlight controls follow it on Mac and iOS).
    var onSelectionChange: (() -> Void)?
    /// Inside `replace`: its own `shouldChangeText` must not be intercepted again.
    private var isReplacing = false
    /// An undoable command supplies an exact selection, including an empty link destination.
    private var isSettingEditSelection = false
    /// Inside `insertQuietly`: `onChange` sees a programmatic edit, not the writer's.
    private(set) var isQuietEdit = false
    /// Esc in the text: returns true when it was used (leaving Focus), else Esc does its native thing.
    var onEscape: (() -> Bool)?
    #if os(macOS)
    /// The text view took or gave up keyboard focus (Mac: the Analysis page's ⌘↩ and Esc stand
    /// down while the note's text has it).
    var onFocusChange: ((Bool) -> Void)?
    #endif
    private(set) var isLoading = false
    /// The new view's layout manager between `makeContainer` and `attachStorage`.
    private var pendingLayoutManager: MarkdownLayoutManager?
    private var wantsFocus = false
    private var flashTask: Task<Void, Never>?
    /// The cell overlay, and the one table explicitly opened as pipe Markdown.
    var tableEditing: TableEditingSession? {
        didSet { if tableEditing != nil { selectionBar.dismiss() } }
    }
    #if os(macOS)
    var tableScrollbarDrag: TableScrollbarDrag?
    #endif
    var rawTableRange: NSRange?

    // Typewriter Scrolling + Focus On (EditorTypewriter.swift).
    var typewriter = TypewriterOptions() {
        didSet { if typewriter != oldValue { applyTypewriter() } }
    }
    /// Re-centering animation length (tests set 0 for exact positions).
    var typewriterScrollDuration = Theme.standard.typewriterScrollDuration
    /// Reduce Motion: re-centering jumps instead of scrolling.
    var reduceMotion: () -> Bool = { Motion.systemReduced }
    /// The writer scrolled away with the wheel or trackpad; the next keystroke re-locks.
    var typewriterReleased = false
    var settlePending = false
    var settleRecenter = false
    /// The Mac's temporary dim attributes cover the whole note (else only windows get restyled).
    var focusStyled = false
    #if os(iOS)
    /// A hardware key is down: selection changes now come from the keyboard, not a tap.
    var keyIsDown = false
    /// UIKit is the source of truth for the note toolbar's Edit / Done state.
    var onFirstResponderChange: ((Bool) -> Void)?
    private var lastEditingCaret: Int?
    /// The note's pane is wide enough for the margin column (`Theme.marginColumnFits`), as the
    /// view showing the note last laid out; `onMarginRoomChange` follows it.
    private(set) var marginRoom = false
    var onMarginRoomChange: (() -> Void)?
    #endif
    /// Storage edit count at the last selection change: a mismatch means the change came from typing.
    private var selectionEditCount = 0
    /// Most recent Markdown-safe smart-punctuation substitution, so an immediate Backspace reverts it.
    private var lastSmartEdit: (range: NSRange, original: String, editCount: Int)?
    #if os(iOS)
    private var lastSelection = NSRange(location: 0, length: 0)
    private var isAdjustingSelection = false
    private var tablePanHit: TableCellHit?
    /// The views made for the storage that SwiftUI has not dismantled, oldest first (`textViewDismantled`).
    private var madeViews: [WeakTextView] = []
    private struct WeakTextView { weak var view: EditorTextView? }
    /// The full-screen picture's data source (`QLPreviewController` holds it weakly).
    fileprivate var previewSource: ImagePreviewSource?
    private var contentSizeObserver: NSObjectProtocol?
    private var boldTextObserver: NSObjectProtocol?
    private var lastViewportRestingAtEnd: Bool?
    #endif

    // Margin notes (MarginOverlay.swift).
    /// The comments shown beside the text, their ranges kept on their paragraphs through edits.
    var marginNotes: [MarginNote] = []
    /// The margin column is in use (the app's toggle, Library AI, not Focus): on the Mac the text
    /// column moves left to make room (`Theme.editorColumnLeft`). Off until the app says so.
    var marginsVisible = false
    /// Room above the first line instead of the note's `editorPadTop` (the Draft pane, whose controls sit right above the text).
    var topPadding: CGFloat? {
        didSet { if topPadding != oldValue { (textView as? EditorTextView)?.refreshInset() } }
    }
    /// A pane's result: its text starts this far from the pane's left edge (one edge with the
    /// pane's controls and footer) and its lines are never longer than a note's (`editorMeasure`);
    /// a pane wider than that keeps the spare width on the right. Nil for note editors.
    var sidePadding: CGFloat? {
        didSet { if sidePadding != oldValue { (textView as? EditorTextView)?.refreshInset() } }
    }

    /// With `sidePadding` `pad` in a view `width` wide: half the width left beside the text column,
    /// which is `width − 2·pad` up to `measure` (half points, like `Theme.editorColumnInset`). The
    /// column itself starts at `pad`.
    static func paneColumnSide(width: CGFloat, pad: CGFloat, measure: CGFloat) -> CGFloat {
        let column = min(max(0, width - 2 * pad), measure)
        return ((width - column) / 2 * 2).rounded() / 2
    }

    #if os(macOS)
    /// The width a legacy vertical scroller takes from the text view (0 with overlay scrollers),
    /// reported once it changes, after the layout pass that changed it (`StatusBar` follows it).
    private(set) var scrollerWidth: CGFloat = 0
    var onScrollerWidthChange: ((CGFloat) -> Void)?

    func viewportWidthChanged(scroller width: CGFloat) {
        guard abs(width - scrollerWidth) >= 0.5 else { return }
        scrollerWidth = width
        DispatchQueue.main.async { [weak self] in
            guard let self, self.scrollerWidth == width else { return }
            self.onScrollerWidthChange?(width)
        }
    }
    #endif

    /// A pane's result (Analysis, Write It Up): while it rests at its start it stays there when
    /// the room above its first line changes. Its view is made at size zero and then sized by the
    /// pane, and the room grows before the frame does, so the clip, held short, used to land a
    /// pane-height fraction below the start and the first line sat far under the controls.
    /// Off for note editors.
    var staysAtStart = false

    /// Mac, beside the list: where the first line's text starts (its heading's space above taken
    /// out), so it sits level with the list's title. Wins over `topPadding`; Typewriter still wins.
    var firstLineTop: CGFloat? {
        didSet { if firstLineTop != oldValue { (textView as? EditorTextView)?.refreshInset() } }
    }

    /// A margin note was clicked: its paragraph as it reads now, and the comment.
    var onOpenConversation: ((MarginConversation) -> Void)?
    /// A margin box's × : the paragraph id and the comment's text.
    var onHideMarginNote: ((String, String) -> Void)?
    /// Conversations in the margin (`MarginThread`): each thread's block, kept on it through edits.
    var threadRanges: [String: NSRange] = [:]
    var marginLayoutPending = false
    #if os(iOS)
    /// The margin note tapped open (full opacity, Reply and Hide); nil: every box at rest.
    var activeMarginNote: String?
    #endif
    #if os(macOS)
    var marginOverlay: MarginOverlayView?
    /// Makes a thread's card for the margin column (set by the view layer; nil: no cards).
    var makeThreadCard: ((String) -> MarginCard)?
    /// A click in the text (an open margin conversation folds back to its marker).
    var onTextClick: (() -> Void)?
    #endif

    var text: String { storage.string }

    // MARK: Marked text (inline predictions, input-method composition)

    /// The keyboard's gray inline prediction (iPhone, iPad, macOS) or an input method's
    /// composition: shown in the text, not yet the writer's.
    var markedRange: NSRange? {
        #if os(macOS)
        guard let tv = textView, tv.hasMarkedText() else { return nil }
        let range = tv.markedRange()
        return range.location == NSNotFound || range.length == 0 ? nil : range
        #else
        guard let tv = textView, let marked = tv.markedTextRange else { return nil }
        let range = NSRange(location: tv.offset(from: tv.beginningOfDocument, to: marked.start),
                            length: tv.offset(from: marked.start, to: marked.end))
        return range.length == 0 ? nil : range
        #endif
    }

    /// The note as the writer has written it: without marked text, with an open table cell's
    /// words in place (what autosave writes).
    var committedText: String {
        if let cell = textWithOpenCell { return cell }
        guard let marked = markedRange, NSMaxRange(marked) <= storage.length else { return text }
        return storage.nsString.replacingCharacters(in: marked, with: "")
    }

    /// An edit made while text was marked, reported once the marking ends (`markingMayHaveEnded`).
    private var changedWhileMarked = false

    /// The text view's text changed: the writer's edit, unless only marked text moved.
    fileprivate func textChanged() {
        resetEmptyParagraphTypingAttributes()
        selectionBar.dismiss()
        handwriting?.textEdited()
        markupInk?.textEdited()
        guard !isLoading else { return }
        if markedRange != nil {
            changedWhileMarked = true
            return
        }
        changedWhileMarked = false
        onChange?()
    }

    /// A prediction accepted or a composition committed can end the marking without a text
    /// change of its own: report the edit it held back.
    func markingMayHaveEnded() {
        guard changedWhileMarked, markedRange == nil, !isLoading else { return }
        changedWhileMarked = false
        onChange?()
    }

    /// A temporary, non-text attribute for Live Version's changed paragraphs. It fades to the
    /// editor surface and is never written into Markdown or added to undo.
    func flash(ranges: [NSRange], color: ThemeColor, duration: TimeInterval) {
        flashTask?.cancel()
        guard !ranges.isEmpty else { return }
        let valid = ranges.compactMap { range -> NSRange? in
            let location = min(range.location, storage.length)
            let length = min(range.length, storage.length - location)
            return length > 0 ? NSRange(location: location, length: length) : nil
        }
        guard !valid.isEmpty else { return }
        #if os(macOS)
        guard let lm = storage.layoutManagers.first else { return }
        flashTask = Task { @MainActor [weak lm] in
            guard let lm else { return }
            let steps = 8
            for step in 0..<steps {
                guard !Task.isCancelled else { break }
                let alpha = 1 - CGFloat(step) / CGFloat(steps)
                let value = color.platform.withAlphaComponent(alpha * 0.55)
                valid.forEach { lm.addTemporaryAttribute(.backgroundColor, value: value, forCharacterRange: $0) }
                try? await Task.sleep(for: .seconds(duration / Double(steps)))
            }
            valid.forEach { lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: $0) }
        }
        #else
        flashTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let steps = 8
            for step in 0..<steps {
                guard !Task.isCancelled else { break }
                let alpha = 1 - CGFloat(step) / CGFloat(steps)
                let value = color.platform.withAlphaComponent(alpha * 0.55)
                valid.forEach { self.storage.addAttribute(.backgroundColor, value: value, range: $0) }
                try? await Task.sleep(for: .seconds(duration / Double(steps)))
            }
            valid.forEach { self.storage.removeAttribute(.backgroundColor, range: $0) }
        }
        #endif
    }

    /// Scroll a read-only editor without changing its selection (Live Version follows the source
    /// caret only after a completed replacement, never for every streaming chunk).
    func scroll(to location: Int) {
        let point = min(max(location, 0), storage.length)
        textView?.scrollRangeToVisible(NSRange(location: point, length: 0))
    }

    /// VoiceOver's name for the text view: the open note's title.
    var accessibilityTitle = "Note" {
        didSet { applyAccessibilityTitle() }
    }

    private func applyAccessibilityTitle() {
        #if os(macOS)
        textView?.setAccessibilityLabel(accessibilityTitle)
        #else
        textView?.accessibilityLabel = accessibilityTitle
        #endif
    }

    /// The Headings rotor's next heading line from the one starting at `current` (nil: from the
    /// start going forward, the end going back).
    func rotorHeading(from current: Int?, forward: Bool) -> NSRange? {
        let lines = EditorAccessibility.headingLocations(in: storage.string)
            .map { EditorAccessibility.headingLine(at: $0, in: storage.nsString) }
        guard let start = EditorAccessibility.heading(from: current, forward: forward, in: lines.map(\.location)) else { return nil }
        return lines.first { $0.location == start }
    }

    var isEditable = true {
        didSet {
            #if os(iOS)
            textView?.isEditable = isEditable && markupOverlay == nil
            #else
            textView?.isEditable = isEditable
            #endif
        }
    }

    #if os(iOS)
    /// Mark Up on the live editor: the Pencil layer over the text while it is on (`beginMarkup`).
    var markupOverlay: MarkupOverlayCanvas?
    /// The Pencil's tools came up or went (`HandwritingLayer`).
    var onHandwritingToolsShown: ((Bool) -> Void)?
    /// The floating tool picker covers the top bar, or no longer does.
    var onHandwritingPickerCoversTop: ((Bool) -> Void)?
    #endif
    /// The open note's Apple Pencil handwriting (`HandwritingLayer`); nil while there is none to
    /// show (its file not read yet or unreadable, another editor).
    var handwriting: HandwritingLayer?
    /// The writer changed the handwriting (the app saves it).
    var onHandwritingChange: (() -> Void)?
    /// The note's markup, drawn read-only over the text outside Mark Up (`setMarkupInk`); nil
    /// when the note has none.
    var markupInk: HandwritingLayer?
    /// What `markupInk` was made from (the app makes it again only when that changes).
    var markupInkSource: MarkupInkSource?

    /// Full loads so far (tests count them: a streamed reply loads once, then only appends).
    private(set) var loads = 0

    /// Show `text` as a freshly opened sheet: caret at the top, undo history cleared.
    func load(_ text: String, editable: Bool) {
        loads += 1
        #if os(macOS)
        tableScrollbarDrag = nil
        #endif
        selectionBar.dismiss()
        lastSmartEdit = nil
        endTableCellEditing(commit: false)
        rawTableRange = nil
        storage.setRawTable(nil)
        // Another note: the last one's handwriting and markup never show on it (the app reads this one's).
        setHandwriting(nil, editable: false)
        setMarkupInk(nil, source: nil)
        isLoading = true
        defer { isLoading = false }
        storage.load(text)
        isEditable = editable
        #if os(iOS)
        lastEditingCaret = nil
        #endif
        // A new note: the old note's margin notes and conversations are not its own.
        setMarginNotes([], visible: marginsVisible)
        threadRanges = [:]
        selectionEditCount = storage.characterEditCount
        guard let tv = textView else { return }
        resetSelectionToStart()
        #if os(macOS)
        if let editor = tv as? EditorTextView { editor.scrollToStart() } else { tv.scroll(.zero) }
        #else
        (tv as? EditorTextView)?.wantsStart = true
        (tv as? EditorTextView)?.pendingPlace = nil
        tv.setContentOffset(CGPoint(x: 0, y: ((tv as? EditorTextView)?.topRoom ?? 0) - tv.adjustedContentInset.top), animated: false)
        tv.setNeedsLayout()
        #endif
        tv.undoManager?.removeAllActions()
        imageSelectionChanged()
    }

    /// Replace the text after an external change, keeping the caret where it was (clamped).
    func reloadKeepingSelection(_ text: String) {
        selectionBar.dismiss()
        lastSmartEdit = nil
        endTableCellEditing(commit: false)
        rawTableRange = nil
        storage.setRawTable(nil)
        guard let tv = textView else { return load(text, editable: isEditable) }
        let sel = tv.selectedRange
        // Handwriting finds its paragraphs again in the new text by their words.
        let ink = handwriting.map { HandwritingInk.freeze($0.sources, text: storage.string) }
        let markup = markupInk.map { HandwritingInk.freeze($0.sources, text: storage.string) }
        isLoading = true
        storage.load(text)
        isLoading = false
        if let ink { handwriting?.replace(HandwritingInk.thaw(ink, text: text)) }
        if let markup { markupInk?.replace(HandwritingInk.thaw(markup, text: text)) }
        let loc = min(sel.location, storage.length)
        var clamped = NSRange(location: loc, length: min(sel.length, storage.length - loc))
        // The reload re-collapsed every excerpts block: never leave the caret inside one.
        selectionEditCount = storage.characterEditCount
        clamped = HiddenMarkup.snap(clamped, from: clamped, hiddenRuns(near: clamped))
        #if os(macOS)
        tv.setSelectedRange(clamped)
        #else
        tv.selectedRange = clamped
        #endif
        tv.undoManager?.removeAllActions()
    }

    // MARK: Streamed text (a read-only pane following Claude's reply)

    /// A reply streaming into a read-only pane (Analysis, Write It Up, Live Version) only grows:
    /// when `text` extends what is shown, just the new end is added and styled. No reload, so the
    /// reader's scroll position and selection stay, and nothing enters undo or reports an edit.
    /// False (nothing changed) when the editor is editable or `text` does not extend what is shown.
    @discardableResult
    func appendStreamed(_ text: String) -> Bool {
        let shown = storage.length
        let new = text as NSString
        guard !isEditable, new.length >= shown, storage.nsString.isEqual(to: new.substring(to: shown)) else { return false }
        guard new.length > shown else { return true }
        // The text view moves a caret sitting at the end along with text added there; the reader's
        // selection stays exactly where it was instead.
        let kept = selection
        isLoading = true
        defer { isLoading = false }
        storage.beginEditing()
        storage.replaceCharacters(in: NSRange(location: shown, length: 0), with: new.substring(from: shown))
        storage.endEditing()
        selectionEditCount = storage.characterEditCount
        if let tv = textView, selection != kept {
            #if os(macOS)
            tv.setSelectedRange(kept)
            #else
            tv.selectedRange = kept
            #endif
        }
        return true
    }

    /// The streamed reply changed other than by growing (an analysis cleaned up once finished):
    /// appended when it still extends what is shown, else reloaded with the selection (clamped)
    /// and the first visible line kept where they were.
    func showStreamed(_ text: String) {
        guard text != storage.string, !appendStreamed(text) else { return }
        let anchor = viewportAnchor()
        reloadKeepingSelection(text)
        #if os(macOS)
        // The new text's height first (a cleaned analysis is shorter): the room below and the
        // frame fit it before the place is restored, so a later layout cannot clamp the clip.
        if let tv = textView as? EditorTextView, let layout = tv.layoutManager, let container = tv.textContainer {
            layout.ensureLayout(for: container)
            tv.refreshInset()
            tv.sizeToFit()
        }
        #endif
        if let anchor { restoreViewportAnchor(anchor) }
    }

    // MARK: Hidden markup (see HiddenMarkup.swift)

    /// Loading can precede SwiftUI's view creation. Apply the same visible start when the
    /// view attaches, so the first keystroke cannot land before a hidden heading prefix.
    private func resetSelectionToStart() {
        guard let tv = textView else { return }
        let wasLoading = isLoading
        isLoading = true
        defer { isLoading = wasLoading }
        let top = NSRange(location: 0, length: 0)
        let start = HiddenMarkup.snap(top, from: top, hiddenRuns(near: top))
        #if os(macOS)
        tv.setSelectedRange(start)
        #else
        tv.selectedRange = start
        lastSelection = start
        #endif
        resetEmptyParagraphTypingAttributes()
    }

    var selection: NSRange {
        get {
            #if os(macOS)
            textView?.selectedRange() ?? NSRange(location: 0, length: 0)
            #else
            textView?.selectedRange ?? NSRange(location: 0, length: 0)
            #endif
        }
        set {
            // A selection inside a folded excerpts block (e.g. a source quote) opens it first.
            if expandFolds(around: newValue) {
                focusStyled = false
                scheduleSettle(recenter: false)
            }
            #if os(macOS)
            textView?.setSelectedRange(newValue)
            textView?.scrollRangeToVisible(newValue)
            #else
            textView?.selectedRange = newValue
            if (textView as? EditorTextView)?.caretIsVisible(newValue) != true { textView?.scrollRangeToVisible(newValue) }
            #endif
            imageSelectionChanged()
        }
    }

    func hiddenRuns(near range: NSRange) -> [HiddenRun] {
        HiddenMarkup.runs(in: storage, string: storage.nsString, near: range)
    }

    // MARK: Excerpts folding (see MarkdownHighlighter: display only, never saved)

    /// The label line under `point` (text-container coordinates), as a character index.
    func excerptsLabel(atContainerPoint point: CGPoint) -> Int? {
        guard let lm = markdownLayout, let container = lm.textContainers.first, storage.length > 0 else { return nil }
        let query = (lm.outdentMargins && point.x < 0) ? CGPoint(x: 0, y: point.y) : point
        let glyph = lm.glyphIndex(for: query, in: container, fractionOfDistanceThroughGlyph: nil)
        guard glyph < lm.numberOfGlyphs else { return nil }
        var hit = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        if lm.outdentMargins {
            let gutter = theme.editorSize * theme.listIndent
            hit = CGRect(x: hit.minX - gutter, y: hit.minY, width: hit.width + gutter, height: hit.height)
        }
        guard hit.contains(point) else { return nil }
        let index = lm.characterIndexForGlyph(at: glyph)
        return excerptsState(at: index) == nil ? nil : index
    }

    /// Click / tap on a "Supporting excerpts" line: fold or unfold its quotes.
    func toggleExcerpts(atContainerPoint point: CGPoint) -> Bool {
        guard let index = excerptsLabel(atContainerPoint: point) else { return false }
        return toggleExcerpts(at: index)
    }

    /// Fold or unfold the excerpts block whose label line holds `index`. The
    /// selection stays put unless it was inside quotes that just folded.
    func toggleExcerpts(at index: Int) -> Bool {
        guard let state = excerptsState(at: index) else { return false }
        let collapse = state != MarkdownHighlighter.Excerpts.collapsed
        setExcerpts(collapse ? MarkdownHighlighter.Excerpts.collapsed : MarkdownHighlighter.Excerpts.expanded, at: index)
        let sel = selection
        let snappedSel = HiddenMarkup.snap(sel, from: sel, hiddenRuns(near: sel))
        if snappedSel != sel {
            selectionEditCount = storage.characterEditCount
            #if os(macOS)
            textView?.setSelectedRange(snappedSel)
            #else
            textView?.selectedRange = snappedSel
            lastSelection = snappedSel
            #endif
        }
        focusStyled = false
        scheduleSettle(recenter: false)
        return true
    }

    /// The fold state of the label line holding `index` (nil when it isn't a label).
    private func excerptsState(at index: Int) -> String? {
        let ns = storage.nsString
        guard index >= 0, index < ns.length else { return nil }
        let para = ns.paragraphRange(for: NSRange(location: index, length: 0))
        return storage.attribute(.mdExcerpts, at: para.location, effectiveRange: nil) as? String
    }

    private func setExcerpts(_ state: String, at index: Int) {
        let para = storage.nsString.paragraphRange(for: NSRange(location: index, length: 0))
        var label = NSRange(location: 0, length: 0)
        guard storage.attribute(.mdExcerpts, at: para.location, longestEffectiveRange: &label, in: para) != nil else { return }
        storage.restyle(para) { $0.addAttribute(.mdExcerpts, value: state, range: label) }
    }

    /// Unfold any block that strictly contains either end of `range`. True when one opened.
    private func expandFolds(around range: NSRange) -> Bool {
        var opened = false
        for end in [range.location, NSMaxRange(range)] {
            for run in hiddenRuns(near: NSRange(location: end, length: 0)) where run.kind == .folded && run.strictlyContains(end) {
                // A fold starts on its label's line end.
                setExcerpts(MarkdownHighlighter.Excerpts.expanded, at: run.start)
                opened = true
            }
        }
        return opened
    }

    /// Where a user-driven selection change may land (unchanged for typing and loads).
    func snapped(_ new: NSRange, from old: NSRange) -> NSRange {
        let typed = storage.characterEditCount != selectionEditCount
        selectionEditCount = storage.characterEditCount
        guard !typed, !isLoading, !isSettingEditSelection else { return new }
        return HiddenMarkup.snap(new, from: old, hiddenRuns(near: new))
    }

    /// Left/right arrow with a caret: cross hidden markup in one visible step.
    /// Returns false when no markup is involved, so the native move runs.
    func stepCaret(forward: Bool) -> Bool {
        let sel = selection
        guard textView != nil, sel.length == 0 else { return false }
        let ns = storage.nsString
        let target = HiddenMarkup.step(from: sel.location, forward: forward, in: ns, hiddenRuns(near: sel))
        guard target != HiddenMarkup.step(from: sel.location, forward: forward, in: ns, []) else { return false }
        selection = NSRange(location: target, length: 0)
        return true
    }

    /// Backspace / forward delete that never silently eats hidden markup.
    /// Returns false when native deletion is right.
    func deleteAroundHidden(forward: Bool) -> Bool {
        guard let tv = textView, tv.isEditable else { return false }
        let sel = selection
        let ns = storage.nsString
        if !forward, sel.length == 0, let smart = lastSmartEdit,
           smart.editCount == storage.characterEditCount, sel.location == NSMaxRange(smart.range),
           NSMaxRange(smart.range) <= storage.length {
            lastSmartEdit = nil
            replace(smart.range, with: smart.original,
                    selecting: NSRange(location: smart.range.location + (smart.original as NSString).length, length: 0))
            return true
        }
        if !forward, !caretInCodeBlock, let change = ListEditing.backspace(in: ns, selection: sel) {
            apply(change)
            return true
        }
        let runs = hiddenRuns(near: sel)
        let edit: HiddenMarkup.Edit?
        if sel.length > 0 {
            let r = HiddenMarkup.deleteSelection(sel, in: ns, runs)
            edit = r == sel ? nil : HiddenMarkup.Edit(delete: r, caret: r.location)
        } else if forward {
            edit = HiddenMarkup.deleteForward(at: sel.location, in: ns, runs)
        } else {
            edit = HiddenMarkup.deleteBackward(at: sel.location, in: ns, runs)
        }
        guard let edit else { return false }
        replace(edit.delete, with: "", selecting: NSRange(location: edit.caret, length: 0))
        return true
    }

    /// One undoable text change through the text view, then a new selection. `undoName` names
    /// the undo step (Edit › Undo “Enhance”) and keeps later typing out of it.
    func replace(_ range: NSRange, with string: String, selecting sel: NSRange, undoName: String? = nil) {
        guard let tv = textView else { return }
        if range.length > 0 || !string.isEmpty {
            #if os(macOS)
            tv.breakUndoCoalescing()
            #endif
            guard change(range, with: string, in: tv) else { return }
            if let undoName {
                tv.undoManager?.setActionName(undoName)
                #if os(macOS)
                tv.breakUndoCoalescing()
                #endif
            }
        }
        selectionEditCount = storage.characterEditCount
        isSettingEditSelection = true
        selection = sel
        isSettingEditSelection = false
    }

    private func change(_ range: NSRange, with string: String, in tv: PlatformTextView) -> Bool {
        isReplacing = true
        defer { isReplacing = false }
        #if os(macOS)
        guard tv.shouldChangeText(in: range, replacementString: string) else { return false }
        storage.replaceCharacters(in: range, with: string)
        tv.didChangeText()
        #else
        // Off first responder (a table's cell editor has focus, a context action, Claude's or a
        // sync's edit), once the keyboard has loaded UIKit's `replace` applies smart dashes to the
        // note whatever `smartDashesType` says: every `---` became an em dash, a table's
        // delimiter row and a rule included, and the table stopped being one (2026-11-16). Edit
        // the storage then, as the Mac does, with an undo step of its own.
        guard tv.isFirstResponder else {
            replaceInStorage(range, with: string, in: tv)
            return true
        }
        guard let start = tv.position(from: tv.beginningOfDocument, offset: range.location),
              let end = tv.position(from: start, offset: range.length),
              let textRange = tv.textRange(from: start, to: end) else { return false }
        tv.replace(textRange, withText: string)
        #endif
        return true
    }

    #if os(iOS)
    /// `range` replaced in the storage directly, undoable (its inverse registered, so redo works),
    /// reported as an edit like the text view's own.
    private func replaceInStorage(_ range: NSRange, with string: String, in tv: UITextView) {
        let old = storage.nsString.substring(with: range)
        let inserted = NSRange(location: range.location, length: (string as NSString).length)
        tv.undoManager?.registerUndo(withTarget: self) { controller in
            guard let tv = controller.textView, NSMaxRange(inserted) <= controller.storage.length else { return }
            controller.isReplacing = true
            defer { controller.isReplacing = false }
            controller.replaceInStorage(inserted, with: old, in: tv)
        }
        storage.beginEditing()
        storage.replaceCharacters(in: range, with: string)
        storage.endEditing()
        textChanged()
    }
    #endif

    #if os(macOS)
    /// A programmatic insertion that is not the writer's edit (a journal title): its own
    /// undo step named `undoName`, never joined to the writer's typing; no scrolling, and
    /// the first visible line keeps its place on screen when the text grows above it; the
    /// selection stays with its text (shifted when the insertion precedes it). While it
    /// runs `isQuietEdit` is true. False when the text view refused the change.
    @discardableResult
    func insertQuietly(_ string: String, at location: Int, undoName: String) -> Bool {
        guard let tv = textView, tv.isEditable, !string.isEmpty, location >= 0, location <= storage.length else { return false }
        let anchor = viewportAnchor()
        let sel = tv.selectedRange()
        let length = (string as NSString).length
        let range = NSRange(location: location, length: 0)
        isQuietEdit = true
        isReplacing = true
        defer { isQuietEdit = false; isReplacing = false }
        let undo = tv.undoManager
        tv.breakUndoCoalescing()
        undo?.beginUndoGrouping()
        let changed = tv.shouldChangeText(in: range, replacementString: string)
        if changed {
            storage.replaceCharacters(in: range, with: string)
            tv.didChangeText()
            undo?.setActionName(undoName)
        }
        undo?.endUndoGrouping()
        tv.breakUndoCoalescing()
        guard changed else { return false }
        let start = sel.location >= location ? sel.location + length : sel.location
        let spans = sel.location < location && NSMaxRange(sel) > location
        selectionEditCount = storage.characterEditCount
        tv.setSelectedRange(NSRange(location: start, length: sel.length + (spans ? length : 0)))
        if let anchor { restoreViewportAnchor((anchor.index >= location ? anchor.index + length : anchor.index, anchor.offset)) }
        return true
    }
    #endif

    /// Shared viewport position for preserving the visible text across quiet edits.
    private var visibleTop: CGFloat {
        #if os(macOS)
        textView?.enclosingScrollView?.contentView.bounds.minY ?? 0
        #else
        textView?.contentOffset.y ?? 0
        #endif
    }

    /// The character at the top of the viewport and how far below its line's top the viewport starts.
    func viewportAnchor() -> (index: Int, offset: CGFloat)? {
        guard let tv = textView, let lm = markdownLayout, let container = lm.textContainers.first, storage.length > 0 else { return nil }
        let originY = textOriginY(tv)
        let top = max(0, visibleTop - originY)
        lm.ensureLayout(forBoundingRect: CGRect(x: 0, y: top, width: container.size.width, height: 1), in: container)
        let glyph = lm.glyphIndex(for: CGPoint(x: 0, y: top), in: container)
        guard glyph < lm.numberOfGlyphs else { return nil }
        let line = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        return (lm.characterIndexForGlyph(at: glyph), visibleTop - (line.minY + originY))
    }

    /// Scrolls instantly so the viewport's top is again `anchor.offset` below the top of the
    /// line holding character `anchor.index` (at most that line's height into it).
    func restoreViewportAnchor(_ anchor: (index: Int, offset: CGFloat)) {
        guard let tv = textView, let lm = markdownLayout, storage.length > 0 else { return }
        let glyph = lm.glyphIndexForCharacter(at: min(anchor.index, storage.length - 1))
        lm.ensureLayout(forGlyphRange: NSRange(location: 0, length: glyph + 1))
        guard glyph < lm.numberOfGlyphs else { return }
        let line = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let y = line.minY + textOriginY(tv) + min(anchor.offset, line.height)
        guard abs(y - visibleTop) >= 0.5 else { return }
        #if os(macOS)
        guard let scroll = tv.enclosingScrollView else { return }
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scroll.reflectScrolledClipView(clip)
        #else
        tv.setContentOffset(CGPoint(x: tv.contentOffset.x, y: max(y, -tv.adjustedContentInset.top)), animated: false)
        #endif
    }

    /// Where text-container y = 0 sits in the text view.
    private func textOriginY(_ tv: PlatformTextView) -> CGFloat {
        #if os(macOS)
        tv.textContainerOrigin.y
        #else
        tv.textContainerInset.top
        #endif
    }

    // MARK: Text preferences (Settings › Writing › Text, View › Make Text Bigger / Smaller)

    /// The writer's text preferences changed: restyle the note with the new face, size and
    /// spacing (attributes only: no edit, undo step or autosave; selection and folds kept),
    /// move the column and Typewriter insets, and keep the first visible character where it
    /// was on screen; with Typewriter Scrolling holding the caret line it re-centers instead.
    func setTypography(_ typography: TypographyPreferences) {
        guard typography != theme.typography else { return }
        // An open cell's editor holds the old type and frame: close it with its words kept.
        endTableCellEditing(commit: true)
        let recenters = typewriterOwnsScrolling
        let anchor = recenters ? nil : viewportAnchor()
        theme = theme.with(typography)
        if !typography.opticalMargins { opticalMarginsActive = false }
        storage.replaceHighlighter(MarkdownHighlighter(theme: theme, opticalMargins: opticalMarginsActive, isDark: darkAppearanceActive))
        markdownLayout?.theme = theme
        markdownLayout?.outdentMargins = opticalMarginsActive
        guard let tv = textView else { return }
        tv.typingAttributes = storage.highlighter.baseAttributes
        #if os(macOS)
        (tv as? EditorTextView)?.applyTheme(theme)
        #else
        (tv as? EditorTextView)?.theme = theme
        tv.setNeedsLayout()
        #endif
        focusStyled = false
        updateTypewriterInsets()
        #if os(iOS)
        tv.layoutIfNeeded()
        #endif
        if let anchor { restoreViewportAnchor(anchor) }
        if recenters { recenterCaret(animated: false) }
        scheduleSettle(recenter: false)
    }

    /// Several programmatic replacements (ascending, non-overlapping; transcript
    /// spacing) as one undo step named `undoName`, quiet like `insertQuietly`: no scrolling, the
    /// first visible line keeps its place on screen when text above it changes, and the
    /// selection keeps its text, collapsing to an edit's start when it overlaps one. False when
    /// the text view refused the change (nothing is applied then on macOS).
    @discardableResult
    func replaceQuietly(_ edits: [(range: NSRange, replacement: String)], undoName: String) -> Bool {
        guard let tv = textView, tv.isEditable, !edits.isEmpty,
              edits.allSatisfy({ NSMaxRange($0.range) <= storage.length }) else { return false }
        let anchor = viewportAnchor()
        var anchorIndex = anchor?.index ?? 0
        #if os(macOS)
        var sel = tv.selectedRange()
        #else
        var sel = tv.selectedRange
        #endif
        isQuietEdit = true
        isReplacing = true
        defer { isQuietEdit = false; isReplacing = false }
        let undo = tv.undoManager
        #if os(macOS)
        tv.breakUndoCoalescing()
        #endif
        undo?.beginUndoGrouping()
        #if os(macOS)
        let changed = tv.shouldChangeText(inRanges: edits.map { NSValue(range: $0.range) },
                                           replacementStrings: edits.map(\.replacement))
        #else
        let changed = !edits.isEmpty // UITextView: each edit goes through `change`
        #endif
        if changed {
            for edit in edits.reversed() {
                #if os(macOS)
                storage.replaceCharacters(in: edit.range, with: edit.replacement)
                #else
                guard change(edit.range, with: edit.replacement, in: tv) else { continue }
                #endif
                let delta = (edit.replacement as NSString).length - edit.range.length
                if NSMaxRange(edit.range) <= sel.location {
                    sel.location += delta
                } else if edit.range.location < NSMaxRange(sel) {
                    sel = NSRange(location: min(sel.location, edit.range.location), length: 0)
                }
                if NSMaxRange(edit.range) <= anchorIndex { anchorIndex += delta }
                else if edit.range.location < anchorIndex { anchorIndex = edit.range.location }
            }
            #if os(macOS)
            tv.didChangeText()
            #endif
            undo?.setActionName(undoName)
        }
        undo?.endUndoGrouping()
        #if os(macOS)
        tv.breakUndoCoalescing()
        #endif
        guard changed else { return false }
        selectionEditCount = storage.characterEditCount
        let location = min(sel.location, storage.length)
        let kept = NSRange(location: location, length: min(sel.length, storage.length - location))
        #if os(macOS)
        tv.setSelectedRange(kept)
        #else
        tv.selectedRange = kept
        #endif
        if let anchor { restoreViewportAnchor((anchorIndex, anchor.offset)) }
        return true
    }

    /// A keystroke right beside a picture goes on its own paragraph (`NoteImages.typingBeside`),
    /// one undo step; true when it did.
    func typeBesideImage(_ range: NSRange, _ typed: String) -> Bool {
        guard !isLoading, !isReplacing, let tv = textView, tv.isEditable,
              range.length == 0, range.location <= storage.length else { return false }
        // The paragraphs touching the caret (the one it ends and the one it starts).
        let ns = storage.nsString
        let around = ns.paragraphRange(for: NSRange(location: max(0, range.location - 1), length: min(1, ns.length)))
            .union(ns.paragraphRange(for: NSRange(location: range.location, length: 0)))
        guard let edit = NoteImages.typingBeside(images: storage.imageRanges(in: around), caret: range, typed: typed) else { return false }
        replace(edit.range, with: edit.replacement, selecting: NSRange(location: edit.caret, length: 0))
        return true
    }

    /// Markdown-safe smart quotes, em dashes and ellipses while typing (`SmartPunctuation`).
    /// Skipped in code blocks, inline code, links, pipe tables and line-leading rules; an
    /// immediate Backspace reverts to the raw ASCII punctuation.
    func applySmartPunctuation(_ range: NSRange, _ typed: String) -> Bool {
        guard theme.typography.smartPunctuation, !isLoading, !isReplacing, let tv = textView, tv.isEditable,
              range.length == 0, range.location <= storage.length else { return false }
        guard let edit = SmartPunctuation.edit(for: typed, at: range, in: storage.nsString, inCodeBlock: caretInCodeBlock) else {
            return false
        }
        let inserted = NSRange(location: edit.range.location, length: (edit.replacement as NSString).length)
        replace(edit.range, with: edit.replacement, selecting: NSRange(location: NSMaxRange(inserted), length: 0))
        lastSmartEdit = (inserted, edit.undoOriginal, storage.characterEditCount)
        return true
    }

    /// Insert text at the caret (replacing any selection), caret after it.
    func insertAtCaret(_ text: String) {
        guard textView?.isEditable == true else { return }
        let sel = selection
        replace(sel, with: text, selecting: NSRange(location: sel.location + (text as NSString).length, length: 0))
    }

    // MARK: Images (NoteImages.swift)

    /// The folder the note's relative image links resolve against (the open note's own folder).
    var imageFolder: URL? {
        get { storage.images.folder }
        set { storage.images.folder = newValue }
    }
    /// Tests stand in for Quick Look (never shown in tests).
    var onQuickLook: ((URL) -> Void)?
    /// The selection a picture was last drawn for (a selected picture is tinted).
    private var drawnSelection = NSRange(location: 0, length: 0)

    /// The pane's left margin a wide table keeps clear (`EditorTables.leadingReserve`): the project
    /// rail's while it shows beside this editor (`AppModel.detailTableReserve`), else 0. A change
    /// relays the tables out at once, with no edit (the columns shown or hidden, Focus, a resize).
    var tableLeadingReserve: CGFloat {
        get { storage.tables.leadingReserve }
        set {
            guard abs(newValue - storage.tables.leadingReserve) >= 0.5 else { return }
            storage.tables.leadingReserve = newValue
            // The room follows in the view's inset pass (`tableRoom`; a table typed later gets it
            // too); the grids move either way.
            (textView as? EditorTextView)?.refreshInset()
            guard storage.tables.hasTables else { return }
            redrawTables(in: NSRange(location: 0, length: storage.length))
            repositionTableCellEditor()
        }
    }

    /// `storage.tables.availableWidth` for a note's pane `width` wide with a text column `column`
    /// wide (`EditorTables.room`); a pane's result keeps its tables to its column.
    func tableRoom(paneWidth width: CGFloat, column: CGFloat) -> CGFloat {
        sidePadding != nil ? column : EditorTables.room(paneWidth: width, column: column, reserve: tableLeadingReserve, theme: theme)
    }

    /// Tables use the whole view between its gutters, even when the prose measure stays fixed.
    func columnWidthChanged(_ width: CGFloat, tableAvailableWidth: CGFloat) {
        guard width >= 40 else { return }
        let imagesChanged = abs(width - storage.images.columnWidth) >= 0.5
        let tablesChanged = abs(tableAvailableWidth - storage.tables.availableWidth) >= 0.5
        guard imagesChanged || tablesChanged else { return }
        if imagesChanged {
            storage.images.columnWidth = width
            if storage.restyleImages() { focusStyled = false }
        }
        if tablesChanged {
            storage.tables.availableWidth = tableAvailableWidth
            if storage.restyleTables() { focusStyled = false }
        }
        repositionTableCellEditor()
    }

    /// Outdents top-level list markers, ordered numbers, fold chevrons and plain blockquote rules
    /// into the left margin when the pane has comfortable breathing room outside the text column.
    func updateOpticalMargins(columnLeft: CGFloat) {
        let clearLeft = columnLeft - tableLeadingReserve
        let active = theme.typography.opticalMargins
            && sidePadding == nil
            && clearLeft >= theme.opticalMarginThreshold
        guard active != opticalMarginsActive else { return }
        opticalMarginsActive = active
        markdownLayout?.outdentMargins = active
        if storage.highlighter.opticalMargins != active {
            storage.replaceHighlighter(MarkdownHighlighter(theme: theme, opticalMargins: active, isDark: darkAppearanceActive))
            focusStyled = false
            textView?.typingAttributes = storage.highlighter.baseAttributes
        }
        #if os(macOS)
        textView?.needsDisplay = true
        #else
        textView?.setNeedsDisplay()
        #endif
    }

    /// Re-applies dark-mode optical prose tracking when the view's appearance switches.
    func updateAppearance(dark: Bool) {
        guard dark != darkAppearanceActive else { return }
        darkAppearanceActive = dark
        if storage.highlighter.isDark != dark {
            storage.replaceHighlighter(MarkdownHighlighter(theme: theme, opticalMargins: opticalMarginsActive, isDark: dark))
            focusStyled = false
            textView?.typingAttributes = storage.highlighter.baseAttributes
        }
    }

    /// A thumbnail finished decoding (redraw the pictures) or a remote picture arrived (restyle).
    private func imagesLoaded(needsLayout: Bool) {
        if needsLayout {
            if storage.restyleImages() { focusStyled = false }
            return
        }
        guard let lm = markdownLayout else { return }
        for range in storage.imageRanges() { lm.invalidateDisplay(forCharacterRange: range) }
    }

    /// Keeps the layout manager's selection current; a picture the old or new selection covers redraws.
    func imageSelectionChanged() {
        guard let lm = markdownLayout else { return }
        let new = selection
        let old = drawnSelection
        drawnSelection = new
        lm.selectedRange = new
        for range in [old, new] where range.length > 0 {
            for image in storage.imageRanges(in: range) { lm.invalidateDisplay(forCharacterRange: image) }
            // A table's selected rows are filled across its grid, past the column (2026-11-12).
            if old != new { redrawTables(in: range) }
        }
    }

    /// The image paragraph whose picture is under `point` (text-container coordinates).
    func image(atContainerPoint point: CGPoint) -> (range: NSRange, block: ImageBlock)? {
        guard let lm = markdownLayout, let container = lm.textContainers.first, storage.length > 0,
              storage.nsString.range(of: "![").location != NSNotFound else { return nil }
        let glyph = lm.glyphIndex(for: point, in: container)
        guard glyph < lm.numberOfGlyphs else { return nil }
        let para = storage.nsString.paragraphRange(for: NSRange(location: lm.characterIndexForGlyph(at: glyph), length: 0))
        guard let whole = lm.imageRange(at: para.location),
              let block = storage.attribute(.mdImage, at: whole.location, effectiveRange: nil) as? ImageBlock,
              let rect = lm.imageRect(for: whole, block: block), rect.contains(point) else { return nil }
        return (whole, block)
    }

    /// A click on a picture selects it whole (Delete then removes its line); a double-click (iOS:
    /// a tap on the selected picture) opens it in Quick Look. True when `point` was on a picture.
    func clickImage(atContainerPoint point: CGPoint, open: Bool) -> Bool {
        guard let hit = image(atContainerPoint: point) else { return false }
        if open || selection == hit.range { quickLook(hit.block) }
        if selection != hit.range {
            selectionEditCount = storage.characterEditCount
            selection = hit.range
        }
        return true
    }

    /// Quick Look (Mac: the panel) / a full-screen preview (iOS) of a picture file.
    func quickLook(_ block: ImageBlock) {
        guard block.kind == .image, let url = block.url, url.isFileURL else { return }
        if let onQuickLook { return onQuickLook(url) }
        #if os(macOS)
        (textView as? EditorTextView)?.showQuickLook(url)
        #else
        presentPreview(url)
        #endif
    }
    /// Saves pasted or dropped pictures (as they arrived; size check and formats are the saver's)
    /// beside the note and returns their file names; nil or empty when refused (nothing goes in).
    var saveImages: ((_ images: [IncomingImage]) -> [String]?)?

    /// Pictures pasted or dropped at `range` (the selection when nil): each saved file becomes an
    /// image paragraph, all in one undo step named `undoName` ("Paste Image" / "Drop Image").
    /// False when this editor takes no pictures (read-only, or no saver), so the native paste or
    /// drop runs; true otherwise, also when the saver refused them (quietly, or with its own message).
    @discardableResult
    func insertImages(_ images: [IncomingImage], at range: NSRange? = nil, undoName: String) -> Bool {
        guard !images.isEmpty, let tv = textView, tv.isEditable, let saveImages else { return false }
        guard let names = saveImages(images), !names.isEmpty else { return true }
        let target = range.map { NSRange(location: min($0.location, storage.length), length: 0) } ?? selection
        let edit = NoteImages.insertion(of: names.map(NoteImages.markdown(forFile:)), in: storage.nsString, replacing: target)
        replace(edit.range, with: edit.replacement, selecting: NSRange(location: edit.caret, length: 0), undoName: undoName)
        return true
    }

    // MARK: Formatting (Format menu, see MarkdownFormat.swift)

    /// Formatting applies only while the writer is in the text.
    var canFormat: Bool {
        guard let tv = textView, tv.isEditable else { return false }
        #if os(macOS)
        return tv.window?.firstResponder === tv
        #else
        return tv.isFirstResponder
        #endif
    }

    private func apply(_ change: MarkdownFormat.Change) {
        replace(change.range, with: change.replacement, selecting: change.selection)
    }

    func toggleInline(_ marker: String) {
        guard canFormat, MarkdownFormat.pairs.contains(marker) else { return }
        apply(MarkdownFormat.toggleInline(marker, in: storage.nsString, selection: selection))
    }

    func setHeading(_ level: Int) {
        guard canFormat else { return }
        apply(MarkdownFormat.setHeading(level, in: storage.nsString, selection: selection))
    }

    func toggleList(_ kind: MarkdownFormat.ListKind) {
        guard canFormat else { return }
        apply(MarkdownFormat.toggleList(kind, in: storage.nsString, selection: selection))
    }

    func linkSelection(clipboard: String?) {
        guard canFormat else { return }
        apply(MarkdownFormat.selectionLink(clipboard: clipboard, in: storage.nsString, selection: selection))
    }

    /// Removes the link around the selection; false when there is none.
    func unlink() -> Bool {
        guard canFormat, let change = MarkdownFormat.unlink(in: storage.nsString, selection: selection) else { return false }
        apply(change)
        return true
    }

    func link(_ url: String) {
        guard textView?.isEditable == true else { return }
        apply(MarkdownFormat.link(url, in: storage.nsString, selection: selection))
    }

    // MARK: Lists (see ListEditing.swift)

    private var caretInCodeBlock: Bool {
        let loc = min(selection.location, max(0, storage.length - 1))
        guard storage.length > 0 else { return false }
        return storage.attribute(.mdBlock, at: loc, effectiveRange: nil) as? String == MarkdownHighlighter.Block.code
    }

    /// Return: continue or end a list; at the start of a heading's text, move the heading down.
    /// False = insert a plain newline.
    func insertNewlineInList() -> Bool {
        guard textView?.isEditable == true, !caretInCodeBlock,
              let change = ListEditing.newline(in: storage.nsString, selection: selection)
                ?? MarkdownFormat.newlineBeforeHeading(in: storage.nsString, selection: selection) else { return false }
        apply(change)
        return true
    }

    /// Tab / Shift-Tab on a list item: nest or un-nest it. False = native Tab.
    func indentList(outdent: Bool) -> Bool {
        guard textView?.isEditable == true, !caretInCodeBlock,
              let change = ListEditing.indent(in: storage.nsString, selection: selection, outdent: outdent) else { return false }
        apply(change)
        return true
    }

    func focus() {
        wantsFocus = true
        applyFocus()
    }

    #if os(iOS)
    /// Edit starts where this note last stopped editing, or at the end of the text currently
    /// visible in the viewport. UIKit then owns the keyboard and first-responder transition.
    func beginEditing() {
        guard let tv = textView, tv.isEditable else { return }
        let visible = tv.bounds.offsetBy(dx: -tv.textContainerInset.left, dy: -tv.textContainerInset.top)
        let glyphs = tv.layoutManager.glyphRange(forBoundingRect: visible, in: tv.textContainer)
        let characters = tv.layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let location = EditorFocusTarget.location(lastCaret: lastEditingCaret,
                                                  visibleRange: characters, textLength: storage.length)
        tv.selectedRange = NSRange(location: location, length: 0)
        lastSelection = tv.selectedRange
        tv.scrollRangeToVisible(tv.selectedRange)
        tv.becomeFirstResponder()
    }

    func endEditing() {
        // Done while a table cell has the keyboard: the cell closes with its words kept.
        endTableCellEditing(commit: true)
        textView?.resignFirstResponder()
    }

    /// A table cell's editor took or gave up the keyboard: the note is still being edited while
    /// it has it (the toolbar showed Edit, not Done, while typing in a cell).
    func tableCellFocusChanged() {
        onFirstResponderChange?(textView?.isFirstResponder == true || tableEditing?.editor.isFirstResponder == true)
    }
    #endif

    fileprivate func applyFocus() {
        guard wantsFocus, let tv = textView, tv.window != nil, isEditable else { return }
        #if os(iOS)
        guard markupOverlay == nil else { return }
        #endif
        wantsFocus = false
        #if os(macOS)
        tv.window?.makeFirstResponder(tv)
        #else
        tv.becomeFirstResponder()
        #endif
    }

    /// A blank writing paragraph starts with body attributes, including after a heading
    /// insertion, deletion, or selection move; right after a heading's hidden `# ` typing is in
    /// the heading's font. Only typing state changes here, never layout.
    private func resetEmptyParagraphTypingAttributes() {
        let caret = selection
        let highlighter = storage.highlighter
        guard let tv = textView, caret.length == 0,
              let attributes = highlighter.bodyTypingAttributes(at: caret.location, in: storage, string: storage.nsString)
                ?? highlighter.headingTypingAttributes(at: caret.location, in: storage, string: storage.nsString) else { return }
        #if os(macOS)
        guard !tv.hasMarkedText() else { return }
        #else
        guard tv.markedTextRange == nil else { return }
        #endif
        tv.typingAttributes = attributes
    }

    /// TextKit 1 stack: storage -> MarkdownLayoutManager -> container -> text view.
    /// The layout manager joins the storage only in `attachStorage`, after the view
    /// is configured and inside its scroll view: configuring a view whose storage
    /// already holds a long note (restored behind the lock screen) would otherwise
    /// lay the whole note out, once per property set.
    private func makeContainer() -> NSTextContainer {
        let lm = MarkdownLayoutManager(theme: theme)
        lm.outdentMargins = opticalMarginsActive
        pendingLayoutManager = lm
        let container = NSTextContainer(size: CGSize(width: theme.editorMeasure, height: .greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        lm.addTextContainer(container)
        return container
    }

    /// A storage can feed only one view here, so an older view is detached.
    private func attachStorage(_ tv: PlatformTextView) {
        for lm in storage.layoutManagers { storage.removeLayoutManager(lm) }
        if let lm = pendingLayoutManager { storage.addLayoutManager(lm) }
        pendingLayoutManager = nil
    }

    #if os(macOS)
    func makeScrollView() -> NSScrollView {
        selectionBar.detach()
        let tv = EditorTextView(frame: .zero, textContainer: makeContainer())
        tv.controller = self
        tv.theme = theme
        tv.delegate = self
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.isContinuousSpellCheckingEnabled = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.smartInsertDeleteEnabled = false
        tv.drawsBackground = true
        tv.backgroundColor = theme.editorBg.platform
        tv.insertionPointColor = theme.editorCaret.platform
        tv.selectedTextAttributes = [.backgroundColor: theme.editorSelection.platform]
        tv.typingAttributes = storage.highlighter.baseAttributes
        tv.isEditable = isEditable

        let scroll = EditorScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = theme.editorBg.platform
        scroll.documentView = tv
        attachStorage(tv)
        textView = tv
        resetSelectionToStart()
        tv.marginColumn = marginsVisible
        let overlay = MarginOverlayView(frame: tv.bounds)
        overlay.isHidden = true
        tv.addSubview(overlay)
        marginOverlay = overlay
        markdownLayout?.onLayoutCompleted = { [weak self] in
            MainActor.assumeIsolated {
                self?.scheduleMarginLayout()
                self?.handwriting?.layoutCompleted()
                self?.markupInk?.layoutCompleted()
            }
        }
        storage.images.onLoaded = { [weak self] layout in MainActor.assumeIsolated { self?.imagesLoaded(needsLayout: layout) } }
        storage.onReplace = { [weak self] range, length in
            MainActor.assumeIsolated {
                self?.marginTextReplaced(range, length: length)
                self?.handwriting?.textReplaced(range, length: length, total: self?.storage.length ?? 0)
                self?.markupInk?.textReplaced(range, length: length, total: self?.storage.length ?? 0)
            }
        }
        applyAccessibilityTitle()
        tv.setAccessibilityCustomRotors([NSAccessibilityCustomRotor(rotorType: .heading, itemSearchDelegate: self)])
        applyTypewriter()
        handwriting?.follow(tv)
        markupInk?.follow(tv)
        return scroll
    }
    #else
    /// Where a live text view is: its selection, the text at the top of its viewport and the
    /// keyboard. SwiftUI makes a new view on the same storage when the shell swaps (an iPhone
    /// Duo folding or unfolding); the new view takes this place instead of the note's start.
    struct ViewPlace: Equatable {
        var selection: NSRange
        /// The character on the viewport's top line, and how far below that line's top the viewport starts.
        var topCharacter: Int
        var topOffset: CGFloat
        var focused: Bool
    }

    /// The place of the view showing the storage now (call before another view takes the storage).
    func place(of tv: UITextView) -> ViewPlace {
        // Not laid out in a window yet: still the place it was given.
        if var pending = (tv as? EditorTextView)?.pendingPlace {
            pending.selection = tv.selectedRange
            return pending
        }
        let top = tv.contentOffset.y + tv.adjustedContentInset.top - tv.textContainerInset.top
        var character = 0, offset = top
        if storage.length > 0 {
            let lm = tv.layoutManager
            let glyph = lm.glyphIndex(for: CGPoint(x: 0, y: max(0, top)), in: tv.textContainer)
            character = lm.characterIndexForGlyph(at: glyph)
            offset = top - lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
        }
        return ViewPlace(selection: tv.selectedRange, topCharacter: character, topOffset: offset, focused: tv.isFirstResponder)
    }

    func makeTextView() -> UITextView {
        // Replacing a view on screen (or one still waiting to take its place): a shell swap, not a
        // note pushed again after Back. A `load` since then already reset it to the start.
        let carried = textView.flatMap { $0.window != nil || ($0 as? EditorTextView)?.pendingPlace != nil ? place(of: $0) : nil }
        selectionBar.detach()
        let tv = EditorTextView(frame: .zero, textContainer: makeContainer())
        tv.controller = self
        tv.theme = theme
        tv.delegate = self
        tv.backgroundColor = theme.editorBg.platform
        tv.tintColor = theme.editorCaret.platform
        tv.isFindInteractionEnabled = true
        tv.spellCheckingType = .yes
        tv.smartQuotesType = .no
        tv.smartDashesType = .no
        tv.smartInsertDeleteType = .no
        tv.alwaysBounceVertical = true
        tv.keyboardDismissMode = .interactive
        tv.typingAttributes = storage.highlighter.baseAttributes
        tv.isEditable = isEditable && markupOverlay == nil
        if markupOverlay != nil { tv.isSelectable = false }
        tv.textDropDelegate = self
        tv.installTableAssistant()
        let tapGuard = ExcerptsTapGuard()
        tapGuard.controller = self
        let tap = UITapGestureRecognizer(target: self, action: #selector(excerptsTapped(_:)))
        tap.delegate = tapGuard
        tv.addGestureRecognizer(tap)
        let imageGuard = ImageTapGuard()
        imageGuard.controller = self
        let imageTap = UITapGestureRecognizer(target: self, action: #selector(imageTapped(_:)))
        imageTap.delegate = imageGuard
        tv.addGestureRecognizer(imageTap)
        let tableGuard = TableTapGuard()
        tableGuard.controller = self
        let tableTap = UITapGestureRecognizer(target: self, action: #selector(tableTapped(_:)))
        tableTap.delegate = tableGuard
        tv.addGestureRecognizer(tableTap)
        let panGuard = TablePanGuard()
        panGuard.controller = self
        let tablePan = UIPanGestureRecognizer(target: self, action: #selector(tablePanned(_:)))
        tablePan.delegate = panGuard
        tablePan.cancelsTouchesInView = false
        tv.addGestureRecognizer(tablePan)
        let context = TableContextMenuDelegate()
        context.controller = self
        tv.addInteraction(UIContextMenuInteraction(delegate: context))
        // Claude's margin notes: the column's place and the boxes, per view (`MarginOverlay.swift`).
        tv.marginColumn = marginsVisible
        tv.addSubview(tv.marginOverlay)
        let marginTap = installMarginTap(on: tv)
        // Each view holds its own (delegates are weak): an older view SwiftUI keeps stays whole.
        tv.helpers = [tapGuard, imageGuard, tableGuard, panGuard, context, marginTap,
                      ListSwipeInteraction(controller: self, textView: tv), TaskCheckInteraction(controller: self, textView: tv)]
        storage.images.onLoaded = { [weak self] layout in MainActor.assumeIsolated { self?.imagesLoaded(needsLayout: layout) } }
        attachStorage(tv)
        markdownLayout?.onLayoutCompleted = { [weak self] in
            MainActor.assumeIsolated {
                self?.scheduleMarginLayout()
                self?.handwriting?.layoutCompleted()
                self?.markupInk?.layoutCompleted()
            }
        }
        storage.onReplace = { [weak self] range, length in
            MainActor.assumeIsolated {
                self?.marginTextReplaced(range, length: length)
                self?.handwriting?.textReplaced(range, length: length, total: self?.storage.length ?? 0)
                self?.markupInk?.textReplaced(range, length: length, total: self?.storage.length ?? 0)
            }
        }
        textView = tv
        madeViews.removeAll { $0.view == nil }
        madeViews.append(WeakTextView(view: tv))
        if let carried { take(carried, in: tv) } else { resetSelectionToStart() }
        applyAccessibilityTitle()
        tv.accessibilityCustomRotors = [headingsRotor(tv)]
        // Live Dynamic Type: restyle with fonts at the new text size.
        if contentSizeObserver == nil {
            contentSizeObserver = NotificationCenter.default.addObserver(
                forName: UIContentSizeCategory.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.contentSizeDidChange() }
            }
            boldTextObserver = NotificationCenter.default.addObserver(
                forName: UIAccessibility.boldTextStatusDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.applyBoldText(UIAccessibility.isBoldTextEnabled) }
            }
        }
        applyBoldText(UIAccessibility.isBoldTextEnabled)
        applyTypewriter()
        // Marking up: the Pencil layer moves to the new view (a shell swap as the Duo folds).
        markupOverlayFollowsView()
        return tv
    }

    /// The new view continues where the replaced one was: the same selection (clamped and snapped
    /// as a reload's), the same text at the top once it has laid out with its insets, and the
    /// keyboard once it is in a window.
    private func take(_ place: ViewPlace, in tv: EditorTextView) {
        let wasLoading = isLoading
        isLoading = true
        defer { isLoading = wasLoading }
        let location = min(place.selection.location, storage.length)
        var range = NSRange(location: location, length: min(place.selection.length, storage.length - location))
        range = HiddenMarkup.snap(range, from: range, hiddenRuns(near: range))
        tv.selectedRange = range
        lastSelection = range
        resetEmptyParagraphTypingAttributes()
        tv.pendingPlace = place
        if place.focused { wantsFocus = true }
    }

    /// SwiftUI dismantled a view. A shell swap can make a view and drop it at once while an earlier
    /// one stays on screen: the storage, place and keyboard go back to the newest view left.
    func textViewDismantled(_ tv: EditorTextView) {
        madeViews.removeAll { $0.view == nil || $0.view === tv }
        guard textView === tv else { return }
        selectionBar.detach()
        guard let successor = madeViews.last?.view else { return }
        let place = place(of: tv)
        for lm in storage.layoutManagers { storage.removeLayoutManager(lm) }
        storage.addLayoutManager(successor.layoutManager)
        textView = successor
        take(place, in: successor)
        markupOverlayFollowsView()
        successor.setNeedsLayout()
        // Off SwiftUI's update: the keyboard moving synchronously inside a dismantle re-renders
        // roots mid-update (a one-off environment assertion on the iPhone Duo Simulator).
        DispatchQueue.main.async { [weak self] in self?.applyFocus() }
    }
    #endif
}

extension NSLayoutManager {
    /// The caret's vertical span at character `index`, in text-container coordinates: from the
    /// line's baseline minus the ascender to the baseline minus the descender of the font at the
    /// caret (the visible character before it on its line, else the next one, else the empty
    /// paragraph's own font, else `typingFont`). Spacing before the paragraph and line-height
    /// padding stay outside it. Nil when nothing is laid out there.
    func caretSpan(at index: Int, typingFont: PlatformFont?, typingParagraph: NSParagraphStyle?) -> (top: CGFloat, height: CGFloat)? {
        guard let storage = textStorage else { return nil }
        let text = storage.uncopiedString
        let length = text.length
        let index = min(max(index, 0), length)
        func breaks(_ i: Int) -> Bool {
            let c = text.character(at: i)
            return c == 0x0A || c == 0x0D || c == 0x2028 || c == 0x2029
        }
        func visibleFont(_ i: Int) -> PlatformFont? {
            storage.attribute(.mdHidden, at: i, effectiveRange: nil) == nil ? storage.attribute(.font, at: i, effectiveRange: nil) as? PlatformFont : nil
        }
        var font: PlatformFont?
        var i = index - 1
        while font == nil, i >= 0, !breaks(i) { font = visibleFont(i); i -= 1 }
        i = index
        while font == nil, i < length, !breaks(i) { font = visibleFont(i); i += 1 }
        if font == nil, index < length { font = storage.attribute(.font, at: index, effectiveRange: nil) as? PlatformFont }
        guard let font = font ?? typingFont else { return nil }
        let height = font.ascender - font.descender
        // The glyph that carries the caret's line: the one after it, at a line end the one
        // before it, on an empty paragraph its line break.
        let char: Int
        if index < length && !breaks(index) { char = index }
        else if index > 0 && !breaks(index - 1) { char = index - 1 }
        else if index < length { char = index }
        else {
            // The empty last line: AppKit's extra line fragment, below the spacing before it.
            let extra = extraLineFragmentRect
            guard !extra.isEmpty else { return nil }
            return (extra.minY + (typingParagraph?.paragraphSpacingBefore ?? 0), height)
        }
        let glyph = glyphIndexForCharacter(at: char)
        guard glyph < numberOfGlyphs else { return nil }
        if breaks(char) {
            // A paragraph containing only its terminator has no text glyph baseline.
            // The control glyph's location is not the top of the text that will be typed
            // here. Use this paragraph's used fragment, which excludes space before it,
            // just as the extra empty fragment above does.
            let used = lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            return (used.minY, height)
        }
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let baseline = line.minY + location(forGlyphAt: glyph).y
        return (baseline - font.ascender, height)
    }
}

#if os(iOS)
extension EditorController {
    /// The tap point in text-container coordinates.
    func containerPoint(_ g: UIGestureRecognizer, in tv: UITextView) -> CGPoint {
        let p = g.location(in: tv)
        return CGPoint(x: p.x - tv.textContainerInset.left, y: p.y - tv.textContainerInset.top)
    }

    @objc fileprivate func excerptsTapped(_ g: UITapGestureRecognizer) {
        guard g.state == .ended, let tv = textView else { return }
        _ = toggleExcerpts(atContainerPoint: containerPoint(g, in: tv))
    }

    @objc fileprivate func imageTapped(_ g: UITapGestureRecognizer) {
        guard g.state == .ended, let tv = textView else { return }
        _ = clickImage(atContainerPoint: containerPoint(g, in: tv), open: false)
    }

    @objc fileprivate func tableTapped(_ g: UITapGestureRecognizer) {
        guard g.state == .ended, let tv = textView else { return }
        _ = beginTableCellEditing(atContainerPoint: containerPoint(g, in: tv))
    }

    @objc fileprivate func tablePanned(_ g: UIPanGestureRecognizer) {
        guard let tv = textView, let manager = markdownLayout else { return }
        switch g.state {
        case .began:
            tablePanHit = manager.tableCell(at: containerPoint(g, in: tv))
        case .changed:
            guard let hit = tablePanHit else { return }
            let delta = -g.translation(in: tv).x
            g.setTranslation(.zero, in: tv)
            if storage.tables.scroll(hit.block, by: delta) {
                manager.invalidateDisplay(forCharacterRange: hit.range)
                repositionTableCellEditor(reveal: false)
            }
        default:
            tablePanHit = nil
        }
    }

    /// The picture full screen (`QLPreviewController`), over whatever is presented.
    func presentPreview(_ url: URL) {
        guard var top = textView?.window?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        let source = ImagePreviewSource(url: url)
        previewSource = source
        let preview = QLPreviewController()
        preview.dataSource = source
        top.present(preview, animated: true)
    }
}

/// One picture for `QLPreviewController`.
final class ImagePreviewSource: NSObject, QLPreviewControllerDataSource {
    let url: URL
    init(url: URL) { self.url = url }
    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem { url as NSURL }
}

/// Lets the picture tap through only over a picture, and makes the text view's own taps wait
/// for it (so selecting a picture never also moves the caret).
@MainActor
final class ImageTapGuard: NSObject, UIGestureRecognizerDelegate {
    weak var controller: EditorController?

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard let c = controller, let tv = g.view as? UITextView else { return false }
        return c.image(atContainerPoint: c.containerPoint(g, in: tv)) != nil
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other is UITapGestureRecognizer
    }
}

@MainActor
final class TableTapGuard: NSObject, UIGestureRecognizerDelegate {
    weak var controller: EditorController?

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let editor = controller?.tableEditing?.editor, let touched = touch.view else { return true }
        return !touched.isDescendant(of: editor)
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard let controller, let view = g.view as? UITextView else { return false }
        return controller.markdownLayout?.tableCell(at: controller.containerPoint(g, in: view)) != nil
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other is UITapGestureRecognizer
    }
}

@MainActor
final class TablePanGuard: NSObject, UIGestureRecognizerDelegate {
    weak var controller: EditorController?

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let pan = gesture as? UIPanGestureRecognizer, let controller,
              let view = gesture.view as? UITextView,
              abs(pan.velocity(in: view).x) > abs(pan.velocity(in: view).y) else { return false }
        return controller.markdownLayout?.tableCell(at: controller.containerPoint(gesture, in: view)) != nil
    }
}

@MainActor
final class TableContextMenuDelegate: NSObject, UIContextMenuInteractionDelegate {
    weak var controller: EditorController?

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let controller, let view = interaction.view as? UITextView,
              let hit = controller.markdownLayout?.tableCell(at: CGPoint(
                x: location.x - view.textContainerInset.left,
                y: location.y - view.textContainerInset.top
              )) else { return nil }
        // Highlight / Remove Highlight and Add to… first (2026-11-12), on the selection when it takes
        // in the table, else on the whole table.
        controller.selection = controller.selectionForBlockMenu(hit.range)
        let ours = controller.highlightMenuActions(includeOpenLink: false)
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak controller] _ in
            func action(_ title: String, _ command: TableCommand, attributes: UIMenuElement.Attributes = []) -> UIAction {
                UIAction(title: title, attributes: attributes) { [weak controller] _ in
                    Task { @MainActor in controller?.performTableCommand(command, hit: hit) }
                }
            }
            let row = UIMenu(title: "Row", children: [
                action("Insert Above", .insertRowAbove), action("Insert Below", .insertRowBelow),
                action("Delete Row", .deleteRow, attributes: hit.row == 0 ? .disabled : .destructive),
            ])
            let column = UIMenu(title: "Column", children: [
                action("Insert Left", .insertColumnLeft), action("Insert Right", .insertColumnRight),
                action("Delete Column", .deleteColumn,
                       attributes: hit.block.table.columnCount > 2 ? .destructive : [.disabled, .destructive]),
            ])
            let align = UIMenu(title: "Align", children: [
                action("Left", .alignLeft), action("Center", .alignCenter), action("Right", .alignRight),
            ])
            return UIMenu(children: (ours.isEmpty ? [] : [UIMenu(options: .displayInline, children: ours)]) + [row, column, align,
                action("Copy as Markdown", .copyMarkdown), action("Edit as Markdown", .editMarkdown),
                action("Delete Table", .deleteTable, attributes: .destructive),
            ])
        }
    }
}

/// Lets the excerpts tap through only over a label line, and makes the text
/// view's own taps wait for it (so a toggle never also moves the caret). A
/// separate object: `UIScrollView` is already its own pan recognizer's delegate.
@MainActor
final class ExcerptsTapGuard: NSObject, UIGestureRecognizerDelegate {
    weak var controller: EditorController?

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard let c = controller, let tv = g.view as? UITextView else { return false }
        return c.excerptsLabel(atContainerPoint: c.containerPoint(g, in: tv)) != nil
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other is UITapGestureRecognizer
    }
}
#endif

#if os(macOS)
extension EditorController: NSTextViewDelegate {
    func textDidChange(_ notification: Notification) {
        textChanged()
    }

    func textView(_ textView: NSTextView, willChangeSelectionFromCharacterRange oldSelectedCharRange: NSRange,
                  toCharacterRange newSelectedCharRange: NSRange) -> NSRange {
        snapped(newSelectedCharRange, from: oldSelectedCharRange)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        markingMayHaveEnded()
        resetEmptyParagraphTypingAttributes()
        selectionBar.selectionChanged()
        tableSelectionChanged()
        imageSelectionChanged()
        // A quiet edit never re-centers Typewriter: the writer did not move.
        typewriterSelectionChanged(keyboard: !isQuietEdit && (textView as? EditorTextView)?.isMouseSelecting != true)
        onSelectionChange?()
    }
}

/// NSTextView that keeps the text column at `editorMeasure`, centered, with the
/// theme's padding on narrow windows.
final class EditorTextView: NSTextView {
    weak var controller: EditorController?
    /// Where this view's own copy and paste go: the system clipboard. Tests give it a private one,
    /// so a test run never replaces what the owner has copied (2026-11-24).
    var clipboard = NSPasteboard.general
    override var undoManager: UndoManager? { controller?.ownUndoManager ?? super.undoManager }
    var theme = Theme.standard
    /// True inside a click or drag: those selection changes never scroll (Typewriter).
    private(set) var isMouseSelecting = false
    /// Typewriter Scrolling's larger top / bottom space (nil = the normal padding).
    private var typewriterInsets: (top: CGFloat, bottom: CGFloat)?
    private var contextTableHit: TableCellHit?
    private var hadTablesAtLastDisplay = false
    private var isUpdatingInset = false
    private var tableScrollbars: [String: TableScrollbarAccessibilityElement] = [:]

    override func draw(_ dirtyRect: NSRect) {
        updateInset()
        // NSTextView leaves the clip narrowed to the text container after its own pass;
        // restore the view's clip so optical margin chrome and wide tables paint into the margins.
        let context = NSGraphicsContext.current
        context?.saveGraphicsState()
        super.draw(dirtyRect)
        context?.restoreGraphicsState()
        if let lm = layoutManager as? MarkdownLayoutManager {
            lm.drawOutdentedChrome(in: dirtyRect, at: textContainerOrigin)
            lm.drawTables(in: dirtyRect, at: textContainerOrigin)
        }
        hadTablesAtLastDisplay = controller?.storage.tables.hasTables == true
        // Handwriting from an iPhone or iPad, over the text (read-only here).
        // A note's markup from an iPhone or iPad, over the text (read-only; the Mac has no Mark Up).
        if let controller, controller.textView === self {
            controller.handwriting?.draw(in: dirtyRect, origin: textContainerOrigin, view: self)
            controller.markupInk?.draw(in: dirtyRect, origin: textContainerOrigin, view: self)
        }
    }

    override func layout() {
        super.layout()
        updateInset()
        controller?.repositionTableCellEditor(reveal: false)
        if let controller, controller.textView === self {
            controller.handwriting?.layoutChanged()
            controller.markupInk?.layoutChanged()
        }
    }

    /// Use tiling's final clip width (including a legacy vertical scroller), rather than
    /// depending on document-view resize callbacks alone.
    func synchronizeViewportWidth(_ width: CGFloat) {
        guard width > 0 else { return }
        if abs(frame.width - width) >= 0.5 {
            setFrameSize(NSSize(width: width, height: frame.height))
        } else {
            let before = textContainerInset
            updateInset()
            // A height-only resize changes the room below the text but no line, so nothing
            // else re-fits the frame to it.
            if textContainerInset != before { sizeToFit() }
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        // A note resting at its start stays there while its view is sized (made at size zero by
        // SwiftUI, then a window resize): AppKit's own passes move the clip first (a shrinking
        // frame clamps it; NSTextView scrolls its caret into view with the old layout), and the
        // first line then sat hundreds of points down the window. A scrolled note is left alone.
        let clip = enclosingScrollView?.contentView
        let restingAtStart = !isUpdatingInset && !isKeepingStart && clip.map { abs($0.bounds.minY - topRoom) < 1 } == true
        super.setFrameSize(newSize)
        updateInset()
        if restingAtStart, let clip, abs(clip.bounds.minY - topRoom) >= 0.5 {
            isKeepingStart = true
            fitFrame(toReach: topRoom, in: clip)
            isKeepingStart = false
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: topRoom))
            enclosingScrollView?.reflectScrolledClipView(clip)
        }
        if marginColumn { invalidateTextContainerOrigin() }
        controller?.scheduleMarginLayout()
        controller?.handwriting?.layoutChanged()
        controller?.markupInk?.layoutChanged()
    }

    /// Margin notes on: the column and the margin are centred together when the pane fits both
    /// (`Theme.editorColumnLeft`). Only the column's x changes: its width, and so every line, stays.
    var marginColumn = false {
        didSet {
            guard marginColumn != oldValue else { return }
            invalidateTextContainerOrigin()
            let columnLeft = marginColumn ? theme.editorColumnLeft(paneWidth: frame.width, margins: true)
                : (controller?.sidePadding ?? textContainerInset.width)
            controller?.updateOpticalMargins(columnLeft: columnLeft)
            controller?.repositionTableCellEditor()
            needsDisplay = true
            controller?.scheduleMarginLayout()
        }
    }

    // VoiceOver reads what is shown: hidden Markdown is dropped from the strings it asks for.
    // Ranges stay in the text's own coordinates, so caret and selection reporting are unchanged.
    override func accessibilityString(for range: NSRange) -> String? {
        guard let storage = textStorage, NSMaxRange(range) <= storage.length else { return super.accessibilityString(for: range) }
        return EditorAccessibility.spoken(storage, range: range)
    }

    override func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
        guard let accessible = super.accessibilityAttributedString(for: range), let storage = textStorage else { return nil }
        return EditorAccessibility.spoken(accessible, storage: storage, range: range)
    }

    override func accessibilityFrame(for range: NSRange) -> NSRect {
        guard let window, let rect = (layoutManager as? MarkdownLayoutManager)?.tableRect(containing: range) else {
            return super.accessibilityFrame(for: range)
        }
        let local = rect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        return window.convertToScreen(convert(local, to: nil))
    }

    override func accessibilityChildren() -> [Any]? {
        var children = super.accessibilityChildren() ?? []
        guard let controller else { return children }
        var current: [String: TableScrollbarAccessibilityElement] = [:]
        for range in controller.storage.tableRanges() {
            guard let block = controller.storage.attribute(.mdTable, at: range.location, effectiveRange: nil) as? TableBlock,
                  block.contentWidth > block.size.width else { continue }
            let element = tableScrollbars[block.key] ?? TableScrollbarAccessibilityElement(controller: controller, range: range, key: block.key)
            current[block.key] = element
            children.append(element)
        }
        tableScrollbars = current
        return children
    }

    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        for case let bar as TableScrollbarAccessibilityElement in accessibilityChildren() ?? [] {
            if bar.accessibilityFrame().contains(point) { return bar }
        }
        return super.accessibilityHitTest(point)
    }

    /// The caret last painted, so a move or blink erases all of it.
    private var drawnCaret: NSRect?

    /// A `caretWidth` ink caret spanning the text of its line (`caretSpan`). Drawing it here
    /// (instead of the system indicator) only paints: the text never moves, whatever the caret does.
    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        let caret = caretRect(near: rect)
        if flag {
            if let old = drawnCaret, old != caret { super.setNeedsDisplay(old, avoidAdditionalLayout: true) }
            drawnCaret = caret
            color.setFill()
            caret.fill()
        } else {
            setNeedsDisplay(caret, avoidAdditionalLayout: true)
        }
    }

    /// The painted caret for AppKit's insertion rect `rect`: its x, `caretWidth` wide, and the
    /// text height of the caret's line (AppKit's own height when there is no single caret).
    func caretRect(near rect: NSRect) -> NSRect {
        var caret = rect
        caret.size.width = theme.caretWidth
        let selection = selectedRange()
        if selection.length == 0, let lm = layoutManager as? MarkdownLayoutManager,
           let beside = lm.imageCaretRect(at: selection.location, width: theme.caretWidth) {
            return beside.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        }
        guard selection.length == 0, let lm = layoutManager,
              let span = lm.caretSpan(at: selection.location, typingFont: typingAttributes[.font] as? NSFont,
                                      typingParagraph: typingAttributes[.paragraphStyle] as? NSParagraphStyle) else { return caret }
        caret.origin.y = textContainerOrigin.y + span.top
        caret.size.height = span.height
        return caret
    }

    /// AppKit invalidates its own 1 pt insertion rect (shorter than ours) on blinks and moves:
    /// widen it to the caret, and cover the painted caret at that x as well.
    /// Every rect is then rounded out to whole points: AppKit paints the selection band on whole
    /// points but, when the selection goes, invalidates the fractional line rects, so on a Retina
    /// screen the band's top or bottom half-point row stayed (a thin gray line across the column).
    override func setNeedsDisplay(_ invalidRect: NSRect, avoidAdditionalLayout flag: Bool) {
        var rect = invalidRect
        // TextKit only invalidates the prose column; a table or optical margin chrome can paint outside it.
        if hadTablesAtLastDisplay || controller?.storage.tables.hasTables == true {
            rect.origin.x = bounds.minX
            rect.size.width = bounds.width
        } else if let reach = (layoutManager as? MarkdownLayoutManager)?.opticalMarginReach, reach > 0 {
            let left = max(bounds.minX, textContainerOrigin.x - reach)
            if left < rect.minX {
                rect.size.width += rect.minX - left
                rect.origin.x = left
            }
        }
        rect.size.width += theme.caretWidth
        if invalidRect.width <= 1, let drawn = drawnCaret, abs(drawn.minX - invalidRect.minX) < 1 {
            rect = rect.union(drawn)
        }
        super.setNeedsDisplay(NSIntegralRectWithOptions(rect, .alignAllEdgesOutward), avoidAdditionalLayout: flag)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        // The old caret may reach past what AppKit erases for it.
        if let drawn = drawnCaret { super.setNeedsDisplay(drawn, avoidAdditionalLayout: true); drawnCaret = nil }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
    }

    /// New text preferences: the column and its padding follow at once.
    func applyTheme(_ theme: Theme) {
        self.theme = theme
        updateInset()
        invalidateTextContainerOrigin()
        controller?.repositionTableCellEditor()
        needsDisplay = true
        controller?.scheduleMarginLayout()
    }

    func setTypewriterInsets(_ insets: (top: CGFloat, bottom: CGFloat)?) {
        guard typewriterInsets?.top != insets?.top || typewriterInsets?.bottom != insets?.bottom else { return }
        typewriterInsets = insets
        updateInset()
        invalidateTextContainerOrigin()
        controller?.repositionTableCellEditor()
        needsDisplay = true
        controller?.scheduleMarginLayout()
    }

    /// The controller's `topPadding` or `sidePadding` changed.
    func refreshInset() {
        updateInset()
        invalidateTextContainerOrigin()
        controller?.repositionTableCellEditor()
        needsDisplay = true
    }

    private func updateInset() {
        guard !isUpdatingInset else { return }
        isUpdatingInset = true
        defer { isUpdatingInset = false }
        let side = controller?.sidePadding.map { EditorController.paneColumnSide(width: frame.width, pad: $0, measure: theme.editorMeasure) }
            ?? theme.editorColumnInset(paneWidth: frame.width)
        // TextKit lays no space above a text's first paragraph (a heading's `paragraphSpacingBefore`
        // starts at the container's top), so the aligned top is the first line's own.
        let aligned = controller?.firstLineTop
        let padTop = typewriterInsets?.top ?? aligned ?? controller?.topPadding ?? theme.editorPadTop
        // The last line can scroll up to the middle of the window (`editorPadBottom`, like iOS).
        let visible = enclosingScrollView?.contentView.bounds.height ?? 0
        let half = (visible * theme.editorPadBottom).rounded()
        // Typewriter keeps the room it always had here (its larger inset, on both sides).
        let typewriterBottom = typewriterInsets.map { 2 * max($0.top, $0.bottom) - $0.top } ?? 0
        // Room above the first line too (Eddie, 2026-10-25: "scroll up and have negative vertical
        // space on top"): the note opens with its first line at `padTop`, and scrolling up brings
        // it down to the middle. Typewriter has its own room.
        let room = typewriterInsets == nil ? max(0, half - padTop) : 0
        let top = padTop + room
        // A short note still opens with its first line at `padTop`: enough room below for the
        // room above to scroll off screen.
        // Rounded down: the fitted frame (the real used height plus the insets) then always
        // reaches `room`, so a short note can rest exactly at its start.
        let used = (layoutManager.map { $0.usedRect(for: textContainer!).height } ?? 0).rounded(.down)
        let bottom = max(padTop, typewriterBottom, half, visible - padTop - used)
        var keptClipY: CGFloat?
        if room != topRoom {
            let delta = room - topRoom
            // A pane's result (`staysAtStart`) resting at its start, or held above it by a frame
            // that had not grown yet (a view made at size zero, then sized by the pane), rests at
            // the new start: its first line stays just under the controls.
            let restsAtStart = controller?.staysAtStart == true
                && (enclosingScrollView?.contentView.bounds.minY ?? 0) <= topRoom + 0.5
            topRoom = room
            // The text keeps its place on screen while the room changes (a resize, Typewriter).
            if let clip = enclosingScrollView?.contentView, clip.bounds.height > 0 {
                keptClipY = restsAtStart ? room : max(0, clip.bounds.minY + delta)
                clip.scroll(to: NSPoint(x: clip.bounds.minX, y: keptClipY ?? 0))
                enclosingScrollView?.reflectScrolledClipView(clip)
            }
        }
        if containerTop != top { containerTop = top; invalidateTextContainerOrigin() }
        // NSTextView's inset is symmetric: the mean of top and bottom leaves exactly `bottom`
        // below the text once `textContainerOrigin` puts the text at `top`.
        let inset = NSSize(width: side, height: (top + bottom) / 2)
        if textContainerInset != inset { textContainerInset = inset }
        // The frame was too short for that place (a view made at size zero, then sized: the room
        // grew before the frame did, so the clip was held short and a short note opened with its
        // first line hundreds of points down the window): the place once the frame fits it.
        if let keptClipY, let clip = enclosingScrollView?.contentView, abs(clip.bounds.minY - keptClipY) >= 0.5 {
            fitFrame(toReach: keptClipY, in: clip)
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: keptClipY))
            enclosingScrollView?.reflectScrolledClipView(clip)
        }
        // A pane's result keeps its tables to its column (wider ones scroll in their grid): a
        // table bleeding past a left-aligned column would cross the pane's edge.
        if let controller {
            controller.columnWidthChanged(frame.width - 2 * side,
                                          tableAvailableWidth: controller.tableRoom(paneWidth: bounds.width, column: frame.width - 2 * side))
            let columnLeft = marginColumn ? theme.editorColumnLeft(paneWidth: frame.width, margins: true)
                : (controller.sidePadding ?? side)
            controller.updateOpticalMargins(columnLeft: columnLeft)
        }
        if let scroll = enclosingScrollView, let controller, controller.textView === self, frame.width > 0 {
            controller.viewportWidthChanged(scroller: max(0, scroll.bounds.width - frame.width))
        }
    }

    override var textContainerOrigin: NSPoint {
        let origin = super.textContainerOrigin
        // A pane's result starts at its `sidePadding`; the symmetric inset only sets its width.
        let x = marginColumn ? theme.editorColumnLeft(paneWidth: frame.width, margins: true) : (controller?.sidePadding ?? origin.x)
        return NSPoint(x: x, y: containerTop ?? origin.y)
    }
    /// Where the text starts (`updateInset`); nil before the first layout.
    private var containerTop: CGFloat?
    /// `setFrameSize` is putting a note resting at its start back there (its own resizes pass).
    private var isKeepingStart = false
    /// The blank room above the first line that only scrolling reaches (`updateInset`).
    private(set) var topRoom: CGFloat = 0

    /// A frame tall enough for the clip to rest at `y`: a short text is refitted (cheap, its
    /// first screen laid out); a long one only grows, since `sizeToFit` would lay out all of it.
    private func fitFrame(toReach y: CGFloat, in clip: NSClipView) {
        guard let layoutManager, let container = textContainer else { return }
        layoutManager.ensureLayout(forBoundingRect: CGRect(x: 0, y: 0, width: container.size.width, height: max(clip.bounds.height, 1)), in: container)
        if layoutManager.usedRect(for: container).height < clip.bounds.height {
            sizeToFit()
        } else if frame.height < y + clip.bounds.height {
            setFrameSize(NSSize(width: frame.width, height: y + clip.bounds.height))
        }
    }

    /// The note's resting start: the first line at its padding, the room above it off screen.
    /// The first screen of text is laid out first, so a short note's frame already holds the
    /// room below that lets the room above scroll off.
    func scrollToStart() {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        var short = false
        if let layoutManager, let container = textContainer {
            layoutManager.ensureLayout(forBoundingRect: CGRect(x: 0, y: 0, width: container.size.width, height: max(clip.bounds.height, 1)), in: container)
            short = layoutManager.usedRect(for: container).height < clip.bounds.height
        }
        updateInset()
        // Only a short note needs its frame refitted now (cheap: it is laid out); a long one
        // grows as it lays out, and `sizeToFit` would lay out all of it.
        if short { sizeToFit() }
        clip.scroll(to: NSPoint(x: 0, y: topRoom))
        scroll.reflectScrolledClipView(clip)
    }

    override func mouseDown(with event: NSEvent) {
        controller?.selectionBar.beginSelecting()
        defer { controller?.selectionBar.endSelecting() }
        controller?.stopTypewriterScroll()
        let p = convert(event.locationInWindow, from: nil)
        let point = CGPoint(x: p.x - textContainerOrigin.x, y: p.y - textContainerOrigin.y)
        if controller?.beginTableScrollbarDrag(at: point) == true { return }
        // ⌘-click on a link follows it (2026-11-12; a plain click only places the caret).
        if event.clickCount == 1, event.modifierFlags.intersection([.shift, .command, .option, .control]) == .command,
           let controller, controller.onSelectionCommand != nil, let manager = layoutManager, let container = textContainer,
           controller.storage.length > 0 {
            let index = manager.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
            if NoteLinks.destination(at: index, in: controller.storage.nsString) != nil {
                setSelectedRange(NSRange(location: index, length: 0))
                controller.onSelectionCommand?(.openLink)
                return
            }
        }
        if event.clickCount == 1, event.modifierFlags.intersection([.shift, .command, .option]).isEmpty,
           controller?.beginTableCellEditing(atContainerPoint: point) == true {
            return
        }
        controller?.endTableCellEditing(commit: true)
        // A plain click on a task's box checks or unchecks it; the caret stays (TaskCheck.swift).
        if event.modifierFlags.intersection([.shift, .command, .option]).isEmpty, let c = controller,
           c.taskBox(atContainerPoint: point) != nil {
            window?.makeFirstResponder(self)
            _ = c.toggleTask(atContainerPoint: point)
            return
        }
        // A plain click on a picture selects it; a double-click opens it in Quick Look.
        if event.modifierFlags.intersection([.shift, .command, .option]).isEmpty, let c = controller,
           c.image(atContainerPoint: point) != nil {
            window?.makeFirstResponder(self)
            _ = c.clickImage(atContainerPoint: point, open: event.clickCount >= 2)
            return
        }
        // A plain click on a "Supporting excerpts" line folds / unfolds its quotes.
        if event.clickCount == 1, event.modifierFlags.intersection([.shift, .command, .option]).isEmpty, let c = controller {
            if c.excerptsLabel(atContainerPoint: point) != nil {
                window?.makeFirstResponder(self)
                _ = c.toggleExcerpts(atContainerPoint: point)
                return
            }
        }
        controller?.onTextClick?()
        isMouseSelecting = true
        defer { isMouseSelecting = false }
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if controller?.tableScrollbarDrag != nil {
            let p = convert(event.locationInWindow, from: nil)
            controller?.dragTableScrollbar(to: CGPoint(x: p.x - textContainerOrigin.x, y: p.y - textContainerOrigin.y))
            return
        }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        if controller?.tableScrollbarDrag != nil {
            mouseDragged(with: event)
            controller?.tableScrollbarDrag = nil
            return
        }
        super.mouseUp(with: event)
    }

    override func keyDown(with event: NSEvent) {
        controller?.selectionBar.dismiss()
        controller?.typewriterKeystroke()
        super.keyDown(with: event)
    }

    override func moveDown(_ sender: Any?) {
        if controller?.enterTableFromCaret(forward: true) != true { super.moveDown(sender) }
    }

    override func moveUp(_ sender: Any?) {
        if controller?.enterTableFromCaret(forward: false) != true { super.moveUp(sender) }
    }

    override func scrollWheel(with event: NSEvent) {
        controller?.selectionBar.dismiss()
        if let controller, let hit = controller.table(under: event) {
            if let scroll = enclosingScrollView as? EditorScrollView {
                scroll.scrollWheel(with: event)
                return
            }
            if controller.scrollTable(hit, with: event) { return }
        }
        super.scrollWheel(with: event)
    }

    /// A keystroke beside an image starts a prose paragraph; smart punctuation converts quotes/dashes in prose.
    override func insertText(_ string: Any, replacementRange: NSRange) {
        if let controller, !hasMarkedText(), replacementRange.location == NSNotFound || replacementRange == selectedRange() {
            let typed = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
            if controller.typeBesideImage(selectedRange(), typed) { return }
            if controller.applySmartPunctuation(selectedRange(), typed) { return }
        }
        super.insertText(string, replacementRange: replacementRange)
    }

    /// Committing marked text (an accepted prediction, a finished composition) is an edit.
    override func unmarkText() {
        super.unmarkText()
        controller?.markingMayHaveEnded()
    }

    /// While Typewriter holds the caret line it does the scrolling (after layout settles).
    override func scrollRangeToVisible(_ range: NSRange) {
        if controller?.typewriterOwnsScrolling != true { super.scrollRangeToVisible(range) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { controller?.selectionBar.dismiss() }
        if window != nil {
            controller?.updateAppearance(dark: effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        }
        controller?.applyFocus()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        controller?.updateAppearance(dark: effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { controller?.selectionBar.dismiss() }
        if resigned { controller?.onFocusChange?(false) }
        return resigned
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { controller?.onFocusChange?(true) }
        return became
    }

    /// Escape: the selection bar, then the editor's own handler (Focus); otherwise up the responder
    /// chain to whatever handles it. Never `super`: NSTextView and NSResponder only declare
    /// `cancelOperation:`, so calling it raised “unrecognized selector” (2026-11-17).
    override func cancelOperation(_ sender: Any?) {
        if controller?.selectionBar.isVisible == true { controller?.selectionBar.dismiss(); return }
        if controller?.onEscape?() == true { return }
        _ = nextResponder?.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with: sender)
    }

    /// Right-click on a selection in the main editor: Enhance and Ask About Selection first, then
    /// the native items.
    override func menu(for event: NSEvent) -> NSMenu? {
        controller?.selectionBar.dismiss()
        let menu = super.menu(for: event)
        let p = convert(event.locationInWindow, from: nil)
        let point = CGPoint(x: p.x - textContainerOrigin.x, y: p.y - textContainerOrigin.y)
        if let hit = controller?.markdownLayout?.tableCell(at: point) {
            contextTableHit = hit
            return tableMenu()
        }
        guard let menu, let controller, controller.onSelectionCommand != nil else { return menu }
        // A right-click on a highlight away from the selection puts the caret in it, so the menu
        // offers Remove Highlight for that one.
        if let manager = layoutManager, let container = textContainer, controller.storage.length > 0 {
            let index = manager.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
            let caret = NSRange(location: index, length: 0)
            if let id = controller.noteHighlight(for: caret), let range = controller.noteHighlights[id],
               NSIntersectionRange(selectedRange(), range).length == 0, !NSLocationInRange(selectedRange().location, range) {
                setSelectedRange(caret)
            } else if selectedRange().length == 0, NoteLinks.destination(at: index, in: controller.storage.nsString) != nil {
                setSelectedRange(caret)
            } else if let picture = controller.image(atContainerPoint: point),
                      NSIntersectionRange(selectedRange(), picture.range).length == 0 {
                // A right-click on a picture away from the selection: the menu acts on the picture.
                setSelectedRange(NSRange(location: picture.range.location, length: 0))
            }
        }
        // Comment… with a caret too (a conversation about its paragraph); the rewrites need a selection.
        // Read-only editors (e.g. Debate) offer only the commands they enable (Highlight / Remove Highlight).
        var items: [(String, Selector)] = []
        if isEditable {
            items = [("Comment…", #selector(commentCommand(_:)))]
            if selectedRange().length > 0 {
                items = [("Enhance Selection…", #selector(enhanceSelectionCommand(_:))), ("Ask About Selection…", #selector(askAboutSelectionCommand(_:)))] + items
            }
        }
        // Remove Highlight in one (a caret too), else Highlight; Add to…; Open Link (2026-11-12).
        if controller.canRunSelectionCommand(.removeHighlight) {
            items.append(("Remove Highlight", #selector(removeHighlightCommand(_:))))
        } else if controller.canRunSelectionCommand(.highlight) {
            items.append(("Highlight", #selector(highlightCommand(_:))))
        }
        if controller.canRunSelectionCommand(.addTo) { items.append(("Add to…", #selector(addToCommand(_:)))) }
        if controller.canRunSelectionCommand(.openLink) { items.insert(("Open Link", #selector(openLinkCommand(_:))), at: 0) }
        guard !items.isEmpty else { return menu }
        for (index, (title, action)) in items.enumerated() {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.insertItem(item, at: index)
        }
        menu.insertItem(.separator(), at: items.count)
        return menu
    }

    private func tableMenu() -> NSMenu {
        let menu = NSMenu(title: "Table")
        func add(_ title: String, _ action: Selector, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            menu.addItem(item)
        }
        // First (2026-11-12, Eddie: "how do i add it to a note?"): Highlight or Remove Highlight
        // and Add to… on the selection when it takes in the table (prose included), else on the
        // whole table.
        if let controller, controller.onSelectionCommand != nil, let hit = contextTableHit {
            setSelectedRange(controller.selectionForBlockMenu(hit.range))
            var first = false
            if controller.canRunSelectionCommand(.removeHighlight) { add("Remove Highlight", #selector(removeHighlightCommand(_:))); first = true }
            else if controller.canRunSelectionCommand(.highlight) { add("Highlight", #selector(highlightCommand(_:))); first = true }
            if controller.canRunSelectionCommand(.addTo) { add("Add to…", #selector(addToCommand(_:))); first = true }
            if first { menu.addItem(.separator()) }
        }
        let bodyRow = (contextTableHit?.row ?? 0) > 0
        add("Insert Row Above", #selector(tableInsertRowAbove))
        add("Insert Row Below", #selector(tableInsertRowBelow))
        add("Delete Row", #selector(tableDeleteRow), enabled: bodyRow)
        menu.addItem(.separator())
        add("Insert Column Left", #selector(tableInsertColumnLeft))
        add("Insert Column Right", #selector(tableInsertColumnRight))
        add("Delete Column", #selector(tableDeleteColumn), enabled: (contextTableHit?.block.table.columnCount ?? 2) > 2)
        menu.addItem(.separator())
        add("Align Left", #selector(tableAlignLeft))
        add("Align Center", #selector(tableAlignCenter))
        add("Align Right", #selector(tableAlignRight))
        menu.addItem(.separator())
        add("Copy as Markdown", #selector(tableCopyMarkdown))
        add("Edit as Markdown", #selector(tableEditMarkdown))
        add("Delete Table", #selector(tableDeleteTable))
        return menu
    }

    private func runTableCommand(_ command: TableCommand) {
        guard let hit = contextTableHit else { return }
        controller?.performTableCommand(command, hit: hit)
    }

    @objc private func tableInsertRowAbove() { runTableCommand(.insertRowAbove) }
    @objc private func tableInsertRowBelow() { runTableCommand(.insertRowBelow) }
    @objc private func tableDeleteRow() { runTableCommand(.deleteRow) }
    @objc private func tableInsertColumnLeft() { runTableCommand(.insertColumnLeft) }
    @objc private func tableInsertColumnRight() { runTableCommand(.insertColumnRight) }
    @objc private func tableDeleteColumn() { runTableCommand(.deleteColumn) }
    @objc private func tableAlignLeft() { runTableCommand(.alignLeft) }
    @objc private func tableAlignCenter() { runTableCommand(.alignCenter) }
    @objc private func tableAlignRight() { runTableCommand(.alignRight) }
    @objc private func tableCopyMarkdown() { runTableCommand(.copyMarkdown) }
    @objc private func tableEditMarkdown() { runTableCommand(.editMarkdown) }
    @objc private func tableDeleteTable() { runTableCommand(.deleteTable) }

    // MARK: Quick Look (a double-click on a picture)

    /// The picture the Quick Look panel shows.
    fileprivate var quickLookURL: URL?

    func showQuickLook(_ url: URL) {
        quickLookURL = url
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible { panel.reloadData() } else { panel.makeKeyAndOrderFront(nil) }
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { quickLookURL != nil }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.reloadData()
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        quickLookURL = nil
    }

    @objc func enhanceSelectionCommand(_ sender: Any?) { controller?.onSelectionCommand?(.enhance) }
    @objc func askAboutSelectionCommand(_ sender: Any?) { controller?.onSelectionCommand?(.ask) }
    @objc func commentCommand(_ sender: Any?) { controller?.onSelectionCommand?(.comment) }
    @objc func highlightCommand(_ sender: Any?) { controller?.onSelectionCommand?(.highlight) }
    @objc func removeHighlightCommand(_ sender: Any?) { controller?.onSelectionCommand?(.removeHighlight) }
    @objc func addToCommand(_ sender: Any?) { controller?.onSelectionCommand?(.addTo) }
    @objc func openLinkCommand(_ sender: Any?) { controller?.onSelectionCommand?(.openLink) }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(enhanceSelectionCommand(_:)): controller?.canRunSelectionCommand(.enhance) ?? false
        case #selector(askAboutSelectionCommand(_:)): controller?.canRunSelectionCommand(.ask) ?? false
        case #selector(commentCommand(_:)): controller?.canRunSelectionCommand(.comment) ?? false
        case #selector(highlightCommand(_:)): controller?.canRunSelectionCommand(.highlight) ?? false
        case #selector(removeHighlightCommand(_:)): controller?.canRunSelectionCommand(.removeHighlight) ?? false
        case #selector(addToCommand(_:)): controller?.canRunSelectionCommand(.addTo) ?? false
        case #selector(openLinkCommand(_:)): controller?.canRunSelectionCommand(.openLink) ?? false
        // A picture alone on the pasteboard: plain-text views would dim Paste.
        case #selector(paste(_:)) where isEditable && EditorController.hasImages(on: clipboard, preferText: true): true
        default: super.validateMenuItem(item)
        }
    }

    /// Copy of a selection holding a table or a picture: whole Markdown blocks (a table's header,
    /// separator and the selected rows; a picture's line), with the note's folder so a paste in
    /// another folder rewrites the picture's path (2026-11-12). Prose alone copies as before.
    override func copy(_ sender: Any?) {
        guard let controller, let markdown = controller.copiedMarkdown() else { return super.copy(sender) }
        let board = clipboard
        board.clearContents()
        board.setString(markdown, forType: .string)
        if let folder = controller.imageFolder?.path { board.setString(folder, forType: NSPasteboard.PasteboardType(EditorController.sourceFolderType)) }
    }

    // Pictures: ⌘V and drag-and-drop save the file beside the note and insert `![](name)`.
    override func paste(_ sender: Any?) {
        let board = clipboard
        if let text = board.string(forType: .string),
           let rewritten = controller?.pastedMarkdown(text, from: board.string(forType: NSPasteboard.PasteboardType(EditorController.sourceFolderType))) {
            insertText(rewritten, replacementRange: selectedRange())
            return
        }
        if controller?.pasteTable(html: board.string(forType: .html), text: board.string(forType: .string)) == true { return }
        let images = EditorController.images(on: board, preferText: true)
        if !images.isEmpty, controller?.insertImages(images, undoName: "Paste Image") == true { return }
        super.paste(sender)
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        let types = super.acceptableDragTypes
        return types + EditorController.imagePasteboardTypes.filter { !types.contains($0) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = super.draggingEntered(sender)
        return operation.isEmpty && takesDroppedImages(sender) ? .copy : operation
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = super.draggingUpdated(sender)
        return operation.isEmpty && takesDroppedImages(sender) ? .copy : operation
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard takesDroppedImages(sender), let controller else { return super.performDragOperation(sender) }
        let images = EditorController.images(on: sender.draggingPasteboard, preferText: false)
        let index = characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil))
        return controller.insertImages(images, at: NSRange(location: index, length: 0), undoName: "Drop Image")
            || super.performDragOperation(sender)
    }

    private func takesDroppedImages(_ sender: NSDraggingInfo) -> Bool {
        isEditable && controller?.saveImages != nil && EditorController.hasImages(on: sender.draggingPasteboard, preferText: false)
    }

    // Hidden markup: one visible step per arrow, deletes never eat markup.
    override func moveRight(_ sender: Any?) { if controller?.stepCaret(forward: true) != true { super.moveRight(sender) } }
    override func moveLeft(_ sender: Any?) { if controller?.stepCaret(forward: false) != true { super.moveLeft(sender) } }
    override func moveForward(_ sender: Any?) { if controller?.stepCaret(forward: true) != true { super.moveForward(sender) } }
    override func moveBackward(_ sender: Any?) { if controller?.stepCaret(forward: false) != true { super.moveBackward(sender) } }
    override func moveRightAndModifySelection(_ sender: Any?) { whileOnlyHidden { super.moveRightAndModifySelection(sender) } }
    override func moveLeftAndModifySelection(_ sender: Any?) { whileOnlyHidden { super.moveLeftAndModifySelection(sender) } }
    override func moveForwardAndModifySelection(_ sender: Any?) { whileOnlyHidden { super.moveForwardAndModifySelection(sender) } }
    override func moveBackwardAndModifySelection(_ sender: Any?) { whileOnlyHidden { super.moveBackwardAndModifySelection(sender) } }
    override func deleteBackward(_ sender: Any?) { if controller?.deleteAroundHidden(forward: false) != true { super.deleteBackward(sender) } }
    override func deleteForward(_ sender: Any?) { if controller?.deleteAroundHidden(forward: true) != true { super.deleteForward(sender) } }

    // Lists: Return continues, Tab / Shift-Tab nest.
    override func insertNewline(_ sender: Any?) { if controller?.insertNewlineInList() != true { super.insertNewline(sender) } }
    override func insertTab(_ sender: Any?) { if controller?.indentList(outdent: false) != true { super.insertTab(sender) } }
    override func insertBacktab(_ sender: Any?) { if controller?.indentList(outdent: true) != true { super.insertBacktab(sender) } }

    /// Repeat a native selection step until it crosses something visible.
    private func whileOnlyHidden(_ step: () -> Void) {
        for _ in 0..<32 {
            let old = selectedRange()
            step()
            let new = selectedRange()
            guard new != old, let c = controller,
                  HiddenMarkup.changedOnlyHidden(from: old, to: new, c.hiddenRuns(near: NSUnionRange(old, new))) else { return }
        }
    }
}

extension EditorTextView: QLPreviewPanelDataSource {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { quickLookURL == nil ? 0 : 1 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { quickLookURL as NSURL? }
}

/// The editor's scroll view. A trackpad two-finger horizontal swipe over the
/// text hides / shows the drawer: the scroll view is where those scroll events
/// are delivered (an app-level local monitor never saw them), so it feeds
/// `SwipeDetector` before scrolling normally.
final class EditorScrollView: NSScrollView {
    @MainActor static var onSwipe: ((Bool) -> Void)?
    private var swipe = SwipeDetector()

    private var controller: EditorController? { (documentView as? EditorTextView)?.controller }
    /// The title bar's automatic inset (`automaticallyAdjustsContentInsets`, set when the window
    /// lays out) never moves the text: the editor lays its first line out from the view's own top
    /// (it runs under the transparent title bar), so the inset only widens how far it can scroll.
    /// AppKit shifted the clip by the inset (32 pt), and a note resting at its start lost its place.
    override var contentInsets: NSEdgeInsets {
        get { super.contentInsets }
        set {
            let clip = contentView
            let kept = clip.bounds.origin
            super.contentInsets = newValue
            guard documentView is EditorTextView, abs(clip.bounds.minY - kept.y) >= 0.5 else { return }
            clip.scroll(to: kept)
            reflectScrolledClipView(clip)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        controller?.selectionBar.dismiss()
        if let controller, let hit = controller.table(under: event) {
            swipe = SwipeDetector()
            if controller.scrollTable(hit, with: event) { return }
        } else if let hide = swipe.feed(event) {
            Self.onSwipe?(hide)
        }
        // The writer scrolling the text lets go of Typewriter's lock until the next keystroke.
        if event.scrollingDeltaY != 0 { controller?.releaseTypewriter() }
        super.scrollWheel(with: event)
        if event.scrollingDeltaY != 0 {
            Task { @MainActor [weak controller] in controller?.onViewportChange?() }
        }
    }

    override func tile() {
        super.tile()
        (documentView as? EditorTextView)?.synchronizeViewportWidth(contentView.bounds.width)
        controller?.typewriterViewportChanged()
    }

    /// Three-finger swipes arrive here when the trackpad is set to "swipe between pages" with three fingers.
    override func swipe(with event: NSEvent) {
        if controller?.table(under: event) != nil { return }
        if event.deltaX != 0 { Self.onSwipe?(event.deltaX > 0) } else { super.swipe(with: event) }
    }
}

extension EditorController {
    /// Bitmap types a paste or drop reads (besides image files).
    static let imagePasteboardTypes: [NSPasteboard.PasteboardType] = [.fileURL, .png, .tiff, NSPasteboard.PasteboardType(UTType.jpeg.identifier)]

    private static func imageFiles(on pasteboard: NSPasteboard) -> [URL] {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter(NoteImages.isImageFile)
    }

    /// The bitmap on `pasteboard` (png, jpeg, else tiff, else anything `NSImage` reads, as tiff).
    private static func bitmap(on pasteboard: NSPasteboard) -> IncomingImage? {
        if let data = pasteboard.data(forType: .png) { return IncomingImage(data: data, ext: "png") }
        if let data = pasteboard.data(forType: NSPasteboard.PasteboardType(UTType.jpeg.identifier)) { return IncomingImage(data: data, ext: "jpg") }
        if let data = pasteboard.data(forType: .tiff) { return IncomingImage(data: data, ext: "tiff") }
        guard NSImage.canInit(with: pasteboard), let data = NSImage(pasteboard: pasteboard)?.tiffRepresentation else { return nil }
        return IncomingImage(data: data, ext: "tiff")
    }

    /// True when a paste or drop from `pasteboard` would bring pictures (`images(on:preferText:)`).
    static func hasImages(on pasteboard: NSPasteboard, preferText: Bool) -> Bool {
        if !imageFiles(on: pasteboard).isEmpty { return true }
        if preferText, pasteboard.availableType(from: [.string]) != nil { return false }
        return pasteboard.availableType(from: [.png, .tiff, NSPasteboard.PasteboardType(UTType.jpeg.identifier)]) != nil
    }

    /// The pictures a paste (`preferText`: text on the pasteboard pastes as text) or a drop brings:
    /// image files first (their bytes and extension), else the bitmap.
    static func images(on pasteboard: NSPasteboard, preferText: Bool) -> [IncomingImage] {
        let files = imageFiles(on: pasteboard)
        if !files.isEmpty {
            return files.compactMap { url in (try? MaterializedFile.read(url)).map { IncomingImage(data: $0, ext: url.pathExtension.lowercased()) } }
        }
        if preferText, pasteboard.availableType(from: [.string]) != nil { return [] }
        return bitmap(on: pasteboard).map { [$0] } ?? []
    }
}

struct MarkdownEditor: NSViewRepresentable {
    let controller: EditorController
    func makeNSView(context: Context) -> NSScrollView { controller.makeScrollView() }
    func updateNSView(_ view: NSScrollView, context: Context) {}
    static func dismantleNSView(_ view: NSScrollView, coordinator: ()) {
        guard let tv = view.documentView as? EditorTextView, let controller = tv.controller,
              controller.textView === tv else { return }
        controller.selectionBar.detach()
    }
}
#else
extension EditorController: UITextViewDelegate {
    var viewportIsAtEnd: Bool {
        guard let textView else { return false }
        let inset = textView.adjustedContentInset
        return FloatingMic.isAtEnd(offsetY: textView.contentOffset.y, contentHeight: textView.contentSize.height,
                                   viewportHeight: textView.bounds.height, topInset: inset.top, bottomInset: inset.bottom)
    }

    private func publishViewportRestingAtEnd(_ resting: Bool) {
        let value = resting && viewportIsAtEnd
        guard value != lastViewportRestingAtEnd else { return }
        lastViewportRestingAtEnd = value
        onViewportRestingAtEndChange?(value)
    }

    func editorViewportDidLayout() {
        guard let textView else { return }
        publishViewportRestingAtEnd(!textView.isTracking && !textView.isDragging && !textView.isDecelerating)
    }

    /// The note's view laid out `width` wide: whether the margin column fits changed (a rotation,
    /// the sidebar shown or hidden, the Duo folding), reported on the next turn, outside layout.
    func paneLaidOut(width: CGFloat) {
        let room = width > 0 && theme.marginColumnFits(paneWidth: width)
        guard room != marginRoom else { return }
        marginRoom = room
        DispatchQueue.main.async { [weak self] in self?.onMarginRoomChange?() }
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        guard textView === self.textView else { return }
        onFirstResponderChange?(true)
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        // A replaced view resigning after its successor took the keyboard is not the end of editing.
        guard textView === self.textView else { return }
        selectionBar.dismiss()
        lastEditingCaret = textView.selectedRange.location
        onFirstResponderChange?(false)
    }

    func textViewDidChange(_ textView: UITextView) {
        textChanged()
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard textView.markedTextRange == nil else { return true }
        if typeBesideImage(range, text) { return false }
        if applySmartPunctuation(range, text) { return false }
        if range.length == 0 {
            switch text {
            case "\n": return !insertNewlineInList()
            case "\t": return !indentList(outdent: false)
            default: break
            }
        }
        return true
    }

    /// UITextView has no "will change selection" hook, so correct it right after:
    /// a step that crossed only hidden markup becomes one visible step, then snap.
    func textViewDidChangeSelection(_ textView: UITextView) {
        guard !isAdjustingSelection else { return }
        let new = textView.selectedRange
        let old = lastSelection
        lastSelection = new
        let typed = storage.characterEditCount != selectionEditCount || isLoading || isSettingEditSelection
        markingMayHaveEnded()
        defer {
            resetEmptyParagraphTypingAttributes()
            typewriterSelectionChanged(keyboard: typed || keyIsDown)
            imageSelectionChanged()
            tableSelectionChanged()
            if !typed { selectionBar.selectionChanged() } else { selectionBar.dismiss() }
            onSelectionChange?()
        }
        var target = snapped(new, from: old)
        if !typed, new.length == 0, old.length == 0 {
            let runs = hiddenRuns(near: NSUnionRange(old, new))
            if HiddenMarkup.changedOnlyHidden(from: old, to: new, runs) {
                let p = HiddenMarkup.step(from: old.location, forward: new.location > old.location, in: storage.nsString, runs)
                target = HiddenMarkup.snap(NSRange(location: p, length: 0), from: old, hiddenRuns(near: NSRange(location: p, length: 0)))
            }
        }
        guard target != new else { return }
        isAdjustingSelection = true
        textView.selectedRange = target
        isAdjustingSelection = false
        lastSelection = target
    }

    /// A finger or trackpad scroll lets go of Typewriter's lock until the next keystroke.
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        selectionBar.dismiss()
        releaseTypewriter()
        publishViewportRestingAtEnd(false)
        if let textView = scrollView as? UITextView,
           EditorFocusTarget.endsEditingOnDrag(
               isFirstResponder: textView.isFirstResponder,
               velocityY: scrollView.panGestureRecognizer.velocity(in: scrollView).y
           ) {
            textView.resignFirstResponder()
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        markupOverlay?.scrolled()
        if scrollView === textView {
            handwriting?.scrolled()
            markupInk?.scrolled()
        }
        selectionBar.dismiss()
        publishViewportRestingAtEnd(!scrollView.isTracking && !scrollView.isDragging && !scrollView.isDecelerating)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { publishViewportRestingAtEnd(true) }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        publishViewportRestingAtEnd(true)
    }

    func textView(_ textView: UITextView, willPresentEditMenuWith animator: UIEditMenuInteractionAnimating) {
        selectionBar.systemMenuOpen = true
    }

    /// The selection's edit menu (the main editor only): Highlight first on a selection, Remove
    /// Highlight inside one (a caret too, 2026-11-12), Insert Table at an iPhone caret
    /// (2026-11-16), then the system's own items.
    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        let ours = highlightMenuActions() + insertTableMenuActions(at: range)
        return ours.isEmpty ? nil : UIMenu(children: [UIMenu(options: .displayInline, children: ours)] + suggestedActions)
    }

    /// Insert Table at a caret on the iPhone, its only way in (2026-11-16, the owner: "allow me to
    /// make a table in a note"). The iPad has the keyboard's shortcut bar and Format menu instead,
    /// and nothing is offered on a selection, in a table, or where the note can't be edited.
    /// `idiom`: the text view's own when nil.
    func insertTableMenuActions(at range: NSRange, idiom: UIUserInterfaceIdiom? = nil) -> [UIAction] {
        let idiom = idiom ?? textView?.traitCollection.userInterfaceIdiom
        // Parsed only at a caret: a selection never gets the item.
        let inTable = range.length == 0 && storage.tables.all.contains {
            range.location > $0.range.location && range.location < NSMaxRange($0.range)
        }
        guard InsertTableEntry.offered(phone: idiom == .phone, editable: textView?.isEditable == true,
                                       selection: range, inTable: inTable) else { return [] }
        return [UIAction(title: InsertTableEntry.title, image: UIImage(systemName: InsertTableEntry.symbol)) { [weak self] _ in
            self?.insertTable()
        }]
    }

    /// Highlight or Remove Highlight, Add to… and Open Link for the selection now, as the model
    /// allows (empty: none).
    /// `includeOpenLink`: false for a table's own menu, which offers no Open Link.
    func highlightMenuActions(includeOpenLink: Bool = true) -> [UIAction] {
        guard onSelectionCommand != nil else { return [] }
        var actions: [UIAction] = []
        func action(_ title: String, _ symbol: String, _ command: SelectionCommand) -> UIAction {
            UIAction(title: title, image: UIImage(systemName: symbol)) { [weak self] _ in self?.onSelectionCommand?(command) }
        }
        if includeOpenLink, canRunSelectionCommand(.openLink) { actions.append(action("Open Link", "arrow.up.right", .openLink)) }
        if canRunSelectionCommand(.removeHighlight) { actions.append(action("Remove Highlight", "highlighter", .removeHighlight)) }
        else if canRunSelectionCommand(.highlight) { actions.append(action("Highlight", "highlighter", .highlight)) }
        if canRunSelectionCommand(.addTo) { actions.append(action("Add to…", "text.badge.plus", .addTo)) }
        return actions
    }

    func textView(_ textView: UITextView, willDismissEditMenuWith animator: UIEditMenuInteractionAnimating) {
        animator.addCompletion { [weak self] in self?.selectionBar.systemMenuOpen = false }
    }
}

/// One row of a table in the selection, across the grid's drawn width (`selectionRects(for:)`).
final class WideSelectionRect: UITextSelectionRect {
    private let frame: CGRect
    private let starts: Bool
    private let ends: Bool

    init(rect: CGRect, containsStart: Bool, containsEnd: Bool) {
        frame = rect
        starts = containsStart
        ends = containsEnd
        super.init()
    }

    override var rect: CGRect { frame }
    override var writingDirection: NSWritingDirection { .leftToRight }
    override var containsStart: Bool { starts }
    override var containsEnd: Bool { ends }
    override var isVertical: Bool { false }
}

/// UITextView that keeps the text column at `editorMeasure`, centered.
final class EditorTextView: UITextView {
    /// The blank room above the first line that only scrolling reaches (`layoutSubviews`).
    private(set) var topRoom: CGFloat = 0
    /// A note just loaded: the next layout puts its first line at its padding (`load`).
    var wantsStart = false
    /// The replaced view's place (`EditorController.take`): layout in a window scrolls its top
    /// character's line back to the top, offset as it was (the width may differ).
    var pendingPlace: EditorController.ViewPlace?
    private var settlingPlace = false
    /// Gesture delegates and interactions this view's recognizers use (they hold them weakly).
    var helpers: [AnyObject] = []
    weak var controller: EditorController?
    /// A secondary editor's own undo stack (Open Beside), else the responder chain's as before.
    override var undoManager: UndoManager? { controller?.ownUndoManager ?? super.undoManager }
    var theme = Theme.standard
    private var hadTablesAtLastDisplay = false
    private var appearanceObserverRegistered = false
    /// Claude's margin notes beside this view's text (`MarginOverlay.swift`).
    let marginOverlay = MarginOverlayView()
    /// Margin notes on: the column and the margin are centred together when the pane fits both
    /// (`Theme.editorColumnLeft`, as on the Mac). Only the column's x changes: its width, and so
    /// every line, the caret and the scroll position, stay.
    var marginColumn = false {
        didSet {
            guard marginColumn != oldValue else { return }
            setNeedsLayout()
            controller?.scheduleMarginLayout()
        }
    }

    override func draw(_ rect: CGRect) {
        super.draw(rect)
        hadTablesAtLastDisplay = controller?.storage.tables.hasTables == true
    }

    override func setNeedsDisplay(_ rect: CGRect) {
        var rect = rect
        if hadTablesAtLastDisplay || controller?.storage.tables.hasTables == true {
            rect.origin.x = bounds.minX
            rect.size.width = bounds.width
        } else if let reach = (layoutManager as? MarkdownLayoutManager)?.opticalMarginReach, reach > 0 {
            let left = max(bounds.minX, textContainerInset.left - reach)
            if left < rect.minX {
                rect.size.width += rect.minX - left
                rect.origin.x = left
            }
        }
        super.setNeedsDisplay(rect)
    }

    /// UIKit's text-input and VoiceOver range geometry follows the rendered grid.
    override func firstRect(for range: UITextRange) -> CGRect {
        let start = offset(from: beginningOfDocument, to: range.start)
        let length = offset(from: range.start, to: range.end)
        guard let rect = (layoutManager as? MarkdownLayoutManager)?.tableRect(containing: NSRange(location: start, length: length)) else {
            return super.firstRect(for: range)
        }
        return rect.offsetBy(dx: textContainerInset.left, dy: textContainerInset.top)
    }

    /// The selection over a table is its touched rows across the grid's full drawn width (2026-11-12:
    /// the column's line fragments covered only a strip of a wide table); the rest is UIKit's.
    override func selectionRects(for range: UITextRange) -> [UITextSelectionRect] {
        let rects = super.selectionRects(for: range)
        let start = offset(from: beginningOfDocument, to: range.start)
        let chars = NSRange(location: start, length: offset(from: range.start, to: range.end))
        guard chars.length > 0, let lm = layoutManager as? MarkdownLayoutManager, controller != nil,
              !lm.wholeTables(in: chars).isEmpty else { return rects }
        let inset = CGPoint(x: textContainerInset.left, y: textContainerInset.top)
        let tables = lm.wholeTables(in: chars).compactMap { lm.tableLineSpan($0)?.offsetBy(dx: inset.x, dy: inset.y) }
        let rows = lm.tableRowRects(for: chars).map { $0.offsetBy(dx: inset.x, dy: inset.y) }
        var kept = rects.filter { selection in MarkdownLayoutManager.cutting(tables, from: [selection.rect]) == [selection.rect] }
        let startsInTable = !rects.isEmpty && !kept.contains { $0.containsStart }
        let endsInTable = !rects.isEmpty && !kept.contains { $0.containsEnd }
        kept += rows.enumerated().map { index, rect in
            WideSelectionRect(rect: rect, containsStart: startsInTable && index == 0, containsEnd: endsInTable && index == rows.count - 1)
        }
        return kept.sorted { $0.rect.minY < $1.rect.minY }
    }

    func installTableAssistant() {
        let item = UIBarButtonItem(title: "Table", style: .plain, target: self, action: #selector(insertTableCommand))
        inputAssistantItem.trailingBarButtonGroups.append(UIBarButtonItemGroup(barButtonItems: [item], representativeItem: nil))
    }

    @objc private func insertTableCommand() { _ = controller?.insertTable() }

    /// A `caretWidth` caret spanning the text of its line (`caretSpan`; draw-only: the text never moves).
    override func caretRect(for position: UITextPosition) -> CGRect {
        var rect = super.caretRect(for: position)
        rect.size.width = theme.caretWidth
        let index = offset(from: beginningOfDocument, to: position)
        if let lm = layoutManager as? MarkdownLayoutManager, let beside = lm.imageCaretRect(at: index, width: theme.caretWidth) {
            return beside.offsetBy(dx: textContainerInset.left, dy: textContainerInset.top)
        }
        guard let span = layoutManager.caretSpan(at: index, typingFont: typingAttributes[.font] as? UIFont,
                                                 typingParagraph: typingAttributes[.paragraphStyle] as? NSParagraphStyle) else { return rect }
        rect.origin.y = textContainerInset.top + span.top
        rect.size.height = span.height
        return rect
    }

    /// The controller's `topPadding` or `sidePadding` changed.
    func refreshInset() { setNeedsLayout() }

    /// Whether the caret at `range`'s start is already on screen (its caret rect, `caretSpan`).
    /// UIKit's `scrollRangeToVisible` right after an edit (Return in a list) measured a range TextKit
    /// had not laid out again and flung a long note to its title, and the next key flung it back.
    func caretIsVisible(_ range: NSRange) -> Bool {
        guard let start = position(from: beginningOfDocument, offset: range.location) else { return false }
        let caret = caretRect(for: start)
        guard !caret.isNull, caret.origin.y.isFinite else { return false }
        let visible = bounds.inset(by: adjustedContentInset)
        return caret.minY >= visible.minY && caret.maxY <= visible.maxY
    }

    /// UITextView puts back the offset it recorded whenever its container's size changes in the
    /// passes after the first layout: the place is applied again on the next turns until it holds.
    private func settlePlace(tries: Int) {
        guard !settlingPlace else { return }
        settlingPlace = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.settlingPlace = false
            guard let place = self.pendingPlace, self.window != nil else { return }
            let before = self.contentOffset.y
            self.scroll(to: place)
            if abs(self.contentOffset.y - before) < 1 || tries <= 1 { self.pendingPlace = nil } else { self.settlePlace(tries: tries - 1) }
        }
    }

    /// A new size keeps the text at the top of the viewport: UITextView answers a frame change by
    /// putting back an offset it recorded earlier (an unfolded Duo whose sidebar settles beside the
    /// note resized the view after its place had been taken and threw the reader back near the
    /// top, 2026-11-14). The place is read before the change and applied by the next layout, as a
    /// shell swap's is; a view resting at its start is left to `layoutSubviews`.
    override var frame: CGRect {
        get { super.frame }
        set {
            guard newValue.size != super.frame.size, let place = placeToKeep() else { super.frame = newValue; return }
            super.frame = newValue
            keep(place)
        }
    }

    override var bounds: CGRect {
        get { super.bounds }
        set {
            guard newValue.size != super.bounds.size, let place = placeToKeep() else { super.bounds = newValue; return }
            super.bounds = newValue
            keep(place)
        }
    }

    private func placeToKeep() -> EditorController.ViewPlace? {
        guard let controller, controller.textView === self, window != nil, !wantsStart, bounds.height > 0,
              contentOffset.y > topRoom - adjustedContentInset.top + 0.5 else { return nil }
        return controller.place(of: self)
    }

    private func keep(_ place: EditorController.ViewPlace) {
        pendingPlace = place
        setNeedsLayout()
    }

    /// `place.topCharacter`'s line at the viewport's top, `place.topOffset` below it.
    private func scroll(to place: EditorController.ViewPlace) {
        var y = place.topOffset
        // `textStorage` is the view's own empty storage: the note is the layout manager's.
        let length = layoutManager.textStorage?.length ?? 0
        if length > 0 {
            // Laid out up to that line, so its position is exact and the content reaches it.
            let character = min(place.topCharacter, length - 1)
            layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: character + 1))
            y += layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: character), effectiveRange: nil).minY
        }
        contentOffset.y = max(-adjustedContentInset.top, y + textContainerInset.top - adjustedContentInset.top)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let compact = bounds.width < theme.editorCompactWidth
        let side = controller?.sidePadding.map { EditorController.paneColumnSide(width: bounds.width, pad: $0, measure: theme.editorMeasure) }
            ?? theme.editorColumnInset(paneWidth: bounds.width)
        var top = controller?.topPadding ?? (compact ? theme.space6 : theme.editorPadTop)
        var bottom = (bounds.height * theme.editorPadBottom).rounded()
        var room: CGFloat = 0
        if let options = controller?.typewriter, options.scrolling {
            // Room for the first and last line to reach the Typewriter position.
            let adjusted = adjustedContentInset
            let t = Typewriter.insets(viewportHeight: bounds.height - adjusted.top - adjusted.bottom,
                                      fraction: options.position.fraction(theme),
                                      lineHeight: theme.editorSize * theme.editorLineHeight, minimum: 0)
            top = max(top, t.top)
            bottom = max(bottom, t.bottom)
        } else {
            // Room above the first line that only scrolling reaches (as on the Mac); a short note
            // keeps enough room below for it to scroll off screen.
            room = max(0, bottom - top)
            let used = (layoutManager.usedRect(for: textContainer).height).rounded(.up)
            bottom = max(bottom, bounds.height - adjustedContentInset.top - adjustedContentInset.bottom - top - used)
        }
        // The offset that keeps the text still as the room above it changes, measured now and set
        // after the new inset: setting the inset resizes the content, and UITextView then restores
        // its own recorded offset over one set before it (Open Beside's left note sat 26 pt low).
        var heldOffset: CGFloat?
        if room != topRoom {
            let delta = room - topRoom
            // A pane's result (`staysAtStart`) resting at its start stays at its start, so its
            // first line keeps sitting at the pane's top padding.
            let restsAtStart = controller?.staysAtStart == true && contentOffset.y <= topRoom - adjustedContentInset.top + 0.5
            topRoom = room
            if bounds.height > 0 {
                heldOffset = restsAtStart ? room - adjustedContentInset.top : max(-adjustedContentInset.top, contentOffset.y + delta)
            }
        }
        top += room
        // The column keeps its width (`2 * side` of padding in all); margin notes move it left.
        let left = marginColumn ? theme.editorColumnLeft(paneWidth: bounds.width, margins: true) : (controller?.sidePadding ?? side)
        let inset = UIEdgeInsets(top: top, left: left, bottom: bottom, right: 2 * side - left)
        let insetChanged = textContainerInset != inset
        if insetChanged { textContainerInset = inset }
        if let heldOffset { contentOffset.y = heldOffset }
        // Where the container sits in the pane: a wide table keeps clear of the rail's margin in
        // the pane's coordinates (`MarkdownLayoutManager.tableRect`).
        (layoutManager as? MarkdownLayoutManager)?.containerLeft = left
        if let controller {
            controller.columnWidthChanged(bounds.width - 2 * side,
                                          tableAvailableWidth: controller.tableRoom(paneWidth: bounds.width, column: bounds.width - 2 * side))
            controller.updateOpticalMargins(columnLeft: left)
        }
        if insetChanged { controller?.repositionTableCellEditor() }
        if wantsStart, bounds.height > 0 {
            wantsStart = false
            contentOffset.y = topRoom - adjustedContentInset.top
        }
        if let place = pendingPlace, bounds.height > 0, window != nil {
            scroll(to: place)
            settlePlace(tries: 10)
        }
        controller?.editorViewportDidLayout()
        if let controller, controller.textView === self {
            controller.handwriting?.follow(self)
            controller.markupInk?.follow(self)
            controller.markupOverlay?.layoutChanged()
            controller.paneLaidOut(width: bounds.width)
            if insetChanged { controller.scheduleMarginLayout() }
        }
    }

    // Hardware keys: selection changes while a key is down are keyboard moves (Typewriter re-centers).
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        controller?.selectionBar.dismiss()
        controller?.typewriterKeystroke()
        controller?.keyIsDown = true
        if let key = presses.first?.key {
            if key.keyCode == .keyboardDownArrow, controller?.enterTableFromCaret(forward: true) == true { return }
            if key.keyCode == .keyboardUpArrow, controller?.enterTableFromCaret(forward: false) == true { return }
        }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        controller?.keyIsDown = false
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        controller?.keyIsDown = false
        super.pressesCancelled(presses, with: event)
    }

    /// While Typewriter holds the caret line it does the scrolling (after layout settles).
    override func scrollRangeToVisible(_ range: NSRange) {
        if controller?.typewriterOwnsScrolling != true { super.scrollRangeToVisible(range) }
    }

    override func scrollRectToVisible(_ rect: CGRect, animated: Bool) {
        if controller?.typewriterOwnsScrolling != true { super.scrollRectToVisible(rect, animated: animated) }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if !appearanceObserverRegistered {
            appearanceObserverRegistered = true
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: EditorTextView, _) in
                self.controller?.updateAppearance(dark: self.traitCollection.userInterfaceStyle == .dark)
            }
        }
        if window != nil {
            controller?.updateAppearance(dark: traitCollection.userInterfaceStyle == .dark)
        }
        if let controller, controller.textView === self, window != nil { controller.markupOverlayFollowsView() }
        controller?.selectionBar.installTouchObserver(on: self)
        // SwiftUI inserts the view inside its own update: take the keyboard on the next turn.
        DispatchQueue.main.async { [weak self] in self?.controller?.applyFocus() }
    }

    override func deleteBackward() {
        if controller?.deleteAroundHidden(forward: false) != true { super.deleteBackward() }
    }

    /// Committing marked text (an accepted prediction, a finished composition) is an edit.
    override func unmarkText() {
        super.unmarkText()
        controller?.markingMayHaveEnded()
    }

    /// Copy of a selection holding a table or a picture: whole Markdown blocks, with the note's
    /// folder for a paste elsewhere (2026-11-12, as on the Mac). Prose alone copies as before.
    override func copy(_ sender: Any?) {
        guard let controller, let markdown = controller.copiedMarkdown() else { return super.copy(sender) }
        var item: [String: Any] = [UTType.utf8PlainText.identifier: markdown]
        if let folder = controller.imageFolder?.path { item[EditorController.sourceFolderType] = folder }
        UIPasteboard.general.setItems([item])
    }

    // Pictures: Paste (the edit menu, ⌘V) saves the file beside the note and inserts `![](name)`.
    override func paste(_ sender: Any?) {
        let board = UIPasteboard.general
        if let text = board.string,
           let rewritten = controller?.pastedMarkdown(text, from: board.value(forPasteboardType: EditorController.sourceFolderType) as? String) {
            insertText(rewritten)
            return
        }
        let html = board.data(forPasteboardType: UTType.html.identifier).flatMap { String(data: $0, encoding: .utf8) }
        if controller?.pasteTable(html: html, text: board.string) == true { return }
        let images = EditorController.pasteboardImages()
        if !images.isEmpty, controller?.insertImages(images, undoName: "Paste Image") == true { return }
        super.paste(sender)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)), isEditable, controller?.saveImages != nil,
           UIPasteboard.general.hasImages, !UIPasteboard.general.hasStrings { return true }
        return super.canPerformAction(action, withSender: sender)
    }

    /// Shift-Tab on a hardware keyboard un-nests a list item.
    override var keyCommands: [UIKeyCommand]? {
        let backtab = UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(outdentList))
        backtab.wantsPriorityOverSystemBehavior = true
        let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escapePressed))
        return (super.keyCommands ?? []) + [backtab, escape]
    }

    @objc private func escapePressed() {
        if controller?.selectionBar.isVisible == true { controller?.selectionBar.dismiss(); return }
        _ = controller?.onEscape?()
    }

    @objc private func outdentList() {
        _ = controller?.indentList(outdent: true)
    }
}

extension EditorController: UITextDropDelegate {
    /// Image types read from the pasteboard or a drop, in order of preference, with their extension.
    static let imageTypes: [(UTType, String)] = [(.png, "png"), (.jpeg, "jpg"), (.heic, "heic"), (.gif, "gif"), (.webP, "webp"), (.tiff, "tiff")]

    /// The pictures on the general pasteboard (none when it holds text: that pastes as text).
    static func pasteboardImages() -> [IncomingImage] {
        let board = UIPasteboard.general
        guard board.hasImages, !board.hasStrings else { return [] }
        var out: [IncomingImage] = []
        for item in board.items {
            if let (type, ext) = imageTypes.first(where: { item[$0.0.identifier] != nil }) {
                if let data = item[type.identifier] as? Data { out.append(IncomingImage(data: data, ext: ext)) }
                else if let image = item[type.identifier] as? UIImage, let data = image.pngData() { out.append(IncomingImage(data: data, ext: "png")) }
            }
        }
        if out.isEmpty { out = (board.images ?? []).compactMap { $0.pngData() }.map { IncomingImage(data: $0, ext: "png") } }
        return out
    }

    private static func dropBringsImages(_ session: UIDropSession) -> Bool {
        session.hasItemsConforming(toTypeIdentifiers: [UTType.image.identifier])
            && !session.hasItemsConforming(toTypeIdentifiers: [UTType.plainText.identifier])
    }

    func textDroppableView(_ textDroppableView: UIView & UITextDroppable, proposalForDrop drop: UITextDropRequest) -> UITextDropProposal {
        guard isEditable, saveImages != nil, Self.dropBringsImages(drop.dropSession) else { return drop.suggestedProposal }
        let proposal = UITextDropProposal(operation: .copy)
        proposal.dropPerformer = .delegate
        return proposal
    }

    func textDroppableView(_ textDroppableView: UIView & UITextDroppable, willPerformDrop drop: UITextDropRequest) {
        guard isEditable, saveImages != nil, Self.dropBringsImages(drop.dropSession), let tv = textView else { return }
        let index = tv.offset(from: tv.beginningOfDocument, to: drop.dropPosition)
        let providers = drop.dropSession.items.map(\.itemProvider)
        Task { @MainActor [weak self] in
            var images: [IncomingImage] = []
            for provider in providers {
                guard let (type, ext) = Self.imageTypes.first(where: { provider.hasItemConformingToTypeIdentifier($0.0.identifier) }),
                      let data = await Self.loadData(provider, type: type) else { continue }
                images.append(IncomingImage(data: data, ext: ext))
            }
            self?.insertImages(images, at: NSRange(location: index, length: 0), undoName: "Drop Image")
        }
    }

    private static func loadData(_ provider: NSItemProvider, type: UTType) async -> Data? {
        await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in continuation.resume(returning: data) }
        }
    }
}

struct MarkdownEditor: UIViewRepresentable {
    let controller: EditorController
    func makeUIView(context: Context) -> UITextView { controller.makeTextView() }
    func updateUIView(_ view: UITextView, context: Context) {}
    static func dismantleUIView(_ view: UITextView, coordinator: ()) {
        guard let tv = view as? EditorTextView else { return }
        tv.controller?.textViewDismantled(tv)
    }
}
#endif

// MARK: - VoiceOver: the Headings rotor and Dynamic Type

#if os(macOS)
extension EditorController: @preconcurrency NSAccessibilityCustomRotorItemSearchDelegate {
    func rotor(_ rotor: NSAccessibilityCustomRotor,
               resultFor searchParameters: NSAccessibilityCustomRotor.SearchParameters) -> NSAccessibilityCustomRotor.ItemResult? {
        guard let tv = textView,
              let line = rotorHeading(from: searchParameters.currentItem?.targetRange.location,
                                      forward: searchParameters.searchDirection == .next) else { return nil }
        let result = NSAccessibilityCustomRotor.ItemResult(targetElement: tv)
        result.targetRange = line
        result.customLabel = EditorAccessibility.spoken(storage, range: line)
        return result
    }
}
#else
extension EditorController {
    func headingsRotor(_ tv: UITextView) -> UIAccessibilityCustomRotor {
        UIAccessibilityCustomRotor(systemType: .heading) { [weak self, weak tv] predicate in
            MainActor.assumeIsolated {
                guard let self, let tv else { return nil }
                let current = predicate.currentItem.targetRange.map { tv.offset(from: tv.beginningOfDocument, to: $0.start) }
                guard let line = self.rotorHeading(from: current, forward: predicate.searchDirection == .next),
                      let start = tv.position(from: tv.beginningOfDocument, offset: line.location),
                      let end = tv.position(from: start, offset: line.length),
                      let range = tv.textRange(from: start, to: end) else { return nil }
                return UIAccessibilityCustomRotorItemResult(targetElement: tv, targetRange: range)
            }
        }
    }

    /// The reader changed their text size: restyle the note with fonts at the new size.
    /// Bold Text turned on or off (or found on when the view is made): the note re-styled with
    /// the bold face, as a text size change re-styles it. Nothing happens when it is unchanged.
    func applyBoldText(_ on: Bool) {
        guard on != theme.boldText else { return }
        theme.boldText = on
        markdownLayout?.theme = theme
        (textView as? EditorTextView)?.theme = theme
        contentSizeDidChange()
    }

    func contentSizeDidChange() {
        endTableCellEditing(commit: true)
        storage.replaceHighlighter(MarkdownHighlighter(theme: theme))
        textView?.typingAttributes = storage.highlighter.baseAttributes
        focusStyled = false
        textView?.setNeedsLayout()
    }
}
#endif
