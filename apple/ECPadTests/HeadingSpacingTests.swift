import AppKit
import XCTest

/// Vertical rhythm around headings, measured on real line fragments and seen in
/// snapshots (`apple/build/snapshots/rhythm-*.png`).
@MainActor
final class HeadingSpacingTests: XCTestCase {
    /// The shape from the owner's journal: dated `###` headings, a blank line, paragraphs.
    static let journal = """
    Earlier paragraph that ends the previous day, long enough to wrap onto a second line in the editor column.

    ### 07.14.26

    So — let's discuss the plan for the week. This paragraph is long enough to wrap onto a second line.

    The next paragraph after a normal blank line, also long enough to wrap in the column.

    ### 07.15.26
    Text directly under a heading with no blank line between them.

    ### 07.16.26


    Two blank lines after this heading.

    ## A second-level heading

    Closing paragraph.
    """

    /// The owner's 2026-10-15 screenshot: a title, a line under it, a numbered list.
    static let titled = """
    # IM 2026 Thoughts
    We're not seeing success right now in two domains:
    1. Fundraising
    2. Parabolic Product market fit
    """

    func testSnapshots() throws {
        for dark in [false, true] {
            let data = try XCTUnwrap(EditorSnapshotTests.render(Self.journal, dark: dark, size: NSSize(width: 900, height: 1000)))
            let url = try EditorSnapshotTests.write(data, name: "rhythm-\(dark ? "dark" : "light")")
            print("snapshot: \(url.path)")
            let title = try XCTUnwrap(EditorSnapshotTests.render(Self.titled, dark: dark, size: NSSize(width: 900, height: 400)))
            _ = try EditorSnapshotTests.write(title, name: "heading-title-\(dark ? "dark" : "light")")
        }
    }

    /// Height of each line fragment for `text` in the real editor stack.
    static func fragments(_ text: String) -> [(chars: String, height: CGFloat)] {
        let c = EditorController()
        let scroll = c.makeScrollView()
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 900), styleMask: [.borderless], backing: .buffered, defer: true)
        w.isReleasedWhenClosed = false
        scroll.frame = NSRect(x: 0, y: 0, width: 900, height: 900)
        w.contentView = scroll
        c.load(text, editable: true)
        let lm = c.textView!.layoutManager!
        lm.ensureLayout(for: c.textView!.textContainer!)
        var out: [(String, CGFloat)] = []
        lm.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: lm.numberOfGlyphs)) { rect, _, _, glyphs, _ in
            let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            out.append(((c.text as NSString).substring(with: chars), rect.height))
        }
        w.close()
        return out
    }

    private func height(_ f: [(chars: String, height: CGFloat)], _ i: Int) -> CGFloat { f[i].height }

    /// The owner's shape (heading, blank line, paragraph) in every line-ending and
    /// "empty line" variant: the blank line under the heading keeps a full line.
    func testBlankLineUnderHeadingKeepsItsHeight() {
        let variants = [
            "Before.\n\n### 07.14.26\n\nSo — text.\n\nNext.\n",
            "Before.\r\n\r\n### 07.14.26\r\n\r\nSo — text.\r\n\r\nNext.\r\n",
            "Before.\r\r### 07.14.26\r\rSo — text.\r\rNext.\r",
            "Before.\n\n### 07.14.26\n  \nSo — text.\n\nNext.\n",
            "Before.\n\n### 07.14.26  \n\nSo — text.\n\nNext.\n",
        ]
        for text in variants {
            let f = Self.fragments(text)
            XCTAssertEqual(f.count, 7, text.debugDescription)
            let body = height(f, 1)  // the blank line between "Before." and the heading
            XCTAssertGreaterThan(body, 20)
            XCTAssertEqual(height(f, 3), body, accuracy: 0.5, "blank line under the heading: \(text.debugDescription)")
            XCTAssertEqual(height(f, 5), body, accuracy: 0.5)
        }
    }

    func testHeadingHasMoreSpaceBeforeThanAfterAndAGapWithoutBlankLine() throws {
        let storage = MarkdownTextStorage()
        storage.load("Intro.\n### Day\nText right under.")
        let ps = try XCTUnwrap(storage.attribute(.paragraphStyle, at: 7, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertGreaterThan(ps.paragraphSpacing, 0, "text right under a heading gets a gap")
        XCTAssertEqual(ps.paragraphSpacing, 17 * Theme.standard.h3Size * 0.5, accuracy: 0.01, "half the heading's size (2026-10-15: 0.2 em read as no gap)")
        XCTAssertGreaterThan(ps.paragraphSpacingBefore, ps.paragraphSpacing * 1.5, "clearly more space before than after")
        let f = Self.fragments("Intro.\n### Day\nText right under.")
        let plain = Self.fragments("Intro.\nDay\nText right under.")
        XCTAssertGreaterThan(height(f, 1), height(plain, 1) + ps.paragraphSpacing - 1)
    }

    /// An empty list item (`- `) or an empty title (`# `) is nothing but hidden glyphs; its line
    /// keeps the height its text would have (2026-10-15: it collapsed to 6 pt and the bullet sat
    /// between the lines), and lines with text are exactly as tall as before.
    func testEmptyItemsAndTitlesKeepAFullLine() {
        let f = Self.fragments("## Raw thoughts\n- How do we turn this\n- \n- can we get a credit line\n")
        XCTAssertEqual(f.count, 4)
        let item = height(f, 1)
        let itemSpacing = (17 * Theme.standard.listItemSpacing).rounded()
        XCTAssertEqual(item, 26.069 + itemSpacing, accuracy: 0.01, "a text line's height plus list item spacing")
        XCTAssertEqual(height(f, 2), item, accuracy: 0.01, "the empty item")
        XCTAssertGreaterThan(height(f, 0), (item - itemSpacing) * 1.35, "the heading's line is taller than body")
        let title = Self.fragments("# \n")
        let titled = Self.fragments("# Title\n")
        XCTAssertEqual(title[0].height, titled[0].height, accuracy: 1, "a new note's empty title (within the font's leading)")
        let quote = Self.fragments("> \n> text\n")
        XCTAssertEqual(quote[0].height, quote[1].height, accuracy: 0.01)
        for dark in [false, true] {
            if let data = EditorSnapshotTests.render("## Raw thoughts\n- How do we turn this into cash\n- where can we get 10m from.\n- \n- can we get a credit line", dark: dark, size: NSSize(width: 700, height: 320)) {
                _ = try? EditorSnapshotTests.write(data, name: "list-empty-item-\(dark ? "dark" : "light")")
            }
        }
    }

    func testRunsOfBlankLinesDontBalloon() {
        let one = Self.fragments("A.\n\nB.\n")
        let three = Self.fragments("A.\n\n\n\nB.\n")
        XCTAssertEqual(three.count, 5)
        XCTAssertLessThan(height(three, 2), height(one, 1), "second blank line is shorter")
        XCTAssertEqual(height(three, 2), height(three, 3), accuracy: 0.5)
        // A blank line in a code block keeps its full height.
        let code = Self.fragments("```\n\n\nx\n```\n")
        XCTAssertEqual(height(code, 1), height(code, 2), accuracy: 0.5)
    }

    func testTypingIntoABlankRunRestoresFullHeight() throws {
        let c = EditorController()
        let scroll = c.makeScrollView()
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 900), styleMask: [.borderless], backing: .buffered, defer: true)
        w.isReleasedWhenClosed = false
        scroll.frame = NSRect(x: 0, y: 0, width: 900, height: 900)
        w.contentView = scroll
        defer { w.close() }
        c.load("A.\n\n\nB.", editable: true)
        let collapsed = try XCTUnwrap(c.storage.attribute(.paragraphStyle, at: 4, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertGreaterThan(collapsed.maximumLineHeight, 0)
        c.selection = NSRange(location: 3, length: 0)
        c.textView!.insertText("x", replacementRange: c.selection)
        let restored = try XCTUnwrap(c.storage.attribute(.paragraphStyle, at: 5, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertEqual(restored.maximumLineHeight, 0, "no longer the second blank line in a row")
    }
}
