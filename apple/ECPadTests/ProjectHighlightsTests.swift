import AppKit
import SwiftUI
import XCTest

/// A project's Highlights (2026-11-12): the store's highlights grouped by the project's items in
/// their order (notes, Claude Code notes, journal passages, a PDF saved into the project, a book),
/// counts, items in two projects, orphans; the row and page; and the AI Doc, the one request that
/// reads highlights: this project's only, newest first, capped, stale without a request. Temp
/// libraries; a fake thinking model (no network).
@MainActor
final class ProjectHighlightsTests: XCTestCase {
    private var roots: [URL] = []
    private var windows: [NSWindow] = []
    private let day = Date(timeIntervalSince1970: 1_794_400_000)

    override func tearDown() {
        for window in windows { window.close() }
        windows = []
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots = []
        super.tearDown()
    }

    private func highlight(_ quote: String, note: String?, package: String = "note-x", created: Date? = nil,
                           bookPath: String? = nil) -> Highlight {
        var value = Highlight(id: Highlight.makeID(packageID: package, page: 0, quote: quote), packageID: package, notePath: note,
                              documentTitle: note == nil ? "Doc" : nil, page: 0, paragraphLabel: nil, paragraphID: nil,
                              quote: quote, created: created ?? day)
        if let bookPath { value.bookID = "b1"; value.bookPath = bookPath; value.notePath = nil }
        return value
    }

    // MARK: Pure

    func testGroupsFollowTheProjectsItemsAndTheirOrder() {
        let items = [
            ProjectItem(type: .note, title: "Kickoff", target: "Work/kickoff.md", subtitle: ""),
            ProjectItem(type: .claudeCode, title: "Olto", target: "Projects/P/Claude Code/olto.md", subtitle: ""),
            ProjectItem(type: .passage, title: "Oct 16", target: "Journal.md#2026-10-16", subtitle: ""),
            ProjectItem(type: .file, title: "report.pdf", target: "Projects/P/report.pdf", subtitle: ""),
            ProjectItem(type: .file, title: "Mill.epub", target: "Projects/P/Mill.epub", subtitle: ""),
            ProjectItem(type: .note, title: "Gone", target: "Work/gone.md", subtitle: "", state: .inTrash),
            ProjectItem(type: .link, title: "Site", target: "https://example.com", subtitle: ""),
        ]
        let journal = "# Journal\n\n## 2026-10-16\n\nThe board wants a plan.\n\n## 2026-10-17\n\nA quiet day off.\n"
        let all = [
            highlight("Olto margin holds", note: "Projects/P/Claude Code/olto.md", created: day.addingTimeInterval(30)),
            highlight("The buyer set the terms", note: "Work/kickoff.md"),
            highlight("The board wants a plan", note: "Journal.md"),
            highlight("A quiet day off", note: "Journal.md"),
            highlight("Page one", note: nil, package: "pdf-1"),
            highlight("Chapter words", note: nil, package: "book-b1", bookPath: "Projects/P/Mill.epub"),
            highlight("Trashed words", note: "Work/gone.md"),
            highlight("Elsewhere", note: "Work/other.md"),
        ]
        let groups = ProjectHighlights.groups(items: items, highlights: all, savedPDFs: ["pdf-1": "Projects/P/report.pdf"],
                                              noteText: { $0 == "Journal.md" ? journal : nil })
        XCTAssertEqual(groups.map(\.item.title), ["Kickoff", "Olto", "Oct 16", "report.pdf", "Mill.epub"], "the project's order")
        XCTAssertEqual(groups.map { $0.highlights.map(\.quote) }, [["The buyer set the terms"], ["Olto margin holds"],
                                                                 ["The board wants a plan"], ["Page one"], ["Chapter words"]])
        XCTAssertEqual(ProjectHighlights.count(groups), 5, "a trashed item, another note, a link: none")
        XCTAssertTrue(ProjectHighlights.groups(items: items, highlights: [], savedPDFs: [:], noteText: { _ in nil }).isEmpty)
    }

    func testTheRailListsHighlightsAfterTheDocsAndSelectsItsPage() {
        let items = [ProjectItem(type: .note, title: "Kickoff", target: "Work/kickoff.md", subtitle: "")]
        let columns = ProjectRail.Columns(hidden: true, listColumn: true)
        let rail = ProjectRail.make(columns: columns, folder: "Projects/P", name: "P", myDocPath: "Projects/P/My Doc.md", showsAIDoc: true,
                                    showsHighlights: true, highlights: 3, items: items, openNote: "Projects/P/Highlights.md", preview: nil)
        XCTAssertEqual(rail?.rows.map(\.title), ["My Doc", "AI Doc", "Highlights", "Kickoff"])
        XCTAssertEqual(rail?.rows[2].state, "3", "its count, muted")
        XCTAssertEqual(rail?.selectedID, "highlights", "the page open in the editor")
        XCTAssertNil(ProjectRail.Row.highlights(0).state, "a pasted-only Highlights doc shows no 0 badge")
        let none = ProjectRail.make(columns: columns, folder: "Projects/P", name: "P", myDocPath: nil, showsAIDoc: false,
                                    items: items, openNote: "Work/kickoff.md", preview: nil)
        XCTAssertEqual(none?.rows.map(\.title), ["Kickoff"], "no row without a highlight")
    }

    // MARK: The AI Doc request (pure)

    func testTheRequestCarriesTheHighlightsNewestFirstCappedAndFramed() {
        let highlights = (0..<45).map { index in
            ProjectSynthesisHighlight(quote: "Passage \(index)", title: "Kickoff", link: "../../Work/kickoff.md", type: "note",
                                      date: day.addingTimeInterval(Double(-index) * 60))
        }
        let input = ProjectSynthesisEngine.input(name: "Deal", description: "", status: nil, people: [], items: [],
                                                 highlights: highlights, today: day)
        XCTAssertTrue(input.contains("Passages the owner highlighted in this project's material (the newest 40 of 45)"), input)
        XCTAssertTrue(input.contains("never present one as the owner's written position, which is My Doc"))
        XCTAssertTrue(input.contains(#"<highlight n="1" source="Kickoff" link="../../Work/kickoff.md" type="note" date="2026-11-11">\#nPassage 0\#n</highlight>"#), input)
        XCTAssertTrue(input.contains("Passage 39"))
        XCTAssertFalse(input.contains("Passage 40"), "the cap")
        XCTAssertNil(ProjectSynthesisEngine.highlightsBlock([]))
        XCTAssertFalse(ProjectSynthesisEngine.input(name: "Deal", description: "", status: nil, people: [], items: [], today: day)
            .contains("<highlights>"), "none: no block")
        let long = ProjectSynthesisHighlight(quote: String(repeating: "x", count: 900), title: "T", link: "t.md", type: "note", date: day)
        XCTAssertTrue(ProjectSynthesisEngine.highlightsBlock([long])!.contains(String(repeating: "x", count: 600) + ProjectSynthesisEngine.clipMarker))
        XCTAssertTrue(AIPrompts.synthesisRules.contains("A <highlights> block"))
        // No highlights: the fingerprint is the one saved before this build, so no AI Doc goes stale by itself.
        let item = ProjectSynthesisItem(title: "A", link: "a.md", kind: "Thinking", type: "note", date: nil, text: "x")
        XCTAssertEqual(ProjectSynthesisEngine.fingerprint([item], name: "Deal", description: "", highlights: []),
                       ProjectSynthesisEngine.fingerprint([item], name: "Deal", description: ""))
        XCTAssertNotEqual(ProjectSynthesisEngine.fingerprint([item], name: "Deal", description: "", highlights: [highlights[0]]),
                          ProjectSynthesisEngine.fingerprint([item], name: "Deal", description: ""))
    }

    // MARK: Through the model

    /// Two projects share a note; each page and AI Doc has its own items' highlights, a note in
    /// both reaches both, and the AI Doc request (sent once, by Update) has this project's only.
    /// A highlight alone marks the AI Doc stale and sends nothing.
    func testEachProjectSeesItsOwnItemsHighlightsAndOnlyItsAIDocReadsThem() async throws {
        let f = try await fixture()
        let model = f.model
        func mark(_ path: String, _ words: String) async throws {
            model.openNote(path)
            try await until { model.openSheet?.path == path }
            model.editor.selection = (model.editor.text as NSString).range(of: words)
            model.highlightSelection()
            await model.highlights.waitForWrites()
        }
        try await mark("Work/shared.md", "both projects read this")
        try await mark("Work/deal-only.md", "only the deal")
        try await mark("Work/other-only.md", "only the other")
        let deal = "Projects/Deal", other = "Projects/Other"
        XCTAssertEqual(model.projectHighlightCount(deal), 2)
        XCTAssertEqual(model.projectHighlightCount(other), 2)
        XCTAssertEqual(model.projectHighlightGroups(deal).map(\.item.target),
                       model.projectListedItems(deal, hidesTrashed: true).map(\.target).filter { ["Work/shared.md", "Work/deal-only.md"].contains($0) },
                       "in the project's own order")
        let dealQuotes = model.projectSynthesisHighlights(deal).map(\.quote)
        XCTAssertEqual(Set(dealQuotes), ["both projects read this", "only the deal"])
        XCTAssertFalse(dealQuotes.contains("only the other"), "another project's item never reaches this AI Doc")
        XCTAssertEqual(model.projectSynthesisHighlights(deal).first { $0.quote == "only the deal" }?.link, "../../Work/deal-only.md",
                       "cited by its item's link")

        // Stale without a request.
        XCTAssertTrue(f.ai.projectSynthesis.isStale(deal))
        await f.ai.projectSynthesis.finishPending()
        XCTAssertEqual(f.fake.requests.count, 0, "a highlight never sends a request by itself")
        f.ai.projectSynthesis.update(deal)
        await f.ai.projectSynthesis.finishPending()
        XCTAssertEqual(f.fake.requests.count, 1)
        let sent = try XCTUnwrap(f.fake.requests.first)
        XCTAssertTrue(sent.input.contains("\nboth projects read this\n</highlight>"))
        XCTAssertTrue(sent.input.contains("\nonly the deal\n</highlight>"))
        XCTAssertFalse(sent.input.contains("only the other\n</highlight>"))
        XCTAssertTrue(sent.system.contains("A <highlights> block"))
        XCTAssertFalse(f.ai.projectSynthesis.isStale(deal))
        // Removing one makes it stale again, still without a request.
        let shared = try XCTUnwrap(model.highlights.items.first { $0.quote == "only the deal" })
        model.removeHighlight(shared)
        XCTAssertTrue(f.ai.projectSynthesis.isStale(deal))
        await f.ai.projectSynthesis.finishPending()
        XCTAssertEqual(f.fake.requests.count, 1)

        // The project's other AI-backed readers carry no highlight framing: the box and Draft read notes only.
        let material = try XCTUnwrap(model.projectMaterial(deal))
        XCTAssertFalse(material.notes.contains { $0.text.contains("<highlight") })

        // The page: opened in the note editor, nothing to highlight on it.
        model.openProject(deal)
        model.openProjectHighlightsPage(deal)
        try await until { model.openSheet?.path == "Projects/Deal/Highlights.md" }
        XCTAssertEqual(model.sidebarSelection, .scope(.project(deal)), "the project stays selected")
        model.editor.selection = NSRange(location: 0, length: 5)
        XCTAssertEqual(model.selectionHighlightAction, .none, "highlighting is not offered on the Highlights page")
        let one = try XCTUnwrap(model.projectHighlightGroups(deal).first?.highlights.first)
        model.openHighlight(one)
        try await until { model.openSheet?.path == one.notePath && model.detailPage == nil }
        XCTAssertEqual(model.editor.noteHighlights[one.id].map { (model.editor.text as NSString).substring(with: $0) }, one.quote)
    }

    /// Opening Highlights on a fresh project with zero highlights creates `Highlights.md`, accepts
    /// pasted/typed text (staying out of `sheets`), and auto-appends later highlights without
    /// touching the pasted text — including live while open beside a note.
    func testHighlightsOpensEmptyAcceptsPasteAndLiveAppendsBeside() async throws {
        let f = try await fixture()
        let model = f.model
        let deal = "Projects/Deal"
        let highlightsPath = ProjectHighlightsPage.path(deal)
        XCTAssertNil(model.projectHighlightsPage(deal), "no file on disk before first open or highlight")

        // 1. Open directly with zero highlights, paste text, and verify it saves into projectDocuments only.
        model.openProject(deal)
        model.openProjectHighlightsPage(deal)
        try await until { model.openSheet?.path == highlightsPath }
        XCTAssertEqual(model.editor.text, "# Deal · Highlights\n")
        model.editor.textView?.insertText("\nPasted insight from an email.\n", replacementRange: NSRange(location: (model.editor.text as NSString).length, length: 0))
        model.flushSave()
        XCTAssertNotNil(model.projectHighlightsPage(deal))
        XCTAssertFalse(model.snapshot.sheets.contains { $0.path == highlightsPath }, "Highlights.md stays out of library sheets")
        XCTAssertTrue(model.projectHighlightsPage(deal)?.content.contains("Pasted insight from an email.") == true)

        // 2. Open a project item on the left and Highlights beside it; paste more, then highlight on the left.
        let besideScroll = model.besideEditor.makeScrollView()
        let besideWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.borderless], backing: .buffered, defer: false)
        besideWindow.isReleasedWhenClosed = false
        besideScroll.frame = besideWindow.contentLayoutRect
        besideWindow.contentView = besideScroll
        windows.append(besideWindow)

        model.openNote("Work/deal-only.md")
        try await until { model.openSheet?.path == "Work/deal-only.md" }
        model.openProjectHighlightsPageBeside(deal)
        XCTAssertEqual(model.besidePath, highlightsPath)
        XCTAssertEqual(model.besideTitle, "Deal · Highlights")
        XCTAssertTrue(model.besideEditor.isEditable)

        model.besideEditor.textView?.insertText("\nSecond pasted note while beside.\n",
                                               replacementRange: NSRange(location: (model.besideEditor.text as NSString).length, length: 0))
        model.flushBesideSave()
        XCTAssertFalse(model.snapshot.sheets.contains { $0.path == highlightsPath }, "beside save keeps Highlights.md in projectDocuments")

        model.editor.selection = (model.editor.text as NSString).range(of: "only the deal")
        model.highlightSelection()
        await model.highlights.waitForWrites()
        try await until { model.besideEditor.text.contains("only the deal") }
        XCTAssertTrue(model.besideEditor.text.contains("Pasted insight from an email."), "earlier paste survives")
        XCTAssertTrue(model.besideEditor.text.contains("Second pasted note while beside."), "beside paste survives")
        XCTAssertTrue(model.besideEditor.text.contains("> [!excerpt]\n> only the deal\n"), "new highlight live-appends as excerpt box")
        XCTAssertEqual(model.projectHighlightsPageNotes(deal), "Pasted insight from an email.\n\nSecond pasted note while beside.")
    }

    /// Offscreen snapshots of `ProjectMasterDocCards` with the always-visible Highlights row (empty
    /// and populated, light and dark, Mac column width and phone width).
    func testProjectMasterDocCardsWithHighlightsSnapshots() async throws {
        let f = try await fixture()
        let model = f.model
        let deal = "Projects/Deal"
        try ProjectPageTests.writeProject(roots[0].appendingPathComponent("library"), name: "Deal",
                                          entries: [("Work/shared.md", .notes), ("Work/deal-only.md", .notes)])
        await model.refresh()

        func render(_ view: some View, width: CGFloat, dark: Bool, name: String) throws {
            let host = NSHostingView(rootView: view.environment(model).environment(\.theme, .standard).environment(\.solidGlass, true)
                .padding(16).frame(width: width).background(Theme.standard.drawerBg.color))
            let size = NSSize(width: width, height: max(220, host.fittingSize.height))
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
            window.appearance = appearance
            window.contentView = host
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            var data: Data?
            appearance.performAsCurrentDrawingAppearance {
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
                host.cacheDisplay(in: host.bounds, to: rep)
                data = rep.representation(using: .png, properties: [:])
            }
            window.close()
            _ = try EditorSnapshotTests.write(try XCTUnwrap(data), name: name)
        }

        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            try render(ProjectMasterDocCards(folder: deal, previewAIText: "# Deal · AI Doc\n\n## Summary\n\nKey decision.", showsAIDoc: true),
                       width: 340, dark: dark, name: "project-docs-highlights-empty-\(mode)")
        }

        // Now populate with a highlight and pasted text, and render narrow/phone width too.
        model.openNote("Work/deal-only.md")
        try await until { model.openSheet?.path == "Work/deal-only.md" }
        model.editor.selection = (model.editor.text as NSString).range(of: "only the deal")
        model.highlightSelection()
        await model.highlights.waitForWrites()
        try await until { model.projectHighlightsPage(deal) != nil }
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            try render(ProjectMasterDocCards(folder: deal, previewAIText: "# Deal · AI Doc\n\n## Summary\n\nKey decision.", showsAIDoc: true),
                       width: 375, dark: dark, name: "project-docs-highlights-filled-\(mode)")
        }
    }

    /// Only the project's AI Doc reads highlights: every file that reaches the highlight store or
    /// its project list is one of these (Library AI, Insights, Personal OS, connections and every
    /// other request build their input elsewhere and never call them).
    func testNoOtherRequestReadsHighlights() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("ECPad")
        let walker = try XCTUnwrap(FileManager.default.enumerator(at: source, includingPropertiesForKeys: nil))
        var readers: [String: Set<String>] = [:]
        let symbols = ["projectSynthesisHighlights(", "ProjectSynthesisHighlight(", "highlightsBlock("]
        while let url = walker.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            for symbol in symbols where text.contains(symbol) { readers[symbol, default: []].insert(url.lastPathComponent) }
        }
        XCTAssertEqual(readers["projectSynthesisHighlights("], ["ProjectHighlightsAppModel.swift", "AppModel.swift"])
        XCTAssertEqual(readers["ProjectSynthesisHighlight("], ["ProjectHighlightsAppModel.swift"])
        XCTAssertEqual(readers["highlightsBlock("], ["ProjectSynthesis.swift"])
        let appModel = try String(contentsOf: source.appendingPathComponent("Model/AppModel.swift"), encoding: .utf8)
        XCTAssertEqual(appModel.components(separatedBy: "projectSynthesisHighlights(").count, 2, "called once: the AI Doc's input")
    }

    // MARK: Fixture

    private struct Fixture {
        let model: AppModel
        let ai: LibraryAIController
        let fake: ProjectSynthesisTests.FakeModel
    }

    private func fixture() async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-project-highlights-\(UUID().uuidString)")
        roots.append(root)
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        let notes = [
            "Work/shared.md": "# Shared\n\nThe numbers both projects read this quarter.\n",
            "Work/deal-only.md": "# Deal only\n\nWords only the deal has.\n",
            "Work/other-only.md": "# Other only\n\nWords only the other has.\n",
        ]
        for (path, text) in notes {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try ProjectPageTests.writeProject(library, name: "Deal", entries: [("Work/shared.md", .notes), ("Work/deal-only.md", .notes)])
        try ProjectPageTests.writeProject(library, name: "Other", entries: [("Work/shared.md", .notes), ("Work/other-only.md", .notes)])
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let suite = "ec-project-highlights-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let fake = ProjectSynthesisTests.FakeModel()
        let synthesis = ProjectSynthesisController(quiet: .milliseconds(200), checkDelay: .milliseconds(10), automatic: true)
        let ai = LibraryAIController(requestProvider: { role in role == .thinking ? fake.request : nil },
                                     location: { _ in support.appendingPathComponent("ai/index.json") }, defaults: defaults,
                                     projectSynthesis: synthesis)
        let model = AppModel(lock: AppLock(enabled: false), granola: GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("g.json")),
                             connectionURL: { _ in support.appendingPathComponent("c.json") }, libraryAI: ai,
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in ai.cancel(); ai.projectSynthesis.cancel(); model.highlightNotes.cancelRetries() }
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        windows.append(window)
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count >= notes.count && model.project("Projects/Deal") != nil && model.project("Projects/Other") != nil }
        // The automatic pass settles on the material as it is (no AI Doc yet: one request may be due; let it go first).
        await ai.projectSynthesis.finishPending()
        fake.requests = []
        return Fixture(model: model, ai: ai, fake: fake)
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for model state", file: file, line: line)
    }
}
