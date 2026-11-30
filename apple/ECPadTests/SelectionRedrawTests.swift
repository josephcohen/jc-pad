import AppKit
import ObjectiveC
import XCTest

/// The selection band leaves nothing behind when it goes. AppKit paints the band on whole
/// points (each selection rect rounded outward) but, when the selection collapses, invalidates
/// only the fractional line rects; on a Retina screen the band's top or bottom half-point row
/// was never repainted: a thin gray line across the column (seen above a heading, 2026-10-16).
/// `EditorTextView.setNeedsDisplay` rounds every invalidation out to whole points.
@MainActor
final class SelectionRedrawTests: XCTestCase {
    /// What AppKit filled (the selection band, view coordinates) and invalidated, recorded
    /// through the two NSLayoutManager / NSTextView entry points while a test runs.
    final class Recorder {
        static var fills: [NSRect] = []
        static var invalidated: [NSRect] = []
        private static let pairs: [(AnyClass, Selector, Selector)] = [
            (NSLayoutManager.self, #selector(NSLayoutManager.fillBackgroundRectArray(_:count:forCharacterRange:color:)),
             #selector(NSLayoutManager.recordedFill(_:count:forCharacterRange:color:))),
            (NSTextView.self, #selector(NSTextView.setNeedsDisplay(_:avoidAdditionalLayout:)),
             #selector(NSTextView.recordedSetNeedsDisplay(_:avoidAdditionalLayout:))),
        ]
        /// Swaps the implementations in (and, called again, back out).
        static func swap() {
            for pair in pairs {
                guard let m = class_getInstanceMethod(pair.0, pair.1), let n = class_getInstanceMethod(pair.0, pair.2) else { continue }
                method_exchangeImplementations(m, n)
            }
        }
    }

    override func setUp() { Recorder.swap() }
    override func tearDown() { Recorder.swap() }

    private let text = """
    # IM 2026 Thoughts

    ### What we're good at:
    1. Our team is very competent and we're clearly able to execute well.
    2. Product is excellent
    3. Everything around the product



    ### What we're not great at:
    1. Running a DTC brand

    **Positive things we are seeing:**
    - Our customers love the product and usage is high

    More text here, a paragraph long enough to wrap onto a second line of the column at this width.
    """

    private func makeEditor() -> (EditorController, NSWindow) {
        let controller = EditorController()
        let scroll = controller.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 900), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        controller.load(text, editable: true)
        window.makeFirstResponder(controller.textView)
        return (controller, window)
    }

    /// Every half-point row of every band is inside something invalidated.
    private func uncovered(_ fills: [NSRect], by dirty: [NSRect]) -> [CGFloat] {
        var rows: [CGFloat] = []
        for fill in fills {
            var y = fill.minY
            while y < fill.maxY {
                let point = NSPoint(x: fill.midX, y: y + 0.25)
                if !dirty.contains(where: { $0.contains(point) }) { rows.append(y) }
                y += 0.5
            }
        }
        return rows
    }

    func testCollapsingASelectionInvalidatesAllOfItsBand() throws {
        let (c, window) = makeEditor()
        defer { window.close() }
        let tv = try XCTUnwrap(c.textView as? EditorTextView)
        let ns = text as NSString
        var selections: [NSRange] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .byParagraphs) { _, line, enclosing, _ in
            guard line.length > 0 else { return }
            selections += [line, enclosing]
        }
        // A drag from the blank lines above a heading through it.
        let heading = ns.range(of: "What we're not great at:")
        let above = ns.range(of: "product\n\n").location + 8
        selections.append(NSRange(location: above, length: NSMaxRange(heading) - above))
        XCTAssertGreaterThan(selections.count, 12)
        var checked = 0
        for selection in selections {
            c.selection = NSRange(location: 0, length: 0)
            c.selection = selection
            Recorder.fills = []
            let rep = try XCTUnwrap(tv.bitmapImageRepForCachingDisplay(in: tv.visibleRect))
            tv.cacheDisplay(in: tv.visibleRect, to: rep)
            let band = Recorder.fills
            XCTAssertFalse(band.isEmpty, "the selection \(selection) is painted")
            Recorder.invalidated = []
            // The click that ends it: the caret at the end of the selection's last line.
            let end = NSMaxRange(selection) - (ns.substring(with: selection).hasSuffix("\n") ? 1 : 0)
            c.selection = NSRange(location: end, length: 0)
            let left = uncovered(band, by: Recorder.invalidated)
            XCTAssertEqual(left, [], "rows of the band at \(selection) (\(ns.substring(with: selection).prefix(24))) stay painted")
            checked += 1
        }
        XCTAssertEqual(checked, selections.count)
    }

    /// The rounding only grows what is redrawn, to whole points: never less than asked.
    func testInvalidationsAreWholePointsAndContainTheRequest() throws {
        let (c, window) = makeEditor()
        defer { window.close() }
        let tv = try XCTUnwrap(c.textView as? EditorTextView)
        Recorder.invalidated = []
        let asked = NSRect(x: 190.3, y: 395.94, width: 300.2, height: 26.07)
        tv.setNeedsDisplay(asked, avoidAdditionalLayout: true)
        let got = try XCTUnwrap(Recorder.invalidated.last)
        XCTAssertTrue(got.contains(asked))
        for edge in [got.minX, got.minY, got.maxX, got.maxY] { XCTAssertEqual(edge, edge.rounded(), "\(got)") }
        XCTAssertEqual(got.minY, 395)
        XCTAssertEqual(got.maxY, 423)
    }
}

extension NSLayoutManager {
    @objc func recordedFill(_ rects: UnsafePointer<NSRect>, count: Int, forCharacterRange range: NSRange, color: NSColor) {
        for i in 0..<count { SelectionRedrawTests.Recorder.fills.append(rects[i]) }
        recordedFill(rects, count: count, forCharacterRange: range, color: color)
    }
}

extension NSTextView {
    @objc func recordedSetNeedsDisplay(_ rect: NSRect, avoidAdditionalLayout flag: Bool) {
        if self is EditorTextView { SelectionRedrawTests.Recorder.invalidated.append(rect) }
        recordedSetNeedsDisplay(rect, avoidAdditionalLayout: flag)
    }
}
