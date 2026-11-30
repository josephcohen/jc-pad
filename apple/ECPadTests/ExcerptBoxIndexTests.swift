import AppKit
import XCTest

/// `ExcerptBoxIndex` (2026-11-14): the storage's list of excerpt boxes, kept through every edit,
/// equals a from-scratch whole-note scan (the layout manager's former `boxSources`, which searched
/// the note for `[!excerpt]` after every edit) after every edit of many random edits.
@MainActor
final class ExcerptBoxIndexTests: XCTestCase {
    /// The former whole-note scan, verbatim: every `[!excerpt]` whose box starts on its line.
    static func reference(_ text: NSString) -> [NSRange] {
        var boxes: [NSRange] = []
        var search = NSRange(location: 0, length: text.length)
        while search.length > 0 {
            let found = text.range(of: ExcerptBox.marker, options: [.literal, .caseInsensitive], range: search)
            guard found.location != NSNotFound else { break }
            if let box = ExcerptBox.range(containing: found.location, in: text), box.location == text.lineRange(for: found).location {
                boxes.append(box)
                search = NSRange(location: NSMaxRange(box), length: text.length - NSMaxRange(box))
            } else {
                search = NSRange(location: NSMaxRange(found), length: text.length - NSMaxRange(found))
            }
        }
        return boxes
    }

    private static let box = ExcerptBox.make(label: "Source · ¶3 · Nov 12, 2026", link: "Source.md#3",
                                             body: "A passage worth keeping.\n\n- one point\n- another")

    static let documents: [String] = [
        "",
        box,
        "# Page\n\n" + box + "\n" + box + "\n" + box,
        // Boxes back to back (no blank line): each header starts a new box.
        box + box + box,
        // A plain quote right above and right below a box, then prose.
        "> plain\n" + box + "> after\n\nprose\n",
        // Case, spaces and tabs the header allows, and ones it does not.
        "> [!EXCERPT]\n> a\n\n   >[!Excerpt]\n> b\n\n\t> \t[!excerpt]\n> c\n\n    > [!excerpt]\n> not\n\n>  [!excerpt]\n> not\n",
        // A marker in prose, in a quote line that is not a header, and in a fenced code block.
        "text [!excerpt] here\n> quoted [!excerpt]\n\n```\n> [!excerpt]\n> code\n```\n",
        // CRLF lines, and a box at the very end without a line break.
        "> [!excerpt]\r\n> one\r\n> two\r\n\r\nx\n> [!excerpt]\n> last",
        // A box whose lines run into a long quote.
        "> [!excerpt]\n" + String(repeating: "> line\n", count: 300) + "\nend\n",
    ]

    private struct RNG {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state >> 33
        }
        mutating func int(_ n: Int) -> Int { Int(next() % UInt64(max(n, 1))) }
    }

    private static let pieces = ["> ", ">", "[!excerpt]", "[!EXCERPT]", "> [!excerpt]\n", "\n", "\n\n", " ", "\t", "x", "words ",
                                 "> quoted\n", "From [S](s.md)", "[!", "excerpt]", "\r\n", "```\n", box]

    /// Random insertions, deletions and replacements; the index checked against the scan after each.
    private func fuzz(_ start: String, seed: UInt64, edits: Int) {
        var rng = RNG(state: seed)
        let text = NSMutableString(string: start)
        let index = ExcerptBoxIndex()
        index.didReplaceCharacters(in: NSRange(location: 0, length: 0), replacementLength: text.length, text: text)
        XCTAssertEqual(index.boxes, Self.reference(text), "after the load")
        for step in 0..<edits {
            let location = rng.int(text.length + 1)
            let length = rng.int(3) == 0 ? 0 : min(text.length - location, rng.int(14))
            let insert = rng.int(4) == 0 ? "" : Self.pieces[rng.int(Self.pieces.count)]
            let range = NSRange(location: location, length: length)
            text.replaceCharacters(in: range, with: insert)
            index.didReplaceCharacters(in: range, replacementLength: (insert as NSString).length, text: text)
            let expected = Self.reference(text)
            if index.boxes != expected {
                XCTFail("seed \(seed) step \(step): replaced \(range) with \(insert.debugDescription)\nindex \(index.boxes)\nscan  \(expected)\ntext \((text as String).debugDescription)")
                return
            }
        }
    }

    func testTheIndexEqualsAWholeNoteScanAfterEveryRandomEdit() {
        for (n, document) in Self.documents.enumerated() {
            for seed in 0..<12 { fuzz(document, seed: UInt64(n * 100 + seed), edits: 300) }
        }
    }

    func testTheIndexEqualsTheScanOnTheLongHighlightsPage() {
        fuzz(ExcerptBoxLongPageTests.longPage, seed: 7, edits: 400)
    }

    /// The real storage: every load and every typed, pasted and deleted character keeps its index
    /// equal to the scan, and the layout manager's boxes are the index's.
    func testTheStorageKeepsItsIndexThroughEditsAndReloads() {
        let controller = EditorController()
        let scroll = controller.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        window.contentView = scroll
        defer { window.close() }
        let storage = controller.storage
        controller.load(ExcerptBoxLongPageTests.longPage, editable: true)
        XCTAssertEqual(storage.excerptBoxes.boxes, Self.reference(storage.nsString))
        XCTAssertEqual(storage.excerptBoxes.boxes.count, ExcerptBoxLongPageTests.boxCount)
        var rng = RNG(state: 42)
        for step in 0..<200 {
            let location = rng.int(storage.length + 1)
            let length = rng.int(3) == 0 ? 0 : min(storage.length - location, rng.int(10))
            let insert = rng.int(4) == 0 ? "" : Self.pieces[rng.int(Self.pieces.count)]
            storage.replaceCharacters(in: NSRange(location: location, length: length), with: insert)
            guard storage.excerptBoxes.boxes == Self.reference(storage.nsString) else {
                return XCTFail("step \(step): replaced \(NSRange(location: location, length: length)) with \(insert.debugDescription)")
            }
        }
        storage.finishHighlighting()
        let lm = controller.markdownLayout!
        XCTAssertEqual(lm.excerptBoxes(), storage.excerptBoxes.boxes.filter {
            storage.attribute(.mdBlock, at: $0.location, effectiveRange: nil) as? String != MarkdownHighlighter.Block.code
        })
        controller.load("# Plain\n\nNo boxes here.\n", editable: true)
        XCTAssertEqual(storage.excerptBoxes.boxes, [])
        controller.load(Self.box + "\n" + Self.box, editable: true)
        XCTAssertEqual(storage.excerptBoxes.boxes, Self.reference(storage.nsString))
        XCTAssertEqual(storage.excerptBoxes.boxes.count, 2)
    }

    /// A highlighter on its own text (no storage, no index) styles boxes exactly as the storage does.
    func testAStandaloneHighlightStylesBoxesLikeTheStorage() {
        let text = "# Page\n\n" + Self.box + "\nprose\n\n" + Self.box
        let alone = NSMutableAttributedString(string: text)
        _ = MarkdownHighlighter().highlight(alone, around: NSRange(location: 0, length: alone.length))
        let storage = MarkdownTextStorage()
        storage.load(text)
        storage.finishHighlighting()
        for i in 0..<alone.length {
            let a = alone.attribute(.paragraphStyle, at: i, effectiveRange: nil) as? NSParagraphStyle
            let b = storage.attribute(.paragraphStyle, at: i, effectiveRange: nil) as? NSParagraphStyle
            XCTAssertEqual(a, b, "paragraph style at \(i)")
            XCTAssertEqual(alone.attribute(.mdExcerptInset, at: i, effectiveRange: nil) != nil,
                           storage.attribute(.mdExcerptInset, at: i, effectiveRange: nil) != nil, "box inset at \(i)")
        }
    }
}
