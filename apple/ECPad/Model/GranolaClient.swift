import Foundation
import OSLog

// Granola public API (v1). Shapes follow the live-verified client in
// im-product-dashboard (src/lib/granola/client.ts):
//   GET /notes?created_after=&folder_id=&cursor= -> {notes, hasMore, cursor}
//   GET /notes/{id}                    -> detail incl. folder_membership, attendees, web_url
//   GET /notes/{id}/transcript?cursor= -> {transcript: [{text, speaker: {...}}], hasMore, cursor}
//   GET /folders?cursor=              -> {folders: [{id, name, space_id}], hasMore, cursor}
//   POST /notes/search {folder_id, from_date, to_date, keywords?, cursor?} -> {notes, hasMore, cursor}
// Folder-scoped imports use the documented `folder_id` filter, retained on
// every page. Detail membership is still checked before requesting transcripts:
// the API filter includes child folders, while a note connection selects one folder.
//
// Privacy: the log gets a failed request's status, id shapes and Granola's error text, never a
// note. The API key only ever lives in the Keychain and the Authorization header.

struct GranolaFolder: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var spaceID: String?

    enum CodingKeys: String, CodingKey { case id, name, spaceID = "space_id" }

    /// Connecting a note to a folder named like "Journal" defaults it to the journal style.
    var isJournal: Bool { name.localizedCaseInsensitiveContains("journal") }
    /// A folder named like "Therapy": notes connected to it feed the Personal OS dating board.
    var isTherapy: Bool { name.localizedCaseInsensitiveContains("therapy") }
}

/// Granola's note ids (OpenAPI spec, 2026-11-03): `not_` + 14 ASCII letters or digits, the prefix
/// in any case for Get Note's path. The spec has no other id shape, so anything else is an entry
/// the listing carries but Get Note answers 400.
enum GranolaNoteID {
    static func isWellFormed(_ id: String) -> Bool {
        id.wholeMatch(of: #/[Nn][Oo][Tt]_[a-zA-Z0-9]{14}/#.matchingSemantics(.unicodeScalar)) != nil
    }

    static func isUUID(_ id: String) -> Bool {
        id.wholeMatch(of: #/[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}/#.matchingSemantics(.unicodeScalar)) != nil
    }

    /// An id's shape for the log, never its value: `not_…(18)`, `uuid(36)` or `other(N)`.
    static func shape(_ id: String) -> String {
        isWellFormed(id) ? "not_…(\(id.count))" : isUUID(id) ? "uuid(36)" : "other(\(id.count))"
    }

    /// What a meeting note whose id Granola can't serve says (its status line, the picker's alert):
    /// trying again can never work, so it offers no Try Again.
    static let unservableStatus = "Granola can't send this older meeting"
}

struct GranolaPerson: Codable, Hashable, Sendable {
    var name: String?
    var email: String?
}

struct GranolaNoteSummary: Codable, Hashable, Sendable {
    var id: String
    var title: String?
    var createdAt: String?
    var updatedAt: String?
    /// The meeting's web address, when the listing carries it (it lets a pasted share link be
    /// matched without fetching details).
    var webURL: String? = nil
    /// The meeting's Granola folders, when the listing carries them (shown in the picker).
    var folderMembership: [GranolaFolder]? = nil
    var deletedAt: String? = nil
    /// The API's object type (`note`), read only for the log line of an entry Get Note can't serve.
    var object: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, title, object, createdAt = "created_at", updatedAt = "updated_at", webURL = "web_url", folderMembership = "folder_membership", deletedAt = "deleted_at"
    }
}

extension GranolaNoteSummary {
    /// The optional extras are read leniently: an unexpected shape drops the extra, never the page.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id),
                  title: try c.decodeIfPresent(String.self, forKey: .title),
                  createdAt: try c.decodeIfPresent(String.self, forKey: .createdAt),
                  updatedAt: try c.decodeIfPresent(String.self, forKey: .updatedAt),
                  webURL: (try? c.decodeIfPresent(String.self, forKey: .webURL)) ?? nil,
                  folderMembership: (try? c.decodeIfPresent([GranolaFolder].self, forKey: .folderMembership)) ?? nil,
                  deletedAt: try c.decodeIfPresent(String.self, forKey: .deletedAt),
                  object: (try? c.decodeIfPresent(String.self, forKey: .object)) ?? nil)
    }

    /// The `granola-api` line for a listing entry Get Note can't serve: its shape (object type, id
    /// form, UTC day, title length, which extras it carries), never its title or id.
    var unservableDescription: String {
        let created = GranolaSync.date(createdAt).map { GranolaSync.day($0, .gmt) } ?? "?"
        return "Folder listing entry the API can't serve: object=\(object.map { String($0.prefix(24)) } ?? "?")"
            + " id=\(GranolaNoteID.shape(id)) created=\(created) title_chars=\(title?.count ?? 0)"
            + " web_url=\(webURL?.isEmpty == false ? "yes" : "no") folders=\(folderMembership.map { String($0.count) } ?? "-")"
    }
}

struct GranolaNoteDetail: Codable, Hashable, Sendable {
    var id: String
    var title: String?
    var createdAt: String?
    var updatedAt: String?
    var webURL: String?
    var attendees: [GranolaPerson]?
    var owner: GranolaPerson?
    var folderMembership: [GranolaFolder]?
    var summaryText: String?
    var summaryMarkdown: String?

    enum CodingKeys: String, CodingKey {
        case id, title, attendees, owner
        case createdAt = "created_at", updatedAt = "updated_at", webURL = "web_url"
        case folderMembership = "folder_membership", summaryText = "summary_text", summaryMarkdown = "summary_markdown"
    }
}

/// One transcript line. `speaker` is an OBJECT in the live API
/// (`{source, attribution, name?}`); a plain string is accepted as a fallback.
struct GranolaTranscriptEntry: Decodable, Hashable, Sendable {
    var text: String
    var speaker: String

    enum CodingKeys: String, CodingKey { case text, speaker }
    private struct SpeakerObject: Decodable {
        var name: String?
        var source: String?
        var attribution: String?
    }

    init(text: String, speaker: String) {
        self.text = text
        self.speaker = speaker
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = (try? c.decode(String.self, forKey: .text))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let object = try? c.decode(SpeakerObject.self, forKey: .speaker) {
            speaker = Self.label(name: object.name, source: object.source, attribution: object.attribution)
        } else if let string = try? c.decode(String.self, forKey: .speaker) {
            speaker = Self.label(name: ["microphone", "speaker", "system"].contains(string) ? nil : string,
                                 source: string, attribution: nil)
        } else {
            speaker = "Them"
        }
    }

    /// A name when Granola has one; otherwise "Me" for the note-taker's side, "Them" for the room.
    static func label(name: String?, source: String?, attribution: String?) -> String {
        if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        if attribution == "me" || source == "microphone" { return "Me" }
        return "Them"
    }
}

enum GranolaError: LocalizedError, Equatable {
    case noKey
    case unauthorized
    case rateLimited
    case http(Int)
    case badResponse
    /// An id outside `GranolaNoteID.isWellFormed`: refused before any request (Get Note answers 400).
    case unservableID

    var errorDescription: String? {
        switch self {
        case .noKey: "Add a Granola API key in Settings."
        case .unauthorized: "Granola rejected the API key."
        case .rateLimited: "Granola is rate limiting; will retry later."
        case .http(let code): "Granola returned HTTP \(code)."
        case .badResponse: "Granola sent a response EC Pad couldn't read."
        case .unservableID: GranolaNoteID.unservableStatus + "."
        }
    }
}

/// Serial, polite client: one request at a time, backs off on 429.
struct GranolaClient: Sendable {
    static let baseURL = URL(string: "https://public-api.granola.ai/v1")!
    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "granola-api")

    /// What the log says about a failed request: the status, the path with every id reduced to
    /// its prefix and length (`notes/not_…(18)`, `notes/uuid(36)`), and the body's `message` or
    /// `error` (200 characters, whitespace collapsed). Granola's error text, never a note.
    static func failureDescription(status: Int, path: String, body: Data) -> String {
        let shape = path.split(separator: "/").map { segment -> String in
            let s = String(segment)
            if s.allSatisfy({ $0.isLowercase && $0.isLetter }) { return s }
            if GranolaNoteID.isWellFormed(s) || GranolaNoteID.isUUID(s) { return GranolaNoteID.shape(s) }
            let prefix = s.split(separator: "_", maxSplits: 1).first.map(String.init) ?? ""
            let named = prefix.count < s.count && prefix.allSatisfy { $0.isLowercase && $0.isLetter }
            return (named ? prefix + "_" : "id") + "…(\(s.count))"
        }.joined(separator: "/")
        var message = ""
        if let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            for key in ["message", "error", "detail"] {
                if let text = json[key] as? String { message = text; break }
                if let nested = json[key] as? [String: Any], let text = nested["message"] as? String { message = text; break }
            }
        }
        if message.isEmpty { message = String(decoding: body.prefix(400), as: UTF8.self) }
        message = message.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return "HTTP \(status) on \(shape)" + (message.isEmpty ? "" : ": " + String(message.prefix(200)))
    }

    let apiKey: String
    var baseURL: URL = GranolaClient.baseURL
    var session: URLSession = .shared
    /// Waits between retries; injectable so tests don't sleep.
    var sleep: @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    var maxRetries = 4

    func folders() async throws -> [GranolaFolder] {
        struct Response: Decodable {
            var folders: [GranolaFolder]
            var hasMore: Bool?
            var cursor: String?
        }
        var all: [GranolaFolder] = []
        var seenIDs = Set<String>()
        var pagination = Pagination()
        while true {
            let page = try await get(Response.self, path: "folders", query: pagination.query)
            all += page.folders.filter { seenIDs.insert($0.id).inserted }
            guard try pagination.advance(hasMore: page.hasMore, cursor: page.cursor) else { return all }
        }
    }

    /// One page of notes. Returns the next cursor, or nil when there are no more.
    func notes(createdAfter: Date?, cursor: String?, folderID: String? = nil) async throws -> (notes: [GranolaNoteSummary], cursor: String?) {
        struct Response: Decodable { var notes: [GranolaNoteSummary]?; var hasMore: Bool?; var cursor: String? }
        var query: [URLQueryItem] = []
        if let createdAfter { query.append(URLQueryItem(name: "created_after", value: ISO8601DateFormatter().string(from: createdAfter))) }
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        if let folderID, !folderID.isEmpty {
            query.append(URLQueryItem(name: "folder_id", value: folderID))
            query.append(URLQueryItem(name: "page_size", value: "30"))
        }
        let r = try await get(Response.self, path: "notes", query: query)
        if r.hasMore == true {
            guard let cursor = r.cursor, !cursor.isEmpty else { throw GranolaError.badResponse }
            return (r.notes ?? [], cursor)
        }
        return (r.notes ?? [], nil)
    }

    /// Detail WITHOUT the transcript: the folder-membership check is made on this.
    func note(_ id: String) async throws -> GranolaNoteDetail {
        try await get(GranolaNoteDetail.self, path: "notes/\(id)")
    }

    /// Only ever called for a note that passed the allow-list.
    func transcript(_ id: String) async throws -> [GranolaTranscriptEntry] {
        struct Response: Decodable {
            var transcript: [GranolaTranscriptEntry]
            var hasMore: Bool?
            var cursor: String?
        }
        var all: [GranolaTranscriptEntry] = []
        var pagination = Pagination()
        while true {
            let page = try await get(Response.self, path: "notes/\(id)/transcript", query: pagination.query)
            all += page.transcript // Repeated words are legitimate speech; preserve every entry.
            guard try pagination.advance(hasMore: page.hasMore, cursor: page.cursor) else { return all }
        }
    }

    /// `POST /notes/search` in one folder between inclusive meeting-time bounds; `keywords` narrows
    /// it (all tokens of one entry must match a title or shared summary). At most three pages of
    /// 30: a resolution attempt, never a full listing.
    func searchNotes(folderID: String, from: Date, to: Date, keywords: [String]?) async throws -> [GranolaNoteSummary] {
        struct Body: Encodable {
            var keywords: [String]?
            var folderID: String
            var fromDate: String
            var toDate: String
            var pageSize = 30
            var cursor: String?
            enum CodingKeys: String, CodingKey {
                case keywords, cursor, folderID = "folder_id", fromDate = "from_date", toDate = "to_date", pageSize = "page_size"
            }
        }
        struct Response: Decodable { var notes: [GranolaNoteSummary]?; var hasMore: Bool?; var cursor: String? }
        let iso = ISO8601DateFormatter()
        var body = Body(keywords: keywords, folderID: folderID, fromDate: iso.string(from: from), toDate: iso.string(from: to))
        var found: [GranolaNoteSummary] = []
        var pagination = Pagination()
        for _ in 0..<3 {
            body.cursor = pagination.cursor
            let page = try await send(Response.self, path: "notes/search", method: "POST", body: JSONEncoder().encode(body))
            found += page.notes ?? []
            guard try pagination.advance(hasMore: page.hasMore, cursor: page.cursor) else { break }
        }
        return found
    }

    /// Follow opaque cursors and fail closed rather than import a partial result or loop forever.
    private struct Pagination {
        var cursor: String?
        private var seen = Set<String>()

        var query: [URLQueryItem] { cursor.map { [URLQueryItem(name: "cursor", value: $0)] } ?? [] }

        mutating func advance(hasMore: Bool?, cursor: String?) throws -> Bool {
            guard hasMore == true else { return false }
            guard let cursor, !cursor.isEmpty, seen.insert(cursor).inserted else { throw GranolaError.badResponse }
            self.cursor = cursor
            return true
        }
    }

    // MARK: Transport

    private func get<T: Decodable>(_ type: T.Type, path: String, query: [URLQueryItem] = []) async throws -> T {
        try await send(type, path: path, query: query)
    }

    /// Every request's one failure path: 401/403 unauthorized, 429 retried with backoff, any other
    /// status logged through `failureDescription` and thrown as `.http`.
    private func send<T: Decodable>(_ type: T.Type, path: String, query: [URLQueryItem] = [],
                                    method: String = "GET", body: Data? = nil) async throws -> T {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        request.timeoutInterval = 30

        var attempt = 0
        while true {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw GranolaError.badResponse }
            switch http.statusCode {
            case 200..<300:
                do { return try JSONDecoder().decode(T.self, from: data) } catch { throw GranolaError.badResponse }
            case 401, 403:
                throw GranolaError.unauthorized
            case 429:
                guard attempt < maxRetries else { throw GranolaError.rateLimited }
                let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
                await sleep(retryAfter ?? pow(2, Double(attempt)))
                attempt += 1
            default:
                let description = Self.failureDescription(status: http.statusCode, path: path, body: data)
                Self.log.error("Granola request failed: \(description, privacy: .public)")
                throw GranolaError.http(http.statusCode)
            }
        }
    }
}
