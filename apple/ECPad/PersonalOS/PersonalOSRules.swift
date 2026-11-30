import Foundation

/// The Personal OS request validators, mirrored so EC Pad never sends a request they refuse.
/// Activities: personal-os `src/lib/ecpad-activities.ts` (`parseActivitiesCapture`) and
/// `src/app/api/capture/activities/route.ts`; Call Sheet: `src/lib/call-sheet/capture.ts`
/// (`parseCapture`). JavaScript measures `string.length` in UTF-16 code units and `trim()` strips
/// its own whitespace set, so every text limit here is `utf16.count`, checked as the server does.
/// Each check returns the reason (a fixed phrase, safe to log publicly) or nil.
enum PersonalOSRules {
    // ecpad-activities.ts:7-16 (ACTIVITY_LIMITS).
    static let maxBodyBytes = 160_000
    static let maxActivities = 100
    static let maxDeleted = 500
    static let maxPeople = 20
    static let maxTitle = 120
    static let maxNotes = 600
    static let maxSourceTitle = 200
    static let maxSourceRef = 1000
    /// ecpad-activities.ts:88 and capture.ts:104.
    static let maxPersonId = 200
    /// ecpad-activities.ts:23 and :64: occurredAt within five years back and a day ahead.
    static let fiveYears: TimeInterval = 5 * 365.25 * 86_400
    static let activityAhead: TimeInterval = 86_400
    // capture.ts.
    static let maxSourceEpoch = 100        // :67
    static let maxHandles = 20             // :108
    static let maxMessages = 200           // :119
    static let maxMessageCount = 1_000_000 // :124
    static let maxGuid = 300               // :153
    static let maxMessageText = 20_000     // :156
    static let maxTextTotal = 20_000       // :161
    static let capturedAtDays = 2.0        // :66
    static let coverageDays = 370.0        // :129, :133
    static let sentAtDays = 90.0           // :145
    static let captureAhead: TimeInterval = 300 // :52
    /// The server judges our timestamps by its own, later clock: lower bounds are checked this much tighter.
    static let clockSlack: TimeInterval = 86_400

    static let kinds = ["dinner", "call", "meeting", "event", "message", "other"]
    static let sourceRefPrefix = "ecpad://note/"

    // MARK: JavaScript semantics

    /// What `String.prototype.trim` strips (ECMAScript WhiteSpace and LineTerminator).
    static func isJSWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: true
        default: false
        }
    }
    /// `value.trim()`.
    static func jsTrim(_ value: String) -> String {
        let scalars = value.unicodeScalars
        guard let first = scalars.firstIndex(where: { !isJSWhitespace($0) }),
              let last = scalars.lastIndex(where: { !isJSWhitespace($0) }) else { return "" }
        return String(scalars[first...last])
    }
    /// `!value.trim()`.
    static func jsBlank(_ value: String) -> Bool { value.unicodeScalars.allSatisfy(isJSWhitespace) }

    /// The longest prefix of whole characters (grapheme clusters) at most `limit` UTF-16 units long.
    static func prefix(_ text: String, utf16 limit: Int) -> String {
        guard text.utf16.count > limit else { return text }
        var used = 0
        var end = text.startIndex
        for index in text.indices {
            let next = text.index(after: index)
            let size = text.utf16.distance(from: index, to: next)
            guard used + size <= limit else { break }
            used += size
            end = next
        }
        return String(text[..<end])
    }

    // MARK: Dates

    /// ecpad-activities.ts:21 and capture.ts:49.
    private static let isoPattern = #/^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,3})?Z$/#

    /// A strict ISO-8601 UTC timestamp that round-trips to the same second (no rollovers such as
    /// 2026-02-31), else nil. ecpad-activities.ts:57-62, capture.ts:47-51.
    static func date(_ value: String) -> Date? {
        guard value.utf16.count <= 40, value.wholeMatch(of: isoPattern) != nil else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = value.contains(".") ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        guard let date = formatter.date(from: value) else { return nil }
        formatter.formatOptions = [.withInternetDateTime]
        guard formatter.string(from: date).prefix(19) == value.prefix(19) else { return nil }
        return date
    }

    /// capture.ts:45-57: `date(value, now, oldest)`, judged as if the server's clock ran `slack` ahead.
    private static func captureDate(_ value: String, now: Date, days: Double, slack: TimeInterval) -> Date? {
        guard let date = date(value), date <= now.addingTimeInterval(captureAhead),
              date >= now.addingTimeInterval(slack - days * 86_400) else { return nil }
        return date
    }

    // MARK: Activities

    private static let keyPattern = #/^ecpad:[a-f0-9]{64}$/#
    static func validKey(_ key: String) -> Bool { key.wholeMatch(of: keyPattern) != nil }

    /// One activity (ecpad-activities.ts:83-102). `slack`: how far the server's clock may run ahead.
    static func problem(_ activity: NoteActivityPayload, now: Date, slack: TimeInterval = 0) -> String? {
        let ids = activity.personIds
        guard !ids.isEmpty, ids.count <= maxPeople else { return "personIds must list 1 to \(maxPeople) people" } // :86-87
        guard ids.allSatisfy({ !jsBlank($0) && $0.utf16.count <= maxPersonId }) else { return "personId is required or too long" } // :88
        guard Set(ids.map(jsTrim)).count == ids.count else { return "Duplicate personId" } // :89
        guard kinds.contains(activity.kind) else { return "Invalid kind" } // :90
        if let ref = activity.sourceRef { // :91-92
            guard ref.utf16.count <= maxSourceRef else { return "sourceRef is too long" }
            let trimmed = jsTrim(ref)
            guard trimmed.isEmpty || trimmed.hasPrefix(sourceRefPrefix) else { return "Invalid sourceRef" }
        }
        guard validKey(activity.externalKey) else { return "Invalid externalKey" } // :94, :52-55
        guard let occurred = date(activity.occurredAt) else { return "occurredAt must be an ISO-8601 UTC timestamp" } // :56-63
        guard occurred <= now.addingTimeInterval(activityAhead),
              occurred >= now.addingTimeInterval(slack - fiveYears) else { return "occurredAt is out of range" } // :64-65
        guard !jsBlank(activity.title) else { return "title is required" } // :98, :42
        guard activity.title.utf16.count <= maxTitle else { return "title is too long" } // :43
        guard activity.notes.utf16.count <= maxNotes else { return "notes is too long" } // :99, :49
        guard activity.sourceTitle.utf16.count <= maxSourceTitle else { return "sourceTitle is too long" } // :100, :49
        return nil
    }

    /// The whole request (ecpad-activities.ts:70-107; route.ts:27 reads at most `maxBodyBytes`).
    static func problem(_ body: NoteActivitiesBody) -> String? {
        guard body.activities.count <= maxActivities else { return "Maximum \(maxActivities) activities per request" } // :77
        guard body.deleted.count <= maxDeleted else { return "Maximum \(maxDeleted) deleted keys per request" } // :79
        guard !body.activities.isEmpty || !body.deleted.isEmpty else { return "Nothing to save" } // :81
        guard body.deleted.allSatisfy(validKey) else { return "Invalid externalKey" } // :104
        let keys = body.activities.map(\.externalKey) + body.deleted
        guard Set(keys).count == keys.count else { return "Each externalKey may appear only once" } // :105-106
        guard let size = try? PersonalOSActivitiesAPI.encode(body).count, size <= maxBodyBytes else { return "Request too large" }
        return nil
    }

    // MARK: Call Sheet

    private static let identityPattern = #/^[a-f0-9]{64}$/#

    /// One Call Sheet record (capture.ts:58-188, with the "ecpad" source's no-handles rule).
    static func problem(_ record: CallSheetRecord, now: Date, slack: TimeInterval = 0) -> String? {
        switch record {
        case let .health(status, sourceEpoch, capturedAt):
            guard captureDate(capturedAt, now: now, days: capturedAtDays, slack: 0) != nil else { return "Invalid capture timestamp" } // :66
            guard !jsBlank(sourceEpoch), sourceEpoch.utf16.count <= maxSourceEpoch else { return "Invalid text field" } // :67
            guard ["ready", "error", "syncing"].contains(status) else { return "Invalid source status" } // :77-78
            return nil
        case let .person(personId, identityKey, sourceEpoch, capturedAtText, coverageText, lastContactText, messages):
            guard let capturedAt = captureDate(capturedAtText, now: now, days: capturedAtDays, slack: 0) else { return "Invalid capture timestamp" } // :66
            guard !jsBlank(sourceEpoch), sourceEpoch.utf16.count <= maxSourceEpoch else { return "Invalid text field" } // :67
            guard !jsBlank(personId), personId.utf16.count <= maxPersonId else { return "Invalid text field" } // :104
            guard identityKey.wholeMatch(of: identityPattern) != nil else { return "Invalid identity key" } // :105-107
            guard messages.count <= maxMessages else { return "Maximum \(maxMessages) messages" } // :119-120
            // messageCount is encoded as messages.count: an integer, ≥ messages, ≤ 1,000,000 (:121-126).
            guard let coverageStart = captureDate(coverageText, now: now, days: coverageDays, slack: slack) else { return "Invalid capture timestamp" } // :129
            guard coverageStart <= capturedAt else { return "Invalid coverage interval" } // :130-131
            var lastContact: Date?
            if let lastContactText {
                guard let date = captureDate(lastContactText, now: now, days: coverageDays, slack: slack) else { return "Invalid capture timestamp" } // :133
                guard date >= coverageStart, date <= capturedAt else { return "Last contact falls outside coverage" } // :134-139
                lastContact = date
            }
            var total = 0
            for message in messages {
                guard let sentAt = captureDate(message.sentAt, now: now, days: sentAtDays, slack: slack) else { return "Invalid capture timestamp" } // :145
                guard let lastContact, sentAt <= lastContact, sentAt >= coverageStart else { return "Message falls outside capture interval" } // :146-151
                guard !jsBlank(message.guid), message.guid.utf16.count <= maxGuid else { return "Invalid text field" } // :153
                guard !jsBlank(message.text), message.text.utf16.count <= maxMessageText else { return "Invalid text field" } // :156
                total += message.text.utf16.count
            }
            guard Set(messages.map(\.guid)).count == messages.count else { return "Duplicate message identifier" } // :159-160
            guard total <= maxTextTotal else { return "Maximum \(maxTextTotal) text characters" } // :161-162
            guard messages.isEmpty == (lastContact == nil) else { return "Contact time and message count disagree" } // :163-164
            return nil
        }
    }
}
