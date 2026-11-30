import Foundation

enum GranolaImportStyle: String, Codable, CaseIterable, Identifiable {
    case transcript = "Transcript"
    case summary = "Summary"
    case journal = "Journal entry"
    var id: String { rawValue }
    /// Every style except Transcript asks Claude to write the imported text.
    var usesClaude: Bool { self != .transcript }
    var summaryStyle: TranscriptSummaryStyle { self == .journal ? .journal : .general }
    /// Journal sections read as plain entries: no "Open in Granola" line.
    var includesSourceLink: Bool { self != .journal }
}

extension GranolaNoteDetail {
    /// An empty Markdown field must not hide Granola's plain-text summary.
    var savedSummary: String? {
        [summaryMarkdown, summaryText].compactMap {
            $0?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        }.first
    }

    /// Longest entry kept, cut at a paragraph boundary.
    static let maximumJournalEntry = 20_000

    /// Granola's own saved note, normalized exactly as earlier builds imported it verbatim as
    /// a journal entry: used now only to recognize those imports (new Journal entry imports
    /// are always Claude's, from the transcript). Nil when it has no prose. Drops a leading
    /// H1/H2 equal to the title, turns other headings (bare `##` too) into bold lines with
    /// `*`/`_` escaped so the journal's `##`/`###` structure holds, normalizes line endings,
    /// collapses runs of blank lines and keeps at most 20,000 characters. Fenced code is left
    /// as written.
    func journalEntry(title: String) -> String? {
        [summaryMarkdown, summaryText].lazy.compactMap { $0.flatMap { Self.journalEntry($0, title: title) } }.first
    }

    static func journalEntry(_ text: String, title: String) -> String? {
        func headingText(_ line: String) -> (level: Int, text: String)? {
            guard let match = line.wholeMatch(of: #/ {0,3}(#{1,6})(?:[ \t]+(.*?))?(?:[ \t]+#+)?[ \t]*/#) else { return nil }
            return (match.1.count, String(match.2 ?? "").trimmingCharacters(in: .whitespaces))
        }
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "\n")
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = lines.first, let heading = headingText(first), heading.level <= 2,
           heading.text.trimmingCharacters(in: CharacterSet(charactersIn: "#").union(.whitespaces))
               .caseInsensitiveCompare(cleanTitle) == .orderedSame {
            lines.removeFirst()
        }
        var fence: String?
        lines = lines.map { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if trimmed.hasPrefix(open) { fence = nil }
                return line
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { fence = String(trimmed.prefix(3)); return line }
            guard let heading = headingText(line) else { return line }
            let escaped = heading.text.replacingOccurrences(of: "*", with: "\\*").replacingOccurrences(of: "_", with: "\\_")
            return escaped.isEmpty ? "" : "**\(escaped)**"
        }
        let body = capped(lines.joined(separator: "\n")
            .replacing(#/\n(?:[ \t]*\n){2,}/#, with: "\n\n")
            .trimmingCharacters(in: .whitespacesAndNewlines))
        return body.isEmpty ? nil : body
    }

    /// At most `maximumJournalEntry` characters, ending at the last blank line outside a
    /// fence that fits (else the last line break that fits, else a hard cut). Nothing is appended.
    private static func capped(_ body: String) -> String {
        guard body.count > maximumJournalEntry else { return body }
        var length = 0
        var paragraphEnd: Int?
        var lineEnd: Int?
        var fence: String?
        for line in body.components(separatedBy: "\n") {
            guard length + line.count <= maximumJournalEntry else { break }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if trimmed.hasPrefix(open) { fence = nil }
            } else if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fence = String(trimmed.prefix(3))
            }
            length += line.count
            if fence == nil {
                lineEnd = length
                if trimmed.isEmpty { paragraphEnd = length }
            }
            length += 1
        }
        let cut = paragraphEnd ?? lineEnd ?? maximumJournalEntry
        return String(body.prefix(cut)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum GranolaImportError: LocalizedError {
    case noClaude, noTranscript
    var errorDescription: String? {
        switch self {
        case .noClaude: "Add your Claude API key in Library AI settings to import summaries. No session was added."
        case .noTranscript: "Granola has no transcript for this meeting yet. No content was added; sync again later."
        }
    }
}

/// Lazily acquires Claude only for Summary and Journal entry imports. Context changes prevent
/// further requests and writes; Transcript imports never need a Claude key.
@MainActor
final class GranolaImportContext {
    let request: () -> AIRequest?
    let isCurrent: () -> Bool
    init(request: @escaping () -> AIRequest?, isCurrent: @escaping () -> Bool) {
        self.request = request; self.isCurrent = isCurrent
    }
    func check() throws {
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
    }
    func summarize(title: String, transcript: [GranolaTranscriptEntry], style: GranolaImportStyle,
                   summaryStyle: TranscriptSummaryStyle? = nil, firstPerson: Bool = true,
                   progress: (String) -> Void = { _ in }) async throws -> String {
        try check()
        let text = TherapyNotesCollection.transcriptParagraphs(transcript)
        guard !text.isEmpty else { throw GranolaImportError.noTranscript }
        guard let request = request() else { throw GranolaImportError.noClaude }
        let session = TranscriptSections.Session(title: title, text: text, insertion: 0,
            level: 2, needsTranscriptHeading: false, source: .transcript)
        let summary = try await TranscriptSummaryEngine(request: request)
            .summarize(session, style: summaryStyle ?? style.summaryStyle, firstPerson: firstPerson,
                       isCurrent: isCurrent, progress: progress)
        try check()
        return summary
    }
}
