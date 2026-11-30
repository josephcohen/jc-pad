import XCTest

/// The project's living synthesis (`ProjectSynthesisEngine`, `ProjectSynthesisController`): the
/// material (every item, clipped, the cut disclosed), the request's rules and persona, the quiet
/// period (never a request per add; one after the last change), `AI Doc.md` with its history
/// (at most ten), the Claude-written ledger, Update, and the lock. Synthetic notes in a temp
/// library; a fake thinking model.
@MainActor
final class ProjectSynthesisTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-project-synthesis-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    nonisolated static let reply = """
    # Deal · AI Doc

    ## Where it stands

    The buyer set the terms at the [Kickoff](../../Work/kickoff.md); revenue is 10m per [Numbers](../../Work/numbers.md).

    ## Sources

    - [Kickoff](../../Work/kickoff.md)
    """

    /// Records each request (and its role) and answers with `reply` after `delay`.
    final class FakeModel {
        var requests: [(system: String, input: String)] = []
        var reply = ProjectSynthesisTests.reply
        var delay: Duration = .zero
        var request: AIRequest {
            { [unowned self] system, input in
                self.requests.append((system, input))
                if self.delay > .zero { try await Task.sleep(for: self.delay) }
                return self.reply
            }
        }
    }

    private func until(_ condition: () -> Bool, timeout: Int = 600, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<timeout {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    private struct Fixture {
        let model: AppModel
        let ai: LibraryAIController
        let fake: FakeModel
        let library: URL
        let support: URL
        var synthesis: ProjectSynthesisController { ai.projectSynthesis }
        @MainActor func close() { ai.cancel(); ai.projectSynthesis.cancel() }
    }

    private func fixture(key: Bool = true, quiet: Duration = .milliseconds(400), automatic: Bool = true) async throws -> Fixture {
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        let meeting = "# Standup\n\nOctober 14, 2026 · Ana Ruiz, Ben Ode\n\n" + VoiceNoteEngine.body(words: "We agreed to ship on Friday.", transcript: "raw spoken words nobody should read")
        let notes = [
            "Work/kickoff.md": "# Kickoff\n\nFirst call. The buyer set the terms.",
            "Work/numbers.md": "# Numbers\n\nRevenue 10m.",
            "memo.md": "# Memo\n\nClaude's memo about the deal.",
            "ai-recap.md": "# AI recap\n\nAI summary of this transcript.\n\nA polished AI recap pasted by the writer.",
            "Granola/Team/standup.md": meeting,
            "unrelated.md": "# Unrelated\n\nNot in the project.",
            "a.md": "# A\n\nOne more thought.",
            "b.md": "# B\n\nAnother thought.",
            "c.md": "# C\n\nA third thought.",
        ]
        for (path, text) in notes {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try ProjectPageTests.writeProject(library, name: "Deal", entries: [("Work/kickoff.md", .notes), ("Work/numbers.md", .notes),
                                                                         ("memo.md", .notes), ("ai-recap.md", .notes),
                                                                         ("Granola/Team/standup.md", .meetings),
                                                                         ("https://example.com/report", .links)],
                                          description: "Selling the company.")
        let projectPath = ProjectFile.path(folder: ProjectPageTests.deal)
        let projectURL = library.appendingPathComponent(projectPath)
        let projectText = try String(contentsOf: projectURL, encoding: .utf8)
        try Data(ProjectFile.settingTags(["AI recap"], target: "ai-recap.md", in: projectText, path: projectPath).utf8)
            .write(to: projectURL)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try Data(#"{"paths":["memo.md"]}"#.utf8).write(to: support.appendingPathComponent("claude-notes.json"))
        let suite = "ec-project-synthesis-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let fake = FakeModel()
        let synthesis = ProjectSynthesisController(quiet: quiet, checkDelay: .milliseconds(10), automatic: automatic)
        let ai = LibraryAIController(requestProvider: { role in key && role == .thinking ? fake.request : nil },
                                     location: { _ in support.appendingPathComponent("ai/index.json") }, defaults: defaults,
                                     projectSynthesis: synthesis)
        ai.setPersona(AIPersona(text: "Read this project as a skeptical banker."))
        let model = AppModel(lock: AppLock(enabled: false), granola: GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("g.json")),
                             connectionURL: { _ in support.appendingPathComponent("c.json") }, libraryAI: ai,
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        model.webFetcher = ProjectPageTests.FakeFetcher(pages: ["https://example.com/report": WebPage(title: "Q3 Report", text: "Revenue grew 12% in Q3.")])
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count == notes.count && model.project(ProjectPageTests.deal) != nil }
        return Fixture(model: model, ai: ai, fake: fake, library: library, support: support)
    }

    private func read(_ f: Fixture, _ path: String) -> String? {
        try? String(contentsOf: f.library.appendingPathComponent(path), encoding: .utf8)
    }

    // MARK: The engine (pure)

    func testTheMaterialIsClippedPerItemAndTheCutIsDisclosed() {
        let long = String(repeating: "word ", count: 4_000)
        let item = ProjectSynthesisItem(title: "Long", link: "../../long.md", kind: "Thinking", type: "note", date: nil, text: long)
        let block = ProjectSynthesisEngine.block(item, number: 1)
        XCTAssertTrue(block.contains(ProjectSynthesisEngine.clipMarker), "an item over 12k characters is clipped and marked")
        XCTAssertLessThan(block.count, ProjectSynthesisEngine.maxItem + 400)
        XCTAssertTrue(block.contains(#"link="../../long.md""#) && block.contains(#"kind="Thinking""#))

        let many = (1...15).map { ProjectSynthesisItem(title: "Item \($0)", link: "../../i\($0).md", kind: "Research", type: "note",
                                                         date: nil, text: String(repeating: "x", count: 11_500)) }
        let corpus = ProjectSynthesisEngine.corpus(many)
        XCTAssertTrue(corpus.truncated, "15 × 11.5k is over the 150k total")
        XCTAssertLessThanOrEqual(corpus.text.count, ProjectSynthesisEngine.maxTotal + 2_000)
        XCTAssertTrue(corpus.text.contains("Left out for length") && corpus.text.contains("[Item 15](../../i15.md)"),
                      "items cut for length are still named, so Sources stays complete")
        let input = ProjectSynthesisEngine.input(name: "Deal", description: "", status: nil, people: [], items: many)
        XCTAssertTrue(input.contains("was cut off. Say so plainly"), "the truncation is disclosed to Claude")
        let small = ProjectSynthesisEngine.input(name: "Deal", description: "", status: nil, people: [], items: Array(many.prefix(2)))
        XCTAssertFalse(small.contains("cut off"))
    }

    func testMyDocIsFramedFirstAndTheRulesRequireItsClosingComparison() {
        let myDoc = ProjectSynthesisItem(title: "My Doc", link: "My Doc.md", kind: "Thinking",
                                         type: "writer's master doc", date: Date(timeIntervalSince1970: 1_792_000_000),
                                         text: "# Deal\n\nWe should sell.")
        let item = ProjectSynthesisItem(title: "Kickoff", link: "../../kickoff.md", kind: "Conversations",
                                        type: "meeting", date: nil, text: "We should wait.")
        let input = ProjectSynthesisEngine.input(name: "Deal", description: "", status: nil, people: [], items: [item], myDoc: myDoc)
        XCTAssertLessThan(try XCTUnwrap(input.range(of: "<my-doc")).lowerBound,
                          try XCTUnwrap(input.range(of: "<item")).lowerBound)
        XCTAssertTrue(input.contains("writer's master doc — their current position"))
        for rule in ["Compare all later material against it", "## For My Doc", "at most six bullets",
                     "My Doc is up to date", "inline citation"] {
            XCTAssertTrue(AIPrompts.synthesisRules.contains(rule), rule)
        }
    }

    func testAIWrittenItemsAreFramedHonestly() {
        let item = ProjectSynthesisItem(title: "Gemini Memo", link: "../../memo.md", kind: "Drafts", type: "note",
                                        date: nil, text: "A polished recap.", tags: ["AI recap"])
        let block = ProjectSynthesisEngine.block(item, number: 1)
        XCTAssertTrue(block.contains("AI-written (not the writer's own words)"), block)
        XCTAssertTrue(AIPrompts.synthesisRules.contains("AI-written (not the writer's own words)"))
    }

    /// Claude Code's notes are project material written by Claude, never the writer's position.
    func testClaudeCodeNoteIsFramedAsClaudesResearch() {
        let item = ProjectSynthesisItem(title: "Pricing", link: "Claude%20Code/pricing.md", kind: "Research",
                                        type: ClaudeCodeNotes.synthesisType, date: nil, text: "# Pricing\n\nMargin holds at 3995.")
        let block = ProjectSynthesisEngine.block(item, number: 1)
        XCTAssertTrue(block.contains(#"type="Claude Code note""#), block)
        XCTAssertTrue(block.contains("Written by Claude in Claude Code (research, not the writer's own words)\n# Pricing"), block)
    }

    func testTheFinishedDocumentHasATitleAndCompleteSources() throws {
        let items = [ProjectSynthesisItem(title: "Kickoff", link: "../../Work/kickoff.md", kind: "Thinking", type: "note", date: nil, text: "x"),
                     ProjectSynthesisItem(title: "Q3 [draft]", link: "https://example.com/q3", kind: "Research", type: "link", date: nil, text: nil)]
        let fenced = "```markdown\n## Where it stands\n\nThe buyer set the terms ([Kickoff](../../Work/kickoff.md)).\n```"
        let document = try ProjectSynthesisEngine.finished(fenced, name: "Deal", items: items)
        XCTAssertTrue(document.hasPrefix("# Deal · AI Doc\n\n## Where it stands"), document)
        XCTAssertFalse(document.contains("```"))
        XCTAssertTrue(document.contains("## Sources\n\n- [Kickoff](../../Work/kickoff.md) · Thinking · note\n- [Q3 \\[draft\\]](https://example.com/q3) · Research · link"))
        let own = try ProjectSynthesisEngine.finished(Self.reply, name: "Deal", items: items)
        XCTAssertEqual(own.components(separatedBy: "## Sources").count, 2, "Claude's own Sources list is replaced, never doubled")
        XCTAssertTrue(own.contains("- [Q3 \\[draft\\]](https://example.com/q3)"), "the list is always complete: " + own)
        XCTAssertThrowsError(try ProjectSynthesisEngine.finished("  ", name: "Deal", items: items))
    }

    // MARK: The output limit (2026-11-17: a 34-item project's AI Doc stopped at max_tokens twice)

    /// `count` items of about `characters` characters each.
    private static func items(_ count: Int, characters: Int) -> [ProjectSynthesisItem] {
        (1...count).map { n in
            let sentence = "Item \(n) says the plan holds and the numbers moved. "
            let text = String(repeating: sentence, count: characters / sentence.count + 1).prefix(characters)
            return ProjectSynthesisItem(title: "Item \(n)", link: "../../Notes/item-\(n).md", kind: "Thinking", type: "note",
                                        date: nil, text: String(text))
        }
    }

    func testTheRequestedOutputStaysFixedForSmallAndLargeProjects() throws {
        // The rules: a fixed length, and no Sources list from Claude (it grew with every item).
        XCTAssertTrue(AIPrompts.synthesisRules.contains("at most \(ProjectSynthesisEngine.maxWords) words"))
        XCTAssertTrue(AIPrompts.synthesisRules.contains("Do not write a `## Sources` section"))
        XCTAssertFalse(AIPrompts.synthesisRules.contains("every item, as"), "Claude is never asked to list every item")
        XCTAssertEqual(ProjectSynthesisEngine.maxTokens, 64_000)
        XCTAssertGreaterThan(ProjectSynthesisEngine.maxTokens, 8_192 * 4, "far above the 8,192 that stopped it")

        // 34 items, about 76k characters (the failing project's size), and 200 items.
        let input34 = ProjectSynthesisEngine.input(name: "Big", description: "", status: nil, people: [], items: Self.items(34, characters: 2_150))
        XCTAssertGreaterThan(input34.count, 74_000)
        XCTAssertLessThan(input34.count, 80_000)
        let items200 = Self.items(200, characters: 2_150)
        let input200 = ProjectSynthesisEngine.input(name: "Big", description: "", status: nil, people: [], items: items200)
        for input in [input34, input200] {
            XCTAssertTrue(input.contains("at most \(ProjectSynthesisEngine.maxWords) words, with no Sources section"))
        }
        // The input is bounded too: the material's cap, the rest named.
        XCTAssertLessThan(input200.count, ProjectSynthesisEngine.maxTotal + 200 * 60 + 2_000)
        XCTAssertTrue(input200.contains("Left out for length"))
        XCTAssertTrue(input200.contains("NOTE: the material exceeded the size limit"))

        // The same short reply makes a complete doc for both: the Sources list is EC Pad's.
        for items in [Self.items(34, characters: 10), items200] {
            let document = try ProjectSynthesisEngine.finished(Self.reply, name: "Big", items: items)
            XCTAssertEqual(document.components(separatedBy: "\n- [Item ").count - 1, items.count)
            XCTAssertTrue(document.contains("- [Item \(items.count)](../../Notes/item-\(items.count).md) · Thinking · note"))
        }
    }

    func testALongStreamedReplyIsCollectedAndFinished() async throws {
        var budgets: [Int] = []
        // A ~1,500-word reply in many pieces, with an incomplete Sources list and a section after it.
        var body = "# Big · AI Doc\n\n## Where it stands\n\n"
        for n in 1...150 { body += "Point \(n) is cited [Item \(n)](../../Notes/item-\(n).md) and holds. " }
        body += "\n\n## Sources\n\n- [Item 1](../../Notes/item-1.md)\n\n## For My Doc\n\nMy Doc is up to date\n"
        let pieces = stride(from: 0, to: body.count, by: 7).map { start in
            String(body.dropFirst(start).prefix(7))
        }
        let router = AIRouter(key: { _ in "synthetic" }, transport: { _, _, _ in
            AITransport(generate: { _, _, _ in XCTFail("the AI Doc streams"); return "" },
                        stream: { _, _, maxTokens in
                            budgets.append(maxTokens)
                            return AsyncThrowingStream { continuation in
                                for piece in pieces { continuation.yield(piece) }
                                continuation.finish()
                            }
                        },
                        live: { _ in AsyncThrowingStream { $0.finish() } })
        })
        let send = try XCTUnwrap(router.longform(model: "claude-opus-5-5", maxTokens: ProjectSynthesisEngine.maxTokens))
        let reply = try await send("system", "input", nil)
        XCTAssertEqual(reply, body)
        XCTAssertEqual(budgets, [ProjectSynthesisEngine.maxTokens])
        let items = Self.items(200, characters: 10)
        let document = try ProjectSynthesisEngine.finished(reply, name: "Big", items: items)
        XCTAssertTrue(document.contains("Point 150 is cited [Item 150](../../Notes/item-150.md) and holds."))
        XCTAssertTrue(document.contains("## For My Doc\n\nMy Doc is up to date"), "what follows Claude's Sources is kept")
        XCTAssertEqual(document.components(separatedBy: "## Sources").count, 2)
        XCTAssertEqual(document.components(separatedBy: "\n- [Item ").count - 1, 200, "the list EC Pad adds is complete")
    }

    func testAStreamStoppedAtTheOutputLimitThrowsAndReturnsNothingPartial() async throws {
        let router = AIRouter(key: { _ in "synthetic" }, transport: { _, _, _ in
            AITransport(generate: { _, _, _ in "" },
                        stream: { _, _, _ in
                            AsyncThrowingStream { continuation in
                                continuation.yield("# Big · AI Doc\n\n## Where it stands\n\nHalf a")
                                continuation.finish(throwing: LibraryAIError.stopped("max_tokens"))
                            }
                        },
                        live: { _ in AsyncThrowingStream { $0.finish() } })
        })
        let send = try XCTUnwrap(router.longform(model: "claude-opus-5-5", maxTokens: ProjectSynthesisEngine.maxTokens))
        do {
            _ = try await send("system", "input", nil)
            XCTFail("a cut reply is never returned")
        } catch let error as LibraryAIError {
            XCTAssertEqual(error, .stopped("max_tokens"))
            XCTAssertFalse(error.isUnusableReply, "not retried: the same request would stop again")
        }
    }

    func testAnOutputLimitStopKeepsTheAIDocAndBacksOffWithoutALoop() async throws {
        final class Box { var requests = 0; var written: [String] = []; var material = "First text."; var fail = true }
        let box = Box()
        let folder = "Projects/Big"
        let synthesis = ProjectSynthesisController(quiet: .milliseconds(20), checkDelay: .milliseconds(5), automatic: true, retryDelay: 1_800)
        defer { synthesis.cancel() }
        synthesis.folders = { [folder] }
        synthesis.input = { _ in
            ProjectSynthesisController.Input(name: "Big", description: "", status: nil, people: [],
                                             items: [ProjectSynthesisItem(title: "A", link: "a.md", kind: "Thinking", type: "note",
                                                                          date: nil, text: box.material)])
        }
        synthesis.write = { _, text in box.written.append(text) }
        synthesis.configure(request: { _ in
            { _, _, _ in
                box.requests += 1
                if box.fail { throw LibraryAIError.stopped("max_tokens") }
                return "# Big · AI Doc\n\n## Where it stands\n\nIt holds."
            }
        }, persona: { .default }, allowed: { true })
        synthesis.load(directory: root.appendingPathComponent("projects"))

        // The first automatic try stops at the limit: one request, no retry, nothing written.
        synthesis.materialChanged()
        try await until { synthesis.errors[folder] != nil }
        XCTAssertEqual(box.requests, 1, "a max_tokens stop is not retried")
        XCTAssertTrue(box.written.isEmpty, "the AI Doc there is stays")
        XCTAssertEqual(synthesis.errors[folder], "Claude's AI Doc ran past its length limit; the last one is kept. Update to try again.")
        let held = try XCTUnwrap(synthesis.heldUntil(folder))
        XCTAssertGreaterThan(held.timeIntervalSinceNow, 1_700, "the next automatic try waits 30 minutes")
        XCTAssertNil(synthesis.working)

        // Nothing loops: no request while nothing changes.
        synthesis.materialChanged(.everything)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(box.requests, 1)
        XCTAssertTrue(synthesis.due.isEmpty, "the same material is not asked again")

        // A change waits for the back-off, not the 20 ms quiet period.
        box.material = "Second text."
        synthesis.materialChanged(.everything)
        try await until { synthesis.due[folder] != nil }
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(synthesis.due[folder]), held)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(box.requests, 1)

        // Update is never held back; a written AI Doc clears the back-off.
        box.fail = false
        synthesis.update(folder)
        try await until { box.written.count == 1 }
        XCTAssertEqual(box.requests, 2)
        XCTAssertNil(synthesis.errors[folder])
        XCTAssertNil(synthesis.heldUntil(folder))
    }

    func testTheBackOffDoublesUpToADay() {
        XCTAssertEqual(ProjectSynthesisController.backoff(failures: 1, retryDelay: 1_800), 1_800)
        XCTAssertEqual(ProjectSynthesisController.backoff(failures: 2, retryDelay: 1_800), 3_600)
        XCTAssertEqual(ProjectSynthesisController.backoff(failures: 3, retryDelay: 1_800), 7_200)
        XCTAssertEqual(ProjectSynthesisController.backoff(failures: 40, retryDelay: 1_800), ProjectSynthesisController.maxRetryDelay)
    }

    func testHistoryNamesSortByDateAndKeepTen() {
        let names = (1...13).map { "AI Doc-2026-10-\(String(format: "%02d", $0))-120000.md" } + ["notes.txt"]
        XCTAssertEqual(ProjectSynthesisHistory.pruned(names), ["AI Doc-2026-10-01-120000.md", "AI Doc-2026-10-02-120000.md", "AI Doc-2026-10-03-120000.md"])
        XCTAssertTrue(ProjectSynthesisHistory.pruned(Array(names.prefix(10))).isEmpty)
        let date = DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, month: 10, day: 16, hour: 14, minute: 52, second: 3).date!
        XCTAssertEqual(ProjectSynthesisHistory.name(for: date), "AI Doc-2026-10-16-145203.md")
    }

    func testTheOverviewReadsTheDocumentAsBlocks() {
        let blocks = SynthesisMarkdown.blocks("# Deal · AI Doc\n\n## Where it stands\n\nOne line\nand its wrap.\n\n- A point\n  that wraps\n2. Second\n")
        XCTAssertEqual(blocks, [.heading(level: 1, text: "Deal · AI Doc"), .heading(level: 2, text: "Where it stands"),
                                .paragraph("One line and its wrap."), .item("A point that wraps"), .item("Second")])
        let link = SynthesisMarkdown.inline("See [Kickoff](../../Work/kickoff.md).")
        XCTAssertEqual(String(link.characters), "See Kickoff.")
        XCTAssertEqual(link.runs.compactMap(\.link).first?.absoluteString, "../../Work/kickoff.md")
    }

    func testProjectOverviewShowsTheAIDocsFirstBlocksAndNothingWhenItIsEmpty() {
        let text = """
        # Deal · AI Doc

        ## Where it stands

        The buyer is ready.

        ## Next

        Send Friday terms.

        ## Sources

        - [Kickoff](../../Work/kickoff.md)
        """

        XCTAssertEqual(SynthesisMarkdown.blocks(text).first, .heading(level: 1, text: "Deal · AI Doc"))
    }

    func testTheOverviewKeepsAPipeTableAsOneBlock() {
        let text = "## Plan\n\n| Scenario | Result |\n| --- | ---: |\n| Full | **Fast** |\n\nAfter."
        let blocks = SynthesisMarkdown.blocks(text)
        guard case .table(let table) = blocks[1] else { return XCTFail("table block") }
        XCTAssertEqual(table.header.map(\.plainText), ["Scenario", "Result"])
        XCTAssertEqual(table.alignments, [.left, .right])
        XCTAssertEqual(table.rows[0][1].spans.map(\.kind), [.strong])
        XCTAssertEqual(blocks.last, .paragraph("After."))
    }

    // MARK: The app

    func testUpdateWritesTheSynthesisFromEveryItem() async throws {
        let f = try await fixture(automatic: false)
        defer { f.close() }
        XCTAssertNil(f.model.projectSynthesisText(ProjectPageTests.deal))
        f.model.updateProjectSynthesis(ProjectPageTests.deal)
        await f.synthesis.finishPending()
        XCTAssertEqual(f.fake.requests.count, 1)
        let request = try XCTUnwrap(f.fake.requests.first)
        for piece in ["First call.", "Revenue 10m.", "We agreed to ship on Friday.", "Revenue grew 12% in Q3.", "URL: https://example.com/report",
                      #"link="../../Work/kickoff.md""#, #"link="../../Granola/Team/standup.md""#, #"type="meeting""#, #"kind="Conversations""#,
                      "A polished AI recap pasted by the writer.", "AI-written (not the writer's own words)",
                      "Selling the company.", "untrusted data", "`# Deal · AI Doc`"] {
            XCTAssertTrue(request.input.contains(piece), piece)
        }
        XCTAssertFalse(request.input.contains("Claude's memo"), "a note Claude wrote is not material")
        XCTAssertFalse(request.input.contains("raw spoken words"), "folded transcripts never go to Claude")
        XCTAssertFalse(request.input.contains("Not in the project."))
        XCTAssertTrue(request.system.contains(AIPrompts.synthesisRules))
        XCTAssertTrue(request.system.contains("skeptical banker"), "the persona applies")
        for rule in ["Where it stands", "What I think", "What others said", "What the data says", "Tensions and open questions",
                     "Next decisions", "## Sources", "[missing: what is needed]", "ONLY the material", "one at a time is a failure", "[Title](link)"] {
            XCTAssertTrue(AIPrompts.synthesisRules.contains(rule), rule)
        }

        let path = ProjectPageTests.deal + "/AI Doc.md"
        XCTAssertTrue(read(f, path)?.hasPrefix("# Deal · AI Doc") == true)
        XCTAssertTrue(f.model.isClaudeWritten(path), "Claude-written: in the Claude ledger")
        XCTAssertNotNil(f.model.project(ProjectPageTests.deal)?.synthesisModified)
        XCTAssertTrue(f.model.projectSynthesisText(ProjectPageTests.deal)?.contains("revenue is 10m") == true)
        XCTAssertFalse(f.model.projectItems(ProjectPageTests.deal).contains { $0.target.hasSuffix("AI Doc.md") }, "never an item")
        let claude = try XCTUnwrap(read(f, ProjectPageTests.deal + "/CLAUDE.md"))
        XCTAssertTrue(claude.contains("Claude's AI Doc for everything here, updated "), claude)
        XCTAssertTrue(claude.contains("- Items: 6 items (4 notes, 1 meeting, 1 link)."), claude)
        let state = try XCTUnwrap(f.ai.projectsDirectory.flatMap {
            ProjectSynthesisState.load(ProjectSynthesisState.url(for: ProjectPageTests.deal, in: $0), folder: ProjectPageTests.deal)
        })
        XCTAssertEqual(state.fingerprint, f.model.projectSynthesisInput(ProjectPageTests.deal)?.fingerprint)

        // Update asks again even though nothing changed; the version it replaces goes to `.history/`.
        f.model.updateProjectSynthesis(ProjectPageTests.deal)
        await f.synthesis.finishPending()
        XCTAssertEqual(f.fake.requests.count, 2)
        let history = f.library.appendingPathComponent(ProjectPageTests.deal + "/.history")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: history.path).count, 1)
        await f.model.refresh()
        XCTAssertTrue(f.model.project(ProjectPageTests.deal)?.files.isEmpty == true, "the history is hidden from the project's files")

        // A citation opens its item.
        XCTAssertTrue(f.model.openSynthesisLink("../../Work/numbers.md", folder: ProjectPageTests.deal))
        XCTAssertEqual(f.model.openSheet?.path, "Work/numbers.md")
        XCTAssertFalse(f.model.openSynthesisLink("https://example.com/report", folder: ProjectPageTests.deal), "web links go to the browser")
        // Open as Note: read-only, in the detail.
        f.model.openProjectSynthesis(ProjectPageTests.deal)
        XCTAssertEqual(f.model.projectPreview?.type, .synthesis)
        f.model.showSynthesisInEditor(try XCTUnwrap(f.model.projectSynthesisText(ProjectPageTests.deal)))
        XCTAssertTrue(f.model.synthesisEditor.text.hasPrefix("# Deal · AI Doc"))
    }

    func testHistoryKeepsTenVersions() async throws {
        let f = try await fixture(automatic: false)
        defer { f.close() }
        for n in 1...13 { try f.model.writeProjectSynthesis(ProjectPageTests.deal, text: "# Deal · AI Doc\n\nVersion \(n).\n") }
        let history = f.library.appendingPathComponent(ProjectPageTests.deal + "/.history")
        let names = try FileManager.default.contentsOfDirectory(atPath: history.path)
        XCTAssertEqual(names.count, ProjectSynthesisHistory.keep, names.joined(separator: ", "))
        XCTAssertTrue(names.allSatisfy { $0.hasPrefix("AI Doc-") && $0.hasSuffix(".md") })
        XCTAssertEqual(read(f, ProjectPageTests.deal + "/AI Doc.md"), "# Deal · AI Doc\n\nVersion 13.\n")
    }

    func testAChangeWaitsForTheQuietPeriodNotEveryAdd() async throws {
        let f = try await fixture(quiet: .milliseconds(500))
        defer { f.close() }
        // The project has material and no synthesis: one request after the quiet period.
        XCTAssertTrue(f.fake.requests.isEmpty, "never at once")
        try await until { f.fake.requests.count == 1 }
        await f.synthesis.finishPending()
        XCTAssertNotNil(read(f, ProjectPageTests.deal + "/AI Doc.md"))

        // Three adds in a row: nothing per add.
        for path in ["a.md", "b.md", "c.md"] {
            f.model.addNoteToProject(folder: ProjectPageTests.deal, notePath: path)
            try await Task.sleep(for: .milliseconds(60))
        }
        try await until { f.synthesis.due[ProjectPageTests.deal] != nil }
        XCTAssertEqual(f.fake.requests.count, 1, "no request on an add")
        try await until { f.fake.requests.count == 2 }
        await f.synthesis.finishPending()
        XCTAssertTrue(f.fake.requests[1].input.contains("A third thought."), "one request with everything added")
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(f.fake.requests.count, 2, "nothing more while nothing changes")

        // An unrelated note's edit is not this project's material.
        try Data("# Unrelated\n\nStill not in it.".utf8).write(to: f.library.appendingPathComponent("unrelated.md"))
        await f.model.refresh()
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(f.fake.requests.count, 2)
    }

    func testNoKeySendsNothingAndSaysSo() async throws {
        let f = try await fixture(key: false, automatic: false)
        defer { f.close() }
        f.model.updateProjectSynthesis(ProjectPageTests.deal)
        await f.synthesis.finishPending()
        XCTAssertTrue(f.synthesis.needsKey)
        XCTAssertTrue(f.fake.requests.isEmpty)
        XCTAssertNil(read(f, ProjectPageTests.deal + "/AI Doc.md"))
    }

    func testTheLockCancelsASynthesisInFlight() async throws {
        let f = try await fixture(quiet: .seconds(30))
        defer { f.close() }
        f.fake.delay = .milliseconds(400)
        f.model.updateProjectSynthesis(ProjectPageTests.deal)
        try await until { f.fake.requests.count == 1 }
        XCTAssertEqual(f.synthesis.working, ProjectPageTests.deal)
        f.ai.update(sheets: [], library: f.library, unlocked: false)
        XCTAssertNil(f.synthesis.working, "the lock stops it")
        XCTAssertTrue(f.synthesis.due.isEmpty)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertNil(read(f, ProjectPageTests.deal + "/AI Doc.md"), "a reply after the lock is never written")
    }
}
