import XCTest

extension XCTestCase {
    /// Meeting import tests share isolated state paths and a model with no live AI requests.
    @MainActor
    func meetingAppModel(support: URL, granola: GranolaController, libraryAI: LibraryAIController? = nil, lock: AppLock? = nil) -> AppModel {
        let ai = libraryAI ?? LibraryAIController(requestProvider: { _ in nil },
            location: { _ in support.appendingPathComponent("ai/index.json") },
            projectSynthesis: ProjectSynthesisController(automatic: false),
            projectKinds: ProjectKindController(delay: .seconds(60)))
        addTeardownBlock { @MainActor in ai.cancel(); ai.projectKinds.cancel() }
        return AppModel(lock: lock ?? AppLock(enabled: false), granola: granola,
                        connectionURL: { _ in support.appendingPathComponent("connections.json") },
                        libraryAI: ai, pinsURL: { _ in support.appendingPathComponent("pins.json") },
                        journalURL: { _ in support.appendingPathComponent("journal.json") },
                        claudeNotesURL: { _ in support.appendingPathComponent("claude.json") },
                        draftsURL: { _ in support.appendingPathComponent("drafts") })
    }
}
