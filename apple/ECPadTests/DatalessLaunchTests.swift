import XCTest

@MainActor
final class DatalessLaunchTests: XCTestCase {
    private final class Availability: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: Set<String> = []
        func set(_ paths: Set<String>) { lock.withLock { self.paths = paths } }
        func isDataless(_ url: URL) -> Bool { lock.withLock { paths.contains(url.lastPathComponent) } }
    }

    func testLibraryReadFailsBeforeCoordinationForEvictedFileAndPlaceholder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: MaterializedFile.placeholderURL(for: root.appendingPathComponent("old.md")))
        let store = LibraryStore(root: root, isDataless: { $0.lastPathComponent == "evicted.md" }, requestDownload: { _ in })
        for path in ["evicted.md", "old.md"] {
            XCTAssertThrowsError(try store.read(path)) { error in
                guard case LibraryError.notDownloaded = error else { return XCTFail("Expected pending, got \(error)") }
            }
        }
    }

    func testOpenUnavailableSheetSelectsPendingWithoutReadingAndRetriesOnDownload() async throws {
        try await checkPendingOpen(evictedAfterScan: false)
    }

    func testOpenChecksEvictionAgainWhenSnapshotSaysAvailable() async throws {
        try await checkPendingOpen(evictedAfterScan: true)
    }

    private func checkPendingOpen(evictedAfterScan: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let content = "# Downloaded note\n\nSynthetic fixture."
        try Data(content.utf8).write(to: root.appendingPathComponent("note.md"))
        let availability = Availability()
        if !evictedAfterScan { availability.set(["note.md"]) }
        var reads = 0
        let support = root.appendingPathComponent(".test-state")
        let model = AppModel(lock: AppLock(enabled: false),
                             granola: GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("granola.json")),
                             connectionURL: { _ in support.appendingPathComponent("connections.json") },
                             pinsURL: { _ in support.appendingPathComponent("pins.json") },
                             journalURL: { _ in support.appendingPathComponent("journal.json") },
                             openLoopsURL: { _ in support.appendingPathComponent("loops.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") },
                             makeLibraryStore: { root, access in
                                 LibraryStore(root: root, accessRoot: access, isDataless: { availability.isDataless($0) }, requestDownload: { _ in })
                             },
                             readSheet: { store, path in reads += 1; return try store.read(path).content },
                             preferenceMirror: nil)
        await model.openLibrary(root, persist: false)
        await model.refresh()
        if evictedAfterScan {
            XCTAssertTrue(try XCTUnwrap(model.snapshot.sheets.first).contentAvailable)
            model.loadOffscreenPreviewSheet(path: "previous.md", text: "Synthetic previous note")
            availability.set(["note.md"])
        } else {
            XCTAssertFalse(try XCTUnwrap(model.snapshot.sheets.first).contentAvailable)
        }
        reads = 0
        model.selectedSheet = "note.md"
        XCTAssertEqual(model.selectedSheet, "note.md")
        XCTAssertEqual(model.openSheet?.path, "note.md")
        XCTAssertTrue(model.isOpenSheetDownloading)
        XCTAssertFalse(model.editor.isEditable)
        XCTAssertEqual(model.editor.text, "")
        XCTAssertEqual(reads, 0)
        XCTAssertNil(model.errorMessage)

        // Exercise the same callback as the real CloudLibraryDownloads monitor, with no timer.
        let monitor = CloudLibraryDownloads(root: root, scan: { _ in
            [.init(url: root.appendingPathComponent("note.md"),
                   isCurrent: !availability.isDataless(root.appendingPathComponent("note.md")), isDownloading: false)]
        }, request: { _ in }, onRemoteChange: { model.scheduleRefresh() })
        await monitor.refresh()
        availability.set([])
        await monitor.refresh()
        for _ in 0..<200 where model.isOpenSheetDownloading { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(model.isOpenSheetDownloading)
        XCTAssertEqual(model.editor.text, content)
        XCTAssertTrue(model.editor.isEditable)
        XCTAssertEqual(reads, 0, "The background scan already has the downloaded bytes")
        model.loadOffscreenPreviewSheet(path: "previous.md", text: "Synthetic previous note")
    }

    func testProjectDocumentsAreReadByScanAndSkipEvictedSynthesis() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try ProjectPageTests.writeProject(root, name: "Demo", entries: [("Projects/Demo/Claude Code/findings.md", .claudeCode)])
        let synthesis = "Projects/Demo/" + ProjectClaudeFile.synthesisFileName
        let note = "Projects/Demo/Claude Code/findings.md"
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Projects/Demo/Claude Code"), withIntermediateDirectories: true)
        try Data("# Synthesis".utf8).write(to: root.appendingPathComponent(synthesis))
        try Data("# Findings".utf8).write(to: root.appendingPathComponent(note))
        let store = LibraryStore(root: root, isDataless: { $0.lastPathComponent == ProjectClaudeFile.synthesisFileName }, requestDownload: { _ in })
        let pending = try store.scan()
        XCTAssertFalse(try XCTUnwrap(pending.projectDocuments[synthesis]).contentAvailable)
        XCTAssertEqual(pending.projectDocuments[note]?.content, "# Findings")
        let available = try LibraryStore(root: root).scan()
        XCTAssertEqual(available.projectDocuments[synthesis]?.content, "# Synthesis")
    }
}
