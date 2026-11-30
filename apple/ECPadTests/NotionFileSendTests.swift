import XCTest

/// Send to Notion for a whole file (a project's PDF, deck, document…): `NotionSender` with a fake
/// transport. Single-part uploads are never completed; a file over 20 MB goes in 10 MB parts,
/// read one at a time, then completes; the workspace's size limit is checked before any upload.
/// Nothing reaches the network or the Keychain.
@MainActor
final class NotionFileSendTests: XCTestCase {
    private var root: URL!
    private var ledger: NotionSentLedger!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-notion-file-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        ledger = NotionSentLedger(url: root.appendingPathComponent("support/sent.json"))
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private static let paid = NotionFakeTransport.Response.json(200, ["object": "user", "type": "bot",
        "bot": ["workspace_limits": ["max_file_upload_size_in_bytes": 5_368_709_120]]])
    private static let page = NotionFakeTransport.Response.json(200, ["id": "page-1", "url": "https://www.notion.so/page-1"])
    private static let ok = NotionFakeTransport.Response.json(200, [:])
    private static func upload(_ id: String) -> NotionFakeTransport.Response { .json(200, ["object": "file_upload", "id": id]) }

    /// A file of `bytes` (zero-filled past `prefix`, sparse, so a 25 MB file costs nothing).
    private func file(_ name: String, bytes: Int, prefix: Data = Data()) throws -> URL {
        let url = root.appendingPathComponent(name)
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: prefix))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(bytes))
        try handle.close()
        return url
    }

    private func draft(_ url: URL, path: String) -> AppModel.NotionDraft {
        AppModel.NotionDraft(path: path, title: (url.lastPathComponent as NSString).deletingPathExtension,
                             body: .file(url, name: url.lastPathComponent))
    }

    private func client(_ fake: NotionFakeTransport, waits: Waits? = nil) -> NotionClient {
        var client = NotionClient(token: "secret", transport: { try await fake.call($0) })
        if let waits { client.sleep = { await waits.add($0) } }
        return client
    }

    private static func lines(_ requests: [NotionRequest]) -> [String] { requests.map { "\($0.method) \($0.path)" } }

    private static func json(_ request: NotionRequest) -> [String: Any] {
        request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    /// A multipart/form-data body's fields by name (the request's own boundary).
    private static func form(_ request: NotionRequest) -> [String: Data] {
        guard let type = request.headers["Content-Type"], type.hasPrefix("multipart/form-data"),
              let marker = type.range(of: "boundary=") else { return [:] }
        let body = request.body ?? Data(), boundary = Data(("--" + type[marker.upperBound...]).utf8)
        var starts: [Range<Data.Index>] = [], from = body.startIndex
        while let found = body.range(of: boundary, in: from..<body.endIndex) { starts.append(found); from = found.upperBound }
        var fields: [String: Data] = [:]
        for (start, end) in zip(starts, starts.dropFirst()) {
            let part = body[start.upperBound..<end.lowerBound]
            guard let split = part.range(of: Data("\r\n\r\n".utf8)),
                  let headers = String(data: part[part.startIndex..<split.lowerBound], encoding: .utf8),
                  let name = headers.range(of: #"name="([^"]+)""#, options: .regularExpression)
                    .map({ String(headers[$0].dropFirst(6).dropLast()) }) else { continue }
            var content = part[split.upperBound..<part.endIndex]
            if content.suffix(2) == Data("\r\n".utf8) { content = content.dropLast(2) }
            fields[name] = Data(content)
        }
        return fields
    }

    actor Waits { var values: [TimeInterval] = []; func add(_ x: TimeInterval) { values.append(x) } }
    actor Progress { var values: [[Int64]] = []; func add(_ sent: Int64, _ total: Int64) { values.append([sent, total]) } }

    // MARK: Single part

    func testASmallPDFIsOneSinglePartUploadNeverCompletedAndOnePDFBlock() async throws {
        let bytes = Data("%PDF-1.4 a small deck".utf8)
        let url = try file("Board Deck.pdf", bytes: bytes.count, prefix: bytes)
        let fake = NotionFakeTransport(responses: [Self.paid, Self.upload("up-1"), Self.ok, Self.page])
        let page = try await NotionSender.send(draft: draft(url, path: "Projects/Deal/Board Deck.pdf"), destination: "parent-page",
                                               title: "Board Deck", update: false, client: client(fake), ledger: ledger)
        let requests = await fake.requests
        XCTAssertEqual(Self.lines(requests), ["GET /v1/users/me", "POST /v1/file_uploads",
                                              "POST /v1/file_uploads/up-1/send", "POST /v1/pages"], "no complete for a single part")
        let create = Self.json(requests[1])
        XCTAssertEqual(create["mode"] as? String, "single_part")
        XCTAssertEqual(create["filename"] as? String, "Board Deck.pdf")
        XCTAssertEqual(create["content_type"] as? String, "application/pdf")
        XCTAssertNil(create["number_of_parts"])
        let form = Self.form(requests[2])
        XCTAssertEqual(form["file"], bytes)
        XCTAssertNil(form["part_number"])
        XCTAssertEqual(Set(form.keys), ["file"])

        let body = Self.json(requests[3])
        XCTAssertEqual((body["parent"] as? [String: String]), ["type": "page_id", "page_id": "parent-page"])
        let titles = ((body["properties"] as? [String: Any])?["title"] as? [String: Any])?["title"] as? [[String: Any]]
        XCTAssertEqual(titles?.compactMap { ($0["text"] as? [String: Any])?["content"] as? String }, ["Board Deck"])
        let children = try XCTUnwrap(body["children"] as? [[String: Any]])
        XCTAssertEqual(children.count, 1)
        XCTAssertEqual(children[0] as NSDictionary, ["object": "block", "type": "pdf",
                                                     "pdf": ["type": "file_upload", "file_upload": ["id": "up-1"]]] as NSDictionary)
        XCTAssertEqual(page.id, "page-1")
        XCTAssertEqual(ledger.record(for: "Projects/Deal/Board Deck.pdf"), .init(pageID: "page-1", url: "https://www.notion.so/page-1"))
    }

    /// A note's local image uploads as before, single part and never completed.
    func testANoteImageUploadsWithItsTypeAndIsNeverCompleted() async throws {
        let folder = root.appendingPathComponent("Garden")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: folder.appendingPathComponent("pic.png"))
        let fake = NotionFakeTransport(responses: [Self.upload("img-1"), Self.ok, Self.page])
        let draft = AppModel.NotionDraft(path: "Garden/plan.md", title: "Plan",
                                         body: .markdown("# Plan\n\n![](pic.png)\n\n![](gone.jpg)", folder: folder))
        _ = try await NotionSender.send(draft: draft, destination: "parent", title: "Plan", update: false,
                                        client: client(fake), ledger: ledger)
        let requests = await fake.requests
        XCTAssertEqual(Self.lines(requests), ["POST /v1/file_uploads", "POST /v1/file_uploads/img-1/send", "POST /v1/pages"])
        XCTAssertEqual(Self.json(requests[0])["content_type"] as? String, "image/png")
        XCTAssertEqual(Self.form(requests[1])["file"], Data([0x89, 0x50, 0x4E, 0x47]))
        let children = try XCTUnwrap(Self.json(requests[2])["children"] as? [[String: Any]])
        XCTAssertEqual(children.map { $0["type"] as? String }, ["heading_1", "image", "paragraph"])
        XCTAssertEqual(children[1]["image"] as? NSDictionary, ["type": "file_upload", "file_upload": ["id": "img-1"]] as NSDictionary)
        XCTAssertEqual(ledger.record(for: "Garden/plan.md")?.pageID, "page-1")
    }

    // MARK: Multi part

    func testAFileOverTwentyMegabytesGoesInTenMegabytePartsThenCompletesOnce() async throws {
        let size = 25_000_000, part = 10 * 1_048_576
        let url = try file("Board Deck.pptx", bytes: size, prefix: Data("deck".utf8))
        let fake = NotionFakeTransport(responses: [Self.paid, Self.upload("up-2"), Self.ok, Self.ok, Self.ok, Self.ok, Self.page])
        let progress = Progress()
        _ = try await NotionSender.send(draft: draft(url, path: "Projects/Deal/Board Deck.pptx"), destination: "parent",
                                        title: "Board Deck", update: false, client: client(fake), ledger: ledger) { sent, total in
            await progress.add(sent, total)
        }
        let requests = await fake.requests
        XCTAssertEqual(Self.lines(requests), ["GET /v1/users/me", "POST /v1/file_uploads",
                                              "POST /v1/file_uploads/up-2/send", "POST /v1/file_uploads/up-2/send",
                                              "POST /v1/file_uploads/up-2/send", "POST /v1/file_uploads/up-2/complete", "POST /v1/pages"])
        let create = Self.json(requests[1])
        XCTAssertEqual(create["mode"] as? String, "multi_part")
        XCTAssertEqual(create["number_of_parts"] as? Int, 3)
        XCTAssertEqual(create["filename"] as? String, "Board Deck.pptx")
        XCTAssertEqual(create["content_type"] as? String, "application/vnd.openxmlformats-officedocument.presentationml.presentation")
        let parts = requests[2...4].map(Self.form)
        XCTAssertEqual(parts.map { $0["part_number"].flatMap { String(data: $0, encoding: .utf8) } }, ["1", "2", "3"])
        XCTAssertEqual(parts.map { $0["file"]?.count }, [part, part, size - 2 * part])
        XCTAssertEqual(parts[0]["file"]?.prefix(4), Data("deck".utf8), "the file's own bytes, in order")
        XCTAssertEqual(Self.json(requests[5]).count, 0, "complete has no fields")
        let values = await progress.values
        XCTAssertEqual(values, [[Int64(part), Int64(size)], [Int64(2 * part), Int64(size)], [Int64(size), Int64(size)]])
        let children = try XCTUnwrap(Self.json(requests[6])["children"] as? [[String: Any]])
        XCTAssertEqual(children as NSArray, [["object": "block", "type": "file",
                                              "file": ["type": "file_upload", "file_upload": ["id": "up-2"], "name": "Board Deck.pptx"]]] as NSArray)
        XCTAssertEqual(NotionSender.progressText(sent: 30 * 1_048_576, total: 84 * 1_048_576), "Uploading 30 of 84 MB")
    }

    func testARateLimitedPartIsSentAgainAfterRetryAfter() async throws {
        let url = try file("talk.mov", bytes: 20_500_000)
        let fake = NotionFakeTransport(responses: [Self.paid, Self.upload("up-3"), .json(429, [:], ["Retry-After": "3"]),
                                                   Self.ok, Self.ok, Self.ok, Self.page])
        let waits = Waits()
        _ = try await NotionSender.send(draft: draft(url, path: "Projects/Deal/talk.mov"), destination: "parent", title: "talk",
                                        update: false, client: client(fake, waits: waits), ledger: ledger)
        let requests = await fake.requests
        XCTAssertEqual(Self.json(requests[1])["number_of_parts"] as? Int, 2, "just over 20 MB: two parts")
        XCTAssertEqual(Self.lines(requests).filter { $0.hasSuffix("/send") }.count, 3, "part 1 twice, then part 2")
        XCTAssertEqual(requests[2...3].map { Self.form($0)["part_number"].flatMap { String(data: $0, encoding: .utf8) } }, ["1", "1"])
        XCTAssertEqual(Self.form(requests[4])["part_number"].flatMap { String(data: $0, encoding: .utf8) }, "2")
        XCTAssertEqual(requests[5].path, "/v1/file_uploads/up-3/complete")
        let waited = await waits.values
        XCTAssertEqual(waited, [3])
        let children = Self.json(requests[6])["children"] as? [[String: Any]]
        XCTAssertEqual(children?.first?["type"] as? String, "video")
    }

    // MARK: Limits and refusals

    func testAFileOverTheWorkspaceLimitIsNeverUploaded() async throws {
        let url = try file("scan.pdf", bytes: 6_000_000)
        let free = NotionFakeTransport.Response.json(200, ["bot": ["workspace_limits": ["max_file_upload_size_in_bytes": 5_242_880]]])
        let fake = NotionFakeTransport(responses: [free])
        do {
            _ = try await NotionSender.send(draft: draft(url, path: "Projects/Deal/scan.pdf"), destination: "parent", title: "scan",
                                            update: false, client: client(fake), ledger: ledger)
            XCTFail("a file over the limit was sent")
        } catch {
            XCTAssertEqual(error as? NotionError, .tooLarge(size: 6_000_000, limit: 5_242_880))
            XCTAssertEqual(error.localizedDescription, "This file is 5.7 MB. Your Notion workspace takes files up to 5 MB.")
        }
        let requests = await fake.requests
        XCTAssertEqual(Self.lines(requests), ["GET /v1/users/me"], "no upload at all")
        XCTAssertNil(ledger.record(for: "Projects/Deal/scan.pdf"))
    }

    func testAnUnreadableLimitStillSends() async throws {
        let url = try file("notes.docx", bytes: 2_000)
        for answer in [NotionFakeTransport.Response.json(500, [:]), .json(200, ["object": "user", "bot": [:]])] {
            let fake = NotionFakeTransport(responses: [answer, Self.upload("up-4"), Self.ok, Self.page])
            _ = try await NotionSender.send(draft: draft(url, path: "Projects/Deal/notes.docx"), destination: "parent", title: "notes",
                                            update: false, client: client(fake), ledger: ledger)
            let requests = await fake.requests
            XCTAssertEqual(Self.lines(requests), ["GET /v1/users/me", "POST /v1/file_uploads",
                                                  "POST /v1/file_uploads/up-4/send", "POST /v1/pages"])
        }
    }

    func testNotionRefusingTheFileSaysSoPlainly() async throws {
        let url = try file("archive.zip", bytes: 1_000)
        for (responses, label) in [([Self.paid, Self.upload("up-5"), .json(400, ["object": "error", "message": "bad"])], "send"),
                                   ([Self.paid, .json(400, ["object": "error"])], "create")] {
            let fake = NotionFakeTransport(responses: responses)
            do {
                _ = try await NotionSender.send(draft: draft(url, path: "Projects/Deal/archive.zip"), destination: "parent",
                                                title: "archive", update: false, client: client(fake), ledger: ledger)
                XCTFail(label)
            } catch {
                XCTAssertEqual(error as? NotionError, .file, label)
                XCTAssertEqual(error.localizedDescription, "Notion wouldn't take this file.", label)
            }
            let requests = await fake.requests
            XCTAssertFalse(requests.contains { $0.path == "/v1/pages" }, label)
        }
    }

    // MARK: Update the page sent before

    func testUpdatingAFilePageReplacesItsBlocksAndTitle() async throws {
        let bytes = Data("%PDF-1.7 v2".utf8)
        let url = try file("Board Deck.pdf", bytes: bytes.count, prefix: bytes)
        try ledger.set(.init(pageID: "old-page", url: "https://www.notion.so/old-page"), for: "Projects/Deal/Board Deck.pdf")
        let fake = NotionFakeTransport(responses: [
            Self.paid, Self.upload("up-6"), Self.ok,
            .json(200, ["results": [["id": "old-block"]], "has_more": false]), Self.ok,
            .json(200, ["id": "old-page", "url": "https://www.notion.so/old-page"]), .json(200, ["results": [["id": "new-block"]]])
        ])
        let page = try await NotionSender.send(draft: draft(url, path: "Projects/Deal/Board Deck.pdf"), destination: "",
                                               title: "Board Deck v2", update: true, client: client(fake), ledger: ledger)
        let requests = await fake.requests
        XCTAssertEqual(Self.lines(requests), ["GET /v1/users/me", "POST /v1/file_uploads", "POST /v1/file_uploads/up-6/send",
                                              "GET /v1/blocks/old-page/children?page_size=100", "PATCH /v1/blocks/old-block",
                                              "PATCH /v1/pages/old-page", "PATCH /v1/blocks/old-page/children"])
        XCTAssertEqual(Self.json(requests[4])["archived"] as? Bool, true)
        let titles = ((Self.json(requests[5])["properties"] as? [String: Any])?["title"] as? [String: Any])?["title"] as? [[String: Any]]
        XCTAssertEqual(titles?.compactMap { ($0["text"] as? [String: Any])?["content"] as? String }, ["Board Deck v2"])
        XCTAssertEqual(Self.json(requests[6])["children"] as? NSArray,
                       [["object": "block", "type": "pdf", "pdf": ["type": "file_upload", "file_upload": ["id": "up-6"]]]] as NSArray)
        XCTAssertEqual(page.id, "old-page")
        XCTAssertEqual(ledger.record(for: "Projects/Deal/Board Deck.pdf")?.pageID, "old-page")
    }

    // MARK: Kinds and types

    func testAFileShowsAsTheBlockForItsType() {
        let kinds: [(String, String)] = [
            ("deck.pdf", "pdf"), ("DECK.PDF", "pdf"), ("photo.png", "image"), ("photo.jpg", "image"), ("photo.jpeg", "image"),
            ("clip.mp4", "video"), ("clip.mov", "video"), ("song.mp3", "audio"), ("memo.m4a", "audio"),
            ("brief.docx", "file"), ("deck.pptx", "file"), ("numbers.xlsx", "file"), ("data.csv", "file"),
            ("bundle.zip", "file"), ("thing.ecpadunknown", "file"), ("no-extension", "file")
        ]
        for (name, kind) in kinds { XCTAssertEqual(NotionBlocks.fileKind(name), kind, name) }
        XCTAssertEqual(NotionBlocks.uploadedFile(id: "u", name: "brief.docx").json() as NSDictionary,
                       ["object": "block", "type": "file", "file": ["type": "file_upload", "file_upload": ["id": "u"], "name": "brief.docx"]] as NSDictionary)
        for kind in ["pdf", "video", "audio"] {
            let name = ["pdf": "a.pdf", "video": "a.mp4", "audio": "a.mp3"][kind]!
            XCTAssertEqual(NotionBlocks.uploadedFile(id: "u", name: name).json() as NSDictionary,
                           ["object": "block", "type": kind, kind: ["type": "file_upload", "file_upload": ["id": "u"]]] as NSDictionary, kind)
        }
        XCTAssertEqual(NotionBlocks.uploadedFile(id: "u", name: "a.png").json() as NSDictionary,
                       ["object": "block", "type": "image", "image": ["type": "file_upload", "file_upload": ["id": "u"]]] as NSDictionary)

        XCTAssertEqual(NotionClient.mimeType("a.pdf"), "application/pdf")
        XCTAssertEqual(NotionClient.mimeType("a.png"), "image/png")
        XCTAssertEqual(NotionClient.mimeType("a.JPG"), "image/jpeg")
        XCTAssertEqual(NotionClient.mimeType("a.gif"), "image/gif")
        XCTAssertEqual(NotionClient.mimeType("a.webp"), "image/webp")
        XCTAssertEqual(NotionClient.mimeType("a.ecpadunknown"), "application/octet-stream")
    }

    // MARK: The sheet's state and the log

    /// Send is off with a reason in every state; a new integration that sees no pages says how to
    /// connect one.
    func testTheSheetSaysWhySendIsOff() {
        func blocker(token: Bool = true, pages: Int? = 3, loadError: String? = nil, destination: String = "p",
                     title: String = "Plan", update: Bool = false) -> String? {
            NotionSender.blocker(hasToken: token, pages: pages, loadError: loadError, destination: destination, title: title, update: update)
        }
        XCTAssertNil(blocker(), "a token, pages, a page chosen and a title: Send")
        XCTAssertEqual(blocker(token: false, pages: nil), "Add a Notion integration token in Settings.", "shown before anything loads")
        XCTAssertEqual(blocker(pages: 0, destination: ""), NotionSender.noPages)
        XCTAssertEqual(blocker(pages: 0, destination: "remembered"), NotionSender.noPages, "a remembered page no longer shared")
        XCTAssertEqual(NotionSender.noPages,
                       "No Notion pages are shared with your integration yet. In Notion, open a page, then ••• › Connections, and add your integration.")
        XCTAssertEqual(blocker(pages: nil, destination: ""), "Loading your Notion pages…")
        XCTAssertEqual(blocker(pages: nil, loadError: "Notion didn't accept the token"), "Notion didn't accept the token")
        XCTAssertEqual(blocker(destination: ""), "Choose a page to send to.")
        XCTAssertEqual(blocker(title: "  "), "Add a title for the page.")
        XCTAssertNil(blocker(pages: 0, destination: "", update: true), "updating the page sent before needs no destination")
        XCTAssertEqual(blocker(token: false, update: true), "Add a Notion integration token in Settings.")
    }

    /// The log says which state a send or a page load ended in, by code only.
    func testFailuresAreLoggedByCode() {
        XCTAssertEqual(NotionSender.code(NotionError.http(500)), "http-500")
        XCTAssertEqual(NotionSender.code(NotionError.token), "token")
        XCTAssertEqual(NotionSender.code(NotionError.access), "access")
        XCTAssertEqual(NotionSender.code(NotionError.file), "file-refused")
        XCTAssertEqual(NotionSender.code(NotionError.tooLarge(size: 2, limit: 1)), "too-large")
        XCTAssertEqual(NotionSender.code(NotionError.downloading), "downloading")
        XCTAssertEqual(NotionSender.code(URLError(.notConnectedToInternet)), "url--1009")
        XCTAssertEqual(NotionSender.code(CocoaError(.fileNoSuchFile)), "other")
    }

    func testThePageListComesFromSearch() async throws {
        let fake = NotionFakeTransport(responses: [.json(200, ["results": [], "has_more": false])])
        let pages = try await NotionSender.pages(client: client(fake))
        XCTAssertEqual(pages, [])
        let requests = await fake.requests
        XCTAssertEqual(Self.lines(requests), ["POST /v1/search"])
    }
}
