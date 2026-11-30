import Foundation
import Observation
import OSLog

/// Claude's margin notes: one structured request per note on the reading model, saved beside
/// the Library AI index (`MarginNotesState`), re-requested only when the note's paragraphs, the
/// reading model or the persona change (the fingerprint). The open note is read when it opens
/// and after saves (debounced); after each analysis run the other notes are swept, one request
/// at a time at utility priority. Owned by `LibraryAIController`, which cancels it on a library
/// change, lock, Library AI off or paused, and a new reading model or persona. The same on iOS,
/// where the open note is asked about only while its notes can be seen (`wanted`: the margin
/// column can show, or the Claude sheet lists them) and no sweep runs (Library AI's analysis runs
/// on the Mac). Logs counts, codes and durations only.
@MainActor
@Observable
final class MarginNotesController {
    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "ai-margins")

    /// What the request says about the library around a note (summaries and names only).
    struct Context: Equatable {
        var folder: String?
        var related: [String] = []
        var themes: [String] = []
    }

    /// Each note's comments by path: read from disk when the note opens, replaced by each reply.
    /// Shown ones come from `visibleComments` (the owner may hide a comment: `hides`).
    private(set) var comments: [String: [MarginComment]] = [:]
    /// Comments the owner hid (per library; nil before a library is loaded).
    private(set) var hides: MarginNoteHides?
    /// A request is in flight.
    private(set) var isWorking = false
    /// The last request's failure (`LibraryAIError.code`), nil after a success.
    private(set) var errorCode: String?
    /// `comments[path]` changed (the model shows the open note's).
    @ObservationIgnored var onChange: ((String) -> Void)?
    /// The library around a note (`AppModel`); empty until set.
    @ObservationIgnored var context: (String) -> Context = { _ in Context() }
    /// A note Claude wrote (`NoteProvenance`): no request, and saved comments are not shown.
    @ObservationIgnored var excluded: (String) -> Bool = { _ in false }
    /// Whether the open note at a path may be asked about now. The Mac: always. iOS: only while its
    /// notes can be seen (`AppModel.marginNotesWanted`); `wantedChanged` asks once they can.
    @ObservationIgnored var wanted: (String) -> Bool = { _ in true }

    @ObservationIgnored private var directory: URL?
    @ObservationIgnored private var requestProvider: (AIModelRole) -> AIStructuredRequest? = { _ in nil }
    @ObservationIgnored private var persona: () -> AIPersona = { .default }
    @ObservationIgnored private var model: () -> String = { AIModels.standard.reading }
    @ObservationIgnored private var allowed: () -> Bool = { false }
    @ObservationIgnored private let delay: Duration
    @ObservationIgnored private let now: () -> Date
    /// The note in the editor and its last saved text (asked again after a persona or model change).
    @ObservationIgnored private var open: (path: String, text: String)?
    @ObservationIgnored private var openGeneration = 0
    @ObservationIgnored private var sweepGeneration = 0
    @ObservationIgnored private var pending: Task<Void, Never>?
    /// The open note's request is waiting or in flight (`wantedChanged` leaves it be).
    @ObservationIgnored private var openBusy = false
    @ObservationIgnored private var sweeping: Task<Void, Never>?
    @ObservationIgnored private var inFlight = 0 { didSet { isWorking = inFlight > 0 } }
    /// The saved fingerprint per path (absent: nothing saved); paths already read from disk.
    @ObservationIgnored private var fingerprints: [String: String] = [:]
    @ObservationIgnored private var loaded: Set<String> = []
    /// A quick in-memory key of (text, model, persona) found fresh, so a sweep after every
    /// analysis run does not split and hash every unchanged note again.
    @ObservationIgnored private var freshKeys: [String: Int] = [:]
    /// Every saved state read in one background pass when a library loads (`preload`); once it
    /// has finished, a note with no file there has nothing saved (no read per note).
    @ObservationIgnored private var preloading: Task<Void, Never>?
    @ObservationIgnored private var preloaded = false
    @ObservationIgnored private var preloadGeneration = 0
    /// Every note is owed a look (a library loaded, the persona, model or switch changed, a sweep
    /// stopped early) until a sweep of all of them finishes; otherwise `LibraryAIController`
    /// sweeps only the notes that changed.
    @ObservationIgnored private(set) var owesFullSweep = true
    /// Notes a sweep looked at (tests count them).
    @ObservationIgnored private(set) var sweepVisits = 0
    /// The note in the editor (left to its own requests by a sweep).
    var openPath: String? { open?.path }

    init(delay: Duration = .seconds(3), now: @escaping () -> Date = Date.init) {
        self.delay = delay
        self.now = now
    }

    /// The transport per role, the persona, the reading model's name and whether requests may
    /// run now (Library AI on, not paused, background work allowed).
    func configure(requestProvider: @escaping (AIModelRole) -> AIStructuredRequest?, persona: @escaping () -> AIPersona,
                   model: @escaping () -> String, allowed: @escaping () -> Bool) {
        self.requestProvider = requestProvider
        self.persona = persona
        self.model = model
        self.allowed = allowed
    }

    /// A new library (`Intelligence/<key>/margins`, or nil): cancels, forgets every note.
    func load(directory: URL?) {
        cancel()
        self.directory = directory
        hides = directory.map { MarginNoteHides(url: MarginNoteHides.url(besideMargins: $0)) }
        open = nil
        comments = [:]
        fingerprints = [:]
        loaded = []
        freshKeys = [:]
        errorCode = nil
        owesFullSweep = true
        preload()
    }

    /// Reads every saved state in `directory` off the main actor and keeps those of notes not
    /// read since (a note opened meanwhile was read on its own).
    private func preload() {
        preloadGeneration += 1
        preloaded = false
        preloading = nil
        guard let directory else { return }
        let token = preloadGeneration
        preloading = Task { [weak self] in
            let states = await Task.detached(priority: .utility) { () -> [MarginNotesState] in
                let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
                let decoder = JSONDecoder()
                return files.compactMap { file -> MarginNotesState? in
                    guard file.pathExtension == "json", let data = try? MaterializedFile.read(file),
                          let state = try? decoder.decode(MarginNotesState.self, from: data), state.schema == MarginNotesState.currentSchema,
                          MarginNotesState.url(for: state.path, in: directory).lastPathComponent == file.lastPathComponent else { return nil }
                    return state
                }
            }.value
            guard let self, self.preloadGeneration == token else { return }
            var comments = self.comments
            for state in states where !self.loaded.contains(state.path) {
                self.loaded.insert(state.path)
                self.fingerprints[state.path] = state.fingerprint
                comments[state.path] = state.comments
            }
            if comments != self.comments { self.comments = comments }
            self.preloaded = true
            self.preloading = nil
        }
    }

    /// Waits for the background read of the saved states (tests).
    func finishPreload() async { await preloading?.value }

    /// Stops every request (the shown comments stay).
    func cancel() {
        openGeneration += 1
        sweepGeneration += 1
        pending?.cancel()
        pending = nil
        openBusy = false
        if sweeping != nil { owesFullSweep = true }
        sweeping?.cancel()
        sweeping = nil
    }

    /// The persona, the reading model or Library AI's switch changed: cancel, show the open
    /// note's comments again and ask for them once its fingerprint no longer matches.
    func settingsChanged() {
        cancel()
        owesFullSweep = true
        guard let open else { return }
        onChange?(open.path)
        schedule(path: open.path, text: open.text)
    }

    /// The note at `path` opened with its saved `text`: its saved comments now, a request
    /// `delay` later when they are stale.
    func noteOpened(path: String, text: String) {
        open = (path, text)
        loadIfNeeded(path)
        onChange?(path)
        schedule(path: path, text: text)
    }

    /// The open note was saved (or reloaded) with `text`: a request `delay` after the last save,
    /// when the paragraphs changed. A newer save cancels a request still waiting or in flight.
    func noteSaved(path: String, text: String) {
        if open?.path != path { loadIfNeeded(path) }
        open = (path, text)
        schedule(path: path, text: text)
    }

    /// The open note's notes became visible (iOS: the pane grew wide enough for the column, or the
    /// Claude sheet opened on them): asked about `delay` later when stale, unless a request for
    /// it is already waiting or in flight.
    func wantedChanged() {
        guard let open, !openBusy, wanted(open.path) else { return }
        schedule(path: open.path, text: open.text)
    }

    /// The comments to show for `path`: the saved ones minus those the owner hid.
    func visibleComments(_ path: String) -> [MarginComment] {
        guard !excluded(path) else { return [] }
        let all = comments[path] ?? []
        return hides?.visible(all) ?? all
    }

    /// The comments on `path` the owner hid (Note Settings offers to show them again).
    func hiddenComments(_ path: String) -> [MarginComment] { excluded(path) ? [] : hides?.hidden(in: comments[path] ?? []) ?? [] }

    /// Hides one comment for good (the × on a margin box); the note's boxes update at once.
    func hide(paragraphID: String, text: String, path: String) throws {
        try hides?.hide(paragraphID: paragraphID, text: text)
        onChange?(path)
    }

    /// Shows every hidden comment on `path` again.
    func restoreHidden(path: String) throws {
        try hides?.unhide(hiddenComments(path))
        onChange?(path)
    }

    /// Whether `text` is already commented at the current model and persona (no request needed).
    func isFresh(path: String, text: String) -> Bool {
        let key = quickKey(text)
        if freshKeys[path] == key { return true }
        loadIfNeeded(path)
        guard fingerprints[path] == fingerprint(MarginParagraphs.split(text, path: path)) else { return false }
        freshKeys[path] = key
        return true
    }

    private func quickKey(_ text: String) -> Int {
        var hasher = Hasher()
        hasher.combine(text)
        hasher.combine(model())
        hasher.combine(persona().effectiveText)
        return hasher.finalize()
    }

    private func fingerprint(_ paragraphs: [MarginParagraph]) -> String {
        MarginNotesState.fingerprint(paragraphIDs: paragraphs.map(\.id), model: model(), personaHash: persona().hash)
    }

    private func loadIfNeeded(_ path: String) {
        guard let directory, loaded.insert(path).inserted, !preloaded else { return }
        guard let state = MarginNotesState.load(MarginNotesState.url(for: path, in: directory), path: path) else { return }
        fingerprints[path] = state.fingerprint
        comments[path] = state.comments
    }

    private func schedule(path: String, text: String) {
        openGeneration += 1
        pending?.cancel()
        pending = nil
        openBusy = false
        guard directory != nil, allowed(), !excluded(path), wanted(path) else { return }
        let token = openGeneration
        let delay = delay
        openBusy = true
        pending = Task { [weak self] in
            defer { if let self, self.openGeneration == token { self.openBusy = false } }
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled, self.openGeneration == token, self.allowed(), !self.excluded(path),
                  self.wanted(path), !self.isFresh(path: path, text: text) else { return }
            await self.request(path: path, text: text, lane: "open") { [weak self] in
                guard let self else { return false }
                return self.openGeneration == token && self.allowed()
            }
        }
    }

    /// After an analysis pass: every note in `notes` (most recent first) that is stale, one
    /// request at a time at utility priority; the open note is left to its own requests. A
    /// sweep already running carries on (false: this one did not start); a failed request ends
    /// the sweep and leaves a full sweep owed. `full`: `notes` is every note.
    @discardableResult
    func sweep(_ notes: [(path: String, text: String)], full: Bool = true) -> Bool {
        guard sweeping == nil, directory != nil, allowed() else { return false }
        let token = sweepGeneration
        let preload = preloading
        sweeping = Task(priority: .utility) { [weak self] in
            await preload?.value
            var requested = 0
            var finished = true
            for note in notes {
                await Task.yield()
                guard let self, !Task.isCancelled, self.sweepGeneration == token, self.allowed() else { finished = false; break }
                self.sweepVisits += 1
                guard note.path != self.open?.path, !self.excluded(note.path), !self.isFresh(path: note.path, text: note.text) else { continue }
                requested += 1
                let ok = await self.request(path: note.path, text: note.text, lane: "sweep") { [weak self] in
                    guard let self else { return false }
                    return self.sweepGeneration == token && self.allowed()
                }
                if !ok { finished = false; break }
            }
            guard let self, self.sweepGeneration == token else { return }
            self.sweeping = nil
            if !finished { self.owesFullSweep = true } else if full { self.owesFullSweep = false }
            if requested > 0 { Self.log.notice("Margin notes sweep finished: \(requested, privacy: .public) notes requested.") }
        }
        return true
    }

    /// Waits for the running sweep (tests).
    func finishSweep() async { await sweeping?.value }
    /// Waits for the open note's request (tests).
    func finishPending() async { await pending?.value }

    /// One request for the note at `path`; the reply is saved and shown only while `isCurrent`.
    /// A reply that is not the JSON shape is retried once. True when the note is now commented.
    @discardableResult
    private func request(path: String, text: String, lane: String, isCurrent: @escaping () -> Bool) async -> Bool {
        guard let directory, isCurrent() else { return false }
        let paragraphs = MarginParagraphs.split(text, path: path)
        let fingerprint = fingerprint(paragraphs)
        let url = MarginNotesState.url(for: path, in: directory)
        func publish(_ next: [MarginComment]) throws {
            try MarginNotesState(path: path, fingerprint: fingerprint, comments: next, updated: now()).save(url)
            fingerprints[path] = fingerprint
            freshKeys[path] = quickKey(text)
            loaded.insert(path)
            comments[path] = next
            onChange?(path)
        }
        guard !paragraphs.isEmpty else {
            // Nothing to comment on: remembered without a request.
            try? publish([])
            return true
        }
        guard let send = requestProvider(.reading) else {
            errorCode = LibraryAIError.noKey.code
            return false
        }
        let context = context(path)
        let input = MarginNotesEngine.input(paragraphs: paragraphs, folder: context.folder, related: context.related, themes: context.themes)
        let sent = Array(paragraphs.prefix(input.paragraphs))
        let system = MarginNotesEngine.system(persona: persona())
        let schema = MarginNotesEngine.schema
        let started = ContinuousClock.now
        inFlight += 1
        defer { inFlight -= 1 }
        do {
            var next: [MarginComment]
            do {
                next = try MarginNotesEngine.parse(try await send(system, input.text, schema), paragraphs: sent)
            } catch let error as LibraryAIError where error.isUnusableReply {
                guard isCurrent(), !Task.isCancelled else { return false }
                Self.log.error("Margin notes reply unusable (\(error.code, privacy: .public)); retrying once.")
                next = try MarginNotesEngine.parse(try await send(system, input.text + LibraryAIEngine.correction, schema), paragraphs: sent)
            }
            guard isCurrent(), !Task.isCancelled else { return false }
            try publish(next)
            errorCode = nil
            let ms = Int((ContinuousClock.now - started) / .milliseconds(1))
            Self.log.notice("Margin notes (\(lane, privacy: .public)): \(next.count, privacy: .public) comments on \(sent.count, privacy: .public) of \(paragraphs.count, privacy: .public) paragraphs, partial=\(input.partial, privacy: .public), \(ms, privacy: .public) ms.")
            return true
        } catch is CancellationError {
            return false
        } catch {
            guard isCurrent(), !Task.isCancelled else { return false }
            let code = (error as? LibraryAIError)?.code ?? "connection or storage"
            errorCode = code
            Self.log.error("Margin notes (\(lane, privacy: .public)) stopped: \(code, privacy: .public).")
            return false
        }
    }
}
