import AppKit
import XCTest

/// 2026-11-14: what one autosave costs the lists. After `flushSave` swaps the note into the
/// snapshot, every view that read the snapshot asks the model again: the list column's cards
/// (`noteCards`), the sidebar's Pinned, Recent and ↑/↓ rows (`projectSidebarNotes`, three times
/// per pass), each project row's count and an open project page (its items, mentions and each
/// card's My Doc check). `cascade` makes exactly those calls; the test times one autosave plus
/// the cascade on `BenchmarkProjectLibrary` (825 notes, 9 projects of 40 notes of 20–40 KB) and
/// counts the rebuilds. Prints `PERF` lines like `PerformanceTests`. Temp libraries only.
@MainActor
final class AutosaveCascadeTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-bench-cascade-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func ms(_ body: () -> Void) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        body()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    private func report(_ name: String, _ value: Double) { print(String(format: "PERF %@ %.2f", name, value)) }

    private func spin(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    static func makeModel(_ root: URL) async throws -> AppModel {
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        try BenchmarkProjectLibrary.build(at: library)
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             sharedClaudeNotesURL: { _ in support.appendingPathComponent("shared-claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        await model.openLibrary(library, persist: false)
        let expected = BenchmarkLibrary.noteCount + BenchmarkProjectLibrary.projectCount * BenchmarkProjectLibrary.notesPerProject
        for _ in 0..<400 where model.snapshot.sheets.count < expected || model.projects.count < BenchmarkProjectLibrary.projectCount {
            try await Task.sleep(for: .milliseconds(25))
        }
        return model
    }

    /// The model calls the views make after a save (see the class comment), with an open project page.
    static func cascade(_ model: AppModel, page folder: String) {
        _ = model.noteCards(tag: nil)
        for _ in 0..<3 { _ = model.projectSidebarNotes() }
        for project in model.sidebarProjects { _ = model.projectItemCount(project.folder) }
        let shown = model.projectListedItems(folder, hidesTrashed: false)
        _ = model.projectMentions(folder, items: shown)
        for item in shown { _ = model.projectMyDoc(folder)?.path == item.target }
    }

    private struct Counts {
        var catalog = 0, lists = 0, items = 0, sidebar = 0
        @MainActor init(_ model: AppModel) {
            catalog = model.noteCardMetadataBuilds; lists = model.noteCardListBuilds
            items = model.projectItemsBuilds; sidebar = model.sidebarNotesBuilds
        }
    }

    func testOneAutosaveCascade() async throws {
        let model = try await Self.makeModel(root)
        XCTAssertEqual(model.projects.count, BenchmarkProjectLibrary.projectCount)
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 800), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { window.close() }
        let page = BenchmarkProjectLibrary.folder(4)
        print("PERF cascade-library \(model.snapshot.sheets.count) notes, \(model.projects.count) projects")
        for (name, path) in [("project-note", BenchmarkProjectLibrary.notePath(4, 7)), ("loose-note", BenchmarkLibrary.smallNote)] {
            model.selectedSheet = path
            let tv = try XCTUnwrap(model.editor.textView)
            Self.cascade(model, page: page)
            var saves: [Double] = [], cascades: [Double] = []
            var counts: [String] = []
            for _ in 0..<5 {
                tv.insertText("x", replacementRange: NSRange(location: 3, length: 0))
                let before = Counts(model)
                saves.append(ms { model.flushSave() })
                cascades.append(ms { Self.cascade(model, page: page) })
                let after = Counts(model)
                counts.append("catalog \(after.catalog - before.catalog) lists \(after.lists - before.lists) "
                              + "projectItems \(after.items - before.items) sidebarNotes \(after.sidebar - before.sidebar)")
                XCTAssertEqual(model.saveState, .saved)
            }
            // One more autosave, its cascade timed part by part.
            tv.insertText("x", replacementRange: NSRange(location: 3, length: 0))
            model.flushSave()
            let catalog = ms { _ = model.noteCardMetadata() }
            let cards = ms { _ = model.noteCards(tag: nil) }
            let sidebar = ms { for _ in 0..<3 { _ = model.projectSidebarNotes() } }
            let rows = ms { for project in model.sidebarProjects { _ = model.projectItemCount(project.folder) } }
            let pageCost = ms {
                let shown = model.projectListedItems(page, hidesTrashed: false)
                _ = model.projectMentions(page, items: shown)
                for item in shown { _ = model.projectMyDoc(page)?.path == item.target }
            }
            print(String(format: "PERF cascade-%@-parts catalog %.2f cards %.2f sidebar %.2f rows %.2f page %.2f",
                         name, catalog, cards, sidebar, rows, pageCost))
            let redraw = ms { Self.cascade(model, page: page) }
            report("cascade-\(name)-save-min", saves.min()!)
            report("cascade-\(name)-lists-min", cascades.min()!)
            report("cascade-\(name)-lists-median", cascades.sorted()[2])
            report("cascade-\(name)-redraw", redraw)
            print("PERF cascade-\(name)-builds-per-autosave \(counts.last!)")
        }
    }
}
