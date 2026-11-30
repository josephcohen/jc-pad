import Foundation
import OSLog

/// Writes the Insights page from Library AI's passages, summaries and folders. Every prompt
/// sees passages ordered by the day they were written, with that day, and today's date; every
/// claim keeps only quotes that verify against the passage text, each with its written day.
/// Month counts are local (`Insights`); sections whose inputs did not change keep their result.
@MainActor
struct InsightsEngine {
    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "ai-insights")
    let request: AIStructuredRequest
    /// The thinking model's transport: patterns (cross-library synthesis) and From Claude.
    let thinking: AIStructuredRequest
    nonisolated static let concurrency = 6
    static let assignmentBatch = 40
    /// This month = the last 30 days; the earlier period it is compared with runs to 90 days back.
    static let recentDays = 30
    static let earlierDays = 90
    static let recentBudget = 40_000
    static let earlierBudget = 12_000
    nonisolated static let digestBudget = 90_000
    /// Early and recent passages sent per theme.
    static let themeSamples = 3
    static let recentKinds = ["This week", "This month", "New", "Open loop"]
    static let hypothesis = "Hypothesis"

    /// `thinking` defaults to `request`: one model for every section.
    init(structured request: @escaping AIStructuredRequest, thinking: AIStructuredRequest? = nil) {
        self.request = request
        self.thinking = thinking ?? request
    }
    init(request: @escaping AIRequest) { self.init(structured: { system, input, _ in try await request(system, input) }) }

    struct Input {
        var chunks: [AIChunk]
        var summaries: [String: AIChunkSummary]
        var folders: [AIFolder]
        var today: Date
        var timeZone: TimeZone = .current
        /// From Claude is written by the thinking model in the persona's voice; both are in its fingerprint.
        var thinkingModel: String = ""
        var persona: AIPersona = .default
    }

    // MARK: Run

    /// `force` (Refresh insights) rewrites every section; otherwise only sections whose inputs changed.
    func run(_ input: Input, previous: InsightsState, force: Bool = false, isCurrent: () -> Bool,
             publish: (InsightsState, String) throws -> Void) async throws -> InsightsState {
        var state = previous
        let today = WrittenDate.day(input.today, input.timeZone)
        let chunks = input.chunks
        let passages = Insights.passages(chunks)
        state.writtenDays = Dictionary(chunks.compactMap { c in c.writtenDay.map { (c.id, $0) } }, uniquingKeysWith: { a, _ in a })
        if force { state.fingerprints = [:] }

        // Passages of multi-day notes get their own theme; other notes take their folder.
        let taxonomy = Insights.taxonomy(input.folders)
        if state.themeTaxonomy != taxonomy { state.passageThemes = [:]; state.themeTaxonomy = taxonomy }
        let live = Set(chunks.map(\.id))
        state.passageThemes = state.passageThemes.filter { live.contains($0.key) }
        let multiDay = Insights.multiDayPaths(chunks)
        let unsorted = input.folders.isEmpty ? [] : chunks.filter {
            multiDay.contains($0.path) && state.passageThemes[$0.id] == nil && input.summaries[$0.id] != nil
        }
        if !unsorted.isEmpty {
            Self.log.notice("Insights sorting \(unsorted.count, privacy: .public) journal passages into \(input.folders.count, privacy: .public) themes.")
            try await parallel(Self.batches(unsorted, Self.assignmentBatch), isCurrent: isCurrent, each: { (batch: [AIChunk], themes: [String?]?) in
                guard let themes else { return }
                for (chunk, theme) in zip(batch, themes) { state.passageThemes[chunk.id] = theme ?? AIFolder.unsortedName }
                try publish(state, "Sorting journal passages…")
            }) { batch in try await assign(batch, summaries: input.summaries, folders: input.folders, today: today) }
        }

        // Themes: local counts now; a change sentence only for themes whose months changed.
        var trends = Insights.themeTrends(folders: input.folders, chunks: chunks, passageThemes: state.passageThemes)
        let byTheme = Insights.themePassages(folders: input.folders, chunks: chunks, passageThemes: state.passageThemes)
        var jobs: [Job] = []
        for i in trends.indices {
            let key = "theme:" + trends[i].name
            let print = GranolaLedger.hash(trends[i].monthCounts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
                                           + trends[i].first + trends[i].latest)
            if state.fingerprints[key] == print, let old = previous.themes.first(where: { $0.name == trends[i].name }), !old.change.isEmpty {
                trends[i].change = old.change
                trends[i].quotes = old.quotes
            } else {
                jobs.append(.theme(trends[i], byTheme[trends[i].name] ?? [], print))
            }
        }
        state.themes = trends

        let recent = Self.window(passages, today: today, days: 0..<Self.recentDays)
        let earlier = Self.window(passages, today: today, days: Self.recentDays..<Self.earlierDays)
        let recentPrint = GranolaLedger.hash((recent + earlier).map { "\($0.chunkID):\($0.offset):\($0.day)" }.joined(separator: "\n"))
        if recent.isEmpty {
            state.recent = []
            state.fingerprints["recent"] = recentPrint
        } else if state.fingerprints["recent"] != recentPrint || state.recent.isEmpty {
            jobs.append(.recent(recent, earlier, recentPrint))
        }

        let digests = Self.digests(chunks, summaries: input.summaries)
        let digestPrint = GranolaLedger.hash(digests.rows.map(\.id).joined(separator: "\n") + "\n" + digests.rows.map(\.key).joined(separator: "\n"))
        let fromClaudePrint = Self.fromClaudePrint(digestPrint, thinkingModel: input.thinkingModel, persona: input.persona)
        // For You Today: written once a day (a new day, thinking model or persona writes it again).
        let picksPrint = Self.picksPrint(today: today, thinkingModel: input.thinkingModel, persona: input.persona)
        if digests.rows.isEmpty {
            state.people = []; state.patterns = []; state.fromClaude = []; state.today = []
        } else {
            if state.fingerprints["people"] != digestPrint { jobs.append(.people(digestPrint)) }
            if state.fingerprints["patterns"] != digestPrint { jobs.append(.patterns(digestPrint)) }
            if state.fingerprints["fromClaude"] != fromClaudePrint { jobs.append(.fromClaude(fromClaudePrint)) }
            if state.fingerprints["today"] != picksPrint || state.today.isEmpty {
                let avoid = Self.avoidTitles(state)
                jobs.append(.picks(avoid, picksPrint))
            }
        }
        try publish(state, "Writing insights…")

        try await parallel(jobs, isCurrent: isCurrent, each: { (job: Job, result: JobResult) in
            switch (job, result) {
            case (.recent(_, _, let print), .items(let items?)):
                state.recent = items
                state.fingerprints["recent"] = print
            case (.people(let print), .people(let people?)):
                state.people = people.map { person in
                    var person = person
                    let found = Insights.mentions(of: [person.name] + person.aliases, in: passages)
                    person.mentions = max(found.count, Set(person.quotes.map { $0.chunkID + $0.day }).count)
                    person.lastDay = max(found.last ?? "", person.quotes.map(\.day).max() ?? "")
                    return person
                }
                .sorted { ($0.mentions, $1.name) > ($1.mentions, $0.name) }
                state.fingerprints["people"] = print
            case (.patterns(let print), .items(let items?)):
                state.patterns = items
                state.fingerprints["patterns"] = print
            case (.fromClaude(let print), .notes(let notes?)):
                state.fromClaude = notes
                state.fingerprints["fromClaude"] = print
            case (.picks(_, let print), .picks(let picks?)):
                state.setPicks(picks, day: today)
                state.fingerprints["today"] = print
            case (.theme(let trend, _, let print), .theme(let change?)):
                if let i = state.themes.firstIndex(where: { $0.name == trend.name }) {
                    state.themes[i].change = change.text
                    state.themes[i].quotes = change.quotes
                    state.fingerprints["theme:" + trend.name] = print
                }
            default:
                break // Skipped after two unusable replies: earlier results stay, and the next run retries.
            }
            try publish(state, "Writing insights…")
        }) { (job: Job) -> JobResult in
            switch job {
            case .recent(let recent, let earlier, _): return .items(try await self.recent(recent, earlier: earlier, today: today))
            case .people: return .people(try await people(digests, passages: passages, today: today))
            case .patterns: return .items(try await patterns(digests, today: today))
            case .fromClaude: return .notes(try await fromClaude(digests, today: today, persona: input.persona))
            case .picks(let avoid, _): return .picks(try await picks(digests, avoid: avoid, today: today, persona: input.persona))
            case .theme(let trend, let list, _): return .theme(try await change(trend, list, today: today))
            }
        }
        try check(isCurrent)
        state.updated = input.today
        Self.log.notice("Insights written: \(state.recent.count, privacy: .public) recent, \(state.themes.count, privacy: .public) themes, \(state.people.count, privacy: .public) people, \(state.patterns.count, privacy: .public) patterns, \(state.fromClaude.count, privacy: .public) from Claude, \(state.today.count, privacy: .public) picks; \(jobs.count, privacy: .public) sections requested.")
        try publish(state, "Insights up to date")
        return state
    }

    private enum Job: Sendable {
        case recent([DatedPassage], [DatedPassage], String)
        case people(String)
        case patterns(String)
        case fromClaude(String)
        case picks([String], String)
        case theme(ThemeTrend, [DatedPassage], String)
    }
    private enum JobResult: Sendable {
        case items([InsightItem]?)
        case people([PersonTrend]?)
        case notes([ClaudeNote]?)
        case picks([DailyPick]?)
        case theme(ThemeChange?)
    }
    struct ThemeChange: Sendable {
        let text: String
        let quotes: [InsightQuote]
    }

    // MARK: Inputs

    /// Passages written `days` days before `today` (0 = today), in written order.
    static func window(_ passages: [DatedPassage], today: String, days: Range<Int>) -> [DatedPassage] {
        passages.filter { Insights.days(from: $0.day, to: today).map(days.contains) ?? false }
    }

    /// One passage as the prompts see it: a short id, its written day, its note, its text.
    struct Row: Encodable {
        let id: String
        let day: String
        let note: String
        let text: String
    }
    /// Rows within a character budget: the newest first when cutting, then written order.
    static func rows(_ passages: [DatedPassage], prefix: String, budget: Int, each: Int) -> (rows: [Row], byID: [String: DatedPassage]) {
        var picked: [DatedPassage] = []
        var size = 0
        for passage in passages.reversed() {
            let cost = min(passage.text.count, each) + passage.title.count + 24
            if size + cost > budget && !picked.isEmpty { break }
            picked.append(passage)
            size += cost
        }
        picked.reverse()
        var byID: [String: DatedPassage] = [:]
        let rows = picked.enumerated().map { index, passage in
            let id = "\(prefix)\(index + 1)"
            byID[id] = passage
            return Row(id: id, day: passage.day, note: passage.title, text: String(passage.text.prefix(each)))
        }
        return (rows, byID)
    }

    /// A passage's summary as the library-wide prompts see it: written day (and the span of
    /// days when it covers several), note, summary and its verified quotes.
    struct Digest: Encodable {
        let id: String
        let day: String
        let days: String?
        let note: String
        let summary: String
        let quotes: [String]
    }
    struct Digests: Sendable {
        /// `key` (passage id and summary length) changes when the passage or its summary does.
        struct Item: Sendable { let id: String; let key: String; let chunkID: String }
        let rows: [Item]
        let json: String
        let chunks: [String: AIChunk]
    }
    /// Every summarized passage in written order; evenly thinned (newest kept) to the budget.
    static func digests(_ chunks: [AIChunk], summaries: [String: AIChunkSummary], budget: Int = digestBudget) -> Digests {
        let dated = chunks.filter { summaries[$0.id] != nil && $0.writtenDay != nil }
            .sorted { ($0.writtenDay ?? "", $0.path, $0.location) < ($1.writtenDay ?? "", $1.path, $1.location) }
        func cost(_ chunk: AIChunk) -> Int {
            let summary = summaries[chunk.id]
            return min(summary?.summary.count ?? 0, 500) + (summary?.evidence.reduce(0) { $0 + $1.quote.count } ?? 0) + chunk.title.count + 40
        }
        var kept = dated
        let total = dated.reduce(0) { $0 + cost($1) }
        if total > budget, dated.count > 1 {
            let keep = max(1, dated.count * budget / total)
            let step = Double(dated.count - 1) / Double(max(1, keep - 1))
            var indexes = Set((0..<keep).map { Int((Double($0) * step).rounded()) })
            indexes.insert(dated.count - 1)
            kept = dated.indices.filter(indexes.contains).map { dated[$0] }
        }
        var map: [String: AIChunk] = [:]
        var items: [Digests.Item] = []
        let rows: [Digest] = kept.enumerated().map { index, chunk in
            let id = "p\(index + 1)"
            map[id] = chunk
            let summary = summaries[chunk.id]
            let days = Set(chunk.dayRuns.map(\.day)).sorted()
            items.append(.init(id: id, key: chunk.id + ":\(summary?.summary.count ?? 0)", chunkID: chunk.id))
            return Digest(id: id, day: chunk.writtenDay ?? "", days: days.count > 1 ? "\(days.first!) to \(days.last!)" : nil,
                          note: chunk.title, summary: String((summary?.summary ?? "").prefix(500)),
                          quotes: (summary?.evidence ?? []).map(\.quote))
        }
        let json = String(decoding: (try? JSONEncoder().encode(rows)) ?? Data("[]".utf8), as: UTF8.self)
        return Digests(rows: items, json: json, chunks: map)
    }

    // MARK: Requests

    private func intro(_ today: String) -> String {
        LibraryAIEngine.safety + """

        Today is \(today). Passages are ordered by the day they were written (day: yyyy-MM-dd);
        take those dates into account. Address the owner as "you". Cite only exact text copied from
        the supplied passages, using their ids as chunkID. Never invent dates or facts.
        """
    }

    private func recent(_ recent: [DatedPassage], earlier: [DatedPassage], today: String) async throws -> [InsightItem]? {
        let recentRows = Self.rows(recent, prefix: "r", budget: Self.recentBudget, each: 3000)
        let earlierRows = Self.rows(earlier, prefix: "e", budget: Self.earlierBudget, each: 400)
        struct Input: Encodable { let today: String; let recent: [Row]; let earlier: [Row] }
        let input = try json(Input(today: today, recent: recentRows.rows, earlier: earlierRows.rows))
        let byID = recentRows.byID.merging(earlierRows.byID) { a, _ in a }
        struct Item: Decodable { let kind: String; let title: String; let body: String; let evidence: [AIEvidence] }
        struct Reply: Decodable { let items: [Item] }
        return try await attempt("recent") { correction in
            let raw = try await request(intro(today) + """

            "recent" holds what was written in the last \(Self.recentDays) days; "earlier" what was written the \(Self.earlierDays - Self.recentDays) days before.
            Return up to 8 items:
            - kind "This week": what you wrote about most in the last 7 days (only if there are such passages);
            - kind "This month": what you wrote about most in the last \(Self.recentDays) days;
            - kind "New": topics in "recent" that do not appear in "earlier";
            - kind "Open loop": something you said you would do or decide that never comes up again in later passages.
            Each item cites one to three exact quotes from "recent" (Open loop may quote "earlier" too).
            Titles at most 80 characters, bodies one to three sentences. Return an empty items array when nothing is supported.
            """ + correction, input, LibraryAIFormat.insightItems(kinds: Self.recentKinds))
            try Task.checkCancellation()
            let reply = try LibraryAIEngine.decode(Reply.self, raw)
            return reply.items.prefix(12).compactMap { item -> InsightItem? in
                let quotes = Self.verify(item.evidence, rows: byID)
                guard !quotes.isEmpty, Self.recentKinds.contains(item.kind), let body = Self.clean(item.body, 600) else { return nil }
                return InsightItem(label: item.kind, title: Self.clean(item.title, 80) ?? item.kind, body: body, quotes: quotes)
            }
            .sorted { (Self.recentKinds.firstIndex(of: $0.label) ?? 9) < (Self.recentKinds.firstIndex(of: $1.label) ?? 9) }
        }
    }

    private func change(_ trend: ThemeTrend, _ list: [DatedPassage], today: String) async throws -> ThemeChange? {
        let early = Array(list.prefix(Self.themeSamples))
        let late = Array(list.suffix(Self.themeSamples)).filter { passage in !early.contains(passage) }
        let earlyRows = Self.rows(early, prefix: "a", budget: .max, each: 1500)
        let lateRows = Self.rows(late, prefix: "b", budget: .max, each: 1500)
        struct Input: Encodable { let today: String; let theme: String; let explanation: String; let early: [Row]; let recent: [Row] }
        let input = try json(Input(today: today, theme: trend.name, explanation: trend.explanation, early: earlyRows.rows, recent: lateRows.rows))
        let byID = earlyRows.byID.merging(lateRows.byID) { a, _ in a }
        struct Reply: Decodable { let change: String; let evidence: [AIEvidence] }
        return try await attempt("theme change") { correction in
            let raw = try await request(intro(today) + """

            These are the earliest and the most recent passages about one recurring theme in the notes.
            In one sentence (at most 240 characters), say how writing about it has changed from then to now,
            citing one exact quote from "early" and one from "recent" (just one when only one group is given).
            """ + correction, input, LibraryAIFormat.themeChange)
            try Task.checkCancellation()
            let reply = try LibraryAIEngine.decode(Reply.self, raw)
            let quotes = Self.verify(reply.evidence, rows: byID)
            guard !quotes.isEmpty, let text = Self.clean(reply.change, 300) else { throw LibraryAIError.ungrounded }
            return ThemeChange(text: text, quotes: quotes.sorted { $0.day < $1.day })
        }
    }

    private func people(_ digests: Digests, passages: [DatedPassage], today: String) async throws -> [PersonTrend]? {
        struct Person: Decodable { let name: String; let aliases: [String]; let change: String; let evidence: [AIEvidence] }
        struct Reply: Decodable { let people: [Person] }
        return try await attempt("people") { correction in
            let raw = try await request(intro(today) + """

            Each item is a summary of one passage with exact quotes from it. Find the people you write
            about most (real people named in the notes, not authors of books or public figures mentioned
            once), up to 10. For each: the name as written, at most three other ways the notes write it,
            one sentence on how writing about them has shifted over time, and one to three short exact
            quotes (from "quotes") that name them. Do not conflate people with similar names.
            """ + correction, digests.json, LibraryAIFormat.people)
            try Task.checkCancellation()
            let reply = try LibraryAIEngine.decode(Reply.self, raw)
            return reply.people.prefix(10).compactMap { person -> PersonTrend? in
                let quotes = Self.verify(person.evidence, chunks: digests.chunks)
                guard let name = Self.clean(person.name, 60), !quotes.isEmpty else { return nil }
                return PersonTrend(name: name, aliases: person.aliases.compactMap { Self.clean($0, 60) }.filter { $0 != name },
                                   mentions: 0, lastDay: "", change: Self.clean(person.change, 300) ?? "", quotes: quotes)
            }
        }
    }

    private func patterns(_ digests: Digests, today: String) async throws -> [InsightItem]? {
        struct Reply: Decodable { let insights: [AIInsight] }
        return try await attempt("patterns") { correction in
            let raw = try await thinking(intro(today) + """

            Each item is a summary of one passage with exact quotes from it. Synthesize the most useful
            connections across these notes: recurring patterns, related ideas, tensions, and changes over
            time. Return up to six tentative hypotheses (never diagnoses or established causes) of two to
            four sentences, each citing two to four short exact quotes (from "quotes") from passages
            written on at least TWO DIFFERENT days.
            If none are supported, return an empty insights array.
            """ + correction, digests.json, LibraryAIFormat.insights)
            try Task.checkCancellation()
            let reply = try LibraryAIEngine.decode(Reply.self, raw)
            return reply.insights.prefix(8).compactMap { insight -> InsightItem? in
                let quotes = Self.verify(insight.evidence, chunks: digests.chunks)
                guard Set(quotes.map(\.day)).count >= 2, let body = Self.clean(insight.body, 1200) else { return nil }
                return InsightItem(label: Self.hypothesis, title: Self.clean(insight.title, 100) ?? Self.hypothesis, body: body,
                                   quotes: quotes.sorted { $0.day < $1.day })
            }
        }
    }

    // MARK: From Claude

    /// From Claude's fingerprint: the digests, the thinking model and the persona, so a new persona
    /// or thinking model writes this section again and leaves the others (the reading model keys
    /// the whole cache: a new one starts every section over).
    static func fromClaudePrint(_ digestPrint: String, thinkingModel: String, persona: AIPersona) -> String {
        GranolaLedger.hash(digestPrint + "\n" + thinkingModel + "\n" + persona.hash)
    }

    /// The persona-voiced system prompt (`AIPrompts`, role `.fromClaude`), then today's date and
    /// how the digests are dated and cited.
    static func fromClaudeSystem(today: String, persona: AIPersona) -> String {
        AIPrompts.system(role: .fromClaude, persona: persona) + """


        Today is \(today). Each item of the input is a summary of one passage, with the day it was
        written (day: yyyy-MM-dd) and exact quotes from it; take those dates into account. Address the
        owner as "you". A quote must be copied exactly from "quotes", with that passage's id as chunkID.
        Never invent dates or facts. Return at most \(ClaudeNote.maxItems) items; an empty items array
        when you have nothing worth saying.
        """
    }

    /// The reply's items: known kinds, title and body clipped to their bounds, at most one verified
    /// quote (an unverifiable one is dropped and the item kept, except a connection, which needs
    /// one), at most `ClaudeNote.maxItems`. Throws when the reply is not the requested JSON.
    static func claudeNotes(_ raw: String, chunks: [String: AIChunk]) throws -> [ClaudeNote] {
        struct Item: Decodable { let kind: String; let title: String; let body: String; let evidence: [AIEvidence] }
        struct Reply: Decodable { let items: [Item] }
        let reply = try LibraryAIEngine.decode(Reply.self, raw)
        let notes = reply.items.compactMap { item -> ClaudeNote? in
            guard let kind = ClaudeNote.Kind(rawValue: item.kind.trimmingCharacters(in: .whitespaces).lowercased()),
                  let title = clean(item.title, ClaudeNote.maxTitle), let body = clean(item.body, ClaudeNote.maxBody) else { return nil }
            let quote = verify(item.evidence, chunks: chunks).first
            if kind == .connection && quote == nil { return nil }
            return ClaudeNote(kind: kind, title: title, body: body, quote: quote)
        }
        return Array(notes.prefix(ClaudeNote.maxItems))
    }

    private func fromClaude(_ digests: Digests, today: String, persona: AIPersona) async throws -> [ClaudeNote]? {
        try await attempt("from Claude") { correction in
            let raw = try await thinking(Self.fromClaudeSystem(today: today, persona: persona) + correction, digests.json,
                                         LibraryAIFormat.fromClaude)
            try Task.checkCancellation()
            return try Self.claudeNotes(raw, chunks: digests.chunks)
        }
    }

    // MARK: For You Today

    /// The picks' fingerprint: the day, the thinking model and the persona (not the digests, so the
    /// day's picks stay put while notes change; Refresh Insights writes them again).
    static func picksPrint(today: String, thinkingModel: String, persona: AIPersona) -> String {
        GranolaLedger.hash("picks\n" + today + "\n" + thinkingModel + "\n" + persona.hash)
    }

    /// Titles the next picks must not repeat: the history and the picks shown now.
    static func avoidTitles(_ state: InsightsState) -> [String] {
        var seen = Set<String>()
        return (state.pickHistory.map(\.title) + state.today.map(\.title)).filter { seen.insert($0.lowercased()).inserted }
    }

    static func picksSystem(today: String, persona: AIPersona) -> String {
        AIPrompts.system(role: .dailyPicks, persona: persona) + """


        Today is \(today). "passages" are summaries of the owner's writing, each with the day it was
        written (day: yyyy-MM-dd) and exact quotes from it; weigh the most recent days most. "avoid"
        lists picks already made: suggest none of them again. Address the owner as "you". A quote must
        be copied exactly from "quotes", with that passage's id as chunkID. Return at most
        \(DailyPick.maxItems) picks.
        """
    }

    /// The input: what to avoid, then the passage digests (already JSON).
    static func picksInput(_ digests: Digests, avoid: [String]) -> String {
        let avoidJSON = String(decoding: (try? JSONEncoder().encode(avoid)) ?? Data("[]".utf8), as: UTF8.self)
        return #"{"avoid":"# + avoidJSON + #","passages":"# + digests.json + "}"
    }

    /// The reply's picks: known kinds, title and body clipped, none whose title is in `avoid`, at
    /// most one verified quote (an unverifiable one is dropped, the pick kept), at most
    /// `DailyPick.maxItems`. Throws when the reply is not the requested JSON.
    static func dailyPicks(_ raw: String, chunks: [String: AIChunk], avoid: [String] = []) throws -> [DailyPick] {
        struct Item: Decodable { let kind: String; let title: String; let body: String; let evidence: [AIEvidence] }
        struct Reply: Decodable { let picks: [Item] }
        let reply = try LibraryAIEngine.decode(Reply.self, raw)
        var seen = Set(avoid.map { $0.lowercased() })
        let picks = reply.picks.compactMap { item -> DailyPick? in
            guard let kind = DailyPick.Kind(rawValue: item.kind.trimmingCharacters(in: .whitespaces).lowercased()),
                  let title = clean(item.title, DailyPick.maxTitle), let body = clean(item.body, DailyPick.maxBody),
                  seen.insert(title.lowercased()).inserted else { return nil }
            return DailyPick(kind: kind, title: title, body: body, quote: verify(item.evidence, chunks: chunks).first)
        }
        return Array(picks.prefix(DailyPick.maxItems))
    }

    private func picks(_ digests: Digests, avoid: [String], today: String, persona: AIPersona) async throws -> [DailyPick]? {
        try await attempt("daily picks") { correction in
            let raw = try await thinking(Self.picksSystem(today: today, persona: persona) + correction,
                                         Self.picksInput(digests, avoid: avoid), LibraryAIFormat.dailyPicks)
            try Task.checkCancellation()
            let picks = try Self.dailyPicks(raw, chunks: digests.chunks, avoid: avoid)
            guard !picks.isEmpty else { throw LibraryAIError.invalidResponse }
            return picks
        }
    }

    // MARK: Passage themes

    /// One theme per passage (nil: none fits), in order; nil when the batch stayed unusable.
    private func assign(_ batch: [AIChunk], summaries: [String: AIChunkSummary], folders: [AIFolder], today: String) async throws -> [String?]? {
        struct Row: Encodable { let id: String; let day: String; let note: String; let summary: String }
        let rows = batch.enumerated().map { Row(id: "n\($0.offset + 1)", day: $0.element.writtenDay ?? "", note: $0.element.title,
                                                 summary: String((summaries[$0.element.id]?.summary ?? "").prefix(600))) }
        let names = folders.map(\.name)
        let catalog = folders.map { "- \($0.name): \($0.explanation)" }.joined(separator: "\n")
        struct Assignment: Decodable { let id: String; let folder: String }
        struct Reply: Decodable { let assignments: [Assignment] }
        let input = try json(rows)
        guard let reply = try await attempt("passage themes", { correction in
            let raw = try await request(intro(today) + """

            These are passages of long notes such as a journal. Put EACH passage into exactly one of these
            themes, choosing the best fit by meaning. Use "\(AIFolder.unsortedName)" only when no theme fits.
            Copy ids and theme names exactly.
            Themes:
            """ + "\n" + catalog + correction, input, LibraryAIFormat.assignments(names))
            try Task.checkCancellation()
            return try LibraryAIEngine.decode(Reply.self, raw)
        }) else { return nil }
        let byFold = Dictionary(names.map { (AIFolder.id(for: $0), $0) }, uniquingKeysWith: { a, _ in a })
        let chosen = Dictionary(reply.assignments.map { ($0.id, $0.folder) }, uniquingKeysWith: { a, _ in a })
        return rows.map { row in chosen[row.id].flatMap { byFold[AIFolder.id(for: $0.trimmingCharacters(in: .whitespaces))] } }
    }

    // MARK: Verification

    /// Quotes that are exact text of the passage their id names (dated by where they sit).
    static func verify(_ evidence: [AIEvidence], rows: [String: DatedPassage]) -> [InsightQuote] {
        var seen = Set<String>()
        return evidence.compactMap { item in
            let quote = item.quote
            guard !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, quote.count <= 700,
                  let passage = rows[item.chunkID], passage.text.range(of: quote, options: .literal) != nil,
                  seen.insert(passage.chunkID + "\u{0}" + quote).inserted else { return nil }
            return passage.quote(quote)
        }
    }
    /// Quotes that are exact text of the passage their digest id names, dated by their offset in it.
    static func verify(_ evidence: [AIEvidence], chunks: [String: AIChunk]) -> [InsightQuote] {
        var seen = Set<String>()
        return evidence.compactMap { item in
            let quote = item.quote
            guard !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, quote.count <= 700,
                  let chunk = chunks[item.chunkID], chunk.text.range(of: quote, options: .literal) != nil,
                  let day = chunk.day(of: quote), seen.insert(chunk.id + "\u{0}" + quote).inserted else { return nil }
            return InsightQuote(chunkID: chunk.id, quote: quote, day: day, path: chunk.path, title: chunk.title)
        }
    }

    static func clean(_ text: String, _ limit: Int) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(limit))
    }

    // MARK: Plumbing

    private func json<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    /// One request, retried once with a correction line when the reply is unusable, then skipped
    /// (nil). Connection and HTTP errors propagate.
    private func attempt<T>(_ step: String, _ body: (_ correction: String) async throws -> T) async throws -> T? {
        for correction in ["", LibraryAIEngine.correction] {
            do { return try await body(correction) } catch let error as LibraryAIError where error.isUnusableReply {
                Self.log.error("Insights \(step, privacy: .public) reply unusable (\(error.code, privacy: .public)).")
                try Task.checkCancellation()
            }
        }
        Self.log.error("Insights \(step, privacy: .public) skipped after two unusable replies.")
        return nil
    }

    private func check(_ isCurrent: () -> Bool) throws {
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
    }

    static func batches<T>(_ items: [T], _ size: Int) -> [[T]] {
        stride(from: 0, to: items.count, by: size).map { Array(items[$0..<min($0 + size, items.count)]) }
    }

    /// Runs `body` over `items`, at most `concurrency` at a time; `each` applies every result on the
    /// main actor as it arrives. A stale run cancels what is in flight and throws (its replies are dropped).
    private func parallel<Item: Sendable, Result: Sendable>(_ items: [Item], isCurrent: () -> Bool,
                                                            each: (Item, Result) throws -> Void,
                                                            _ body: @escaping @MainActor (Item) async throws -> Result) async throws {
        try check(isCurrent)
        try await withThrowingTaskGroup(of: (Int, Result).self) { group in
            var next = 0
            func launch() {
                guard next < items.count else { return }
                let index = next, item = items[index]
                next += 1
                group.addTask { @MainActor in (index, try await body(item)) }
            }
            for _ in 0..<Self.concurrency { launch() }
            while let (index, result) = try await group.next() {
                do { try check(isCurrent) } catch { group.cancelAll(); throw error }
                try each(items[index], result)
                launch()
            }
        }
    }
}
