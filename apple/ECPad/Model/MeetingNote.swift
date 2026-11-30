import Foundation

/// Granola's public share addresses are meeting identities, never ordinary web material. The
/// share page is client-rendered and intentionally is not fetched by EC Pad's web reader.
enum GranolaMeetingLink {
    static let pendingTitle = "Granola meeting"
    static let importingSubtitle = "Bringing this meeting in from Granola…"
    static let noKeySubtitle = "Add your Granola key in Settings to bring this meeting in"
    static let notFoundSubtitle = "Couldn't find this meeting in Granola"
    static let iphoneMissingSubtitle = "The Mac brings in this meeting's transcript the next time it syncs."

    static func documentID(in address: String) -> String? {
        guard let url = URL(string: address), url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), host == "notes.granola.ai" || host == "app.granola.ai" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        guard let last = parts.last, !["d", "notes"].contains(last.lowercased()) else { return nil }
        return last.removingPercentEncoding?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }

    static func isMeeting(_ address: String) -> Bool { documentID(in: address) != nil }

    /// A title the writer or Granola gave the link, or nil when it is only the address
    /// (`ProjectLinks.webTitle`, which "Add › Link…" writes first).
    static func meaningfulTitle(_ title: String, address: String) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ProjectLinks.webTitle(address), trimmed != address,
              !trimmed.lowercased().contains("granola.ai/"), !trimmed.hasPrefix(pendingTitle) else { return nil }
        return trimmed
    }

    /// A pending meeting card never shows the raw address: its own title, else "Granola meeting"
    /// and the meeting's date when known.
    static func cardTitle(_ title: String, address: String, date: Date?, timeZone: TimeZone = .current) -> String {
        if let title = meaningfulTitle(title, address: address) { return title }
        guard let date else { return pendingTitle }
        let format = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: Locale(identifier: "en_US"), timeZone: timeZone)
        return pendingTitle + " · " + date.formatted(format)
    }

    /// What the card says while the meeting is not in the library yet.
    static func pendingSubtitle(hasKey: Bool, notFound: Bool) -> String {
        if notFound { return notFoundSubtitle }
        return hasKey ? importingSubtitle : noKeySubtitle
    }
}

/// Resolves a share link against the account API: the link's id as an API note id, then a note
/// whose web address carries the same id (the listing's `web_url`, else the details of the newest
/// notes, at most `detailLimit`), then an exact title (and calendar day) when the link has a real
/// title. With no date hint, a title is safe only when it names exactly one account meeting.
final class GranolaMeetingLinkResolver {
    enum Resolution {
        case found(GranolaNoteDetail)
        /// Every route was tried and none matched: counts towards giving up on the link.
        case notFound(checked: Int)
        /// Granola could not be asked (network, rate limit, key): tried again later, not counted.
        case unavailable(String)
    }

    var note: (String) async throws -> GranolaNoteDetail
    var notes: () async throws -> [GranolaNoteSummary]
    var timeZone: TimeZone = .current
    var detailLimit = 25

    private var details: [String: Result<GranolaNoteDetail, Error>] = [:]
    private var candidates: [GranolaNoteSummary]?
    private var shareIDs: [String: String] = [:]

    init(note: @escaping (String) async throws -> GranolaNoteDetail,
         notes: @escaping () async throws -> [GranolaNoteSummary],
         timeZone: TimeZone = .current, detailLimit: Int = 25) {
        self.note = note
        self.notes = notes
        self.timeZone = timeZone
        self.detailLimit = detailLimit
    }

    /// One resolver lives for a resolution pass, so misses on several links reuse the same
    /// account listing and candidate details (including failed lookups).
    private func detail(_ id: String) async throws -> GranolaNoteDetail {
        if let cached = details[id] { return try cached.get() }
        do {
            let fetched = try await note(id)
            details[id] = .success(fetched)
            if let share = fetched.webURL.flatMap(GranolaMeetingLink.documentID(in:))?.lowercased(), shareIDs[share] == nil {
                shareIDs[share] = id
            }
            return fetched
        } catch {
            details[id] = .failure(error)
            throw error
        }
    }

    private func accountNotes() async throws -> [GranolaNoteSummary] {
        if let candidates { return candidates }
        let listed = try await notes()
        candidates = listed
        for summary in listed {
            let keys = [summary.id.lowercased(), summary.webURL.flatMap(GranolaMeetingLink.documentID(in:))?.lowercased()]
            for key in keys.compactMap({ $0 }) where shareIDs[key] == nil { shareIDs[key] = summary.id }
        }
        return listed
    }

    func resolution(address: String, title: String, date: Date?) async -> Resolution {
        guard let documentID = GranolaMeetingLink.documentID(in: address) else { return .notFound(checked: 0) }
        do { return .found(try await detail(documentID)) }
        catch GranolaError.http(let code) where code == 404 || code == 400 || code == 422 {}
        catch { return .unavailable(GranolaController.errorKind(error)) }
        let candidates: [GranolaNoteSummary]
        do { candidates = try await accountNotes() } catch { return .unavailable(GranolaController.errorKind(error)) }
        let wantedID = documentID.lowercased()
        func carriesID(_ webURL: String?) -> Bool {
            webURL.flatMap(GranolaMeetingLink.documentID(in:))?.lowercased() == wantedID
        }
        if let id = shareIDs[wantedID] {
            do { return .found(try await detail(id)) } catch { return .unavailable(GranolaController.errorKind(error)) }
        }
        if let titled = titleMatch(title, address: address, date: date, in: candidates) {
            do { return .found(try await detail(titled.id)) } catch { return .unavailable(GranolaController.errorKind(error)) }
        }
        // The listing carries no web address: compare the newest notes' details (same day first).
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let newestFirst = candidates.sorted { ($0.createdAt ?? "", $0.id) > ($1.createdAt ?? "", $1.id) }
        let ordered = date.map { day in
            newestFirst.filter { GranolaSync.date($0.createdAt).map { calendar.isDate($0, inSameDayAs: day) } == true }
                + newestFirst.filter { GranolaSync.date($0.createdAt).map { calendar.isDate($0, inSameDayAs: day) } != true }
        } ?? newestFirst
        var checked = 0
        for summary in ordered.prefix(detailLimit) where summary.webURL == nil {
            let detail: GranolaNoteDetail
            do { detail = try await self.detail(summary.id) }
            catch GranolaError.http(404) { continue }
            catch { return .unavailable(GranolaController.errorKind(error)) }
            checked += 1
            if carriesID(detail.webURL) { return .found(detail) }
        }
        return .notFound(checked: checked)
    }

    private func titleMatch(_ title: String, address: String, date: Date?, in candidates: [GranolaNoteSummary]) -> GranolaNoteSummary? {
        guard let title = GranolaMeetingLink.meaningfulTitle(title, address: address) else { return nil }
        let wanted = normalized(title)
        let sameTitle = candidates.filter { normalized($0.title ?? "") == wanted }
        guard let date else { return sameTitle.count == 1 ? sameTitle[0] : nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return sameTitle.first { summary in
            guard let candidate = GranolaSync.date(summary.createdAt) else { return false }
            return calendar.isDate(candidate, inSameDayAs: date)
        }
    }

    private func normalized(_ value: String) -> String {
        value.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// Per-link tries at finding a pending project meeting in Granola, kept beside the ledger (never in
/// the library). After `limit` definite misses a link is no longer tried automatically and its card
/// says so; Try Again in the card's menu clears it. A try that could not reach Granola only waits.
struct MeetingLinkAttempts: Codable, Equatable {
    struct Attempt: Codable, Equatable {
        var misses = 0
        var last: Date?
    }

    static let limit = 3
    static let retryAfter: TimeInterval = 10 * 60

    var links: [String: Attempt] = [:]

    func isDue(_ address: String, now: Date = Date()) -> Bool {
        guard let attempt = links[address] else { return true }
        guard attempt.misses < Self.limit else { return false }
        return attempt.last.map { now.timeIntervalSince($0) >= Self.retryAfter } ?? true
    }

    func gaveUp(_ address: String) -> Bool { (links[address]?.misses ?? 0) >= Self.limit }
    var gaveUpLinks: Set<String> { Set(links.filter { $0.value.misses >= Self.limit }.keys) }

    mutating func record(_ address: String, missed: Bool, now: Date = Date()) {
        var attempt = links[address] ?? Attempt()
        if missed { attempt.misses += 1 }
        attempt.last = now
        links[address] = attempt
    }

    static func load(from url: URL) -> MeetingLinkAttempts {
        guard let data = try? MaterializedFile.read(url) else { return MeetingLinkAttempts() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(MeetingLinkAttempts.self, from: data)) ?? MeetingLinkAttempts()
    }

    func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(self).write(to: url, options: [.atomic])
    }
}

/// Which note each Granola meeting became, shared by every device that opens the library:
/// `<library>/.ecpad/meetings.json` (hidden state, synced with the notes; never in note text).
/// The per-device ledger cannot see another device's import, so a meeting is looked up here
/// before it is made, and adopted instead of written twice.
struct SharedMeetingIndex: Codable, Equatable {
    static let fileName = "meetings.json"
    /// Granola meeting id → library path of its note.
    var meetings: [String: String] = [:]

    static func url(for library: URL) -> URL {
        library.appendingPathComponent(SharedInsights.folderName, isDirectory: true).appendingPathComponent(fileName)
    }

    /// Nil while iCloud is still downloading it; importers wait for the next scan.
    static func load(for library: URL) -> SharedMeetingIndex? {
        switch SharedLibraryFile.read(url(for: library)) {
        case .available(let data): return (try? JSONDecoder().decode(SharedMeetingIndex.self, from: data)) ?? SharedMeetingIndex()
        case .missing: return SharedMeetingIndex()
        case .downloading: return nil
        }
    }

    func save(for library: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try SharedLibraryFile.write(encoder.encode(self), to: Self.url(for: library))
    }

    /// Read, change, write (the file is tiny; the last writer of one id wins).
    static func update(for library: URL, _ change: (inout SharedMeetingIndex) -> Void) throws {
        guard var index = load(for: library) else { return }
        let before = index
        change(&index)
        if index != before { try index.save(for: library) }
    }

    /// A note (or folder) moved or trashed in EC Pad: its meetings follow.
    mutating func remap(from: String, to: String, descendants: Bool) {
        for (id, path) in meetings where path == from || (descendants && path.hasPrefix(from + "/")) {
            meetings[id] = to + path.dropFirst(from.count)
        }
    }
}

/// The plain Markdown document that represents a Granola meeting inside EC Pad. The source id and
/// web address deliberately are not inputs to the renderer: they stay in the Application Support
/// ledger and cannot leak into the writer's library.
enum MeetingNoteDocument {
    /// Meeting notes name their raw-material fold directly. Therapy and other connected notes keep
    /// the shared "Supporting excerpts" label used by `TranscriptFold`.
    static let transcriptLabel = TranscriptFold.meetingLabel

    /// Reuses the imported meeting's `Granola/<folder>/` directory and gives the note the readable
    /// `<yyyy-MM-dd> <Meeting title>.md` name from the product contract.
    static func path(replacing importedPath: String, title: String, date: Date, timeZone: TimeZone = .current) -> String {
        let folder = (importedPath as NSString).deletingLastPathComponent
        let visibleTitle = fileTitle(title)
        return folder + "/" + GranolaSync.day(date, timeZone) + " " + visibleTitle + ".md"
    }

    static func markdown(detail: GranolaNoteDetail, date: Date, cleanedTranscript: String?,
                         rawTranscript: [GranolaTranscriptEntry], timeZone: TimeZone = .current,
                         locale: Locale = Locale(identifier: "en_US_POSIX"), summary: String? = nil,
                         otherSpeaker: String = TranscriptFold.room) -> String {
        let title = detail.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "Untitled meeting"
        let options = GranolaSync.Options(allowedFolderIDs: [], includeTranscripts: false, timeZone: timeZone, locale: locale)
        var metadata = GranolaSync.longDate(date, options)
        let owner = detail.owner?.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let attendees = (detail.attendees ?? []).compactMap { $0.name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
            .filter { attendee in owner.map { $0.caseInsensitiveCompare(attendee) != .orderedSame } ?? true }
        if !attendees.isEmpty { metadata += " · " + attendees.joined(separator: ", ") }
        let summary = summary?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? detail.savedSummary
        let cleaned = cleanedTranscript?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        var sections = ["# \(title)", "", metadata]
        if let summary { sections += ["", "## Summary", "", summary] }
        sections += ["", "## Transcript"]
        if !cleaned.isEmpty { sections += ["", cleaned] }
        var document = sections.joined(separator: "\n") + "\n"
        if let raw = TranscriptFold.block(rawTranscript, other: otherSpeaker) {
            // Keep the summary's supporting excerpts separate from the full transcript.
            document += "\n" + transcriptLabel + "\n\n" + raw + "\n"
        }
        return document
    }

    /// Summary headings may be followed by Granola's own subheadings. Only the transcript, Claude's
    /// session analysis (or a new H1) ends the summary; folded raw text never counts as summary prose.
    private static func isSummaryHeading(_ heading: NoteHeading) -> Bool {
        heading.level == 2 && (heading.title.caseInsensitiveCompare("Summary") == .orderedSame
            || TranscriptSummaryStyle.allCases.contains { $0.heading.caseInsensitiveCompare(heading.title) == .orderedSame })
    }

    /// A heading that ends the summary and comes before the transcript: `## Transcript` or
    /// Claude's analysis (`SessionAnalysisEngine.isHeadingTitle`).
    private static func endsSummary(_ heading: NoteHeading) -> Bool {
        heading.level == 2 && (heading.title.caseInsensitiveCompare("Transcript") == .orderedSame
            || SessionAnalysisEngine.isHeadingTitle(heading.title))
    }

    /// The summary's body (UTF-16), from below its heading to the next H1, `endsSummary` heading or
    /// transcript fold; nil without a summary heading.
    static func summaryBody(in text: String) -> NSRange? {
        let source = text as NSString
        let headings = NoteOutline.headings(in: text)
        guard let heading = headings.first(where: isSummaryHeading) else { return nil }
        let start = NSMaxRange(source.lineRange(for: NSRange(location: heading.location, length: 0)))
        let next = headings.first { $0.location >= start && ($0.level == 1 || endsSummary($0)) }
        var end = next.map { source.lineRange(for: NSRange(location: $0.location, length: 0)).location } ?? source.length
        for label in [TranscriptFold.label, TranscriptFold.meetingLabel] {
            let fold = source.range(of: label, range: NSRange(location: start, length: end - start))
            if fold.location != NSNotFound {
                end = source.lineRange(for: NSRange(location: fold.location, length: 0)).location
            }
        }
        return NSRange(location: start, length: end - start)
    }

    static func hasSummary(_ text: String) -> Bool {
        guard let range = summaryBody(in: text) else { return false }
        // Conservatively preserve any existing summary text, even if it is only a label or quote.
        return !(text as NSString).substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The summary's text, trimmed; nil when the note has none.
    static func summaryText(in text: String) -> String? {
        summaryBody(in: text).flatMap { (text as NSString).substring(with: $0).trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
    }

    static func fillingSummary(_ summary: String, in text: String) -> String {
        guard !hasSummary(text), !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return text }
        let source = text as NSString
        if let range = summaryBody(in: text) {
            let gap = range.location > 0 && source.character(at: range.location - 1) != 10 ? "\n\n" : "\n"
            return source.replacingCharacters(in: range, with: gap + summary.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n")
        }
        let transcript = NoteOutline.headings(in: text).first(where: endsSummary)
        let fold = [TranscriptFold.label, TranscriptFold.meetingLabel].map { source.range(of: $0).location }.min() ?? NSNotFound
        let insertion = transcript.map { source.lineRange(for: NSRange(location: $0.location, length: 0)).location }
            ?? (fold == NSNotFound ? source.length : source.lineRange(for: NSRange(location: fold, length: 0)).location)
        let prefix = source.substring(to: insertion)
        let gap = prefix.isEmpty || prefix.hasSuffix("\n\n") ? "" : prefix.hasSuffix("\n") ? "\n" : "\n\n"
        return prefix + gap + "## Summary\n\n" + summary.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n"
            + source.substring(from: insertion)
    }

    private static func fileTitle(_ title: String) -> String {
        let unsafe = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))
        let replaced = String(title.unicodeScalars.map { unsafe.contains($0) ? Character("-") : Character($0) })
        var clean = replaced.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while clean.hasPrefix(".") { clean.removeFirst() }
        if clean.isEmpty { clean = "Untitled meeting" }
        return String(clean.prefix(120))
    }
}

/// Rewrites every path known to belong to one Granola id into its one meeting-note path. Removing
/// first makes the operation idempotent and lets an old and a new path collapse to one entry.
enum MeetingProjectEntry {
    static func rewriting(granolaID: String, oldPaths: Set<String>, newPath: String, title: String,
                          in text: String, projectPath: String) -> String {
        guard !granolaID.isEmpty else { return text }
        var next = text
        for path in oldPaths.union([newPath]) {
            next = ProjectFile.removing(target: path, from: next, path: projectPath)
        }
        return ProjectFile.adding(title: title, target: newPath, section: .conversations, to: next, path: projectPath)
    }
}

/// The bounded lazy pass: project activity is the priority, and a meeting shared by projects is
/// still fetched only once. An id `isDue` refuses (one Granola can't serve, one that failed this
/// launch) takes none of the `limit` places, so the meetings behind it are reached.
enum MeetingBackfill {
    struct ProjectActivity: Equatable, Sendable {
        var folder: String
        var modified: Date
        var meetingIDs: [String]
    }

    static func due(_ projects: [ProjectActivity], materialized: Set<String>, limit: Int = 5,
                    isDue: (String) -> Bool = { _ in true }) -> [String] {
        guard limit > 0 else { return [] }
        var seen = materialized
        var result: [String] = []
        for project in projects.sorted(by: { $0.modified < $1.modified }) {
            for id in project.meetingIDs where isDue(id) && seen.insert(id).inserted {
                result.append(id)
                if result.count == limit { return result }
            }
        }
        return result
    }
}

/// The two Granola reads a meeting document needs. Closures make tests incapable of falling
/// through to the network while production adapts the existing serial Granola client.
struct MeetingNoteSource {
    var note: (String) async throws -> GranolaNoteDetail
    var transcript: (String) async throws -> [GranolaTranscriptEntry]

    init(note: @escaping (String) async throws -> GranolaNoteDetail,
         transcript: @escaping (String) async throws -> [GranolaTranscriptEntry]) {
        self.note = note
        self.transcript = transcript
    }

    /// An id Granola can't serve (`GranolaNoteID.isWellFormed`) throws `.unservableID` before any
    /// request: Get Note answers 400 for it every time.
    init(client: GranolaClient, detail: GranolaNoteDetail? = nil) {
        note = { id in
            guard GranolaNoteID.isWellFormed(id) else { throw GranolaError.unservableID }
            if let detail, detail.id == id { return detail }
            return try await client.note(id)
        }
        transcript = { id in
            guard GranolaNoteID.isWellFormed(id) else { throw GranolaError.unservableID }
            return try await client.transcript(id)
        }
    }
}

/// Which Granola request failed while a meeting was being made; the log names the step and the
/// underlying kind (`GranolaController.errorKind`), never the note.
struct MeetingImportFailure: Error {
    var step: String
    var underlying: Error
}

struct MeetingNoteMaterializer {
    struct Result {
        var entry: GranolaLedger.Entry
        var writtenURL: URL
        var cleanupFailed: Bool
        var summaryFailed = false
        var changed = true
    }

    let store: LibraryStore
    let source: MeetingNoteSource
    let cleaner: TranscriptCleaner
    var timeZone: TimeZone = .current
    var locale = Locale(identifier: "en_US_POSIX")
    var therapyFolderIDs: Set<String> = []
    /// Focused tests use plain temporary-file operations because direct `xctest` cannot reach the
    /// macOS file-coordination service. Production always leaves these nil.
    var readOverride: ((String) throws -> String?)? = nil
    var replaceOverride: ((String, String, String, String) throws -> URL)? = nil

    @MainActor
    func run(id: String, entry: GranolaLedger.Entry, request: AIRequest?, cleanupRequest: AIRequest? = nil,
             isCurrent: @escaping () -> Bool,
             progress: @escaping (String) -> Void) async throws -> Result {
        guard isCurrent(), !Task.isCancelled else { throw CancellationError() }
        guard !entry.tombstone, !entry.path.hasPrefix(GroupID.trash + "/") else { throw LibraryError.cannotModify("Trash") }
        let existing = try read(entry.path)
        // A pending entry has no hash: a file at its proposed name can belong to somebody else.
        let imported = entry.isMeetingNote || !entry.hash.isEmpty
        if imported, let existing, MeetingNoteDocument.hasSummary(existing) {
            var next = entry
            next.meetingNote = true
            return Result(entry: next, writtenURL: store.root.appendingPathComponent(entry.path),
                          cleanupFailed: false, changed: false)
        }
        // Missing imported files must not reappear as a side effect of picking them again.
        if imported, existing == nil { throw LibraryError.notFound("Sheet") }
        let repairing = imported && existing != nil
        let detail: GranolaNoteDetail
        do { detail = try await source.note(id) }
        catch is CancellationError { throw CancellationError() }
        catch { throw MeetingImportFailure(step: "detail", underlying: error) }
        guard isCurrent(), !Task.isCancelled else { throw CancellationError() }
        var raw: [GranolaTranscriptEntry] = []
        if !(repairing && detail.savedSummary != nil) {
            do { raw = try await source.transcript(id) }
            catch is CancellationError { throw CancellationError() }
            // Granola has no transcript for a note that was never recorded: the note still comes in.
            catch GranolaError.http(404) { raw = [] }
            catch { throw MeetingImportFailure(step: "transcript", underlying: error) }
        }
        guard isCurrent(), !Task.isCancelled else { throw CancellationError() }
        let therapy = (detail.folderMembership ?? []).contains { $0.isTherapy || therapyFolderIDs.contains($0.id) }
            || (entry.path as NSString).deletingLastPathComponent.split(separator: "/")
                .contains { $0.localizedCaseInsensitiveContains("therapy") }
        let title = detail.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? entry.title
        var summary = detail.savedSummary
        if summary == nil, request != nil, !raw.isEmpty {
            do {
                // Exactly the validated, first-person prompt and renderer connected therapy notes use.
                summary = try await GranolaImportContext(request: { request }, isCurrent: isCurrent)
                    .summarize(title: title, transcript: raw, style: .summary,
                               summaryStyle: therapy ? .therapy : .general, firstPerson: therapy, progress: progress)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // The transcript is still useful; leave the summary absent and offer a retry.
            }
        }
        guard isCurrent(), !Task.isCancelled else { throw CancellationError() }
        if repairing, let existing {
            var refreshed = entry
            refreshed.updatedAt = detail.updatedAt ?? entry.updatedAt
            refreshed.webURL = detail.webURL ?? entry.webURL
            return try repair(entry: refreshed, existing: existing, summary: summary)
        }
        let attendees = (detail.attendees ?? []).compactMap { $0.name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
        var cleaned: String?
        var cleanupFailed = false
        do {
            cleaned = try await cleaner.clean(entries: raw, attendees: attendees, request: cleanupRequest,
                                              isCurrent: isCurrent, progress: progress)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            cleanupFailed = true
        }
        guard isCurrent(), !Task.isCancelled else { throw CancellationError() }

        let date = GranolaSync.date(detail.createdAt) ?? entry.date
        let desired = MeetingNoteDocument.path(replacing: entry.path, title: title, date: date, timeZone: timeZone)
        let path = try freePath(desired, replacing: entry.path, expectedHash: entry.hash)
        let content = MeetingNoteDocument.markdown(detail: detail, date: date, cleanedTranscript: cleaned,
                                                   rawTranscript: raw, timeZone: timeZone, locale: locale,
                                                   summary: summary, otherSpeaker: therapy ? "Therapist" : TranscriptFold.room)
        let url: URL
        if let replaceOverride {
            url = try replaceOverride(entry.path, path, entry.hash, content)
        } else {
            url = try store.replaceOwnedMeeting(from: entry.path, to: path, expectedHash: entry.hash, content: content)
        }
        var next = entry
        next.path = path
        next.hash = GranolaLedger.hash(content)
        next.title = title
        next.date = date
        next.updatedAt = detail.updatedAt ?? entry.updatedAt
        next.meetingNote = true
        next.legacyPaths = Array(entry.allPaths.subtracting([path])).sorted()
        next.webURL = detail.webURL
        return Result(entry: next, writtenURL: url, cleanupFailed: cleanupFailed, summaryFailed: summary == nil)
    }

    /// Only the missing summary changes, inside a coordinated read/compare/write. A save while
    /// Claude was working cancels the repair; it never creates a second file or replaces new writing.
    private func repair(entry: GranolaLedger.Entry, existing: String, summary: String?) throws -> Result {
        guard let summary, !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            var next = entry
            next.meetingNote = true
            return Result(entry: next, writtenURL: store.root.appendingPathComponent(entry.path),
                          cleanupFailed: false, summaryFailed: true, changed: false)
        }
        let content = MeetingNoteDocument.fillingSummary(summary, in: existing)
        let url: URL
        if let replaceOverride {
            guard try read(entry.path) == existing else { throw TranscriptSummaryError.changedSource }
            url = try replaceOverride(entry.path, entry.path, GranolaLedger.hash(existing), content)
        } else {
            guard let written = try store.updateFile(entry.path, transform: { current in
                guard current == existing else { throw TranscriptSummaryError.changedSource }
                return content
            }) else { throw TranscriptSummaryError.changedSource }
            url = written
        }
        var next = entry
        next.edited = entry.edited || (!entry.hash.isEmpty && GranolaLedger.hash(existing) != entry.hash)
        next.hash = GranolaLedger.hash(content)
        next.meetingNote = true
        return Result(entry: next, writtenURL: url, cleanupFailed: false)
    }

    private func freePath(_ desired: String, replacing old: String, expectedHash: String) throws -> String {
        if desired == old {
            guard let current = try read(desired) else { return desired }
            if !expectedHash.isEmpty, GranolaLedger.hash(current) == expectedHash { return desired }
        }
        if try read(desired) == nil { return desired }
        let ns = desired as NSString
        let folder = ns.deletingLastPathComponent
        let base = (ns.lastPathComponent as NSString).deletingPathExtension
        var number = 2
        while true {
            let candidate = folder + "/" + base + " \(number).md"
            if candidate == old { return candidate }
            if try read(candidate) == nil { return candidate }
            number += 1
        }
    }

    private func read(_ path: String) throws -> String? {
        if let readOverride { return try readOverride(path) }
        return try store.readIfPresent(path)
    }
}
