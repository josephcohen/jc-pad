import Foundation
import SelfDriveKit
import XCTest

final class SelfDriveChangelogTests: XCTestCase {
    func testChangelogJsonIsValidNewestFirst() throws {
        // Locate selfdrive/Changelog.json relative to the test file (apple/ECPadTests/...)
        let testFile = URL(fileURLWithPath: #filePath)
        let repoRoot = testFile
            .deletingLastPathComponent() // ECPadTests
            .deletingLastPathComponent() // apple
            .deletingLastPathComponent() // repo root
        let changelogURL = repoRoot.appendingPathComponent("selfdrive/Changelog.json")
        let data = try Data(contentsOf: changelogURL)
        let builds = try JSONDecoder().decode([ChangelogBuild].self, from: data)
        try ChangelogValidator.validate(builds: builds)
    }
}
