import Foundation

struct RelatedNote: Equatable, Identifiable {
    let path: String
    let title: String
    let score: Double
    /// One muted line: "Same folder · <name>" or "Shares: word, word, word".
    let reason: String
    var id: String { path }
}

/// "More like this" without a request: TF-IDF cosine similarity over each note's
/// title and Library AI passage summaries (the passage's opening text where a
/// summary is missing), plus a small boost for notes in the same AI folder.
enum RelatedNotes {
    static let folderBoost = 0.15
    /// Passage text stands in for a missing summary, bounded like a summary.
    static let fallbackCharacters = 600
    static let stopwords: Set<String> = [
        "the", "and", "for", "are", "but", "not", "you", "your", "all", "any", "can", "had", "her", "was", "one",
        "our", "out", "has", "have", "him", "his", "how", "its", "may", "who", "did", "get", "got", "she", "too",
        "use", "that", "this", "with", "from", "they", "them", "then", "than", "there", "their", "what", "when",
        "where", "which", "while", "will", "would", "could", "should", "about", "into", "also", "just", "been",
        "were", "more", "most", "some", "such", "only", "over", "very", "much", "each", "other", "these", "those",
        "because", "after", "before", "being", "does", "doing", "here", "like", "make", "made", "said", "says",
        "want", "really", "thing", "things", "know", "think", "going", "yes", "yeah", "okay", "note", "notes",
    ]

    /// Weighted term vectors for every note. Building it is the expensive part, so callers
    /// can keep one per index revision and rank any open note against it.
    struct Index {
        fileprivate var paths: [String] = []
        fileprivate var titles: [String] = []
        fileprivate var position: [String: Int] = [:]
        fileprivate var terms: [String] = []
        /// Per note: (term id, TF-IDF weight), and the vector's length.
        fileprivate var vectors: [[(term: Int, weight: Double)]] = []
        fileprivate var norms: [Double] = []

        init(chunks: [AIChunk], summaries: [String: AIChunkSummary]) {
            var texts: [[String]] = []
            for chunk in chunks {
                let note: Int
                if let known = position[chunk.path] { note = known } else {
                    note = paths.count
                    position[chunk.path] = note
                    paths.append(chunk.path)
                    titles.append(chunk.title)
                    texts.append([chunk.title])
                }
                texts[note].append(summaries[chunk.id]?.summary ?? String(chunk.text.prefix(RelatedNotes.fallbackCharacters)))
            }
            // Stopwords map to -1, so each word costs one lookup.
            var vocabulary = Dictionary(uniqueKeysWithValues: RelatedNotes.stopwords.map { ($0, -1) })
            var scratch: [Int] = []
            var frequency: [Int] = []
            var raw: [[(term: Int, count: Int)]] = []
            raw.reserveCapacity(texts.count)
            for noteTexts in texts {
                var touched: [Int] = []
                for text in noteTexts {
                    RelatedNotes.words(in: text) { word in
                        var id = vocabulary[word] ?? -2
                        if id == -1 { return }
                        if id == -2 {
                            id = terms.count
                            vocabulary[word] = id
                            terms.append(word)
                            scratch.append(0)
                            frequency.append(0)
                        }
                        if scratch[id] == 0 { touched.append(id) }
                        scratch[id] += 1
                    }
                }
                // Term-id order makes every sum below, and so every score, deterministic.
                touched.sort()
                raw.append(touched.map { (term: $0, count: scratch[$0]) })
                for id in touched { frequency[id] += 1; scratch[id] = 0 }
            }
            // Smoothed IDF keeps every shared term positive, so small libraries still rank.
            let total = Double(paths.count)
            let idf = frequency.map { log(1 + total / Double(max(1, $0))) }
            vectors.reserveCapacity(raw.count)
            for note in raw {
                let vector = note.map { (term: $0.term, weight: (1 + log(Double($0.count))) * idf[$0.term]) }
                vectors.append(vector)
                norms.append(vector.reduce(0) { $0 + $1.weight * $1.weight }.squareRoot())
            }
        }
    }

    static func rank(for path: String, chunks: [AIChunk], summaries: [String: AIChunkSummary],
                     folders: [AIFolder], limit: Int = 5) -> [RelatedNote] {
        rank(for: path, in: Index(chunks: chunks, summaries: summaries), folders: folders, limit: limit)
    }

    static func rank(for path: String, in index: Index, folders: [AIFolder], limit: Int = 5) -> [RelatedNote] {
        guard limit > 0, let own = index.position[path], index.norms[own] > 0 else { return [] }
        // Dense by term id: one array read per candidate term.
        var target = [Double](repeating: 0, count: index.terms.count)
        for entry in index.vectors[own] { target[entry.term] = entry.weight }
        let targetNorm = index.norms[own]
        var folderByPath: [String: AIFolder] = [:]
        for folder in folders { for member in folder.paths where folderByPath[member] == nil { folderByPath[member] = folder } }
        let ownFolder = folderByPath[path]

        let ownFolderID = ownFolder?.id
        // Keep only the best `limit` (score, then title, then path) instead of sorting every note.
        func before(_ lhs: (note: Int, score: Double, sameFolder: Bool), _ rhs: (note: Int, score: Double, sameFolder: Bool)) -> Bool {
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            let left = index.titles[lhs.note], right = index.titles[rhs.note]
            if left != right { return left.localizedStandardCompare(right) == .orderedAscending }
            return index.paths[lhs.note] < index.paths[rhs.note]
        }
        var scored: [(note: Int, score: Double, sameFolder: Bool)] = []
        for note in index.paths.indices where note != own {
            var dot = 0.0
            for entry in index.vectors[note] { dot += entry.weight * target[entry.term] }
            let norm = index.norms[note]
            let cosine = dot > 0 && norm > 0 ? dot / (norm * targetNorm) : 0
            let sameFolder = ownFolderID != nil && folderByPath[index.paths[note]]?.id == ownFolderID
            let score = cosine + (sameFolder ? folderBoost : 0)
            guard score > 0 else { continue }
            let item = (note: note, score: score, sameFolder: sameFolder)
            if scored.count == limit {
                guard let last = scored.last, item.score >= last.score, before(item, last) else { continue }
                scored.removeLast()
            }
            let slot = scored.firstIndex { before(item, $0) } ?? scored.count
            scored.insert(item, at: slot)
        }
        return scored.prefix(limit).map { item in
            let reason: String
            if item.sameFolder, let folder = ownFolder {
                reason = "Same folder · \(folder.name)"
            } else {
                let shared = index.vectors[item.note].compactMap { entry -> (String, Double)? in
                    target[entry.term] > 0 ? (index.terms[entry.term], target[entry.term] * entry.weight) : nil
                }
                .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
                .prefix(3).map(\.0)
                reason = "Shares: " + shared.joined(separator: ", ")
            }
            let path = index.paths[item.note]
            return RelatedNote(path: path, title: index.titles[item.note], score: item.score, reason: reason)
        }
    }

    /// Lowercased words of three or more letters; Markdown punctuation, digits and stopwords drop out.
    static func tokens(_ text: String) -> [String] {
        var result: [String] = []
        words(in: text) { word in if !stopwords.contains(word) { result.append(word) } }
        return result
    }

    /// Every lowercased word of three or more letters, stopwords included, scanned over UTF-8.
    static func words(in text: String, _ body: (String) -> Void) {
        func emit(_ bytes: UnsafeBufferPointer<UInt8>, folded: Bool, wide: Bool) {
            guard bytes.count >= 3 else { return }
            let word = String(decoding: bytes, as: UTF8.self)
            guard wide else { body(folded ? word.lowercased() : word); return }
            // Non-ASCII runs may hold typographic punctuation (’ —) as well as accented letters.
            for part in word.lowercased().split(whereSeparator: { !$0.isLetter }) where part.count >= 3 { body(String(part)) }
        }
        var text = text
        text.withUTF8 { buffer in
            var start = 0, folded = false, wide = false
            for index in 0..<buffer.count {
                let byte = buffer[index]
                if byte >= 97 && byte <= 122 { continue }
                if byte >= 65 && byte <= 90 { folded = true; continue }
                if byte >= 0x80 { wide = true; continue }
                if index > start { emit(UnsafeBufferPointer(rebasing: buffer[start..<index]), folded: folded, wide: wide) }
                start = index + 1; folded = false; wide = false
            }
            if buffer.count > start { emit(UnsafeBufferPointer(rebasing: buffer[start...]), folded: folded, wide: wide) }
        }
    }
}
