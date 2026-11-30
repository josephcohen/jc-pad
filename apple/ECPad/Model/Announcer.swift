import SwiftUI

/// VoiceOver hears what happened where nothing moves the cursor (2026-11-14): Claude's answer
/// arriving or failing, Claude filing the open note, a save failing. Posted by the model where the
/// state changes, never from view bodies, and spaced at least `spacing` apart: messages that come
/// quicker wait their turn (in order; the same message twice in a row is said once).
@MainActor
final class Announcer {
    static let shared = Announcer()
    static let spacing: Duration = .milliseconds(300)

    /// How a message reaches VoiceOver (tests replace it with a spy).
    var post: (String) -> Void = { AccessibilityNotification.Announcement($0).post() }
    private var waiting: [String] = []
    private var lastPost: ContinuousClock.Instant?
    private var drain: Task<Void, Never>?

    func announce(_ message: String) {
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty, waiting.last != message else { return }
        waiting.append(message)
        postNext()
    }

    private func postNext() {
        guard drain == nil, !waiting.isEmpty else { return }
        let now = ContinuousClock.now
        if let lastPost, now - lastPost < Self.spacing {
            let wait = Self.spacing - (now - lastPost)
            drain = Task { [weak self] in
                try? await Task.sleep(for: wait)
                self?.drain = nil
                self?.postNext()
            }
            return
        }
        lastPost = now
        post(waiting.removeFirst())
        postNext()
    }
}
