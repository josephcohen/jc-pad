import XCTest

/// A rescan reads only the notes whose files changed (`LibraryStore.scan(reusing:)`): the same
/// size, dates, inode and downloaded state reuse the last scan's metadata; anything else is read.
final class LibraryScanReuseTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-scan-reuse-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Folder"), withIntermediateDirectories: true)
        for i in 0..<4 { try Data("# Note \(i)\n\nText \(i).".utf8).write(to: root.appendingPathComponent("note-\(i).md")) }
        try Data("# Deep\n\nIn a folder.".utf8).write(to: root.appendingPathComponent("Folder/deep.md"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func url(_ path: String) -> URL { root.appendingPathComponent(path) }
    private func date(_ path: String) throws -> Date {
        try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: url(path).path)[.modificationDate] as? Date)
    }

    func testUnchangedNotesAreNotReadAgain() throws {
        let store = LibraryStore(root: root)
        let first = try store.scan(reusing: nil)
        XCTAssertEqual(first.notesRead, 5)
        let second = try store.scan(reusing: first)
        XCTAssertEqual(second.notesRead, 0, "an unchanged library was read again")
        XCTAssertEqual(second.snapshot.sheets, first.snapshot.sheets)
        XCTAssertEqual(second.snapshot.root, first.snapshot.root)
        // The same answer a scan with nothing to reuse gives.
        XCTAssertEqual(second.snapshot, try store.scan())
    }

    func testSameSizeEditWithANewDateIsRead() throws {
        let store = LibraryStore(root: root)
        let first = try store.scan(reusing: nil)
        // Rewritten in place (same inode, same size), a second later.
        let handle = try FileHandle(forWritingTo: url("note-1.md"))
        try handle.write(contentsOf: Data("# Note 9\n\nText 9.".utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: try date("note-1.md").addingTimeInterval(1)], ofItemAtPath: url("note-1.md").path)
        let second = try store.scan(reusing: first)
        XCTAssertEqual(second.notesRead, 1)
        XCTAssertEqual(second.snapshot.sheets.first { $0.path == "note-1.md" }?.title, "Note 9")
    }

    func testAtomicReplaceWithTheSameSizeAndDateIsRead() throws {
        let store = LibraryStore(root: root)
        let first = try store.scan(reusing: nil)
        let path = url("Folder/deep.md").path
        var before = stat()
        XCTAssertEqual(stat(path, &before), 0)
        // Another writer swaps a new file in (a new inode) and keeps the size and the exact date.
        try Data("# Peep\n\nIn a folder.".utf8).write(to: url("Folder/deep.md"), options: .atomic)
        var times = [before.st_atimespec, before.st_mtimespec]
        XCTAssertEqual(utimensat(AT_FDCWD, path, &times, 0), 0)
        var after = stat()
        XCTAssertEqual(stat(path, &after), 0)
        XCTAssertEqual(after.st_size, before.st_size)
        XCTAssertEqual(after.st_mtimespec.tv_sec, before.st_mtimespec.tv_sec)
        XCTAssertEqual(after.st_mtimespec.tv_nsec, before.st_mtimespec.tv_nsec)
        XCTAssertNotEqual(after.st_ino, before.st_ino)
        let second = try store.scan(reusing: first)
        XCTAssertEqual(second.notesRead, 1, "a replaced file was taken for the old one")
        XCTAssertEqual(second.snapshot.sheets.first { $0.path == "Folder/deep.md" }?.title, "Peep")
    }

    func testANoteThatWasNotDownloadedIsLookedAtAgain() throws {
        final class Flag: @unchecked Sendable {
            let lock = NSLock()
            var dataless = true
        }
        let flag = Flag()
        let downloads = LockedCount()
        let store = LibraryStore(root: root, isDataless: { url in url.lastPathComponent == "note-2.md" && flag.lock.withLock { flag.dataless } },
                                 requestDownload: { _ in downloads.add() })
        let first = try store.scan(reusing: nil)
        XCTAssertEqual(first.snapshot.sheets.first { $0.path == "note-2.md" }?.contentAvailable, false)
        // Still in iCloud: asked for again, never reused.
        let second = try store.scan(reusing: first)
        XCTAssertEqual(second.notesRead, 1)
        XCTAssertGreaterThanOrEqual(downloads.value, 2)
        // It arrives (the file's stat here does not change): it is read and shown.
        flag.lock.withLock { flag.dataless = false }
        let third = try store.scan(reusing: second)
        XCTAssertEqual(third.notesRead, 1)
        let arrived = try XCTUnwrap(third.snapshot.sheets.first { $0.path == "note-2.md" })
        XCTAssertTrue(arrived.contentAvailable)
        XCTAssertEqual(arrived.title, "Note 2")
        // And reused once it is here.
        XCTAssertEqual(try store.scan(reusing: third).notesRead, 0)
    }

    func testRemovedAndAddedNotesFollowTheDisk() throws {
        let store = LibraryStore(root: root)
        let first = try store.scan(reusing: nil)
        try FileManager.default.removeItem(at: url("note-0.md"))
        try Data("# New\n".utf8).write(to: url("new.md"))
        let second = try store.scan(reusing: first)
        XCTAssertEqual(second.notesRead, 1)
        XCTAssertEqual(Set(second.snapshot.sheets.map(\.path)), ["note-1.md", "note-2.md", "note-3.md", "Folder/deep.md", "new.md"])
    }

    func testAnUnreadableLibraryStillThrowsWhenReusing() throws {
        let store = LibraryStore(root: root)
        let first = try store.scan(reusing: nil)
        try FileManager.default.removeItem(at: root)
        XCTAssertThrowsError(try store.scan(reusing: first))
    }

    @MainActor
    func testRefreshReusesTheLastScan() async throws {
        let reads = LockedCount()
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        model.scanLibrary = { store, previous in
            let scan = try store.scan(reusing: previous)
            reads.add(scan.notesRead)
            return scan
        }
        await model.openLibrary(root, persist: false)
        XCTAssertEqual(model.snapshot.sheets.count, 5)
        XCTAssertEqual(reads.value, 5)
        await model.refresh()
        XCTAssertEqual(reads.value, 5, "an unchanged library was read again")
        try Data("# Changed\n".utf8).write(to: url("note-3.md"), options: .atomic)
        await model.refresh()
        XCTAssertEqual(reads.value, 6, "only the changed note is read")
        XCTAssertEqual(model.snapshot.sheets.first { $0.path == "note-3.md" }?.title, "Changed")
    }
}

/// A count shared with a scan's background thread.
final class LockedCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add(_ n: Int = 1) { lock.withLock { count += n } }
}
