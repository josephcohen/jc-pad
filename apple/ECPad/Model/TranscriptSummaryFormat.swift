import Foundation

/// Claude constrains response shape; the summary engine still verifies every quote.
enum TranscriptSummaryFormat {
    /// Every style's categories, in order, so the schema cannot drift from the styles.
    static var categories: [String] {
        TranscriptSummaryStyle.allCases.flatMap(\.categories).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    static var schema: [String: Any] {
        let evidence: [String: Any] = [
            "type": "object", "additionalProperties": false,
            "properties": ["chunkID": ["type": "string"], "quote": ["type": "string", "description": "An exact source quote, at most 160 characters."]],
            "required": ["chunkID", "quote"]
        ]
        let point: [String: Any] = [
            "type": "object", "additionalProperties": false,
            "properties": [
                "category": ["type": "string", "enum": categories],
                "text": ["type": "string", "description": "A concise point, at most 500 characters."],
                "evidence": ["type": "array", "items": evidence, "description": "One to three supporting source quotes."]
            ],
            "required": ["category", "text", "evidence"]
        ]
        return ["type": "object", "additionalProperties": false,
                "properties": ["points": ["type": "array", "items": point, "description": "At most 12 supported points."]],
                "required": ["points"]]
    }
}
