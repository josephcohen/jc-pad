import Foundation

enum DatingIntakeError: LocalizedError {
    case origin, transport, authentication, conflict, response, size, storage, sourceText
    var errorDescription: String? {
        switch self {
        case .origin: "Enter the HTTPS origin of Personal OS, without a path, password or query."
        case .transport: "Could not reach Personal OS. Check the connection and try Sync Now."
        case .authentication: "Pair again in Personal OS, or check whether this source is paused."
        case .conflict: "Personal OS needs this source refreshed. Pair again if another Mac replaced this connection."
        case .response: "Personal OS returned an unexpected acknowledgment. Sync progress was not advanced."
        case .size: "A selected note is too large to export. No text was truncated."
        case .storage: "Could not save Dating connection settings. Sync has stopped."
        case .sourceText: "A selected note contains an unsupported null character. No text was changed or truncated."
        }
    }
}

struct DatingEnvelope: Encodable, Sendable {
    let version = 1
    let externalId: String
    let documentVersion: Int
    let revision: String
    let segmentIndex: Int
    let segmentCount: Int
    let text: String
    let title: String

    enum CodingKeys: String, CodingKey {
        case version, externalId, documentVersion, revision, segmentIndex, segmentCount, text, title
        case occurredAt, url, identities, evidenceFamily
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(externalId, forKey: .externalId)
        try c.encode(documentVersion, forKey: .documentVersion)
        try c.encode(revision, forKey: .revision)
        try c.encode(segmentIndex, forKey: .segmentIndex)
        try c.encode(segmentCount, forKey: .segmentCount)
        try c.encode(text, forKey: .text)
        try c.encode(title, forKey: .title)
        try c.encodeNil(forKey: .occurredAt)
        try c.encodeNil(forKey: .url)
        try c.encode([String](), forKey: .identities)
        try c.encodeNil(forKey: .evidenceFamily)
    }

    /// Scalar boundaries preserve the exact UTF-8 digest, including decomposed Unicode and CRLF.
    static func segments(_ text: String) throws -> [String] {
        guard !text.contains("\0") else { throw DatingIntakeError.sourceText }
        var result: [String] = [], current = "", units = 0
        for scalar in text.unicodeScalars {
            let count = scalar.value > 0xffff ? 2 : 1
            if units + count > 12_000 {
                result.append(current); current = ""; units = 0
                guard result.count < 128 else { throw DatingIntakeError.size }
            }
            current.unicodeScalars.append(scalar); units += count
        }
        result.append(current)
        return result
    }

    static func boundedTitle(_ title: String) -> String {
        var result = "", units = 0
        for scalar in title.unicodeScalars {
            let count = scalar.value > 0xffff ? 2 : 1
            if units + count > 200 { break }
            result.unicodeScalars.append(scalar); units += count
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Journal" : result
    }
}

struct DatingManifest: Codable, Equatable, Sendable {
    struct Document: Codable, Equatable, Sendable {
        let externalId: String
        let documentVersion: Int
        let revision: String
    }
    var version = 1
    let generation: Int
    let complete: Bool
    let documents: [Document]
    let unavailableIds: [String]
}

struct DatingPairReply: Decodable, Sendable { let token: String; let stateId: String }
struct DatingRecordReply: Decodable, Sendable {
    let accepted: Bool
    let externalId: String
    let revision: String
    let segmentIndex: Int
    let documentVersion: Int
    let complete: Bool
    func matches(_ record: DatingEnvelope) -> Bool {
        accepted && externalId == record.externalId && revision == record.revision &&
        segmentIndex == record.segmentIndex && documentVersion == record.documentVersion
    }
}
struct DatingManifestReply: Decodable, Sendable { let accepted: Bool; let generation: Int; let complete: Bool }
struct DatingSourceStatus: Decodable, Sendable {
    let enabled: Bool
    let status: String
    let lastSuccessAt: String?
    let backlog: Int
    let error: String?
}

protocol DatingIntakeTransport: Sendable {
    func pair(code: String, scope: String) async throws -> DatingPairReply
    func record(_ record: DatingEnvelope, token: String) async throws -> DatingRecordReply
    func manifest(_ manifest: DatingManifest, token: String) async throws -> DatingManifestReply
    func status(token: String) async throws -> DatingSourceStatus
}

/// Refuse every redirect before URLSession can forward a credential or journal body.
final class DatingNoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

final class DatingIntakeClient: DatingIntakeTransport, @unchecked Sendable {
    let origin: URL
    private let session: URLSession

    static func validatedOrigin(_ value: String) throws -> URL {
        guard let c = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              c.scheme?.lowercased() == "https", let host = c.host, !host.isEmpty,
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
              c.path.isEmpty || c.path == "/", let url = c.url else { throw DatingIntakeError.origin }
        return url
    }

    init(origin: String, configuration: URLSessionConfiguration = .ephemeral) throws {
        self.origin = try Self.validatedOrigin(origin)
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 45
        session = URLSession(configuration: configuration, delegate: DatingNoRedirects(), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }

    func pair(code: String, scope: String) async throws -> DatingPairReply {
        struct Pair: Encodable { let code: String; let scope: String }
        return try await send("pair", body: JSONEncoder().encode(Pair(code: code, scope: scope)), token: nil)
    }
    func record(_ record: DatingEnvelope, token: String) async throws -> DatingRecordReply {
        try await send("records", body: JSONEncoder().encode(record), token: token)
    }
    func manifest(_ manifest: DatingManifest, token: String) async throws -> DatingManifestReply {
        try await send("manifest", body: JSONEncoder().encode(manifest), token: token)
    }
    func status(token: String) async throws -> DatingSourceStatus { try await send("status", body: nil, token: token) }

    private func send<T: Decodable>(_ endpoint: String, body: Data?, token: String?) async throws -> T {
        guard (body?.count ?? 0) <= (endpoint == "manifest" ? 2_097_152 : 65_536) else { throw DatingIntakeError.size }
        let url = origin.appendingPathComponent("api/dating/intake/" + endpoint)
        var request = URLRequest(url: url)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch { try Task.checkCancellation(); throw DatingIntakeError.transport }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.url == url else { throw DatingIntakeError.response }
        switch http.statusCode {
        case 200..<300: break
        case 401, 403: throw DatingIntakeError.authentication
        case 409: throw DatingIntakeError.conflict
        default: throw DatingIntakeError.transport
        }
        guard data.count <= 65_536, let decoded = try? JSONDecoder().decode(T.self, from: data) else { throw DatingIntakeError.response }
        return decoded
    }
}
