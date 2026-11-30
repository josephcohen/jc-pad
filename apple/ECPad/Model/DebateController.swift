import Foundation
import Observation
import OSLog

/// Orchestrates a structured multi-round debate between Fable 5.2 and Google Neon anchored on one
/// open note. Round 1 runs both models blind in parallel; Round 2 (Rebuttal) and Round 3 (The Crux)
/// alternate sequentially; optional follow-up rounds let the writer steer the next exchange.
///
/// Each note's debate syncs via `<library>/.ecpad/debates/<key>.json` (`DebateStore`) so a debate
/// started on Mac can be followed live and continued on iPhone/iPad (and vice versa), while also
/// keeping a device-local `ConversationStore` record as fallback. Writes run serially off the main
/// actor; logs record counts, durations, and error codes only—never keys or note text.
@MainActor
@Observable
final class DebateController {
    nonisolated static let log = Logger(subsystem: "com.eddie.ecpad", category: "note-debate")
    static let checkpointInterval: Duration = .seconds(1)
    static let syncCheckpointInterval: Duration = .milliseconds(1500)
    /// A remote `isRunning == true` file older than this is treated as interrupted (e.g. other device
    /// slept or quit mid-debate) so the watching device never hangs waiting forever.
    static let remoteRunningStaleAfter: TimeInterval = 90
    static let interruptedMessage = "The debate stopped before it finished. Start a new debate or continue from here."
    static let stoppedNotice = "Debate stopped before finishing."
    static let newerStoppedNotice = "A newer debate of this note stopped before it finished."

    typealias Stream = (AICachedRequest) -> AsyncThrowingStream<String, Error>

    private(set) var sourcePath: String?
    private(set) var projectFolder: String?
    private(set) var focus = ""
    private(set) var turns: [DebateTurn] = []
    /// Points the writer highlighted inside this debate (synced across devices).
    private(set) var highlights: [DebateHighlight] = []
    /// Synthesized Conclusion Doc (streaming or finished; synced across devices).
    private(set) var conclusion = ""
    /// True while THIS device is actively running a debate.
    private(set) var isWorking = false
    /// True while THIS device is streaming the Conclusion Doc.
    private(set) var isGeneratingConclusion = false
    /// True while ANOTHER device is actively streaming a debate for `sourcePath` over iCloud.
    private(set) var isRemoteWorking = false
    /// True while ANOTHER device is streaming the Conclusion Doc over iCloud.
    private(set) var isRemoteGeneratingConclusion = false
    /// True while this note's synced debate file is still downloading from iCloud.
    private(set) var isDownloading = false
    private(set) var statusLine = ""
    private(set) var activeSpeakers: Set<DebateParticipant> = []
    private(set) var error: String?
    private(set) var notice: String?
    private(set) var missingKeys: [AIProvider] = []
    private(set) var run = 0
    /// Requests sent across all runs (tests count them).
    @ObservationIgnored private(set) var requests = 0

    @ObservationIgnored var streamProvider: (DebateParticipant) -> Stream? = { _ in nil }
    @ObservationIgnored var persona: () -> AIPersona = { .default }
    @ObservationIgnored var store: () -> ConversationStore? = { nil }
    /// The open library root; when non-nil, debates sync via `<library>/.ecpad/debates/`.
    @ObservationIgnored var libraryRoot: () -> URL? = { nil }
    @ObservationIgnored var now: () -> Date = Date.init
    @ObservationIgnored let deviceID = UUID().uuidString

    @ObservationIgnored private var runStore: ConversationStore?
    @ObservationIgnored private var runSyncRoot: URL?
    @ObservationIgnored private var savedFinished: (snapshot: DebateSnapshot, scope: ConversationScope)?
    @ObservationIgnored private var lastCheckpoint: ContinuousClock.Instant?
    @ObservationIgnored private var lastSyncCheckpoint: ContinuousClock.Instant?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var syncWrites: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var syncLoadGeneration = 0
    @ObservationIgnored private var transports: [DebateParticipant: Stream] = [:]
    @ObservationIgnored private var runProducedTurn = false
    @ObservationIgnored private var seenStamps: [String: DebateStamp] = [:]
    @ObservationIgnored private var loadedFromSyncPath: String?

    private var syncRoot: URL? { libraryRoot().map(DebateStore.root) }

    var needsKey: Bool { !missingKeys.isEmpty }
    var isActive: Bool { isWorking || isRemoteWorking || isGeneratingConclusion || isRemoteGeneratingConclusion }
    var isLocallyBusy: Bool { isWorking || isGeneratingConclusion }

    /// Completed turns with non-empty text (used for export, stats, and follow-up eligibility).
    var completedTurns: [DebateTurn] {
        turns.filter { $0.interrupted != true && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// True whenever the debate has any turns (streaming or finished).
    var hasTurns: Bool { !turns.isEmpty }

    /// Rich Markdown rendering of the transcript for `MarkdownEditor`.
    var displayMarkdown: String {
        DebateEngine.displayMarkdown(turns: turns, focus: focus, activeSpeakers: activeSpeakers)
    }

    /// True when a Conclusion Doc has any text (streaming or finished).
    var hasConclusion: Bool { !conclusion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// The finished Conclusion Doc when idle on all devices.
    var finishedConclusion: String? {
        guard !isGeneratingConclusion, !isRemoteGeneratingConclusion else { return nil }
        let cleaned = DebateEngine.cleanedConclusion(conclusion)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// The finished debate as standard Markdown when idle on all devices and at least one AI turn completed.
    var finishedMarkdown: String? {
        guard !isWorking, !isRemoteWorking else { return nil }
        let valid = completedTurns
        guard valid.contains(where: { $0.speaker != .writer }) else { return nil }
        let rendered = DebateEngine.markdown(turns: valid, focus: focus)
        return rendered.isEmpty ? nil : rendered
    }

    var currentRound: Int {
        turns.map(\.round).max() ?? 0
    }

    /// Another round is available once idle, with at least one completed AI turn, below the cap.
    var canContinue: Bool {
        !isActive && completedTurns.contains(where: { $0.speaker != .writer }) && currentRound < DebateEngine.maxRounds
    }

    /// Generating a Conclusion Doc is available once idle with at least one completed AI turn.
    var canGenerateConclusion: Bool {
        !isActive && completedTurns.contains(where: { $0.speaker != .writer })
    }

    /// Starts a fresh 3-round debate anchored on `path`. Returns false if either provider key is
    /// missing (`missingKeys` names which one(s)) without wiping an earlier saved debate of this note.
    func begin(path: String, project: String?, focus: String) -> Bool {
        cancel()
        if sourcePath != path {
            turns = []
            highlights = []
            conclusion = ""
            self.focus = ""
        }
        sourcePath = path
        projectFolder = project
        notice = nil
        isRemoteWorking = false
        isRemoteGeneratingConclusion = false
        isDownloading = false
        guard let resolved = resolveTransports() else { return false }
        missingKeys = []
        error = nil
        highlights = []
        conclusion = ""
        self.focus = focus.trimmingCharacters(in: .whitespacesAndNewlines)
        isWorking = true
        statusLine = "Preparing the note…"
        activeSpeakers = []
        run += 1
        runProducedTurn = false
        transports = resolved
        runStore = store()
        runSyncRoot = syncRoot
        lastCheckpoint = nil
        lastSyncCheckpoint = nil
        savedFinished = loadSavedFinished(path: path, from: runStore)
        syncState(force: true)
        return true
    }

    /// Runs the 3-round protocol (Opening in parallel → Rebuttal → The Crux) for the run begun by `begin`.
    func send(_ materialBuilder: @escaping @MainActor () async -> String?) {
        guard isWorking, !transports.isEmpty else { return }
        let streams = transports
        transports = [:]
        let token = generation
        let activePersona = persona()
        let currentFocus = focus
        task = Task { [weak self] in
            // Yield one frame so the working state paints before gathering note/project material.
            try? await Task.sleep(for: .milliseconds(16))
            guard let self, self.generation == token else { return }
            guard let material = await materialBuilder(), self.generation == token else {
                if self.generation == token {
                    self.isWorking = false
                    self.statusLine = ""
                    self.syncState(force: true)
                }
                return
            }
            await self.runInitialRounds(material: material, focus: currentFocus, persona: activePersona,
                                        streams: streams, token: token)
        }
    }

    /// Appends an optional writer interjection and runs one more back-and-forth exchange (Fable 5.2 → Google Neon).
    func continueDebate(interjection: String, materialBuilder: @escaping @MainActor () async -> String?) -> Bool {
        guard canContinue, let path = sourcePath else { return false }
        guard let resolved = resolveTransports() else { return false }
        missingKeys = []
        error = nil
        notice = nil
        isRemoteWorking = false
        isDownloading = false
        isWorking = true
        run += 1
        runProducedTurn = true // Existing turns remain on screen.
        runStore = store()
        runSyncRoot = syncRoot
        lastCheckpoint = nil
        lastSyncCheckpoint = nil
        savedFinished = (DebateSnapshot(focus: focus, turns: completedTurns,
                                        highlights: highlights.isEmpty ? nil : highlights,
                                        conclusion: conclusion.isEmpty ? nil : conclusion),
                         Self.scope(path, project: projectFolder))

        let nextRound = currentRound + 1
        let trimmedSteer = interjection.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSteer.isEmpty {
            turns.append(DebateTurn(round: nextRound, phase: .followUp, speaker: .writer, text: trimmedSteer))
            checkpoint(force: true)
        }
        statusLine = "Preparing round \(nextRound)…"
        activeSpeakers = []
        syncState(force: true)

        let token = generation
        let activePersona = persona()
        let currentFocus = focus
        task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(16))
            guard let self, self.generation == token else { return }
            guard let material = await materialBuilder(), self.generation == token else {
                if self.generation == token {
                    self.isWorking = false
                    self.statusLine = ""
                    self.syncState(force: true)
                }
                return
            }
            await self.runFollowUpRound(round: nextRound, interjection: trimmedSteer, material: material,
                                        focus: currentFocus, persona: activePersona, streams: resolved, token: token)
        }
        return true
    }

    /// Adds a highlighted point to this debate, deduplicating identical quotes, and persists/syncs it.
    func addHighlight(_ highlight: DebateHighlight) {
        guard sourcePath != nil else { return }
        guard !highlights.contains(where: { $0.rawQuote == highlight.rawQuote && $0.contextBefore == highlight.contextBefore }) else { return }
        highlights.append(highlight)
        persistCurrentState()
    }

    /// Removes a highlighted point by ID and persists/syncs the change.
    func removeHighlight(id: UUID) {
        guard let index = highlights.firstIndex(where: { $0.id == id }) else { return }
        highlights.remove(at: index)
        persistCurrentState()
    }

    /// Generates a decision-ready Conclusion Doc grounded in the note, full debate transcript, and
    /// any points the writer highlighted. Streams live and syncs across devices.
    @discardableResult
    func generateConclusion(_ materialBuilder: @escaping @MainActor () async -> String?) -> Bool {
        guard canGenerateConclusion, sourcePath != nil else { return false }
        let chosen: (participant: DebateParticipant, stream: Stream)?
        if let fable = streamProvider(.fable) {
            chosen = (.fable, fable)
        } else if let neon = streamProvider(.neon) {
            chosen = (.neon, neon)
        } else {
            missingKeys = [.anthropic]
            error = nil
            return false
        }
        guard let (participant, stream) = chosen else { return false }

        missingKeys = []
        error = nil
        notice = nil
        isGeneratingConclusion = true
        isRemoteGeneratingConclusion = false
        statusLine = "Writing Conclusion Doc…"
        run += 1
        let previousConclusion = conclusion
        conclusion = ""
        runStore = store()
        runSyncRoot = syncRoot
        lastCheckpoint = nil
        lastSyncCheckpoint = nil
        syncState(force: true)

        let token = generation
        let activePersona = persona()
        let currentFocus = focus
        let transcript = completedTurns
        let marked = highlights
        task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(16))
            guard let self, self.generation == token else { return }
            guard let material = await materialBuilder(), self.generation == token else {
                if self.generation == token {
                    self.isGeneratingConclusion = false
                    self.statusLine = ""
                    if self.conclusion.isEmpty { self.conclusion = previousConclusion }
                    self.syncState(force: true)
                }
                return
            }
            await self.runConclusion(participant: participant, material: material, focus: currentFocus,
                                     transcript: transcript, highlights: marked, persona: activePersona,
                                     stream: stream, previous: previousConclusion, token: token)
        }
        return true
    }

    private func runConclusion(participant: DebateParticipant, material: String, focus: String,
                               transcript: [DebateTurn], highlights: [DebateHighlight], persona: AIPersona,
                               stream: Stream, previous: String, token: Int) async {
        let started = ContinuousClock.now
        requests += 1
        let request = AICachedRequest(
            system: DebateEngine.conclusionSystem(persona: persona),
            material: material,
            question: DebateEngine.conclusionQuestion(focus: focus, transcript: transcript, highlights: highlights)
        )
        let pacer = StreamPacer { [weak self] batch in
            guard let self, self.generation == token else { return }
            self.conclusion += batch
            self.syncState(force: false)
        }
        do {
            for try await piece in stream(request) {
                guard generation == token else { throw CancellationError() }
                pacer.add(piece)
            }
            pacer.flush()
            guard generation == token else { return }
            let cleaned = DebateEngine.cleanedConclusion(conclusion)
            guard !cleaned.isEmpty else { throw LibraryAIError.invalidResponse }
            conclusion = cleaned
            isGeneratingConclusion = false
            statusLine = ""
            error = nil
            persistCurrentState()
            runStore = nil
            runSyncRoot = nil
            let ms = Int((ContinuousClock.now - started) / .milliseconds(1))
            Self.log.notice("Debate conclusion finished: \(cleaned.count, privacy: .public) characters, \(highlights.count, privacy: .public) highlights, \(ms, privacy: .public) ms.")
        } catch is CancellationError {
            // Handled by `cancel()`.
        } catch {
            guard generation == token else { return }
            isGeneratingConclusion = false
            statusLine = ""
            if conclusion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                conclusion = previous
            }
            if let aiError = error as? LibraryAIError {
                self.error = aiError.message(for: participant.provider)
            } else {
                self.error = "Couldn't finish the Conclusion Doc. Check your connection, then try again."
            }
            persistCurrentState()
            runStore = nil
            runSyncRoot = nil
            let code = (error as? LibraryAIError)?.code ?? GranolaController.errorKind(error)
            Self.log.error("Debate conclusion stopped: \(code, privacy: .public).")
        }
    }

    private func persistCurrentState() {
        guard let path = sourcePath else { return }
        if let localStore = runStore ?? store(), !completedTurns.isEmpty {
            writeFinishedSnapshot(to: localStore, path: path)
        }
        syncState(force: true)
    }

    /// Stops an active debate or conclusion generation. Keeps any turns already completed in this run
    /// (with a quiet notice), or restores the earlier saved debate if nothing had arrived yet.
    func cancel() {
        generation += 1
        task?.cancel()
        task = nil
        transports = [:]
        activeSpeakers = []
        statusLine = ""
        if isGeneratingConclusion {
            isGeneratingConclusion = false
            conclusion = DebateEngine.cleanedConclusion(conclusion)
            persistCurrentState()
            runStore = nil
            runSyncRoot = nil
            return
        }
        guard isWorking else { return }
        isWorking = false

        turns.removeAll { $0.interrupted == true && $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        for index in turns.indices where turns[index].interrupted == true {
            if let participant = turns[index].speaker.participant {
                turns[index].text = DebateEngine.cleaned(turns[index].text, speaker: participant)
            }
        }
        let completed = completedTurns
        if runProducedTurn && completed.contains(where: { $0.speaker != .writer }) {
            turns = completed
            notice = Self.stoppedNotice
            if let store = runStore, let sourcePath {
                writeFinishedSnapshot(to: store, path: sourcePath)
            }
            syncState(force: true)
        } else if let saved = savedFinished {
            turns = saved.snapshot.turns
            focus = saved.snapshot.focus
            highlights = saved.snapshot.highlights ?? []
            conclusion = saved.snapshot.conclusion ?? ""
            if let store = runStore {
                write(snapshot: saved.snapshot, interrupted: nil, scope: saved.scope, to: store)
            }
            syncState(force: true)
        } else {
            turns = []
            highlights = []
            conclusion = ""
            if let store = runStore, let sourcePath {
                writeMessages([], scope: Self.scope(sourcePath, project: projectFolder), to: store)
            }
            if let sourcePath {
                removeSyncedFile(path: sourcePath, in: runSyncRoot)
            }
        }
        runStore = nil
        runSyncRoot = nil
    }

    /// Forgets the in-memory debate (library switch or app lock); its saved record stays on disk.
    func reset() {
        generation += 1
        syncLoadGeneration += 1
        task?.cancel()
        task = nil
        transports = [:]
        runStore = nil
        runSyncRoot = nil
        savedFinished = nil
        seenStamps = [:]
        loadedFromSyncPath = nil
        isWorking = false
        isGeneratingConclusion = false
        isRemoteWorking = false
        isRemoteGeneratingConclusion = false
        isDownloading = false
        statusLine = ""
        activeSpeakers = []
        turns = []
        highlights = []
        conclusion = ""
        focus = ""
        error = nil
        notice = nil
        missingKeys = []
        sourcePath = nil
        projectFolder = nil
    }

    /// Keep as Note: clears the in-memory debate and deletes both its local and synced records.
    func forget() {
        let currentStore = store(), currentSyncRoot = syncRoot, path = sourcePath
        reset()
        guard let path else { return }
        if let currentStore {
            writeMessages([], scope: Self.scope(path, project: nil), to: currentStore)
        }
        removeSyncedFile(path: path, in: currentSyncRoot)
    }

    /// Synchronously restores any device-local record when a note opens (fast first paint before
    /// `loadSynced(path:)` checks `.ecpad/debates/` off the main actor).
    func noteOpened(path: String) {
        guard !isLocallyBusy, sourcePath != path else { return }
        isRemoteWorking = false
        isRemoteGeneratingConclusion = false
        isDownloading = false
        loadedFromSyncPath = nil
        guard let record = store()?.record(Self.scope(path)),
              case .noteDebate(_, let project) = record.scope else { return }
        let finished = record.messages.last { $0.interrupted != true }.flatMap { DebateSnapshot.decode($0.text) }
        let partial = record.messages.last.flatMap { $0.interrupted == true ? DebateSnapshot.decode($0.text) : nil }
        guard let shown = finished ?? partial, !shown.turns.isEmpty else { return }
        missingKeys = []
        sourcePath = path
        projectFolder = project
        focus = shown.focus
        turns = shown.turns
        highlights = shown.highlights ?? []
        conclusion = shown.conclusion ?? ""
        error = finished == nil ? Self.interruptedMessage : nil
        notice = finished != nil && partial != nil ? Self.newerStoppedNotice : nil
    }

    /// Reads `<library>/.ecpad/debates/<key>.json` off the main actor and updates state for `path`.
    /// Never overwrites a locally running debate on this device.
    func loadSynced(path: String) async {
        guard !isLocallyBusy, let root = syncRoot else { return }
        syncLoadGeneration += 1
        let loadToken = syncLoadGeneration
        await syncWrites?.value
        guard !isLocallyBusy, syncLoadGeneration == loadToken, syncRoot == root else { return }
        let (read, stamp) = await Task.detached(priority: .userInitiated) {
            (DebateStore.read(path: path, in: root), DebateStore.stamp(path: path, in: root))
        }.value
        guard !isLocallyBusy, syncLoadGeneration == loadToken, syncRoot == root else { return }
        seenStamps[path] = stamp
        applySyncedRead(read, path: path)
    }

    /// Reloads `path`'s synced debate only if its on-disk stamp changed since this device last read
    /// or wrote it (judged against `seenStamps`, never an echo of our own writes).
    func reloadIfChangedElsewhere(path: String) async {
        guard !isLocallyBusy, let root = syncRoot else { return }
        await syncWrites?.value
        guard !isLocallyBusy, syncRoot == root else { return }
        let currentStamp = await Task.detached(priority: .utility) {
            DebateStore.stamp(path: path, in: root)
        }.value
        guard !isLocallyBusy, syncRoot == root else { return }
        guard currentStamp != (seenStamps[path] ?? .none) else { return }
        await loadSynced(path: path)
    }

    /// Follows a renamed or moved note (both local record and synced `.ecpad/debates/` file).
    func noteMoved(from old: String, to new: String) {
        if let store = store(), let record = store.record(Self.scope(old)),
           case .noteDebate(_, let project) = record.scope {
            do { try store.moveRecord(record.scope, to: Self.scope(new, project: project)) } catch {
                Self.log.error("Note debate not moved: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
            }
        }
        remapSynced([(from: old, to: new)])
        if sourcePath == old { sourcePath = new }
        if loadedFromSyncPath == old { loadedFromSyncPath = new }
    }

    /// Moves synced `.ecpad/debates/` files for a batch of note renames / folder moves.
    func remapSynced(_ moves: [(from: String, to: String)]) {
        let pairs = moves.filter { $0.from != $0.to }
        guard !pairs.isEmpty, let root = syncRoot else { return }
        for pair in pairs {
            seenStamps.removeValue(forKey: pair.from)
            seenStamps.removeValue(forKey: pair.to)
        }
        enqueueSyncWrite(in: root) { root in
            var stamps: [(String, DebateStamp)] = []
            for pair in pairs {
                do {
                    if try DebateStore.move(from: pair.from, to: pair.to, in: root) {
                        stamps.append((pair.to, DebateStore.stamp(path: pair.to, in: root)))
                    }
                } catch {
                    Self.log.error("Synced debate move failed: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
                }
            }
            return stamps
        }
    }

    /// Removes synced `.ecpad/debates/` files for permanently deleted notes (Empty Trash).
    func removeSynced(_ paths: [String]) {
        guard !paths.isEmpty, let root = syncRoot else { return }
        for path in paths { seenStamps.removeValue(forKey: path) }
        enqueueSyncWrite(in: root) { root in
            for path in paths {
                do { try DebateStore.remove(path: path, in: root) } catch {
                    Self.log.error("Synced debate remove failed: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
                }
            }
            return paths.map { ($0, DebateStamp.none) }
        }
    }

    /// Waits for the in-flight debate task and queued sync writes (tests).
    func finish() async {
        await task?.value
        await syncWrites?.value
    }

    func waitForSyncWrites() async {
        await syncWrites?.value
    }

    // MARK: Applying Synced State

    private func applySyncedRead(_ read: DebateRead, path: String) {
        switch read {
        case .downloading:
            sourcePath = path
            isDownloading = true
            isRemoteWorking = false
            loadedFromSyncPath = path
        case .file(let file):
            isDownloading = false
            loadedFromSyncPath = path
            sourcePath = path
            projectFolder = file.project
            focus = file.focus
            turns = file.turns
            highlights = file.highlights ?? []
            conclusion = file.conclusion ?? ""
            missingKeys = []
            let isFresh = now().timeIntervalSince(file.modified) < Self.remoteRunningStaleAfter
            let remoteActive = file.isRunning && isFresh
            let remoteConclusion = (file.isGeneratingConclusion == true) && isFresh
            isRemoteWorking = remoteActive
            isRemoteGeneratingConclusion = remoteConclusion
            if remoteActive || remoteConclusion {
                statusLine = file.statusLine
                activeSpeakers = remoteActive ? Set(file.activeSpeakers) : []
                error = nil
                notice = nil
            } else {
                statusLine = ""
                activeSpeakers = []
                if file.isRunning {
                    // Other device stopped updating before finishing: keep completed turns cleanly.
                    turns = turns.filter { $0.interrupted != true }
                    error = turns.isEmpty ? Self.interruptedMessage : nil
                    notice = turns.isEmpty ? nil : Self.stoppedNotice
                } else {
                    error = file.error
                    notice = file.notice
                }
            }
        case .none:
            isDownloading = false
            isRemoteWorking = false
            isRemoteGeneratingConclusion = false
            if loadedFromSyncPath == path {
                // Debate was removed on the other device (e.g. Keep as Note).
                loadedFromSyncPath = nil
                if sourcePath == path {
                    turns = []
                    highlights = []
                    conclusion = ""
                    focus = ""
                    statusLine = ""
                    activeSpeakers = []
                    error = nil
                    notice = nil
                }
            }
        case .unreadable:
            isDownloading = false
            isRemoteWorking = false
            isRemoteGeneratingConclusion = false
            Self.log.error("Synced debate file unreadable or from a newer schema; left untouched.")
        }
    }

    // MARK: Execution

    private func resolveTransports() -> [DebateParticipant: Stream]? {
        var resolved: [DebateParticipant: Stream] = [:]
        var missing: [AIProvider] = []
        for participant in DebateParticipant.allCases {
            if let stream = streamProvider(participant) {
                resolved[participant] = stream
            } else {
                missing.append(participant.provider)
            }
        }
        guard missing.isEmpty else {
            missingKeys = missing
            error = nil
            return nil
        }
        return resolved
    }

    private func runInitialRounds(material: String, focus: String, persona: AIPersona,
                                  streams: [DebateParticipant: Stream], token: Int) async {
        let started = ContinuousClock.now
        turns = []
        do {
            // Round 1: independent blind takes streamed in parallel.
            statusLine = "Fable 5.2 and Google Neon are writing their opening takes…"
            try await runParallelOpening(material: material, focus: focus, persona: persona,
                                         streams: streams, token: token)
            guard generation == token else { return }

            // Round 2: sequential rebuttal (Fable 5.2 challenges Neon, then Neon answers).
            statusLine = "Fable 5.2 is challenging Google Neon…"
            syncState(force: true)
            try await runTurn(participant: .fable, round: 2, phase: .rebuttal, material: material,
                              focus: focus, interjection: nil, persona: persona, streams: streams, token: token)
            guard generation == token else { return }

            statusLine = "Google Neon is answering Fable 5.2…"
            syncState(force: true)
            try await runTurn(participant: .neon, round: 2, phase: .rebuttal, material: material,
                              focus: focus, interjection: nil, persona: persona, streams: streams, token: token)
            guard generation == token else { return }

            // Round 3: the crux (Fable 5.2 then Google Neon).
            statusLine = "Fable 5.2 is naming the crux…"
            syncState(force: true)
            try await runTurn(participant: .fable, round: 3, phase: .crux, material: material,
                              focus: focus, interjection: nil, persona: persona, streams: streams, token: token)
            guard generation == token else { return }

            statusLine = "Google Neon is naming the crux…"
            syncState(force: true)
            try await runTurn(participant: .neon, round: 3, phase: .crux, material: material,
                              focus: focus, interjection: nil, persona: persona, streams: streams, token: token)
            guard generation == token else { return }

            finishRun(started: started, inputChars: material.count)
        } catch is CancellationError {
            // Handled by `cancel()`.
        } catch let failure as TurnFailure {
            handleFailure(failure.error, participant: failure.participant, token: token)
        } catch {
            handleFailure(error, participant: nil, token: token)
        }
    }

    private func runFollowUpRound(round: Int, interjection: String, material: String, focus: String,
                                  persona: AIPersona, streams: [DebateParticipant: Stream], token: Int) async {
        let started = ContinuousClock.now
        do {
            statusLine = interjection.isEmpty
                ? "Fable 5.2 is pushing the debate further…"
                : "Fable 5.2 is responding to your steer…"
            syncState(force: true)
            try await runTurn(participant: .fable, round: round, phase: .followUp, material: material,
                              focus: focus, interjection: interjection, persona: persona, streams: streams, token: token)
            guard generation == token else { return }

            statusLine = "Google Neon is answering Fable 5.2…"
            syncState(force: true)
            try await runTurn(participant: .neon, round: round, phase: .followUp, material: material,
                              focus: focus, interjection: interjection, persona: persona, streams: streams, token: token)
            guard generation == token else { return }

            finishRun(started: started, inputChars: material.count)
        } catch is CancellationError {
            // Handled by `cancel()`.
        } catch let failure as TurnFailure {
            handleFailure(failure.error, participant: failure.participant, token: token)
        } catch {
            handleFailure(error, participant: nil, token: token)
        }
    }

    private struct TurnFailure: Error {
        let participant: DebateParticipant
        let error: Error
    }

    /// Streams both models' blind Round 1 opening takes concurrently so neither anchors on the other.
    private func runParallelOpening(material: String, focus: String, persona: AIPersona,
                                    streams: [DebateParticipant: Stream], token: Int) async throws {
        let fableTurn = DebateTurn(round: 1, phase: .opening, speaker: .fable, text: "", interrupted: true)
        let neonTurn = DebateTurn(round: 1, phase: .opening, speaker: .neon, text: "", interrupted: true)
        turns.append(contentsOf: [fableTurn, neonTurn])
        syncState(force: true)

        try await withThrowingTaskGroup(of: Void.self) { group in
            for (participant, turnID) in [(DebateParticipant.fable, fableTurn.id), (DebateParticipant.neon, neonTurn.id)] {
                guard let stream = streams[participant] else { continue }
                let request = AICachedRequest(
                    system: DebateEngine.system(for: participant, persona: persona),
                    material: material,
                    question: DebateEngine.question(for: participant, phase: .opening, focus: focus, transcript: [])
                )
                group.addTask { @MainActor in
                    try await self.streamIntoTurn(id: turnID, participant: participant, request: request,
                                                  stream: stream, token: token)
                }
            }
            try await group.waitForAll()
        }
    }

    private func runTurn(participant: DebateParticipant, round: Int, phase: DebatePhase, material: String,
                         focus: String, interjection: String?, persona: AIPersona,
                         streams: [DebateParticipant: Stream], token: Int) async throws {
        guard let stream = streams[participant] else { return }
        let prior = completedTurns
        let turn = DebateTurn(round: round, phase: phase, speaker: DebateSpeaker(participant), text: "", interrupted: true)
        turns.append(turn)
        let request = AICachedRequest(
            system: DebateEngine.system(for: participant, persona: persona),
            material: material,
            question: DebateEngine.question(for: participant, phase: phase, focus: focus,
                                            transcript: prior, interjection: interjection)
        )
        try await streamIntoTurn(id: turn.id, participant: participant, request: request, stream: stream, token: token)
    }

    private func streamIntoTurn(id: UUID, participant: DebateParticipant, request: AICachedRequest,
                                stream: Stream, token: Int) async throws {
        requests += 1
        activeSpeakers.insert(participant)
        defer { activeSpeakers.remove(participant) }

        let pacer = StreamPacer { [weak self] batch in
            guard let self, self.generation == token,
                  let index = self.turns.firstIndex(where: { $0.id == id }) else { return }
            self.runProducedTurn = true
            self.turns[index].text += batch
            self.checkpoint(force: false)
            self.syncState(force: false)
        }
        do {
            for try await piece in stream(request) {
                guard generation == token else { throw CancellationError() }
                pacer.add(piece)
            }
            pacer.flush()
            guard generation == token else { throw CancellationError() }
            if let index = turns.firstIndex(where: { $0.id == id }) {
                let cleaned = DebateEngine.cleaned(turns[index].text, speaker: participant)
                guard !cleaned.isEmpty else { throw TurnFailure(participant: participant, error: LibraryAIError.invalidResponse) }
                turns[index].text = cleaned
                turns[index].interrupted = nil
                runProducedTurn = true
                checkpoint(force: true)
                syncState(force: true)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let failure as TurnFailure {
            throw failure
        } catch {
            throw TurnFailure(participant: participant, error: error)
        }
    }

    private func finishRun(started: ContinuousClock.Instant, inputChars: Int) {
        isWorking = false
        statusLine = ""
        activeSpeakers = []
        error = nil
        if let store = runStore, let sourcePath {
            writeFinishedSnapshot(to: store, path: sourcePath)
        }
        syncState(force: true)
        runStore = nil
        runSyncRoot = nil
        let ms = Int((ContinuousClock.now - started) / .milliseconds(1))
        let stats = DebateEngine.stats(turns: completedTurns)
        Self.log.notice("Note debate finished: \(inputChars, privacy: .public) input characters, \(stats.rounds, privacy: .public) rounds, \(stats.words, privacy: .public) words, \(ms, privacy: .public) ms.")
    }

    private func handleFailure(_ failure: Error, participant: DebateParticipant?, token: Int) {
        guard generation == token else { return }
        isWorking = false
        statusLine = ""
        activeSpeakers = []
        turns.removeAll { $0.interrupted == true }
        let message: String
        if let aiError = failure as? LibraryAIError, let participant {
            message = aiError.message(for: participant.provider)
        } else if let aiError = failure as? LibraryAIError {
            message = aiError.localizedDescription
        } else if let participant {
            message = "\(participant.name) stopped before finishing. Check your connection, then try again."
        } else {
            message = "The debate stopped. Check your connection, then try again."
        }
        if turns.isEmpty, let saved = savedFinished {
            turns = saved.snapshot.turns
            focus = saved.snapshot.focus
            notice = Self.newerStoppedNotice
        }
        error = message
        if let store = runStore, let sourcePath, !completedTurns.isEmpty {
            writeFinishedSnapshot(to: store, path: sourcePath)
        }
        syncState(force: true)
        runStore = nil
        runSyncRoot = nil
        let code = (failure as? LibraryAIError)?.code ?? GranolaController.errorKind(failure)
        Self.log.error("Note debate stopped: \(code, privacy: .public).")
    }

    // MARK: Persistence (Local + iCloud Sync)

    static func scope(_ path: String, project: String? = nil) -> ConversationScope {
        .noteDebate(path: path, project: project)
    }

    private func loadSavedFinished(path: String, from store: ConversationStore?) -> (snapshot: DebateSnapshot, scope: ConversationScope)? {
        guard let record = store?.record(Self.scope(path)),
              let finished = record.messages.last(where: { $0.interrupted != true }),
              let snapshot = DebateSnapshot.decode(finished.text) else { return nil }
        return (snapshot, record.scope)
    }

    private func checkpoint(force: Bool) {
        let now = ContinuousClock.now
        guard let store = runStore, let sourcePath else { return }
        if !force, let last = lastCheckpoint, now - last < Self.checkpointInterval { return }
        lastCheckpoint = now
        let snapshot = DebateSnapshot(focus: focus, turns: turns,
                                      highlights: highlights.isEmpty ? nil : highlights,
                                      conclusion: conclusion.isEmpty ? nil : conclusion)
        let scope = savedFinished?.scope ?? Self.scope(sourcePath, project: projectFolder)
        write(snapshot: savedFinished?.snapshot, interrupted: snapshot, scope: scope, to: store)
    }

    private func syncState(force: Bool) {
        let clock = ContinuousClock.now
        guard let root = runSyncRoot ?? syncRoot, let sourcePath else { return }
        if !force, let last = lastSyncCheckpoint, clock - last < Self.syncCheckpointInterval { return }
        lastSyncCheckpoint = clock
        let file = DebateFile(
            note: sourcePath,
            project: projectFolder,
            modified: now(),
            focus: focus,
            turns: turns,
            isRunning: isWorking,
            statusLine: statusLine,
            activeSpeakers: DebateParticipant.allCases.filter { activeSpeakers.contains($0) },
            error: error,
            notice: notice,
            highlights: highlights.isEmpty ? nil : highlights,
            conclusion: conclusion.isEmpty ? nil : conclusion,
            isGeneratingConclusion: isGeneratingConclusion ? true : nil,
            writerDeviceID: deviceID
        )
        loadedFromSyncPath = sourcePath
        enqueueSyncWrite(in: root) { root in
            do {
                try DebateStore.write(file, in: root)
                return [(sourcePath, DebateStore.stamp(path: sourcePath, in: root))]
            } catch {
                Self.log.error("Synced debate write failed: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
                return []
            }
        }
    }

    private func removeSyncedFile(path: String, in root: URL?) {
        guard let root else { return }
        enqueueSyncWrite(in: root) { root in
            do { try DebateStore.remove(path: path, in: root) } catch {
                Self.log.error("Synced debate remove failed: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
            }
            return [(path, DebateStamp.none)]
        }
    }

    /// Runs `.ecpad/debates/` writes serially off the main actor so ordering (checkpoint → finish →
    /// move/remove) is preserved and the main thread never blocks on FileCoordinator.
    private func enqueueSyncWrite(in root: URL, operation: @escaping @Sendable (URL) -> [(String, DebateStamp)]) {
        let previous = syncWrites
        syncWrites = Task { [weak self] in
            await previous?.value
            let stamps = await Task.detached(priority: .utility) { operation(root) }.value
            guard let self, self.syncRoot == root else { return }
            for (path, stamp) in stamps {
                self.seenStamps[path] = stamp
            }
        }
    }

    private func writeFinishedSnapshot(to store: ConversationStore, path: String) {
        let snapshot = DebateSnapshot(focus: focus, turns: completedTurns,
                                      highlights: highlights.isEmpty ? nil : highlights,
                                      conclusion: conclusion.isEmpty ? nil : conclusion)
        guard !snapshot.turns.isEmpty else { return }
        write(snapshot: snapshot, interrupted: nil, scope: Self.scope(path, project: projectFolder), to: store)
    }

    private func write(snapshot finished: DebateSnapshot?, interrupted: DebateSnapshot?,
                       scope: ConversationScope, to store: ConversationStore) {
        var messages: [ChatMessage] = []
        if let finished, let json = finished.encoded() {
            messages.append(ChatMessage(role: .assistant, text: json))
        }
        if let interrupted, let json = interrupted.encoded() {
            messages.append(ChatMessage(role: .assistant, text: json, interrupted: true))
        }
        writeMessages(messages, scope: scope, to: store)
    }

    private func writeMessages(_ messages: [ChatMessage], scope: ConversationScope, to store: ConversationStore) {
        do { try store.saveRecord(scope, messages: messages) } catch {
            Self.log.error("Note debate not saved: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
        }
    }
}
