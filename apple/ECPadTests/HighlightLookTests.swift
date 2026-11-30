import AppKit
import XCTest

/// How a highlight looks (2026-11-12; Eddie, on build 145's gray fills: "make it yellow and make
/// the highlight cover the bullet"): highlighter yellow in both appearances, legible, apart from the
/// selection; one shape per highlight: a list item highlighted from its first word takes in its
/// bullet, every line from one left edge; each line ends at its last highlighted character, never
/// the column's edge; for a stored highlight and `==text==` alike. Offscreen snapshots (read them).
@MainActor
final class HighlightLookTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() {
        for window in windows { window.close() }
        windows = []
        super.tearDown()
    }

    nonisolated static let note = """
    ## How past deposits behaved

    - 85 Olto deposits were placed between March and October, and the median wait from deposit to delivery was 172 days.
    - Refunds came mostly from buyers who waited longer than four months for their vehicle to arrive at the dealer.
    - A short item where only the end is marked.

    A paragraph long enough to wrap over three lines in the column, so that its highlight shows the same left edge on every line and ends at the last word it marks, not at the column's edge.
    """ + "\n"

    private func range(_ words: String, in text: String = HighlightLookTests.note) -> NSRange { (text as NSString).range(of: words) }

    private func editor(_ text: String, width: CGFloat = 900) throws -> (EditorController, MarkdownLayoutManager) {
        let editor = EditorController()
        let scroll = editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        windows.append(window)
        editor.load(text, editable: true)
        let manager = try XCTUnwrap(editor.markdownLayout)
        manager.ensureLayout(for: try XCTUnwrap(manager.textContainers.first))
        return (editor, manager)
    }

    func testTheTokenIsHighlighterYellowLegibleAndApartFromTheSelection() {
        let theme = Theme.standard
        XCTAssertEqual(theme.mdHighlightBg.light, 0xFFE680)
        XCTAssertEqual(theme.mdHighlightBg.dark, 0x6B5600)
        func luminance(_ hex: UInt32) -> Double {
            func channel(_ v: UInt32) -> Double { let c = Double(v) / 255; return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
            return 0.2126 * channel(hex >> 16 & 0xff) + 0.7152 * channel(hex >> 8 & 0xff) + 0.0722 * channel(hex & 0xff)
        }
        func contrast(_ a: UInt32, _ b: UInt32) -> Double { let (x, y) = (luminance(a), luminance(b)); return (max(x, y) + 0.05) / (min(x, y) + 0.05) }
        XCTAssertGreaterThanOrEqual(contrast(theme.textPrimary.light, theme.mdHighlightBg.light), 4.5, "ink on yellow")
        XCTAssertGreaterThanOrEqual(contrast(theme.textPrimary.dark, theme.mdHighlightBg.dark), 4.5, "paper text on amber")
        XCTAssertNotEqual(theme.mdHighlightBg.light, theme.editorSelection.light)
        XCTAssertNotEqual(theme.mdHighlightBg.dark, theme.editorSelection.dark)
    }

    /// A stored highlight and `==…==` share one shape: bullet included from the first word, one
    /// left edge for all of an item's lines, each line ending at its last highlighted character.
    func testTheFillTakesInTheBulletAndEachLineEndsAtTheText() throws {
        let (_, manager) = try editor(Self.note)
        let container = try XCTUnwrap(manager.textContainers.first)
        let item = range("85 Olto deposits were placed between March and October, and the median wait from deposit to delivery was 172 days.")
        let rects = manager.highlightRects(for: item)
        XCTAssertGreaterThan(rects.count, 1, "the item wraps")
        let style = try XCTUnwrap((manager.textStorage?.attribute(.paragraphStyle, at: item.location, effectiveRange: nil)) as? NSParagraphStyle)
        XCTAssertLessThan(rects[0].minX, style.headIndent - 4, "the bullet is inside the fill")
        XCTAssertEqual(Set(rects.map(\.minX)).count, 1, "one left edge for every line of the item")
        XCTAssertLessThan(rects.last!.maxX, container.size.width - 20, "the last line ends at its last word")
        for (upper, lower) in zip(rects, rects.dropFirst()) { XCTAssertGreaterThanOrEqual(upper.maxY, lower.minY, "lines meet, no hairline") }
        for rect in rects { XCTAssertEqual(rect.minX, rect.minX.rounded(), "whole points") }
        // Mid-item: no bullet.
        let mid = manager.highlightRects(for: range("only the end is marked"))
        XCTAssertGreaterThan(mid.first?.minX ?? 0, style.headIndent, "starts at its first word")
        // A wrapped paragraph: wrapped lines from the text edge, the last line to its last word.
        let paragraph = manager.highlightRects(for: range("wrap over three lines in the column, so that its highlight shows the same left edge on every line"))
        XCTAssertGreaterThan(paragraph.count, 1)
        XCTAssertEqual(paragraph.dropFirst().map(\.minX).min(), 0, "wrapped lines start at the column's text edge")
        XCTAssertLessThan(paragraph.last!.maxX, container.size.width - 10)
        // `==…==` gets exactly the same rects.
        let marked = Self.note.replacingOccurrences(of: "- 85 Olto deposits were placed between March and October, and the median wait from deposit to delivery was 172 days.",
                                                    with: "- ==85 Olto deposits were placed between March and October, and the median wait from deposit to delivery was 172 days.==")
        let (other, markedManager) = try editor(marked)
        let markedItem = (marked as NSString).range(of: "85 Olto deposits were placed between March and October, and the median wait from deposit to delivery was 172 days.")
        XCTAssertNotNil(other.storage.attribute(.mdHighlight, at: markedItem.location, effectiveRange: nil))
        XCTAssertNil(other.storage.attribute(.backgroundColor, at: markedItem.location, effectiveRange: nil), "no background attribute")
        XCTAssertEqual(markedManager.highlightRects(for: markedItem).map(\.minX), rects.map(\.minX))
        // A heading: the fill hugs the text, not its space above.
        let heading = try XCTUnwrap(manager.highlightRects(for: range("How past deposits behaved")).first)
        var spaceAbove = NSRange()
        let fragment = manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: range("How past").location), effectiveRange: &spaceAbove)
        XCTAssertGreaterThanOrEqual(heading.minY, fragment.minY)
    }

    func testSnapshotsOfHighlightsLightAndDark() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ecpad-look-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("charts"), withIntermediateDirectories: true)
        try TestImage.data(width: 800, height: 450).write(to: folder.appendingPathComponent("charts/margin.png"))
        let note = Self.note + "\n| Price | Margin |\n| --- | --- |\n| 3,495 | 31% |\n| 3,995 | 38% |\n\n![Margin by price](charts/margin.png)\n"
        let stored: [String: NSRange] = [
            "h": range("How past deposits behaved", in: note),
            "a": range("85 Olto deposits were placed between March and October, and the median wait from deposit to delivery was 172 days.", in: note),
            "b": range("Refunds came mostly from buyers who waited longer than four months for their vehicle to arrive at the dealer.", in: note),
            "c": range("only the end is marked", in: note),
            "p": range("A paragraph long enough to wrap over three lines in the column, so that its highlight shows the same left edge on every line and ends at the last word it marks", in: note),
            "t": range("| Price | Margin |\n| --- | --- |\n| 3,495 | 31% |\n| 3,995 | 38% |", in: note),
            "i": range("![Margin by price](charts/margin.png)", in: note),
        ]
        let marked = note
            .replacingOccurrences(of: "## How past deposits behaved", with: "## ==How past deposits behaved==")
            .replacingOccurrences(of: "- 85 Olto deposits were placed between March and October, and the median wait from deposit to delivery was 172 days.",
                                  with: "- ==85 Olto deposits were placed between March and October, and the median wait from deposit to delivery was 172 days.==")
            .replacingOccurrences(of: "- Refunds came mostly from buyers who waited longer than four months for their vehicle to arrive at the dealer.",
                                  with: "- ==Refunds came mostly from buyers who waited longer than four months for their vehicle to arrive at the dealer.==")
            .replacingOccurrences(of: "where ==only the end is marked==", with: "where only the end is marked")
            .replacingOccurrences(of: "only the end is marked.", with: "==only the end is marked==.")
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            let one = try XCTUnwrap(EditorSnapshotTests.render(note, dark: dark, size: NSSize(width: 900, height: 1500), imageFolder: folder) { editor in
                editor.setNoteHighlights(stored)
                editor.selection = self.range("median wait from deposit", in: note)
            })
            _ = try EditorSnapshotTests.write(one, name: "highlight-look-stored-\(mode)")
            let two = try XCTUnwrap(EditorSnapshotTests.render(marked, dark: dark, size: NSSize(width: 900, height: 1100), imageFolder: folder) { editor in
                editor.selection = (marked as NSString).range(of: "buyers who waited")
            })
            _ = try EditorSnapshotTests.write(two, name: "highlight-look-marked-\(mode)")
        }
    }
}
