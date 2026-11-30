import XCTest

/// Insert Table on the iPhone (2026-11-16): the system edit menu at a caret offers it, and it puts
/// a table in the note. Writes its own new note and trashes it. `ECPAD_SHOTS`
/// (`TEST_RUNNER_ECPAD_SHOTS` for xcodebuild) also saves the menu and the table.
final class PhoneInsertTableUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["-ecpad.requireAuth", "NO"]
        app.launch()
    }

    private func shot(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["ECPAD_SHOTS"] else { return }
        try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    func testTheCaretsEditMenuInsertsATable() {
        let compose = app.buttons.matching(identifier: "New Note")
        XCTAssertTrue(compose.firstMatch.waitForExistence(timeout: 10))
        compose.allElementsBoundByIndex.first { $0.isHittable }?.tap()
        let text = app.textViews.firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.tap()
        if app.buttons["Continue"].waitForExistence(timeout: 1) { app.buttons["Continue"].tap() }
        text.typeText("Plan\nFirst paragraph.")

        // A long press below the text puts the caret at its end and opens the edit menu there.
        text.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.0)
        let item = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Insert Table")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the caret's edit menu offers Insert Table")
        shot("insert-table-01-menu")
        item.tap()
        let value = { text.value as? String ?? "" }
        let deadline = Date().addingTimeInterval(5)
        while !value().contains("| Header 1 | Header 2 | Header 3 |"), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertTrue(value().hasPrefix("# Plan\nFirst paragraph.\n\n| Header 1 | Header 2 | Header 3 |\n| --- | --- | --- |"), value())
        shot("insert-table-02-table")

        if app.keyboards.count > 0 { app.swipeDown() }
        app.buttons["Note Menu"].firstMatch.tap()
        let trash = app.buttons["Move to Trash"].firstMatch
        XCTAssertTrue(trash.waitForExistence(timeout: 5))
        trash.tap()
    }
}
