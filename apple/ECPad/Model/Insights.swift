import Foundation

/// One exact quote behind an insight, with the day its passage was written and its note,
/// so it can be shown (and opened) even where the passage index is not loaded (iOS).
struct InsightQuote: Codable, Hashable, Sendable {
    var chunkID: String
    var quote: String
    var day: String
    var path: String
    var title: String
    var evidence: AIEvidence { AIEvidence(chunkID: chunkID, quote: quote) }
}

/// A claim on the Insights page: a label ("This week", "Open loop", "Hypothesis"…), a title,
/// a body and the dated quotes that support it.
struct InsightItem: Codable, Equatable, Identifiable, Sendable {
    var label: String
    var title: String
    var body: String
    var quotes: [InsightQuote]
    var id: String { GranolaLedger.hash(label + "\u{0}" + title + "\u{0}" + body) }
}

/// A recurring theme (an AI folder) over time: passages per month (counted locally from
/// written dates), first and latest days, and how it has changed (quotes early vs recent).
struct ThemeTrend: Codable, Equatable, Identifiable, Sendable {
    var name: String
    var explanation: String
    /// `yyyy-MM` -> dated passages in this theme that month.
    var monthCounts: [String: Int]
    var first: String
    var latest: String
    var passages: Int
    var change: String = ""
    var quotes: [InsightQuote] = []
    var id: String { name }

    /// Counts for the `count` months ending with `month` (oldest first): the sparkline.
    func series(endingAt month: String, count: Int = 12) -> [Int] {
        Insights.months(endingAt: month, count: count).map { monthCounts[$0] ?? 0 }
    }
}

/// Someone the owner writes about: how often (dated passages naming them), when last, and how it shifted.
struct PersonTrend: Codable, Equatable, Identifiable, Sendable {
    var name: String
    var aliases: [String] = []
    var mentions: Int
    var lastDay: String
    var change: String
    var quotes: [InsightQuote]
    /// The Personal OS person this is, as the Mac matched it when it shared its copy with the iPhone
    /// (`SharedInsights`); optional, so copies without it (and older readers) keep working.
    var personalOS: PersonalOSLink? = nil
    var id: String { name }
}

/// A Personal OS person's display name and profile link (`/friends?person=<id>`).
struct PersonalOSLink: Codable, Equatable, Sendable {
    var name: String
    var url: String?
    /// The profile link, only when it is an HTTPS URL.
    var profileURL: URL? {
        guard let url, let parsed = URL(string: url), parsed.scheme?.lowercased() == "https", parsed.host != nil else { return nil }
        return parsed
    }
}

/// What Claude would like the owner to see that no single passage asked for (the "From Claude"
/// section): a reading, a question, a provocation, a parallel or a connection, in Claude's own
/// voice (persona-voiced, thinking model), with at most one exact quote.
struct ClaudeNote: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case reading, question, provocation, parallel, connection
        /// The muted label above the title: "Reading", "Question"…
        var label: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    }
    static let maxTitle = 80
    static let maxBody = 400
    static let maxItems = 8

    var kind: Kind
    var title: String
    var body: String
    var quote: InsightQuote?
    var id: String { GranolaLedger.hash(kind.rawValue + "\u{0}" + title + "\u{0}" + body) }
}

/// One of today's recommendations ("For You Today", checked daily): something new to learn, an
/// idea to pursue, a small thing to try or something to read, grown from recent writing, with at
/// most one exact quote from the passage that prompted it. Written once a day by the thinking
/// model; a pick from the last `historyDays` is never suggested again.
struct DailyPick: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case learn, idea, read
        case experiment = "try"
        /// The muted label above the title.
        var label: String {
            switch self {
            case .learn: "Learn"
            case .idea: "Idea"
            case .experiment: "Try"
            case .read: "Read"
            }
        }
        var symbol: String {
            switch self {
            case .learn: "graduationcap"
            case .idea: "lightbulb"
            case .experiment: "figure.walk"
            case .read: "book"
            }
        }
    }
    static let maxTitle = 80
    static let maxBody = 320
    static let maxItems = 5
    static let historyDays = 30

    var kind: Kind
    var title: String
    var body: String
    var quote: InsightQuote?
    var id: String { GranolaLedger.hash("pick\u{0}" + kind.rawValue + "\u{0}" + title) }
}

/// A pick already made (its day and title): the next days' picks never repeat it.
struct PickHistoryEntry: Codable, Equatable, Sendable {
    var day: String
    var title: String
}

/// The Insights page's cache, next to the Library AI index (`insights.json`): derived data only.
struct InsightsState: Codable, Sendable {
    static let currentSchema = 1
    var schema = Self.currentSchema
    var model = AIModels.standard.reading
    var updated: Date?
    var recent: [InsightItem] = []
    var themes: [ThemeTrend] = []
    var people: [PersonTrend] = []
    var patterns: [InsightItem] = []
    /// From Claude; additive (caches written before it read as empty).
    var fromClaude: [ClaudeNote] = []
    /// For You Today: the day's picks and the day (`yyyy-MM-dd`) they were written for; additive.
    var today: [DailyPick] = []
    var todayDay: String?
    /// Picks of the last `DailyPick.historyDays`, oldest first: never suggested again.
    var pickHistory: [PickHistoryEntry] = []
    /// Passage id -> theme (folder name) for passages of multi-day notes, sorted by request;
    /// valid for the taxonomy `themeTaxonomy` (a hash of the folder names).
    var passageThemes: [String: String] = [:]
    var themeTaxonomy: String?
    /// Section -> fingerprint of the inputs it was written from; unchanged inputs skip the request.
    var fingerprints: [String: String] = [:]
    /// Passage id -> written day (`yyyy-MM-dd`) at the last run.
    var writtenDays: [String: String] = [:]

    static func load(_ url: URL, model: String) -> Self {
        guard let data = try? MaterializedFile.read(url),
              let state = try? JSONDecoder().decode(Self.self, from: data),
              state.schema == currentSchema, state.model == model else { return Self(model: model) }
        return state
    }
    func save(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

extension InsightsState {
    mutating func migrateJournal(path: String, days: [String: String]) {
        func moved(_ quote: InsightQuote) -> InsightQuote {
            guard quote.path == path, let next = days[quote.day] else { return quote }
            var copy = quote
            copy.path = next
            return copy
        }
        recent = recent.map { item in var copy = item; copy.quotes = item.quotes.map(moved); return copy }
        themes = themes.map { item in var copy = item; copy.quotes = item.quotes.map(moved); return copy }
        people = people.map { item in var copy = item; copy.quotes = item.quotes.map(moved); return copy }
        patterns = patterns.map { item in var copy = item; copy.quotes = item.quotes.map(moved); return copy }
        fromClaude = fromClaude.map { item in var copy = item; copy.quote = item.quote.map(moved); return copy }
        today = today.map { item in var copy = item; copy.quote = item.quote.map(moved); return copy }
    }

    /// Today's picks replace the day's earlier ones; every new title joins the history, which
    /// keeps `DailyPick.historyDays` (and at most 200 entries).
    mutating func setPicks(_ picks: [DailyPick], day: String) {
        today = picks
        todayDay = day
        let known = Set(pickHistory.map { $0.title.lowercased() })
        pickHistory += picks.filter { !known.contains($0.title.lowercased()) }.map { PickHistoryEntry(day: day, title: $0.title) }
        let cutoff = WrittenDate.day(byAdding: -DailyPick.historyDays, to: day) ?? ""
        pickHistory = Array(pickHistory.filter { $0.day >= cutoff }.suffix(200))
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        schema = try c.decode(Int.self, forKey: .schema)
        model = try c.decode(String.self, forKey: .model)
        updated = try c.decodeIfPresent(Date.self, forKey: .updated)
        recent = try c.decodeIfPresent([InsightItem].self, forKey: .recent) ?? []
        themes = try c.decodeIfPresent([ThemeTrend].self, forKey: .themes) ?? []
        people = try c.decodeIfPresent([PersonTrend].self, forKey: .people) ?? []
        patterns = try c.decodeIfPresent([InsightItem].self, forKey: .patterns) ?? []
        fromClaude = try c.decodeIfPresent([ClaudeNote].self, forKey: .fromClaude) ?? []
        today = try c.decodeIfPresent([DailyPick].self, forKey: .today) ?? []
        todayDay = try c.decodeIfPresent(String.self, forKey: .todayDay)
        pickHistory = try c.decodeIfPresent([PickHistoryEntry].self, forKey: .pickHistory) ?? []
        passageThemes = try c.decodeIfPresent([String: String].self, forKey: .passageThemes) ?? [:]
        themeTaxonomy = try c.decodeIfPresent(String.self, forKey: .themeTaxonomy)
        fingerprints = try c.decodeIfPresent([String: String].self, forKey: .fingerprints) ?? [:]
        writtenDays = try c.decodeIfPresent([String: String].self, forKey: .writtenDays) ?? [:]
    }
}

/// A piece of a passage written on one day: passages are cut where their day changes.
struct DatedPassage: Equatable, Sendable {
    let chunkID: String
    let path: String
    let title: String
    let day: String
    /// UTF-16 offset of `text` inside its passage.
    let offset: Int
    let text: String

    func quote(_ text: String) -> InsightQuote {
        InsightQuote(chunkID: chunkID, quote: text, day: day, path: path, title: title)
    }
}

/// A quote in its note for the source preview: the paragraph around it (and its neighbours while
/// they fit), with Markdown marks taken out of the surrounding text; `match` is the quote as written.
struct PassageContext: Equatable, Sendable {
    var before: String
    var match: String
    var after: String
    /// Text was left out before `before` / after `after`.
    var cutBefore: Bool
    var cutAfter: Bool
}

/// Pure, local Insights computations (no requests): dated passages, month buckets, theme
/// counts, mentions and On this day.
enum Insights {
    /// The paragraph holding `quote` in `text`, with the paragraphs on either side while each side
    /// stays within `radius` UTF-16 units (a longer paragraph is cut at a word, `cut…` set); nil
    /// when the quote is not in the text.
    static func context(of quote: String, in text: String, radius: Int = 600) -> PassageContext? {
        let ns = text as NSString
        guard !quote.isEmpty else { return nil }
        let found = ns.range(of: quote, options: .literal)
        guard found.location != NSNotFound else { return nil }
        let breaks = blockBreaks(ns)
        // Paragraph boundaries: the start after the last break before the quote, the end at the first after it.
        var starts = [0] + breaks.map(NSMaxRange).filter { $0 <= found.location }
        var ends = breaks.map(\.location).filter { $0 >= NSMaxRange(found) } + [ns.length]
        starts.sort(); ends.sort()
        var start = starts.last ?? 0
        // Take the paragraph before while it fits.
        if starts.count >= 2, found.location - starts[starts.count - 2] <= radius { start = starts[starts.count - 2] }
        var end = ends.first ?? ns.length
        // Take the paragraph after while it fits, unless it is a heading (the next day's, a new part).
        if ends.count >= 2, ends[1] - NSMaxRange(found) <= radius,
           !ns.substring(with: NSRange(location: ends[0], length: ends[1] - ends[0]))
               .trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#") {
            end = ends[1]
        }
        var cutBefore = start > 0, cutAfter = end < ns.length
        if found.location - start > radius {
            start = wordBoundary(ns, near: found.location - radius, forward: true)
            cutBefore = true
        }
        if end - NSMaxRange(found) > radius {
            end = wordBoundary(ns, near: NSMaxRange(found) + radius, forward: false)
            cutAfter = true
        }
        let before = ns.substring(with: NSRange(location: start, length: found.location - start))
        let after = ns.substring(with: NSRange(location: NSMaxRange(found), length: max(0, end - NSMaxRange(found))))
        return PassageContext(before: displayText(before, leading: true), match: quote,
                              after: displayText(after, leading: false), cutBefore: cutBefore, cutAfter: cutAfter)
    }

    /// Blank-line paragraph breaks (`\n` followed by optional spaces and another `\n`).
    private static func blockBreaks(_ ns: NSString) -> [NSRange] {
        let pattern = try! NSRegularExpression(pattern: #"\n[ \t]*\n+"#)
        return pattern.matches(in: ns as String, range: NSRange(location: 0, length: ns.length)).map(\.range)
    }

    private static func wordBoundary(_ ns: NSString, near location: Int, forward: Bool) -> Int {
        let clamped = min(max(0, location), ns.length)
        let space = CharacterSet.whitespacesAndNewlines
        var i = clamped
        if forward {
            while i < ns.length, let scalar = UnicodeScalar(ns.character(at: i)), !space.contains(scalar) { i += 1 }
        } else {
            while i > 0, let scalar = UnicodeScalar(ns.character(at: i - 1)), !space.contains(scalar) { i -= 1 }
        }
        return i
    }

    /// Markdown marks out of preview text (headings, quote marks, bullets, emphasis, highlight),
    /// keeping the words and the spacing next to the quote; outer blank lines trimmed.
    static func displayText(_ text: String, leading: Bool) -> String {
        var lines = text.components(separatedBy: "\n").map { line -> String in
            var line = line
            for pattern in [#"^\s{0,3}#{1,6}\s+"#, #"^\s{0,3}>\s?"#, #"^\s*[-*+]\s+(\[[ xX]\]\s+)?"#] {
                if let range = line.range(of: pattern, options: .regularExpression) { line.removeSubrange(range) }
            }
            for mark in ["**", "__", "=="] { line = line.replacingOccurrences(of: mark, with: "") }
            return line
        }
        while leading, lines.count > 1, let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeFirst() }
        while !leading, lines.count > 1, let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        // Paragraphs read as paragraphs: runs of blank lines become one.
        return lines.joined(separator: "\n").replacingOccurrences(of: #"\n[ \t]*\n(?:[ \t]*\n)+"#, with: "\n\n", options: .regularExpression)
    }

    /// Every passage cut at its day changes, blank pieces dropped, in written order
    /// (day, then note, then position). Undated passages (no runs, no day) are left out.
    static func passages(_ chunks: [AIChunk]) -> [DatedPassage] {
        var result: [DatedPassage] = []
        for chunk in chunks {
            let source = chunk.text as NSString
            let runs = chunk.dayRuns.isEmpty ? chunk.writtenDay.map { [AIChunk.DayRun(offset: 0, day: $0)] } ?? [] : chunk.dayRuns
            for (i, run) in runs.enumerated() {
                let end = i + 1 < runs.count ? runs[i + 1].offset : source.length
                guard end > run.offset, run.offset < source.length else { continue }
                let text = source.substring(with: NSRange(location: run.offset, length: min(end, source.length) - run.offset))
                // Headings alone (a title, a date) are not writing.
                guard text.split(whereSeparator: \.isNewline).contains(where: {
                    let line = $0.trimmingCharacters(in: .whitespaces)
                    return !line.isEmpty && !line.hasPrefix("#")
                }) else { continue }
                result.append(DatedPassage(chunkID: chunk.id, path: chunk.path, title: chunk.title, day: run.day,
                                           offset: run.offset, text: text))
            }
        }
        return result.sorted { ($0.day, $0.path, $0.offset) < ($1.day, $1.path, $1.offset) }
    }

    /// The `count` months (`yyyy-MM`) ending with `month`, oldest first.
    static func months(endingAt month: String, count: Int) -> [String] {
        let parts = month.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2, count > 0 else { return [] }
        var (year, m) = (parts[0], parts[1])
        var out: [String] = []
        for _ in 0..<count {
            out.append(String(format: "%04d-%02d", year, m))
            m -= 1
            if m == 0 { m = 12; year -= 1 }
        }
        return out.reversed()
    }

    /// Days between two `yyyy-MM-dd` days (`b` − `a`); nil when either is unreadable.
    static func days(from a: String, to b: String) -> Int? {
        guard let x = WrittenDate.parse(a), let y = WrittenDate.parse(b) else { return nil }
        return Int((y.timeIntervalSince(x) / 86_400).rounded())
    }

    /// Notes whose passages span more than one written day (journals, connected notes): their
    /// passages are sorted into themes one by one; other notes take their folder.
    static func multiDayPaths(_ chunks: [AIChunk]) -> Set<String> {
        var days: [String: Set<String>] = [:]
        for chunk in chunks {
            for run in chunk.dayRuns { days[chunk.path, default: []].insert(run.day) }
            if chunk.dayRuns.isEmpty, let day = chunk.writtenDay { days[chunk.path, default: []].insert(day) }
        }
        return Set(days.filter { $0.value.count > 1 }.keys)
    }

    /// A hash of the folder names: passage themes are kept while it is unchanged.
    static func taxonomy(_ folders: [AIFolder]) -> String {
        GranolaLedger.hash(folders.map(\.name).sorted().joined(separator: "\n"))
    }

    /// Each passage's theme: its own (multi-day notes) or its note's folder; nil when unknown.
    static func theme(of chunk: AIChunk, folders: [AIFolder], passageThemes: [String: String], multiDay: Set<String>) -> String? {
        if multiDay.contains(chunk.path) { return passageThemes[chunk.id] }
        return folders.first { $0.paths.contains(chunk.path) }?.name
    }

    /// Each theme's dated passages (written order), from passage themes and note folders.
    static func themePassages(folders: [AIFolder], chunks: [AIChunk], passageThemes: [String: String]) -> [String: [DatedPassage]] {
        let multiDay = multiDayPaths(chunks)
        var themeOf: [String: String] = [:]
        for chunk in chunks {
            if let theme = theme(of: chunk, folders: folders, passageThemes: passageThemes, multiDay: multiDay) { themeOf[chunk.id] = theme }
        }
        var out: [String: [DatedPassage]] = [:]
        for passage in passages(chunks) {
            if let theme = themeOf[passage.chunkID] { out[theme, default: []].append(passage) }
        }
        return out
    }

    /// Theme trends from local data only (no change sentence yet): up to `limit` themes with at
    /// least two dated passages, ranked by months present, then passages.
    static func themeTrends(folders: [AIFolder], chunks: [AIChunk], passageThemes: [String: String], limit: Int = 10) -> [ThemeTrend] {
        let byTheme = themePassages(folders: folders, chunks: chunks, passageThemes: passageThemes)
        let trends = folders.compactMap { folder -> ThemeTrend? in
            guard let list = byTheme[folder.name], list.count >= 2, let first = list.first, let last = list.last else { return nil }
            var months: [String: Int] = [:]
            for passage in list { months[WrittenDate.month(passage.day), default: 0] += 1 }
            return ThemeTrend(name: folder.name, explanation: folder.explanation, monthCounts: months,
                              first: first.day, latest: last.day, passages: list.count)
        }
        return Array(trends.sorted {
            ($0.monthCounts.count, $0.passages, $1.name) > ($1.monthCounts.count, $1.passages, $0.name)
        }.prefix(limit))
    }

    /// Dated passages naming `name` or an alias (whole words, any case): count and latest day.
    static func mentions(of names: [String], in passages: [DatedPassage]) -> (count: Int, last: String?) {
        let patterns = names.map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.count >= 2 }
            .compactMap { try? NSRegularExpression(pattern: "\\b" + NSRegularExpression.escapedPattern(for: $0) + "\\b", options: [.caseInsensitive]) }
        guard !patterns.isEmpty else { return (0, nil) }
        var count = 0
        var last: String?
        for passage in passages {
            let range = NSRange(location: 0, length: (passage.text as NSString).length)
            guard patterns.contains(where: { $0.firstMatch(in: passage.text, range: range) != nil }) else { continue }
            count += 1
            if last.map({ passage.day > $0 }) ?? true { last = passage.day }
        }
        return (count, last)
    }

    /// Passages written on this day of the month in earlier months and years, newest first: the
    /// first line of each that is not blank or a heading, list or quote marker dropped, at most
    /// `limit` characters cut at a space (always an exact piece of the note).
    static func onThisDay(_ chunks: [AIChunk], today: String, limit: Int = 240) -> [InsightQuote] {
        let dayOfMonth = today.suffix(2)
        var seen = Set<String>()
        return passages(chunks).filter { $0.day < today && $0.day.suffix(2) == dayOfMonth }
            .reversed()
            .compactMap { passage -> InsightQuote? in
                guard let line = excerpt(passage.text, limit: limit), seen.insert(passage.day + "\u{0}" + line).inserted else { return nil }
                return passage.quote(line)
            }
    }

    /// The first prose line of `text`, as an exact substring.
    static func excerpt(_ text: String, limit: Int) -> String? {
        for raw in text.split(whereSeparator: \.isNewline) {
            var line = Substring(raw.trimmingCharacters(in: .whitespaces))
            guard !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix("```") else { continue }
            for marker in ["- [ ] ", "- [x] ", "- ", "* ", "+ ", "> "] where line.hasPrefix(marker) {
                line = line.dropFirst(marker.count)
                break
            }
            if let dot = line.firstIndex(of: "."), line[..<dot].allSatisfy(\.isNumber), !line[..<dot].isEmpty,
               line[line.index(after: dot)...].hasPrefix(" ") {
                line = line[line.index(dot, offsetBy: 2)...]
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.contains(where: \.isLetter) else { continue }
            guard trimmed.count > limit else { return trimmed }
            let cut = trimmed.prefix(limit)
            return String(cut[..<(cut.lastIndex(of: " ") ?? cut.endIndex)]).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    /// The page's sections in order, for the drawer-free labels and tests.
    static let sectionTitles = ["From Claude", "This week and month", "Themes over time", "People", "Patterns and tensions", "On this day"]
    /// Items shown per section before Show more.
    static let visibleItems = 5
}
