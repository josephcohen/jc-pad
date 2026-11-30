import Foundation
import Observation

/// Sends a note's selection (or current paragraph) to Personal OS smart capture.
/// The note is never modified; the token is read only when sending or testing.
@MainActor
@Observable
final class PersonalOSCaptureController {
    static let originKey = "ecpad.personalOS.origin"

    private(set) var isWorking = false
    private(set) var status: String?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private let client: (String) throws -> any PersonalOSCaptureTransport
    @ObservationIgnored private let readToken: () -> String?
    @ObservationIgnored private let writeToken: (String) -> Bool
    @ObservationIgnored private let defaults: UserDefaults
    /// The build's default origin (Info.plist `JCPadAPIBase`), used until an origin is saved.
    @ObservationIgnored var fallbackOrigin: () -> String = { PersonalOSOrigin.bundled() }
    /// Every status of a send (sending, result, error), for the editor's footer.
    @ObservationIgnored var onSendStatus: (String) -> Void = { _ in }
    /// The origin or token was saved (Read Later and capture inbox runs that kept failing are tried again).
    @ObservationIgnored var onSettingsChange: () -> Void = {}

    init(client: @escaping (String) throws -> any PersonalOSCaptureTransport = { try PersonalOSCaptureClient(origin: $0) },
         readToken: @escaping () -> String? = { KeychainItem.personalOSCaptureToken.read() },
         saveToken: @escaping (String) -> Bool = { KeychainItem.personalOSCaptureToken.save($0) },
         defaults: UserDefaults = .standard) {
        self.client = client; self.readToken = readToken; self.writeToken = saveToken; self.defaults = defaults
    }

    /// The saved origin, else the build's default.
    var origin: String {
        let saved = defaults.string(forKey: Self.originKey) ?? ""
        return saved.isEmpty ? fallbackOrigin() : saved
    }

    /// Validates and stores the origin. Returns the normalized origin, or nil with a status message.
    @discardableResult
    func setOrigin(_ value: String) -> String? {
        do {
            let normalized = try PersonalOSOrigin.validated(value).absoluteString
            defaults.set(normalized, forKey: Self.originKey)
            onSettingsChange()
            return normalized
        } catch {
            cancel(); status = PersonalOSCaptureError.origin.localizedDescription
            return nil
        }
    }

    /// A request already on its way is left to finish (the new token applies to the next one).
    func saveToken(_ value: String) {
        let saved = writeToken(value)
        if saved { onSettingsChange() }
        if isWorking {
            status = saved ? "Token saved; the send in progress will finish." : "Could not save the token in Keychain."
        } else {
            cancel()
            status = saved ? "Token saved in Keychain." : "Could not save the token in Keychain."
        }
    }

    /// `onSent` runs once Personal OS has filed the text, even if a later send replaced this one.
    func send(text: String, url: String?, onSent: @escaping @MainActor (PersonalOSCaptureReply) -> Void = { _ in }) {
        run(working: "Sending to Personal OS…", reports: true) { transport, token in
            let reply = try await transport.capture(text: text, url: url, token: token)
            onSent(reply)
            return "Sent to Personal OS as \(Self.article(reply.type)) \(reply.type)"
        }
    }

    func testConnection() {
        run(working: "Testing…") { transport, token in
            try await transport.check(token: token)
            return "Connected"
        }
    }

    func fail(_ message: String) { cancel(); status = message }

    func cancel(clearStatus: Bool = false) {
        generation += 1
        work?.cancel()
        work = nil
        if clearStatus { status = nil }
        else if isWorking { status = "Stopped. Nothing was sent." }
        isWorking = false
    }

    private func run(working: String, reports: Bool = false,
                     _ operation: @escaping (any PersonalOSCaptureTransport, String) async throws -> String) {
        cancel(clearStatus: true)
        let report: (String) -> Void = { [weak self] message in
            self?.status = message
            if reports { self?.onSendStatus(message) }
        }
        let transport: any PersonalOSCaptureTransport
        do { transport = try client(origin) } catch { report(message(for: error)); return }
        guard let token = readToken(), !token.isEmpty else { report(PersonalOSCaptureError.noToken.localizedDescription); return }
        let captured = generation
        isWorking = true
        report(working)
        work = Task { [weak self] in
            let result: String
            do { result = try await operation(transport, token) }
            catch {
                guard let self, self.generation == captured else { return }
                self.isWorking = false
                report(self.message(for: error))
                return
            }
            guard let self, self.generation == captured, !Task.isCancelled else { return }
            self.isWorking = false
            report(result)
        }
    }

    private func message(for error: Error) -> String {
        (error as? PersonalOSCaptureError ?? .transport).localizedDescription
    }

    nonisolated static func article(_ word: String) -> String {
        word.first.map { "aeiou".contains($0.lowercased()) } == true ? "an" : "a"
    }

    /// The selection, or the paragraph holding the caret when nothing is selected; trimmed.
    nonisolated static func pickText(_ text: String, selection: NSRange) -> String {
        let ns = text as NSString
        let location = min(max(selection.location, 0), ns.length)
        let range = selection.length > 0 && NSMaxRange(selection) <= ns.length
            ? selection
            : ns.paragraphRange(for: NSRange(location: location, length: 0))
        return ns.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
