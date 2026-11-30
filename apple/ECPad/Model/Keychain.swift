import Foundation
import LocalAuthentication
import OSLog
import Security

/// A single secret in the app's default keychain (generic password). Values are
/// never written to UserDefaults, files or logs.
struct KeychainItem: Sendable {
    let service: String
    let account: String
    let synchronizable: Bool

    init(service: String, account: String, synchronizable: Bool = false) {
        self.service = service
        self.account = account
        self.synchronizable = synchronizable
    }

    static let libraryAIKey = KeychainItem(service: "com.eddie.ecpad.library-ai", account: "api-key", synchronizable: true)

    static let googleAIKey = KeychainItem(service: "com.eddie.ecpad.google-ai", account: "api-key", synchronizable: true)

    static let granolaKey = KeychainItem(service: "com.eddie.ecpad.granola", account: "api-key", synchronizable: true)

    static let personalOSCaptureToken = KeychainItem(service: "com.eddie.ecpad.personal-os", account: "capture-token", synchronizable: true)

    static let notionToken = KeychainItem(service: "com.eddie.ecpad.notion", account: "integration-token", synchronizable: true)

    /// The encoded EC Pad lock password (`LockPassword`), never the password itself.
    static let lockPassword = KeychainItem(service: "com.eddie.ecpad.lock", account: "password")

    private var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    /// Where a new value goes: iCloud Keychain for a synchronizable item (the data protection
    /// keychain on the Mac, which iCloud Keychain needs), else this device only.
    var addQuery: [String: Any] { query(synchronized: synchronizable) }

    /// Where a value is looked for, in order: the synced item, then the pre-iCloud local item.
    var lookupQueries: [[String: Any]] {
        synchronizable ? [query(synchronized: true), query(synchronized: false)] : [query(synchronized: false)]
    }

    private func query(synchronized: Bool) -> [String: Any] {
        var query = baseQuery
        if synchronized {
            query[kSecAttrSynchronizable as String] = true
            #if os(macOS)
            query[kSecUseDataProtectionKeychain as String] = true
            #endif
        } else {
            query[kSecAttrSynchronizable as String] = false
        }
        return query
    }

    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "keychain")

    /// The unit tests run inside EC Pad itself, beside the owner's real credentials. There the app's
    /// own items read as missing and are never overwritten, so no test can reach Claude, Granola or
    /// Personal OS with them, or touch the lock password; tests inject tokens or use items of their own.
    static let isTestHost = NSClassFromString("XCTestCase") != nil
    private var isShielded: Bool {
        Self.isTestHost && [Self.libraryAIKey, Self.googleAIKey, Self.granolaKey, Self.personalOSCaptureToken, Self.notionToken, Self.lockPassword].contains { $0.service == service && $0.account == account }
    }

    /// The secret, or nil when there is none or it can't be read without asking. Background jobs
    /// read keys while EC Pad (or the Mac's screen) is locked, so a read never shows a prompt: an
    /// item that would need one reads as missing and the job tries again on its next run.
    /// Answered from memory for `KeychainCache.lifetime` after a read (every AI request built on
    /// the main actor read the Keychain, 2026-11-14), except the lock password; `save`, a failed
    /// read, the app coming back and another device's preference change forget it.
    func read() -> String? {
        guard !isShielded else { return nil }
        if cached, let hit = KeychainCache.shared.value(for: cacheKey) { return hit }
        let (value, ok) = readFromKeychain()
        if cached { if ok { KeychainCache.shared.store(value, for: cacheKey) } else { KeychainCache.shared.forget(cacheKey) } }
        return value
    }

    /// Every item but the lock password is kept in memory after a read (`AppLock` reads that one
    /// at init and on each unlock, never per request).
    var cached: Bool { !(service == Self.lockPassword.service && account == Self.lockPassword.account) }
    private var cacheKey: String { service + "\u{0}" + account }

    /// Forgets every value kept in memory: the next read asks the Keychain (the app came back to
    /// the foreground, or another device changed a preference).
    static func forgetCachedValues() { KeychainCache.shared.forgetAll() }

    /// Reads into memory off the main actor (launch), so the first reads on the main actor are answered there.
    static func warm(_ items: [KeychainItem]) async {
        await Task.detached(priority: .utility) { for item in items { _ = item.read() } }.value
    }

    /// Queries made, for tests (`read` from memory makes none).
    static var keychainQueries: Int { KeychainCache.shared.queries }

    /// The value and whether the Keychain answered (found or not found); false on an error.
    private func readFromKeychain() -> (String?, Bool) {
        guard synchronizable else { return read(query(synchronized: false)) }
        let synced = read(query(synchronized: true))
        if synced.0 != nil { return synced }
        let legacy = query(synchronized: false)
        let local = read(legacy)
        guard let value = local.0 else { return (nil, synced.1 && local.1) }
        // One-time upgrade of the pre-iCloud local item. It is deleted only after the synced copy
        // is written, so a credential never disappears in the move.
        if add(value, synchronized: true) { SecItemDelete(legacy as CFDictionary) }
        return (value, true)
    }

    private func read(_ query: [String: Any]) -> (String?, Bool) {
        KeychainCache.shared.counted()
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        let context = LAContext()
        context.interactionNotAllowed = true
        q[kSecUseAuthenticationContext as String] = context
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status != errSecSuccess && status != errSecItemNotFound {
            Self.log.error("Keychain read failed for \(service, privacy: .public): status \(status, privacy: .public).")
        }
        guard status == errSecSuccess, let data = out as? Data else { return (nil, status == errSecItemNotFound) }
        return (String(data: data, encoding: .utf8), true)
    }

    /// Saves (or clears, for an empty value). Returns false on a Keychain error. A synchronizable
    /// item that iCloud Keychain refuses (no iCloud account, unsigned build) stays on this device.
    @discardableResult
    func save(_ value: String) -> Bool {
        guard !isShielded else { return false }
        // Whatever happens below, the next read asks the Keychain.
        KeychainCache.shared.forget(cacheKey)
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        for query in lookupQueries { SecItemDelete(query as CFDictionary) }
        guard !trimmed.isEmpty else { return true }
        if synchronizable, add(trimmed, synchronized: true) { return true }
        return add(trimmed, synchronized: false)
    }

    private func add(_ value: String, synchronized: Bool) -> Bool {
        var add = query(synchronized: synchronized)
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = synchronized
            ? kSecAttrAccessibleAfterFirstUnlock
            : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}

/// The Keychain values read recently, by item (`KeychainItem.read`), each for `lifetime`: a key
/// another device wrote reaches iCloud Keychain on its own, so a value is never trusted longer
/// than that, and the app coming back reads afresh. Locked: reads happen on background tasks too.
final class KeychainCache: @unchecked Sendable {
    static let shared = KeychainCache()
    /// How long a value read is answered from memory.
    var lifetime: Duration {
        get { lock.withLock { storedLifetime } }
        set { lock.withLock { storedLifetime = newValue; values = [:] } }
    }
    private var storedLifetime: Duration = .seconds(300)
    private let lock = NSLock()
    private var values: [String: (value: String?, read: ContinuousClock.Instant)] = [:]
    private var queryCount = 0

    var queries: Int { lock.withLock { queryCount } }
    func counted() { lock.withLock { queryCount += 1 } }

    /// The value kept for `key` (itself an optional: nil when the Keychain has none), or nil when
    /// none is kept or it is older than `lifetime`.
    func value(for key: String) -> String?? {
        lock.withLock {
            guard let entry = values[key], ContinuousClock.now - entry.read < storedLifetime else { return nil }
            return .some(entry.value)
        }
    }
    func store(_ value: String?, for key: String) { lock.withLock { values[key] = (value, .now) } }
    func forget(_ key: String) { lock.withLock { values[key] = nil } }
    func forgetAll() { lock.withLock { values = [:] } }
}
