import XCTest

final class GeminiClientTests: XCTestCase {
    private func client() -> GeminiClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGranolaProtocol.self]
        return GeminiClient(apiKey: "synthetic-google-key", session: URLSession(configuration: config))
    }

    private static let input = LiveRequest(systemBlocks: ["Safety", "Live rules", "Persona"], message: "Framed note")

    func testDocumentedRequestWireFormat() throws {
        let request = try client().makeRequest(Self.input)
        XCTAssertEqual(request.url?.absoluteString,
                       "https://generativelanguage.googleapis.com/v1beta/models/gemini-4-argon:streamGenerateContent?alt=sse")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "synthetic-google-key")
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        let system = try XCTUnwrap(body["systemInstruction"] as? [String: Any])
        XCTAssertEqual(system["parts"] as? [[String: String]], [["text": "Safety\n\nLive rules\n\nPersona"]])
        let contents = try XCTUnwrap(body["contents"] as? [[String: Any]])
        XCTAssertEqual(contents.first?["role"] as? String, "user")
        XCTAssertEqual(contents.first?["parts"] as? [[String: String]], [["text": "Framed note"]])
        XCTAssertEqual((body["generationConfig"] as? [String: Any])?["maxOutputTokens"] as? Int, 65_536)
    }

    func testCannedSSEChunksStreamCandidateText() async throws {
        let first = ##"{"candidates":[{"content":{"parts":[{"text":"# Live"}],"role":"model"}}]}"##
        let last = #"{"candidates":[{"content":{"parts":[{"text":"\n\nDone."}],"role":"model"},"finishReason":"STOP"}]}"#
        MockGranolaProtocol.reset { _ in .init(status: 200, json: "data: \(first)\n\ndata: \(last)\n\n",
                                                headers: ["Content-Type": "text/event-stream"]) }
        var pieces: [String] = []
        for try await piece in client().stream(Self.input) { pieces.append(piece) }
        XCTAssertEqual(pieces.joined(), "# Live\n\nDone.")
        XCTAssertEqual(MockGranolaProtocol.requests.count, 1)
    }

    func testThoughtPartsAreExcludedFromStreamedText() async throws {
        let thought = #"{"candidates":[{"content":{"parts":[{"text":"Internal reasoning","thought":true},{"text":"Visible answer"}],"role":"model"}}]}"#
        let last = #"{"candidates":[{"content":{"parts":[{"text":"."}],"role":"model"},"finishReason":"STOP"}]}"#
        MockGranolaProtocol.reset { _ in .init(status: 200, json: "data: \(thought)\n\ndata: \(last)\n\n",
                                                headers: ["Content-Type": "text/event-stream"]) }
        let neon = GeminiClient(apiKey: "synthetic-google-key", model: "gemini-4-neon", session: client().session)
        var pieces: [String] = []
        for try await piece in neon.stream(system: "System", messages: [ChatMessage(role: .user, text: "Hi")], maxTokens: 4096) {
            pieces.append(piece)
        }
        XCTAssertEqual(pieces.joined(), "Visible answer.")
        XCTAssertEqual(MockGranolaProtocol.requests.first?.url?.absoluteString,
                       "https://generativelanguage.googleapis.com/v1beta/models/gemini-4-neon:streamGenerateContent?alt=sse")
    }

    func testNonStopFinishReasonFails() async throws {
        let blocked = #"{"candidates":[{"content":{"parts":[]},"finishReason":"SAFETY"}]}"#
        MockGranolaProtocol.reset { _ in .init(status: 200, json: "data: \(blocked)\n\n",
                                                headers: ["Content-Type": "text/event-stream"]) }
        do {
            for try await _ in client().stream(Self.input) { }
            XCTFail("A blocked generation cannot be used as a live document")
        } catch let error as LibraryAIError {
            XCTAssertEqual(error, .stopped("safety"))
        }
    }
}
