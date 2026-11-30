import Foundation

/// When EC Pad is locked. Pure (no LocalAuthentication, no clock): the caller
/// reports launches, absences and successful authentications.
struct LockPolicy: Equatable {
    /// "Require Touch ID / Face ID".
    private(set) var enabled: Bool
    private(set) var isLocked: Bool
    private var awaySince: Date?
    let relockAfter: TimeInterval

    /// At launch the app is locked whenever the setting is on.
    init(enabled: Bool, relockAfter: TimeInterval = AppSettings.relockAfter) {
        self.enabled = enabled
        self.isLocked = enabled
        self.relockAfter = relockAfter
    }

    /// The app went to the background / stopped being active.
    mutating func wentAway(at date: Date) {
        if awaySince == nil { awaySince = date }
    }

    /// Back in the foreground: lock if we were away at least `relockAfter`.
    mutating func cameBack(at date: Date) {
        defer { awaySince = nil }
        guard enabled, let since = awaySince else { return }
        if date.timeIntervalSince(since) >= relockAfter { isLocked = true }
    }

    /// A successful authentication.
    mutating func unlocked() { isLocked = false }

    /// Turning the setting off needs a fresh authentication; turning it on doesn't.
    func needsAuthentication(toSet newValue: Bool) -> Bool { enabled && !newValue }

    /// Returns false (and changes nothing) when authentication was required but not given.
    @discardableResult
    mutating func setEnabled(_ newValue: Bool, authenticated: Bool) -> Bool {
        if needsAuthentication(toSet: newValue) && !authenticated { return false }
        enabled = newValue
        if !newValue { isLocked = false }
        return true
    }
}
