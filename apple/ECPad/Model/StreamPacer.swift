import Foundation

/// Claude's streamed reply arrives in small pieces, often 20 or more a second; showing each one
/// re-renders the pane and lays its text out again. The pacer passes them on together: the first
/// piece at once, then at most one batch per `interval` while more arrive, and `flush()` passes on
/// whatever is left (a stream's end never waits, so its tail is never lost). One per stream; the
/// owner's `deliver` checks that the stream is still current (a stopped one delivers nothing).
@MainActor
final class StreamPacer {
    /// About 14 updates a second: smooth to read, a fraction of the per-piece work.
    nonisolated static let interval: Duration = .milliseconds(70)

    private let interval: Duration
    private let deliver: (String) -> Void
    private var pending = ""
    private var last: ContinuousClock.Instant?
    private var scheduled: Task<Void, Never>?

    init(interval: Duration = StreamPacer.interval, deliver: @escaping (String) -> Void) {
        self.interval = interval
        self.deliver = deliver
    }

    /// A piece arrived: passed on now when the last batch is `interval` old, else with the next batch.
    func add(_ piece: String) {
        guard !piece.isEmpty else { return }
        pending += piece
        guard let last else { return flush() }
        let due = last + interval
        guard ContinuousClock.now < due else { return flush() }
        guard scheduled == nil else { return }
        scheduled = Task { [weak self] in
            try? await Task.sleep(until: due, clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Passes on everything not yet passed on (the stream ended).
    func flush() {
        scheduled?.cancel()
        scheduled = nil
        guard !pending.isEmpty else { return }
        last = .now
        let batch = pending
        pending = ""
        deliver(batch)
    }
}
