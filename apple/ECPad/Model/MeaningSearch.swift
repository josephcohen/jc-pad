import Foundation

/// A ⌘K result found by meaning: a passage whose Library AI summary, or the AI folder (theme) it
/// sits in, matches the query although its text does not contain it.
struct MeaningHit: Equatable, Identifiable {
    let chunkID: String
    let path: String
    let title: String
    /// When the passage was written (`yyyy-MM-dd`), if known.
    let day: String?
    let summary: String
    /// Exact text of the passage, to select when opening it.
    let anchor: String
    var id: String { chunkID }
}

/// ⌘K by meaning, without a request: query words (stopwords dropped; a 4+ letter word also
/// matches words it begins) against each passage's summary, its summary quotes, and the name and
/// explanation of its AI folder (journal passages: their own theme). Words rarer across the
/// library weigh more (IDF); a folder match counts half. At least half the query's words must
/// match. Passages whose text contains the query literally are left to the text results.
enum MeaningSearch {
    static let limit = 5
    static let perNote = 2
    static let folderWeight = 0.5

    struct Index {
        fileprivate struct Passage {
            let chunk: AIChunk
            let summary: String
            let anchor: String
            let day: String?
            let words: Set<String>
            let folderWords: Set<String>
        }
        fileprivate var passages: [Passage] = []
        /// Word -> passages whose summary has it.
        fileprivate var frequency: [String: Int] = [:]

        /// `themes`: passage id -> theme name for passages sorted on their own (Insights).
        init(chunks: [AIChunk], summaries: [String: AIChunkSummary], folders: [AIFolder], themes: [String: String] = [:]) {
            var byPath: [String: AIFolder] = [:]
            for folder in folders { for path in folder.paths where byPath[path] == nil { byPath[path] = folder } }
            let byName = Dictionary(folders.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
            for chunk in chunks {
                guard let summary = summaries[chunk.id], !summary.summary.isEmpty else { continue }
                let words = Set(RelatedNotes.tokens(summary.summary + " " + summary.evidence.map(\.quote).joined(separator: " ")))
                let folder = themes[chunk.id].flatMap { byName[$0] } ?? byPath[chunk.path]
                let folderWords = Set(folder.map { RelatedNotes.tokens($0.name + " " + $0.explanation) } ?? [])
                // A summary quote dates the result exactly; else the passage's written day.
                let quote = summary.evidence.first { chunk.text.range(of: $0.quote, options: .literal) != nil }?.quote
                let anchor = quote ?? MeaningSearch.firstLine(chunk.text)
                let day = quote.flatMap { chunk.day(of: $0) } ?? chunk.writtenDay
                passages.append(Passage(chunk: chunk, summary: summary.summary, anchor: anchor, day: day, words: words, folderWords: folderWords))
                for word in words { frequency[word, default: 0] += 1 }
            }
        }
    }

    static func rank(_ query: String, in index: Index, limit: Int = limit) -> [MeaningHit] {
        let terms = Array(Set(RelatedNotes.tokens(query)))
        let literal = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !terms.isEmpty, !index.passages.isEmpty, limit > 0 else { return [] }
        let needed = (terms.count + 1) / 2
        let total = Double(index.passages.count)
        func matches(_ term: String, _ words: Set<String>) -> Bool {
            words.contains(term) || (term.count >= 4 && words.contains { $0.count > term.count && $0.hasPrefix(term) })
        }
        var scored: [(passage: Int, score: Double)] = []
        for (i, passage) in index.passages.enumerated() {
            var score = 0.0, matched = 0
            for term in terms {
                let weight = log(1 + total / Double(max(1, index.frequency[term] ?? 1)))
                if matches(term, passage.words) { score += weight; matched += 1 }
                else if matches(term, passage.folderWords) { score += weight * folderWeight; matched += 1 }
            }
            guard matched >= needed, score > 0,
                  passage.chunk.text.range(of: literal, options: [.caseInsensitive, .diacriticInsensitive]) == nil else { continue }
            scored.append((i, score))
        }
        scored.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            let l = index.passages[a.passage].chunk, r = index.passages[b.passage].chunk
            let ld = index.passages[a.passage].day ?? "", rd = index.passages[b.passage].day ?? ""
            if ld != rd { return ld > rd }
            return (l.path, l.location) < (r.path, r.location)
        }
        var perPath: [String: Int] = [:]
        var hits: [MeaningHit] = []
        for item in scored where hits.count < limit {
            let passage = index.passages[item.passage]
            guard perPath[passage.chunk.path, default: 0] < perNote else { continue }
            perPath[passage.chunk.path, default: 0] += 1
            hits.append(MeaningHit(chunkID: passage.chunk.id, path: passage.chunk.path, title: passage.chunk.title,
                                   day: passage.day,
                                   summary: passage.summary, anchor: passage.anchor))
        }
        return hits
    }

    /// The passage's first non-empty line, at most 120 characters (exact text of the passage).
    static func firstLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        return String(line.prefix(120))
    }
}
