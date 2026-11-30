import AppKit
import XCTest

final class ListEditingTests: XCTestCase {
    private func apply(_ c: MarkdownFormat.Change?, to text: String) -> (String, Int)? {
        guard let c else { return nil }
        return ((text as NSString).replacingCharacters(in: c.range, with: c.replacement), c.selection.location)
    }

    private func enter(_ text: String, at p: Int) -> (String, Int)? {
        apply(ListEditing.newline(in: text as NSString, selection: NSRange(location: p, length: 0)), to: text)
    }

    private func tab(_ text: String, at p: Int, outdent: Bool = false) -> (String, Int)? {
        apply(ListEditing.indent(in: text as NSString, selection: NSRange(location: p, length: 0), outdent: outdent), to: text)
    }

    func testReturnContinuesBullets() {
        let r = enter("- one", at: 5)
        XCTAssertEqual(r?.0, "- one\n- ")
        XCTAssertEqual(r?.1, 8)
        XCTAssertEqual(enter("  * one", at: 7)?.0, "  * one\n  * ")
    }

    func testReturnIncrementsNumbers() {
        XCTAssertEqual(enter("9. nine", at: 7)?.0, "9. nine\n10. ")
        XCTAssertEqual(enter("1) a", at: 4)?.0, "1) a\n2) ")
    }

    func testReturnAddsAnOpenTask() {
        XCTAssertEqual(enter("- [x] done", at: 10)?.0, "- [x] done\n- [ ] ")
    }

    func testReturnMidItemSplitsIt() {
        XCTAssertEqual(enter("- onetwo", at: 5)?.0, "- one\n- two")
    }

    func testReturnOnEmptyItemEndsList() {
        let r = enter("- a\n- ", at: 6)
        XCTAssertEqual(r?.0, "- a\n")
        XCTAssertEqual(r?.1, 4)
    }

    func testReturnOnEmptyNestedItemOutdents() {
        XCTAssertEqual(enter("- a\n  - ", at: 8)?.0, "- a\n- ")
    }

    private func backspace(_ text: String, at p: Int) -> (String, Int)? {
        apply(ListEditing.backspace(in: text as NSString, selection: NSRange(location: p, length: 0)), to: text)
    }

    func testBackspaceRightAfterANumberedMarkerRemovesIt() {
        XCTAssertEqual(backspace("12. Featured", at: 4)?.0, "Featured")
        XCTAssertEqual(backspace("12. Featured", at: 4)?.1, 0)
        XCTAssertEqual(backspace("a\n12. ", at: 6)?.0, "a\n")
        XCTAssertEqual(backspace("a\n   2) b", at: 8)?.0, "a\nb", "a nested item's indentation goes with it, as a bullet's")
        XCTAssertNil(backspace("12. Featured", at: 5), "inside the text")
        XCTAssertNil(backspace("12. Featured", at: 3), "inside the marker")
        XCTAssertNil(backspace("- bullet", at: 2), "bullets are hidden markup (HiddenMarkup.deleteBackward)")
        XCTAssertNil(backspace("Plain", at: 0))
    }

    func testReturnOutsideListsIsNative() {
        XCTAssertNil(enter("plain", at: 5))
        XCTAssertNil(enter("---", at: 3))
    }

    func testTabNestsUnderSiblingContentColumn() {
        XCTAssertEqual(tab("- a\n- b", at: 7)?.0, "- a\n  - b")
        // A nested numbered run starts at 1.
        XCTAssertEqual(tab("1. a\n2. b", at: 9)?.0, "1. a\n   1. b")
        // Caret keeps its place in the text.
        XCTAssertEqual(tab("- a\n- b", at: 7)?.1, 9)
        // Blank lines between items (a loose list) still find the sibling.
        XCTAssertEqual(tab("- a\n\n- b", at: 8)?.0, "- a\n\n  - b")
    }

    func testTabOnFirstItemDoesNothing() {
        let r = tab("- a", at: 3)
        XCTAssertEqual(r?.0, "- a")
        XCTAssertEqual(r?.1, 3)
    }

    func testShiftTabOutdentsToParent() {
        XCTAssertEqual(tab("- a\n  - b", at: 9, outdent: true)?.0, "- a\n- b")
        XCTAssertEqual(tab("1. a\n   - b\n     - c", at: 20, outdent: true)?.0, "1. a\n   - b\n   - c")
    }

    func testTabRenumbersTheList() {
        // Eddie's case: Tab on "3." under "2." makes it "1.", and later siblings close the gap.
        XCTAssertEqual(tab("1. Fundraising\n2. Parabolic Demand\n3. Our", at: 40)?.0, "1. Fundraising\n2. Parabolic Demand\n   1. Our")
        XCTAssertEqual(tab("1. a\n2. b\n3. c\n4. d", at: 14)?.0, "1. a\n2. b\n   1. c\n3. d")
        // Shift-Tab back continues the outer run, and siblings after it count on.
        XCTAssertEqual(tab("1. a\n2. b\n   1. c\n3. d", at: 17, outdent: true)?.0, "1. a\n2. b\n3. c\n4. d")
        // The caret stays in the text when an earlier line's digits change.
        let r = tab("1. a\n2. b\n3. c\n4. d", at: 14)
        XCTAssertEqual(r?.1, 17)
        // A list that starts at another number keeps its start; bullets are left alone.
        XCTAssertEqual(tab("3. a\n4. b\n5. c", at: 14)?.0, "3. a\n4. b\n   1. c")
        XCTAssertEqual(tab("- a\n- b\n- c", at: 11)?.0, "- a\n- b\n  - c")
        // Only the list around the caret is touched: a paragraph ends it.
        XCTAssertEqual(tab("9. x\n\ntext\n\n1. a\n2. b", at: 20)?.0, "9. x\n\ntext\n\n1. a\n   1. b")
    }

    func testRenumberCountsPerLevel() {
        XCTAssertEqual(ListEditing.renumber(["1. a", "   1. b", "   5. c", "      2. d", "   9. e", "7. f"]),
                       ["1. a", "   1. b", "   2. c", "      1. d", "   3. e", "2. f"])
        XCTAssertEqual(ListEditing.renumber(["- a", "   3. b", "   3. c", "- d"]), ["- a", "   1. b", "   2. c", "- d"])
    }

    func testTabOutsideListsIsNative() {
        XCTAssertNil(tab("plain", at: 2))
    }

    func testTabIndentsEverySelectedItem() {
        let text = "- a\n- b\n- c"
        let c = ListEditing.indent(in: text as NSString, selection: NSRange(location: 4, length: 7), outdent: false)
        XCTAssertEqual(apply(c, to: text)?.0, "- a\n  - b\n  - c")
        XCTAssertEqual(c?.selection, NSRange(location: 6, length: 9))
    }
}

/// Return / Tab through a real NSTextView.
@MainActor
final class EditorListTests: XCTestCase {
    func testReturnAndTabInTextView() {
        let c = EditorController()
        let scroll = c.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { window.close() }
        c.load("- one", editable: true)
        let tv = c.textView!
        tv.setSelectedRange(NSRange(location: 5, length: 0))
        tv.insertNewline(nil)
        XCTAssertEqual(c.text, "- one\n- ")
        tv.insertTab(nil)
        XCTAssertEqual(c.text, "- one\n  - ")
        tv.insertBacktab(nil)
        XCTAssertEqual(c.text, "- one\n- ")
        tv.insertNewline(nil)
        XCTAssertEqual(c.text, "- one\n")
        // Inside a code block Return stays plain.
        c.load("```\n- x\n```", editable: true)
        tv.setSelectedRange(NSRange(location: 7, length: 0))
        tv.insertNewline(nil)
        XCTAssertEqual(c.text, "```\n- x\n\n```")
    }
    /// The stray `12.` (iPhone, 2026-10-31): "12. Featured", Return at the start of "Featured" (the
    /// item moves down, an empty `12. ` stays above, as in any list), then backspace to take
    /// "Featured" out of the list. Backspace ate one character of the visible marker per stroke
    /// ("13.Featured", "13Featured", …); it now removes the marker at once, as it does a bullet's.
    func testBackspaceAfterANumberedMarkerRemovesIt() {
        let c = EditorController()
        let scroll = c.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { window.close() }
        c.load("11. eleven\n12. Featured", editable: true)
        let tv = c.textView!
        tv.setSelectedRange(NSRange(location: ("11. eleven\n12. " as NSString).length, length: 0))
        tv.insertNewline(nil)
        XCTAssertEqual(c.text, "11. eleven\n12. \n13. Featured")
        tv.deleteBackward(nil)
        XCTAssertEqual(c.text, "11. eleven\n12. \nFeatured")
        XCTAssertEqual(tv.selectedRange(), NSRange(location: ("11. eleven\n12. \n" as NSString).length, length: 0))
        // The empty item left above: one backspace after its marker empties the line.
        tv.setSelectedRange(NSRange(location: ("11. eleven\n12. " as NSString).length, length: 0))
        tv.deleteBackward(nil)
        XCTAssertEqual(c.text, "11. eleven\n\nFeatured")
        // Backspace inside a number, or after ordinary text, stays native.
        c.load("10. ten", editable: true)
        tv.setSelectedRange(NSRange(location: 2, length: 0))
        tv.deleteBackward(nil)
        XCTAssertEqual(c.text, "1. ten")
    }
}
