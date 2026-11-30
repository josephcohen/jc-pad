import AppKit
import XCTest

/// Long notes are styled top first, the rest in background chunks. When the
/// pass finishes, the result must equal one full synchronous highlight.
@MainActor
final class ChunkedHighlightTests: XCTestCase {
    private func reference(_ text: String, _ h: MarkdownHighlighter) -> NSAttributedString {
        let ref = NSMutableAttributedString(string: text, attributes: h.baseAttributes)
        _ = h.highlight(ref, around: NSRange(location: 0, length: ref.length))
        return ref
    }

    func testChunkedEqualsFullHighlight() {
        let text = BenchmarkLibrary.markdown(bytes: 150_000, seed: 7)
        let storage = MarkdownTextStorage()
        storage.load(text)
        XCTAssertNotNil(storage.highlightFrontier, "a long note is styled in chunks")
        storage.finishHighlighting()
        XCTAssertNil(storage.highlightFrontier)
        XCTAssertTrue(storage.isEqual(to: reference(text, storage.highlighter)))
    }

    func testEditsDuringThePassStillEndStyledCorrectly() {
        let text = BenchmarkLibrary.markdown(bytes: 150_000, seed: 9)
        let storage = MarkdownTextStorage()
        storage.load(text)
        storage.highlightNextChunk()
        // Type near the top (styled) and far below the frontier (not yet styled), and open a fence.
        storage.replaceCharacters(in: NSRange(location: 10, length: 0), with: "new **words** ")
        storage.replaceCharacters(in: NSRange(location: storage.length - 20, length: 0), with: "\n```\ncode\n```\n")
        storage.finishHighlighting()
        XCTAssertTrue(storage.isEqual(to: reference(storage.string, storage.highlighter)))
    }

    func testShortNoteIsStyledAtOnce() {
        let storage = MarkdownTextStorage()
        storage.load("# Title\n\nSome **bold** text.")
        XCTAssertNil(storage.highlightFrontier)
    }

    func testBackgroundPassFinishesOnItsOwn() {
        let storage = MarkdownTextStorage()
        storage.load(BenchmarkLibrary.markdown(bytes: 100_000, seed: 3))
        let end = Date().addingTimeInterval(5)
        while storage.highlightFrontier != nil && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertNil(storage.highlightFrontier)
    }
}
