import XCTest
@testable import EC_Pad

/// iOS's smallest text size is 11 pt: metadata (`uiSizeXs`, the version and iCloud lines) and a
/// card's chips (`chipSize`) are drawn at it on iOS; the Mac keeps 10 and 10.5 (`AccessibilityTests`).
final class PhoneTextFloorTests: XCTestCase {
    func testNoChromeTextBelowElevenPoints() {
        let t = Theme.standard
        for (name, size) in [("uiSizeXs", t.uiSizeXs), ("chipSize", t.chipSize), ("markupLabelSize", t.markupLabelSize),
                             ("marginThreadLabelSize", t.marginThreadLabelSize), ("uiSizeSm", t.uiSizeSm), ("marginNoteSize", t.marginNoteSize)] {
            XCTAssertGreaterThanOrEqual(size, name == "markupLabelSize" || name == "marginThreadLabelSize" ? 10 : 11, name)
        }
    }
}
