import XCTest

/// The Pencil annotator (documents before iOS 27) draws every page up front, so it keeps the old
/// 150-page limit for documents; a note's copy always opens (2026-11-24).
final class PencilAnnotatorLimitTests: XCTestCase {
    func testThePencilAnnotatorKeepsItsPageLimitForDocumentsOnly() {
        XCTAssertNil(PencilAnnotatorLimit.refusal(isDocument: true, pageCount: 150))
        XCTAssertEqual(PencilAnnotatorLimit.refusal(isDocument: true, pageCount: 151),
                       "Marking up a PDF longer than 150 pages needs iOS 27.")
        XCTAssertNil(PencilAnnotatorLimit.refusal(isDocument: false, pageCount: 400), "a note's copy always opens")
        XCTAssertNil(PencilAnnotatorLimit.refusal(isDocument: true, pageCount: 1))
    }
}
