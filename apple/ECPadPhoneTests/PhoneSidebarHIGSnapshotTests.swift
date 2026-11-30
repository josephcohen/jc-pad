import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// The sidebar redrawn by the HIG (2026-11-20), drawn by iOS: the folded iPhone's drawer (light,
/// dark, and at an accessibility text size), the unfolded Duo's split sidebar (light, dark), All
/// Notes with a folder filter on, and a folded group. Writes
/// `apple/build/snapshots/ios/sidebar-hig-<phase>-<screen>-<light|dark>.png`.
@MainActor
final class PhoneSidebarHIGSnapshotTests: XCTestCase {
    static let phase = "after"

    private func name(_ screen: String, dark: Bool) -> String {
        "sidebar-hig-\(Self.phase)-\(screen)-\(dark ? "dark" : "light")"
    }

    func testThePhoneDrawer() async throws {
        for dark in [false, true] {
            let shell = try await PhoneScreenShell(.iphone, dark: dark)
            defer { shell.close() }
            shell.model.showHome()
            shell.model.phonePath = []
            try await shell.settle()
            XCTAssertTrue(shell.openPhoneDrawer(), "a swipe from the edge opens the drawer")
            try await shell.settle(1.0)
            shell.attach(self, name: name("phone-drawer", dark: dark))
        }
    }

    func testThePhoneDrawerAtAnAccessibilityTextSize() async throws {
        let shell = try await PhoneScreenShell(.iphone, textSize: .accessibilityExtraLarge)
        defer { shell.close() }
        shell.model.showHome()
        shell.model.phonePath = []
        try await shell.settle()
        XCTAssertTrue(shell.openPhoneDrawer())
        try await shell.settle(1.0)
        shell.attach(self, name: name("phone-drawer-ax", dark: false))
    }

    func testTheSplitSidebar() async throws {
        for dark in [false, true] {
            let shell = try await PhoneScreenShell(.duoInnerLandscape, dark: dark)
            defer { shell.close() }
            shell.model.openProject(PhoneScreenShell.project)
            shell.model.setDrawer(open: true)
            try await shell.settle(1.2)
            shell.attach(self, name: name("split-project", dark: dark))
            shell.model.selectScope(.all)
            shell.model.chooseFolderFilter(.folder(PhoneScreenShell.folder))
            try await shell.settle(1.0)
            shell.attach(self, name: name("split-folder-filter", dark: dark))
        }
    }

    func testAFoldedGroup() async throws {
        let shell = try await PhoneScreenShell(.duoInnerLandscape)
        defer { shell.close() }
        shell.model.openProject(PhoneScreenShell.project)
        shell.model.setDrawer(open: true)
        shell.model.sidebarFolds.setCollapsed(.projects, true)
        shell.model.sidebarFolds.setCollapsed(.recent, true)
        defer {
            shell.model.sidebarFolds.setCollapsed(.projects, false)
            shell.model.sidebarFolds.setCollapsed(.recent, false)
        }
        try await shell.settle(1.2)
        shell.attach(self, name: name("split-collapsed", dark: false))
    }
}
