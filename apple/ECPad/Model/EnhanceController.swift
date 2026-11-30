import Foundation
import Observation
import OSLog

/// One Enhance Selection request: the passage, the note around it and the instruction go to the
/// thinking model, and the rewrite streams in. Nothing is written here: the app applies `result`
/// when the writer clicks Replace or Insert Below. Replies are never stored or logged.
@MainActor
@Observable
final class EnhanceController {
    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "ai-enhance")

    private(set) var isWorking = false
    /// The rewrite so far, while it streams.
    private(set) var streamingText = ""
    /// The finished rewrite (nil while working, after an error or a cancel).
    private(set) var result: String?
    /// A fixed message (never provider text); nil after a success.
    var error: String?
    /// The last request failed for want of a Claude key (the popover links to Settings).
    private(set) var needsKey = false
    /// The instruction of the last request (Try Again repeats it).
    private(set) var instruction = ""

    /// The thinking model's stream (nil without a key); read only when a request starts.
    @ObservationIgnored var streamProvider: () -> ChatEngine.Stream? = { nil }
    @ObservationIgnored var persona: () -> AIPersona = { .default }
    @ObservationIgnored private var note = ""
    @ObservationIgnored private var selection = ""
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Rewrites `selection` (a passage of `note`) as `instruction` asks; an empty instruction asks
    /// for `EnhanceEngine.defaultInstruction`. A request in flight is dropped first.
    func begin(note: String, selection: String, instruction: String) {
        guard !selection.isEmpty else { return }
        let typed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        cancel()
        self.note = note
        self.selection = selection
        self.instruction = typed.isEmpty ? EnhanceEngine.defaultInstruction : typed
        request()
    }

    /// The same passage and instruction again.
    func retry() {
        guard !selection.isEmpty, !isWorking else { return }
        cancel()
        request()
    }

    /// Stops the request in progress; what had arrived is dropped, and so is any earlier result.
    func cancel() {
        generation += 1
        task?.cancel()
        task = nil
        isWorking = false
        streamingText = ""
        result = nil
    }

    /// Forgets the passage and everything about it (a new popover).
    func reset() {
        cancel()
        error = nil
        needsKey = false
        instruction = ""
        note = ""
        selection = ""
    }

    /// Waits for the request in progress (tests).
    func finish() async { await task?.value }

    private func request() {
        error = nil
        needsKey = false
        guard let stream = streamProvider() else {
            error = LibraryAIError.noKey.localizedDescription
            needsKey = true
            return
        }
        let messages = EnhanceEngine.messages(note: note, selection: selection, instruction: instruction)
        let system = EnhanceEngine.system(persona: persona())
        streamingText = ""
        isWorking = true
        generation += 1
        let token = generation
        let started = ContinuousClock.now
        task = Task { [weak self] in
            do {
                for try await piece in stream(system, messages) {
                    guard let self, self.generation == token else { return }
                    self.streamingText += piece
                }
                guard let self, self.generation == token, !Task.isCancelled else { return }
                let rewrite = self.streamingText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rewrite.isEmpty else { throw LibraryAIError.invalidResponse }
                self.result = rewrite
                self.streamingText = ""
                self.isWorking = false
                let ms = Int((ContinuousClock.now - started) / .milliseconds(1))
                Self.log.notice("Enhance: \(rewrite.count, privacy: .public) characters, \(ms, privacy: .public) ms.")
            } catch {
                guard let self, self.generation == token, !(error is CancellationError) else { return }
                self.streamingText = ""
                self.isWorking = false
                let problem = error as? LibraryAIError
                self.error = problem?.localizedDescription ?? "Claude could not be reached. Check your connection and try again."
                Self.log.error("Enhance stopped: \(problem?.code ?? "connection", privacy: .public).")
            }
        }
    }
}
