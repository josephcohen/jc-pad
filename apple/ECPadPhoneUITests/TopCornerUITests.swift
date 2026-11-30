import XCTest

/// The bars hold only their screen's own actions (2026-11-20, Eddie on a note's bar of six
/// unlabeled icons: “Too much shit?”): an open note's bar is Mark Up, Claude and “…”, with Done
/// only while editing (no Edit: a tap on the text edits); Settings is the sidebar's and drawer's
/// foot; Import to Annotate is on the Markup screen (the sidebar's Markup row, always there on
/// iOS). Real touches on the iPhone (the Max in landscape is the split). The tests make their own
/// notes and trash them.
final class TopCornerUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        app.launchArguments += ["-ecpad.requireAuth", "NO"]
        app.launch()
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private var done: XCUIElement { app.buttons["Done"].firstMatch }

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

    private func openDrawer() {
        toHome()
        app.buttons["Library"].firstMatch.tap()
        XCTAssertTrue(app.buttons["sidebar-version"].waitForExistence(timeout: 5), "the Library drawer")
    }

    /// No button anywhere on screen is the old corner's Settings or Import to Annotate.
    private func assertNoCorner(_ step: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(app.buttons["top-bar-settings"].exists, "\(step): no Settings in a bar", file: file, line: line)
        XCTAssertFalse(app.buttons["top-bar-annotate-import"].exists, "\(step): no Import to Annotate in a bar", file: file, line: line)
    }

    /// A new note with a title and a line, written with the keyboard (Done then shows).
    private func newNote(_ title: String) {
        let compose = app.buttons.matching(identifier: "New Note").allElementsBoundByIndex.first { $0.isHittable }
        XCTAssertNotNil(compose, "a visible New Note")
        compose?.tap()
        let text = app.textViews.firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.tap()
        text.typeText("\(title)\n\nWritten by the note bar test.")
    }

    private func trashOpenNote() {
        if done.exists && done.isHittable { done.tap() }
        app.buttons["Note Menu"].firstMatch.tap()
        let trash = app.buttons["Move to Trash"].firstMatch
        XCTAssertTrue(trash.waitForExistence(timeout: 5))
        trash.tap()
    }

    /// Home, the drawer, a list and an open note on the iPhone stack: no corner buttons; the note's
    /// bar is Mark Up, Claude and “…” (no Edit), Done only while the keyboard is up.
    func testTheBarsHoldOnlyTheirOwnActions() throws {
        guard app.windows.firstMatch.frame.width < 700 else { throw XCTSkip("the iPhone stack") }
        toHome()
        assertNoCorner("Home")
        openDrawer()
        let drawer = app.otherElements["library-drawer"]
        XCTAssertTrue(drawer.buttons["sidebar-settings"].exists, "Settings at the drawer's foot")
        XCTAssertTrue(drawer.buttons["Markup"].exists, "the Markup row, with nothing waiting too")
        shot("bar-01-drawer")
        app.buttons["All Notes"].firstMatch.tap()
        XCTAssertTrue(app.buttons.matching(identifier: "New Note").firstMatch.waitForExistence(timeout: 5))
        assertNoCorner("All Notes")
        let title = "Bar \(UUID().uuidString.prefix(6))"
        newNote(title)
        XCTAssertTrue(done.waitForExistence(timeout: 5), "Done while typing")
        XCTAssertFalse(app.buttons["Edit"].exists, "no Edit")
        shot("bar-02-typing")
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5), "Done leaves with the keyboard")
        XCTAssertEqual(app.keyboards.count, 0)
        for action in ["Mark Up", "Claude", "Note Menu"] {
            let button = app.buttons[action].firstMatch
            XCTAssertTrue(button.exists && button.isHittable, "the note's \(action)")
        }
        XCTAssertFalse(app.buttons["Edit"].exists, "no Edit")
        assertNoCorner("an open note")
        shot("bar-03-reading")
        trashOpenNote()
    }

    /// A tap on a note's text starts editing: the keyboard and Done come; Done puts them away and
    /// leaves. The same on an empty note's blank page.
    func testATapOnTheTextEditsAndDoneEnds() throws {
        guard app.windows.firstMatch.frame.width < 700 else { throw XCTSkip("the iPhone stack") }
        toHome()
        let title = "Tap \(UUID().uuidString.prefix(6))"
        let compose = app.buttons.matching(identifier: "New Note").allElementsBoundByIndex.first { $0.isHittable }
        try XCTUnwrap(compose, "Home's New Note").tap()
        let text = app.textViews.firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.tap()
        text.typeText("\(title)\n\nA line to tap on.")
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5), "reading")
        XCTAssertEqual(app.keyboards.count, 0)

        // A finger tap on the words.
        text.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.15)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the tap brought the keyboard")
        XCTAssertTrue(done.waitForExistence(timeout: 5), "and Done")
        shot("tap-01-editing")
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5), "Done leaves")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "the keyboard went")
        trashOpenNote()

        // An empty note: Done, then a tap on the blank page.
        toHome()
        try XCTUnwrap(app.buttons.matching(identifier: "New Note").allElementsBoundByIndex.first { $0.isHittable }, "New Note").tap()
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        if done.waitForExistence(timeout: 3) { done.tap() }
        XCTAssertTrue(done.waitForNonExistence(timeout: 5), "an empty note, reading")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        let window = app.windows.firstMatch.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.width / 2, dy: window.height * 0.55)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "a tap on the blank page brought the keyboard")
        XCTAssertTrue(done.waitForExistence(timeout: 5), "and Done")
        shot("tap-02-empty-editing")
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        trashOpenNote()
    }

    /// Settings opens from the drawer's foot (the iPhone) and from the split sidebar's (the Max in
    /// landscape, as on iPad and the unfolded Duo).
    func testSettingsFromTheDrawerAndTheSplitSidebar() throws {
        guard app.windows.firstMatch.frame.width < 700 else { throw XCTSkip("starts on the iPhone stack") }
        openDrawer()
        app.buttons["sidebar-settings"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Typewriter scrolling"].waitForExistence(timeout: 5), "Settings")
        shot("settings-01-drawer")
        done.tap()
        XCTAssertTrue(app.staticTexts["Typewriter scrolling"].waitForNonExistence(timeout: 5))

        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        guard app.windows.firstMatch.frame.width >= 700 else { throw XCTSkip("no split in landscape here") }
        try showSplitSidebar()
        let settings = app.buttons["sidebar-settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5) && settings.isHittable, "Settings at the sidebar's foot")
        settings.tap()
        XCTAssertTrue(app.staticTexts["Typewriter scrolling"].waitForExistence(timeout: 5), "Settings from the split sidebar")
        shot("settings-02-split")
        done.tap()
    }

    /// The Markup row opens the Markup screen, whose Import to Annotate (also with nothing waiting)
    /// closes it and opens the import sheet: from the drawer and from the split sidebar.
    func testImportToAnnotateFromTheMarkupScreen() throws {
        guard app.windows.firstMatch.frame.width < 700 else { throw XCTSkip("starts on the iPhone stack") }
        openDrawer()
        try importFromMarkup("drawer")

        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        guard app.windows.firstMatch.frame.width >= 700 else { throw XCTSkip("no split in landscape here") }
        try showSplitSidebar()
        try importFromMarkup("split")
    }

    private func importFromMarkup(_ step: String) throws {
        let row = app.buttons["Markup"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5) && row.isHittable, "\(step): the Markup row")
        row.tap()
        let button = app.buttons["markup-import-to-annotate"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5), "\(step): Import to Annotate on the Markup screen")
        XCTAssertEqual(button.label, "Import to Annotate")
        shot("markup-\(step)-01-screen")
        button.tap()
        let choose = app.buttons["annotate-choose-pdf"]
        XCTAssertTrue(choose.waitForExistence(timeout: 5), "\(step): the import sheet")
        XCTAssertFalse(button.exists, "\(step): the Markup screen closed first")
        shot("markup-\(step)-02-import")
        app.buttons["annotate-import-cancel"].tap()
        XCTAssertTrue(choose.waitForNonExistence(timeout: 5), "\(step): closed")
    }

    /// The split's sidebar on screen (its version line).
    private func showSplitSidebar() throws {
        let version = app.buttons["sidebar-version"].firstMatch
        if version.exists && version.isHittable { return }
        let show = app.buttons["Show Sidebar"].firstMatch
        if show.waitForExistence(timeout: 3) { show.tap() }
        XCTAssertTrue(version.waitForExistence(timeout: 5) && version.isHittable, "the split sidebar")
    }
}
