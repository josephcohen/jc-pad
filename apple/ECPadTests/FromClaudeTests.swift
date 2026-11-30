import XCTest

/// From Claude: the schema and prompt bounds, parsing and quote verification, the fingerprint
/// (thinking model and persona, not the reading model), per-device dismissals, the shared copy
/// and stale runs. Synthetic notes only (`InsightsTests`' journal and fake Claude).
@MainActor
final class FromClaudeTests: XCTestCase {
    private static let quote = InsightQuote(chunkID: "c1", quote: "Walked with Maya to the harbor.", day: "2026-10-05",
                                            path: "journal.md", title: "Journal")
    private static let notes = [
        ClaudeNote(kind: .reading, title: "The Natural History of Selborne", body: "A diary of one garden over decades.", quote: nil),
        ClaudeNote(kind: .question, title: "What is the lease for?", body: "You never say what you want from it.", quote: quote),
        ClaudeNote(kind: .provocation, title: "The garden is an alibi", body: "Planning beds may be how you avoid the call.", quote: nil)
    ]

    private func input(persona: AIPersona = .default, thinkingModel: String = "claude-opus-5-5") -> InsightsEngine.Input {
        let chunks = InsightsTests.chunks(120)
        return InsightsEngine.Input(chunks: chunks, summaries: InsightsTests.summaries(chunks), folders: InsightsTests.folders,
                                    today: InsightsTests.today, timeZone: InsightsTests.utc, thinkingModel: thinkingModel, persona: persona)
    }

    /// The digests' passage map and the id of the passage holding `text`.
    private func digests(containing text: String) throws -> (chunks: [String: AIChunk], id: String) {
        let chunks = InsightsTests.chunks(120)
        let digests = InsightsEngine.digests(chunks, summaries: InsightsTests.summaries(chunks))
        let id = try XCTUnwrap(digests.chunks.first { $0.value.text.contains(text) }?.key)
        return (digests.chunks, id)
    }

    private func encode(_ items: [[String: Any]]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: ["items": items]), as: UTF8.self)
    }

    // MARK: Schema and prompt

    func testSchemaAndPromptStateTheBounds() throws {
        let schema = LibraryAIFormat.fromClaude
        XCTAssertEqual(schema["required"] as? [String], ["items"])
        let items = try XCTUnwrap(schema["properties"] as? [String: Any])["items"] as? [String: Any]
        XCTAssertEqual(items?["description"] as? String, "At most 8 items, mixing the kinds.")
        let item = try XCTUnwrap(items?["items"] as? [String: Any])
        XCTAssertEqual(item["required"] as? [String], ["body", "evidence", "kind", "title"])
        XCTAssertEqual(item["additionalProperties"] as? Bool, false)
        let properties = try XCTUnwrap(item["properties"] as? [String: Any])
        XCTAssertEqual((properties["kind"] as? [String: Any])?["enum"] as? [String], ["reading", "question", "provocation", "parallel", "connection"])
        XCTAssertEqual((properties["title"] as? [String: Any])?["description"] as? String, "At most 80 characters.")
        XCTAssertEqual((properties["body"] as? [String: Any])?["description"] as? String, "At most 400 characters.")
        XCTAssertEqual((properties["evidence"] as? [String: Any])?["description"] as? String, "Zero or one exact quote; a connection needs one.")

        let persona = AIPersona(text: "PERSONA-MARKER")
        let system = InsightsEngine.fromClaudeSystem(today: "2026-10-05", persona: persona)
        XCTAssertTrue(system.hasPrefix(AIPrompts.safetyCore))
        for part in [AIPrompts.jsonRules, AIPrompts.fromClaudeRules, "How to read these notes:\nPERSONA-MARKER", "Today is 2026-10-05",
                     "At most 8 items", "each title at most 80 characters", "each body at most 400 characters", "no flattery, no summaries",
                     "a reading (book,", "a question you want to ask him", "a provocation", "a parallel", "a connection between notes written on different days"] {
            XCTAssertTrue(system.contains(part), part)
        }
        XCTAssertFalse(system.contains(AIPrompts.chatRules))
        XCTAssertEqual(ClaudeNote.Kind.allCases.map(\.label), ["Reading", "Question", "Provocation", "Parallel", "Connection"])
    }

    // MARK: Parsing

    func testRepliesKeepVerifiedQuotesAndDropUnsupportedConnections() throws {
        let (chunks, walk) = try digests(containing: "Walked with Maya to the harbor.")
        let long = String(repeating: "word ", count: 120)
        let raw = encode([
            ["kind": "question", "title": "What is the lease for?", "body": "You never say.",
             "evidence": [["chunkID": walk, "quote": "I will call the landlord about the lease."]]],
            ["kind": "parallel", "title": "Thoreau at Walden", "body": "He also walked to think.",
             "evidence": [["chunkID": walk, "quote": "Words that are not in the note."]]],
            ["kind": "connection", "title": "Unsupported", "body": "No quote verifies.",
             "evidence": [["chunkID": walk, "quote": "Words that are not in the note."]]],
            ["kind": "connection", "title": "No quote", "body": "Nothing cited.", "evidence": []],
            ["kind": "connection", "title": "Harbor and garden", "body": "Walks come before garden days.",
             "evidence": [["chunkID": "p999", "quote": "Walked with Maya"], ["chunkID": walk, "quote": "Walked with Maya to the harbor."]]],
            ["kind": "summary", "title": "Unknown kind", "body": "Dropped.", "evidence": []],
            ["kind": "reading", "title": "  ", "body": "No title.", "evidence": []],
            ["kind": " Provocation", "title": String(repeating: "T", count: 120), "body": long, "evidence": []]
        ])
        let notes = try InsightsEngine.claudeNotes(raw, chunks: chunks)
        XCTAssertEqual(notes.map(\.kind), [.question, .parallel, .connection, .provocation])
        XCTAssertEqual(notes[0].quote?.quote, "I will call the landlord about the lease.")
        XCTAssertEqual(notes[0].quote?.day, "2026-10-05", "Quotes are dated by where they sit")
        XCTAssertEqual(notes[0].quote?.path, "journal.md")
        XCTAssertNil(notes[1].quote, "An unverifiable quote is dropped and the item kept")
        XCTAssertEqual(notes[2].title, "Harbor and garden", "Connections need a verified quote")
        XCTAssertEqual(notes[2].quote?.quote, "Walked with Maya to the harbor.")
        XCTAssertEqual(notes[3].title.count, ClaudeNote.maxTitle)
        XCTAssertEqual(notes[3].body.count, ClaudeNote.maxBody)
        XCTAssertNotEqual(notes[0].id, notes[1].id)
        XCTAssertThrowsError(try InsightsEngine.claudeNotes("not json", chunks: chunks))
    }

    func testAtMostEightItems() throws {
        let raw = encode((1...12).map { ["kind": "question", "title": "Question \($0)", "body": "Why?", "evidence": []] })
        let notes = try InsightsEngine.claudeNotes(raw, chunks: [:])
        XCTAssertEqual(notes.map(\.title), (1...8).map { "Question \($0)" })
    }

    // MARK: Engine

    func testWrittenByTheThinkingModelAndKeyedOnPersonaAndThinkingModel() async throws {
        let reading = InsightsTests.Fake()
        let thinking = InsightsTests.Fake()
        let engine = InsightsEngine(structured: reading.transport, thinking: thinking.transport)
        let persona = AIPersona(text: "PERSONA-MARKER")
        let state = try await engine.run(input(persona: persona), previous: InsightsState(), isCurrent: { true }) { _, _ in }
        XCTAssertEqual(thinking.requests["fromClaude"], 1)
        XCTAssertNil(reading.requests["fromClaude"])
        let system = try XCTUnwrap(thinking.systems.first { $0.contains(AIPrompts.fromClaudeRules) })
        XCTAssertTrue(system.contains("How to read these notes:\nPERSONA-MARKER"), "Persona-voiced")
        XCTAssertFalse(reading.systems.contains { $0.contains("PERSONA-MARKER") }, "Factual sections stay persona-free")
        XCTAssertEqual(state.fromClaude.map(\.kind), [.question, .reading])
        XCTAssertEqual(state.fromClaude.first?.quote?.quote, "I will call the landlord about the lease.")
        XCTAssertNotNil(state.fingerprints["fromClaude"])

        // Unchanged: nothing requested. Another persona or thinking model: From Claude again,
        // while patterns stay cached. Daily picks have their own persona/model cache coverage.
        _ = try await engine.run(input(persona: persona), previous: state, isCurrent: { true }) { _, _ in }
        XCTAssertEqual(thinking.requests["patterns"], 1)
        XCTAssertEqual(thinking.requests["fromClaude"], 1)
        let repersoned = try await engine.run(input(persona: AIPersona(text: "Another reader")), previous: state, isCurrent: { true }) { _, _ in }
        XCTAssertEqual(thinking.requests["patterns"], 1)
        XCTAssertEqual(thinking.requests["fromClaude"], 2)
        _ = try await engine.run(input(persona: persona, thinkingModel: "claude-sonnet-5-5"), previous: repersoned, isCurrent: { true }) { _, _ in }
        XCTAssertEqual(thinking.requests["patterns"], 1)
        XCTAssertEqual(thinking.requests["fromClaude"], 3)
        XCTAssertEqual(reading.requests["people"], 1, "Other sections keep their result")

        // The reading model is not part of it (a new one discards the whole cache instead).
        var otherReader = state
        otherReader.model = "claude-haiku-5-5"
        _ = try await engine.run(input(persona: persona), previous: otherReader, isCurrent: { true }) { _, _ in }
        XCTAssertEqual(thinking.requests["fromClaude"], 3)
        let print = InsightsEngine.fromClaudePrint("digests", thinkingModel: "a", persona: persona)
        XCTAssertNotEqual(print, InsightsEngine.fromClaudePrint("digests", thinkingModel: "b", persona: persona))
        XCTAssertNotEqual(print, InsightsEngine.fromClaudePrint("digests", thinkingModel: "a", persona: .default))
        XCTAssertNotEqual(print, InsightsEngine.fromClaudePrint("other", thinkingModel: "a", persona: persona))
    }

    func testUnusableReplyIsRetriedOnceThenSkipped() async throws {
        let fake = InsightsTests.Fake()
        fake.unusable = ["fromClaude"]
        let state = try await InsightsEngine(structured: fake.transport).run(input(), previous: InsightsState(), isCurrent: { true }) { _, _ in }
        XCTAssertEqual(fake.requests["fromClaude"], 2)
        XCTAssertTrue(state.fromClaude.isEmpty)
        XCTAssertNil(state.fingerprints["fromClaude"], "Retried on the next run")
        XCTAssertFalse(state.patterns.isEmpty, "Other sections still arrive")
    }

    func testStaleRunPublishesNothing() async throws {
        let fake = InsightsTests.Fake()
        var current = true
        var published: [InsightsState] = []
        let thinking: AIStructuredRequest = { system, input, _ in
            if system.contains(AIPrompts.fromClaudeRules) { await MainActor.run { current = false } } // Locked mid-request.
            return fake.reply(system: system, input: input)
        }
        do {
            _ = try await InsightsEngine(structured: fake.transport, thinking: thinking).run(input(), previous: InsightsState(),
                                                                                             isCurrent: { current }) { state, _ in
                published.append(state)
            }
            XCTFail("A stale run throws")
        } catch is CancellationError {}
        XCTAssertEqual(fake.requests["fromClaude"], 1)
        XCTAssertTrue(published.allSatisfy { $0.fromClaude.isEmpty && $0.fingerprints["fromClaude"] == nil }, "No reply of a stale run is applied")
    }

    // MARK: Dismissals

    func testDismissalsFilterThePageNotTheStateAndPersist() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ec-from-claude-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("insights.json")
        var state = InsightsState(model: "claude-test")
        state.updated = Date(timeIntervalSince1970: 1_791_000_000)
        state.fromClaude = Self.notes
        try state.save(url)

        let insights = InsightsController(readsFromMac: false)
        insights.load(url, model: "claude-test")
        XCTAssertEqual(insights.fromClaude, Self.notes)
        insights.dismiss(Self.notes[1])
        XCTAssertEqual(insights.fromClaude, [Self.notes[0], Self.notes[2]], "Gone from the page at once")
        XCTAssertEqual(insights.state.fromClaude, Self.notes, "Never from the state")
        insights.dismiss(Self.notes[1])

        let file = dir.appendingPathComponent("from-claude-dismissed.json")
        XCTAssertEqual(ClaudeNoteDismissals.url(besideInsights: url), file)
        XCTAssertEqual(try JSONDecoder().decode([String].self, from: Data(contentsOf: file)), [Self.notes[1].id], "Ids only")
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("lease"), "No note text")

        let relaunched = InsightsController(readsFromMac: false)
        relaunched.load(url, model: "claude-test")
        XCTAssertEqual(relaunched.fromClaude.map(\.id), [Self.notes[0].id, Self.notes[2].id], "Remembered")
        relaunched.load(nil, model: "claude-test")
        XCTAssertNil(relaunched.dismissals)
        XCTAssertTrue(relaunched.fromClaude.isEmpty)
    }

    // MARK: Cache and shared copy

    func testCachesAndSharedCopiesWithoutItStillRead() throws {
        var state = InsightsState(model: "claude-test")
        state.updated = Date(timeIntervalSince1970: 1_791_000_000)
        state.fromClaude = Self.notes
        let cache = try JSONEncoder().encode(state)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: cache) as? [String: Any])
        XCTAssertNotNil(json.removeValue(forKey: "fromClaude"))
        let older = try JSONDecoder().decode(InsightsState.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertTrue(older.fromClaude.isEmpty, "A cache from before From Claude reads as empty")
        XCTAssertEqual(try JSONDecoder().decode(InsightsState.self, from: cache).fromClaude, Self.notes)

        let shared = try JSONEncoder().encode(XCTUnwrap(SharedInsights(state)))
        struct OldCopy: Decodable {
            let schema: Int; let updated: Date; let recent: [InsightItem]; let themes: [ThemeTrend]
            let people: [PersonTrend]; let patterns: [InsightItem]
        }
        XCTAssertEqual(try JSONDecoder().decode(OldCopy.self, from: shared).schema, 1, "Older readers ignore it")
        XCTAssertEqual(SharedInsights.decode(shared)?.state.fromClaude, Self.notes, "The iPhone shows it")
        XCTAssertEqual(SharedInsights.currentSchema, 1)

        state.fromClaude = []
        let without = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(XCTUnwrap(SharedInsights(state)))) as? [String: Any])
        XCTAssertNil(without["fromClaude"], "Omitted when empty")
        XCTAssertEqual(SharedInsights.decode(try JSONSerialization.data(withJSONObject: without))?.state.fromClaude, [])
    }
}
