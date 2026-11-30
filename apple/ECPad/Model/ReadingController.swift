import Foundation
import Observation
import OSLog

/// Claude's reading of the open note (Mac): one structured request on the reading model, saved
/// beside the Library AI index (`ReadingState`) and asked again only when the note's text, its
/// candidates' texts, the reading model or the persona change (the fingerprint). A saved reading
/// shows at once; a stale one stays (at full ink, a spinner beside it) until the new one arrives.
/// Requests wait `delay` after the note opens and `saveDelay` after the last save (a newer save
/// cancels the wait, so the reading sits still while the writer writes) and run only while the Claude
/// tab shows (`setShown`), so opening notes with the panel elsewhere reads no credentials and
/// sends nothing. Needs a Claude key only (Library AI need not be on); owned by
/// `LibraryAIController`, which cancels it on a library change, lock, Library AI switched, and a
/// new reading model or persona. Logs counts and durations only (category `reading`).
@MainActor
@Observable
final class ReadingController {
    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "reading")

    /// What the request reads: the note's title and text (without transcripts) and its candidates.
    struct Context: Equatable {
        var title: String
        var text: String
        var candidates: [ReadingCandidate] = []
    }

    /// The note the reading is about (the open note once it opened).
    private(set) var path: String?
    /// Its reading: saved, or the last reply; nil before one exists.
    private(set) var reading: ClaudeReading?
    /// The shown reading was made from older text; the new one is on its way.
    private(set) var isStale = false
    /// A request is in flight.
    private(set) var isWorking = false
    /// The last request could not start for want of a Claude key (set only when one is attempted).
    private(set) var needsKey = false
    /// Why the last request failed (a fixed message, never provider text); nil after a success.
    private(set) var error: String?

    /// The note around `path` with `text` (`AppModel`: title, transcripts removed, candidates).
    @ObservationIgnored var context: (_ path: String, _ text: String) -> Context = { path, text in
        Context(title: (path as NSString).lastPathComponent, text: text)
    }
    /// A candidate's whole text, read through the store, to verify a quote (nil: unreadable).
    @ObservationIgnored var noteText: (String) -> String? = { _ in nil }
    /// A note Claude wrote (`NoteProvenance`): not read, no reading shown (the tab offers to mark it as the owner's).
    @ObservationIgnored var excluded: (String) -> Bool = { _ in false }

    @ObservationIgnored private var directory: URL?
    @ObservationIgnored private var requestProvider: (AIModelRole) -> AIStructuredRequest? = { _ in nil }
    @ObservationIgnored private var persona: () -> AIPersona = { .default }
    @ObservationIgnored private var model: () -> String = { AIModels.standard.reading }
    @ObservationIgnored private var allowed: () -> Bool = { false }
    @ObservationIgnored private let delay: Duration
    @ObservationIgnored private let saveDelay: Duration
    /// The wait after a save (tests check the app's).
    var saveDelayForTests: Duration { saveDelay }
    @ObservationIgnored private let now: () -> Date
    /// The open note and its last saved text.
    @ObservationIgnored private var open: (path: String, text: String)?
    /// The fingerprint of `reading` (nil: none saved for `path`).
    @ObservationIgnored private var fingerprint: String?
    @ObservationIgnored private var shown = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var pending: Task<Void, Never>?

    init(delay: Duration = .seconds(3), saveDelay: Duration = .seconds(20), now: @escaping () -> Date = Date.init) {
        self.delay = delay
        self.saveDelay = saveDelay
        self.now = now
    }

    /// The transport per role, the persona, the reading model's name and whether requests may
    /// run now (unlocked, with a library).
    func configure(requestProvider: @escaping (AIModelRole) -> AIStructuredRequest?, persona: @escaping () -> AIPersona,
                   model: @escaping () -> String, allowed: @escaping () -> Bool) {
        self.requestProvider = requestProvider
        self.persona = persona
        self.model = model
        self.allowed = allowed
    }

    /// A new library (`Intelligence/<key>/reading`, or nil): cancels and forgets the note.
    func load(directory: URL?) {
        cancel()
        self.directory = directory
        open = nil
        path = nil
        reading = nil
        fingerprint = nil
        isStale = false
        needsKey = false
        error = nil
    }

    /// Stops the request waiting or in flight (the shown reading stays).
    func cancel() {
        generation += 1
        pending?.cancel()
        pending = nil
        isWorking = false
        isStale = false
    }

    /// The persona, the reading model or Library AI's switch changed: cancel, then read the open
    /// note again once its fingerprint no longer matches.
    func settingsChanged() {
        cancel()
        guard let open else { return }
        schedule(path: open.path, text: open.text, after: delay)
    }

    /// The note at `path` opened with its saved `text`: its saved reading now, a request `delay`
    /// later when it is stale.
    func noteOpened(path: String, text: String) {
        show(path)
        open = (path, text)
        schedule(path: path, text: text, after: delay)
    }

    /// The open note was saved (or reloaded) with `text`: a request `saveDelay` after the last
    /// save, when the text changed. A newer save cancels a request still waiting or in flight.
    func noteSaved(path: String, text: String) {
        show(path)
        open = (path, text)
        schedule(path: path, text: text, after: saveDelay)
    }

    /// No note is open.
    func noteClosed() {
        cancel()
        open = nil
        path = nil
        reading = nil
        fingerprint = nil
        needsKey = false
        error = nil
    }

    /// The Claude tab appeared or went away. Shown, the open note is read at once when stale.
    func setShown(_ shown: Bool) {
        guard shown != self.shown else { return }
        self.shown = shown
        guard shown, let open else { return }
        schedule(path: open.path, text: open.text, after: .zero)
    }

    /// Try Again after a failure: the open note is read again now (its fingerprint was not kept,
    /// so the request is sent).
    func readAgain() {
        guard let open else { return }
        schedule(path: open.path, text: open.text, after: .zero)
    }

    /// The reading for `path`, when it is the note the controller is about.
    func reading(for path: String) -> ClaudeReading? { self.path == path && !excluded(path) ? reading : nil }

    /// Claude wrote the note at `path`: the tab shows why it is not read.
    func isExcluded(_ path: String) -> Bool { excluded(path) }

    /// Waits for the request waiting or in flight (tests).
    func finishPending() async { await pending?.value }

    /// Switches to `path`, showing its saved reading.
    private func show(_ path: String) {
        guard self.path != path else { return }
        cancel()
        self.path = path
        error = nil
        let state = directory.flatMap { ReadingState.load(ReadingState.url(for: path, in: $0), path: path) }
        reading = state?.reading
        fingerprint = state?.fingerprint
    }

    private func schedule(path: String, text: String, after delay: Duration) {
        generation += 1
        pending?.cancel()
        pending = nil
        isWorking = false
        guard directory != nil, shown, allowed(), !excluded(path) else { return }
        let token = generation
        pending = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard let self, !Task.isCancelled, self.isCurrent(token), self.shown, self.path == path, !self.excluded(path) else { return }
            await self.request(path: path, text: text, token: token)
        }
    }

    private func isCurrent(_ token: Int) -> Bool { generation == token && allowed() }

    /// One request for the note at `path` unless its reading is fresh; the reply is saved and
    /// shown only while `token` is current. A reply that is not the JSON shape is retried once.
    private func request(path: String, text: String, token: Int) async {
        guard let directory else { return }
        let context = context(path, text)
        let fingerprint = ReadingState.fingerprint(text: context.text, candidates: context.candidates,
                                                   model: model(), personaHash: persona().hash)
        guard fingerprint != self.fingerprint else {
            isStale = false
            return
        }
        guard !context.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            // Nothing to read: no request, nothing shown.
            reading = nil
            self.fingerprint = nil
            return
        }
        guard let send = requestProvider(.reading) else {
            needsKey = true
            return
        }
        needsKey = false
        error = nil
        isStale = reading != nil
        isWorking = true
        let input = ReadingEngine.input(title: context.title, text: context.text, candidates: context.candidates)
        let system = ReadingEngine.system(persona: persona())
        let schema = ReadingEngine.schema
        let candidates = context.candidates
        let noteText = noteText
        let started = ContinuousClock.now
        do {
            var next: ClaudeReading
            do {
                next = try ReadingEngine.parse(try await send(system, input, schema), candidates: candidates, noteText: noteText)
            } catch let error as LibraryAIError where error.isUnusableReply {
                guard isCurrent(token), !Task.isCancelled else { return }
                Self.log.error("Reading reply unusable (\(error.code, privacy: .public)); retrying once.")
                next = try ReadingEngine.parse(try await send(system, input + LibraryAIEngine.correction, schema),
                                               candidates: candidates, noteText: noteText)
            }
            guard isCurrent(token), !Task.isCancelled, self.path == path else { return }
            try ReadingState(path: path, fingerprint: fingerprint, reading: next, updated: now())
                .save(ReadingState.url(for: path, in: directory))
            reading = next
            self.fingerprint = fingerprint
            isStale = false
            isWorking = false
            let ms = Int((ContinuousClock.now - started) / .milliseconds(1))
            Self.log.notice("Reading: \(next.reflection.count, privacy: .public) characters, \(next.questions.count, privacy: .public) questions, \(next.connections.count, privacy: .public) of \(candidates.count, privacy: .public) candidates connected, \(ms, privacy: .public) ms.")
        } catch is CancellationError {
            return
        } catch {
            guard isCurrent(token), !Task.isCancelled else { return }
            isStale = false
            isWorking = false
            let problem = error as? LibraryAIError
            self.error = problem.map { $0.isUnusableReply ? "Claude's reading could not be used. It is tried again after your next edit." : $0.localizedDescription }
                ?? "Claude could not be reached. Check your connection; the reading is tried again after your next edit."
            Self.log.error("Reading stopped: \(problem?.code ?? "connection or storage", privacy: .public).")
        }
    }
}
