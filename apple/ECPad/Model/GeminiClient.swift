import Foundation

/// Gemini's documented Generate Content transport. Requests use
/// the writer's Keychain key in a header; neither the key nor note text is logged.
struct GeminiClient {
    static let model = "gemini-4-argon"

    var apiKey: String
    var model: String = Self.model
    var session: URLSession = .shared

    private func endpoint(streaming: Bool) -> URL {
        let method = streaming ? "streamGenerateContent?alt=sse" : "generateContent"
        return URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):\(method)")!
    }

    func stream(_ input: LiveRequest) -> AsyncThrowingStream<String, Error> {
        stream(request: { try makeRequest(input) })
    }

    func stream(system: String, messages: [ChatMessage], maxTokens: Int = 8192) -> AsyncThrowingStream<String, Error> {
        stream(request: { try makeRequest(system: system, messages: messages, maxTokens: maxTokens, streaming: true) })
    }

    private func stream(request makeRequest: @escaping () throws -> URLRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try makeRequest()
                    let (bytes, response) = try await session.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else { throw LibraryAIError.invalidResponse }
                    guard (200..<300).contains(http.statusCode) else { throw LibraryAIError.http(http.statusCode) }
                    var eventLines: [String] = []
                    var line: [UInt8] = []
                    var stopped = false
                    for try await byte in bytes {
                        guard byte == UInt8(ascii: "\n") else { line.append(byte); continue }
                        let string = String(decoding: line, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
                        line.removeAll(keepingCapacity: true)
                        if string.isEmpty {
                            if let event = try Self.interpret(eventLines) {
                                event.text.forEach { continuation.yield($0) }
                                if let reason = event.finishReason {
                                    guard reason == "STOP" else { throw LibraryAIError.stopped(reason.lowercased()) }
                                    stopped = true
                                }
                            }
                            eventLines.removeAll(keepingCapacity: true)
                        } else if string.hasPrefix("data:") {
                            eventLines.append(String(string.dropFirst(5)).trimmingCharacters(in: .whitespaces))
                        }
                    }
                    if !eventLines.isEmpty, let event = try Self.interpret(eventLines) {
                        event.text.forEach { continuation.yield($0) }
                        if let reason = event.finishReason {
                            guard reason == "STOP" else { throw LibraryAIError.stopped(reason.lowercased()) }
                            stopped = true
                        }
                    }
                    try Task.checkCancellation()
                    guard stopped else { throw LibraryAIError.invalidResponse }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func makeRequest(_ input: LiveRequest) throws -> URLRequest {
        try request(system: input.systemBlocks.joined(separator: "\n\n"),
                    contents: [["role": "user", "parts": [["text": input.message]]]],
                    maxTokens: LiveVersionEngine.maxTokens, schema: nil, streaming: true)
    }

    func makeRequest(system: String, messages: [ChatMessage], maxTokens: Int, streaming: Bool) throws -> URLRequest {
        guard let turns = AIClient.apiMessages(messages) else { throw LibraryAIError.invalidResponse }
        let contents: [[String: Any]] = turns.map {
            ["role": $0["role"] == "assistant" ? "model" : "user", "parts": [["text": $0["content"] ?? ""]]]
        }
        return try request(system: system, contents: contents, maxTokens: maxTokens, schema: nil, streaming: streaming)
    }

    func generate(system: String, input: String, outputSchema: [String: Any]? = nil) async throws -> String {
        let request = try request(system: system,
                                  contents: [["role": "user", "parts": [["text": input]]]],
                                  maxTokens: 8192, schema: outputSchema, streaming: false)
        return try await generate(request)
    }

    func generateVision(system: String, input: String, images: [AIImage], outputSchema: [String: Any]? = nil) async throws -> String {
        try await generate(makeVisionRequest(system: system, input: input, images: images, outputSchema: outputSchema))
    }

    func makeVisionRequest(system: String, input: String, images: [AIImage], outputSchema: [String: Any]? = nil) throws -> URLRequest {
        var parts: [[String: Any]] = [["text": input]]
        parts += images.map { ["inline_data": ["mime_type": "image/png", "data": $0.png.base64EncodedString()]] }
        return try request(system: system, contents: [["role": "user", "parts": parts]],
                           maxTokens: 8192, schema: outputSchema, streaming: false)
    }

    private func generate(_ request: URLRequest) async throws -> String {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LibraryAIError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw LibraryAIError.http(http.statusCode) }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw LibraryAIError.invalidResponse }
        let event = try Self.interpretObject(object)
        guard !event.text.isEmpty else { throw LibraryAIError.invalidResponse }
        if let reason = event.finishReason, reason != "STOP" { throw LibraryAIError.stopped(reason.lowercased()) }
        return event.text.joined()
    }

    private func request(system: String, contents: [[String: Any]], maxTokens: Int,
                         schema: [String: Any]?, streaming: Bool) throws -> URLRequest {
        var request = URLRequest(url: endpoint(streaming: streaming))
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        var generation: [String: Any] = ["maxOutputTokens": maxTokens]
        if let schema {
            generation["responseMimeType"] = "application/json"
            generation["responseJsonSchema"] = schema
        }
        let body: [String: Any] = [
            "systemInstruction": ["parts": [["text": system]]],
            "contents": contents,
            "generationConfig": generation
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    struct Event: Equatable {
        var text: [String]
        var finishReason: String?
    }

    /// One documented SSE `data:` event: a GenerateContentResponse whose candidate contains
    /// text parts and, on the final event, `finishReason`.
    static func interpret(_ dataLines: [String]) throws -> Event? {
        guard !dataLines.isEmpty else { return nil }
        let payload = dataLines.joined(separator: "\n")
        if payload == "[DONE]" { return Event(text: [], finishReason: "STOP") }
        guard let object = try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else {
            throw LibraryAIError.invalidResponse
        }
        if object["error"] != nil { throw LibraryAIError.invalidResponse }
        return try interpretObject(object)
    }

    private static func interpretObject(_ object: [String: Any]) throws -> Event {
        if object["error"] != nil { throw LibraryAIError.invalidResponse }
        let candidates = object["candidates"] as? [[String: Any]] ?? []
        let first = candidates.first
        let content = first?["content"] as? [String: Any]
        let parts = content?["parts"] as? [[String: Any]] ?? []
        let text = parts.compactMap { part -> String? in
            if (part["thought"] as? Bool) == true { return nil }
            return part["text"] as? String
        }
        return Event(text: text, finishReason: first?["finishReason"] as? String)
    }
}
