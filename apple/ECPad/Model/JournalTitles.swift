import Foundation

/// Prose extraction shared by margin notes and transcript exclusion.
@MainActor
enum JournalTitles {
    /// The writer's lines of a section body, trimmed, with blank lines kept between paragraphs.
    /// A full transcript (`TranscriptFold`) is never prose, even without its excerpts label.
    static func prose(of body: String) -> String {
        let summaryHeadings = Set(TranscriptSummaryStyle.allCases.map { $0.heading.lowercased() })
        let summaryLabels = Set(TranscriptSummaryStyle.allCases.map { "**\($0.heading)**".lowercased() })
        var kept: [String] = []
        var skipBelowLevel: Int?   // inside a Claude block opened by a heading of this level
        var inLabeledSummary = false
        var inExcerpts = false
        var inFence = false
        for raw in TranscriptFold.removing(from: body).components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") { inFence.toggle() }
            if !inFence, let level = headingLevel(raw) {
                inLabeledSummary = false
                inExcerpts = false
                if let skip = skipBelowLevel, level > skip { continue }
                skipBelowLevel = nil
                let title = line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces).lowercased()
                if summaryHeadings.contains(title) { skipBelowLevel = level }
                continue
            }
            if skipBelowLevel != nil || inLabeledSummary { continue }
            if summaryLabels.contains(line.lowercased()) { inLabeledSummary = true; continue }
            if line == TranscriptSummaryEngine.excerptsHeading { inExcerpts = true; continue }
            if inExcerpts {
                if line.isEmpty || line.hasPrefix(">") { continue }
                inExcerpts = false
            }
            if line.hasPrefix("[Open in Granola](") { continue }
            kept.append(line)
        }
        var text = kept.joined(separator: "\n")
        while text.contains("\n\n\n") { text = text.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// An ATX heading's level (up to three leading spaces), else nil.
    static func headingLevel(_ line: String) -> Int? {
        let unindented = line.drop(while: { $0 == " " })
        guard line.count - unindented.count <= 3 else { return nil }
        let hashes = unindented.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes) else { return nil }
        let rest = unindented.dropFirst(hashes)
        return rest.isEmpty || rest.first == " " || rest.first == "\t" ? hashes : nil
    }

    nonisolated static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace }).filter { $0.contains(where: { $0.isLetter || $0.isNumber }) }.count
    }

    nonisolated static func normalized(_ text: String) -> String {
        text.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).joined(separator: " ")
    }

}
