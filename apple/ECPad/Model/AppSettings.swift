import Foundation

/// Behavior constants (not visual: those live in Theme.swift).
enum AppSettings {
    /// Away this long (app in the background / not active) and the lock comes back.
    static let relockAfter: TimeInterval = 5 * 60
    /// iPhone: in the background longer than this and coming back shows Home (2026-11-19; Eddie:
    /// “the main screen upon opening should be the home screen”). `AppModel.showsHomeAfterAway`.
    static let homeAfterAway: TimeInterval = 10 * 60
    /// Granola: notes are filed into folders after creation, so look back this far every sync.
    static let granolaLookbackDays = 60
    /// Granola: background sync interval while the app runs (Mac).
    static let granolaSyncInterval: TimeInterval = 15 * 60
    /// Granola: coming back to the app syncs only when no sync finished in this long (Mac).
    static let granolaReturnSyncQuiet: TimeInterval = 5 * 60
    /// Notes longer than this (UTF-16 units) update the word count after a pause, not per keystroke.
    static let liveStatsLimit = 50_000
    static let statsIdleDelay: Duration = .milliseconds(300)
}
