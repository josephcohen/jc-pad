import XCTest

/// All Notes' folder filter on the iPhone (2026-11-20, Eddie on the Projects | Folders switcher:
/// “CONFUSING?”, then “Projects only”): the drawer has no Folders; All's filter menu makes a folder,
/// picks it (only its notes show, the menu reads its name), its “…” makes a note in it and trashes
/// it, and All Folders brings every note back. Real touches; the test makes its own folder and notes.
final class FolderFilterUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        app.launchArguments += ["-ecpad.requireAuth", "NO"]
        app.launch()
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private var done: XCUIElement { app.buttons["Done"].firstMatch }
    private var filter: XCUIElement { app.buttons["folder-filter"].firstMatch }

    private func backButton() -> XCUIElement? {
        let system = app.buttons["BackButton"].firstMatch
        if system.waitForExistence(timeout: 2), system.isHittable { return system }
        let bar = app.navigationBars.buttons.element(boundBy: 0)
        return bar.waitForExistence(timeout: 3) ? bar : nil
    }

    private func toHome() {
        for _ in 0..<4 where !app.buttons["Library"].isHittable {
            guard let back = backButton() else { break }
            back.tap()
            _ = app.buttons["Library"].waitForExistence(timeout: 2)
        }
        XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout: 10), "Home")
    }

    /// The drawer, then All Notes.
    private func openAll() {
        toHome()
        app.buttons["Library"].firstMatch.tap()
        XCTAssertTrue(app.buttons["sidebar-version"].waitForExistence(timeout: 5), "the Library drawer")
        app.buttons["All Notes"].firstMatch.tap()
        XCTAssertTrue(filter.waitForExistence(timeout: 5), "All's folder filter")
    }

    /// A note written from the list's New Note (or the folder's), then back to the list.
    private func write(_ title: String) {
        let text = app.textViews.firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.tap()
        text.typeText("\(title)\n\nWritten by the folder filter test.")
        if done.waitForExistence(timeout: 3) { done.tap() }
        backButton()?.tap()
    }

    private func card(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
    }

    func testPickAFolderFromAllsFilterAndSeeOnlyItsNotes() throws {
        guard app.windows.firstMatch.frame.width < 700 else { throw XCTSkip("the iPhone stack") }
        let tag = String(UUID().uuidString.prefix(4))
        let folder = "Filter \(tag)", outside = "Outside \(tag)", inside = "Inside \(tag)"
        openAll()
        XCTAssertFalse(app.buttons["Folders"].exists, "no Folders space")
        XCTAssertEqual(filter.value as? String, "All Folders")
        shot("filter-01-all")

        // A note outside the folder, from the list's New Note.
        try XCTUnwrap(app.buttons.matching(identifier: "New Note").allElementsBoundByIndex.first { $0.isHittable }, "New Note").tap()
        write(outside)
        XCTAssertTrue(card(outside).waitForExistence(timeout: 5), "in All")

        // New Folder… from the filter menu.
        filter.tapMenu()
        let newFolder = app.buttons["New Folder…"].firstMatch
        let opened = newFolder.waitForExistence(timeout: 5)
        shot("filter-01b-menu-open")
        XCTAssertTrue(opened, "the filter menu opened (\(app.debugDescription.prefix(3000)))")
        newFolder.tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the folder name prompt")
        field.typeText(folder)
        app.alerts.buttons["Create"].tap()

        // Pick it: only its notes show (none yet), the menu reads its name.
        filter.tapMenu()
        let choice = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", folder)).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5), "the new folder in the menu")
        shot("filter-02-menu")
        choice.tap()
        XCTAssertTrue(card(outside).waitForNonExistence(timeout: 5), "a note outside the folder is not listed")
        XCTAssertEqual(filter.value as? String, folder)

        // Its own “…”: New Note, written in the folder.
        app.buttons["folder-filter-actions"].firstMatch.tapMenu()
        app.buttons["New Note"].firstMatch.tap()
        write(inside)
        XCTAssertTrue(card(inside).waitForExistence(timeout: 5), "the folder's note")
        XCTAssertFalse(card(outside).exists, "still only the folder's notes")
        shot("filter-03-folder")

        // All Folders: every note again.
        filter.tapMenu()
        app.buttons["All Folders"].firstMatch.tap()
        XCTAssertTrue(card(outside).waitForExistence(timeout: 5), "All Folders clears the filter")
        XCTAssertTrue(card(inside).exists)
        XCTAssertEqual(filter.value as? String, "All Folders")

        // Clean up: both notes, then the folder from its “…”.
        for title in [outside, inside] {
            card(title).tap()
            app.buttons["Note Menu"].firstMatch.tap()
            let trash = app.buttons["Move to Trash"].firstMatch
            XCTAssertTrue(trash.waitForExistence(timeout: 5))
            trash.tap()
            if !filter.waitForExistence(timeout: 3) { backButton()?.tap() }
        }
        filter.tapMenu()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", folder)).firstMatch.tap()
        app.buttons["folder-filter-actions"].firstMatch.tapMenu()
        app.buttons["Move to Trash"].firstMatch.tap()
        let confirm = app.alerts.buttons["Move to Trash"].firstMatch
        if confirm.waitForExistence(timeout: 3) { confirm.tap() }
    }
}

extension XCUIElement {
    /// A menu in an iPhone list row: its accessibility element spans the row, so the tap goes to
    /// the drawn control inside it (the chip), not the row's middle.
    func tapMenu() {
        let control = buttons.firstMatch
        (control.exists ? control : self).tap()
    }
}
