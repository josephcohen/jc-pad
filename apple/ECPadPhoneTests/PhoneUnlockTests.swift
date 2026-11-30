import XCTest
@testable import EC_Pad

/// iOS runs Library AI only unlocked. Unlocking tells it at once (as the Mac does), not a rescan
/// after Face ID, which the scene no longer runs for an inactive-and-back (`sceneBecameActive`).
@MainActor
final class PhoneUnlockTests: XCTestCase {
    func testUnlockingTellsLibraryAIWithoutARescan() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-phone-unlock-\(UUID().uuidString)")
        let support = FileManager.default.temporaryDirectory.appendingPathComponent("ec-phone-unlock-support-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: support) }
        try Data("# Note\n\nSynthetic fixture.\n".utf8).write(to: root.appendingPathComponent("note.md"))
        let ai = LibraryAIController(requestProvider: { nil }, location: { _ in support.appendingPathComponent("index.json") })
        defer { ai.cancel() }
        let model = AppModel(lock: AppLock(enabled: true, relockAfter: 0, authenticate: { _ in true }),
                             connectionURL: { _ in support.appendingPathComponent("connections.json") }, libraryAI: ai)
        XCTAssertTrue(model.lock.isLocked)
        await model.openLibrary(root, persist: false)
        XCTAssertEqual(model.snapshot.sheets.count, 1)
        XCTAssertFalse(ai.isUnlocked, "iOS holds Library AI while locked")

        model.lock.unlock()
        for _ in 0..<200 where !ai.isUnlocked { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(model.lock.isLocked)
        XCTAssertTrue(ai.isUnlocked, "unlocking did not reach Library AI")
    }
}
