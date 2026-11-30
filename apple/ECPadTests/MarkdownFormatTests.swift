import AppKit
import XCTest

final class MarkdownFormatTests: XCTestCase {
    /// Apply a change to `text` and return (new text, new selection).
    private func run(_ text: String, _ sel: NSRange, _ f: (NSString, NSRange) -> MarkdownFormat.Change) -> (String, NSRange) {
        let c = f(text as NSString, sel)
        return ((text as NSString).replacingCharacters(in: c.range, with: c.replacement), c.selection)
    }

    private func r(_ loc: Int, _ len: Int = 0) -> NSRange { NSRange(location: loc, length: len) }

    func testBoldWrapsAndUnwrapsSelection() {
        let (on, sel) = run("a word b", r(2, 4)) { MarkdownFormat.toggleInline(MarkdownFormat.bold, in: $0, selection: $1) }
        XCTAssertEqual(on, "a **word** b")
        XCTAssertEqual(sel, r(4, 4))
        let (off, sel2) = run(on, sel) { MarkdownFormat.toggleInline(MarkdownFormat.bold, in: $0, selection: $1) }
        XCTAssertEqual(off, "a word b")
        XCTAssertEqual(sel2, r(2, 4))
        // Selection that includes the markers also unwraps.
        XCTAssertEqual(run(on, r(2, 8)) { MarkdownFormat.toggleInline(MarkdownFormat.bold, in: $0, selection: $1) }.0, "a word b")
    }

    func testCaretInWordTogglesTheWord() {
        let (on, sel) = run("say hello now", r(6)) { MarkdownFormat.toggleInline(MarkdownFormat.italic, in: $0, selection: $1) }
        XCTAssertEqual(on, "say *hello* now")
        XCTAssertEqual(sel, r(7))
        XCTAssertEqual(run(on, sel) { MarkdownFormat.toggleInline(MarkdownFormat.italic, in: $0, selection: $1) }.0, "say hello now")
    }

    func testCaretOutsideWordInsertsAndRemovesEmptyPair() {
        let (on, sel) = run("a ", r(2)) { MarkdownFormat.toggleInline(MarkdownFormat.bold, in: $0, selection: $1) }
        XCTAssertEqual(on, "a ****")
        XCTAssertEqual(sel, r(4))
        XCTAssertEqual(run(on, sel) { MarkdownFormat.toggleInline(MarkdownFormat.bold, in: $0, selection: $1) }.0, "a ")
    }

    func testItalicAndBoldDoNotConfuseEachOther() {
        // Italic on bold text adds a star rather than stripping the bold.
        XCTAssertEqual(run("**w**", r(2, 1)) { MarkdownFormat.toggleInline(MarkdownFormat.italic, in: $0, selection: $1) }.0, "***w***")
        XCTAssertEqual(run("***w***", r(3, 1)) { MarkdownFormat.toggleInline(MarkdownFormat.italic, in: $0, selection: $1) }.0, "**w**")
        XCTAssertEqual(run("***w***", r(3, 1)) { MarkdownFormat.toggleInline(MarkdownFormat.bold, in: $0, selection: $1) }.0, "*w*")
        XCTAssertEqual(run("*w*", r(1, 1)) { MarkdownFormat.toggleInline(MarkdownFormat.bold, in: $0, selection: $1) }.0, "***w***")
    }

    func testSelectionTrimsSpacesAndWrapsEachLine() {
        XCTAssertEqual(run("a word  b", r(1, 7)) { MarkdownFormat.toggleInline(MarkdownFormat.code, in: $0, selection: $1) }.0, "a `word`  b")
        XCTAssertEqual(run("one\n\ntwo", r(0, 8)) { MarkdownFormat.toggleInline(MarkdownFormat.bold, in: $0, selection: $1) }.0, "**one**\n\n**two**")
    }

    func testLinkAndUnlink() throws {
        let (on, sel) = run("see docs now", r(4, 4)) { MarkdownFormat.link("https://x.y", in: $0, selection: $1) }
        XCTAssertEqual(on, "see [docs](https://x.y) now")
        XCTAssertEqual(sel, r(23))
        let change = try XCTUnwrap(MarkdownFormat.unlink(in: on as NSString, selection: r(6)))
        XCTAssertEqual((on as NSString).replacingCharacters(in: change.range, with: change.replacement), "see docs now")
        XCTAssertNil(MarkdownFormat.unlink(in: "plain" as NSString, selection: r(2)))
        // No selection and no word: the URL is the label.
        XCTAssertEqual(run("a ", r(2)) { MarkdownFormat.link("https://x.y", in: $0, selection: $1) }.0, "a [https://x.y](https://x.y)")
        XCTAssertTrue(MarkdownFormat.looksLikeURL(" https://a.b/c "))
        XCTAssertFalse(MarkdownFormat.looksLikeURL("not a url"))
    }

    func testHeadingLevelsToggle() {
        let (h2, sel) = run("Title\nbody", r(3)) { MarkdownFormat.setHeading(2, in: $0, selection: $1) }
        XCTAssertEqual(h2, "## Title\nbody")
        XCTAssertEqual(sel, r(6))
        XCTAssertEqual(run(h2, sel) { MarkdownFormat.setHeading(1, in: $0, selection: $1) }.0, "# Title\nbody")
        XCTAssertEqual(run(h2, sel) { MarkdownFormat.setHeading(2, in: $0, selection: $1) }.0, "Title\nbody")
        XCTAssertEqual(run(h2, sel) { MarkdownFormat.setHeading(0, in: $0, selection: $1) }.0, "Title\nbody")
        // Caret at the start of a heading's text stays after the new prefix.
        XCTAssertEqual(run("## T", r(3)) { MarkdownFormat.setHeading(1, in: $0, selection: $1) }.1, r(2))
        // Multi-line: every non-blank line.
        XCTAssertEqual(run("a\n\nb\n", r(0, 4)) { MarkdownFormat.setHeading(3, in: $0, selection: $1) }.0, "### a\n\n### b\n")
    }
}

/// Format commands through a real NSTextView: one undo step each.
@MainActor
final class EditorFormatTests: XCTestCase {
    func testBoldThroughTextViewIsUndoable() {
        let c = EditorController()
        let scroll = c.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { window.close() }
        c.load("a word b", editable: true)
        let tv = c.textView!
        window.makeFirstResponder(tv)
        tv.setSelectedRange(NSRange(location: 2, length: 4))
        c.toggleInline(MarkdownFormat.bold)
        XCTAssertEqual(c.text, "a **word** b")
        XCTAssertEqual(tv.selectedRange(), NSRange(location: 4, length: 4))
        c.setHeading(1)
        XCTAssertEqual(c.text, "# a **word** b")
        // Without a run loop both commands share one undo group (each key press is its own group in the app).
        tv.undoManager?.undo()
        XCTAssertEqual(c.text, "a word b")
    }
}
