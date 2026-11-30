import XCTest

/// iCloud metadata updates rescan the library only for a change that is not ours: note history
/// and our own saves as we left them (each autosave's upload) never rescan, another device's edit
/// always does, and the query finishing its first gather does not (opening already scanned).
@MainActor
final class CloudMetadataRescanTests: XCTestCase {
    private func temporaryLibrary() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-metadata-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    func testTallyLeavesOutHistoryAndOwnWritesButNotAnotherDevicesEdit() throws {
        let root = try temporaryLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(root: root)
        let saved = try store.createSheet(in: "", content: "# One\n")
        let other = try store.createSheet(in: "", content: "# Two\n")
        let savedURL = try XCTUnwrap(store.fileURL(saved)), otherURL = try XCTUnwrap(store.fileURL(other))
        var ledger = OwnWriteLedger()
        ledger.recordWrite(savedURL, mtime: OwnWriteLedger.modificationDate(savedURL))
        let history = root.appendingPathComponent(".ecpad/history/abc")
        let echo = CloudLibraryDownloads.MetadataUpdate(
            changed: [savedURL, history.appendingPathComponent("index.json")],
            added: [history.appendingPathComponent("2026-11-14.md")],
            removed: [root.appendingPathComponent(".DS_Store")])

        let quiet = AppModel.tally(echo, explains: ledger.explains)
        XCTAssertEqual(quiet, .init(changed: 2, added: 1, removed: 1, ignored: 3, own: 1, others: 0))
        XCTAssertFalse(quiet.rescans, "an autosave's own upload must not rescan")

        // Another note, and a record another device wrote in `.ecpad/`, are not ours.
        let elsewhere = AppModel.tally(.init(changed: [otherURL], added: [root.appendingPathComponent(".ecpad/project-order.json")]),
                                       explains: ledger.explains)
        XCTAssertEqual(elsewhere.others, 2)
        XCTAssertTrue(elsewhere.rescans)

        // Another device edits the very note we saved: its date moved on, so it is not our echo.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: savedURL.path)
        let edited = AppModel.tally(.init(changed: [savedURL]), explains: ledger.explains)
        XCTAssertEqual(edited.own, 0)
        XCTAssertTrue(edited.rescans)

        // An update that lists nothing cannot be judged: it rescans, as before.
        XCTAssertTrue(AppModel.tally(.init(), explains: ledger.explains).rescans)
    }

    func testQueryReportsUpdatesButNotTheFirstGather() {
        let root = URL(fileURLWithPath: "/tmp/ec-metadata-query")
        var remote = 0
        var updates: [CloudLibraryDownloads.MetadataUpdate] = []
        let downloads = CloudLibraryDownloads(root: root, scan: { _ in [] }, request: { _ in },
                                              onRemoteChange: { remote += 1 }, onMetadataUpdate: { updates.append($0) })
        defer { downloads.stop() }
        let note = root.appendingPathComponent("note.md"), gone = root.appendingPathComponent("gone.md")

        downloads.queryDidChange(.NSMetadataQueryDidFinishGathering, userInfo: nil)
        XCTAssertEqual(updates, [])
        downloads.queryDidChange(.NSMetadataQueryDidUpdate, userInfo: [NSMetadataQueryUpdateChangedItemsKey: [note],
                                                                       NSMetadataQueryUpdateRemovedItemsKey: [gone]])
        XCTAssertEqual(updates, [.init(changed: [note], removed: [gone])])
        XCTAssertEqual(remote, 0, "updates are judged by the library, not passed on as a bare change")

        // The offer monitor (no update handler) still hears every notification.
        var offers = 0
        let monitor = CloudLibraryDownloads(root: root, scan: { _ in [] }, request: { _ in }, onRemoteChange: { offers += 1 })
        defer { monitor.stop() }
        monitor.queryDidChange(.NSMetadataQueryDidFinishGathering, userInfo: nil)
        monitor.queryDidChange(.NSMetadataQueryDidUpdate, userInfo: nil)
        XCTAssertEqual(offers, 2)
    }

    func testOwnSaveEchoDoesNotRescanButAnotherNoteDoes() async throws {
        let root = try temporaryLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("# One\n".utf8).write(to: root.appendingPathComponent("one.md"))
        try Data("# Two\n".utf8).write(to: root.appendingPathComponent("two.md"))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        await model.openLibrary(root, persist: false)
        let store = try XCTUnwrap(model.store)
        // Our own save, recorded as every app write is.
        _ = try store.writeSheet("one.md", content: "# One\n\nMore.")
        model.recordOwnWrite("one.md")
        var seen = -1
        for _ in 0..<10 where seen != model.scansStarted {
            seen = model.scansStarted
            try await Task.sleep(for: .seconds(1))
        }
        let scans = model.scansStarted

        let one = try XCTUnwrap(store.fileURL("one.md"))
        model.cloudMetadataDidUpdate(.init(changed: [one, root.appendingPathComponent(".ecpad/history/x/index.json")]))
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(model.metadataRescans, 0)
        XCTAssertEqual(model.scansStarted, scans, "the echo of our own save rescanned the library")

        model.cloudMetadataDidUpdate(.init(changed: [try XCTUnwrap(store.fileURL("two.md"))]))
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(model.metadataRescans, 1)
        XCTAssertGreaterThan(model.scansStarted, scans)
    }
}
