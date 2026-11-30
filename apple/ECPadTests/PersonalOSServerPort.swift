import Foundation

/// A line-for-line Swift port of the Personal OS request validators, written apart from
/// `PersonalOSRules` so tests check EC Pad against the server rather than against itself.
/// Activities: personal-os `src/lib/ecpad-activities.ts` + `src/app/api/capture/activities/route.ts`.
/// Call Sheet: `src/lib/call-sheet/capture.ts` `parseCapture` (+ the "ecpad" no-handles rule).
/// JavaScript semantics: `length` counts UTF-16 units, `trim()` strips the ECMAScript whitespace set.
enum PersonalOSServerPort {
    struct Refusal: Error, Equatable {
        let message: String
        var status = 400
    }

    // MARK: JavaScript

    private static let whitespace: Set<UInt32> = [0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0xA0, 0x1680, 0x2000, 0x2001, 0x2002, 0x2003,
                                                  0x2004, 0x2005, 0x2006, 0x2007, 0x2008, 0x2009, 0x200A, 0x2028, 0x2029, 0x202F,
                                                  0x205F, 0x3000, 0xFEFF]
    static func length(_ value: String) -> Int { value.utf16.count }
    static func trim(_ value: String) -> String {
        var scalars = Array(value.unicodeScalars)
        while let first = scalars.first, whitespace.contains(first.value) { scalars.removeFirst() }
        while let last = scalars.last, whitespace.contains(last.value) { scalars.removeLast() }
        return String(String.UnicodeScalarView(scalars))
    }
    private static func matches(_ value: String, _ pattern: String) -> Bool {
        let regex = try! NSRegularExpression(pattern: pattern)
        return regex.firstMatch(in: value, range: NSRange(location: 0, length: (value as NSString).length)) != nil
    }
    private static func isBool(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }
    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, !isBool(value), number.doubleValue == number.doubleValue.rounded() else { return nil }
        return number.intValue
    }
    private static func object(_ value: Any?) throws -> [String: Any] {
        guard let object = value as? [String: Any] else { throw Refusal(message: "Expected an object") }
        return object
    }
    private static func isNull(_ value: Any?) -> Bool { value == nil || value is NSNull }
    /// `Date.parse` of an ISO string with the regex and round-trip check both validators use.
    private static func parseISO(_ value: String) -> Date? {
        guard matches(value, "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\\.[0-9]{1,3})?Z$") else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = value.contains(".") ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        guard let date = formatter.date(from: value) else { return nil }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date).prefix(19) == value.prefix(19) ? date : nil
    }

    // MARK: ecpad-activities.ts

    private static let maxBodyBytes = 160_000, maxActivities = 100, maxDeleted = 500, maxPeople = 20
    private static let maxTitle = 120, maxNotes = 600, maxSourceTitle = 200, maxSourceRef = 1000
    private static let kinds = ["dinner", "call", "meeting", "event", "message", "other"]

    private static func fields(_ value: [String: Any], _ allowed: [String]) throws {
        if let unknown = value.keys.first(where: { !allowed.contains($0) }) { throw Refusal(message: "Unknown field: \(unknown.prefix(40))") }
    }
    private static func text(_ value: Any?, _ field: String, _ max: Int) throws -> String {
        guard let value = value as? String, !trim(value).isEmpty else { throw Refusal(message: "\(field) is required") }
        guard length(value) <= max else { throw Refusal(message: "\(field) is too long") }
        return trim(value)
    }
    private static func optionalText(_ value: Any?, _ field: String, _ max: Int) throws -> String? {
        if isNull(value) { return nil }
        guard let value = value as? String else { throw Refusal(message: "\(field) must be text") }
        guard length(value) <= max else { throw Refusal(message: "\(field) is too long") }
        let trimmed = trim(value)
        return trimmed.isEmpty ? nil : trimmed
    }
    private static func key(_ value: Any?) throws -> String {
        guard let value = value as? String, matches(value, "^ecpad:[a-f0-9]{64}$") else { throw Refusal(message: "Invalid externalKey") }
        return value
    }
    private static func occurredAt(_ value: Any?, now: Date) throws -> Date {
        guard let value = value as? String, let parsed = parseISO(value) else {
            throw Refusal(message: "occurredAt must be an ISO-8601 UTC timestamp")
        }
        if parsed > now.addingTimeInterval(86_400) || parsed < now.addingTimeInterval(-5 * 365.25 * 86_400) {
            throw Refusal(message: "occurredAt is out of range")
        }
        return parsed
    }

    /// `POST /api/capture/activities` up to the database: the byte limit (route.ts:27), the parser, and
    /// ownership of every personId (route.ts:28-32; `owned` nil skips it). Returns the activity keys and deleted keys.
    static func activities(_ data: Data, now: Date = Date(), owned: Set<String>? = nil) throws -> (keys: [String], deleted: [String]) {
        guard data.count <= maxBodyBytes else { throw Refusal(message: "Request too large", status: 413) }
        guard let raw = try? JSONSerialization.jsonObject(with: data) else { throw Refusal(message: "Invalid JSON") }
        let input = try object(raw)
        try fields(input, ["activities", "deleted"])
        let rawActivities: Any = isNull(input["activities"]) ? [Any]() : input["activities"]!
        let rawDeleted: Any = isNull(input["deleted"]) ? [Any]() : input["deleted"]!
        guard let activities = rawActivities as? [Any] else { throw Refusal(message: "activities must be a list") }
        guard let deletedList = rawDeleted as? [Any] else { throw Refusal(message: "deleted must be a list") }
        if activities.count > maxActivities { throw Refusal(message: "Maximum \(maxActivities) activities per request", status: 413) }
        if deletedList.count > maxDeleted { throw Refusal(message: "Maximum \(maxDeleted) deleted keys per request", status: 413) }
        if activities.isEmpty && deletedList.isEmpty { throw Refusal(message: "Nothing to save") }
        var keys: [String] = []
        var people: [String] = []
        for rawActivity in activities {
            let a = try object(rawActivity)
            try fields(a, ["externalKey", "personIds", "occurredAt", "kind", "title", "notes", "sourceTitle", "sourceRef"])
            guard let ids = a["personIds"] as? [Any], !ids.isEmpty, ids.count <= maxPeople else {
                throw Refusal(message: "personIds must list 1 to \(maxPeople) people")
            }
            let personIds = try ids.map { try text($0, "personId", 200) }
            if Set(personIds).count != personIds.count { throw Refusal(message: "Duplicate personId") }
            guard let kind = a["kind"] as? String, kinds.contains(kind) else { throw Refusal(message: "Invalid kind") }
            let sourceRef = try optionalText(a["sourceRef"], "sourceRef", maxSourceRef)
            if let sourceRef, !sourceRef.hasPrefix("ecpad://note/") { throw Refusal(message: "Invalid sourceRef") }
            keys.append(try key(a["externalKey"]))
            _ = try occurredAt(a["occurredAt"], now: now)
            _ = try text(a["title"], "title", maxTitle)
            _ = try optionalText(a["notes"], "notes", maxNotes)
            _ = try optionalText(a["sourceTitle"], "sourceTitle", maxSourceTitle)
            people += personIds
        }
        let deleted = try deletedList.map(key)
        if Set(keys + deleted).count != keys.count + deleted.count { throw Refusal(message: "Each externalKey may appear only once") }
        if let owned, !Set(people).isSubset(of: owned) { throw Refusal(message: "Unknown personId") }
        return (keys, deleted)
    }

    // MARK: call-sheet/capture.ts

    private static let day: TimeInterval = 86_400

    private static func callFields(_ value: [String: Any], _ allowed: [String]) throws {
        if value.keys.contains(where: { !allowed.contains($0) }) { throw Refusal(message: "Unknown field") }
    }
    private static func callText(_ value: Any?, _ max: Int, empty: Bool = false) throws -> String {
        guard let value = value as? String, length(value) <= max, empty || !trim(value).isEmpty else { throw Refusal(message: "Invalid text field") }
        return value
    }
    private static func date(_ value: Any?, now: Date, oldest: Double) throws -> Date {
        let iso = try callText(value, 40)
        guard let parsed = parseISO(iso), parsed <= now.addingTimeInterval(300), parsed >= now.addingTimeInterval(-oldest * day) else {
            throw Refusal(message: "Invalid capture timestamp")
        }
        return parsed
    }

    /// `POST /api/capture/call-sheet` through `parseCapture` (capture.ts:58-188). Returns the record type.
    @discardableResult
    static func callSheet(_ data: Data, now: Date = Date()) throws -> String {
        guard data.count <= maxBodyBytes else { throw Refusal(message: "Request too large", status: 413) }
        guard let raw = try? JSONSerialization.jsonObject(with: data) else { throw Refusal(message: "Invalid JSON") }
        let input = try object(raw)
        guard let source = input["source"] as? String, ["imessage", "whatsapp", "ecpad"].contains(source) else { throw Refusal(message: "Invalid source") }
        let capturedAt = try date(input["capturedAt"], now: now, oldest: 2)
        _ = try callText(input["sourceEpoch"], 100)
        if input["type"] as? String == "health" {
            try callFields(input, ["type", "source", "status", "capturedAt", "error", "sourceEpoch"])
            guard let status = input["status"] as? String, ["ready", "error", "syncing"].contains(status) else { throw Refusal(message: "Invalid source status") }
            if input["error"] != nil { _ = try callText(input["error"], 300) }
            return "health"
        }
        guard input["type"] as? String == "person" else { throw Refusal(message: "Invalid capture type") }
        try callFields(input, ["type", "personId", "identityKey", "handles", "source", "capturedAt", "coverageStart", "lastContactAt",
                               "messageCount", "messages", "extract", "sourceEpoch"])
        _ = try callText(input["personId"], 200)
        let key = try callText(input["identityKey"], 64)
        guard matches(key, "^[a-f0-9]{64}$") else { throw Refusal(message: "Invalid identity key") }
        guard let handles = input["handles"] as? [Any], handles.count <= 20 else { throw Refusal(message: "Invalid handles") }
        guard let messages = input["messages"] as? [Any], messages.count <= 200 else { throw Refusal(message: "Maximum 200 messages", status: 413) }
        guard let count = integer(input["messageCount"]), count >= messages.count, count <= 1_000_000 else { throw Refusal(message: "Invalid message count") }
        if input["extract"] != nil, !isBool(input["extract"]) { throw Refusal(message: "Invalid extraction flag") }
        let coverageStart = try date(input["coverageStart"], now: now, oldest: 370)
        if coverageStart > capturedAt { throw Refusal(message: "Invalid coverage interval") }
        // `input.lastContactAt === null ? null : date(…)`: a missing value is not null.
        let lastContactAt: Date?
        if input["lastContactAt"] is NSNull { lastContactAt = nil } else { lastContactAt = try date(input["lastContactAt"], now: now, oldest: 370) }
        if let lastContactAt, lastContactAt < coverageStart || lastContactAt > capturedAt {
            throw Refusal(message: "Last contact falls outside coverage")
        }
        var guids: [String] = []
        var total = 0
        for rawMessage in messages {
            let message = try object(rawMessage)
            try callFields(message, ["guid", "sentAt", "fromMe", "text"])
            guard isBool(message["fromMe"]) else { throw Refusal(message: "Invalid message direction") }
            let sentAt = try date(message["sentAt"], now: now, oldest: 90)
            guard let lastContactAt, sentAt <= lastContactAt, sentAt >= coverageStart else {
                throw Refusal(message: "Message falls outside capture interval")
            }
            guids.append(try callText(message["guid"], 300))
            total += length(try callText(message["text"], 20_000))
        }
        if Set(guids).count != guids.count { throw Refusal(message: "Duplicate message identifier") }
        if total > 20_000 { throw Refusal(message: "Maximum 20000 text characters", status: 413) }
        if (count > 0) != (lastContactAt != nil) { throw Refusal(message: "Contact time and message count disagree") }
        if source == "ecpad", !handles.isEmpty { throw Refusal(message: "EC Pad notes have no handles") }
        if source != "ecpad", handles.isEmpty, lastContactAt != nil || count > 0 || !messages.isEmpty {
            throw Refusal(message: "Matched handles are required for activity")
        }
        if input["extract"] as? Bool == false, !messages.isEmpty { throw Refusal(message: "Metadata-only capture must omit messages") }
        return "person"
    }

    /// A JSON reply as Personal OS sends it for a refusal.
    static func reply(_ refusal: Refusal) -> MockGranolaProtocol.Reply {
        let data = try! JSONSerialization.data(withJSONObject: ["error": refusal.message])
        return .init(status: refusal.status, json: String(decoding: data, as: UTF8.self))
    }
}
