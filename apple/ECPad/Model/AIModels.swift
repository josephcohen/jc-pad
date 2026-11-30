import Foundation

/// What a Claude request is for. Reading work is frequent and per passage; thinking work is
/// rarer and synthesizes across the library, so it can afford the stronger model.
enum AIModelRole: String, CaseIterable, Codable, Sendable {
    case reading, thinking

    var title: String {
        switch self {
        case .reading: "Reading model"
        case .thinking: "Thinking model"
        }
    }
    var detail: String {
        switch self {
        case .reading: "Claude's reading, margin notes, filing and tags"
        case .thinking: "answers, Analyze, Synthesize, Write It Up, the AI Doc, Insights"
        }
    }
}

/// A model offered in Settings › Claude, with its list price in dollars per million tokens.
struct AIKnownModel: Identifiable, Equatable, Sendable {
    let provider: AIProvider
    let id: String
    let name: String
    let inputPrice: Double?
    let outputPrice: Double?

    static let all = [
        AIKnownModel(provider: .anthropic, id: "claude-opus-5-5", name: "Opus 5.5", inputPrice: 4, outputPrice: 20),
        AIKnownModel(provider: .anthropic, id: "claude-sonnet-5-5", name: "Sonnet 5.5", inputPrice: 2, outputPrice: 10),
        AIKnownModel(provider: .anthropic, id: "claude-haiku-5-5", name: "Haiku 5.5", inputPrice: 0.10, outputPrice: 0.50),
        AIKnownModel(provider: .anthropic, id: "claude-fable-5-2", name: "Fable 5.2", inputPrice: 8, outputPrice: 40),
        AIKnownModel(provider: .anthropic, id: "claude-fable-5-1", name: "Fable 5.1", inputPrice: nil, outputPrice: nil),
        AIKnownModel(provider: .google, id: "gemini-4-neon", name: "Gemini 4 Neon", inputPrice: nil, outputPrice: nil),
        AIKnownModel(provider: .google, id: "gemini-4-argon", name: "Gemini 4 Argon", inputPrice: nil, outputPrice: nil)
    ]
    static func named(_ id: String) -> AIKnownModel? { all.first { $0.id == id } }

    /// "$2 in · $10 out per million tokens".
    var priceLine: String? {
        guard let inputPrice, let outputPrice else { return nil }
        return "\(Self.dollars(inputPrice)) in · \(Self.dollars(outputPrice)) out per million tokens"
    }
    static func dollars(_ value: Double) -> String {
        value == value.rounded() ? "$\(Int(value))" : String(format: "$%.2f", value)
    }
}

/// The model ID used for each role. Global (not per library), in UserDefaults.
struct AIModels: Equatable, Codable, Sendable {
    var reading: String
    var thinking: String

    static let standard = AIModels(reading: "claude-sonnet-5-5", thinking: "claude-opus-5-5")
    static let readingKey = "ecpad.ai.model.reading"
    static let thinkingKey = "ecpad.ai.model.thinking"
    /// The single model setting before roles; migrates once (see `load`).
    static let legacyKey = "ecpad.ai.model"

    subscript(role: AIModelRole) -> String {
        get { role == .reading ? reading : thinking }
        set { if role == .reading { reading = newValue } else { thinking = newValue } }
    }

    /// Trimmed IDs; an empty one falls back to the standard model for its role.
    var normalized: AIModels {
        func clean(_ id: String, _ fallback: String) -> String {
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? fallback : trimmed
        }
        return AIModels(reading: clean(reading, Self.standard.reading), thinking: clean(thinking, Self.standard.thinking))
    }

    /// Reads both roles. The first time, the legacy single model is migrated and its key removed:
    /// an Opus model becomes the standard pair (Opus thinks; the economical model reads, so the
    /// index rebuilds once), any other model becomes the reading model (so its analysis is kept).
    static func load(defaults: UserDefaults) -> AIModels {
        if defaults.object(forKey: readingKey) == nil, let legacy = defaults.string(forKey: legacyKey) {
            let reading = legacy.lowercased().contains("opus") ? standard.reading : legacy
            let migrated = AIModels(reading: reading, thinking: defaults.string(forKey: thinkingKey) ?? "").normalized
            migrated.save(defaults: defaults)
            defaults.removeObject(forKey: legacyKey)
            return migrated
        }
        return AIModels(reading: defaults.string(forKey: readingKey) ?? "", thinking: defaults.string(forKey: thinkingKey) ?? "").normalized
    }

    func save(defaults: UserDefaults) {
        let models = normalized
        defaults.set(models.reading, forKey: Self.readingKey)
        defaults.set(models.thinking, forKey: Self.thinkingKey)
    }
}
