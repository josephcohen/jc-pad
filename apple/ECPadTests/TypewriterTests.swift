import AppKit
import XCTest

/// Typewriter Scrolling + Focus On: pure math, then the real NSTextView stack offscreen.
@MainActor
final class TypewriterTests: XCTestCase {
    private let theme = Theme.standard

    // MARK: Scroll target

    func testTargetOffsetPutsCaretLineAtFraction() {
        let line = CGRect(x: 0, y: 1000, width: 500, height: 20)
        let y = Typewriter.targetOffset(caretLine: line, viewportHeight: 800, fraction: 0.45, contentHeight: 5000)
        XCTAssertEqual(y, 1010 - 360)
        let upper = Typewriter.targetOffset(caretLine: line, viewportHeight: 800, fraction: 0.33, contentHeight: 5000)
        let lower = Typewriter.targetOffset(caretLine: line, viewportHeight: 800, fraction: 0.67, contentHeight: 5000)
        XCTAssertGreaterThan(upper, y)
        XCTAssertLessThan(lower, y)
    }

    func testTargetOffsetClampsAtDocumentStartAndEnd() {
        // Near the top the view can't scroll before the start.
        let top = CGRect(x: 0, y: 10, width: 500, height: 20)
        XCTAssertEqual(Typewriter.targetOffset(caretLine: top, viewportHeight: 800, fraction: 0.45, contentHeight: 5000), 0)
        // Near the end it can't scroll past it.
        let end = CGRect(x: 0, y: 1150, width: 500, height: 20)
        XCTAssertEqual(Typewriter.targetOffset(caretLine: end, viewportHeight: 800, fraction: 0.45, contentHeight: 1200), 400)
        // A document shorter than the viewport never scrolls.
        XCTAssertEqual(Typewriter.targetOffset(caretLine: end, viewportHeight: 800, fraction: 0.45, contentHeight: 300), 0)
        // iOS: a negative minimum (content inset) is honored.
        XCTAssertEqual(Typewriter.targetOffset(caretLine: top, viewportHeight: 800, fraction: 0.45, contentHeight: 5000, minOffset: -50), -50)
    }

    func testInsetsLetFirstAndLastLineReachThePosition() {
        let lineHeight: CGFloat = 25.6
        let i = Typewriter.insets(viewportHeight: 800, fraction: 0.45, lineHeight: lineHeight, minimum: 96)
        XCTAssertEqual(i.top, (360 - lineHeight / 2).rounded())
        XCTAssertEqual(i.bottom, (440 - lineHeight / 2).rounded())
        // First line at scroll 0: its middle is exactly at the position.
        XCTAssertEqual(i.top + lineHeight / 2, 360, accuracy: 1)
        // A short viewport keeps the normal padding.
        let small = Typewriter.insets(viewportHeight: 150, fraction: 0.45, lineHeight: lineHeight, minimum: 96)
        XCTAssertEqual(small.top, 96)
        XCTAssertEqual(small.bottom, 96)
    }

    func testFocusUnitCycles() {
        XCTAssertEqual(FocusUnit.off.next, .line)
        XCTAssertEqual(FocusUnit.line.next, .sentence)
        XCTAssertEqual(FocusUnit.sentence.next, .paragraph)
        XCTAssertEqual(FocusUnit.paragraph.next, .off)
    }

    // MARK: Focus ranges

    private func caret(_ p: Int) -> NSRange { NSRange(location: p, length: 0) }
    private func r(_ l: Int, _ n: Int) -> NSRange { NSRange(location: l, length: n) }

    private func styled(_ s: String) -> (NSString, [NSRange]) {
        let text = NSMutableAttributedString(string: s)
        _ = MarkdownHighlighter().highlight(text, around: NSRange(location: 0, length: text.length))
        let ns = text.string as NSString
        return (ns, HiddenMarkup.runs(in: text, string: ns, near: NSRange(location: 0, length: ns.length)).map(\.range))
    }

    func testOffHasNoRange() {
        XCTAssertNil(Typewriter.focusRange(.off, in: "abc", selection: caret(1)))
    }

    func testEmptyDocument() {
        for unit in [FocusUnit.line, .sentence, .paragraph] {
            XCTAssertEqual(Typewriter.focusRange(unit, in: "", selection: caret(0)), r(0, 0), "\(unit)")
        }
    }

    func testParagraph() {
        let ns = "One. Two.\nThree four.\n\nFive." as NSString
        XCTAssertEqual(Typewriter.focusRange(.paragraph, in: ns, selection: caret(12)), r(10, 11))
        // Caret at the very end of the note.
        XCTAssertEqual(Typewriter.focusRange(.paragraph, in: ns, selection: caret(ns.length)), r(23, 5))
        // Caret at the end of a line (before its newline) stays on that line.
        XCTAssertEqual(Typewriter.focusRange(.paragraph, in: ns, selection: caret(9)), r(0, 9))
        // A blank line focuses nothing: everything dims.
        XCTAssertEqual(Typewriter.focusRange(.paragraph, in: ns, selection: caret(22)), r(22, 0))
        // A selection across paragraphs keeps both.
        XCTAssertEqual(Typewriter.focusRange(.paragraph, in: ns, selection: r(2, 12)), r(0, 21))
    }

    func testParagraphAfterFinalNewline() {
        let ns = "Text\n" as NSString
        XCTAssertEqual(Typewriter.focusRange(.paragraph, in: ns, selection: caret(5)), r(5, 0))
    }

    func testSentence() {
        let ns = "One two. Three four. Five.\nNext line." as NSString
        XCTAssertEqual(Typewriter.focusRange(.sentence, in: ns, selection: caret(2)), r(0, 9))
        // Right after "One two. " the caret belongs to the next sentence.
        XCTAssertEqual(Typewriter.focusRange(.sentence, in: ns, selection: caret(9)), r(9, 12))
        // End of the paragraph: the last sentence (not the next line).
        XCTAssertEqual(Typewriter.focusRange(.sentence, in: ns, selection: caret(26)), r(21, 5))
        // End of the note.
        XCTAssertEqual(Typewriter.focusRange(.sentence, in: ns, selection: caret(ns.length)), r(27, 10))
        // Blank line.
        XCTAssertEqual(Typewriter.focusRange(.sentence, in: "A.\n\nB." as NSString, selection: caret(3)), r(3, 0))
    }

    func testLineUsesTheLayoutFragment() {
        let ns = "A long paragraph that wraps onto several visual lines.\nNext" as NSString
        XCTAssertEqual(Typewriter.focusRange(.line, in: ns, selection: caret(20), lineFragment: r(17, 20)), r(17, 20))
        // Without layout: the text line, minus its newline.
        XCTAssertEqual(Typewriter.focusRange(.line, in: ns, selection: caret(3)), r(0, 54))
    }

    func testHiddenMarkupAtEdgesJoinsTheUnit() {
        // "*Hi.* There." splits as "*Hi." | "* There.": the closing star joins the first sentence.
        let (ns, hidden) = styled("*Hi.* There now.")
        XCTAssertEqual(Typewriter.focusRange(.sentence, in: ns, selection: caret(2), hidden: hidden), r(0, 5))
        // A heading's hidden "# " joins a line fragment that starts after it.
        let (h, hh) = styled("# Title\nBody")
        XCTAssertEqual(Typewriter.focusRange(.line, in: h, selection: caret(4), lineFragment: r(2, 5), hidden: hh), r(0, 7))
        // A list prefix joins the paragraph (it's inside it already) and sentence 1.
        let (l, lh) = styled("- First. Second.")
        XCTAssertEqual(Typewriter.focusRange(.sentence, in: l, selection: caret(4), hidden: lh), r(0, 9))
    }

    func testDimmedRanges() {
        XCTAssertEqual(Typewriter.dimmedRanges(whole: r(0, 100), focus: r(10, 20)), [r(0, 10), r(30, 70)])
        XCTAssertEqual(Typewriter.dimmedRanges(whole: r(0, 100), focus: r(40, 0)), [r(0, 40), r(40, 60)])
        XCTAssertEqual(Typewriter.dimmedRanges(whole: r(50, 10), focus: r(0, 20)), [r(50, 10)])
        XCTAssertEqual(Typewriter.dimmedRanges(whole: r(10, 10), focus: r(0, 100)), [])
    }

    // MARK: NSTextView integration

    static let longNote: String = {
        var parts = ["# Long note\n"]
        for i in 1...60 {
            parts.append("### Entry \(i)\n")
            parts.append("Paragraph \(i) starts here. It has a second sentence that runs on for a while so it wraps. **Bold end.** Then a third.\n")
            if i % 7 == 0 { parts.append("- A bullet item\n- [ ] An open task\n") }
            if i % 11 == 0 { parts.append("```\nlet code = \(i)\n```\n") }
        }
        return parts.joined(separator: "\n")
    }()

    @MainActor private struct Harness {
        let controller: EditorController
        let window: NSWindow
        var tv: NSTextView { controller.textView! }
        var lm: MarkdownLayoutManager { controller.markdownLayout! }
        var clip: NSClipView { tv.enclosingScrollView!.contentView }
    }

    private func harness(_ text: String, options: TypewriterOptions) -> Harness {
        let controller = EditorController()
        controller.typewriterScrollDuration = 0
        let scroll = controller.makeScrollView()
        let size = NSSize(width: 900, height: 800)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = NSRect(origin: .zero, size: size)
        window.contentView = scroll
        controller.load(text, editable: true)
        controller.typewriter = options
        let h = Harness(controller: controller, window: window)
        h.lm.ensureLayout(for: h.tv.textContainer!)
        scroll.layoutSubtreeIfNeeded()
        controller.settleTypewriter()
        return h
    }

    /// Caret line middle, in viewport coordinates.
    private func caretY(_ h: Harness) -> CGFloat {
        let sel = h.controller.selection
        let line = h.controller.caretLine(at: sel.location)!.rect
        return line.midY + h.tv.textContainerOrigin.y - h.clip.bounds.origin.y
    }

    private func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }

    func testTypingKeepsCaretLineAtTheTypewriterPosition() throws {
        let h = harness(Self.longNote, options: TypewriterOptions(scrolling: true, position: .middle, focus: .off))
        defer { h.window.close() }
        let target = h.clip.bounds.height * theme.typewriterMiddle
        // Caret mid-note, then type words and new lines.
        h.controller.selection = NSRange(location: (Self.longNote as NSString).length / 2, length: 0)
        settle()
        XCTAssertEqual(caretY(h), target, accuracy: 2)
        for i in 0..<30 {
            h.tv.insertText(i % 5 == 4 ? "\n" : "word ", replacementRange: h.tv.selectedRange())
            settle()
            XCTAssertEqual(caretY(h), target, accuracy: 2, "keystroke \(i)")
        }
        // Keyboard caret moves re-center too.
        h.tv.moveUp(nil)
        h.tv.moveUp(nil)
        settle()
        XCTAssertEqual(caretY(h), target, accuracy: 2)
        // The first line can reach the position at the top of the note.
        h.controller.selection = NSRange(location: 2, length: 0)
        settle()
        XCTAssertEqual(caretY(h), target, accuracy: 2)
        // So can the last line at the end.
        h.controller.selection = NSRange(location: h.controller.storage.length, length: 0)
        settle()
        XCTAssertEqual(caretY(h), target, accuracy: 2)
    }

    func testWheelScrollReleasesUntilNextKeystroke() {
        let h = harness(Self.longNote, options: TypewriterOptions(scrolling: true, position: .middle, focus: .off))
        defer { h.window.close() }
        h.controller.releaseTypewriter()
        XCTAssertFalse(h.controller.typewriterOwnsScrolling)
        let before = h.clip.bounds.origin.y
        h.controller.selection = NSRange(location: 3000, length: 0)
        settle()
        XCTAssertFalse(h.controller.typewriterOwnsScrolling)
        h.controller.typewriterKeystroke()
        XCTAssertTrue(h.controller.typewriterOwnsScrolling)
        h.tv.insertText("x", replacementRange: h.tv.selectedRange())
        settle()
        XCTAssertNotEqual(h.clip.bounds.origin.y, before)
        XCTAssertEqual(caretY(h), h.clip.bounds.height * theme.typewriterMiddle, accuracy: 2)
    }

    private func glyphGeometry(_ h: Harness) -> [CGRect] {
        let lm = h.lm
        lm.ensureLayout(for: h.tv.textContainer!)
        var rects: [CGRect] = []
        lm.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: lm.numberOfGlyphs)) { rect, used, _, glyphs, _ in
            rects.append(rect)
            rects.append(used)
            rects.append(lm.boundingRect(forGlyphRange: glyphs, in: h.tv.textContainer!))
        }
        return rects
    }

    func testFocusChangesColorsOnly() throws {
        let h = harness(Self.longNote, options: TypewriterOptions())
        defer { h.window.close() }
        var edited = false
        h.controller.onChange = { edited = true }
        let storage = h.controller.storage
        let attrsBefore = NSAttributedString(attributedString: storage)
        let geometryBefore = glyphGeometry(h)
        let editsBefore = storage.characterEditCount

        let ns = storage.nsString
        let para = ns.range(of: "Paragraph 20 starts")
        for unit in [FocusUnit.paragraph, .sentence, .line] {
            h.controller.typewriter = TypewriterOptions(scrolling: false, position: .middle, focus: unit)
            for spot in [para.location + 3, para.location + 60, ns.range(of: "Paragraph 40").location, 5] {
                h.controller.selection = NSRange(location: spot, length: 0)
                h.controller.settleTypewriter()
                XCTAssertEqual(glyphGeometry(h), geometryBefore, "\(unit) at \(spot): glyphs moved")
            }
        }
        XCTAssertTrue(storage.isEqual(to: attrsBefore), "text storage attributes changed")
        XCTAssertEqual(storage.characterEditCount, editsBefore)
        XCTAssertFalse(h.tv.undoManager?.canUndo ?? false, "focus registered undo")
        XCTAssertFalse(edited, "focus marked the note edited")
    }

    func testFocusDimsOutsideTheUnitAndNeverHiddenMarkup() throws {
        let h = harness(Self.longNote, options: TypewriterOptions(scrolling: false, position: .middle, focus: .paragraph))
        defer { h.window.close() }
        let ns = h.controller.storage.nsString
        let para = ns.range(of: "Paragraph 20 starts")
        h.controller.selection = NSRange(location: para.location + 3, length: 0)
        h.controller.settleTypewriter()
        let lm = h.lm
        func dim(_ i: Int) -> Bool { lm.temporaryAttribute(.foregroundColor, atCharacterIndex: i, effectiveRange: nil) != nil }
        XCTAssertFalse(dim(para.location + 5), "focused paragraph dimmed")
        XCTAssertTrue(dim(ns.range(of: "Paragraph 19").location + 2))
        XCTAssertTrue(dim(ns.range(of: "Paragraph 21").location + 2))
        XCTAssertFalse(dim(0), "hidden '# ' got a color")
        let bold = ns.range(of: "**Bold end.**", range: NSRange(location: 0, length: para.location))
        XCTAssertFalse(dim(bold.location), "hidden '**' got a color")
        XCTAssertTrue(dim(bold.location + 3))

        // Typing inside the focused paragraph keeps it lit, and the neighbors stay dim.
        h.tv.insertText("new words. ", replacementRange: h.tv.selectedRange())
        h.controller.settleTypewriter()
        XCTAssertFalse(dim(para.location + 5))
        XCTAssertTrue(dim(ns.range(of: "Paragraph 19").location + 2))
        // Return starts a new paragraph: the old one dims.
        h.tv.insertNewline(nil)
        h.controller.settleTypewriter()
        XCTAssertTrue(dim(para.location + 1))

        // Off clears every temporary color.
        h.controller.typewriter = TypewriterOptions()
        h.controller.settleTypewriter()
        XCTAssertFalse(dim(ns.range(of: "Paragraph 19").location + 2))
        XCTAssertNil(lm.focusRange)
    }

    // MARK: Snapshots (offscreen, apple/build/snapshots/typewriter-*.png)

    func testSnapshotsFocusOnWithTypewriter() throws {
        let note = Self.longNote
        let ns = note as NSString
        let para = ns.range(of: "Paragraph 20 starts")
        for unit in [FocusUnit.paragraph, .sentence] {
            for dark in [false, true] {
                let data = try XCTUnwrap(EditorSnapshotTests.render(note, dark: dark, size: NSSize(width: 900, height: 900)) { c in
                    c.typewriterScrollDuration = 0
                    c.typewriter = TypewriterOptions(scrolling: true, position: .middle, focus: unit)
                    let tv = c.textView!
                    tv.enclosingScrollView?.tile()
                    tv.layoutManager!.ensureLayout(for: tv.textContainer!)
                    c.selection = NSRange(location: para.location + 45, length: 0)
                    c.settleTypewriter()
                    c.recenterCaret(animated: false)
                })
                let name = "typewriter-\(unit.rawValue)-\(dark ? "dark" : "light")"
                let url = try EditorSnapshotTests.write(data, name: name)
                print("snapshot: \(url.path)")
            }
        }
    }
}
