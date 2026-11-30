import Foundation
import Observation
import OSLog

/// Keeps each project's `AI Doc.md` alive: a project whose material changed is synthesized
/// again `quiet` (3 minutes) after its last change (a newer change pushes it back, so dropping
/// several things in sends one request, never one per add), one project at a time; or at once on
/// Update. Thinking model + persona, one text request (`ProjectSynthesisEngine`); the linked pages
/// are read just before it. The reply goes to `AI Doc.md` through `write` (the version it
/// replaces into `.history/`), and the material's fingerprint and date beside the Library AI
/// index (`ProjectSynthesisState`), so an unchanged project is never asked again. Automatic runs
/// happen on the Mac only (one writer per library); Update works everywhere. Owned by
/// `LibraryAIController`, which cancels it on a library change or lock. Logs counts and
/// durations only (category `project-synthesis`).
@MainActor
@Observable
final class ProjectSynthesisController {
    nonisolated static let log = Logger(subsystem: "com.eddie.ecpad", category: "project-synthesis")

    /// What one synthesis reads: the project and its items (links without their page's text), and
    /// the owner's highlights in them (2026-11-12).
    struct Input: Equatable, Sendable {
        var name: String
        var description: String
        var status: String?
        var people: [String]
        var items: [ProjectSynthesisItem]
        var myDoc: ProjectSynthesisItem? = nil
        var highlights: [ProjectSynthesisHighlight] = []
        /// What the owner typed on the project's Highlights page (its quotes left out).
        var highlightNotes: String? = nil

        /// Everything the request reads: the saved state's, so a highlight added or removed makes
        /// the AI Doc out of date (`isStale`).
        var fingerprint: String {
            ProjectSynthesisEngine.fingerprint(items, name: name, description: description, myDoc: myDoc, highlights: highlights,
                                               highlightNotes: highlightNotes)
        }
        /// The material without the highlights: only its change starts the quiet period, so a
        /// highlight alone never sends a request (Update or the next material change does).
        var materialFingerprint: String { ProjectSynthesisEngine.fingerprint(items, name: name, description: description, myDoc: myDoc) }
        /// Both from one pass (`check` computes them off the main actor).
        var fingerprints: (material: String, full: String) {
            ProjectSynthesisEngine.fingerprints(items, name: name, description: description, myDoc: myDoc, highlights: highlights,
                                                highlightNotes: highlightNotes)
        }
    }

    /// The project being synthesized now (pages being read included).
    private(set) var working: String?
    /// Why the last synthesis of a project failed (a fixed message, never provider text).
    private(set) var errors: [String: String] = [:]
    /// The last attempt could not start for want of a Claude key.
    private(set) var needsKey = false
    /// Projects waiting for their quiet period to pass, and when it does.
    private(set) var due: [String: Date] = [:]
    /// Bumped when a synthesis is written (views reread the file).
    private(set) var revision = 0
    /// Requests sent (tests count them).
    @ObservationIgnored private(set) var requests = 0
    /// Debounced checks actually scheduled (tests verify a multi-file batch schedules one).
    @ObservationIgnored private(set) var materialChangeSchedules = 0
    /// Inputs built by checks, per project (tests count them: a change no project lists builds none).
    @ObservationIgnored private(set) var checkedInputs: [String: Int] = [:]

    /// The projects (folders) to watch.
    @ObservationIgnored var folders: () -> [String] = { [] }
    /// A project's input now (`AppModel`), nil when it is gone.
    @ObservationIgnored var input: (_ folder: String) -> Input? = { _ in nil }
    /// The input with the linked pages' text filled in (read just before a request).
    @ObservationIgnored var withPages: (_ input: Input) async -> Input = { $0 }
    /// Writes `AI Doc.md` (and keeps the replaced version); throws when it cannot.
    @ObservationIgnored var write: (_ folder: String, _ text: String) throws -> Void = { _, _ in }
    /// Runs after a synthesis is written, with the same input (people, CLAUDE.md).
    @ObservationIgnored var afterSynthesis: (_ folder: String, _ input: Input) async -> Void = { _, _ in }

    @ObservationIgnored private var directory: URL?
    @ObservationIgnored private var request: (AIModelRole) -> AIStructuredRequest? = { _ in nil }
    @ObservationIgnored private var persona: () -> AIPersona = { .default }
    @ObservationIgnored private var allowed: () -> Bool = { false }
    @ObservationIgnored private let quiet: Duration
    @ObservationIgnored private let retryDelay: TimeInterval
    @ObservationIgnored private let checkDelay: Duration
    @ObservationIgnored private let automatic: Bool
    @ObservationIgnored private let now: () -> Date
    /// The fingerprint last seen per project (a change starts its quiet period).
    @ObservationIgnored private var seen: [String: String] = [:]
    /// The projects changed since the last check (a project never seen is checked whatever it says).
    @ObservationIgnored private var pending = ProjectMaterialChange.none
    /// Failed syntheses in a row per project and when the next automatic one may start
    /// (`backoff`); Update is never held back, a written AI Doc clears it.
    @ObservationIgnored private var failures: [String: (count: Int, until: Date)] = [:]
    /// Saved states, read once per project.
    @ObservationIgnored private var states: [String: ProjectSynthesisState] = [:]
    @ObservationIgnored private var queue: [(folder: String, force: Bool)] = []
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var running: Task<Void, Never>?

    #if os(macOS)
    nonisolated static let automaticByDefault = true
    #else
    nonisolated static let automaticByDefault = false
    #endif

    /// After a failure, the wait before the next automatic try: `retryDelay` (30 minutes), doubled
    /// per failure in a row, at most a day.
    nonisolated static let maxRetryDelay: TimeInterval = 24 * 60 * 60
    nonisolated static func backoff(failures: Int, retryDelay: TimeInterval) -> TimeInterval {
        min(maxRetryDelay, retryDelay * pow(2, Double(min(max(failures - 1, 0), 16))))
    }

    init(quiet: Duration = .seconds(180), checkDelay: Duration = .seconds(1), automatic: Bool = automaticByDefault,
         retryDelay: TimeInterval = 30 * 60, now: @escaping () -> Date = Date.init) {
        self.quiet = quiet
        self.retryDelay = retryDelay
        self.checkDelay = checkDelay
        self.automatic = automatic
        self.now = now
    }

    /// The transport per role, the persona and whether requests may run now (unlocked, a library).
    func configure(request: @escaping (AIModelRole) -> AIStructuredRequest?, persona: @escaping () -> AIPersona,
                   allowed: @escaping () -> Bool) {
        self.request = request
        self.persona = persona
        self.allowed = allowed
    }

    /// A new library (`Intelligence/<key>/projects`, or nil): forgets the last one's and drops
    /// the old project Summary's cache there.
    func load(directory: URL?) {
        cancel()
        self.directory = directory
        states = [:]
        errors = [:]
        failures = [:]
        needsKey = false
        if let directory { ProjectSynthesisState.dropOldSummaries(in: directory) }
    }

    /// Stops everything waiting or in flight (a library change, the lock); the next check starts over.
    func cancel() {
        generation += 1
        checkTask?.cancel(); checkTask = nil
        timer?.cancel(); timer = nil
        running?.cancel(); running = nil
        queue = []
        due = [:]
        seen = [:]
        pending = .none
        working = nil
    }

    /// When the next automatic synthesis of `folder` may start after a failure (nil: no wait).
    func heldUntil(_ folder: String) -> Date? { failures[folder]?.until }

    /// When `folder`'s synthesis was last made here (the file's own date is the scan's).
    func updated(_ folder: String) -> Date? { state(folder)?.updated }

    /// The project's material is newer than its synthesis (or it has none yet).
    func isStale(_ folder: String) -> Bool {
        guard let input = input(folder), hasMaterial(input) else { return false }
        return state(folder)?.fingerprint != input.fingerprint
    }

    private func state(_ folder: String) -> ProjectSynthesisState? {
        if let cached = states[folder] { return cached }
        guard let directory, let loaded = ProjectSynthesisState.load(ProjectSynthesisState.url(for: folder, in: directory), folder: folder) else { return nil }
        states[folder] = loaded
        return loaded
    }

    /// The library changed (`change`: the projects it touched; everything when unknown): those
    /// projects are compared with what was last seen shortly after (several changes in a row are
    /// looked at once). Mac only.
    func materialChanged(_ change: ProjectMaterialChange = .everything) {
        guard automatic, directory != nil else { return }
        pending = pending.union(change)
        scheduleCheck()
    }

    private func scheduleCheck() {
        guard checkTask == nil, !pending.isEmpty else { return }
        materialChangeSchedules += 1
        let token = generation
        let delay = checkDelay
        checkTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled, self.generation == token else { return }
            await self.check()
            guard self.generation == token else { return }
            self.checkTask = nil
            // Changes made while it ran get their own check.
            self.scheduleCheck()
        }
    }

    /// Compares each changed project's material (and every project not seen yet) with the last
    /// seen: a change (or, the first time, a project whose synthesis is missing or older than what
    /// it reads) starts its quiet period. A highlight alone is not a change of material: it makes
    /// the AI Doc stale and waits. The inputs are built here; their fingerprints are hashed off the
    /// main actor.
    func check() async {
        let change = pending
        pending = .none
        guard automatic, directory != nil, allowed() else { return }
        let token = generation
        let folders = folders()
        var inputs: [(folder: String, input: Input)] = []
        for folder in folders where change.contains(folder) || seen[folder] == nil {
            checkedInputs[folder, default: 0] += 1
            guard let input = input(folder), hasMaterial(input) else { due[folder] = nil; continue }
            inputs.append((folder, input))
        }
        let built = inputs
        let prints = built.isEmpty ? [] : await Task.detached(priority: .utility) {
            built.map { (folder: $0.folder, fingerprints: $0.input.fingerprints) }
        }.value
        guard generation == token else { return }
        let date = now()
        for (folder, fingerprints) in prints {
            guard seen[folder] != fingerprints.material else { continue }
            seen[folder] = fingerprints.material
            if state(folder)?.fingerprint == fingerprints.full { due[folder] = nil; continue }
            // After a failure the next automatic try waits for its back-off too.
            let quietEnds = date.addingTimeInterval(quiet.timeInterval)
            due[folder] = max(quietEnds, failures[folder]?.until ?? quietEnds)
        }
        let live = Set(folders)
        for folder in due.keys where !live.contains(folder) { due[folder] = nil }
        armTimer()
    }

    /// Update: this project now, whatever its fingerprint (ahead of any waiting).
    func update(_ folder: String) {
        due[folder] = nil
        queue.removeAll { $0.folder == folder }
        guard working != folder else { return }
        queue.insert((folder, true), at: 0)
        runNext()
    }

    /// Waits for everything waiting or in flight (tests).
    func finishPending() async {
        for _ in 0..<1_000 {
            if let checkTask { await checkTask.value; continue }
            if let running { await running.value; continue }
            if let timer, !due.isEmpty { await timer.value; continue }
            return
        }
    }

    /// Sleeps until the earliest quiet period ends, then queues every project due by then.
    private func armTimer() {
        timer?.cancel()
        timer = nil
        guard let next = due.values.min() else { return }
        let token = generation
        let wait = max(0, next.timeIntervalSince(now()))
        timer = Task { [weak self] in
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard let self, !Task.isCancelled, self.generation == token else { return }
            self.timer = nil
            let date = self.now()
            for (folder, when) in self.due.sorted(by: { $0.value < $1.value }) where when <= date {
                self.due[folder] = nil
                if !self.queue.contains(where: { $0.folder == folder }) && self.working != folder { self.queue.append((folder, false)) }
            }
            self.runNext()
            self.armTimer()
        }
    }

    /// One project at a time.
    private func runNext() {
        guard running == nil, !queue.isEmpty else { return }
        let next = queue.removeFirst()
        let token = generation
        running = Task { [weak self] in
            await self?.synthesize(next.folder, force: next.force, token: token)
            guard let self, self.generation == token else { return }
            self.running = nil
            self.runNext()
        }
    }

    private func isCurrent(_ token: Int) -> Bool { generation == token && allowed() && !Task.isCancelled }

    /// One synthesis of `folder`: skipped when its material matches the saved fingerprint (unless
    /// `force`), when it has nothing in it, or without a key. An unusable reply (empty) is retried
    /// once; a reply stopped at the output limit or refused is not (the same request would stop
    /// again). A failure keeps the AI Doc there is, logs one line and holds the project's next
    /// automatic try back (`backoff`); its material stays seen, so only a change or Update asks again.
    private func synthesize(_ folder: String, force: Bool, token: Int) async {
        guard isCurrent(token), let directory, let local = input(folder), hasMaterial(local) else { return }
        let print = local.fingerprint
        guard force || state(folder)?.fingerprint != print else { return }
        guard let send = request(.thinking) else {
            needsKey = true
            return
        }
        needsKey = false
        working = folder
        defer { if generation == token { working = nil } }
        let started = ContinuousClock.now
        let full = await withPages(local)
        guard isCurrent(token) else { return }
        let system = ProjectSynthesisEngine.system(persona: persona())
        let text = ProjectSynthesisEngine.input(name: full.name, description: full.description, status: full.status,
                                                people: full.people, items: full.items, myDoc: full.myDoc,
                                                highlights: full.highlights, highlightNotes: full.highlightNotes, today: now())
        do {
            requests += 1
            var document: String
            do {
                document = try ProjectSynthesisEngine.finished(try await send(system, text, nil), name: full.name, items: full.items)
            } catch let error as LibraryAIError where error.isUnusableReply {
                guard isCurrent(token) else { return }
                Self.log.error("Project synthesis reply unusable; retrying once.")
                requests += 1
                document = try ProjectSynthesisEngine.finished(try await send(system, text, nil), name: full.name, items: full.items)
            }
            guard isCurrent(token) else { return }
            try write(folder, document)
            let next = ProjectSynthesisState(folder: folder, fingerprint: print, updated: now())
            try next.save(ProjectSynthesisState.url(for: folder, in: directory))
            states[folder] = next
            seen[folder] = local.materialFingerprint
            errors[folder] = nil
            failures[folder] = nil
            revision &+= 1
            let ms = Int((ContinuousClock.now - started) / .milliseconds(1))
            Self.log.notice("Project synthesis: \(full.items.count, privacy: .public) items, \(document.count, privacy: .public) characters, \(ms, privacy: .public) ms.")
            await afterSynthesis(folder, full)
        } catch is CancellationError {
            return
        } catch {
            guard generation == token else { return }
            let problem = error as? LibraryAIError
            errors[folder] = problem.map {
                if $0.isUnusableReply { return "Claude's AI Doc could not be used. Update to try again." }
                if $0 == .stopped("max_tokens") { return "Claude's AI Doc ran past its length limit; the last one is kept. Update to try again." }
                return $0.localizedDescription
            } ?? "AI Doc could not be written. Check your connection, then Update."
            seen[folder] = local.materialFingerprint
            let count = (failures[folder]?.count ?? 0) + 1
            let wait = Self.backoff(failures: count, retryDelay: retryDelay)
            failures[folder] = (count, now().addingTimeInterval(wait))
            Self.log.error("Project synthesis stopped: \(problem?.code ?? "connection or storage", privacy: .public) (\(full.items.count, privacy: .public) items, \(text.count, privacy: .public) input characters); AI Doc kept, next automatic try in \(Int(wait / 60), privacy: .public) min.")
        }
    }

    private func hasMaterial(_ input: Input) -> Bool {
        input.myDoc != nil || !input.items.isEmpty
    }
}

extension Duration {
    /// The duration in seconds, as a `TimeInterval`.
    var timeInterval: TimeInterval {
        let parts = components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
}
