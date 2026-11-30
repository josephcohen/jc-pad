import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// The note bar of the split (the Duo unfolded, the iPad): Mark Up and Claude (and Done while
/// editing) carry their names beside their symbols where the bar is horizontal (2026-11-14, the
/// owner on the iPad's bare icons: "confusing as hell"); where a folding iPhone's bar goes vertical
/// (landscape) each stays a `Label`, whose symbol the system draws; the iPhone stack stays glyphs.
/// No Edit since 2026-11-20. Real `ContentView` in the host's scene; temp libraries only.
@MainActor
final class NoteBarLabelTests: XCTestCase {
    func testDoneIsACheckmark() {
        XCTAssertEqual(NoteDoneButton.title, "Done")
        XCTAssertEqual(NoteDoneButton.symbol, "checkmark")
    }

    func testTitlesShowWhereTheBarIsHorizontal() {
        XCTAssertTrue(NoteBarTitles.shown(pad: false, size: CGSize(width: 669, height: 951)), "the Duo unfolded, portrait")
        XCTAssertFalse(NoteBarTitles.shown(pad: false, size: CGSize(width: 951, height: 669)), "the Duo unfolded, landscape: a vertical bar")
        XCTAssertTrue(NoteBarTitles.shown(pad: true, size: CGSize(width: 1210, height: 834)), "an iPad in landscape")
        XCTAssertTrue(NoteBarTitles.shown(pad: true, size: CGSize(width: 834, height: 1210)))
    }

    /// The Duo unfolded in portrait, the sidebar away and open: Mark Up and Claude are titled
    /// (wider than a glyph), “…” a glyph, and the bar holds nothing else (2026-11-20: no Edit, no
    /// corner); in landscape they stay glyphs; on the iPhone stack too.
    func testTheSplitsNoteBarNamesItsActions() async throws {
        for (display, sidebar) in [(PhoneScreenShell.Display.duoInner, false), (.duoInner, true), (.duoInnerLandscape, false), (.iphone, false)] {
            let shell = try await PhoneScreenShell(display)
            defer { shell.close() }
            try await PhoneScreenSnapshotTests.show(.note, in: shell, regular: display.regular)
            if sidebar {
                shell.model.setDrawer(open: true)
                try await shell.settle(1.2)
            }
            // The bar's platters, else its buttons as UIKit draws them (some runtimes draw no
            // platter views: `barItems` found none on the iPhone 18 Pro Max Simulator).
            var items = shell.barItems(widest: true)
            if items.isEmpty { items = TopCornerTests.barButtons(shell).map(\.frame) }
            let name = "ios-note-bar-\(display.rawValue)\(sidebar ? "-sidebar" : "")"
            shell.attach(self, name: name)
            print("bar \(name): \(items.map { "\(Int($0.minX))…\(Int($0.maxX)) (\(Int($0.width)) pt)" })")
            // The hosted Duo Simulator mixes a horizontal bar with its vertical one at the outer
            // display's edge (lessons 2026-11-12): recorded there, judged on the other hosts.
            if !TopCornerTests.deviceTag.isEmpty { continue }
            XCTAssertGreaterThanOrEqual(items.count, 3, name)
            let trailing = Array(items.suffix(3)), actions = trailing.prefix(2)
            for item in items { XCTAssertLessThanOrEqual(item.maxX, display.size.width, "\(name): inside the window") }
            for (left, right) in zip(items, items.dropFirst()) { XCTAssertLessThanOrEqual(left.maxX, right.minX + 0.5, "\(name): no overlap") }
            if display == .duoInner {
                for item in actions { XCTAssertGreaterThan(item.width, 55, "\(name): Mark Up and Claude are titled") }
                for item in trailing.suffix(1) { XCTAssertLessThan(item.width, 50, "\(name): ⋯ stays a glyph") }
            } else {
                for item in actions { XCTAssertLessThan(item.width, 50, "\(name): glyphs") }
            }
        }
    }
}
