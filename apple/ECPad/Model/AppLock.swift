import Foundation
import LocalAuthentication
import Observation

/// How the lock opens: the system's Touch ID / Face ID (with the account password or device
/// passcode as its fallback), or EC Pad's own password, which the Mac's password never opens.
enum LockMethod: String, CaseIterable, Identifiable {
    case system, password
    var id: String { rawValue }
}

/// Touch ID / Face ID, or an EC Pad password, in front of the whole app. Timing and state rules
/// live in `LockPolicy`; this adds LocalAuthentication, the password (`LockPassword` digest in
/// the Keychain) and the persisted settings.
@MainActor
@Observable
final class AppLock {
    static let settingKey = "ecpad.requireAuth"
    static let methodKey = "ecpad.lock.method"

    private(set) var policy: LockPolicy
    private(set) var isAuthenticating = false
    /// Last failure worth showing on the lock screen (cancel is not shown).
    private(set) var message: String?
    /// The chosen way in; `usesPassword` says which is in force.
    private(set) var method: LockMethod
    /// An EC Pad password is set.
    private(set) var hasPassword: Bool
    /// Wrong passwords in a row since the last success (each adds a short wait).
    private(set) var failedAttempts = 0
    /// Called once each time the app unlocks (and at launch when the lock is off).
    @ObservationIgnored var onUnlock: (() -> Void)?
    /// Stands in for LocalAuthentication (tests); nil asks the system.
    @ObservationIgnored private let authenticator: ((String) async -> Bool)?
    @ObservationIgnored private let passwords: LockPasswordStore
    @ObservationIgnored private let defaults: UserDefaults

    /// `enabled` overrides the stored setting; `relockAfter`, `authenticate` and `passwords` are for tests.
    init(defaults: UserDefaults = .standard, enabled: Bool? = nil, relockAfter: TimeInterval = AppSettings.relockAfter,
         authenticate: ((String) async -> Bool)? = nil, passwords: LockPasswordStore = .keychain) {
        let stored = defaults.object(forKey: Self.settingKey) == nil || defaults.bool(forKey: Self.settingKey)
        policy = LockPolicy(enabled: enabled ?? stored, relockAfter: relockAfter)
        authenticator = authenticate
        self.passwords = passwords
        self.defaults = defaults
        method = defaults.string(forKey: Self.methodKey).flatMap(LockMethod.init) ?? .system
        hasPassword = passwords.read() != nil
    }

    var isLocked: Bool { policy.isLocked }
    var isEnabled: Bool { policy.enabled }
    /// The EC Pad password is what opens the lock (chosen, and set).
    var usesPassword: Bool { method == .password && hasPassword }

    /// "Touch ID", "Face ID", "Optic ID", or the passcode fallback's name.
    static var biometryName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .touchID: return "Touch ID"
        case .faceID: return "Face ID"
        case .opticID: return "Optic ID"
        default:
            #if os(macOS)
            return "Password"
            #else
            return "Passcode"
            #endif
        }
    }

    /// Menu label for the system method: "Require Touch ID" etc.
    static var settingLabel: String { "Require \(biometryName)" }
    /// The same as a Settings row, in sentence case: "Require Touch ID", "Require password".
    static var settingRowLabel: String {
        let name = biometryName
        return "Require " + (name.hasSuffix(" ID") ? name : name.lowercased())
    }
    /// Settings row label for the method in force.
    var label: String { usesPassword ? "Require password" : Self.settingRowLabel }

    func wentAway() { policy.wentAway(at: Date()) }

    /// Returns true when this return locked the app.
    @discardableResult
    func cameBack() -> Bool {
        let was = policy.isLocked
        policy.cameBack(at: Date())
        return policy.isLocked && !was
    }

    /// The system prompt (no-op while the EC Pad password is in force: `unlock(password:)` then).
    func unlock() {
        guard policy.isLocked, !isAuthenticating, !usesPassword else { return }
        Task {
            if await authenticate(reason: "Unlock your notes") { finishUnlock() }
        }
    }

    /// The lock screen's password. True when it opened the lock; a wrong one waits a little
    /// longer each time (0.5 s per failure, at most 5 s) and says so.
    @discardableResult
    func unlock(password: String) async -> Bool {
        guard policy.isLocked, !isAuthenticating, usesPassword else { return false }
        isAuthenticating = true
        defer { isAuthenticating = false }
        guard verify(password) else {
            failedAttempts += 1
            message = "Wrong password."
            try? await Task.sleep(for: .milliseconds(min(5000, 500 * failedAttempts)))
            return false
        }
        failedAttempts = 0
        finishUnlock()
        return true
    }

    /// Setting toggle. Turning it off asks for authentication first: the system prompt, or
    /// (EC Pad password in force) `password`, which the settings collect.
    func setEnabled(_ on: Bool, password: String? = nil) {
        guard on != policy.enabled else { return }
        Task {
            var ok = true
            if policy.needsAuthentication(toSet: on) {
                ok = usesPassword ? verify(password ?? "") : await authenticate(reason: "Turn off \(Self.settingLabel)")
                if usesPassword && !ok { message = "Wrong password." }
            }
            if policy.setEnabled(on, authenticated: ok) { defaults.set(on, forKey: Self.settingKey) }
        }
    }

    /// Sets (or changes) the EC Pad password and makes it the way in. A set password must be
    /// confirmed by `current`. False (with `message`) when refused or not saved.
    @discardableResult
    func setPassword(_ new: String, current: String? = nil) -> Bool {
        guard new.count >= LockPassword.minimumLength else {
            message = "Use at least \(LockPassword.minimumLength) characters."
            return false
        }
        if hasPassword, !verify(current ?? "") {
            message = "Wrong password."
            return false
        }
        guard let encoded = LockPassword.encode(new), passwords.write(encoded) else {
            message = "The password couldn't be saved."
            return false
        }
        hasPassword = true
        setMethod(.password)
        message = nil
        return true
    }

    /// Back to the system's Touch ID / password, confirmed by the EC Pad password (when one is
    /// set); the EC Pad password is forgotten. False (with `message`) when refused.
    @discardableResult
    func useSystemUnlock(password: String? = nil) -> Bool {
        if hasPassword, !verify(password ?? "") {
            message = "Wrong password."
            return false
        }
        _ = passwords.write("")
        hasPassword = false
        setMethod(.system)
        message = nil
        return true
    }

    private func setMethod(_ next: LockMethod) {
        method = next
        defaults.set(next.rawValue, forKey: Self.methodKey)
    }

    private func verify(_ password: String) -> Bool {
        guard let encoded = passwords.read() else { return false }
        return LockPassword.verify(password, against: encoded)
    }

    func unlockedWithoutPrompt() {
        guard !policy.isLocked else { return }
        onUnlock?()
    }

    private func finishUnlock() {
        policy.unlocked()
        message = nil
        onUnlock?()
    }

    private func authenticate(reason: String) async -> Bool {
        if let authenticator { return await authenticator(reason) }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // No passcode / password at all: the device itself is unprotected, so the lock can't be enforced.
            if (error as? LAError)?.code == .passcodeNotSet { return true }
            message = error?.localizedDescription
            return false
        }
        isAuthenticating = true
        defer { isAuthenticating = false }
        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            return ok
        } catch let e as LAError where [.userCancel, .appCancel, .systemCancel].contains(e.code) {
            return false
        } catch {
            message = error.localizedDescription
            return false
        }
    }
}
