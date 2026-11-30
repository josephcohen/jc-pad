import Foundation
import Observation

typealias LiveStream = (LiveRequest) -> AsyncThrowingStream<String, Error>

enum LivePauseReason: Equatable {
    case user, inactive, noteSwitch, locked, noKey, hourlyLimit
}

/// One open note's Live Version. Scheduling is policy-only (`LiveScheduler`); this controller
/// owns timers and a single provider stream, and hands generated text to the read-only pane.
@MainActor
@Observable
final class LiveVersionController {
    private(set) var sourcePath: String?
    private(set) var text = ""
    private(set) var streamingText = ""
    private(set) var isWorking = false
    private(set) var isWaiting = false
    private(set) var pauseReason: LivePauseReason?
    private(set) var error: String?
    private(set) var lastUpdated: Date?
    private(set) var model: LiveModel

    @ObservationIgnored var streamProvider: (LiveModel) -> LiveStream? = { _ in nil }
    @ObservationIgnored var persona: () -> AIPersona = { .default }
    @ObservationIgnored var onText: ((String, [NSRange], Bool) -> Void)?
    @ObservationIgnored var onPersist: (() -> Void)?
    @ObservationIgnored private let clock: @Sendable () -> Date
    @ObservationIgnored var schedule: (TimeInterval, @escaping @MainActor () -> Void) -> Task<Void, Never> = { delay, action in
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            action()
        }
    }
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var scheduler: LiveScheduler
    @ObservationIgnored private var generation = 0

    init(model: LiveModel = .opus, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.model = model
        self.clock = clock
        self.scheduler = LiveScheduler(clock: clock)
    }

    var displayedText: String { isWorking && !streamingText.isEmpty ? streamingText : text }
    var isOpen: Bool { sourcePath != nil }
    var requestStarts: [Date] { scheduler.requestStarts }

    var status: String {
        if pauseReason == .hourlyLimit { return "Live paused · hourly limit" }
        if pauseReason != nil { return "Live paused" }
        if isWorking { return "Updating…" }
        if isWaiting { return "Waiting for a pause…" }
        if error != nil { return "Update failed · retry on next edit" }
        return lastUpdated == nil ? "Ready" : "Updated"
    }

    /// Opens this note and requests immediately. A stored version is shown before the first byte.
    func open(path: String, note: String, stored: (session: LiveStoredSession, text: String)? = nil) {
        stopTasks()
        generation &+= 1
        sourcePath = path
        text = stored?.text ?? ""
        streamingText = ""
        isWorking = false
        isWaiting = false
        pauseReason = nil
        error = nil
        lastUpdated = stored?.session.updated
        scheduler = LiveScheduler(requestStarts: stored?.session.requestStarts ?? [], clock: clock)
        onText?(text, [], false)
        guard streamProvider(model) != nil else {
            scheduler.waitForProvider(text: note)
            pauseReason = .noKey
            return
        }
        perform(scheduler.open(text: note))
    }

    func sourceChanged(_ note: String) {
        guard sourcePath != nil, pauseReason == nil else { return }
        perform(scheduler.edited(note))
    }

    func selectModel(_ model: LiveModel) {
        guard self.model != model else { return }
        self.model = model
        model.save()
        guard sourcePath != nil else { onPersist?(); return }

        // A provider choice applies to the next byte shown. Abandon any old-provider stream,
        // preserve its pending source text, then restart through the ordinary throttle.
        pause(.user)
        guard streamProvider(model) != nil else {
            pauseReason = .noKey
            onPersist?()
            return
        }
        pauseReason = nil
        error = nil
        perform(scheduler.resume())
    }

    func pause(_ reason: LivePauseReason = .user) {
        guard sourcePath != nil else { return }
        stopTasks()
        generation &+= 1
        scheduler.paused()
        isWorking = false
        isWaiting = false
        streamingText = ""
        pauseReason = reason
        onText?(text, [], false)
        onPersist?()
    }

    func resume() {
        guard sourcePath != nil else { return }
        guard streamProvider(model) != nil else { pauseReason = .noKey; return }
        let clearLimit = pauseReason == .hourlyLimit
        pauseReason = nil
        error = nil
        perform(scheduler.resume(clearHourlyLimit: clearLimit))
    }

    /// Leaving the note pauses and forgets the in-memory view; its DraftStore folder remains.
    func close(reason: LivePauseReason = .noteSwitch) {
        pause(reason)
        sourcePath = nil
        text = ""
        streamingText = ""
    }

    func storedSession(now: Date? = nil) -> LiveStoredSession? {
        guard let sourcePath else { return nil }
        return LiveStoredSession(id: DraftStore.liveID(sourcePath: sourcePath), sourcePath: sourcePath,
                                 model: model, requestStarts: scheduler.requestStarts, updated: now ?? clock())
    }

    func finish() async { await task?.value }

    private func perform(_ action: LiveScheduler.Action) {
        switch action {
        case .none:
            break
        case .schedule(let delay):
            arm(after: delay)
        case .cancelAndSchedule(let delay):
            task?.cancel()
            task = nil
            generation &+= 1
            isWorking = false
            streamingText = ""
            onText?(text, [], false)
            arm(after: delay)
        case .pauseHourly:
            timer?.cancel()
            timer = nil
            isWaiting = false
            pauseReason = .hourlyLimit
            onPersist?()
        case .start:
            start()
        }
    }

    private func arm(after delay: TimeInterval) {
        timer?.cancel()
        isWaiting = true
        timer = schedule(delay) { [weak self] in
            guard let self else { return }
            self.timer = nil
            self.isWaiting = false
            self.perform(self.scheduler.timerFired())
        }
    }

    private func start() {
        guard let path = sourcePath, let stream = streamProvider(model) else {
            scheduler.failed()
            pauseReason = .noKey
            return
        }
        timer?.cancel()
        timer = nil
        isWaiting = false
        isWorking = true
        error = nil
        streamingText = ""
        generation &+= 1
        let token = generation
        let request = LiveVersionEngine.request(note: scheduler.requestText, previous: text, persona: persona())
        onPersist?() // persist the hourly start before awaiting the network
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            // The pieces reach the pane in batches (`StreamPacer`), the tail at the end.
            let pacer = StreamPacer { [weak self] batch in
                guard let self, self.generation == token, self.sourcePath == path else { return }
                self.streamingText += batch
                self.onText?(self.streamingText, [], true)
            }
            do {
                for try await piece in stream(request) {
                    guard !Task.isCancelled, self.generation == token, self.sourcePath == path else { return }
                    pacer.add(piece)
                }
                pacer.flush()
                guard !Task.isCancelled, self.generation == token, self.sourcePath == path,
                      !self.streamingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                let prior = self.text
                self.text = self.streamingText
                self.streamingText = ""
                self.isWorking = false
                self.lastUpdated = self.clock()
                self.onText?(self.text, LiveParagraphDiff.changedRanges(from: prior, to: self.text), false)
                self.onPersist?()
                self.perform(self.scheduler.finished())
            } catch {
                guard self.generation == token, self.sourcePath == path, !Task.isCancelled else { return }
                self.scheduler.failed()
                self.streamingText = ""
                self.isWorking = false
                self.error = (error as? LibraryAIError)?.message(for: self.model.provider)
                    ?? (error as? LocalizedError)?.errorDescription ?? "The live version could not be updated."
                self.onText?(self.text, [], false)
            }
        }
    }

    private func stopTasks() {
        timer?.cancel()
        timer = nil
        task?.cancel()
        task = nil
    }
}
