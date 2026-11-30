import Foundation

/// Provider-enforced JSON shapes for every Library AI request. The engine still
/// validates ids, lengths and every quote; the schema only constrains the shape.
enum LibraryAIFormat {
    static func object(_ properties: [String: Any]) -> [String: Any] {
        ["type": "object", "additionalProperties": false,
         "properties": properties, "required": properties.keys.sorted()]
    }
    static func array(_ items: [String: Any], _ description: String? = nil) -> [String: Any] {
        var value: [String: Any] = ["type": "array", "items": items]
        if let description { value["description"] = description }
        return value
    }
    static func string(_ description: String? = nil) -> [String: Any] {
        description.map { ["type": "string", "description": $0] } ?? ["type": "string"]
    }

    static var evidence: [String: Any] {
        object(["chunkID": string("A source id copied exactly."),
                "quote": string("An exact quote from that source: the sentence or two that support the point, never a whole passage.")])
    }

    /// `{summaries:[{id, summary, evidence:[{chunkID, quote}]}]}`
    static var summaries: [String: Any] {
        object(["summaries": array(object([
            "id": string("The source id copied exactly."),
            "summary": string("At most 700 characters."),
            "evidence": array(evidence, "One to three exact quotes from this source.")
        ]), "One entry per supplied source.")])
    }

    /// Pass A, per batch: `{themes:[{name, explanation, noteCount}]}`
    static var themes: [String: Any] {
        object(["themes": array(object([
            "name": string("A plain noun phrase, at most 40 characters."),
            "explanation": string("At most 160 characters."),
            "noteCount": ["type": "integer"]
        ]))])
    }

    /// Pass A, merge: `{folders:[{name, explanation}]}`
    static var folders: [String: Any] {
        object(["folders": array(object([
            "name": string("A plain noun phrase, at most 40 characters."),
            "explanation": string("At most 160 characters.")
        ]), "Six to fifteen folders that do not overlap.")])
    }

    /// Pass B: `{assignments:[{id, folder}]}`; folder is one of the taxonomy's names or "Unsorted".
    static func assignments(_ names: [String]) -> [String: Any] {
        object(["assignments": array(object([
            "id": string("The note id copied exactly."),
            "folder": ["type": "string", "enum": names + [AIFolder.unsortedName]]
        ]), "One entry per supplied note.")])
    }

    /// `{ids:[...]}`
    static var ids: [String: Any] { object(["ids": array(string())]) }

    /// `{insights:[{title, body, evidence}]}`
    static var insights: [String: Any] {
        object(["insights": array(object([
            "title": string("At most 100 characters."),
            "body": string("Two to four sentences."),
            "evidence": array(evidence, "Two to four exact quotes.")
        ]), "At most six.")])
    }

    // MARK: Insights

    /// This week and month: `{items:[{kind, title, body, evidence}]}`
    static func insightItems(kinds: [String]) -> [String: Any] {
        object(["items": array(object([
            "kind": ["type": "string", "enum": kinds],
            "title": string("At most 80 characters."),
            "body": string("One to three sentences."),
            "evidence": array(evidence, "Exact quotes from the supplied passages.")
        ]))])
    }

    /// A theme over time: `{change, evidence}`
    static var themeChange: [String: Any] {
        object(["change": string("One sentence, at most 240 characters."),
                "evidence": array(evidence, "One early and one recent exact quote.")])
    }

    /// People: `{people:[{name, aliases, change, evidence}]}`
    static var people: [String: Any] {
        object(["people": array(object([
            "name": string("The name as written in the notes."),
            "aliases": array(string(), "At most three other ways the notes write this person's name."),
            "change": string("One sentence on how writing about them has shifted."),
            "evidence": array(evidence, "One to three exact quotes that name this person.")
        ]), "At most ten.")])
    }

    /// For You Today: `{picks:[{kind, title, body, evidence}]}`; bounds as in `AIPrompts.dailyPicksRules`.
    static var dailyPicks: [String: Any] {
        object(["picks": array(object([
            "kind": ["type": "string", "enum": DailyPick.Kind.allCases.map(\.rawValue)],
            "title": string("The thing itself, at most \(DailyPick.maxTitle) characters."),
            "body": string("Why it fits the notes and the first step, at most \(DailyPick.maxBody) characters."),
            "evidence": array(evidence, "Zero or one exact quote from the passage that prompted it.")
        ]), "Three to \(DailyPick.maxItems) picks, mixing the kinds.")])
    }

    /// From Claude: `{items:[{kind, title, body, evidence}]}`; bounds as in `AIPrompts.fromClaudeRules`.
    static var fromClaude: [String: Any] {
        object(["items": array(object([
            "kind": ["type": "string", "enum": ClaudeNote.Kind.allCases.map(\.rawValue)],
            "title": string("At most \(ClaudeNote.maxTitle) characters."),
            "body": string("At most \(ClaudeNote.maxBody) characters."),
            "evidence": array(evidence, "Zero or one exact quote; a connection needs one.")
        ]), "At most \(ClaudeNote.maxItems) items, mixing the kinds.")])
    }
}
