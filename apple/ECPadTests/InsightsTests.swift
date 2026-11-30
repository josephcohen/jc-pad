import XCTest

/// Insights: local month buckets, theme counts, mentions and On this day; the engine's dated,
/// verified quotes, retry/skip, incremental sections and stale-reply handling. Synthetic notes only.
@MainActor
final class InsightsTests: XCTestCase {
    static let journal = """
    # Journal

    ## October 5, 2026

    Walked with Maya to the harbor. I will call the landlord about the lease.

    ## October 1, 2026

    Planning the garden beds.

    ## September 5, 2026

    Garden seedlings again. Maya visited.

    ## August 5, 2026

    First garden day.
    """
    static let today = WrittenDate.parse("2026-10-05")!.addingTimeInterval(12 * 3600)
    static let utc = TimeZone(secondsFromGMT: 0)!

    static func sheets() -> [SheetMeta] {
        let modified = WrittenDate.parse("2026-09-20")!.addingTimeInterval(12 * 3600)
        return [
            SheetMeta(path: "journal.md", title: "Journal", excerpt: "", mtime: modified, group: "", content: journal),
            SheetMeta(path: "work.md", title: "Work review", excerpt: "", mtime: modified, group: "",
                      content: "# Work review\n\nShipped the launch checklist.")
        ]
    }
    static func chunks(_ max: Int = 6000) -> [AIChunk] { AICorpus.chunks(from: sheets(), maxCharacters: max, today: today) }
    /// Every prose line of a passage is one of its summary's quotes.
    static func summaries(_ chunks: [AIChunk]) -> [String: AIChunkSummary] {
        Dictionary(uniqueKeysWithValues: chunks.map { chunk in
            let lines = chunk.text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            return (chunk.id, AIChunkSummary(id: chunk.id, summary: "Synthetic summary.",
                                            evidence: lines.map { AIEvidence(chunkID: chunk.id, quote: $0) }))
        })
    }
    static let folders = [AIFolder(name: "Garden", explanation: "Growing things", paths: ["journal.md"]),
                          AIFolder(name: "Work", explanation: "Work", paths: ["work.md"])]

    // MARK: Local

    func testMonthsAndSeries() {
        XCTAssertEqual(Insights.months(endingAt: "2026-02", count: 4), ["2025-11", "2025-12", "2026-01", "2026-02"])
        let trend = ThemeTrend(name: "A", explanation: "", monthCounts: ["2026-01": 2, "2025-11": 1], first: "2025-11-02", latest: "2026-01-09", passages: 3)
        XCTAssertEqual(trend.series(endingAt: "2026-02", count: 4), [1, 0, 2, 0])
        XCTAssertEqual(trend.series(endingAt: "2026-10").count, 12)
        XCTAssertEqual(Insights.days(from: "2026-09-05", to: "2026-10-05"), 30)
    }

    func testPassagesAreCutByDayAndOrderedByWrittenDay() {
        let passages = Insights.passages(Self.chunks())
        XCTAssertEqual(passages.map(\.day), ["2026-08-05", "2026-09-05", "2026-09-20", "2026-10-01", "2026-10-05"],
                       "Heading-only pieces (the title) are not passages; the undated note takes its file date")
        XCTAssertTrue(passages[1].text.contains("Garden seedlings again."))
        XCTAssertEqual(passages[2].path, "work.md")
    }

    func testThemeCountsUsePassageThemesForMultiDayNotes() {
        let chunks = Self.chunks()
        XCTAssertEqual(Insights.multiDayPaths(chunks), ["journal.md"])
        let journal = chunks.first { $0.path == "journal.md" }!
        // Unsorted journal passages are not counted yet; the one-day note takes its folder.
        XCTAssertTrue(Insights.themeTrends(folders: Self.folders, chunks: chunks, passageThemes: [:]).isEmpty, "Work has one passage only")
        let trends = Insights.themeTrends(folders: Self.folders, chunks: chunks, passageThemes: [journal.id: "Garden"])
        XCTAssertEqual(trends.map(\.name), ["Garden"])
        XCTAssertEqual(trends[0].monthCounts, ["2026-08": 1, "2026-09": 1, "2026-10": 2])
        XCTAssertEqual(trends[0].series(endingAt: "2026-10", count: 3), [1, 1, 2])
        XCTAssertEqual(trends[0].first, "2026-08-05")
        XCTAssertEqual(trends[0].latest, "2026-10-05")
    }

    func testOnThisDayAndMentions() {
        let quotes = Insights.onThisDay(Self.chunks(), today: "2026-10-05")
        XCTAssertEqual(quotes.map(\.day), ["2026-09-05", "2026-08-05"])
        XCTAssertEqual(quotes.first?.quote, "Garden seedlings again. Maya visited.")
        for quote in quotes { XCTAssertTrue(Self.journal.contains(quote.quote), "On this day quotes are exact text") }
        let found = Insights.mentions(of: ["Maya"], in: Insights.passages(Self.chunks()))
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(found.last, "2026-10-05")
        XCTAssertEqual(Insights.mentions(of: ["May"], in: Insights.passages(Self.chunks())).count, 0, "Whole words only")
        XCTAssertEqual(Insights.excerpt("## Head\n\n- [ ] Buy seeds for spring\n", limit: 240), "Buy seeds for spring")
        XCTAssertEqual(Insights.excerpt("one two three four", limit: 9), "one two")
    }

    // MARK: Engine

    /// A fake Claude: answers each Insights prompt from its own input, counting requests. Main-actor
    /// bound: the engine's requests run concurrently, so its counters must not race.
    @MainActor
    final class Fake {
        var requests: [String: Int] = [:]
        var inputs: [String: String] = [:]
        var systems: [String] = []
        var unusable: Set<String> = []

        func reply(system: String, input: String) -> String {
            systems.append(system)
            let kind = system.contains("today's picks for Eddie") ? "picks"
                : system.contains("things you would like Eddie to see") ? "fromClaude"
                : system.contains("\"recent\" holds") ? "recent"
                : system.contains("earliest and the most recent") ? "theme"
                : system.contains("Find the people") ? "people"
                : system.contains("Synthesize the most useful") ? "patterns"
                : system.contains("passages of long notes") ? "assign" : "other"
            requests[kind, default: 0] += 1
            inputs[kind] = input
            if unusable.contains(kind) { return "not json" }
            let object = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) ?? [:]
            func rows(_ key: String) -> [[String: Any]] { (object as? [String: Any])?[key] as? [[String: Any]] ?? [] }
            func id(in list: [[String: Any]], containing text: String) -> String {
                list.first { row in
                    (row["text"] as? String)?.contains(text) == true || (row["quotes"] as? [String])?.contains(text) == true
                }?["id"] as? String ?? "missing"
            }
            func encode(_ value: Any) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: value), as: UTF8.self) }
            switch kind {
            case "recent":
                let recent = rows("recent")
                let loop = id(in: recent, containing: "I will call the landlord about the lease.")
                return encode(["items": [
                    ["kind": "Open loop", "title": "Call the landlord", "body": "You said you would call the landlord.",
                     "evidence": [["chunkID": loop, "quote": "I will call the landlord about the lease."],
                                  ["chunkID": loop, "quote": "Words that are not in the note."]]],
                    ["kind": "New", "title": "Unsupported", "body": "No quote verifies.",
                     "evidence": [["chunkID": "r99", "quote": "Planning the garden beds."]]]
                ]])
            case "theme":
                let early = rows("early").first
                let line = (early?["text"] as? String ?? "").split(whereSeparator: \.isNewline)
                    .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty && !$0.hasPrefix("#") } ?? ""
                return encode(["change": "From a first day to a routine.", "evidence": [["chunkID": early?["id"] ?? "a1", "quote": line]]])
            case "people", "patterns":
                let digests = (object as? [[String: Any]]) ?? []
                let walk = id(in: digests, containing: "Walked with Maya to the harbor. I will call the landlord about the lease.")
                let seed = id(in: digests, containing: "Garden seedlings again. Maya visited.")
                if kind == "people" {
                    return encode(["people": [["name": "Maya", "aliases": [], "change": "Maya appears more often.",
                                               "evidence": [["chunkID": walk, "quote": "Walked with Maya to the harbor."]]]]])
                }
                return encode(["insights": [
                    ["title": "Garden and company", "body": "Visits and garden days go together.",
                     "evidence": [["chunkID": walk, "quote": "Walked with Maya to the harbor."],
                                  ["chunkID": seed, "quote": "Garden seedlings again."]]],
                    ["title": "One day only", "body": "Cites a single day.",
                     "evidence": [["chunkID": walk, "quote": "Walked with Maya to the harbor."]]]
                ]])
            case "fromClaude":
                let digests = (object as? [[String: Any]]) ?? []
                let walk = id(in: digests, containing: "Walked with Maya to the harbor. I will call the landlord about the lease.")
                return encode(["items": [
                    ["kind": "question", "title": "What is the lease for?", "body": "You plan to call about the lease but never say what you want.",
                     "evidence": [["chunkID": walk, "quote": "I will call the landlord about the lease."]]],
                    ["kind": "connection", "title": "Unsupported", "body": "No quote verifies.",
                     "evidence": [["chunkID": walk, "quote": "Words that are not in the note."]]],
                    ["kind": "reading", "title": "The Natural History of Selborne", "body": "A diary of one garden over decades.", "evidence": []]
                ]])
            case "picks":
                let passages = rows("passages")
                let walk = id(in: passages, containing: "Walked with Maya to the harbor. I will call the landlord about the lease.")
                let avoid = (object as? [String: Any])?["avoid"] as? [String] ?? []
                let first: [[String: Any]] = [
                    ["kind": "learn", "title": "How lease renewals are negotiated", "body": "You keep putting off the landlord call. Start with what a renewal can include.",
                     "evidence": [["chunkID": walk, "quote": "I will call the landlord about the lease."]]],
                    ["kind": "try", "title": "Make the call before the walk", "body": "Ten minutes, first thing tomorrow.", "evidence": []],
                    ["kind": "read", "title": "The Natural History of Selborne", "body": "Gilbert White's garden diary.",
                     "evidence": [["chunkID": walk, "quote": "Words that are not in the note."]]],
                    ["kind": "essay", "title": "Unknown kind", "body": "Dropped.", "evidence": []]
                ]
                let next: [[String: Any]] = [
                    ["kind": "learn", "title": "How lease renewals are negotiated", "body": "A repeat.", "evidence": []],
                    ["kind": "idea", "title": "A garden log with photos", "body": "Your garden days recur every September.", "evidence": []]
                ]
                return encode(["picks": avoid.isEmpty ? first : next])
            case "assign":
                let list = (object as? [[String: Any]]) ?? []
                return encode(["assignments": list.map { ["id": $0["id"] as? String ?? "", "folder": "Garden"] }])
            default:
                return "{}"
            }
        }
        var transport: AIStructuredRequest { { [self] system, input, _ in await MainActor.run { reply(system: system, input: input) } } }
    }

    private func input(_ chunks: [AIChunk]) -> InsightsEngine.Input {
        InsightsEngine.Input(chunks: chunks, summaries: Self.summaries(chunks), folders: Self.folders, today: Self.today, timeZone: Self.utc)
    }

    func testEngineWritesDatedVerifiedSections() async throws {
        let fake = Fake()
        let chunks = Self.chunks(120)
        XCTAssertGreaterThan(chunks.filter { $0.path == "journal.md" }.count, 1, "The journal spans several passages")
        var published = 0
        let state = try await InsightsEngine(structured: fake.transport).run(input(chunks), previous: InsightsState(), isCurrent: { true }) { _, _ in published += 1 }
        XCTAssertGreaterThan(published, 1)
        XCTAssertNotNil(state.updated)
        // This week and month: the unverifiable quote and the item without a valid quote are dropped.
        XCTAssertEqual(state.recent.map(\.label), ["Open loop"])
        XCTAssertEqual(state.recent.first?.quotes.map(\.quote), ["I will call the landlord about the lease."])
        XCTAssertEqual(state.recent.first?.quotes.first?.day, "2026-10-05")
        XCTAssertEqual(state.recent.first?.quotes.first?.path, "journal.md")
        // Every prompt is told today and sees dated passages in written order.
        XCTAssertTrue(fake.systems.allSatisfy { $0.contains("Today is 2026-10-05") })
        let recentInput = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(fake.inputs["recent"]).utf8)) as? [String: Any])
        let recentDays = (recentInput["recent"] as? [[String: Any]] ?? []).compactMap { $0["day"] as? String }
        XCTAssertEqual(recentDays, recentDays.sorted())
        XCTAssertEqual(Set(recentDays), ["2026-09-20", "2026-10-01", "2026-10-05"])
        XCTAssertEqual((recentInput["earlier"] as? [[String: Any]] ?? []).compactMap { $0["day"] as? String }, ["2026-08-05", "2026-09-05"])
        // Themes: journal passages sorted by request, counted locally by written month.
        XCTAssertEqual(fake.requests["assign"], 1)
        XCTAssertEqual(state.themes.map(\.name), ["Garden"])
        XCTAssertEqual(state.themes.first?.monthCounts, ["2026-08": 1, "2026-09": 1, "2026-10": 2])
        XCTAssertEqual(state.themes.first?.change, "From a first day to a routine.")
        XCTAssertEqual(state.themes.first?.quotes.first?.day, "2026-08-05")
        // People: names from Claude, mention counts and last day computed locally.
        XCTAssertEqual(state.people.map(\.name), ["Maya"])
        XCTAssertEqual(state.people.first?.mentions, 2)
        XCTAssertEqual(state.people.first?.lastDay, "2026-10-05")
        // Patterns: hypotheses citing at least two different days.
        XCTAssertEqual(state.patterns.map(\.title), ["Garden and company"])
        XCTAssertEqual(state.patterns.first?.label, InsightsEngine.hypothesis)
        XCTAssertEqual(state.patterns.first?.quotes.map(\.day), ["2026-09-05", "2026-10-05"])
        XCTAssertEqual(state.writtenDays.count, chunks.count)

        // Unchanged notes: nothing is requested again; Refresh (force) writes every section again.
        let before = fake.requests.values.reduce(0, +)
        let again = try await InsightsEngine(structured: fake.transport).run(input(chunks), previous: state, isCurrent: { true }) { _, _ in }
        XCTAssertEqual(fake.requests.values.reduce(0, +), before, "Unchanged inputs make no requests")
        XCTAssertEqual(again.recent, state.recent)
        XCTAssertEqual(again.themes, state.themes)
        _ = try await InsightsEngine(structured: fake.transport).run(input(chunks), previous: state, force: true, isCurrent: { true }) { _, _ in }
        XCTAssertEqual(fake.requests["recent"], 2)
        XCTAssertEqual(fake.requests["people"], 2)
        XCTAssertEqual(fake.requests["assign"], 1, "Sorted passages keep their theme")
    }

    func testUnusableSectionIsRetriedOnceThenSkipped() async throws {
        let fake = Fake()
        fake.unusable = ["patterns"]
        let state = try await InsightsEngine(structured: fake.transport).run(input(Self.chunks()), previous: InsightsState(), isCurrent: { true }) { _, _ in }
        XCTAssertEqual(fake.requests["patterns"], 2)
        XCTAssertTrue(state.patterns.isEmpty)
        XCTAssertNil(state.fingerprints["patterns"], "A skipped section is retried on the next run")
        XCTAssertFalse(state.people.isEmpty, "Other sections still arrive")
    }

    func testStaleRunPublishesNothingMore() async throws {
        let fake = Fake()
        var current = true
        var published: [InsightsState] = []
        let transport: AIStructuredRequest = { system, input, _ in
            await MainActor.run { current = false } // Library changed or locked while the request was in flight.
            return fake.reply(system: system, input: input)
        }
        do {
            _ = try await InsightsEngine(structured: transport).run(input(Self.chunks()), previous: InsightsState(), isCurrent: { current }) { state, _ in
                published.append(state)
            }
            XCTFail("A stale run throws")
        } catch is CancellationError {}
        XCTAssertTrue(published.allSatisfy { $0.recent.isEmpty && $0.people.isEmpty }, "No reply of a stale run is applied")
    }

    // MARK: Controller

    private func library() throws -> (root: URL, stateURL: URL, defaults: UserDefaults, suite: String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-insights-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for sheet in Self.sheets() { try Data(sheet.content.utf8).write(to: root.appendingPathComponent(sheet.path)) }
        let stateURL = root.appendingPathComponent("test-ai/index.json")
        let suite = "ec-insights-\(UUID().uuidString)"
        return (root, stateURL, UserDefaults(suiteName: suite)!, suite)
    }

    /// An analyzed cache (summaries for every passage) and Library AI on, so a run starts at once.
    private func seed(_ stateURL: URL, root: URL) throws {
        let chunks = AICorpus.chunks(from: try LibraryStore(root: root).scan().sheets)
        var cache = AIIndexState()
        cache.summaries = Self.summaries(chunks)
        cache.folders = Self.folders
        cache.fingerprint = LibraryAIEngine.fingerprint(chunks)
        try cache.save(stateURL)
        try Data(#"{"enabled":true}"#.utf8).write(to: stateURL.deletingLastPathComponent().appendingPathComponent("settings.json"))
    }

    private func spin(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    func testControllerWritesAfterAnalysisOnceADayAndDropsStaleReplies() throws {
        let (root, stateURL, defaults, suite) = try library()
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        try seed(stateURL, root: root)
        let fake = Fake()
        var delay: Duration = .zero
        let ai = LibraryAIController(requestProvider: { { system, input in
            try await Task.sleep(for: await MainActor.run { delay })
            return fake.reply(system: system, input: input)
        } }, location: { _ in stateURL }, defaults: defaults, now: { Self.today }, insightsDelay: .zero)
        defer { ai.cancel(); ai.insights.cancel() }
        let sheets = try LibraryStore(root: root).scan().sheets
        ai.update(sheets: sheets, library: root, unlocked: true)
        for _ in 0..<100 where ai.insights.state.updated == nil { spin(0.05) }
        XCTAssertNotNil(ai.insights.state.updated, "Insights follow a completed (here: already complete) analysis")
        let insightsURL = stateURL.deletingLastPathComponent().appendingPathComponent("insights.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: insightsURL.path))
        XCTAssertEqual(ai.insights.state.recent.first?.quotes.first?.day, "2026-10-05")
        XCTAssertEqual(ai.insights.state.todayDay, "2026-10-05", "today's picks came with the run")
        XCTAssertFalse(ai.insights.today.isEmpty)
        XCTAssertFalse(ai.insights.isDue, "Written today: not due again")
        let count = fake.requests.values.reduce(0, +)
        ai.insights.runIfDue()
        XCTAssertEqual(fake.requests.values.reduce(0, +), count)

        // A Refresh whose replies arrive after a lock is discarded.
        delay = .milliseconds(300)
        let written = ai.insights.state.updated
        ai.insights.refresh()
        XCTAssertTrue(ai.insights.isWorking)
        ai.update(sheets: sheets, library: root, unlocked: false)
        XCTAssertFalse(ai.insights.isWorking)
        spin(0.8)
        XCTAssertEqual(ai.insights.state.updated, written, "The stale run's replies were dropped")

        // A fresh controller (or iOS) reads the cache without any request.
        let reader = LibraryAIController(requestProvider: { XCTFail("Reading insights makes no request"); return nil },
                                         location: { _ in stateURL }, defaults: defaults)
        reader.update(sheets: sheets, library: root, unlocked: false)
        XCTAssertEqual(reader.insights.state.recent, ai.insights.state.recent)
        XCTAssertEqual(reader.insights.state.people.first?.name, "Maya")
        XCTAssertFalse(reader.insights.canRefresh, "Locked: nothing can be requested")
    }

    func testCacheForAnotherModelIsIgnored() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ec-insights-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        var state = InsightsState(model: "model-a")
        state.updated = Date()
        state.people = [PersonTrend(name: "Maya", mentions: 1, lastDay: "2026-10-05", change: "", quotes: [])]
        try state.save(url)
        XCTAssertEqual(InsightsState.load(url, model: "model-a").people.count, 1)
        XCTAssertTrue(InsightsState.load(url, model: "model-b").people.isEmpty)
        XCTAssertNil(InsightsState.load(url, model: "model-b").updated)
    }

    // MARK: For You Today

    func testDailyPicksAreWrittenOncePerDayAndNeverRepeat() async throws {
        let fake = Fake()
        let chunks = Self.chunks(120)
        let state = try await InsightsEngine(structured: fake.transport).run(input(chunks), previous: InsightsState(), isCurrent: { true }) { _, _ in }
        XCTAssertEqual(fake.requests["picks"], 1)
        XCTAssertEqual(state.today.map(\.kind), [.learn, .experiment, .read], "an unknown kind is dropped; \"try\" reads as Try")
        XCTAssertEqual(state.today.first?.quote?.quote, "I will call the landlord about the lease.")
        XCTAssertEqual(state.today.first?.quote?.day, "2026-10-05")
        XCTAssertNil(state.today[2].quote, "an unverifiable quote is dropped, the pick kept")
        XCTAssertEqual(state.todayDay, "2026-10-05")
        XCTAssertEqual(state.pickHistory.map(\.title), state.today.map(\.title))
        let system = try XCTUnwrap(fake.systems.first { $0.contains("today's picks for Eddie") })
        XCTAssertTrue(system.contains("Today is 2026-10-05"))
        let firstInput = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(fake.inputs["picks"]).utf8)) as? [String: Any])
        XCTAssertEqual(firstInput["avoid"] as? [String], [])
        XCTAssertFalse((firstInput["passages"] as? [[String: Any]] ?? []).isEmpty)

        // The same day: the picks stay (no request), even after a forced-free rerun.
        let again = try await InsightsEngine(structured: fake.transport).run(input(chunks), previous: state, isCurrent: { true }) { _, _ in }
        XCTAssertEqual(fake.requests["picks"], 1)
        XCTAssertEqual(again.today, state.today)

        // The next day: new picks, told to avoid every earlier one; a repeat is dropped anyway.
        var tomorrow = input(chunks)
        tomorrow.today = Self.today.addingTimeInterval(24 * 3600)
        let next = try await InsightsEngine(structured: fake.transport).run(tomorrow, previous: again, isCurrent: { true }) { _, _ in }
        XCTAssertEqual(fake.requests["picks"], 2)
        let nextInput = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(fake.inputs["picks"]).utf8)) as? [String: Any])
        XCTAssertEqual(nextInput["avoid"] as? [String], state.today.map(\.title))
        XCTAssertEqual(next.today.map(\.title), ["A garden log with photos"])
        XCTAssertEqual(next.todayDay, "2026-10-06")
        XCTAssertEqual(next.pickHistory.count, 4)
    }

    func testPickHistoryKeepsThirtyDays() {
        var state = InsightsState()
        state.pickHistory = [PickHistoryEntry(day: "2026-08-01", title: "Old"), PickHistoryEntry(day: "2026-09-10", title: "Recent")]
        state.setPicks([DailyPick(kind: .idea, title: "New", body: "b"), DailyPick(kind: .read, title: "recent", body: "b")], day: "2026-10-05")
        XCTAssertEqual(state.pickHistory.map(\.title), ["Recent", "New"], "older than 30 days goes; a title already kept is not added twice")
        XCTAssertEqual(InsightsEngine.avoidTitles(state), ["Recent", "New"])
        XCTAssertEqual(WrittenDate.day(byAdding: -30, to: "2026-10-05"), "2026-09-05")
        XCTAssertEqual(WrittenDate.day(byAdding: 1, to: "2026-12-31"), "2027-01-01")
    }

    func testPicksReplyIsCheckedAndClipped() throws {
        let long = String(repeating: "x", count: 500)
        let raw = #"{"picks":[{"kind":"Learn","title":"A","body":"\#(long)","evidence":[]},{"kind":"idea","title":"a","body":"dup","evidence":[]},{"kind":"read","title":"B","body":"b","evidence":[]},{"kind":"read","title":"Avoided","body":"b","evidence":[]}]}"#
        let picks = try InsightsEngine.dailyPicks(raw, chunks: [:], avoid: ["avoided"])
        XCTAssertEqual(picks.map(\.title), ["A", "B"], "a case-insensitive repeat and an avoided title are dropped")
        XCTAssertLessThanOrEqual(picks[0].body.count, DailyPick.maxBody + 1)
        XCTAssertThrowsError(try InsightsEngine.dailyPicks("not json", chunks: [:]))
    }

    func testStateAndSharedCopyCarryPicksAndOldCopiesStillRead() throws {
        var state = InsightsState()
        state.updated = Self.today
        let quote = InsightQuote(chunkID: "c", quote: "I will call the landlord about the lease.", day: "2026-10-05", path: "journal.md", title: "Journal")
        state.setPicks([DailyPick(kind: .experiment, title: "Call first", body: "Before the walk.", quote: quote)], day: "2026-10-05")
        let decoded = try JSONDecoder().decode(InsightsState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(decoded.today, state.today)
        XCTAssertEqual(decoded.todayDay, "2026-10-05")
        XCTAssertEqual(decoded.pickHistory, state.pickHistory)

        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        for key in ["today", "todayDay", "pickHistory"] { old.removeValue(forKey: key) }
        let older = try JSONDecoder().decode(InsightsState.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertTrue(older.today.isEmpty)
        XCTAssertNil(older.todayDay)

        let shared = try XCTUnwrap(SharedInsights(state))
        XCTAssertEqual(shared.state.today, state.today)
        XCTAssertEqual(shared.state.todayDay, "2026-10-05")
        var empty = state
        empty.today = []
        let plain = try XCTUnwrap(SharedInsights(empty))
        XCTAssertNil(plain.today)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(plain), as: UTF8.self).contains("today"), "omitted when empty")
    }

    func testStartNoteContent() {
        let quote = InsightQuote(chunkID: "c", quote: "I will call the landlord about the lease.", day: "2026-10-05", path: "journal.md", title: "Journal")
        XCTAssertEqual(AppModel.noteContent(for: DailyPick(kind: .learn, title: "Lease renewals", body: "Start with the terms.", quote: quote)),
                       "# Lease renewals\n\n> Start with the terms.\n>\n> From “Journal”, Oct 5, 2026: “I will call the landlord about the lease.”\n\n")
        XCTAssertEqual(AppModel.noteContent(for: DailyPick(kind: .idea, title: "Garden log", body: "Photos.")), "# Garden log\n\n> Photos.\n\n")
    }

    func testPickDismissalsShareTheFromClaudeFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ec-dismiss-\(UUID().uuidString)/d.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let dismissals = ClaudeNoteDismissals(url: url)
        let pick = DailyPick(kind: .idea, title: "Garden log", body: "Photos.")
        try dismissals.dismiss(pick)
        XCTAssertTrue(dismissals.contains(pick))
        XCTAssertFalse(dismissals.contains(ClaudeNote(kind: .question, title: "Garden log", body: "Photos.")))
        XCTAssertTrue(ClaudeNoteDismissals(url: url).contains(pick), "kept across launches")
    }

    // MARK: Source preview

    func testPassageContextShowsTheParagraphAroundTheQuote() throws {
        let text = "# Journal\n\n## October 5, 2026\n\nWalked with **Maya** to the harbor.\n\nI will call the landlord about the lease. Then dinner.\n\n- a bullet after\n\nFar away."
        let context = try XCTUnwrap(Insights.context(of: "I will call the landlord about the lease.", in: text))
        XCTAssertEqual(context.match, "I will call the landlord about the lease.")
        XCTAssertEqual(context.before, "Walked with Maya to the harbor.\n\n", "the paragraph before, marks out")
        XCTAssertEqual(context.after, " Then dinner.\n\na bullet after")
        let headed = try XCTUnwrap(Insights.context(of: "Planning.", in: "## Oct 1\n\nPlanning.\n\n## Sep 5\n\nSeedlings."))
        XCTAssertEqual(headed.before, "Oct 1\n\n")
        XCTAssertEqual(headed.after, "", "the next day's heading is left out")
        XCTAssertTrue(headed.cutAfter)
        XCTAssertTrue(context.cutBefore)
        XCTAssertTrue(context.cutAfter)
        XCTAssertNil(Insights.context(of: "Not in the note.", in: text))
        XCTAssertNil(Insights.context(of: "", in: text))

        // A long paragraph is cut at a word within the radius.
        let long = (0..<200).map { "word\($0)" }.joined(separator: " ")
        let quote = "word100 word101"
        let cut = try XCTUnwrap(Insights.context(of: quote, in: long, radius: 40))
        XCTAssertTrue(cut.cutBefore && cut.cutAfter)
        XCTAssertLessThanOrEqual(cut.before.count, 40)
        XCTAssertFalse(cut.before.hasPrefix("ord"), "starts at a word")
        XCTAssertTrue(cut.before.hasSuffix(" "))
    }

    func testPreviewReadsTheNoteAsItIsNow() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-insight-preview-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(Self.journal.utf8).write(to: root.appendingPathComponent("journal.md"))
        let model = AppModel(lock: AppLock(enabled: false), journalURL: { $0.appendingPathComponent(".test-journal.json") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        await model.openLibrary(root, persist: false)
        for _ in 0..<100 where model.snapshot.sheets.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        let quote = InsightQuote(chunkID: "c", quote: "I will call the landlord about the lease.", day: "2026-10-05", path: "journal.md", title: "Journal")
        let context = try XCTUnwrap(model.insightContext(quote))
        XCTAssertEqual(context.before, "October 5, 2026\n\nWalked with Maya to the harbor. ", "its paragraph, with the day heading above")
        XCTAssertEqual(context.after, "", "the next day's heading is left out")
        var gone = quote
        gone.path = "moved.md"
        XCTAssertNil(model.insightContext(gone))
    }


    func testMissingPicksAreDueOnceALaunch() throws {
        let (root, stateURL, defaults, suite) = try library()
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        try seed(stateURL, root: root)
        let fake = Fake()
        fake.unusable = ["picks"]
        let ai = LibraryAIController(requestProvider: { { system, input in fake.reply(system: system, input: input) } },
                                     location: { _ in stateURL }, defaults: defaults, now: { Self.today }, insightsDelay: .zero)
        defer { ai.cancel(); ai.insights.cancel() }
        ai.update(sheets: try LibraryStore(root: root).scan().sheets, library: root, unlocked: true)
        for _ in 0..<100 where ai.insights.state.updated == nil || ai.insights.isWorking { spin(0.05) }
        XCTAssertNotNil(ai.insights.state.updated)
        XCTAssertTrue(ai.insights.today.isEmpty)
        XCTAssertEqual(fake.requests["picks"], 2, "one retry after an unusable reply")
        XCTAssertFalse(ai.insights.isDue, "tried today: not again this launch")
        ai.insights.runIfDue(immediately: true)
        spin(0.2)
        XCTAssertEqual(fake.requests["picks"], 2)
    }

}
