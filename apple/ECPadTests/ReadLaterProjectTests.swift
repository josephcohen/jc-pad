import AppKit
import XCTest

/// Personal OS's Read Later queue for the project tests: canned pages and articles.
private actor ReadLaterQueue: ReadLaterTransport {
    var summaries: [ReadLaterSummary]
    var articles: [String: ReadLaterArticle]

    init(_ articles: [ReadLaterArticle]) {
        summaries = articles.map { ReadLaterSummary(id: $0.id, url: $0.url, title: $0.title, savedAt: $0.savedAt) }
        self.articles = Dictionary(uniqueKeysWithValues: articles.map { ($0.id, $0) })
    }

    func items(cursor: String?, token: String) async throws -> ReadLaterPage { ReadLaterPage(items: summaries, nextCursor: nil) }

    func item(id: String, token: String) async throws -> ReadLaterArticle {
        guard let article = articles[id] else { throw PersonalOSCaptureError.status(404) }
        return article
    }

    func add(_ article: ReadLaterArticle) {
        articles[article.id] = article
        summaries.insert(ReadLaterSummary(id: article.id, url: article.url, title: article.title, savedAt: article.savedAt), at: 0)
    }
}

/// The Read Later project (2026-11-17, Eddie: “there should be a read later project”): the Mac's
/// sync makes `Projects/Read Later` once through the app's New Project path and lists every
/// imported article in it (new ones as they arrive, the ones imported before once); the shared
/// ledger remembers the project and each listing, so an article taken off stays off, a deleted
/// project is never made again and two Macs never list one twice. Claude's filing leaves it
/// alone both ways, the automatic AI Doc, kinds and tags never ask Claude about it, and an
/// explicit Synthesize on it reads its articles. Temp libraries only; no network, no real key.
@MainActor
final class ReadLaterProjectTests: XCTestCase {
    private var root: URL!
    private var models: [AppModel] = []
    private let folder = "Projects/Read Later"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-read-later-project-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        for model in models {
            model.readLater.stopTimer()
            model.libraryAI.cancel()
            model.projectSuggestions.cancel()
            model.personalOSActivities.cancel()
        }
        models = []
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private var library: URL { root.appendingPathComponent("library") }

    nonisolated private static let earlier = Date(timeIntervalSince1970: 1_793_714_700)   // 2026-11-03
    nonisolated private static let later = Date(timeIntervalSince1970: 1_793_801_100)     // 2026-11-04

    private static func article(_ id: String, _ title: String, saved: Date = later) -> ReadLaterArticle {
        ReadLaterArticle(id: id, url: "https://site.example/\(id)", title: title, byline: nil, siteName: nil,
                         savedAt: saved, archivedAt: nil, markdown: "What \(title) says about gardens.")
    }

    private static let alpha = article("cka", "Alpha", saved: earlier)
    private static let beta = article("ckb", "Beta")

    /// Answers the filing question (“The projects: …”) with `reply`; the synthesis is counted.
    final class FakeClaude {
        var filingInputs: [String] = []
        var reply = #"{"projects":[{"name":"Read Later","kind":"research","reason":"An article."}]}"#
        var request: AIRequest {
            { [unowned self] _, input in
                guard input.hasPrefix("The projects:") else { throw CancellationError() }
                self.filingInputs.append(input)
                return self.reply
            }
        }
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    /// Build 158's library: Alpha and Beta imported into `Read Later/` (the ledger names them, no
    /// project yet), a note of his own at the root and a Deal project.
    private func writeLibrary() throws {
        let files = ["mine.md": "# Buyer call\n\nThe buyer wants terms by Friday.\n",
                     "Work/kickoff.md": "# Kickoff\n\nFirst call.\n",
                     "Read Later/Alpha.md": ReadLaterNote.markdown(Self.alpha, timeZone: .gmt),
                     "Read Later/Beta.md": ReadLaterNote.markdown(Self.beta, timeZone: .gmt)]
        for (path, text) in files {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try ProjectPageTests.writeProject(library, name: "Deal", entries: [("Work/kickoff.md", .notes)], description: "Selling the company.")
        var ledger = ReadLaterLedger()
        for (article, path) in [(Self.alpha, "Read Later/Alpha.md"), (Self.beta, "Read Later/Beta.md")] {
            ledger.items[article.id] = .init(path: path, savedAt: article.savedAt, hash: ReadLaterLedger.hash(files[path]!), url: article.url)
        }
        try ledger.save(for: library)
    }

    /// A Mac opening the library: its launch run of the sync (the queue) and the project step.
    private func makeModel(_ queue: ReadLaterQueue, fake: FakeClaude = FakeClaude(), device: String = "mac") async throws -> AppModel {
        let support = root.appendingPathComponent("support-\(device)")
        let suite = "ec-read-later-project-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let ai = LibraryAIController(requestProvider: { role in role == .reading ? fake.request : nil },
                                     location: { _ in support.appendingPathComponent("ai/index.json") }, defaults: defaults)
        let model = AppModel(lock: AppLock(enabled: false),
                             granola: GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("granola.json")),
                             connectionURL: { _ in support.appendingPathComponent("connections.json") }, libraryAI: ai,
                             datingExport: DatingExportController(location: { _ in support.appendingPathComponent("dating.json") }, readToken: { _ in nil }),
                             readLater: ReadLaterController(transport: { _ in queue }, readToken: { "test-token" }, defaults: defaults),
                             pinsURL: { _ in support.appendingPathComponent("pins.json") },
                             journalURL: { _ in support.appendingPathComponent("journal.json") },
                             openLoopsURL: { _ in support.appendingPathComponent("loops.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") },
                             projectSuggestions: ProjectSuggestionController(delay: .milliseconds(30)))
        models.append(model)
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count >= 4 }
        return model
    }

    /// One Sync Now, waited for (the project step runs right after the run).
    private func syncNow(_ model: AppModel) async throws {
        let before = model.readLater.lastFinishedSync
        model.syncReadLater(explicit: true)
        try await until { model.readLater.lastFinishedSync != before && !model.readLater.isSyncing }
    }

    private func ledger() throws -> ReadLaterLedger { try XCTUnwrap(ReadLaterLedger.load(for: library)) }

    private func projectText() throws -> String {
        try String(contentsOf: library.appendingPathComponent(ProjectFile.path(folder: folder)), encoding: .utf8)
    }

    private func projectFolders() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: library.appendingPathComponent(ProjectFile.folder).path)
            .filter { !$0.hasPrefix(".") }.sorted()
    }

    private func listed(_ text: String) -> [String] {
        ProjectFile.parse(text, path: ProjectFile.path(folder: folder)).entries.map(\.target)
    }

    /// The launch run made the project and listed what build 158 imported.
    private func modelWithProject(_ queue: ReadLaterQueue, fake: FakeClaude = FakeClaude()) async throws -> AppModel {
        try writeLibrary()
        let model = try await makeModel(queue, fake: fake)
        try await until { (try? self.ledger().items.values.allSatisfy(\.isListed)) == true }
        try await until { model.project(folder)?.contains("Read Later/Beta.md") == true }
        return model
    }

    // MARK: The project

    func testTheProjectIsMadeOnceAndListsTheArticlesImportedBefore() async throws {
        let model = try await modelWithProject(ReadLaterQueue([Self.alpha, Self.beta]))
        let record = try XCTUnwrap(try ledger().project)
        XCTAssertEqual(record.folder, folder)
        XCTAssertFalse(record.isRemoved)
        XCTAssertEqual(try projectFolders(), ["Deal", "Read Later"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.appendingPathComponent("\(folder)/CLAUDE.md").path),
                      "made by the app's own New Project path")
        let text = try projectText()
        XCTAssertTrue(text.hasPrefix("# Read Later\n"))
        XCTAssertEqual(listed(text), ["Read Later/Alpha.md", "Read Later/Beta.md"], "the backfill, oldest saved first")
        XCTAssertTrue(text.contains("[Alpha]("), "listed under the article's title")
        XCTAssertTrue(model.isInProject("Read Later/Alpha.md", folder))
        XCTAssertTrue(model.projectSuggestions.isSettled("Read Later/Alpha.md"), "listed: Claude never files it anywhere else")
        XCTAssertTrue(model.isReadLaterProject(folder))
        XCTAssertFalse(model.isReadLaterProject("Projects/Deal"))
        XCTAssertEqual(try String(contentsOf: library.appendingPathComponent("Read Later/Alpha.md"), encoding: .utf8),
                       ReadLaterNote.markdown(Self.alpha, timeZone: .gmt), "the article itself is never touched")

        // Every later run: no second project, nothing listed again.
        try await syncNow(model)
        try await syncNow(model)
        XCTAssertEqual(try projectFolders(), ["Deal", "Read Later"])
        XCTAssertEqual(Data(try projectText().utf8), Data(text.utf8))
        XCTAssertEqual(try ledger().project, record)
    }

    func testANewImportIsListedAsItArrives() async throws {
        let queue = ReadLaterQueue([Self.alpha, Self.beta])
        let model = try await modelWithProject(queue)
        await queue.add(Self.article("ckc", "Gamma"))
        try await syncNow(model)
        XCTAssertEqual(listed(try projectText()), ["Read Later/Alpha.md", "Read Later/Beta.md", "Read Later/Gamma.md"])
        XCTAssertEqual(try ledger().items["ckc"]?.isListed, true)
        try await until { model.project(folder)?.contains("Read Later/Gamma.md") == true }
    }

    func testAnArticleTakenOffTheProjectIsNeverListedAgain() async throws {
        let model = try await modelWithProject(ReadLaterQueue([Self.alpha, Self.beta]))
        model.removeFromProject(folder: folder, target: "Read Later/Alpha.md")
        XCTAssertEqual(listed(try projectText()), ["Read Later/Beta.md"])
        try await syncNow(model)
        XCTAssertEqual(listed(try projectText()), ["Read Later/Beta.md"], "his removal stands")
        XCTAssertEqual(try ledger().items["cka"]?.isListed, true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.appendingPathComponent("Read Later/Alpha.md").path), "the note stays in its folder")
    }

    func testADeletedProjectIsNeverMadeAgainAndArticlesKeepArriving() async throws {
        let queue = ReadLaterQueue([Self.alpha, Self.beta])
        let model = try await modelWithProject(queue)
        let project = try XCTUnwrap(model.project(folder))
        model.trashProject(project)
        try await until { model.project(self.folder) == nil }

        await queue.add(Self.article("ckc", "Gamma"))
        try await syncNow(model)
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.appendingPathComponent("Read Later/Gamma.md").path), "imports go on")
        XCTAssertEqual(try projectFolders(), ["Deal"], "not made again")
        XCTAssertEqual(try ledger().project?.isRemoved, true)
        XCTAssertNotEqual(try ledger().items["ckc"]?.isListed, true)
        XCTAssertFalse(model.isReadLaterProject(folder))

        // Later passes: still nothing made, and the ledger is not written for it again.
        let stamp = try FileManager.default.attributesOfItem(atPath: ReadLaterLedger.url(for: library).path)[.modificationDate] as? Date
        let report = model.updateReadLaterProject()
        XCTAssertEqual(report, ReadLaterProjectReport(removed: true))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: ReadLaterLedger.url(for: library).path)[.modificationDate] as? Date, stamp,
                       "seen once, logged once")
        try await syncNow(model)
        XCTAssertEqual(try projectFolders(), ["Deal"])
    }

    func testTwoMacsSharingTheLedgerListEachArticleOnce() async throws {
        let queue = ReadLaterQueue([Self.alpha, Self.beta])
        let first = try await modelWithProject(queue)
        let text = try projectText()

        // The second Mac opens the same library: its launch run lists nothing again.
        let second = try await makeModel(queue, device: "other")
        try await syncNow(second)
        XCTAssertEqual(Data(try projectText().utf8), Data(text.utf8))
        XCTAssertEqual(try projectFolders(), ["Deal", "Read Later"])

        // Both read the ledger before either recorded the listing: the second finds them listed.
        try ReadLaterLedger.update(for: library) { ledger in
            for id in ledger.items.keys { ledger.items[id]?.listed = nil }
        }
        second.readLaterLedgerMemo = nil
        XCTAssertEqual(second.updateReadLaterProject(), ReadLaterProjectReport(listed: 0, alreadyListed: 2))
        XCTAssertEqual(Data(try projectText().utf8), Data(text.utf8), "never listed twice")
        XCTAssertTrue(try ledger().items.values.allSatisfy(\.isListed))

        // The project's record lost (an older build rewrote the ledger): adopted, not made twice.
        try ReadLaterLedger.update(for: library) { $0.project = nil }
        let report = first.updateReadLaterProject()
        XCTAssertEqual(report?.adopted, true)
        XCTAssertEqual(report?.created, false)
        XCTAssertEqual(try projectFolders(), ["Deal", "Read Later"])
        XCTAssertEqual(try ledger().project?.folder, folder)
    }

    // MARK: Claude leaves it alone

    func testClaudesFilingLeavesReadLaterAloneBothWays() async throws {
        let fake = FakeClaude()
        let model = try await modelWithProject(ReadLaterQueue([Self.alpha, Self.beta]), fake: fake)
        model.libraryAI.setEnabled(true)
        try await until { model.projectSuggestions.filingReady }

        // Never a Read Later article into another project, even taken off Read Later.
        model.removeFromProject(folder: folder, target: "Read Later/Alpha.md")
        XCTAssertTrue(model.isReadLaterArticle("Read Later/Alpha.md"))
        XCTAssertFalse(model.mayAutoFile("Read Later/Alpha.md"))
        XCTAssertTrue(model.mayAutoFile("mine.md"), "his own notes are still filed")

        // Never another note into Read Later: not offered to Claude, and an answer naming it does nothing.
        model.projectSuggestions.noteSaved(path: "mine.md", text: "# Buyer call\n\nThe buyer wants terms by Friday.\n")
        await model.projectSuggestions.finishPending()
        try await until { !fake.filingInputs.isEmpty }
        XCTAssertTrue(fake.filingInputs[0].contains("Deal"))
        XCTAssertFalse(fake.filingInputs[0].contains("Read Later"), "the Read Later project is never a choice")
        XCTAssertFalse(model.isInProject("mine.md", folder))
        XCTAssertNil(model.autoFile("mine.md", entry: .init(revision: "r", projects: [folder])))
        XCTAssertFalse(model.isInProject("mine.md", folder))
        XCTAssertFalse(model.filingFolderChoices.contains { $0.path == ReadLaterNote.folder }, "nor the Read Later folder")
    }

    func testNoAutomaticAIDocKindsOrTagsForTheReadLaterProject() async throws {
        let model = try await modelWithProject(ReadLaterQueue([Self.alpha, Self.beta]))
        let synthesis = model.libraryAI.projectSynthesis
        XCTAssertEqual(synthesis.folders(), ["Projects/Deal"])
        XCTAssertFalse(model.projectKindCandidates().flatMap { $0 }.contains { ReadLaterNote.isInFolder($0.target) })
        XCTAssertEqual(model.projectTagCandidates().map(\.folder), ["Projects/Deal"])

        // The AI Doc's automatic run, with a key: Deal is asked about, Read Later never.
        var inputs: [String] = []
        let automatic = ProjectSynthesisController(quiet: .zero, checkDelay: .zero, automatic: true)
        automatic.folders = synthesis.folders
        automatic.input = synthesis.input
        automatic.configure(request: { _ in { _, input, _ in inputs.append(input); throw CancellationError() } },
                            persona: { .default }, allowed: { true })
        automatic.load(directory: root.appendingPathComponent("projects-ai"))
        automatic.materialChanged(.everything)
        await automatic.finishPending()
        XCTAssertEqual(automatic.checkedInputs[folder], nil, "its material is never even built")
        XCTAssertEqual(automatic.checkedInputs["Projects/Deal"], 1)
        XCTAssertEqual(inputs.count, 1)
        XCTAssertFalse(inputs.joined().contains("gardens"), "no request reads an article")
        automatic.cancel()
    }

    func testExplicitSynthesizeOnTheReadLaterProjectReadsItsArticles() async throws {
        let model = try await modelWithProject(ReadLaterQueue([Self.alpha, Self.beta]))
        let items = model.projectSynthesisItems(folder)
        XCTAssertEqual(Set(items.map(\.title)), ["Alpha", "Beta"])
        XCTAssertTrue(items.allSatisfy { $0.text?.contains("says about gardens") == true }, "Synthesize's project scope reads the articles")
        XCTAssertEqual(model.projectMaterial(folder)?.notes.count, 2, "and so does the project's Ask")
        XCTAssertNotNil(model.projectSynthesisInput(folder), "Update on its AI Doc still has its material")

        model.selectedSheet = "Read Later/Alpha.md"
        try await until { model.openSheet?.path == "Read Later/Alpha.md" }
        XCTAssertEqual(model.analysisProject?.folder, folder)
        XCTAssertTrue(model.analysisScopes(.synthesize).contains(.project))
        XCTAssertTrue(model.analysisScopes(.analyze).contains(.project))
    }

    // MARK: The ledger

    func testTheLedgerReadsBuild158sFileAndFollowsARename() throws {
        let old = #"{"items":{"cka":{"hash":"h","path":"Read Later/Alpha.md","savedAt":"2026-11-03T14:05:00Z"}},"waiting":{}}"#
        try FileManager.default.createDirectory(at: ReadLaterLedger.url(for: root).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(old.utf8).write(to: ReadLaterLedger.url(for: root))
        var ledger = try XCTUnwrap(ReadLaterLedger.load(for: root))
        XCTAssertNil(ledger.project)
        XCTAssertEqual(ledger.unlisted.map(\.id), ["cka"])
        ledger.project = .init(folder: folder, createdAt: Self.earlier)
        ledger.remap(from: folder, to: "Projects/To Read", descendants: true)
        XCTAssertEqual(ledger.project?.folder, "Projects/To Read")
        ledger.remap(from: "Projects/Deal", to: "Projects/Sale", descendants: true)
        XCTAssertEqual(ledger.project?.folder, "Projects/To Read")
        ledger.items["cka"]?.listed = true
        XCTAssertTrue(ledger.unlisted.isEmpty)
        try ledger.save(for: root)
        XCTAssertEqual(ReadLaterLedger.load(for: root), ledger)
    }
}
