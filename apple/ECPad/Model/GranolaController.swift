import Foundation
import Observation
import OSLog

/// Granola settings + sync scheduling. Only the Mac syncs folders and connected notes (writes
/// files); iOS sees them through the shared library, so two writers never race. Project meeting
/// links are imported by whichever device has the (iCloud Keychain–synced) key and sees them
/// first: one import path, `resolveMeetingLink` then `materializeMeeting`, on every platform.
@MainActor
@Observable
final class GranolaController {
    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "granola-sync")
    private static let foldersKey = "ecpad.granola.folders"
    private static let transcriptsKey = "ecpad.granola.transcripts"
    private static let lastSyncKey = "ecpad.granola.lastSync"
    private static let therapyFolderKey = "ecpad.granola.therapyFolder"
    static let therapyNamedFoldersKey = "ecpad.granola.therapyNamedFolders"
    var importStyle = GranolaImportStyle(rawValue: UserDefaults.standard.string(forKey: "ecpad.granola.importStyle") ?? "") ?? .transcript {
        didSet { UserDefaults.standard.set(importStyle.rawValue, forKey: "ecpad.granola.importStyle") }
    }

    /// The allow-list (folder ids). Empty: nothing syncs.
    var allowedFolderIDs: Set<String> = Set(UserDefaults.standard.stringArray(forKey: GranolaController.foldersKey) ?? []) {
        didSet { UserDefaults.standard.set(Array(allowedFolderIDs).sorted(), forKey: Self.foldersKey) }
    }
    var includeTranscripts = UserDefaults.standard.bool(forKey: GranolaController.transcriptsKey) {
        didSet { UserDefaults.standard.set(includeTranscripts, forKey: Self.transcriptsKey) }
    }
    var therapyFolderID = UserDefaults.standard.string(forKey: GranolaController.therapyFolderKey) ?? "" {
        didSet { UserDefaults.standard.set(therapyFolderID, forKey: Self.therapyFolderKey) }
    }
    /// IDs of folders named like "Therapy" as of the last `/folders` call, kept across launches
    /// so the dating board's automatic sources do not wait for a folder refresh.
    private(set) var therapyNamedFolderIDs = Set(UserDefaults.standard.stringArray(forKey: GranolaController.therapyNamedFoldersKey) ?? []) {
        didSet { UserDefaults.standard.set(Array(therapyNamedFolderIDs).sorted(), forKey: Self.therapyNamedFoldersKey) }
    }
    /// Called after a `/folders` call succeeds (the app model refreshes the dating export's sources).
    @ObservationIgnored var onFoldersLoaded: (() -> Void)?
    private(set) var noteStatuses: [String: String] = [:]
    /// Per meeting-note footer progress/failure. Keys are library paths, never source ids.
    private(set) var meetingStatuses: [String: String] = [:]
    /// Per connected note: "Full transcripts: N sessions added · M not available from Granola" (`TranscriptBackfill`).
    private(set) var transcriptStatuses: [String: String] = [:]
    private(set) var therapyStatus: String?
    private(set) var lastSync = UserDefaults.standard.object(forKey: GranolaController.lastSyncKey) as? Date
    /// When a sync last finished in this run (set by tests too): coming back to the app waits
    /// `AppSettings.granolaReturnSyncQuiet` after it.
    @ObservationIgnored var lastFinishedSync: Date?
    private(set) var lastError: String?
    private(set) var isSyncing = false
    @ObservationIgnored private var projectFolderLease: UUID?
    private(set) var syncingNotePath: String?
    private var pendingNoteRequests: [String: UUID] = [:]
    var pendingNotePaths: Set<String> { Set(pendingNoteRequests.keys) }
    /// Folders from the last successful `/folders` call (names shown only in Settings).
    private(set) var folders: [GranolaFolder] = []
    private(set) var connectionStatus: String?
    /// Whether a key is stored; read from the Keychain only when Settings asks (`refreshKeyState`).
    private(set) var hasKey = false
    private(set) var ledger: GranolaLedger
    /// Tries at finding pending project meeting links (`MeetingLinkAttempts`).
    private(set) var linkAttempts: MeetingLinkAttempts
    /// The Granola picker's API list, kept for the session.
    let browser = GranolaMeetingBrowser()

    @ObservationIgnored private var timer: Timer?
    /// Ledger writes by the folder sync (tests: a sync that adds nothing writes none).
    @ObservationIgnored private(set) var ledgerSaves = 0
    @ObservationIgnored private let keychain = KeychainItem.granolaKey
    @ObservationIgnored private let clientProvider: () -> GranolaClient?
    @ObservationIgnored private let ledgerURL: URL
    @ObservationIgnored private let therapyLedgerURL: (URL) -> URL
    @ObservationIgnored private let meetingCacheURL: URL
    @ObservationIgnored private var meetingGeneration = 0
    @ObservationIgnored private var meetingTasks: [String: Task<MeetingNoteMaterializer.Result?, Never>] = [:]
    @ObservationIgnored private var meetingTail: (token: UUID, task: Task<MeetingNoteMaterializer.Result?, Never>)?
    @ObservationIgnored private var pendingMeetingDetails: [String: (at: Date, detail: GranolaNoteDetail)] = [:]
    /// Meetings whose import failed in this launch: the backfill leaves them alone until the next
    /// launch (Try Again, the picker and opening the note still try at once). Memory only.
    @ObservationIgnored private var failedMeetingImports = Set<String>()
    /// Unservable ids already logged in this launch (one line per id).
    @ObservationIgnored private var loggedUnservableIDs = Set<String>()
    /// Unservable ids the backfill has run in this launch (`claimUnservableBackfill`).
    @ObservationIgnored private var triedUnservableIDs = Set<String>()
    @ObservationIgnored private let linkAttemptsURL: URL
    /// The account's meeting listing, reused for a few minutes (several links in one pass).
    @ObservationIgnored private var accountNotes: (at: Date, notes: [GranolaNoteSummary])?
    @ObservationIgnored private var stateLoadTask: Task<(GranolaLedger, MeetingLinkAttempts)?, Never>?
    private(set) var hasLoadedState = false

    init(clientProvider: @escaping () -> GranolaClient? = {
        KeychainItem.granolaKey.read().map { GranolaClient(apiKey: $0) }
    }, ledgerURL: URL = GranolaLedger.defaultURL,
         therapyLedgerURL: @escaping (URL) -> URL = TherapyNotesCollection.ledgerURL,
         meetingCacheURL: URL? = nil, deferLoading: Bool = false) {
        self.clientProvider = clientProvider
        self.ledgerURL = ledgerURL
        self.therapyLedgerURL = therapyLedgerURL
        self.meetingCacheURL = meetingCacheURL ?? ledgerURL.deletingLastPathComponent().appendingPathComponent("meeting-transcript-cache.json")
        ledger = deferLoading ? GranolaLedger() : GranolaLedger.load(from: ledgerURL)
        linkAttemptsURL = ledgerURL.deletingLastPathComponent().appendingPathComponent("meeting-link-attempts.json")
        linkAttempts = deferLoading ? MeetingLinkAttempts() : MeetingLinkAttempts.load(from: linkAttemptsURL)
        hasLoadedState = !deferLoading
        if deferLoading { Task { [weak self] in _ = await self?.loadPersistedState() } }
    }

    /// App launch only schedules this work. Imports wait for it so an empty pending ledger
    /// cannot create duplicate notes or replace the remote import history.
    @discardableResult
    func loadPersistedState() async -> Bool {
        if hasLoadedState { return true }
        if stateLoadTask == nil {
            let ledgerURL = ledgerURL, attemptsURL = linkAttemptsURL
            stateLoadTask = Task.detached(priority: .utility) {
                guard !MaterializedFile.isPending(ledgerURL), !MaterializedFile.isPending(attemptsURL) else { return nil }
                return (GranolaLedger.load(from: ledgerURL), MeetingLinkAttempts.load(from: attemptsURL))
            }
        }
        let loaded = await stateLoadTask?.value
        if !hasLoadedState, let loaded {
            ledger = loaded.0
            linkAttempts = loaded.1
            hasLoadedState = true
        }
        stateLoadTask = nil
        return hasLoadedState
    }

    /// Whether a key is available (the iCloud Keychain item on every device).
    func refreshKeyState() { hasKey = clientProvider() != nil }

    /// Saves the key to the Keychain (empty clears it).
    func setKey(_ key: String) {
        if keychain.save(key) {
            hasKey = keychain.read() != nil
            connectionStatus = nil
            folders = []
        } else {
            lastError = "Couldn't save the key to the Keychain."
        }
    }

    static let trashedConnectionStatus = "Granola connection paused: this note is in the Trash."
    static let missingConnectionStatus = "Connected note not found. Reconnect it in Note Settings."

    /// The type and case of an error for the log ("LibraryError.notFound", "GranolaError.http",
    /// "NSURLErrorDomain -1009"), never its payload: a payload may hold a path or a title.
    nonisolated static func errorKind(_ error: Error) -> String {
        if let failure = error as? MeetingImportFailure { return failure.step + " " + errorKind(failure.underlying) }
        if case GranolaError.http(let status) = error { return "GranolaError.http \(status)" }
        let mirror = Mirror(reflecting: error)
        if mirror.displayStyle == .enum {
            // A case with a payload is the mirror's one child, labelled with the case name; a bare
            // case describes as its name (no app error enum customises its description).
            let name = mirror.children.first?.label ?? String(describing: error)
            return String(describing: type(of: error)) + "." + name
        }
        let ns = error as NSError
        return "\(ns.domain) \(ns.code)"
    }

    func clearNoteStatus(path: String) { noteStatuses[path] = nil; transcriptStatuses[path] = nil }

    /// Source identity stays here, outside the library. Legacy paths let existing projects follow
    /// a meeting after its readable note is made.
    /// Meeting notes made outside a sync (therapy sessions lifted out of the journal) join the
    /// ledger as edited entries, so the folder sync neither imports them again nor rewrites them.
    func adopt(entries: [String: GranolaLedger.Entry]) throws {
        var next = ledger
        var added = false
        for (id, entry) in entries where next.entries[id] == nil { next.entries[id] = entry; added = true }
        guard added else { return }
        try next.save(to: ledgerURL)
        ledger = next
    }

    /// Entries adopted by mistake (a duplicate of a synced note) leave the ledger.
    func drop(entryIDs ids: Set<String>) throws {
        guard ids.contains(where: { ledger.entries[$0] != nil }) else { return }
        var next = ledger
        for id in ids { next.entries[id] = nil }
        try next.save(to: ledgerURL)
        ledger = next
    }

    func meetingID(for path: String) -> String? {
        ledger.entries.first(where: { $0.value.allPaths.contains(path) })?.key
    }

    func meetingEntry(for path: String) -> GranolaLedger.Entry? {
        meetingID(for: path).flatMap { ledger.entries[$0] }
    }

    func meetingStatus(for path: String) -> String? {
        if let direct = meetingStatuses[path] { return direct }
        guard let entry = meetingEntry(for: path) else { return nil }
        return entry.allPaths.lazy.compactMap { self.meetingStatuses[$0] }.first
    }

    var materializedMeetingIDs: Set<String> {
        Set(ledger.entries.compactMap { $0.value.isMeetingNote ? $0.key : nil })
    }

    /// Whether the backfill (`MeetingBackfill.due`) may pick `id`: Granola can serve it and its
    /// import has not failed in this launch.
    func isMeetingBackfillDue(_ id: String) -> Bool {
        GranolaNoteID.isWellFormed(id) && !failedMeetingImports.contains(id)
    }

    /// Whether the backfill runs this pending id Granola can't serve now, outside its five places,
    /// and records that it did: once per launch. The run can make no request (`MeetingNoteSource`),
    /// so it either adopts a note that already has its summary or ends in the plain status.
    func claimUnservableBackfill(_ id: String) -> Bool {
        !GranolaNoteID.isWellFormed(id) && triedUnservableIDs.insert(id).inserted
    }

    /// An import that needed Granola for an id it can't serve (`GranolaNoteID.isWellFormed`): the
    /// note's status says so (no Try Again: it can never work) and the log gets the id's shape
    /// once per launch. Nothing is requested, and the note itself is left as it is.
    private func noteUnservableMeeting(_ id: String, path: String) {
        if meetingStatuses[path] != GranolaNoteID.unservableStatus { meetingStatuses[path] = GranolaNoteID.unservableStatus }
        guard loggedUnservableIDs.insert(id).inserted else { return }
        Self.log.notice("Meeting import skipped: Granola's API can't serve id \(GranolaNoteID.shape(id), privacy: .public); no request made.")
    }

    func granolaURL(for path: String) -> URL? {
        if GranolaMeetingLink.isMeeting(path) { return URL(string: path) }
        guard let id = meetingID(for: path), let entry = ledger.entries[id] else { return nil }
        if let address = entry.webURL, let url = URL(string: address) { return url }
        let escaped = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        return URL(string: "https://notes.granola.ai/d/" + escaped)
    }

    /// A pass shares candidate details while resolving its pending links.
    func meetingLinkResolver() -> GranolaMeetingLinkResolver? {
        guard let client else { return nil }
        return GranolaMeetingLinkResolver(note: { try await client.note($0) },
                                         notes: { try await self.listAccountNotes(client) })
    }

    /// Turns a public share address into ledger identity without fetching the share page.
    /// Definite misses count towards giving up; unavailable requests can be retried later.
    func resolveMeetingLink(_ address: String, title: String, date: Date?,
                            resolver: GranolaMeetingLinkResolver? = nil) async -> GranolaLedger.Entry? {
        guard await loadPersistedState() else { return nil }
        if let known = meetingEntry(for: address) { return known }
        guard let resolver = resolver ?? meetingLinkResolver() else { return nil }
        let detail: GranolaNoteDetail
        switch await resolver.resolution(address: address, title: title, date: date) {
        case .found(let found):
            detail = found
            pendingMeetingDetails[detail.id] = (Date(), detail)
            linkAttempts.links[address] = nil
            Self.log.notice("Meeting link resolved.")
        case .notFound(let checked):
            linkAttempts.record(address, missed: true)
            Self.log.notice("Meeting link not found: \(checked, privacy: .public) meetings compared, miss \(self.linkAttempts.links[address]?.misses ?? 0, privacy: .public) of \(MeetingLinkAttempts.limit, privacy: .public).")
            try? linkAttempts.save(to: linkAttemptsURL)
            return nil
        case .unavailable(let kind):
            linkAttempts.record(address, missed: false)
            Self.log.error("Meeting link lookup waiting: \(kind, privacy: .public).")
            try? linkAttempts.save(to: linkAttemptsURL)
            return nil
        }
        try? linkAttempts.save(to: linkAttemptsURL)
        if var known = ledger.entries[detail.id] {
            known.legacyPaths = Array(known.allPaths.union([address]).subtracting([known.path])).sorted()
            known.webURL = detail.webURL ?? address
            ledger.entries[detail.id] = known
            try? ledger.save(to: ledgerURL)
            return known
        }
        let meetingDate = GranolaSync.date(detail.createdAt) ?? date ?? Date()
        let meetingTitle = detail.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? GranolaMeetingLink.meaningfulTitle(title, address: address) ?? "Untitled meeting"
        let entry = Self.pendingEntry(for: detail, title: meetingTitle, date: meetingDate, address: address)
        ledger.entries[detail.id] = entry
        do { try ledger.save(to: ledgerURL) } catch { return nil }
        return entry
    }

    /// A meeting picked by its API id (no link to resolve): its ledger entry, made if new.
    func meetingEntry(forNoteID id: String) async -> GranolaLedger.Entry? {
        guard await loadPersistedState() else { return nil }
        if let known = ledger.entries[id] { return known }
        guard GranolaNoteID.isWellFormed(id), let client else { return nil }   // Get Note would answer 400
        do {
            let detail = try await client.note(id)
            pendingMeetingDetails[id] = (Date(), detail)
            let date = GranolaSync.date(detail.createdAt) ?? Date()
            let title = detail.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "Untitled meeting"
            if let known = ledger.entries[id] { return known }   // made while this waited
            let entry = Self.pendingEntry(for: detail, title: title, date: date, address: nil)
            ledger.entries[id] = entry
            try ledger.save(to: ledgerURL)
            return entry
        } catch {
            Self.log.error("Meeting lookup stopped: \(Self.errorKind(error), privacy: .public).")
            return nil
        }
    }

    /// The shared identity index already names this file. Adopt only identity metadata; a
    /// project-folder connection must not read or rewrite a note edited on another device.
    func adoptExistingFolderMeeting(_ note: GranolaNoteSummary, path: String) throws -> GranolaLedger.Entry {
        var entry = ledger.entries[note.id] ?? GranolaLedger.Entry(
            path: path, hash: "", title: note.title ?? (path as NSString).lastPathComponent,
            date: GranolaSync.date(note.createdAt) ?? Date())
        let oldPaths = entry.allPaths
        entry.path = path
        entry.edited = true
        entry.meetingNote = true
        entry.legacyPaths = oldPaths.subtracting([path]).sorted()
        entry.webURL = entry.webURL ?? note.webURL
        var next = ledger
        next.entries[note.id] = entry
        try next.save(to: ledgerURL)
        ledger = next
        return entry
    }

    /// Where a meeting's note will live: the importer's `Granola/<account folder>/` convention, else
    /// `Meetings/`, with the readable `<yyyy-MM-dd> <title>.md` name.
    private static func pendingEntry(for detail: GranolaNoteDetail, title: String, date: Date, address: String?) -> GranolaLedger.Entry {
        let folder: String
        if let name = detail.folderMembership?.first?.name.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
            folder = GranolaSync.rootFolder + "/" + GranolaSync.folderName(name)
        } else {
            folder = "Meetings"
        }
        let path = MeetingNoteDocument.path(replacing: folder + "/pending.md", title: title, date: date)
        return GranolaLedger.Entry(path: path, hash: "", title: title, date: date, updatedAt: detail.updatedAt,
                                   legacyPaths: address.map { [$0] }, webURL: detail.webURL ?? address)
    }

    /// The picker opened (or Retry): its cached pages, else the first one.
    func openMeetingBrowser() async {
        refreshKeyState()
        await browser.open(client: client)
    }

    func loadMoreMeetings() async { await browser.loadMore(client: client) }

    /// Whether a pending link should be tried now (not given up, not tried in the last minutes).
    func isMeetingLinkDue(_ address: String) -> Bool { hasLoadedState && linkAttempts.isDue(address) }
    var unfindableMeetingLinks: Set<String> { linkAttempts.gaveUpLinks }

    /// Try Again on a card that gave up: the link is tried as if new.
    func retryMeetingLink(_ address: String) {
        guard hasLoadedState else { return }
        guard linkAttempts.links[address] != nil else { return }
        linkAttempts.links[address] = nil
        try? linkAttempts.save(to: linkAttemptsURL)
    }

    /// Every account meeting summary (all pages), reused for five minutes.
    func listAccountNotes(_ client: GranolaClient) async throws -> [GranolaNoteSummary] {
        if let cached = accountNotes, Date().timeIntervalSince(cached.at) < 300 { return cached.notes }
        var found: [GranolaNoteSummary] = []
        var cursor: String?
        var cursors = Set<String>()
        repeat {
            let page = try await client.notes(createdAfter: nil, cursor: cursor)
            found += page.notes
            cursor = page.cursor
            if let cursor, !cursors.insert(cursor).inserted { throw GranolaError.badResponse }
        } while cursor != nil
        accountNotes = (Date(), found)
        return found
    }

    func cancelMeetingWork() {
        meetingGeneration += 1
        for task in meetingTasks.values { task.cancel() }
        meetingTasks.removeAll()
        pendingMeetingDetails.removeAll()
        meetingStatuses = [:]
    }

    /// Makes or retries one meeting document. The small queue is intentionally serial: only one
    /// transcript is ever sent to the reading model at a time.
    func materializeMeeting(id: String, into store: LibraryStore, request: AIRequest?, cleanupRequest: AIRequest? = nil,
                            canUseLibrary: @escaping () -> Bool,
                            didWrite: @escaping ([URL]) -> Void) async -> MeetingNoteMaterializer.Result? {
        guard await loadPersistedState(), canUseLibrary() else { return nil }
        if let task = meetingTasks[id] { return await task.value }
        let generation = meetingGeneration
        let previous = meetingTail?.task
        let token = UUID()
        // The controller owns the serial queue; all callers of one id await the same work.
        let task = Task<MeetingNoteMaterializer.Result?, Never> {
            _ = await previous?.value
            guard !Task.isCancelled, generation == self.meetingGeneration, canUseLibrary() else { return nil }
            return await self.performMeetingImport(id: id, into: store, request: request, cleanupRequest: cleanupRequest,
                                                   generation: generation, canUseLibrary: canUseLibrary, didWrite: didWrite)
        }
        meetingTasks[id] = task
        meetingTail = (token, task)
        let result = await task.value
        if generation == meetingGeneration { meetingTasks[id] = nil }
        if meetingTail?.token == token { meetingTail = nil }
        return result
    }

    private func performMeetingImport(id: String, into store: LibraryStore, request: AIRequest?, cleanupRequest: AIRequest?,
                                      generation: Int, canUseLibrary: @escaping () -> Bool,
                                      didWrite: @escaping ([URL]) -> Void) async -> MeetingNoteMaterializer.Result? {
        guard let client else { return nil }
        // Read after the wait: a request for the same meeting may have finished meanwhile (the
        // picker's add and a sync pass), and a stale pending entry would write `… 2.md`.
        guard var initial = ledger.entries[id], !initial.tombstone else { return nil }
        // Another device already made it (this device's ledger cannot know): adopt its note.
        if !initial.isMeetingNote {
            let index = await Task.detached(priority: .utility) { SharedMeetingIndex.load(for: store.root) }.value
            guard !Task.isCancelled, generation == meetingGeneration, canUseLibrary(), let index else { return nil }
            if let path = index.meetings[id], store.notePresence(path) == .downloading { return nil }
            if let adopted = await adoptSharedMeeting(id: id, entry: initial, index: index, store: store) {
                initial = adopted
            }
            guard !Task.isCancelled, generation == meetingGeneration, canUseLibrary() else { return nil }
        }
        meetingStatuses[initial.path] = "Preparing the meeting…"
        let current = { !Task.isCancelled && generation == self.meetingGeneration && canUseLibrary() }
        let cached = pendingMeetingDetails.removeValue(forKey: id)
        let detail = cached.flatMap { Date().timeIntervalSince($0.at) < 300 ? $0.detail : nil }
        do {
            let result = try await MeetingNoteMaterializer(
                store: store, source: MeetingNoteSource(client: client, detail: detail),
                cleaner: TranscriptCleaner(cacheURL: meetingCacheURL),
                therapyFolderIDs: therapyNamedFolderIDs.union(therapyFolderID.isEmpty ? [] : [therapyFolderID])
            ).run(id: id, entry: initial, request: request, cleanupRequest: cleanupRequest, isCurrent: current) { message in
                guard current() else { return }
                self.meetingStatuses[initial.path] = message
            }
            guard current() else { return nil }
            ledger.entries[id] = result.entry
            try ledger.save(to: ledgerURL)
            do { try SharedMeetingIndex.update(for: store.root) { $0.meetings[id] = result.entry.path } }
            catch { Self.log.error("Shared meeting index not saved: \(Self.errorKind(error), privacy: .public).") }
            meetingStatuses[initial.path] = nil
            meetingStatuses[result.entry.path] = result.summaryFailed ? "Summary unavailable · Try Again"
                : result.cleanupFailed ? "Couldn't clean the transcript · Try Again" : nil
            failedMeetingImports.remove(id)
            if result.changed { didWrite([result.writtenURL]) }
            return result
        } catch is CancellationError {
            meetingStatuses[initial.path] = nil
            return nil
        } catch let failure as MeetingImportFailure where failure.underlying as? GranolaError == .unservableID {
            noteUnservableMeeting(id, path: initial.path)
            return nil
        } catch {
            failedMeetingImports.insert(id)
            meetingStatuses[initial.path] = "Couldn't prepare the meeting · Try Again"
            Self.log.error("Meeting import stopped: \(Self.errorKind(error), privacy: .public).")
            return nil
        }
    }

    /// The note `SharedMeetingIndex` names for `id`, when it is still in the library: recorded in
    /// this device's ledger as made (its current text hashed) instead of importing it again.
    private func adoptSharedMeeting(id: String, entry: GranolaLedger.Entry, index: SharedMeetingIndex,
                                    store: LibraryStore) async -> GranolaLedger.Entry? {
        guard let path = index.meetings[id], !path.hasPrefix(GroupID.trash + "/") else { return nil }
        let hash = await Task.detached(priority: .utility) {
            (try? store.readIfPresent(path)).map(GranolaLedger.hash)
        }.value
        guard let hash else { return nil }
        var adopted = entry
        adopted.path = path
        adopted.legacyPaths = Array(entry.allPaths.subtracting([path])).sorted()
        adopted.meetingNote = true
        adopted.hash = hash
        Self.log.notice("Meeting adopted from another device's import.")
        return adopted
    }

    /// A note connected to therapy sessions: the therapy ledger, the therapy folder, or a folder
    /// named like "Therapy". It feeds the dating board, and its transcripts say "Therapist".
    func isTherapy(_ record: NoteConnection) -> Bool {
        let folder = record.folderID
        return record.usesTherapyLedger || (!folder.isEmpty && (folder == therapyFolderID || therapyNamedFolderIDs.contains(folder)))
    }

    /// Granola's "Them" in this connection's folded transcripts.
    func otherSpeaker(for record: NoteConnection) -> String { isTherapy(record) ? "Therapist" : TranscriptFold.room }

    private var client: GranolaClient? { clientProvider() }

    func testConnection() async {
        connectionStatus = "Connecting…"
        do {
            try await loadFolders()
            connectionStatus = "Connected: \(folders.count) folder\(folders.count == 1 ? "" : "s")"
        } catch {
            connectionStatus = error.localizedDescription
        }
    }

    /// Shared by Settings and the project's folder picker. No meeting content is requested.
    func loadFolders() async throws {
        guard let client else { throw GranolaError.noKey }
        let loaded = try await client.folders()
        try Task.checkCancellation()
        folders = loaded.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let therapy = Set(folders.filter(\.isTherapy).map(\.id))
        if therapy != therapyNamedFolderIDs { therapyNamedFolderIDs = therapy }
        onFoldersLoaded?()
    }

    /// A selected folder is the import boundary, including its children. No lookback cutoff:
    /// an old meeting filed into this folder tomorrow must still arrive in the project.
    func notes(inFolder id: String) async throws -> [GranolaNoteSummary] {
        guard !id.isEmpty else { throw GranolaError.badResponse }
        guard let client else { throw GranolaError.noKey }
        var notes: [GranolaNoteSummary] = [], cursor: String?
        var ids = Set<String>(), cursors = Set<String>()
        repeat {
            try Task.checkCancellation()
            let page = try await client.notes(createdAfter: nil, cursor: cursor, folderID: id)
            try Task.checkCancellation()
            notes += page.notes.filter { !$0.id.isEmpty && $0.deletedAt == nil && ids.insert($0.id).inserted }
            cursor = page.cursor
            if let cursor, !cursors.insert(cursor).inserted { throw GranolaError.badResponse }
        } while cursor != nil
        return notes
    }

    /// Folder listing entries Get Note can't serve (ids outside the spec's `not_` shape), matched
    /// through search to a note it can: one keyword-free search per merged ±1-day window around
    /// their created_at (the bounds are meeting times; the day covers the gap). If search answers
    /// 400 (keywords required), one titled search per dated entry, at most five. Any error leaves
    /// the rest unresolved for this pass; it is never a sync failure.
    func resolveFolderEntries(_ malformed: [GranolaNoteSummary], folderID: String) async -> [(entry: GranolaNoteSummary, resolved: GranolaNoteSummary)] {
        guard !malformed.isEmpty, let client else { return [] }
        let day: TimeInterval = 86_400
        var windows: [(from: Date, to: Date)] = []
        for date in malformed.compactMap({ GranolaSync.date($0.createdAt) }).sorted() {
            if let last = windows.last, date.addingTimeInterval(-day) <= last.to {
                windows[windows.count - 1].to = date.addingTimeInterval(day)
            } else {
                windows.append((date.addingTimeInterval(-day), date.addingTimeInterval(day)))
            }
        }
        var hits: [GranolaNoteSummary] = []
        do {
            for window in windows.prefix(5) {
                hits += try await client.searchNotes(folderID: folderID, from: window.from, to: window.to, keywords: nil)
            }
        } catch GranolaError.http(400) {
            for entry in malformed.prefix(5) {
                guard let date = GranolaSync.date(entry.createdAt),
                      let title = entry.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty else { continue }
                do {
                    hits += try await client.searchNotes(folderID: folderID, from: date.addingTimeInterval(-day),
                                                         to: date.addingTimeInterval(day), keywords: [String(title.prefix(200))])
                } catch {
                    Self.log.error("Folder entry search stopped: \(Self.errorKind(error), privacy: .public).")
                    break
                }
            }
        } catch {
            Self.log.error("Folder entry search stopped: \(Self.errorKind(error), privacy: .public).")
        }
        let resolved = Self.matchFolderEntries(malformed, hits: hits)
        Self.log.notice("Resolved \(resolved.count, privacy: .public) of \(malformed.count, privacy: .public) folder entries through search.")
        return resolved
    }

    /// A hit resolves an entry when it is the ONLY well-formed, live hit whose trimmed title equals
    /// the entry's (case-sensitive) and whose created_at equals the entry's to the second; an
    /// entry without created_at needs the only hit with its title. An untitled entry never matches.
    nonisolated static func matchFolderEntries(_ entries: [GranolaNoteSummary], hits: [GranolaNoteSummary]) -> [(entry: GranolaNoteSummary, resolved: GranolaNoteSummary)] {
        var candidates: [String: GranolaNoteSummary] = [:]
        for hit in hits where GranolaNoteID.isWellFormed(hit.id) && hit.deletedAt == nil && candidates[hit.id] == nil {
            candidates[hit.id] = hit
        }
        let trimmed = { (title: String?) in title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
        let second = { (iso: String?) in GranolaSync.date(iso).map { $0.timeIntervalSince1970.rounded(.down) } }
        return entries.compactMap { entry in
            guard let title = trimmed(entry.title) else { return nil }
            let created = second(entry.createdAt)
            let matches = candidates.values.filter { hit in
                trimmed(hit.title) == title && (created == nil || second(hit.createdAt) == created)
            }
            return matches.count == 1 ? (entry, matches[0]) : nil
        }
    }

    /// Project backfills and the legacy folder sync share one ownership ledger. Keep their
    /// writes serial, so an older sync snapshot cannot discard a newly materialized meeting.
    func beginProjectFolderSync(canUseLibrary: () -> Bool) async throws -> UUID {
        while isSyncing {
            guard canUseLibrary() else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(50))
        }
        try Task.checkCancellation()
        guard canUseLibrary() else { throw CancellationError() }
        let token = UUID()
        projectFolderLease = token
        isSyncing = true
        return token
    }

    func endProjectFolderSync(_ token: UUID) {
        guard projectFolderLease == token else { return }
        projectFolderLease = nil
        isSyncing = false
    }

    /// Runs one sync into `store` if configured. `didWrite` gets every file written (own-write ledger).
    func sync(into store: LibraryStore?, canUseLibrary: @escaping () -> Bool = { true },
              canAppendTherapy: @escaping () -> Bool = { true },
              connections: NoteConnections? = nil,
              onlyNotePath: String? = nil,
              journalPath: String? = nil,
              dailyJournalPaths: Set<String> = [],
              dailyJournalPath: ((Date) throws -> String)? = nil,
              summaryRequest: @escaping () -> AIRequest? = { nil },
              canAppendNote: @escaping (String) -> Bool = { _ in true },
              expectedNoteContent: @escaping (String) -> String? = { _ in nil },
              applyInEditor: @escaping (String, String, [(range: NSRange, replacement: String)]) -> Bool? = { _, _, _ in nil },
              libraryPaths: (() -> (live: Set<String>, trash: Set<String>))? = nil,
              didWriteContent: @escaping (String, String) -> Void = { _, _ in },
              didWrite: @escaping ([URL]) -> Void) async {
        #if os(macOS)
        // A new connection or explicit backfill must not be dropped when a timer
        // sync is already running. Capture its revision before waiting.
        if let path = onlyNotePath {
            guard let connections, await waitForTurn(path: path, connections: connections, canUseLibrary: canUseLibrary,
                queuedStatus: "Backfill queued. Waiting for the current sync to finish…") != nil else { return }
        }
        guard !isSyncing, let store,
              !allowedFolderIDs.isEmpty || !therapyFolderID.isEmpty || connections?.active.isEmpty == false,
              canUseLibrary() else { return }
        guard let client else {
            lastError = GranolaError.noKey.localizedDescription
            for record in connections?.active ?? [] where onlyNotePath == nil || record.path == onlyNotePath {
                noteStatuses[record.path] = GranolaError.noKey.localizedDescription
            }
            return
        }
        isSyncing = true
        defer { isSyncing = false; syncingNotePath = nil }
        therapyStatus = nil
        let waiting = connections.map {
            reconcile($0, store: store, onlyNotePath: onlyNotePath, libraryPaths: libraryPaths)
        } ?? []
        let therapyFolder = connections?.records.contains(where: \.usesTherapyLedger) == true ? "" : therapyFolderID
        let noteConnections = connections?.active ?? []
        let style = importStyle
        let allowed = allowedFolderIDs
        let excluded = Set(noteConnections.map(\.folderID)).union(therapyFolder.isEmpty ? [] : [therapyFolder])
        guard await loadPersistedState() else { return }
        let ledgerURL = ledgerURL
        guard let loaded = await Task.detached(priority: .utility, operation: { () -> GranolaLedger? in
            guard !MaterializedFile.isPending(ledgerURL) else { return nil }
            return GranolaLedger.load(from: ledgerURL)
        }).value, canUseLibrary() else { return }
        var ledger = loaded
        let sync = GranolaSync(client: client, files: store,
                               options: .init(allowedFolderIDs: allowedFolderIDs, includeTranscripts: includeTranscripts,
                                              excludedFolderIDs: excluded, importStyle: style),
                               importContext: GranolaImportContext(request: summaryRequest, isCurrent: {
                                   canUseLibrary() && self.importStyle == style && self.allowedFolderIDs == allowed &&
                                       (connections?.active ?? []) == noteConnections
                               }))
        var therapyError: String?
        for record in noteConnections where onlyNotePath == nil || record.path == onlyNotePath {
            guard canUseLibrary(), let connections else { break }
            guard connections.record(for: record.path) == record, !waiting.contains(record.path) else { continue }
            syncingNotePath = record.path
            noteStatuses[record.path] = "Finding meetings in the selected folder…"
            do {
                var collection = TherapyNotesCollection(store: store,
                    ledgerURL: record.usesTherapyLedger ? therapyLedgerURL(store.root) : connections.ledgerURL(for: record))
                collection.destination = record.path
                collection.didWriteContent = { didWriteContent(record.path, $0) }
                collection.adoptsExisting = true
                // The journal's own connection writes each recording into that day's note.
                if let dailyJournalPath, record.path == journalPath || dailyJournalPaths.contains(record.path) {
                    collection.dailyDestination = dailyJournalPath
                    collection.dailyExpectedContent = expectedNoteContent
                    collection.canAppendDaily = canAppendNote
                    collection.didWriteDailyContent = didWriteContent
                }
                let summaryIsCurrent: () -> Bool = {
                    let libraryAvailable = canUseLibrary()
                    let connectionUnchanged = connections.record(for: record.path) == record
                    let noteReady = canAppendNote(record.path)
                    let current = libraryAvailable && connectionUnchanged && noteReady
                    if !current {
                        Self.log.notice("Summary cancelled: libraryAvailable=\(libraryAvailable, privacy: .public), connectionUnchanged=\(connectionUnchanged, privacy: .public), noteReady=\(noteReady, privacy: .public).")
                    }
                    return current
                }
                let report = try await TherapyNotesSync(client: client, collection: collection,
                    folderID: record.folderID, allHistory: true, restoreMissingMeetings: onlyNotePath != nil, style: record.style,
                    otherSpeaker: otherSpeaker(for: record),
                    importContext: GranolaImportContext(request: summaryRequest, isCurrent: summaryIsCurrent)).run(
                        expectedContent: { expectedNoteContent(record.path) },
                        didWrite: { didWrite([$0]) },
                        progress: { message in
                            if canUseLibrary(), connections.record(for: record.path) == record {
                                self.noteStatuses[record.path] = message
                            }
                        },
                        canAppend: {
                            canUseLibrary() && connections.record(for: record.path) == record && canAppendNote(record.path)
                        })
                if connections.record(for: record.path) == record {
                    Self.log.notice("Note sync finished: \(report.found, privacy: .public) available, \(report.previouslyImported, privacy: .public) previously imported, \(report.written.count, privacy: .public) added, \(report.unavailableTranscripts.count, privacy: .public) unavailable, \(report.failedSummaries.count, privacy: .public) summary failures, listed \(report.earliestCreated ?? "none", privacy: .public) to \(report.latestCreated ?? "none", privacy: .public).")
                    noteStatuses[record.path] = report.status
                }
                if record.style == .summary, collection.dailyDestination == nil, !report.needsRestore {
                    await backfillTranscripts(record: record, client: client, collection: collection, connections: connections,
                                              canUseLibrary: canUseLibrary, canAppendNote: canAppendNote,
                                              expectedNoteContent: expectedNoteContent, applyInEditor: applyInEditor, didWrite: didWrite)
                }
            } catch {
                if let failure = error as? LibraryAIError {
                    Self.log.error("Note sync AI failure: \(failure.localizedDescription, privacy: .public)")
                } else {
                    Self.log.error("Note sync stopped while importing into a connected note (style \(record.style.rawValue, privacy: .public)): \(Self.errorKind(error), privacy: .public).")
                }
                if connections.record(for: record.path) == record { noteStatuses[record.path] = error.localizedDescription }
            }
        }
        syncingNotePath = nil
        // Explicit backfill belongs only to its destination; do not import other
        // collections or individual files as a side effect of this button.
        if onlyNotePath != nil { return }
        if !therapyFolder.isEmpty {
            do {
                let collection = TherapyNotesCollection(store: store, ledgerURL: therapyLedgerURL(store.root))
                let report = try await TherapyNotesSync(client: client, collection: collection, folderID: therapyFolder)
                    .run { canUseLibrary() && canAppendTherapy() && self.therapyFolderID == therapyFolder
                        && connections?.records.contains(where: \.usesTherapyLedger) != true }
                if canUseLibrary(), !report.written.isEmpty { didWrite(report.written) }
                if report.deferred { therapyStatus = "Therapy transcripts are waiting. Close Therapy Notes, then sync again." }
                else if !report.unavailableTranscripts.isEmpty { therapyStatus = report.status }
            } catch {
                therapyError = error.localizedDescription
            }
        }
        do {
            guard canUseLibrary() else { return }
            let report = try await sync.run(ledger: &ledger)
            // Nothing added or changed: the file already says it (2026-11-14: rewritten every 15 minutes).
            if ledger != loaded { try ledger.save(to: ledgerURL); ledgerSaves += 1 }
            self.ledger = ledger
            lastSync = Date()
            lastFinishedSync = lastSync
            UserDefaults.standard.set(lastSync, forKey: Self.lastSyncKey)
            lastError = therapyError
            if canUseLibrary(), !report.written.isEmpty { didWrite(report.written) }
        } catch {
            if ledger != loaded { try? ledger.save(to: ledgerURL); ledgerSaves += 1 }
            self.ledger = ledger
            lastError = [therapyError, error.localizedDescription].compactMap { $0 }.joined(separator: "\n")
        }
        #endif
    }

    /// Connections whose note is no longer at its path (`NoteConnections.Relocation`): followed
    /// to a unique move, or paused when trashed or gone, so the sync never stops on a missing
    /// note. Two observations must agree before anything is paused: the disk (now) and the last
    /// scan. A note the scan still lists, or one iCloud is still downloading, waits for the next
    /// sync; the returned paths are skipped this time.
    private func reconcile(_ connections: NoteConnections, store: LibraryStore, onlyNotePath: String?,
                           libraryPaths: (() -> (live: Set<String>, trash: Set<String>))?) -> Set<String> {
        var waiting = Set<String>()
        let candidates = connections.active.filter { onlyNotePath == nil || $0.path == onlyNotePath }
        let gone = candidates.filter { record in
            switch store.notePresence(record.path) {
            case .present: return false
            case .downloading: waiting.insert(record.path); return false
            case .absent: return true
            }
        }
        guard !gone.isEmpty else { return waiting }
        guard let paths = libraryPaths?(), !paths.live.isEmpty else {
            // No scan to agree with (the library is still opening): wait for one.
            waiting.formUnion(gone.map(\.path))
            return waiting
        }
        var moved = 0, trashed = 0, missing = 0, failed = 0
        for record in gone {
            guard !paths.live.contains(record.path) else { waiting.insert(record.path); continue }
            let relocation = NoteConnections.relocation(of: record.path, live: paths.live, trash: paths.trash,
                                                        connected: Set(connections.active.map(\.path)))
            do {
                let path = try connections.relocate(record, relocation)
                switch relocation {
                case .moved: moved += 1
                case .trashed: trashed += 1; noteStatuses[path] = Self.trashedConnectionStatus
                case .missing: missing += 1; noteStatuses[path] = Self.missingConnectionStatus
                }
                if path != record.path { noteStatuses[record.path] = nil }
            } catch {
                failed += 1
                waiting.insert(record.path)
                Self.log.error("Connected note check stopped: \(Self.errorKind(error), privacy: .public).")
            }
        }
        Self.log.notice("Connected notes not at their path: \(gone.count, privacy: .public); \(moved, privacy: .public) followed, \(trashed, privacy: .public) in Trash and paused, \(missing, privacy: .public) missing and paused, \(waiting.count, privacy: .public) waiting, \(failed, privacy: .public) failed.")
        return waiting
    }

    /// One pass of the full-transcript backfill for a Summary-style note (`TranscriptBackfill`), with
    /// the sync's guards; its outcome is the note's transcript status, apart from the sync status.
    private func backfillTranscripts(record: NoteConnection, client: GranolaClient, collection: TherapyNotesCollection,
                                     connections: NoteConnections, canUseLibrary: @escaping () -> Bool,
                                     canAppendNote: @escaping (String) -> Bool, expectedNoteContent: @escaping (String) -> String?,
                                     applyInEditor: @escaping (String, String, [(range: NSRange, replacement: String)]) -> Bool?,
                                     didWrite: @escaping ([URL]) -> Void) async {
        let unchanged = { canUseLibrary() && connections.record(for: record.path) == record }
        guard unchanged() else { return }
        do {
            let report = try await TranscriptBackfill(client: client, collection: collection, folderID: record.folderID,
                                                      otherSpeaker: otherSpeaker(for: record)).run(
                expectedContent: { expectedNoteContent(record.path) },
                applyInEditor: { applyInEditor(record.path, $0, $1) },
                didWrite: { didWrite([$0]) },
                canAppend: { unchanged() && canAppendNote(record.path) })
            if report.due > 0 || report.written > 0 {
                Self.log.notice("Transcript backfill: \(report.due, privacy: .public) due, \(report.written, privacy: .public) written, \(report.added, privacy: .public) with transcripts, \(report.unavailable, privacy: .public) unavailable, \(report.notInNote, privacy: .public) not in note, \(report.retrying, privacy: .public) to retry, deferred \(report.deferred, privacy: .public).")
            }
            guard unchanged() else { return }
            transcriptStatuses[record.path] = report.status
        } catch {
            Self.log.error("Transcript backfill stopped: \(Self.errorKind(error), privacy: .public).")
            guard unchanged() else { return }
            transcriptStatuses[record.path] = "Full transcripts: " + (error.localizedDescription)
        }
    }

    /// Queues a note-specific request behind an active sync. Returns the connection
    /// captured before waiting, or nil when the request was superseded or the
    /// connection changed meanwhile.
    private func waitForTurn(path: String, connections: NoteConnections, canUseLibrary: () -> Bool,
                             queuedStatus: String) async -> NoteConnection? {
        guard let requested = connections.record(for: path), connections.active.contains(requested) else { return nil }
        let requestID = UUID()
        pendingNoteRequests[path] = requestID
        defer { if pendingNoteRequests[path] == requestID { pendingNoteRequests[path] = nil } }
        if isSyncing { noteStatuses[path] = queuedStatus }
        while isSyncing {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return nil }
            guard canUseLibrary(), pendingNoteRequests[path] == requestID,
                  connections.record(for: path) == requested else { return nil }
        }
        guard pendingNoteRequests[path] == requestID, connections.record(for: path) == requested else { return nil }
        return requested
    }

    /// Adds pasted transcripts (meetings the API cannot list) to a connected note,
    /// in date order, using the note's import style. A paste is one session, or a
    /// batch with one `## yyyy-MM-dd Title` line per session. Logs outcomes only.
    func importTranscript(into store: LibraryStore, connections: NoteConnections, path: String,
                          title: String, date: Date, sourceURL: String?, transcript text: String,
                          journalPath: String? = nil,
                          dailyJournalPath: ((Date) throws -> String)? = nil,
                          summaryRequest: @escaping () -> AIRequest?,
                          canUseLibrary: @escaping () -> Bool,
                          canAppendNote: @escaping (String) -> Bool,
                          expectedNoteContent: @escaping (String) -> String?,
                          didWriteContent: @escaping (String, String) -> Void = { _, _ in },
                          didWrite: @escaping ([URL]) -> Void) async {
        #if os(macOS)
        guard let active = connections.record(for: path), connections.active.contains(active) else { return }
        let paste = TherapyNotesCollection.pastedSessions(text, title: title, date: date, sourceURL: sourceURL)
        let sessions = paste.sessions.map { ($0, TherapyNotesCollection.parseTranscript($0.text)) }
            .filter { !TherapyNotesCollection.transcriptParagraphs($0.1).isEmpty }
        guard !sessions.isEmpty else {
            noteStatuses[path] = "Nothing to add: the pasted transcript is empty."
            Self.log.notice("Transcript import skipped: empty.")
            return
        }
        guard let record = await waitForTurn(path: path, connections: connections, canUseLibrary: canUseLibrary,
                queuedStatus: "Import queued. Waiting for the current sync to finish…"),
              !isSyncing, canUseLibrary() else { return }
        isSyncing = true
        syncingNotePath = path
        defer { isSyncing = false; syncingNotePath = nil }
        let isCurrent = { canUseLibrary() && connections.record(for: path) == record && canAppendNote(path) }
        var collection = TherapyNotesCollection(store: store,
            ledgerURL: record.usesTherapyLedger ? therapyLedgerURL(store.root) : connections.ledgerURL(for: record))
        collection.destination = path
        collection.didWriteContent = { didWriteContent(path, $0) }
        collection.adoptsExisting = true
        if let dailyJournalPath, path == journalPath {
            collection.dailyDestination = dailyJournalPath
            collection.dailyExpectedContent = expectedNoteContent
            collection.canAppendDaily = canAppendNote
            collection.didWriteDailyContent = didWriteContent
        }
        collection.includesSourceLink = record.style.includesSourceLink
        collection.foldsTranscripts = record.style == .summary
        collection.otherSpeaker = otherSpeaker(for: record)
        var added: [String] = []
        var skipped = 0
        var failedSummaries: [String] = []
        func progress(_ index: Int, _ stage: String) {
            guard connections.record(for: path) == record else { return }
            noteStatuses[path] = paste.isBatch ? "Session \(index + 1) of \(sessions.count) · " + stage : stage
        }
        do {
            for (index, (session, entries)) in sessions.enumerated() {
                let day = GranolaSync.day(session.date, .current)
                let id = TherapyNotesCollection.manualID(date: session.date, sourceURL: session.sourceURL, transcript: session.text)
                if try collection.contains(meetingID: id, sourceURL: session.sourceURL) { skipped += 1; continue }
                var summary: String?
                if record.style.usesClaude {
                    progress(index, "Summarizing pasted transcript with Claude…")
                    let context = GranolaImportContext(request: summaryRequest, isCurrent: {
                        let current = isCurrent()
                        if !current { Self.log.notice("Transcript import summary cancelled.") }
                        return current
                    })
                    do {
                        summary = try await context.summarize(title: session.title, transcript: entries, style: record.style) { phase in
                            progress(index, "Summarizing pasted transcript with Claude · " + phase)
                        }
                    } catch LibraryAIError.invalidResponse where paste.isBatch {
                        failedSummaries.append(day)
                        continue
                    } catch LibraryAIError.ungrounded where paste.isBatch {
                        failedSummaries.append(day)
                        continue
                    }
                }
                guard isCurrent() else { throw CancellationError() }
                progress(index, "Adding to this note…")
                if try collection.insert(manualID: id, title: session.title, date: session.date, sourceURL: session.sourceURL,
                        transcript: entries, summary: summary, expectedContent: expectedNoteContent(path),
                        didWrite: { didWrite([$0]) }) != nil {
                    added.append("\(day) · \(session.title)")
                } else {
                    skipped += 1
                }
            }
            Self.log.notice("Transcript import finished: \(sessions.count, privacy: .public) sessions, style \(record.style.rawValue, privacy: .public), \(added.count, privacy: .public) added, \(skipped, privacy: .public) skipped, \(failedSummaries.count, privacy: .public) summary failures.")
            guard connections.record(for: path) == record else { return }
            if paste.isBatch {
                var status = "Added \(added.count) session\(added.count == 1 ? "" : "s") · \(skipped) skipped as already in this note"
                if !failedSummaries.isEmpty {
                    status += "\nCould not summarize: " + failedSummaries.joined(separator: ", ") + ". Import the same paste again to retry them."
                }
                noteStatuses[path] = status
            } else {
                noteStatuses[path] = added.first.map { "Added " + $0 } ?? "Already in this note."
            }
        } catch {
            Self.log.error("Transcript import stopped: \(String(describing: type(of: error)), privacy: .public), code \((error as NSError).code, privacy: .public), \(added.count, privacy: .public) added first.")
            guard connections.record(for: path) == record else { return }
            let reason = error is CancellationError
                ? "Import cancelled: the note changed or has unsaved edits." : error.localizedDescription
            noteStatuses[path] = paste.isBatch ? reason + "\nAdded \(added.count) session\(added.count == 1 ? "" : "s") before stopping." : reason
        }
        #endif
    }

    /// A voice memo into the journal, the way a Granola recording in the Journal folder arrives:
    /// Claude writes the transcript as today's entry in the writer's words (`.journal` style),
    /// the transcript folded under it, placed by day like every other session. Needs no Granola
    /// connection: a ledger of its own (`voice-memos.json` beside the therapy ledger) keeps a
    /// memo from going in twice. Returns the line the sheet shows. Logs outcomes only.
    func importVoiceMemo(into store: LibraryStore, journalPath path: String, date: Date, transcript text: String,
                         summaryRequest: @escaping () -> AIRequest?, canUseLibrary: @escaping () -> Bool,
                         canAppendNote: @escaping (String) -> Bool, expectedNoteContent: @escaping (String) -> String?,
                         didWriteContent: @escaping (String, String) -> Void = { _, _ in },
                         didWrite: @escaping ([URL]) -> Void, progress: @escaping (String) -> Void = { _ in }) async throws -> String {
        let entries = TherapyNotesCollection.parseTranscript(text)
        guard !TherapyNotesCollection.transcriptParagraphs(entries).isEmpty else { throw VoiceMemoError.nothingHeard }
        guard !isSyncing, canUseLibrary() else { throw CancellationError() }
        isSyncing = true
        syncingNotePath = path
        defer { isSyncing = false; syncingNotePath = nil }
        let isCurrent = { canUseLibrary() && canAppendNote(path) }
        var collection = TherapyNotesCollection(store: store, ledgerURL: Self.voiceLedgerURL(store.root))
        collection.destination = path
        collection.didWriteContent = { didWriteContent(path, $0) }
        collection.adoptsExisting = true
        collection.dailyNote = true
        collection.includesSourceLink = false
        collection.foldsTranscripts = true
        let title = Self.voiceMemoTitle(date)
        let id = TherapyNotesCollection.manualID(date: date, sourceURL: nil, transcript: "voice:" + text)
        if try collection.contains(meetingID: id, sourceURL: nil) { return "Already in your journal." }
        func report(_ status: String) { noteStatuses[path] = status; progress(status) }
        report("Writing your entry with Claude…")
        let context = GranolaImportContext(request: summaryRequest, isCurrent: isCurrent)
        let entry = try await context.summarize(title: title, transcript: entries, style: .journal) { phase in report("Writing your entry with Claude · " + phase) }
        guard isCurrent() else { throw CancellationError() }
        report("Adding to your journal…")
        let day = GranolaSync.day(date, .current)
        guard try collection.insert(manualID: id, title: title, date: date, sourceURL: nil, transcript: entries, summary: entry,
                                    expectedContent: expectedNoteContent(path), didWrite: { didWrite([$0]) }) != nil else {
            return "Already in your journal."
        }
        Self.log.notice("Voice memo added to the journal: \(entries.count, privacy: .public) turns, \(entry.count, privacy: .public) characters.")
        return "Added to your journal under \(day)."
    }

    /// "Voice memo · 1:52 PM": the entry's `###` title.
    static func voiceMemoTitle(_ date: Date, calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = calendar.locale ?? .current
        f.setLocalizedDateFormatFromTemplate("jmm")
        return "Voice memo · " + f.string(from: date)
    }

    /// The voice memos' ledger (ids only), beside the therapy ledger.
    static func voiceLedgerURL(_ library: URL) -> URL {
        TherapyNotesCollection.ledgerURL(for: library).deletingLastPathComponent().appendingPathComponent("voice-memos-\(LibraryLocation.storageKey(for: library)).json")
    }

    /// One-time reorder of a connected note's date sections (never the journal's). Waits its
    /// turn like backfill and import; refuses unsaved or changed notes. Logs outcomes only.
    func reorderNote(into store: LibraryStore, connections: NoteConnections?, path: String, newestFirst: Bool,
                     journalPath: String? = nil,
                     canUseLibrary: @escaping () -> Bool,
                     canAppendNote: @escaping (String) -> Bool,
                     expectedNoteContent: @escaping (String) -> String?,
                     didWriteContent: @escaping (String, String) -> Void = { _, _ in },
                     didWrite: @escaping ([URL]) -> Void) async {
        guard path != journalPath else { return }
        let direction = newestFirst ? "newest first" : "oldest first"
        await rewriteNote(into: store, connections: connections, path: path, action: "Reorder",
                          canUseLibrary: canUseLibrary, canAppendNote: canAppendNote,
                          didWriteContent: didWriteContent) { collection, connected in
            let outcome = try collection.reorder(newestFirst: newestFirst, expectedContent: expectedNoteContent(path),
                                                 checksLedger: connected, didWrite: { didWrite([$0]) })
            Self.log.notice("Note reorder finished: \(outcome == .unchanged ? 0 : 1, privacy: .public) written, sorted \(outcome == .sorted, privacy: .public), newest first \(newestFirst, privacy: .public), connected \(connected, privacy: .public).")
            switch outcome {
            case .sorted: return "Sections are now \(direction)."
            case .tidied: return "Tidied spacing."
            case .unchanged: return "Already \(direction)."
            }
        }
    }

    /// A connected note’s one-time reorder waits its turn,
    /// refuses unsaved edits, then runs `rewrite` (given the collection and whether the
    /// note is connected, i.e. has a ledger to check) and shows its status.
    private func rewriteNote(into store: LibraryStore, connections: NoteConnections?, path: String,
                             action: String, canUseLibrary: @escaping () -> Bool,
                             canAppendNote: @escaping (String) -> Bool,
                             didWriteContent: @escaping (String, String) -> Void,
                             rewrite: (TherapyNotesCollection, Bool) throws -> String) async {
        #if os(macOS)
        guard let connections, let active = connections.record(for: path), connections.active.contains(active),
              let record = await waitForTurn(path: path, connections: connections, canUseLibrary: canUseLibrary,
                  queuedStatus: "\(action) queued. Waiting for the current sync to finish…") else { return }
        guard !isSyncing, canUseLibrary() else { return }
        // The connection is what it was when the rewrite started.
        let unchanged = { connections.record(for: path) == record }
        guard canAppendNote(path) else {
            noteStatuses[path] = "\(action) cancelled: the note has unsaved edits."
            Self.log.notice("Note \(action, privacy: .public) skipped: unsaved edits.")
            return
        }
        isSyncing = true
        syncingNotePath = path
        defer { isSyncing = false; syncingNotePath = nil }
        let ledgerURL = record.usesTherapyLedger ? therapyLedgerURL(store.root) : connections.ledgerURL(for: record)
        var collection = TherapyNotesCollection(store: store, ledgerURL: ledgerURL)
        collection.destination = path
        collection.didWriteContent = { didWriteContent(path, $0) }
        collection.adoptsExisting = true
        do {
            let status = try rewrite(collection, true)
            guard unchanged() else { return }
            noteStatuses[path] = status
        } catch {
            Self.log.error("Note \(action, privacy: .public) stopped: \(String(describing: type(of: error)), privacy: .public), code \((error as NSError).code, privacy: .public).")
            guard unchanged() else { return }
            noteStatuses[path] = error.localizedDescription
        }
        #endif
    }

    /// The periodic sync is scheduled, and its slack (tests).
    var isTimerScheduled: Bool { timer?.isValid == true }
    var timerTolerance: TimeInterval? { timer?.tolerance }
    func stopTimer() { timer?.invalidate(); timer = nil }

    /// Every `AppSettings.granolaSyncInterval` while the app runs, locked or not (Mac).
    func startTimer(_ tick: @escaping @MainActor () -> Void) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: AppSettings.granolaSyncInterval, repeats: true) { _ in
            MainActor.assumeIsolated { tick() }
        }
        // A minute's slack lets the system group the wake-up with others.
        timer?.tolerance = 60
    }
}
