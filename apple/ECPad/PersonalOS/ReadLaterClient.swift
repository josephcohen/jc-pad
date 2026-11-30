import Foundation

/// One Read Later item as Personal OS lists it (`GET /api/reader`, newest saved first).
struct ReadLaterSummary: Decodable, Equatable, Sendable {
    let id: String
    let url: String
    let title: String
    let savedAt: Date
}

/// One page of the list; `nextCursor` is nil on the last page.
struct ReadLaterPage: Equatable, Sendable {
    var items: [ReadLaterSummary]
    var nextCursor: String?
}

/// One item with its article as Markdown (`GET /api/reader/<id>`); `markdown` is empty when
/// Personal OS saved the link without the article's text.
struct ReadLaterArticle: Decodable, Equatable, Sendable {
    let id: String
    let url: String
    let title: String
    let byline: String?
    let siteName: String?
    let savedAt: Date
    let archivedAt: Date?
    let markdown: String
}

/// The Read Later side of Personal OS, read with the capture token. Nothing is written back.
protocol ReadLaterTransport: Sendable {
    func items(cursor: String?, token: String) async throws -> ReadLaterPage
    func item(id: String, token: String) async throws -> ReadLaterArticle
}

enum ReadLaterAPI {
    static let listPath = "api/reader"
    static let pageSize = 100
    /// A page or one article larger than this is refused rather than decoded.
    static let maxReplyBytes = 16_000_000

    /// Personal OS ids are cuids; anything else is never put in a request path.
    static func isWellFormedID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" || $0 == "_"
        }
    }

    /// Personal OS sends ISO 8601 dates with milliseconds (`2026-11-03T14:05:00.000Z`).
    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            guard let date = GranolaSync.date(text) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "not an ISO 8601 date")
            }
            return date
        }
        return decoder
    }

    static func decodePage(_ data: Data) throws -> ReadLaterPage {
        struct Reply: Decodable { let items: [ReadLaterSummary]; let nextCursor: String? }
        guard data.count <= maxReplyBytes, let reply = try? decoder().decode(Reply.self, from: data) else {
            throw PersonalOSCaptureError.response
        }
        return ReadLaterPage(items: reply.items, nextCursor: reply.nextCursor?.nilIfEmpty)
    }

    static func decodeArticle(_ data: Data) throws -> ReadLaterArticle {
        struct Reply: Decodable { let item: ReadLaterArticle }
        guard data.count <= maxReplyBytes, let reply = try? decoder().decode(Reply.self, from: data) else {
            throw PersonalOSCaptureError.response
        }
        return reply.item
    }
}

/// Same client, origin checks, ephemeral cookie-free session and no-redirect rule as capture.
extension PersonalOSCaptureClient: ReadLaterTransport {
    func items(cursor: String?, token: String) async throws -> ReadLaterPage {
        var query = [URLQueryItem(name: "limit", value: String(ReadLaterAPI.pageSize))]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        let data = try await send(ReadLaterAPI.listPath, body: nil, token: token, query: query, log: ReadLaterSync.log)
        return try ReadLaterAPI.decodePage(data)
    }

    func item(id: String, token: String) async throws -> ReadLaterArticle {
        guard ReadLaterAPI.isWellFormedID(id) else { throw PersonalOSCaptureError.response }
        let data = try await send(ReadLaterAPI.listPath + "/" + id, body: nil, token: token, log: ReadLaterSync.log)
        let article = try ReadLaterAPI.decodeArticle(data)
        guard article.id == id else { throw PersonalOSCaptureError.response }
        return article
    }
}
