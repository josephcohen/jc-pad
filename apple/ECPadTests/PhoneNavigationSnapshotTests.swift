import AppKit
import SwiftUI
import XCTest

/// Offscreen snapshots of the lists on the fixture library (`PhoneFixtureLibrary`), Mac and the
/// iPhone's layout (`\.phoneLayout`), written to `apple/build/snapshots/`. The `phone-*` and
/// `*-iphone-*` images here are the Mac's phone-layout renders, drawn by AppKit: no `#if os(iOS)`
/// value, no Dynamic Type, no navigation bar. The iPhone's and the Duo's screens as iOS draws them
/// are `ECPadPhoneTests/PhoneScreenSnapshotTests` (`apple/build/snapshots/ios/ios-*`).
@MainActor
final class PhoneNavigationSnapshotTests: XCTestCase {
    private var fixture: PhoneFixtureLibrary?
    private var homeRoot: URL?

    override func tearDown() {
        fixture?.tearDown()
        fixture = nil
        if let homeRoot { try? FileManager.default.removeItem(at: homeRoot) }
        homeRoot = nil
        super.tearDown()
    }

    private func model() async throws -> AppModel {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-phone-shots-\(UUID().uuidString)")
        let built = try await PhoneFixtureLibrary.build(root: root)
        fixture = built
        try await built.reopen()
        return try XCTUnwrap(built.model)
    }

    private func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    private func homeModel() async throws -> AppModel {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-home-shots-\(UUID().uuidString)")
        homeRoot = root
        let library = root.appendingPathComponent("library")
        let support = root.appendingPathComponent("support")
        for index in 0..<28 {
            let folder = ["", "Work", "Ideas", "Home"][index % 4]
            let path = library.appendingPathComponent(folder).appendingPathComponent("note-\(index).md")
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("# \(["Launch notes", "Quiet mornings", "Product decisions", "Things to remember"][index % 4]) \(index)\n\nA few first words that make this note easy to recognize.".utf8).write(to: path)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-Double(index) * 3_600)],
                                                  ofItemAtPath: path.path)
        }
        try PhoneFixtureLibrary.writeProject(library, name: "Phone Launch", status: .active,
                                             entries: [("Work/note-1.md", .notes), ("Ideas/note-2.md", .thinking)])
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("pins.json") },
                             journalURL: { _ in support.appendingPathComponent("journal.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        await model.openLibrary(library, persist: false)
        for _ in 0..<500 {
            if model.snapshot.sheets.count >= 28 && model.project("Projects/Phone Launch") != nil { return model }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Home snapshot library did not load")
        return model
    }

    private func phoneCardListModel() async throws -> AppModel {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-phone-card-list-\(UUID().uuidString)")
        homeRoot = root
        let library = root.appendingPathComponent("library")
        let support = root.appendingPathComponent("support")
        let folder = library.appendingPathComponent("Apple Notes")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let now = Date()
        let notes: [(String, String, TimeInterval)] = [
            ("pinned.md", "# A decision to keep close\n\nThe smallest version is the one worth shipping.", -2 * 86_400),
            ("today-photo.md", "# Morning walk\n\n![](morning.png)\n\nThe air was cool and the city felt unusually quiet.", -3_600),
            ("today.md", "# What matters today\n\n10.16.26\n\n- [ ] Finish the thoughtful work\n- [x] Close the noisy channels", -7_200),
            ("pivot.md", "# Business pivot thoughts\n\nSunday, October 18, 2026 · 10:47 AM · Eddie Cohen\n\n## Summary\n\nJoe reached out, which prompted this reflection on where the business goes next.", -5_400),
            ("yesterday.md", "# Where we are\n\nWhere we are\n\n/Users/someone/Desktop/CleanShot 2026-10-17 at 09.41.03@2x.png\n\nThe launch is two weeks out and the onboarding copy still needs a pass.", -26 * 3_600),
            ("last-week.md", "# A useful conversation\n\nWe found the decision hiding underneath the list of options.", -3 * 86_400),
            ("empty-ish.md", "# Just a title\n\nSummary\n", -12 * 86_400),
            ("older.md", "# Notes from before\n\nA calm record of something I did not want to forget.", -45 * 86_400),
        ]
        for (name, text, age) in notes {
            let url = folder.appendingPathComponent(name)
            try Data(text.utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(age)], ofItemAtPath: url.path)
        }
        try TestImage.data(width: 160, height: 100).write(to: folder.appendingPathComponent("morning.png"))
        let pins = support.appendingPathComponent("pins.json")
        try JSONEncoder().encode(["Apple Notes/pinned.md"]).write(to: pins)
        // A project tags three of the notes, so the lists show the chip row and card capsules.
        try PhoneFixtureLibrary.writeProject(library, name: "Pivot", status: .active, entries: [
            ("Apple Notes/pivot.md", .notes), ("Apple Notes/today.md", .notes), ("Apple Notes/yesterday.md", .notes),
        ])
        let projectURL = library.appendingPathComponent(ProjectFile.path(folder: ProjectFile.folder + "/Pivot"))
        var project = try String(contentsOf: projectURL, encoding: .utf8)
        for (target, tags) in [("Apple Notes/pivot.md", ["Raw thoughts", "AI recap"]), ("Apple Notes/today.md", ["Raw thoughts"]),
                               ("Apple Notes/yesterday.md", ["Memo"])] {
            project = ProjectFile.settingTags(tags, target: target, in: project, path: ProjectFile.path(folder: ProjectFile.folder + "/Pivot"))
        }
        try Data(project.utf8).write(to: projectURL)
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in pins }, journalURL: { _ in support.appendingPathComponent("journal.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        await model.openLibrary(library, persist: false)
        for _ in 0..<500 {
            if model.snapshot.sheets.count >= notes.count && model.project("Projects/Pivot") != nil {
                model.selectScope(.folder("Apple Notes"))
                return model
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Phone card snapshot library did not load")
        return model
    }

    private func renderView<V: View>(_ view: V, size: NSSize, dark: Bool) -> Data? {
        let host = NSHostingView(rootView: view.environment(\.theme, .standard).environment(\.solidGlass, true))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.appearance = appearance
        window.contentView = host
        spin(0.4)
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        window.close()
        return data
    }

    private func renderWindow(_ model: AppModel, dark: Bool, size: NSSize = NSSize(width: 1280, height: 800)) -> Data? {
        let root = ContentView().environment(model).environment(\.theme, .standard).environment(\.solidGlass, true).environment(\.lockAutoPrompt, false)
        let controller = NSHostingController(rootView: root)
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.appearance = appearance
        window.contentViewController = controller
        window.setContentSize(size)
        spin(0.6)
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

    private func write(_ data: Data?, _ name: String) throws {
        print("snapshot: \(try EditorSnapshotTests.write(XCTUnwrap(data), name: name).path)")
    }

    /// Home and its open drawer use a small isolated library, so rendering does not depend on the
    /// legacy fixture's file-coordinated project migration.
    func testPhoneHomeSnapshots() async throws {
        let model = try await homeModel()
        let phone = NSSize(width: 402, height: 874)
        // Render AX first: AppKit's offscreen List otherwise inherits the previous host's scroll
        // preservation when the first section changes height from two columns to a stack.
        try write(renderView(PhoneHomeView().environment(model).environment(\.phoneLayout, true)
            .environment(\.dynamicTypeSize, .accessibility3).frame(width: phone.width, height: phone.height),
            size: phone, dark: false), "phone-home-ax-light")
        for dark in [false, true] {
            try write(renderView(PhoneHomeView().environment(model).environment(\.phoneLayout, true)
                .frame(width: phone.width, height: phone.height), size: phone, dark: dark),
                "phone-home-\(dark ? "dark" : "light")")
            try write(renderView(PhoneDrawerSnapshot().environment(model).environment(\.phoneLayout, true)
                .frame(width: phone.width, height: phone.height), size: phone, dark: dark),
                "phone-drawer-\(dark ? "dark" : "light")")
            if !dark {
                try write(renderView(PhoneDrawerSnapshot().environment(model).environment(\.phoneLayout, true)
                    .frame(width: phone.width, height: phone.height), size: phone, dark: false),
                    "phone-drawer-version-light")
            }
        }

    }

    /// Decodes the fixture's photo into the card thumbnail cache (an offscreen host never runs the
    /// card's own `.task`), so the snapshots show the thumbnail a device shows.
    private func warmThumbnail(_ model: AppModel) async throws {
        let folder = try XCTUnwrap(model.libraryURL).appendingPathComponent("Apple Notes/today-photo.md").deletingLastPathComponent()
        let url = try XCTUnwrap(EditorImages.resolve("morning.png", folder: folder))
        let image = await NoteCardThumbnails.image(url, pixels: Int(Theme.standard.phoneNoteThumbnailSize * 3))
        XCTAssertNotNil(image, "the card decodes the note's first image")
    }

    func testPhoneListCardSnapshots() async throws {
        let model = try await phoneCardListModel()
        try await warmThumbnail(model)
        let phone = NSSize(width: 402, height: 874)
        let column = NSSize(width: 320, height: 760)
        for dark in [false, true] {
            try write(renderView(NotesListView().environment(model).environment(\.phoneLayout, true)
                .frame(width: phone.width, height: phone.height), size: phone, dark: dark),
                "phone-list-cards-\(dark ? "dark" : "light")")
            // The Mac and iPad list column draws the very same cards.
            try write(renderView(NotesListView().environment(model)
                .frame(width: column.width, height: column.height), size: column, dark: dark),
                "list-cards-\(dark ? "dark" : "light")")
        }
    }

    /// Home on the iPhone and in the iPad's list column, light and dark: slim capture tiles, then
    /// Recent as date-sectioned cards on one page gutter.
    func testHomeCardSnapshots() async throws {
        let model = try await phoneCardListModel()
        try await warmThumbnail(model)
        let phone = NSSize(width: 402, height: 874)
        let pad = NSSize(width: 420, height: 1_000)
        for dark in [false, true] {
            try write(renderView(PhoneHomeView().environment(model).environment(\.phoneLayout, true)
                .frame(width: phone.width, height: phone.height), size: phone, dark: dark),
                "home-cards-iphone-\(dark ? "dark" : "light")")
            // The iPad's list column draws Home over the sidebar's fill.
            try write(renderView(PhoneHomeView(compactCapture: true).environment(model)
                .frame(width: pad.width, height: pad.height).background(Theme.standard.drawerBg.color), size: pad, dark: dark),
                "home-cards-ipad-\(dark ? "dark" : "light")")
        }
    }

    /// Folder lists, All Notes (Mac/iPad and iPhone), search, Home and project Items all draw the one
    /// shared `NoteCard` (counted by `RenderCounter`, Debug only).
    func testEveryNoteListRendersTheSharedNoteCard() async throws {
        let model = try await homeModel()
        let size = NSSize(width: 402, height: 874)
        func cards<V: View>(_ view: V) -> Int {
            let before = RenderCounter.noteCards
            _ = renderView(view.frame(width: size.width, height: size.height), size: size, dark: false)
            return RenderCounter.noteCards - before
        }
        model.selectScope(.folder("Work"))
        XCTAssertGreaterThan(cards(NotesListView().environment(model)), 0, "a folder list (Mac, iPad)")
        XCTAssertGreaterThan(cards(NotesListView().environment(model).environment(\.phoneLayout, true)), 0, "a folder list (iPhone)")
        model.selectScope(.all)
        XCTAssertGreaterThan(cards(NotesListView().environment(model)), 0, "All Notes (Mac, iPad)")
        XCTAssertGreaterThan(cards(NotesListView().environment(model).environment(\.phoneLayout, true)), 0, "All Notes (iPhone)")
        XCTAssertGreaterThan(cards(SearchPanel(initialQuery: "Launch").environment(model)), 0, "search results")
        XCTAssertGreaterThan(cards(PhoneHomeView().environment(model).environment(\.phoneLayout, true)), 0, "Home's Recent")
        let folder = "Projects/Phone Launch"
        let items = model.projectItems(folder)
        XCTAssertFalse(items.isEmpty)
        XCTAssertGreaterThan(cards(ProjectArtifactGrid(folder: folder, items: items, open: { _ in }, columns: .constant(1))
            .environment(model)), 0, "project Items")
    }

    func testPhoneLiveSnapshot() throws {
        let model = AppModel(lock: AppLock(enabled: false))
        let source = "# Launch notes\n\nA rough launch plan that needs one decision and an owner."
        let text = """
        # Launch notes

        The first release should feel like a quiet desk: the source remains on one page while a finished version takes shape beside it.

        ## Decision

        Ship the smallest coherent writing loop, then learn from how it is used.
        """
        let id = DraftStore.liveID(sourcePath: "launch.md")
        let stored = (session: LiveStoredSession(id: id, sourcePath: "launch.md", model: .opus,
                                                 requestStarts: [], updated: Date()), text: text)
        model.live.onText = { value, _, _ in model.draftEditor.load(value, editable: false) }
        model.live.streamProvider = { _ in { _ in AsyncThrowingStream { continuation in
            continuation.yield(text); continuation.finish()
        } } }
        model.live.open(path: "launch.md", note: source, stored: stored)
        spin(0.2)
        XCTAssertFalse(model.live.displayedText.isEmpty)
        let phone = NSSize(width: 402, height: 874)
        try write(renderView(PhoneLiveSnapshot().environment(model).environment(\.phoneLayout, true)
            .frame(width: phone.width, height: phone.height), size: phone, dark: false), "phone-live-light")
    }

    /// The retained fixture's root, a folder list and its richer project screens.
    func testPhoneSnapshots() async throws {
        let model = try await model()
        let phone = NSSize(width: 402, height: 874)
        for dark in [false, true] {
            try write(renderView(SidebarView(phone: true).environment(model).environment(\.phoneLayout, true)
                .frame(width: phone.width, height: phone.height), size: phone, dark: dark),
                "phone-root-\(dark ? "dark" : "light")")
        }
        model.selectScope(.folder(PhoneFixtureLibrary.thinking))
        model.claudeSectionOpen = true
        try write(renderView(NotesListView().environment(model).environment(\.phoneLayout, true).frame(width: phone.width, height: phone.height),
                             size: phone, dark: false), "phone-folder-list-light")
        model.claudeSectionOpen = false
        model.openProject(PhoneFixtureLibrary.project)
        try write(renderView(ProjectColumn(folder: PhoneFixtureLibrary.project).environment(model).environment(\.phoneLayout, true)
            .frame(width: phone.width, height: 1600), size: NSSize(width: phone.width, height: 1600), dark: false), "phone-project-items-light")
        model.openProject("Projects/Pad Launch")
        try write(renderView(ProjectColumn(folder: "Projects/Pad Launch").environment(model).environment(\.phoneLayout, true)
            .frame(width: phone.width, height: 1300), size: NSSize(width: phone.width, height: 1300), dark: false), "phone-project-artifacts-light")
    }

    /// The Mac: All Notes (Pinned once, the note beside it level with the list's title), a
    /// project's artifacts two to a row in a wider list column.
    func testMacSnapshots() async throws {
        let model = try await model()
        model.setDrawer(open: true)
        model.isFocus = false
        model.selectScope(.all)
        model.selectedSheet = PhoneFixtureLibrary.pinnedThoughts
        try await fixture?.until { model.openSheet?.path == PhoneFixtureLibrary.pinnedThoughts }
        try write(renderWindow(model, dark: true), "window-all-notes-dark")
        try write(renderWindow(model, dark: true), "window-note-aligned-dark")
        model.selectScope(.folder(PhoneFixtureLibrary.thinking))
        model.claudeSectionOpen = true
        try write(renderView(NotesListView().environment(model).frame(width: 300, height: 700), size: NSSize(width: 300, height: 700), dark: true),
                  "list-written-by-claude-dark")
        model.claudeSectionOpen = false
        let saved = model.listWidth
        defer { model.listWidth = saved }
        model.listWidth = 400
        model.openProject("Projects/Pad Launch")
        for dark in [false, true] {
            try write(renderWindow(model, dark: dark, size: NSSize(width: 1400, height: 900)), "project-artifacts-\(dark ? "dark" : "light")")
        }
    }

    /// Split confirmation and the virtual project document at both compact and Mac widths.
    func testSplitAndReadAllSnapshots() async throws {
        let previewModel = AppModel(lock: AppLock(enabled: false))
        let source = """
        A note before the sessions.

        ## Sunday, October 12, 2026 — Looking ahead
        [Granola](https://granola.ai/example)

        **What came up**
        A quieter week with room to notice the pattern.

        ## 10.19.26 — Following through
        **Next steps**
        Keep the promise small and specific.
        """
        let plan = try XCTUnwrap(NoteSplitPlan.make(data: Data(source.utf8)))
        previewModel.noteSplitPreview = NoteSplitPreview(sourcePath: "Therapy/master.md", sourceTitle: "Therapy",
                                                         plan: plan, selected: Set(plan.entries.map(\.id)))
        let phone = NSSize(width: 402, height: 874)
        let mac = NSSize(width: 640, height: 700)
        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            try write(renderView(NoteSplitView().environment(previewModel).frame(width: mac.width, height: mac.height),
                                 size: mac, dark: dark), "split-preview-mac-\(suffix)")
            try write(renderView(NoteSplitView().environment(previewModel).environment(\.phoneLayout, true)
                .frame(width: phone.width, height: phone.height), size: phone, dark: dark),
                "split-preview-iphone-\(suffix)")
        }

        let zone = TimeZone(secondsFromGMT: 0)!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
        }
        let sections = [
            ProjectReadAllDocument.Section(path: "october-19.md", title: "Following through", day: "2026-10-19",
                                           date: date(2026, 10, 19), content: "**Next steps**\n\nKeep the promise small and specific."),
            ProjectReadAllDocument.Section(path: "october-12.md", title: "Looking ahead", day: "2026-10-12",
                                           date: date(2026, 10, 12), content: "[Granola](https://granola.ai/example)\n\n**What came up**\n\nA quieter week with room to notice the pattern."),
            ProjectReadAllDocument.Section(path: "september-28.md", title: "Making room", day: "2026-09-28",
                                           date: date(2026, 9, 28), content: "**Reflection**\n\nThere was more choice in the pause than I expected.")
        ]
        let document = ProjectReadAllDocument(sections: sections, months: [
            .init(key: "2026-10", title: "October 2026", firstPath: "october-19.md"),
            .init(key: "2026-09", title: "September 2026", firstPath: "september-28.md")
        ])
        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            try write(renderView(ProjectReadAllView(folder: "Projects/Therapy", document: document).environment(previewModel)
                .frame(width: 900, height: 900), size: NSSize(width: 900, height: 900), dark: dark),
                "read-all-mac-\(suffix)")
            try write(renderView(ProjectReadAllView(folder: "Projects/Therapy", document: document).environment(previewModel)
                .environment(\.phoneLayout, true).frame(width: phone.width, height: phone.height),
                size: phone, dark: dark), "read-all-iphone-\(suffix)")
        }
    }
}

/// The drawer's complete overlay composition, including Home's dimmed remaining edge.
private struct PhoneDrawerSnapshot: View {
    @Environment(\.theme) private var theme

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                PhoneHomeView().disabled(true)
                theme.textPrimary.color.opacity(theme.dimOpacity)
                PhoneLibraryDrawer(onChoose: { _ in }, onClose: {})
                    .frame(width: min(proxy.size.width * theme.drawerPhoneWidthFraction, theme.drawerPhoneMaxWidth))
            }
        }
        .clipped()
    }
}

/// Mac-offscreen rendering of the iPhone Live page; the production iPhone wraps the same pane in
/// a horizontally paging TabView with this Note | Live glass switch.
private struct PhoneLiveSnapshot: View {
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("Note")
                    .foregroundStyle(theme.textMuted.color)
                    .frame(width: 58, height: theme.titleIconSize - 4)
                Text("Live")
                    .foregroundStyle(theme.textPrimary.color)
                    .frame(width: 58, height: theme.titleIconSize - 4)
                    .background(theme.rowHighlight.color, in: Capsule())
            }
            .font(theme.ui(theme.uiSizeSm, .medium))
            .padding(theme.space1)
            .ecGlass(.control, in: Capsule())
            .padding(.vertical, theme.space2)
            LiveVersionPane(phoneStyle: true)
        }
        .background(theme.mainBg.color)
    }
}
