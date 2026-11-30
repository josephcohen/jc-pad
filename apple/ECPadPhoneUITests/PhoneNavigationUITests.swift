import XCTest

/// The iPhone's navigation on a library shaped like Eddie's (2026-10-17): runs only when the
/// fixture (`PhoneFixtureLibrary`, exported by the macOS tests) was copied into the app's container
/// first (`ECPAD_FIXTURE=1`). A cold launch as the phone left it (the last note open, its folder
/// chosen), then every screen: the root, a project and its items, a note opened from it and back,
/// a folder, All, the Inbox, Search. `ECPAD_SHOTS=<dir>` writes each screen as `nav-NN-….png`.
final class PhoneNavigationUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ECPAD_FIXTURE"] == "1", "needs the fixture library in the app's container")
        app = XCUIApplication()
        // As the phone left it: the last note in the folder EC Pad used as a project.
        let scope = Data(#"{"folder":{"_0":"IM 2026 Thinking"}}"#.utf8).map { String(format: "%02x", $0) }.joined()
        app.launchArguments += ["-ecpad.requireAuth", "NO", "-ecpad.lastSheet", "IM 2026 Thinking/market-size.md", "-ecpad.scope", "<\(scope)>"]
        app.launch()
    }

    private func shot(_ name: String) {
        let png = app.screenshot().pngRepresentation
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["ECPAD_SHOTS"] {
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    /// Home is the root; Projects and Folders live in its Library drawer.
    private var rootShows: Bool { app.buttons["Library"].exists && app.buttons["Library"].isHittable }

    private func openLibrary() {
        guard rootShows else { return }
        app.buttons["Library"].firstMatch.tap()
        XCTAssertTrue(app.buttons["sidebar-version"].waitForExistence(timeout: 5), "the Library drawer")
    }

    private func back() {
        let button = app.navigationBars.buttons.element(boundBy: 0)
        guard button.waitForExistence(timeout: 5) else { return }
        button.tap()
        _ = app.buttons["Library"].waitForExistence(timeout: 2)
    }

    private func settle() { _ = app.wait(for: .runningForeground, timeout: 1); Thread.sleep(forTimeInterval: 0.8) }

    func testColdLaunchThroughEveryScreen() {
        settle()
        shot("nav-01-launch")
        var step = 2
        while !rootShows && step < 5 {
            back()
            settle()
            shot(String(format: "nav-%02d-back", step))
            step += 1
        }
        XCTAssertTrue(rootShows, "Home")
        shot("nav-05-root")
        app.swipeUp()
        settle()
        shot("nav-06-root-scrolled")
        app.swipeDown()

        // The project, from Home's drawer (projects only since 2026-11-20).
        openLibrary()
        let project = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "IM 2026 Thinking")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 5))
        project.tap()
        settle()
        shot("nav-07-project")
        let plus = app.buttons["Add to This Project"].firstMatch
        if plus.waitForExistence(timeout: 5) {
            plus.tap()
            settle()
            shot("nav-07b-plus-menu")
            XCTAssertTrue(app.buttons["New Note"].exists, "the plus menu")
            app.navigationBars.firstMatch.tap()
            settle()
        }
        app.swipeUp()
        settle()
        shot("nav-08-project-items")
        app.swipeUp()
        settle()
        shot("nav-09-project-items-more")
        let item = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Note: ")).firstMatch
        if item.waitForExistence(timeout: 5) {
            item.tap()
            settle()
            if app.keyboards.count > 0 { app.swipeDown() }
            shot("nav-10-note-from-project")
            back()
            settle()
            shot("nav-11-back-to-project")
        }
        for _ in 0..<3 where !rootShows { back() }

        // The project with one of everything: its artifacts.
        openLibrary()
        let launch = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Pad Launch")).firstMatch
        if launch.waitForExistence(timeout: 5) {
            launch.tap()
            settle()
            app.swipeUp()
            settle()
            shot("nav-11b-project-artifacts")
            for _ in 0..<3 where !rootShows { back() }
        }

        // A folder from All's filter (2026-11-20), then All (there is no Unfiled list, 2026-11-13).
        openLibrary()
        app.buttons["All Notes"].firstMatch.tap()
        let filter = app.buttons["folder-filter"].firstMatch
        if filter.waitForExistence(timeout: 5) {
            filter.tapMenu()
            let folder = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "IM 2026 Thinking")).firstMatch
            if folder.waitForExistence(timeout: 5) {
                folder.tap()
                settle()
                shot("nav-12-folder")
            } else {
                app.tap()
            }
            back()
        }
        for (index, row) in ["All Notes"].enumerated() {
            for _ in 0..<3 where !rootShows { back() }
            openLibrary()
            app.swipeDown()
            app.swipeDown()
            let button = app.buttons[row].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 5), row)
            button.tap()
            settle()
            shot(String(format: "nav-%02d-%@", 13 + index, row.lowercased().replacingOccurrences(of: " ", with: "-")))
        }
        for _ in 0..<3 where !rootShows { back() }

        // Search is Home's top-right button, not a duplicate drawer row.
        for _ in 0..<3 where !rootShows { back() }
        app.swipeDown()
        app.swipeDown()
        app.buttons["Search"].firstMatch.tap()
        let field = app.textFields["Search notes"].firstMatch
        if field.waitForExistence(timeout: 5) {
            field.typeText("IM 2026")
            settle()
            shot("nav-15-search")
        }
    }
}
