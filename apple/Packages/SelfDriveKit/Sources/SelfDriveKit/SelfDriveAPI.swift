// The feedback endpoints of the Personal OS backend (docs/backend-api.md, "Feedback"):
//   GET  <base>/api/feedback                  the list, newest first, with tasks
//   POST <base>/api/feedback                  a new item (text, platform, appVersion, replyTo?, mediaPath?)
//   POST <base>/api/feedback/<id>/status      the owner sets planned | wont_do | new
//   POST <base>/api/feedback/media            a signed upload URL for a recording
//   PUT  <uploadUrl>                          the MP4 itself (no app key: the URL is signed)
// Every request to <base> carries `Authorization: Bearer <app key>`. Requests are built by pure
// functions (SelfDriveRequest) and sent through a small protocol (SelfDriveHTTP), so both are
// testable without a network.
import Foundation

/// Where requests go and the key that opens them.
public struct SelfDriveEndpoint: Equatable, Sendable {
    public let base: URL
    public let appKey: String

    public init(base: URL, appKey: String) {
        self.base = base
        self.appKey = appKey
    }

    /// An HTTPS URL with a host and an optional path (the backend lives at
    /// `https://<ref>.supabase.co/functions/v1/pos`), and no user, password, query or fragment.
    public static func validatedBase(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let c = URLComponents(string: trimmed),
              c.scheme?.lowercased() == "https", let host = c.host, !host.isEmpty,
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
              let url = c.url else { return nil }
        return url
    }
}

/// A new feedback item. `replyTo` answers the agent's question on that item; `mediaPath` is a
/// recording uploaded with `POST /api/feedback/media` first.
public struct NewFeedback: Encodable, Equatable, Sendable {
    public static let maxText = 5000
    public static let maxVersion = 40

    public let text: String
    public let platform: String
    public let appVersion: String
    public let replyTo: String?
    public let mediaPath: String?

    /// Trims the text and keeps it and the version within the backend's limits.
    public init(text: String, platform: String, appVersion: String, replyTo: String? = nil, mediaPath: String? = nil) {
        self.text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxText))
        self.platform = platform
        self.appVersion = String(appVersion.prefix(Self.maxVersion))
        self.replyTo = replyTo
        self.mediaPath = mediaPath
    }

    private enum CodingKeys: String, CodingKey { case text, platform, appVersion, replyTo, mediaPath }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(text, forKey: .text)
        try c.encode(platform, forKey: .platform)
        try c.encode(appVersion, forKey: .appVersion)
        try c.encodeIfPresent(replyTo, forKey: .replyTo)
        try c.encodeIfPresent(mediaPath, forKey: .mediaPath)
    }
}

/// `{"path": "<uuid>.mp4", "uploadUrl": "<signed URL>", "token": "<upload token>"}`.
public struct MediaUpload: Decodable, Equatable, Sendable {
    public let path: String
    public let uploadUrl: String
    public let token: String?

    public init(path: String, uploadUrl: String, token: String? = nil) {
        self.path = path
        self.uploadUrl = uploadUrl
        self.token = token
    }
}

public enum SelfDriveError: Error, Equatable, Sendable {
    /// No app key or no backend address on this device.
    case notConfigured(SelfDriveSetupProblem)
    /// 401 or 403: the app key was refused.
    case unauthorized
    /// 429: too much feedback today.
    case rateLimited
    case status(Int)
    /// The request never got an answer.
    case transport
    /// An answer that was not what the contract says.
    case badResponse
    /// An id that is not a UUID (never put into a path).
    case invalidID
    /// Over the backend's 200 MB limit for a recording.
    case videoTooLarge

    /// A line for the person.
    public var message: String {
        switch self {
        case .notConfigured(let problem): return problem.message
        case .unauthorized: return "Personal OS refused the app key. Check it in Settings \u{203A} Personal OS."
        case .rateLimited: return "That's a lot of feedback for one day. Try again tomorrow."
        case .status(let code): return "Personal OS returned \(code). Try again in a moment."
        case .transport: return "Couldn't reach Personal OS. Check your connection and try again."
        case .badResponse: return "Personal OS sent an answer JC Pad doesn't understand."
        case .invalidID: return "That item can't be changed from here."
        case .videoTooLarge: return "The recording is too large to send (200 MB at most). Record a shorter one."
        }
    }
}

public enum SelfDriveRequest {
    public static let maxVideoBytes = 200 * 1024 * 1024

    /// `base` + `path`, whether or not `base` ends in a slash.
    public static func url(_ base: URL, _ path: String) -> URL {
        base.appending(path: path)
    }

    public static func listFeedback(_ endpoint: SelfDriveEndpoint) -> URLRequest {
        request(endpoint, "api/feedback", method: "GET", body: nil)
    }

    public static func createFeedback(_ endpoint: SelfDriveEndpoint, _ new: NewFeedback) throws -> URLRequest {
        if let replyTo = new.replyTo, !isID(replyTo) { throw SelfDriveError.invalidID }
        return request(endpoint, "api/feedback", method: "POST", body: try SelfDriveJSON.encoder().encode(new))
    }

    public static func setStatus(_ endpoint: SelfDriveEndpoint, id: String, status: FeedbackStatusChange,
                                 resolution: String? = nil) throws -> URLRequest {
        guard isID(id) else { throw SelfDriveError.invalidID }
        struct Body: Encodable {
            let status: String
            let resolution: String?
            enum CodingKeys: String, CodingKey { case status, resolution }
            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encode(status, forKey: .status)
                try c.encodeIfPresent(resolution, forKey: .resolution)
            }
        }
        let body = try SelfDriveJSON.encoder().encode(Body(status: status.rawValue, resolution: resolution))
        return request(endpoint, "api/feedback/\(id.lowercased())/status", method: "POST", body: body)
    }

    /// Asks for a signed upload URL. The body is an empty JSON object, so a server that parses
    /// every POST body as JSON still can.
    public static func createMediaUpload(_ endpoint: SelfDriveEndpoint) -> URLRequest {
        request(endpoint, "api/feedback/media", method: "POST", body: Data("{}".utf8))
    }

    /// The PUT of the MP4 to the signed URL. No Authorization header: the URL carries its own
    /// token, and the app key never goes anywhere but the backend's own endpoints.
    public static func uploadMedia(to url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 300)
        request.httpMethod = "PUT"
        request.setValue("video/mp4", forHTTPHeaderField: "Content-Type")
        return request
    }

    /// The signed upload URL from `POST /api/feedback/media`, resolved against `base` when it is
    /// relative; nil unless it is HTTPS.
    public static func signedUploadURL(_ text: String, base: URL) -> URL? {
        guard let url = URL(string: text, relativeTo: base)?.absoluteURL,
              url.scheme?.lowercased() == "https", url.host?.isEmpty == false else { return nil }
        return url
    }

    /// A lowercase or uppercase UUID with dashes.
    public static func isID(_ text: String) -> Bool {
        UUID(uuidString: text) != nil
    }

    private static func request(_ endpoint: SelfDriveEndpoint, _ path: String, method: String, body: Data?) -> URLRequest {
        var request = URLRequest(url: url(endpoint.base, path), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = method
        request.setValue("Bearer " + endpoint.appKey, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }
}

/// Sends a request and returns the body and status code. Throws only when there was no answer.
public protocol SelfDriveHTTP: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, Int)
    func upload(_ request: URLRequest, fromFile file: URL) async throws -> (Data, Int)
}

/// URLSession with an ephemeral configuration: no cookies, no credential store, no cache, and
/// redirects refused (a redirect would carry the app key elsewhere).
public final class URLSessionHTTP: SelfDriveHTTP, @unchecked Sendable {
    public static let shared = URLSessionHTTP()

    private let session: URLSession

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 600
        session = URLSession(configuration: configuration, delegate: SelfDriveNoRedirects(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    public func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SelfDriveError.badResponse }
        return (data, http.statusCode)
    }

    public func upload(_ request: URLRequest, fromFile file: URL) async throws -> (Data, Int) {
        let (data, response) = try await session.upload(for: request, fromFile: file)
        guard let http = response as? HTTPURLResponse else { throw SelfDriveError.badResponse }
        return (data, http.statusCode)
    }
}

final class SelfDriveNoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

/// What the session needs from the backend. `SelfDriveClient` is the real one; tests use fakes.
public protocol SelfDriveBackend: Sendable {
    func listFeedback() async throws -> [FeedbackItem]
    /// Returns the new item's id.
    @discardableResult
    func createFeedback(_ new: NewFeedback) async throws -> String
    func setStatus(id: String, to status: FeedbackStatusChange, resolution: String?) async throws
    /// Uploads an MP4 and returns its `mediaPath` for `createFeedback`.
    func uploadVideo(at file: URL) async throws -> String
}

public struct SelfDriveClient: SelfDriveBackend {
    public let endpoint: SelfDriveEndpoint
    public let http: any SelfDriveHTTP

    public init(endpoint: SelfDriveEndpoint, http: any SelfDriveHTTP = URLSessionHTTP.shared) {
        self.endpoint = endpoint
        self.http = http
    }

    public func listFeedback() async throws -> [FeedbackItem] {
        let data = try await call(SelfDriveRequest.listFeedback(endpoint))
        do { return try SelfDriveJSON.decoder().decode(FeedbackList.self, from: data).items }
        catch { throw SelfDriveError.badResponse }
    }

    @discardableResult
    public func createFeedback(_ new: NewFeedback) async throws -> String {
        struct Created: Decodable { let id: String }
        let data = try await call(try SelfDriveRequest.createFeedback(endpoint, new))
        guard let created = try? SelfDriveJSON.decoder().decode(Created.self, from: data) else { throw SelfDriveError.badResponse }
        return created.id
    }

    public func setStatus(id: String, to status: FeedbackStatusChange, resolution: String? = nil) async throws {
        _ = try await call(try SelfDriveRequest.setStatus(endpoint, id: id, status: status, resolution: resolution))
    }

    public func uploadVideo(at file: URL) async throws -> String {
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= SelfDriveRequest.maxVideoBytes else { throw SelfDriveError.videoTooLarge }
        let data = try await call(SelfDriveRequest.createMediaUpload(endpoint))
        guard let upload = try? SelfDriveJSON.decoder().decode(MediaUpload.self, from: data), !upload.path.isEmpty,
              let target = SelfDriveRequest.signedUploadURL(upload.uploadUrl, base: endpoint.base) else {
            throw SelfDriveError.badResponse
        }
        let reply: (Data, Int)
        do { reply = try await http.upload(SelfDriveRequest.uploadMedia(to: target), fromFile: file) }
        catch { try Task.checkCancellation(); throw SelfDriveError.transport }
        guard (200..<300).contains(reply.1) else { throw SelfDriveError.status(reply.1) }
        return upload.path
    }

    /// Sends `request` and returns the body of a 2xx; maps every other outcome to SelfDriveError.
    private func call(_ request: URLRequest) async throws -> Data {
        let data: Data, status: Int
        do { (data, status) = try await http.send(request) }
        catch let error as SelfDriveError { throw error }
        catch { try Task.checkCancellation(); throw SelfDriveError.transport }
        return try Self.check(data: data, status: status)
    }

    static func check(data: Data, status: Int) throws -> Data {
        switch status {
        case 200..<300: return data
        case 401, 403: throw SelfDriveError.unauthorized
        case 429: throw SelfDriveError.rateLimited
        default: throw SelfDriveError.status(status)
        }
    }
}
