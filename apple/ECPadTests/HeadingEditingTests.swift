import AppKit
import XCTest

/// Making and using Markdown headings while writing (the iPhone "header issue", 2026-10-31).
/// The same EditorController paths run on iOS (UITextView) and here (NSTextView).
@MainActor
final class HeadingEditingTests: XCTestCase {
    private func makeEditor(_ text: String) -> (EditorController, EditorTextView, NSWindow) {
        let controller = EditorController()
        let scroll = controller.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        controller.load(text, editable: true)
        window.makeFirstResponder(controller.textView)
        return (controller, controller.textView as! EditorTextView, window)
    }

    private func caretHeight(_ tv: EditorTextView) -> CGFloat {
        tv.layoutManager!.ensureLayout(for: tv.textContainer!)
        return tv.caretRect(near: NSRect(x: tv.textContainerOrigin.x, y: 0, width: 1, height: 1)).height
    }

    /// Right after a heading's hidden `# ` at the end of a note (every new note starts there),
    /// the caret is already as tall as the heading's first letter, and that letter is typed in
    /// the heading's font. Regression: the text view copied the hidden prefix's 0.01 pt font into
    /// its typing attributes, so the caret shrank to a dot until the first letter arrived.
    func testCaretAfterHeadingPrefixAtEndOfNoteIsHeadingHeight() throws {
        for (text, typed) in [("# ", "T"), ("Para\n\n## ", "S"), ("Para\n\n### ", "x")] {
            let (c, tv, window) = makeEditor(text)
            defer { window.close() }
            c.selection = NSRange(location: c.storage.length, length: 0)
            let body = try XCTUnwrap(c.storage.highlighter.baseAttributes[.font] as? NSFont)
            let empty = caretHeight(tv)
            XCTAssertGreaterThan(empty, body.ascender - body.descender - 0.5, "\(text.debugDescription): caret is a full line, not a dot")
            tv.insertText(typed, replacementRange: tv.selectedRange())
            let font = try XCTUnwrap(c.storage.attribute(.font, at: c.storage.length - 1, effectiveRange: nil) as? NSFont)
            XCTAssertEqual(empty, caretHeight(tv), accuracy: 0.5, "\(text.debugDescription): the caret keeps its height when the first letter lands")
            XCTAssertEqual(empty, font.ascender - font.descender, accuracy: 0.5)
            XCTAssertGreaterThan(font.pointSize, body.pointSize - 0.01)
        }
    }

    /// Typing `## ` at the end of a note: the caret ends as tall as the heading, never a dot.
    func testTypingHeadingPrefixKeepsAVisibleCaret() throws {
        let (c, tv, window) = makeEditor("Para\n")
        defer { window.close() }
        c.selection = NSRange(location: c.storage.length, length: 0)
        tv.insertText("## ", replacementRange: tv.selectedRange())
        let height = caretHeight(tv)
        let typing = try XCTUnwrap(tv.typingAttributes[.font] as? NSFont)
        XCTAssertEqual(height, typing.ascender - typing.descender, accuracy: 0.5)
        tv.insertText("Sub", replacementRange: tv.selectedRange())
        let heading = try XCTUnwrap(c.storage.attribute(.font, at: c.storage.length - 1, effectiveRange: nil) as? NSFont)
        XCTAssertEqual(typing, heading)
    }

    /// Return with the caret at the start of a heading's text (where a tap there puts it: the caret
    /// never rests before the hidden `# `) opens a line above and moves the heading down whole.
    /// Regression: the newline went in after the `# `, leaving an invisible empty heading above
    /// and turning the heading's words into body text.
    func testReturnAtStartOfHeadingMovesItDown() throws {
        for (text, heading) in [("# Title\nBody", "# Title"), ("Intro\n\n## Section two\nMore", "## Section two")] {
            let (c, tv, window) = makeEditor(text)
            defer { window.close() }
            let line = (text as NSString).range(of: heading)
            let start = line.location + (heading as NSString).range(of: " ").location + 1
            c.selection = NSRange(location: start, length: 0)
            XCTAssertEqual(tv.selectedRange().location, start)
            tv.insertNewline(nil)
            let expected = (text as NSString).replacingCharacters(in: NSRange(location: line.location, length: 0), with: "\n")
            XCTAssertEqual(c.text, expected, "the heading moved down intact")
            XCTAssertEqual(tv.selectedRange(), NSRange(location: start + 1, length: 0), "the caret stays at the heading's first letter")
            let font = try XCTUnwrap(c.storage.attribute(.font, at: start + 1, effectiveRange: nil) as? NSFont)
            XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.bold), "still a heading")
            tv.undoManager?.undo()
            XCTAssertEqual(c.text, text, "one undo step")
        }
    }

    /// A line becomes a heading when its `#`s are followed by a space, as the writer types it:
    /// `#` and `##` stay visible body text (a typed character never vanishes, and the line does not
    /// jump to H1 and back to H2 on the way to `## `), then the space hides them and sizes the line.
    func testHashesBecomeAHeadingOnlyWithTheirSpace() throws {
        let (c, tv, window) = makeEditor("Para\n")
        defer { window.close() }
        c.selection = NSRange(location: c.storage.length, length: 0)
        let body = try XCTUnwrap(c.storage.highlighter.baseAttributes[.paragraphStyle] as? NSParagraphStyle)
        for (typed, hidden) in [("#", false), ("#", false), (" ", true)] {
            tv.insertText(typed, replacementRange: tv.selectedRange())
            let line = NSRange(location: 5, length: c.storage.length - 5)
            var hiddenCount = 0
            c.storage.enumerateAttribute(.mdHidden, in: line) { value, r, _ in if value != nil { hiddenCount += r.length } }
            let style = try XCTUnwrap(c.storage.attribute(.paragraphStyle, at: 5, effectiveRange: nil) as? NSParagraphStyle)
            let text = c.storage.nsString.substring(with: line)
            if hidden {
                XCTAssertEqual(hiddenCount, line.length, "\(text.debugDescription): the prefix hides")
                XCTAssertGreaterThan(style.paragraphSpacingBefore, 0, "\(text.debugDescription): a heading")
            } else {
                XCTAssertEqual(hiddenCount, 0, "\(text.debugDescription): what was typed stays visible")
                XCTAssertEqual(style.paragraphSpacingBefore, body.paragraphSpacingBefore, "\(text.debugDescription): no heading jump yet")
            }
        }
        // A heading with text keeps working, closing hashes included.
        tv.insertText("Sub ##", replacementRange: tv.selectedRange())
        let sub = c.storage.nsString.range(of: "Sub")
        XCTAssertNil(c.storage.attribute(.mdHidden, at: sub.location, effectiveRange: nil))
        XCTAssertNotNil(c.storage.attribute(.mdHidden, at: c.storage.length - 1, effectiveRange: nil))
        XCTAssertTrue(try XCTUnwrap(c.storage.attribute(.font, at: sub.location, effectiveRange: nil) as? NSFont)
            .fontDescriptor.symbolicTraits.contains(.bold))
    }

    func testNewlineBeforeHeadingOnlyAtTheStartOfItsText() {
        let text = "## Section\nBody" as NSString
        XCTAssertEqual(MarkdownFormat.newlineBeforeHeading(in: text, selection: NSRange(location: 3, length: 0)),
                       MarkdownFormat.Change(range: NSRange(location: 0, length: 0), replacement: "\n",
                                             selection: NSRange(location: 4, length: 0)))
        // Mid-heading, at its end, a selection, a body line, an empty heading: plain Return.
        XCTAssertNil(MarkdownFormat.newlineBeforeHeading(in: text, selection: NSRange(location: 5, length: 0)))
        XCTAssertNil(MarkdownFormat.newlineBeforeHeading(in: text, selection: NSRange(location: 10, length: 0)))
        XCTAssertNil(MarkdownFormat.newlineBeforeHeading(in: text, selection: NSRange(location: 3, length: 2)))
        XCTAssertNil(MarkdownFormat.newlineBeforeHeading(in: text, selection: NSRange(location: 11, length: 0)))
        XCTAssertNil(MarkdownFormat.newlineBeforeHeading(in: "# " as NSString, selection: NSRange(location: 2, length: 0)))
    }
}
