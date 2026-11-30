import XCTest

/// Synthetic Messages API stream bodies, in the real event order.
enum SSEFixture {
    static func event(_ name: String, _ data: String) -> String { "event: \(name)\ndata: \(data)\n\n" }

    static func text(_ pieces: [String]) -> String {
        pieces.map { piece in
            let json = try! JSONSerialization.data(withJSONObject: ["type": "content_block_delta", "index": 1,
                                                                    "delta": ["type": "text_delta", "text": piece]])
            return event("content_block_delta", String(decoding: json, as: UTF8.self))
        }.joined()
    }

    /// message_start, ping, a thinking block, a text block with `pieces`, then the stop events.
    static func reply(_ pieces: [String], stopReason: String = "end_turn") -> String {
        event("message_start", #"{"type":"message_start","message":{"id":"msg_fixture","type":"message","role":"assistant","content":[],"model":"test-model","stop_reason":null,"stop_sequence":null,"usage":{"input_tokens":12,"output_tokens":1}}}"#)
            + event("ping", #"{"type": "ping"}"#)
            + event("content_block_start", #"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}"#)
            + event("content_block_delta", #"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Synthetic reasoning."}}"#)
            + event("content_block_delta", #"{"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"c2lnbmF0dXJl"}}"#)
            + event("content_block_stop", #"{"type":"content_block_stop","index":0}"#)
            + event("content_block_start", #"{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#)
            + text(pieces)
            + event("content_block_stop", #"{"type":"content_block_stop","index":1}"#)
            + event("message_delta", #"{"type":"message_delta","delta":{"stop_reason":"\#(stopReason)","stop_sequence":null},"usage":{"output_tokens":15}}"#)
            + event("message_stop", #"{"type":"message_stop"}"#)
    }

    static let overloaded = event("error", #"{"type":"error","error":{"type":"overloaded_error","message":"Sensitive provider message"}}"#)
}

final class SSEParserTests: XCTestCase {
    private func events(_ body: String) -> [SSEEvent] {
        var parser = SSEParser()
        return body.split(separator: "\n", omittingEmptySubsequences: false).compactMap { parser.feed(line: String($0)) }
    }

    func testRealEventSequenceYieldsOnlyTheTextPiecesInOrder() throws {
        let parsed = events(SSEFixture.reply(["Hello", ", writer", "."]))
        XCTAssertEqual(parsed.count, 13)
        XCTAssertEqual(parsed.first?.event, "message_start")
        let meanings = try parsed.map(SSEParser.interpret)
        XCTAssertEqual(meanings.compactMap { if case .text(let piece) = $0 { piece } else { nil } }, ["Hello", ", writer", "."])
        XCTAssertEqual(meanings.filter { $0 != .ignore }.suffix(2), [.stop(reason: "end_turn"), .stop(reason: nil)])
    }

    func testErrorEventThrowsItsTypeNeverItsMessage() {
        let parsed = events(SSEFixture.text(["Partial"]) + SSEFixture.overloaded)
        XCTAssertEqual(try SSEParser.interpret(parsed[0]), .text("Partial"))
        XCTAssertThrowsError(try SSEParser.interpret(parsed[1])) { error in
            XCTAssertEqual(error as? LibraryAIError, .stream("overloaded_error"))
            XCTAssertEqual((error as? LibraryAIError)?.code, "stream:overloaded_error")
            XCTAssertFalse(error.localizedDescription.contains("Sensitive"))
        }
    }

    func testMultiLineDataIsJoinedAndCommentsAndUnknownFieldsAreSkipped() {
        let parsed = events(": keep-alive\nevent: note\nid: 7\ndata: first\ndata:second\ndata\n\n\n")
        XCTAssertEqual(parsed, [SSEEvent(event: "note", data: "first\nsecond\n")])
    }

    func testCRLFLineEndingsAreTolerated() throws {
        let body = SSEFixture.reply(["One", "Two", "Three"]).replacingOccurrences(of: "\n", with: "\r\n")
        // Lines split on LF keep a trailing CR, as a byte splitter would deliver them.
        var parser = SSEParser()
        let parsed = body.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false)
            .compactMap { parser.feed(line: String(String.UnicodeScalarView($0))) }
        XCTAssertEqual(parsed.count, 13)
        let texts = try parsed.map(SSEParser.interpret).compactMap { if case .text(let piece) = $0 { piece } else { nil } }
        XCTAssertEqual(texts, ["One", "Two", "Three"])
    }

    func testStopReasonsAndMalformedDeltas() throws {
        XCTAssertEqual(try SSEParser.interpret(SSEEvent(event: "message_delta", data: #"{"delta":{"stop_reason":null}}"#)), .ignore)
        XCTAssertEqual(try SSEParser.interpret(SSEEvent(event: "message_delta", data: #"{"delta":{"stop_reason":"max_tokens"}}"#)), .stop(reason: "max_tokens"))
        XCTAssertEqual(try SSEParser.interpret(SSEEvent(event: "content_block_delta", data: #"{"delta":{"type":"input_json_delta","partial_json":"{"}}"#)), .ignore)
        XCTAssertEqual(try SSEParser.interpret(SSEEvent(event: "some_future_event", data: "{}")), .ignore)
        XCTAssertThrowsError(try SSEParser.interpret(SSEEvent(event: "content_block_delta", data: "not json"))) {
            XCTAssertEqual($0 as? LibraryAIError, .invalidResponse)
        }
        XCTAssertEqual(LibraryAIError.stopped("refusal").code, "stop:refusal")
    }
}
