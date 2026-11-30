import Foundation
import os
import UniformTypeIdentifiers

struct NotionRequest: Sendable { var method: String; var path: String; var headers: [String: String]; var body: Data? }
struct NotionResponse: Sendable { var status: Int; var data: Data; var headers: [String: String] }
typealias NotionTransport = @Sendable (NotionRequest) async throws -> NotionResponse

enum NotionError: LocalizedError, Equatable {
    case token, access, http(Int), invalid
    /// Notion refused a file upload (400 or 413: its type or size).
    case file
    /// A file larger than the workspace takes (bytes).
    case tooLarge(size: Int64, limit: Int64)
    /// A file still in iCloud only: its download was asked for.
    case downloading
    var errorDescription: String? { switch self {
    case .token: "Notion didn't accept the token"
    case .access: "Share that page with your integration first"
    case .http: "Notion couldn't complete the request. Try again."
    case .invalid: "Notion returned a response EC Pad couldn't read."
    case .file: "Notion wouldn't take this file."
    case .tooLarge(let size, let limit):
        "This file is \(Self.size(size)). Your Notion workspace takes files up to \(Self.size(limit))."
    case .downloading: "This file is still downloading from iCloud. Send it again in a moment."
    } }
    /// Sizes as Notion states its plans' limits (binary: 5 MiB reads “5 MB”).
    static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .binary) }
}

struct NotionPage: Codable, Identifiable, Equatable, Sendable { var id: String; var title: String; var url: String; var lastEditedTime: String = "" }

/// A Notion page read as Markdown (Import to Annotate).
struct NotionPageExport: Equatable, Sendable { var title: String; var url: String; var markdown: String }

struct NotionClient: Sendable {
    static let version = "2026-03-11"
    var token: String
    var transport: NotionTransport = { request in
        var urlRequest = URLRequest(url: URL(string: "https://api.notion.com" + request.path)!)
        urlRequest.httpMethod = request.method; request.headers.forEach { urlRequest.setValue($1, forHTTPHeaderField: $0) }; urlRequest.httpBody = request.body
        let (data, response) = try await URLSession.shared.data(for: urlRequest)
        guard let http = response as? HTTPURLResponse else { throw NotionError.invalid }
        return .init(status: http.statusCode, data: data, headers: http.allHeaderFields.reduce(into: [:]) { $0[String(describing: $1.key)] = String(describing: $1.value) })
    }
    var sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }

    func search(query: String = "") async throws -> [NotionPage] {
        var pages: [NotionPage] = [], cursor: String?
        repeat {
            var body: [String: Any] = ["query": query, "filter": ["property": "object", "value": "page"], "sort": ["direction": "descending", "timestamp": "last_edited_time"], "page_size": 100]
            if let cursor { body["start_cursor"] = cursor }
            let json = try object(try await send("POST", "/v1/search", body).data)
            let results = json["results"] as? [[String: Any]] ?? []
            pages += results.compactMap { p in guard let id = p["id"] as? String, let url = p["url"] as? String else { return nil }; return .init(id: id, title: Self.title(p), url: url, lastEditedTime: p["last_edited_time"] as? String ?? "") }
            cursor = json["has_more"] as? Bool == true ? json["next_cursor"] as? String : nil
        } while cursor != nil
        return pages
    }
    func create(parentID: String, title: String, blocks: [NotionBlock]) async throws -> NotionPage {
        let first = Array(blocks.prefix(100)); let response = try await send("POST", "/v1/pages", ["parent": ["type": "page_id", "page_id": parentID], "properties": ["title": ["type": "title", "title": NotionBlocks.json(NotionBlocks.richText(title))]], "children": first.map { $0.json() }])
        let json = try object(response.data), id = json["id"] as? String ?? "", url = json["url"] as? String ?? ""
        if first.contains(where: { $0.children?.contains(where: { $0.children?.isEmpty == false }) == true }) {
            let created = try await childObjects(pageID: id)
            try await appendDeepChildren(originals: first, created: created)
        }
        if blocks.count > 100 { try await append(parentID: id, blocks: Array(blocks.dropFirst(100))) }
        return .init(id: id, title: title, url: url)
    }
    func update(pageID: String, title: String, blocks: [NotionBlock]) async throws -> NotionPage {
        for block in try await childObjects(pageID: pageID) { if let id = block["id"] as? String { _ = try await send("PATCH", "/v1/blocks/\(id)", ["archived": true]) } }
        let page = try await send("PATCH", "/v1/pages/\(pageID)", ["properties": ["title": ["type": "title", "title": NotionBlocks.json(NotionBlocks.richText(title))]]])
        try await append(parentID: pageID, blocks: blocks)
        let json = try object(page.data); return .init(id: pageID, title: title, url: json["url"] as? String ?? "https://notion.so/\(pageID.replacingOccurrences(of: "-", with: ""))")
    }
    func append(parentID: String, blocks: [NotionBlock]) async throws {
        for chunk in stride(from: 0, to: blocks.count, by: 100) {
            let batch = Array(blocks[chunk..<min(chunk + 100, blocks.count)])
            let response = try await send("PATCH", "/v1/blocks/\(parentID)/children", ["children": batch.map { $0.json() }])
            let created = try object(response.data)["results"] as? [[String: Any]] ?? []
            try await appendDeepChildren(originals: batch, created: created)
        }
    }
    private func appendDeepChildren(originals: [NotionBlock], created: [[String: Any]]) async throws {
        for (original, made) in zip(originals, created) where original.children?.contains(where: { $0.children?.isEmpty == false }) == true {
            guard let id = made["id"] as? String, let children = original.children else { continue }
            let madeChildren = try await childObjects(pageID: id)
            for (child, madeChild) in zip(children, madeChildren) where child.children?.isEmpty == false {
                if let childID = madeChild["id"] as? String { try await append(parentID: childID, blocks: child.children ?? []) }
            }
        }
    }
    private func childObjects(pageID: String) async throws -> [[String: Any]] {
        var blocks: [[String: Any]] = [], cursor: String?
        repeat {
            let suffix = cursor.map { "?start_cursor=\($0.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? $0)&page_size=100" } ?? "?page_size=100"
            let json = try object(try await send("GET", "/v1/blocks/\(pageID)/children" + suffix, nil).data)
            blocks += json["results"] as? [[String: Any]] ?? []
            cursor = json["has_more"] as? Bool == true ? json["next_cursor"] as? String : nil
        } while cursor != nil
        return blocks
    }
    // MARK: Reading a page (Import to Annotate)

    /// The page id in a pasted Notion link: the 32 hex digits ending its last path component (with
    /// or without dashes), on notion.so, notion.com, app.notion.com or a workspace's *.notion.site.
    /// The query and fragment are ignored; nil for anything else.
    static func pageID(fromLink text: String) -> String? {
        var link = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !link.isEmpty, !link.contains(" ") else { return nil }
        if !link.contains("://") { link = "https://" + link }
        guard let components = URLComponents(string: link),
              ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
              let host = components.host?.lowercased(), isNotionHost(host) else { return nil }
        guard let last = components.path.split(separator: "/").last.map(String.init) else { return nil }
        // "<id>", "<dashed id>" or "Page-Title-<id>": the id ends the component, after a dash or alone.
        let pattern = #"(?:^|-)([0-9a-f]{32}|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})$"#
        guard let match = last.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let hex = last[match].replacingOccurrences(of: "-", with: "").lowercased()
        guard hex.count == 32 else { return nil }
        let c = Array(hex)
        return [String(c[0..<8]), String(c[8..<12]), String(c[12..<16]), String(c[16..<20]), String(c[20..<32])].joined(separator: "-")
    }

    private static func isNotionHost(_ host: String) -> Bool {
        ["notion.so", "www.notion.so", "notion.com", "www.notion.com", "app.notion.com"].contains(host)
            || (host.hasSuffix(".notion.site") && host.count > ".notion.site".count)
    }

    /// The page's title and link.
    func page(id: String) async throws -> NotionPage {
        let json = try object(try await send("GET", "/v1/pages/\(id)", nil).data)
        let pageID = json["id"] as? String ?? id
        return .init(id: pageID, title: Self.title(json),
                     url: json["url"] as? String ?? "https://www.notion.so/\(pageID.replacingOccurrences(of: "-", with: ""))",
                     lastEditedTime: json["last_edited_time"] as? String ?? "")
    }

    static let maxBlockDepth = 4
    static let maxBlocks = 2_000

    /// The blocks of a page (or block), every page of results, with each block's own children
    /// under "children" down to `maxDepth` levels; at most `maxBlocks` blocks in all. Child pages
    /// and databases are other pages: they are listed, not read.
    func blocks(of id: String, maxDepth: Int = NotionClient.maxBlockDepth,
                maxBlocks: Int = NotionClient.maxBlocks) async throws -> [[String: Any]] {
        var budget = maxBlocks
        return try await blocks(of: id, depth: 1, maxDepth: maxDepth, budget: &budget)
    }

    private func blocks(of id: String, depth: Int, maxDepth: Int, budget: inout Int) async throws -> [[String: Any]] {
        guard budget > 0 else { return [] }
        var fetched = try await childObjects(pageID: id)
        if fetched.count > budget { fetched = Array(fetched.prefix(budget)) }
        budget -= fetched.count
        guard depth < maxDepth else { return fetched }
        for index in fetched.indices {
            guard budget > 0 else { break }
            let block = fetched[index]
            guard block["has_children"] as? Bool == true, let childID = block["id"] as? String,
                  !["child_page", "child_database"].contains(block["type"] as? String ?? "") else { continue }
            fetched[index]["children"] = try await blocks(of: childID, depth: depth + 1, maxDepth: maxDepth, budget: &budget)
        }
        return fetched
    }

    /// The page as Markdown: its title, link and blocks (`NotionMarkdown`).
    func pageMarkdown(id: String) async throws -> NotionPageExport {
        let page = try await page(id: id)
        let markdown = NotionMarkdown.convert(try await blocks(of: page.id))
        return NotionPageExport(title: page.title, url: page.url, markdown: markdown)
    }

    // MARK: File uploads

    /// Files up to this size go in one request (`single_part`, Notion's limit is 20 MB).
    static let singlePartLimit: Int64 = 20_000_000
    /// A larger file goes in parts of this size (Notion: 5–20 MB each but the last).
    static let partSize = 10 * 1_048_576

    /// The MIME type Notion is told for `name`, from its extension (`application/octet-stream`
    /// when unknown: Notion then goes by the file name).
    static func mimeType(_ name: String) -> String {
        UTType(filenameExtension: (name as NSString).pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }

    /// The largest file the workspace takes (`GET /v1/users/me`, the bot's
    /// `workspace_limits.max_file_upload_size_in_bytes`); nil when Notion doesn't say.
    func maxUploadSize() async throws -> Int64? {
        let json = try object(try await send("GET", "/v1/users/me", nil).data)
        let limits = (json["bot"] as? [String: Any])?["workspace_limits"] as? [String: Any]
        return (limits?["max_file_upload_size_in_bytes"] as? NSNumber)?.int64Value
    }

    /// `data` as a single-part upload: create, then send. Only a multi-part upload is completed.
    func upload(data: Data, name: String, mime: String) async throws -> String {
        try await fileStep {
            let id = try await createUpload(["mode": "single_part", "filename": name, "content_type": mime])
            try await sendFile(id: id, data: data, name: name, mime: mime, part: nil)
            return id
        }
    }

    /// The file at `url` as an upload (its id): in one request up to `singlePartLimit`, else in
    /// `partSize` parts read one at a time (never the whole file in memory), sent in order, then
    /// completed. `progress` hears the bytes sent of a multi-part upload. A file still in iCloud
    /// only is asked for and refused (`NotionError.downloading`).
    func upload(file url: URL, name: String, mime: String,
                progress: (@Sendable (Int64, Int64) async -> Void)? = nil) async throws -> String {
        if MaterializedFile.isPending(url) { throw NotionError.downloading }
        let size = try Self.fileSize(url)
        guard size > Self.singlePartLimit else { return try await upload(data: try MaterializedFile.read(url), name: name, mime: mime) }
        let parts = Int((size + Int64(Self.partSize) - 1) / Int64(Self.partSize))
        return try await fileStep {
            let id = try await createUpload(["mode": "multi_part", "number_of_parts": parts, "filename": name, "content_type": mime])
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var sent: Int64 = 0
            for part in 1...parts {
                guard let chunk = try handle.read(upToCount: Self.partSize), !chunk.isEmpty else { throw NotionError.invalid }
                try await sendFile(id: id, data: chunk, name: name, mime: mime, part: part)
                sent += Int64(chunk.count)
                await progress?(sent, size)
            }
            _ = try await send("POST", "/v1/file_uploads/\(id)/complete", [:])
            return id
        }
    }

    /// A local file's size in bytes.
    static func fileSize(_ url: URL) throws -> Int64 {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }

    private func createUpload(_ body: [String: Any]) async throws -> String {
        guard let id = try object(try await send("POST", "/v1/file_uploads", body).data)["id"] as? String, !id.isEmpty else { throw NotionError.invalid }
        return id
    }

    /// One `send` request: the bytes as the form's `file`, and for a multi-part upload its 1-based `part_number`.
    private func sendFile(id: String, data: Data, name: String, mime: String, part: Int?) async throws {
        var request = base("POST", "/v1/file_uploads/\(id)/send"); let boundary = "ECPad-" + UUID().uuidString
        request.headers["Content-Type"] = "multipart/form-data; boundary=\(boundary)"
        let filename = name.replacingOccurrences(of: "\"", with: "%22").replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\nContent-Type: \(mime)\r\n\r\n".utf8)
        body.append(data)
        if let part { body.append(Data("\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"part_number\"\r\n\r\n\(part)".utf8)) }
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        request.body = body
        _ = try await perform(request)
    }

    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "notion")

    /// A file upload's requests: Notion refusing the file (400, 413) reads as `NotionError.file`.
    private func fileStep<T>(_ step: () async throws -> T) async throws -> T {
        do { return try await step() }
        catch NotionError.http(let status) where status == 400 || status == 413 {
            Self.log.error("Notion refused a file upload: \(status, privacy: .public)")
            throw NotionError.file
        }
    }

    private func send(_ method: String, _ path: String, _ body: [String: Any]?) async throws -> NotionResponse {
        var request = base(method, path); if let body { request.body = try JSONSerialization.data(withJSONObject: body) }
        return try await perform(request)
    }
    /// One request, once more after Notion's Retry-After (2 s when it doesn't say) on a 429.
    private func perform(_ request: NotionRequest) async throws -> NotionResponse {
        var response = try await transport(request)
        if response.status == 429 { let raw = response.headers.first { $0.key.caseInsensitiveCompare("Retry-After") == .orderedSame }?.value; try await sleep(TimeInterval(raw ?? "") ?? 2); response = try await transport(request) }
        return try checked(response)
    }
    private func checked(_ response: NotionResponse) throws -> NotionResponse { switch response.status { case 200..<300: response; case 401: throw NotionError.token; case 403, 404: throw NotionError.access; default: throw NotionError.http(response.status) } }
    private func base(_ method: String, _ path: String) -> NotionRequest { .init(method: method, path: path, headers: ["Authorization": "Bearer \(token)", "Notion-Version": Self.version, "Content-Type": "application/json"], body: nil) }
    private func object(_ data: Data) throws -> [String: Any] { guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw NotionError.invalid }; return value }
    private static func title(_ page: [String: Any]) -> String { let properties = page["properties"] as? [String: Any] ?? [:]; for value in properties.values { guard let p = value as? [String: Any], p["type"] as? String == "title", let title = p["title"] as? [[String: Any]] else { continue }; return title.compactMap { ($0["plain_text"] as? String) ?? (($0["text"] as? [String: Any])?["content"] as? String) }.joined() }; return "Untitled" }
}
