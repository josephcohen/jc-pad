import AppKit
import XCTest

@MainActor
final class AIAppModelTests: XCTestCase {
    func testSourceOpensCitedChunkAndRefusesAnEditedSource() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-ai-navigation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let text = String(repeating: "x", count: 5980) + "repeated quote" + String(repeating: "y", count: 1000) + "repeated quote"
        try Data(text.utf8).write(to: root.appendingPathComponent("note.md"))
        let ai = LibraryAIController(requestProvider: { XCTFail("Disabled analysis must not request credentials"); return nil }, location: { $0.appendingPathComponent("support/index.json") })
        defer { ai.cancel() }
        let granola = GranolaController(clientProvider: { XCTFail("No Granola request expected"); return nil }, ledgerURL: root.appendingPathComponent("support/granola.json"))
        let model = AppModel(lock: AppLock(enabled: false), granola: granola,
            connectionURL: { $0.appendingPathComponent("support/connections.json") }, libraryAI: ai)
        await model.openLibrary(root, persist: false)
        for _ in 0..<100 where model.snapshot.sheets.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.snapshot.sheets.count, 1)
        ai.refresh()
        for _ in 0..<100 where ai.chunks.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let source = try XCTUnwrap(ai.chunks.last)
        XCTAssertEqual(ai.chunks.count, 2)
        let evidence = AIEvidence(chunkID: source.id, quote: "repeated quote")
        model.selectedSheet = "note.md"
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { window.close() }
        model.openAISource(evidence)
        XCTAssertEqual(model.editor.selection, NSRange(location: 6994, length: 14))
        model.selectAIFolder(AIFolder.id(for: "Automatic"))
        XCTAssertEqual(model.scope, .aiFolder(AIFolder.id(for: "Automatic")), "Virtual folder names are navigation, never filesystem destinations")
        model.editor.storage.replaceCharacters(in: NSRange(location: 6500, length: 0), with: "changed")
        model.openAISource(evidence)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(model.scope, .all)
    }

    func testAIFoldersFilterTheDrawerWithoutMovingFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-ai-folders-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Work"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["Work/plan.md", "garden.md", "loose.md"] {
            try Data("# \(path)\n\nSynthetic fixture.".utf8).write(to: root.appendingPathComponent(path))
        }
        let stateURL = root.appendingPathComponent("support/index.json")
        // Enabled so the drawer shows AI folders; no credentials, so no request can start.
        let ai = LibraryAIController(requestProvider: { nil }, location: { _ in stateURL })
        defer { ai.cancel() }
        var cache = AIIndexState(model: ai.modelName)
        cache.folders = [AIFolder(name: "Projects", explanation: "Synthetic", paths: ["Work/plan.md"]),
                         AIFolder(name: "Gardening", explanation: "Synthetic", paths: ["garden.md", "deleted.md"])]
        try cache.save(stateURL)
        try Data(#"{"enabled":true}"#.utf8).write(to: root.appendingPathComponent("support/settings.json"))
        let granola = GranolaController(clientProvider: { XCTFail("No Granola request expected"); return nil }, ledgerURL: root.appendingPathComponent("support/granola.json"))
        let model = AppModel(lock: AppLock(enabled: false), granola: granola,
            connectionURL: { $0.appendingPathComponent("support/connections.json") }, libraryAI: ai)
        await model.openLibrary(root, persist: false)
        for _ in 0..<100 where model.snapshot.sheets.count < 3 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(ai.folders.map(\.name), ["Gardening", "Projects"], "Sorted by name")
        XCTAssertEqual(ai.folders.first?.paths, ["garden.md"], "Deleted notes drop out")
        XCTAssertEqual(ai.unsortedPaths, ["loose.md"])
        func listed() -> [String] { model.recentSections().flatMap(\.sheets).map(\.path).sorted() }
        XCTAssertEqual(listed(), ["Work/plan.md", "garden.md", "loose.md"])
        model.selectAIFolder(AIFolder.id(for: "Projects"))
        XCTAssertEqual(listed(), ["Work/plan.md"])
        model.selectAIFolder(AIFolder.unsortedID)
        XCTAssertEqual(listed(), ["loose.md"])
        // Revealing a note in the current folder keeps the filter; one outside it widens to All Notes.
        let loose = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "loose.md" })
        model.reveal(loose)
        XCTAssertEqual(model.scope, .aiFolder(AIFolder.unsortedID))
        let plan = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "Work/plan.md" })
        model.reveal(plan)
        XCTAssertEqual(model.scope, .all)
        XCTAssertEqual(listed().count, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("Work/plan.md").path), "Files never move")
    }

    func testDrawerShowsAIFoldersOnlyWhenEnabledAndDropsAVanishedFolderFilter() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-ai-drawer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Work"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["Work/plan.md", "garden.md"] {
            try Data("# \(path)\n\nSynthetic fixture.".utf8).write(to: root.appendingPathComponent(path))
        }
        let stateURL = root.appendingPathComponent("support/index.json")
        let ai = LibraryAIController(requestProvider: { nil }, location: { _ in stateURL })
        defer { ai.cancel() }
        var cache = AIIndexState(model: ai.modelName)
        cache.folders = [AIFolder(name: "Projects", explanation: "Synthetic", paths: ["Work/plan.md"]),
                         AIFolder(name: "Gardening", explanation: "Synthetic", paths: ["garden.md"])]
        try cache.save(stateURL)
        let model = AppModel(lock: AppLock(enabled: false), libraryAI: ai)
        await model.openLibrary(root, persist: false)
        for _ in 0..<100 where model.snapshot.sheets.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        // Library AI off: no Folders section, even though a cache has some.
        XCTAssertFalse(ai.enabled)
        XCTAssertFalse(model.showsAIFolders)
        ai.setEnabled(true)
        XCTAssertTrue(model.showsAIFolders)
        XCTAssertNil(ai.folderPlaceholder)
        let sheets = model.snapshot.sheets
        model.selectAIFolder(AIFolder.id(for: "Projects"))
        // The folder's only note goes away: the filter is cleared, and stays cleared when it returns.
        ai.update(sheets: sheets.filter { $0.path != "Work/plan.md" }, library: root, unlocked: true)
        XCTAssertEqual(model.scope, .all)
        ai.update(sheets: sheets, library: root, unlocked: true)
        XCTAssertEqual(ai.folders.map(\.name), ["Gardening", "Projects"])
        XCTAssertEqual(model.scope, .all)
        XCTAssertEqual(model.recentSections().flatMap(\.sheets).count, 2)
        // Turning Library AI off hides the folders and drops the filter.
        model.selectAIFolder(AIFolder.id(for: "Gardening"))
        ai.setEnabled(false)
        XCTAssertFalse(model.showsAIFolders)
        XCTAssertEqual(model.scope, .all)
        XCTAssertEqual(ai.folderPlaceholder, .turnOn)
    }

    func testFolderPlaceholderFollowsTheAnalysis() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-ai-placeholder-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["one.md", "two.md"] {
            try Data("# \(path)\n\nSynthetic fixture.".utf8).write(to: root.appendingPathComponent(path))
        }
        let sheets = try LibraryStore(root: root).scan().sheets
        // No key: enabled, but the run stops before any request; the row offers setup.
        let keyless = LibraryAIController(requestProvider: { nil }, location: { $0.appendingPathComponent("support/a/index.json") })
        defer { keyless.cancel() }
        keyless.update(sheets: sheets, library: root, unlocked: true)
        keyless.setEnabled(true)
        for _ in 0..<200 where !keyless.needsKey { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(keyless.folderPlaceholder, .turnOn)
        // A run that never answers: organizing, counting notes to sort; Pause turns it into Refresh.
        let slow = LibraryAIController(requestProvider: { { _, _ in try await Task.sleep(for: .seconds(600)); return "" } },
                                       location: { $0.appendingPathComponent("support/b/index.json") })
        defer { slow.cancel() }
        slow.update(sheets: sheets, library: root, unlocked: true)
        slow.setEnabled(true)
        for _ in 0..<200 where !slow.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(slow.folderPlaceholder, .organizing(done: 0, total: 2))
        XCTAssertEqual(slow.folderPlaceholder?.title, "Organizing your notes · 0 of 2")
        XCTAssertFalse(slow.folderPlaceholder?.opensInsights ?? true)
        slow.stop()
        XCTAssertEqual(slow.folderPlaceholder, .paused)
        XCTAssertEqual(slow.folderPlaceholder?.title, "Organizing paused · Refresh")
    }

    func testUnavailablePlaceholdersAreReportedWithoutReadingContents() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-ai-coverage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent(".later.md.icloud"))
        try Data().write(to: root.appendingPathComponent("empty.md"))
        let snapshot = try LibraryStore(root: root).scan()
        XCTAssertEqual(snapshot.pendingDownloads, 1)
        XCTAssertEqual(snapshot.sheets.count, 1)
        XCTAssertTrue(snapshot.sheets[0].contentAvailable, "An empty downloaded note is available")
        XCTAssertTrue(AICorpus.chunks(from: snapshot.sheets).isEmpty)
    }

    func testSearchOffersAskOnlyForQuestionsOnceLibraryAIIsReady() {
        XCTAssertTrue(GlobalSearch.offersAsk(query: "what helped me plan", aiReady: true))
        XCTAssertTrue(GlobalSearch.offersAsk(query: "  why?  ", aiReady: true))
        XCTAssertFalse(GlobalSearch.offersAsk(query: "what helped me plan", aiReady: false))
        XCTAssertFalse(GlobalSearch.offersAsk(query: "garden beds", aiReady: true))
        XCTAssertFalse(GlobalSearch.offersAsk(query: "garden", aiReady: true))
        XCTAssertFalse(GlobalSearch.offersAsk(query: "   ", aiReady: true))
        XCTAssertFalse(GlobalSearch.offersAsk(query: "?", aiReady: true))
        XCTAssertTrue(GlobalSearch.offersAsk(query: "one two  three", aiReady: true))
    }

    func testAskFromSearchOpensInsightsAndAsksTheTrimmedQuery() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-search-ask-\(UUID().uuidString)")
        let support = root.appendingPathComponent("support")
        let library = root.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let text = "# Garden\n\nA long walk to the allotment helped me plan.\n"
        try Data(text.utf8).write(to: library.appendingPathComponent("garden.md"))
        let chunks = AICorpus.chunks(from: [SheetMeta(path: "garden.md", title: "", excerpt: "", mtime: .distantPast, group: "", content: text)])
        let summaries = Dictionary(uniqueKeysWithValues: chunks.map { ($0.id, AIChunkSummary(id: $0.id, summary: "Planning the garden.", evidence: [])) })
        let cache = support.appendingPathComponent("index.json")
        try AIIndexState(summaries: summaries, fingerprint: LibraryAIEngine.fingerprint(chunks)).save(cache)
        try Data(#"{"enabled":true}"#.utf8).write(to: support.appendingPathComponent("settings.json"))
        let suite = "ec-search-ask-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var systems: [String] = []
        let ai = LibraryAIController(requestProvider: {
            { system, _ in
                systems.append(system)
                return #"{"ids":[],"insights":[]}"#
            }
        }, location: { _ in cache }, defaults: defaults)
        defer { ai.cancel() }
        let granola = GranolaController(clientProvider: { nil }, ledgerURL: root.appendingPathComponent("granola.json"))
        let model = AppModel(lock: AppLock(enabled: false), granola: granola,
                             connectionURL: { _ in root.appendingPathComponent("connections.json") }, libraryAI: ai,
                             pinsURL: { _ in root.appendingPathComponent("pins.json") },
                             journalURL: { _ in root.appendingPathComponent("journal.json") })
        await model.openLibrary(library, persist: false)
        for _ in 0..<800 where ai.chunks.isEmpty || ai.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(ai.enabled)
        XCTAssertGreaterThan(ai.analyzedPassages, 0)
        XCTAssertTrue(systems.isEmpty, "A complete saved analysis sends nothing")

        var streamed: [[ChatMessage]] = []
        ai.conversations.streamProvider = { { _, messages in
            streamed.append(messages)
            return AsyncThrowingStream { $0.yield("Synthetic reply."); $0.finish() }
        } }
        model.showGlobalSearch = true
        model.askLibraryAI("  What helped me plan?  \n")
        XCTAssertFalse(model.showGlobalSearch)
        XCTAssertTrue(model.showsInsights, "The question is asked on the Insights page")
        XCTAssertEqual(model.conversations.activeConversation?.scope, .library)
        XCTAssertEqual(model.conversations.activeConversation?.messages.map(\.text), ["What helped me plan?"])
        XCTAssertTrue(model.conversations.isChatting)
        await model.conversations.finishChat()
        XCTAssertTrue(systems.contains { $0.contains("Question: What helped me plan?") }, "The reading model chooses the passages")
        XCTAssertEqual(streamed.map { $0.map(\.text) }, [["What helped me plan?"]])
        XCTAssertEqual(model.conversations.activeConversation?.messages.map(\.text), ["What helped me plan?", "Synthetic reply."])
        XCTAssertEqual(model.conversations.activeConversation?.title, "What helped me plan?")
        XCTAssertTrue(model.focusChatComposer)

        // Closing search any other way opens nothing.
        model.closeInsights()
        model.showGlobalSearch = true
        model.showGlobalSearch = false
        XCTAssertFalse(model.showsInsights)
    }

    // MARK: Conversations

    /// A temp library with one analyzed note, Library AI on, a fake reading model (no margin
    /// comments, no passages chosen) and a fake chat stream recording what it is sent.
    private func conversationFixture() async throws -> (model: AppModel, root: URL, sent: () -> [(system: String, messages: [ChatMessage])]) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-conversations-\(UUID().uuidString)")
        let support = root.appendingPathComponent("support")
        let library = root.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try Data(Self.gardenNote.utf8).write(to: library.appendingPathComponent("garden.md"))
        let chunks = AICorpus.chunks(from: [SheetMeta(path: "garden.md", title: "", excerpt: "", mtime: .distantPast, group: "", content: Self.gardenNote)])
        let summaries = Dictionary(uniqueKeysWithValues: chunks.map { ($0.id, AIChunkSummary(id: $0.id, summary: "Planning the garden beds.", evidence: [])) })
        let cache = support.appendingPathComponent("index.json")
        try AIIndexState(summaries: summaries, fingerprint: LibraryAIEngine.fingerprint(chunks)).save(cache)
        try Data(#"{"enabled":true}"#.utf8).write(to: support.appendingPathComponent("settings.json"))
        let suite = "ec-conversations-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let ai = LibraryAIController(requestProvider: {
            { system, _ in system.contains(AIPrompts.marginRules) ? #"{"comments":[]}"# : #"{"ids":[]}"# }
        }, location: { _ in cache }, defaults: defaults)
        var sent: [(system: String, messages: [ChatMessage])] = []
        ai.conversations.streamProvider = { { system, messages in
            sent.append((system, messages))
            return AsyncThrowingStream { $0.yield("Synthetic reply."); $0.finish() }
        } }
        let granola = GranolaController(clientProvider: { nil }, ledgerURL: root.appendingPathComponent("granola.json"))
        let model = AppModel(lock: AppLock(enabled: false), granola: granola,
                             connectionURL: { _ in root.appendingPathComponent("connections.json") }, libraryAI: ai,
                             pinsURL: { _ in root.appendingPathComponent("pins.json") },
                             journalURL: { _ in root.appendingPathComponent("journal.json") })
        await model.openLibrary(library, persist: false)
        return (model, root, { sent })
    }

    static let gardenNote = "# Garden\n\nA long walk to the allotment helped me plan the raised beds for the tomatoes this spring.\n\nThe soil needs compost.\n"

    func testDiscussOpensALibraryConversationOnInsights() async throws {
        let (model, root, sent) = try await conversationFixture()
        defer { model.libraryAI.cancel(); try? FileManager.default.removeItem(at: root) }
        for _ in 0..<100 where model.snapshot.sheets.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let discuss = try XCTUnwrap(model.libraryAI.insights.onDiscuss, "Discuss is wired on the Mac")
        let quote = InsightQuote(chunkID: "fixture", quote: "helped me plan", day: "2026-10-05", path: "garden.md", title: "Garden")
        discuss(ClaudeNote(kind: .question, title: "Why walk to plan?", body: "Walking comes before every plan.", quote: quote))
        XCTAssertTrue(model.showsInsights)
        let opened = try XCTUnwrap(model.conversations.activeConversation)
        XCTAssertEqual(opened.scope, .library)
        XCTAssertEqual(opened.messages.map(\.role), [.assistant])
        XCTAssertEqual(opened.messages.first?.text,
                       "Question: Why walk to plan?\n\nWalking comes before every plan.\n\n“helped me plan” (Garden, \(WrittenDate.display("2026-10-05")))")
        XCTAssertEqual(opened.title, "Question: Why walk to plan? Walking…")
        model.sendChat("Is that true?")
        await model.conversations.finishChat()
        XCTAssertEqual(sent().last?.messages.first?.text, ChatEngine.openingLead)
        // Another item starts its own conversation rather than continuing this one.
        discuss(ClaudeNote(kind: .reading, title: "A book", body: "Something to read."))
        XCTAssertNotEqual(model.conversations.activeConversation?.id, opened.id)
        XCTAssertEqual(model.conversations.conversations.count, 2)
    }
}
