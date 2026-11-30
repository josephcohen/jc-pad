import AppKit
import SwiftUI
import XCTest

/// Renders the whole window (ContentView with a sample library) offscreen at
/// 1280×800: a titled NSWindow that is never ordered front, captured with
/// `cacheDisplay`. PNGs: `apple/build/snapshots/window-<state>-<light|dark>.png`.
@MainActor
final class WindowSnapshotTests: XCTestCase {
    static let notes: [(String, String, TimeInterval)] = [
        ("Work/harbor-notes.md", EditorSnapshotTests.sample, 0),
        ("Work/launch-checklist.md", "# Launch checklist\n\n- [ ] Copy\n- [x] Pricing", 3_600),
        ("Work/Clients/weekly-review.md", "# Weekly review\n\nWhat moved this week.", 86_400 + 10),
        ("Personal/reading-list.md", "# Reading list\n\n1. The Old Man and the Sea", 3 * 86_400),
        ("Personal/Journal/morning-pages.md", "# Morning pages\n\nSlow start.", 12 * 86_400),
        ("ideas.md", "# Ideas\n\nA quiet notebook.", 45 * 86_400),
        ("recipes.md", "# Recipes\n\nBread, soup.", 400 * 86_400),
    ]

    private func makeLibrary() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-window-\(UUID().uuidString)")
        let now = Date()
        for (path, text, age) in Self.notes {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
            let when = now.addingTimeInterval(-age)
            try FileManager.default.setAttributes([.modificationDate: when], ofItemAtPath: url.path)
        }
        return root
    }

    private func spin(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    func testWindowSnapshots() async throws {
        let root = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        // Synthetic AI folders (virtual views over the sample files); no requests, no Keychain.
        let suite = "ec-window-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let stateURL = root.appendingPathComponent(".ai-test/index.json")
        // Enabled (AI folders show) but with no credentials: a scheduled run stops before any request.
        let ai = LibraryAIController(requestProvider: { nil }, location: { _ in stateURL }, defaults: defaults)
        defer { ai.cancel() }
        try FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"enabled":true}"#.utf8).write(to: stateURL.deletingLastPathComponent().appendingPathComponent("settings.json"))
        var cache = AIIndexState(model: ai.modelName)
        cache.folders = [
            AIFolder(name: "Work projects", explanation: "Synthetic", paths: ["Work/harbor-notes.md", "Work/launch-checklist.md", "Work/Clients/weekly-review.md"]),
            AIFolder(name: "Reading", explanation: "Synthetic", paths: ["Personal/reading-list.md"]),
            AIFolder(name: "Journal", explanation: "Synthetic", paths: ["Personal/Journal/morning-pages.md"])
        ]
        try cache.save(stateURL)
        let model = AppModel(lock: AppLock(enabled: false), libraryAI: ai,
                             journalURL: { $0.appendingPathComponent(".test-journal.json") },
                             draftsURL: { _ in root.appendingPathComponent(".test-drafts") }, scopeDefaults: defaults)
        await model.openLibrary(root, persist: false)
        for _ in 0..<50 where model.snapshot.sheets.count < Self.notes.count { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(model.snapshot.sheets.count, Self.notes.count)
        XCTAssertEqual(ai.folders.map(\.name), ["Journal", "Reading", "Work projects"])
        XCTAssertEqual(ai.unsortedPaths, ["ideas.md", "recipes.md"])
        XCTAssertTrue(model.showsAIFolders)
        // A designated journal: the drawer's Journal row sits under Search.
        model.selectedSheet = "Personal/Journal/morning-pages.md"
        model.setCurrentNoteAsJournal(true)
        XCTAssertEqual(model.journalPath, "Personal/Journal/morning-pages.md")
        model.scope = .all
        model.selectedSheet = "Work/harbor-notes.md"

        let states: [(String, Bool, Bool)] = [("open", true, false), ("closed", false, false), ("focus", true, true)]
        for dark in [false, true] {
            for (name, drawer, focus) in states {
                model.drawerOpen = drawer
                model.isFocus = focus
                let data = try XCTUnwrap(render(model, dark: dark))
                let url = try EditorSnapshotTests.write(data, name: "window-\(name)-\(dark ? "dark" : "light")")
                print("snapshot: \(url.path)")
            }
        }
        model.drawerOpen = true
        model.isFocus = false

        // Three columns: a folder selected in the sidebar, its notes in the list, one open.
        model.selectScope(.folder("Work"))
        model.selectedSheet = "Work/harbor-notes.md"
        XCTAssertEqual(model.scopedSheets.map(\.path), ["Work/harbor-notes.md", "Work/launch-checklist.md", "Work/Clients/weekly-review.md"])
        model.expandedFolders = ["Work"]
        for dark in [false, true] {
            let url = try EditorSnapshotTests.write(XCTUnwrap(render(model, dark: dark)), name: "window-three-columns-\(dark ? "dark" : "light")")
            print("snapshot: \(url.path)")
        }
        model.expandedFolders = []
        model.selectScope(.all)

        // The journal open: its row is selected (as is its recents row).
        model.selectedSheet = "Personal/Journal/morning-pages.md"
        XCTAssertTrue(model.isCurrentNoteJournal)
        for dark in [false, true] {
            _ = try EditorSnapshotTests.write(XCTUnwrap(render(model, dark: dark)), name: "window-journal-\(dark ? "dark" : "light")")
        }
        model.selectedSheet = "Work/harbor-notes.md"

        // No AI folders yet (first read): the Mac drawer shows one muted status row, never the
        // on-disk tree. The fake request never answers, so the run stays at its first step.
        let organizingURL = root.appendingPathComponent(".ai-organizing/index.json")
        let organizingAI = LibraryAIController(requestProvider: { { _, _ in try await Task.sleep(for: .seconds(600)); return "" } },
                                               location: { _ in organizingURL }, defaults: defaults)
        defer { organizingAI.cancel() }
        try FileManager.default.createDirectory(at: organizingURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"enabled":true}"#.utf8).write(to: organizingURL.deletingLastPathComponent().appendingPathComponent("settings.json"))
        // Pause at folder sorting, after the passages have already been read, so the snapshot
        // exercises determinate sorting progress rather than the earlier reading phase.
        let organizingChunks = AICorpus.chunks(from: try LibraryStore(root: root).scan().sheets)
        let organizingSummaries = Dictionary(uniqueKeysWithValues: organizingChunks.map {
            ($0.id, AIChunkSummary(id: $0.id, summary: "Synthetic snapshot fixture.", evidence: []))
        })
        try AIIndexState(model: organizingAI.modelName, summaries: organizingSummaries).save(organizingURL)
        let organizing = AppModel(lock: AppLock(enabled: false), libraryAI: organizingAI, scopeDefaults: defaults)
        await organizing.openLibrary(root, persist: false)
        for _ in 0..<50 where organizing.snapshot.sheets.count < Self.notes.count { try await Task.sleep(for: .milliseconds(50)) }
        organizingAI.refresh()
        for _ in 0..<100 where !organizingAI.isWorking { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(organizing.showsAIFolders)
        XCTAssertEqual(organizingAI.folderPlaceholder, .organizing(done: 0, total: Self.notes.count))
        organizing.scope = .all
        organizing.selectedSheet = "Work/harbor-notes.md"
        organizing.drawerOpen = true
        // While it works: a determinate bar in Settings › Claude and a spinner on the drawer's status row.
        let progress = try XCTUnwrap(organizingAI.progress, "Progress shows while Library AI works")
        XCTAssertTrue((0...1).contains(progress))
        for dark in [false, true] {
            let data = try XCTUnwrap(render(organizing, dark: dark))
            _ = try EditorSnapshotTests.write(data, name: "window-open-organizing-\(dark ? "dark" : "light")")
            let form = Form { AISettingsSection() }.formStyle(.grouped).environment(organizing)
            let ai = try XCTUnwrap(renderView(form, size: NSSize(width: Theme.standard.settingsWidth, height: 420), dark: dark))
            _ = try EditorSnapshotTests.write(ai, name: "library-ai-working-\(dark ? "dark" : "light")")
        }
        organizingAI.cancel()
        for _ in 0..<100 where organizingAI.isWorking { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNil(organizingAI.progress, "No progress when idle")

        for sheet in model.snapshot.sheets where ["ideas.md", "Personal/reading-list.md"].contains(sheet.path) { model.togglePin(sheet) }
        for dark in [false, true] {
            let data = try XCTUnwrap(render(model, dark: dark))
            _ = try EditorSnapshotTests.write(data, name: "window-pinned-\(dark ? "dark" : "light")")
        }

        // The sidebar alone, to check its rows render.
        let host = NSHostingView(rootView: SidebarView().environment(model).environment(\.theme, .standard).environment(\.solidGlass, true))
        host.frame = NSRect(x: 0, y: 0, width: Theme.standard.sidebarWidth, height: 800)
        let w = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = host
        spin(0.3)
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            _ = try EditorSnapshotTests.write(XCTUnwrap(rep.representation(using: .png, properties: [:])), name: "sidebar-only")
        }
        w.close()
    }

    /// The shared sidebar and Home list on the Mac. Raw XCTest cannot vend coordinated reads in
    /// this sandbox, so the synthetic note has a no-I/O DEBUG fallback after the real open attempt.
    func testUnifiedNavigationSnapshots() async throws {
        let root = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "ec-unified-nav-shots-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let stateURL = root.appendingPathComponent(".ai-nav/index.json")
        let ai = LibraryAIController(requestProvider: { nil }, location: { _ in stateURL }, defaults: defaults)
        defer { ai.cancel() }
        try FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"enabled":true}"#.utf8).write(to: stateURL.deletingLastPathComponent().appendingPathComponent("settings.json"))
        var cache = AIIndexState(model: ai.modelName)
        cache.folders = [AIFolder(name: "Work projects", explanation: "Synthetic", paths: ["Work/harbor-notes.md"])]
        try cache.save(stateURL)
        let model = AppModel(lock: AppLock(enabled: false), libraryAI: ai,
                             journalURL: { $0.appendingPathComponent(".test-journal.json") }, scopeDefaults: defaults)
        await model.openLibrary(root, persist: false)
        for _ in 0..<50 where model.snapshot.sheets.count < Self.notes.count { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(model.snapshot.sheets.count, Self.notes.count)
        model.selectedSheet = "Work/harbor-notes.md"
        for _ in 0..<20 where model.openSheet == nil { try await Task.sleep(for: .milliseconds(50)) }
        if model.openSheet == nil {
            model.loadOffscreenPreviewSheet(path: "Work/harbor-notes.md", text: EditorSnapshotTests.sample)
        }
        model.setDrawer(open: true)
        model.isFocus = false
        model.showHome()
        XCTAssertEqual(model.sidebarSelection, .home)
        XCTAssertEqual(model.openSheet?.path, "Work/harbor-notes.md")
        print("snapshot: \(try EditorSnapshotTests.write(XCTUnwrap(render(model, dark: true)), name: "mac-home-dark").path)")
        // All Notes with a folder chosen from its filter (2026-11-20): the sidebar keeps All Notes.
        model.selectScope(.all)
        for dark in [false, true] {
            print("snapshot: \(try EditorSnapshotTests.write(XCTUnwrap(render(model, dark: dark)), name: "mac-all-filter-closed-\(dark ? "dark" : "light")").path)")
        }
        model.chooseFolderFilter(.folder("Work"))
        XCTAssertTrue(FolderFilter.selectsAllNotes(model.sidebarSelection))
        for dark in [false, true] {
            print("snapshot: \(try EditorSnapshotTests.write(XCTUnwrap(render(model, dark: dark)), name: "mac-all-filter-work-\(dark ? "dark" : "light")").path)")
        }
    }

    /// The sidebar: Home in light mode, then a selected project and a project row as a drop
    /// target in dark mode. PNGs: `sidebar-home-light.png`, `sidebar-project-dark.png`, `sidebar-project-drop-dark.png`.
    func testSidebarSnapshots() async throws {
        let root = try makeLibrary()
        try ProjectPageTests.writeProject(root, name: "Harbor", entries: [("Work/harbor-notes.md", .notes), ("ideas.md", .notes)])
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "ec-window-scope-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ai = LibraryAIController(requestProvider: { nil },
                                     location: { root in root.appendingPathComponent(".ai-scope/index.json") },
                                     defaults: defaults)
        defer { ai.cancel() }
        let model = AppModel(lock: AppLock(enabled: false), libraryAI: ai, scopeDefaults: defaults)
        await model.openLibrary(root, persist: false)
        for _ in 0..<50 where model.snapshot.sheets.count < Self.notes.count { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(model.snapshot.sheets.count, Self.notes.count)
        XCTAssertFalse(model.showsAIFolders, "disabled Library AI has no Folders section or placeholder")
        model.drawerOpen = true
        model.scope = .all
        model.selectedSheet = "Work/harbor-notes.md"
        let sidebar = SidebarView().environment(model)
        let size = NSSize(width: Theme.standard.sidebarWidth, height: 800)
        XCTAssertEqual(model.sidebarSelection, .home)
        let allURL = try EditorSnapshotTests.write(
            XCTUnwrap(renderView(sidebar, size: size, dark: false)), name: "sidebar-home-light")
        print("snapshot: \(allURL.path)")

        model.openProject("Projects/Harbor")
        XCTAssertEqual(model.scope, .project("Projects/Harbor"))
        XCTAssertEqual(model.sidebarSelection, .scope(.project("Projects/Harbor")))
        let projectURL = try EditorSnapshotTests.write(
            XCTUnwrap(renderView(sidebar, size: size, dark: true)), name: "sidebar-project-dark")
        print("snapshot: \(projectURL.path)")
        let dropURL = try EditorSnapshotTests.write(
            XCTUnwrap(renderView(SidebarView(previewDrop: "Projects/Harbor").environment(model), size: size, dark: true)),
            name: "sidebar-project-drop-dark")
        print("snapshot: \(dropURL.path)")
        let versionURL = try EditorSnapshotTests.write(
            XCTUnwrap(renderView(sidebar, size: size, dark: true)), name: "sidebar-version-dark")
        print("snapshot: \(versionURL.path)")
    }

    /// The sidebar's foot is one line (2026-11-20): the version, and “Syncing N” with the iCloud
    /// glyph while files arrive, at the drawer's width and the narrowest sidebar, light and dark;
    /// a five-digit count at the narrowest falls back to the glyph and the number. PNGs:
    /// `sidebar-foot-<width>-<count>-<light|dark>.png`.
    func testSidebarFootIsOneLineSnapshots() async throws {
        let root = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "ec-window-foot-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ai = LibraryAIController(requestProvider: { nil },
                                     location: { root in root.appendingPathComponent(".ai-foot/index.json") },
                                     defaults: defaults)
        defer { ai.cancel() }
        let model = AppModel(lock: AppLock(enabled: false), libraryAI: ai, scopeDefaults: defaults)
        await model.openLibrary(root, persist: false)
        for _ in 0..<50 where model.snapshot.sheets.count < Self.notes.count { try await Task.sleep(for: .milliseconds(50)) }
        let theme = Theme.standard
        for (width, count) in [(theme.drawerWidth, 17), (theme.drawerMin, 17), (theme.drawerMin, 12_345), (theme.drawerMin, 0)] {
            model.setOffscreenCloudDownloadsPending(count)
            for dark in [false, true] {
                let url = try EditorSnapshotTests.write(
                    XCTUnwrap(renderView(SidebarView().environment(model), size: NSSize(width: width, height: 360), dark: dark)),
                    name: "sidebar-foot-\(Int(width))-\(count)-\(dark ? "dark" : "light")")
                print("snapshot: \(url.path)")
            }
        }
        model.setOffscreenCloudDownloadsPending(0)
    }

    /// One project followed by three pinned notes and five writer-authored edits from the last week.
    /// PNG: `sidebar-projects-filled-dark.png`.
    func testProjectsFilledSidebarSnapshot() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-projects-filled-\(UUID().uuidString)")
        let support = root.appendingPathComponent(".test-support")
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let notes: [(String, TimeInterval)] = [
            ("Pinned/launch-brief.md", 9 * 86_400),
            ("Pinned/product-principles.md", 8 * 86_400),
            ("Pinned/weekly-focus.md", 7.5 * 86_400),
            ("Recent/launch-copy.md", 10 * 60),
            ("Recent/customer-notes.md", 2 * 3_600),
            ("Recent/pricing-review.md", 26 * 3_600),
            ("Recent/roadmap.md", 2 * 86_400),
            ("Recent/research.md", 6 * 86_400)
        ]
        for (path, age) in notes {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            let title = stem.replacingOccurrences(of: "-", with: " ").capitalized
            try Data("# \(title)".utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        }
        try ProjectPageTests.writeProject(root, name: "Harbor", entries: [("Recent/launch-copy.md", .notes)])
        let suite = "ec-projects-filled-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ai = LibraryAIController(requestProvider: { nil },
                                     location: { $0.appendingPathComponent(".ai-test/index.json") }, defaults: defaults)
        defer { ai.cancel() }
        let model = AppModel(lock: AppLock(enabled: false), libraryAI: ai,
                             pinsURL: { _ in support.appendingPathComponent("pins.json") }, scopeDefaults: defaults)
        await model.openLibrary(root, persist: false)
        for _ in 0..<50 where model.snapshot.sheets.count < notes.count { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(model.snapshot.sheets.count, notes.count)
        for path in ["Pinned/weekly-focus.md", "Pinned/product-principles.md", "Pinned/launch-brief.md"] {
            model.snapshot.sheets.first(where: { $0.path == path }).map(model.togglePin)
        }
        let sections = model.projectSidebarNotes(now: now)
        XCTAssertEqual(sections.pinned.count, 3)
        XCTAssertEqual(sections.recent.count, 5)
        model.openProjectSidebarNote("Pinned/launch-brief.md")
        if model.openSheet == nil {
            model.loadOffscreenPreviewSheet(path: "Pinned/launch-brief.md", text: "# Launch Brief")
        }
        let data = try XCTUnwrap(renderView(SidebarView().environment(model),
                                            size: NSSize(width: Theme.standard.sidebarWidth, height: 800), dark: true))
        let url = try EditorSnapshotTests.write(data, name: "sidebar-projects-filled-dark")
        print("snapshot: \(url.path)")
    }

    /// The note beside its continuously generated read-only version, in both appearances.
    func testLiveSplitSnapshots() throws {
        let source = "# Harbor notes\n\nThe team needs a calm launch plan, a clear promise, and one owner for the date."
        let model = AppModel(lock: AppLock(enabled: false))
        let sourceEditor = EditorController()
        sourceEditor.setTypography(.default)
        sourceEditor.load(source, editable: true)
        let liveText = """
        # Harbor launch

        The launch needs one clear promise: a calm place for the team to turn rough notes into decisions.

        ## What changes

        The first release keeps the writing surface quiet, makes the next action obvious, and leaves every source note untouched.

        ## Still needed

        [missing: the launch date and owner]
        """
        let id = DraftStore.liveID(sourcePath: "harbor-notes.md")
        let stored = (session: LiveStoredSession(id: id, sourcePath: "harbor-notes.md", model: .opus,
                                                 requestStarts: [], updated: Date()), text: liveText)
        model.live.onText = { value, _, _ in model.draftEditor.load(value, editable: false) }
        model.live.streamProvider = { _ in { _ in AsyncThrowingStream { continuation in
            continuation.yield(liveText)
        } } }
        model.live.open(path: "harbor-notes.md", note: source, stored: stored)
        defer { model.live.pause() }
        spin(0.2)
        XCTAssertFalse(model.live.displayedText.isEmpty)
        XCTAssertTrue(model.live.isWorking)
        let changed = (liveText as NSString).range(of: "The first release keeps the writing surface quiet, makes the next action obvious, and leaves every source note untouched.")
        for dark in [false, true] {
            let view = LiveSplitSnapshot(source: sourceEditor, changed: changed).environment(model)
            let data = try XCTUnwrap(renderView(view, size: NSSize(width: 1200, height: 800), dark: dark))
            _ = try EditorSnapshotTests.write(data, name: "live-split-\(dark ? "dark" : "light")")
        }
    }

    /// Settings (Mac): every pane constrained to its scrolling window height, light + dark,
    /// without touching the Keychain.
    /// PNGs: `settings-<pane>-<light|dark>.png`.
    func testSettingsSnapshots() throws {
        XCTAssertEqual(SettingsPane.allCases.map(\.title), ["General", "Writing", "Privacy", "Claude", "Notion", "Granola", "Personal OS"])
        XCTAssertEqual(Set(SettingsPane.allCases.map(\.symbol)).count, SettingsPane.allCases.count)
        let model = AppModel(lock: AppLock(enabled: false))
        for pane in SettingsPane.allCases {
            let size = NSSize(width: Theme.standard.settingsWidth,
                              height: pane.idealHeight(visibleScreenHeight: 900) - 100)
            XCTAssertGreaterThanOrEqual(size.height, Theme.standard.settingsMinHeight - 100)
            XCTAssertLessThanOrEqual(size.height, 620)
            for dark in [false, true] {
                let data = try XCTUnwrap(renderView(SettingsForm(panes: [pane], refreshesKey: false).environment(model),
                                                    size: size, dark: dark))
                _ = try EditorSnapshotTests.write(data, name: "settings-\(pane.rawValue)-\(dark ? "dark" : "light")")
            }
        }
    }

    /// A large Granola collection stays inside its own scroller and labels duplicate names.
    /// PNGs: `settings-granola-folders-<light|dark>.png`.
    func testGranolaFolderListSnapshots() throws {
        var folders = (1...32).map { GranolaFolder(id: "folder-\($0)", name: "Folder \($0)", spaceID: nil) }
        folders += [GranolaFolder(id: "rushmore-east-1234", name: "Rushmore", spaceID: nil),
                    GranolaFolder(id: "rushmore-west-9876", name: "Rushmore", spaceID: nil)]
        let view = GranolaFolderList(folders: folders, selection: .constant(["folder-1"]), query: .constant(""))
            .padding(20)
            .background(Theme.standard.mainBg.color)
        for dark in [false, true] {
            let data = try XCTUnwrap(renderView(view, size: NSSize(width: Theme.standard.settingsWidth, height: 420), dark: dark))
            _ = try EditorSnapshotTests.write(data, name: "settings-granola-folders-\(dark ? "dark" : "light")")
        }
    }

    /// The footer under a note first written two days ago and edited five minutes ago: the word
    /// count and "Edited 5 min ago" only. PNG: `footer-edited-light.png`.
    func testFooterSnapshot() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ec-footer-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let url = root.appendingPathComponent("im-2026-thoughts.md")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("# IM 2026 Thoughts\n\nWe're not seeing success right now in two domains.".utf8).write(to: url)
        let now = Date()
        try fm.setAttributes([.creationDate: now.addingTimeInterval(-2 * 86_400), .modificationDate: now.addingTimeInterval(-5 * 60 - 10)],
                             ofItemAtPath: url.path)
        let model = AppModel(lock: AppLock(enabled: false), journalURL: { $0.appendingPathComponent(".test-journal.json") })
        await model.openLibrary(root, persist: false)
        for _ in 0..<50 where model.snapshot.sheets.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        model.selectedSheet = "im-2026-thoughts.md"
        for _ in 0..<50 where model.openSheetMeta == nil { try await Task.sleep(for: .milliseconds(50)) }
        let meta = try XCTUnwrap(model.openSheetMeta)
        XCTAssertEqual(NoteDates.footer(created: meta.created, edited: meta.mtime), "Edited 5 min ago")
        let data = try XCTUnwrap(renderView(NotePane().environment(model).frame(width: 900, height: 220), size: NSSize(width: 900, height: 220), dark: false))
        print("snapshot: \(try EditorSnapshotTests.write(data, name: "footer-edited-light").path)")
    }

    private func renderView<V: View>(_ view: V, size: NSSize, dark: Bool) -> Data? {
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

    /// The lock screen, locked, with the automatic prompt off (no system sheet in tests).
    func testLockScreenSnapshots() throws {
        let model = AppModel(lock: AppLock(enabled: true))
        XCTAssertTrue(model.lock.isLocked)
        for dark in [false, true] {
            let data = try XCTUnwrap(render(model, dark: dark))
            _ = try EditorSnapshotTests.write(data, name: "window-locked-\(dark ? "dark" : "light")")
        }
    }

    /// The lock screen and Settings › Privacy with an EC Pad password in force:
    /// `window-locked-password-*.png`, `settings-privacy-password-*.png`.
    func testPasswordLockSnapshots() throws {
        let suite = "com.eddie.ecpad.tests.lock-snapshots.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(LockMethod.password.rawValue, forKey: AppLock.methodKey)
        let store = LockPasswordStore.memory(LockPassword.encode("snapshot", rounds: 1_000))
        let lock = AppLock(defaults: defaults, enabled: true, passwords: store)
        XCTAssertTrue(lock.usesPassword)
        let model = AppModel(lock: lock)
        for dark in [false, true] {
            _ = try EditorSnapshotTests.write(XCTUnwrap(render(model, dark: dark)), name: "window-locked-password-\(dark ? "dark" : "light")")
        }
        let open = AppModel(lock: AppLock(defaults: defaults, enabled: false, passwords: store))
        let form = SettingsForm(panes: [.privacy], refreshesKey: false).environment(open)
        let fitted = NSHostingView(rootView: form.environment(\.theme, .standard).environment(\.solidGlass, true)).fittingSize
        for dark in [false, true] {
            _ = try EditorSnapshotTests.write(XCTUnwrap(renderView(form, size: fitted, dark: dark)), name: "settings-privacy-password-\(dark ? "dark" : "light")")
        }
    }

    private func render(_ model: AppModel, dark: Bool, size: NSSize = NSSize(width: 1280, height: 800)) -> Data? {
        let root = ContentView()
            .environment(model)
            .environment(\.theme, .standard).environment(\.solidGlass, true)
            .environment(\.lockAutoPrompt, false)
        let controller = NSHostingController(rootView: root)
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.appearance = appearance
        window.contentViewController = controller
        window.setContentSize(size)
        spin(0.4)
        guard let frame = window.contentView?.superview else { return nil }
        frame.layoutSubtreeIfNeeded()
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            guard let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return }
            frame.cacheDisplay(in: frame.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        window.close()
        return data
    }
}

private struct LiveSplitSnapshot: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let source: EditorController
    let changed: NSRange

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack {
                    Text("Harbor notes").font(theme.ui(theme.uiSizeTitle, .semibold))
                    Spacer()
                    Text("Source note").font(theme.ui(theme.uiSizeSm)).foregroundStyle(theme.textMuted.color)
                }
                .padding(.horizontal, theme.space5)
                .frame(height: theme.titleBarHeight)
                MarkdownEditor(controller: source)
            }
            theme.mdHr.color.frame(width: theme.notePanelDividerWidth)
            LiveVersionPane()
        }
        .background(theme.mainBg.color)
        .onAppear {
            model.draftEditor.flash(ranges: [changed], color: theme.liveChanged, duration: 10)
        }
    }
}
