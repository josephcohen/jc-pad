import XCTest

/// The streaming transport, against canned SSE bodies served by `MockGranolaProtocol`. No network, no real sleeps.
final class AIClientStreamTests: XCTestCase {
    actor Attempts {
        var waits: [TimeInterval] = []
        func add(_ wait: TimeInterval) { waits.append(wait) }
    }

    private func client(waits: Attempts? = nil) -> AIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGranolaProtocol.self]
        var client = AIClient(apiKey: "synthetic-test-key", model: "test-model", session: URLSession(configuration: config))
        client.jitter = { 0 }
        client.sleep = { wait in await waits?.add(wait) }
        return client
    }

    private static func sse(_ body: String, status: Int = 200, headers: [String: String] = [:]) -> MockGranolaProtocol.Reply {
        .init(status: status, json: body, headers: headers.merging(["Content-Type": "text/event-stream"]) { a, _ in a })
    }

    private static let question = [ChatMessage(role: .user, text: "Synthetic question")]

    private func collect(_ stream: AsyncThrowingStream<String, Error>) async throws -> [String] {
        var pieces: [String] = []
        for try await piece in stream { pieces.append(piece) }
        return pieces
    }

    private static func body(of request: URLRequest) -> [String: Any] {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    func testHappyPathStreamsTheTextPiecesWithStreamingRequest() async throws {
        MockGranolaProtocol.reset { _ in Self.sse(SSEFixture.reply(["Hello", ", writer", "."])) }
        let pieces = try await collect(client().stream(system: "System fixture", messages: Self.question))
        XCTAssertEqual(pieces.joined(), "Hello, writer.")
        let request = try XCTUnwrap(MockGranolaProtocol.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "synthetic-test-key")
        XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
        let body = Self.body(of: request)
        XCTAssertEqual(body["model"] as? String, "test-model")
        XCTAssertEqual(body["stream"] as? Bool, true)
        XCTAssertEqual(body["max_tokens"] as? Int, 8192)
        XCTAssertEqual(body["system"] as? String, "System fixture")
        XCTAssertEqual(body["messages"] as? [[String: String]], [["role": "user", "content": "Synthetic question"]])
    }

    func testLiveRequestCachesStableSystemAndRulesBlocks() async throws {
        MockGranolaProtocol.reset { _ in Self.sse(SSEFixture.reply(["Live"])) }
        let request = LiveRequest(systemBlocks: ["Safety", "Rules", "Persona"], message: "Framed note")
        let pieces = try await collect(client().streamLive(request))
        XCTAssertEqual(pieces, ["Live"])
        let body = Self.body(of: try XCTUnwrap(MockGranolaProtocol.requests.first))
        XCTAssertEqual(body["max_tokens"] as? Int, LiveVersionEngine.maxTokens)
        XCTAssertEqual(body["messages"] as? [[String: String]], [["role": "user", "content": "Framed note"]])
        let blocks = try XCTUnwrap(body["system"] as? [[String: Any]])
        XCTAssertEqual(blocks.map { $0["text"] as? String }, ["Safety", "Rules", "Persona"])
        XCTAssertEqual((blocks[0]["cache_control"] as? [String: String])?["type"], "ephemeral")
        XCTAssertEqual((blocks[1]["cache_control"] as? [String: String])?["type"], "ephemeral")
        XCTAssertNil(blocks[2]["cache_control"])
    }

    /// Analysis with Claude: the system prompt and the material are cached blocks, the closing
    /// question (the owner's focus) is not, so an Analyze again with another focus hits the cache.
    func testAnalysisRequestCachesTheSystemAndTheMaterialButNotTheQuestion() async throws {
        MockGranolaProtocol.reset { _ in Self.sse(SSEFixture.reply(["An ", "analysis."])) }
        let request = AICachedRequest(system: "System fixture", material: "Material fixture", question: "\n\nFocus fixture")
        let pieces = try await collect(client().streamCached(request))
        XCTAssertEqual(pieces.joined(), "An analysis.")
        let body = Self.body(of: try XCTUnwrap(MockGranolaProtocol.requests.first))
        XCTAssertEqual(body["stream"] as? Bool, true)
        XCTAssertEqual(body["max_tokens"] as? Int, 8192)
        let system = try XCTUnwrap(body["system"] as? [[String: Any]])
        XCTAssertEqual(system.count, 1)
        XCTAssertEqual(system[0]["text"] as? String, "System fixture")
        XCTAssertEqual((system[0]["cache_control"] as? [String: String])?["type"], "ephemeral")
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0]["role"] as? String, "user")
        let content = try XCTUnwrap(messages[0]["content"] as? [[String: Any]])
        XCTAssertEqual(content.map { $0["text"] as? String }, ["Material fixture", "\n\nFocus fixture"])
        XCTAssertEqual((content[0]["cache_control"] as? [String: String])?["type"], "ephemeral")
        XCTAssertNil(content[1]["cache_control"], "the question changes run to run")
        XCTAssertEqual(request.flattened, "Material fixture\n\nFocus fixture", "what a provider without caching reads")
    }

    func testRateLimitBeforeTheBodyIsRetriedThenSucceeds() async throws {
        var calls = 0
        MockGranolaProtocol.reset { _ in
            calls += 1
            return calls == 1 ? Self.sse("{}", status: 429, headers: ["Retry-After": "1"]) : Self.sse(SSEFixture.reply(["Retried"]))
        }
        let waits = Attempts()
        let pieces = try await collect(client(waits: waits).stream(system: "fixture", messages: Self.question))
        XCTAssertEqual(pieces, ["Retried"])
        XCTAssertEqual(MockGranolaProtocol.requests.count, 2)
        let recorded = await waits.waits
        XCTAssertEqual(recorded, [1])
    }

    func testVisionStreamUsesTheSharedRetryingSSETransport() async throws {
        var calls = 0
        MockGranolaProtocol.reset { _ in
            calls += 1
            return calls == 1 ? Self.sse("{}", status: 529) : Self.sse(SSEFixture.reply(["Vision"]))
        }
        let waits = Attempts()
        let pieces = try await collect(client(waits: waits).streamVision(
            system: "rules", input: "paragraphs", images: [AIImage(png: Data([1]))], outputSchema: MarkupReader.revisionSchema
        ))
        XCTAssertEqual(pieces, ["Vision"])
        XCTAssertEqual(MockGranolaProtocol.requests.count, 2)
        let recorded = await waits.waits
        XCTAssertEqual(recorded, [2])
    }

    func testServerErrorIsReportedWithoutRetry() async throws {
        MockGranolaProtocol.reset { _ in Self.sse(#"{"error":"sensitive provider body"}"#, status: 500) }
        let waits = Attempts()
        do {
            _ = try await collect(client(waits: waits).stream(system: "fixture", messages: Self.question))
            XCTFail("HTTP failure must be reported")
        } catch let error as LibraryAIError {
            XCTAssertEqual(error, .http(500))
        }
        XCTAssertEqual(MockGranolaProtocol.requests.count, 1)
        let recorded = await waits.waits
        XCTAssertEqual(recorded, [])
    }

    func testMaxTokensStopThrowsStoppedAfterTheText() async throws {
        MockGranolaProtocol.reset { _ in Self.sse(SSEFixture.reply(["Partial"], stopReason: "max_tokens")) }
        var pieces: [String] = []
        do {
            for try await piece in client().stream(system: "fixture", messages: Self.question) { pieces.append(piece) }
            XCTFail("A truncated reply must not end as a success")
        } catch let error as LibraryAIError {
            XCTAssertEqual(error, .stopped("max_tokens"))
            XCTAssertEqual(error.code, "stop:max_tokens")
        }
        XCTAssertEqual(pieces, ["Partial"])
    }

    func testErrorEventMidStreamThrowsAndIsNotRetried() async throws {
        MockGranolaProtocol.reset { _ in Self.sse(SSEFixture.text(["Partial"]) + SSEFixture.overloaded) }
        let waits = Attempts()
        do {
            _ = try await collect(client(waits: waits).stream(system: "fixture", messages: Self.question))
            XCTFail("An error event must end the stream")
        } catch let error as LibraryAIError {
            XCTAssertEqual(error, .stream("overloaded_error"))
        }
        XCTAssertEqual(MockGranolaProtocol.requests.count, 1, "No retries once the body has started")
    }

    func testBodyEndingBeforeTheReplyIsAnError() async throws {
        MockGranolaProtocol.reset { _ in Self.sse(SSEFixture.text(["Cut"])) }
        do {
            _ = try await collect(client().stream(system: "fixture", messages: Self.question))
            XCTFail("A dropped stream must not end as a success")
        } catch let error as LibraryAIError {
            XCTAssertEqual(error, .invalidResponse)
        }
    }

    func testConsecutiveSameRoleMessagesAreMerged() async throws {
        MockGranolaProtocol.reset { _ in Self.sse(SSEFixture.reply(["Ok"])) }
        let messages = [ChatMessage(role: .user, text: "First"), ChatMessage(role: .assistant, text: "Reply"),
                        ChatMessage(role: .user, text: "Second"), ChatMessage(role: .user, text: "Third")]
        _ = try await collect(client().stream(system: "fixture", messages: messages, maxTokens: 512))
        let body = Self.body(of: try XCTUnwrap(MockGranolaProtocol.requests.first))
        XCTAssertEqual(body["max_tokens"] as? Int, 512)
        XCTAssertEqual(body["messages"] as? [[String: String]], [
            ["role": "user", "content": "First"],
            ["role": "assistant", "content": "Reply"],
            ["role": "user", "content": "Second\n\nThird"]
        ])
    }

    func testNothingToAnswerThrowsBeforeAnyRequest() async throws {
        MockGranolaProtocol.reset { _ in Self.sse(SSEFixture.reply(["Unexpected"])) }
        for messages in [[], [ChatMessage(role: .user, text: "Question"), ChatMessage(role: .assistant, text: "Answer")]] {
            do {
                _ = try await collect(client().stream(system: "fixture", messages: messages))
                XCTFail("Only a conversation ending with the writer's turn is sent")
            } catch let error as LibraryAIError {
                XCTAssertEqual(error, .invalidResponse)
            }
        }
        XCTAssertEqual(MockGranolaProtocol.requests.count, 0)
    }

    func testCancellationDuringBackoffStopsRetrying() async throws {
        MockGranolaProtocol.reset { _ in Self.sse("{}", status: 529) }
        var c = client()
        c.sleep = { _ in throw CancellationError() }
        do {
            _ = try await collect(c.stream(system: "fixture", messages: Self.question))
            XCTFail("Cancellation must end the stream")
        } catch is CancellationError { }
        XCTAssertEqual(MockGranolaProtocol.requests.count, 1)
    }
}
