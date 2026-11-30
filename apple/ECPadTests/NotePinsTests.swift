import XCTest

@MainActor
final class NotePinsTests: XCTestCase {
    private func location() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ec-pins-\(UUID().uuidString)/pins.json")
    }

    func testPinsPersistInStableOrderAndUnpin() throws {
        let url = location()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let pins = try NotePins(url: url)
        try pins.toggle("first.md")
        try pins.toggle("second.md")
        XCTAssertEqual(try NotePins(url: url).paths, ["second.md", "first.md"])
        try pins.toggle("first.md")
        XCTAssertEqual(try NotePins(url: url).paths, ["second.md"])
    }

    func testMovesTrashRestoreAndFolderBoundariesPreservePins() throws {
        let url = location()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let pins = try NotePins(url: url)
        try pins.toggle("Work/a.md")
        try pins.toggle("Workshop/b.md")
        try pins.remap(from: "Work", to: "Projects", descendants: true)
        XCTAssertEqual(pins.paths, ["Workshop/b.md", "Projects/a.md"])
        try pins.remap(from: "Projects/a.md", to: ".trash/a.md")
        try pins.remap(from: ".trash/a.md", to: "restored.md")
        XCTAssertTrue(pins.contains("restored.md"))
        try pins.remap(from: "restored.md", to: ".trash/a.md")
        try pins.clearTrash()
        XCTAssertEqual(pins.paths, ["Workshop/b.md"])
        try pins.toggle(".trash/ignored.md")
        XCTAssertEqual(pins.paths.count, 1)
    }

    func testFailedWritePreservesMemoryAndCorruptStorageIsNotOverwritten() throws {
        let root = location().deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let blocked = root.appendingPathComponent("blocked")
        try Data("file".utf8).write(to: blocked)
        let pins = try NotePins(url: blocked.appendingPathComponent("pins.json"))
        XCTAssertThrowsError(try pins.toggle("a.md"))
        XCTAssertTrue(pins.paths.isEmpty)
        let corrupt = root.appendingPathComponent("bad.json")
        try Data("broken".utf8).write(to: corrupt)
        XCTAssertThrowsError(try NotePins(url: corrupt))
        XCTAssertEqual(try String(contentsOf: corrupt, encoding: .utf8), "broken")
    }

    func testLibraryIdentityIsScoped() {
        let a = URL(fileURLWithPath: "/tmp/pins-library-a")
        let b = URL(fileURLWithPath: "/tmp/pins-library-b")
        XCTAssertNotEqual(NotePins.url(for: a), NotePins.url(for: b))
        XCTAssertEqual(NotePins.url(for: a), NotePins.url(for: a.appendingPathComponent("./")))
    }

    func testAppPinsExcludeDuplicatesFollowMovesAndSwitchLibraries() async throws {
        let root = location().deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("first")
        let second = root.appendingPathComponent("second")
        for library in [first, second] {
            try FileManager.default.createDirectory(at: library.appendingPathComponent("Work"), withIntermediateDirectories: true)
            try Data("# Note\nSynthetic content".utf8).write(to: library.appendingPathComponent("note.md"))
        }
        let suite = "ec-pins-scope-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(lock: AppLock(enabled: false), pinsURL: { $0.appendingPathComponent("support/pins.json") },
                             scopeDefaults: defaults)
        await model.openLibrary(first, persist: false)
        for _ in 0..<100 where model.snapshot.sheets.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let sheet = try XCTUnwrap(model.snapshot.sheets.first)
        model.togglePin(sheet)
        XCTAssertEqual(model.pinnedSheets.map(\.path), ["note.md"])
        XCTAssertEqual(model.recentSections().flatMap(\.sheets).map(\.path), [], "a pinned note is listed under Pinned only (2026-10-17)")
        model.selectScope(.folder("Work"))
        XCTAssertTrue(model.pinnedSheets.isEmpty, "Pinned is part of the named scope")
        model.move(sheet, to: "Work")
        for _ in 0..<100 where !model.snapshot.contains("Work/note.md") { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.pinnedSheets.map(\.path), ["Work/note.md"])
        let moved = try XCTUnwrap(model.snapshot.sheets.first)
        model.trash(moved)
        for _ in 0..<100 where model.snapshot.trash.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(model.pinnedSheets.isEmpty)
        model.restore(try XCTUnwrap(model.snapshot.trash.first))
        for _ in 0..<100 where model.snapshot.sheets.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.pinnedSheets.count, 1)
        await model.openLibrary(second, persist: false)
        XCTAssertTrue(model.notePins?.paths.isEmpty == true)
        await model.openLibrary(first, persist: false)
        XCTAssertEqual(model.notePins?.paths.count, 1)
        model.libraryAI.cancel()
    }
}
