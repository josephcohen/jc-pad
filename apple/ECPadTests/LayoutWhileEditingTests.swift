import AppKit
import XCTest

/// TextKit raises "attempted glyph generation while textStorage is editing" when a
/// layout manager has to generate glyphs before `endEditing` returns. UITextView
/// lays out non-contiguously, so opening a note on iOS crashed when the storage
/// invalidated display for its re-styled range inside `processEditing`. These tests
/// use the same non-contiguous layout on macOS: before the fix both failed with it.
@MainActor
final class LayoutWhileEditingTests: XCTestCase {
    private func makeStack() -> (MarkdownTextStorage, NSLayoutManager, NSTextContainer) {
        let storage = MarkdownTextStorage()
        let lm = MarkdownLayoutManager(theme: .standard)
        lm.allowsNonContiguousLayout = true
        let container = NSTextContainer(size: CGSize(width: 390, height: CGFloat.greatestFiniteMagnitude))
        lm.addTextContainer(container)
        storage.addLayoutManager(lm)
        return (storage, lm, container)
    }

    func testSwitchingLongNotesWithNonContiguousLayout() {
        let (storage, lm, container) = makeStack()
        storage.load(BenchmarkLibrary.markdown(bytes: 60_000, seed: 11))
        lm.ensureLayout(for: container)
        storage.load(BenchmarkLibrary.markdown(bytes: 40_000, seed: 12))
        lm.ensureLayout(for: container)
        XCTAssertEqual(lm.numberOfGlyphs, storage.length)
        storage.finishHighlighting()
        XCTAssertNil(storage.highlightFrontier)
    }

    func testTypingAndRestylingWithNonContiguousLayout() {
        let (storage, lm, container) = makeStack()
        storage.load(BenchmarkLibrary.markdown(bytes: 60_000, seed: 13))
        lm.ensureLayout(for: container)
        storage.replaceCharacters(in: NSRange(location: 30_000, length: 0), with: "new **words** ")
        storage.replaceCharacters(in: NSRange(location: 100, length: 0), with: "\n```\ncode\n")
        storage.restyle(NSRange(location: 0, length: 10)) { _ in }
        storage.replaceHighlighter(MarkdownHighlighter())
        storage.finishHighlighting()
        lm.ensureLayout(for: container)
        XCTAssertEqual(lm.numberOfGlyphs, storage.length)
    }
}
