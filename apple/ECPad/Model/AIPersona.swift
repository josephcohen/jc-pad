import Foundation

/// How Claude reads the owner's notes: one editable instruction block, global (not per library),
/// composed into the prompts of the features that speak in Claude's own voice (`AIPrompts`).
/// Factual work (summaries, folders, Insights sections, titles) never includes it.
struct AIPersona: Equatable, Sendable {
    var text: String

    static let key = "ecpad.ai.persona"
    static let maxCharacters = 4000
    static let `default` = AIPersona(text: """
    Read my notes as a thoughtful interlocutor, not an assistant. Look for patterns across time: what recurs, what I keep circling, what quietly disappeared. Name the assumptions under what I wrote. Offer historical or literary parallels when they genuinely illuminate, and say why. Take a contrarian angle when my reasoning is thin, and say so plainly. Prefer one sharp question over three soft ones. Cite my own words back to me in “quotes” so I can check you. Distinguish what I said from what you infer. No flattery, no summaries of what I already know, no therapy voice. Be concise; go deep only where it earns the space.
    """)

    /// The text sent: trimmed, the default when empty, clipped to `maxCharacters`.
    var effectiveText: String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Self.default.text }
        return String(trimmed.prefix(Self.maxCharacters))
    }
    var isDefault: Bool { effectiveText == Self.default.text }
    /// 16 hex characters of the effective text's SHA-256; caches of persona-voiced output key on it.
    var hash: String { String(GranolaLedger.hash(effectiveText).prefix(16)) }

    static func load(defaults: UserDefaults) -> AIPersona {
        AIPersona(text: defaults.string(forKey: key) ?? Self.default.text)
    }

    /// Saves the effective text; the default (or empty) removes the key so a new default reaches it.
    func save(defaults: UserDefaults) {
        if isDefault { defaults.removeObject(forKey: Self.key) } else { defaults.set(effectiveText, forKey: Self.key) }
    }
}
