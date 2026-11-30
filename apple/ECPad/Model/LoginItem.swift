#if os(macOS)
import Foundation
import Observation
import OSLog
import ServiceManagement

/// What `LoginItem` needs from ServiceManagement: `SMAppService.mainApp`, or a stand-in in tests.
protocol LoginItemService: AnyObject {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
    /// System Settings › General › Login Items.
    func openLoginItemsSettings()
}

extension SMAppService: LoginItemService {
    func openLoginItemsSettings() { SMAppService.openSystemSettingsLoginItems() }
}

/// Settings › Writing › Open at Login (Mac). EC Pad itself is the login item (`SMAppService.mainApp`,
/// sandbox-safe). The first launch of a build with this setting turns it on once; from then on the
/// writer's choice stands (`preferenceKey` records that a choice exists), and the toggle shows what
/// the system reports, including when System Settings still has to approve it.
@MainActor
@Observable
final class LoginItem {
    static let preferenceKey = "ecpad.openAtLogin"
    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "login-item")

    enum Status: Equatable {
        /// Registered and allowed.
        case on
        /// Not registered.
        case off
        /// Registered, waiting for (or turned off in) System Settings › General › Login Items.
        case needsApproval
        /// The system can't find this copy of EC Pad to register.
        case unavailable
    }

    private(set) var status: Status = .off
    private(set) var error: String?
    @ObservationIgnored private let service: LoginItemService
    @ObservationIgnored private let defaults: UserDefaults

    init(service: LoginItemService = SMAppService.mainApp, defaults: UserDefaults = .standard) {
        self.service = service
        self.defaults = defaults
    }

    /// The toggle: on while registered, also while approval is pending.
    var isOn: Bool { status == .on || status == .needsApproval }

    /// At launch: with no choice recorded yet (first launch of this build, or ever), register once
    /// and record "on"; with one recorded, change nothing and only read the status.
    func applyDefault() {
        guard defaults.object(forKey: Self.preferenceKey) == nil else { return refresh() }
        defaults.set(true, forKey: Self.preferenceKey)
        apply(true)
    }

    /// The writer's choice, remembered so a later launch never overrides it.
    func setOn(_ on: Bool) {
        defaults.set(on, forKey: Self.preferenceKey)
        apply(on)
    }

    func refresh() { status = Self.status(service.status) }

    func openLoginItemsSettings() { service.openLoginItemsSettings() }

    private func apply(_ on: Bool) {
        error = nil
        let current = service.status
        do {
            if on && current != .enabled && current != .requiresApproval { try service.register() }
            if !on && current != .notRegistered && current != .notFound { try service.unregister() }
        } catch {
            Self.log.error("Login item \(on ? "register" : "unregister", privacy: .public) failed: code \((error as NSError).code, privacy: .public).")
            self.error = on ? "EC Pad couldn't be added to your login items." : "EC Pad couldn't be removed from your login items."
        }
        refresh()
    }

    static func status(_ status: SMAppService.Status) -> Status {
        switch status {
        case .enabled: .on
        case .requiresApproval: .needsApproval
        case .notRegistered: .off
        case .notFound: .unavailable
        @unknown default: .unavailable
        }
    }

    /// The line under the toggle, or nil when there is nothing to add.
    var note: String? {
        if let error { return error }
        switch status {
        case .needsApproval: return "Allow EC Pad in System Settings › General › Login Items to open it at login."
        case .unavailable: return "Open at login isn't available for this copy of EC Pad."
        case .on, .off: return nil
        }
    }
}
#endif
