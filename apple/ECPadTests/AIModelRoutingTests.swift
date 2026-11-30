import XCTest

/// Model roles: defaults, the one-time migration of the single legacy model, which change
/// discards the index, and which requests go to the thinking model. Synthetic notes only;
/// keys stay blank so the Keychain is never touched.
@MainActor
final class AIModelRoutingTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!
    private var root: URL!

    override func setUpWithError() throws {
        suite = "ec-ai-models-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-ai-models-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    func testDefaultsAndKnownModels() {
        XCTAssertEqual(AIModels.load(defaults: defaults), AIModels(reading: "claude-sonnet-5-5", thinking: "claude-opus-5-5"))
        XCTAssertEqual(AIModels.standard[.reading], "claude-sonnet-5-5")
        XCTAssertEqual(AIModels.standard[.thinking], "claude-opus-5-5")
        XCTAssertEqual(AIClient.defaultModel, AIModels.standard.reading)
        XCTAssertEqual(AIKnownModel.all.map(\.id), ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5", "claude-fable-5-2", "claude-fable-5-1", "gemini-4-neon", "gemini-4-argon"])
        XCTAssertEqual(AIKnownModel.all.filter { $0.provider == .anthropic }.count, 5)
        XCTAssertEqual(AIKnownModel.all.filter { $0.provider == .google }.map(\.name), ["Gemini 4 Neon", "Gemini 4 Argon"])
        XCTAssertEqual(AIKnownModel.named("claude-fable-5-2")?.priceLine, "$8 in · $40 out per million tokens")
        XCTAssertNil(AIKnownModel.named("claude-fable-5-1")?.priceLine)
        XCTAssertNil(AIKnownModel.named("gemini-4-neon")?.priceLine)
        XCTAssertNil(AIKnownModel.named("gemini-4-argon")?.priceLine)
        XCTAssertEqual(AIKnownModel.named("claude-sonnet-5-5")?.priceLine, "$2 in · $10 out per million tokens")
        XCTAssertEqual(AIKnownModel.named("claude-haiku-5-5")?.priceLine, "$0.10 in · $0.50 out per million tokens")
        XCTAssertEqual(AIModelRole.reading.title, "Reading model")
        XCTAssertEqual(AIModelRole.reading.detail, "Claude's reading, margin notes, filing and tags")
        XCTAssertEqual(AIModelRole.thinking.detail, "answers, Analyze, Synthesize, Write It Up, the AI Doc, Insights")
        XCTAssertNil(defaults.object(forKey: AIModels.readingKey), "Loading defaults writes nothing")
    }

    func testLegacyModelMigratesToReadingOnce() throws {
        defaults.set("  claude-custom-reader \n", forKey: AIModels.legacyKey)
        let models = AIModels.load(defaults: defaults)
        XCTAssertEqual(models, AIModels(reading: "claude-custom-reader", thinking: "claude-opus-5-5"))
        XCTAssertNil(defaults.object(forKey: AIModels.legacyKey), "The legacy key is removed")
        XCTAssertEqual(defaults.string(forKey: AIModels.readingKey), "claude-custom-reader")
        XCTAssertEqual(defaults.string(forKey: AIModels.thinkingKey), "claude-opus-5-5")
        // A legacy key written later (an older build) never overrides the saved roles.
        defaults.set("claude-older", forKey: AIModels.legacyKey)
        XCTAssertEqual(AIModels.load(defaults: defaults).reading, "claude-custom-reader")
        // The controller reads the migrated value too.
        let legacy = try XCTUnwrap(UserDefaults(suiteName: suite + "-legacy"))
        defer { legacy.removePersistentDomain(forName: suite + "-legacy") }
        legacy.set("claude-custom-reader", forKey: AIModels.legacyKey)
        let ai = LibraryAIController(requestProvider: { nil }, location: { _ in self.root.appendingPathComponent("index.json") }, defaults: legacy)
        XCTAssertEqual(ai.modelName, "claude-custom-reader")
        XCTAssertEqual(ai.models.thinking, "claude-opus-5-5")
        XCTAssertNil(legacy.object(forKey: AIModels.legacyKey))
    }

    func testLegacyOpusMigratesToTheStandardPair() throws {
        // The owner's live value: Opus reads nothing; the economical model reads and Opus 5.5 thinks.
        for legacy in ["claude-opus-5", " Claude-Opus-4-1 "] {
            let roles = try XCTUnwrap(UserDefaults(suiteName: suite + "-opus"))
            defer { roles.removePersistentDomain(forName: suite + "-opus") }
            roles.set(legacy, forKey: AIModels.legacyKey)
            XCTAssertEqual(AIModels.load(defaults: roles), .standard, legacy)
            XCTAssertNil(roles.object(forKey: AIModels.legacyKey))
            XCTAssertEqual(roles.string(forKey: AIModels.readingKey), "claude-sonnet-5-5")
            XCTAssertEqual(roles.string(forKey: AIModels.thinkingKey), "claude-opus-5-5")
        }
        // Sonnet and Haiku stay the reading model.
        for legacy in ["claude-sonnet-5", "claude-haiku-5-5"] {
            let roles = try XCTUnwrap(UserDefaults(suiteName: suite + "-other"))
            defer { roles.removePersistentDomain(forName: suite + "-other") }
            roles.set(legacy, forKey: AIModels.legacyKey)
            XCTAssertEqual(AIModels.load(defaults: roles), AIModels(reading: legacy, thinking: "claude-opus-5-5"))
        }
        // The controller starts on the Sonnet reading model, so an Opus-built index rebuilds once.
        defaults.set("claude-opus-5", forKey: AIModels.legacyKey)
        let cache = root.appendingPathComponent("opus/index.json")
        let ai = LibraryAIController(requestProvider: { nil }, location: { _ in cache }, defaults: defaults)
        defer { ai.cancel() }
        let chunk = try XCTUnwrap(AICorpus.chunks(from: [sheet()]).first)
        try AIIndexState(model: "claude-opus-5", summaries: [chunk.id: AIChunkSummary(id: chunk.id, summary: "Opus", evidence: [])]).save(cache)
        XCTAssertEqual(ai.modelName, "claude-sonnet-5-5")
        ai.update(sheets: [sheet()], library: root, unlocked: true)
        XCTAssertNil(ai.state.summaries[chunk.id], "The Opus index is not kept")
    }

    func testEmptyValuesFallBackToStandard() {
        defaults.set("   ", forKey: AIModels.readingKey)
        defaults.set("", forKey: AIModels.thinkingKey)
        XCTAssertEqual(AIModels.load(defaults: defaults), .standard)
        AIModels(reading: " claude-haiku-5-5 ", thinking: "\n").save(defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: AIModels.readingKey), "claude-haiku-5-5")
        XCTAssertEqual(defaults.string(forKey: AIModels.thinkingKey), "claude-opus-5-5")
    }

    // MARK: Controller

    private func sheet() -> SheetMeta {
        SheetMeta(path: "note.md", title: "Synthetic", excerpt: "", mtime: .distantPast, group: "", content: "A synthetic connection.")
    }

    /// A controller over a saved index with one summary, unlocked and idle (Library AI off).
    private func controller(_ roles: ((AIModelRole) -> AIRequest?)? = nil) async throws -> (LibraryAIController, AIChunk) {
        let cache = root.appendingPathComponent("analysis/index.json")
        let ai = LibraryAIController(requestProvider: roles ?? { _ in nil }, location: { _ in cache }, defaults: defaults)
        let chunk = try XCTUnwrap(AICorpus.chunks(from: [sheet()]).first)
        try AIIndexState(model: ai.modelName, summaries: [chunk.id: AIChunkSummary(id: chunk.id, summary: "Kept", evidence: [])]).save(cache)
        ai.update(sheets: [sheet()], library: root, unlocked: true)
        await ai.waitForStateLoad()
        XCTAssertEqual(ai.state.summaries[chunk.id]?.summary, "Kept")
        return (ai, chunk)
    }

    func testThinkingChangeKeepsTheIndex() async throws {
        let (ai, chunk) = try await controller()
        defer { ai.cancel() }
        ai.configure(key: "", models: AIModels(reading: ai.modelName, thinking: "claude-haiku-5-5"))
        XCTAssertNil(ai.error)
        XCTAssertEqual(ai.models.thinking, "claude-haiku-5-5")
        XCTAssertEqual(ai.state.summaries[chunk.id]?.summary, "Kept", "A thinking change discards nothing")
        XCTAssertEqual(ai.state.model, AIModels.standard.reading)
        XCTAssertEqual(defaults.string(forKey: AIModels.thinkingKey), "claude-haiku-5-5")
        XCTAssertEqual(defaults.string(forKey: AIModels.readingKey), AIModels.standard.reading)
    }

    func testReadingChangeDiscardsTheIndex() async throws {
        let (ai, chunk) = try await controller()
        defer { ai.cancel() }
        ai.configure(key: "", model: " claude-haiku-5-5 ")
        XCTAssertNil(ai.error)
        XCTAssertEqual(ai.modelName, "claude-haiku-5-5")
        XCTAssertEqual(ai.models.thinking, AIModels.standard.thinking, "configure(key:model:) changes only the reading model")
        XCTAssertNil(ai.state.summaries[chunk.id], "A reading change starts the index over")
        XCTAssertEqual(ai.state.model, "claude-haiku-5-5")
        XCTAssertEqual(defaults.string(forKey: AIModels.readingKey), "claude-haiku-5-5")
        // A blank model is refused and changes nothing.
        ai.configure(key: "", models: AIModels(reading: "claude-haiku-5-5", thinking: "  "))
        XCTAssertEqual(ai.error, "Enter a model name.")
        XCTAssertEqual(ai.models.thinking, AIModels.standard.thinking)
    }

    func testRoleTransportsReachTheProvider() async throws {
        var asked: [AIModelRole] = []
        let (ai, _) = try await controller { role in asked.append(role); return nil }
        defer { ai.cancel() }
        XCTAssertNil(ai.structuredClient())
        XCTAssertNil(ai.structuredClient(role: .thinking))
        XCTAssertNil(ai.requestForNoteSummary())
        XCTAssertEqual(asked, [.reading, .thinking, .reading])
    }

    // MARK: Insights

    func testPatternsUseTheThinkingTransportAndThemesTheReadingOne() async throws {
        let reading = InsightsTests.Fake()
        let thinking = InsightsTests.Fake()
        let chunks = InsightsTests.chunks(120)
        let input = InsightsEngine.Input(chunks: chunks, summaries: InsightsTests.summaries(chunks), folders: InsightsTests.folders,
                                         today: InsightsTests.today, timeZone: InsightsTests.utc)
        let state = try await InsightsEngine(structured: reading.transport, thinking: thinking.transport)
            .run(input, previous: InsightsState(), isCurrent: { true }) { _, _ in }
        XCTAssertEqual(thinking.requests, ["patterns": 1, "fromClaude": 1, "picks": 1], "Patterns, From Claude and daily picks go to the thinking model")
        XCTAssertNil(reading.requests["patterns"])
        XCTAssertNil(reading.requests["fromClaude"])
        XCTAssertNil(reading.requests["picks"])
        XCTAssertGreaterThan(reading.requests["theme"] ?? 0, 0)
        XCTAssertEqual(reading.requests["assign"], 1)
        XCTAssertEqual(reading.requests["recent"], 1)
        XCTAssertEqual(reading.requests["people"], 1)
        XCTAssertEqual(state.patterns.map(\.title), ["Garden and company"])
        XCTAssertEqual(state.themes.map(\.name), ["Garden"])
    }
}

final class AIProviderRouterTests: XCTestCase {
    private actor Calls {
        var values: [String] = []
        func add(_ value: String) { values.append(value) }
    }

    private func router(calls: Calls, failure: LibraryAIError? = nil) -> AIRouter {
        AIRouter(
            key: { provider in provider == .anthropic ? "anthropic-key" : "google-key" },
            transport: { provider, key, model in
                AITransport(
                    generate: { _, _, schema in
                        await calls.add("generate:\(provider.rawValue):\(key):\(model):\(schema == nil ? "plain" : "json")")
                        if let failure { throw failure }
                        return #"{"reflection":"Reader","questions":[],"connections":[]}"#
                    },
                    stream: { _, _, _ in
                        AsyncThrowingStream { continuation in
                            Task {
                                await calls.add("stream:\(provider.rawValue):\(key):\(model)")
                                if let failure { continuation.finish(throwing: failure) }
                                else { continuation.yield("Draft"); continuation.finish() }
                            }
                        }
                    },
                    live: { _ in AsyncThrowingStream { $0.finish() } }
                )
            }
        )
    }

    func testStreamedDraftRoutesToBothProviders() async throws {
        for (model, provider) in [("claude-opus-5-5", "Anthropic"), ("gemini-4-argon", "Google")] {
            let calls = Calls()
            let stream = try XCTUnwrap(router(calls: calls).stream(model: model, maxTokens: DraftEngine.maxTokens))
            var text = ""
            for try await piece in stream("System", [ChatMessage(role: .user, text: "Draft")]) { text += piece }
            XCTAssertEqual(text, "Draft")
            let values = await calls.values
            XCTAssertEqual(values, ["stream:\(provider):\(provider == "Anthropic" ? "anthropic-key" : "google-key"):\(model)"])
        }
    }

    func testStructuredReadingRoutesToBothProviders() async throws {
        for model in ["claude-sonnet-5-5", "gemini-4-argon"] {
            let calls = Calls()
            let request = try XCTUnwrap(router(calls: calls).structured(model: model))
            _ = try await request("System", "Note", ReadingEngine.schema)
            let provider = AIKnownModel.named(model)?.provider.rawValue
            let values = await calls.values
            XCTAssertEqual(values.first?.components(separatedBy: ":").first, "generate")
            XCTAssertTrue(values.first?.contains(":\(provider!):") == true)
            XCTAssertTrue(values.first?.hasSuffix(":json") == true)
        }
    }

    func testProviderErrorIsPreserved() async throws {
        let calls = Calls()
        let request = try XCTUnwrap(router(calls: calls, failure: .http(429)).structured(model: "gemini-4-argon"))
        do {
            _ = try await request("System", "Note", ReadingEngine.schema)
            XCTFail("The provider error must reach the existing user-facing mapping")
        } catch let error as LibraryAIError {
            XCTAssertEqual(error, .http(429))
            XCTAssertEqual(error.localizedDescription, LibraryAIError.http(429).localizedDescription)
        }
    }

    func testMissingProviderKeyReturnsNoTransport() {
        var requestedProviders: [AIProvider] = []
        let router = AIRouter(key: { $0 == .anthropic ? "key" : nil }, transport: { _, _, _ in
            requestedProviders.append(.anthropic)
            return AITransport(generate: { _, _, _ in "" }, stream: { _, _, _ in AsyncThrowingStream { $0.finish() } }, live: { _ in AsyncThrowingStream { $0.finish() } })
        })
        XCTAssertNotNil(router.structured(model: "claude-opus-5-5"))
        XCTAssertNil(router.structured(model: "gemini-4-argon"))
        XCTAssertEqual(requestedProviders, [.anthropic], "A transport without a key must not be created")
    }
}
