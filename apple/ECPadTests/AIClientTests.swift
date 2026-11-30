import XCTest

final class AIClientTests: XCTestCase {
    private func client() -> AIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGranolaProtocol.self]
        return AIClient(apiKey: "synthetic-test-key", model: "test-model", session: URLSession(configuration: config))
    }

    func testTransportSendsConfiguredModelAndJoinsOnlyTextBlocks() async throws {
        MockGranolaProtocol.reset { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.anthropic.com/v1/messages")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "synthetic-test-key")
            XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
            return .init(json: #"{"content":[{"type":"text","text":"first"},{"type":"thinking"},{"type":"text","text":"second"}],"stop_reason":"end_turn"}"#)
        }
        let response = try await client().generate(system: "System fixture", input: "Input fixture")
        XCTAssertEqual(response, "first\nsecond")
        XCTAssertEqual(MockGranolaProtocol.requests.count, 1)
        let request = try XCTUnwrap(MockGranolaProtocol.requests.first)
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "test-model")
        XCTAssertEqual(body["system"] as? String, "System fixture")
        XCTAssertEqual((body["messages"] as? [[String: String]])?.first?["content"], "Input fixture")
    }

    func testStructuredSummaryRequestsProviderEnforcedSchema() async throws {
        MockGranolaProtocol.reset { _ in .init(json: #"{"content":[{"type":"text","text":"{\"points\":[]}"}],"stop_reason":"end_turn"}"#) }
        _ = try await client().generate(system: "fixture", input: "fixture", outputSchema: TranscriptSummaryFormat.schema)
        let request = try XCTUnwrap(MockGranolaProtocol.requests.first)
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
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let config = try XCTUnwrap(body["output_config"] as? [String: Any])
        let format = try XCTUnwrap(config["format"] as? [String: Any])
        XCTAssertEqual(format["type"] as? String, "json_schema")
        let schema = try XCTUnwrap(format["schema"] as? [String: Any])
        XCTAssertEqual(schema["required"] as? [String], ["points"])
        XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
    }

    func testRejectsMalformedEmptyAndTruncatedResponses() async {
        for json in ["not json", "{}", #"{"content":[]}"#, #"{"content":[{"type":"text","text":"partial"}],"stop_reason":"max_tokens"}"#] {
            MockGranolaProtocol.reset { _ in .init(json: json) }
            do {
                _ = try await client().generate(system: "fixture", input: "fixture")
                XCTFail("Invalid or truncated response must not appear as a successful answer")
            } catch { }
        }
    }

    func testHTTPFailureDoesNotExposeProviderBodyOrRetry() async throws {
        MockGranolaProtocol.reset { _ in .init(status: 500, json: #"{"error":"sensitive provider body"}"#) }
        let sleeps = SleepLog()
        do {
            _ = try await client(sleeps: sleeps).generate(system: "fixture", input: "fixture")
            XCTFail("HTTP failure must be reported")
        } catch LibraryAIError.http(let code) {
            XCTAssertEqual(code, 500)
        } catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertEqual(MockGranolaProtocol.requests.count, 1, "Only 429, 503 and 529 are retried")
        let waits = await sleeps.waits
        XCTAssertEqual(waits, [])
        XCTAssertFalse(LibraryAIError.http(500).localizedDescription.contains("sensitive provider body"))
    }

    actor SleepLog {
        var waits: [TimeInterval] = []
        func add(_ t: TimeInterval) { waits.append(t) }
    }
    private func client(sleeps: SleepLog, jitter: Double? = 0) -> AIClient {
        var c = client()
        c.sleep = { await sleeps.add($0) }
        if let jitter { c.jitter = { jitter } }
        return c
    }
    private static let ok = #"{"content":[{"type":"text","text":"done"}],"stop_reason":"end_turn"}"#

    func testRateLimitIsRetriedOnceHonoringRetryAfter() async throws {
        var calls = 0
        MockGranolaProtocol.reset { _ in
            calls += 1
            return calls == 1 ? .init(status: 429, json: "{}", headers: ["Retry-After": "1"]) : .init(json: Self.ok)
        }
        let sleeps = SleepLog()
        let text = try await client(sleeps: sleeps).generate(system: "fixture", input: "fixture")
        XCTAssertEqual(text, "done")
        XCTAssertEqual(MockGranolaProtocol.requests.count, 2)
        let waits = await sleeps.waits
        XCTAssertEqual(waits, [1], "Retry-After wins over the default backoff")
    }

    func testOverloadedThreeTimesSurfacesTheHTTPError() async throws {
        MockGranolaProtocol.reset { _ in .init(status: 529, json: "{}") }
        let sleeps = SleepLog()
        do {
            _ = try await client(sleeps: sleeps).generate(system: "fixture", input: "fixture")
            XCTFail("A persistently overloaded service must be reported")
        } catch LibraryAIError.http(let code) { XCTAssertEqual(code, 529) }
        XCTAssertEqual(MockGranolaProtocol.requests.count, 3, "Three attempts in total")
        let waits = await sleeps.waits
        XCTAssertEqual(waits, [2, 6])
    }

    func testDefaultBackoffAddsUpToAQuarterOfJitter() async throws {
        MockGranolaProtocol.reset { _ in .init(status: 529, json: "{}") }
        let full = SleepLog()
        do { _ = try await client(sleeps: full, jitter: 0.25).generate(system: "fixture", input: "fixture") } catch { }
        let fullWaits = await full.waits
        XCTAssertEqual(fullWaits, [2.5, 7.5])
        let random = SleepLog()
        do { _ = try await client(sleeps: random, jitter: nil).generate(system: "fixture", input: "fixture") } catch { }
        let waits = await random.waits
        XCTAssertEqual(waits.count, 2)
        XCTAssertTrue((2...2.5).contains(waits[0]) && (6...7.5).contains(waits[1]), "\(waits)")
    }

    func testRetryAfterIsCappedAndUnavailableIsRetried() async throws {
        var calls = 0
        MockGranolaProtocol.reset { _ in
            calls += 1
            return calls == 1 ? .init(status: 503, json: "{}", headers: ["Retry-After": "600"]) : .init(json: Self.ok)
        }
        let sleeps = SleepLog()
        _ = try await client(sleeps: sleeps).generate(system: "fixture", input: "fixture")
        let waits = await sleeps.waits
        XCTAssertEqual(waits, [AIClient.maxRetryAfter])
    }

    func testCancellationDuringBackoffStopsRetrying() async throws {
        MockGranolaProtocol.reset { _ in .init(status: 429, json: "{}", headers: ["Retry-After": "0.02"]) }
        var c = client()
        c.sleep = { _ in throw CancellationError() }
        do {
            _ = try await c.generate(system: "fixture", input: "fixture")
            XCTFail("Cancellation must end the request")
        } catch is CancellationError { }
        XCTAssertEqual(MockGranolaProtocol.requests.count, 1)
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

    /// Library AI requests reach the provider with an enforced JSON schema for every step.
    @MainActor
    func testLibraryAIRequestsSendProviderEnforcedSchemas() async throws {
        let chunks = [AIChunk(id: "a", path: "a.md", title: "A", location: 0, text: "First synthetic passage."),
                      AIChunk(id: "b", path: "b.md", title: "B", location: 0, text: "Second synthetic passage.")]
        func reply(_ text: String) -> MockGranolaProtocol.Reply {
            let wrapped = try! JSONSerialization.data(withJSONObject: ["content": [["type": "text", "text": text]], "stop_reason": "end_turn"])
            return .init(json: String(decoding: wrapped, as: UTF8.self))
        }
        MockGranolaProtocol.reset { request in
            let system = Self.body(of: request)["system"] as? String ?? ""
            if system.contains("Summarize EACH") {
                return reply(#"{"summaries":[{"id":"a","summary":"First","evidence":[{"chunkID":"a","quote":"First synthetic passage."}]},{"id":"b","summary":"Second","evidence":[{"chunkID":"b","quote":"Second synthetic passage."}]}]}"#)
            }
            if system.contains("Propose the themes") { return reply(#"{"themes":[{"name":"Synthetic","explanation":"Fixture","noteCount":2}]}"#) }
            if system.contains("Merge them into ONE") { return reply(#"{"folders":[{"name":"Synthetic","explanation":"Fixture"}]}"#) }
            if system.contains("Put EACH note") { return reply(#"{"assignments":[{"id":"n1","folder":"Synthetic"},{"id":"n2","folder":"Synthetic"}]}"#) }
            if system.contains("Select up to") { return reply(#"{"ids":["a","b"]}"#) }
            return reply(#"{"insights":[{"title":"Link","body":"Both are synthetic.","evidence":[{"chunkID":"a","quote":"First synthetic passage."},{"chunkID":"b","quote":"Second synthetic passage."}]}]}"#)
        }
        let engine = LibraryAIEngine(structured: LibraryAIController.transport(client()))
        let state = try await engine.analyze(chunks: chunks, previous: AIIndexState(), isCurrent: { true }) { _, _ in }
        XCTAssertEqual(state.summaries.count, 2)
        XCTAssertEqual(state.folders.first?.paths, ["a.md", "b.md"])
        var required: [[String]] = []
        for request in MockGranolaProtocol.requests {
            let config = try XCTUnwrap(Self.body(of: request)["output_config"] as? [String: Any], "Every Library AI request carries a schema")
            let format = try XCTUnwrap(config["format"] as? [String: Any])
            XCTAssertEqual(format["type"] as? String, "json_schema")
            let schema = try XCTUnwrap(format["schema"] as? [String: Any])
            XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
            required.append(try XCTUnwrap(schema["required"] as? [String]))
        }
        XCTAssertEqual(required, [["themes"], ["folders"], ["assignments"], ["summaries"]], "Folders first, then summaries; connections are Insights' job")
    }
}
