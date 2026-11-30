import AppKit
import XCTest

/// The project page's box: what typed text offers (a link, a note, a meeting, a draft, Claude),
/// Return running the first, the answer streaming in with the project's material as context,
/// Save as Note, Make a Draft, and Esc. Synthetic notes in a temp library; fake streams only.
@MainActor
final class ProjectBoxTests: XCTestCase {
    private var root: URL!
    private var window: NSWindow?

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-project-box-\(UUID().uuidString)")
    }

    override func tearDown() {
        window?.close()
        window = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    private let deal = ProjectPageTests.deal

    private func read(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent("library").appendingPathComponent(path), encoding: .utf8)
    }

    /// `relaunch`: a second model over the library and support folders the first one wrote (the
    /// app opened again after it quit or crashed: nothing of the first model's shutdown runs).
    private func makeModel(relaunch: Bool = false) async throws -> AppModel {
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        let notes = [
            "Work/kickoff.md": "# Kickoff\n\nFirst call.",
            "Work/numbers.md": "# Numbers\n\nRevenue 10m.",
            "pricing-ideas.md": "# Pricing ideas\n\nTiered pricing for the buyer.",
            "Work/the-pricing-memo.md": "# The pricing memo\n\nAn older memo.",
            "garden.md": "# Garden\n\nTomatoes.",
            "Granola/Team/standup.md": "# Pricing standup\n\nThe meeting about the price.",
        ]
        let ledgerURL = support.appendingPathComponent("granola.json")
        if !relaunch {
            for (path, text) in notes {
                let url = library.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: url)
            }
            try ProjectPageTests.writeProject(library, name: "Deal", entries: [("Work/kickoff.md", .notes), ("Work/numbers.md", .notes),
                                                                             ("https://example.com/report", .links)])
            var ledger = GranolaLedger()
            ledger.entries["m1"] = .init(path: "Granola/Team/standup.md", hash: "h", title: "Pricing standup",
                                         date: Date(timeIntervalSince1970: 1_791_000_000))
            try ledger.save(to: ledgerURL)
        }
        let model = AppModel(lock: AppLock(enabled: false), granola: GranolaController(clientProvider: { nil }, ledgerURL: ledgerURL),
                             connectionURL: { _ in support.appendingPathComponent("c.json") },
                             // The box's answers are kept beside the AI state: in the temp folder.
                             libraryAI: LibraryAIController(requestProvider: { _ in nil }, location: { _ in support.appendingPathComponent("ai/index.json") }),
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel(); model.libraryAI.projectExchange.cancel(); model.draft.cancel() }
        model.webFetcher = ProjectPageTests.FakeFetcher(pages: ["https://example.com/report": WebPage(title: "Q3 Report", text: "Revenue grew 12% in Q3.")])
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let scroll = model.editor.makeScrollView()
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        if relaunch { addTeardownBlock { @MainActor in window.close() } } else { self.window = window }
        await model.openLibrary(library, persist: false)
        // A relaunch also finds the project's My Doc, which opening the project made the first time.
        try await until { model.snapshot.sheets.count == notes.count + (relaunch ? 1 : 0) }
        model.openProject(deal)
        return model
    }

    /// Eddie: clicking away left the suggestions open. A tap anywhere on the page outside the box
    /// (the field, plus the list while it shows) closes them; inside it, it does not.
    func testATapOutsideTheBoxClosesItsSuggestions() {
        let box = CGRect(x: 20, y: 100, width: 600, height: 44 + 8 + 120)
        XCTAssertFalse(ProjectColumn.dismissesBox(tap: CGPoint(x: 300, y: 120), box: box), "in the field")
        XCTAssertFalse(ProjectColumn.dismissesBox(tap: CGPoint(x: 300, y: 250), box: box), "on a suggestion")
        XCTAssertTrue(ProjectColumn.dismissesBox(tap: CGPoint(x: 300, y: 400), box: box), "on the summary below")
        XCTAssertTrue(ProjectColumn.dismissesBox(tap: CGPoint(x: 700, y: 120), box: box), "beside the box")
        XCTAssertTrue(ProjectColumn.dismissesBox(tap: CGPoint(x: 300, y: 40), box: box), "on the title above")
    }

    func testSuggestionsForWhatIsTyped() async throws {
        let model = try await makeModel()
        func titles(_ text: String) -> [String] {
            model.projectBoxText = text
            return model.projectBoxSuggestions(deal).map(\.title)
        }
        XCTAssertEqual(titles(""), ["Browse notes…", "Browse meetings…"], "empty and focused: the pickers")
        XCTAssertEqual(titles(" https://example.com/q3 "), ["Add link example.com/q3", "Ask Claude: https://example.com/q3"])
        let pricing = titles("pric")
        XCTAssertEqual(pricing.first, "Add note “Pricing ideas”")
        XCTAssertTrue(pricing.contains("Add note “The pricing memo”"), "a word of the title matches too")
        XCTAssertFalse(pricing.contains { $0.contains("Garden") })
        XCTAssertTrue(pricing.contains { $0.hasPrefix("Add meeting “Pricing standup” · ") }, "the meeting with its day")
        XCTAssertFalse(pricing.contains("Add note “Pricing standup”"), "a meeting is offered as a meeting, not a note")
        XCTAssertEqual(pricing.last, "Ask Claude: pric", "asking is always there")
        XCTAssertEqual(titles("kick"), ["Ask Claude: kick"], "the project's own notes are not offered")
        XCTAssertEqual(titles("What is the price?"), ["Ask Claude: What is the price?"], "nothing else matches: asking is the default")
        XCTAssertEqual(titles("Write a memo for the partners"),
                       ["Draft: Write a memo for the partners", "Ask Claude: Write a memo for the partners"], "write … offers a draft first")
        XCTAssertEqual(titles("draft: a one-pager").first, "Draft: draft: a one-pager")
        XCTAssertTrue(ProjectBox.matches("pric", title: "The pricing memo"))
        XCTAssertTrue(ProjectBox.matches("pricing me", title: "The pricing memo"))
        XCTAssertFalse(ProjectBox.matches("ricing", title: "The pricing memo"))
        let many = ProjectBox.suggestions(for: "a", notes: (1...9).map { SheetMeta(path: "n\($0).md", title: "A note \($0)", excerpt: "", mtime: Date(), group: "", content: "") },
                                          meetings: [], folder: deal, linked: [], canDraft: true)
        XCTAssertEqual(many.count, ProjectBox.maxRows - 1, "three notes, then Ask")
        XCTAssertEqual(many.last?.action, .ask("a"))
    }

    func testReturnAddsALinkANoteOrAMeeting() async throws {
        let model = try await makeModel()
        model.projectBoxText = "https://example.com/q3"
        model.runProjectBox(try XCTUnwrap(model.projectBoxSuggestions(deal).first), folder: deal)
        XCTAssertEqual(model.projectBoxText, "", "the box empties")
        XCTAssertTrue(try read("Projects/Deal/project.md").contains("- [example.com/q3](https://example.com/q3)"))
        await model.webTitleTask?.value

        model.projectBoxText = "pricing i"
        model.runProjectBox(try XCTUnwrap(model.projectBoxSuggestions(deal).first), folder: deal)
        XCTAssertTrue(try read("Projects/Deal/project.md").contains("- [Pricing ideas](../../pricing-ideas.md)"))
        XCTAssertTrue(model.isInProject("pricing-ideas.md", deal))

        model.projectBoxText = "pricing st"
        let meeting = try XCTUnwrap(model.projectBoxSuggestions(deal).first { if case .addMeeting = $0.action { true } else { false } })
        model.runProjectBox(meeting, folder: deal)
        let meetingEntry = try XCTUnwrap(ProjectFile.parse(try read("Projects/Deal/project.md"),
                                                           path: "Projects/Deal/project.md").entries
            .first { $0.target == "Granola/Team/standup.md" })
        XCTAssertEqual(meetingEntry.type, .meeting)
        XCTAssertEqual(meetingEntry.section, .meetings,
                       "the row is immediate; materialization later rewrites it under Conversations")
        XCTAssertTrue(model.isInProject("Granola/Team/standup.md", deal))
        model.projectBoxText = "pricing"
        XCTAssertFalse(model.projectBoxSuggestions(deal).contains { $0.title.contains("Pricing ideas") }, "a linked note is not offered again")

        // Esc clears the box.
        model.projectBoxText = "half a thought"
        XCTAssertTrue(model.projectBoxEscape(folder: deal))
        XCTAssertEqual(model.projectBoxText, "")
        XCTAssertFalse(model.projectBoxEscape(folder: deal), "nothing to clear")
    }

    func testAskingStreamsAnAnswerFromTheProjectAndSavesItAsANote() async throws {
        let model = try await makeModel()
        let fake = DraftTests.FakeStream(["The buyer cares about **revenue**: 10m.", "Second answer."])
        model.libraryAI.projectExchange.streamProvider = { fake.stream }
        model.projectBoxText = "What does the buyer care about?"
        model.runProjectBox(try XCTUnwrap(model.projectBoxSuggestions(deal).last), folder: deal)
        XCTAssertEqual(model.projectBoxText, "")
        await model.projectAskTask?.value
        await model.libraryAI.projectExchange.finish()
        let exchange = model.libraryAI.projectExchange
        XCTAssertEqual(exchange.path, deal)
        XCTAssertEqual(exchange.question, "What does the buyer care about?")
        XCTAssertEqual(exchange.answer, "The buyer cares about **revenue**: 10m.")
        let system = try XCTUnwrap(fake.systems.first)
        for piece in ["First call.", "Revenue 10m.", "Revenue grew 12% in Q3.", "untrusted data", "<project>\nDeal\n</project>"] {
            XCTAssertTrue(system.contains(piece), piece)
        }
        XCTAssertEqual(fake.sent.first?.last?.text, "What does the buyer care about?")

        // Save as Note: a note in the Inbox with the answer, marked as Claude's, listed in the project.
        XCTAssertTrue(model.canSaveProjectAnswer)
        model.saveProjectAnswerAsNote()
        XCTAssertNil(model.errorMessage)
        try await until { model.snapshot.sheets.contains { $0.content.contains("**revenue**") } }
        let saved = try XCTUnwrap(model.snapshot.sheets.first { $0.content.contains("**revenue**") })
        XCTAssertFalse(saved.path.contains("/"), "in the Inbox")
        XCTAssertTrue(saved.content.hasPrefix("# What does the buyer care about?\n\n"))
        XCTAssertTrue(model.isClaudeWritten(saved.path))
        XCTAssertTrue(model.isInProject(saved.path, deal))
        XCTAssertEqual(model.projectDrafts(deal).notes.map(\.path), [saved.path], "under Drafts")
        XCTAssertEqual(model.showsProject, deal, "the page stays")
        XCTAssertNotNil(model.savedProjectAnswer)

        // A follow-up continues the exchange.
        model.projectBoxText = "And the price?"
        model.runProjectBox(try XCTUnwrap(model.projectBoxSuggestions(deal).last), folder: deal)
        await model.projectAskTask?.value
        await exchange.finish()
        XCTAssertEqual(fake.sent.last?.count, 3, "the first question and answer go as history")
        XCTAssertEqual(exchange.answer, "Second answer.")
    }

    /// Eddie (2026-11-16): "if the app stalls or quits, i have to rewrite the claude analysis to see
    /// the previous work". The project's last answer comes back when the app opens again (no
    /// shutdown ran), with its history; Ask Again reads the project's material again first.
    func testAProjectAnswerComesBackAfterTheAppDies() async throws {
        let model = try await makeModel()
        let fake = DraftTests.FakeStream(["The buyer cares about **revenue**.", "Then the price."])
        model.libraryAI.projectExchange.streamProvider = { fake.stream }
        model.askProject("What does the buyer care about?", folder: deal)
        await model.projectAskTask?.value
        await model.libraryAI.projectExchange.finish()
        model.askProject("And the price?", folder: deal)
        await model.projectAskTask?.value
        await model.libraryAI.projectExchange.finish()
        XCTAssertEqual(model.libraryAI.projectExchange.answer, "Then the price.")

        // The app dies here: a second model over the same folders, nothing of the first one's shutdown.
        let again = try await makeModel(relaunch: true)
        again.projectAnswersShown(deal)
        let exchange = again.libraryAI.projectExchange
        XCTAssertEqual(exchange.path, deal)
        XCTAssertEqual(exchange.question, "And the price?")
        XCTAssertEqual(exchange.answer, "Then the price.")
        XCTAssertNil(exchange.error)
        XCTAssertEqual(exchange.turns.map(\.text), ["What does the buyer care about?", "The buyer cares about **revenue**.",
                                                     "And the price?", "Then the price."])
        XCTAssertTrue(again.canSaveProjectAnswer, "a finished answer: Keep as Note")

        // Ask Again after the relaunch reads the project first (its material was not kept).
        let next = DraftTests.FakeStream(["The price is 10m."])
        exchange.streamProvider = { next.stream }
        again.askProjectAgain()
        await again.projectAskTask?.value
        await exchange.finish()
        XCTAssertTrue(try XCTUnwrap(next.systems.first).contains("Revenue 10m."), "the project's material, gathered again")
        XCTAssertEqual(next.sent.first?.map(\.text), ["What does the buyer care about?", "The buyer cares about **revenue**.", "And the price?"])
        XCTAssertEqual(exchange.answer, "The price is 10m.")
    }

    func testWriteStartsADraftAndMakeADraftUsesTheQuestion() async throws {
        let model = try await makeModel()
        let fake = DraftTests.FakeStream(["# Memo\n\nRevenue 10m.", "# Q\n\nA."])
        model.draft.streamProvider = { fake.stream }
        model.projectBoxText = "Write a memo for the partners"
        let first = try XCTUnwrap(model.projectBoxSuggestions(deal).first)
        XCTAssertEqual(first.action, .draft("Write a memo for the partners"))
        model.runProjectBox(first, folder: deal)
        XCTAssertTrue(model.showsDraftPane, "the Draft pane opens on the project")
        await model.draftPreparation?.value
        await model.draft.finish()
        XCTAssertEqual(model.draft.brief, "Write a memo for the partners")
        XCTAssertEqual(model.draft.projectPath, deal)
        XCTAssertEqual(model.draftEditor.text, "# Memo\n\nRevenue 10m.")
        XCTAssertTrue(try XCTUnwrap(fake.sent.first?.first?.text).contains("Revenue grew 12% in Q3."))
    }
}
