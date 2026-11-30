import AppKit
import SwiftUI
import XCTest

/// All Notes' folder filter (2026-11-20, Eddie on the Projects | Folders switcher: “CONFUSING?”,
/// then “Projects only”): folders and themes are a filter on All Notes, the sidebar keeps All
/// Notes selected, and “Not in a project” is offered only with no folder chosen. Temp library only.
@MainActor
final class FolderFilterTests: XCTestCase {
    private var root: URL!

    override func tearDown() {
        if let root { try? FileManager.default.removeItem(at: root) }
        super.tearDown()
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    private func makeModel(defaults: UserDefaults? = nil) async throws -> AppModel {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-folder-filter-\(UUID().uuidString)")
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        let notes = ["loose.md", "Work/plan.md", "Work/Clients/acme.md", "Home/garden.md", "Inbox/Trips/lisbon.md"]
        for path in notes {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("# \((path as NSString).lastPathComponent)\n\nWords.\n".utf8).write(to: url)
        }
        try ProjectPageTests.writeProject(library, name: "Deal", entries: [("Home/garden.md", .notes)])
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("p.json") },
                             journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") }, scopeDefaults: defaults)
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count == notes.count && model.project("Projects/Deal") != nil }
        return model
    }

    func testTheAllNotesRowIsSelectedForAllAndForAnyFolderOrTheme() {
        XCTAssertTrue(FolderFilter.selectsAllNotes(.showAll))
        XCTAssertTrue(FolderFilter.selectsAllNotes(.scope(.all)))
        XCTAssertTrue(FolderFilter.selectsAllNotes(.scope(.folder("Work"))))
        XCTAssertTrue(FolderFilter.selectsAllNotes(.scope(.aiFolder("t1"))))
        XCTAssertFalse(FolderFilter.selectsAllNotes(.scope(.project("Projects/Deal"))))
        XCTAssertFalse(FolderFilter.selectsAllNotes(.home))
        XCTAssertFalse(FolderFilter.selectsAllNotes(.note("Work/plan.md")))
        XCTAssertFalse(FolderFilter.selectsAllNotes(.insights))
    }

    func testTheMenuListsTheTreeWithCountsAndSubmenus() async throws {
        let model = try await makeModel()
        let items = model.folderFilterItems
        XCTAssertEqual(items.map(\.path), ["Home", "Inbox/Trips", "Work"], "the Inbox folder's own folders at the top, no Inbox")
        let work = try XCTUnwrap(items.first { $0.path == "Work" })
        XCTAssertEqual(work.count, 2, "its notes and its folders' notes")
        XCTAssertEqual(work.title, "Work  2")
        XCTAssertEqual(work.children.map(\.path), ["Work/Clients"])
    }

    func testChoosingAFolderFiltersAllAndTheMenuReadsItsName() async throws {
        let model = try await makeModel()
        model.showAllFromProjectsSidebar()
        XCTAssertEqual(model.folderFilterTitle, FolderFilter.allTitle)
        XCTAssertNil(model.folderFilterFolder)
        model.chooseFolderFilter(.folder("Work"))
        XCTAssertEqual(model.scope, .folder("Work"))
        XCTAssertEqual(Set(model.scopedSheets.map(\.path)), ["Work/plan.md", "Work/Clients/acme.md"])
        XCTAssertEqual(model.folderFilterTitle, "Work")
        XCTAssertEqual(model.folderFilterFolder?.path, "Work", "its own actions are offered")
        XCTAssertTrue(FolderFilter.selectsAllNotes(model.sidebarSelection), "the sidebar keeps All Notes")
        XCTAssertEqual(model.listContent, .notes)
        model.chooseFolderFilter(.project("Projects/Deal"))
        XCTAssertEqual(model.scope, .folder("Work"), "a project is never a filter choice")
        model.chooseFolderFilter(.all)
        XCTAssertEqual(model.scope, .all, "All Folders clears it")
        XCTAssertEqual(model.folderFilterTitle, FolderFilter.allTitle)
    }

    /// The two filters of All are exclusive on purpose: a folder turns “Not in a project” off, and
    /// that filter is active only with no folder chosen.
    func testTheFolderFilterAndNotInAProjectAreExclusive() async throws {
        let model = try await makeModel()
        model.showAllFromProjectsSidebar()
        XCTAssertTrue(model.showsNotInProjectFilter)
        model.setNotInProjectOnly(true)
        XCTAssertTrue(model.notInProjectActive)
        model.chooseFolderFilter(.folder("Home"))
        XCTAssertFalse(model.notInProjectOnly, "a folder turns it off")
        XCTAssertFalse(model.notInProjectActive)
        model.setNotInProjectOnly(true)
        XCTAssertFalse(model.notInProjectOnly, "not offered while a folder is chosen")
    }

    /// The iPhone's All list (and the Mac/iPad list column) with the filter closed and with a
    /// folder chosen, light and dark. PNGs: `folder-filter-<phone|column>-<all|work>-<light|dark>.png`.
    func testTheFilterRowSnapshots() async throws {
        let model = try await makeModel()
        model.showAllFromProjectsSidebar()
        for (scope, tag) in [(NoteScope.all, "all"), (.folder("Work"), "work")] {
            model.chooseFolderFilter(scope)
            for (phone, size) in [(true, NSSize(width: 402, height: 520)), (false, NSSize(width: 320, height: 520))] {
                for dark in [false, true] {
                    let view = NotesListView().environment(model).environment(\.phoneLayout, phone)
                        .frame(width: size.width, height: size.height)
                    let url = try EditorSnapshotTests.write(XCTUnwrap(Self.render(view, size: size, dark: dark)),
                                                            name: "folder-filter-\(phone ? "phone" : "column")-\(tag)-\(dark ? "dark" : "light")")
                    print("snapshot: \(url.path)")
                }
            }
        }
    }

    private static func render<V: View>(_ view: V, size: NSSize, dark: Bool) -> Data? {
        let host = NSHostingView(rootView: view.environment(\.theme, .standard).environment(\.solidGlass, true))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.appearance = appearance
        window.contentView = host
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        window.close()
        return data
    }

    /// A restored folder scope (a cold launch, coming back to Home) shows All Notes with that folder
    /// as its filter, never a sidebar with nothing selected.
    func testARestoredFolderScopeIsAllNotesWithItsFilter() async throws {
        let suite = "ec-folder-filter-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        NoteScope.folder("Work").save(defaults)
        defaults.set("folders", forKey: AppModel.retiredSidebarSpaceKey)
        let model = try await makeModel(defaults: defaults)
        XCTAssertEqual(model.scope, .folder("Work"))
        XCTAssertNil(defaults.object(forKey: AppModel.retiredSidebarSpaceKey))
        XCTAssertEqual(model.sidebarSelection, .home, "a launch shows Home")
        model.showAllFromProjectsSidebar()
        XCTAssertTrue(FolderFilter.selectsAllNotes(model.sidebarSelection))
        model.selectScope(.folder("Work"))
        XCTAssertTrue(FolderFilter.selectsAllNotes(model.sidebarSelection), "All Notes, filtered by Work")
        XCTAssertEqual(model.folderFilterTitle, "Work")
    }
}
