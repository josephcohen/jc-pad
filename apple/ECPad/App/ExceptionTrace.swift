#if DEBUG
import Foundation
import ObjectiveC
import OSLog

/// Debug builds only: every Objective-C exception is logged with its reason and the frames that
/// raised it, at the moment it is thrown. AppKit catches the ones raised inside a drag session and
/// the system log redacts their reason (2026-10-25: "Canceling drag because exception was raised
/// during a dragging session"), so without this `log show` cannot say why. Installed once at
/// bootstrap; the previous preprocessor (none, normally) still runs.
enum ExceptionTrace {
    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "exceptions")
    nonisolated(unsafe) private static var previous: objc_exception_preprocessor?
    nonisolated(unsafe) private static var installed = false
    /// The last exception seen (tests).
    nonisolated(unsafe) private(set) static var last: (name: String, reason: String)?

    static func install() {
        guard !installed else { return }
        installed = true
        previous = objc_setExceptionPreprocessor { exception in
            ExceptionTrace.record(exception)
            return ExceptionTrace.previous?(exception) ?? exception
        }
    }

    private static func record(_ exception: Any) {
        let name = (exception as? NSException)?.name.rawValue ?? String(describing: type(of: exception))
        let reason = (exception as? NSException)?.reason ?? ""
        last = (name, reason)
        let frames = Thread.callStackSymbols.dropFirst(3).prefix(18).joined(separator: "\n")
        log.error("Exception \(name, privacy: .public): \(reason, privacy: .public)\n\(frames, privacy: .public)")
    }
}
#endif
