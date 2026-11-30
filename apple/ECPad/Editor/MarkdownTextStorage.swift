import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Plain text is the source of truth; attributes are derived.
///
/// On every character edit, `processEditing` re-highlights only the edited
/// paragraphs (expanded to paragraph boundaries, plus any following lines whose
/// code-fence state changed). A full load highlights everything once. Attribute
/// changes never touch the selection, so styling never fights the user.
final class MarkdownTextStorage: ECBackedTextStorage {
    private(set) var highlighter: MarkdownHighlighter
    private var isHighlighting = false
    /// The note's pictures (`EditorImages`), shared with every highlighter this storage gets.
    let images = EditorImages()
    /// The note's rendered pipe tables and their horizontal scroll positions.
    let tables = EditorTables()
    /// Where the note's excerpt boxes are (from the characters; kept through every edit).
    let excerptBoxes = ExcerptBoxIndex()

    init(highlighter: MarkdownHighlighter = MarkdownHighlighter()) {
        self.highlighter = highlighter
        super.init()
        highlighter.images = images
        highlighter.tables = tables
        highlighter.excerptBoxes = excerptBoxes
    }

    /// Never archived.
    required init?(coder: NSCoder) {
        return nil
    }

    #if os(macOS)
    /// Never created from a pasteboard (copy/paste goes through plain text).
    required init?(pasteboardPropertyList propertyList: Any, ofType type: NSPasteboard.PasteboardType) {
        return nil
    }
    #endif

    // MARK: Primitives (string, attributes, replace, setAttributes: ECBackedTextStorage.m)

    /// The backing characters without a Swift String copy (for per-keystroke range math).
    var nsString: NSString { backing.mutableString }

    /// Bumped on every character edit, so selection observers can tell typing from caret moves.
    private(set) var characterEditCount = 0

    /// Characters changed since the last `takeEdits()` (new coordinates; approximate
    /// when there was more than one edit, which `count` reports). Focus On restyles
    /// only around them.
    private var pendingEdit: NSRange?
    private var pendingEditCount = 0

    func takeEdits() -> (range: NSRange?, count: Int) {
        defer { pendingEdit = nil; pendingEditCount = 0 }
        return (pendingEdit, pendingEditCount)
    }

    /// After every character replacement: the old range and the new length (the Mac's margin
    /// notes keep their paragraphs through edits).
    var onReplace: ((_ range: NSRange, _ replacementLength: Int) -> Void)?

    /// The note's selection highlights (2026-11-12, `NoteHighlights`) by id, where their words are
    /// now: kept on them through every edit here (a passage edited inside grows or shrinks; one
    /// deleted is empty and not drawn), drawn behind the glyphs by `MarkdownLayoutManager`. Not an
    /// attribute, so restyling never drops them and they never change layout. A load clears them.
    var noteHighlights: [String: NSRange] = [:]

    override func didReplaceCharacters(in range: NSRange, replacementLength length: Int) {
        characterEditCount += 1
        tables.didReplaceCharacters(in: range, replacementLength: length)
        excerptBoxes.didReplaceCharacters(in: range, replacementLength: length, text: backing.mutableString)
        highlighter.didReplaceCharacters(in: range, replacementLength: length)
        if !noteHighlights.isEmpty {
            noteHighlights = isBulkLoad ? [:] : noteHighlights.mapValues { MarginParagraphs.shift($0, replacing: range, with: length) }
        }
        onReplace?(range, length)
        let changed = NSRange(location: range.location, length: length)
        pendingEdit = pendingEdit.map { NSUnionRange($0, changed) } ?? changed
        pendingEditCount += 1
    }

    // MARK: Highlighting

    override func processEditing() {
        var styled = NSRange(location: NSNotFound, length: 0)
        if editedMask.contains(.editedCharacters), !isHighlighting {
            isHighlighting = true
            if isBulkLoad {
                styled = beginChunkedHighlight()
            } else {
                styled = highlighter.highlight(backing, around: editedRange)
                advanceFrontier(past: styled, edit: editedRange, delta: changeInLength)
            }
            isHighlighting = false
        }
        super.processEditing()
        // Re-styling reaches past the typed characters (whole paragraphs, fence
        // cascades). Reporting that through `edited()` would widen `editedRange`, and
        // NSLayoutManager's selection fix-up then moves a mid-paragraph caret to the
        // end of the widened range on every keystroke. Invalidate the layout directly,
        // once editing has ended (`endEditing`).
        if styled.location != NSNotFound, styled.length > 0 {
            restyled = restyled.map { NSUnionRange($0, styled) } ?? styled
        }
    }

    /// Styled beyond the edit by the last `processEditing`, not yet invalidated.
    private var restyled: NSRange?

    /// `invalidateDisplay(forCharacterRange:)` maps characters to glyphs, which fills
    /// the glyph holes `invalidateGlyphs` just made. TextKit raises when it generates
    /// glyphs or layout while the storage is editing (and `processEditing` still is),
    /// so with non-contiguous layout (every UITextView) that crashed. Invalidate after.
    override func endEditing() {
        super.endEditing()
        guard let range = restyled else { return }
        restyled = nil
        invalidateLayout(range)
    }

    private func invalidateLayout(_ range: NSRange) {
        for lm in layoutManagers {
            lm.invalidateGlyphs(forCharacterRange: range, changeInLength: 0, actualCharacterRange: nil)
            lm.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
            lm.invalidateDisplay(forCharacterRange: range)
        }
    }

    /// Replace the whole document (sheet load or external change). A long note is
    /// styled from the top synchronously (what's on screen) and the rest in
    /// background chunks, so opening it never waits on the whole note.
    func load(_ text: String) {
        isBulkLoad = true
        replaceCharacters(in: NSRange(location: 0, length: length), with: text)
        isBulkLoad = false
    }

    // MARK: Background highlighting (long notes)

    /// Characters styled synchronously on load, and per background chunk.
    static let highlightChunk = 24_000

    private var isBulkLoad = false
    /// First character not yet styled by the background pass (nil when all styled).
    private(set) var highlightFrontier: Int?
    private var chunkScheduled = false

    private func beginChunkedHighlight() -> NSRange {
        let len = backing.length
        guard len > 0 else { highlightFrontier = nil; return NSRange(location: 0, length: 0) }
        // Everything starts as plain body text (new characters would otherwise
        // inherit whatever the first old character had, e.g. hidden markup).
        backing.setAttributes(highlighter.baseAttributes, range: NSRange(location: 0, length: len))
        let first = highlighter.highlight(backing, around: NSRange(location: 0, length: min(len, Self.highlightChunk)))
        highlightFrontier = NSMaxRange(first) < len ? NSMaxRange(first) : nil
        scheduleChunk()
        return NSRange(location: 0, length: len)
    }

    /// Keep the frontier in step with an edit: shift it, or move it past what the edit styled.
    private func advanceFrontier(past styled: NSRange, edit: NSRange, delta: Int) {
        guard var f = highlightFrontier else { return }
        if edit.location < f { f = max(edit.location, f + delta) }
        if styled.location != NSNotFound, styled.location <= f { f = max(f, NSMaxRange(styled)) }
        highlightFrontier = f < backing.length ? f : nil
    }

    private func scheduleChunk() {
        guard highlightFrontier != nil, !chunkScheduled else { return }
        chunkScheduled = true
        DispatchQueue.main.async { [weak self] in self?.highlightNextChunk() }
    }

    /// Style the next chunk after the frontier (tests call it to finish the pass).
    func highlightNextChunk() {
        chunkScheduled = false
        guard let from = highlightFrontier, from < backing.length else { highlightFrontier = nil; return }
        let styled = highlighter.highlight(backing, around: NSRange(location: from, length: min(Self.highlightChunk, backing.length - from)))
        highlightFrontier = NSMaxRange(styled) < backing.length ? NSMaxRange(styled) : nil
        // Attribute-only edit: layout managers restyle it; no caret moves (no length change).
        beginEditing()
        edited(.editedAttributes, range: styled, changeInLength: 0)
        endEditing()
        scheduleChunk()
    }

    /// Change display-only state on the backing (an excerpts fold) and restyle
    /// around it. Attribute-only: no character edit, undo step or autosave.
    func restyle(_ range: NSRange, mutating mutate: (NSMutableAttributedString) -> Void) {
        mutate(backing)
        let styled = highlighter.highlight(backing, around: range)
        advanceFrontier(past: styled, edit: range, delta: 0)
        beginEditing()
        edited(.editedAttributes, range: styled, changeInLength: 0)
        endEditing()
    }

    /// Restyle everything with `new` (iOS Dynamic Type changed the text size). Attribute-only,
    /// like `restyle`: no character edit, undo step or autosave; fold state is kept.
    func replaceHighlighter(_ new: MarkdownHighlighter) {
        tables.invalidateLayoutCache()
        new.images = images
        new.tables = tables
        new.excerptBoxes = excerptBoxes
        highlighter = new
        let all = NSRange(location: 0, length: backing.length)
        guard all.length > 0 else { return }
        highlightFrontier = nil
        let styled = highlighter.highlight(backing, around: all)
        beginEditing()
        edited(.editedAttributes, range: styled, changeInLength: 0)
        endEditing()
    }

    /// The image paragraphs' ranges (their characters, line breaks excluded).
    func imageRanges(in range: NSRange? = nil) -> [NSRange] {
        let area = range.map { NSIntersectionRange($0, NSRange(location: 0, length: backing.length)) } ?? NSRange(location: 0, length: backing.length)
        guard area.length > 0, backing.mutableString.range(of: "![", options: .literal, range: area).location != NSNotFound else { return [] }
        var out: [NSRange] = []
        backing.enumerateAttribute(.mdImage, in: area, options: []) { value, r, _ in
            if value != nil { out.append(r) }
        }
        return out
    }

    /// Rendered table source ranges. The source characters stay available to copy and save.
    func tableRanges(in range: NSRange? = nil) -> [NSRange] {
        let area = range.map { NSIntersectionRange($0, NSRange(location: 0, length: backing.length)) }
            ?? NSRange(location: 0, length: backing.length)
        guard area.length > 0 else { return [] }
        // The whole note: one without a pipe holds no table, so its attributes aren't walked. A
        // range asked for (a selection's, on every change) walks only its own runs.
        if range == nil, backing.mutableString.range(of: "|", options: .literal).location == NSNotFound { return [] }
        var out: [NSRange] = []
        backing.enumerateAttribute(.mdTable, in: area, options: []) { value, r, _ in
            if value != nil { out.append(r) }
        }
        return out
    }

    /// Recompute table measurement after the available view width or typography changes.
    @discardableResult
    func restyleTables() -> Bool {
        let ranges = tableRanges()
        guard !ranges.isEmpty else { return false }
        var styled: NSRange?
        for range in ranges {
            let done = highlighter.highlight(backing, around: range)
            styled = styled.map { NSUnionRange($0, done) } ?? done
        }
        guard let styled else { return false }
        beginEditing()
        edited(.editedAttributes, range: styled, changeInLength: 0)
        endEditing()
        // The custom block's geometry and null glyphs changed, even if its source and the
        // prose container width did not. Invalidate only after the storage finishes editing.
        invalidateLayout(styled)
        return true
    }

    /// Expose one table's pipes by explicit command, or render it again. Attribute-only.
    func setRawTable(_ range: NSRange?) {
        let old = highlighter.rawTableRange
        guard old != range else { return }
        highlighter.rawTableRange = range
        let affected: NSRange
        if let old, let range { affected = NSUnionRange(old, range) }
        else { affected = old ?? range ?? NSRange(location: 0, length: 0) }
        guard affected.length > 0 else { return }
        let styled = highlighter.highlight(backing, around: affected)
        beginEditing()
        edited(.editedAttributes, range: styled, changeInLength: 0)
        endEditing()
    }

    /// Restyle only the image paragraphs (the column width changed, a remote picture arrived):
    /// attribute-only, like `restyle`. False when there are none.
    @discardableResult
    func restyleImages() -> Bool {
        let ranges = imageRanges()
        guard !ranges.isEmpty else { return false }
        var styled: NSRange?
        for r in ranges {
            let done = highlighter.highlight(backing, around: r)
            styled = styled.map { NSUnionRange($0, done) } ?? done
        }
        guard let styled else { return false }
        beginEditing()
        edited(.editedAttributes, range: styled, changeInLength: 0)
        endEditing()
        return true
    }

    /// Finish the background pass now (search, tests).
    func finishHighlighting() {
        while highlightFrontier != nil { highlightNextChunk() }
    }
}

extension NSTextStorage {
    /// The characters as the storage holds them (`MarkdownTextStorage`'s backing string), for the
    /// editor's per-draw and per-caret range math: never through a Swift `String`.
    var uncopiedString: NSString { (self as? ECBackedTextStorage)?.backing.mutableString ?? mutableString }
}
