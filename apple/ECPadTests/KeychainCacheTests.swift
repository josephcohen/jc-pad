import Security
import XCTest

/// Keychain values are kept in memory after a read (2026-11-14: every AI request built on the
/// main actor ran a synchronizable SecItemCopyMatching): a save, the app coming back, another
/// device's preference change and age forget them; the lock password is never kept. Throwaway
/// items only, never one of EC Pad's keys.
@MainActor
final class KeychainCacheTests: XCTestCase {
    private func externalWrite(_ value: String, to item: KeychainItem) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: item.service,
                                    kSecAttrAccount as String: item.account, kSecAttrSynchronizable as String: false]
        XCTAssertEqual(SecItemUpdate(query as CFDictionary, [kSecValueData as String: Data(value.utf8)] as CFDictionary), errSecSuccess)
    }

    func testReadsComeFromMemoryUntilSavedForgottenOrOld() async throws {
        let item = KeychainItem(service: "com.eddie.ecpad.tests.\(UUID().uuidString)", account: "synthetic")
        defer { item.save("") }
        XCTAssertTrue(item.save("first"))
        var queries = KeychainItem.keychainQueries
        XCTAssertEqual(item.read(), "first")
        XCTAssertEqual(KeychainItem.keychainQueries - queries, 1, "the first read asks the Keychain")
        queries = KeychainItem.keychainQueries
        for _ in 0..<10 { XCTAssertEqual(item.read(), "first") }
        XCTAssertEqual(KeychainItem.keychainQueries, queries, "ten more requests built: no Keychain query")

        XCTAssertTrue(item.save("second"))
        XCTAssertEqual(item.read(), "second", "a save is read at once")

        // Another writer (iCloud Keychain bringing another device's key): kept until forgotten.
        externalWrite("third", to: item)
        XCTAssertEqual(item.read(), "second")
        KeychainItem.forgetCachedValues()
        XCTAssertEqual(item.read(), "third")

        // The app coming back to the foreground forgets them.
        let support = FileManager.default.temporaryDirectory.appendingPathComponent("ec-keychain-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: support) }
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        externalWrite("fourth", to: item)
        XCTAssertEqual(item.read(), "third")
        model.appCameBack()
        XCTAssertEqual(item.read(), "fourth")

        // And age: nothing is trusted longer than the lifetime.
        let lifetime = KeychainCache.shared.lifetime
        KeychainCache.shared.lifetime = .milliseconds(50)
        defer { KeychainCache.shared.lifetime = lifetime }
        XCTAssertEqual(item.read(), "fourth")
        externalWrite("fifth", to: item)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(item.read(), "fifth")
    }

    func testAMissingValueIsRememberedAndTheLockPasswordNeverIs() {
        let item = KeychainItem(service: "com.eddie.ecpad.tests.\(UUID().uuidString)", account: "synthetic")
        defer { item.save("") }
        XCTAssertNil(item.read())
        let queries = KeychainItem.keychainQueries
        XCTAssertNil(item.read())
        XCTAssertEqual(KeychainItem.keychainQueries, queries, "none saved: remembered too")
        XCTAssertTrue(item.save("now"))
        XCTAssertEqual(item.read(), "now")
        XCTAssertFalse(KeychainItem.lockPassword.cached, "AppLock's password is read from the Keychain every time")
        for key in [KeychainItem.libraryAIKey, .googleAIKey, .granolaKey, .personalOSCaptureToken, .notionToken] {
            XCTAssertTrue(key.cached, key.service)
        }
    }
}
