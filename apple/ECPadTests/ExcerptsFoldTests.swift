import AppKit
import XCTest

/// "Supporting excerpts" blocks fold away (display only): heights on real line
/// fragments, caret rules, restyles, the chevron toggle, and snapshots
/// (`apple/build/snapshots/excerpts-*.png`).
@MainActor
final class ExcerptsFoldTests: XCTestCase {
    static let sample = "## 2026-09-01\n\n**Key points**\n\n- One. [1]\n\n**Supporting excerpts**\n\n> [1] Quote one.\n\n> [2] Quote two.\n\n## 2026-08-24\n\nNext."
    private static let label = MarkdownHighlighter.excerptsLabel

    // MARK: Helpers

    private func styled(_ s: String, configure: (NSMutableAttributedString) -> Void = { _ in }) -> NSMutableAttributedString {
        let text = NSMutableAttributedString(string: s)
        configure(text)
        _ = MarkdownHighlighter().highlight(text, around: NSRange(location: 0, length: text.length))
        return text
    }

    private func runs(_ text: NSAttributedString) -> [HiddenRun] {
        HiddenMarkup.runs(in: text, string: text.string as NSString, near: NSRange(location: 0, length: text.length))
    }

    private func folds(_ text: NSAttributedString) -> [NSRange] {
        runs(text).filter { $0.kind == .folded }.map(\.range)
    }

    private func loc(_ s: String, _ needle: String) -> Int { (s as NSString).range(of: needle).location }

    /// The fold of `sample`: from the label's line end to the blank line after the last quote.
    private var sampleFold: NSRange {
        let s = Self.sample
        let start = loc(s, Self.label) + (Self.label as NSString).length
        let end = loc(s, "> [2] Quote two.\n") + ("> [2] Quote two.\n" as NSString).length
        return NSRange(location: start, length: end - start)
    }

    private func reference(_ text: String, _ h: MarkdownHighlighter) -> NSAttributedString {
        let ref = NSMutableAttributedString(string: text, attributes: h.baseAttributes)
        _ = h.highlight(ref, around: NSRange(location: 0, length: ref.length))
        return ref
    }

    private func caret(_ p: Int) -> NSRange { NSRange(location: p, length: 0) }

    private func editor(_ text: String) -> (EditorController, EditorTextView, NSWindow) {
        let c = EditorController()
        let scroll = c.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 900), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = NSRect(x: 0, y: 0, width: 900, height: 900)
        window.contentView = scroll
        c.load(text, editable: true)
        let tv = c.textView as! EditorTextView
        tv.layoutManager!.ensureLayout(for: tv.textContainer!)
        return (c, tv, window)
    }

    /// Line fragment rect (text-container coordinates) holding character `i`.
    private func fragment(_ tv: NSTextView, at i: Int) -> CGRect {
        let lm = tv.layoutManager!
        lm.ensureLayout(for: tv.textContainer!)
        return lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: i), effectiveRange: nil)
    }

    // MARK: Heights

    func testCollapsedBlockIsNearZeroHeight() throws {
        let f = HeadingSpacingTests.fragments(Self.sample)
        for (i, frag) in f.enumerated() { print("fragment \(i): \(frag.chars.debugDescription) \(frag.height)") }
        let folded = Theme.standard.foldedLineHeight + 0.01
        // Folded text has null glyphs, which ride on the line break before them: the block is
        // four near-zero fragments (blank, quote, blank, quote) between the label and the
        // trailing blank line.
        let label = try XCTUnwrap(f.firstIndex { $0.chars.hasPrefix(Self.label) })
        let next = try XCTUnwrap(f.firstIndex { $0.chars.hasPrefix("## 2026-08-24") })
        XCTAssertEqual(next - label, 6)
        for i in (label + 1)..<(next - 1) { XCTAssertLessThanOrEqual(f[i].height, folded, "folded line \(i): \(f[i].chars.debugDescription)") }
        XCTAssertTrue(f[(label + 1)..<(next - 1)].contains { $0.chars.contains("Quote one") })
        XCTAssertTrue(f[(label + 1)..<(next - 1)].contains { $0.chars.contains("Quote two") })
        // The label, the blank line after the block and the next heading keep their normal heights.
        let body = f[1].height
        XCTAssertGreaterThan(body, 20)
        XCTAssertGreaterThan(f[label].height, 20)
        XCTAssertEqual(f[next - 1].height, body, accuracy: 0.5)
        XCTAssertGreaterThan(f[next].height, body)
    }

    /// Folded characters are null glyphs (neither typeset nor drawn); unfolding brings real glyphs
    /// back, folding again nulls them, and a fold the background pass styles later is nulled too.
    func testFoldedGlyphsAreNotLaidOut() throws {
        let (c, tv, window) = editor(Self.sample)
        defer { window.close() }
        let lm = tv.layoutManager!
        let quote = loc(Self.sample, "Quote one")
        func property(_ i: Int) -> NSLayoutManager.GlyphProperty {
            lm.ensureLayout(for: tv.textContainer!)
            return lm.propertyForGlyph(at: lm.glyphIndexForCharacter(at: i))
        }
        XCTAssertTrue(lm.delegate === lm)
        XCTAssertEqual(property(quote), .null)
        XCTAssertNotEqual(property(loc(Self.sample, "Key points")), .null)
        let newline = loc(Self.sample, "Quote one.\n") + 10
        XCTAssertTrue(property(newline).contains(.controlCharacter), "line breaks stay, so folded lines stay lines")
        _ = c.toggleExcerpts(at: loc(Self.sample, Self.label))
        XCTAssertEqual(property(quote), [])
        _ = c.toggleExcerpts(at: loc(Self.sample, Self.label))
        XCTAssertEqual(property(quote), .null)

        var text = BenchmarkLibrary.markdown(bytes: 40_000, seed: 5) + "\n\n**Supporting excerpts**\n\n"
        for n in 1...30 { text += "> [\(n)] Quote number \(n).\n\n" }
        text += "## After\n"
        c.load(text, editable: true)
        let late = loc(text, "Quote number 5")
        XCTAssertNotNil(c.storage.highlightFrontier)
        lm.ensureGlyphs(forCharacterRange: NSRange(location: 0, length: c.storage.length))
        XCTAssertEqual(lm.propertyForGlyph(at: lm.glyphIndexForCharacter(at: late)), [], "not styled yet")
        c.storage.finishHighlighting()
        XCTAssertEqual(property(late), .null)
    }

    // MARK: Highlighter

    func testFoldRunCoversQuotesAndBlankLinesBetweenThem() {
        let t = styled(Self.sample)
        XCTAssertEqual(folds(t), [sampleFold])
        XCTAssertEqual(t.attribute(.mdExcerpts, at: loc(Self.sample, Self.label), effectiveRange: nil) as? String,
                       MarkdownHighlighter.Excerpts.collapsed)
        // Folded quotes draw no quote rule.
        XCTAssertNil(t.attribute(.mdBlock, at: loc(Self.sample, "> [1]"), effectiveRange: nil))
    }

    func testFoldEndsAtEndOfNote() {
        let s = "**Supporting excerpts**\n\n> [1] a\n\n> [2] b"
        let t = styled(s)
        let start = (Self.label as NSString).length
        XCTAssertEqual(folds(t), [NSRange(location: start, length: (s as NSString).length - start)])
    }

    func testExpandedLabelHasNoFold() {
        let t = styled(Self.sample) { text in
            text.addAttribute(.mdExcerpts, value: MarkdownHighlighter.Excerpts.expanded,
                              range: NSRange(location: self.loc(Self.sample, Self.label), length: (Self.label as NSString).length))
        }
        XCTAssertEqual(folds(t), [])
        XCTAssertEqual(t.attribute(.mdExcerpts, at: loc(Self.sample, Self.label), effectiveRange: nil) as? String,
                       MarkdownHighlighter.Excerpts.expanded)
        XCTAssertEqual(t.attribute(.mdBlock, at: loc(Self.sample, "> [1]"), effectiveRange: nil) as? String, MarkdownHighlighter.Block.quote)
    }

    func testLabelWithoutQuotesIsPlainBold() {
        for s in ["**Supporting excerpts**\n\nJust prose.", "**Supporting excerpts**", "**Supporting excerpts**\n\n## Next"] {
            let t = styled(s)
            XCTAssertNil(t.attribute(.mdExcerpts, at: 0, effectiveRange: nil), s.debugDescription)
            XCTAssertEqual(folds(t), [], s.debugDescription)
        }
    }

    func testLabelInsideCodeFenceIsIgnored() {
        let t = styled("```\n**Supporting excerpts**\n\n> [1] a\n```\n")
        XCTAssertNil(t.attribute(.mdExcerpts, at: 4, effectiveRange: nil))
        XCTAssertEqual(folds(t), [])
    }

    func testEditsRestyleLikeAFreshHighlight() {
        let storage = MarkdownTextStorage()
        storage.load(Self.sample)
        // A new quote after the trailing blank line joins the fold.
        let trailing = NSMaxRange(sampleFold) + 1
        storage.replaceCharacters(in: caret(trailing), with: "> [3] Three.\n\n")
        XCTAssertTrue(storage.isEqual(to: reference(storage.string, storage.highlighter)))
        XCTAssertEqual(folds(storage).first?.location, sampleFold.location)
        XCTAssertGreaterThan(NSMaxRange(folds(storage)[0]), loc(storage.string, "> [3]"))

        // A plain line between quotes splits the block: later quotes show.
        storage.replaceCharacters(in: caret(loc(storage.string, "> [2]")), with: "Plain.\n\n")
        XCTAssertTrue(storage.isEqual(to: reference(storage.string, storage.highlighter)))
        XCTAssertEqual(storage.attribute(.mdBlock, at: loc(storage.string, "> [2]"), effectiveRange: nil) as? String,
                       MarkdownHighlighter.Block.quote)

        // Deleting the label unfolds everything.
        storage.replaceCharacters(in: NSRange(location: loc(storage.string, Self.label), length: (Self.label as NSString).length), with: "")
        XCTAssertTrue(storage.isEqual(to: reference(storage.string, storage.highlighter)))
        XCTAssertEqual(folds(storage), [])
    }

    func testTypingTheFirstQuoteFoldsAndRemovingItUnfolds() {
        let storage = MarkdownTextStorage()
        storage.load("**Supporting excerpts**\n\nx\n\nAfter.")
        XCTAssertEqual(folds(storage), [])
        storage.replaceCharacters(in: NSRange(location: loc(storage.string, "\nx\n") + 1, length: 1), with: "> [1] q")
        XCTAssertTrue(storage.isEqual(to: reference(storage.string, storage.highlighter)))
        XCTAssertEqual(folds(storage).count, 1)
        storage.replaceCharacters(in: NSRange(location: loc(storage.string, ">"), length: 1), with: "")
        XCTAssertTrue(storage.isEqual(to: reference(storage.string, storage.highlighter)))
        XCTAssertEqual(folds(storage), [])
    }

    func testChunkedHighlightAcrossALongBlock() {
        var text = BenchmarkLibrary.markdown(bytes: 20_000, seed: 5) + "\n\n**Supporting excerpts**\n\n"
        for n in 1...300 { text += "> [\(n)] Quote number \(n), long enough to matter.\n\n" }
        text += "## After\n\nDone."
        let label = loc(text, Self.label)
        XCTAssertLessThan(label, MarkdownTextStorage.highlightChunk)
        XCTAssertGreaterThan((text as NSString).length, MarkdownTextStorage.highlightChunk + 10_000)
        let storage = MarkdownTextStorage()
        storage.load(text)
        storage.finishHighlighting()
        XCTAssertTrue(storage.isEqual(to: reference(text, storage.highlighter)))
        let fold = folds(storage)
        XCTAssertEqual(fold.first?.location, label + (Self.label as NSString).length)
        XCTAssertEqual(fold.first.map(NSMaxRange), loc(text, "## After") - 1)
    }

    // MARK: Caret (HiddenMarkup)

    func testCaretStepsOverAFoldInOneStep() {
        let t = styled(Self.sample)
        let ns = t.string as NSString
        let r = runs(t)
        let fold = sampleFold
        let labelEnd = fold.location - 2  // before the closing `**`
        XCTAssertEqual(HiddenMarkup.step(from: labelEnd, forward: true, in: ns, r), NSMaxRange(fold))
        XCTAssertEqual(HiddenMarkup.step(from: fold.location, forward: true, in: ns, r), NSMaxRange(fold))
        XCTAssertEqual(HiddenMarkup.step(from: NSMaxRange(fold), forward: false, in: ns, r), labelEnd)
        // Past the fold, stepping is normal again.
        XCTAssertEqual(HiddenMarkup.step(from: NSMaxRange(fold), forward: true, in: ns, r), NSMaxRange(fold) + 1)
    }

    func testSnapLeavesAFold() {
        let r = runs(styled(Self.sample))
        let fold = sampleFold
        let inside = loc(Self.sample, "Quote one")
        XCTAssertEqual(HiddenMarkup.snap(caret(inside), from: caret(fold.location - 2), r), caret(NSMaxRange(fold)))
        XCTAssertEqual(HiddenMarkup.snap(caret(inside), from: caret(NSMaxRange(fold) + 1), r), caret(fold.location))
        XCTAssertEqual(HiddenMarkup.snap(caret(inside), from: caret(inside), r), caret(fold.location))
    }

    func testDeleteKeysNeverEatAFold() {
        let t = styled(Self.sample)
        let ns = t.string as NSString
        let r = runs(t)
        let fold = sampleFold
        XCTAssertEqual(HiddenMarkup.deleteBackward(at: NSMaxRange(fold), in: ns, r),
                       HiddenMarkup.Edit(delete: caret(NSMaxRange(fold)), caret: fold.location))
        XCTAssertEqual(HiddenMarkup.deleteForward(at: fold.location, in: ns, r),
                       HiddenMarkup.Edit(delete: caret(fold.location), caret: NSMaxRange(fold)))
        XCTAssertEqual(HiddenMarkup.deleteForward(at: fold.location - 2, in: ns, r),
                       HiddenMarkup.Edit(delete: caret(fold.location - 2), caret: NSMaxRange(fold)))
    }

    func testSelectingAcrossAFoldIsAVisibleChange() {
        let r = runs(styled(Self.sample))
        let fold = sampleFold
        XCTAssertFalse(HiddenMarkup.changedOnlyHidden(from: caret(fold.location - 2),
                                                      to: NSRange(location: fold.location - 2, length: 3), r))
        XCTAssertEqual(HiddenMarkup.snap(NSRange(location: fold.location - 2, length: 3), from: caret(fold.location - 2), r),
                       NSRange(location: fold.location - 2, length: NSMaxRange(fold) - fold.location + 2))
    }

    // MARK: Text view

    func testToggleByIndexFlipsTheFoldAndKeepsTheSelection() {
        let (c, tv, window) = editor(Self.sample)
        defer { window.close() }
        let quote = loc(Self.sample, "> [1]")
        XCTAssertLessThanOrEqual(fragment(tv, at: quote).height, 2)
        tv.setSelectedRange(caret(3))
        XCTAssertTrue(c.toggleExcerpts(at: loc(Self.sample, "excerpts")))
        XCTAssertEqual(folds(c.storage), [])
        XCTAssertGreaterThan(fragment(tv, at: quote).height, 20)
        XCTAssertEqual(tv.selectedRange(), caret(3))
        XCTAssertEqual(c.text, Self.sample, "folding never changes the text")
        XCTAssertTrue(c.toggleExcerpts(at: loc(Self.sample, Self.label)))
        XCTAssertEqual(folds(c.storage), [sampleFold])
        XCTAssertLessThanOrEqual(fragment(tv, at: quote).height, 2)
        XCTAssertEqual(tv.selectedRange(), caret(3))
        XCTAssertFalse(c.toggleExcerpts(at: quote), "only the label line toggles")
    }

    func testPointHitTest() {
        let (c, tv, window) = editor(Self.sample)
        defer { window.close() }
        let labelLine = fragment(tv, at: loc(Self.sample, Self.label))
        XCTAssertNotNil(c.excerptsLabel(atContainerPoint: CGPoint(x: labelLine.midX, y: labelLine.midY)))
        // The chevron in the gutter is on the label line too.
        XCTAssertNotNil(c.excerptsLabel(atContainerPoint: CGPoint(x: labelLine.minX + 4, y: labelLine.midY)))
        _ = c.toggleExcerpts(at: loc(Self.sample, Self.label))
        let quoteLine = fragment(tv, at: loc(Self.sample, "> [1]"))
        XCTAssertNil(c.excerptsLabel(atContainerPoint: CGPoint(x: quoteLine.midX, y: quoteLine.midY)))
        let heading = fragment(tv, at: 0)
        XCTAssertNil(c.excerptsLabel(atContainerPoint: CGPoint(x: heading.midX, y: heading.midY)))
        XCTAssertNil(c.excerptsLabel(atContainerPoint: CGPoint(x: heading.midX, y: -10)), "top padding")
    }

    func testClickOnTheLabelToggles() throws {
        let (c, tv, window) = editor(Self.sample)
        defer { window.close() }
        let line = fragment(tv, at: loc(Self.sample, Self.label))
        let origin = tv.textContainerOrigin
        let inWindow = tv.convert(NSPoint(x: line.midX + origin.x, y: line.midY + origin.y), to: nil)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: inWindow, modifierFlags: [], timestamp: 0,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                     clickCount: 1, pressure: 1))
        tv.mouseDown(with: event)
        XCTAssertEqual(folds(c.storage), [])
        tv.mouseDown(with: event)
        XCTAssertEqual(folds(c.storage), [sampleFold])
    }

    func testCollapsingMovesACaretOutOfTheQuotes() {
        let (c, tv, window) = editor(Self.sample)
        defer { window.close() }
        _ = c.toggleExcerpts(at: loc(Self.sample, Self.label))
        tv.setSelectedRange(caret(loc(Self.sample, "Quote two")))
        XCTAssertTrue(c.toggleExcerpts(at: loc(Self.sample, Self.label)))
        XCTAssertEqual(tv.selectedRange(), caret(sampleFold.location))
    }

    func testSelectingInsideAFoldOpensIt() {
        let (c, tv, window) = editor(Self.sample)
        defer { window.close() }
        let quote = NSRange(location: loc(Self.sample, "Quote one"), length: 9)
        c.selection = quote
        XCTAssertEqual(folds(c.storage), [])
        XCTAssertEqual(c.storage.attribute(.mdExcerpts, at: loc(Self.sample, Self.label), effectiveRange: nil) as? String,
                       MarkdownHighlighter.Excerpts.expanded)
        XCTAssertEqual(tv.selectedRange(), quote)
    }

    func testReloadRecollapsesAndSnapsTheCaret() {
        let (c, tv, window) = editor(Self.sample)
        defer { window.close() }
        c.selection = caret(loc(Self.sample, "Quote two"))
        XCTAssertEqual(folds(c.storage), [])
        c.reloadKeepingSelection(Self.sample)
        XCTAssertEqual(folds(c.storage), [sampleFold])
        XCTAssertEqual(tv.selectedRange(), caret(sampleFold.location))
    }

    // MARK: Snapshots

    func testSnapshots() throws {
        for dark in [false, true] {
            let data = try XCTUnwrap(EditorSnapshotTests.render(Self.sample, dark: dark, size: NSSize(width: 900, height: 700)))
            print("snapshot: \(try EditorSnapshotTests.write(data, name: "excerpts-collapsed-\(dark ? "dark" : "light")").path)")
        }
        let label = loc(Self.sample, Self.label)
        let data = try XCTUnwrap(EditorSnapshotTests.render(Self.sample, dark: true, size: NSSize(width: 900, height: 700)) {
            _ = $0.toggleExcerpts(at: label)
        })
        print("snapshot: \(try EditorSnapshotTests.write(data, name: "excerpts-expanded-dark").path)")
    }
}
