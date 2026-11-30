import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// Dynamic Type reaches the pieces that were fixed (2026-11-14): UIKit chrome text (margin notes and
/// their buttons, an excerpt's source line, the picture placeholder) and the symbols beside chrome
/// text. Seen in `ios-{home,drawer,list}-*-ax3-light.png` (`PhoneScreenSnapshotTests`).
@MainActor
final class PhoneDynamicTypeTests: XCTestCase {
    func testUIKitChromeTextScalesWithTheTextSize() {
        let t = Theme.standard
        var standard: CGFloat = 0, large: CGFloat = 0
        UITraitCollection(preferredContentSizeCategory: .large).performAsCurrent { standard = t.uiPlatformFont(t.marginNoteSize).pointSize }
        UITraitCollection(preferredContentSizeCategory: .accessibilityExtraLarge).performAsCurrent { large = t.uiPlatformFont(t.marginNoteSize).pointSize }
        XCTAssertEqual(standard, t.marginNoteSize, accuracy: 0.01, "the default size is unchanged")
        XCTAssertGreaterThan(large, 1.5 * t.marginNoteSize, "accessibility3: larger, as the chrome's text is")
        XCTAssertEqual(t.uiPlatformFont(t.uiSize).familyName, "Helvetica Neue")
    }

    func testSymbolsBesideTextUseTheScalingChromeFont() {
        let t = Theme.standard
        XCTAssertEqual(t.glyph(t.drawerIconSize), t.ui(t.drawerIconSize))
        XCTAssertEqual(t.glyph(t.uiSizeSm, .semibold), t.ui(t.uiSizeSm, .semibold))
    }
}
