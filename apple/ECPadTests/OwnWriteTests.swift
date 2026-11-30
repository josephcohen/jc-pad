import XCTest

/// Autosave updates one sheet's metadata and the watcher's echo of that save
/// is recognized, so saving never rescans the whole library.
final class OwnWriteTests: XCTestCase {
    private func meta(_ path: String, _ t: TimeInterval, group: String = "") -> SheetMeta {
        SheetMeta(path: path, title: path, excerpt: "", mtime: Date(timeIntervalSince1970: t), group: group, content: "")
    }

    func testUpsertReplacesOneSheetAndKeepsNewestFirst() {
        var snap = LibrarySnapshot.empty
        snap.sheets = [meta("b.md", 30), meta("untitled.md", 20), meta("a.md", 10)]
        XCTAssertTrue(snap.upsert(meta("harbor.md", 40), replacing: "untitled.md"))
        XCTAssertEqual(snap.sheets.map(\.path), ["harbor.md", "b.md", "a.md"])
        // Unknown old path or a changed folder: caller must rescan.
        XCTAssertFalse(snap.upsert(meta("x.md", 50), replacing: "missing.md"))
        XCTAssertFalse(snap.upsert(meta("g/a.md", 50, group: "g"), replacing: "a.md"))
    }

    func testMetadataFromHeldContent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ur-own-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(root: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let path = try store.createSheet(in: "", content: "")
        let saved = try store.writeSheet(path, content: "# Harbor Notes\n\nFirst line.")
        let m = try XCTUnwrap(store.metadata(saved, content: "# Harbor Notes\n\nFirst line."))
        XCTAssertEqual(saved, "harbor-notes.md")
        XCTAssertEqual(m.title, "Harbor Notes")
        XCTAssertEqual(m.excerpt, "First line.")
        // Same answer a full scan gives.
        let scanned = try XCTUnwrap(try store.scan().sheets.first { $0.path == saved })
        XCTAssertEqual(scanned, m)
    }

    func testWatcherEchoOfOwnSaveIsExplainedButOutsideEditIsNot() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ur-watch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(root: root)
        let path = try store.createSheet(in: "", content: "# One\n")
        let other = try store.createSheet(in: "", content: "# Two\n")

        spin(1.0)  // let the creation events settle before watching

        let events = EventBox()
        let watcher = LibraryWatcher(url: root) { urls in events.append(urls) }
        watcher.start()
        defer { watcher.stop() }
        spin(0.8)
        events.reset()

        // Our own save, recorded the way AppModel.flushSave does.
        var ledger = OwnWriteLedger()
        let saved = try store.writeSheet(path, content: "# One\n\nmore")
        let url = try XCTUnwrap(store.fileURL(saved))
        ledger.recordWrite(url, mtime: OwnWriteLedger.modificationDate(url))
        spin(1.5)
        let echoes = events.drain()
        XCTAssertFalse(echoes.isEmpty, "the watcher should see our write")
        for e in echoes {
            let urls = try XCTUnwrap(e, "echo arrived as an unexplained 'something changed'")
            XCTAssertTrue(ledger.explains(urls), "unexplained echo: \(urls.map(\.lastPathComponent))")
        }

        // Someone else edits another sheet: not explained, so the app rescans.
        try Data("# Two\n\nexternal".utf8).write(to: try XCTUnwrap(store.fileURL(other)))
        spin(1.5)
        let outside = events.drain()
        XCTAssertFalse(outside.isEmpty)
        XCTAssertTrue(outside.contains { $0 == nil || !ledger.explains($0!) })

        // And an outside edit of the very sheet we saved is not mistaken for our echo.
        spin(1.1)
        try Data("# One\n\nchanged elsewhere".utf8).write(to: url)
        XCTAssertFalse(ledger.explains([url]))
    }

    func testWatcherIgnoresAttachmentsAndMetadataButNotNotesOrFolders() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-watch-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("Trip v1.2", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertTrue(LibraryWatcher.ignores(root.appendingPathComponent("Work/assets/video.mov")))
        XCTAssertTrue(LibraryWatcher.ignores(root.appendingPathComponent("Work/.DS_Store")))
        XCTAssertTrue(LibraryWatcher.ignores(root.appendingPathComponent("note.md.sb-12ab")))
        XCTAssertFalse(LibraryWatcher.ignores(root.appendingPathComponent("Work/note.md")))
        XCTAssertFalse(LibraryWatcher.ignores(root.appendingPathComponent("Work/.note.md.icloud")))
        XCTAssertFalse(LibraryWatcher.ignores(root.appendingPathComponent("Deleted Folder")))
        XCTAssertFalse(LibraryWatcher.ignores(folder), "a folder with a dot in its name")
    }

    /// Each autosave also writes the note's history under `.ecpad/history/`; those events named a
    /// folder and an `.md` file, so every pause in typing rescanned the whole library (2026-10-31).
    func testWatcherIgnoresTheAppsOwnNoteHistory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-watch-\(UUID().uuidString)")
        let entry = root.appendingPathComponent(".ecpad/history/e405750a-746e-4cdd-8e4f-042fe15c172d", isDirectory: true)
        try FileManager.default.createDirectory(at: entry, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertTrue(LibraryWatcher.ignores(entry), "a note's history folder")
        XCTAssertTrue(LibraryWatcher.ignores(entry.appendingPathComponent("2026-10-31T17-52-05.md")), "a history version")
        XCTAssertTrue(LibraryWatcher.ignores(root.appendingPathComponent(".ecpad/history", isDirectory: true)))
        XCTAssertFalse(LibraryWatcher.ignores(root.appendingPathComponent(".trash/old-note.md")), "the Trash still counts")
        XCTAssertFalse(LibraryWatcher.ignores(root.appendingPathComponent("history/note.md")), "a folder the writer named history")
    }

    private func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
}

private final class EventBox: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [[URL]?] = []
    func append(_ e: [URL]?) { lock.lock(); events.append(e); lock.unlock() }
    func reset() { _ = drain() }
    func drain() -> [[URL]?] { lock.lock(); defer { events = []; lock.unlock() }; return events }
}
