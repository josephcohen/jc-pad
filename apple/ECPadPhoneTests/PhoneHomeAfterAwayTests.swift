import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// 2026-11-19 on the phone (the app's real `ContentView` hosted on the Simulator, the Duo's outer
/// display): a note pushed over its folder's list, the scene in the background more than 10
/// minutes (the model's clock moved), and back on Home. A shorter absence keeps the note.
/// Renders go to `apple/build/snapshots/ios/`.
@MainActor
final class PhoneHomeAfterAwayTests: XCTestCase {
    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    private func away(_ model: AppModel, minutes: Double) {
        let start = Date()
        model.clock = { start }
        model.sceneEnteredBackground()
        model.clock = { start.addingTimeInterval(minutes * 60) }
        model.sceneBecameActive()
    }

    func testBackAfterElevenMinutesShowsHome() async throws {
        let display = PhoneScreenShell.Display.duoOuter
        let shell = try await PhoneScreenShell(display)
        defer { shell.close() }
        let model = shell.model
        XCTAssertTrue(model.returnsHomeAfterAway, "an iPhone")
        XCTAssertTrue(model.usesPhoneStack)
        model.selectScope(.folder(PhoneScreenShell.folder))
        model.phoneShowList()
        model.selectedSheet = PhoneScreenShell.note
        try await until { model.openSheet?.path == PhoneScreenShell.note }
        model.phoneShowDetail()
        try await shell.settle(1.0)
        XCTAssertEqual(model.phonePath, [.list, .detail])

        away(model, minutes: 9)
        try await shell.settle(0.5)
        XCTAssertEqual(model.phonePath, [.list, .detail], "9 minutes: where he was")

        away(model, minutes: 11)
        try await shell.settle(1.2)
        XCTAssertEqual(model.phonePath, [], "11 minutes: Home")
        XCTAssertEqual(model.listContent, .home)
        if let url = shell.attach(self, name: "ios-home-after-away-\(display.rawValue)-light") { print("snapshot: \(url.path)") }
    }
}
