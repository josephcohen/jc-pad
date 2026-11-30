import XCTest

/// Home's complete iPhone journey on the exported synthetic library. The orchestrator copies the
/// fixture into the app container and sets `ECPAD_FIXTURE=1`; this sandbox can build but cannot
/// start CoreSimulator.
final class PhoneHomeUITests: XCTestCase {
    private var app: XCUIApplication!
    private let defaultShots = "/private/tmp/claude-501/-Users-eddie-Code-active-ec-pad/b44deec3-60d3-4e26-b771-fbbeb7d820d0/scratchpad/phone-home"

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ECPAD_FIXTURE"] == "1", "needs the fixture library in the app's container")
        app = launch()
    }

    private func launch(dark: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-ecpad.requireAuth", "NO"]
        if dark { app.launchArguments += ["-AppleInterfaceStyle", "Dark"] }
        app.launch()
        return app
    }

    private func shot(_ name: String) {
        let png = app.screenshot().pngRepresentation
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let directory = ProcessInfo.processInfo.environment["ECPAD_HOME_SHOTS"] ?? defaultShots
        let url = URL(fileURLWithPath: directory, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? png.write(to: url.appendingPathComponent("\(name).png"))
    }

    private func back() {
        let button = app.navigationBars.buttons.element(boundBy: 0)
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()
    }

    private func openLibrary() {
        let library = app.buttons["Library"].firstMatch
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        library.tap()
        XCTAssertTrue(app.buttons["sidebar-version"].waitForExistence(timeout: 5), "the Library drawer")
    }

    func testHomeCaptureDrawerProjectAndFolder() {
        XCTAssertTrue(app.buttons["New Note"].firstMatch.waitForExistence(timeout: 10), "cold launch opens Home")
        XCTAssertFalse(app.staticTexts["Recent"].exists)
        shot("phone-home-light")

        app.buttons["New Note"].firstMatch.tap()
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("Home UI note\n\nWritten from the Home capture tile.")
        back()
        XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout: 5))

        app.buttons["Record"].firstMatch.tap()
        if app.buttons["Discard"].waitForExistence(timeout: 5) {
            app.buttons["Discard"].firstMatch.tap()
            let confirm = app.buttons.matching(identifier: "Discard").allElementsBoundByIndex.last
            XCTAssertNotNil(confirm)
            confirm?.tap()
        }
        let done = app.buttons["Done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()
        XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout: 5))

        openLibrary()
        // Projects only (2026-11-20); "IM 2026 Thinking" is both a project and a folder.
        shot("phone-drawer-light")
        let project = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "IM 2026 Thinking")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 5))
        project.tap()
        XCTAssertTrue(app.textFields["Ask about IM 2026 Thinking"].waitForExistence(timeout: 5), "the project page's Ask box")
        XCTAssertTrue(app.buttons["Read All Project Notes"].exists, "Items' Read All")
        app.swipeUp()
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Note: ")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        shot("phone-project-light")
        card.tap()
        shot("phone-project-note-light")
        back()
        back()

        openLibrary()
        app.buttons["All Notes"].firstMatch.tap()
        let filter = app.buttons["folder-filter"].firstMatch
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        filter.tapMenu()
        let folder = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Therapy")).firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 5))
        folder.tap()
        let note = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Therapy Notes")).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 5))
        note.tap()

        app.terminate()
        app = launch(dark: true)
        XCTAssertTrue(app.buttons["New Note"].firstMatch.waitForExistence(timeout: 10))
        shot("phone-home-dark")
        openLibrary()
        shot("phone-drawer-dark")
    }

    func testDeletingAHomeCardRemovesItAndItStaysGone() {
        XCTAssertTrue(app.buttons["New Note"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["New Note"].firstMatch.tap()
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("Delete UI Fixture\n\nThis temporary card proves removal is durable.")
        back()

        let card = app.buttons["Delete UI Fixture"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.swipeLeft()
        let delete = app.buttons["Delete"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 3))
        delete.tap()

        XCTAssertTrue(card.waitForNonExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(app.buttons["Delete UI Fixture"].exists, "the next render must not restore the deleted card")
    }
}
