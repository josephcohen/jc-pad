import AppKit
import SwiftUI
import XCTest

/// Item kinds (Thinking · Conversations · Research · Data · Drafts): the defaults by type,
/// Claude's classification (a fake reading model; cached per item fingerprint), the writer's
/// choice kept in `project.md` as the item's section, and the list's filter chips.
@MainActor
final class ProjectKindTests: XCTestCase {
    private var root: URL!
    private let path = "Projects/Deal/project.md"

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-project-kinds-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    func testTheDefaultKindsByType() {
        XCTAssertEqual(ProjectKind.default(type: .note, target: "a.md", claudeWritten: false), .thinking)
        XCTAssertEqual(ProjectKind.default(type: .voice, target: "a.md", claudeWritten: false), .thinking)
        XCTAssertEqual(ProjectKind.default(type: .passage, target: "J.md#2026-10-16", claudeWritten: false), .thinking)
        XCTAssertEqual(ProjectKind.default(type: .meeting, target: "Granola/a.md", claudeWritten: false), .conversations)
        XCTAssertEqual(ProjectKind.default(type: .link, target: "https://x.com", claudeWritten: false), .research)
        XCTAssertEqual(ProjectKind.default(type: .file, target: "Projects/D/report.pdf", claudeWritten: false), .research)
        XCTAssertEqual(ProjectKind.default(type: .file, target: "Projects/D/market.CSV", claudeWritten: false), .data)
        XCTAssertEqual(ProjectKind.default(type: .note, target: "memo.md", claudeWritten: true), .drafts)
    }

    func testTheWritersKindIsTheItemsSectionInProjectMd() {
        var text = ProjectFile.initial(name: "Deal")
        text = ProjectFile.adding(title: "Numbers", target: "Work/numbers.md", section: .notes, to: text, path: path)
        text = ProjectFile.adding(title: "Q3", target: "https://example.com/q3", section: .links, to: text, path: path)
        text = ProjectFile.describing(target: "https://example.com/q3", detail: "Revenue grew 12%.\nMargins held.", in: text, path: path)
        text += "\n## People\n- Ana Ruiz — the buyer\n"
        text = ProjectFile.settingKind(.data, target: "Work/numbers.md", in: text, path: path)
        text = ProjectFile.settingKind(.research, target: "https://example.com/q3", in: text, path: path)
        XCTAssertEqual(text, """
        # Deal

        ## Research
        - [Q3](https://example.com/q3)
          Revenue grew 12%. Margins held.

        ## Data
        - [Numbers](../../Work/numbers.md)

        ## People
        - Ana Ruiz — the buyer

        """, "each entry under its kind's section, its description with it, before People; emptied sections go")
        let parsed = ProjectFile.parse(text, path: path)
        XCTAssertEqual(parsed.entries.map(\.kindOverride), [.research, .data])
        XCTAssertEqual(parsed.entries.map(\.type), [.link, .note])
        XCTAssertEqual(parsed.entries.first?.detail, "Revenue grew 12%. Margins held.")
        // Automatic: back under its section by type.
        let back = ProjectFile.settingKind(nil, target: "Work/numbers.md", in: text, path: path)
        XCTAssertTrue(back.contains("## Notes\n- [Numbers](../../Work/numbers.md)\n"), back)
        XCTAssertFalse(back.contains("## Data"))
        XCTAssertNil(ProjectFile.parse(back, path: path).entries.first { $0.target == "Work/numbers.md" }?.kindOverride)
        // Removing an entry takes its description line too.
        let removed = ProjectFile.removing(target: "https://example.com/q3", from: text, path: path)
        XCTAssertFalse(removed.contains("Revenue grew"))
    }

    func testClaudesKindsTheWritersChoiceAndTheChips() async throws {
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        for (path, text) in ["Work/kickoff.md": "# Kickoff\n\nFirst call with the buyer.", "Work/numbers.md": "# Numbers\n\n| Q | Rev |\n| 1 | 10 |",
                             "memo.md": "# Memo\n\nClaude's memo."] {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try ProjectPageTests.writeProject(library, name: "Deal", entries: [("Work/kickoff.md", .notes), ("Work/numbers.md", .notes),
                                                                         ("memo.md", .notes), ("https://example.com/report", .links)])
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try Data(#"{"paths":["memo.md"]}"#.utf8).write(to: support.appendingPathComponent("claude-notes.json"))
        final class Inputs { var all: [String] = []; var canReply = false }
        let inputs = Inputs()
        // Claude reads the kickoff as a conversation and the numbers as data (ids follow the items sent).
        let request: AIRequest = { _, input in
            // Library loading may outlast the debounce on a busy Mac. Keep the reply pending
            // until the test has actually observed the pre-response default.
            while !inputs.canReply { try await Task.sleep(for: .milliseconds(10)) }
            inputs.all.append(input)
            var items: [String] = []
            for (index, line) in input.components(separatedBy: "<item ").dropFirst().enumerated() {
                let kind = line.contains("Kickoff") ? "conversations" : line.contains("Numbers") ? "data" : "drafts"
                items.append(#"{"id":"\#(index + 1)","kind":"\#(kind)"}"#)
            }
            return #"{"items":[\#(items.joined(separator: ","))]}"#
        }
        let kinds = ProjectKindController(delay: .milliseconds(20))
        let ai = LibraryAIController(requestProvider: { role in role == .reading ? request : nil },
                                     location: { _ in support.appendingPathComponent("ai/index.json") },
                                     projectSynthesis: ProjectSynthesisController(automatic: false), projectKinds: kinds)
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") }, libraryAI: ai,
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in ai.cancel(); kinds.cancel() }
        await model.openLibrary(library, persist: false)
        for _ in 0..<300 where model.snapshot.sheets.count < 3 || model.project(ProjectPageTests.deal) == nil { try await Task.sleep(for: .milliseconds(10)) }
        let deal = ProjectPageTests.deal
        func kind(_ title: String) -> ProjectKind? { model.projectItems(deal).first { $0.title == title }?.kind }
        XCTAssertEqual(kind("Kickoff"), .thinking, "the default until Claude answers")
        inputs.canReply = true

        for _ in 0..<300 where kinds.requests == 0 || kind("Kickoff") == .thinking { try await Task.sleep(for: .milliseconds(10)) }
        await kinds.finishPending()
        XCTAssertEqual(kinds.requests, 1, "one request for the project")
        XCTAssertEqual(kind("Kickoff"), .conversations, "Claude's kind")
        XCTAssertEqual(kind("Numbers"), .data)
        XCTAssertEqual(kind("example.com/report"), .research, "an answer outside the four kinds is dropped: the default stays")
        XCTAssertEqual(kind("Memo"), .drafts)
        let sent = try XCTUnwrap(inputs.all.first)
        XCTAssertFalse(sent.contains("Claude's memo"), "Claude's notes are never classified")
        XCTAssertTrue(sent.contains("First call with the buyer."))
        let saved = try XCTUnwrap(ai.projectsDirectory?.appendingPathComponent(ProjectKindState.fileName))
        XCTAssertEqual(ProjectKindState.load(saved).items["Work/kickoff.md"]?.kind, .conversations, "cached outside the notes")

        // Nothing changed: nothing is asked again.
        kinds.materialChanged()
        await kinds.finishPending()
        XCTAssertEqual(kinds.requests, 1)

        // The writer's choice wins, lives in project.md, and is never sent to Claude.
        model.setProjectItemKind(folder: deal, target: "Work/kickoff.md", kind: .thinking)
        let file = try String(contentsOf: library.appendingPathComponent(ProjectFile.path(folder: deal)), encoding: .utf8)
        XCTAssertTrue(file.contains("## Thinking\n- [Kickoff](../../Work/kickoff.md)"), file)
        XCTAssertEqual(kind("Kickoff"), .thinking)
        XCTAssertTrue(model.projectItems(deal).first { $0.title == "Kickoff" }?.kindChosen == true)
        XCTAssertFalse(model.projectKindCandidates().flatMap { $0 }.contains { $0.target == "Work/kickoff.md" })

        // The filter chips: counts per kind, and the list under one.
        let counts = ProjectItems.counts(model.projectItems(deal))
        XCTAssertEqual(counts[nil], 4)
        XCTAssertEqual(counts[.data], 1)
        XCTAssertEqual(counts[.conversations] ?? 0, 0)
        model.openProject(deal)
        model.projectKindFilter = .data
        XCTAssertEqual(model.filteredProjectItems(deal).map(\.title), ["Numbers"])
        model.openProject("Projects/Other")
        model.openProject(deal)
        XCTAssertNil(model.projectKindFilter, "another project shows All")
        model.projectKindFilter = nil

        for dark in [true] {
            let url = try EditorSnapshotTests.write(XCTUnwrap(render(ProjectColumn(folder: deal).environment(model),
                                                                     size: NSSize(width: Theme.standard.listWidth, height: 640), dark: dark)),
                                                    name: "project-items-chips-dark")
            print("snapshot: \(url.path)")
        }
        model.projectKindFilter = nil
    }

    private func render<V: View>(_ view: V, size: NSSize, dark: Bool) -> Data? {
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
