import Foundation

/// Decodes complete top-level JSON objects while scanning each incoming byte once.
/// Consumed noise and objects are discarded, leaving only an unfinished object buffered.
struct IncrementalJSONObjectDecoder<Value: Decodable> {
    private var bytes: [UInt8] = []
    private var cursor = 0
    private var objectStart: Int?
    private var depth = 0
    private var quoted = false
    private var escaped = false

    var bufferedByteCount: Int { bytes.count }

    mutating func feed(_ chunk: String) -> [Value] {
        bytes.append(contentsOf: chunk.utf8)
        var values: [Value] = []
        while cursor < bytes.count {
            let byte = bytes[cursor]
            if quoted {
                if byte == 0x22, !escaped { quoted = false }
                escaped = byte == 0x5c && !escaped
                if byte != 0x5c { escaped = false }
            } else if byte == 0x22, depth > 0 {
                quoted = true
            } else if byte == 0x7b {
                if depth == 0 { objectStart = cursor }
                depth += 1
            } else if byte == 0x7d, depth > 0 {
                depth -= 1
                if depth == 0, let start = objectStart {
                    if let value = try? JSONDecoder().decode(Value.self, from: Data(bytes[start...cursor])) {
                        values.append(value)
                    }
                    objectStart = nil
                }
            }
            cursor += 1
        }
        discardConsumedPrefix()
        return values
    }

    private mutating func discardConsumedPrefix() {
        let consumed = objectStart ?? cursor
        guard consumed > 0 else { return }
        bytes.removeFirst(consumed)
        cursor -= consumed
        if let objectStart { self.objectStart = objectStart - consumed }
    }
}
