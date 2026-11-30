import AppKit
import XCTest

/// The backend's capture inbox in canned replies. The backend lists only unfiled captures, so a
/// capture told filed leaves the list. Records every request.
private actor CaptureInboxFixture: CaptureInboxTransport {
    struct Filed: Equatable, Sendable { let id: String; let path: String }
    var items: [CaptureInboxItem]
    var listFailure: Error?
    var filedFailure: Error?
    private(set) var listCalls = 0
    private(set) var filed: [Filed] = []

    init(items: [CaptureInboxItem]) {
        self.items = items
    }

    func captures(token: String) async throws -> [CaptureInboxItem] {
        if let listFailure { throw listFailure }
        listCalls += 1
        return items
    }

    func markFiled(id: String, path: String, token: String) async throws {
        if let filedFailure { throw filedFailure }
        filed.append(Filed(id: id, path: path))
        items.removeAll { $0.id == id }
    }

    func failList(_ error: Error?) { listFailure = error }
    func failFiled(_ error: Error?) { filedFailure = error }
}

/// What a controller's `didWrite` heard (a reference, so the closure never mutates a captured var).
private final class HeardWrites {
    var lines: [String] = []
}

@MainActor
final class CaptureInboxTests: XCTestCase {
    private var root: URL!
    private var store: LibraryStore!
    private let now = Date(timeIntervalSince1970: 1_794_000_000)   // 2026-11-07

    private static let created = Date(timeIntervalSince1970: 1_793_714_700)   // 2026-11-03 14:05 UTC
    private static let id1 = "6f1c2d3e-0000-4000-8000-000000000001"
    private static let id2 = "6f1c2d3e-0000-4000-8000-000000000002"
    private static let id3 = "6f1c2d3e-0000-4000-8000-000000000003"

    private static func item(_ id: String, _ text: String, url: String? = nil) -> CaptureInboxItem {
        CaptureInboxItem(id: id, text: text, url: url, source: "shortcut", createdAt: created)
    }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-capture-inbox-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = LibraryStore(root: root)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Helpers

    private func run(_ fixture: CaptureInboxFixture, store: LibraryStore? = nil) async throws -> CaptureInboxSync.Report {
        let sync = CaptureInboxSync(transport: fixture, token: "test-token", files: store ?? self.store)
        let report = try await sync.run()
        return try XCTUnwrap(report)
    }

    private func text(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    private func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
    }

    private func ledger() throws -> CaptureInboxLedger { try XCTUnwrap(CaptureInboxLedger.load(for: root)) }

    // MARK: Client

    private func client(origin: String) throws -> PersonalOSCaptureClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGranolaProtocol.self]
        return try PersonalOSCaptureClient(origin: origin, configuration: config)
    }

    func testClientListsWithTheAppKeyAndMarksFiledUnderTheBackendsPath() async throws {
        MockGranolaProtocol.reset { request in
            if request.httpMethod == "POST" { return .init(json: #"{"ok":true}"#) }
            return .init(json: #"{"items":[{"id":"6f1c2d3e-0000-4000-8000-000000000001","text":"Buy milk","url":null,"source":"shortcut","createdAt":"2026-11-03T14:05:00.123Z"},{"id":"6f1c2d3e-0000-4000-8000-000000000002","text":"Read this","url":"https://news.example/a","source":"chrome","createdAt":"2026-11-03T15:00:00.000Z"}]}"#)
        }
        let client = try client(origin: "https://abcdefgh.supabase.co/functions/v1/pos/")
        let items = try await client.captures(token: "secret-token")
        XCTAssertEqual(items.map(\.id), [Self.id1, Self.id2])
        XCTAssertEqual(items[0].text, "Buy milk")
        XCTAssertNil(items[0].url)
        XCTAssertEqual(items[1].url, "https://news.example/a")
        XCTAssertEqual(items[0].createdAt.timeIntervalSince1970, 1_793_714_700.123, accuracy: 0.001)
        try await client.markFiled(id: Self.id1, path: "Captures/Buy milk.md", token: "secret-token")
        XCTAssertEqual(MockGranolaProtocol.paths, ["/functions/v1/pos/api/captures?limit=100",
                                                   "/functions/v1/pos/api/captures/\(Self.id1)/filed"])
        let list = try XCTUnwrap(MockGranolaProtocol.requests.first)
        XCTAssertEqual(list.httpMethod, "GET")
        XCTAssertEqual(list.value(forHTTPHeaderField: "Authorization"), "Bearer secret-token")
        let post = try XCTUnwrap(MockGranolaProtocol.requests.last)
        XCTAssertEqual(post.httpMethod, "POST")
        XCTAssertEqual(post.value(forHTTPHeaderField: "Authorization"), "Bearer secret-token")
        XCTAssertEqual(post.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(MockGranolaProtocol.body(post)["path"] as? String, "Captures/Buy milk.md")

        let before = MockGranolaProtocol.requests.count
        do { try await client.markFiled(id: "../reader", path: "x.md", token: "t"); XCTFail() }
        catch { XCTAssertEqual(error as? PersonalOSCaptureError, .response) }
        XCTAssertEqual(MockGranolaProtocol.requests.count, before, "a malformed id is never put in a request")

        MockGranolaProtocol.reset { _ in .init(json: "<html>not json</html>") }
        do { _ = try await client.captures(token: "t"); XCTFail() }
        catch { XCTAssertEqual(error as? PersonalOSCaptureError, .response) }
        MockGranolaProtocol.reset { _ in .init(status: 401, json: #"{"error":"unauthorized"}"#) }
        do { _ = try await client.captures(token: "bad"); XCTFail() }
        catch { XCTAssertEqual(error as? PersonalOSCaptureError, .token) }
    }

    // MARK: Note

    func testACaptureReadsAsItsTextThenItsLink() {
        XCTAssertEqual(CaptureNote.markdown(Self.item(Self.id1, "Buy milk\nand eggs")), "Buy milk\nand eggs\n")
        XCTAssertEqual(CaptureNote.markdown(Self.item(Self.id1, "  Worth a read  \n", url: " https://news.example/a ")),
                       "Worth a read\n\nhttps://news.example/a\n")
        XCTAssertEqual(CaptureNote.markdown(Self.item(Self.id1, "   ", url: "https://site.example/x")), "https://site.example/x\n")
        XCTAssertFalse(CaptureNote.markdown(Self.item(Self.id1, "Text", url: "https://a.example")).contains(Self.id1),
                       "the capture id never enters the note")
    }

    func testFileNamesComeFromTheFirstLine() {
        XCTAssertEqual(CaptureNote.fileName(Self.item(Self.id1, "\n\n# Plan / next steps\nmore")), "Plan - next steps")
        XCTAssertEqual(CaptureNote.fileName(Self.item(Self.id1, "Idea: a quieter inbox")), "Idea- a quieter inbox")
        XCTAssertEqual(CaptureNote.fileName(Self.item(Self.id1, "...", url: "https://site.example/x")), "site.example",
                       "no words: the link's host")
        XCTAssertEqual(CaptureNote.fileName(Self.item(Self.id1, "...")), CaptureNote.fallbackName)
        XCTAssertEqual(CaptureNote.fileName(Self.item(Self.id1, String(repeating: "word ", count: 30))),
                       Array(repeating: "word", count: 12).joined(separator: " "), "at most 60 characters")
        XCTAssertEqual(CaptureNote.path("Buy milk", 1), "Captures/Buy milk.md")
        XCTAssertEqual(CaptureNote.path("Buy milk", 2), "Captures/Buy milk 2.md")
        XCTAssertTrue(CaptureNote.isInFolder("Captures/Buy milk.md"))
        XCTAssertFalse(CaptureNote.isInFolder("Read Later/Buy milk.md"))
    }

    // MARK: Sync

    func testFirstRunWritesEachCaptureAsANoteThenTellsTheBackend() async throws {
        let fixture = CaptureInboxFixture(items: [Self.item(Self.id1, "Buy milk\nand eggs"),
                                                  Self.item(Self.id2, "## Read this later", url: "https://news.example/a"),
                                                  Self.item(Self.id3, "   ", url: "https://site.example/x")])
        let report = try await run(fixture)
        XCTAssertEqual(report.listed, 3)
        XCTAssertEqual(report.written, ["Captures/Buy milk.md", "Captures/Read this later.md", "Captures/site.example.md"])
        XCTAssertEqual(report.filed, 3)
        XCTAssertEqual(report.adopted, 0)
        XCTAssertEqual(try text("Captures/Buy milk.md"), "Buy milk\nand eggs\n")
        XCTAssertEqual(try text("Captures/Read this later.md"), "## Read this later\n\nhttps://news.example/a\n")
        XCTAssertEqual(try text("Captures/site.example.md"), "https://site.example/x\n")
        let filed = await fixture.filed
        XCTAssertEqual(filed, [.init(id: Self.id1, path: "Captures/Buy milk.md"),
                               .init(id: Self.id2, path: "Captures/Read this later.md"),
                               .init(id: Self.id3, path: "Captures/site.example.md")])
        let entries = try ledger().items
        XCTAssertEqual(Set(entries.keys), [Self.id1, Self.id2, Self.id3])
        XCTAssertEqual(entries[Self.id1]?.path, "Captures/Buy milk.md")
        XCTAssertEqual(entries[Self.id1]?.createdAt, Self.created)
        XCTAssertTrue(exists(".ecpad/captures.json"))

        // The backend lists nothing now: nothing more is written.
        let again = try await run(fixture)
        XCTAssertEqual(again.listed, 0)
        XCTAssertEqual(again.written, [])
    }

    func testALostReplyIsToldAgainButTheCaptureIsNeverWrittenTwice() async throws {
        let fixture = CaptureInboxFixture(items: [Self.item(Self.id1, "Call the bank")])
        await fixture.failFiled(PersonalOSCaptureError.transport)
        do { _ = try await run(fixture); XCTFail("the lost reply fails the run") }
        catch { XCTAssertEqual(error as? PersonalOSCaptureError, .transport) }
        XCTAssertTrue(exists("Captures/Call the bank.md"))
        XCTAssertEqual(try ledger().items[Self.id1]?.path, "Captures/Call the bank.md", "recorded before the backend was told")

        await fixture.failFiled(nil)
        let report = try await run(fixture)
        XCTAssertEqual(report.listed, 1)
        XCTAssertEqual(report.written, [])
        XCTAssertEqual(report.filed, 1)
        let filed = await fixture.filed
        XCTAssertEqual(filed, [.init(id: Self.id1, path: "Captures/Call the bank.md")])
        XCTAssertFalse(exists("Captures/Call the bank 2.md"))
        XCTAssertEqual(try text("Captures/Call the bank.md"), "Call the bank\n")
    }

    func testANoteWhoseLedgerEntryWasLostIsAdoptedNotWrittenAgain() async throws {
        let fixture = CaptureInboxFixture(items: [Self.item(Self.id1, "Idea: a quieter inbox")])
        await fixture.failFiled(PersonalOSCaptureError.transport)
        _ = try? await run(fixture)
        XCTAssertTrue(exists("Captures/Idea- a quieter inbox.md"))
        try FileManager.default.removeItem(at: CaptureInboxLedger.url(for: root))
        await fixture.failFiled(nil)

        // Another Mac on the same library, before the ledger reached it.
        let report = try await run(fixture, store: LibraryStore(root: root))
        XCTAssertEqual(report.written, [])
        XCTAssertEqual(report.adopted, 1)
        XCTAssertEqual(report.filed, 1)
        XCTAssertEqual(try ledger().items[Self.id1]?.path, "Captures/Idea- a quieter inbox.md")
        XCTAssertFalse(exists("Captures/Idea- a quieter inbox 2.md"))
    }

    func testANoteOfTheSameNameGetsANumberedNameAndIsLeftAlone() async throws {
        _ = try store.writeFile("Captures/Buy milk.md", content: "My own list.\n")
        let fixture = CaptureInboxFixture(items: [Self.item(Self.id1, "Buy milk"), Self.item(Self.id2, "Buy milk")])
        let report = try await run(fixture)
        XCTAssertEqual(report.written, ["Captures/Buy milk 2.md", "Captures/Buy milk 3.md"])
        XCTAssertEqual(try text("Captures/Buy milk.md"), "My own list.\n")
        XCTAssertEqual(try text("Captures/Buy milk 2.md"), "Buy milk\n")
        XCTAssertEqual(try text("Captures/Buy milk 3.md"), "Buy milk\n")
    }

    func testAMalformedIDIsSkippedWithoutARequest() async throws {
        let fixture = CaptureInboxFixture(items: [Self.item("../api/reader", "Odd"), Self.item(Self.id1, "Fine")])
        let report = try await run(fixture)
        XCTAssertEqual(report.listed, 2)
        XCTAssertEqual(report.written, ["Captures/Fine.md"])
        let filed = await fixture.filed
        XCTAssertEqual(filed, [.init(id: Self.id1, path: "Captures/Fine.md")])
        XCTAssertFalse(exists("Captures/Odd.md"))
    }

    // MARK: Controller

    func testTheTestHostNeverReadsTheRealKeyAndAsksNothing() async throws {
        XCTAssertTrue(KeychainItem.isTestHost)
        var transports = 0
        let fixture = CaptureInboxFixture(items: [Self.item(Self.id1, "Synthetic")])
        // The default key reader: the real Keychain item, unreadable in tests.
        let controller = CaptureInboxController(transport: { _ in transports += 1; return fixture })
        await controller.sync(files: store, explicit: true)
        XCTAssertEqual(transports, 0)
        let listed = await fixture.listCalls
        XCTAssertEqual(listed, 0)
        XCTAssertNil(controller.lastError)
        XCTAssertFalse(exists("Captures/Synthetic.md"))
    }

    func testFailingRunsBackOffAndANewKeyOrAFinishedRunResetsThem() async throws {
        XCTAssertEqual(CaptureInboxController.backoff(failures: 1), 30 * 60)
        XCTAssertEqual(CaptureInboxController.backoff(failures: 2), 60 * 60)
        XCTAssertEqual(CaptureInboxController.backoff(failures: 3), 120 * 60)
        XCTAssertEqual(CaptureInboxController.backoff(failures: 9), 120 * 60)

        let fixture = CaptureInboxFixture(items: [Self.item(Self.id1, "Synthetic")])
        // As the real client: an origin that fails validation makes no transport.
        let controller = CaptureInboxController(transport: { origin in _ = try PersonalOSOrigin.validated(origin); return fixture },
                                                readToken: { "test-token" })
        controller.origin = { "https://abcdefgh.supabase.co/functions/v1/pos" }
        await fixture.failList(PersonalOSCaptureError.transport)
        var clock = now
        await controller.sync(files: store, now: { clock })
        XCTAssertEqual(controller.failures, 1)
        XCTAssertEqual(controller.retryAfter, now.addingTimeInterval(30 * 60))
        XCTAssertEqual(controller.lastError, PersonalOSCaptureError.transport.localizedDescription)
        XCTAssertNil(controller.lastFinishedSync)

        // Still waiting: an automatic run asks nothing.
        await fixture.failList(nil)
        clock = now.addingTimeInterval(10 * 60)
        await controller.sync(files: store, now: { clock })
        var listed = await fixture.listCalls
        XCTAssertEqual(listed, 0)

        // New settings: the next automatic run goes ahead and finishes.
        controller.settingsChanged()
        XCTAssertTrue(controller.isDue(now: clock))
        let heard = HeardWrites()
        await controller.sync(files: store, now: { clock }, didWrite: { path, content in heard.lines.append(path + "|" + content) })
        listed = await fixture.listCalls
        XCTAssertEqual(listed, 1)
        XCTAssertEqual(controller.failures, 0)
        XCTAssertNil(controller.retryAfter)
        XCTAssertNil(controller.lastError)
        XCTAssertEqual(controller.lastFinishedSync, clock)
        XCTAssertEqual(heard.lines, ["Captures/Synthetic.md|Synthetic\n"])
        XCTAssertFalse(controller.isSyncing)

        // A bad origin is a failure too, and asks nothing.
        controller.origin = { "http://insecure.example" }
        await controller.sync(files: store, explicit: true, now: { clock })
        XCTAssertEqual(controller.failures, 1)
        XCTAssertEqual(controller.lastError, PersonalOSCaptureError.origin.localizedDescription)
    }

    // MARK: App

    /// The Mac's launch run, through the app's own hookup: the capture becomes a note in
    /// `Captures/`, the backend hears its path, and Claude's filing never offers `Captures/` as a
    /// folder to move notes into. Temp library; no network, no real key.
    func testTheMacsLaunchRunBringsCapturesIntoTheLibrary() async throws {
        let library = root.appendingPathComponent("library")
        let support = root.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try Data("# Note\n\nSynthetic fixture.\n".utf8).write(to: library.appendingPathComponent("note.md"))
        let fixture = CaptureInboxFixture(items: [Self.item(Self.id1, "Buy synthetic milk")])
        let model = AppModel(lock: AppLock(enabled: false),
                             granola: GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("granola.json")),
                             connectionURL: { _ in support.appendingPathComponent("connections.json") },
                             captureInbox: CaptureInboxController(transport: { _ in fixture }, readToken: { "test-token" }),
                             pinsURL: { _ in support.appendingPathComponent("pins.json") },
                             journalURL: { _ in support.appendingPathComponent("journal.json") })
        defer { model.captureInbox.stopTimer(); model.libraryAI.cancel(); model.projectSuggestions.cancel() }
        await model.openLibrary(library, persist: false)
        let path = "Captures/Buy synthetic milk.md"
        for _ in 0..<400 where !model.snapshot.sheets.contains(where: { $0.path == path }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(model.snapshot.sheets.contains { $0.path == path }, "the new note shows in the library")
        XCTAssertEqual(try text("library/" + path), "Buy synthetic milk\n")
        let filed = await fixture.filed
        XCTAssertEqual(filed, [.init(id: Self.id1, path: path)])
        XCTAssertFalse(model.filingFolderChoices.contains { $0.path == CaptureNote.folder }, "Claude never moves notes into Captures")
    }
}
