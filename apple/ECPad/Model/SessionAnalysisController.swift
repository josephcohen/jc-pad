import Foundation
import Observation
import OSLog

/// Analyzes each therapy session note once, as it arrives: after every Granola folder pass the
/// app queues the therapy sessions dated within the last `arrivalDays` days that have no analysis
/// yet (`enqueue`), and this controller sends them one at a time to the thinking model with the
/// persona (`SessionAnalysisEngine`), then writes the reply into the note as its
/// `## Session analysis (Claude)` section (`write`: one coordinated read-compare-write, refused
/// when the note changed meanwhile). Bookkeeping beside the Library AI index
/// (`SessionAnalysisState`): sessions done here are never asked again; a failure stays pending and
/// is retried on the next pass (`retryPending`), at most `maxAttempts` times, across relaunches.
/// Automatic runs happen on the Mac only (one writer per library); Analyze Session with Claude
/// (`analyze`) works anywhere with a key. Owned by `LibraryAIController`, which cancels it on a
/// library change or lock. Logs counts and durations only (category `session-analysis`).
@MainActor
@Observable
final class SessionAnalysisController {
    nonisolated static let log = Logger(subsystem: "com.eddie.ecpad", category: "session-analysis")
    static let analyzingStatus = "Analyzing the session…"
    static let failedStatus = "Couldn't analyze the session · Try Again"
    static let noKeyStatus = "Add a Claude key in Settings to analyze the session"
    /// Automatic tries per session; after that only the menu command or Try Again asks again.
    static let maxAttempts = 3
    /// A session dated before the last this-many calendar days is history, never analyzed on arrival.
    nonisolated static let arrivalDays = 14

    #if os(macOS)
    nonisolated static let automaticByDefault = true
    #else
    nonisolated static let automaticByDefault = false
    #endif

    /// What one analysis reads (`AppModel.sessionAnalysisInput`).
    struct Input: Equatable {
        var session: SessionAnalysisSession
        var earlier: [SessionAnalysisSession]
        var myDoc: String?
        var aiDoc: String?
        /// `GranolaLedger.hash` of the note's bytes the input was read from: the write is refused
        /// when the file no longer has them.
        var sourceHash: String
        /// The note already holds an analysis (an automatic run leaves it alone).
        var hasAnalysis: Bool
    }

    /// Per note path: “Analyzing the session…” or the failure with Try Again (the note's meeting
    /// status line, `AppModel.meetingNoteStatus`).
    private(set) var statuses: [String: String] = [:]
    /// The session being analyzed now.
    private(set) var working: String?
    /// Requests sent (tests count them).
    @ObservationIgnored private(set) var requests = 0

    /// The session's input now; nil while it cannot be read (gone, downloading, unsaved edits).
    @ObservationIgnored var input: (_ path: String, _ project: String?) -> Input? = { _, _ in nil }
    /// Puts the analysis into the note; throws when the note changed since `sourceHash`.
    @ObservationIgnored var write: (_ path: String, _ analysis: String, _ sourceHash: String) throws -> Void = { _, _, _ in }

    private struct Job: Equatable {
        var path: String
        var project: String?
        var force: Bool
    }

    @ObservationIgnored private var url: URL?
    @ObservationIgnored private var state = SessionAnalysisState()
    @ObservationIgnored private var request: (AIModelRole) -> AIStructuredRequest? = { _ in nil }
    @ObservationIgnored private var persona: () -> AIPersona = { .default }
    @ObservationIgnored private var allowed: () -> Bool = { false }
    @ObservationIgnored private let automatic: Bool
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var queue: [Job] = []
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var running: Task<Void, Never>?

    init(automatic: Bool = automaticByDefault, now: @escaping () -> Date = Date.init) {
        self.automatic = automatic
        self.now = now
    }

    /// The transport per role, the persona and whether requests may run now (a library; on iOS unlocked).
    func configure(request: @escaping (AIModelRole) -> AIStructuredRequest?, persona: @escaping () -> AIPersona,
                   allowed: @escaping () -> Bool) {
        self.request = request
        self.persona = persona
        self.allowed = allowed
    }

    /// A new library's bookkeeping (`Intelligence/<key>/sessions.json`, or nil).
    func load(url: URL?) {
        cancel()
        self.url = url
        state = url.map(SessionAnalysisState.load) ?? SessionAnalysisState()
        statuses = [:]
    }

    /// Stops everything waiting or in flight (a library change, the lock); pending sessions stay
    /// in the bookkeeping for the next pass.
    func cancel() {
        generation += 1
        running?.cancel(); running = nil
        queue = []
        working = nil
        statuses = statuses.filter { $0.value != Self.analyzingStatus }
    }

    /// `date` is within the arrival window: the last `arrivalDays` calendar days (or later).
    nonisolated static func isRecent(_ date: Date, now: Date, calendar: Calendar = .current) -> Bool {
        guard let start = calendar.date(byAdding: .day, value: -arrivalDays, to: calendar.startOfDay(for: now)) else { return false }
        return date >= start
    }

    /// The session was analyzed on this device (the bookkeeping, not the note).
    func isDone(_ path: String) -> Bool { state.done[path] != nil }
    /// Sessions waiting for a (retried) analysis, with their tries.
    var pending: [String: Int] { state.pending.mapValues(\.attempts) }

    /// A therapy session arrived: analyze it once (automatic, Mac only). Nothing happens when it
    /// was analyzed here before, gave up after `maxAttempts`, or is already queued or running.
    func enqueue(path: String, project: String?) {
        guard automatic, url != nil, allowed(), state.done[path] == nil,
              (state.pending[path]?.attempts ?? 0) < Self.maxAttempts,
              working != path, !queue.contains(where: { $0.path == path }) else { return }
        if state.pending[path] == nil {
            state.pending[path] = .init(project: project, since: now())
            save()
        }
        queue.append(Job(path: path, project: project, force: false))
        runNext()
    }

    /// Analyze Session with Claude, Try Again: this session now, ahead of any waiting, replacing
    /// an earlier analysis.
    func analyze(path: String, project: String?) {
        guard working != path else { return }
        queue.removeAll { $0.path == path }
        statuses[path] = nil
        queue.insert(Job(path: path, project: project, force: true), at: 0)
        runNext()
    }

    /// The sessions still waiting (a failed try, a relaunch) are asked again, each up to
    /// `maxAttempts` times; ones waiting since before the arrival window are dropped. After each
    /// Granola folder pass.
    func retryPending() {
        guard automatic, url != nil, allowed() else { return }
        let before = state
        state.prune(now: now(), window: TimeInterval(Self.arrivalDays + 1) * 86_400)
        if state != before { save() }
        for (path, pending) in state.pending.sorted(by: { ($0.value.since, $0.key) < ($1.value.since, $1.key) })
        where pending.attempts < Self.maxAttempts && working != path && !queue.contains(where: { $0.path == path }) {
            queue.append(Job(path: path, project: pending.project, force: false))
        }
        runNext()
    }

    /// Waits for everything queued or in flight (tests).
    func finishPending() async {
        for _ in 0..<1_000 {
            guard let running else { return }
            await running.value
        }
    }

    /// One session at a time; it is `working` from the moment it leaves the queue, so a pass
    /// arriving meanwhile cannot queue it again.
    private func runNext() {
        guard running == nil, !queue.isEmpty else { return }
        let job = queue.removeFirst()
        let token = generation
        working = job.path
        running = Task { [weak self] in
            await self?.run(job, token: token)
            guard let self, self.generation == token else { return }
            self.running = nil
            self.working = nil
            self.runNext()
        }
    }

    private func isCurrent(_ token: Int) -> Bool { generation == token && allowed() && !Task.isCancelled }

    /// One analysis: skipped while the note cannot be read (it stays pending), when an automatic
    /// run finds an analysis already there (recorded as done), or without a key. An unusable reply
    /// is retried once; a failure is counted and shown with Try Again.
    private func run(_ job: Job, token: Int) async {
        guard isCurrent(token) else { return }
        guard let local = input(job.path, job.project) else {
            if job.force { statuses[job.path] = Self.failedStatus }
            return
        }
        if !job.force && local.hasAnalysis {
            finish(job.path)
            return
        }
        guard let send = request(.thinking) else {
            if job.force { statuses[job.path] = Self.noKeyStatus }
            Self.log.notice("Session analysis waits for a Claude key.")
            return
        }
        statuses[job.path] = Self.analyzingStatus
        defer { if statuses[job.path] == Self.analyzingStatus { statuses[job.path] = nil } }
        let started = ContinuousClock.now
        let system = SessionAnalysisEngine.system(persona: persona())
        let text = SessionAnalysisEngine.input(session: local.session, earlier: local.earlier, myDoc: local.myDoc,
                                               aiDoc: local.aiDoc, today: now())
        do {
            requests += 1
            var analysis: String
            do {
                analysis = try SessionAnalysisEngine.finished(try await send(system, text, nil))
            } catch let error as LibraryAIError where error.isUnusableReply {
                guard isCurrent(token) else { return }
                Self.log.error("Session analysis reply unusable; retrying once.")
                requests += 1
                analysis = try SessionAnalysisEngine.finished(try await send(system, text, nil))
            }
            guard isCurrent(token) else { return }
            try write(job.path, analysis, local.sourceHash)
            finish(job.path)
            let ms = Int((ContinuousClock.now - started) / .milliseconds(1))
            Self.log.notice("Session analysis: \(local.earlier.count, privacy: .public) earlier sessions, \(text.count, privacy: .public) input characters, \(analysis.count, privacy: .public) characters, \(ms, privacy: .public) ms.")
        } catch is CancellationError {
            return
        } catch {
            guard generation == token else { return }
            statuses[job.path] = Self.failedStatus
            let code = (error as? LibraryAIError)?.code ?? GranolaController.errorKind(error)
            // Only arrivals are retried on their own; a manual run that fails waits for Try Again.
            guard var pending = state.pending[job.path] else {
                Self.log.error("Session analysis stopped: \(code, privacy: .public).")
                return
            }
            pending.attempts += 1
            pending.last = now()
            state.pending[job.path] = pending
            save()
            Self.log.error("Session analysis stopped (try \(pending.attempts, privacy: .public)): \(code, privacy: .public).")
        }
    }

    private func finish(_ path: String) {
        state.pending[path] = nil
        state.done[path] = now()
        save()
        statuses[path] = nil
    }

    private func save() {
        guard let url else { return }
        do { try state.save(url) } catch {
            Self.log.error("Session analysis bookkeeping not saved: \(GranolaController.errorKind(error), privacy: .public).")
        }
    }
}
