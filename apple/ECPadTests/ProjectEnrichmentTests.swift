import XCTest

/// What the synthesis reads of links and files: a link's 2–3 sentence summary written into
/// `project.md` when it is added (fake page, fake reading model), a PDF's text through PDFKit
/// cached in Application Support, a table's first 50 rows.
@MainActor
final class ProjectEnrichmentTests: XCTestCase {
    private final class FetchCount: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0

        func increment() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    private struct CountingFetcher: WebFetching {
        let count: FetchCount

        func page(_ url: URL) async throws -> WebPage {
            count.increment()
            return WebPage(title: "Useless client-rendered page", text: "This must never be summarized as a web page.")
        }
    }

    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-project-enrich-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    func testATableKeepsItsFirstFiftyRows() throws {
        let csv = (["quarter,revenue"] + (1...79).map { "Q\($0),\($0 * 10)" }).joined(separator: "\n")
        let rows = ProjectFileText.rows(csv)
        XCTAssertTrue(rows.hasPrefix("quarter,revenue\nQ1,10\n"))
        XCTAssertTrue(rows.hasSuffix("Q49,490\n(30 more rows)"), rows)
        XCTAssertEqual(ProjectFileText.rows("a\tb\n1\t2\n"), "a\tb\n1\t2")
        XCTAssertEqual(LinkSummaryEngine.parse(#"{"summary":"  A report on Q3.\nRevenue grew 12%. "}"#), "A report on Q3. Revenue grew 12%.")
        XCTAssertNil(LinkSummaryEngine.parse(#"{"summary":" "}"#))
        let long = String(repeating: "The market grew again this year. ", count: 20)
        XCTAssertLessThanOrEqual(LinkSummaryEngine.parse(#"{"summary":"\#(long)"}"#)?.count ?? 999, LinkSummaryEngine.maxSummary)
    }

    func testLinksAreSummarizedAndFilesRead() async throws {
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        let note = library.appendingPathComponent("Work/kickoff.md")
        try FileManager.default.createDirectory(at: note.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("# Kickoff\n\nFirst call.".utf8).write(to: note)
        try ProjectPageTests.writeProject(library, name: "Deal", entries: [("Work/kickoff.md", .notes)])
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        final class Sent { var inputs: [String] = [] }
        let sent = Sent()
        let request: AIRequest = { _, input in
            sent.inputs.append(input)
            return #"{"summary":"Acme's Q3 report. Revenue grew 12% and margins held."}"#
        }
        let ai = LibraryAIController(requestProvider: { role in role == .reading ? request : nil },
                                     location: { _ in support.appendingPathComponent("ai/index.json") },
                                     projectSynthesis: ProjectSynthesisController(automatic: false), projectKinds: ProjectKindController(delay: .seconds(60)))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") }, libraryAI: ai,
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in ai.cancel(); ai.projectKinds.cancel() }
        model.webFetcher = ProjectPageTests.FakeFetcher(pages: ["https://example.com/q3": WebPage(title: "Q3 Report",
                                                                                                    text: "Acme Q3. " + String(repeating: "Revenue grew 12%. ", count: 400))])
        await model.openLibrary(library, persist: false)
        for _ in 0..<300 where model.project(ProjectPageTests.deal) == nil { try await Task.sleep(for: .milliseconds(10)) }
        let deal = ProjectPageTests.deal

        model.addWebLink(folder: deal, urlString: "https://example.com/q3")
        await model.webTitleTask?.value
        let file = try String(contentsOf: library.appendingPathComponent(ProjectFile.path(folder: deal)), encoding: .utf8)
        XCTAssertTrue(file.contains("## Links\n- [Q3 Report](https://example.com/q3)\n  Acme's Q3 report. Revenue grew 12% and margins held.\n"), file)
        let input = try XCTUnwrap(sent.inputs.first)
        XCTAssertTrue(input.contains(#"url="https://example.com/q3""#))
        XCTAssertLessThan(input.count, LinkSummaryEngine.maxText + 400, "the page's first 4k characters only")
        let link = try XCTUnwrap(model.projectItems(deal).first { $0.type == .link })
        XCTAssertEqual(link.detail, "Acme's Q3 report. Revenue grew 12% and margins held.")
        XCTAssertTrue(model.projectSynthesisItems(deal).first { $0.url != nil }?.text?.contains("Summary: Acme's Q3 report.") == true)

        // A PDF's text through PDFKit, cached in Application Support; a CSV's first rows, as data.
        let outside = root.appendingPathComponent("drop")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let pdf = outside.appendingPathComponent("term sheet.pdf")
        try ProjectPageTests.writePDF("The valuation is twelve million dollars.", to: pdf)
        let csv = outside.appendingPathComponent("market.csv")
        try Data((["segment,size"] + (1...60).map { "s\($0),\($0)" }).joined(separator: "\n").utf8).write(to: csv)
        let added = await model.addFilesToProject(folder: deal, urls: [pdf, csv])
        XCTAssertEqual(added, 2)
        await model.refresh()
        let items = model.projectSynthesisItems(deal)
        XCTAssertTrue(items.first { $0.type == "PDF" }?.text?.contains("twelve million") == true)
        let table = try XCTUnwrap(items.first { $0.title == "market.csv" })
        XCTAssertTrue(table.text?.hasSuffix("(11 more rows)") == true, table.text ?? "")
        XCTAssertEqual(table.kind, "Data")
        let cache = try XCTUnwrap(ai.projectsDirectory?.appendingPathComponent("text"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: cache.path).filter { $0.hasSuffix(".txt") }.count, 2,
                       "extracted text kept per file fingerprint")
    }

    func testGranolaLinksAreMeetingsAndNeverFetchedOrSummarizedAsWebPages() async throws {
        let support = root.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let fetches = FetchCount()
        let ai = LibraryAIController(requestProvider: { role in
            guard role == .reading else { return nil }
            return { _, _ in
                XCTFail("a Granola share page must never reach the web-summary model")
                return #"{"summary":"junk"}"#
            }
        }, location: { _ in support.appendingPathComponent("ai/index.json") },
        projectSynthesis: ProjectSynthesisController(automatic: false), projectKinds: ProjectKindController(delay: .seconds(60)))
        let granola = GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("granola.json"))
        let model = AppModel(lock: AppLock(enabled: false), granola: granola,
                             connectionURL: { _ in support.appendingPathComponent("c.json") }, libraryAI: ai,
                             pinsURL: { _ in support.appendingPathComponent("p.json") },
                             journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in ai.cancel(); ai.projectKinds.cancel() }
        model.webFetcher = CountingFetcher(count: fetches)
        let address = "https://notes.granola.ai/d/public-document-id"
        let pages = await model.projectPages([ProjectWebLink(url: address, title: "Partnership concerns and funding")], cached: false)

        XCTAssertEqual(fetches.count, 0)
        XCTAssertTrue(pages.isEmpty)
        let projectPath = "Projects/Deal/project.md"
        let text = ProjectFile.adding(title: "Partnership concerns and funding", target: address,
                                      section: .conversations, to: ProjectFile.initial(name: "Deal"), path: projectPath)
        let item = try XCTUnwrap(ProjectItems.items(Project(folder: "Projects/Deal", text: text),
                                                    library: .init(sheets: [:])).first)
        XCTAssertEqual(item.type, .meeting)
        XCTAssertEqual(item.title, "Partnership concerns and funding", "a real title stays")
        XCTAssertEqual(item.subtitle, "Add your Granola key in Settings to bring this meeting in")
        XCTAssertEqual(item.state, .missing)

        XCTAssertNotNil(GranolaMeetingLink.documentID(in: "https://app.granola.ai/notes/another-document-id"))
    }
}
