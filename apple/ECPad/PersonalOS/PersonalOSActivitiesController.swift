import Foundation
import Observation

/// Finds activities with people in notes and sends them to Personal OS, with their quotes as
/// Call Sheet evidence. Mac only (locked or not): 60 s after edits and every 15 minutes. Uses
/// the capture origin and token (read only when a run starts) and the Claude connection (key
/// read only when a passage needs reading). Notes are never modified. Inert until Personal OS
/// supports activities: a 404 backs off for six hours, and Call Sheet evidence runs on its own
/// once Personal OS turns on its "ecpad" source.
@MainActor
@Observable
final class PersonalOSActivitiesController {
    private(set) var state = NoteActivitiesState()
    private(set) var status = "Waiting for EC Pad to unlock"
    private(set) var working = false
    /// Shown in Settings while Personal OS has not turned on its "ecpad" Call Sheet source.
    private(set) var callSheetHint: String?
    /// A person being added from the review list (its id).
    private(set) var adding: String?
    /// The Personal OS people from the last directory read (empty while unpaired), for the
    /// Insights page's People section.
    private(set) var directory: [PersonalOSDirectory.Person] = [] {
        didSet { directoryKnown = true; if directory != oldValue { onDirectoryChange() } }
    }
    /// The directory was read (or found unpaired) this session.
    @ObservationIgnored private var directoryKnown = false
    /// After the directory changes (Mac: the shared Insights copy is relinked).
    @ObservationIgnored var onDirectoryChange: () -> Void = {}
    @ObservationIgnored private var directoryRead: Date?
    @ObservationIgnored private var directoryTask: Task<Void, Never>?
    /// The capture origin (saved, else the paired Dating origin).
    @ObservationIgnored var origin: () -> String = { "" }
    /// The Claude connection; nil while no key is saved.
    @ObservationIgnored var request: (() -> AIStructuredRequest?)?
    @ObservationIgnored private var root: URL?
    @ObservationIgnored private var stateURL: URL?
    @ObservationIgnored private var ready = false
    @ObservationIgnored private var snapshot = LibrarySnapshot.empty
    /// Notes Claude wrote (`NoteProvenance`): never read; their activities go as a note leaving `Granola/`'s would.
    @ObservationIgnored private var excluded: Set<String> = []
    @ObservationIgnored private var unlocked = false
    @ObservationIgnored private var fingerprint = 0
    @ObservationIgnored private var epoch = 0
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var rerun = false
    @ObservationIgnored private var addTask: Task<Void, Never>?
    /// Runs that reached their end (tests wait on it).
    @ObservationIgnored private(set) var finishedRuns = 0
    @ObservationIgnored private let location: (URL) -> URL
    @ObservationIgnored private let client: (String) throws -> any PersonalOSActivitiesTransport
    @ObservationIgnored private let readToken: () -> String?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private let interval: Duration
    @ObservationIgnored private let concurrency: Int
    /// The longest wait between runs that keep failing the same way.
    @ObservationIgnored private let maxBackoff: Duration
    /// The last failure (its code and message) and how many runs in a row ended on it: each one
    /// doubles the wait before the next run, up to `maxBackoff` (2026-11-14: a run failing the same
    /// way every 15 minutes all night). Cleared by a run that finishes, Pause or Resume, and a
    /// change of the capture origin or token (`settingsChanged`).
    @ObservationIgnored private var failure: (identity: String, streak: Int)?
    /// The wait before the next scheduled run (tests).
    @ObservationIgnored private(set) var nextRunDelay: Duration?

    init(location: @escaping (URL) -> URL = NoteActivitiesState.location,
         client: @escaping (String) throws -> any PersonalOSActivitiesTransport = { try PersonalOSCaptureClient(origin: $0) },
         readToken: @escaping () -> String? = { KeychainItem.personalOSCaptureToken.read() },
         now: @escaping () -> Date = Date.init,
         debounce: Duration = .seconds(60), interval: Duration = .seconds(15 * 60), concurrency: Int = 3,
         maxBackoff: Duration = .seconds(2 * 3600)) {
        self.location = location; self.client = client; self.readToken = readToken; self.now = now
        self.debounce = debounce; self.interval = interval; self.concurrency = max(1, concurrency)
        self.maxBackoff = max(interval, maxBackoff)
    }

    /// The wait after a run: `interval`, doubled for each further run in a row that failed the same way.
    private var backoff: Duration {
        guard let failure, failure.streak > 1 else { return interval }
        var wait = interval
        for _ in 1..<failure.streak where wait < maxBackoff { wait *= 2 }
        return min(wait, maxBackoff)
    }

    /// The capture origin or token changed: a run that kept failing is tried again soon.
    func settingsChanged() {
        guard failure != nil else { return }
        failure = nil
        guard ready, unlocked, !state.paused, !running else { return }
        schedule(after: debounce)
    }

    /// "Activities: N notes read · M activities sent · last run <time>"
    var summary: String {
        let last = state.lastRun.map { "last run " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "not run yet"
        let notes = state.notesRead, sent = state.activitiesSent
        return "Activities: \(notes) \(notes == 1 ? "note" : "notes") read · \(sent) \(sent == 1 ? "activity" : "activities") sent · \(last)"
    }

    func update(snapshot: LibrarySnapshot, library: URL?, unlocked: Bool, excluded: Set<String> = []) {
        let library = library?.standardizedFileURL
        if library != root {
            cancel()
            root = library; stateURL = library.map(location); state = NoteActivitiesState(); ready = false; fingerprint = 0
            if let stateURL {
                do { state = try NoteActivitiesState.load(stateURL); ready = true }
                catch { status = "Saved activity checkpoints could not be read." }
            }
        }
        let wasUnlocked = self.unlocked
        self.snapshot = snapshot; self.unlocked = unlocked; self.excluded = excluded
        guard unlocked else {
            if wasUnlocked || running || work != nil { cancel() }
            if ready || root == nil { status = "Waiting for EC Pad to unlock" }
            return
        }
        #if os(macOS)
        let next = Self.fingerprint(snapshot, excluded: excluded)
        let changed = next != fingerprint
        fingerprint = next
        if !ready { return }
        if state.paused { status = "Paused on this Mac"; return }
        if running { if changed { rerun = true }; return }
        // Runs that keep failing keep their back-off: an edit does not bring the next one forward.
        if failure != nil, work != nil, wasUnlocked { return }
        if !wasUnlocked || changed || work == nil { schedule(after: debounce) }
        #else
        status = "Activities from notes run in EC Pad on your Mac."
        #endif
    }

    func setPaused(_ paused: Bool) {
        guard ready, unlocked else { return }
        cancel()
        failure = nil
        state.paused = paused
        guard persist() else { return }
        status = paused ? "Paused on this Mac" : "Waiting to read notes"
        if !paused { schedule(after: .zero) }
    }

    /// Runs now (tests; Resume).
    func syncNow() { cancel(); schedule(after: .zero) }

    func cancel() {
        epoch += 1
        work?.cancel(); work = nil
        addTask?.cancel(); addTask = nil; adding = nil
        running = false; rerun = false; working = false
    }

    private func current(_ captured: Int) -> Bool { epoch == captured && unlocked && !state.paused && !Task.isCancelled }

    @discardableResult
    private func persist() -> Bool {
        guard let stateURL, ready else { return false }
        do { try state.save(stateURL); return true }
        catch { ready = false; status = "Could not save activity checkpoints."; return false }
    }

    /// Changes when an eligible note's path, modification date or length changes.
    static func fingerprint(_ snapshot: LibrarySnapshot, excluded: Set<String> = []) -> Int {
        var hasher = Hasher()
        for sheet in snapshot.sheets where NoteActivities.eligible(sheet) && !excluded.contains(sheet.path) {
            hasher.combine(sheet.path); hasher.combine(sheet.mtime); hasher.combine(sheet.content.utf16.count); hasher.combine(sheet.contentAvailable)
        }
        hasher.combine(snapshot.trash.count)
        return hasher.finalize()
    }

    private func schedule(after delay: Duration) {
        #if os(macOS)
        guard ready, unlocked, !state.paused, root != nil else { return }
        epoch += 1
        work?.cancel()
        let captured = epoch
        nextRunDelay = delay
        work = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, self.current(captured) else { return }
            await self.run(captured)
        }
        #endif
    }

    // MARK: A run

    private func run(_ captured: Int) async {
        running = true; working = true; rerun = false
        enum Outcome { case finished, failed(String), stopped }
        var outcome = Outcome.finished
        do {
            try await sync(captured)
        } catch is CancellationError {
            outcome = .stopped
        } catch {
            outcome = .stopped
            if current(captured) {
                status = Self.message(error)
                NoteActivities.log.error("activities run stopped: \(Self.code(error), privacy: .public)")
                outcome = .failed(Self.code(error) + "|" + Self.message(error))
            }
        }
        guard epoch == captured else { return }
        running = false; working = false; finishedRuns += 1
        switch outcome {
        case .failed(let identity): failure = (identity, failure.map { $0.identity == identity ? $0.streak + 1 : 1 } ?? 1)
        case .finished: failure = nil
        case .stopped: break
        }
        guard current(captured) else { return }
        if rerun { schedule(after: debounce); return }
        let wait = backoff
        if let failure, failure.streak > 1 {
            NoteActivities.log.notice("activities: \(failure.streak, privacy: .public) runs in a row failed the same way; next in \(Int(wait.timeInterval / 60), privacy: .public) min")
        }
        schedule(after: wait)
    }

    private func check(_ captured: Int) throws { guard current(captured) else { throw CancellationError() } }

    /// The Insights page opened: reads the people directory (a GET that changes nothing) when
    /// none was read in the last 5 minutes. No token (unpaired): the directory is emptied, and
    /// the page shows the names from the notes. Failures keep the last directory.
    func loadDirectory() {
        guard directoryTask == nil, directoryRead.map({ now().timeIntervalSince($0) >= 300 }) ?? true else { return }
        guard let token = readToken(), !token.isEmpty else { directory = []; return }
        let origin = origin()
        let client = client
        directoryTask = Task { [weak self] in
            defer { self?.directoryTask = nil }
            do {
                let people = try await client(origin).people(token: token)
                guard let self, !Task.isCancelled else { return }
                self.directory = people
                self.directoryRead = self.now()
            } catch {
                NoteActivities.log.error("people directory not read: \(Self.code(error), privacy: .public)")
            }
        }
    }

    /// Each person's Personal OS name and profile link, by Insights name; nil until the directory
    /// has been read (or found unpaired) this session.
    func links(for people: [PersonTrend]) -> [String: PersonalOSLink]? {
        guard directoryKnown else { return nil }
        return Dictionary(people.compactMap { person in
            match(person).map { (person.name, PersonalOSLink(name: $0.person.name, url: $0.url?.absoluteString)) }
        }, uniquingKeysWith: { a, _ in a })
    }

    /// Waits for a directory read started by `loadDirectory` (tests).
    func finishDirectory() async { await directoryTask?.value }

    /// The Personal OS person an Insights person names, and the link to their profile.
    func match(_ person: PersonTrend) -> (person: PersonalOSDirectory.Person, url: URL?)? {
        guard let found = PersonalOSPeopleMatch.person(for: person, in: directory) else { return nil }
        return (found, PersonalOSPeopleMatch.profileURL(origin: origin(), id: found.id))
    }

    /// Every eligible note's passages, and the passages to read with Claude.
    private struct Plan: Sendable {
        struct Note: Sendable { let path: String; let hash: String; let passages: [NotePassage] }
        var notes: [Note] = []
        var read: [NotePassage] = []
        var vanished: [String] = []
        var modified: [String: Date] = [:]
    }

    private func plan() async -> Plan {
        let sheets = snapshot.sheets
        let excluded = excluded
        let complete = snapshot.unreadableCount == 0 && snapshot.pendingDownloads == 0
        let checkpoints = state.notes.mapValues { note in (hash: note.hash, passages: note.passages.mapValues(\.hash)) }
        let cutoff = now().addingTimeInterval(-Double(PersonalOSActivitiesAPI.backfillDays) * 86_400)
        let cutoffDay = NoteActivities.dayString(cutoff)
        return await Task.detached(priority: .utility) {
            var plan = Plan()
            var live = Set<String>()
            for sheet in sheets where NoteActivities.eligible(sheet) && !excluded.contains(sheet.path) {
                live.insert(sheet.path)
                guard sheet.contentAvailable else { continue }
                let hash = GranolaLedger.hash(sheet.content)
                let passages = NoteActivities.passages(of: sheet)
                plan.notes.append(.init(path: sheet.path, hash: hash, passages: passages))
                plan.modified[sheet.path] = sheet.mtime
                let saved = checkpoints[sheet.path]
                guard saved?.hash != hash else { continue }
                for passage in passages {
                    if let previous = saved?.passages[passage.id] {
                        if previous != passage.hash { plan.read.append(passage) }
                    } else if passage.day.map({ $0 >= cutoffDay }) ?? (sheet.mtime >= cutoff) {
                        plan.read.append(passage)
                    }
                }
            }
            // A missing note keeps its activities unless the scan was complete or it became ineligible (Granola/, Claude's).
            let present = Set(sheets.map(\.path))
            plan.vanished = checkpoints.keys.filter { !live.contains($0) && (complete || present.contains($0)) }
            plan.read.sort { ($0.day ?? "") > ($1.day ?? "") }
            return plan
        }.value
    }

    private func sync(_ captured: Int) async throws {
        guard let token = readToken(), !token.isEmpty else {
            directory = []
            status = "Save a capture token to add activities from your notes."; return
        }
        let transport = try client(origin())
        status = "Checking Personal OS…"
        // Refreshed every run: Personal OS rejects a whole batch that names an unknown person.
        let people = try await transport.people(token: token)
        try check(captured)
        directory = people
        directoryRead = now()
        let config: PersonalOSDirectory?
        do { config = try await transport.callSheetConfig(token: token) }
        catch PersonalOSCaptureError.token { throw PersonalOSCaptureError.token }
        catch is CancellationError { throw CancellationError() }
        catch { config = nil }
        try check(captured)
        let evidenceEpoch = config?.evidenceEpoch
        callSheetHint = evidenceEpoch == nil ? PersonalOSActivitiesAPI.callSheetHint : nil
        guard !people.isEmpty else { status = "Personal OS has no people to match yet."; return }
        if state.rereadSharedKeys() {
            NoteActivities.log.notice("activities: rereading sections whose keys another section of the same day holds")
            persist()
        }
        let plan = await plan()
        try check(captured)
        for path in plan.vanished { state.forget(path) }
        for note in plan.notes {
            state.retain(Set(note.passages.map(\.id)), in: note.path)
            if !plan.read.contains(where: { $0.path == note.path }), state.notes[note.path]?.hash != note.hash {
                state.notes[note.path, default: .init()].hash = note.hash
            }
        }
        persist()
        let unsynced = state.notes.values.contains { $0.passages.values.contains { !$0.synced } }
        var activitiesOn = state.unsupportedUntil.map { now() >= $0 } ?? true
        if activitiesOn, !plan.read.isEmpty || unsynced || !state.pendingDeletes.isEmpty {
            activitiesOn = try await probe(transport, token: token)
            try check(captured)
        }
        guard activitiesOn || evidenceEpoch != nil else {
            status = PersonalOSActivitiesAPI.unsupportedMessage; persist(); return
        }
        if !plan.read.isEmpty {
            guard let request = request?() else {
                status = "Add a Claude API key in Settings › Claude to find activities in notes."; return
            }
            try await extract(plan, people: people, request: request, captured: captured)
        }
        let passages = Dictionary(plan.notes.flatMap(\.passages).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let ids = Set(people.map(\.id))
        if activitiesOn { activitiesOn = try await upload(passages, people: ids, transport: transport, token: token, captured: captured) }
        if let evidenceEpoch, let config {
            try await sendEvidence(passages, people: config.people.filter { ids.contains($0.id) }, epoch: evidenceEpoch,
                                   transport: transport, token: token, captured: captured)
        }
        state.lastRun = now()
        persist()
        status = activitiesOn ? "Up to date." : PersonalOSActivitiesAPI.unsupportedMessage
    }

    /// An empty request: false (and a six-hour back-off) when Personal OS does not know activities.
    private func probe(_ transport: any PersonalOSActivitiesTransport, token: String) async throws -> Bool {
        do {
            _ = try await transport.activities(NoteActivitiesBody(activities: [], deleted: [PersonalOSActivitiesAPI.probeKey]), token: token)
            if state.unsupportedUntil != nil { state.unsupportedUntil = nil; persist() }
            return true
        } catch PersonalOSCaptureError.status(404) {
            markUnsupported()
            return false
        }
    }

    private func markUnsupported() {
        if state.unsupportedUntil == nil || now() >= state.unsupportedUntil! {
            NoteActivities.log.notice("activities: Personal OS returned 404; retrying in 6 hours")
        }
        state.unsupportedUntil = now().addingTimeInterval(PersonalOSActivitiesAPI.unsupportedBackoff)
        status = PersonalOSActivitiesAPI.unsupportedMessage
        persist()
    }

    // MARK: Reading notes

    private struct Read: Sendable {
        let passage: NotePassage
        let activities: [FoundActivity]
        let names: [String]
        let skipped: Int
    }

    private func extract(_ plan: Plan, people: [PersonalOSDirectory.Person], request: @escaping AIStructuredRequest, captured: Int) async throws {
        var remaining = Dictionary(grouping: plan.read, by: \.path).mapValues(\.count)
        let hashes = Dictionary(plan.notes.map { ($0.path, $0.hash) }, uniquingKeysWith: { a, _ in a })
        let total = plan.read.count
        var done = 0, skipped = 0
        NoteActivities.log.notice("activities: reading \(total, privacy: .public) passages")
        status = "Reading notes · 0 of \(total)"
        let now = now()
        try await withThrowingTaskGroup(of: Read.self) { group in
            var queue = plan.read[...]
            func launch() {
                guard let passage = queue.popFirst() else { return }
                let modified = plan.modified[passage.path] ?? now
                group.addTask { @MainActor in
                    try await Self.read(passage, people: people, modified: modified, now: now, request: request)
                }
            }
            try check(captured)
            for _ in 0..<concurrency { launch() }
            while let result = try await group.next() {
                do { try check(captured) } catch { group.cancelAll(); throw error }
                let passage = result.passage
                state.record(passage, activities: result.activities)
                state.review(result.names, passage: passage)
                skipped += result.skipped
                remaining[passage.path, default: 1] -= 1
                if remaining[passage.path] == 0, let hash = hashes[passage.path] { state.notes[passage.path]?.hash = hash }
                done += 1
                status = "Reading notes · \(done) of \(total)"
                persist()
                launch()
            }
        }
        NoteActivities.log.notice("activities: read \(done, privacy: .public) passages, \(skipped, privacy: .public) parts skipped")
    }

    /// One passage, a request per part: one retry on an unusable reply, then the part is skipped.
    private static func read(_ passage: NotePassage, people: [PersonalOSDirectory.Person], modified: Date, now: Date,
                             request: AIStructuredRequest) async throws -> Read {
        var activities: [FoundActivity] = [], names: [String] = [], skipped = 0
        for chunk in NoteActivities.chunks(of: passage) {
            let offered = NoteActivities.directory(for: chunk.text, people: people)
            let input = NoteActivities.input(chunk: chunk.text, day: passage.day, people: offered)
            var result: (activities: [FoundActivity], unknownNames: [String])?
            for _ in 0..<2 where result == nil {
                do {
                    let reply = try await request(NoteActivities.system, input, NoteActivities.schema)
                    try Task.checkCancellation()
                    result = NoteActivities.validate(reply, chunk: chunk, passage: passage, people: offered, modified: modified, now: now)
                } catch let error as LibraryAIError where error.isUnusableReply { continue }
            }
            guard let result else { skipped += 1; continue }
            activities += result.activities
            names += result.unknownNames.filter { name in !names.contains { $0.caseInsensitiveCompare(name) == .orderedSame } }
        }
        return Read(passage: passage, activities: activities, names: names, skipped: skipped)
    }

    // MARK: Sending

    /// Person ids Personal OS no longer has are dropped; nil when none is left. Text is cut on character
    /// boundaries to Personal OS's limits in UTF-16 units (titles saved before that are cut again here).
    private func payload(_ activity: FoundActivity, passage: NotePassage, people: Set<String>, now: Date) -> NoteActivityPayload? {
        let personIds = activity.personIds.filter(people.contains)
        guard !personIds.isEmpty, let quote = activity.quote(in: passage.text) else { return nil }
        let note = (snapshot.sheets.first { $0.path == passage.path }?.title).map { $0.isEmpty ? (passage.path as NSString).lastPathComponent : $0 } ?? passage.title
        let title = NoteActivities.cleanLine(activity.title, limit: PersonalOSActivitiesAPI.titleLimit)
        let ref = PersonalOSActivitiesAPI.sourceRef(passage.path)
        return NoteActivityPayload(externalKey: activity.key, personIds: Array(personIds.prefix(PersonalOSActivitiesAPI.maxPersonIds)),
            occurredAt: NoteActivities.occurredAt(activity.day, now: now), kind: activity.kind,
            title: title.isEmpty ? NoteActivities.cleanLine(quote, limit: PersonalOSActivitiesAPI.titleLimit) : title,
            notes: "“" + PersonalOSRules.prefix(quote, utf16: PersonalOSActivitiesAPI.notesLimit - 2) + "”",
            sourceTitle: NoteActivities.cleanLine(note, limit: PersonalOSActivitiesAPI.sourceTitleLimit),
            sourceRef: ref.utf16.count <= PersonalOSRules.maxSourceRef ? ref : nil)
    }

    private struct Outgoing: Sendable {
        let path: String
        let id: String
        let payload: NoteActivityPayload
    }

    /// Upserts unsent passages (whose text still matches), at most 100 activities and 160,000 bytes
    /// per request, then deletes keys no passage holds. An activity that breaks a Personal OS rule is
    /// skipped before sending; a refused request is halved until the one activity it refuses is found
    /// (`bisect`). Skipped keys are remembered on their passage until it changes. False when Personal
    /// OS turned out not to support activities.
    private func upload(_ passages: [String: NotePassage], people: Set<String>, transport: any PersonalOSActivitiesTransport,
                        token: String, captured: Int) async throws -> Bool {
        let now = now()
        var outgoing: [Outgoing] = []
        var waiting: [String: Set<String>] = [:]
        var keys = Set<String>()
        var sent = 0, skipped = 0
        func skip(_ key: String, path: String, id: String, reason: String) {
            // Read first: an optional-chained assignment holds `state` while its right side runs.
            let rejected = (state.notes[path]?.passages[id]?.rejected ?? []) + [key]
            state.notes[path]?.passages[id]?.rejected = rejected
            skipped += 1
            NoteActivities.log.error("activities: skipped one activity: \(reason, privacy: .public)")
        }
        func settle(_ item: Outgoing) {
            waiting[item.id]?.remove(item.payload.externalKey)
            guard waiting[item.id]?.isEmpty == true else { return }
            waiting[item.id] = nil
            state.notes[item.path]?.passages[item.id]?.synced = true
        }
        for (path, note) in state.notes.sorted(by: { $0.key < $1.key }) {
            for (id, saved) in note.passages.sorted(by: { $0.key < $1.key }) where !saved.synced {
                guard let passage = passages[id], passage.hash == saved.hash else { continue }
                let rejected = Set(saved.rejected ?? [])
                var open = Set<String>()
                for activity in saved.activities where !rejected.contains(activity.key) {
                    guard let payload = payload(activity, passage: passage, people: people, now: now) else { continue }
                    if let problem = PersonalOSRules.problem(payload, now: now, slack: PersonalOSRules.clockSlack)
                        ?? (keys.contains(payload.externalKey) ? "Each externalKey may appear only once" : nil) {
                        skip(payload.externalKey, path: path, id: id, reason: problem)
                        continue
                    }
                    keys.insert(payload.externalKey)
                    open.insert(payload.externalKey)
                    outgoing.append(Outgoing(path: path, id: id, payload: payload))
                }
                if open.isEmpty { state.notes[path]?.passages[id]?.synced = true } else { waiting[id] = open }
            }
        }
        persist()

        func deliver(_ batch: [Outgoing]) async throws -> Bool {
            do {
                try await bisect(batch[...], captured: captured, send: { items in
                    _ = try await transport.activities(NoteActivitiesBody(activities: items.map(\.payload), deleted: []), token: token)
                }, accepted: { items in
                    items.forEach(settle)
                    sent += items.count
                    persist()
                }, refused: { item in
                    skip(item.payload.externalKey, path: item.path, id: item.id, reason: "refused by Personal OS")
                    settle(item)
                    persist()
                })
            } catch PersonalOSCaptureError.status(404) { markUnsupported(); return false }
            return true
        }
        var batch: [Outgoing] = []
        var bytes = 0
        for item in outgoing {
            // `{"activities":[` … `]}` plus a comma per activity.
            let size = ((try? PersonalOSActivitiesAPI.encode(item.payload).count) ?? PersonalOSActivitiesAPI.maxBodyBytes) + 1
            if !batch.isEmpty, batch.count == PersonalOSActivitiesAPI.maxActivitiesPerRequest || 20 + bytes + size > PersonalOSActivitiesAPI.maxBodyBytes {
                guard try await deliver(batch) else { return false }
                batch = []; bytes = 0
            }
            batch.append(item); bytes += size
        }
        if !batch.isEmpty { guard try await deliver(batch) else { return false } }

        // A key that a passage still holds is never deleted (two sections of one day once shared keys).
        state.pendingDeletes.subtract(state.heldKeys)
        state.pendingDeletes = state.pendingDeletes.filter(PersonalOSRules.validKey)
        let deletes = state.pendingDeletes.sorted()
        for start in stride(from: 0, to: deletes.count, by: PersonalOSActivitiesAPI.maxDeletedPerRequest) {
            let chunk = deletes[start..<min(start + PersonalOSActivitiesAPI.maxDeletedPerRequest, deletes.count)]
            do {
                try await bisect(chunk, captured: captured, send: { keys in
                    _ = try await transport.activities(NoteActivitiesBody(activities: [], deleted: keys), token: token)
                }, accepted: { keys in
                    state.pendingDeletes.subtract(keys)
                    persist()
                }, refused: { key in
                    state.pendingDeletes.remove(key)
                    NoteActivities.log.error("activities: Personal OS refused one delete")
                    persist()
                })
            } catch PersonalOSCaptureError.status(404) { markUnsupported(); return false }
        }
        if sent > 0 || skipped > 0 { NoteActivities.log.notice("activities: sent \(sent, privacy: .public), skipped \(skipped, privacy: .public)") }
        return true
    }

    /// Sends `items` in one request. When Personal OS refuses it as invalid (400, or 413 too large),
    /// each half is sent on its own, down to the single item it refuses, which is skipped. Any other
    /// error (401 included) ends the run.
    private func bisect<Item>(_ items: ArraySlice<Item>, captured: Int, send: ([Item]) async throws -> Void,
                              accepted: ([Item]) -> Void, refused: (Item) -> Void) async throws {
        guard let first = items.first else { return }
        do {
            try await send(Array(items))
        } catch PersonalOSCaptureError.status(let code) where code == 400 || code == 413 {
            try check(captured)
            guard items.count > 1 else { refused(first); return }
            let middle = items.startIndex + items.count / 2
            try await bisect(items[..<middle], captured: captured, send: send, accepted: accepted, refused: refused)
            try await bisect(items[middle...], captured: captured, send: send, accepted: accepted, refused: refused)
            return
        }
        try check(captured)
        accepted(Array(items))
    }

    /// Per person with quotes from the last 90 days (less a day, as Personal OS judges by its later
    /// clock): the newest (as the owner's own messages, ≤ 20, ≤ 2,000 UTF-16 units each, ≤ 20,000 in
    /// all, one per activity key), sent when they changed or once a day to stay fresh; then a health
    /// record. Notes carry no handles and never count as contact (Personal OS). A record that breaks a
    /// Personal OS rule, or that it refuses (400), is skipped until that person's evidence changes.
    private func sendEvidence(_ passages: [String: NotePassage], people: [PersonalOSDirectory.Person], epoch: String,
                              transport: any PersonalOSActivitiesTransport, token: String, captured: Int) async throws {
        let capturedAt = now()
        let coverageStart = capturedAt.addingTimeInterval(-Double(PersonalOSActivitiesAPI.evidenceDays) * 86_400)
        let oldest = coverageStart.addingTimeInterval(PersonalOSRules.clockSlack)
        var byPerson: [String: [CallSheetRecord.Message]] = [:]
        for note in state.notes.values {
            for (id, saved) in note.passages {
                guard let passage = passages[id], passage.hash == saved.hash else { continue }
                for activity in saved.activities {
                    let sentAt = NoteActivities.occurredDate(activity.day, now: capturedAt)
                    guard sentAt >= oldest, activity.quote(in: passage.text) != nil else { continue }
                    let text = NoteActivities.window(passage.text, around: NSRange(location: activity.quoteLocation, length: activity.quoteLength),
                                                     limit: PersonalOSActivitiesAPI.evidenceCharacters)
                    for person in activity.personIds {
                        byPerson[person, default: []].append(.init(guid: activity.key, sentAt: NoteActivities.iso(sentAt), fromMe: true, text: text))
                    }
                }
            }
        }
        var failures = 0, refused = 0, sent = 0
        for person in people {
            try check(captured)
            guard let identityKey = person.identityKey, let found = byPerson[person.id], !found.isEmpty else { continue }
            var messages: [CallSheetRecord.Message] = []
            var guids = Set<String>()
            var total = 0
            for message in found.sorted(by: { $0.sentAt != $1.sentAt ? $0.sentAt > $1.sentAt : $0.guid < $1.guid }) where !guids.contains(message.guid) {
                guard messages.count < PersonalOSActivitiesAPI.evidencePerPerson,
                      total + message.text.utf16.count <= PersonalOSActivitiesAPI.evidenceTotal else { break }
                messages.append(message); guids.insert(message.guid); total += message.text.utf16.count
            }
            guard !messages.isEmpty else { continue }
            let record = CallSheetRecord.person(personId: person.id, identityKey: identityKey, sourceEpoch: epoch,
                capturedAt: NoteActivities.iso(capturedAt), coverageStart: NoteActivities.iso(coverageStart),
                lastContactAt: messages.map(\.sentAt).max(), messages: messages)
            let hash = GranolaLedger.hash([epoch, identityKey,
                                           messages.map { $0.guid + $0.sentAt + GranolaLedger.hash($0.text) }.joined(separator: ",")].joined(separator: "|"))
            if let last = state.evidence[person.id], last.hash == hash,
               last.refused == true || capturedAt.timeIntervalSince(last.sentAt) < PersonalOSActivitiesAPI.evidenceRefresh { continue }
            if let problem = PersonalOSRules.problem(record, now: capturedAt, slack: PersonalOSRules.clockSlack) {
                NoteActivities.log.error("call sheet: skipped one person: \(problem, privacy: .public)")
                state.evidence[person.id] = .init(hash: hash, sentAt: capturedAt, refused: true)
                refused += 1
                continue
            }
            do { try await transport.callSheet(record, token: token) }
            catch PersonalOSCaptureError.status(let code) where code == 400 || code == 413 {
                try check(captured)
                state.evidence[person.id] = .init(hash: hash, sentAt: capturedAt, refused: true)
                refused += 1
                continue
            }
            catch PersonalOSCaptureError.status(let code) where code != 401 && code != 403 { failures += 1; continue }
            try check(captured)
            state.evidence[person.id] = .init(hash: hash, sentAt: capturedAt)
            sent += 1
            if sent % 20 == 0 { persist() }
        }
        let ids = Set(people.map(\.id))
        state.evidence = state.evidence.filter { ids.contains($0.key) }
        persist()
        NoteActivities.log.notice("call sheet: \(sent, privacy: .public) people sent, \(refused, privacy: .public) refused, \(failures, privacy: .public) failed")
        guard failures == 0, sent > 0 else { return }
        do { try await transport.callSheet(.health(status: "ready", sourceEpoch: epoch, capturedAt: NoteActivities.iso(capturedAt)), token: token) }
        catch PersonalOSCaptureError.status(let code) where code != 401 && code != 403 {
            NoteActivities.log.error("call sheet health: status \(code, privacy: .public)")
        }
    }

    // MARK: People to add

    /// Adds a reviewed name through smart capture ("New person: <name>"). Success is a reply
    /// filed as a person: the name leaves the list and the passages that named it are read again.
    func add(_ item: NoteActivitiesState.Review) {
        guard ready, unlocked, adding == nil else { return }
        guard let token = readToken(), !token.isEmpty else { status = PersonalOSCaptureError.noToken.localizedDescription; return }
        let transport: any PersonalOSActivitiesTransport
        do { transport = try client(origin()) } catch { status = Self.message(error); return }
        adding = item.id
        status = "Adding \(item.name) to Personal OS…"
        addTask = Task { [weak self] in
            let result: Result<PersonalOSCaptureReply, Error>
            do { result = .success(try await transport.capture(text: PersonalOSActivitiesAPI.newPersonText(item.name), url: nil, token: token)) }
            catch { result = .failure(error) }
            guard let self, self.adding == item.id, !Task.isCancelled else { return }
            self.adding = nil; self.addTask = nil
            switch result {
            case .success(let reply) where reply.type == "person":
                self.state.review.removeAll { $0.id == item.id }
                self.state.dismissed.insert(item.id)
                self.state.reread(item)
                self.persist()
                self.status = "Added \(item.name). Notes that mention them are read again on the next run."
                if !self.running { self.schedule(after: self.debounce) }
            case .success(let reply):
                self.status = "Personal OS filed it as \(reply.type); add the person there."
            case .failure(let error):
                self.status = Self.message(error)
            }
        }
    }

    /// Dismissed names are remembered for this library and never listed again.
    func dismiss(_ item: NoteActivitiesState.Review) {
        guard ready else { return }
        state.review.removeAll { $0.id == item.id }
        state.dismissed.insert(item.id)
        persist()
    }

    // MARK: Messages

    static func message(_ error: Error) -> String {
        if let error = error as? PersonalOSCaptureError { return error.localizedDescription }
        if let error = error as? LibraryAIError { return error.localizedDescription }
        return PersonalOSCaptureError.transport.localizedDescription
    }
    static func code(_ error: Error) -> String {
        if let error = error as? LibraryAIError { return error.code }
        if case PersonalOSCaptureError.status(let code)? = error as? PersonalOSCaptureError { return "status\(code)" }
        return String(describing: type(of: error))
    }
}
