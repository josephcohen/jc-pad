import Foundation
import Observation

@MainActor
@Observable
final class TranscriptSummaryController {
    private(set) var isWorking = false
    private(set) var status: String?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    func cancel(clearStatus: Bool = false) {
        generation += 1
        work?.cancel()
        work = nil
        if clearStatus { status = nil }
        else if isWorking { status = "Summary stopped. Your note is unchanged." }
        isWorking = false
    }

    func fail(_ message: String) { cancel(); status = message }

    func start(text: String, style: TranscriptSummaryStyle, request: @escaping AIRequest,
               isCurrent: @escaping () -> Bool, commit: @escaping (String) throws -> Void) {
        cancel(clearStatus: true)
        let sessions = TranscriptSections.pending(in: text)
        guard !sessions.isEmpty else { status = "No new content to summarize. Existing summaries are kept."; return }
        let token = generation
        isWorking = true
        status = "Summarizing with Claude…"
        work = Task { [weak self] in
            do {
                let current = { [weak self] in self?.generation == token && isCurrent() }
                var results: [(TranscriptSections.Session, String)] = []
                for session in sessions {
                    let summary = try await TranscriptSummaryEngine(request: request).summarize(session, style: style, isCurrent: current)
                    guard let self, current(), !Task.isCancelled else { throw CancellationError() }
                    results.append((session, summary))
                    self.status = "Summarized \(results.count) of \(sessions.count) sessions…"
                }
                guard let self, current(), !Task.isCancelled else { throw CancellationError() }
                try commit(TranscriptSections.insert(results, into: text, style: style))
                self.isWorking = false
                self.status = "Added \(sessions.count) \(sessions.count == 1 ? "summary" : "summaries") to this note."
            } catch {
                guard let self, self.generation == token else { return }
                self.isWorking = false
                self.status = error is CancellationError ? "The note changed. Summarize again when ready." : error.localizedDescription
            }
        }
    }
}
