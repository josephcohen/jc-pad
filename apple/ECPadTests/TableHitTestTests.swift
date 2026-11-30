import AppKit
import XCTest

/// The table hit tests (`MarkdownLayoutManager.table(at:)`, `tableCell(at:)`) ask only the tables
/// laid out at the point's height (2026-11-14; they ran on every scroll-wheel event and touch and
/// walked every table of the note). Over a grid of points, past both sides of the column too, they
/// answer exactly as the former loop over every table did.
@MainActor
final class TableHitTestTests: XCTestCase {
    private static let narrow = "| A | B |\n| --- | --- |\n| one | two |\n| three | four |\n"
    private static let wide = "| " + (1...14).map { "Column \($0) heading" }.joined(separator: " | ") + " |\n|"
        + String(repeating: " --- |", count: 14) + "\n| " + (1...14).map { "cell \($0) text" }.joined(separator: " | ") + " |\n"

    private static var note: String {
        let prose = "Some prose before the tables, long enough to wrap across the column at least once or twice here."
        let boxed = ExcerptBox.make(label: "Source · ¶1 · Nov 14, 2026", link: "Source.md#1", body: narrow)
        return "# Tables\n\n\(prose)\n\n\(narrow)\n\(prose)\n\n\(wide)\n\(boxed)\n\(prose)\n\n- a list\n- of items\n\n\(narrow)"
    }

    func testHitTestsMatchTheWholeNoteLoopEverywhere() throws {
        let controller = EditorController()
        let scroll = controller.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 900), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = NSRect(x: 0, y: 0, width: 1100, height: 900)
        window.contentView = scroll
        defer { window.close() }
        controller.load(Self.note, editable: true)
        controller.storage.finishHighlighting()
        let lm = try XCTUnwrap(controller.markdownLayout)
        let container = try XCTUnwrap(controller.textView?.textContainer)
        lm.ensureLayout(for: container)
        let storage = controller.storage
        let all = storage.tableRanges()
        XCTAssertEqual(all.count, 4, "four rendered tables, one in a box")

        func reference(_ point: CGPoint) -> NSRange? {
            all.first { range in
                guard let block = storage.attribute(.mdTable, at: range.location, effectiveRange: nil) as? TableBlock,
                      let rect = lm.tableRect(for: range, block: block) else { return false }
                return rect.contains(point)
            }
        }

        let height = lm.usedRect(for: container).height
        var hits = 0, footers = 0
        for y in stride(from: -10, to: height + 10, by: 3) {
            for x in stride(from: -400, to: container.size.width + 400, by: 23) {
                let point = CGPoint(x: x, y: y)
                let expected = reference(point)
                XCTAssertEqual(lm.table(at: point)?.range, expected, "table(at: \(point))")
                let cell = lm.tableCell(at: point)
                if let cell { XCTAssertEqual(cell.range, expected, "tableCell(at: \(point))") } else if expected != nil { footers += 1 }
                if expected == nil { XCTAssertNil(cell, "no cell off the tables at \(point)") }
                if expected != nil { hits += 1 }
            }
        }
        XCTAssertGreaterThan(hits, 200, "the grid of points lands on the tables")
        XCTAssertLessThan(footers, hits / 4, "most points on a table find a cell (the rest are its scroll bar)")
    }
}
