import XCTest

/// Coming back to the app (each ⌘-Tab) syncs Granola only when no sync finished in the last five
/// minutes; the 15-minute timer keeps the cadence.
@MainActor
final class GranolaReturnSyncTests: XCTestCase {
    func testReturnSyncWaitsFiveMinutesAfterAFinishedSync() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ec-granola-return-\(UUID().uuidString)")
        let root = base.appendingPathComponent("library"), support = base.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try Data("# Meetings\n\nSynthetic fixture.\n".utf8).write(to: root.appendingPathComponent("meetings.md"))
        _ = try NoteConnections(url: support.appendingPathComponent("connections.json")).connect(path: "meetings.md", folderID: "folder-1")
        var runs = 0
        let granola = GranolaController(clientProvider: { runs += 1; return nil },
                                        ledgerURL: support.appendingPathComponent("granola.json"),
                                        therapyLedgerURL: { _ in support.appendingPathComponent("therapy.json") })
        let model = AppModel(lock: AppLock(enabled: false), granola: granola,
                             connectionURL: { _ in support.appendingPathComponent("connections.json") })
        await model.openLibrary(root, persist: false)
        func comeBack() async throws -> Int {
            let before = runs
            model.appWentAway()
            model.appCameBack()
            for _ in 0..<50 where runs == before { try await Task.sleep(for: .milliseconds(10)) }
            return runs - before
        }

        let never = try await comeBack()
        XCTAssertEqual(never, 1, "with no finished sync yet, coming back syncs")
        granola.lastFinishedSync = Date().addingTimeInterval(-60)
        let recent = try await comeBack()
        XCTAssertEqual(recent, 0, "a sync finished a minute ago: coming back does not sync again")
        granola.lastFinishedSync = Date().addingTimeInterval(-6 * 60)
        let stale = try await comeBack()
        XCTAssertEqual(stale, 1, "six minutes after the last sync, coming back syncs")
    }
}
