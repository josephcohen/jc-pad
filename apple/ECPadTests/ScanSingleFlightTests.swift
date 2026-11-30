import XCTest

/// Library scans run one at a time (`AppModel.refresh`): a burst of requests while one scan runs
/// costs exactly one more scan, and an awaited refresh still lists the caller's own write.
@MainActor
final class ScanSingleFlightTests: XCTestCase {
    /// Holds every scan until released, and counts them.
    final class ScanGate: @unchecked Sendable {
        private let lock = NSLock()
        private let release = DispatchSemaphore(value: 0)
        private var held = true
        private var _count = 0
        var count: Int { lock.withLock { _count } }

        /// The scan reads the disk first, then waits: its result is from before the release.
        func scan(_ store: LibraryStore, _ previous: LibraryScan?) throws -> LibraryScan {
            lock.withLock { _count += 1 }
            let scan = try store.scan(reusing: previous)
            if lock.withLock({ held }) { release.wait(); release.signal() }
            return scan
        }

        func open() {
            lock.withLock { held = false }
            release.signal()
        }
    }

    private func library() async throws -> (URL, AppModel) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-scan-flight-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for i in 0..<5 { try Data("# Note \(i)\n\nText.".utf8).write(to: root.appendingPathComponent("note-\(i).md")) }
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        await model.openLibrary(root, persist: false)
        // Let the watcher's events from creating the files (and their scans) settle.
        var seen = -1
        for _ in 0..<10 where seen != model.scansStarted {
            seen = model.scansStarted
            try await Task.sleep(for: .seconds(1))
        }
        return (root, model)
    }

    private func waitUntil(_ condition: () -> Bool, timeout: Duration = .seconds(10)) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else { return XCTFail("timed out") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testBurstDuringOneScanRunsExactlyOneMore() async throws {
        let (root, model) = try await library()
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = ScanGate()
        model.scanLibrary = { try gate.scan($0, $1) }
        let before = model.scansStarted

        let first = Task { await model.refresh() }
        try await waitUntil { gate.count == 1 }
        // Ten requests while that scan is held: five file-event style, five awaited.
        for _ in 0..<5 { model.scheduleRefresh() }
        let waiting = (0..<5).map { _ in Task { await model.refresh() } }
        try await Task.sleep(for: .milliseconds(400))  // past scheduleRefresh's 250 ms coalescing
        XCTAssertEqual(gate.count, 1, "no second scan may start while one runs")
        gate.open()
        await first.value
        for task in waiting { await task.value }
        try await Task.sleep(for: .milliseconds(400))

        XCTAssertEqual(gate.count, 2, "the burst costs one more scan, not ten")
        XCTAssertEqual(model.scansStarted - before, 2)
    }

    func testAwaitedRefreshListsAWriteMadeWhileAnOlderScanRuns() async throws {
        let (root, model) = try await library()
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = ScanGate()
        model.scanLibrary = { try gate.scan($0, $1) }

        // A scan that read the disk before the write is still running.
        let older = Task { await model.refresh() }
        try await waitUntil { gate.count == 1 }
        try Data("# Fresh\n\nWritten now.".utf8).write(to: root.appendingPathComponent("fresh.md"))
        let mine = Task { await model.refresh() }
        try await Task.sleep(for: .milliseconds(100))
        gate.open()
        await mine.value
        XCTAssertTrue(model.snapshot.sheets.contains { $0.path == "fresh.md" },
                      "the awaited refresh returned before a scan that began after the write")
        await older.value
    }

    func testRefreshesOneAfterAnotherEachScan() async throws {
        let (root, model) = try await library()
        defer { try? FileManager.default.removeItem(at: root) }
        let before = model.scansStarted
        await model.refresh()
        try Data("# Later\n".utf8).write(to: root.appendingPathComponent("later.md"))
        await model.refresh()
        XCTAssertGreaterThanOrEqual(model.scansStarted - before, 2)
        XCTAssertTrue(model.snapshot.sheets.contains { $0.path == "later.md" })
    }

    /// A scan nobody asked for (file events, iCloud updates) runs at `.utility`; one the person
    /// waits on stays `.userInitiated`.
    func testBackgroundScansRunAtUtilityAndAskedForOnesDoNot() async throws {
        let (root, model) = try await library()
        defer { try? FileManager.default.removeItem(at: root) }
        final class Log: @unchecked Sendable {
            let lock = NSLock()
            var priorities: [TaskPriority] = []
        }
        let log = Log()
        model.scanLibrary = { store, previous in
            log.lock.withLock { log.priorities.append(Task.currentPriority) }
            return try store.scan(reusing: previous)
        }
        model.cloudMetadataDidUpdate(.init(changed: [root.appendingPathComponent("from-another-device.md")]))
        try await waitUntil { log.lock.withLock { !log.priorities.isEmpty } }
        XCTAssertEqual(log.lock.withLock { log.priorities }, [.utility])
        try await waitUntil { model.scansStarted > 0 && log.lock.withLock { log.priorities.count } == 1 }
        await model.refresh()
        XCTAssertEqual(log.lock.withLock { log.priorities.last }, .userInitiated)
    }
}
