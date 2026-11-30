import AppKit
import XCTest

/// A journal's empty writing line must occupy the same line as its first typed character.
@MainActor
final class EmptyLineCaretTests: XCTestCase {
    private func assertEmptyLineStaysPut(before heading: String, prefix: String = "Para\n", insertNewline: Bool = false,
                                         file: StaticString = #filePath, line: UInt = #line) throws {
        let controller = EditorController()
        let scroll = controller.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        defer { window.close() }
        controller.load(prefix + (insertNewline ? "" : "\n") + heading + "\n", editable: true)
        let view = try XCTUnwrap(controller.textView as? EditorTextView)
        let manager = try XCTUnwrap(view.layoutManager)
        let container = try XCTUnwrap(view.textContainer)
        let storage = controller.storage
        let emptyIndex = (prefix as NSString).length
        if insertNewline {
            // Return at the end of the preceding paragraph creates the writing line.
            controller.selection = NSRange(location: emptyIndex - 1, length: 0)
            view.insertNewline(nil)
        }
        // First visit the dated heading, then the blank paragraph: this must not leave
        // heading typing attributes on the writer's empty line.
        controller.selection = NSRange(location: storage.length - 1, length: 0)
        controller.selection = NSRange(location: emptyIndex, length: 0)
        XCTAssertEqual(view.selectedRange(), NSRange(location: emptyIndex, length: 0), file: file, line: line)
        manager.ensureLayout(for: container)
        func fragment(at index: Int) -> NSRect {
            manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: index), effectiveRange: nil)
        }
        let bodyFont = try XCTUnwrap(storage.highlighter.baseAttributes[.font] as? NSFont)
        let bodyStyle = try XCTUnwrap(storage.highlighter.baseAttributes[.paragraphStyle] as? NSParagraphStyle)
        let emptyFont = try XCTUnwrap(storage.attribute(.font, at: emptyIndex, effectiveRange: nil) as? NSFont)
        let emptyStyle = try XCTUnwrap(storage.attribute(.paragraphStyle, at: emptyIndex, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertEqual(emptyFont, bodyFont, file: file, line: line)
        XCTAssertEqual(emptyStyle, bodyStyle, file: file, line: line)
        XCTAssertEqual(view.typingAttributes[.font] as? NSFont, bodyFont, file: file, line: line)
        XCTAssertEqual(view.typingAttributes[.paragraphStyle] as? NSParagraphStyle, bodyStyle, file: file, line: line)
        let emptyFragment = fragment(at: emptyIndex)
        if prefix == "Para\n" {
            XCTAssertEqual(emptyFragment.height, fragment(at: 0).height, accuracy: 0.5, file: file, line: line)
        }
        let proposed = NSRect(x: view.textContainerOrigin.x, y: 0, width: 1, height: 1)
        let emptyCaret = view.caretRect(near: proposed)
        let headingIndex = (controller.text as NSString).range(of: heading, options: .backwards).location
        let headingStyle = try XCTUnwrap(storage.attribute(.paragraphStyle, at: headingIndex, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertGreaterThan(headingStyle.paragraphSpacingBefore, 0, file: file, line: line)
        view.insertText("d", replacementRange: view.selectedRange())
        manager.ensureLayout(for: container)
        let typedFragment = fragment(at: emptyIndex)
        let typedCaret = view.caretRect(near: proposed)
        print("EMPTY-LINE \(heading): fragment \(emptyFragment) -> \(typedFragment), caret \(emptyCaret) -> \(typedCaret)")
        XCTAssertEqual(typedFragment.minY, emptyFragment.minY, accuracy: 0.5, file: file, line: line)
        XCTAssertEqual(typedFragment.height, emptyFragment.height, accuracy: 0.5, file: file, line: line)
        XCTAssertEqual(typedCaret.minY, emptyCaret.minY, accuracy: 0.5, file: file, line: line)
        XCTAssertEqual(typedCaret.height, emptyCaret.height, accuracy: 0.5, file: file, line: line)
        let afterHeadingStyle = try XCTUnwrap(storage.attribute(.paragraphStyle, at: headingIndex + 1, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertEqual(afterHeadingStyle.paragraphSpacingBefore, headingStyle.paragraphSpacingBefore, file: file, line: line)
        view.setSelectedRange(NSRange(location: emptyIndex, length: 1))
        view.insertText("", replacementRange: view.selectedRange())
        manager.ensureLayout(for: container)
        XCTAssertEqual(view.selectedRange(), NSRange(location: emptyIndex, length: 0), file: file, line: line)
        XCTAssertEqual(fragment(at: emptyIndex).height, emptyFragment.height, accuracy: 0.5, file: file, line: line)
        XCTAssertEqual(view.caretRect(near: proposed).minY, emptyCaret.minY, accuracy: 0.5, file: file, line: line)
    }

    func testEmptyLineBeforeDatedHeadingMatchesTypedBodyLine() throws {
        for heading in ["## 10.18.26", "## 2026-10-18", "### 10.18.26", "#### 10.18.26"] {
            try assertEmptyLineStaysPut(before: heading)
        }
    }

    func testEmptyJournalEntryBeforeDatedHeadingMatchesTypedBodyLine() throws {
        try assertEmptyLineStaysPut(before: "### 10.18.26", prefix: "# Journal\n")
    }

    func testReturnBeforeDatedHeadingCreatesBodyLine() throws {
        try assertEmptyLineStaysPut(before: "## 10.18.26", insertNewline: true)
    }


    func testHighlightingKeepsHeadingTerminatorSeparateFromEmptyParagraph() throws {
        let highlighter = MarkdownHighlighter()
        for newline in ["\n", "\r\n"] {
            let text = NSMutableAttributedString(string: "## 10.19.26" + newline + newline + "## 10.18.26" + newline)
            // Pasted/inherited attributes must be discarded even on a newline-only paragraph.
            let inherited = NSMutableParagraphStyle()
            inherited.paragraphSpacingBefore = 80
            inherited.minimumLineHeight = 100
            text.setAttributes([.font: NSFont.boldSystemFont(ofSize: 40), .paragraphStyle: inherited],
                               range: NSRange(location: 0, length: text.length))
            _ = highlighter.highlight(text, around: NSRange(location: 0, length: text.length))
            let terminator = ("## 10.19.26" as NSString).length
            let empty = terminator + (newline as NSString).length
            let headingStyle = try XCTUnwrap(text.attribute(.paragraphStyle, at: 3, effectiveRange: nil) as? NSParagraphStyle)
            XCTAssertGreaterThan(headingStyle.paragraphSpacingBefore, 0)
            XCTAssertEqual(text.attribute(.paragraphStyle, at: terminator, effectiveRange: nil) as? NSParagraphStyle, headingStyle)
            for index in empty..<(empty + (newline as NSString).length) {
                XCTAssertEqual(text.attribute(.font, at: index, effectiveRange: nil) as? NSFont,
                               highlighter.baseAttributes[.font] as? NSFont)
                XCTAssertEqual(text.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle,
                               highlighter.baseAttributes[.paragraphStyle] as? NSParagraphStyle)
            }
        }
    }
}
