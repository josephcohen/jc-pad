import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// The phone's and the Duo's screens drawn by iOS (UIKit host, real `ContentView`, real navigation
/// bar, iOS tokens and Dynamic Type), light and dark, at the iPhone 17 Pro (402 pt), the Duo's outer
/// display (466 pt) and the Duo unfolded (669 × 951, 951 × 669). Written to
/// `apple/build/snapshots/ios/ios-<screen>-<display>-<light|dark>.png`; the Mac's phone-layout
/// renders (`phone-*`, `home-cards-iphone-*`) stay as AppKit approximations.
@MainActor
final class PhoneScreenSnapshotTests: XCTestCase {
    enum Screen: String, CaseIterable { case home, drawer, list, note, project, claude, recording }

    /// Puts `shell` on `screen` (each step from the one before it, in `Screen.allCases` order).
    static func show(_ screen: Screen, in shell: PhoneScreenShell, regular: Bool) async throws {
        let model = shell.model
        switch screen {
        case .home:
            model.showHome()
            if regular { model.setDrawer(open: true) } else { model.phonePath = [] }
        case .drawer:
            if regular {
                // The split's sidebar beside a folder's list: what the iPhone's drawer is here.
                model.selectScope(.folder(PhoneScreenShell.folder))
                model.setDrawer(open: true)
            } else {
                XCTAssertTrue(shell.openPhoneDrawer(), "a swipe from the edge opens the drawer")
            }
        case .list:
            model.selectScope(.folder(PhoneScreenShell.folder))
            if regular { model.setDrawer(open: true) } else { model.phoneShowList() }
        case .note:
            model.selectScope(.folder(PhoneScreenShell.folder))
            model.selectedSheet = PhoneScreenShell.note
            for _ in 0..<300 where model.openSheet?.path != PhoneScreenShell.note { try await Task.sleep(for: .milliseconds(10)) }
            if regular { model.setDrawer(open: false) } else { model.phonePath = [.list, .detail] }
        case .project:
            model.openProject(PhoneScreenShell.project)
            if regular { model.setDrawer(open: true) } else { model.phonePath = [.list] }
        case .claude:
            model.selectScope(.folder(PhoneScreenShell.folder))
            model.selectedSheet = PhoneScreenShell.note
            if regular { model.setDrawer(open: false) } else { model.phonePath = [.list, .detail] }
            try await shell.settle(0.8)
            model.notePanelTab = .claude
            model.showNotePanelSheet = true
        case .recording:
            model.showNotePanelSheet = false
            try await shell.settle(0.8)
            model.recordVoiceMemo()
            for _ in 0..<300 where model.voice.stage != .recording { try await Task.sleep(for: .milliseconds(10)) }
            shell.recorder.speak()
        }
        try await shell.settle(1.2)
    }

    func testEveryScreenAtThePhoneAndDuoSizes() async throws {
        for display in PhoneScreenShell.Display.allCases {
            for dark in [false, true] {
                let shell = try await PhoneScreenShell(display, dark: dark)
                defer { shell.close() }
                for screen in Screen.allCases {
                    try await Self.show(screen, in: shell, regular: display.regular)
                    let name = "ios-\(screen.rawValue)-\(display.rawValue)-\(dark ? "dark" : "light")"
                    shell.attach(self, name: name)
                    if screen == .note || screen == .claude {
                        print("bar \(name): \(shell.describeBar())")
                    }
                }
            }
        }
    }

    /// The recording screen with its Format menu under “Save to” (a new note; the journal has none),
    /// iPhone, light and dark: `ios-recording-format-iphone-<light|dark>.png`.
    func testTheRecordingScreenOffersAFormat() async throws {
        for dark in [false, true] {
            let shell = try await PhoneScreenShell(.iphone, dark: dark)
            defer { shell.close() }
            shell.model.recordVoiceMemo(to: .newNote(""))
            for _ in 0..<300 where shell.model.voice.stage != .recording { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(shell.model.voice.destination.offersFormat)
            shell.recorder.speak()
            try await shell.settle(1.2)
            shell.attach(self, name: "ios-recording-format-iphone-\(dark ? "dark" : "light")")
        }
    }

    /// Home, the drawer and a card list at the accessibility3 text size, on the iPhone and the outer display.
    func testLargeTextScreens() async throws {
        for display in [PhoneScreenShell.Display.iphone, .duoOuter] {
            let shell = try await PhoneScreenShell(display, textSize: .accessibilityExtraLarge)
            defer { shell.close() }
            for screen in [Screen.home, .drawer, .list] {
                try await Self.show(screen, in: shell, regular: false)
                shell.attach(self, name: "ios-\(screen.rawValue)-\(display.rawValue)-ax3-light")
            }
        }
    }
}
