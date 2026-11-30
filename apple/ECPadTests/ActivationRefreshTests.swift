import XCTest

/// The iPhone rescans the library when its scene comes back from the background (and on the first
/// activation), not when it was only inactive: Control Center, Notification Center and the Face ID
/// prompt leave nothing on disk changed (`AppModel.sceneBecameActive`).
@MainActor
final class ActivationRefreshTests: XCTestCase {
    func testOnlyAReturnFromTheBackgroundRescans() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-activation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("# Note\n".utf8).write(to: root.appendingPathComponent("note.md"))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        await model.openLibrary(root, persist: false)
        var seen = -1
        for _ in 0..<10 where seen != model.scansStarted {
            seen = model.scansStarted
            try await Task.sleep(for: .seconds(1))
        }
        func scans(after body: () -> Void) async throws -> Int {
            let before = model.scansStarted
            body()
            try await Task.sleep(for: .milliseconds(500))
            return model.scansStarted - before
        }

        let first = try await scans { model.sceneBecameActive() }
        XCTAssertEqual(first, 1, "the first activation rescans")
        let inactive = try await scans { model.flushSave(); model.sceneBecameActive() }
        XCTAssertEqual(inactive, 0, "inactive and back (Control Center, the Face ID prompt) does not rescan")
        let background = try await scans { model.sceneEnteredBackground(); model.sceneBecameActive() }
        XCTAssertEqual(background, 1, "back from the background rescans")
        let again = try await scans { model.sceneBecameActive() }
        XCTAssertEqual(again, 0)
    }
}
