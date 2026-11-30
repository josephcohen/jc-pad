import XCTest

final class NotionTests: XCTestCase {
    func testMarkdownConversionCoversBlocksRichTextNestingTablesImagesAndTranscript() throws {
        let markdown = """
        # Title
        ## Two
        #### Deep

        A **bold** *italic* ~~strike~~ `code` [link](https://example.com).

        - parent
          - child
            - grandchild
        1. first
        - [x] done
        > quoted

        ```swift
        let x = 1
        ```

        ---

        | A | B |
        | --- | --- |
        | 1 | 2 |

        ![remote](https://example.com/a.png)

        **Supporting excerpts**
        > **Full transcript**
        > **Me:** Hello
        > **Them:** Hi
        """
        let blocks = NotionBlocks.convert(markdown)
        XCTAssertEqual(blocks.map(\.type), ["heading_1", "heading_2", "heading_3", "paragraph", "bulleted_list_item", "numbered_list_item", "to_do", "quote", "code", "divider", "table", "image", "toggle"])
        XCTAssertEqual(blocks[4].children?.first?.children?.first?.type, "bulleted_list_item")
        XCTAssertEqual(blocks[6].checked, true)
        XCTAssertEqual(blocks[8].language, "swift")
        XCTAssertEqual(blocks[10].tableWidth, 2)
        XCTAssertEqual(blocks[10].hasColumnHeader, true)
        XCTAssertEqual(blocks[11].externalURL, "https://example.com/a.png")
        XCTAssertEqual(blocks[12].plainText, "Transcript")
        XCTAssertEqual(blocks[12].children?.count, 2)
        let paragraph = try XCTUnwrap(blocks[3].richText)
        XCTAssertTrue(paragraph.contains { $0.annotations.bold })
        XCTAssertTrue(paragraph.contains { $0.annotations.italic })
        XCTAssertTrue(paragraph.contains { $0.annotations.strikethrough })
        XCTAssertTrue(paragraph.contains { $0.annotations.code })
        XCTAssertTrue(paragraph.contains { $0.link == "https://example.com" })
    }

    func testRichTextSplitsAtTwoThousandCharacters() {
        XCTAssertEqual(NotionBlocks.convert(String(repeating: "x", count: 4_501))[0].richText?.map { $0.text.count }, [2_000, 2_000, 501])
    }

    func testAppendPlanChunksOneHundredAndDefersDepthBeyondTwo() {
        var blocks = (0..<205).map { NotionBlock.paragraph("\($0)") }
        blocks[0].children = [.init(type: "bulleted_list_item", richText: [.plain("child")], children: [.paragraph("deep")])]
        let plan = NotionAppendPlan.make(parentID: "page", blocks: blocks)
        XCTAssertEqual(plan.filter { $0.parentID == "page" }.map { $0.blocks.count }, [100, 100, 5])
        XCTAssertEqual(plan.last?.blocks.first?.plainText, "deep")
        XCTAssertNotEqual(plan.last?.parentID, "page")
    }

    func testCreateAndUpdateUseOnlyExpectedPages() async throws {
        let fake = NotionFakeTransport(responses: [
            .json(200, ["id": "created", "url": "https://notion.so/created"]),
            .json(200, ["results": [["id": "old-1"], ["id": "old-2"]], "has_more": false]),
            .json(200, [:]), .json(200, [:]), .json(200, [:]), .json(200, [:])
        ])
        let client = NotionClient(token: "secret", transport: { try await fake.call($0) })
        _ = try await client.create(parentID: "parent", title: "Note", blocks: [.paragraph("Body")])
        _ = try await client.update(pageID: "existing", title: "Changed", blocks: [.paragraph("New")])
        let requests = await fake.requests
        XCTAssertEqual(requests.map { "\($0.method) \($0.path)" }, ["POST /v1/pages", "GET /v1/blocks/existing/children?page_size=100", "PATCH /v1/blocks/old-1", "PATCH /v1/blocks/old-2", "PATCH /v1/pages/existing", "PATCH /v1/blocks/existing/children"])
        XCTAssertTrue(requests.allSatisfy { $0.headers["Authorization"] == "Bearer secret" && $0.headers["Notion-Version"] == "2026-03-11" })
    }

    func testErrorsAndRetryAfter() async throws {
        for (status, message) in [(401, "Notion didn't accept the token"), (403, "Share that page with your integration first"), (404, "Share that page with your integration first")] {
            let fake = NotionFakeTransport(responses: [.json(status, [:])])
            do { _ = try await NotionClient(token: "x", transport: { try await fake.call($0) }).search(); XCTFail() }
            catch { XCTAssertEqual(error.localizedDescription, message) }
        }
        let fake = NotionFakeTransport(responses: [.json(429, [:], ["Retry-After": "2"]), .json(200, ["results": [], "has_more": false])])
        actor Waits { var values: [TimeInterval] = []; func add(_ x: TimeInterval) { values.append(x) }; func all() -> [TimeInterval] { values } }
        let waits = Waits()
        var client = NotionClient(token: "x", transport: { try await fake.call($0) })
        client.sleep = { await waits.add($0) }
        _ = try await client.search()
        let waited = await waits.all()
        XCTAssertEqual(waited, [2])
    }

    func testSentLedgerPersistsAndRemaps() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = NotionSentLedger(url: root.appendingPathComponent("Notion/sent.json"))
        try ledger.set(.init(pageID: "p", url: "https://notion.so/p"), for: "Folder/a.md")
        XCTAssertEqual(NotionSentLedger(url: ledger.url).record(for: "Folder/a.md")?.pageID, "p")
        try ledger.remap(from: "Folder", to: "Moved", descendants: true)
        XCTAssertNil(ledger.record(for: "Folder/a.md"))
        XCTAssertEqual(ledger.record(for: "Moved/a.md")?.pageID, "p")
    }

    func testNotionKeyIsShieldedInTestsAndShortcutIsFree() {
        XCTAssertNil(KeychainItem.notionToken.read())
        XCTAssertFalse(KeychainItem.notionToken.save("must-not-write"))
        XCTAssertEqual(AppShortcut.sendToNotion.display, "⇧⌘N")
        XCTAssertEqual(AppShortcut.sendToNotion.menu, .file)
    }
}

extension NotionTests {
    // MARK: Reading a page (Import to Annotate)

    func testPageIDsComeFromNotionLinksOnly() {
        let id = "0123456789abcdef0123456789abcdef"
        let dashed = "01234567-89ab-cdef-0123-456789abcdef"
        let accepted = [
            "https://www.notion.so/Reading-List-\(id)",
            "https://notion.so/\(id)",
            "notion.so/workspace/Reading-List-\(id)?pvs=4#\(String(repeating: "f", count: 32))",
            "  https://acme.notion.site/Public-Page-\(id.uppercased())  ",
            "https://app.notion.com/p/Reading-\(id)",
            "https://www.notion.so/\(dashed)",
            "https://www.notion.so/Cafe-\(id)"
        ]
        for link in accepted { XCTAssertEqual(NotionClient.pageID(fromLink: link), dashed, link) }
        let refused = [
            "", "hello", "https://example.com/Page-\(id)", "https://notion.so.evil.com/\(id)",
            "https://notion.site/\(id)", "ftp://www.notion.so/\(id)", "https://www.notion.so/Page-0123",
            "https://www.notion.so/PageTitle\(id)", "https://www.notion.so/\(id)g", "https://www.notion.so/",
            "notion is great \(id)"
        ]
        for link in refused { XCTAssertNil(NotionClient.pageID(fromLink: link), link) }
    }

    private static func json(_ text: String) -> [[String: Any]] {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [[String: Any]] ?? []
    }

    private static func run(_ text: String, _ annotations: String = "", href: String? = nil) -> String {
        let link = href.map { #","href":"\#($0)""# } ?? ""
        return #"{"type":"text","plain_text":"\#(text)","annotations":{\#(annotations)}\#(link)}"#
    }

    func testMarkdownFromBlocksCoversTextListsTablesMediaAndSkipsUnknownTypes() {
        let blocks = Self.json("""
        [
         {"type":"heading_1","heading_1":{"rich_text":[\(Self.run("Reading List"))]}},
         {"type":"paragraph","paragraph":{"rich_text":[\(Self.run("A "))
            ,\(Self.run("bold ", #""bold":true"#)),\(Self.run("italic", #""italic":true"#)),\(Self.run(" and "))
            ,\(Self.run("code", #""code":true"#)),\(Self.run(" "))
            ,\(Self.run("gone", #""strikethrough":true"#)),\(Self.run(" "))
            ,\(Self.run("link", href: "https://example.com"))]}},
         {"type":"paragraph","paragraph":{"rich_text":[]}},
         {"type":"bulleted_list_item","bulleted_list_item":{"rich_text":[\(Self.run("parent"))]},"children":[
            {"type":"bulleted_list_item","bulleted_list_item":{"rich_text":[\(Self.run("child"))]},"children":[
                {"type":"to_do","to_do":{"rich_text":[\(Self.run("grandchild"))],"checked":true}}]}]},
         {"type":"bulleted_list_item","bulleted_list_item":{"rich_text":[\(Self.run("sibling"))]}},
         {"type":"numbered_list_item","numbered_list_item":{"rich_text":[\(Self.run("first"))]}},
         {"type":"numbered_list_item","numbered_list_item":{"rich_text":[\(Self.run("second"))]}},
         {"type":"to_do","to_do":{"rich_text":[\(Self.run("open"))],"checked":false}},
         {"type":"heading_2","heading_2":{"rich_text":[\(Self.run("Two"))]}},
         {"type":"quote","quote":{"rich_text":[\(Self.run("quoted"))]}},
         {"type":"callout","callout":{"rich_text":[\(Self.run("Note this"))],"icon":{"type":"emoji","emoji":"💡"}}},
         {"type":"code","code":{"rich_text":[\(Self.run("let x = 1"))],"language":"swift"}},
         {"type":"divider","divider":{}},
         {"type":"toggle","toggle":{"rich_text":[\(Self.run("More"))]},"children":[
            {"type":"paragraph","paragraph":{"rich_text":[\(Self.run("Hidden detail"))]}}]},
         {"type":"table","table":{"table_width":2,"has_column_header":true},"children":[
            {"type":"table_row","table_row":{"cells":[[\(Self.run("A"))],[\(Self.run("B|C"))]]}},
            {"type":"table_row","table_row":{"cells":[[\(Self.run("1"))],[]]}}]},
         {"type":"image","image":{"type":"external","external":{"url":"https://example.com/a.png"},"caption":[\(Self.run("Chart"))]}},
         {"type":"image","image":{"type":"file","file":{"url":"https://files.notion.so/signed?x=1"},"caption":[]}},
         {"type":"bookmark","bookmark":{"url":"https://example.com/post","caption":[]}},
         {"type":"child_page","id":"11111111-2222-3333-4444-555555555555","child_page":{"title":"Sub Page"}},
         {"type":"ai_block","ai_block":{"rich_text":[\(Self.run("never shown"))]}},
         {"type":"heading_3","heading_3":{"rich_text":[\(Self.run("End"))]}}
        ]
        """)
        XCTAssertEqual(blocks.count, 21)
        let expected = """
        # Reading List

        A **bold** *italic* and `code` ~~gone~~ [link](https://example.com)

        - parent
          - child
            - [x] grandchild
        - sibling
        1. first
        2. second
        - [ ] open

        ## Two

        > quoted

        > 💡 Note this

        ```swift
        let x = 1
        ```

        ---

        More

        Hidden detail

        | A | B\\|C |
        | --- | --- |
        | 1 |  |

        ![Chart](https://example.com/a.png)

        *Image*

        [https://example.com/post](https://example.com/post)

        [Sub Page](https://www.notion.so/11111111222233334444555555555555)

        ### End
        """
        XCTAssertEqual(NotionMarkdown.convert(blocks), expected)
        XCTAssertEqual(NotionMarkdown.convert([]), "")
        XCTAssertEqual(NotionMarkdown.convert(Self.json(#"[{"type":"unsupported"},{"nonsense":1}]"#)), "")
    }

    /// Markdown → blocks (Send to Notion) → Markdown (Import) keeps the common shapes.
    func testMarkdownSurvivesARoundTripThroughNotionBlocks() {
        let markdown = """
        # Title

        A **bold** *italic* ~~strike~~ `code` [link](https://example.com).

        - parent
          - child
        1. first
        2. second
        - [x] done

        > quoted

        ```swift
        let x = 1
        ```

        ---

        | A | B |
        | --- | --- |
        | 1 | 2 |

        ![](https://example.com/a.png)
        """
        let blocks = NotionBlocks.convert(markdown)
        let json = blocks.map { $0.json() }
        let back = NotionMarkdown.convert(json)
        XCTAssertEqual(back, markdown)
        XCTAssertEqual(NotionBlocks.convert(back).map(\.type), blocks.map(\.type))
    }

    func testReadingAPageFollowsPagesAndNestedChildrenWithinBounds() async throws {
        func block(_ id: String, _ type: String, _ text: String, children: Bool = false) -> [String: Any] {
            ["id": id, "type": type, "has_children": children,
             type: ["rich_text": [["type": "text", "plain_text": text, "annotations": [:]]]]]
        }
        let fake = NotionFakeTransport(responses: [
            .json(200, ["object": "page", "id": "page-1", "url": "https://www.notion.so/Reading-page1",
                        "properties": ["Name": ["type": "title", "title": [["plain_text": "Reading"]]]]]),
            .json(200, ["results": [block("p1", "paragraph", "Intro"), block("l1", "bulleted_list_item", "parent", children: true)],
                        "has_more": true, "next_cursor": "c2"]),
            .json(200, ["results": [["id": "cp", "type": "child_page", "has_children": true, "child_page": ["title": "Sub"]],
                                    block("l3", "bulleted_list_item", "last")],
                        "has_more": false]),
            .json(200, ["results": [block("l2", "bulleted_list_item", "child", children: true)], "has_more": false]),
            .json(200, ["results": [block("g", "bulleted_list_item", "grandchild")], "has_more": false])
        ])
        let client = NotionClient(token: "secret", transport: { try await fake.call($0) })
        let export = try await client.pageMarkdown(id: "page-1")
        let requests = await fake.requests
        XCTAssertEqual(requests.map { "\($0.method) \($0.path)" }, [
            "GET /v1/pages/page-1",
            "GET /v1/blocks/page-1/children?page_size=100",
            "GET /v1/blocks/page-1/children?start_cursor=c2&page_size=100",
            "GET /v1/blocks/l1/children?page_size=100",
            "GET /v1/blocks/l2/children?page_size=100"
        ], "the child page is linked, not read")
        XCTAssertEqual(export.title, "Reading")
        XCTAssertEqual(export.url, "https://www.notion.so/Reading-page1")
        XCTAssertEqual(export.markdown, """
        Intro

        - parent
          - child
            - grandchild

        [Sub](https://www.notion.so/cp)

        - last
        """)

        // Bounded: two levels deep and five blocks at most.
        let deep = NotionFakeTransport(responses: [
            .json(200, ["results": [block("a", "bulleted_list_item", "a", children: true)], "has_more": false]),
            .json(200, ["results": [block("b", "bulleted_list_item", "b", children: true)], "has_more": false])
        ])
        let shallow = try await NotionClient(token: "x", transport: { try await deep.call($0) }).blocks(of: "root", maxDepth: 2)
        let deepCount = await deep.requests.count
        XCTAssertEqual(deepCount, 2)
        XCTAssertNil(((shallow.first?["children"] as? [[String: Any]])?.first)?["children"])
        let wide = NotionFakeTransport(responses: [
            .json(200, ["results": (0..<8).map { block("w\($0)", "paragraph", "\($0)", children: true) }, "has_more": false])
        ])
        let capped = try await NotionClient(token: "x", transport: { try await wide.call($0) }).blocks(of: "root", maxBlocks: 5)
        XCTAssertEqual(capped.count, 5)
        let wideCount = await wide.requests.count
        XCTAssertEqual(wideCount, 1, "no budget left for children")
    }
}

/// Import to Annotate's Notion flow: a link becomes a note in Unfiled, then Mark Up with Pencil.
/// Every client is injected; nothing reaches the network or the Keychain.
@MainActor
final class NotionImportFlowTests: XCTestCase {
    private func page(_ title: String) -> NotionFakeTransport.Response {
        .json(200, ["object": "page", "id": "01234567-89ab-cdef-0123-456789abcdef",
                    "url": "https://www.notion.so/Field-Notes-0123456789abcdef0123456789abcdef",
                    "properties": ["title": ["type": "title", "title": [["plain_text": title]]]]])
    }
    private let link = "https://www.notion.so/acme/Field-Notes-0123456789abcdef0123456789abcdef?pvs=4"

    private func model(_ responses: [NotionFakeTransport.Response]) -> (AppModel, NotionFakeTransport) {
        let support = FileManager.default.temporaryDirectory.appendingPathComponent("ec-notion-import-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: support) }
        let model = meetingAppModel(support: support, granola: GranolaController(ledgerURL: support.appendingPathComponent("granola.json")))
        let fake = NotionFakeTransport(responses: responses)
        model.notionImportClient = { NotionClient(token: "secret", transport: { try await fake.call($0) }) }
        return (model, fake)
    }

    private func importError(_ model: AppModel, _ link: String) async -> AnnotateImportError? {
        do { _ = try await model.importNotionPage(link: link); return nil }
        catch { return error as? AnnotateImportError }
    }

    func testErrorsSayWhatToDoNext() async {
        let (plain, untouched) = model([])
        let missing = await importError(plain, "https://example.com/page")
        XCTAssertEqual(missing, .notNotionLink)
        let calls = await untouched.requests.count
        XCTAssertEqual(calls, 0, "a non-Notion link never calls Notion")

        // No saved token: the test host's Keychain is shielded, as with no token at all.
        plain.notionImportClient = { KeychainItem.notionToken.read().map { NotionClient(token: $0) } }
        let noToken = await importError(plain, link)
        XCTAssertEqual(noToken, .noNotionToken)

        let (closed, _) = model([page("Field Notes")])
        let noLibrary = await importError(closed, link)
        XCTAssertEqual(noLibrary, .noLibrary)

        XCTAssertEqual(AnnotateImportError.from(NotionError.access), .notShared)
        XCTAssertEqual(AnnotateImportError.from(NotionError.token), .notionToken)
        XCTAssertEqual(AnnotateImportError.from(URLError(.notConnectedToInternet)), .offline)
        XCTAssertEqual(AnnotateImportError.from(NotionError.http(500)), .failed("Notion couldn't complete the request. Try again."))
        XCTAssertEqual(AnnotateImportError.notShared.errorDescription,
                       "Share this page with your EC Pad integration in Notion (••• › Connections).")
        XCTAssertEqual(AnnotateImportError.noNotionToken.errorDescription,
                       "Add your Notion integration token in Settings › Notion first.")
        XCTAssertEqual(AnnotateImportError.notNotionLink.errorDescription,
                       "That isn't a link to a Notion page. In Notion, use Share › Copy link.")
    }

    func testANotionPageBecomesAnUnfiledNoteThatOpensIntoMarkUp() async throws {
        let library = FileManager.default.temporaryDirectory.appendingPathComponent("ec-notion-library-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: library) }

        // Not shared with the integration, then an empty page, then the real one.
        let (model, fake) = model([
            .json(404, ["object": "error"]),
            page("Empty"), .json(200, ["results": [], "has_more": false]),
            page("Field Notes"),
            .json(200, ["results": [
                ["id": "h", "type": "heading_2", "has_children": false,
                 "heading_2": ["rich_text": [["plain_text": "Observations", "annotations": [:]]]]],
                ["id": "p", "type": "paragraph", "has_children": false,
                 "paragraph": ["rich_text": [["plain_text": "Birds arrived early this year.", "annotations": [:]]]]]
            ], "has_more": false])
        ])
        await model.openLibrary(library, persist: false)
        XCTAssertTrue(model.isUsable)
        let notShared = await importError(model, link)
        XCTAssertEqual(notShared, .notShared)
        let empty = await importError(model, link)
        XCTAssertEqual(empty, .emptyPage)

        let path = try await model.importNotionPage(link: link)
        XCTAssertEqual(path, "field-notes.md", "in Unfiled, named by the page's title")
        let text = try String(contentsOf: library.appendingPathComponent(path), encoding: .utf8)
        XCTAssertEqual(text, """
        # Field Notes

        ## Observations

        Birds arrived early this year.

        From Notion: [Field Notes](https://www.notion.so/Field-Notes-0123456789abcdef0123456789abcdef)

        """)
        XCTAssertEqual(model.openSheet?.path, path, "the note is open")
        let requests = await fake.requests
        XCTAssertTrue(requests.allSatisfy { $0.method == "GET" }, "importing only reads Notion")
        XCTAssertEqual(requests.last?.path, "/v1/blocks/01234567-89ab-cdef-0123-456789abcdef/children?page_size=100")

        model.markUpCurrentNote()
        let copy = try XCTUnwrap(model.markup.selected)
        XCTAssertEqual(copy.notePath, path)
        XCTAssertFalse(copy.isDocument, "a note copy: Revise with Claude works on it")
        XCTAssertEqual(copy.paragraphs.map(\.text).first, "# Field Notes")
    }
}

actor NotionFakeTransport {
    struct Response { let status: Int; let body: Data; let headers: [String: String]
        static func json(_ status: Int, _ object: Any, _ headers: [String: String] = [:]) -> Response {
            .init(status: status, body: try! JSONSerialization.data(withJSONObject: object), headers: headers)
        }
    }
    private var responses: [Response]
    private(set) var requests: [NotionRequest] = []
    init(responses: [Response]) { self.responses = responses }
    func call(_ request: NotionRequest) async throws -> NotionResponse {
        requests.append(request)
        let response = responses.removeFirst()
        return .init(status: response.status, data: response.body, headers: response.headers)
    }
}
