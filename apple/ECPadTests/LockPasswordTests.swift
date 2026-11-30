import XCTest

final class LockPasswordTests: XCTestCase {
    func testEncodeAndVerify() throws {
        let encoded = try XCTUnwrap(LockPassword.encode("open sesame", rounds: 1_000))
        XCTAssertTrue(encoded.hasPrefix("pbkdf2-sha256$1000$"))
        XCTAssertTrue(LockPassword.verify("open sesame", against: encoded))
        XCTAssertFalse(LockPassword.verify("open sesam", against: encoded))
        XCTAssertFalse(LockPassword.verify("", against: encoded))
        XCTAssertNil(LockPassword.encode(""), "an empty password is not a password")
    }

    func testSaltMakesEachEncodingDifferentAndMalformedStringsNeverVerify() throws {
        let a = try XCTUnwrap(LockPassword.encode("same", rounds: 1_000))
        let b = try XCTUnwrap(LockPassword.encode("same", rounds: 1_000))
        XCTAssertNotEqual(a, b)
        for bad in ["", "same", "pbkdf2-sha256$x$y$z", "md5$1$AAAA$AAAA", "pbkdf2-sha256$0$AAAA$AAAA"] {
            XCTAssertFalse(LockPassword.verify("same", against: bad), bad)
        }
        let salt = Data(repeating: 7, count: 16)
        XCTAssertEqual(LockPassword.encode("same", salt: salt, rounds: 1_000), LockPassword.encode("same", salt: salt, rounds: 1_000))
        XCTAssertEqual(LockPassword.rounds, 150_000)
        XCTAssertEqual(LockPassword.minimumLength, 4)
    }

    @MainActor
    func testAppLockWithAPassword() async throws {
        let suite = "com.eddie.ecpad.tests.lock.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var systemPrompts = 0
        let store = LockPasswordStore.memory()
        let lock = AppLock(defaults: defaults, enabled: true, authenticate: { _ in systemPrompts += 1; return true }, passwords: store)
        XCTAssertEqual(lock.method, .system)
        XCTAssertFalse(lock.hasPassword)
        XCTAssertFalse(lock.usesPassword)
        XCTAssertEqual(lock.label, AppLock.settingRowLabel)

        // Too short, then set: the method follows the password.
        XCTAssertFalse(lock.setPassword("abc"))
        XCTAssertEqual(lock.message, "Use at least 4 characters.")
        XCTAssertTrue(lock.setPassword("correct horse"))
        XCTAssertTrue(lock.usesPassword)
        XCTAssertEqual(lock.label, "Require password")
        XCTAssertEqual(defaults.string(forKey: AppLock.methodKey), "password")
        XCTAssertNotNil(store.read())
        XCTAssertNotEqual(store.read(), "correct horse", "only the digest is stored")

        // The system prompt no longer opens it; the password does.
        lock.unlock()
        XCTAssertEqual(systemPrompts, 0)
        XCTAssertTrue(lock.isLocked)
        let wrong = await lock.unlock(password: "wrong")
        XCTAssertFalse(wrong)
        XCTAssertTrue(lock.isLocked)
        XCTAssertEqual(lock.message, "Wrong password.")
        XCTAssertEqual(lock.failedAttempts, 1)
        var unlocked = 0
        lock.onUnlock = { unlocked += 1 }
        let right = await lock.unlock(password: "correct horse")
        XCTAssertTrue(right)
        XCTAssertFalse(lock.isLocked)
        XCTAssertNil(lock.message)
        XCTAssertEqual(lock.failedAttempts, 0)
        XCTAssertEqual(unlocked, 1)

        // Changing needs the current password; turning off needs it too.
        XCTAssertFalse(lock.setPassword("another one", current: "nope"))
        XCTAssertTrue(lock.setPassword("another one", current: "correct horse"))
        lock.setEnabled(false)
        await Task.yield()
        XCTAssertTrue(lock.isEnabled, "no password given")
        lock.setEnabled(false, password: "another one")
        for _ in 0..<50 where lock.isEnabled { await Task.yield() }
        XCTAssertFalse(lock.isEnabled)
        XCTAssertEqual(systemPrompts, 0)

        // Back to the system method forgets the password.
        XCTAssertFalse(lock.useSystemUnlock(password: "x"))
        XCTAssertTrue(lock.useSystemUnlock(password: "another one"))
        XCTAssertEqual(lock.method, .system)
        XCTAssertFalse(lock.hasPassword)
        XCTAssertNil(store.read())

        // A second instance reads the stored method and password.
        _ = lock.setPassword("persisted")
        let again = AppLock(defaults: defaults, enabled: true, passwords: store)
        XCTAssertTrue(again.usesPassword)
    }

    @MainActor
    func testTheTestHostNeverReadsTheRealLockPassword() {
        XCTAssertNil(KeychainItem.lockPassword.read())
        XCTAssertFalse(KeychainItem.lockPassword.save("x"))
        XCTAssertFalse(AppLock(enabled: false).hasPassword)
    }
}
