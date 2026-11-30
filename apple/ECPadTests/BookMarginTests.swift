import XCTest

/// The margin's ink becoming notes (pure): strokes written together are one note, ink written in
/// a wider margin is scaled down (never up), typed notes stack without overlapping.
final class BookMarginTests: XCTestCase {
    func testStrokesWrittenTogetherAreOneNote() {
        let bounds = [CGRect(x: 10, y: 100, width: 80, height: 20),   // a word
                      CGRect(x: 12, y: 300, width: 50, height: 18),   // far below: another note
                      CGRect(x: 20, y: 124, width: 60, height: 22),   // the next line of the first
                      CGRect(x: 4, y: 90, width: 6, height: 50)]      // a bracket beside the first
        XCTAssertEqual(BookMarginInk.groups(bounds), [[3, 0, 2], [1]])
        XCTAssertEqual(BookMarginInk.groups([]), [])
        XCTAssertEqual(BookMarginInk.groups([CGRect(x: 0, y: 0, width: 10, height: 10), CGRect(x: 0, y: 39, width: 10, height: 10)]),
                       [[0], [1]], "a gap wider than 28 pt starts a new note")
    }

    func testInkScalesDownNeverUp() {
        XCTAssertEqual(BookMarginInk.scale(noteWidth: 220, marginWidth: 150), 150 / 220, accuracy: 0.0001)
        XCTAssertEqual(BookMarginInk.scale(noteWidth: 150, marginWidth: 220), 1)
        XCTAssertEqual(BookMarginInk.scale(noteWidth: 0, marginWidth: 220), 1)
    }

    func testTypedNotesStackBelowEachOther() {
        let tops = BookMarginInk.stacked([(top: 100, height: 50), (top: 40, height: 30), (top: 110, height: 20)], gap: 6)
        XCTAssertEqual(tops, [100, 40, 156])
    }
}
