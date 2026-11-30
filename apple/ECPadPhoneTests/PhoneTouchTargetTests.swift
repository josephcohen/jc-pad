import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// iOS hit areas of at least 44 × 44 pt for the small controls (`TouchTarget`, 2026-11-14): the
/// hit area grows, the layout does not (fields, headers and bars keep their height).
@MainActor
final class PhoneTouchTargetTests: XCTestCase {
    private func size<V: View>(_ view: V) -> CGSize {
        let model = AppModel(lock: AppLock(enabled: false))
        let host = UIHostingController(rootView: view.environment(model).environment(\.theme, .standard))
        return host.sizeThatFits(in: CGSize(width: 400, height: 400))
    }

    func testSmallControlsReach44PointsWithoutGrowing() {
        let t = Theme.standard
        XCTAssertEqual(t.minimumHitTarget, 44)
        // The faces: 28 pt glyph buttons, the Note / Live capsule (24), the conversation's × (16) and Send (26).
        for (name, face) in [("28 pt glyph", CGSize(width: 28, height: 28)), ("Note / Live capsule", CGSize(width: 56, height: 24)),
                             ("conversation ×", CGSize(width: 16, height: 16)), ("Send", CGSize(width: 26, height: 26)),
                             ("book …", CGSize(width: 32, height: 32)), ("Read All", CGSize(width: 50, height: 15))] {
            let (dx, dy) = TouchTarget.spill(face: face, minimum: t.minimumHitTarget)
            XCTAssertGreaterThanOrEqual(face.width + 2 * dx, 44, name)
            XCTAssertGreaterThanOrEqual(face.height + 2 * dy, 44, name)
        }
        XCTAssertEqual(TouchTarget.spill(face: CGSize(width: 60, height: 50), minimum: 44).dx, 0, "a large face is left alone")

        // Layout: the face's size, with or without the larger hit area.
        let glyph = Image(systemName: "ellipsis").frame(width: t.titleIconSize, height: t.titleIconSize)
        XCTAssertEqual(size(Button {} label: { glyph.touchTarget() }.buttonStyle(.plain)), size(Button {} label: { glyph }.buttonStyle(.plain)))
        XCTAssertEqual(size(Button {} label: { glyph.touchTarget() }.buttonStyle(.plain)).height, t.titleIconSize, accuracy: 0.5)
        let text = Text("Read All").font(t.ui(t.uiSizeSm, .medium))
        XCTAssertEqual(size(Button {} label: { text.touchTarget() }.buttonStyle(.plain)), size(Button {} label: { text }.buttonStyle(.plain)))
        // Side by side (the conversation's … and ×): the width is real layout, at least 44.
        XCTAssertEqual(size(Image(systemName: "xmark").frame(width: 16, height: 16).touchTarget(widthInLayout: true)).width, 44, accuracy: 0.5)
        XCTAssertEqual(size(Image(systemName: "xmark").frame(width: 16, height: 16).touchTarget(widthInLayout: true)).height, 16, accuracy: 0.5)
        // A field row keeps its height with the dictation mic inside it.
        XCTAssertEqual(size(DictationButton(target: .claudeField)).height, t.titleIconSize, accuracy: 0.5)
    }
}
