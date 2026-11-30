import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// The iPad's note bar and project page drawn by iOS on the iPad Simulator (skipped on an iPhone):
/// the real toolbar, which replaced the hand-drawn `ipad-note-toolbar-*` fixture. Writes
/// `apple/build/snapshots/ios/ios-ipad-<screen>-<orientation>-<light|dark>.png`.
@MainActor
final class PadScreenSnapshotTests: XCTestCase {
    func testTheIPadsNoteBarAndProjectPage() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "the iPad Simulator")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let long = max(scene.effectiveGeometry.coordinateSpace.bounds.width, scene.effectiveGeometry.coordinateSpace.bounds.height)
        let short = min(scene.effectiveGeometry.coordinateSpace.bounds.width, scene.effectiveGeometry.coordinateSpace.bounds.height)
        for (orientation, size) in [("portrait", CGSize(width: short, height: long)), ("landscape", CGSize(width: long, height: short))] {
            for dark in [false, true] {
                let shell = try await PhoneScreenShell(size: size, regular: true, dark: dark)
                defer { shell.close() }
                let suffix = "\(orientation)-\(dark ? "dark" : "light")"
                for sidebar in [false, true] {
                    try await PhoneScreenSnapshotTests.show(.note, in: shell, regular: true)
                    if sidebar {
                        shell.model.setDrawer(open: true)
                        try await shell.settle(1.2)
                    }
                    // The bar's buttons (the platter views `barItems` reads are not drawn on the
                    // iOS 26.5 runtime: it found none), left to right.
                    let items = TopCornerTests.barButtons(shell).map(\.frame)
                    let name = "ios-ipad-note-\(sidebar ? "sidebar-" : "")\(suffix)"
                    print("bar \(name): \(items.map { "\(Int($0.minX))…\(Int($0.maxX)) (\(Int($0.width)) pt)" })")
                    shell.attach(self, name: name)
                    let actions = items.suffix(3).prefix(2)   // then “…” (2026-11-20: no Edit, no corner)
                    XCTAssertEqual(actions.count, 2, name)
                    for item in actions { XCTAssertGreaterThan(item.width, 55, "\(name): Mark Up and Claude are titled") }
                    for (left, right) in zip(items, items.dropFirst()) { XCTAssertLessThanOrEqual(left.maxX, right.minX + 0.5, "\(name): no overlap") }
                    // No Settings or Import to Annotate in the bar (2026-11-20); nothing folded into
                    // the system's More; inside the window.
                    let buttons = TopCornerTests.barButtons(shell)
                    print("bar \(name): \(TopCornerTests.describe(buttons))")
                    let names = buttons.map(\.name)
                    XCTAssertFalse(names.contains(TopCornerTests.overflowSymbol), "\(name): nothing folded")
                    XCTAssertFalse(names.contains(TopCornerTests.importSymbol) || names.contains(TopCornerTests.settingsSymbol), "\(name): \(names)")
                    for button in buttons.suffix(3) { XCTAssertTrue(shell.window.bounds.contains(button.frame), "\(name): \(button.name) inside") }
                }
                try await PhoneScreenSnapshotTests.show(.project, in: shell, regular: true)
                shell.attach(self, name: "ios-ipad-project-\(suffix)")
            }
        }
    }
}
