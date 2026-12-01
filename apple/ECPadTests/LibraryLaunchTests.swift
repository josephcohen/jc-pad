import AppKit
import OSLog
import XCTest

/// Launch path end to end: saved bookmark -> bootstrap -> (lock) -> scan -> drawer.
/// Regression for "library opens but the drawer says No notes yet".
@MainActor
final class LibraryLaunchTests: XCTestCase {
    private let bookmarkKey = "ecpad.libraryBookmark"
    private var savedBookmark: Data?

    override func setUp() {
        savedBookmark = UserDefaults.standard.data(forKey: bookmarkKey)
    }

    override func tearDown() {
        if let savedBookmark { UserDefaults.standard.set(savedBookmark, forKey: bookmarkKey) }
        else { UserDefaults.standard.removeObject(forKey: bookmarkKey) }
    }

    /// Real shape: root folders with nested notes, assets/ with binaries, a few root notes, one big note.
    static func makeLibrary() throws -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ec-launch-\(UUID().uuidString)/Imported", isDirectory: true)
        let notes = ["Archive/2019/old.md", "Archive/2020/Deep/older.md", "Inbox/2026-journal.md", "Inbox/todo.md",
                     "Personal/Health/notes.md", "Work/Clients/Acme/meeting.md", "Work/plan.md", "untitled.md", "untitled-2.md"]
        for (i, n) in notes.enumerated() {
            let url = root.appendingPathComponent(n)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((n.hasPrefix("untitled") ? "" : "# Note \(i)\n\nText.\n").utf8).write(to: url)
        }
        try Data(String(repeating: "Line of the long journal with **bold** words.\n\n", count: 13_500).utf8)
            .write(to: root.appendingPathComponent("Inbox/big.md"))
        for dir in ["Inbox/assets", "Personal/Health/assets"] {
            try fm.createDirectory(at: root.appendingPathComponent(dir), withIntermediateDirectories: true)
            try Data(count: 200_000).write(to: root.appendingPathComponent("\(dir)/video.mov"))
        }
        return root
    }

    private func spin(until done: () -> Bool, timeout: TimeInterval = 5) {
        let end = Date().addingTimeInterval(timeout)
        while !done() && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    }

    private func launch(lockEnabled: Bool) throws -> (AppModel, URL) {
        let root = try Self.makeLibrary()
        try LibraryLocation.save(root)
        let model = AppModel(lock: AppLock(enabled: lockEnabled))
        model.bootstrap()
        spin { model.snapshot.sheets.count >= 10 }
        return (model, root)
    }

    func testLaunchFillsSnapshotAndDrawer() throws {
        let (model, root) = try launch(lockEnabled: false)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        XCTAssertEqual(model.snapshot.sheets.count, 10)
        XCTAssertEqual(Set(model.snapshot.root.groups.map(\.name)), ["Archive", "Inbox", "Personal", "Work"])
        XCTAssertFalse(model.recentSections().isEmpty)
    }

    /// The library's visible files, relative to `root`.
    private static func files(_ root: URL) -> Set<String> {
        let paths = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])?
            .compactMap { ($0 as? URL)?.path.replacingOccurrences(of: root.path + "/", with: "") } ?? []
        return Set(paths)
    }

    /// 2026-11-19 (Eddie: “the main screen upon opening should be the home screen”): a cold
    /// launch shows Home and creates nothing in the library (build 170 made a new note at every
    /// launch); on the iPhone nothing is pushed over Home, the last note only loaded behind it.
    func testAColdLaunchShowsHomeAndCreatesNoFile() throws {
        let root = try Self.makeLibrary()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let before = Self.files(root)
        try LibraryLocation.save(root)
        let model = AppModel(lock: AppLock(enabled: false))
        model.usesPhoneStack = true   // as the iPhone's shell
        model.bootstrap()
        spin { model.snapshot.sheets.count >= 10 && model.openSheet != nil }
        spin(until: { false }, timeout: 0.5)
        XCTAssertEqual(model.snapshot.sheets.count, 10, "no note made")
        XCTAssertEqual(Self.files(root), before, "no file made")
        XCTAssertTrue(model.showsHome)
        XCTAssertEqual(model.sidebarSelection, .home)
        XCTAssertEqual(model.phonePath, [], "Home, nothing pushed")
        XCTAssertNotNil(model.openSheet, "the last note (else the newest) loaded behind Home")
    }

    func testLaunchWithLockFillsSnapshot() throws {
        let (model, root) = try launch(lockEnabled: true)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        XCTAssertTrue(model.lock.isLocked)
        XCTAssertEqual(model.snapshot.sheets.count, 10)
        // Activation after the unlock prompt (the system dialog takes and returns focus).
        model.appWentAway()
        model.appCameBack()
        spin(until: { false }, timeout: 0.6)
        XCTAssertEqual(model.snapshot.sheets.count, 10)
    }

    func testUnreadableLibraryKeepsLastSnapshotAndSaysSo() throws {
        let (model, root) = try launch(lockEnabled: false)
        let fm = FileManager.default
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
            try? fm.removeItem(at: root.deletingLastPathComponent())
        }
        XCTAssertEqual(model.snapshot.sheets.count, 10)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: root.path)
        XCTAssertThrowsError(try LibraryStore(root: root).scan())
        var done = false
        Task { await model.refresh(); done = true }
        spin { done }
        XCTAssertEqual(model.snapshot.sheets.count, 10, "an unreadable library must not look empty")
        XCTAssertNotNil(model.errorMessage)
    }

    /// Holds the first scan until opened (the launch's slow iCloud scan).
    private final class ScanGate: @unchecked Sendable {
        private let lock = NSLock()
        private var open = false
        func release() { lock.withLock { open = true } }
        func wait() { while !lock.withLock({ open }) { usleep(2_000) } }
    }

    /// A model over `root` whose scans wait on `gate`, with a hosted editor, `last` as the last note.
    private func slowScanModel(_ root: URL, last: String?, gate: ScanGate,
                               isDataless: @escaping @Sendable (URL) -> Bool = { _ in false }) -> (AppModel, NSWindow) {
        if let last { UserDefaults.standard.set(last, forKey: "ecpad.lastSheet") } else { UserDefaults.standard.removeObject(forKey: "ecpad.lastSheet") }
        let support = root.deletingLastPathComponent().appendingPathComponent("support")
        let model = AppModel(lock: AppLock(enabled: false),
                             granola: GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("granola.json")),
                             connectionURL: { _ in support.appendingPathComponent("connections.json") },
                             pinsURL: { _ in support.appendingPathComponent("pins.json") },
                             journalURL: { _ in support.appendingPathComponent("journal.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") },
                             makeLibraryStore: { root, access in
                                 LibraryStore(root: root, accessRoot: access, isDataless: isDataless, requestDownload: { _ in })
                             },
                             preferenceMirror: nil)
        model.scanLibrary = { store, previous in gate.wait(); return try store.scan(reusing: previous) }
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        return (model, window)
    }

    /// The last note opens before the first scan publishes (2026-11-14: "No note open" for the
    /// whole scan, 1–5 s on the iCloud library), and the scan neither reloads nor moves it.
    func testTheLastNoteOpensBeforeTheFirstScanPublishes() async throws {
        let saved = UserDefaults.standard.string(forKey: "ecpad.lastSheet")
        defer { UserDefaults.standard.set(saved, forKey: "ecpad.lastSheet") }
        let root = try Self.makeLibrary()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let gate = ScanGate()
        let (model, window) = slowScanModel(root, last: "Work/plan.md", gate: gate)
        defer { window.close(); gate.release() }
        let opening = Task { await model.openLibrary(root, persist: false) }
        for _ in 0..<500 where model.openSheet?.path != "Work/plan.md" { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.openSheet?.path, "Work/plan.md", "open before the scan")
        XCTAssertTrue(model.snapshot.sheets.isEmpty, "the scan has not published")
        XCTAssertEqual(model.editor.text, "# Note 6\n\nText.\n")
        XCTAssertTrue(model.editor.isEditable)
        model.editor.selection = NSRange(location: 4, length: 0)

        gate.release()
        await opening.value
        XCTAssertEqual(model.snapshot.sheets.count, 10)
        XCTAssertEqual(model.openSheet?.path, "Work/plan.md", "the scan keeps it")
        XCTAssertEqual(model.editor.selection, NSRange(location: 4, length: 0), "not reloaded: the caret stays")
        XCTAssertEqual(model.editor.text, "# Note 6\n\nText.\n")
    }

    /// A last note that is gone leaves the editor empty until the scan opens the newest note; one
    /// iCloud has not downloaded shows the "In iCloud" placeholder at once.
    func testAGoneLastNoteWaitsForTheScanAndADatalessOneShowsInICloud() async throws {
        let saved = UserDefaults.standard.string(forKey: "ecpad.lastSheet")
        defer { UserDefaults.standard.set(saved, forKey: "ecpad.lastSheet") }
        let root = try Self.makeLibrary()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        do {
            let gate = ScanGate()
            let (model, window) = slowScanModel(root, last: "Work/gone.md", gate: gate)
            defer { window.close(); gate.release() }
            let opening = Task { await model.openLibrary(root, persist: false) }
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertNil(model.openSheet, "nothing to open before the scan")
            gate.release()
            await opening.value
            XCTAssertEqual(model.openSheet?.path, model.snapshot.sheets.first?.path, "the scan's fallback: the newest note")
        }
        do {
            let gate = ScanGate()
            let (model, window) = slowScanModel(root, last: "Work/plan.md", gate: gate, isDataless: { $0.lastPathComponent == "plan.md" })
            defer { window.close(); gate.release() }
            let opening = Task { await model.openLibrary(root, persist: false) }
            for _ in 0..<500 where model.openSheet == nil { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(model.openSheet?.path, "Work/plan.md")
            XCTAssertTrue(model.isOpenSheetDownloading, "the In iCloud placeholder")
            XCTAssertFalse(model.editor.isEditable)
            XCTAssertTrue(model.snapshot.sheets.isEmpty)
            gate.release()
            await opening.value
            XCTAssertEqual(model.openSheet?.path, "Work/plan.md")
        }
    }

    /// Launch timing reaches the log (category `library`, notice level, numbers only), each
    /// milestone once per process: how long iCloud took to resolve, the synchronous part of
    /// opening, and the first note shown and first scan published after the process started.
    func testLaunchTimingIsLoggedOnceWithNumbersOnly() async throws {
        XCTAssertLessThan(LaunchClock.processStart, Date())
        XCTAssertGreaterThan(LaunchClock.sinceStart(), 0)
        XCTAssertLessThan(LaunchClock.sinceStart(), 24 * 3_600_000, "the kernel's start of this process")
        let saved = UserDefaults.standard.string(forKey: "ecpad.lastSheet")
        defer { UserDefaults.standard.set(saved, forKey: "ecpad.lastSheet") }
        let root = try Self.makeLibrary()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let gate = ScanGate()
        gate.release()
        let (model, window) = slowScanModel(root, last: "Work/plan.md", gate: gate)
        defer { window.close() }
        await model.openLibrary(root, persist: false)
        LaunchClock.reached(.firstNoteShown)
        LaunchClock.reached(.firstScanPublished)
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let lines = try store.getEntries(at: store.position(date: LaunchClock.processStart))
            .compactMap { $0 as? OSLogEntryLog }
            .filter { $0.subsystem == "com.jmc.jcpad" && $0.category == "library" && $0.composedMessage.hasPrefix("launch: ") }
            .map(\.composedMessage)
        for milestone in LaunchClock.Milestone.allCases {
            XCTAssertEqual(lines.filter { $0.hasPrefix("launch: " + milestone.rawValue) }.count, 1, milestone.rawValue)
        }
        XCTAssertTrue(lines.contains { $0.hasPrefix("launch: open library synchronous part ") && $0.hasSuffix(" ms") })
        XCTAssertFalse(lines.contains { $0.contains("/") || $0.contains("plan") }, "no paths or names")
    }

    /// ⌘N must not wait on a library rescan (which can be slow in iCloud Drive).
    func testNewNoteOpensWithoutWaitingForRescan() throws {
        let root = try Self.makeLibrary()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        try LibraryLocation.save(root)
        let model = AppModel(lock: AppLock(enabled: false))
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        defer { window.close() }
        model.bootstrap()
        spin { model.snapshot.sheets.count >= 10 }
        model.newSheet()
        let opened = try XCTUnwrap(model.openSheet?.path)
        XCTAssertTrue(opened.hasPrefix("untitled"))
        XCTAssertEqual(model.editor.text, "# ", "a new note starts as a title heading")
        XCTAssertEqual(model.editor.selection, NSRange(location: 2, length: 0), "the caret waits after the hidden `# `")
        XCTAssertFalse(model.snapshot.contains(opened), "opened before any rescan")
        // A rescan that lands later keeps it open (and lists it).
        spin { model.snapshot.contains(opened) }
        XCTAssertEqual(model.openSheet?.path, opened)
    }

    /// A long note loaded before its view exists (restored behind the lock screen)
    /// must not be laid out at zero width when the view appears.
    func testEditorViewForAlreadyLoadedLongNoteIsQuick() {
        let controller = EditorController()
        controller.load(String(repeating: "A line of a long journal with **bold** words in it.\n\n", count: 12_000), editable: true)
        let start = Date()
        let scroll = controller.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        scroll.layoutSubtreeIfNeeded()
        window.close()
        XCTAssertLessThan(Date().timeIntervalSince(start), 2 * testMachineScale)
    }
}
