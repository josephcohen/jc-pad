import Foundation
import OSLog

/// Replaceable transport; corpus and evidence logic do not depend on a provider.
typealias AIRequest = (_ system: String, _ input: String) async throws -> String
/// A transport that can also ask the provider to enforce a JSON schema (nil: free text).
typealias AIStructuredRequest = (_ system: String, _ input: String, _ schema: [String: Any]?) async throws -> String

enum LibraryAIError: LocalizedError, Equatable {
    case noKey, http(Int), invalidResponse, ungrounded
    /// A streamed reply failed mid-way; the value is the provider's error type (e.g. `overloaded_error`).
    case stream(String)
    /// A streamed reply ended for a reason that leaves it unusable (`max_tokens`, `refusal`).
    case stopped(String)
    var errorDescription: String? { message(for: .anthropic) }

    /// What the person reads: plain words naming whose model it was (Live may use a Google one),
    /// and what to do next; never a status code.
    func message(for provider: AIProvider) -> String {
        let ai = provider == .google ? "Gemini" : "Claude"
        switch self {
        case .noKey: return provider == .google ? "Add your Google AI key in Settings." : "Add your Claude key in Settings."
        case .http(401), .http(403): return "\(ai) didn't accept your key. Check it in Settings."
        case .http(429): return "\(ai) is at its limit for now. Try again in a minute."
        case .http: return "\(ai) couldn't answer just now. Your note is unchanged."
        case .invalidResponse: return "\(ai)'s reply couldn't be read. Try again."
        case .ungrounded: return "\(ai)'s answer didn't quote your notes. Try a more specific question."
        case .stream(let type):
            return type == "overloaded_error" ? "\(ai) is busy. Try again in a moment." : "\(ai)'s reply was interrupted. Try again."
        case .stopped(let reason):
            return reason == "refusal" ? "\(ai) declined to answer this." : "\(ai)'s reply reached its length limit and was cut short."
        }
    }
    /// The reply arrived but could not be used; retrying or skipping that step is safe.
    var isUnusableReply: Bool {
        switch self {
        case .invalidResponse, .ungrounded: true
        case .noKey, .http, .stream, .stopped: false
        }
    }
    /// A stable code for logs (never contains provider or note text).
    var code: String {
        switch self {
        case .noKey: "noKey"
        case .http(let status): "http\(status)"
        case .invalidResponse: "invalidResponse"
        case .ungrounded: "ungrounded"
        case .stream(let type): "stream:\(type)"
        case .stopped(let reason): "stop:\(reason)"
        }
    }
}

struct AIClient {
    enum RequestMode {
        case standard
        case streamingExtendedThinking

        var streams: Bool { self == .streamingExtendedThinking }
        var usesExtendedThinking: Bool { self == .streamingExtendedThinking }
    }

    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "ai-request")
    static let defaultModel = AIModels.standard.reading
    var apiKey: String
    var model: String = defaultModel
    var session: URLSession = .shared
    /// Overloaded or rate-limited replies are retried: attempts in total, and the waits
    /// used when the reply has no `Retry-After` header (which is honored up to `maxRetryAfter`).
    static let retriedStatuses: Set<Int> = [429, 503, 529]
    var maxAttempts = 3
    var backoff: [TimeInterval] = [2, 6]
    /// Extra fraction (0–0.25) added to a default backoff wait, so concurrent batches do not retry in step.
    var jitter: @Sendable () -> Double = { Double.random(in: 0...0.25) }
    static let maxRetryAfter: TimeInterval = 30
    /// Waits between attempts; throws on cancellation. Injectable so tests don't sleep.
    var sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }

    func generate(system: String, input: String, outputSchema: [String: Any]? = nil) async throws -> String {
        var body: [String: Any] = [
            "model": model, "max_tokens": 8192, "system": system,
            "messages": [["role": "user", "content": input]]
        ]
        if let outputSchema {
            body["output_config"] = ["format": ["type": "json_schema", "schema": outputSchema]]
        }
        return try await perform(messagesRequest(body), inputCount: input.count)
    }

    func generateVision(system: String, input: String, images: [AIImage], outputSchema: [String: Any]? = nil) async throws -> String {
        try await perform(makeVisionRequest(system: system, input: input, images: images, outputSchema: outputSchema),
                          inputCount: input.count)
    }

    func makeVisionRequest(system: String, input: String, images: [AIImage], outputSchema: [String: Any]? = nil,
                           mode: RequestMode = .standard) throws -> URLRequest {
        var content: [[String: Any]] = [[
            "type": "text", "text": input, "cache_control": ["type": "ephemeral"]
        ]]
        content += images.map { image in
            ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": image.png.base64EncodedString()]]
        }
        var body: [String: Any] = [
            "model": model, "max_tokens": mode.usesExtendedThinking ? 24_000 : 8192, "system": system,
            "messages": [["role": "user", "content": content]]
        ]
        if mode.streams { body["stream"] = true }
        if mode.usesExtendedThinking { body["thinking"] = ["type": "enabled", "budget_tokens": 10_000] }
        if let outputSchema {
            body["output_config"] = ["format": ["type": "json_schema", "schema": outputSchema]]
        }
        return try messagesRequest(body)
    }

    private func perform(_ request: URLRequest, inputCount: Int) async throws -> String {
        let started = Date()
        Self.log.notice("Claude request started: \(inputCount, privacy: .public) input characters.")
        defer { Self.log.notice("Claude request ended after \(Date().timeIntervalSince(started), privacy: .public) seconds.") }
        var attempt = 1
        var (data, http) = try await send(request)
        while let wait = retryWait(after: http, attempt: attempt) {
            try await sleep(wait)
            try Task.checkCancellation()
            attempt += 1
            (data, http) = try await send(request)
        }
        guard http.statusCode == 200 else {
            if attempt > 1 { Self.log.error("Claude gave up after \(attempt, privacy: .public) attempts: HTTP \(http.statusCode, privacy: .public).") }
            throw LibraryAIError.http(http.statusCode)
        }
        struct Response: Decodable {
            struct Block: Decodable { let type: String; let text: String? }
            let content: [Block]
            let stop_reason: String?
        }
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        guard decoded.stop_reason != "max_tokens" else {
            Self.log.error("Claude response rejected: output token limit reached.")
            throw LibraryAIError.invalidResponse
        }
        let text = decoded.content.filter { $0.type == "text" }.compactMap(\.text).joined(separator: "\n")
        guard !text.isEmpty else {
            Self.log.error("Claude response rejected: no text blocks.")
            throw LibraryAIError.invalidResponse
        }
        return text
    }

    /// A Messages API request with the shared headers and timeout.
    func messagesRequest(_ body: [String: Any]) throws -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }
    /// The wait before retrying `attempt`'s reply, or nil when that reply is final (not an
    /// overloaded/rate-limited status, or no attempts left). Shared by `generate` and `stream`.
    func retryWait(after http: HTTPURLResponse, attempt: Int) -> TimeInterval? {
        guard Self.retriedStatuses.contains(http.statusCode), attempt < maxAttempts else { return nil }
        let wait = Self.retryAfter(http) ?? backoff[min(attempt - 1, backoff.count - 1)] * (1 + min(max(jitter(), 0), 0.25))
        Self.log.notice("Claude attempt \(attempt, privacy: .public) returned HTTP \(http.statusCode, privacy: .public); retrying after \(wait, privacy: .public) seconds.")
        return wait
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw LibraryAIError.invalidResponse }
        Self.log.notice("Claude response HTTP \(http.statusCode, privacy: .public).")
        return (data, http)
    }
    /// `Retry-After` in seconds, capped; nil when absent or not a number (HTTP dates fall back to backoff).
    static func retryAfter(_ http: HTTPURLResponse) -> TimeInterval? {
        guard let raw = http.value(forHTTPHeaderField: "Retry-After"),
              let seconds = TimeInterval(raw.trimmingCharacters(in: .whitespaces)), seconds >= 0 else { return nil }
        return min(seconds, maxRetryAfter)
    }
}
