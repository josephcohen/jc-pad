import XCTest

/// Holding a note in a list on an iPad (and the unfolded Duo) lifts it for a drag. UIKit asks for
/// the drag's preview outside the row's SwiftUI environment, so the preview must not read the app
/// model from it (build 138 crashed here). iPad only: an iPhone's lists don't lift rows.
final class HoldNoteUITests: XCTestCase {
    func testHoldingANoteInTheSidebarAndTheListKeepsTheAppRunning() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-ecpad.requireAuth", "NO", "-ecpad.drawerOpen", "NO", "-ecpad.focus", "NO"]
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        try XCTSkipUnless(app.windows.firstMatch.frame.width >= 700, "iPad only")

        let title = "Hold \(UUID().uuidString.prefix(6))"
        let new = app.buttons.matching(identifier: "New Note")
        XCTAssertTrue(new.firstMatch.waitForExistence(timeout: 10))
        try XCTUnwrap(new.allElementsBoundByIndex.first { $0.isHittable }, "New Note").tap()
        let text = app.textViews.firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.tap()
        text.typeText("\(title)\n\nA line of text for the card.")
        if app.buttons["Done"].firstMatch.isHittable { app.buttons["Done"].firstMatch.tap() }

        let show = app.buttons.matching(NSPredicate(format: "identifier == 'Show Sidebar' OR label == 'Show Sidebar'"))
        if let button = show.allElementsBoundByIndex.first(where: { $0.isHittable }) { button.tap() }
        sleep(2)

        // Every row or card that names the note (the sidebar's Last 7 Days row, the list's card).
        let rows = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).allElementsBoundByIndex
            .filter { $0.isHittable }.prefix(4)
        XCTAssertFalse(rows.isEmpty, "the note is listed")
        for row in rows {
            row.press(forDuration: 1.5)
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 3), "the app is running after a hold")
            XCTAssertTrue(app.buttons.firstMatch.waitForExistence(timeout: 3))
            // Dismiss the row's menu.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
            sleep(1)
        }
    }
}
