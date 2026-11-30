import Foundation

enum TherapyNotesError: LocalizedError {
    case existingFile, missingFile, recoveryConflict, invalidLedger, invalidDate, changedFile

    var errorDescription: String? {
        switch self {
        case .changedFile: "This note changed outside JC Pad. Reopen it before syncing again."
        case .existingFile: "A Therapy Notes file already exists. Rename it before starting the collection."
        case .missingFile: "The connected note was moved or deleted. Reconnect it in Note Settings to resume."
        case .recoveryConflict: "The connected note changed during an interrupted sync. Your writing was preserved; the collection needs recovery before it can continue."
        case .invalidLedger: "The transcript sync history couldn't be read. No transcripts were added."
        case .invalidDate: "A meeting has no readable date. No transcript was added for that session."
        }
    }
}

/// Add-only collection placed in the note's date order; bookkeeping stays outside the Markdown library.
/// A durable intent bridges the Markdown write and the imported-ID commit.
struct TherapyNotesCollection {
    static let path = "therapy-notes.md"

    private struct Ledger: Codable {
        struct Pending: Codable {
            var meetingID: String
            var beforeHash: String?
            var path: String? = nil
            var afterHash: String
        }
        var created = false
        var imported: Set<String> = []
        var pending: Pending?
        /// Full transcripts in the excerpts folds (`TranscriptFold`), per meeting ID. Optional, so
        /// ledgers from before it (and builds that ignore it) still read.
        var transcripts: [String: TranscriptMark]?
    }

    /// Where a session's full transcript stands: in the note, not available from Granola (it has
    /// none, the session was pasted, or the meeting left the folder), its session not found in the
    /// note, or a fetch that failed and is tried again after `retryAfter`.
    struct TranscriptMark: Codable, Equatable {
        enum State: String { case added, unavailable, notInNote, failed }
        var state: State
        var attempts = 0
        var retryAfter: Date?

        init(state: State, attempts: Int = 0, retryAfter: Date? = nil) {
            self.state = state; self.attempts = attempts; self.retryAfter = retryAfter
        }

        private enum CodingKeys: String, CodingKey { case state, attempts, retryAfter }
        /// A state from a newer build reads as `failed` (tried again), never as a broken ledger.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            state = State(rawValue: (try? c.decode(String.self, forKey: .state)) ?? "") ?? .failed
            attempts = (try? c.decodeIfPresent(Int.self, forKey: .attempts)) ?? 0
            retryAfter = try? c.decodeIfPresent(Date.self, forKey: .retryAfter)
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(state.rawValue, forKey: .state)
            if attempts > 0 { try c.encode(attempts, forKey: .attempts) }
            try c.encodeIfPresent(retryAfter, forKey: .retryAfter)
        }
    }

    let store: LibraryStore
    let ledgerURL: URL
    var destination = Self.path
    /// Journal imports resolve each recording's own day at write time. The connection's
    /// stable ledger remains shared across all its daily destinations.
    var dailyDestination: ((Date) throws -> String)?
    var dailyExpectedContent: (String) -> String? = { _ in nil }
    var canAppendDaily: (String) -> Bool = { _ in true }
    var didWriteDailyContent: (String, String) -> Void = { _, _ in }
    var dailyNote = false

    private func routed(to date: Date) throws -> Self? {
        guard let dailyDestination else { return nil }
        let path = try dailyDestination(date)
        guard canAppendDaily(path) else { throw CancellationError() }
        var next = self
        next.destination = path
        next.dailyDestination = nil
        next.dailyNote = true
        next.adoptsExisting = true
        next.didWriteContent = { didWriteDailyContent(path, $0) }
        return next
    }

    var adoptsExisting = false
    /// Off for Journal entry imports: those sections carry no "Open in Granola" line, so
    /// the ledger, then that day's `### title` line (a fresh ledger: reinstall, second Mac)
    /// and, on explicit backfill, the date heading prevent duplicates.
    var includesSourceLink = true
    /// Summary imports: the session's full transcript goes into its excerpts fold
    /// (`TranscriptFold`), with Granola's "Them" shown as `otherSpeaker` ("Therapist" for therapy).
    var foldsTranscripts = false
    var otherSpeaker = TranscriptFold.room
    var persist: (Data, URL) throws -> Void = { try Self.persistLedger($0, to: $1) }
    /// Publish the bytes just committed, after coordination ends and before the next append.
    /// An open editor must not reread the file or reconcile against an older library scan.
    var didWriteContent: (String) -> Void = { _ in }

    private func updateFile(_ transform: (String?) throws -> String?) throws -> URL? {
        var content: String?
        let written = try store.updateFile(destination) { current in
            let next = try transform(current)
            content = next
            return next
        }
        if written != nil, let content { didWriteContent(content) }
        return written
    }

    static func ledgerURL(for library: URL) -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let key = LibraryLocation.storageKey(for: library)
        return support.appendingPathComponent("EC Pad/Therapy/\(key).json")
    }

    static func persistLedger(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: [.atomic])
    }

    private func load() throws -> Ledger {
        guard FileManager.default.fileExists(atPath: ledgerURL.path) else { return Ledger() }
        do { return try JSONDecoder().decode(Ledger.self, from: MaterializedFile.read(ledgerURL)) }
        catch { throw TherapyNotesError.invalidLedger }
    }

    private func save(_ ledger: Ledger) throws { try persist(JSONEncoder().encode(ledger), ledgerURL) }

    func importedIDs() throws -> Set<String> { try load().imported }

    func transcriptMarks() throws -> [String: TranscriptMark] { try load().transcripts ?? [:] }

    /// Saves transcript marks over the ledger's; imports and the pending intent are untouched.
    func recordTranscripts(_ marks: [String: TranscriptMark]) throws {
        guard !marks.isEmpty else { return }
        var ledger = try load()
        ledger.transcripts = (ledger.transcripts ?? [:]).merging(marks) { $1 }
        try save(ledger)
    }

    /// The note as it was before the transcript backfill first wrote to it: one copy, beside the
    /// ledger in Application Support (never in the library), written once and never replaced.
    var transcriptBackupURL: URL { ledgerURL.deletingPathExtension().appendingPathExtension("before-full-transcripts.md") }

    /// A fetched transcript for the session whose `[Open in Granola](…)` line holds `sourceURL`.
    struct TranscriptInsert: Equatable {
        let meetingID: String
        let sourceURL: String
        let block: String
    }

    struct TranscriptPlacement: Equatable {
        var added: [String] = []
        /// The session already holds it: a transcript part, or its visible text is the transcript.
        var present: [String] = []
        var notInNote: [String] = []
    }

    /// The session already holds its transcript: a transcript part in its fold, or (imported in
    /// Transcript style) speaker paragraphs and no excerpts label. Never add one twice.
    static func holdsTranscript(_ session: NSRange, in text: String, source: NSString? = nil) -> Bool {
        if TranscriptFold.hasTranscript(in: session, of: text) { return true }
        let body = (source ?? text as NSString).substring(with: session)
        let labeled = body.components(separatedBy: .newlines).contains { $0.trimmingCharacters(in: .whitespaces) == TranscriptFold.label }
        return !labeled && TranscriptSections.isTranscriptLike(body)
    }

    /// Where each transcript goes in `text`: after its session's excerpts (`TranscriptFold.insertion`).
    static func transcriptEdits(_ inserts: [TranscriptInsert], in text: String)
        -> (edits: [(range: NSRange, replacement: String)], placement: TranscriptPlacement) {
        let source = text as NSString
        let headings = NoteOutline.headings(in: text)
        var placement = TranscriptPlacement()
        var edits: [(range: NSRange, replacement: String)] = []
        for insert in inserts {
            guard let session = TranscriptFold.session(linkedTo: insert.sourceURL, in: text, headings: headings) else {
                placement.notInNote.append(insert.meetingID); continue
            }
            guard !holdsTranscript(session, in: text, source: source),
                  let place = TranscriptFold.insertion(of: insert.block, session: session, in: text),
                  !edits.contains(where: { $0.range.location == place.location }) else {
                placement.present.append(insert.meetingID); continue
            }
            edits.append((NSRange(location: place.location, length: 0), place.text))
            placement.added.append(insert.meetingID)
        }
        return (edits.sorted { $0.range.location < $1.range.location }, placement)
    }

    /// Puts fetched transcripts into their sessions' folds in one coordinated write, with the
    /// imports' guards: the open note's saved text must be what is on disk and no interrupted write
    /// may be pending. Before the first write a copy of the note goes to `transcriptBackupURL`
    /// (once). `applyInEditor` gets the text and the edits while the file is coordinated: nil when
    /// the note is not open (written here), true when the open editor applied them as one undo
    /// step, false when its text no longer matches (`changedFile`). Marks every insert afterwards.
    func addTranscripts(_ inserts: [TranscriptInsert], expectedContent: String? = nil,
                        applyInEditor: (String, [(range: NSRange, replacement: String)]) -> Bool? = { _, _ in nil },
                        didWrite: (URL) -> Void = { _ in }) throws -> TranscriptPlacement {
        guard !inserts.isEmpty else { return TranscriptPlacement() }
        var placement = TranscriptPlacement()
        let written = try updateFile { current in
            guard let current else { throw TherapyNotesError.missingFile }
            if let expectedContent, current != expectedContent { throw TherapyNotesError.changedFile }
            guard try load().pending == nil else { throw TherapyNotesError.recoveryConflict }
            let planned = Self.transcriptEdits(inserts, in: current)
            placement = planned.placement
            guard !planned.edits.isEmpty else { return nil }
            if !FileManager.default.fileExists(atPath: transcriptBackupURL.path) {
                try persist(Data(current.utf8), transcriptBackupURL) // No backup, no write.
            }
            switch applyInEditor(current, planned.edits) {
            case nil: return NoteOutline.applying(planned.edits, to: current)
            case true?: return nil
            case false?: throw TherapyNotesError.changedFile
            }
        }
        if let written { didWrite(written) }
        var marks: [String: TranscriptMark] = [:]
        for id in placement.added + placement.present { marks[id] = TranscriptMark(state: .added) }
        for id in placement.notInNote { marks[id] = TranscriptMark(state: .notInNote) }
        try recordTranscripts(marks)
        return placement
    }

    /// `summary` with the full transcript after its excerpts (Summary imports), and whether it went in.
    private func folding(_ summary: String, _ transcript: [GranolaTranscriptEntry]) -> (body: String, folded: Bool) {
        guard foldsTranscripts, let block = TranscriptFold.block(transcript, other: otherSpeaker) else { return (summary, false) }
        return (TranscriptFold.appending(block, to: summary), true)
    }

    private static func isEmptyNote(_ text: String) -> Bool {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.isEmpty || (lines.count == 1 && lines[0].hasPrefix("# "))
    }

    func hasEmptyDestination(expectedContent: String? = nil) throws -> Bool {
        let current = try store.read(destination).content
        if let expectedContent, current != expectedContent { throw TherapyNotesError.changedFile }
        return Self.isEmptyNote(current)
    }

    /// Explicit backfill can restore a cleared destination. Automatic sync never
    /// resets history, and any body text or interrupted write makes this a no-op/error.
    func restoreEmptyNoteHistory(expectedContent: String? = nil) throws {
        _ = try updateFile { current in
            guard let current else { throw TherapyNotesError.missingFile }
            if let expectedContent, current != expectedContent { throw TherapyNotesError.changedFile }
            guard Self.isEmptyNote(current) else { return nil }
            var ledger = try load()
            guard ledger.pending == nil else { throw TherapyNotesError.recoveryConflict }
            guard !ledger.imported.isEmpty else { return nil }
            let backup = ledgerURL.appendingPathExtension("before-restore-\(UUID().uuidString).json")
            try persist(JSONEncoder().encode(ledger), backup)
            ledger.imported = []
            try save(ledger)
            return nil
        }
    }

    /// Only an explicit backfill may re-import a section absent from the note.
    /// A retained source link OR date heading conservatively preserves edited sections,
    /// including renamed meeting titles and handwritten date formats. Never rewrite text.
    func restoreMissingMeetingHistory(meetingID: String, date: Date, sourceURL: String?,
                                      expectedContent: String? = nil, timeZone: TimeZone = .current) throws -> Bool {
        var restored = false
        _ = try updateFile { current in
            guard let current else { throw TherapyNotesError.missingFile }
            if let expectedContent, current != expectedContent { throw TherapyNotesError.changedFile }
            var ledger = try load()
            guard ledger.pending == nil else { throw TherapyNotesError.recoveryConflict }
            guard ledger.imported.contains(meetingID) else { return nil }
            if let sourceURL, !sourceURL.isEmpty, current.contains(sourceURL) { return nil }
            let day = GranolaSync.day(date, timeZone)
            if NoteOutline.headings(in: current).contains(where: { NoteOutline.dateKey($0.title) == day }) { return nil }
            let backup = ledgerURL.appendingPathExtension("before-restore-\(UUID().uuidString).json")
            try persist(JSONEncoder().encode(ledger), backup)
            ledger.imported.remove(meetingID)
            try save(ledger)
            restored = true
            return nil
        }
        return restored
    }

    @discardableResult
    func append(meetingID: String, title: String, date: Date, sourceURL: String?,
                transcript: [GranolaTranscriptEntry], summary: String? = nil, timeZone: TimeZone = .current, expectedContent: String? = nil, didWrite: (URL) -> Void = { _ in }) throws -> URL? {
        if let next = try routed(to: date) {
            return try next.append(meetingID: meetingID, title: title, date: date, sourceURL: sourceURL,
                transcript: transcript, summary: summary, timeZone: timeZone,
                expectedContent: dailyExpectedContent(next.destination), didWrite: didWrite)
        }
        let body = summary.map { folding($0, transcript) } ?? (body: Self.transcriptParagraphs(transcript), folded: false)
        let paragraphs = body.body
        guard !paragraphs.isEmpty else { return nil }
        let day = GranolaSync.day(date, timeZone)
        return try commit(meetingID: meetingID, sourceURL: sourceURL, entry: (day, title), expectedContent: expectedContent,
                          foldedTranscript: body.folded, didWrite: didWrite) { current in
            if dailyNote {
                let section = Self.section(title: title, date: date, sourceURL: sourceURL, body: paragraphs,
                    timeZone: timeZone, includesSourceLink: includesSourceLink,
                    layout: JournalLayout(dayLevel: 1), includesDayHeading: false)
                return Self.appending(section, to: current ?? "")
            }
            let days = JournalLayout.standard
            let section = Self.section(title: title, date: date, sourceURL: sourceURL, body: paragraphs, timeZone: timeZone,
                                       includesSourceLink: includesSourceLink, layout: days)
            return Self.inserting(section, day: day, into: current ?? "# Therapy Notes\n", level: days.dayLevel)
        }
    }

    /// A pasted transcript for a meeting the API cannot list. Same section and
    /// placement as `append` (see `inserting`).
    @discardableResult
    func insert(manualID: String, title: String, date: Date, sourceURL: String?,
                transcript: [GranolaTranscriptEntry], summary: String?, timeZone: TimeZone = .current,
                expectedContent: String? = nil, didWrite: (URL) -> Void = { _ in }) throws -> URL? {
        if let next = try routed(to: date) {
            return try next.insert(manualID: manualID, title: title, date: date, sourceURL: sourceURL,
                transcript: transcript, summary: summary, timeZone: timeZone,
                expectedContent: dailyExpectedContent(next.destination), didWrite: didWrite)
        }
        let body = summary.map { folding($0, transcript) } ?? (body: Self.transcriptParagraphs(transcript), folded: false)
        let paragraphs = body.body
        guard !paragraphs.isEmpty else { return nil }
        let day = GranolaSync.day(date, timeZone)
        return try commit(meetingID: manualID, sourceURL: sourceURL, entry: (day, title), expectedContent: expectedContent,
                          foldedTranscript: body.folded, didWrite: didWrite) { current in
            if dailyNote {
                let section = Self.section(title: title, date: date, sourceURL: sourceURL, body: paragraphs,
                    timeZone: timeZone, includesSourceLink: includesSourceLink,
                    layout: JournalLayout(dayLevel: 1), includesDayHeading: false)
                return Self.appending(section, to: current ?? "")
            }
            let days = JournalLayout.standard
            let section = Self.section(title: title, date: date, sourceURL: sourceURL, body: paragraphs, timeZone: timeZone,
                                       includesSourceLink: includesSourceLink, layout: days)
            return Self.inserting(section, day: day, into: current ?? "# Therapy Notes\n", level: days.dayLevel)
        }
    }

    /// Ledger ID for a pasted transcript: its Granola link, else its day plus a content hash.
    static func manualID(date: Date, sourceURL: String?, transcript text: String, timeZone: TimeZone = .current) -> String {
        if let sourceURL, !sourceURL.isEmpty { return "manual:" + sourceURL }
        return "manual:" + GranolaSync.day(date, timeZone) + ":" + GranolaLedger.hash(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Read-only duplicate check, so a pasted session already in the note is not
    /// sent to Claude. `insert` repeats the check under file coordination.
    func contains(meetingID: String, sourceURL: String?) throws -> Bool {
        if try load().imported.contains(meetingID) { return true }
        guard let sourceURL, !sourceURL.isEmpty else { return false }
        return try store.readIfPresent(destination)?.contains(sourceURL) == true
    }

    /// Shared write path: the durable pending intent and the imported-ID commit.
    private func commit(meetingID: String, sourceURL: String?, entry: (day: String, title: String), expectedContent: String?,
                        foldedTranscript: Bool = false, didWrite: (URL) -> Void, compose: (String?) -> String) throws -> URL? {
        var ledger = try load()
        // A crash may leave the previous day's durable intent pending. Reconcile that
        // file before checking the next day's bytes; never compare hashes across days.
        if let pending = ledger.pending, let path = pending.path, path != destination {
            let hash = try store.readIfPresent(path).map(GranolaLedger.hash)
            if hash == pending.afterHash { ledger.imported.insert(pending.meetingID) }
            else if hash != pending.beforeHash { throw TherapyNotesError.recoveryConflict }
            ledger.pending = nil
            try save(ledger)
        }
        let written = try updateFile { current in
            if let expectedContent, current != expectedContent { throw TherapyNotesError.changedFile }
            if adoptsExisting && current == nil { throw TherapyNotesError.missingFile }
            let currentHash = current.map(GranolaLedger.hash)
            if let pending = ledger.pending {
                if currentHash == pending.afterHash {
                    ledger.created = true
                    ledger.imported.insert(pending.meetingID)
                } else if currentHash != pending.beforeHash {
                    throw TherapyNotesError.recoveryConflict
                }
                ledger.pending = nil
                try save(ledger)
            }
            if ledger.created && current == nil { throw TherapyNotesError.missingFile }
            if !adoptsExisting && !ledger.created && current != nil { throw TherapyNotesError.existingFile }
            guard !ledger.imported.contains(meetingID) else { return nil }
            // A retained Granola link means this meeting is already in the note,
            // perhaps under a handwritten heading: record it, never duplicate it.
            // A journal section has no link: the same day already holding its `### title`
            // line means it arrived before this ledger did (a reinstall or another Mac).
            let present = includesSourceLink
                ? sourceURL.map { !$0.isEmpty && current?.contains($0) == true } ?? false
                : dailyNote ? (current.map { NoteOutline.headings(in: $0).contains {
                    $0.level >= 2 && $0.title.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(entry.title.trimmingCharacters(in: .whitespaces)) == .orderedSame
                } } ?? false)
                : current.map { Self.hasEntry(titled: entry.title, day: entry.day, in: $0, layout: .standard) } ?? false
            if present {
                ledger.imported.insert(meetingID)
                try save(ledger)
                return nil
            }
            let next = compose(current)
            ledger.pending = .init(meetingID: meetingID, beforeHash: currentHash, path: destination, afterHash: GranolaLedger.hash(next))
            try save(ledger) // A failed intent save must prevent the Markdown write.
            return next
        }
        if let written {
            // Refresh an open editor even if the following history commit fails.
            didWrite(written)
            ledger.created = true
            ledger.imported.insert(meetingID)
            ledger.pending = nil
            if foldedTranscript { ledger.transcripts = (ledger.transcripts ?? [:]).merging([meetingID: .init(state: .added)]) { $1 } }
            try save(ledger) // If this fails, the durable pending hashes recover on retry.
        }
        return written
    }

    /// True when a day section for `day` (at `layout.dayLevel`) has a title line at
    /// `layout.titleLevel` (`### title` by default; trimmed, any case).
    static func hasEntry(titled title: String, day: String, in text: String, layout: JournalLayout = .standard) -> Bool {
        let wanted = title.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let source = text as NSString
        let headings = NoteOutline.headings(in: text)
        let marker = layout.titleMarker
        return headings.indices.contains { index in
            guard headings[index].level == layout.dayLevel, NoteOutline.dateKey(headings[index].title) == day else { return false }
            let start = source.lineRange(for: NSRange(location: headings[index].location, length: 0)).location
            let end = JournalLayout.sectionEnd(after: index, level: layout.dayLevel, in: headings, source: source)
            return source.substring(with: NSRange(location: start, length: end - start)).components(separatedBy: .newlines).contains { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                return trimmed.hasPrefix(marker) && trimmed.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
                    .caseInsensitiveCompare(wanted) == .orderedSame
            }
        }
    }

    static func section(title: String, date: Date, sourceURL: String?, body: String, timeZone: TimeZone,
                        includesSourceLink: Bool = true, dateStyle: NoteOutline.DateStyle = .iso,
                        layout: JournalLayout = .standard, includesDayHeading: Bool = true) -> String {
        let cleanTitle = title.components(separatedBy: .newlines).joined(separator: " ")
        var section = (includesDayHeading ? layout.dayMarker + dateStyle.heading(for: GranolaSync.day(date, timeZone)) + "\n\n" : "")
            + layout.titleMarker + cleanTitle + "\n\n"
        if includesSourceLink, let sourceURL, let url = URL(string: sourceURL),
           ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
           url.host != nil {
            let safe = url.absoluteString.replacingOccurrences(of: ">", with: "%3E")
            section += "[Open in Granola](\(safe.contains(" ") || safe.contains(")") ? "<\(safe)>" : safe))\n\n"
        }
        return section + body + "\n"
    }

    private static func appending(_ section: String, to before: String) -> String {
        let separator = before.hasSuffix("\n\n") ? "" : (before.hasSuffix("\n") ? "\n" : "\n\n")
        return before + separator + section
    }

    enum DateOrder { case ascending, descending }

    /// The direction of the note's date headings at `level`, from its first and last
    /// dated heading; nil with fewer than two, or when those two are the same day.
    static func dateOrder(of text: String, level: Int = 2) -> DateOrder? {
        let days = dateSections(in: text, level: level).map(\.day)
        guard days.count >= 2, let first = days.first, let last = days.last, first != last else { return nil }
        return first > last ? .descending : .ascending
    }

    /// Headings at `level` with a readable date, in document order.
    private static func dateSections(in text: String, level: Int) -> [(day: String, location: Int)] {
        NoteOutline.headings(in: text).compactMap { heading in
            guard heading.level == level, let day = NoteOutline.dateKey(heading.title) else { return nil }
            return (day, heading.location)
        }
    }

    /// Keeps the note's date order: oldest-first (or undetermined) notes get the
    /// section before the first later date, newest-first notes before the first
    /// earlier one; otherwise it goes at the end. Same-day sections stay in arrival
    /// order. Existing text is never rewritten: only the separators around it are added.
    static func inserting(_ section: String, day: String, into text: String, level: Int = 2) -> String {
        let place = insertion(section, day: day, into: text, level: level)
        return (text as NSString).replacingCharacters(in: place.range, with: place.text)
    }

    /// Where `inserting` (without merging) adds `section`: the range it replaces and the text.
    /// The range is the run of blank lines at that spot (`blankGap`), so exactly one blank
    /// line separates the section from the text above and the heading below: inserting
    /// again and again at the top never piles up blank lines. Existing text is kept.
    static func insertion(_ section: String, day: String, into text: String,
                          level: Int = 2) -> (range: NSRange, text: String) {
        let descending = dateOrder(of: text, level: level) == .descending
        let source = text as NSString
        guard let next = dateSections(in: text, level: level).first(where: { descending ? $0.day < day : $0.day > day }) else {
            let gap = blankGap(before: source.length, in: source)
            if gap.length == 0, source.length > 0, !text.hasSuffix("\n") { return (gap, "\n\n" + section) }
            return (gap, (gap.location == 0 ? "" : "\n") + section)
        }
        let lineStart = source.lineRange(for: NSRange(location: next.location, length: 0)).location
        let gap = blankGap(before: lineStart, in: source)
        return (gap, (gap.location == 0 ? "" : "\n") + section + "\n")
    }

    /// The blank lines (spaces, tabs, line breaks) right before `location`, a line start or the
    /// end, back to the line after the last visible character (or the start of the text).
    static func blankGap(before location: Int, in source: NSString) -> NSRange {
        func isBlank(_ c: unichar) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D }
        var contentEnd = location
        while contentEnd > 0, isBlank(source.character(at: contentEnd - 1)) { contentEnd -= 1 }
        guard contentEnd > 0 else { return NSRange(location: 0, length: location) }
        var start = contentEnd
        while start < location, source.character(at: start) != 0x0A { start += 1 }
        start = min(start + 1, location)
        return NSRange(location: start, length: location - start)
    }

    /// The note with its date sections sorted newest (or oldest) first, or nil when
    /// nothing changes. A section starts at a level-2 date heading and runs to the next
    /// one; everything else (non-date `##` headings, fenced code) stays in the section it
    /// follows, and text before the first date heading stays on top. Equal dates keep
    /// their current order. Only trailing blank lines change: one blank line between
    /// sections, one final newline.
    static func reordered(_ text: String, newestFirst: Bool) -> String? {
        reordering(text, newestFirst: newestFirst)?.text
    }

    static func reordering(_ text: String, newestFirst: Bool) -> (text: String, moved: Bool)? {
        guard let result = sorted(text, newestFirst: newestFirst, dayLevel: 2), result.text != text else { return nil }
        return result
    }

    /// The sorted text (also when the order already holds: blank lines between sections are
    /// still tidied to one), and whether any section moved; nil without a day section.
    private static func sorted(_ text: String, newestFirst: Bool, dayLevel: Int) -> (text: String, moved: Bool)? {
        let source = text as NSString
        // Day blocks (a day) and group blocks (`day` only when the group heading is a date).
        var blocks: [(start: Int, day: String?, isGroup: Bool)] = []
        for heading in NoteOutline.headings(in: text) {
            let isGroup = (2..<dayLevel).contains(heading.level)
            guard isGroup || heading.level == dayLevel else { continue }
            let day = NoteOutline.dateKey(heading.title)
            guard isGroup || day != nil else { continue }
            blocks.append((source.lineRange(for: NSRange(location: heading.location, length: 0)).location, day, isGroup))
        }
        guard blocks.contains(where: { !$0.isGroup }) else { return nil }
        let texts = blocks.indices.map { index in
            let end = index + 1 < blocks.count ? blocks[index + 1].start : source.length
            return source.substring(with: NSRange(location: blocks[index].start, length: end - blocks[index].start))
        }
        var groups: [(head: Int?, days: [Int])] = [(nil, [])]
        for index in blocks.indices {
            if blocks[index].isGroup { groups.append((index, [])) } else { groups[groups.count - 1].days.append(index) }
        }
        func before(_ a: String, _ b: String) -> Bool { (a > b) == newestFirst }
        let ordered = groups.map { group in
            (head: group.head, days: group.days.sorted { a, b in
                blocks[a].day == blocks[b].day ? a < b : before(blocks[a].day!, blocks[b].day!)
            })
        }
        func key(_ group: (head: Int?, days: [Int])) -> String? {
            let days = (group.head.flatMap { blocks[$0].day }.map { [$0] } ?? []) + group.days.compactMap { blocks[$0].day }
            return newestFirst ? days.max() : days.min()
        }
        let named = ordered.indices.dropFirst().sorted { a, b in
            switch (key(ordered[a]), key(ordered[b])) {
            case let (x?, y?): x == y ? a < b : before(x, y)
            case (nil, nil): a < b
            case (nil, _): false
            case (_, nil): true
            }
        }
        let order = ([0] + named).flatMap { (ordered[$0].head.map { [$0] } ?? []) + ordered[$0].days }
        func trimmed(_ block: String) -> String {
            var lines = block.components(separatedBy: "\n")
            while let last = lines.last, last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { lines.removeLast() }
            return lines.joined(separator: "\n")
        }
        let preamble = trimmed(source.substring(to: blocks[0].start))
        let body = order.map { trimmed(texts[$0]) }
        return (((preamble.isEmpty ? [] : [preamble]) + body).joined(separator: "\n\n") + "\n", order != Array(blocks.indices))
    }

    enum ReorderOutcome: Equatable { case unchanged, sorted, tidied }

    /// One-time reorder of the connected note: `.sorted` when sections moved, `.tidied` when
    /// only the blank lines between them changed. Refuses after an interrupted write
    /// (its recovery compares file hashes) or when the open note changed. A journal
    /// without a Granola connection has no ledger to check (`checksLedger` false).
    func reorder(newestFirst: Bool, expectedContent: String? = nil, checksLedger: Bool = true,
                 didWrite: (URL) -> Void = { _ in }) throws -> ReorderOutcome {
        guard !dailyNote, dailyDestination == nil else { return .unchanged }
        var outcome = ReorderOutcome.unchanged
        let written = try updateFile { current in
            guard let current else { throw TherapyNotesError.missingFile }
            if let expectedContent, current != expectedContent { throw TherapyNotesError.changedFile }
            if checksLedger { guard try load().pending == nil else { throw TherapyNotesError.recoveryConflict } }
            guard let result = Self.reordering(current, newestFirst: newestFirst) else { return nil }
            outcome = result.moved ? .sorted : .tidied
            return result.text
        }
        guard let written else { return .unchanged }
        didWrite(written)
        return outcome
    }

    /// One session of a pasted transcript import.
    struct PastedSession: Equatable {
        var date: Date
        var title: String
        var sourceURL: String?
        var text: String
    }

    /// Splits a paste into sessions. A batch has one `## yyyy-MM-dd Title` line per
    /// session, optionally followed by a line holding only its Granola link; the
    /// form's date and link then do not apply, and text before the first header is
    /// ignored. Without any header the whole paste is one session using the form.
    /// Sessions come back in ascending date order (stable for equal dates).
    static func pastedSessions(_ text: String, title: String, date: Date, sourceURL: String?,
                               timeZone: TimeZone = .current) -> (sessions: [PastedSession], isBatch: Bool) {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        func header(_ line: String) -> (date: Date, title: String?)? {
            guard let match = line.trimmingCharacters(in: .whitespaces)
                    .wholeMatch(of: #/##[ \t]+(\d{4}-\d{2}-\d{2})(?:[ \t]+(.+))?/#),
                  let day = formatter.date(from: String(match.1)) else { return nil }
            // Noon keeps the calendar day stable in any time zone.
            return (day.addingTimeInterval(12 * 3600),
                    match.2.map { String($0).trimmingCharacters(in: .whitespaces) }?.nilIfEmpty)
        }
        var sessions: [PastedSession] = []
        var sawHeader = false
        var lineIndex = 0
        while lineIndex < lines.count {
            guard let found = header(lines[lineIndex]) else {
                if sawHeader { sessions[sessions.count - 1].text += lines[lineIndex] + "\n" }
                lineIndex += 1
                continue
            }
            sawHeader = true
            lineIndex += 1
            // An optional link on the next non-blank line.
            var link: String?
            var probe = lineIndex
            while probe < lines.count, lines[probe].trimmingCharacters(in: .whitespaces).isEmpty { probe += 1 }
            if probe < lines.count {
                let candidate = lines[probe].trimmingCharacters(in: .whitespaces)
                if let url = URL(string: candidate), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                   url.host?.isEmpty == false, !candidate.contains(" ") {
                    link = candidate
                    lineIndex = probe + 1
                }
            }
            let fallback = title.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "Meeting"
            sessions.append(.init(date: found.date, title: found.title ?? fallback, sourceURL: link, text: ""))
        }
        guard sawHeader else {
            let link = sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            let single = PastedSession(date: date, title: title.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "Meeting",
                                       sourceURL: link, text: text)
            return ([single], false)
        }
        let ordered = sessions.enumerated().sorted { ($0.element.date, $0.offset) < ($1.element.date, $1.offset) }.map(\.element)
        return (ordered, true)
    }

    /// One chosen transcript file as batch text for the import sheet. A file that
    /// already opens with a `## yyyy-MM-dd` line is kept as is; otherwise a file
    /// named like `2025-09-29 Therapy.md` gets `## 2025-09-29 Therapy` prepended
    /// (title from the rest of the name, dashes and underscores as single spaces, else
    /// `defaultTitle`). Other files are left alone so the form's fields apply.
    static func batchText(fromFile name: String, contents: String, defaultTitle: String) -> String {
        let text = contents.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let firstLine = text.prefix { $0 != "\n" }.trimmingCharacters(in: .whitespaces)
        if firstLine.wholeMatch(of: #/##[ \t]+\d{4}-\d{2}-\d{2}(?:[ \t].*)?/#) != nil { return text }
        let stem = (name as NSString).deletingPathExtension
        guard let match = stem.wholeMatch(of: #/(\d{4}-\d{2}-\d{2})(.*)/#) else { return text }
        let rest = String(match.2).replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let title = rest.nilIfEmpty ?? defaultTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let header = title.isEmpty ? "## \(match.1)" : "## \(match.1) \(title)"
        return text.isEmpty ? header : header + "\n\n" + text
    }

    /// Plain text copied from Granola: `Speaker: text` paragraphs; unlabeled
    /// paragraphs continue the previous speaker (or "Me" before any label).
    static func parseTranscript(_ text: String) -> [GranolaTranscriptEntry] {
        var entries: [GranolaTranscriptEntry] = []
        var speaker = "Me"
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        var index = 0
        while index < lines.count {
            guard !lines[index].isEmpty else { index += 1; continue }
            var paragraph: [String] = []
            while index < lines.count, !lines[index].isEmpty { paragraph.append(lines[index]); index += 1 }
            for (offset, line) in paragraph.enumerated() {
                // Every labeled line starts an entry, so single-newline transcripts split too.
                if let match = line.wholeMatch(of: #/([^:\n]{1,40}):\s*(.*)/#) {
                    let label = String(match.1).trimmingCharacters(in: .whitespaces)
                    let rest = String(match.2)
                    // Not a speaker: clock times ("10:32", "At 10:32") and bare links ("https://…").
                    let isTime = label.last?.isNumber == true && rest.first?.isNumber == true
                    if !label.isEmpty, !isTime, !rest.hasPrefix("//") {
                        speaker = label
                        entries.append(.init(text: rest, speaker: speaker))
                        continue
                    }
                }
                if offset > 0, let last = entries.indices.last {
                    entries[last].text += entries[last].text.isEmpty ? line : " " + line
                } else {
                    entries.append(.init(text: line, speaker: speaker))
                }
            }
        }
        return entries.filter { !$0.text.isEmpty }
    }

    static func transcriptParagraphs(_ entries: [GranolaTranscriptEntry]) -> String {
        var merged: [(speaker: String, text: String)] = []
        for entry in entries {
            let text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if merged.last?.speaker == entry.speaker { merged[merged.count - 1].text += " " + text }
            else { merged.append((entry.speaker, text)) }
        }
        return merged.map { "**\($0.speaker):** \($0.text)" }.joined(separator: "\n\n")
    }
}

/// The main actor keeps the post-network guard and coordinated append together:
/// opening the note, locking, or changing libraries cannot interleave with them.
@MainActor
struct TherapyNotesSync {
    struct Report {
        var written: [URL] = []
        var deferred = false
        var found = 0
        var previouslyImported = 0
        /// `yyyy-MM` of the oldest and newest listed note, for diagnostics only.
        var earliestCreated: String?
        var latestCreated: String?

        var counts: String { "\(found) meeting\(found == 1 ? "" : "s") available from Granola · \(previouslyImported) previously imported" }
        var unavailableTranscripts: [String] = []
        var failedSummaries: [String] = []
        var needsRestore = false

        var status: String {
            if needsRestore {
                return "This note is empty, but sync history records \(previouslyImported) previous imports. Choose Backfill Older Meetings to restore them using the selected style."
            }
            let added = "\(written.count) meeting\(written.count == 1 ? "" : "s") added"
            var message = deferred
                ? "\(added) · Waiting for your edits to save. Backfill again after saving, or wait for the next automatic check."
                : "Folder check finished · \(added)"
            if !unavailableTranscripts.isEmpty {
                let count = unavailableTranscripts.count
                message += "\n\(count) transcript\(count == 1 ? "" : "s") unavailable in Granola. Skipped for now; will retry automatically."
                let titles = unavailableTranscripts.prefix(3).map {
                    String($0.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(120))
                }
                message += "\nWaiting on: " + titles.joined(separator: "; ")
                if count > 3 { message += " (+\(count - 3) more)" }
            }
            if !failedSummaries.isEmpty {
                message += "\n\(failedSummaries.count) meeting(s) could not be summarized. Other meetings were still checked. Backfill again to retry."
                message += "\nNeeds a retry: " + failedSummaries.prefix(3).map { String($0.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(120)) }.joined(separator: "; ")
            }
            return counts + "\n" + message
        }
    }

    /// 2024-01-01T00:00:00Z, before any Granola note. Full-history listings send
    /// this explicit `created_after` so the server cannot apply a default window.
    static let historyFloor = Date(timeIntervalSince1970: 1_704_067_200)

    let client: GranolaClient
    let collection: TherapyNotesCollection
    let folderID: String
    var allHistory = false
    var restoreMissingMeetings = false
    var style: GranolaImportStyle = .transcript
    /// Granola's "Them" in a folded transcript (`TherapyNotesCollection.otherSpeaker`).
    var otherSpeaker = TranscriptFold.room
    var importContext: GranolaImportContext? = nil

    func run(now: Date = Date(), expectedContent: () -> String? = { nil }, didWrite: (URL) -> Void = { _ in },
             progress: (String) -> Void = { _ in }, canAppend: () -> Bool) async throws -> Report {
        var report = Report()
        guard !folderID.isEmpty else { return report }
        var collection = self.collection
        collection.includesSourceLink = style.includesSourceLink
        collection.foldsTranscripts = style == .summary
        collection.otherSpeaker = otherSpeaker
        guard canAppend() else { report.deferred = true; return report }
        if restoreMissingMeetings, collection.dailyDestination == nil { try collection.restoreEmptyNoteHistory(expectedContent: expectedContent()) }
        let imported = try collection.importedIDs()
        if collection.dailyDestination == nil, !restoreMissingMeetings, !imported.isEmpty, try collection.hasEmptyDestination(expectedContent: expectedContent()) {
            report.previouslyImported = imported.count
            report.needsRestore = true
            return report
        }
        var notes: [GranolaNoteSummary] = []
        var cursor: String?
        var cursors = Set<String>()
        var seen = Set<String>()
        repeat {
            guard canAppend() else { report.deferred = true; return report }
            progress("Finding meetings in the selected folder… \(seen.count) found")
            let page = try await client.notes(createdAfter: allHistory ? Self.historyFloor : now.addingTimeInterval(-Double(AppSettings.granolaLookbackDays) * 86_400), cursor: cursor, folderID: folderID)
            for note in page.notes where seen.insert(note.id).inserted {
                report.found += 1
                if let month = note.createdAt.map({ String($0.prefix(7)) }), !month.isEmpty {
                    if report.earliestCreated.map({ month < $0 }) ?? true { report.earliestCreated = month }
                    if report.latestCreated.map({ month > $0 }) ?? true { report.latestCreated = month }
                }
                if imported.contains(note.id) { report.previouslyImported += 1 }
                if restoreMissingMeetings || !imported.contains(note.id) { notes.append(note) }
            }
            cursor = page.cursor
            if let cursor, !cursors.insert(cursor).inserted { throw GranolaError.badResponse }
        } while cursor != nil
        for (index, note) in notes.sorted(by: { ($0.createdAt ?? "", $0.id) < ($1.createdAt ?? "", $1.id) }).enumerated() {
            guard canAppend() else { report.deferred = true; return report }
            func meetingProgress(_ stage: String) {
                progress(report.counts + "\n" + stage + " · Meeting \(index + 1) of \(notes.count) to check · \(report.written.count) added · \(report.unavailableTranscripts.count) unavailable")
            }
            meetingProgress("Checking meeting")
            let detail = try await client.note(note.id)
            guard detail.folderMembership?.contains(where: { $0.id == folderID }) == true else { continue }
            guard canAppend() else { report.deferred = true; return report }
            guard let date = GranolaSync.date(detail.createdAt ?? note.createdAt) else { throw TherapyNotesError.invalidDate }
            if imported.contains(note.id) {
                guard collection.dailyDestination == nil, restoreMissingMeetings, try collection.restoreMissingMeetingHistory(meetingID: note.id, date: date,
                    sourceURL: detail.webURL, expectedContent: expectedContent()) else { continue }
                report.previouslyImported -= 1
            }
            let title = detail.title?.nilIfEmpty ?? note.title?.nilIfEmpty ?? "Untitled meeting"
            var transcript: [GranolaTranscriptEntry] = []
            var summary: String?
            meetingProgress("Fetching transcript")
            do {
                transcript = try await client.transcript(note.id)
            } catch GranolaError.http(404) {
                guard canAppend() else { report.deferred = true; return report }
                report.unavailableTranscripts.append(title)
                meetingProgress("Transcript unavailable · Continuing")
                continue
            }
            guard canAppend() else { report.deferred = true; return report }
            guard !TherapyNotesCollection.transcriptParagraphs(transcript).isEmpty else {
                report.unavailableTranscripts.append(title)
                meetingProgress("Transcript unavailable · Continuing")
                continue
            }
            if style.usesClaude {
                guard let importContext else { throw GranolaImportError.noClaude }
                do {
                    summary = try await importContext.summarize(title: title, transcript: transcript, style: style) { phase in
                        meetingProgress("Summarizing with Claude · " + phase)
                    }
                } catch LibraryAIError.invalidResponse {
                    report.failedSummaries.append(title)
                    meetingProgress("Summary could not be read · Continuing")
                    continue
                } catch LibraryAIError.ungrounded {
                    report.failedSummaries.append(title)
                    meetingProgress("Summary could not be verified · Continuing")
                    continue
                }
            }
            guard canAppend() else { report.deferred = true; return report }
            if let url = try collection.append(meetingID: note.id, title: title, date: date,
                                               sourceURL: detail.webURL, transcript: transcript, summary: summary, expectedContent: expectedContent(), didWrite: didWrite) {
                report.written.append(url)
            } else {
                report.previouslyImported += 1 // its Granola link was already in the note
            }
        }
        return report
    }
}
