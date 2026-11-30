import AppKit
import SwiftUI
import XCTest

/// The sidebar redrawn by the HIG (2026-11-20), offscreen on the Mac with a synthetic library:
/// Home selected at the three system sidebar sizes, a very long project name with a large count
/// (selected), All Notes with a folder filter on, and the Projects group folded while one of its
/// projects is open. PNGs: `apple/build/snapshots/sidebar-hig-<phase>-mac-<state>-<light|dark>.png`.
@MainActor
final class SidebarHIGSnapshotTests: XCTestCase {
    /// "before" for the captures taken on the branch head before the redraw, "after" since.
    static let phase = "after"

    static let longProject = "Quarterly planning and research synthesis for the northern harbour expansion"
    static let linkCount = 1_284

    static let notes: [(String, String, TimeInterval)] = [
        ("Work/harbor-notes.md", "# Harbor notes\n\nThe team needs a calm launch plan.", 600),
        ("Work/launch-checklist.md", "# Launch checklist\n\n- [ ] Copy\n- [x] Pricing", 3_600),
        ("Work/customer-interviews-with-the-three-pilot-schools-in-october.md", "# Customer interviews with the three pilot schools in October\n\nWhat they asked for.", 2 * 3_600),
        ("Personal/reading-list.md", "# Reading list\n\n1. The Old Man and the Sea", 26 * 3_600),
        ("Personal/morning-pages.md", "# Morning pages\n\nSlow start.", 3 * 86_400),
        ("ideas.md", "# Ideas\n\nA quiet notebook.", 20 * 86_400),
        ("principles.md", "# Principles\n\nThe smallest version is the one worth shipping.", 30 * 86_400),
    ]

    private var root: URL!
    private var defaults: UserDefaults!
    private var suite = ""
    private var ai: LibraryAIController!

    override func tearDown() {
        ai?.cancel()
        if let root { try? FileManager.default.removeItem(at: root) }
        defaults?.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func makeModel() async throws -> AppModel {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-sidebar-hig-\(UUID().uuidString)")
        let support = root.appendingPathComponent(".test-support")
        let now = Date()
        for (path, text, age) in Self.notes {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        }
        try ProjectPageTests.writeProject(root, name: "Harbor", entries: [("Work/harbor-notes.md", .notes), ("Work/launch-checklist.md", .notes)])
        try ProjectPageTests.writeProject(root, name: Self.longProject,
                                          entries: (1...Self.linkCount).map { ("https://example.com/report-\($0)", .links) })
        try ProjectPageTests.writeProject(root, name: "Garden", entries: [("ideas.md", .notes)])
        suite = "ec-sidebar-hig-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        ai = LibraryAIController(requestProvider: { nil }, location: { $0.appendingPathComponent(".ai-test/index.json") }, defaults: defaults)
        let model = AppModel(lock: AppLock(enabled: false), libraryAI: ai,
                             pinsURL: { _ in support.appendingPathComponent("pins.json") },
                             journalURL: { _ in support.appendingPathComponent("journal.json") }, scopeDefaults: defaults)
        await model.openLibrary(root, persist: false)
        for _ in 0..<100 where model.snapshot.sheets.count < Self.notes.count || model.snapshot.projects.count < 3 {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(model.snapshot.projects.count, 3)
        for path in ["principles.md", "ideas.md"] {
            model.snapshot.sheets.first(where: { $0.path == path }).map(model.togglePin)
        }
        XCTAssertEqual(model.projectItemCount(Self.longFolder), Self.linkCount)
        model.drawerOpen = true
        return model
    }

    static var longFolder: String { ProjectFile.folder + "/" + longProject }

    private func spin(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func render<V: View>(_ view: V, size: NSSize, dark: Bool) -> Data? {
        let host = NSHostingView(rootView: view.environment(\.theme, .standard).environment(\.solidGlass, true))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.appearance = appearance
        window.contentView = host
        spin(0.3)
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        window.close()
        return data
    }

    private func shoot(_ model: AppModel, _ state: String, rowSize: SidebarRowSize = .medium) throws {
        let size = NSSize(width: Theme.standard.sidebarWidth, height: 600)
        for dark in [false, true] {
            let view = SidebarView().environment(model).environment(\.sidebarRowSize, rowSize)
            let url = try EditorSnapshotTests.write(XCTUnwrap(render(view, size: size, dark: dark)),
                                                    name: "sidebar-hig-\(Self.phase)-mac-\(state)-\(dark ? "dark" : "light")")
            print("snapshot: \(url.path)")
        }
    }

    func testSidebarHIGSnapshots() async throws {
        let model = try await makeModel()
        model.showHome()
        for (name, rowSize) in [("small", SidebarRowSize.small), ("medium", .medium), ("large", .large)] {
            try shoot(model, "home-\(name)", rowSize: rowSize)
        }
        model.openProject(Self.longFolder)
        try shoot(model, "long-project")
        model.selectScope(.all)
        model.chooseFolderFilter(.folder("Work"))
        XCTAssertTrue(FolderFilter.selectsAllNotes(model.sidebarSelection))
        try shoot(model, "folder-filter")
        model.openProject(Self.longFolder)
        model.sidebarFolds.setCollapsed(.projects, true)
        try shoot(model, "projects-collapsed")
        model.sidebarFolds.setCollapsed(.projects, false)
    }

    /// Folding a group re-runs that group's views only: the top group's and the other groups'
    /// rows keep their bodies (`RenderCounter`, Debug only).
    func testFoldingAGroupLeavesTheOtherGroupsAlone() async throws {
        #if DEBUG
        let model = try await makeModel()
        model.showHome()
        let host = NSHostingView(rootView: SidebarView().environment(model).environment(\.theme, .standard).environment(\.solidGlass, true))
        host.frame = NSRect(x: 0, y: 0, width: Theme.standard.sidebarWidth, height: 800)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        spin(0.4)
        let groups = ["top"] + SidebarGroup.allCases.map(\.rawValue)
        for group in SidebarGroup.allCases {
            let before = Dictionary(uniqueKeysWithValues: groups.map { ($0, RenderCounter.sidebarGroup(model, $0)) })
            XCTAssertGreaterThan(before[group.rawValue] ?? 0, 0, "\(group) drew")
            model.sidebarFolds.toggle(group)
            spin(0.3)
            for other in groups where other != group.rawValue {
                XCTAssertEqual(RenderCounter.sidebarGroup(model, other), before[other], "folding \(group) re-ran \(other)")
            }
            XCTAssertGreaterThan(RenderCounter.sidebarGroup(model, group.rawValue), before[group.rawValue] ?? 0, "\(group) redrew folded")
            model.sidebarFolds.toggle(group)
            spin(0.3)
        }
        #endif
    }
}
