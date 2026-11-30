import XCTest

@MainActor
final class LibraryAIActivationTests: XCTestCase {
    func testExplicitSetupWaitsForUnlockThenRunsOnlyOnce() {
        let setup = LibraryAIActivation(arguments: [LibraryAIActivation.argument], environment: [LibraryAIActivation.environmentKey: "synthetic-key"])
        var configured = 0
        var enabled = 0
        let configure: (String) -> Bool = { key in
            XCTAssertEqual(key, "synthetic-key")
            configured += 1
            return true
        }
        let enable: () -> Bool = { enabled += 1; return true }
        XCTAssertFalse(setup.apply(ready: false, configure: configure, enable: enable))
        XCTAssertEqual(configured, 0)
        XCTAssertEqual(enabled, 0)
        XCTAssertTrue(setup.apply(ready: true, configure: configure, enable: enable))
        XCTAssertFalse(setup.apply(ready: true, configure: configure, enable: enable))
        XCTAssertEqual(configured, 1)
        XCTAssertEqual(enabled, 1)
    }

    func testKeyAloneCannotActivateAndFailedStorageNeverEnables() {
        let passive = LibraryAIActivation(arguments: [], environment: [LibraryAIActivation.environmentKey: "synthetic"])
        XCTAssertFalse(passive.apply(ready: true, configure: { _ in XCTFail(); return true }, enable: { XCTFail(); return true }))
        let failed = LibraryAIActivation(arguments: [LibraryAIActivation.argument], environment: [LibraryAIActivation.environmentKey: "synthetic"])
        XCTAssertFalse(failed.apply(ready: true, configure: { _ in false }, enable: { XCTFail(); return true }))
        XCTAssertFalse(failed.apply(ready: true, configure: { _ in XCTFail(); return true }, enable: { XCTFail(); return true }))
    }
}
