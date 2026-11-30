import XCTest

final class AppVersionTests: XCTestCase {
    func testDisplayUsesTheRuntimeMarketingAndBuildVersions() {
        XCTAssertEqual(AppVersion.display(info: [
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "82",
        ]), "EC Pad 1.0 (82)")
    }

    func testDisplayHasQuietFallbacksForMissingBundleValues() {
        XCTAssertEqual(AppVersion.display(info: [:]), "EC Pad — (—)")
    }

    func testCurrentUsesTheProductBundleInsteadOfTheTestRunner() {
        let info = Bundle(for: AppVersionBundleToken.self).infoDictionary ?? [:]
        let marketing = info["CFBundleShortVersionString"] as? String ?? "—"
        let build = info["CFBundleVersion"] as? String ?? "—"
        XCTAssertEqual(AppVersion.current, "EC Pad \(marketing) (\(build))")
    }
}
