import Foundation

/// One server-sent event: its `event:` name and its `data:` lines joined with "\n".
struct SSEEvent: Equatable {
    var event: String
    var data: String
}

/// What a Messages API stream event means for the reply being assembled.
enum StreamEvent: Equatable {
    case text(String)
    case stop(reason: String?)
    case ignore
}

/// Line-by-line server-sent events parser (no networking). Feed every line, including the
/// blank ones: a blank line ends the current event.
struct SSEParser {
    private var event = ""
    private var data: [String] = []

    mutating func feed(line raw: String) -> SSEEvent? {
        var line = Substring(raw)
        while let last = line.last, last.isNewline { line = line.dropLast() }   // CRLF and stray CR
        if line.isEmpty {
            defer { event = ""; data = [] }
            guard !data.isEmpty else { return nil }
            return SSEEvent(event: event.isEmpty ? "message" : event, data: data.joined(separator: "\n"))
        }
        if line.hasPrefix(":") { return nil }   // comment
        var field = line, value: Substring = ""
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            value = line[line.index(after: colon)...]
            if value.first == " " { value = value.dropFirst() }
        }
        switch field {
        case "event": event = String(value)
        case "data": data.append(String(value))
        default: break   // `id`, `retry`: unused
        }
        return nil
    }

    /// Maps a Messages API event to reply text, a stop, or nothing. Unknown event types are
    /// ignored (the API may add new ones). Throws `LibraryAIError.stream` on an `error` event,
    /// carrying only the error's type, never its message.
    static func interpret(_ event: SSEEvent) throws -> StreamEvent {
        switch event.event {
        case "content_block_delta":
            struct Payload: Decodable { struct Delta: Decodable { let type: String; let text: String? }; let delta: Delta }
            let delta = try decode(Payload.self, event.data).delta
            // thinking_delta, signature_delta, input_json_delta, citations_delta: not reply text.
            guard delta.type == "text_delta" else { return .ignore }
            guard let text = delta.text else { throw LibraryAIError.invalidResponse }
            return text.isEmpty ? .ignore : .text(text)
        case "message_delta":
            struct Payload: Decodable { struct Delta: Decodable { let stop_reason: String? }; let delta: Delta }
            guard let reason = try decode(Payload.self, event.data).delta.stop_reason else { return .ignore }
            return .stop(reason: reason)
        case "message_stop":
            return .stop(reason: nil)
        case "error":
            struct Payload: Decodable { struct Detail: Decodable { let type: String }; let error: Detail }
            let raw = (try? decode(Payload.self, event.data))?.error.type ?? ""
            // A short identifier only, so log codes can never carry provider text.
            let type = String(raw.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }.prefix(40))
            throw LibraryAIError.stream(type.isEmpty ? "unknown" : type)
        default:
            return .ignore   // ping, message_start, content_block_start, content_block_stop
        }
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ data: String) throws -> T {
        do { return try JSONDecoder().decode(type, from: Data(data.utf8)) } catch { throw LibraryAIError.invalidResponse }
    }
}
