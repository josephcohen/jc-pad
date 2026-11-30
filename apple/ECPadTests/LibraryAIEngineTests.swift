import XCTest

@MainActor
final class LibraryAIEngineTests: XCTestCase {
    private func encode<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }
    private func chunks(_ count: Int) -> [AIChunk] {
        (0..<count).map { AIChunk(id: "c\($0)", path: "note-\($0).md", title: "Note \($0)", location: 0, text: "Evidence \($0) about a shared theme.") }
    }
    private func summaries(_ chunks: [AIChunk]) -> [String: AIChunkSummary] {
        Dictionary(uniqueKeysWithValues: chunks.map { ($0.id, AIChunkSummary(id: $0.id, summary: $0.text,
            evidence: [.init(chunkID: $0.id, quote: $0.text)])) })
    }
    private func summaryReply(_ input: String) throws -> String {
        let sources = try JSONDecoder().decode([AIChunk].self, from: Data(input.utf8))
        return try encode(["summaries": Array(summaries(sources).values)])
    }
    private func rows(_ input: String) throws -> [[String: String]] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(input.utf8)) as? [[String: String]])
    }
    /// Answers the folder passes with one shared folder; nil for other requests.
    private func folderReply(_ system: String, _ input: String, folder: String = "Shared theme") throws -> String? {
        if system.contains("Propose the themes") {
            return #"{"themes":[{"name":"\#(folder)","explanation":"Related notes","noteCount":\#(try rows(input).count)}]}"#
        }
        if system.contains("Merge them into ONE") { return #"{"folders":[{"name":"\#(folder)","explanation":"Related notes"}]}"# }
        if system.contains("Put EACH note") {
            let assignments = try rows(input).map { ["id": $0["id"] ?? "", "folder": folder] }
            return try encode(["assignments": assignments])
        }
        return nil
    }

    func testEvidenceRejectsUnknownSourcesInventedQuotesAndDuplicates() {
        let chunk = chunks(1)[0]
        let valid = AIEvidence(chunkID: chunk.id, quote: "shared theme")
        XCTAssertEqual(LibraryAIEngine.validEvidence([valid, valid], chunks: [chunk]), [valid])
        XCTAssertTrue(LibraryAIEngine.validEvidence([.init(chunkID: "missing", quote: "shared theme"),
            .init(chunkID: chunk.id, quote: "made up")], chunks: [chunk]).isEmpty)
    }

    func testIncrementalAnalysisReadsAllPassagesAndReusesCompletedCache() async throws {
        let corpus = chunks(14)
        var readIDs: [String] = []
        var calls = 0
        let engine = LibraryAIEngine { system, input in
            calls += 1
            if system.contains("Summarize EACH") {
                let batch = try JSONDecoder().decode([AIChunk].self, from: Data(input.utf8))
                XCTAssertLessThanOrEqual(batch.count, LibraryAIEngine.summaryBatchLimit)
                readIDs += batch.map(\.id)
                return try self.summaryReply(input)
            }
            if let reply = try self.folderReply(system, input) { return reply }
            if system.contains("Select up to") { return "{\"ids\":[]}" }
            XCTFail("Unexpected request")
            return "{}"
        }
        var progress: [AIIndexState] = []
        let completed = try await engine.analyze(chunks: corpus, previous: AIIndexState(), isCurrent: { true }) { state, _ in progress.append(state) }
        XCTAssertEqual(Set(readIDs), Set(corpus.map(\.id)))
        XCTAssertEqual(completed.summaries.count, 14)
        XCTAssertEqual(completed.folders.map(\.name), ["Shared theme"])
        XCTAssertEqual(completed.folders.first?.paths.count, 14)
        XCTAssertTrue(progress.dropLast().allSatisfy { $0.fingerprint == nil })
        let oldCalls = calls
        let cached = try await engine.analyze(chunks: corpus, previous: completed, isCurrent: { true }) { _, _ in XCTFail("Cache needs no publication") }
        XCTAssertEqual(calls, oldCalls)
        XCTAssertEqual(cached.updated, completed.updated)
    }

    func testInterruptedRevisionCannotMasqueradeAsCompletedAfterRevert() async throws {
        let original = chunks(1)
        let changed = [AIChunk(id: "new", path: original[0].path, title: "Changed", location: 0, text: "A changed source.")]
        var previous = AIIndexState(summaries: summaries(original))
        previous.fingerprint = LibraryAIEngine.fingerprint(original)
        var partial: AIIndexState?
        let engine = LibraryAIEngine { system, input in try self.folderReply(system, input) ?? self.summaryReply(input) }
        do {
            _ = try await engine.analyze(chunks: changed, previous: previous, isCurrent: { true }) { state, _ in
                partial = state
                throw CancellationError()
            }
            XCTFail("Expected cancellation")
        } catch is CancellationError { }
        XCTAssertNil(try XCTUnwrap(partial).fingerprint)
        var summarizedAgain = false
        let resume = LibraryAIEngine { system, input in
            if system.contains("Summarize EACH") { summarizedAgain = true; return try self.summaryReply(input) }
            if let reply = try self.folderReply(system, input) { return reply }
            return "{\"ids\":[]}"
        }
        let restored = try await resume.analyze(chunks: original, previous: XCTUnwrap(partial), isCurrent: { true }) { _, _ in }
        XCTAssertTrue(summarizedAgain)
        XCTAssertEqual(Set(restored.summaries.keys), Set(original.map(\.id)))
    }

    func testAskConsidersEverySummaryAndConnectsDistantBatches() async throws {
        let corpus = chunks(75)
        let targetIDs = [corpus[0].id, corpus[74].id]
        var considered = Set<String>()
        let engine = LibraryAIEngine { system, input in
            if system.contains("Select up to") {
                let rows = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(input.utf8)) as? [[String: String]])
                let ids = rows.compactMap { $0["id"] }
                considered.formUnion(ids)
                return try self.encode(["ids": ids.filter { targetIDs.contains($0) }])
            }
            let sources = try JSONDecoder().decode([AIChunk].self, from: Data(input.utf8))
            XCTAssertEqual(Set(sources.map(\.id)), Set(targetIDs))
            let insight = AIInsight(title: "A recurring theme", body: "These passages may describe a shared theme.",
                evidence: sources.map { .init(chunkID: $0.id, quote: $0.text) })
            return try self.encode(["insights": [insight]])
        }
        let reply = try await engine.answer("Connect my early and later thoughts", chunks: corpus, summaries: summaries(corpus), crossNote: true, isCurrent: { true })
        XCTAssertEqual(considered, Set(corpus.map(\.id)))
        XCTAssertEqual(reply.count, 1)
        XCTAssertEqual(Set(reply[0].evidence.map(\.chunkID)), Set(targetIDs))
    }

    func testResponseArrivingAfterGenerationChangeCannotPublish() async throws {
        var current = true
        var publications = 0
        let engine = LibraryAIEngine { system, input in
            current = false // A transport may finish after cancellation or library change.
            return try self.folderReply(system, input) ?? self.summaryReply(input)
        }
        do {
            _ = try await engine.analyze(chunks: chunks(1), previous: AIIndexState(), isCurrent: { current }) { _, _ in publications += 1 }
            XCTFail("Stale result must be rejected")
        } catch is CancellationError { }
        XCTAssertEqual(publications, 0)
    }

    func testInventedCitationRejectsAnswerAndSingleNoteCannotProveConnection() async throws {
        let corpus = chunks(1)
        var invent = true
        let engine = LibraryAIEngine { system, _ in
            if system.contains("Select up to") { return "{\"ids\":[\"c0\"]}" }
            return try self.encode(["insights": [AIInsight(title: "Unsupported", body: "A connection",
                evidence: [.init(chunkID: "c0", quote: invent ? "Invented quote" : corpus[0].text)])]])
        }
        do {
            _ = try await engine.answer("Question", chunks: corpus, summaries: summaries(corpus), isCurrent: { true })
            XCTFail("Invented evidence must be rejected")
        } catch LibraryAIError.ungrounded { }
        invent = false
        let connections = try await engine.answer("Connect", chunks: corpus, summaries: summaries(corpus), crossNote: true, isCurrent: { true })
        XCTAssertTrue(connections.isEmpty)
    }

    // MARK: Reliability

    func testFencedOrCommentedJSONDecodesAndProseIsRejected() throws {
        struct Reply: Decodable, Equatable { let ids: [String] }
        let expected = Reply(ids: ["a", "b"])
        XCTAssertEqual(try LibraryAIEngine.decode(Reply.self, #"{"ids":["a","b"]}"#), expected)
        XCTAssertEqual(try LibraryAIEngine.decode(Reply.self, "```json\n{\"ids\":[\"a\",\"b\"]}\n```"), expected)
        XCTAssertEqual(try LibraryAIEngine.decode(Reply.self, "Here is the JSON you asked for:\n{\"ids\":[\"a\",\"b\"]}\nLet me know if you need more."), expected)
        XCTAssertThrowsError(try LibraryAIEngine.decode(Reply.self, "I could not find any relevant sources.")) {
            XCTAssertEqual($0 as? LibraryAIError, .invalidResponse)
        }
    }

    func testSummaryBatchesFollowACharacterBudget() {
        let long = (0..<7).map { AIChunk(id: "l\($0)", path: "long.md", title: "Long", location: $0 * 6000, text: String(repeating: "a", count: 5_900)) }
        XCTAssertEqual(LibraryAIEngine.summaryBatches(long).map(\.count), [3, 3, 1])
        XCTAssertEqual(LibraryAIEngine.summaryBatches(chunks(9)).map(\.count), [4, 4, 1])
        for batch in LibraryAIEngine.summaryBatches(long) {
            XCTAssertLessThanOrEqual(batch.reduce(0) { $0 + $1.text.count }, LibraryAIEngine.summaryBudget)
        }
    }

    func testBatchThatFailsTwiceIsSkippedAndTheRunCompletes() async throws {
        let corpus = chunks(10)
        var badCalls = 0
        let engine = LibraryAIEngine { system, input in
            if system.contains("Summarize EACH") {
                let batch = try JSONDecoder().decode([AIChunk].self, from: Data(input.utf8))
                if batch.contains(where: { $0.id == "c5" }) {
                    badCalls += 1
                    XCTAssertEqual(system.contains("previous reply could not be used"), badCalls == 2)
                    return "Sorry, here is a summary in prose instead of JSON."
                }
                return try self.summaryReply(input)
            }
            if let reply = try self.folderReply(system, input) { return reply }
            return "{\"ids\":[]}"
        }
        var statuses: [String] = []
        let state = try await engine.analyze(chunks: corpus, previous: AIIndexState(), isCurrent: { true }) { _, status in statuses.append(status) }
        XCTAssertEqual(badCalls, 2, "The batch, then the bad passage alone")
        XCTAssertEqual(state.failedChunkIDs, ["c5"], "Neighbours are retried singly and succeed")
        XCTAssertEqual(Set(state.summaries.keys), Set(corpus.map(\.id)).subtracting(state.failedChunkIDs))
        XCTAssertNotNil(state.fingerprint, "The run completes despite the skipped batch")
        XCTAssertEqual(statuses.last, "Up to date · 1 passage could not be analyzed; Refresh retries them")
        // Skipped passages are not retried automatically.
        _ = try await engine.analyze(chunks: corpus, previous: state, isCurrent: { true }) { _, _ in XCTFail("Nothing to redo") }
        XCTAssertEqual(badCalls, 2)
        // Refresh clears the skip list; a good reply then fills the gap.
        var retry = state
        retry.failedChunkIDs = []
        let healed = try await LibraryAIEngine { system, input in
            if system.contains("Summarize EACH") { return try self.summaryReply(input) }
            if let reply = try self.folderReply(system, input) { return reply }
            return "{\"ids\":[]}"
        }.analyze(chunks: corpus, previous: retry, isCurrent: { true }) { _, _ in }
        XCTAssertEqual(healed.summaries.count, corpus.count)
        XCTAssertTrue(healed.failedChunkIDs.isEmpty)
    }

    /// A summary transport that sleeps briefly and records how many requests overlap.
    private final class InFlight {
        var now = 0, peak = 0, started = 0, finished = 0
    }
    private func slowEngine(_ flight: InFlight, failing: String? = nil, failures: ((Int) -> Void)? = nil) -> LibraryAIEngine {
        var badCalls = 0
        return LibraryAIEngine { system, input in
            if system.contains("Summarize EACH") {
                flight.started += 1
                flight.now += 1
                flight.peak = max(flight.peak, flight.now)
                defer { flight.now -= 1; flight.finished += 1 }
                try await Task.sleep(for: .milliseconds(15))
                let batch = try JSONDecoder().decode([AIChunk].self, from: Data(input.utf8))
                if let failing, batch.contains(where: { $0.id == failing }) {
                    badCalls += 1
                    failures?(badCalls)
                    return "Prose instead of JSON."
                }
                return try self.summaryReply(input)
            }
            if let reply = try self.folderReply(system, input) { return reply }
            return "{\"ids\":[]}"
        }
    }

    func testSummaryBatchesRunConcurrentlyWithinTheLimitAndMergeDeterministically() async throws {
        let corpus = chunks(24) // six batches of four
        var serial: AIIndexState?
        for limit in [1, 2, 4] {
            let flight = InFlight()
            var counts: [Int] = []
            var statuses: [String] = []
            let state = try await slowEngine(flight).analyze(chunks: corpus, previous: AIIndexState(), concurrency: limit,
                                                             isCurrent: { true }) { state, status in
                if status.hasPrefix("Reading notes") { counts.append(state.summaries.count); statuses.append(status) }
            }
            XCTAssertEqual(flight.peak, limit, "Never more than \(limit) requests in flight, and the limit is used")
            XCTAssertEqual(flight.started, 6)
            XCTAssertEqual(counts, [4, 8, 12, 16, 20, 24], "One publication per finished batch with a running count")
            XCTAssertEqual(statuses.last, limit == 1 ? "Reading notes · 24 of 24 passages"
                                                     : "Reading notes · 24 of 24 passages · up to \(limit) at a time")
            XCTAssertEqual(Set(state.summaries.keys), Set(corpus.map(\.id)))
            XCTAssertTrue(state.failedChunkIDs.isEmpty)
            if let serial {
                XCTAssertEqual(state.summaries, serial.summaries)
                XCTAssertEqual(state.folders, serial.folders)
            } else { serial = state }
        }
    }

    func testConcurrentRunSkipsOnlyTheBatchThatFailsTwice() async throws {
        let corpus = chunks(16)
        let flight = InFlight()
        var badCalls = 0
        let engine = slowEngine(flight, failing: "c9") { badCalls = $0 }
        let state = try await engine.analyze(chunks: corpus, previous: AIIndexState(), concurrency: 4, isCurrent: { true }) { _, _ in }
        XCTAssertEqual(badCalls, 2, "The failing batch is retried once inside its own task")
        XCTAssertGreaterThan(flight.peak, 1, "Other batches ran alongside the failing one")
        XCTAssertEqual(state.failedChunkIDs, ["c9"])
        XCTAssertEqual(Set(state.summaries.keys), Set(corpus.map(\.id)).subtracting(state.failedChunkIDs))
        XCTAssertNotNil(state.fingerprint)
    }

    func testCancellationMidRunLaunchesNothingMoreAndNeverPublishesAfterwards() async throws {
        let corpus = chunks(40) // ten batches of four
        let flight = InFlight()
        var current = true
        var publishedWhileStale = 0
        var publications = 0
        let engine = slowEngine(flight)
        do {
            _ = try await engine.analyze(chunks: corpus, previous: AIIndexState(), concurrency: 2, isCurrent: {
                if flight.finished >= 3 { current = false }
                return current
            }) { _, status in
                if !current { publishedWhileStale += 1 }
                if status.hasPrefix("Reading notes") { publications += 1 }
            }
            XCTFail("A stale run must stop")
        } catch is CancellationError { }
        XCTAssertEqual(publishedWhileStale, 0)
        XCTAssertLessThan(publications, 3)
        XCTAssertLessThan(flight.started, 10, "No new batches after the run turned stale")
        XCTAssertEqual(flight.now, 0, "In-flight requests finished or were cancelled before analyze returned")
    }

    func testRetryAsksOnlyForPassagesTheFirstReplyMissed() async throws {
        let corpus = chunks(3)
        var requested: [[String]] = []
        let engine = LibraryAIEngine { system, input in
            if system.contains("Summarize EACH") {
                let batch = try JSONDecoder().decode([AIChunk].self, from: Data(input.utf8))
                requested.append(batch.map(\.id))
                return try self.summaryReply(try self.encode(batch.filter { requested.count > 1 || $0.id != "c1" }))
            }
            if let reply = try self.folderReply(system, input) { return reply }
            return "{\"ids\":[]}"
        }
        let state = try await engine.analyze(chunks: corpus, previous: AIIndexState(), isCurrent: { true }) { _, _ in }
        XCTAssertEqual(requested, [["c0", "c1", "c2"], ["c1"]])
        XCTAssertEqual(state.summaries.count, 3)
        XCTAssertTrue(state.failedChunkIDs.isEmpty)
    }

    func testTruncatedReplyIsRetriedPassageByPassageInsteadOfPausing() async throws {
        let corpus = chunks(4)
        var requested: [[String]] = []
        let engine = LibraryAIEngine { system, input in
            if system.contains("Summarize EACH") {
                let batch = try JSONDecoder().decode([AIChunk].self, from: Data(input.utf8))
                requested.append(batch.map(\.id))
                // The transport rejects an over-long reply (output token limit) as invalidResponse.
                if batch.count > 1 { throw LibraryAIError.invalidResponse }
                return try self.summaryReply(input)
            }
            if let reply = try self.folderReply(system, input) { return reply }
            return "{\"ids\":[]}"
        }
        let state = try await engine.analyze(chunks: corpus, previous: AIIndexState(), concurrency: 1, isCurrent: { true }) { _, _ in }
        XCTAssertEqual(requested, [["c0", "c1", "c2", "c3"], ["c0"], ["c1"], ["c2"], ["c3"]])
        XCTAssertEqual(state.summaries.count, 4)
        XCTAssertTrue(state.failedChunkIDs.isEmpty)
        XCTAssertNotNil(state.fingerprint, "A truncated reply never pauses the run")
    }

    func testConnectionFailureStillPausesTheRun() async throws {
        let engine = LibraryAIEngine { _, _ in throw LibraryAIError.http(529) }
        do {
            _ = try await engine.analyze(chunks: chunks(2), previous: AIIndexState(), isCurrent: { true }) { _, _ in }
            XCTFail("HTTP failures must pause the analysis")
        } catch LibraryAIError.http(let code) { XCTAssertEqual(code, 529) }
    }

    func testEverySchemaIsAClosedObject() {
        for schema in [LibraryAIFormat.summaries, LibraryAIFormat.themes, LibraryAIFormat.folders,
                       LibraryAIFormat.assignments(["A"]), LibraryAIFormat.ids, LibraryAIFormat.insights] {
            XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
            XCTAssertEqual((schema["required"] as? [String])?.sorted(), (schema["properties"] as? [String: Any])?.keys.sorted())
        }
    }

    /// The library-wide people and patterns replies once ran into the output token limit (2026-10-05 log):
    /// every list in them states its bound, since the provider's schema cannot enforce `maxItems`.
    func testLibraryWideSchemasBoundEveryList() {
        func description(_ schema: [String: Any], _ path: [String]) -> String? {
            var node: Any? = schema
            for key in path {
                if key == "[]" { node = (node as? [String: Any])?["items"] }
                else { node = ((node as? [String: Any])?["properties"] as? [String: Any])?[key] }
            }
            return (node as? [String: Any])?["description"] as? String
        }
        XCTAssertEqual(description(LibraryAIFormat.people, ["people"]), "At most ten.")
        XCTAssertEqual(description(LibraryAIFormat.people, ["people", "[]", "aliases"]), "At most three other ways the notes write this person's name.")
        XCTAssertEqual(description(LibraryAIFormat.people, ["people", "[]", "evidence"]), "One to three exact quotes that name this person.")
        XCTAssertEqual(description(LibraryAIFormat.insights, ["insights"]), "At most six.")
        XCTAssertEqual(description(LibraryAIFormat.insights, ["insights", "[]", "evidence"]), "Two to four exact quotes.")
        XCTAssertEqual(description(LibraryAIFormat.insights, ["insights", "[]", "body"]), "Two to four sentences.")
        XCTAssertTrue(description(LibraryAIFormat.evidence, ["quote"])?.contains("never a whole passage") == true)
    }

    // MARK: Folders

    func testTaxonomyPutsEveryNoteInExactlyOneFolderAndUnknownNamesInUnsorted() async throws {
        let corpus = chunks(130)
        var themeBatches: [Int] = []
        var assignmentBatches: [Int] = []
        var enums: [[String]] = []
        let engine = LibraryAIEngine(structured: { system, input, schema in
            if system.contains("Propose the themes") {
                themeBatches.append(try self.rows(input).count)
                return #"{"themes":[{"name":"Alpha","explanation":"A","noteCount":30},{"name":"Beta","explanation":"B","noteCount":20}]}"#
            }
            if system.contains("Merge them into ONE") {
                let candidates = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(input.utf8)) as? [[String: Any]])
                XCTAssertEqual(candidates.count, 6, "Every batch's candidates reach one merge request")
                return #"{"folders":[{"name":"Alpha","explanation":"First"},{"name":"alpha","explanation":"Duplicate"},{"name":"Unsorted","explanation":"Reserved"},{"name":"Beta","explanation":"Second"},{"name":"Gamma","explanation":"Third"}]}"#
            }
            if system.contains("Put EACH note") {
                let rows = try self.rows(input)
                assignmentBatches.append(rows.count)
                let properties = (schema?["properties"] as? [String: Any])?["assignments"] as? [String: Any]
                let item = (properties?["items"] as? [String: Any])?["properties"] as? [String: Any]
                enums.append(((item?["folder"] as? [String: Any])?["enum"] as? [String]) ?? [])
                let names = ["Alpha", "Beta", "Gamma", "Made up"]
                // Every fifth note is left out of the reply entirely.
                let assignments = rows.enumerated().filter { $0.offset % 5 != 4 }.map { ["id": $0.element["id"] ?? "", "folder": names[$0.offset % 4]] }
                return try self.encode(["assignments": assignments])
            }
            return "{\"ids\":[]}"
        })
        let state = try await engine.analyze(chunks: corpus, previous: AIIndexState(summaries: summaries(corpus)), isCurrent: { true }) { _, _ in }
        XCTAssertEqual(themeBatches, [60, 60, 10])
        XCTAssertEqual(assignmentBatches, [40, 40, 40, 10])
        XCTAssertEqual(enums.first, ["Alpha", "Beta", "Gamma", "Unsorted"])
        XCTAssertEqual(state.folders.map(\.name), ["Alpha", "Beta", "Gamma"])
        let placed = state.folders.flatMap(\.paths)
        XCTAssertEqual(placed.count, Set(placed).count, "No note is in two folders")
        XCTAssertFalse(placed.contains("note-3.md"), "An unknown folder name lands in Unsorted")
        XCTAssertFalse(placed.contains("note-4.md"), "A note missing from the reply lands in Unsorted")
        XCTAssertTrue(state.folders[0].paths.contains("note-0.md"))
        XCTAssertEqual(state.noteRevisions.count, 130, "Every analyzed note was considered once")
        XCTAssertEqual(state.taxonomyFingerprint, LibraryAIEngine.fingerprint(corpus))
    }

    func testIncrementalAssignmentReusesTheTaxonomyAndLargeChangesRebuildIt() async throws {
        let corpus = chunks(20)
        var log: [String] = []
        var assignedRows: [Int] = []
        func engine(_ folder: String) -> LibraryAIEngine {
            LibraryAIEngine { system, input in
                if system.contains("Summarize EACH") { log.append("summary"); return try self.summaryReply(input) }
                if system.contains("Propose the themes") { log.append("themes") }
                if system.contains("Merge them into ONE") { log.append("merge") }
                if system.contains("Put EACH note") {
                    log.append("assign")
                    assignedRows.append(try self.rows(input).count)
                    XCTAssertTrue(system.contains("- Shared theme: Related notes"), "Assignment uses the existing taxonomy")
                    return try self.encode(["assignments": try self.rows(input).map { ["id": $0["id"] ?? "", "folder": "Shared theme"] }])
                }
                if let reply = try self.folderReply(system, input, folder: folder) { return reply }
                return "{\"ids\":[]}"
            }
        }
        let first = try await engine("Shared theme").analyze(chunks: corpus, previous: AIIndexState(summaries: summaries(corpus)), isCurrent: { true }) { _, _ in }
        XCTAssertEqual(first.folders.first?.paths.count, 20)
        // Two edited notes (10%) are re-digested and assigned against the same folders.
        var edited = corpus
        for i in [3, 7] { edited[i] = AIChunk(id: "e\(i)", path: corpus[i].path, title: corpus[i].title, location: 0, text: "Edited \(i) about a shared theme.") }
        log = []; assignedRows = []
        let second = try await engine("Shared theme").analyze(chunks: edited, previous: first, isCurrent: { true }) { _, _ in }
        XCTAssertEqual(log, ["summary", "assign"])
        XCTAssertEqual(assignedRows, [2])
        XCTAssertEqual(second.folders.map(\.name), ["Shared theme"])
        XCTAssertEqual(second.folders.first?.paths.count, 20)
        XCTAssertEqual(second.taxonomyFingerprint, first.taxonomyFingerprint)
        // Reorganize rebuilds the taxonomy even when nothing changed.
        log = []
        let rebuilt = try await engine("Shared theme").analyze(chunks: edited, previous: second, reorganize: true, isCurrent: { true }) { _, _ in }
        XCTAssertEqual(log.filter { $0 != "assign" }, ["themes", "merge"])
        XCTAssertEqual(rebuilt.folders.first?.paths.count, 20)
        // More than a quarter of the notes changed: a full re-taxonomy.
        var many = edited
        for i in 0..<6 { many[i] = AIChunk(id: "m\(i)", path: corpus[i].path, title: corpus[i].title, location: 0, text: "Rewritten \(i) about a shared theme.") }
        log = []
        _ = try await engine("Shared theme").analyze(chunks: many, previous: rebuilt, isCurrent: { true }) { _, _ in }
        XCTAssertTrue(log.contains("themes"))
    }

    func testTinyLibraryNeedsThreeChangedNotesToRebuild() async throws {
        let corpus = chunks(4)
        var log: [String] = []
        let engine = LibraryAIEngine { system, input in
            if system.contains("Summarize EACH") { return try self.summaryReply(input) }
            if system.contains("Propose the themes") { log.append("themes") }
            if system.contains("Put EACH note") {
                log.append("assign")
                return try self.encode(["assignments": try self.rows(input).map { ["id": $0["id"] ?? "", "folder": "Shared theme"] }])
            }
            if let reply = try self.folderReply(system, input, folder: "Shared theme") { return reply }
            return "{\"ids\":[]}"
        }
        let first = try await engine.analyze(chunks: corpus, previous: AIIndexState(summaries: summaries(corpus)), isCurrent: { true }) { _, _ in }
        func edit(_ indices: [Int], _ tag: String) -> [AIChunk] {
            var next = corpus
            for i in indices { next[i] = AIChunk(id: "\(tag)\(i)", path: corpus[i].path, title: corpus[i].title, location: 0, text: "\(tag) \(i) about a shared theme.") }
            return next
        }
        // Two of four notes (50%) changed: still incremental.
        log = []
        let second = try await engine.analyze(chunks: edit([0, 1], "a"), previous: first, isCurrent: { true }) { _, _ in }
        XCTAssertEqual(log, ["assign"])
        XCTAssertEqual(second.taxonomyFingerprint, first.taxonomyFingerprint)
        // Three of four changed: a rebuild.
        log = []
        _ = try await engine.analyze(chunks: edit([0, 1, 2], "b"), previous: second, isCurrent: { true }) { _, _ in }
        XCTAssertTrue(log.contains("themes"))
    }

    func testFoldersArePublishedBeforeAnySummaryRequestAndSummariesNeverRebuildThem() async throws {
        // Two passages per note: ten notes, twenty passages, no summaries yet.
        let corpus = (0..<20).map { AIChunk(id: "c\($0)", path: "note-\($0 / 2).md", title: "Note \($0 / 2)", location: $0 % 2, text: "Opening \($0) about a shared theme.") }
        var log: [String] = []
        var digests: [String] = []
        let engine = LibraryAIEngine { system, input in
            if system.contains("Summarize EACH") { log.append("summary"); return try self.summaryReply(input) }
            if system.contains("Propose the themes") { log.append("themes"); digests += try self.rows(input).compactMap { $0["summary"] } }
            if system.contains("Merge them into ONE") { log.append("merge") }
            if system.contains("Put EACH note") { log.append("assign") }
            if let reply = try self.folderReply(system, input) { return reply }
            return "{\"ids\":[]}"
        }
        var summariesBeforeFolders: Int?
        var sorted: [(Int, Int)] = []
        let state = try await engine.analyze(chunks: corpus, previous: AIIndexState(), isCurrent: { true },
                                             progress: { sorted.append(($0, $1)) }) { state, _ in
            if summariesBeforeFolders == nil && !state.folders.isEmpty { summariesBeforeFolders = log.filter { $0 == "summary" }.count }
        }
        XCTAssertEqual(summariesBeforeFolders, 0, "Folders are published before any summary request")
        XCTAssertEqual(digests.count, 10)
        XCTAssertTrue(digests[0].hasPrefix("Opening 0 about a shared theme.\nOpening 1"), "Unsummarized notes use their opening text")
        XCTAssertEqual(sorted.first?.0, 0)
        XCTAssertEqual(sorted.last?.0, 10)
        XCTAssertEqual(log.filter { $0 == "themes" }.count, 1, "Summaries arriving later do not rebuild the taxonomy")
        XCTAssertEqual(log.filter { $0 == "assign" }.count, 1, "Nor re-sort unchanged notes")
        XCTAssertEqual(log.firstIndex(of: "summary").map { $0 > log.firstIndex(of: "assign")! }, true)
        let placed = state.folders.flatMap(\.paths)
        XCTAssertEqual(placed.sorted(), (0..<10).map { "note-\($0).md" }.sorted(), "Every note in exactly one folder")
        XCTAssertEqual(state.summaries.count, 20)
        // Interrupted after folders, before summaries: the next run only reads summaries.
        var interrupted = state
        interrupted.summaries = [:]; interrupted.fingerprint = nil
        log = []
        let resumed = try await engine.analyze(chunks: corpus, previous: interrupted, isCurrent: { true }) { _, _ in }
        XCTAssertFalse(log.contains("themes"))
        XCTAssertFalse(log.contains("assign"))
        XCTAssertEqual(resumed.folders, state.folders)
        XCTAssertEqual(resumed.taxonomyFingerprint, state.taxonomyFingerprint)
    }

    func testUnusableMergeFallsBackToTheMostCommonCandidates() async throws {
        let corpus = chunks(4)
        var merges = 0
        let engine = LibraryAIEngine { system, input in
            if system.contains("Propose the themes") {
                return #"{"themes":[{"name":"Rare","explanation":"r","noteCount":1},{"name":"Common","explanation":"c","noteCount":3}]}"#
            }
            if system.contains("Merge them into ONE") { merges += 1; return "No JSON today." }
            if system.contains("Put EACH note") {
                return try self.encode(["assignments": try self.rows(input).map { ["id": $0["id"] ?? "", "folder": "Common"] }])
            }
            return "{\"ids\":[]}"
        }
        let state = try await engine.analyze(chunks: corpus, previous: AIIndexState(summaries: summaries(corpus)), isCurrent: { true }) { _, _ in }
        XCTAssertEqual(merges, 2)
        XCTAssertEqual(state.folders.map(\.name), ["Common", "Rare"])
        XCTAssertEqual(state.folders[0].paths.count, 4)
    }
}
