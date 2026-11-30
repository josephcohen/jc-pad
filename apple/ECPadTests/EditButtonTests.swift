import XCTest

@MainActor
final class EditButtonTests: XCTestCase {
    func testEditingStartsAtTheLastCaretWhenThereIsOne() {
        XCTAssertEqual(EditorFocusTarget.location(lastCaret: 37, visibleRange: NSRange(location: 10, length: 15), textLength: 80), 37)
    }

    func testEditingStartsAtTheEndOfVisibleTextWithoutALastCaret() {
        XCTAssertEqual(EditorFocusTarget.location(lastCaret: nil, visibleRange: NSRange(location: 10, length: 15), textLength: 80), 25)
        XCTAssertEqual(EditorFocusTarget.location(lastCaret: nil, visibleRange: NSRange(location: 70, length: 40), textLength: 80), 80)
    }

    func testOnlyADownwardKeyboardDismissalDragEndsEditing() {
        XCTAssertTrue(EditorFocusTarget.endsEditingOnDrag(isFirstResponder: true, velocityY: 120))
        XCTAssertFalse(EditorFocusTarget.endsEditingOnDrag(isFirstResponder: true, velocityY: -120))
        XCTAssertFalse(EditorFocusTarget.endsEditingOnDrag(isFirstResponder: false, velocityY: 120))
    }

    // The iPad note bar as iOS draws it: `ECPadPhoneTests/PadScreenSnapshotTests` (`ios-ipad-note-*`)
    // and, for the unfolded Duo, `NoteBarLabelTests` (`ios-note-bar-*`).
}
