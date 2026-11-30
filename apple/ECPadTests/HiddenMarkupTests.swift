import AppKit
import XCTest

/// Range logic for hidden markup, run against real highlighter output.
final class HiddenMarkupTests: XCTestCase {
    private func styled(_ s: String) -> (NSString, [HiddenRun]) {
        let text = NSMutableAttributedString(string: s)
        _ = MarkdownHighlighter().highlight(text, around: NSRange(location: 0, length: text.length))
        let ns = text.string as NSString
        return (ns, HiddenMarkup.runs(in: text, string: ns, near: NSRange(location: 0, length: ns.length)))
    }

    private func caret(_ p: Int) -> NSRange { NSRange(location: p, length: 0) }

    func testRunsAreTaggedByKind() {
        let (_, runs) = styled("# Title **b** [l](u)")
        XCTAssertEqual(runs.first, HiddenRun(0, 2, .prefix))
        XCTAssertTrue(runs.contains(HiddenRun(8, 2, .open)))
        XCTAssertTrue(runs.contains(HiddenRun(11, 2, .close)))
        XCTAssertTrue(runs.contains(HiddenRun(14, 1, .open)))
        XCTAssertTrue(runs.contains(HiddenRun(16, 4, .close)))
    }

    func testStepCrossesHiddenRunAndOneVisibleCharacter() {
        let (ns, runs) = styled("a **bold** c")
        // "a |**bold**": right lands after "b", not between the stars.
        XCTAssertEqual(HiddenMarkup.step(from: 2, forward: true, in: ns, runs), 5)
        // "**bold|**": right crosses the closing stars and the space.
        XCTAssertEqual(HiddenMarkup.step(from: 8, forward: true, in: ns, runs), 11)
        // "**|bold": left crosses the opening stars and the space.
        XCTAssertEqual(HiddenMarkup.step(from: 4, forward: false, in: ns, runs), 1)
        // No markup: plain one-character step.
        XCTAssertEqual(HiddenMarkup.step(from: 0, forward: true, in: ns, runs), 1)
    }

    func testStepHandlesComposedCharacters() {
        let (ns, runs) = styled("*👍🏽* x")
        XCTAssertEqual(HiddenMarkup.step(from: 0, forward: true, in: ns, runs), 1 + ("👍🏽" as NSString).length)
    }

    func testSnapNeverRestsInsideARun() {
        let (_, runs) = styled("a **bold** c")
        XCTAssertEqual(HiddenMarkup.snap(caret(3), from: caret(2), runs), caret(4))   // moving right
        XCTAssertEqual(HiddenMarkup.snap(caret(3), from: caret(5), runs), caret(2))   // moving left
        XCTAssertEqual(HiddenMarkup.snap(caret(4), from: caret(0), runs), caret(4))   // boundary is fine
        // Selections grow outward to whole runs.
        XCTAssertEqual(HiddenMarkup.snap(NSRange(location: 3, length: 6), from: caret(0), runs), NSRange(location: 2, length: 8))
    }

    func testSnapPutsCaretAfterLinePrefix() {
        let (_, runs) = styled("para\n## Head")
        XCTAssertEqual(HiddenMarkup.snap(caret(5), from: caret(0), runs), caret(8))
        XCTAssertEqual(HiddenMarkup.snap(caret(6), from: caret(9), runs), caret(8))
    }

    func testBackspaceSkipsMarkupAndDeletesVisibleCharacter() throws {
        let (ns, runs) = styled("**bold** x")
        let edit = try XCTUnwrap(HiddenMarkup.deleteBackward(at: 8, in: ns, runs))
        XCTAssertEqual(edit, HiddenMarkup.Edit(delete: NSRange(location: 5, length: 1), caret: 7))
        // Plain character before the caret: native deletion.
        XCTAssertNil(HiddenMarkup.deleteBackward(at: 10, in: ns, runs))
    }

    func testBackspaceOnLastCharacterRemovesThePair() throws {
        let (ns, runs) = styled("a **b** c")
        let edit = try XCTUnwrap(HiddenMarkup.deleteBackward(at: 7, in: ns, runs))
        XCTAssertEqual(edit, HiddenMarkup.Edit(delete: NSRange(location: 2, length: 5), caret: 2))
        let (ns2, runs2) = styled("see [x](http://a.b) now")
        let edit2 = try XCTUnwrap(HiddenMarkup.deleteBackward(at: 19, in: ns2, runs2))
        XCTAssertEqual(edit2.delete, NSRange(location: 4, length: 15))
    }

    func testBackspaceAfterPrefixRemovesPrefix() throws {
        let (ns, runs) = styled("x\n## Head")
        let edit = try XCTUnwrap(HiddenMarkup.deleteBackward(at: 5, in: ns, runs))
        XCTAssertEqual(edit, HiddenMarkup.Edit(delete: NSRange(location: 2, length: 3), caret: 2))
        // Prefix followed by inline markup: only the prefix goes.
        let (ns2, runs2) = styled("# **b**")
        XCTAssertEqual(HiddenMarkup.deleteBackward(at: 4, in: ns2, runs2)?.delete, NSRange(location: 0, length: 2))
    }

    func testBackspaceAtDocumentStartBehindMarkupDoesNothing() {
        let (ns, runs) = styled("**b**")
        XCTAssertEqual(HiddenMarkup.deleteBackward(at: 2, in: ns, runs), HiddenMarkup.Edit(delete: NSRange(location: 2, length: 0), caret: 2))
    }

    func testForwardDeleteSkipsMarkup() throws {
        let (ns, runs) = styled("x **bold**")
        let edit = try XCTUnwrap(HiddenMarkup.deleteForward(at: 2, in: ns, runs))
        XCTAssertEqual(edit, HiddenMarkup.Edit(delete: NSRange(location: 4, length: 1), caret: 2))
        let (ns2, runs2) = styled("x *y* z")
        XCTAssertEqual(HiddenMarkup.deleteForward(at: 2, in: ns2, runs2)?.delete, NSRange(location: 2, length: 3))
    }

    func testDeletingWholeContentTakesThePair() {
        let (ns, runs) = styled("a `code` b")
        XCTAssertEqual(HiddenMarkup.deleteSelection(NSRange(location: 3, length: 4), in: ns, runs), NSRange(location: 2, length: 6))
        XCTAssertEqual(HiddenMarkup.deleteSelection(NSRange(location: 3, length: 2), in: ns, runs), NSRange(location: 3, length: 2))
    }

    func testMismatchedNeighboursAreNotAPair() {
        let (ns, runs) = styled("`a`x**b**")
        XCTAssertEqual(HiddenMarkup.expandPair(NSRange(location: 3, length: 1), in: ns, runs), NSRange(location: 3, length: 1))
    }

    func testChangedOnlyHidden() {
        let (_, runs) = styled("a **b** c")
        XCTAssertTrue(HiddenMarkup.changedOnlyHidden(from: caret(2), to: caret(4), runs))
        XCTAssertFalse(HiddenMarkup.changedOnlyHidden(from: caret(2), to: caret(5), runs))
        XCTAssertFalse(HiddenMarkup.changedOnlyHidden(from: caret(2), to: caret(2), runs))
    }
}

/// The same behavior through a real NSTextView (offscreen, no desktop events).
@MainActor
final class EditorHiddenMarkupTests: XCTestCase {
    private func editor(_ text: String) -> (EditorController, NSTextView, NSWindow) {
        let c = EditorController()
        let scroll = c.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        c.load(text, editable: true)
        return (c, c.textView!, window)
    }

    func testArrowsAndDeleteInTextView() {
        let (c, tv, window) = editor("a **bold** c")
        defer { window.close() }
        tv.setSelectedRange(NSRange(location: 2, length: 0))
        tv.moveRight(nil)
        XCTAssertEqual(tv.selectedRange(), NSRange(location: 5, length: 0))
        tv.moveLeft(nil)
        XCTAssertEqual(tv.selectedRange(), NSRange(location: 4, length: 0))
        tv.setSelectedRange(NSRange(location: 10, length: 0))
        tv.deleteBackward(nil)
        XCTAssertEqual(c.text, "a **bol** c")
        XCTAssertEqual(tv.selectedRange(), NSRange(location: 9, length: 0))
        tv.undoManager?.undo()
        XCTAssertEqual(c.text, "a **bold** c")
    }

    func testLoadPutsCaretAfterLeadingHeadingMarker() {
        let (_, tv, window) = editor("# Title")
        defer { window.close() }
        XCTAssertEqual(tv.selectedRange(), NSRange(location: 2, length: 0))
    }

    func testClickInsideRunSnaps() {
        let (_, tv, window) = editor("# Head")
        defer { window.close() }
        tv.setSelectedRange(NSRange(location: 1, length: 0))
        XCTAssertEqual(tv.selectedRange(), NSRange(location: 2, length: 0))
    }

    func testShiftArrowSelectsVisibleCharacter() {
        let (_, tv, window) = editor("**b** c")
        defer { window.close() }
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        tv.moveRightAndModifySelection(nil)
        XCTAssertEqual(tv.selectedRange(), NSRange(location: 0, length: 3))
    }
}

/// List prefixes: bullets and task boxes hidden and marked for drawing; numbers stay text.
final class ListStyleTests: XCTestCase {
    private func styled(_ s: String) -> NSMutableAttributedString {
        let text = NSMutableAttributedString(string: s)
        _ = MarkdownHighlighter().highlight(text, around: NSRange(location: 0, length: text.length))
        return text
    }

    func testBulletTaskAndNumberMarkers() {
        let t = styled("- a\n  * b\n- [ ] c\n- [x] d\n12. e")
        XCTAssertEqual(t.attribute(.mdListMarker, at: 0, effectiveRange: nil) as? String, "bullet")
        XCTAssertEqual(t.attribute(.mdHidden, at: 0, effectiveRange: nil) as? String, "prefix")
        XCTAssertEqual(t.attribute(.mdListMarker, at: 6, effectiveRange: nil) as? String, "bullet")
        XCTAssertEqual(t.attribute(.mdListMarker, at: 10, effectiveRange: nil) as? String, "task")
        XCTAssertEqual(t.attribute(.mdListMarker, at: 18, effectiveRange: nil) as? String, "done")
        // Numbers are visible text, not drawn markers.
        XCTAssertNil(t.attribute(.mdListMarker, at: 26, effectiveRange: nil))
        XCTAssertNil(t.attribute(.mdHidden, at: 26, effectiveRange: nil))
        // Nested items hang one gutter further in.
        let outer = t.attribute(.paragraphStyle, at: 2, effectiveRange: nil) as? NSParagraphStyle
        let inner = t.attribute(.paragraphStyle, at: 8, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(outer?.headIndent, outer?.firstLineHeadIndent)
        XCTAssertGreaterThan(inner?.headIndent ?? 0, outer?.headIndent ?? 0)
    }
}

final class BlockMarkupTests: XCTestCase {
    func testRuleAndBoldItalicAreHidden() {
        let text = NSMutableAttributedString(string: "a ***b*** c\n---\nd")
        _ = MarkdownHighlighter().highlight(text, around: NSRange(location: 0, length: text.length))
        let ns = text.string as NSString
        let runs = HiddenMarkup.runs(in: text, string: ns, near: NSRange(location: 0, length: ns.length))
        XCTAssertTrue(runs.contains(HiddenRun(2, 3, .open)))
        XCTAssertTrue(runs.contains(HiddenRun(6, 3, .close)))
        XCTAssertTrue(runs.contains(HiddenRun(12, 3, .prefix)))
        XCTAssertEqual(text.attribute(.mdBlock, at: 12, effectiveRange: nil) as? String, "rule")
        // Backspace after a rule removes it rather than merging lines.
        XCTAssertEqual(HiddenMarkup.deleteBackward(at: 15, in: ns, runs)?.delete, NSRange(location: 12, length: 3))
    }
}
