import Foundation
import OSLog

extension AIClient {
    private static let streamLog = Logger(subsystem: "com.eddie.ecpad", category: "ai-request")
    /// Stop reasons that leave a streamed reply unusable; any other reason is a normal ending.
    static let failingStopReasons: Set<String> = ["max_tokens", "refusal"]

    /// Streams a conversation reply as text pieces. Overloaded or rate-limited replies are
    /// retried before the body starts (as in `generate`); once text flows there are no retries.
    /// Ending iteration early cancels the request.
    func stream(system: String, messages: [ChatMessage], maxTokens: Int = 8192) -> AsyncThrowingStream<String, Error> {
        makeStream(system: system, messages: messages, maxTokens: maxTokens)
    }

    /// High-effort vision stream used by Pencil markup. Thinking deltas are deliberately ignored;
    /// only the structured text reaches the incremental review parser.
    func streamVision(system: String, input: String, images: [AIImage], outputSchema: [String: Any]?) -> AsyncThrowingStream<String, Error> {
        do {
            let request = try makeVisionRequest(system: system, input: input, images: images, outputSchema: outputSchema,
                                                mode: .streamingExtendedThinking)
            return stream(request: request, inputCount: input.count)
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
    }

    /// Live Version's Anthropic stream. The stable safety core and Live rules are separate cached
    /// system blocks; the persona remains uncached because the writer can edit it at any time.
    func streamLive(_ request: LiveRequest, maxTokens: Int = LiveVersionEngine.maxTokens) -> AsyncThrowingStream<String, Error> {
        let blocks: [[String: Any]] = request.systemBlocks.enumerated().map { index, text in
            var block: [String: Any] = ["type": "text", "text": text]
            if index < 2 { block["cache_control"] = ["type": "ephemeral"] }
            return block
        }
        return makeStream(system: blocks, messages: [ChatMessage(role: .user, text: request.message)], maxTokens: maxTokens)
    }

    /// Analysis with Claude's stream: the system prompt and the material are cached blocks (an
    /// Analyze again with another focus reads them from the cache), the closing question is not.
    func streamCached(_ request: AICachedRequest, maxTokens: Int = 8192) -> AsyncThrowingStream<String, Error> {
        let cached: [String: String] = ["type": "ephemeral"]
        let system: [[String: Any]] = [["type": "text", "text": request.system, "cache_control": cached]]
        let content: [[String: Any]] = [["type": "text", "text": request.material, "cache_control": cached],
                                        ["type": "text", "text": request.question]]
        do {
            let urlRequest = try messagesRequest([
                "model": model, "max_tokens": maxTokens, "stream": true, "system": system,
                "messages": [["role": "user", "content": content]]
            ])
            return stream(request: urlRequest, inputCount: request.material.count + request.question.count, turns: 1)
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
    }

    private func makeStream(system: Any, messages: [ChatMessage], maxTokens: Int) -> AsyncThrowingStream<String, Error> {
        guard let turns = Self.apiMessages(messages) else {
            return AsyncThrowingStream { $0.finish(throwing: LibraryAIError.invalidResponse) }
        }
        do {
            let request = try messagesRequest([
                "model": model, "max_tokens": maxTokens, "stream": true, "system": system, "messages": turns
            ])
            return stream(request: request, inputCount: turns.reduce(0) { $0 + ($1["content"]?.count ?? 0) }, turns: turns.count)
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
    }

    private func stream(request: URLRequest, inputCount: Int, turns: Int? = nil) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await streamReply(request: request, inputCount: inputCount, turns: turns) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The Messages API `messages` array: consecutive turns by the same role merged (the API
    /// requires alternation); nil when there is nothing to answer (empty, or the last turn is not the writer's).
    static func apiMessages(_ messages: [ChatMessage]) -> [[String: String]]? {
        var turns: [(role: ChatMessage.Role, text: String)] = []
        for message in messages {
            if let last = turns.last, last.role == message.role {
                turns[turns.count - 1].text += "\n\n" + message.text
            } else {
                turns.append((message.role, message.text))
            }
        }
        guard turns.last?.role == .user else { return nil }
        return turns.map { ["role": $0.role.rawValue, "content": $0.text] }
    }

    private func streamReply(request: URLRequest, inputCount: Int, turns: Int?, yield: (String) -> Void) async throws {
        let started = Date()
        var characters = 0
        var waiting = true
        var outcome = "cancelled"
        Self.streamLog.notice("Claude stream started: \(turns ?? 1, privacy: .public) turns, \(inputCount, privacy: .public) input characters.")
        defer {
            Self.streamLog.notice("Claude stream ended after \(Date().timeIntervalSince(started), privacy: .public) seconds: \(characters, privacy: .public) characters, \(outcome, privacy: .public).")
        }
        do {
            var attempt = 1
            var (bytes, http) = try await open(request)
            while let wait = retryWait(after: http, attempt: attempt) {
                bytes.task.cancel()
                try await sleep(wait)
                try Task.checkCancellation()
                attempt += 1
                (bytes, http) = try await open(request)
            }
            guard (200..<300).contains(http.statusCode) else {
                bytes.task.cancel()
                throw LibraryAIError.http(http.statusCode)
            }
            // Split lines by hand: `AsyncBytes.lines` drops blank lines, which end SSE events.
            var parser = SSEParser()
            var line: [UInt8] = []
            for try await byte in bytes {
                guard byte == UInt8(ascii: "\n") else { line.append(byte); continue }
                defer { line.removeAll(keepingCapacity: true) }
                guard let event = parser.feed(line: String(decoding: line, as: UTF8.self)) else { continue }
                switch try SSEParser.interpret(event) {
                case .text(let piece):
                    if waiting {
                        waiting = false
                        // The wait a reader feels: from the request to the first words (numbers only).
                        let ms = Int(Date().timeIntervalSince(started) * 1_000)
                        Self.streamLog.notice("Claude stream first piece after \(ms, privacy: .public) ms.")
                    }
                    characters += piece.count
                    yield(piece)
                case .stop(let reason):
                    if let reason, Self.failingStopReasons.contains(reason) { throw LibraryAIError.stopped(reason) }
                    outcome = "stop:\(reason ?? "message_stop")"
                    return
                case .ignore:
                    continue
                }
            }
            try Task.checkCancellation()
            throw LibraryAIError.invalidResponse   // the body ended before the reply did
        } catch {
            outcome = (error as? LibraryAIError)?.code ?? (Task.isCancelled ? "cancelled" : "connection")
            throw error
        }
    }

    private func open(_ request: URLRequest) async throws -> (URLSession.AsyncBytes, HTTPURLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw LibraryAIError.invalidResponse }
        Self.streamLog.notice("Claude stream response HTTP \(http.statusCode, privacy: .public).")
        return (bytes, http)
    }
}
