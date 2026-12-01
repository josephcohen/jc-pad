import AppKit
import SwiftUI
import XCTest

/// Performance on a synthetic library shaped like the real one (`BenchmarkLibrary`).
/// Each test prints `PERF <name> <ms>` lines (collected into tasks/todo.md) and
/// asserts a generous ceiling, well above the target, so regressions show without
/// flaking. `measure` blocks keep Xcode's per-run numbers too.
/// Timing ceilings are for a Mac on a desk. CI's shared, virtualized Mac is slower and noisier, so
/// the Ship workflow sets JCPAD_PERF_SCALE (.github/workflows/ship.yml); 1 everywhere else. Every
/// absolute timing assertion in these tests is multiplied by it.
let testMachineScale = Double(ProcessInfo.processInfo.environment["JCPAD_PERF_SCALE"] ?? "") ?? 1

@MainActor
final class PerformanceTests: XCTestCase {
    // Targets (ms) and the ceilings asserted here (targets × ~3 for a loaded CI machine).
    static let machineScale = testMachineScale
    static let typingBigCeiling = 24.0 * machineScale      // target 8
    static let typingSmallCeiling = 6.0 * machineScale     // target 2
    static let openBigCeiling = 450.0 * machineScale       // target 150
    static let scanCeiling = 900.0 * machineScale          // target 300
    static let warmScanCeiling = 150.0 * machineScale      // target 50: a rescan with nothing changed reads no note

    private func ms(_ body: () -> Void) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        body()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    private func report(_ name: String, _ value: Double) {
        print(String(format: "PERF %@ %.2f", name, value))
    }

    private func spin(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private var root: URL { BenchmarkLibrary.root }

    // MARK: (a) cold scan + snapshot

    func testColdScan() throws {
        let store = LibraryStore(root: root)
        let snap = try store.scan()
        XCTAssertEqual(snap.sheets.count, BenchmarkLibrary.noteCount)
        let runs = (0..<5).map { _ in ms { _ = try? store.scan() } }
        let best = runs.min()!
        report("scan", best)
        XCTAssertLessThan(best, Self.scanCeiling)
        measure(metrics: [XCTClockMetric()]) { _ = try? store.scan() }
    }

    /// A rescan with nothing changed (`scan(reusing:)`): every note is stat'ed, none is read.
    func testWarmRescan() throws {
        let store = LibraryStore(root: root)
        let cold = try store.scan(reusing: nil)
        XCTAssertEqual(cold.snapshot.sheets.count, BenchmarkLibrary.noteCount)
        var warm = cold
        let runs = (0..<5).map { _ in ms { warm = (try? store.scan(reusing: cold)) ?? warm } }
        XCTAssertEqual(warm.notesRead, 0)
        XCTAssertEqual(warm.snapshot, cold.snapshot)
        let colds = (0..<5).map { _ in ms { _ = try? store.scan(reusing: nil) } }
        report("scan-cold", colds.min()!)
        report("scan-warm", runs.min()!)
        XCTAssertLessThan(runs.min()!, Self.warmScanCeiling)
        XCTAssertLessThan(runs.min()!, colds.min()! / 2, "a warm rescan should cost well under a cold scan")
        measure(metrics: [XCTClockMetric()]) { _ = try? store.scan(reusing: cold) }
    }

    // MARK: (b) drawer grouping

    func testDrawerGrouping() throws {
        let snap = try LibraryStore(root: root).scan()
        let runs = (0..<10).map { _ in ms { _ = Recents.sections(Recents.sheets(in: snap, folder: GroupID.all)) } }
        report("drawer-grouping", runs.min()!)
        measure(metrics: [XCTClockMetric()]) { _ = Recents.sections(Recents.sheets(in: snap, folder: GroupID.all)) }
    }

    // MARK: Editor harness

    @MainActor private struct Editor {
        let model: AppModel
        let window: NSWindow
        var tv: NSTextView { model.editor.textView! }
    }

    /// The real model with its editor view in an offscreen window, the library open.
    private func openModel() async -> Editor {
        let model = AppModel(lock: AppLock(enabled: false))
        let scroll = model.editor.makeScrollView()
        let size = NSSize(width: 1000, height: 800)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = NSRect(origin: .zero, size: size)
        window.contentView = scroll
        await model.openLibrary(root, persist: false)
        for _ in 0..<100 where model.snapshot.sheets.count < BenchmarkLibrary.noteCount { spin(0.05) }
        XCTAssertEqual(model.snapshot.sheets.count, BenchmarkLibrary.noteCount)
        return Editor(model: model, window: window)
    }

    /// Open cost: read + load + full highlight + first layout of the visible part + one draw.
    private func openCost(_ e: Editor, _ path: String) -> Double {
        // Park on another note first: re-selecting the open note doesn't reopen it.
        e.model.selectedSheet = path == BenchmarkLibrary.smallNote ? BenchmarkLibrary.bigNote : BenchmarkLibrary.smallNote
        let scroll = e.tv.enclosingScrollView!
        return ms {
            e.model.selectedSheet = path
            let lm = e.tv.layoutManager!
            lm.ensureLayout(forBoundingRect: e.tv.visibleRect, in: e.tv.textContainer!)
            scroll.layoutSubtreeIfNeeded()
            if let rep = scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds) { scroll.cacheDisplay(in: scroll.bounds, to: rep) }
        }
    }

    // MARK: (c) open the 650 KB note

    func testOpenBigNote() async {
        let e = await openModel()
        defer { e.window.close() }
        _ = openCost(e, BenchmarkLibrary.smallNote)  // warm fonts and caches
        let runs = (0..<3).map { _ in openCost(e, BenchmarkLibrary.bigNote) }
        report("open-650k", runs.min()!)
        XCTAssertEqual(e.model.openSheet?.path, BenchmarkLibrary.bigNote)
        XCTAssertLessThan(runs.min()!, Self.openBigCeiling)
    }

    // MARK: (c2) a new note, and switching between small notes

    /// ⌘N: create, open, first layout and draw; then switching between two small notes.
    func testNewNoteAndSwitching() async {
        let e = await openModel()
        defer { e.window.close() }
        _ = openCost(e, BenchmarkLibrary.smallNote)
        let scroll = e.tv.enclosingScrollView!
        let runs = (0..<3).map { _ in
            ms {
                e.model.newSheet()
                let lm = e.tv.layoutManager!
                lm.ensureLayout(forBoundingRect: e.tv.visibleRect, in: e.tv.textContainer!)
                scroll.layoutSubtreeIfNeeded()
                if let rep = scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds) { scroll.cacheDisplay(in: scroll.bounds, to: rep) }
            }
        }
        report("new-note", runs.min()!)
        XCTAssertEqual(e.model.editor.text, AppModel.newNoteContent)
        spin(0.5)   // the rescans the new notes asked for
        let switching = (0..<3).map { _ in openCost(e, BenchmarkLibrary.smallNote) }
        report("open-5k", switching.min()!)
        XCTAssertLessThan(runs.min()!, 60 * testMachineScale)
        XCTAssertLessThan(switching.min()!, 30 * testMachineScale)
        // From disk, not the snapshot: a rescan slower than the spin above must not leave the
        // new notes in the shared benchmark library for the next tests' note counts.
        for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] where name.hasPrefix("untitled") {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(name))
        }
    }

    // MARK: (d) typing

    /// Mean cost of one keystroke over 200 `insertText` calls mid-paragraph, with the
    /// visible text laid out after each (what the screen needs before the next frame); with
    /// `draw`, the caret's paragraph is also drawn offscreen after each key (the layout
    /// manager's background and glyph passes, which the layout-only number never reaches).
    private func typingCost(_ path: String, draw: Bool = false) async -> Double {
        let e = await openModel()
        defer { e.window.close() }
        e.model.selectedSheet = path
        let tv = e.tv
        let lm = tv.layoutManager!
        let tc = tv.textContainer!
        let ns = e.model.editor.storage.nsString
        let mid = ns.range(of: ". ", range: NSRange(location: ns.length / 2, length: ns.length / 2)).location + 2
        e.model.editor.selection = NSRange(location: mid, length: 0)
        lm.ensureLayout(forBoundingRect: tv.visibleRect, in: tc)
        spin(0.05)
        let keys = Array("the quick brown fox jumps over a lazy dog ")
        let total = ms {
            for i in 0..<200 {
                tv.insertText(String(keys[i % keys.count]), replacementRange: tv.selectedRange())
                lm.ensureLayout(forBoundingRect: tv.visibleRect, in: tc)
                if draw { tv.drawCaretParagraph() }
            }
        }
        XCTAssertEqual(tv.selectedRange().location, mid + 200, "caret must follow the typing")
        return total / 200
    }

    func testTypingBigNote() async {
        let cost = await typingCost(BenchmarkLibrary.bigNote)
        report("typing-650k", cost)
        XCTAssertLessThan(cost, Self.typingBigCeiling)
    }

    func testTypingBigNoteDrawn() async {
        let cost = await typingCost(BenchmarkLibrary.bigNote, draw: true)
        report("typing-drawn-650k", cost)
        XCTAssertLessThan(cost, 2 * Self.typingBigCeiling)
    }

    func testTypingSmallNote() async {
        let cost = await typingCost(BenchmarkLibrary.smallNote)
        report("typing-5k", cost)
        XCTAssertLessThan(cost, Self.typingSmallCeiling)
    }

    /// The parts of a keystroke, on the 650 KB text, for the table.
    func testKeystrokeParts() throws {
        let text = try String(contentsOf: root.appendingPathComponent(BenchmarkLibrary.bigNote), encoding: .utf8)
        report("stats-650k", (0..<5).map { _ in ms { _ = MarkdownText.stats(text) } }.min()!)
        let storage = MarkdownTextStorage()
        storage.load(text)
        let mid = (text as NSString).length / 2
        report("processEditing-650k", ms { for _ in 0..<200 { storage.replaceCharacters(in: NSRange(location: mid, length: 0), with: "a") } } / 200)
    }

    // MARK: (d2) a text preference change (Settings › Writing › Text, ⌘+)

    /// Restyle the whole note with new fonts and spacing, keeping the first visible character
    /// in place, mid-note on the 650 KB note and on the 5 KB one.
    func testTextPreferenceChange() async {
        let e = await openModel()
        defer { e.window.close() }
        for (path, name, ceiling) in [(BenchmarkLibrary.smallNote, "typography-5k", 60.0), (BenchmarkLibrary.bigNote, "typography-650k", 1500.0)] {
            e.model.selectedSheet = path
            e.model.editor.storage.finishHighlighting()
            let clip = e.tv.enclosingScrollView!.contentView
            clip.scroll(to: NSPoint(x: 0, y: 2000))
            var bigger = TypographyPreferences()
            bigger.size = 18
            let cost = ms {
                e.model.editor.setTypography(bigger)
                e.tv.layoutManager!.ensureLayout(forBoundingRect: e.tv.visibleRect, in: e.tv.textContainer!)
            }
            e.model.editor.setTypography(.default)
            report(name, cost)
            XCTAssertLessThan(cost, ceiling * testMachineScale, name)
        }
    }

    // MARK: (e) autosave

    func testAutosave() async throws {
        let copyRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ec-bench-save-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: root, to: copyRoot)
        defer { try? FileManager.default.removeItem(at: copyRoot) }
        let model = AppModel(lock: AppLock(enabled: false))
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 800), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { window.close() }
        await model.openLibrary(copyRoot, persist: false)
        for _ in 0..<100 where model.snapshot.sheets.count < BenchmarkLibrary.noteCount { spin(0.05) }
        for (name, path) in [("save-650k", BenchmarkLibrary.bigNote), ("save-5k", BenchmarkLibrary.smallNote)] {
            model.selectedSheet = path
            let tv = try XCTUnwrap(model.editor.textView)
            let runs: [Double] = (0..<5).map { _ in
                tv.insertText("x", replacementRange: NSRange(location: 3, length: 0))
                return ms { model.flushSave() }
            }
            XCTAssertEqual(model.saveState, .saved)
            report(name, runs.min()!)
        }
    }

    // MARK: (f) SwiftUI invalidation while typing

    #if DEBUG
    func testTypingDoesNotReevaluateDrawer() async throws {
        let model = AppModel(lock: AppLock(enabled: false))
        await model.openLibrary(root, persist: false)
        for _ in 0..<100 where model.snapshot.sheets.count < BenchmarkLibrary.noteCount { spin(0.05) }
        model.drawerOpen = true
        model.isFocus = false
        let host = NSHostingController(rootView: ContentView().environment(model).environment(\.theme, .standard).environment(\.solidGlass, true)
            .environment(\.lockAutoPrompt, false))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = host
        defer { window.close() }
        model.selectedSheet = BenchmarkLibrary.smallNote
        spin(0.5)
        let tv = try XCTUnwrap(model.editor.textView)
        let drawerBefore = RenderCounter.drawer
        let statusBefore = RenderCounter.statusBar
        for i in 0..<20 {
            tv.insertText("w", replacementRange: NSRange(location: 20 + i, length: 0))
            spin(0.02)
        }
        report("drawer-bodies-per-20-keys", Double(RenderCounter.drawer - drawerBefore))
        report("statusbar-bodies-per-20-keys", Double(RenderCounter.statusBar - statusBefore))
        XCTAssertEqual(RenderCounter.drawer, drawerBefore, "typing re-evaluated the drawer")
        XCTAssertGreaterThan(RenderCounter.statusBar, statusBefore, "the word count must follow typing")
    }

    /// The typing test above spins 0.4 s, under the 600 ms autosave, so it never sees a save. This
    /// one types past it (in a copy with nine projects, `BenchmarkProjectLibrary`, with the
    /// Projects sidebar and the All list showing) and reports what each autosave re-evaluates:
    /// the list column's bodies, its card lists, the card catalog, project item builds and the
    /// sidebar's note rows.
    func testAutosaveReevaluations() async throws {
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("ec-bench-autosave-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: copy) }
        let model = try await AutosaveCascadeTests.makeModel(copy)
        model.drawerOpen = true
        model.isFocus = false
        model.selectScope(.all)
        let host = NSHostingController(rootView: ContentView().environment(model).environment(\.theme, .standard).environment(\.solidGlass, true)
            .environment(\.lockAutoPrompt, false))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = host
        defer { window.close() }
        for (name, path) in [("project-note", BenchmarkProjectLibrary.notePath(4, 7)), ("loose-note", BenchmarkLibrary.smallNote)] {
            model.selectedSheet = path
            try await Task.sleep(for: .milliseconds(800))
            let tv = try XCTUnwrap(model.editor.textView)
            let drawer = RenderCounter.drawer, lists = model.noteCardListBuilds, catalog = model.noteCardMetadataBuilds
            let items = model.projectItemsBuilds, sidebar = model.sidebarNotesBuilds, patches = model.noteCardMetadataPatches
            let saves = 3
            for i in 0..<saves {
                for k in 0..<3 {
                    tv.insertText("w", replacementRange: NSRange(location: 20 + i * 3 + k, length: 0))
                    spin(0.02)
                }
                // Past the 600 ms autosave (an await lets its task run), then the redraw it causes.
                try await Task.sleep(for: .milliseconds(700))
                for _ in 0..<100 where model.saveState != .saved { try await Task.sleep(for: .milliseconds(50)) }
                XCTAssertEqual(model.saveState, .saved, "the autosave ran")
                try await Task.sleep(for: .milliseconds(400))
            }
            let per = { (value: Int) in Double(value) / Double(saves) }
            report("autosave-\(name)-drawer-bodies", per(RenderCounter.drawer - drawer))
            report("autosave-\(name)-card-lists", per(model.noteCardListBuilds - lists))
            report("autosave-\(name)-catalogs", per(model.noteCardMetadataBuilds - catalog))
            report("autosave-\(name)-catalog-patches", per(model.noteCardMetadataPatches - patches))
            report("autosave-\(name)-project-items", per(model.projectItemsBuilds - items))
            report("autosave-\(name)-sidebar-notes", per(model.sidebarNotesBuilds - sidebar))
        }
    }
    #endif
}
