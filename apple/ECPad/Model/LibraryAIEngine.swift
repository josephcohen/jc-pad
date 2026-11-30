import Foundation
import OSLog

struct AIEvidence: Codable, Equatable, Hashable, Sendable {
    var chunkID: String
    var quote: String
}
struct AIChunkSummary: Codable, Equatable, Sendable {
    var id: String
    var summary: String
    var evidence: [AIEvidence]
}
/// A virtual folder: a view of notes by theme. Files on disk never move.
struct AIFolder: Codable, Equatable, Identifiable, Sendable {
    /// Notes the taxonomy does not fit, and notes not yet analyzed, show under this name.
    static let unsortedName = "Unsorted"
    static let unsortedID = "unsorted"
    var name: String
    var explanation: String
    /// Library-relative note paths; each analyzed note is in at most one folder.
    var paths: [String]
    var id: String { Self.id(for: name) }
    static func id(for name: String) -> String {
        GranolaLedger.hash(name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))).prefix(24).description
    }
}
struct AIInsight: Codable, Equatable, Identifiable, Sendable {
    var title: String
    var body: String
    var evidence: [AIEvidence]
    var id: String { GranolaLedger.hash(title + body) }
}
struct AIIndexState: Codable, Sendable {
    var schema = Self.currentSchema
    var model = AIModels.standard.reading
    var summaries: [String: AIChunkSummary] = [:]
    var folders: [AIFolder] = []
    var fingerprint: String?
    var updated: Date?
    /// Passages whose summary failed twice. Skipped until Refresh clears them.
    var failedChunkIDs: Set<String> = []
    /// The corpus fingerprint when the folder taxonomy was last built from scratch.
    var taxonomyFingerprint: String?
    /// Note path -> digest revision at its last folder assignment (absent: unassigned).
    var noteRevisions: [String: String] = [:]

    /// 2: folders replace collections. A schema-1 cache keeps its passage summaries
    /// (same shape) and drops its collections, so an upgrade does not re-read every passage.
    static let currentSchema = 2
    enum CodingKeys: String, CodingKey {
        case schema, model, summaries, folders, fingerprint, updated, failedChunkIDs, taxonomyFingerprint, noteRevisions
    }

    static func load(_ url: URL, model: String) throws -> Self {
        guard FileManager.default.fileExists(atPath: url.path) else { return Self(model: model) }
        let data = try MaterializedFile.read(url)
        // One decode of the whole file (fields it lacks take their defaults); the header path
        // below only for a file that does not decode whole.
        if let whole = try? JSONDecoder().decode(Self.self, from: data) {
            guard whole.model == model else { return Self(model: model) }
            if whole.schema == 1 {
                var state = Self(model: model)
                state.summaries = whole.summaries
                return state
            }
            guard whole.schema == currentSchema else { return Self(model: model) }
            return whole
        }
        struct Header: Decodable { let schema: Int; let model: String }
        let header = try JSONDecoder().decode(Header.self, from: data)
        guard header.model == model else { return Self(model: model) }
        if header.schema == 1 {
            struct Legacy: Decodable { var summaries: [String: AIChunkSummary]? }
            var state = Self(model: model)
            state.summaries = (try? JSONDecoder().decode(Legacy.self, from: data))?.summaries ?? [:]
            return state
        }
        guard header.schema == currentSchema else { return Self(model: model) }
        return try JSONDecoder().decode(Self.self, from: data)
    }
    func save(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

extension AIIndexState {
    /// Fields added after a cache was written decode to their defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        schema = try c.decode(Int.self, forKey: .schema)
        model = try c.decode(String.self, forKey: .model)
        summaries = try c.decodeIfPresent([String: AIChunkSummary].self, forKey: .summaries) ?? [:]
        folders = try c.decodeIfPresent([AIFolder].self, forKey: .folders) ?? []
        fingerprint = try c.decodeIfPresent(String.self, forKey: .fingerprint)
        updated = try c.decodeIfPresent(Date.self, forKey: .updated)
        failedChunkIDs = try c.decodeIfPresent(Set<String>.self, forKey: .failedChunkIDs) ?? []
        taxonomyFingerprint = try c.decodeIfPresent(String.self, forKey: .taxonomyFingerprint)
        noteRevisions = try c.decodeIfPresent([String: String].self, forKey: .noteRevisions) ?? [:]
    }
}

/// Every request has a bounded context. All chunk summaries are considered for
/// grouping and retrieval; no prefix of the library stands in for the whole.
@MainActor
struct LibraryAIEngine {
    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "ai-analysis")
    let request: AIStructuredRequest
    /// Summary requests stay well inside the output limit: a character budget and a passage cap.
    static let summaryBudget = 18_000
    static let summaryBatchLimit = 4
    /// Folder passes: digests per taxonomy request, per assignment request, and digest length.
    static let taxonomyBatch = 60
    static let assignmentBatch = 40
    static let digestLimit = 600
    static let maxFolders = 15
    /// A tiny library does not rebuild its taxonomy on every edit: a rebuild needs this many changed notes.
    static let rebuildMinimum = 3

    init(structured request: @escaping AIStructuredRequest) { self.request = request }
    /// Schema-unaware transports (tests, plain clients) ignore the requested shape.
    init(request: @escaping AIRequest) { self.request = { system, input, _ in try await request(system, input) } }

    static let correction = """

    Your previous reply could not be used. Return only JSON that matches the required schema:
    copy source ids exactly, include every supplied source, and quote source text verbatim.
    """
    /// The persona-free system preamble; same bytes as before `AIPrompts` existed.
    static let safety = AIPrompts.safetyCore + " " + AIPrompts.jsonRules

    static func fingerprint(_ chunks: [AIChunk]) -> String {
        GranolaLedger.hash(chunks.map(\.id).sorted().joined(separator: "\n"))
    }
    static func status(failed: Int) -> String {
        failed == 0 ? "Up to date" : "Up to date · \(failed) \(failed == 1 ? "passage" : "passages") could not be analyzed; Refresh retries them"
    }
    /// Groups passages by a character budget, never more than `summaryBatchLimit` per request.
    static func summaryBatches(_ chunks: [AIChunk]) -> [[AIChunk]] {
        var batches: [[AIChunk]] = []
        var current: [AIChunk] = []
        var size = 0
        for chunk in chunks {
            let cost = chunk.text.count + chunk.title.count + chunk.path.count
            if !current.isEmpty && (current.count == summaryBatchLimit || size + cost > summaryBudget) {
                batches.append(current)
                current = []
                size = 0
            }
            current.append(chunk)
            size += cost
        }
        if !current.isEmpty { batches.append(current) }
        return batches
    }
    static func validEvidence(_ evidence: [AIEvidence], chunks: [AIChunk]) -> [AIEvidence] {
        let byID = Dictionary(chunks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var seen = Set<AIEvidence>()
        return evidence.filter {
            guard !$0.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  $0.quote.count <= 700, let chunk = byID[$0.chunkID],
                  chunk.text.range(of: $0.quote, options: .literal) != nil else { return false }
            return seen.insert($0).inserted
        }
    }

    private func json<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }
    /// Decodes a reply, tolerating Markdown fences or commentary around one JSON object.
    /// Logs only the reply's shape (length, first character class, fenced), never its text.
    static func decode<T: Decodable>(_ type: T.Type, _ raw: String) throws -> T {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value = try? JSONDecoder().decode(type, from: Data(clean.utf8)) { return value }
        let fenced = clean.contains("```")
        var candidates: [String] = []
        if fenced {
            candidates.append(clean.components(separatedBy: .newlines)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }.joined(separator: "\n"))
        }
        if let open = clean.firstIndex(of: "{"), let close = clean.lastIndex(of: "}"), open < close {
            candidates.append(String(clean[open...close]))
        }
        for candidate in candidates {
            if let value = try? JSONDecoder().decode(type, from: Data(candidate.utf8)) {
                log.notice("Library AI reply recovered: \(clean.count, privacy: .public) characters, fenced=\(fenced, privacy: .public).")
                return value
            }
        }
        let start: String = switch clean.first {
        case nil: "empty"
        case "{"?: "brace"
        case "["?: "bracket"
        case "`"?: "fence"
        case let c? where c.isLetter: "letter"
        default: "other"
        }
        log.error("Library AI reply rejected: JSON shape; \(clean.count, privacy: .public) characters, starts with \(start, privacy: .public), fenced=\(fenced, privacy: .public).")
        throw LibraryAIError.invalidResponse
    }
    private func decode<T: Decodable>(_ type: T.Type, _ raw: String) throws -> T { try Self.decode(type, raw) }

    /// One request, retried once with a correction line when the reply is unusable.
    /// Connection and HTTP errors propagate untouched.
    private func retrying<T>(_ step: String, _ isCurrent: () -> Bool, _ body: (_ correction: String) async throws -> T) async throws -> T {
        try check(isCurrent)
        do { return try await body("") } catch let error as LibraryAIError where error.isUnusableReply {
            Self.log.error("Library AI \(step, privacy: .public) reply unusable (\(error.code, privacy: .public)); retrying once.")
            try check(isCurrent)
            return try await body(Self.correction)
        }
    }
    /// Like `retrying`, but a second unusable reply skips the step instead of pausing the run.
    private func skippable<T>(_ step: String, _ isCurrent: () -> Bool, _ body: (_ correction: String) async throws -> T) async throws -> T? {
        do { return try await retrying(step, isCurrent, body) } catch let error as LibraryAIError where error.isUnusableReply {
            Self.log.error("Library AI \(step, privacy: .public) skipped after two unusable replies (\(error.code, privacy: .public)).")
            return nil
        }
    }
    private func check(_ isCurrent: () -> Bool) throws {
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
    }

    /// Summary requests in flight at once during the first read of a library.
    nonisolated static let summaryConcurrency = 6

    /// `reorganize` rebuilds the folder taxonomy even when the notes are unchanged.
    /// Folders first: a library without folders (first read, or Reorganize) is sorted from each
    /// note's summaries or, before they exist, its title and opening text, and published before
    /// the slow summary pass. Requests run `concurrency` at a time; results are applied here, on
    /// the main actor, as each one finishes, so `state` and `publish` are never touched by a child task.
    /// `progress` reports notes sorted of notes to sort while a full folder pass runs.
    func analyze(chunks: [AIChunk], previous: AIIndexState, reorganize: Bool = false,
                 concurrency: Int = summaryConcurrency, isCurrent: () -> Bool,
                 progress: (Int, Int) -> Void = { _, _ in },
                 publish: (AIIndexState, String) throws -> Void) async throws -> AIIndexState {
        var state = previous
        let ids = Set(chunks.map(\.id))
        state.summaries = state.summaries.filter { ids.contains($0.key) }
        state.failedChunkIDs.formIntersection(ids)
        let fingerprint = Self.fingerprint(chunks)
        if !reorganize && state.fingerprint == fingerprint
            && chunks.allSatisfy({ state.summaries[$0.id] != nil || state.failedChunkIDs.contains($0.id) }) { return state }
        state.fingerprint = nil
        var reorganize = reorganize
        if !chunks.isEmpty && (reorganize || state.folders.isEmpty) {
            state = try await organize(Self.notes(chunks, state.summaries), state: state, fingerprint: fingerprint,
                                       reorganize: reorganize, concurrency: concurrency, isCurrent: isCurrent,
                                       progress: progress, publish: publish)
            try check(isCurrent)
            try publish(state, "Folders ready · reading notes…")
            // Summaries arriving later never rebuild this taxonomy: notes keep their revisions.
            reorganize = false
        }
        let missing = chunks.filter { state.summaries[$0.id] == nil && !state.failedChunkIDs.contains($0.id) }
        let limit = max(1, concurrency)
        let parallel = limit > 1 ? " · up to \(limit) at a time" : ""
        try await withThrowingTaskGroup(of: SummaryBatch.self) { group in
            var queue = Self.summaryBatches(missing)[...]
            func launch() {
                guard let batch = queue.popFirst() else { return }
                group.addTask { @MainActor in try await summarize(batch) }
            }
            try check(isCurrent)
            for _ in 0..<limit { launch() }
            while let result = try await group.next() {
                // A stale or cancelled run launches nothing more and never publishes; in-flight replies are discarded.
                do { try check(isCurrent) } catch { group.cancelAll(); throw error }
                for summary in result.summaries { state.summaries[summary.id] = summary }
                state.failedChunkIDs.formUnion(result.failed)
                try publish(state, "Reading notes · \(state.summaries.count) of \(chunks.count) passages" + parallel)
                launch()
            }
        }
        try check(isCurrent)
        if chunks.isEmpty {
            state.folders = []; state.noteRevisions = [:]
        } else {
            state = try await organize(Self.notes(chunks, state.summaries), state: state, fingerprint: fingerprint,
                                       reorganize: reorganize, concurrency: concurrency, isCurrent: isCurrent,
                                       progress: progress, publish: publish)
            // Connections across notes are written by `InsightsEngine` (Patterns and tensions), dated.
        }
        try check(isCurrent)
        state.fingerprint = fingerprint
        state.updated = Date()
        try publish(state, Self.status(failed: state.failedChunkIDs.count))
        return state
    }

    private struct SummaryBatch: Sendable {
        let summaries: [AIChunkSummary]
        let failed: [String]
    }
    /// One summary batch: a request, one retry for the passages it missed, then skip the rest.
    private func summarize(_ batch: [AIChunk]) async throws -> SummaryBatch {
        var pending = batch
        var summaries: [AIChunkSummary] = []
        // One request for the whole batch; an unusable or truncated reply (for example the
        // output token limit) never escapes the batch. Missed passages are then retried one
        // request each, so a single oversized reply cannot fail its neighbours again.
        func attempt(_ group: [AIChunk], correction: String) async throws -> [AIChunkSummary] {
            try Task.checkCancellation()
            let raw: String
            do {
                raw = try await request(Self.safety + """

                Summarize EACH source chunk, preserving salient people, events, dates, topics, open
                questions and the author's expressed views. Maximum 700 characters per summary.
                Include 1–3 exact supporting quotes from that same chunk, each at most 240 characters.
                Schema: {"summaries":[{"id":"source id","summary":"...","evidence":[{"chunkID":"source id","quote":"exact text"}]}]}.
                Do not omit any source. These are pieces of longer notes, not independent meetings.
                """ + correction, json(group), LibraryAIFormat.summaries)
            } catch let error as LibraryAIError where error.isUnusableReply {
                Self.log.error("Library AI summary request unusable (\(error.code, privacy: .public)) for \(group.count, privacy: .public) passages.")
                return []
            }
            try Task.checkCancellation()
            return validSummaries(raw, for: group)
        }
        let first = try await attempt(pending, correction: "")
        summaries += first
        let done = Set(first.map(\.id))
        pending.removeAll { done.contains($0.id) }
        if !pending.isEmpty {
            Self.log.error("Library AI summary batch: \(batch.count - pending.count, privacy: .public) of \(batch.count, privacy: .public) passages usable; retrying the rest one at a time.")
            var still: [AIChunk] = []
            for chunk in pending {
                let retry = try await attempt([chunk], correction: Self.correction)
                if retry.isEmpty { still.append(chunk) } else { summaries += retry }
            }
            pending = still
        }
        if !pending.isEmpty {
            Self.log.error("Library AI skipped \(pending.count, privacy: .public) passages after two unusable replies.")
        }
        return SummaryBatch(summaries: summaries, failed: pending.map(\.id))
    }

    /// The usable summaries in a reply: known id, nonempty, and at least one exact quote.
    private func validSummaries(_ raw: String, for batch: [AIChunk]) -> [AIChunkSummary] {
        struct Reply: Decodable { let summaries: [AIChunkSummary] }
        guard let reply = try? decode(Reply.self, raw) else { return [] }
        return batch.compactMap { chunk in
            guard var summary = reply.summaries.first(where: { $0.id == chunk.id }) else { return nil }
            summary.summary = String(summary.summary.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1400))
            summary.evidence = Self.validEvidence(summary.evidence, chunks: [chunk])
            return summary.summary.isEmpty || summary.evidence.isEmpty ? nil : summary
        }
    }

    private struct Digest: Encodable {
        let id: String
        let title: String
        let path: String
        let summary: String
    }
    private func digests(_ chunks: [AIChunk], _ summaries: [String: AIChunkSummary]) -> [Digest] {
        chunks.compactMap { chunk in summaries[chunk.id].map { Digest(id: chunk.id, title: chunk.title, path: chunk.path, summary: $0.summary) } }
    }

    // MARK: Folders

    /// One digest per note: its passage summaries in order, truncated. A note without any
    /// summary yet stands in with its title and opening text, so folders never wait for summaries.
    struct NoteDigest: Equatable, Sendable {
        let path: String
        let title: String
        let summary: String
        /// Changes when the note's text (its passages) changes, never when summaries arrive.
        let revision: String
    }
    static func notes(_ chunks: [AIChunk], _ summaries: [String: AIChunkSummary]) -> [NoteDigest] {
        var order: [String] = []
        var byPath: [String: [AIChunk]] = [:]
        for chunk in chunks {
            if byPath[chunk.path] == nil { order.append(chunk.path) }
            byPath[chunk.path, default: []].append(chunk)
        }
        return order.compactMap { path in
            let passages = byPath[path] ?? []
            guard let first = passages.first else { return nil }
            let summarized = passages.compactMap { summaries[$0.id]?.summary }
            let text = summarized.isEmpty ? passages.map(\.text).joined(separator: "\n") : summarized.joined(separator: " ")
            return NoteDigest(path: path, title: first.title, summary: String(text.prefix(digestLimit)),
                              revision: GranolaLedger.hash(passages.map(\.id).joined(separator: "\n")))
        }
    }

    private struct DigestRow: Encodable { let id: String; let title: String; let summary: String }
    private func rows(_ notes: [NoteDigest]) -> [DigestRow] {
        notes.enumerated().map { DigestRow(id: "n\($0.offset + 1)", title: $0.element.title, summary: $0.element.summary) }
    }
    private static func clean(_ folders: [AIFolder]) -> [AIFolder] {
        var seen = Set<String>()
        return folders.compactMap { folder in
            let name = String(folder.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
            guard !name.isEmpty, AIFolder.id(for: name) != AIFolder.id(for: AIFolder.unsortedName),
                  seen.insert(AIFolder.id(for: name)).inserted else { return nil }
            return AIFolder(name: name, explanation: String(folder.explanation.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160)), paths: [])
        }
    }

    /// Two passes. A full run (no taxonomy yet, more than a quarter and at least
    /// `rebuildMinimum` of the notes new or changed, or an explicit Reorganize) proposes themes in batches, merges them into one
    /// taxonomy and assigns every note; otherwise only new or changed notes are assigned
    /// against the existing taxonomy. Every analyzed note ends in exactly one folder or Unsorted.
    private func organize(_ notes: [NoteDigest], state previous: AIIndexState, fingerprint: String, reorganize: Bool,
                          concurrency: Int, isCurrent: () -> Bool, progress: (Int, Int) -> Void,
                          publish: (AIIndexState, String) throws -> Void) async throws -> AIIndexState {
        var state = previous
        let live = Set(notes.map(\.path))
        state.noteRevisions = state.noteRevisions.filter { live.contains($0.key) }
        for i in state.folders.indices { state.folders[i].paths.removeAll { !live.contains($0) } }
        let changed = notes.filter { state.noteRevisions[$0.path] != $0.revision }
        let full = reorganize || state.folders.isEmpty || (changed.count * 4 > notes.count && changed.count >= Self.rebuildMinimum)
        guard full || !changed.isEmpty, !notes.isEmpty else { return state }
        var folders = state.folders
        var revisions = state.noteRevisions
        if full {
            progress(0, notes.count)
            folders = try await taxonomy(notes, concurrency: concurrency, isCurrent: isCurrent)
            revisions = [:]
            Self.log.notice("Library AI taxonomy: \(folders.count, privacy: .public) folders for \(notes.count, privacy: .public) notes.")
        } else {
            Self.log.notice("Library AI assigning \(changed.count, privacy: .public) new or changed notes to \(folders.count, privacy: .public) folders.")
        }
        let targets = full ? notes : changed
        var done = 0
        let catalog = folders
        _ = try await parallel(targets.batches(of: Self.assignmentBatch), limit: concurrency, isCurrent: isCurrent, each: { _, batch, assigned in
            done += batch.count
            if full { progress(done, targets.count) }
            guard let assigned else { return }
            for (note, name) in zip(batch, assigned) {
                for i in folders.indices { folders[i].paths.removeAll { $0 == note.path } }
                if let name, let i = folders.firstIndex(where: { $0.name == name }) { folders[i].paths.append(note.path) }
                revisions[note.path] = note.revision
            }
            if !full {
                state.folders = folders; state.noteRevisions = revisions
                try publish(state, "Sorting notes · \(done) of \(targets.count)")
            }
        }) { batch in try await assign(batch, to: catalog) }
        for i in folders.indices { folders[i].paths.sort() }
        state.folders = folders
        state.noteRevisions = revisions
        if full { state.taxonomyFingerprint = fingerprint }
        return state
    }

    /// Runs `body` over `items`, at most `limit` at a time; `each` sees every result on the main
    /// actor as it arrives (index, item, result). A stale run cancels what is in flight and throws.
    private func parallel<Item: Sendable, Result: Sendable>(_ items: [Item], limit: Int, isCurrent: () -> Bool,
                                                            each: (Int, Item, Result) throws -> Void = { _, _, _ in },
                                                            _ body: @escaping @MainActor (Item) async throws -> Result) async throws -> [Result] {
        var results = [Result?](repeating: nil, count: items.count)
        try await withThrowingTaskGroup(of: (Int, Result).self) { group in
            var next = 0
            func launch() {
                guard next < items.count else { return }
                let index = next, item = items[index]
                next += 1
                group.addTask { @MainActor in (index, try await body(item)) }
            }
            try check(isCurrent)
            for _ in 0..<max(1, limit) { launch() }
            while let (index, result) = try await group.next() {
                do { try check(isCurrent) } catch { group.cancelAll(); throw error }
                results[index] = result
                try each(index, items[index], result)
                launch()
            }
        }
        return results.compactMap { $0 }
    }

    private struct Theme: Codable, Sendable { let name: String; let explanation: String; let noteCount: Int }
    private func taxonomy(_ notes: [NoteDigest], concurrency: Int, isCurrent: () -> Bool) async throws -> [AIFolder] {
        struct Themes: Decodable { let themes: [Theme] }
        let replies = try await parallel(notes.batches(of: Self.taxonomyBatch), limit: concurrency, isCurrent: isCurrent) { batch in
            try await skippable("theme discovery", { true }) { correction in
                let raw = try await request(Self.safety + """

                Propose the themes these notes fall into, as candidate folders for organizing a
                personal library. Names are short plain nouns or noun phrases (at most 40 characters),
                never filenames. Explanations at most 160 characters. noteCount is how many of these
                notes fit the theme. Prefer broad, durable themes over one-off topics. At most 12 themes.
                """ + correction, json(rows(batch)), LibraryAIFormat.themes)
                try Task.checkCancellation()
                return try decode(Themes.self, raw).themes
            }
        }
        let candidates = replies.flatMap { Array(($0 ?? []).prefix(12)) }
        guard !candidates.isEmpty else { return [] }
        struct Proposal: Decodable { let name: String; let explanation: String }
        struct Folders: Decodable { let folders: [Proposal] }
        let small = notes.count < 20
        let merged = try await skippable("taxonomy merge", isCurrent) { correction in
            let raw = try await request(Self.safety + """

            These candidate themes were proposed for different batches of one library of \(notes.count) notes.
            Merge them into ONE final set of folders: \(small ? "between 2 and 6" : "between 6 and 15") folders.
            Merge near-synonyms and overlapping themes. Drop themes that would hold fewer than \(small ? 2 : 3) notes.
            Each note will later go into exactly one folder, so folders must not overlap.
            Names are short plain nouns or noun phrases (at most 40 characters), never filenames, and never "Unsorted".
            Explanations at most 160 characters.
            """ + correction, json(candidates), LibraryAIFormat.folders)
            try check(isCurrent)
            return try decode(Folders.self, raw).folders.map { AIFolder(name: $0.name, explanation: $0.explanation, paths: []) }
        }
        // Without a usable merge, the most common candidates still make a usable taxonomy.
        let fallback = candidates.sorted { $0.noteCount > $1.noteCount }.map { AIFolder(name: $0.name, explanation: $0.explanation, paths: []) }
        return Array(Self.clean(merged ?? fallback).prefix(Self.maxFolders))
    }

    /// One folder name (nil: Unsorted) per note, in order; nil when the batch stayed unusable.
    /// Runs inside `parallel`, which checks the run is current between replies.
    private func assign(_ batch: [NoteDigest], to folders: [AIFolder]) async throws -> [String?]? {
        guard !folders.isEmpty else { return batch.map { _ in nil } }
        struct Assignment: Decodable { let id: String; let folder: String }
        struct Reply: Decodable { let assignments: [Assignment] }
        let catalog = folders.map { "- \($0.name): \($0.explanation)" }.joined(separator: "\n")
        let names = folders.map(\.name)
        let input = rows(batch)
        guard let reply = try await skippable("folder assignment", { true }, { correction in
            let raw = try await request(Self.safety + """

            Put EACH note into exactly one of these folders, choosing the best fit by meaning.
            Use "\(AIFolder.unsortedName)" only when no folder fits. Copy note ids and folder names exactly.
            Folders:
            """ + "\n" + catalog + correction, json(input), LibraryAIFormat.assignments(names))
            try Task.checkCancellation()
            return try decode(Reply.self, raw)
        }) else { return nil }
        let byFold = Dictionary(names.map { (AIFolder.id(for: $0), $0) }, uniquingKeysWith: { a, _ in a })
        let chosen = Dictionary(reply.assignments.map { ($0.id, $0.folder) }, uniquingKeysWith: { a, _ in a })
        // Unknown names and missing notes land in Unsorted.
        return input.map { row in chosen[row.id].flatMap { byFold[AIFolder.id(for: $0.trimmingCharacters(in: .whitespaces))] } }
    }

    /// The passages most relevant to `question` (at most 12), chosen by this engine's model from
    /// every passage summary, hierarchically; empty when none is relevant.
    func selectSources(question: String, chunks: [AIChunk], summaries: [String: AIChunkSummary],
                       isCurrent: () -> Bool) async throws -> [AIChunk] {
        var candidates: [Digest] = []
        for batch in digests(chunks, summaries).batches(of: 36) {
            candidates += try await select(question, from: batch, limit: 6, isCurrent: isCurrent)
        }
        // Hierarchical selection considers every summary, then bounds raw passage context.
        while candidates.count > 12 {
            var reduced: [Digest] = []
            for batch in candidates.batches(of: 36) {
                reduced += try await select(question, from: batch, limit: min(6, max(1, batch.count / 2)), isCurrent: isCurrent)
            }
            candidates = reduced
        }
        guard !candidates.isEmpty else { return [] }
        let selectedIDs = Set(candidates.map(\.id))
        return chunks.filter { selectedIDs.contains($0.id) }
    }

    func answer(_ question: String, chunks: [AIChunk], summaries: [String: AIChunkSummary],
                crossNote: Bool = false, isCurrent: () -> Bool) async throws -> [AIInsight] {
        // Selected ids are chunk ids, so sources are empty exactly when nothing was selected.
        let sources = try await selectSources(question: question, chunks: chunks, summaries: summaries, isCurrent: isCurrent)
        guard !sources.isEmpty else { return [] }
        return try await retrying("answer", isCurrent) { correction in
            let raw = try await request(Self.safety + """

            Answer the user's question using only the supplied original passages. Each insight is one
            coherent claim or connection, with exact quotes that directly support its body. Preserve
            uncertainty and disagreements. A connection is a hypothesis, not a diagnosis or established
            causal fact. If support is missing, return an empty insights array. Do not use Markdown links.
            Schema: {"insights":[{"title":"...","body":"...","evidence":[{"chunkID":"source id","quote":"exact passage"}]}]}.
            \(crossNote ? "Every insight must connect at least TWO DIFFERENT source notes." : "Each claim must have supporting evidence.")
            Question: \(question)
            """ + correction, json(sources), LibraryAIFormat.insights)
            try check(isCurrent)
            return try groundedInsights(raw, sources: sources, crossNote: crossNote)
        }
    }

    private func groundedInsights(_ raw: String, sources: [AIChunk], crossNote: Bool) throws -> [AIInsight] {
        struct Reply: Decodable { let insights: [AIInsight] }
        let reply = try decode(Reply.self, raw)
        var insights: [AIInsight] = []
        for var insight in reply.insights.prefix(8) {
            let evidence = Self.validEvidence(insight.evidence, chunks: sources)
            guard !evidence.isEmpty, evidence.count == Set(insight.evidence).count,
                  !insight.body.isEmpty, insight.body.count <= 8000 else { throw LibraryAIError.ungrounded }
            if crossNote {
                let cited = Set(evidence.map(\.chunkID))
                guard Set(sources.filter { cited.contains($0.id) }.map(\.path)).count >= 2 else { continue }
            }
            insight.evidence = evidence
            insights.append(insight)
        }
        return insights
    }

    private func select(_ question: String, from summaries: [Digest], limit: Int, isCurrent: () -> Bool) async throws -> [Digest] {
        struct Reply: Decodable { let ids: [String] }
        // A selection batch that stays unusable contributes nothing rather than failing the answer.
        let reply = try await skippable("selection", isCurrent) { correction in
            let raw = try await request(Self.safety + """

            Select up to \(limit) source IDs most relevant to the question, using semantic meaning,
            not just shared keywords. For cross-note synthesis choose complementary evidence from
            different notes. Return {"ids":["source id"]}; use [] when none are relevant.
            Question: \(question)
            """ + correction, json(summaries), LibraryAIFormat.ids)
            try check(isCurrent)
            return try decode(Reply.self, raw)
        }
        let selected = Set((reply?.ids ?? []).prefix(limit))
        return summaries.filter { selected.contains($0.id) }
    }
}

private extension Array {
    func batches(of size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
