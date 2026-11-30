import Foundation
import XCTest

final class MaterializedFileTests: XCTestCase {
    func testEvictedFileIsNotReadAndRequestsDownload() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        // A nonexistent path proves that the read is never attempted after the eviction check.
        var requested: [URL] = []
        let data = try MaterializedFile.readIfMaterialized(url, isDataless: { $0 == url },
                                                         requestDownload: { requested.append($0) })
        XCTAssertNil(data)
        XCTAssertEqual(requested, [url])
    }

    func testMaterializedFileReturnsItsBytesWithoutRequestingDownload() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let expected = Data("local bytes".utf8)
        try expected.write(to: url)
        var requested: [URL] = []
        XCTAssertEqual(try MaterializedFile.readIfMaterialized(url, isDataless: { _ in false },
                                                              requestDownload: { requested.append($0) }), expected)
        XCTAssertTrue(requested.isEmpty)
    }

    func testLegacyPlaceholderIsPendingAndMissingFileStillThrows() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let placeholder = MaterializedFile.placeholderURL(for: url)
        defer { try? FileManager.default.removeItem(at: placeholder) }
        XCTAssertThrowsError(try MaterializedFile.readIfMaterialized(url))
        try Data().write(to: placeholder)
        var requested: [URL] = []
        XCTAssertNil(try MaterializedFile.readIfMaterialized(url, requestDownload: { requested.append($0) }))
        XCTAssertEqual(requested, [url])
    }

    func testSharedSidecarReportsDatalessAsDownloading() {
        let url = URL(fileURLWithPath: "/unused-sidecar")
        var requested: [URL] = []
        let result = SharedLibraryFile.read(url, isDataless: { _ in true }, requestDownload: { requested.append($0) })
        guard case .downloading = result else { return XCTFail("Evicted settings must not look missing") }
        XCTAssertEqual(requested, [url])
    }

    @MainActor
    func testDownloadCompletionNotifiesWhenPendingCountStaysTheSame() async {
        final class Items: @unchecked Sendable {
            let lock = NSLock()
            var values: [CloudLibraryDownloads.Item] = []
            func set(_ values: [CloudLibraryDownloads.Item]) { lock.withLock { self.values = values } }
            func get() -> [CloudLibraryDownloads.Item] { lock.withLock { values } }
        }
        let root = URL(fileURLWithPath: "/unused-library")
        let a = root.appendingPathComponent(".ecpad/markup/a/markup.json")
        let b = root.appendingPathComponent(".ecpad/markup/b/markup.json")
        let items = Items()
        var changes = 0
        let monitor = CloudLibraryDownloads(root: root, scan: { _ in items.get() }, request: { _ in },
                                            onRemoteChange: { changes += 1 })
        items.set([.init(url: a, isCurrent: false, isDownloading: true)])
        await monitor.refresh()
        XCTAssertEqual(changes, 0)
        items.set([.init(url: a, isCurrent: true, isDownloading: false),
                   .init(url: b, isCurrent: false, isDownloading: true)])
        await monitor.refresh()
        XCTAssertEqual(monitor.pending, 1)
        XCTAssertEqual(changes, 1)
        await monitor.refresh()
        XCTAssertEqual(changes, 1)
    }
}
