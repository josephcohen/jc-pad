import Darwin
import Foundation

/// How long launch takes, for the installed app's log (category `library`, numbers only): the
/// process's start as the kernel recorded it, and each milestone logged once per process.
enum LaunchClock {
    enum Milestone: String, CaseIterable { case firstNoteShown = "first note shown", firstScanPublished = "first scan published" }

    /// When this process started (`kinfo_proc`), or the first time this is read if that fails.
    static let processStart: Date = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return Date() }
        let started = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: TimeInterval(started.tv_sec) + TimeInterval(started.tv_usec) / 1_000_000)
    }()

    /// Milliseconds since the process started.
    static func sinceStart(_ now: Date = Date()) -> Int { Int(now.timeIntervalSince(processStart) * 1000) }

    @MainActor private static var logged: Set<Milestone> = []

    /// Logs `milestone` the first time it is reached in this process (`detail`: counts only).
    @MainActor static func reached(_ milestone: Milestone, detail: String = "") {
        guard logged.insert(milestone).inserted else { return }
        let ms = sinceStart()
        LibraryStore.log.notice("launch: \(milestone.rawValue, privacy: .public) \(ms, privacy: .public) ms after process start\(detail, privacy: .public)")
    }
}
