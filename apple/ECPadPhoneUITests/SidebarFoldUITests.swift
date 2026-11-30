import XCTest

/// The sidebar's groups fold (2026-11-20, the HIG pass): tapping the Projects header folds and
/// unfolds it, VoiceOver's value says which, and the state survives a relaunch; the All Notes row
/// opens the list of every note. Runs on any library (the Projects header shows on iOS even with
/// no project, its + being the way to start one); leaves the group open.
final class SidebarFoldUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["-ecpad.requireAuth", "NO"]
        app.launch()
    }

    private var drawer: XCUIElement { app.otherElements["library-drawer"] }
    private var projects: XCUIElement { drawer.buttons["sidebar-group-projects"] }

    /// Home, then its Library drawer (the phone opens on Home).
    private func openDrawer() {
        for _ in 0..<4 where !app.buttons["Library"].isHittable {
            let back = app.navigationBars.buttons.element(boundBy: 0)
            guard back.waitForExistence(timeout: 2) else { break }
            back.tap()
        }
        if !(app.buttons["sidebar-version"].exists && app.buttons["sidebar-version"].isHittable) {
            let library = app.buttons["Library"].firstMatch
            XCTAssertTrue(library.waitForExistence(timeout: 10))
            library.tap()
        }
        XCTAssertTrue(app.buttons["sidebar-version"].waitForExistence(timeout: 5), "the Library drawer")
    }

    private func relaunch() {
        app.terminate()
        app.launch()
        openDrawer()
    }

    func testTheProjectsHeaderFoldsAndTheStateSurvivesARelaunch() {
        openDrawer()
        XCTAssertTrue(projects.waitForExistence(timeout: 5), "the Projects header")
        XCTAssertEqual(projects.label, "Projects")
        if (projects.value as? String) == "Collapsed" { projects.tap() }
        XCTAssertEqual(projects.value as? String, "Expanded")
        let open = drawer.buttons.count

        projects.tap()
        XCTAssertEqual(projects.value as? String, "Collapsed")
        XCTAssertLessThanOrEqual(drawer.buttons.count, open, "a folded group draws no more rows")
        XCTAssertTrue(drawer.buttons["New Project"].exists, "the + stays with the header")

        relaunch()
        XCTAssertTrue(projects.waitForExistence(timeout: 5))
        XCTAssertEqual(projects.value as? String, "Collapsed", "remembered across launches")

        projects.tap()
        XCTAssertEqual(projects.value as? String, "Expanded")
        XCTAssertEqual(drawer.buttons.count, open, "unfolded, every row is back")
        relaunch()
        XCTAssertEqual(projects.value as? String, "Expanded")
    }

    func testAllNotesOpensTheListOfEveryNote() {
        openDrawer()
        let row = drawer.buttons["All Notes"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the row reads All Notes")
        XCTAssertFalse(drawer.buttons["All"].exists)
        row.tap()
        XCTAssertTrue(app.navigationBars["All Notes"].waitForExistence(timeout: 5)
                      || app.staticTexts["All Notes"].waitForExistence(timeout: 2), "the All Notes list")
    }
}
