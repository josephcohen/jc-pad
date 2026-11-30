import Foundation
import Observation

/// The capture inbox on the Mac: brings the backend's unfiled captures into `Captures/` at launch,
/// every 15 minutes, and on coming back to the app (unless a run finished in the last 5 minutes),
/// as Read Later does (`AppModel.syncCaptureInbox`). Runs that fail wait 30, 60, then 120 minutes;
/// a finished run or new capture settings reset that. The app key is read only when a run starts.
@MainActor
@Observable
final class CaptureInboxController {
    private(set) var isSyncing = false
    /// The last run's failure, in plain words; nil after a run finishes.
    private(set) var lastError: String?
    @ObservationIgnored private(set) var lastFinishedSync: Date?
    @ObservationIgnored private(set) var failures = 0
    /// Automatic runs wait until then after a failure.
    @ObservationIgnored private(set) var retryAfter: Date?
    /// The library whose first scan has finished (runs wait for it).
    @ObservationIgnored var scannedLibrary: URL?
    @ObservationIgnored private(set) var launchSyncedLibrary: URL?
    @ObservationIgnored var origin: () -> String = { "" }
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let transport: (String) throws -> any CaptureInboxTransport
    @ObservationIgnored private let readToken: () -> String?

    init(transport: @escaping (String) throws -> any CaptureInboxTransport = { try PersonalOSCaptureClient(origin: $0) },
         readToken: @escaping () -> String? = { KeychainItem.personalOSCaptureToken.read() }) {
        self.transport = transport
        self.readToken = readToken
    }

    /// The wait after `failures` failed runs in a row.
    nonisolated static func backoff(failures: Int) -> TimeInterval {
        let minutes: [TimeInterval] = [30, 60, 120]
        return minutes[min(max(failures, 1), minutes.count) - 1] * 60
    }

    /// An automatic run may start (no failing streak is waiting).
    func isDue(now: Date = Date()) -> Bool { retryAfter.map { now >= $0 } ?? true }

    /// The first scan of this library is in: the launch run, once per library open.
    func libraryScanned(_ root: URL) -> Bool {
        scannedLibrary = root
        guard launchSyncedLibrary != root else { return false }
        launchSyncedLibrary = root
        return true
    }

    /// The origin or key was saved: a failing streak no longer holds automatic runs back.
    func settingsChanged() {
        failures = 0
        retryAfter = nil
    }

    /// One run into `files`. `explicit` ignores the back-off. `didWrite` hears each new note's path
    /// and text as it is written; `finished` runs after a run that wrote anything.
    func sync(files: any CaptureInboxFiles, explicit: Bool = false,
              now: @escaping () -> Date = Date.init,
              canUseLibrary: @escaping @MainActor () -> Bool = { true },
              didWrite: @escaping @MainActor (String, String) -> Void = { _, _ in },
              finished: @escaping @MainActor () -> Void = {}) async {
        guard !isSyncing, canUseLibrary() else { return }
        let started = now()
        guard explicit || isDue(now: started) else {
            CaptureInboxSync.log.info("Capture inbox skipped: waiting after \(self.failures, privacy: .public) failed runs.")
            return
        }
        // No app key saved: nothing to ask the backend (Settings says how to add one).
        guard let token = readToken(), !token.isEmpty else { return }
        let client: any CaptureInboxTransport
        do { client = try transport(origin()) } catch {
            record(failure: PersonalOSCaptureError.origin, at: started)
            return
        }
        isSyncing = true
        defer { isSyncing = false }
        let sync = CaptureInboxSync(transport: client, token: token, files: files)
        do {
            let report = try await sync.run(canContinue: { await MainActor.run { canUseLibrary() } },
                                            didWrite: { path, content in await MainActor.run { didWrite(path, content) } })
            guard let report else { return }   // the ledger is downloading: next run
            failures = 0
            retryAfter = nil
            lastError = nil
            lastFinishedSync = now()
            CaptureInboxSync.log.notice("Capture inbox finished: \(report.listed, privacy: .public) listed, \(report.written.count, privacy: .public) written, \(report.adopted, privacy: .public) adopted, \(report.filed, privacy: .public) filed.")
            if !report.written.isEmpty, canUseLibrary() { finished() }
        } catch {
            record(failure: error, at: started)
            if canUseLibrary() { finished() }
        }
    }

    private func record(failure error: Error, at date: Date) {
        failures += 1
        let wait = Self.backoff(failures: failures)
        retryAfter = date.addingTimeInterval(wait)
        if let error = error as? PersonalOSCaptureError { lastError = error.localizedDescription }
        else if let error = error as? SharedLibraryFileError { lastError = error.localizedDescription }
        else { lastError = "Couldn't save a capture in the library." }
        CaptureInboxSync.log.error("Capture inbox failed (\(self.failures, privacy: .public) in a row, next automatic run in \(Int(wait / 60), privacy: .public) min): \(GranolaController.errorKind(error), privacy: .public).")
    }

    /// The periodic run is scheduled (tests).
    var isTimerScheduled: Bool { timer?.isValid == true }
    func stopTimer() { timer?.invalidate(); timer = nil }

    /// Every `AppSettings.granolaSyncInterval` while the app runs (Mac), with a minute's slack.
    func startTimer(_ tick: @escaping @MainActor () -> Void) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: AppSettings.granolaSyncInterval, repeats: true) { _ in
            MainActor.assumeIsolated { tick() }
        }
        timer?.tolerance = 60
    }
}
