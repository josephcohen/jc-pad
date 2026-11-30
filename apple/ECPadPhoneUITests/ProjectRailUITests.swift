import XCTest

/// The project rail on iPad (2026-11-12): a project's note opened from its list, then the sidebar
/// hidden: the detail's left margin lists the project's items (“Project items”), the open one
/// selected; a tap on another opens it with the sidebar still away. Needs the fixture library in
/// the app's container (`ECPAD_FIXTURE=1`) and a detail wide enough (iPad landscape); skips elsewhere.
/// `ECPAD_SHOTS=<dir>` writes `project-rail-….png`.
final class ProjectRailUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ECPAD_FIXTURE"] == "1", "needs the fixture library in the app's container")
        app = XCUIApplication()
        app.launchArguments += ["-ecpad.requireAuth", "NO", "-ecpad.drawerOpen", "YES", "-ecpad.focus", "NO"]
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    private func shot(_ name: String) {
        let png = app.screenshot().pngRepresentation
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["ECPAD_SHOTS"] {
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("project-rail-\(name).png"))
        }
    }

    func testTheRailOpensAnotherItemWithTheSidebarAway() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        guard app.windows.firstMatch.frame.width >= 1100, app.windows.firstMatch.frame.height >= 600 else {
            throw XCTSkip("the rail needs a wide detail (iPad in landscape)")
        }
        let project = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "IM 2026 Thinking")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 5), "the project in the sidebar")
        project.tap()
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Note: ")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5), "a note card in the project's list")
        card.tap()
        let rail = app.otherElements["Project items"]
        XCTAssertFalse(rail.waitForExistence(timeout: 2), "no rail while the project's list shows")

        let hide = app.buttons["Hide Sidebar"].firstMatch
        XCTAssertTrue(hide.waitForExistence(timeout: 5))
        hide.tap()
        XCTAssertTrue(app.buttons["Show Sidebar"].firstMatch.waitForExistence(timeout: 5), "the sidebar is away")
        XCTAssertTrue(rail.waitForExistence(timeout: 5), "the rail in the margin")
        shot("open")
        let rows = rail.buttons.allElementsBoundByIndex.filter { $0.isHittable }
        let selected = rows.filter(\.isSelected)
        XCTAssertEqual(selected.count, 1, "one open row (\(rows.map(\.label)))")
        XCTAssertTrue(rows.contains { $0.label.hasPrefix("IM 2026 Thinking") }, "the project's name heads the rail")

        // Another note (the fixture's “Pricing”; a link would leave for the browser, a file fills the
        // detail and leaves no margin for the rail).
        let label = selected.first?.label == "Pricing" ? "Customers" : "Pricing"
        let next = try XCTUnwrap(rows.first { $0.label == label }, "\(label) in the rail (\(rows.map(\.label)))")
        next.tap()
        XCTAssertTrue(app.buttons["Show Sidebar"].firstMatch.exists, "the sidebar stays away")
        let now = rail.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
        XCTAssertTrue(now.waitForExistence(timeout: 5))
        let became = NSPredicate(format: "isSelected == true")
        expectation(for: became, evaluatedWith: now)
        waitForExpectations(timeout: 5)
        shot("next")
    }
}
