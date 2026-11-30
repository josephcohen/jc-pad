import Foundation

/// The Mac's latest Insights, shared with the iPhone through the library folder itself:
/// `<library>/.ecpad/insights.json`, synced by iCloud Drive with the notes. A dotfolder, so
/// the library scan, the watcher and the web app ignore it.
///
/// Only what the Insights page shows: sections and their quotes (exact text from notes in
/// the same folder), never the index, summaries, fingerprints, model or any credential. The
/// Mac's Application Support cache stays the source of truth; this copy is rewritten from it
/// (coordinated, atomic) and only ever read on iOS.
struct SharedInsights: Codable, Equatable, Sendable {
    static let currentSchema = 1
    static let folderName = ".ecpad"
    static let fileName = "insights.json"

    var schema = Self.currentSchema
    var updated: Date
    var recent: [InsightItem] = []
    var themes: [ThemeTrend] = []
    var people: [PersonTrend] = []
    var patterns: [InsightItem] = []
    /// From Claude; optional and omitted when empty, so the schema stays 1 and older readers
    /// (which ignore it) and older copies (without it) keep working.
    var fromClaude: [ClaudeNote]? = nil
    /// For You Today and the day it was written for; optional and omitted when empty, like From Claude.
    var today: [DailyPick]? = nil
    var todayDay: String? = nil

    init?(_ state: InsightsState) {
        guard let updated = state.updated else { return nil }
        self.updated = updated
        recent = state.recent
        themes = state.themes
        people = state.people
        patterns = state.patterns
        fromClaude = state.fromClaude.isEmpty ? nil : state.fromClaude
        today = state.today.isEmpty ? nil : state.today
        todayDay = state.today.isEmpty ? nil : state.todayDay
    }

    /// The page's state from the shared copy (nothing to reuse for requests: iOS never writes).
    var state: InsightsState {
        var state = InsightsState()
        state.updated = updated
        state.recent = recent
        state.themes = themes
        state.people = people
        state.patterns = patterns
        state.fromClaude = fromClaude ?? []
        state.today = today ?? []
        state.todayDay = todayDay
        return state
    }

    static func url(in library: URL) -> URL {
        library.appendingPathComponent(folderName, isDirectory: true).appendingPathComponent(fileName)
    }

    /// iCloud Drive's old-style placeholder for a file not downloaded yet: `.insights.json.icloud`.
    static func placeholderURL(in library: URL) -> URL {
        library.appendingPathComponent(folderName, isDirectory: true).appendingPathComponent("." + fileName + ".icloud")
    }

    // MARK: Mac: write

    /// Writes `state` to the library, each person with their Personal OS match from `links` (by
    /// name; nil = the directory has not been read yet, so the copy's links are kept). A copy of the
    /// same date is rewritten only when just its links changed (a run in progress never shares
    /// partial sections). Coordinated with iCloud Drive, atomic. False when there was nothing to write.
    @discardableResult
    static func write(_ state: InsightsState, to library: URL, links: [String: PersonalOSLink]? = nil) throws -> Bool {
        guard var shared = SharedInsights(state) else { return false }
        let url = url(in: library)
        let existing: SharedInsights?
        if case .available(let copy) = read(library, requestDownload: { _ in }) { existing = copy } else { existing = nil }
        let kept = Dictionary((existing?.people ?? []).compactMap { person in person.personalOS.map { (person.name, $0) } },
                              uniquingKeysWith: { a, _ in a })
        for i in shared.people.indices { shared.people[i].personalOS = (links ?? kept)[shared.people[i].name] }
        if let existing, existing.updated == shared.updated {
            guard existing.people.map(\.name) == shared.people.map(\.name),
                  existing.people.map(\.personalOS) != shared.people.map(\.personalOS) else { return false }
            var relinked = existing
            for i in relinked.people.indices { relinked.people[i].personalOS = shared.people[i].personalOS }
            shared = relinked
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(shared)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var coordError: NSError?
        var writeError: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forReplacing, error: &coordError) { target in
            do { try data.write(to: target, options: .atomic) } catch { writeError = error }
        }
        if let error = coordError ?? writeError { throw error }
        return true
    }

    // MARK: iOS: read

    enum ReadResult: Equatable, Sendable {
        /// The Mac's copy, readable and of this schema.
        case available(SharedInsights)
        /// iCloud has not downloaded it yet; a download was requested.
        case downloading
        /// No copy in this library, or one this build cannot read (another schema, damaged).
        case missing
    }

    /// Reads the shared copy. A placeholder (old-style `.icloud` file, or a dataless file that
    /// iCloud reports as not current) asks iCloud to download it (`requestDownload`) and reads
    /// as `.downloading`. Reads are not coordinated, like the library scan: a busy File
    /// Provider must never block the page.
    static func read(_ library: URL, requestDownload: (URL) -> Void = MaterializedFile.requestDownload) -> ReadResult {
        switch SharedLibraryFile.read(url(in: library), requestDownload: requestDownload) {
        case .available(let data): return decode(data).map(ReadResult.available) ?? .missing
        case .downloading: return .downloading
        case .missing: return .missing
        }
    }

    /// The shared copy in `data`, or nil when it is of another schema or unreadable.
    static func decode(_ data: Data) -> SharedInsights? {
        struct Header: Decodable { let schema: Int }
        guard let header = try? JSONDecoder().decode(Header.self, from: data), header.schema == currentSchema else { return nil }
        return try? JSONDecoder().decode(SharedInsights.self, from: data)
    }
}
