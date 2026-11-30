import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// Bold Text (Settings › Accessibility › Display & Text Size): Helvetica Neue does not follow it by
/// itself, so the chrome (`Theme.ui`) steps its weight up from the environment's `legibilityWeight`
/// and the editor re-styles its note with the bold face. With the setting off nothing changes.
@MainActor
final class PhoneBoldTextTests: XCTestCase {
    func testChromeStepsItsWeightUpOnlyWithBoldText() {
        let plain = Theme.standard
        var bold = plain
        bold.boldText = true
        XCTAssertFalse(plain.boldText, "off by default")
        XCTAssertEqual(plain.ui(13), Font.custom("Helvetica Neue", size: 13, relativeTo: .body).weight(.regular), "off: unchanged")
        XCTAssertEqual(plain.ui(13, .medium), Font.custom("Helvetica Neue", size: 13, relativeTo: .body).weight(.medium), "off: unchanged")
        XCTAssertEqual(bold.ui(13), plain.ui(13, .semibold))
        XCTAssertEqual(bold.ui(13, .medium), plain.ui(13, .semibold))
        XCTAssertEqual(bold.ui(13, .semibold), plain.ui(13, .bold))
    }

    private struct Probe: View {
        @Environment(\.theme) private var theme
        let report: (Bool) -> Void
        var body: some View { Color.clear.onAppear { report(theme.boldText) }.onChange(of: theme.boldText) { report($1) } }
    }

    func testTheThemeFollowsTheEnvironmentsLegibilityWeight() async throws {
        for weight in [UILegibilityWeight.regular, .bold] {
            var seen: Bool?
            let host = UIHostingController(rootView: Probe { seen = $0 }.modifier(LegibilityWeightTheme()).environment(\.theme, .standard))
            host.traitOverrides.legibilityWeight = weight
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
            window.rootViewController = host
            window.makeKeyAndVisible()
            for _ in 0..<100 where seen == nil { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(seen, weight == .bold, "\(weight.rawValue)")
            window.isHidden = true
        }
    }

    func testTheEditorUsesTheBoldFaceAndGoesBack() throws {
        let note = "# Title\n\nPlain words in a paragraph.\n"
        let editor = try PhoneEditorHarness(note)
        defer { editor.close() }
        let at = (note as NSString).range(of: "Plain").location
        func font() throws -> UIFont { try XCTUnwrap(editor.controller.storage.attribute(.font, at: at, effectiveRange: nil) as? UIFont) }
        // The Simulator runs with Bold Text off: the view was made with the regular face.
        let regular = try font()
        XCTAssertFalse(regular.fontDescriptor.symbolicTraits.contains(.traitBold))
        editor.controller.applyBoldText(false)
        XCTAssertEqual(try font(), regular, "off again: nothing changes")
        editor.controller.applyBoldText(true)
        XCTAssertTrue(try font().fontDescriptor.symbolicTraits.contains(.traitBold), "Bold Text: the bold face")
        XCTAssertEqual(try font().pointSize, regular.pointSize, "at the same size")
        editor.controller.applyBoldText(false)
        XCTAssertEqual(try font(), regular, "back to the regular face")
    }
}
