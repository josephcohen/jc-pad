import AppKit
import SwiftUI
import XCTest

/// The project's people: meeting attendees and the people Claude finds (a fake reading model; a
/// name must be in the material), kept in `project.md` under `## People`, shown as chips that
/// filter the list. Also renders `project-synthesis-{light,dark}.png` (the window: list with
/// people and kind chips, the overview with the synthesis).
@MainActor
final class ProjectPeopleTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-project-people-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    func testPeopleLinesReadAndWrite() {
        XCTAssertEqual(ProjectPeople.attendees(inMeeting: "# Standup\n\nOctober 14, 2026 · Ana Ruiz, Ben Ode\n[Open in Granola](x)\n"), ["Ana Ruiz", "Ben Ode"])
        XCTAssertEqual(ProjectPeople.attendees(inMeeting: "# Standup\n\nOctober 14, 2026\n\nNotes."), [])
        XCTAssertEqual(ProjectFile.person(fromLine: "- Ana Ruiz — leads the round"), ProjectPerson(name: "Ana Ruiz", reason: "leads the round"))
        XCTAssertEqual(ProjectFile.person(fromLine: "* Ben: the lawyer"), ProjectPerson(name: "Ben", reason: "the lawyer"))
        XCTAssertEqual(ProjectFile.person(fromLine: "- Carla"), ProjectPerson(name: "Carla", reason: ""))
        var text = "# Deal\n\n## Notes\n- [A](../../a.md)\n"
        text = ProjectFile.settingPeople([ProjectPerson(name: "Ana Ruiz", reason: "leads the round"), ProjectPerson(name: "Ben Ode", reason: "")], in: text)
        XCTAssertEqual(text, "# Deal\n\n## Notes\n- [A](../../a.md)\n\n## People\n- Ana Ruiz — leads the round\n- Ben Ode\n")
        XCTAssertEqual(ProjectFile.people(in: text).map(\.name), ["Ana Ruiz", "Ben Ode"])
        XCTAssertEqual(ProjectFile.parse(text, path: "Projects/Deal/project.md").entries.count, 1, "people are not items")
        // An item added later goes before People.
        let added = ProjectFile.adding(title: "Q3", target: "https://example.com/q3", section: .links, to: text, path: "Projects/Deal/project.md")
        XCTAssertTrue(added.contains("## Links\n- [Q3](https://example.com/q3)\n\n## People"), added)
        XCTAssertEqual(ProjectFile.settingPeople([], in: text), "# Deal\n\n## Notes\n- [A](../../a.md)\n")
        let merged = ProjectPeople.merged([ProjectPerson(name: "Ben Ode", reason: "")],
                                          [ProjectPerson(name: "ben ode", reason: "the lawyer"), ProjectPerson(name: "Ana", reason: "x")])
        XCTAssertEqual(merged, [ProjectPerson(name: "Ben Ode", reason: "the lawyer"), ProjectPerson(name: "Ana", reason: "x")])
        XCTAssertTrue(ProjectPeople.mentions("Spoke with ana today.", person: "Ana Ruiz"))
        XCTAssertFalse(ProjectPeople.mentions("Banana bread.", person: "Ana Ruiz"))
        XCTAssertEqual(ProjectPeople.visible([
            ProjectPerson(name: "Ana Ruiz", reason: "x"),
            ProjectPerson(name: "Eddie Cohen", reason: "owner")
        ]).map(\.name), ["Ana Ruiz"])
    }

    func testAttendeesAndClaudesPeopleLandInProjectMdAndFilter() async throws {
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        let notes = [
            "Work/kickoff.md": "# Kickoff\n\nFirst call. Carla Diaz wants a term sheet by Friday.",
            "Work/numbers.md": "# Numbers\n\nRevenue 10m, growing 40% a year.",
            "Granola/Team/standup.md": "# Standup\n\nOctober 14, 2026 · Ana Ruiz, Ben Ode\n\n## Summary\n\nAna will draft the deck.",
        ]
        for (path, text) in notes {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try ProjectPageTests.writeProject(library, name: "Deal", entries: [("Work/kickoff.md", .notes), ("Work/numbers.md", .notes),
                                                                         ("Granola/Team/standup.md", .meetings)],
                                          description: "Raising the 2026 round.")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let synthesisReply = """
        # Deal · AI Doc

        ## Where it stands

        The round is moving: [Carla Diaz wants a term sheet by Friday](../../Work/kickoff.md), revenue is 10m and growing 40% a year ([Numbers](../../Work/numbers.md)).

        ## What others said

        - Ana will draft the deck ([Standup](../../Granola/Team/standup.md)).

        ## Next decisions

        - Whether to answer Carla before the deck is ready. [missing: the target valuation]

        ## Sources

        - [Kickoff](../../Work/kickoff.md)
        - [Numbers](../../Work/numbers.md)
        - [Standup](../../Granola/Team/standup.md)
        """
        let peopleReply = #"{"people":[{"name":"Carla Diaz","why":"Wants a term sheet by Friday."},{"name":"Zed Unknown","why":"Invented."},{"name":"Ana Ruiz","why":"Drafts the deck."}]}"#
        let ai = LibraryAIController(requestProvider: { role in role == .thinking ? { _, _ in synthesisReply } : { _, _ in peopleReply } },
                                     location: { _ in support.appendingPathComponent("ai/index.json") },
                                     projectSynthesis: ProjectSynthesisController(automatic: false), projectKinds: ProjectKindController(delay: .seconds(60)))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") }, libraryAI: ai,
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in ai.cancel(); ai.projectSynthesis.cancel(); ai.projectKinds.cancel() }
        await model.openLibrary(library, persist: false)
        for _ in 0..<300 where model.snapshot.sheets.count < 3 || model.project(ProjectPageTests.deal) == nil { try await Task.sleep(for: .milliseconds(10)) }
        let deal = ProjectPageTests.deal
        XCTAssertEqual(model.projectAttendees(deal).map(\.name), ["Ana Ruiz", "Ben Ode"])

        model.updateProjectSynthesis(deal)
        await ai.projectSynthesis.finishPending()
        let file = try String(contentsOf: library.appendingPathComponent(ProjectFile.path(folder: deal)), encoding: .utf8)
        XCTAssertTrue(file.hasSuffix("## People\n- Ana Ruiz — In “Standup”\n- Ben Ode — In “Standup”\n- Carla Diaz — Wants a term sheet by Friday.\n"), file)
        XCTAssertFalse(file.contains("Zed"), "a name the material does not hold is dropped")
        XCTAssertEqual(model.project(deal)?.people.count, 3)

        // A chip filters the list to the items mentioning that person.
        model.openProject(deal)
        model.projectPersonFilter = "Carla Diaz"
        XCTAssertEqual(model.filteredProjectItems(deal).map(\.title), ["Kickoff"])
        model.projectPersonFilter = "Ana Ruiz"
        XCTAssertEqual(model.filteredProjectItems(deal).map(\.title), ["Standup"])
        XCTAssertEqual(model.projectMentions(deal)["Granola/Team/standup.md"], ["Ana Ruiz", "Ben Ode"])
        model.projectPersonFilter = nil

        model.selectedSheet = "Work/numbers.md"
        model.openProject(deal)
        for dark in [false, true] {
            let url = try EditorSnapshotTests.write(XCTUnwrap(ProjectSnapshots.window(model, dark: dark)), name: "project-synthesis-\(dark ? "dark" : "light")")
            print("snapshot: \(url.path)")
        }
        // The iPhone's list: the box with the big mic, the synthesis under it, the chips.
        let phone = try XCTUnwrap(ProjectSnapshots.view(ProjectColumn(folder: deal).environment(model),
                                                        size: NSSize(width: 393, height: 1_100), dark: false))
        let phoneURL = try EditorSnapshotTests.write(phone, name: "phone-project-synthesis-light")
        print("snapshot: \(phoneURL.path)")
    }
}

/// Offscreen renders of a whole window (1280×800, solid glass) for the project snapshots.
@MainActor
enum ProjectSnapshots {
    static func window(_ model: AppModel, dark: Bool, size: NSSize = NSSize(width: 1280, height: 800)) -> Data? {
        let controller = NSHostingController(rootView: ContentView().environment(model).environment(\.theme, .standard).environment(\.solidGlass, true)
            .environment(\.snapshotBackToNoteVisible, true)
            .environment(\.lockAutoPrompt, false))
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.appearance = appearance
        window.contentViewController = controller
        window.setContentSize(size)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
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

    /// One view at `size` over the list column's fill.
    static func view<V: View>(_ view: V, size: NSSize, dark: Bool) -> Data? {
        let host = NSHostingView(rootView: view.background(Theme.standard.drawerBg.color).environment(\.theme, .standard).environment(\.solidGlass, true))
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
}
