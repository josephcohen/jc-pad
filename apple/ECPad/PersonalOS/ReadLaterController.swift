import Foundation
import Observation

/// Read Later on the Mac: brings the Personal OS Read Later queue into `Read Later/` at launch,
/// every 15 minutes, on coming back to the app (unless a run finished in the last 5 minutes) and
/// on Sync Now (`AppModel.syncReadLater`). Runs that fail wait 30, 60, then 120 minutes (6 hours
/// when Personal OS has no Read Later API yet); Sync Now, a finished run or new capture settings
/// reset that. The capture token is read only when a run starts, never to render Settings.
@MainActor
@Observable
final class ReadLaterController {
    static let lastSyncKey = "ecpad.readLater.lastSync"
    static let importedKey = "ecpad.readLater.imported"

    private(set) var isSyncing = false
    private(set) var lastSync: Date?
    /// Articles imported into this library, all told (the ledger's count at the last run).
    private(set) var imported: Int
    /// The last run's failure, in plain words; nil after a run finishes.
    private(set) var lastError: String?
    /// The last run found no capture token (Settings says so in one line).
    private(set) var needsToken = false
    @ObservationIgnored private(set) var lastFinishedSync: Date?
    @ObservationIgnored private(set) var failures = 0
    /// Automatic runs wait until then after a failure.
    @ObservationIgnored private(set) var retryAfter: Date?
    /// The library whose first scan has finished (runs wait for it, so reconcile sees a real scan).
    @ObservationIgnored var scannedLibrary: URL?
    @ObservationIgnored private(set) var launchSyncedLibrary: URL?
    @ObservationIgnored var origin: () -> String = { "" }
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let transport: (String) throws -> any ReadLaterTransport
    @ObservationIgnored private let readToken: () -> String?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored var timeZone: TimeZone = .current

    init(transport: @escaping (String) throws -> any ReadLaterTransport = { try PersonalOSCaptureClient(origin: $0) },
         readToken: @escaping () -> String? = { KeychainItem.personalOSCaptureToken.read() },
         defaults: UserDefaults = .standard) {
        self.transport = transport
        self.readToken = readToken
        self.defaults = defaults
        lastSync = defaults.object(forKey: Self.lastSyncKey) as? Date
        imported = defaults.integer(forKey: Self.importedKey)
    }

    /// The wait after `failures` failed runs in a row.
    nonisolated static func backoff(failures: Int, error: Error) -> TimeInterval {
        if case PersonalOSCaptureError.status(404) = error { return 6 * 60 * 60 }
        return [30, 60, 120][min(max(failures, 1), 3) - 1] * 60
    }

    /// What Settings says about a failed run.
    nonisolated static func message(for error: Error) -> String {
        if case PersonalOSCaptureError.status(404) = error { return "Personal OS needs an update for Read Later." }
        if let error = error as? PersonalOSCaptureError { return error.localizedDescription }
        if let error = error as? SharedLibraryFileError { return error.localizedDescription }
        return "Couldn't save a Read Later note in the library."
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

    /// The origin or token was saved: a failing streak no longer holds automatic runs back.
    func settingsChanged() {
        failures = 0
        retryAfter = nil
        needsToken = false
    }

    /// One run into `files`. `explicit` (Sync Now) ignores the back-off. `didWrite` hears each new
    /// note's path as it is written; `finished` runs after a run that wrote anything.
    func sync(files: any ReadLaterFiles, libraryPaths: (live: Set<String>, trash: Set<String>)?, explicit: Bool,
              now: @escaping () -> Date = Date.init,
              canUseLibrary: @escaping @MainActor () -> Bool = { true },
              didWrite: @escaping @MainActor (String) -> Void = { _ in },
              finished: @escaping @MainActor () -> Void = {}) async {
        guard !isSyncing, canUseLibrary() else { return }
        let started = now()
        guard explicit || isDue(now: started) else {
            ReadLaterSync.log.info("Read Later sync skipped: waiting after \(self.failures, privacy: .public) failed runs.")
            return
        }
        guard let token = readToken(), !token.isEmpty else {
            needsToken = true
            lastError = nil
            return
        }
        needsToken = false
        let client: any ReadLaterTransport
        do { client = try transport(origin()) } catch {
            record(failure: PersonalOSCaptureError.origin, at: started)
            return
        }
        isSyncing = true
        defer { isSyncing = false }
        let sync = ReadLaterSync(transport: client, token: token, files: files, timeZone: timeZone)
        do {
            let report = try await sync.run(libraryPaths: libraryPaths, now: started,
                                            canContinue: { await MainActor.run { canUseLibrary() } },
                                            didWrite: { path in await MainActor.run { didWrite(path) } })
            guard let report else { return }   // the ledger is downloading: next run
            failures = 0
            retryAfter = nil
            lastError = nil
            lastSync = now()
            lastFinishedSync = lastSync
            imported = report.imported
            defaults.set(lastSync, forKey: Self.lastSyncKey)
            defaults.set(imported, forKey: Self.importedKey)
            ReadLaterSync.log.notice("Read Later sync finished: \(report.listed, privacy: .public) listed, \(report.written.count, privacy: .public) written, \(report.adopted, privacy: .public) adopted, \(report.moved, privacy: .public) moved, \(report.tombstoned, privacy: .public) tombstoned, \(report.waiting, privacy: .public) waiting for text, \(report.gaveUp, privacy: .public) given up, \(report.archived, privacy: .public) archived, \(report.imported, privacy: .public) imported in all.")
            if !report.written.isEmpty, canUseLibrary() { finished() }
        } catch {
            record(failure: error, at: started)
            if canUseLibrary() { finished() }
        }
    }

    private func record(failure error: Error, at date: Date) {
        failures += 1
        let wait = Self.backoff(failures: failures, error: error)
        retryAfter = date.addingTimeInterval(wait)
        lastError = Self.message(for: error)
        ReadLaterSync.log.error("Read Later sync failed (\(self.failures, privacy: .public) in a row, next automatic run in \(Int(wait / 60), privacy: .public) min): \(GranolaController.errorKind(error), privacy: .public).")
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
