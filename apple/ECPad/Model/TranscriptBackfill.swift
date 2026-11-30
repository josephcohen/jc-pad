import Foundation

/// The full-transcript backfill for a Summary-style connected note (Mac, inside Granola sync, so
/// it runs locked like the rest of sync and never beside another write). For each session the
/// ledger ties to a Granola note and has not marked yet: the meeting's detail (its folder is
/// checked first, as for imports), a local look for its session (by Granola link) and, only when
/// that session has no transcript yet, the transcript. Everything fetched goes into the note in one
/// guarded write (`TherapyNotesCollection.addTranscripts`: saved and idle, one undo step when open,
/// a one-time backup first). Pasted sessions have no Granola transcript; a transcript Granola does
/// not return and a fetch that fails are tried again later, backing off. Requests are serial
/// (`GranolaClient` retries rate limits) and a rate limit ends the pass. Logs nothing itself.
@MainActor
struct TranscriptBackfill {
    typealias Mark = TherapyNotesCollection.TranscriptMark

    struct Report: Equatable {
        /// Fetched and written (or applied in the editor) by this pass.
        var written = 0
        var due = 0
        var deferred = false
        var added = 0
        var unavailable = 0
        var notInNote = 0
        var retrying = 0

        /// "Full transcripts: 18 sessions added · 9 not available from Granola" (nil without sessions).
        var status: String? {
            guard added + unavailable + notInNote + retrying > 0 else { return nil }
            var parts = ["\(added) session\(added == 1 ? "" : "s") added", "\(unavailable) not available from Granola"]
            if notInNote > 0 { parts.append("\(notInNote) not found in this note") }
            if retrying > 0 { parts.append("\(retrying) will retry") }
            return "Full transcripts: " + parts.joined(separator: " · ")
        }
    }

    /// Sessions fetched per pass; the rest follow on the next sync.
    static let maximumPerRun = 60

    /// A failed fetch is tried again after 15 minutes, doubling to a day; a transcript Granola
    /// does not return after a day, doubling to a week.
    static func retryAfter(_ state: Mark.State, attempts: Int, now: Date) -> Date {
        let base: TimeInterval = state == .failed ? 15 * 60 : 86_400
        let cap: TimeInterval = state == .failed ? 86_400 : 7 * 86_400
        return now.addingTimeInterval(min(cap, base * pow(2, Double(max(0, attempts - 1)))))
    }

    let client: GranolaClient
    let collection: TherapyNotesCollection
    let folderID: String
    var otherSpeaker = TranscriptFold.room

    func run(now: Date = Date(), expectedContent: () -> String? = { nil },
             applyInEditor: (String, [(range: NSRange, replacement: String)]) -> Bool? = { _, _ in nil },
             didWrite: (URL) -> Void = { _ in }, canAppend: () -> Bool) async throws -> Report {
        var report = Report()
        let imported = try collection.importedIDs()
        var marks = try collection.transcriptMarks()
        var updates: [String: Mark] = [:]
        func mark(_ id: String, _ state: Mark.State) {
            if state == .failed || state == .unavailable {
                let attempts = (marks[id].map { $0.state == state ? $0.attempts : 0 } ?? 0) + 1
                updates[id] = Mark(state: state, attempts: attempts, retryAfter: Self.retryAfter(state, attempts: attempts, now: now))
            } else {
                updates[id] = Mark(state: state)
            }
        }
        for id in imported where id.hasPrefix("manual:") && marks[id] == nil { mark(id, .unavailable) }
        let due = imported.filter { id in
            guard !id.hasPrefix("manual:") else { return false }
            guard let current = marks[id] else { return true }
            return (current.state == .failed || current.state == .unavailable) && (current.retryAfter ?? .distantPast) <= now
        }.sorted().prefix(Self.maximumPerRun)
        report.due = due.count

        if !due.isEmpty {
            guard canAppend(), let text = try collection.store.readIfPresent(collection.destination) else {
                report.deferred = true
                try finish(&report, imported: imported, marks: &marks, updates: updates)
                return report
            }
            let headings = NoteOutline.headings(in: text)
            var inserts: [TherapyNotesCollection.TranscriptInsert] = []
            for id in due {
                guard canAppend() else { report.deferred = true; break }
                do {
                    let detail = try await client.note(id)
                    // The privacy gate: only a meeting still in the connected folder.
                    guard detail.folderMembership?.contains(where: { $0.id == folderID }) == true else { mark(id, .unavailable); continue }
                    guard let url = detail.webURL?.nilIfEmpty,
                          let session = TranscriptFold.session(linkedTo: url, in: text, headings: headings) else { mark(id, .notInNote); continue }
                    if TherapyNotesCollection.holdsTranscript(session, in: text) { mark(id, .added); continue }
                    guard canAppend() else { report.deferred = true; break }
                    let transcript = try await client.transcript(id)
                    guard let block = TranscriptFold.block(transcript, other: otherSpeaker) else { mark(id, .unavailable); continue }
                    inserts.append(.init(meetingID: id, sourceURL: url, block: block))
                } catch GranolaError.http(404) {
                    mark(id, .unavailable)
                } catch GranolaError.rateLimited {
                    mark(id, .failed)
                    break
                } catch GranolaError.unauthorized {
                    throw GranolaError.unauthorized
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    mark(id, .failed)
                }
            }
            if !inserts.isEmpty {
                if canAppend() {
                    // Marked inside: added, already present, or no longer in the note.
                    let placement = try collection.addTranscripts(inserts, expectedContent: expectedContent(),
                                                                  applyInEditor: applyInEditor, didWrite: didWrite)
                    report.written = placement.added.count
                    marks = try collection.transcriptMarks()
                } else {
                    report.deferred = true // fetched again next time
                }
            }
        }
        try finish(&report, imported: imported, marks: &marks, updates: updates)
        return report
    }

    /// Saves this pass's marks and counts every imported session's state.
    private func finish(_ report: inout Report, imported: Set<String>, marks: inout [String: Mark], updates: [String: Mark]) throws {
        try collection.recordTranscripts(updates)
        marks.merge(updates) { $1 }
        for id in imported {
            switch marks[id]?.state {
            case .added?: report.added += 1
            case .unavailable?: report.unavailable += 1
            case .notInNote?: report.notInNote += 1
            case .failed?, nil: report.retrying += 1
            }
        }
    }
}
