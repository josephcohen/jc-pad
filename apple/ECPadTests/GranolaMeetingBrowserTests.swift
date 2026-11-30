import AppKit
import SwiftUI
import XCTest

/// "i am only able to add two granola meetings": the picker listed only the ledger (meetings a
/// folder sync had brought in). It now lists the account's meetings from the API. Synthetic
/// meetings only; the client is the mock protocol, never the network.
@MainActor
final class GranolaMeetingBrowserTests: XCTestCase {
    private func client() -> GranolaClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGranolaProtocol.self]
        return GranolaClient(apiKey: "test-key", session: URLSession(configuration: config))
    }

    private static let page1 = #"{"notes":[{"id":"m1","title":"Partnership sync","created_at":"2026-10-14T10:00:00Z","folder_membership":[{"id":"w","name":"Work"}]},{"id":"m2","title":"Weekly review","created_at":"2026-10-13T10:00:00Z"},{"id":"m3","title":"Hiring loop","created_at":"2026-10-12T10:00:00Z"}],"hasMore":true,"cursor":"c2"}"#
    private static let page2 = #"{"notes":[{"id":"m4","title":"Partnership kickoff","created_at":"2026-09-01T10:00:00Z"}],"hasMore":false}"#

    private func servePages() {
        MockGranolaProtocol.reset { request in
            guard request.url?.path == "/v1/notes" else { return .init(status: 404, json: "{}") }
            return .init(json: request.url?.query?.contains("cursor=c2") == true ? Self.page2 : Self.page1)
        }
    }

    func testListsTheAccountsMeetingsBeyondTheLedgerAndMarksImportedOnes() async throws {
        servePages()
        var ledger = GranolaLedger()
        ledger.entries["m2"] = .init(path: "Granola/Work/2026-10-13 Weekly review.md", hash: "h", title: "Weekly review",
                                     date: Date(timeIntervalSince1970: 1_000))
        // A link resolved but not yet written is not in the library.
        ledger.entries["m3"] = .init(path: "Meetings/2026-10-12 Hiring loop.md", hash: "", title: "Hiring loop",
                                     date: Date(timeIntervalSince1970: 1_000))
        let browser = GranolaMeetingBrowser()

        await browser.open(client: client())

        XCTAssertEqual(browser.state, .ready)
        let rows = browser.rows(query: "", ledger: ledger)
        XCTAssertEqual(rows.map(\.id), ["m1", "m2", "m3"], "every listed meeting, newest first, not only the ledger's")
        XCTAssertEqual(rows.map(\.isImported), [false, true, false])
        XCTAssertEqual(rows[0].folder, "Work", "the Granola folder when the API names it")
        XCTAssertEqual(rows[1].folder, "Granola › Work", "else the imported note's folder")
        XCTAssertNotNil(rows[0].date)
        XCTAssertTrue(browser.hasMore)
    }

    func testSearchFiltersAndLoadMoreAppendsTheNextPage() async throws {
        servePages()
        let browser = GranolaMeetingBrowser()
        await browser.open(client: client())
        XCTAssertEqual(browser.rows(query: "partner", ledger: GranolaLedger()).map(\.id), ["m1"])
        XCTAssertEqual(browser.rows(query: "weekly REVIEW", ledger: GranolaLedger()).map(\.id), ["m2"])

        await browser.loadMore(client: client())

        XCTAssertEqual(browser.rows(query: "partner", ledger: GranolaLedger()).map(\.id), ["m1", "m4"])
        XCTAssertEqual(browser.rows(query: "", ledger: GranolaLedger()).count, 4)
        XCTAssertFalse(browser.hasMore)
        XCTAssertTrue(MockGranolaProtocol.paths.contains { $0.contains("cursor=c2") })
    }

    func testNoKeyFailureAndRetry() async throws {
        let browser = GranolaMeetingBrowser()
        await browser.open(client: nil)
        XCTAssertEqual(browser.state, .noKey)

        MockGranolaProtocol.reset { _ in .init(status: 500, json: "{}") }
        await browser.open(client: client())
        XCTAssertEqual(browser.state, .failed(GranolaError.http(500).localizedDescription))

        servePages()   // Retry
        await browser.open(client: client())
        XCTAssertEqual(browser.state, .ready)
        XCTAssertEqual(browser.rows(query: "", ledger: GranolaLedger()).count, 3)
    }

    func testReopeningShowsTheCachedPagesAtOnce() async throws {
        servePages()
        let browser = GranolaMeetingBrowser()
        await browser.open(client: client())
        await browser.loadMore(client: client())
        MockGranolaProtocol.reset { _ in .init(json: #"{"notes":[{"id":"m0","title":"Just now","created_at":"2026-10-19T08:00:00Z"}],"hasMore":true,"cursor":"c2"}"#) }

        let reopened = Task { await browser.open(client: self.client()) }
        XCTAssertEqual(browser.rows(query: "", ledger: GranolaLedger()).count, 4, "no loading state: the session's pages")
        await reopened.value

        XCTAssertEqual(browser.state, .ready)
        XCTAssertEqual(browser.rows(query: "", ledger: GranolaLedger()).first?.id, "m0", "the first page is refreshed quietly")
        XCTAssertEqual(browser.rows(query: "", ledger: GranolaLedger()).count, 5)
    }

    func testPickerSnapshots() async throws {
        servePages()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-granola-picker-snap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let api = client()
        let granola = GranolaController(clientProvider: { api }, ledgerURL: root.appendingPathComponent("granola.json"))
        await granola.openMeetingBrowser()
        let model = meetingAppModel(support: root.appendingPathComponent("support"), granola: granola)
        model.granolaPickerTarget = .project("Projects/Deal")
        for dark in [false, true] {
            let data = try XCTUnwrap(VoiceScreenTests.render(GranolaPicker().environment(model),
                size: NSSize(width: Theme.standard.searchWidth, height: Theme.standard.searchHeight), dark: dark))
            _ = try EditorSnapshotTests.write(data, name: "granola-picker-\(dark ? "dark" : "light")")
        }
    }

    func testPickingAMeetingNotYetImportedBringsItInByIDAndAddsItToTheProject() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-granola-picker-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Projects/Deal"), withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let support = root.appendingPathComponent("support")
        let projectPath = "Projects/Deal/project.md"
        try Data(ProjectFile.initial(name: "Deal").utf8).write(to: root.appendingPathComponent(projectPath))
        MockGranolaProtocol.reset { request in
            switch request.url!.path {
            case "/v1/notes/not_m1000000000000":
                return .init(json: #"{"id":"not_m1000000000000","title":"Partnership sync","created_at":"2026-10-14T10:00:00Z","folder_membership":[{"id":"w","name":"Work"}],"summary_markdown":"  "}"#)
            case "/v1/notes/not_m1000000000000/transcript":
                return .init(json: #"{"transcript":[{"text":"Raw synthetic words.","speaker":"Me"}]}"#)
            default: return .init(status: 404, json: "{}")
            }
        }
        let api = client()
        var summaries = 0
        let ai = LibraryAIController(requestProvider: { _ in { system, _ in
            if system.contains("Return JSON only") {
                summaries += 1
                return #"{"points":[{"category":"Key points","text":"A synthetic meeting summary.","evidence":[{"chunkID":"source-1","quote":"Raw synthetic words."}]}]}"#
            }
            return "### Topic\n\n**Me:** Clean synthetic words."
        } },
                                     location: { _ in support.appendingPathComponent("ai/index.json") },
                                     projectSynthesis: ProjectSynthesisController(automatic: false),
                                     projectKinds: ProjectKindController(delay: .seconds(60)))
        let granola = GranolaController(clientProvider: { api }, ledgerURL: support.appendingPathComponent("granola.json"))
        let model = meetingAppModel(support: support, granola: granola, libraryAI: ai)
        await model.openLibrary(root, persist: false)
        for _ in 0..<300 where model.project("Projects/Deal") == nil { try await Task.sleep(for: .milliseconds(10)) }

        model.granolaPickerTarget = .project("Projects/Deal")
        model.showGranolaPicker = true
        let picking = model.pickGranolaMeeting(id: "not_m1000000000000")
        XCTAssertFalse(model.showGranolaPicker)
        // The ledger publishes before the caller resumes to write the project link.
        await picking?.value

        let entry = try XCTUnwrap(granola.ledger.entries["not_m1000000000000"])
        XCTAssertTrue(entry.isMeetingNote)
        XCTAssertEqual(MockGranolaProtocol.paths.filter { $0 == "/v1/notes/not_m1000000000000" }.count, 1,
                       "picking and materializing share the fetched detail")
        XCTAssertEqual(entry.path, "Granola/Work/2026-10-14 Partnership sync.md")
        let note = try String(contentsOf: root.appendingPathComponent(entry.path), encoding: .utf8)
        XCTAssertTrue(note.contains("**Me:** Clean synthetic words."), note)
        XCTAssertTrue(note.contains("## Summary\n\n**Key points**"))
        XCTAssertEqual(summaries, 1, "the picker requests a summary as well as transcript cleanup")
        let project = try String(contentsOf: root.appendingPathComponent(projectPath), encoding: .utf8)
        XCTAssertTrue(project.contains(entry.path.replacingOccurrences(of: " ", with: "%20"))
                      || project.contains(entry.path), project)
        XCTAssertFalse(MockGranolaProtocol.paths.contains("/v1/notes"), "picked by id: no listing or link lookup")

        // The existing-import shortcut in Insert Granola Meeting must also allow a repair.
        let incomplete = "# Partnership sync\n\n## Summary\n\n## Transcript\n\n**Me:** Keep this saved transcript.\n"
        try Data(incomplete.utf8).write(to: root.appendingPathComponent(entry.path))
        model.granolaPickerTarget = .caret
        await model.pickGranolaMeeting(id: "not_m1000000000000")?.value
        let repaired = try String(contentsOf: root.appendingPathComponent(entry.path), encoding: .utf8)
        XCTAssertEqual(summaries, 2)
        XCTAssertTrue(repaired.contains("A synthetic meeting summary."))
        XCTAssertTrue(repaired.contains("**Me:** Keep this saved transcript."))
        XCTAssertEqual(granola.ledger.entries["not_m1000000000000"]?.path, entry.path)
    }
}
