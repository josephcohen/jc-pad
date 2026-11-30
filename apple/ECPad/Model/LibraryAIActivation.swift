import Foundation
import OSLog

/// Explicit one-time setup requested by a local launcher. The secret is removed
/// from the process environment immediately and never stored in defaults or logs.
@MainActor
final class LibraryAIActivation {
    static let argument = "--enable-library-ai"
    static let environmentKey = "EC_PAD_AI_SETUP_KEY"
    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "ai-activation")
    private var pending: Bool
    private var key: String?

    init(arguments: [String], environment: [String: String]) {
        pending = arguments.contains(Self.argument)
        key = pending ? environment[Self.environmentKey] : nil
    }

    static func fromProcess() -> LibraryAIActivation {
        let activation = LibraryAIActivation(arguments: ProcessInfo.processInfo.arguments,
                                             environment: ProcessInfo.processInfo.environment)
        unsetenv(environmentKey)
        return activation
    }

    /// Do not bypass the app lock or carry authorization to a later library.
    @discardableResult
    func apply(ready: Bool, configure: (String) -> Bool, enable: () -> Bool) -> Bool {
        guard pending, ready else { return false }
        pending = false
        defer { key = nil }
        if let key, !key.isEmpty, !configure(key) {
            Self.log.error("Requested Library AI setup could not save its connection.")
            return false
        }
        guard enable() else {
            Self.log.error("Requested Library AI setup could not enable this library.")
            return false
        }
        Self.log.notice("Requested Library AI setup enabled for the selected library.")
        return true
    }
}
