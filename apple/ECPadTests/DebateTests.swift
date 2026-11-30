import AppKit
import XCTest

@MainActor
final class DebateTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-debate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Engine & Prompts

    func testParticipantsAndModels() {
        XCTAssertEqual(DebateParticipant.fable.modelID, "claude-fable-5-2")
        XCTAssertEqual(DebateParticipant.fable.provider, .anthropic)
        XCTAssertEqual(DebateParticipant.fable.name, "Fable 5.2")
        XCTAssertEqual(DebateParticipant.neon.modelID, "gemini-4-neon")
        XCTAssertEqual(DebateParticipant.neon.provider, .google)
        XCTAssertEqual(DebateParticipant.neon.name, "Google Neon")
        XCTAssertEqual(AIProvider.forModel("claude-fable-5-2"), .anthropic)
        XCTAssertEqual(AIProvider.forModel("gemini-4-neon"), .google)
    }

    func testMissingKeyMessages() {
        XCTAssertEqual(DebateEngine.missingKeysMessage([.anthropic]), "Add your Claude key in Settings.")
        XCTAssertEqual(DebateEngine.missingKeysMessage([.google]), "Add your Google AI key in Settings.")
        XCTAssertEqual(DebateEngine.missingKeysMessage([.anthropic, .google]), "Add your Claude and Google AI keys in Settings.")
    }

    func testPromptPhasesKeepOpeningBlindAndIncludeTranscriptLater() {
        let round1 = [
            DebateTurn(round: 1, phase: .opening, speaker: .fable, text: "Distribution beats product."),
            DebateTurn(round: 1, phase: .opening, speaker: .neon, text: "Retention beats distribution.")
        ]
        let openingQ = DebateEngine.question(for: .fable, phase: .opening, focus: "Should we build hardware?", transcript: round1)
        XCTAssertTrue(openingQ.contains("<angle>"))
        XCTAssertFalse(openingQ.contains("<debate>"), "Round 1 must stay blind to prior turns")

        let rebuttalQ = DebateEngine.question(for: .fable, phase: .rebuttal, focus: "", transcript: round1)
        XCTAssertTrue(rebuttalQ.contains("<debate>"))
        XCTAssertTrue(rebuttalQ.contains("Google Neon"))
        XCTAssertTrue(rebuttalQ.contains("Retention beats distribution."))

        let cruxQ = DebateEngine.question(for: .neon, phase: .crux, focus: "", transcript: round1)
        XCTAssertTrue(cruxQ.contains("Round 3 (The Crux)"))
        XCTAssertTrue(cruxQ.contains("Fable 5.2"))

        let followQ = DebateEngine.question(for: .fable, phase: .followUp, focus: "", transcript: round1, interjection: "Assume $0 ad spend.")
        XCTAssertTrue(followQ.contains("<writer-steer>"))
        XCTAssertTrue(followQ.contains("Assume $0 ad spend."))
    }

    func testCleanedStripsPrefixesAndFences() {
        XCTAssertEqual(DebateEngine.cleaned("```markdown\n**Fable 5.2:** Clear claim.\n```", speaker: .fable), "Clear claim.")
        XCTAssertEqual(DebateEngine.cleaned("Google Neon: «Sharp» critique.", speaker: .neon), "“Sharp” critique.")
    }

    func testSectionInsertionReplacementAndExclusion() {
        let note = "# Hardware bet\n\nWe should ship hardware first.\n"
        let body = "### Round 1 — Opening\n\n**Fable 5.2**\n\nFirst take."
        let inserted = SessionAnalysisEngine.inserting(body, into: note, kind: .debate)
        XCTAssertTrue(inserted.contains("## Debate (Fable 5.2 & Google Neon)\n\n" + body))

        let updated = SessionAnalysisEngine.inserting("### Round 1 — Opening\n\n**Fable 5.2**\n\nSecond take.", into: inserted, kind: .debate)
        XCTAssertFalse(updated.contains("First take."), "Adding a debate replaces the earlier debate section")
        XCTAssertTrue(updated.contains("Second take."))

        let stripped = SessionAnalysisEngine.removing(from: updated)
        XCTAssertEqual(stripped, note, "Inserted debate sections are stripped before AI reads the writer's own words")
    }

    func testConversationScopeDebateRoundTripAndDistinctID() throws {
        let scope = ConversationScope.noteDebate(path: "Ideas/thesis.md", project: "Launch")
        let data = try JSONEncoder().encode(scope)
        let decoded = try JSONDecoder().decode(ConversationScope.self, from: data)
        XCTAssertEqual(decoded, scope)
        XCTAssertNotNil(scope.recordID)
        XCTAssertNotEqual(scope.recordID, ConversationScope.noteAnalysis(path: "Ideas/thesis.md", session: false, project: "Launch").recordID)
        XCTAssertNotEqual(scope.recordID, ConversationScope.noteSynthesis(path: "Ideas/thesis.md", project: "Launch").recordID)
    }

    // MARK: Controller Orchestration & Persistence

    func testMissingKeysPreventStartAndReportExactProviders() {
        let controller = DebateController()
        controller.streamProvider = { participant in
            participant == .fable ? { _ in AsyncThrowingStream { $0.finish() } } : nil
        }
        XCTAssertFalse(controller.begin(path: "idea.md", project: nil, focus: ""))
        XCTAssertTrue(controller.needsKey)
        XCTAssertEqual(controller.missingKeys, [.google])
        XCTAssertFalse(controller.isWorking)

        controller.streamProvider = { _ in nil }
        XCTAssertFalse(controller.begin(path: "idea.md", project: nil, focus: ""))
        XCTAssertEqual(Set(controller.missingKeys), [.anthropic, .google])
    }

    func testThreeRoundDebatePersistsContinuesAndFollowsRename() async throws {
        let store = ConversationStore(directory: root.appendingPathComponent("conversations"))
        let controller = DebateController()
        controller.store = { store }

        var captured: [(DebateParticipant, AICachedRequest)] = []
        controller.streamProvider = { participant in
            { request in
                captured.append((participant, request))
                let reply: String
                if request.question.contains("Round 1") {
                    reply = "\(participant.name) opening argument on the thesis."
                } else if request.question.contains("Round 2") {
                    reply = "\(participant.name) rebuttal targeting the weakest premise."
                } else if request.question.contains("Round 3") {
                    reply = "\(participant.name) crux naming the deciding test."
                } else {
                    reply = "\(participant.name) follow-up under the new constraint."
                }
                return AsyncThrowingStream { continuation in
                    continuation.yield(reply)
                    continuation.finish()
                }
            }
        }

        XCTAssertTrue(controller.begin(path: "Ideas/pitch.md", project: nil, focus: "Pricing risk"))
        controller.send { DebateEngine.material(note: SessionAnalysisSession(title: "Pitch", date: nil, text: "# Pitch\n\nCharge $99.")) }
        await controller.finish()

        XCTAssertFalse(controller.isWorking)
        XCTAssertNil(controller.error)
        XCTAssertEqual(controller.requests, 6, "3 rounds × 2 models")
        XCTAssertEqual(controller.completedTurns.count, 6)
        XCTAssertEqual(DebateEngine.stats(turns: controller.completedTurns).rounds, 3)

        // Round 1 turns were blind; Round 2 saw Round 1.
        let r1Requests = captured.filter { $0.1.question.contains("Round 1 (Independent Opening)") }
        XCTAssertEqual(r1Requests.count, 2)
        XCTAssertTrue(r1Requests.allSatisfy { !$0.1.question.contains("<debate>") })
        let r2Fable = try XCTUnwrap(captured.first { $0.0 == .fable && $0.1.question.contains("Round 2 (Rebuttal)") })
        XCTAssertTrue(r2Fable.1.question.contains("Google Neon opening argument"))

        // Continue with a writer steer (Round 4).
        XCTAssertTrue(controller.continueDebate(interjection: "Assume enterprise buyers only.") {
            DebateEngine.material(note: SessionAnalysisSession(title: "Pitch", date: nil, text: "# Pitch\n\nCharge $99."))
        })
        await controller.finish()
        XCTAssertEqual(controller.requests, 8)
        XCTAssertEqual(controller.completedTurns.count, 9, "6 initial + 1 writer steer + 2 follow-up turns")
        XCTAssertEqual(controller.currentRound, 4)

        // Note rename moves the persisted record; a fresh controller restores it on reopen.
        controller.noteMoved(from: "Ideas/pitch.md", to: "Ideas/pricing-pitch.md")
        XCTAssertEqual(controller.sourcePath, "Ideas/pricing-pitch.md")

        let fresh = DebateController()
        fresh.store = { store }
        fresh.noteOpened(path: "Ideas/pricing-pitch.md")
        XCTAssertEqual(fresh.sourcePath, "Ideas/pricing-pitch.md")
        XCTAssertEqual(fresh.focus, "Pricing risk")
        XCTAssertEqual(fresh.completedTurns.count, 9)
        XCTAssertNil(fresh.error)
    }

    func testMidDebateErrorPreservesCompletedTurns() async {
        let controller = DebateController()
        controller.streamProvider = { participant in
            { request in
                AsyncThrowingStream { continuation in
                    if participant == .neon && request.question.contains("Round 2") {
                        continuation.finish(throwing: LibraryAIError.http(429))
                    } else {
                        continuation.yield("\(participant.name) turn completed.")
                        continuation.finish()
                    }
                }
            }
        }
        XCTAssertTrue(controller.begin(path: "idea.md", project: nil, focus: ""))
        controller.send { DebateEngine.material(note: SessionAnalysisSession(title: "Idea", date: nil, text: "# Idea\n\nTest.")) }
        await controller.finish()

        XCTAssertFalse(controller.isWorking)
        XCTAssertEqual(controller.error, LibraryAIError.http(429).message(for: .google))
        XCTAssertEqual(controller.completedTurns.count, 3, "Round 1 (both) + Round 2 (Fable) stay intact")
        XCTAssertNotNil(controller.finishedMarkdown, "Completed turns remain usable")
    }

    // MARK: AppModel Integration & Offscreen Snapshots

    func testAppModelDebateAddToNoteKeepAsNoteAndSnapshots() async throws {
        let library = root.appendingPathComponent("library")
        let support = root.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let store = LibraryStore(root: library)
        let path = "pricing-strategy.md"
        let content = "# Pricing Strategy\n\nDrop the entry tier and focus exclusively on an annual pro plan at $199.\n"
        try Data(content.utf8).write(to: library.appendingPathComponent(path))

        let model = meetingAppModel(support: support, granola: GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("g.json")))
        addTeardownBlock { @MainActor in model.libraryAI.noteDebate.reset() }
        await model.openLibrary(library, persist: false)
        for _ in 0..<600 where model.snapshot.sheets.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        model.selectedSheet = path
        model.openNoteDebate()
        XCTAssertEqual(model.claudePaneMode, .debate)
        XCTAssertTrue(model.isClaudePaneVisible)

        // Snapshot empty Debate pane before running.
        let emptyPng = try XCTUnwrap(DraftTests.renderWindow(model, dark: false))
        print("snapshot: \(try EditorSnapshotTests.write(emptyPng, name: "debate-pane-empty-light").path)")

        model.noteDebate.streamProvider = { participant in
            { request in
                let text: String
                switch (participant, request.question.contains("Round 1 (Independent Opening)"), request.question.contains("Round 2 (Rebuttal)")) {
                case (.fable, true, _):
                    text = "Cutting the entry tier sharpens positioning and eliminates high-churn support load. The real risk in \"focus exclusively on an annual pro plan at $199\" is starving top-of-funnel word of mouth before buyers trust the product enough to commit upfront."
                case (.neon, true, _):
                    text = "Annual-only pricing raises upfront cash flow and filters for committed users, but $199 is a steep blind commitment without a low-friction proof point. Without either a trial or a lightweight tier, conversion will depend entirely on brand reputation."
                case (.fable, false, true):
                    text = "Google Neon assumes a paid entry tier is the only low-friction proof point. A 14-day full-feature trial solves trust without splitting the roadmap or anchoring buyers at a low price."
                case (.neon, false, true):
                    text = "A trial solves evaluation friction, not budget-cycle friction. Solo buyers who love the product still hesitate at a single $199 charge when monthly billing is absent—the real bottleneck is cash outlay, not trust."
                case (.fable, false, false):
                    text = "Neon's distinction between evaluation friction and cash-outlay friction is real. The crux is whether your buyers expense this on a company card (where $199/year is trivial) or pay out of pocket (where monthly matters)."
                default:
                    text = "Fable is right that a separate entry tier muddies the product. The deciding test is running a 30-day cohort comparing $199/year + 14-day trial against $19/month + $199/year and measuring 90-day retained revenue."
                }
                return AsyncThrowingStream { continuation in
                    continuation.yield(text)
                    continuation.finish()
                }
            }
        }

        model.debateOpenNote(scope: .note, focus: "Should we drop the entry tier?")
        await model.noteDebate.finish()
        XCTAssertNotNil(model.noteDebate.finishedMarkdown)
        XCTAssertTrue(model.canAddDebateToNote)
        XCTAssertTrue(model.canKeepDebate)

        for dark in [false, true] {
            let png = try XCTUnwrap(DraftTests.renderWindow(model, dark: dark))
            let name = "debate-pane-finished-\(dark ? "dark" : "light")"
            print("snapshot: \(try EditorSnapshotTests.write(png, name: name).path)")
        }

        // Add to Note inserts the section cleanly and is undoable.
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = scroll
        model.addDebateToNote()
        let saved = try store.read(path).content
        XCTAssertTrue(saved.contains("## Debate (Fable 5.2 & Google Neon)"))
        XCTAssertTrue(saved.contains("**Fable 5.2**"))
        XCTAssertTrue(saved.contains("**Google Neon**"))

        // Keep as Note creates a separate AI-written note beside the source and clears the record.
        model.keepDebateAsNote()
        await model.refresh()
        let keptPath = try XCTUnwrap(model.openSheet?.path)
        XCTAssertNotEqual(keptPath, path)
        XCTAssertTrue(model.isClaudeWritten(keptPath))
        let keptContent = try store.read(keptPath).content
        XCTAssertTrue(keptContent.hasPrefix("# Debate · Pricing Strategy\n\n"))
        XCTAssertFalse(model.noteDebate.hasTurns)
    }

    // MARK: iCloud Sync & Cross-Device Live Following

    func testDebateStoreRoundTripMoveRemoveAndNoiseRules() throws {
        let library = root.appendingPathComponent("synced-lib")
        let syncRoot = DebateStore.root(in: library)
        let path = "Ideas/cafe\u{0301}.md" // NFD
        let nfcPath = "Ideas/café.md"      // NFC
        XCTAssertEqual(DebateStore.fileName(for: path), DebateStore.fileName(for: nfcPath), "NFC-normalized filenames match")

        let file = DebateFile(
            note: nfcPath, project: "Launch", modified: Date(timeIntervalSince1970: 1_700_000_000),
            focus: "Positioning", turns: [DebateTurn(round: 1, phase: .opening, speaker: .fable, text: "Take one.")],
            isRunning: true, statusLine: "Google Neon is answering Fable 5.2…", activeSpeakers: [.neon],
            error: nil, notice: nil, writerDeviceID: "device-mac"
        )
        try DebateStore.write(file, in: syncRoot)
        let url = DebateStore.url(for: nfcPath, in: syncRoot)
        XCTAssertTrue(DebateStore.isDebateURL(url))
        XCTAssertTrue(CloudLibraryDownloads.isNoise(url), "Debate checkpoints must not trigger full library rescans")

        guard case .file(let loaded) = DebateStore.read(path: nfcPath, in: syncRoot) else {
            return XCTFail("Expected decoded DebateFile")
        }
        XCTAssertEqual(loaded.focus, "Positioning")
        XCTAssertEqual(loaded.turns.count, 1)
        XCTAssertTrue(loaded.isRunning)

        // Newer schema is unreadable and never treated as empty.
        let newer = Data(#"{"schema":99}"#.utf8)
        XCTAssertEqual(DebateStore.decode(newer), .unreadable)

        // Move follows note rename.
        XCTAssertTrue(try DebateStore.move(from: nfcPath, to: "Ideas/coffee.md", in: syncRoot))
        XCTAssertEqual(DebateStore.read(path: nfcPath, in: syncRoot), .none)
        if case .file(let moved) = DebateStore.read(path: "Ideas/coffee.md", in: syncRoot) {
            XCTAssertEqual(moved.note, "Ideas/coffee.md")
        } else {
            XCTFail("Moved debate file missing")
        }

        // Remove deletes cleanly.
        try DebateStore.remove(path: "Ideas/coffee.md", in: syncRoot)
        XCTAssertEqual(DebateStore.read(path: "Ideas/coffee.md", in: syncRoot), .none)
    }

    func testCrossDeviceLiveFollowingAndStalenessGuard() async throws {
        let library = root.appendingPathComponent("icloud-sim")
        let syncRoot = DebateStore.root(in: library)
        let path = "Notes/launch.md"
        var clock = Date(timeIntervalSince1970: 1_800_000_000)

        let phone = DebateController()
        phone.libraryRoot = { library }
        phone.now = { clock }

        // Mac writes an active Round 2 checkpoint.
        let midRun = DebateFile(
            note: path, project: nil, modified: clock, focus: "Launch timing",
            turns: [
                DebateTurn(round: 1, phase: .opening, speaker: .fable, text: "Ship in March."),
                DebateTurn(round: 1, phase: .opening, speaker: .neon, text: "Wait until May."),
                DebateTurn(round: 2, phase: .rebuttal, speaker: .fable, text: "Waiting costs momentum.", interrupted: true)
            ],
            isRunning: true, statusLine: "Fable 5.2 is challenging Google Neon…", activeSpeakers: [.fable],
            error: nil, notice: nil, writerDeviceID: "mac-1"
        )
        try DebateStore.write(midRun, in: syncRoot)

        await phone.loadSynced(path: path)
        XCTAssertTrue(phone.isRemoteWorking)
        XCTAssertFalse(phone.isWorking)
        XCTAssertEqual(phone.statusLine, "Fable 5.2 is challenging Google Neon…")
        XCTAssertEqual(phone.activeSpeakers, [.fable])
        XCTAssertEqual(phone.turns.count, 3)
        XCTAssertFalse(phone.canContinue, "Cannot start competing round while Mac is streaming")
        XCTAssertNil(phone.finishedMarkdown)

        // Mac finishes the debate (new mtime/size).
        clock = clock.addingTimeInterval(5)
        let done = DebateFile(
            note: path, project: nil, modified: clock, focus: "Launch timing",
            turns: [
                DebateTurn(round: 1, phase: .opening, speaker: .fable, text: "Ship in March."),
                DebateTurn(round: 1, phase: .opening, speaker: .neon, text: "Wait until May."),
                DebateTurn(round: 2, phase: .rebuttal, speaker: .fable, text: "Waiting costs momentum."),
                DebateTurn(round: 2, phase: .rebuttal, speaker: .neon, text: "Shipping half-baked burns trust.")
            ],
            isRunning: false, statusLine: "", activeSpeakers: [],
            error: nil, notice: nil, writerDeviceID: "mac-1"
        )
        try DebateStore.write(done, in: syncRoot)

        await phone.reloadIfChangedElsewhere(path: path)
        XCTAssertFalse(phone.isRemoteWorking)
        XCTAssertTrue(phone.canContinue, "Phone can now steer Another Round")
        XCTAssertNotNil(phone.finishedMarkdown)
        XCTAssertEqual(phone.completedTurns.count, 4)

        // Stale remote run (>90s old) does not stay stuck spinning.
        let stale = DebateFile(
            note: path, project: nil, modified: clock.addingTimeInterval(-120), focus: "Launch timing",
            turns: [
                DebateTurn(round: 1, phase: .opening, speaker: .fable, text: "Ship in March."),
                DebateTurn(round: 1, phase: .opening, speaker: .neon, text: "Half-written", interrupted: true)
            ],
            isRunning: true, statusLine: "Google Neon is writing…", activeSpeakers: [.neon],
            error: nil, notice: nil, writerDeviceID: "mac-crashed"
        )
        try DebateStore.write(stale, in: syncRoot)
        await phone.loadSynced(path: path)
        XCTAssertFalse(phone.isRemoteWorking, "Stale running file must not spin forever")
        XCTAssertEqual(phone.turns.count, 1, "Interrupted turn dropped, completed turn kept")
        XCTAssertEqual(phone.notice, DebateController.stoppedNotice)
    }

    func testRemoteRunningDebateSnapshot() async throws {
        let library = root.appendingPathComponent("remote-snap-lib")
        let support = root.appendingPathComponent("remote-snap-support")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let path = "pricing.md"
        try Data("# Pricing\n\nAnnual only at $199.\n".utf8).write(to: library.appendingPathComponent(path))
        let remote = DebateFile(
            note: path, project: nil, modified: Date(), focus: "Annual only?",
            turns: [
                DebateTurn(round: 1, phase: .opening, speaker: .fable, text: "Annual-only sharpens positioning but risks starving top-of-funnel word of mouth."),
                DebateTurn(round: 1, phase: .opening, speaker: .neon, text: "Without a trial or monthly tier, solo buyers face steep upfront cash-outlay friction."),
                DebateTurn(round: 2, phase: .rebuttal, speaker: .fable, text: "A 14-day full-feature trial solves trust without splitting the roadmap…", interrupted: true)
            ],
            isRunning: true, statusLine: "Fable 5.2 is challenging Google Neon…", activeSpeakers: [.fable],
            error: nil, notice: nil, writerDeviceID: "other-mac"
        )
        try DebateStore.write(remote, in: DebateStore.root(in: library))

        let model = meetingAppModel(support: support, granola: GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("g.json")))
        addTeardownBlock { @MainActor in model.libraryAI.noteDebate.reset() }
        await model.openLibrary(library, persist: false)
        for _ in 0..<600 where model.snapshot.sheets.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        model.selectedSheet = path
        await model.noteDebate.loadSynced(path: path)
        model.openNoteDebate()
        XCTAssertTrue(model.isDebatingRemotelyOnOpenNote)

        let png = try XCTUnwrap(DraftTests.renderWindow(model, dark: false))
        print("snapshot: \(try EditorSnapshotTests.write(png, name: "debate-pane-remote-light").path)")
    }

    // MARK: Point Highlighting & Conclusion Doc

    func testPointHighlightingSyncsAndWeighsIntoConclusionDoc() async throws {
        let library = root.appendingPathComponent("conclusion-lib")
        let support = root.appendingPathComponent("conclusion-support")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let store = LibraryStore(root: library)
        let path = "pricing-bet.md"
        try Data("# Pricing Bet\n\nCut the entry tier and sell annual-only at $199.\n".utf8)
            .write(to: library.appendingPathComponent(path))

        let model = meetingAppModel(support: support, granola: GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("g.json")))
        addTeardownBlock { @MainActor in model.libraryAI.noteDebate.reset() }
        await model.openLibrary(library, persist: false)
        for _ in 0..<600 where model.snapshot.sheets.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        model.selectedSheet = path
        model.openNoteDebate()

        var conclusionRequests: [AICachedRequest] = []
        model.noteDebate.streamProvider = { participant in
            { request in
                if request.question.contains("Write the Conclusion Doc now.") {
                    conclusionRequests.append(request)
                    let doc = """
                    ### Verdict

                    Keep annual pricing at $199, pair it with a 14-day full-feature trial, and skip maintaining a separate entry tier.

                    ### Where they converged

                    Both Fable 5.2 and Google Neon agree that a stripped-down entry tier splits product focus and weakens positioning.

                    ### The unresolved tension

                    Whether solo out-of-pocket buyers stall on upfront cash outlay even after a strong trial.

                    ### Key points you highlighted

                    Your highlighted point—“A 14-day full-feature trial solves trust without splitting the roadmap”—anchors the call to test trial conversion before introducing monthly billing.

                    ### Recommended next step

                    Run a 30-day cohort comparing $199/year with a 14-day trial against $19/month + $199/year and measure 90-day retained revenue.
                    """
                    return AsyncThrowingStream { $0.yield(doc); $0.finish() }
                }
                let text: String
                switch (participant, request.question.contains("Round 1 (Independent Opening)"), request.question.contains("Round 2 (Rebuttal)")) {
                case (.fable, true, _):
                    text = "Cutting the entry tier sharpens positioning and eliminates high-churn support load. The real risk is starving word of mouth before buyers trust the product enough to commit upfront."
                case (.neon, true, _):
                    text = "Annual-only pricing filters for committed buyers, but $199 is a steep blind commitment without a low-friction proof point."
                case (.fable, false, true):
                    text = "A 14-day full-feature trial solves trust without splitting the roadmap or anchoring buyers at a low price."
                case (.neon, false, true):
                    text = "A trial solves evaluation friction, not cash-outlay friction for solo buyers paying out of pocket."
                case (.fable, false, false):
                    text = "The crux is whether buyers expense $199/year on a company card or pay out of pocket."
                default:
                    text = "Test $199/year + 14-day trial against $19/month + $199/year for 30 days and compare 90-day retained revenue."
                }
                return AsyncThrowingStream { $0.yield(text); $0.finish() }
            }
        }

        model.debateOpenNote(scope: .note, focus: "Should we drop the entry tier?")
        await model.noteDebate.finish()
        let debateHost = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 640),
                                  styleMask: [.titled], backing: .buffered, defer: false)
        debateHost.contentView = model.debateEditor.makeScrollView()
        model.showDebateStream()

        // Highlight a specific sentence in Fable 5.2's Round 1 opening (visible at top of snapshot).
        let needle = "Cutting the entry tier sharpens positioning and eliminates high-churn support load."
        let range = (model.debateEditor.text as NSString).range(of: needle)
        XCTAssertNotEqual(range.location, NSNotFound)
        model.debateEditor.selection = range
        model.refreshDebateHighlightAction()
        XCTAssertEqual(model.debateHighlightAction, .highlight)
        XCTAssertTrue(model.canRunDebateSelectionCommand(.highlight))

        model.highlightDebateSelection()
        await model.noteDebate.waitForSyncWrites()
        XCTAssertEqual(model.noteDebate.highlights.count, 1)
        XCTAssertEqual(model.noteDebate.highlights.first?.speaker, .fable)
        XCTAssertEqual(model.noteDebate.highlights.first?.round, 1)
        XCTAssertEqual(model.debateEditor.noteHighlights.count, 1)

        // Snapshot upgraded editor-typography Debate pane with highlighted point in light & dark mode.
        for dark in [false, true] {
            let png = try XCTUnwrap(DraftTests.renderWindow(model, dark: dark))
            let name = "debate-pane-highlighted-\(dark ? "dark" : "light")"
            print("snapshot: \(try EditorSnapshotTests.write(png, name: name).path)")
        }

        // Generate Conclusion Doc weighing the highlighted point.
        model.generateDebateConclusion(scope: .note)
        await model.noteDebate.finish()
        model.showDebateConclusionStream()
        XCTAssertEqual(model.debateTab, .conclusion)
        XCTAssertEqual(conclusionRequests.count, 1)
        XCTAssertTrue(conclusionRequests[0].question.contains("<highlighted-points>"))
        XCTAssertTrue(conclusionRequests[0].question.contains(needle))
        XCTAssertNotNil(model.noteDebate.finishedConclusion)

        // Snapshot Conclusion Doc in dark & light mode.
        for dark in [false, true] {
            let png = try XCTUnwrap(DraftTests.renderWindow(model, dark: dark))
            let name = "debate-pane-conclusion-\(dark ? "dark" : "light")"
            print("snapshot: \(try EditorSnapshotTests.write(png, name: name).path)")
        }

        // Verify another device loads both the highlight AND the Conclusion Doc from `.ecpad/debates/`.
        let phone = DebateController()
        phone.libraryRoot = { library }
        await phone.loadSynced(path: path)
        XCTAssertEqual(phone.highlights.count, 1)
        XCTAssertEqual(phone.highlights.first?.quote, needle)
        XCTAssertEqual(phone.finishedConclusion, model.noteDebate.finishedConclusion)

        // Add Conclusion to Note inserts `## Conclusion (Debate)` and is excluded from future AI readings.
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = scroll
        model.addDebateConclusionToNote()
        let saved = try store.read(path).content
        XCTAssertTrue(saved.contains("## Conclusion (Debate)"))
        XCTAssertFalse(SessionAnalysisEngine.removing(from: saved).contains("## Conclusion (Debate)"))

        // Keep Conclusion Doc as Note creates `"Conclusion · Pricing Bet"`.
        model.keepDebateConclusionAsNote()
        await model.refresh()
        let keptPath = try XCTUnwrap(model.openSheet?.path)
        XCTAssertNotEqual(keptPath, path)
        let kept = try store.read(keptPath).content
        XCTAssertTrue(kept.hasPrefix("# Conclusion · Pricing Bet\n\n"))
    }

    // MARK: Project Debate Doc

    func testProjectDebateDocReadsProjectMaterialHighlightsAndConclusion() async throws {
        let library = root.appendingPathComponent("proj-debate-lib")
        let support = root.appendingPathComponent("proj-debate-support")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let folder = "Projects/Launch"
        let notePath = "Work/plan.md"
        try FileManager.default.createDirectory(at: library.appendingPathComponent("Work"), withIntermediateDirectories: true)
        try Data("# Launch Plan\n\nShip hardware before opening the software platform.\n".utf8)
            .write(to: library.appendingPathComponent(notePath))
        try ProjectPageTests.writeProject(library, name: "Launch", entries: [(notePath, .notes)])
        try Data("# AI Doc\n\nThe project revolves around hardware-first vs. platform-first sequencing.\n".utf8)
            .write(to: library.appendingPathComponent(ProjectMasterDocs.aiPath(folder)))

        let model = meetingAppModel(support: support, granola: GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("g.json")))
        addTeardownBlock { @MainActor in model.libraryAI.noteDebate.reset() }
        await model.openLibrary(library, persist: false)
        for _ in 0..<600 where model.snapshot.projects.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }

        model.openProjectDebate(folder)
        XCTAssertEqual(model.projectPreview?.type, .debate)
        XCTAssertEqual(model.activeDebatePath, ProjectMasterDocs.debatePath(folder))
        XCTAssertTrue(model.canDebateProject(folder))

        var capturedMaterial = ""
        model.noteDebate.streamProvider = { participant in
            { request in
                if capturedMaterial.isEmpty { capturedMaterial = request.material }
                if request.question.contains("Write the Conclusion Doc now.") {
                    return AsyncThrowingStream { $0.yield("### Verdict\n\nProve the engine on your own hardware first."); $0.finish() }
                }
                return AsyncThrowingStream {
                    $0.yield("\(participant.name) project-level argument grounded in the AI Doc and Launch Plan.")
                    $0.finish()
                }
            }
        }

        model.debateProject(folder, focus: "Hardware first or platform first?")
        await model.noteDebate.finish()
        model.showDebateStream()

        XCTAssertTrue(capturedMaterial.contains("Project under debate: \"Launch\""))
        XCTAssertTrue(capturedMaterial.contains("<ai-doc>"))
        XCTAssertTrue(capturedMaterial.contains("hardware-first vs. platform-first sequencing"))
        XCTAssertTrue(capturedMaterial.contains("Ship hardware before opening"))
        XCTAssertEqual(model.projectDebateRowInfo(folder).badge, "3 rounds")

        let png = try XCTUnwrap(DraftTests.renderWindow(model, dark: true))
        print("snapshot: \(try EditorSnapshotTests.write(png, name: "project-debate-doc-dark").path)")

        model.generateProjectDebateConclusion(folder)
        await model.noteDebate.finish()
        XCTAssertEqual(model.projectDebateRowInfo(folder).badge, "Conclusion")
        XCTAssertNotNil(model.noteDebate.finishedConclusion)
    }
}
