import AppKit
import SwiftUI
import XCTest

/// Project tags: deterministic provenance, one project-batched Claude classification cached by
/// fingerprint, writer overrides, the vocabulary cap, filtering and kind derivation.
@MainActor
final class ProjectTagTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-project-tags-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    func testProvenanceTagsAndKindDerivation() {
        XCTAssertEqual(ProjectTags.source(type: .voice, target: "voice.md", claudeWritten: false, content: "Mine."), "Voice note")
        XCTAssertEqual(ProjectTags.source(type: .meeting, target: "Granola/m.md", claudeWritten: false,
                                          content: "AI summary of this transcript.\n\nWe agreed."), "Granola")
        XCTAssertEqual(ProjectTags.source(type: .claudeCode, target: "Projects/D/Claude Code/findings.md",
                                          claudeWritten: false, content: ""), "Claude Code")
        XCTAssertEqual(ProjectTags.source(type: .link, target: "https://notes.granola.ai/x", claudeWritten: false,
                                          content: ""), "Granola")
        XCTAssertEqual(ProjectTags.source(type: .note, target: "memo.md", claudeWritten: true, content: "Mine."), "AI recap")
        XCTAssertEqual(ProjectTags.source(type: .note, target: "memo.md", claudeWritten: false,
                                          content: "# Memo\n\nAI summary of this transcript.\n\nA recap."), "AI recap")
        XCTAssertEqual(ProjectTags.source(type: .note, target: "thoughts.md", claudeWritten: false, content: "Mine."), "Raw thoughts")
        XCTAssertEqual(ProjectTags.source(type: .file, target: "Projects/D/report.PDF", claudeWritten: false, content: ""), "PDF")
        XCTAssertEqual(ProjectTags.source(type: .file, target: "Projects/D/model.xlsx", claudeWritten: false, content: ""), "Spreadsheet")
        XCTAssertEqual(ProjectTags.source(type: .file, target: "Projects/D/photo.png", claudeWritten: false, content: ""), "Image")
        XCTAssertEqual(ProjectTags.source(type: .file, target: "Projects/D/archive.zip", claudeWritten: false, content: ""), "File")
        XCTAssertEqual(ProjectTags.source(type: .passage, target: "Journal.md#2026-10-18", claudeWritten: false, content: ""), "Journal")

        XCTAssertEqual(ProjectTags.resolved(override: nil, source: "AI recap",
                                            content: ["Raw thoughts", "Questions", "AI recap", "Memo"]),
                       ["AI recap", "Questions", "Memo"], "one source plus content tags")
        XCTAssertEqual(ProjectTags.resolved(override: ["Raw thoughts", "AI recap", "Questions"], source: "Raw thoughts",
                                            content: ["Memo"]),
                       ["Raw thoughts", "Questions"], "a writer override cannot restore two source tags")

        XCTAssertEqual(ProjectKind.derived(from: ["Granola"], fallback: .thinking), .conversations)
        XCTAssertEqual(ProjectKind.derived(from: ["Market data"], fallback: .thinking), .data)
        XCTAssertEqual(ProjectKind.derived(from: ["PDF"], fallback: .thinking), .research)
        XCTAssertEqual(ProjectKind.derived(from: ["AI recap"], fallback: .thinking), .drafts)
        XCTAssertEqual(ProjectKind.derived(from: ["Raw thoughts"], fallback: .research), .thinking)
    }

    func testClaudeTagsReuseVocabularyAndRespectTwelveTagCap() throws {
        let candidate = ProjectTagEngine.Candidate(target: "a.md", type: "note", title: "A", excerpt: "Questions about the plan")
        let vocabulary = ["Raw thoughts", "Plan"] + (1...10).map { "Custom \($0)" }
        let project = ProjectTagEngine.Project(folder: "Projects/Deal", vocabulary: vocabulary, items: [candidate])
        let input = ProjectTagEngine.input(project)
        XCTAssertTrue(input.contains("Reuse these project tags"))
        XCTAssertTrue(input.contains("Raw thoughts"))
        let parsed = try ProjectTagEngine.parse(#"{"items":[{"id":"1","tags":["Plan","Thirteenth","plan","Questions"]}]}"#,
                                                project: project)
        XCTAssertEqual(parsed["a.md"], ["Plan"], "a full vocabulary rejects new tags and deduplicates")
    }

    func testOneRequestPerProjectCachesFingerprintsAndSkipsWriterOverridesAndNoKey() async throws {
        let url = root.appendingPathComponent("projects/tags.json")
        let a = ProjectTagEngine.Candidate(target: "a.md", type: "note", title: "A", excerpt: "raw")
        let b = ProjectTagEngine.Candidate(target: "b.md", type: "note", title: "B", excerpt: "questions")
        var projects = [ProjectTagEngine.Project(folder: "Projects/Deal", vocabulary: ["Raw thoughts"], items: [a, b])]
        var inputs: [String] = []
        let controller = ProjectTagController(delay: .milliseconds(5))
        controller.projects = { _ in projects }
        controller.configure(request: {
            { _, input, _ in
                inputs.append(input)
                return #"{"items":[{"id":"1","tags":["Raw thoughts"]},{"id":"2","tags":["Questions"]}]}"#
            }
        }, allowed: { true })
        controller.load(url)
        controller.materialChanged()
        await controller.finishPending()
        XCTAssertEqual(controller.requests, 1, "the two changed items share one request")
        XCTAssertEqual(controller.tags(folder: "Projects/Deal", target: "a.md"), ["Raw thoughts"])
        XCTAssertEqual(controller.tags(folder: "Projects/Deal", target: "b.md"), ["Questions"])
        XCTAssertEqual(ProjectTagState.load(url).projects["Projects/Deal"]?["a.md"]?.fingerprint, a.fingerprint)

        controller.materialChanged()
        await controller.finishPending()
        XCTAssertEqual(controller.requests, 1, "unchanged fingerprints use tags.json")

        projects[0].items = [ProjectTagEngine.Candidate(target: "b.md", type: "note", title: "B", excerpt: "changed")]
        controller.materialChanged()
        await controller.finishPending()
        XCTAssertEqual(controller.requests, 2, "the candidate list omits a writer-overridden item, so it is never retagged")
        XCTAssertEqual(inputs.count, 2)

        let noKey = ProjectTagController(delay: .milliseconds(1))
        noKey.projects = { _ in projects }
        noKey.configure(request: { nil }, allowed: { true })
        noKey.load(root.appendingPathComponent("none/tags.json"))
        noKey.materialChanged()
        await noKey.finishPending()
        XCTAssertEqual(noKey.requests, 0, "no key means no request")
    }

    func testCountsSortMostUsedFirstAndFilterByTag() {
        var a = ProjectItem(type: .note, title: "A", target: "a.md", subtitle: "")
        var b = ProjectItem(type: .note, title: "B", target: "b.md", subtitle: "")
        var c = ProjectItem(type: .note, title: "C", target: "c.md", subtitle: "")
        a.tags = ["Raw thoughts", "Questions"]
        b.tags = ["Raw thoughts"]
        c.tags = ["Memo"]
        XCTAssertEqual(ProjectTags.counts([a, b, c]).map(\.tag), ["Raw thoughts", "Questions", "Memo"])
        XCTAssertEqual(ProjectTags.counts([a, b, c]).map(\.count), [2, 1, 1])
        XCTAssertEqual(ProjectTags.filtered([a, b, c], tag: "Questions").map(\.title), ["A"])
    }

    func testDominantSourceProducesExclusiveFilterChipCounts() {
        var human = ProjectItem(type: .note, title: "Human", target: "human.md", subtitle: "")
        human.tags = ProjectTags.resolved(override: nil, source: "Raw thoughts", content: ["AI recap", "Questions"])
        var recap = ProjectItem(type: .note, title: "Recap", target: "recap.md", subtitle: "")
        recap.tags = ProjectTags.resolved(override: nil, source: "AI recap", content: ["Raw thoughts", "Memo"])
        let counts = ProjectTags.counts([human, recap])
        XCTAssertEqual(counts, [.init(tag: "Raw thoughts", count: 1), .init(tag: "Questions", count: 1),
                                .init(tag: "AI recap", count: 1), .init(tag: "Memo", count: 1)])
        XCTAssertEqual(ProjectTags.filtered([human, recap], tag: "Raw thoughts").map(\.title), ["Human"])
        XCTAssertEqual(ProjectTags.filtered([human, recap], tag: "AI recap").map(\.title), ["Recap"])
    }

    func testProjectTagSnapshots() async throws {
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        let notes = [
            "Thoughts.md": "# IM 2026 EC Thoughts\n\nWe're not seeing success in two domains. These are the raw thoughts.",
            "Gemini.md": "# Gemini Memo\n\n1. Where We Are. A polished AI-generated recap of the strategy.",
            "Granola/meeting.md": "# Partnership concerns and funding\n\n## 2026-10-18\n\n**Attendees:** Joe, Ben\n\nA transcript of the meeting.",
            "Voice.md": "# Business pivot thoughts\n\nI think the company needs to choose a clearer direction.",
        ]
        for (path, text) in notes {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let folder = "Projects/IM 2026 Thinking", path = ProjectFile.path(folder: folder)
        var text = ProjectFile.initial(name: "IM 2026 Thinking")
        for (title, target, section, tags) in [
            ("IM: Questions and Scenarios (Oct 18)", "Thoughts.md", ProjectFile.Section.notes, ["Raw thoughts", "Questions"]),
            ("Gemini Memo", "Gemini.md", .notes, ["AI recap", "Memo"]),
            ("Partnership concerns and funding", "Granola/meeting.md", .meetings, ["Granola", "Transcript"]),
            ("Business pivot thoughts", "Voice.md", .notes, ["Voice note", "Raw thoughts"]),
        ] {
            text = ProjectFile.adding(title: title, target: target, section: section, to: text, path: path)
            text = ProjectFile.settingTags(tags, target: target, in: text, path: path)
        }
        let projectURL = library.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: projectURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: projectURL)

        let ai = LibraryAIController(requestProvider: { _ in nil }, location: { _ in support.appendingPathComponent("ai/index.json") },
                                     projectSynthesis: ProjectSynthesisController(automatic: false))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") }, libraryAI: ai,
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude.json") }, draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in ai.cancel() }
        await model.openLibrary(library, persist: false)
        for _ in 0..<300 where model.project(folder) == nil || model.snapshot.sheets.count < notes.count {
            try await Task.sleep(for: .milliseconds(10))
        }
        model.openProject(folder)
        let mac = ProjectColumn(folder: folder).environment(model)
        let macURL = try EditorSnapshotTests.write(XCTUnwrap(render(mac, size: NSSize(width: 400, height: 780), dark: true)),
                                                   name: "project-tags-dark")
        print("snapshot: \(macURL.path)")
        let phone = ProjectColumn(folder: folder).environment(model).environment(\.phoneLayout, true)
        let phoneURL = try EditorSnapshotTests.write(XCTUnwrap(render(phone, size: NSSize(width: 390, height: 844), dark: false)),
                                                     name: "phone-project-tags-light")
        print("snapshot: \(phoneURL.path)")
    }

    private func render<V: View>(_ view: V, size: NSSize, dark: Bool) -> Data? {
        let host = NSHostingView(rootView: view.background(Theme.standard.drawerBg.color).environment(\.theme, .standard).environment(\.solidGlass, true))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.appearance = appearance; window.contentView = host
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
