import XCTest

/// A rescan that finds the library as it is listed publishes nothing: no snapshot change (so no
/// fan-out to Library AI, exports and every list) and no new preview revision. One that finds an
/// outside edit still publishes it.
@MainActor
final class QuietRescanTests: XCTestCase {
    func testRescanWithNothingChangedPublishesNothing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-quiet-rescan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Folder"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("# One\n\nFirst.".utf8).write(to: root.appendingPathComponent("one.md"))
        try Data("# Two\n\nSecond.".utf8).write(to: root.appendingPathComponent("Folder/two.md"))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        await model.openLibrary(root, persist: false)
        var seen = -1
        for _ in 0..<10 where seen != model.scansStarted {
            seen = model.scansStarted
            try await Task.sleep(for: .seconds(1))
        }
        XCTAssertEqual(model.snapshot.sheets.count, 2)
        let version = model.snapshotVersion, revision = model.libraryContentRevision, scans = model.scansStarted

        await model.refresh()
        await model.refresh()
        XCTAssertEqual(model.scansStarted - scans, 2, "the rescans ran")
        XCTAssertEqual(model.snapshotVersion, version, "a rescan with nothing changed set the snapshot")
        XCTAssertEqual(model.libraryContentRevision, revision, "a rescan with nothing changed bumped the preview revision")

        // Another device edits a note: the next rescan publishes it.
        try Data("# Two, edited\n\nSecond.".utf8).write(to: root.appendingPathComponent("Folder/two.md"), options: .atomic)
        await model.refresh()
        XCTAssertGreaterThan(model.snapshotVersion, version)
        XCTAssertGreaterThan(model.libraryContentRevision, revision)
        XCTAssertEqual(model.snapshot.sheets.first { $0.path == "Folder/two.md" }?.title, "Two, edited")
    }

    /// Records a rescan reads that are not notes (here another device marking a note as written by
    /// Claude) still reach Library AI when no note changed.
    func testQuietRescanStillHandsReadRecordsToLibraryAI() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-quiet-records-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("# Mine\n\nWritten by me.".utf8).write(to: root.appendingPathComponent("mine.md"))
        try Data("# Theirs\n\nWritten by Claude.".utf8).write(to: root.appendingPathComponent("theirs.md"))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        await model.openLibrary(root, persist: false)
        await model.refresh()
        XCTAssertEqual(model.libraryAI.notePaths, ["mine.md", "theirs.md"])
        let version = model.snapshotVersion

        let marks = ClaudeNoteLedger.url(for: root)
        try FileManager.default.createDirectory(at: marks.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"paths":["theirs.md"]}"#.utf8).write(to: marks, options: .atomic)
        await model.refresh()
        XCTAssertEqual(model.snapshotVersion, version, "no note changed")
        XCTAssertTrue(model.claudeWrittenPaths.contains("theirs.md"))
        XCTAssertEqual(model.libraryAI.notePaths, ["mine.md"], "Library AI still reads a note another device marked as Claude's")
    }
}
