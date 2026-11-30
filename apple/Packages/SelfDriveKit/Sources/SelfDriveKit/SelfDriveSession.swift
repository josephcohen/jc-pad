// The self-driving loop's state on this device: the feedback list and the Changelog built from
// it, the draft and the answers being typed, what is loading or failed, and the screen recorder.
// One per app (the host keeps it in a static). The network goes through SelfDriveBackend, made
// fresh from the settings for every action, so a key added in Settings works at once.
import Foundation
import Observation

/// Whether this device can send feedback.
public enum SelfDriveConnection: Equatable, Sendable {
    /// Not checked yet.
    case unknown
    /// A backend address and an app key are there (not a promise the key is right).
    case ready
    case needsSetup(SelfDriveSetupProblem)
}

@MainActor
@Observable
public final class SelfDriveSession {
    /// Makes the backend for one action, or throws `SelfDriveError.notConfigured`.
    public typealias BackendProvider = @MainActor () throws -> any SelfDriveBackend

    /// Names this app's state on the device (the slug of the project the agent works on).
    public let projectSlug: String

    public private(set) var items: [FeedbackItem] = []
    public private(set) var isLoading = false
    /// True once a load has succeeded.
    public private(set) var hasLoaded = false
    public private(set) var isSending = false
    /// The last failure, for the person; cleared by the next success.
    public var error: String?
    /// The feedback box (Send Feedback and the top of the Changelog).
    public var draft = ""
    /// Answers being typed, by the id of the item that asked.
    public var answers: [String: String] = [:]
    public private(set) var connection: SelfDriveConnection = .unknown

    /// Presented by `selfDriveEnabled` on the root view.
    public var showFeedback = false
    public var showChangelog = false

    /// The bundled builds (newest first) and the running build.
    public var builds: [ChangelogBuild]
    public var runningBuild: Int

    let platform: String
    let appVersion: String
    private let backendProvider: BackendProvider
    @ObservationIgnored private var refresher: Task<Void, Never>?
    let recorder: SelfDriveRecorder

    /// The app's session: reads the bundled Changelog.json, the running build and the version
    /// from the main bundle, and the backend address and app key from Settings when it needs them.
    public convenience init(projectSlug: String) {
        self.init(projectSlug: projectSlug, builds: nil, runningBuild: nil, backend: nil)
    }

    /// For tests and previews: fixed builds, and a backend of your own.
    public init(projectSlug: String, builds: [ChangelogBuild]?, runningBuild: Int?,
                platform: String = SelfDriveEnvironment.platform, appVersion: String? = nil,
                backend: BackendProvider?) {
        self.projectSlug = projectSlug
        self.builds = builds ?? SelfDriveChangelog.bundled()
        self.runningBuild = runningBuild ?? SelfDriveChangelog.runningBuild()
        self.platform = platform
        self.appVersion = appVersion ?? SelfDriveEnvironment.appVersion()
        if let backend {
            self.backendProvider = backend
        } else {
            self.backendProvider = { try SelfDriveSession.liveBackend() }
        }
        self.recorder = SelfDriveRecorder()
        recorder.session = self
    }

    /// The real backend from this device's settings.
    public static func liveBackend() throws -> any SelfDriveBackend {
        switch SelfDriveConfiguration.resolve() {
        case .success(let endpoint): return SelfDriveClient(endpoint: endpoint)
        case .failure(let problem): throw SelfDriveError.notConfigured(problem)
        }
    }

    // MARK: Derived

    public var sections: ChangelogSections {
        ChangelogSections(items: items, builds: SelfDriveChangelog.shown(builds, running: runningBuild))
    }

    public var canSend: Bool {
        !isSending && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// What is missing before feedback can be sent, when something is.
    public var setupProblem: SelfDriveSetupProblem? {
        if case .needsSetup(let problem) = connection { return problem }
        return nil
    }

    /// One line for Settings.
    public var connectionSummary: String {
        switch connection {
        case .unknown: return "Checking Personal OS\u{2026}"
        case .ready: return "Connected to Personal OS. Feedback goes to the agent's queue."
        case .needsSetup(let problem): return problem.statusLine
        }
    }

    // MARK: Actions

    /// Checks the settings (no request is made).
    public func refreshConnection() {
        do {
            _ = try backendProvider()
            connection = .ready
        } catch SelfDriveError.notConfigured(let problem) {
            connection = .needsSetup(problem)
        } catch {
            connection = .unknown
        }
    }

    /// The feedback list, newest first.
    public func load() async {
        guard let backend = makeBackend(reportingErrors: !hasLoaded) else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            items = try await backend.listFeedback()
            hasLoaded = true
            error = nil
        } catch {
            if Task.isCancelled { return }
            self.error = "Couldn't load your feedback. " + Self.message(error)
        }
    }

    /// While the Changelog is open: load now and every 30 seconds.
    public func startRefreshing() {
        refresher?.cancel()
        refresher = Task { [weak self] in
            while !Task.isCancelled {
                await self?.load()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    public func stopRefreshing() {
        refresher?.cancel()
        refresher = nil
    }

    /// Sends the draft. Returns true when it went.
    @discardableResult
    public func send() async -> Bool {
        guard canSend, let backend = makeBackend(reportingErrors: true) else { return false }
        isSending = true
        defer { isSending = false }
        do {
            try await backend.createFeedback(NewFeedback(text: draft, platform: platform, appVersion: appVersion))
            draft = ""
            error = nil
            await load()
            return true
        } catch {
            self.error = "Couldn't send. " + Self.message(error)
            return false
        }
    }

    /// Answers the agent's question on `item`: a new item with `replyTo`, which the backend uses
    /// to move the question back to Planned.
    @discardableResult
    public func answer(_ item: FeedbackItem) async -> Bool {
        let reply = (answers[item.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reply.isEmpty, !isSending, let backend = makeBackend(reportingErrors: true) else { return false }
        isSending = true
        defer { isSending = false }
        do {
            try await backend.createFeedback(NewFeedback(text: reply, platform: platform, appVersion: appVersion, replyTo: item.id))
            answers[item.id] = nil
            error = nil
            await load()
            return true
        } catch {
            self.error = "Couldn't send your answer. " + Self.message(error)
            return false
        }
    }

    /// The owner moves an item: Planned lets the agent act on it, Won't Do drops it.
    public func setStatus(_ item: FeedbackItem, _ status: FeedbackStatusChange) async {
        guard let backend = makeBackend(reportingErrors: true) else { return }
        do {
            try await backend.setStatus(id: item.id, to: status, resolution: nil)
            if let index = items.firstIndex(where: { $0.id == item.id }) { items[index].status = status.rawValue }
            error = nil
            await load()
        } catch {
            self.error = "Couldn't change the status. " + Self.message(error)
        }
    }

    /// A screen recording with what was said: the video first, then the item that points at it.
    func sendRecording(text: String, video: URL) async throws {
        let backend = try backendProvider()
        let path = try await backend.uploadVideo(at: video)
        let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
        try await backend.createFeedback(NewFeedback(text: said.isEmpty ? "(screen recording)" : said,
                                                     platform: platform, appVersion: appVersion, mediaPath: path))
        await load()
    }

    // MARK: Presentation

    public func openFeedback() {
        refreshConnection()
        showFeedback = true
    }

    public func openChangelog() {
        refreshConnection()
        showChangelog = true
    }

    /// Starts a screen recording with the microphone (ReplayKit), with drawing and tap rings.
    public func startRecording() {
        recorder.start()
    }

    public func stopRecording() {
        recorder.stop()
    }

    public var isRecording: Bool { recorder.isActive }

    /// The recorder's last problem (could not start, could not save, could not send).
    public var recordingError: String? { recorder.error }

    // MARK: Helpers

    private func makeBackend(reportingErrors: Bool) -> (any SelfDriveBackend)? {
        do {
            let backend = try backendProvider()
            connection = .ready
            return backend
        } catch SelfDriveError.notConfigured(let problem) {
            connection = .needsSetup(problem)
            if reportingErrors { error = problem.message }
            return nil
        } catch {
            if reportingErrors { self.error = Self.message(error) }
            return nil
        }
    }

    static func message(_ error: Error) -> String {
        (error as? SelfDriveError)?.message ?? SelfDriveError.transport.message
    }
}
