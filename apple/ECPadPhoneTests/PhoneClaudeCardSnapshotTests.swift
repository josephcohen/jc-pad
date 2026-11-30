import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// A project's Items on the iPhone as iOS draws them, with Claude Code's notes in Claude's orange
/// beside the writer's (owner, 2026-11-16): `apple/build/snapshots/ios/ios-claude-cards-iphone-<light|dark>.png`.
@MainActor
final class PhoneClaudeCardSnapshotTests: XCTestCase {
    func testClaudeCardsOnTheIPhone() async throws {
        for dark in [false, true] {
            let shell = try await PhoneScreenShell(.iphone, dark: dark)
            defer { shell.close() }
            // Two synthetic Claude Code notes in the fixture's project, picked up by a rescan.
            let notes = shell.root.appendingPathComponent("library").appendingPathComponent(PhoneScreenShell.project + "/Claude Code")
            try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
            for (name, text) in [("pricing-research.md", "# Pricing research\n\nThree comparable tools charge between eight and twelve dollars a month."),
                                 ("onboarding-audit.md", "# Onboarding audit\n\nThe first screen asks for two choices before any writing can start.")] {
                try Data(text.utf8).write(to: notes.appendingPathComponent(name))
            }
            await shell.model.refresh()
            for _ in 0..<300 where shell.model.projectItems(PhoneScreenShell.project).filter({ $0.type == .claudeCode }).count < 2 {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(shell.model.projectItems(PhoneScreenShell.project).filter { $0.type == .claudeCode }.count, 2)
            try await PhoneScreenSnapshotTests.show(.project, in: shell, regular: false)
            shell.attach(self, name: "ios-claude-cards-iphone-\(dark ? "dark" : "light")")
        }
    }
}
