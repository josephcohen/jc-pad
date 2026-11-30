// Feedback items and the agent's tasks as `GET /api/feedback` returns them, and the JSON
// decoding they need (ISO 8601 dates with milliseconds, UTC). No network and no views.
import Foundation

/// A progress line the agent writes under an item.
public struct FeedbackTask: Decodable, Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let title: String
    /// todo | doing | done | skipped
    public let status: String
    public let detail: String?
    public let commitRef: String?
    public let updatedAt: Date?

    public init(id: String, title: String, status: String, detail: String? = nil, commitRef: String? = nil, updatedAt: Date? = nil) {
        self.id = id
        self.title = title
        self.status = status
        self.detail = detail
        self.commitRef = commitRef
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, status, detail, commitRef, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        status = try c.decode(String.self, forKey: .status)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        commitRef = try c.decodeIfPresent(String.self, forKey: .commitRef)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
    }
}

/// One piece of feedback with its status, the agent's note and its tasks.
public struct FeedbackItem: Decodable, Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let text: String
    /// ios | macos
    public let platform: String?
    public let appVersion: String?
    /// new | planned | in_progress | needs_input | done | wont_do
    public var status: String
    /// The agent's note: its question when `needs_input`, "… Build N" when `done`.
    public let resolution: String?
    /// Set on an answer: the item whose question it answers.
    public let replyTo: String?
    public let hasMedia: Bool
    public let createdAt: Date
    public let updatedAt: Date
    /// Oldest first, as the server sends them.
    public let tasks: [FeedbackTask]

    public init(id: String, text: String, platform: String? = nil, appVersion: String? = nil, status: String,
                resolution: String? = nil, replyTo: String? = nil, hasMedia: Bool = false,
                createdAt: Date, updatedAt: Date? = nil, tasks: [FeedbackTask] = []) {
        self.id = id
        self.text = text
        self.platform = platform
        self.appVersion = appVersion
        self.status = status
        self.resolution = resolution
        self.replyTo = replyTo
        self.hasMedia = hasMedia
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.tasks = tasks
    }

    private enum CodingKeys: String, CodingKey {
        case id, text, platform, appVersion, status, resolution, replyTo, hasMedia, createdAt, updatedAt, tasks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        text = try c.decode(String.self, forKey: .text)
        platform = try c.decodeIfPresent(String.self, forKey: .platform)
        appVersion = try c.decodeIfPresent(String.self, forKey: .appVersion)
        status = try c.decode(String.self, forKey: .status)
        resolution = try c.decodeIfPresent(String.self, forKey: .resolution)
        replyTo = try c.decodeIfPresent(String.self, forKey: .replyTo)
        hasMedia = try c.decodeIfPresent(Bool.self, forKey: .hasMedia) ?? false
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
        tasks = try c.decodeIfPresent([FeedbackTask].self, forKey: .tasks) ?? []
    }

    public var isAnswer: Bool { replyTo != nil }

    /// Every status with its label, in the order the queue moves through them.
    public static let statuses: [(id: String, label: String)] = [
        ("new", "New"), ("planned", "Planned"), ("in_progress", "In progress"), ("needs_input", "Needs your answer"),
        ("done", "Done"), ("wont_do", "Won\u{2019}t do"),
    ]

    public static func label(for status: String) -> String {
        statuses.first { $0.id == status }?.label ?? status
    }

    public var statusLabel: String { Self.label(for: status) }
}

/// The statuses the owner may set from the app (`POST /api/feedback/<id>/status`).
public enum FeedbackStatusChange: String, CaseIterable, Sendable {
    case planned
    case wontDo = "wont_do"
    case new

    public var label: String {
        switch self {
        case .planned: return "Planned"
        case .wontDo: return "Won\u{2019}t Do"
        case .new: return "New"
        }
    }
}

/// `{"items": [...]}` from `GET /api/feedback`.
public struct FeedbackList: Decodable, Sendable {
    public let items: [FeedbackItem]
}

public enum SelfDriveJSON {
    /// A decoder for the backend's replies: dates are ISO 8601 strings, with or without
    /// milliseconds (`2026-11-03T14:05:00.000Z`).
    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            guard let date = SelfDriveJSON.parseDate(text) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not an ISO 8601 date.")
            }
            return date
        }
        return decoder
    }

    /// An encoder for request bodies; sorted keys, so bodies are stable (and testable).
    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    /// ISO 8601 with or without fractional seconds and with a Z or numeric offset; nil otherwise.
    public static func parseDate(_ text: String) -> Date? {
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text) { return date }
        if let date = try? Date.ISO8601FormatStyle().parse(text) { return date }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    /// The UTC day of `date` as yyyy-MM-dd (how changelog dates are written).
    public static func day(of date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return pad(parts.year ?? 0, 4) + "-" + pad(parts.month ?? 0, 2) + "-" + pad(parts.day ?? 0, 2)
    }

    static func pad(_ value: Int, _ width: Int) -> String {
        let digits = String(value)
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }
}
