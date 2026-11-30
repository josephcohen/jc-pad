import XCTest

final class LockPolicyTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    func testLaunchLocksWhenEnabled() {
        XCTAssertTrue(LockPolicy(enabled: true).isLocked)
        XCTAssertFalse(LockPolicy(enabled: false).isLocked)
    }

    func testShortAbsenceStaysUnlocked() {
        var p = LockPolicy(enabled: true, relockAfter: 300)
        p.unlocked()
        p.wentAway(at: t0)
        p.cameBack(at: t0.addingTimeInterval(299))
        XCTAssertFalse(p.isLocked)
    }

    func testLongAbsenceLocks() {
        var p = LockPolicy(enabled: true, relockAfter: 300)
        p.unlocked()
        p.wentAway(at: t0)
        p.wentAway(at: t0.addingTimeInterval(200))  // a second "away" doesn't restart the clock
        p.cameBack(at: t0.addingTimeInterval(300))
        XCTAssertTrue(p.isLocked)
        // Coming back without having gone away changes nothing.
        p.unlocked()
        p.cameBack(at: t0.addingTimeInterval(10_000))
        XCTAssertFalse(p.isLocked)
    }

    func testSettingOffNeverLocks() {
        var p = LockPolicy(enabled: false, relockAfter: 300)
        p.wentAway(at: t0)
        p.cameBack(at: t0.addingTimeInterval(86_400))
        XCTAssertFalse(p.isLocked)
    }

    func testTurningOffRequiresAuthentication() {
        var p = LockPolicy(enabled: true)
        XCTAssertTrue(p.needsAuthentication(toSet: false))
        XCTAssertFalse(p.setEnabled(false, authenticated: false))
        XCTAssertTrue(p.enabled)
        XCTAssertTrue(p.isLocked)
        XCTAssertTrue(p.setEnabled(false, authenticated: true))
        XCTAssertFalse(p.enabled)
        XCTAssertFalse(p.isLocked)
        // Turning it back on needs no authentication.
        XCTAssertFalse(p.needsAuthentication(toSet: true))
        XCTAssertTrue(p.setEnabled(true, authenticated: false))
        XCTAssertTrue(p.enabled)
    }
}
