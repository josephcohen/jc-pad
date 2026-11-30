import AppKit
import XCTest

extension NSTextView {
    /// Draw what one keystroke dirties (the caret's paragraph across the view), offscreen: the
    /// layout manager's background and glyph passes run as they would for the screen.
    func drawCaretParagraph() {
        guard let lm = layoutManager, let tc = textContainer, let storage = textStorage, storage.length > 0 else { return }
        let ns = (storage as? MarkdownTextStorage)?.nsString ?? storage.mutableString
        let caret = min(selectedRange().location, ns.length - 1)
        let para = ns.paragraphRange(for: NSRange(location: caret, length: 0))
        let glyphs = lm.glyphRange(forCharacterRange: para, actualCharacterRange: nil)
        let used = lm.boundingRect(forGlyphRange: glyphs, in: tc)
        let rect = NSIntegralRect(NSRect(x: 0, y: used.minY + textContainerOrigin.y, width: bounds.width, height: max(used.height, 1)))
        guard let rep = bitmapImageRepForCachingDisplay(in: rect) else { return }
        cacheDisplay(in: rect, to: rep)
    }
}

/// Per-call costs of the editor's hot paths (the caret, pictures, tables, task boxes, the scroll
/// wheel's table test) on the 650 KB benchmark note and the 3 MB therapy note, 1,000 calls each.
/// Prints `PERF <name> <ms per 1,000 calls>`; ceilings are generous (regressions, not targets).
@MainActor
final class EditorHotPathPerformanceTests: XCTestCase {
    private func ms(_ body: () -> Void) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        body()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    private func report(_ name: String, _ value: Double) { print(String(format: "PERF %@ %.2f", name, value)) }

    @MainActor private struct Editor {
        let controller: EditorController
        let window: NSWindow
        var tv: NSTextView { controller.textView! }
        var lm: MarkdownLayoutManager { controller.markdownLayout! }
    }

    private func editor(_ text: String) -> Editor {
        let controller = EditorController()
        let scroll = controller.makeScrollView()
        let size = NSSize(width: 1000, height: 800)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = NSRect(origin: .zero, size: size)
        window.contentView = scroll
        controller.load(text, editable: true)
        controller.storage.finishHighlighting()
        let e = Editor(controller: controller, window: window)
        e.lm.ensureLayout(for: e.tv.textContainer!)
        return e
    }

    private static let table = "| Session | State |\n| --- | --- |\n| One | Ready |\n"

    /// The fixtures: the 650 KB benchmark note, the 3 MB therapy note, and the therapy note with
    /// ten tables at its end (so a whole-note table walk has something to find).
    private func fixtures() throws -> [(String, String)] {
        let big = try String(contentsOf: BenchmarkLibrary.root.appendingPathComponent(BenchmarkLibrary.bigNote), encoding: .utf8)
        let therapy = TranscriptPerformanceTests.note()
        let tables = (0..<10).reduce(therapy) { text, index in text + "\n## Table \(index)\n\n" + Self.table }
        return [("650k", big), ("3mb", therapy), ("3mb-tables", tables)]
    }

    func testHotPathsPerThousandCalls() throws {
        for (name, text) in try fixtures() {
            let e = editor(text)
            defer { e.window.close() }
            let ns = e.controller.storage.nsString
            let mid = ns.range(of: ". ", range: NSRange(location: ns.length / 2, length: ns.length / 2)).location + 2
            let font = e.tv.typingAttributes[.font] as? NSFont

            report("copy-string-\(name)", ms { for _ in 0..<1000 { _ = (e.controller.storage.string as NSString).length } })
            report("caretSpan-\(name)", ms { for _ in 0..<1000 { _ = e.lm.caretSpan(at: mid, typingFont: font, typingParagraph: nil) } })
            report("imageRange-\(name)", ms { for _ in 0..<1000 { _ = e.lm.imageRange(at: mid) } })
            report("tableRange-\(name)", ms { for _ in 0..<1000 { _ = e.lm.tableRange(at: mid) } })
            let task = ns.range(of: "- [ ] ").location
            if task != NSNotFound, let box = e.lm.taskBoxRect(onLineAt: task) {
                let point = CGPoint(x: box.midX, y: box.midY)
                report("taskBox-\(name)", ms { for _ in 0..<1000 { _ = e.lm.taskBox(atContainerPoint: point, minimumTarget: .zero) } })
                XCTAssertNotNil(e.lm.taskBox(atContainerPoint: point, minimumTarget: .zero))
            } else {
                // No task in this note: a bullet's line asks the same questions and finds no box.
                let bullet = ns.range(of: "\n- ").location + 1
                let line = e.lm.lineFragmentRect(forGlyphAt: e.lm.glyphIndexForCharacter(at: bullet), effectiveRange: nil)
                let point = CGPoint(x: line.minX + 4, y: line.midY)
                report("taskBox-\(name)", ms { for _ in 0..<1000 { _ = e.lm.taskBox(atContainerPoint: point, minimumTarget: .zero) } })
            }
            let line = e.lm.lineFragmentRect(forGlyphAt: e.lm.glyphIndexForCharacter(at: mid), effectiveRange: nil)
            let point = CGPoint(x: line.midX, y: line.midY)
            report("table-at-\(name)", ms { for _ in 0..<1000 { _ = e.lm.table(at: point) } })
            report("tableCell-at-\(name)", ms { for _ in 0..<1000 { _ = e.lm.tableCell(at: point) } })
            XCTAssertNil(e.lm.table(at: point))
            if name == "3mb-tables" {
                // A point on the last table still finds it.
                let last = ns.range(of: "| Session", options: .backwards).location
                let block = try XCTUnwrap(e.controller.storage.attribute(.mdTable, at: last, effectiveRange: nil) as? TableBlock)
                let whole = try XCTUnwrap(e.lm.tableRange(at: last))
                let rect = try XCTUnwrap(e.lm.tableRect(for: whole, block: block))
                let hit = try XCTUnwrap(e.lm.table(at: CGPoint(x: rect.midX, y: rect.midY)))
                XCTAssertEqual(hit.range, whole)
                XCTAssertNotNil(e.lm.tableCell(at: CGPoint(x: rect.minX + 4, y: rect.minY + 4)))
            }
            e.controller.selection = NSRange(location: mid, length: 0)
            report("caretInBlock-\(name)", ms { for _ in 0..<1000 { _ = e.controller.caretInBlock } })
        }
    }

    /// Typing, a draw of the caret's paragraph after each key, in the 650 KB note with an excerpt
    /// box every ~6,500 characters (100 boxes): the box index's per-edit upkeep.
    func testTypingInANoteWithManyExcerptBoxes() throws {
        let big = try String(contentsOf: BenchmarkLibrary.root.appendingPathComponent(BenchmarkLibrary.bigNote), encoding: .utf8)
        let box = ExcerptBox.make(label: "Source · ¶3 · 2026-11-12", link: "Source.md#3", body: "A passage worth keeping.\n\n- one point\n- another")
        var parts = big.components(separatedBy: "\n\n")
        let step = max(1, parts.count / 100)
        for index in stride(from: parts.count - 1, to: 0, by: -step) { parts.insert(box.trimmingCharacters(in: .newlines), at: index) }
        let text = parts.joined(separator: "\n\n")
        let e = editor(text)
        defer { e.window.close() }
        XCTAssertGreaterThanOrEqual(e.lm.excerptBoxes().count, 100)
        let ns = e.controller.storage.nsString
        let mid = ns.range(of: ". ", range: NSRange(location: ns.length / 2, length: ns.length / 2)).location + 2
        e.controller.selection = NSRange(location: mid, length: 0)
        e.tv.scrollRangeToVisible(e.controller.selection)
        let keys = Array("the quick brown fox jumps over a lazy dog ")
        let cost = ms {
            for i in 0..<200 {
                e.tv.insertText(String(keys[i % keys.count]), replacementRange: e.tv.selectedRange())
                e.lm.ensureLayout(forBoundingRect: e.tv.visibleRect, in: e.tv.textContainer!)
                e.tv.drawCaretParagraph()
            }
        } / 200
        report("typing-drawn-boxes-650k", cost)
        XCTAssertEqual(e.tv.selectedRange().location, mid + 200)
        XCTAssertGreaterThanOrEqual(e.lm.excerptBoxes().count, 100)
        XCTAssertLessThan(cost, 100)
    }
}
