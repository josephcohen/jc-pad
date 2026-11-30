import Foundation
import OSLog

enum PersonalOSCaptureError: LocalizedError, Equatable {
    case origin, noToken, empty, tooLong, token, transport, status(Int), response
    var errorDescription: String? {
        switch self {
        case .origin: "Enter the HTTPS origin of Personal OS, without a path, password or query."
        case .noToken: "Save a capture token in Settings first."
        case .empty: "Select text, or put the caret in a paragraph, to send."
        case .tooLong: "That text is too long to send (12,000 characters at most)."
        case .token: "Personal OS rejected the capture token."
        case .transport: "Could not reach Personal OS. Check the connection and try again."
        case .status(let code): "Personal OS returned \(code)."
        case .response: "Personal OS returned an unexpected reply."
        }
    }
}

struct PersonalOSCaptureReply: Decodable, Sendable {
    let ok: Bool
    let type: String
}

protocol PersonalOSCaptureTransport: Sendable {
    /// `POST /api/capture/smart/auto`: Personal OS classifies and files the text.
    func capture(text: String, url: String?, token: String) async throws -> PersonalOSCaptureReply
    /// `GET /api/capture/call-sheet`: an authenticated check that writes nothing.
    func check(token: String) async throws
}

/// Bearer-token smart capture. Same hardening as `DatingIntakeClient`: a validated HTTPS
/// origin, an ephemeral session with no cookies, cache or credentials, and no redirects.
final class PersonalOSCaptureClient: PersonalOSCaptureTransport, @unchecked Sendable {
    static let maxCharacters = 12_000
    static let log = Logger(subsystem: "com.eddie.ecpad", category: "personal-os-capture")
    let origin: URL
    private let session: URLSession

    init(origin: String, configuration: URLSessionConfiguration = .ephemeral) throws {
        do { self.origin = try DatingIntakeClient.validatedOrigin(origin) }
        catch { throw PersonalOSCaptureError.origin }
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 60
        session = URLSession(configuration: configuration, delegate: DatingNoRedirects(), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }

    func capture(text: String, url: String?, token: String) async throws -> PersonalOSCaptureReply {
        struct Body: Encodable {
            let text: String
            let url: String?
            enum CodingKeys: String, CodingKey { case text, url }
            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encode(text, forKey: .text)
                try c.encodeIfPresent(url, forKey: .url)
            }
        }
        Self.log.info("capture: \(text.count, privacy: .public) characters")
        let data = try await send("api/capture/smart/auto", body: JSONEncoder().encode(Body(text: text, url: url)), token: token)
        guard data.count <= 65_536, let reply = try? JSONDecoder().decode(PersonalOSCaptureReply.self, from: data),
              reply.ok, !reply.type.isEmpty else { throw PersonalOSCaptureError.response }
        return reply
    }

    func check(token: String) async throws {
        _ = try await send("api/capture/call-sheet", body: nil, token: token)
    }

    /// One bearer request to `path` (GET without a body), with `query` items when given. Logs the
    /// status code only, to `log`; with a `kind` (an endpoint whose validation messages are fixed
    /// phrases that never quote the request), a 4xx also logs which request failed and the server's
    /// `error`, cut to 120 characters.
    func send(_ path: String, body: Data?, token: String, query: [URLQueryItem] = [],
              log: Logger = PersonalOSCaptureClient.log, kind: String? = nil) async throws -> Data {
        var url = origin.appendingPathComponent(path)
        if !query.isEmpty {
            guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw PersonalOSCaptureError.origin }
            components.queryItems = query
            guard let withQuery = components.url else { throw PersonalOSCaptureError.origin }
            url = withQuery
        }
        var request = URLRequest(url: url)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.httpBody = body
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch { try Task.checkCancellation(); log.error("transport failure"); throw PersonalOSCaptureError.transport }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.url == url else { throw PersonalOSCaptureError.response }
        log.info("status \(http.statusCode, privacy: .public)")
        if let kind, (400..<500).contains(http.statusCode) {
            let reason = Self.serverError(data)
            log.error("\(path, privacy: .public) \(kind, privacy: .public) refused: status \(http.statusCode, privacy: .public): \(reason, privacy: .public)")
        }
        switch http.statusCode {
        case 200..<300: return data
        case 401, 403: throw PersonalOSCaptureError.token
        default: throw PersonalOSCaptureError.status(http.statusCode)
        }
    }

    /// A reply's `{"error": "…"}` as one line of at most 120 characters, else "no message".
    static func serverError(_ data: Data) -> String {
        struct Reply: Decodable { let error: String }
        guard data.count <= 65_536, let message = try? JSONDecoder().decode(Reply.self, from: data).error else { return "no message" }
        let line = String(String.UnicodeScalarView(message.unicodeScalars.map {
            [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) ? " " : $0
        })).trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? "no message" : String(line.prefix(120))
    }
}
