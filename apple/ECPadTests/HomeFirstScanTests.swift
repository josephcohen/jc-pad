import AppKit
import SwiftUI
import XCTest

/// No false “empty” at launch (2026-11-14, B9): Home says “Your writing will appear here” only
/// once the library's first scan has published, and an empty library still says it after; the
/// capture tiles act whenever they look enabled and buzz only when they act. Temp libraries;
/// snapshots of Home before and after the first scan in `apple/build/snapshots/`.
@MainActor
final class HomeFirstScanTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-first-scan-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func makeModel() -> AppModel {
        let support = root.appendingPathComponent("support")
        return AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") },
                        pinsURL: { _ in support.appendingPathComponent("p.json") },
                        journalURL: { _ in support.appendingPathComponent("j.json") },
                        claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                        draftsURL: { _ in support.appendingPathComponent("drafts") })
    }

    /// A folder library holding `notes`.
    private func library(_ name: String, notes: [String: String]) throws -> URL {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for (path, text) in notes { try Data(text.utf8).write(to: url.appendingPathComponent(path)) }
        // A folder, so an empty library isn't seeded with a welcome note (`seedIfEmpty`).
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Work"), withIntermediateDirectories: true)
        return url
    }

    private func home(_ model: AppModel, _ name: String, dark: Bool = false) throws {
        let png = try XCTUnwrap(VoiceScreenTests.render(PhoneHomeView().environment(model).environment(\.phoneLayout, true),
                                                        size: NSSize(width: 402, height: 640), dark: dark))
        print("snapshot: \(try EditorSnapshotTests.write(png, name: name).path)")
    }

    /// Opens `url` with a scan that takes a second (the first scan of a big iCloud library).
    private func opening(_ model: AppModel, _ url: URL) async throws -> Task<Void, Never> {
        model.scanLibrary = { store, previous in
            Thread.sleep(forTimeInterval: 1.0)
            return try store.scan(reusing: previous)
        }
        let task = Task { await model.openLibrary(url, persist: false) }
        for _ in 0..<200 where model.libraryURL != url { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(100))
        return task
    }

    func testTheEmptyHintWaitsForTheFirstScanAndAnEmptyLibraryStillGetsIt() async throws {
        // A library with notes: nothing says “empty” while it is read.
        let model = makeModel()
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        let full = try library("full", notes: ["a.md": "# Groceries\n\nMilk.\n", "b.md": "# Call\n\nThe buyer.\n"])
        var task = try await opening(model, full)
        XCTAssertFalse(model.hasScannedLibrary, "the first scan has not published")
        XCTAssertFalse(PhoneHomeView.showsEmptyHint(total: model.homeCards().total, scanned: model.hasScannedLibrary))
        try home(model, "home-before-first-scan")
        await task.value
        XCTAssertTrue(model.hasScannedLibrary)
        XCTAssertEqual(model.homeCards().total, 2)
        XCTAssertFalse(PhoneHomeView.showsEmptyHint(total: model.homeCards().total, scanned: model.hasScannedLibrary))
        XCTAssertTrue(model.isUsable, "the tiles act")
        try home(model, "home-after-first-scan")

        // Another library opening: the flag starts over; an empty one gets the hint after its scan.
        let empty = try library("empty", notes: [:])
        task = try await opening(model, empty)
        XCTAssertFalse(model.hasScannedLibrary, "reset when a library opens")
        XCTAssertFalse(PhoneHomeView.showsEmptyHint(total: model.homeCards().total, scanned: model.hasScannedLibrary))
        await task.value
        XCTAssertTrue(model.hasScannedLibrary)
        XCTAssertEqual(model.homeCards().total, 0)
        XCTAssertTrue(PhoneHomeView.showsEmptyHint(total: 0, scanned: model.hasScannedLibrary), "an empty library still says so")
        try home(model, "home-empty-library-after-scan")
    }
}
