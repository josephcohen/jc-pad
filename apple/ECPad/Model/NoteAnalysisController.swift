import Foundation
import Observation
import OSLog

/// What the Claude pane's two items do with a note (2026-11-17, Eddie: "I miss the Claude analyze
/// feature. I think it should be Analyze and Synthesize as separate items."): Analyze takes the note
/// apart; Synthesize puts it together with its project, related notes or library. One page and one
/// controller class serve both (`NoteAnalysisController(mode:)`), each mode with its own result.
enum NoteAnalysisMode: String, CaseIterable, Sendable {
    case analyze, synthesize

    /// The page's title and the result's name.
    var title: String { self == .analyze ? "Analysis" : "Synthesis" }
    /// The item on the pane's home and the page's button.
    var action: String { self == .analyze ? "Analyze" : "Synthesize" }
    /// The section and request kind a plain note gets (a therapy session's Analyze is `.session`).
    var kind: SessionAnalysisEngine.Kind { self == .analyze ? .note : .synthesis }
    /// Spoken while it works.
    var workingLabel: String { self == .analyze ? "Claude is analyzing" : "Claude is synthesizing" }
}

/// Analysis with Claude (the Claude pane's Analysis page; Synthesize's too, by `mode`): one result of a note at a time,
/// streamed from the thinking model with the persona (`SessionAnalysisEngine`: a therapy session
/// against the earlier sessions, any other note against the rest of its project, the owner's
/// optional focus last). Add to Note writes it into the note as its section, Keep as Note makes it
/// a Claude-written note (`AppModel`). Each note's analysis is also kept as it is produced
/// (2026-11-16: "if the app stalls or quits, i have to rewrite the claude analysis") in a
/// `ConversationStore` record (`store`): its first piece and then at most every
/// `checkpointInterval` while it streams (marked interrupted, after the earlier finished analysis,
/// which stays until the new one finishes), the finished analysis when it ends. Opening the note
/// again, after another note or a relaunch, brings it back (`noteOpened`); a run that never
/// finished shows the earlier analysis with `newerStopped`, or, with none, what had arrived with
/// `interrupted`. Owned by `LibraryAIController`, reset on a library change or lock. Logs counts
/// and durations only.
@MainActor
@Observable
final class NoteAnalysisController {
    nonisolated static let log = Logger(subsystem: "com.eddie.ecpad", category: "session-analysis")
    static let unusable = messages(.analyze).unusable
    static let stopped = messages(.analyze).stopped
    /// A saved analysis that never finished (the app quit or crashed while it streamed).
    static let interrupted = messages(.analyze).interrupted
    /// Over a saved analysis when a newer one of the note never finished.
    static let newerStopped = messages(.analyze).newerStopped

    /// The page's plain-word lines for `mode`, each naming the button that tries again.
    nonisolated static func messages(_ mode: NoteAnalysisMode) -> (unusable: String, stopped: String, interrupted: String, newerStopped: String) {
        let noun = mode.title.lowercased(), verb = mode.action
        return ("Claude's \(noun) could not be used. \(verb) again.",
                "The \(noun) stopped. Check your connection, then \(verb) again.",
                "The \(noun) stopped before it finished. \(verb) again for the whole \(noun).",
                "A newer \(noun) of this note stopped before it finished.")
    }

    /// Analyze or Synthesize: which result this controller makes and keeps (its own record per note).
    let mode: NoteAnalysisMode
    private var lines: (unusable: String, stopped: String, interrupted: String, newerStopped: String) { Self.messages(mode) }

    init(mode: NoteAnalysisMode = .analyze) {
        self.mode = mode
        kind = mode.kind
    }
    /// How often an analysis streaming in is written to its record (and once at its first piece).
    static let checkpointInterval: Duration = .seconds(1)

    /// The analysis as it streams, then as it ended. Analyze again on the same note keeps the
    /// earlier one here until the first piece of the new one replaces it (a misclick wipes nothing).
    private(set) var text = "" {
        didSet { if hasText == text.isEmpty { hasText = !text.isEmpty } }
    }
    /// `text` is not empty: changes only when that does (the page's controls follow this, not every piece).
    private(set) var hasText = false
    private(set) var isWorking = false
    private(set) var error: String?
    /// A line over a finished analysis (`newerStopped`); it leaves the analysis usable.
    private(set) var notice: String?
    /// The last Analyze found no Claude key (set only when one is attempted; the page says so and
    /// links to Settings without reading credentials itself).
    private(set) var needsKey = false
    /// The note analyzed, how, and the project it was read against (nil: the note alone).
    private(set) var sourcePath: String?
    private(set) var kind: SessionAnalysisEngine.Kind
    private(set) var projectFolder: String?
    /// Requests sent (tests count them).
    @ObservationIgnored private(set) var requests = 0
    /// The thinking model's stream for one analysis: the system prompt and the material cached
    /// where the provider can, the closing question not (`AICachedRequest`).
    typealias Stream = (AICachedRequest) -> AsyncThrowingStream<String, Error>
    /// The material and the closing question of one analysis.
    typealias Input = (material: String, question: String)
    @ObservationIgnored var streamProvider: () -> Stream? = { nil }
    @ObservationIgnored var persona: () -> AIPersona = { .default }
    /// Where each note's analysis is kept (`Intelligence/<key>/conversations`); nil: memory only.
    @ObservationIgnored var store: () -> ConversationStore? = { nil }
    /// Synthesize: the text of every note the material cites, by the link it is cited with, for
    /// checking the quotes when the synthesis ends (`SynthesisQuotes`); set by the gathering.
    @ObservationIgnored private(set) var quoteSources: [String: String] = [:]

    /// The gathering of run `run` found its sources (a later run's begin has cleared them: dropped).
    func setQuoteSources(_ sources: [String: String], run: Int) {
        guard run == self.run, isWorking else { return }
        quoteSources = sources
    }
    /// The store of the run in flight (taken at Analyze: a library change meanwhile never writes
    /// it into the new library's folder), the note's finished analysis as saved before it (it stays
    /// until this run finishes), and when the run was last written.
    @ObservationIgnored private var runStore: ConversationStore?
    @ObservationIgnored private var savedFinished: (message: ChatMessage, scope: ConversationScope)?
    @ObservationIgnored private var lastCheckpoint: ContinuousClock.Instant?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The stream `begin` found, for `send`.
    @ObservationIgnored private var transport: Stream?
    @ObservationIgnored private var generation = 0
    /// Each Analyze is a run; `textRun` is the run `text` came from (the pane loads a new run's
    /// first text from the top and lets the same run's later text grow in place).
    private(set) var run = 0
    private(set) var textRun = 0

    /// An earlier analysis of the note shows while the new one has not sent its first piece.
    var isShowingPrevious: Bool { isWorking && textRun != run && !text.isEmpty }

    /// What the pane shows: the finished analysis as Add to Note and Keep as Note write it (also an
    /// earlier one waiting to be replaced), else the text as it streams (or as it stopped).
    var displayText: String {
        if let analysis { return analysis }
        if isShowingPrevious { return (try? SessionAnalysisEngine.finished(text)) ?? text }
        return text
    }

    /// The finished analysis, checked (`SessionAnalysisEngine.finished`); nil while it streams,
    /// after an error, or when the reply is unusable.
    var analysis: String? {
        guard !isWorking, error == nil else { return nil }
        return try? SessionAnalysisEngine.finished(text)
    }

    /// Analyze with the input at hand (all of it material): `begin`, then `send` it.
    func start(path: String, kind: SessionAnalysisEngine.Kind, project: String?, input: String) {
        guard begin(path: path, kind: kind, project: project) else { return }
        send { (input, "") }
    }

    /// Analyze, step 1: the page shows Claude analyzing at once, before any material is gathered.
    /// False (nothing started) without a Claude key: `needsKey` says so.
    func begin(path: String, kind: SessionAnalysisEngine.Kind, project: String?) -> Bool {
        cancel()
        if sourcePath != path { text = "" }
        sourcePath = path
        self.kind = kind
        projectFolder = project
        notice = nil
        quoteSources = [:]
        guard let stream = streamProvider() else {
            error = nil
            needsKey = true
            return false
        }
        needsKey = false
        error = nil
        isWorking = true
        run += 1
        transport = stream
        runStore = store()
        lastCheckpoint = nil
        savedFinished = runStore?.record(Self.scope(path, kind: mode.kind)).flatMap { record in
            record.messages.last { $0.interrupted != true }.map { ($0, record.scope) }
        }
        return true
    }

    /// Analyze, step 2: `input` gathers the material (the caller builds it off the main thread
    /// from values it took on main; nil: nothing to send), then it goes to the thinking model and
    /// the reply streams into `text`. Stop or another Analyze meanwhile drops it (the generation).
    func send(_ input: @escaping @MainActor () async -> Input?) {
        guard isWorking, let stream = transport else { return }
        transport = nil
        let token = generation, thisRun = run
        let system = SessionAnalysisEngine.system(kind, persona: persona())
        task = Task { [weak self] in
            // One frame first, so the working state is on screen before the main thread gathers.
            try? await Task.sleep(for: .milliseconds(16))
            guard let self, self.generation == token else { return }
            guard let input = await input(), self.generation == token else {
                if self.generation == token { self.isWorking = false }
                return
            }
            await self.request(input, system: system, stream: stream, token: token, run: thisRun)
        }
    }

    /// The request and its reply, while `token` is current.
    private func request(_ input: Input, system: String, stream: Stream, token: Int, run thisRun: Int) async {
        requests += 1
        let started = ContinuousClock.now
        // The pieces reach `text` in batches (`StreamPacer`): the pane updates ~14 times a second.
        let pacer = StreamPacer { [weak self] batch in
            guard let self, self.generation == token else { return }
            if self.textRun == thisRun {
                self.text += batch
            } else {
                self.textRun = thisRun
                self.text = batch
            }
            self.checkpoint()
        }
        do {
            for try await piece in stream(AICachedRequest(system: system, material: input.material, question: input.question)) {
                guard generation == token else { return }
                pacer.add(piece)
            }
            pacer.flush()
            guard generation == token else { return }
            dropPrevious(thisRun)
            isWorking = false
            if let done = try? SessionAnalysisEngine.finished(text) {
                // Synthesize: a quote its note does not hold is marked, once, before it is kept.
                if mode == .synthesize { text = SynthesisQuotes.marked(done, sources: quoteSources) }
            } else {
                error = lines.unusable
            }
            writeFinished()
            let ms = Int((ContinuousClock.now - started) / .milliseconds(1))
            Self.log.notice("Note analysis: \(input.material.count + input.question.count, privacy: .public) input characters, \(self.text.count, privacy: .public) characters, \(ms, privacy: .public) ms.")
        } catch {
            guard generation == token else { return }
            dropPrevious(thisRun)
            isWorking = false
            // The record keeps the last piece written, marked interrupted, after the earlier analysis.
            runStore = nil
            self.error = (error as? LibraryAIError)?.localizedDescription ?? lines.stopped
            Self.log.error("Note analysis stopped: \((error as? LibraryAIError)?.code ?? GranolaController.errorKind(error), privacy: .public).")
        }
    }

    /// The run ended without a piece (an empty reply, an error): the earlier analysis it was
    /// replacing goes too, so it never passes for this run's.
    private func dropPrevious(_ run: Int) {
        guard textRun != run else { return }
        textRun = run
        text = ""
    }

    /// Stop: the request ends and its unfinished text goes; an earlier analysis still showing
    /// (nothing new had arrived) stays. The record goes back to the earlier finished analysis.
    func cancel() {
        generation += 1
        task?.cancel()
        task = nil
        transport = nil
        if isWorking, let store = runStore, let sourcePath {
            write(savedFinished.map { [$0.message] } ?? [], scope: savedFinished?.scope ?? Self.scope(sourcePath, kind: mode.kind), to: store)
        }
        runStore = nil
        if isWorking && textRun == run { text = "" }
        isWorking = false
    }

    /// Forgets the analysis (a library change, the lock); its record stays.
    func reset() {
        cancel()
        text = ""
        error = nil
        notice = nil
        needsKey = false
        sourcePath = nil
        projectFolder = nil
    }

    /// Keep as Note: the analysis is a note now; it is forgotten and its record removed.
    func forget() {
        let store = store(), path = sourcePath
        reset()
        guard let store, let path else { return }
        write([], scope: Self.scope(path, kind: mode.kind), to: store)
    }

    // MARK: The record

    /// The record of the note at `path` (its kind and project are the saved result's own): an
    /// analysis's (`.session` or `.note`, the record every analysis kept before 2026-11-17 is) or
    /// a synthesis's, a record of its own so a note keeps both.
    static func scope(_ path: String, kind: SessionAnalysisEngine.Kind = .note, project: String? = nil) -> ConversationScope {
        kind == .synthesis ? .noteSynthesis(path: path, project: project)
            : .noteAnalysis(path: path, session: kind == .session, project: project)
    }

    /// What a saved record says of its result: its kind and project; nil for another mode's record.
    private func saved(_ scope: ConversationScope) -> (kind: SessionAnalysisEngine.Kind, project: String?)? {
        switch (mode, scope) {
        case (.analyze, .noteAnalysis(_, let session, let project)): (session ? .session : .note, project)
        case (.synthesize, .noteSynthesis(_, let project)): (.synthesis, project)
        default: nil
        }
    }

    /// The note at `path` opened: its saved result comes back, unless one is running (it goes
    /// on) or this note's is already here. A note with none leaves the one in memory.
    func noteOpened(path: String) {
        guard !isWorking, sourcePath != path, let record = store()?.record(Self.scope(path, kind: mode.kind)),
              let saved = saved(record.scope) else { return }
        let finished = record.messages.last { $0.interrupted != true }
        let partial = record.messages.last.flatMap { $0.interrupted == true ? $0 : nil }
        guard let shown = finished ?? partial else { return }
        needsKey = false
        sourcePath = path
        kind = saved.kind
        projectFolder = saved.project
        textRun = run
        text = shown.text
        error = finished == nil ? lines.interrupted : nil
        notice = finished != nil && partial != nil ? lines.newerStopped : nil
    }

    /// A note was moved or renamed: its record follows it, and so does the result when it is this note's.
    func noteMoved(from old: String, to new: String) {
        if let store = store(), let record = store.record(Self.scope(old, kind: mode.kind)), let saved = saved(record.scope) {
            do { try store.moveRecord(record.scope, to: Self.scope(new, kind: saved.kind, project: saved.project)) } catch {
                Self.log.error("Note analysis not moved: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
            }
        }
        if sourcePath == old { sourcePath = new }
    }

    /// The analysis streaming in: written at its first piece, then at most every `checkpointInterval`,
    /// after the note's earlier finished analysis.
    private func checkpoint() {
        let now = ContinuousClock.now
        guard let store = runStore, let sourcePath else { return }
        if let last = lastCheckpoint, now - last < Self.checkpointInterval { return }
        lastCheckpoint = now
        let partial = ChatMessage(role: .assistant, text: text, interrupted: true)
        write((savedFinished.map { [$0.message] } ?? []) + [partial],
              scope: savedFinished?.scope ?? Self.scope(sourcePath, kind: kind, project: projectFolder), to: store)
    }

    /// The run ended: a usable analysis replaces the record; an unusable one leaves the earlier.
    private func writeFinished() {
        defer { runStore = nil }
        guard let store = runStore, let sourcePath else { return }
        if analysis != nil {
            write([ChatMessage(role: .assistant, text: text)], scope: Self.scope(sourcePath, kind: kind, project: projectFolder), to: store)
        } else {
            write(savedFinished.map { [$0.message] } ?? [], scope: savedFinished?.scope ?? Self.scope(sourcePath, kind: mode.kind), to: store)
        }
    }

    private func write(_ messages: [ChatMessage], scope: ConversationScope, to store: ConversationStore) {
        do { try store.saveRecord(scope, messages: messages) } catch {
            Self.log.error("Note analysis not saved: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
        }
    }

    /// Waits for the material and the request in flight (tests).
    func finish() async { await task?.value }
}
