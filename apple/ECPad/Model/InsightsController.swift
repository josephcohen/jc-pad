import Foundation
import Observation
import OSLog

/// The Insights page's data: loaded from `insights.json` beside the Library AI index, written on
/// the Mac after an analysis completes (then at most once a day) or on Refresh insights. The Mac
/// also copies what the page shows into the library (`SharedInsights`, `.ecpad/insights.json`) so
/// the iPhone, which never writes insights, reads the Mac's latest through iCloud Drive and keeps
/// the last one it read. Same privacy as Library AI: on per library, logs counts only.
@MainActor
@Observable
final class InsightsController {
    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "ai-insights")
    private(set) var state = InsightsState()
    private(set) var isWorking = false
    private(set) var status: String?
    private(set) var error: String?
    @ObservationIgnored weak var ai: LibraryAIController?
    @ObservationIgnored private var url: URL?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private let now: () -> Date
    /// The wait after an analysis completes before a due run starts, so a burst of edits and
    /// their follow-up analyses settle first.
    @ObservationIgnored private let delay: Duration
    /// iOS: the page shows the Mac's copy from the library; the Mac writes that copy.
    let readsFromMac: Bool
    /// iOS: iCloud Drive is still downloading the Mac's copy (the last one read stays shown).
    private(set) var isDownloadingFromMac = false
    @ObservationIgnored private var library: URL?
    @ObservationIgnored private let readShared: @Sendable (URL) -> SharedInsights.ReadResult
    @ObservationIgnored private var sharing: Task<Void, Never>?
    @ObservationIgnored private var reading: Task<Void, Never>?
    /// Mac: the Personal OS match of each person, by name, for the shared copy (nil: the people
    /// directory has not been read yet).
    @ObservationIgnored var personalOSLinks: ([PersonTrend]) -> [String: PersonalOSLink]? = { _ in nil }
    /// From Claude items dismissed on this device (beside the cache at `url`); nil without a library.
    private(set) var dismissals: ClaudeNoteDismissals?
    /// Mac: Discuss under a From Claude item (wired by the conversations); nil hides Discuss.
    var onDiscuss: ((ClaudeNote) -> Void)?

    init(now: @escaping () -> Date = Date.init, delay: Duration = .seconds(60), readsFromMac: Bool = InsightsController.isPhoneOrPad,
         readShared: @escaping @Sendable (URL) -> SharedInsights.ReadResult = { SharedInsights.read($0) }) {
        self.now = now
        self.delay = delay
        self.readsFromMac = readsFromMac
        self.readShared = readShared
    }

    nonisolated static var isPhoneOrPad: Bool {
        #if os(iOS)
        true
        #else
        false
        #endif
    }

    /// A new library (or model): the cache for it, or nothing. Cancels work for the old one.
    /// Mac: the library's shared copy is brought up to date with the cache. iOS: the last copy
    /// read from the Mac (kept at `url`), then the library's copy is read again.
    func load(_ url: URL?, model: String, library: URL? = nil) {
        cancel()
        self.url = url
        self.library = library
        error = nil
        status = nil
        isDownloadingFromMac = false
        dismissals = url.map { ClaudeNoteDismissals(url: ClaudeNoteDismissals.url(besideInsights: $0)) }
        if readsFromMac {
            state = url.flatMap { try? MaterializedFile.read($0) }.flatMap(SharedInsights.decode)?.state ?? InsightsState(model: model)
            reloadFromMac()
        } else {
            state = url.map { InsightsState.load($0, model: model) } ?? InsightsState(model: model)
            share(state)
        }
    }

    /// Mac: copies what the page shows into the library, off the main thread (a coordinated write
    /// waits on iCloud Drive), one write after another.
    private func share(_ state: InsightsState) {
        guard !readsFromMac, let library, state.updated != nil else { return }
        let previous = sharing
        let log = Self.log
        let links = personalOSLinks(state.people)
        sharing = Task.detached(priority: .utility) {
            await previous?.value
            do {
                if try SharedInsights.write(state, to: library, links: links) { log.info("Shared insights written.") }
            } catch {
                log.error("Shared insights not written: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
            }
        }
    }

    /// Mac: the Personal OS people directory was read: the shared copy gets their names and links.
    func shareLinks() { share(state) }

    func migrateJournal(path: String, days: [String: String]) {
        state.migrateJournal(path: path, days: days)
        if let url {
            if readsFromMac, let shared = SharedInsights(state), let data = try? JSONEncoder().encode(shared) {
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: url, options: .atomic)
            } else if !readsFromMac {
                try? state.save(url)
            }
        }
        share(state)
    }

    /// Mac: waits for the last shared write (tests).
    func finishSharing() async { await sharing?.value }

    /// iOS: reads the Mac's copy from the library again, off the main thread. A newer copy
    /// replaces the page and is kept as the last one read; a placeholder asks iCloud to download
    /// it; no copy, or one of another schema, leaves the page as it is.
    func reloadFromMac() {
        guard readsFromMac, let library else { return }
        let read = readShared
        let token = generation
        reading?.cancel()
        reading = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { read(library) }.value
            guard let self, self.generation == token, self.library == library else { return }
            self.apply(result)
        }
    }

    /// iOS: reads again, then every 2 s while iCloud downloads, for at most a minute.
    func refreshFromMac() async {
        for _ in 0..<30 {
            reloadFromMac()
            await reading?.value
            guard isDownloadingFromMac, !Task.isCancelled else { return }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func apply(_ result: SharedInsights.ReadResult) {
        switch result {
        case .available(let shared):
            isDownloadingFromMac = false
            guard SharedInsights(state) != shared else { return }
            state = shared.state
            if let url, let data = try? JSONEncoder().encode(shared) {
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: url, options: .atomic)
            }
            Self.log.info("Insights read from the Mac's copy.")
        case .downloading:
            isDownloadingFromMac = true
        case .missing:
            isDownloadingFromMac = false
        }
    }

    /// Lock, turning Library AI off, Pause or a library change: stop, keep what is shown.
    func cancel() {
        generation += 1
        pending?.cancel()
        pending = nil
        work?.cancel()
        work = nil
        if isWorking { isWorking = false; status = nil }
    }

    /// Due after an analysis completes: never written, last written before today, or without
    /// today's picks (tried once a launch, so an unusable reply does not repeat all day).
    var isDue: Bool {
        guard let updated = state.updated else { return true }
        if !Calendar.current.isDate(updated, inSameDayAs: now()) { return true }
        let today = WrittenDate.day(now())
        return state.todayDay != today && picksTriedDay != today
    }
    /// The day a run last set out to write the picks (this launch).
    @ObservationIgnored private var picksTriedDay: String?

    /// Called when Library AI finishes a run (or finds nothing to do): writes insights once a day,
    /// `delay` later. A newer call restarts the wait. `immediately` (the page opened, the app came
    /// forward on a new day): no wait, so the day's picks are written while the page is read.
    func runIfDue(immediately: Bool = false) {
        guard isDue, !isWorking else { return }
        pending?.cancel()
        let delay = immediately ? .zero : delay
        pending = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.isDue else { return }
            self.pending = nil
            self.start(force: false)
        }
    }

    /// Refresh insights: every section is written again.
    func refresh() { start(force: true) }

    /// From Claude as the page shows it: the state's items less those dismissed on this device.
    var fromClaude: [ClaudeNote] {
        guard let dismissals else { return state.fromClaude }
        return state.fromClaude.filter { !dismissals.contains($0) }
    }

    /// For You Today as the page shows it: the state's picks less those dismissed on this device.
    var today: [DailyPick] {
        guard let dismissals else { return state.today }
        return state.today.filter { !dismissals.contains($0) }
    }

    /// The picks were written for an earlier day (the Mac has not written today's yet).
    var picksAreFromEarlierDay: Bool {
        guard let day = state.todayDay else { return false }
        return day != WrittenDate.day(now())
    }

    /// Hides a pick on this device for good; the state (and the shared copy) keep it.
    func dismiss(_ pick: DailyPick) {
        do { try dismissals?.dismiss(pick) } catch {
            Self.log.error("Pick dismissal not saved: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
        }
    }

    /// Hides a From Claude item on this device for good; the state (and the shared copy) keep it.
    func dismiss(_ note: ClaudeNote) {
        do { try dismissals?.dismiss(note) } catch {
            Self.log.error("From Claude dismissal not saved: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
        }
    }

    /// Passages written on this day of the month in earlier months and years (local, no request).
    var onThisDay: [InsightQuote] {
        guard let ai else { return [] }
        return Insights.onThisDay(ai.chunks, today: WrittenDate.day(now()))
    }

    /// The page can ask for new insights: Mac, Library AI on and not paused, passages analyzed.
    var canRefresh: Bool {
        #if os(macOS)
        guard let ai else { return false }
        return ai.enabled && !ai.paused && ai.isUnlocked && ai.analyzedPassages > 0 && !isWorking
        #else
        false
        #endif
    }

    private func start(force: Bool) {
        #if os(macOS)
        guard let ai, let url, ai.enabled, !ai.paused, ai.isUnlocked, ai.analyzedPassages > 0, !isWorking || force else { return }
        guard let request = ai.structuredClient(), let thinking = ai.structuredClient(role: .thinking) else {
            error = LibraryAIError.noKey.localizedDescription; return
        }
        cancel()
        let token = generation
        let input = InsightsEngine.Input(chunks: ai.chunks, summaries: ai.state.summaries, folders: ai.folders, today: now(),
                                         thinkingModel: ai.models.thinking, persona: ai.persona)
        let previous = state
        picksTriedDay = WrittenDate.day(now())
        isWorking = true
        error = nil
        status = "Writing insights…"
        Self.log.notice("Insights run started: \(input.chunks.count, privacy: .public) passages, forced=\(force, privacy: .public).")
        work = Task { [weak self] in
            do {
                let next = try await InsightsEngine(structured: request, thinking: thinking).run(input, previous: previous, force: force,
                    isCurrent: { [weak self] in self?.isCurrent(token) == true },
                    publish: { [weak self] next, status in
                        guard let self, self.isCurrent(token) else { throw CancellationError() }
                        try next.save(url)
                        self.state = next
                        self.status = status
                        self.share(next)
                    })
                guard let self, self.isCurrent(token) else { return }
                self.state = next
                self.share(next)
                self.isWorking = false
                self.status = nil
            } catch is CancellationError {
                // A newer run, a lock or a library change owns the state; this reply is dropped.
            } catch {
                guard let self, self.generation == token else { return }
                self.isWorking = false
                self.status = nil
                self.error = error.localizedDescription
                Self.log.error("Insights run stopped: \((error as? LibraryAIError)?.code ?? "connection or storage", privacy: .public).")
            }
        }
        #endif
    }

    private func isCurrent(_ token: Int) -> Bool {
        guard generation == token, let ai else { return false }
        return ai.enabled && !ai.paused && ai.isUnlocked
    }
}
