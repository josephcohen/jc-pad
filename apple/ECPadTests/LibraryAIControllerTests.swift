import XCTest

@MainActor
final class LibraryAIControllerTests: XCTestCase {
    @MainActor
    private final class Fixture {
        let root: URL
        let defaults: UserDefaults
        let suite = "ec-ai-controller-\(UUID().uuidString)"
        let controller: LibraryAIController
        var cache: URL { root.appendingPathComponent("analysis/index.json") }

        init(provider: @escaping () -> AIRequest?, followUpDelay: Duration = .seconds(20), passDelay: Duration = .seconds(3)) throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-ai-controller-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            controller = LibraryAIController(requestProvider: provider,
                location: { $0.appendingPathComponent("analysis/index.json") }, defaults: defaults, followUpDelay: followUpDelay,
                passDelay: passDelay)
        }
        func cleanup() {
            controller.cancel()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
    }

    private func sheet(_ text: String = "A synthetic connection.", path: String = "note.md", available: Bool = true) -> SheetMeta {
        SheetMeta(path: path, title: "Synthetic", excerpt: "", mtime: .distantPast,
                  group: "", content: text, contentAvailable: available)
    }

    private func eventually(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for asynchronous fixture", file: file, line: line)
    }

    func testDisabledControllerBuildsCoverageWithoutReadingCredentials() async throws {
        var credentials = 0
        let fixture = try Fixture(provider: { credentials += 1; return nil })
        defer { fixture.cleanup() }
        let ai = fixture.controller
        ai.update(sheets: [sheet(), sheet("", path: "pending.md", available: false), sheet("trash", path: ".trash/old.md")],
                  library: fixture.root, unlocked: true, unreadableCount: 2, pendingDownloads: 3)
        ai.refresh()
        try await eventually { ai.chunks.count == 1 }
        ai.askNote(path: "note.md", question: "What connects these notes?", text: "A synthetic note.")
        ai.conversations.startConversation(seed: ConversationSeed())
        ai.conversations.send("What connects these notes?")
        XCTAssertFalse(ai.conversations.isChatting, "Off: a conversation sends nothing")
        XCTAssertFalse(ai.enabled)
        XCTAssertEqual(credentials, 0)
        XCTAssertEqual(ai.availableNotes, 1)
        XCTAssertEqual(ai.pendingNotes, 4)
        XCTAssertEqual(ai.unreadableCount, 2)
        XCTAssertEqual(ai.analyzedPassages, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.cache.path))
    }

    func testLateAnalysisCannotPublishAfterDisableLockOrLibraryChange() async throws {
        for transition in ["disable", "lock", "library"] {
            var continuation: CheckedContinuation<String, Error>?
            var returned = false
            let fixture = try Fixture(provider: {
                { _, _ in
                    let value = try await withCheckedThrowingContinuation { continuation = $0 }
                    returned = true
                    return value
                }
            })
            defer { fixture.cleanup() }
            let ai = fixture.controller
            ai.update(sheets: [sheet()], library: fixture.root, unlocked: true)
            ai.setEnabled(true)
            try await eventually { continuation != nil }
            XCTAssertTrue(ai.isWorking)
            switch transition {
            case "disable": ai.setEnabled(false)
            case "lock": ai.update(sheets: [sheet()], library: fixture.root, unlocked: false)
            default: ai.update(sheets: [sheet("Different library.")], library: fixture.root.appendingPathComponent("other"), unlocked: true)
            }
            let chunk = try XCTUnwrap(AICorpus.chunks(from: [sheet()]).first)
            let summary = AIChunkSummary(id: chunk.id, summary: "Connection", evidence: [AIEvidence(chunkID: chunk.id, quote: "synthetic connection")])
            let raw = String(decoding: try JSONEncoder().encode(["summaries": [summary]]), as: UTF8.self)
            continuation?.resume(returning: raw)
            continuation = nil
            try await eventually { returned }
            await Task.yield()
            XCTAssertTrue(ai.state.summaries.isEmpty, transition)
            XCTAssertFalse(ai.isWorking, transition)
            XCTAssertNil(ai.error, transition)
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.cache.path), transition)
        }
    }

    func testEditsDuringARunNeverCancelItAndCauseOneFollowUpRun() async throws {
        var runs = 0, cancellations = 0, waiting = 0
        var released = false
        func rows(_ input: String) -> [[String: String]] {
            (try? JSONSerialization.jsonObject(with: Data(input.utf8)) as? [[String: String]]) ?? []
        }
        func encode<T: Encodable>(_ value: T) -> String { String(decoding: (try? JSONEncoder().encode(value)) ?? Data(), as: UTF8.self) }
        let request: AIRequest = { system, input in
            do {
                waiting += 1
                defer { waiting -= 1 }
                while !released { try await Task.sleep(for: .milliseconds(5)) }
            } catch { cancellations += 1; throw error }
            if system.contains("Propose the themes") { return #"{"themes":[{"name":"Shared","explanation":"S","noteCount":2}]}"# }
            if system.contains("Merge them into ONE") { return #"{"folders":[{"name":"Shared","explanation":"S"}]}"# }
            if system.contains("Put EACH note") { return encode(["assignments": rows(input).map { ["id": $0["id"] ?? "", "folder": "Shared"] }]) }
            if system.contains("Summarize EACH") {
                let sources = (try? JSONDecoder().decode([AIChunk].self, from: Data(input.utf8))) ?? []
                return encode(["summaries": sources.map { AIChunkSummary(id: $0.id, summary: $0.text, evidence: [AIEvidence(chunkID: $0.id, quote: $0.text)]) }])
            }
            return #"{"ids":[]}"#
        }
        let fixture = try Fixture(provider: { runs += 1; return request }, followUpDelay: .milliseconds(100))
        defer { fixture.cleanup() }
        let ai = fixture.controller
        let notes = [sheet("First synthetic note.", path: "a.md"), sheet("Second synthetic note.", path: "b.md")]
        ai.update(sheets: notes, library: fixture.root, unlocked: true)
        ai.setEnabled(true)
        try await eventually { waiting > 0 }
        XCTAssertTrue(ai.isWorking)
        XCTAssertEqual(ai.folderPlaceholder, .organizing(done: 0, total: 2), "Progress counts notes to sort")
        // Two autosaves while the first read runs: no cancellation, the run keeps going.
        ai.update(sheets: [sheet("First synthetic note, edited.", path: "a.md"), notes[1]], library: fixture.root, unlocked: true)
        ai.update(sheets: [sheet("First synthetic note, edited twice.", path: "a.md"), notes[1]], library: fixture.root, unlocked: true)
        XCTAssertTrue(ai.isWorking)
        XCTAssertTrue(ai.needsRerun)
        released = true
        try await eventually { runs == 2 && !ai.isWorking && !ai.needsRerun && ai.state.fingerprint != nil }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(cancellations, 0)
        XCTAssertEqual(runs, 2, "Exactly one follow-up run")
        XCTAssertEqual(ai.state.fingerprint, LibraryAIEngine.fingerprint(ai.chunks), "The follow-up read the edited text")
        XCTAssertEqual(ai.folders.flatMap(\.paths).sorted(), ["a.md", "b.md"])
        // A library change still cancels at once.
        released = false
        ai.reorganize()
        try await eventually { waiting > 0 }
        ai.update(sheets: notes, library: fixture.root.appendingPathComponent("other"), unlocked: true)
        try await eventually { cancellations > 0 }
    }

    /// A summary for each passage asked about; one folder for every note (the fake model).
    private static func answering(_ system: String, _ input: String) -> String {
        func rows(_ input: String) -> [[String: String]] {
            (try? JSONSerialization.jsonObject(with: Data(input.utf8)) as? [[String: String]]) ?? []
        }
        func encode<T: Encodable>(_ value: T) -> String { String(decoding: (try? JSONEncoder().encode(value)) ?? Data(), as: UTF8.self) }
        if system.contains("Propose the themes") { return #"{"themes":[{"name":"Shared","explanation":"S","noteCount":2}]}"# }
        if system.contains("Merge them into ONE") { return #"{"folders":[{"name":"Shared","explanation":"S"}]}"# }
        if system.contains("Put EACH note") { return encode(["assignments": rows(input).map { ["id": $0["id"] ?? "", "folder": "Shared"] }]) }
        if system.contains("Summarize EACH") {
            let sources = (try? JSONDecoder().decode([AIChunk].self, from: Data(input.utf8))) ?? []
            return encode(["summaries": sources.map { AIChunkSummary(id: $0.id, summary: $0.text, evidence: [AIEvidence(chunkID: $0.id, quote: $0.text)]) }])
        }
        return #"{"ids":[]}"#
    }

    /// A run of many reply batches writes `index.json` and shows `state` a few times, not once per
    /// batch; what it ends with is on disk; a pass whose passages are unchanged bumps no revision.
    func testARunWritesTheIndexAndPublishesAFewTimesNotPerBatch() async throws {
        let fixture = try Fixture(provider: { { system, input in Self.answering(system, input) } }, passDelay: .milliseconds(20))
        defer { fixture.cleanup() }
        let ai = fixture.controller
        let notes = (1...40).map { sheet("Synthetic note number \($0) about one more thing.", path: "n\($0).md") }
        ai.update(sheets: notes, library: fixture.root, unlocked: true)
        await ai.waitForStateLoad()
        ai.setEnabled(true)
        for _ in 0..<500 where ai.isWorking || ai.state.fingerprint == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(ai.isWorking)
        XCTAssertEqual(ai.state.summaries.count, 40)
        await ai.waitForIndexWrites()
        XCTAssertGreaterThanOrEqual(ai.publishCalls, 12, "one publish per reply batch (each was a write and a state change)")
        XCTAssertLessThanOrEqual(ai.indexWrites, 3, "\(ai.publishCalls) publishes, \(ai.indexWrites) index writes")
        XCTAssertLessThanOrEqual(ai.statePublishes, 3, "\(ai.publishCalls) publishes, \(ai.statePublishes) state publishes")
        let saved = try AIIndexState.load(fixture.cache, model: ai.modelName)
        XCTAssertEqual(saved.summaries.count, 40, "the end of the run is on disk")
        XCTAssertEqual(saved.fingerprint, ai.state.fingerprint)
        XCTAssertEqual(saved.folders, ai.state.folders)

        // The lock and back: the passages are the same, so nothing is re-derived.
        let revision = ai.revision, passes = ai.finishedPasses
        ai.update(sheets: notes, library: fixture.root, unlocked: false)
        ai.update(sheets: notes, library: fixture.root, unlocked: true)
        for _ in 0..<300 where ai.finishedPasses == passes { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(ai.finishedPasses, passes + 1)
        XCTAssertEqual(ai.revision, revision, "equal passages are not assigned again")
    }

    /// Opening a library reads its saved index off the main actor: `update` returns before it is
    /// read, and it is published once read.
    func testTheSavedIndexIsReadAfterUpdateReturns() async throws {
        let fixture = try Fixture(provider: { XCTFail("Cache loading must not access credentials"); return nil })
        defer { fixture.cleanup() }
        let chunks = try seedAnalysis([sheet()], fixture: fixture)
        let ai = fixture.controller
        ai.update(sheets: [sheet()], library: fixture.root, unlocked: false)
        XCTAssertTrue(ai.state.summaries.isEmpty, "not read on the main actor inside update")
        await ai.waitForStateLoad()
        XCTAssertEqual(ai.state.summaries.count, chunks.count)
        XCTAssertNil(ai.error)
    }

    func testModelChangeInvalidatesSavedAnalysisAndCorruptionIsVisible() async throws {
        let fixture = try Fixture(provider: { XCTFail("Cache loading must not access credentials"); return nil })
        defer { fixture.cleanup() }
        let chunk = try XCTUnwrap(AICorpus.chunks(from: [sheet()]).first)
        let cached = AIIndexState(model: "previous-model", summaries: [chunk.id: AIChunkSummary(id: chunk.id, summary: "Old", evidence: [])])
        try cached.save(fixture.cache)
        let ai = fixture.controller
        ai.update(sheets: [sheet()], library: fixture.root, unlocked: false)
        await ai.waitForStateLoad()
        XCTAssertTrue(ai.state.summaries.isEmpty)
        XCTAssertEqual(ai.state.model, ai.modelName)
        XCTAssertNil(ai.error)
        ai.update(sheets: [], library: nil, unlocked: false)
        try Data("invalid cache".utf8).write(to: fixture.cache)
        ai.update(sheets: [sheet()], library: fixture.root, unlocked: false)
        await ai.waitForStateLoad()
        XCTAssertNotNil(ai.error)
        XCTAssertTrue(ai.state.summaries.isEmpty)
    }

    func testSchemaOneCacheKeepsSummariesAndDropsCollections() async throws {
        let fixture = try Fixture(provider: { XCTFail("Cache loading must not access credentials"); return nil })
        defer { fixture.cleanup() }
        let chunk = try XCTUnwrap(AICorpus.chunks(from: [sheet()]).first)
        let legacy = #"{"schema":1,"model":"\#(fixture.controller.modelName)","summaries":{"\#(chunk.id)":{"id":"\#(chunk.id)","summary":"Old","evidence":[]}},"collections":[{"name":"Old","explanation":"x","chunkIDs":["\#(chunk.id)"]}],"insights":[]}"#
        try FileManager.default.createDirectory(at: fixture.cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(legacy.utf8).write(to: fixture.cache)
        let ai = fixture.controller
        ai.update(sheets: [sheet()], library: fixture.root, unlocked: false)
        await ai.waitForStateLoad()
        XCTAssertNil(ai.error)
        XCTAssertEqual(ai.state.summaries[chunk.id]?.summary, "Old")
        XCTAssertTrue(ai.state.folders.isEmpty)
        XCTAssertNil(ai.state.fingerprint)
        XCTAssertEqual(ai.state.schema, AIIndexState.currentSchema)
        // Another model's schema-1 cache is still discarded.
        let other = try AIIndexState.load(fixture.cache, model: "another-model")
        XCTAssertTrue(other.summaries.isEmpty)
    }

    func testEnablementPersistsOnlyForItsLibraryAndRespectsLock() throws {
        let fixture = try Fixture(provider: { XCTFail("No request may start while locked"); return nil })
        defer { fixture.cleanup() }
        let ai = fixture.controller
        ai.update(sheets: [], library: fixture.root, unlocked: false)
        ai.setEnabled(true)
        XCTAssertFalse(ai.enabled)
        ai.update(sheets: [], library: fixture.root, unlocked: true)
        ai.setEnabled(true)
        ai.update(sheets: [], library: fixture.root, unlocked: false)
        ai.update(sheets: [], library: fixture.root.appendingPathComponent("other"), unlocked: false)
        XCTAssertFalse(ai.enabled)
        ai.update(sheets: [], library: fixture.root, unlocked: false)
        XCTAssertTrue(ai.enabled)
        XCTAssertFalse(ai.isWorking)
    }

    /// A complete saved analysis for `sheets`, so enabling starts no analysis requests.
    private func seedAnalysis(_ sheets: [SheetMeta], fixture: Fixture) throws -> [AIChunk] {
        let chunks = AICorpus.chunks(from: sheets)
        let summaries = Dictionary(uniqueKeysWithValues: chunks.map { chunk in
            (chunk.id, AIChunkSummary(id: chunk.id, summary: "Summary of \(chunk.path)", evidence: []))
        })
        try AIIndexState(summaries: summaries, fingerprint: LibraryAIEngine.fingerprint(chunks)).save(fixture.cache)
        return chunks
    }

    func testAskNoteSendsOnlyTheOpenNotesPassages() async throws {
        struct Digest: Decodable { let id: String; let path: String }
        var inputs: [String] = []
        let fixture = try Fixture(provider: {
            { system, input in
                inputs.append(input)
                if system.contains("Select up to") {
                    let ids = try JSONDecoder().decode([Digest].self, from: Data(input.utf8)).map(\.id)
                    return String(decoding: try JSONEncoder().encode(["ids": ids]), as: UTF8.self)
                }
                let chunk = try XCTUnwrap(try JSONDecoder().decode([AIChunk].self, from: Data(input.utf8)).first)
                let insight = AIInsight(title: "Walks", body: "Walking helped.", evidence: [AIEvidence(chunkID: chunk.id, quote: "walk helped")])
                return String(decoding: try JSONEncoder().encode(["insights": [insight]]), as: UTF8.self)
            }
        })
        defer { fixture.cleanup() }
        let sheets = [sheet("A long walk helped me think.", path: "note.md"), sheet("Other private text.", path: "other.md")]
        let chunks = try seedAnalysis(sheets, fixture: fixture)
        let noteIDs = Set(chunks.filter { $0.path == "note.md" }.map(\.id))
        let ai = fixture.controller
        ai.update(sheets: sheets, library: fixture.root, unlocked: true)
        XCTAssertTrue(ai.enabled == false)
        ai.setEnabled(true)
        try await eventually { ai.chunks.count == 2 && !ai.isWorking }
        XCTAssertTrue(inputs.isEmpty, "A complete analysis sends nothing")
        ai.askNote(path: "note.md", question: "What helped?", text: "A long walk helped me think.")
        try await eventually { !ai.isAskingNote }
        XCTAssertEqual(ai.noteAnswer.map(\.title), ["Walks"])
        XCTAssertNil(ai.noteAnswerError)
        XCTAssertEqual(inputs.count, 2)
        let digests = try JSONDecoder().decode([Digest].self, from: Data(inputs[0].utf8))
        XCTAssertEqual(Set(digests.map(\.id)), noteIDs)
        XCTAssertEqual(Set(digests.map(\.path)), ["note.md"])
        let sent = try JSONDecoder().decode([AIChunk].self, from: Data(inputs[1].utf8))
        XCTAssertEqual(Set(sent.map(\.id)), noteIDs)
        XCTAssertFalse(inputs.joined().contains("Other private text"))
        let evidence = try XCTUnwrap(ai.noteAnswer.first?.evidence.first)
        XCTAssertEqual(ai.source(for: evidence)?.path, "note.md")
        ai.askNote(path: "missing.md", question: "Anything?", text: "")
        XCTAssertEqual(ai.noteAnswerError, "This note has no saved text to ask about yet.")
        XCTAssertTrue(ai.noteAnswer.isEmpty)
    }

    /// Library AI (analysis and Ask) reads a session's summary and excerpts, never its full transcript.
    func testAnalysisAndAskNeverSendAFullTranscript() async throws {
        var inputs: [String] = []
        let fixture = try Fixture(provider: {
            { system, input in
                inputs.append(system + "\n" + input)
                if system.contains("Select up to") {
                    struct Row: Decodable { let id: String }
                    let ids = try JSONDecoder().decode([Row].self, from: Data(input.utf8)).map(\.id)
                    return String(decoding: try JSONEncoder().encode(["ids": ids]), as: UTF8.self)
                }
                if let chunk = (try? JSONDecoder().decode([AIChunk].self, from: Data(input.utf8)))?.first {
                    let insight = AIInsight(title: "Away", body: "Away next week.", evidence: [AIEvidence(chunkID: chunk.id, quote: "away next week")])
                    return String(decoding: try JSONEncoder().encode(["insights": [insight]]), as: UTF8.self)
                }
                return "{}"
            }
        })
        defer { fixture.cleanup() }
        let text = TranscriptExclusionTests.withTranscripts()
        let ai = fixture.controller
        ai.update(sheets: [sheet(text, path: "therapy.md")], library: fixture.root, unlocked: true)
        ai.setEnabled(true)
        try await eventually { !ai.chunks.isEmpty && !ai.isWorking }
        ai.askNote(path: "therapy.md", question: "What did I say about next week?", text: text)
        try await eventually { !ai.isAskingNote }
        XCTAssertFalse(inputs.isEmpty)
        XCTAssertTrue(inputs.contains { $0.contains("away next week") })
        XCTAssertFalse(inputs.contains { $0.contains(TranscriptExclusionTests.secret) || $0.contains("Full transcript") })
    }

    private func answeringFixture(_ inputs: @escaping (String) -> Void) throws -> Fixture {
        try Fixture(provider: {
            { system, input in
                inputs(input)
                if system.contains("Select up to") {
                    struct Row: Decodable { let id: String }
                    let ids = try JSONDecoder().decode([Row].self, from: Data(input.utf8)).map(\.id)
                    return String(decoding: try JSONEncoder().encode(["ids": ids]), as: UTF8.self)
                }
                let chunk = try XCTUnwrap(try JSONDecoder().decode([AIChunk].self, from: Data(input.utf8)).first)
                let insight = AIInsight(title: "Walks", body: "Walking helped.", evidence: [AIEvidence(chunkID: chunk.id, quote: "walk helped")])
                return String(decoding: try JSONEncoder().encode(["insights": [insight]]), as: UTF8.self)
            }
        })
    }

    func testAskNoteUsesTheTextJustWrittenNotTheLastRead() async throws {
        var inputs: [String] = []
        let fixture = try answeringFixture { inputs.append($0) }
        defer { fixture.cleanup() }
        let sheets = [sheet("A long walk helped me think.", path: "note.md")]
        _ = try seedAnalysis(sheets, fixture: fixture)
        let ai = fixture.controller
        ai.update(sheets: sheets, library: fixture.root, unlocked: true)
        ai.setEnabled(true)
        try await eventually { ai.chunks.count == 1 && !ai.isWorking }
        // The writer edits the note; the controller has not re-read it yet.
        ai.askNote(path: "note.md", question: "What helped?", text: "Swimming in the lake helped me think.")
        try await eventually { !ai.isAskingNote }
        XCTAssertFalse(inputs.isEmpty)
        XCTAssertTrue(inputs.joined().contains("Swimming in the lake"))
        XCTAssertFalse(inputs.joined().contains("long walk"))
    }

    func testAskNeedsAnUnpausedIndex() async throws {
        let fixture = try answeringFixture { _ in }
        defer { fixture.cleanup() }
        let sheets = [sheet("A long walk helped me think.", path: "note.md")]
        _ = try seedAnalysis(sheets, fixture: fixture)
        let ai = fixture.controller
        ai.update(sheets: sheets, library: fixture.root, unlocked: true)
        XCTAssertFalse(ai.canAsk)
        ai.setEnabled(true)
        try await eventually { ai.chunks.count == 1 && !ai.isWorking }
        XCTAssertTrue(ai.canAsk)
        ai.stop()
        XCTAssertFalse(ai.canAsk, "Paused: ⌘K does not offer Ask")
        ai.refresh()
        try await eventually { !ai.isWorking }
        XCTAssertTrue(ai.canAsk)
    }

    func testStaleNoteAnswerNeverPublishes() async throws {
        for transition in ["switch", "lock", "library"] {
            var continuation: CheckedContinuation<String, Error>?
            var returned = false
            let fixture = try Fixture(provider: {
                { _, _ in
                    let value = try await withCheckedThrowingContinuation { continuation = $0 }
                    returned = true
                    return value
                }
            })
            let sheets = [sheet("A long walk helped me think.", path: "note.md")]
            let chunks = try seedAnalysis(sheets, fixture: fixture)
            let ai = fixture.controller
            ai.update(sheets: sheets, library: fixture.root, unlocked: true)
            ai.setEnabled(true)
            try await eventually { ai.chunks.count == 1 && !ai.isWorking }
            ai.askNote(path: "note.md", question: "What helped?", text: "A long walk helped me think.")
            try await eventually { continuation != nil }
            XCTAssertTrue(ai.isAskingNote)
            switch transition {
            case "switch": ai.cancelNoteAsk()
            case "lock": ai.update(sheets: sheets, library: fixture.root, unlocked: false)
            default: ai.update(sheets: [], library: fixture.root.appendingPathComponent("elsewhere"), unlocked: true)
            }
            continuation?.resume(returning: String(decoding: try JSONEncoder().encode(["ids": chunks.map(\.id)]), as: UTF8.self))
            continuation = nil
            try await eventually { returned }
            for _ in 0..<5 { await Task.yield() }
            XCTAssertTrue(ai.noteAnswer.isEmpty, transition)
            XCTAssertNil(ai.noteAnswerError, transition)
            XCTAssertFalse(ai.isAskingNote, transition)
            XCTAssertNil(continuation, "No answer request follows a stale selection (\(transition))")
            ai.cancelNoteAsk()
            fixture.cleanup()
        }
    }

    /// Every autosave publishes a snapshot that differs in one note, and every rescan republishes
    /// the same texts in new strings. Re-hashing the whole library there ran on the main thread at
    /// each pause in typing (iPhone, 2026-10-31: "pad writing is slow"); only a changed note is hashed.
    func testAnUpdateHashesOnlyTheNotesThatChanged() throws {
        let fixture = try Fixture(provider: { nil })
        defer { fixture.cleanup() }
        let ai = fixture.controller
        let body = String(repeating: "A synthetic sentence about the plan for the week ahead. ", count: 110)
        var sheets = (0..<900).map { sheet("\(body)\($0)", path: "folder/note-\($0).md") }
        ai.update(sheets: sheets, library: fixture.root, unlocked: false)
        func seconds(_ work: () -> Void) -> Double {
            let start = CFAbsoluteTimeGetCurrent()
            work()
            return CFAbsoluteTimeGetCurrent() - start
        }
        // Baseline: every note changed, so every note must be hashed.
        sheets = sheets.map { var s = $0; s.content += " Revised."; return s }
        let all = seconds { ai.update(sheets: sheets, library: fixture.root, unlocked: false) }
        // An autosave: one note changed, the rest are the same strings.
        sheets[0].content += " One more line."
        var hashed = ai.hashedNotes
        let autosave = seconds { ai.update(sheets: sheets, library: fixture.root, unlocked: false) }
        XCTAssertEqual(ai.hashedNotes - hashed, 1, "an autosave hashes the one note it changed")
        // A rescan: the same texts, read again into new strings.
        let rescanned = sheets.map { var s = $0; s.content = String(decoding: Array(s.content.utf8), as: UTF8.self); return s }
        hashed = ai.hashedNotes
        let rescan = seconds { ai.update(sheets: rescanned, library: fixture.root, unlocked: false) }
        XCTAssertEqual(ai.hashedNotes, hashed, "a rescan of the same texts hashes nothing")
        // Hashing is table-hex fast now (2026-11-14), so the times are only a loose bound.
        XCTAssertLessThan(autosave, all * 0.5, "an autosave re-hashed the library (\(autosave * 1000) ms vs \(all * 1000) ms)")
        XCTAssertLessThan(rescan, all * 0.8, "a rescan re-hashed unchanged notes (\(rescan * 1000) ms vs \(all * 1000) ms)")
    }

    /// Reusing revisions must still notice a change, an unchanged text and a download finishing.
    func testRevisionsFollowContentAndAvailability() async throws {
        let fixture = try Fixture(provider: { nil })
        defer { fixture.cleanup() }
        let ai = fixture.controller
        ai.update(sheets: [sheet("First text.", path: "a.md"), sheet("", path: "b.md", available: false)],
                  library: fixture.root, unlocked: true)
        ai.refresh()
        try await eventually { ai.chunks.count == 1 }
        XCTAssertTrue(ai.chunks[0].text.contains("First text."))
        ai.update(sheets: [sheet("Second text.", path: "a.md"), sheet("Now downloaded.", path: "b.md")],
                  library: fixture.root, unlocked: true)
        ai.refresh()
        try await eventually {
            ai.chunks.contains { $0.path == "a.md" && $0.text.contains("Second text.") }
                && ai.chunks.contains { $0.path == "b.md" && $0.text.contains("Now downloaded.") }
                && !ai.chunks.contains { $0.text.contains("First text.") }
        }
        XCTAssertEqual(ai.availableNotes, 2)
    }
}
