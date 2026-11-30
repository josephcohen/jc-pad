import XCTest

/// iPhone smoke tests (iOS Simulator only; scheme `ECPadPhoneUITests`). They create their own
/// notes and projects, so they run on any library, and never need the physical phone.
/// `ECPAD_SHOTS` (set `TEST_RUNNER_ECPAD_SHOTS` for xcodebuild) also writes each step's
/// screenshot there as a PNG. The app is a navigation stack: Home → list → note, with a drawer.
final class PhoneSmokeTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        // The argument domain overrides the stored setting for this launch only.
        app.launchArguments += ["-ecpad.requireAuth", "NO"]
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

    /// The drawer or sidebar is showing: its version line (only they have it; Settings is in every
    /// screen's top-right corner since 2026-11-17).
    private var sidebarShows: Bool { app.buttons["sidebar-version"].exists && app.buttons["sidebar-version"].isHittable }

    /// Back to Home, then open its Library drawer.
    private func goToSidebar() {
        for _ in 0..<4 where !app.buttons["Library"].isHittable {
            guard let back = backButton() else { break }
            back.tap()
            _ = app.buttons["Library"].waitForExistence(timeout: 2)
        }
        if !sidebarShows { app.buttons["Library"].firstMatch.tap() }
        XCTAssertTrue(app.buttons["sidebar-version"].waitForExistence(timeout: 5), "the Library drawer")
    }

    /// The stack's Back: the system's BackButton (the iPhone Duo's vertical bar has no
    /// NavigationBar element), else the navigation bar's first button.
    private func backButton() -> XCUIElement? {
        let system = app.buttons["BackButton"].firstMatch
        if system.waitForExistence(timeout: 2), system.isHittable { return system }
        let bar = app.navigationBars.buttons.element(boundBy: 0)
        return bar.waitForExistence(timeout: 3) ? bar : nil
    }

    /// The sidebar row `label`, then its list.
    private func openSidebarRow(_ label: String) {
        goToSidebar()
        let row = app.buttons[label].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), label)
        row.tap()
    }

    /// The open note's text view, named by the note's title.
    private func editor(titled title: String) -> XCUIElement {
        app.textViews.matching(NSPredicate(format: "label == %@", title)).firstMatch
    }

    /// A visible New Note (the sidebar's, the list's or the note's compose).
    private func compose() {
        let button = app.buttons.matching(identifier: "New Note").allElementsBoundByIndex.first { $0.isHittable }
        XCTAssertNotNil(button, "a visible New Note button")
        button?.tap()
    }

    private func newNote(_ title: String) {
        XCTAssertTrue(app.buttons.matching(identifier: "New Note").firstMatch.waitForExistence(timeout: 10))
        compose()
        let text = app.textViews.firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.tap()
        text.typeText("\(title)\n\nWritten by the iPhone smoke test.")
        XCTAssertTrue(editor(titled: title).waitForExistence(timeout: 5), "the note took its title")
    }

    private func trashOpenNote() {
        app.buttons["Note Menu"].firstMatch.tap()
        let trash = app.buttons["Move to Trash"].firstMatch
        XCTAssertTrue(trash.waitForExistence(timeout: 5))
        trash.tap()
    }

    /// Open, write, switch between two notes from All (the keyboard is up when going back:
    /// it must not cover the list), then trash both.
    func testOpenAndSwitchNotes() {
        let tag = String(UUID().uuidString.prefix(6))
        let alpha = "Smoke Alpha \(tag)", beta = "Smoke Beta \(tag)"
        newNote(alpha)
        openSidebarRow("All Notes")
        newNote(beta)
        shot("smoke-01-beta")
        openSidebarRow("All Notes")
        let alphaRow = app.buttons[alpha].firstMatch
        XCTAssertTrue(alphaRow.waitForExistence(timeout: 5))
        shot("smoke-02-list")
        alphaRow.tap()
        XCTAssertTrue(editor(titled: alpha).waitForExistence(timeout: 5), "switched to Alpha")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons[beta].firstMatch.waitForExistence(timeout: 5))
        app.buttons[beta].firstMatch.tap()
        XCTAssertTrue(editor(titled: beta).waitForExistence(timeout: 5), "switched back to Beta")
        trashOpenNote()
        openSidebarRow("All Notes")
        app.buttons[alpha].firstMatch.tap()
        XCTAssertTrue(editor(titled: alpha).waitForExistence(timeout: 5))
        trashOpenNote()
    }

    /// The note toolbar's Done follows UITextView first-responder changes (no Edit since
    /// 2026-11-20: a tap on the text edits), including an interactive keyboard dismissal that did
    /// not originate in the toolbar.
    func testATapEditsAndDoneResignsTheEditor() {
        let tag = String(UUID().uuidString.prefix(6))
        let title = "Edit button \(tag)"
        newNote(title)

        let done = app.buttons["Done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5), "typing makes the toolbar show Done")
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.keyboards.count, 0)
        XCTAssertFalse(app.buttons["Edit"].exists, "no Edit")

        editor(titled: title).coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.1)).tap()
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))

        app.swipeDown()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5),
                      "native keyboard dismissal updates the toolbar")
        XCTAssertFalse(app.buttons["Pencil"].exists)

        trashOpenNote()
    }

    /// Mark Up sits in the note's toolbar, named and reachable (the iPhone Duo's outer display
    /// may fold bar items into the system More menu). It keeps the note on screen as the editor
    /// shows it, under the mode's bar (Done, “…”; no Revise with Claude since 2026-11-17: Done
    /// hands the marks to Claude); Done leaves at once and the note is editable again.
    func testMarkUpDrawsOnTheNoteAndEnds() throws {
        let title = "Markup button \(UUID().uuidString.prefix(6))"
        newNote(title)
        shot("markup-button-00-typing")
        if app.buttons["Done"].firstMatch.exists { app.buttons["Done"].firstMatch.tap() }
        shot("markup-button-01-note")

        let wide = app.windows.firstMatch.frame.width >= 700
        let sidebarShown = sidebarShows
        let markUp = try hittableToolbarButton("Mark Up")
        XCTAssertEqual(markUp.label, "Mark Up")
        XCTAssertTrue(markUp.isEnabled)
        markUp.tap()

        // The mode's own actions (the Duo exposes no navigation bar element).
        let revise = app.buttons["markup-menu"].firstMatch
        XCTAssertTrue(revise.waitForExistence(timeout: 15), "Mark Up's bar")
        XCTAssertFalse(app.buttons["Revise with Claude"].exists, "Done hands the marks to Claude")
        XCTAssertTrue(editor(titled: title).exists, "the note itself stays on screen")
        XCTAssertFalse(app.buttons["Claude"].exists, "the note's toolbar is away")
        XCTAssertEqual(app.keyboards.count, 0, "no keyboard")
        if wide {
            // iPad (and the Duo's inner display): the note alone, the title between the actions.
            XCTAssertTrue(app.staticTexts["markup-title"].waitForExistence(timeout: 5), "“Mark Up” in the bar")
            XCTAssertTrue(revise.isHittable)
            XCTAssertFalse(sidebarShows, "the sidebar is away")
            XCTAssertFalse(app.buttons["Show Sidebar"].exists || app.buttons["Hide Sidebar"].exists, "no sidebar button")
        }
        shot("markup-button-02-mode")
        let done = app.buttons["markup-done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()
        XCTAssertTrue(revise.waitForNonExistence(timeout: 10), "Done leaves")
        XCTAssertTrue(editor(titled: title).waitForExistence(timeout: 5), "the note remains open")
        if wide {
            sleep(1)
            XCTAssertEqual(sidebarShows, sidebarShown,
                           "the columns as they were")
        }
        XCTAssertTrue(try hittableToolbarButton("Mark Up").exists, "the note's bar is back")
        shot("markup-button-03-done")

        try hittableToolbarButton("Note Menu").tap()
        // Clean-up only: on the Duo's vertical bar a synthesized tap on "…" can land on the text.
        let trash = app.buttons["Move to Trash"].firstMatch
        if trash.waitForExistence(timeout: 5) { trash.tap() }
    }

    /// Launched again with test ink (`-ecpad.markupTestInk`: the Simulator has no Pencil) and,
    /// for `dark`, in Dark Mode.
    private func relaunchWithTestInk(dark: Bool = false) {
        app.terminate()
        app.launchArguments += ["-ecpad.markupTestInk", "YES"]
        if dark { app.launchArguments += ["-ecpad.theme", "dark"] }
        app.launch()
    }

    /// Mark Up with ink, then Done: the marks are the note's (its Mark Up button says “Has
    /// marks”, nothing waits in an inbox); Mark Up again opens them; “…” › Delete Markup asks,
    /// then removes them. (The test ink is never sent to Claude.)
    func testMarksStayOnTheNoteUntilDeleted() throws {
        relaunchWithTestInk()
        let title = "Markup kept \(UUID().uuidString.prefix(6))"
        newNote(title)
        if app.buttons["Done"].firstMatch.exists { app.buttons["Done"].firstMatch.tap() }
        try hittableToolbarButton("Mark Up").tap()
        let revise = app.buttons["markup-menu"].firstMatch
        XCTAssertTrue(revise.waitForExistence(timeout: 15))
        sleep(1)
        shot("markup-kept-01-ink")
        XCTAssertFalse(app.buttons["Save for Later"].exists)
        XCTAssertFalse(app.buttons["Cancel"].exists, "leaving discards nothing: Done")

        app.buttons["markup-done"].firstMatch.tap()
        XCTAssertTrue(revise.waitForNonExistence(timeout: 10), "Done leaves at once")
        XCTAssertFalse(app.buttons["Open"].exists, "no inbox")
        let markUp = try hittableToolbarButton("Mark Up")
        XCTAssertTrue(waitUntil { (markUp.value as? String) == "Has marks" }, "the note has marks")
        shot("markup-kept-02-note")
        markUp.tap()
        XCTAssertTrue(revise.waitForExistence(timeout: 15), "Mark Up again")
        XCTAssertTrue(editor(titled: title).exists)
        shot("markup-kept-03-reopened")

        try hittableToolbarButton("markup-menu").tap()
        let delete = app.buttons["markup-delete"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        delete.tap()
        let confirm = app.buttons["Delete Markup"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "it asks first")
        shot("markup-kept-04-delete")
        confirm.tap()
        XCTAssertTrue(revise.waitForNonExistence(timeout: 10))
        XCTAssertTrue(waitUntil { (try? self.hittableToolbarButton("Mark Up").value as? String) != "Has marks" }, "no marks left")
        try hittableToolbarButton("Note Menu").tap()
        let trash = app.buttons["Move to Trash"].firstMatch
        if trash.waitForExistence(timeout: 5) { trash.tap() }
    }

    /// The mode in Dark Mode with ink (screenshots), then “…” › Delete Markup.
    func testMarkUpInDarkMode() throws {
        relaunchWithTestInk(dark: true)
        // The theme argument is saved as the app's setting: put the default back for later tests
        // (PhoneTaskCheckUITests finds its boxes in light screenshots).
        addTeardownBlock {
            let reset = XCUIApplication()
            reset.launchArguments += ["-ecpad.requireAuth", "NO", "-ecpad.theme", "system"]
            reset.launch()
            reset.terminate()
        }
        let title = "Markup dark \(UUID().uuidString.prefix(6))"
        newNote(title)
        if app.buttons["Done"].firstMatch.exists { app.buttons["Done"].firstMatch.tap() }
        shot("markup-dark-01-note")
        try hittableToolbarButton("Mark Up").tap()
        let revise = app.buttons["markup-menu"].firstMatch
        XCTAssertTrue(revise.waitForExistence(timeout: 15))
        sleep(1)
        shot("markup-dark-02-ink")
        try hittableToolbarButton("markup-menu").tap()
        let delete = app.buttons["markup-delete"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        delete.tap()
        let confirm = app.buttons["Delete Markup"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Delete Markup asks")
        confirm.tap()
        XCTAssertTrue(revise.waitForNonExistence(timeout: 10))
        XCTAssertNotEqual(try hittableToolbarButton("Mark Up").value as? String, "Has marks", "nothing kept")
        try hittableToolbarButton("Note Menu").tap()
        let trash = app.buttons["Move to Trash"].firstMatch
        if trash.waitForExistence(timeout: 5) { trash.tap() }
    }

    private func waitUntil(_ timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
    }

    /// Save PDF to… from Mark Up: the note goes to No Folder as a PDF ("Saved to No Folder"), is
    /// listed in All under PDFs after the notes, opens in the PDF viewer with the pen, and Delete
    /// (long press) moves it to the Trash.
    func testSavePDFToAFolderFromMarkUp() throws {
        let title = "Save PDF \(UUID().uuidString.prefix(6))"
        newNote(title)
        if app.buttons["Done"].firstMatch.exists { app.buttons["Done"].firstMatch.tap() }
        try hittableToolbarButton("Mark Up").tap()
        let revise = app.buttons["markup-menu"].firstMatch
        XCTAssertTrue(revise.waitForExistence(timeout: 15), "Mark Up")

        try hittableToolbarButton("markup-menu").tap()
        let save = app.buttons["Save PDF to…"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 5), "Save PDF to… in Mark Up's menu")
        save.tap()
        let unfiled = app.buttons["markup-save-pdf-folder:"].firstMatch
        XCTAssertTrue(unfiled.waitForExistence(timeout: 10), "the picker lists No Folder")
        shot("save-pdf-01-picker")
        unfiled.tap()
        let notice = app.staticTexts["markup-saved-notice"].firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 10), "the confirmation")
        XCTAssertEqual(notice.label, "Saved to No Folder")
        shot("save-pdf-02-saved")
        app.buttons["markup-done"].firstMatch.tap()
        XCTAssertTrue(revise.waitForNonExistence(timeout: 10), "Mark Up ended")
        XCTAssertNotEqual(try hittableToolbarButton("Mark Up").value as? String, "Has marks", "no markup kept without marks")
        // The PDF's place in All is checked through the iPhone's drawer and stack.
        guard app.windows.firstMatch.frame.width < 700 else {
            try hittableToolbarButton("Note Menu").tap()
            let trash = app.buttons["Move to Trash"].firstMatch
            if trash.waitForExistence(timeout: 5) { trash.tap() }
            return
        }

        goToSidebar()
        app.buttons["All Notes"].firstMatch.tap()
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "PDF: \(title)")).firstMatch
        for _ in 0..<12 where !card.exists { app.swipeUp() }
        XCTAssertTrue(card.waitForExistence(timeout: 10), "listed in All under PDFs")
        shot("save-pdf-03-unfiled")
        card.tap()
        XCTAssertTrue(app.buttons["top-bar-mark-up"].firstMatch.waitForExistence(timeout: 10), "the PDF viewer with the pen")
        shot("save-pdf-04-viewer")

        // Clean up: the PDF to the Trash, then the note.
        try XCTUnwrap(backButton(), "Back to All").tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.press(forDuration: 1.2)
        let delete = app.buttons["Delete"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        delete.tap()
        XCTAssertTrue(card.waitForNonExistence(timeout: 10), "deleted")
        let note = app.buttons[title].firstMatch
        if note.waitForExistence(timeout: 5) {
            note.tap()
            XCTAssertTrue(editor(titled: title).waitForExistence(timeout: 5))
            trashOpenNote()
        }
    }

    /// Real-touch verification on a document in Mark Up (iOS 27 `PaperAnnotatorView`): two-finger
    /// pinch zooms the page in smoothly, and pressing and holding on the page does not jump it.
    func testDocumentMarkUpPinchZoomsAndHoldDoesNotJump() throws {
        guard app.windows.firstMatch.frame.width < 700 else { throw XCTSkip("phone navigation path") }
        let title = "Zoom PDF \(UUID().uuidString.prefix(6))"
        newNote(title)
        if app.buttons["Done"].firstMatch.exists { app.buttons["Done"].firstMatch.tap() }
        try hittableToolbarButton("Mark Up").tap()
        let revise = app.buttons["markup-menu"].firstMatch
        XCTAssertTrue(revise.waitForExistence(timeout: 15))
        try hittableToolbarButton("markup-menu").tap()
        let save = app.buttons["Save PDF to…"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        let unfiled = app.buttons["markup-save-pdf-folder:"].firstMatch
        XCTAssertTrue(unfiled.waitForExistence(timeout: 10))
        unfiled.tap()
        XCTAssertTrue(app.staticTexts["markup-saved-notice"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["markup-done"].firstMatch.tap()
        XCTAssertTrue(revise.waitForNonExistence(timeout: 10))

        goToSidebar()
        app.buttons["All Notes"].firstMatch.tap()
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "PDF: \(title)")).firstMatch
        for _ in 0..<12 where !card.exists { app.swipeUp() }
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()
        let pen = app.buttons["top-bar-mark-up"].firstMatch
        XCTAssertTrue(pen.waitForExistence(timeout: 10))
        pen.tap()

        let scroll = app.scrollViews["paper-document-scroll"].firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 15), "zooming document scroll view")
        let page = app.otherElements["paper-page-0"].firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 10), "first page mounted")
        let widthBefore = page.frame.width
        XCTAssertGreaterThan(widthBefore, 200)

        // Real two-finger pinch zooms the page noticeably wider.
        scroll.pinch(withScale: 1.8, velocity: 1.5)
        let widthAfterPinch = page.frame.width
        XCTAssertGreaterThan(widthAfterPinch, widthBefore * 1.3,
                             "two-finger pinch zoomed page from \(widthBefore) to \(widthAfterPinch)")
        shot("document-markup-pinch-zoomed")

        // Real press-and-hold on the page must not jump the page frame.
        let frameBeforeHold = page.frame
        let center = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: scroll.frame.midX, dy: scroll.frame.midY))
        center.press(forDuration: 1.0)
        shot("document-markup-after-hold")
        let frameAfterHold = page.frame
        XCTAssertEqual(frameAfterHold.minY, frameBeforeHold.minY, accuracy: 6,
                       "holding on the screen did not jump vertically (\(frameBeforeHold.minY) -> \(frameAfterHold.minY))")
        XCTAssertEqual(frameAfterHold.minX, frameBeforeHold.minX, accuracy: 6,
                       "holding on the screen did not jump horizontally (\(frameBeforeHold.minX) -> \(frameAfterHold.minX))")

        // A second two-finger pinch right after holding still zooms smoothly (nothing stuck after hold).
        scroll.pinch(withScale: 1.6, velocity: 1.5)
        XCTAssertGreaterThan(page.frame.width, widthAfterPinch * 1.2,
                             "second pinch after hold zoomed further (\(widthAfterPinch) -> \(page.frame.width))")
        app.buttons["annotator-done"].firstMatch.tap()
        XCTAssertTrue(pen.waitForExistence(timeout: 10))

        // Clean up the fixture PDF and note.
        try XCTUnwrap(backButton(), "Back to All").tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.press(forDuration: 1.2)
        let delete = app.buttons["Delete"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        delete.tap()
        XCTAssertTrue(card.waitForNonExistence(timeout: 10))
        let note = app.buttons[title].firstMatch
        if note.waitForExistence(timeout: 5) {
            note.tap()
            XCTAssertTrue(editor(titled: title).waitForExistence(timeout: 5))
            trashOpenNote()
        }
    }

    /// iPad-width layouts: the Pencil tool picker dragged to the top-right corner (where it sat
    /// over the bar's trailing actions on the iPhone Duo's inner display) never hides Mark Up's
    /// actions: they move to the bottom bar while it is there.
    func testTheToolPickerNeverHidesMarkUpsActions() throws {
        guard app.windows.firstMatch.frame.width >= 700 else { throw XCTSkip("the picker docks at the bottom on an iPhone") }
        let title = "Picker \(UUID().uuidString.prefix(6))"
        newNote(title)
        if app.buttons["Done"].firstMatch.exists { app.buttons["Done"].firstMatch.tap() }
        try hittableToolbarButton("Mark Up").tap()
        let revise = app.buttons["markup-menu"].firstMatch
        XCTAssertTrue(revise.waitForExistence(timeout: 15))
        shot("picker-01-docked")
        // The docked picker's grabber, dragged to the top-right corner.
        let grabber = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.895))
        grabber.press(forDuration: 0.6, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.06)))
        sleep(2)
        shot("picker-02-top-right")
        XCTAssertTrue(revise.waitForExistence(timeout: 5))
        XCTAssertTrue(revise.isHittable, "“…” stays reachable")
        app.buttons["markup-done"].firstMatch.tap()
        XCTAssertTrue(revise.waitForNonExistence(timeout: 10))
        try hittableToolbarButton("Note Menu").tap()
        let trash = app.buttons["Move to Trash"].firstMatch
        if trash.waitForExistence(timeout: 5) { trash.tap() }
    }

    /// A toolbar button by name (identifier or label): directly when it is on screen, else through
    /// the system's More overflow (iOS 27.2 folds extra bar items into it on narrow, vertical bars).
    private func hittableToolbarButton(_ identifier: String) throws -> XCUIElement {
        let matches = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", identifier, identifier))
        _ = matches.firstMatch.waitForExistence(timeout: 5)
        if let direct = matches.allElementsBoundByIndex.first(where: { $0.isHittable }) { return direct }
        let overflow = app.buttons.matching(identifier: "More").allElementsBoundByIndex.first(where: { $0.isHittable })
        try XCTUnwrap(overflow, "a visible \(identifier) button or the system More button").tap()
        shot("toolbar-overflow-\(identifier)")
        let item = app.buttons[identifier].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), identifier)
        return item
    }

    /// The stack: the note over its list over the sidebar; standard back buttons; the sidebar
    /// holds the sole All destination, Projects, Folders and the library menu.
    func testTheStackGoesSidebarListNote() {
        goToSidebar()
        // Only the drawer is reachable while it covers Home; its toolbar stays out of VoiceOver.
        let drawer = app.otherElements["library-drawer"]
        XCTAssertTrue(drawer.exists, "the drawer panel")
        XCTAssertTrue(drawer.buttons["All Notes"].exists, "All Notes is in the drawer")
        XCTAssertFalse(drawer.buttons["All"].exists, "the row reads All Notes (2026-11-20)")
        XCTAssertFalse(drawer.buttons["Search"].exists, "Home's top-right button is the phone's search entry")
        XCTAssertFalse(app.navigationBars.buttons["Library"].exists, "Home's Library is hidden behind the drawer")
        XCTAssertFalse(app.navigationBars.buttons["Search"].exists, "Home's Search is hidden behind the drawer")
        XCTAssertTrue(app.buttons["New Project"].exists, "Projects' +")
        XCTAssertFalse(app.buttons["Folders"].exists, "no Folders space (2026-11-20)")
        XCTAssertFalse(app.buttons["Unfiled"].exists, "no Unfiled row (2026-11-13)")
        XCTAssertFalse(app.buttons["Inbox"].exists, "no Inbox row")
        XCTAssertTrue(drawer.buttons["sidebar-version"].isHittable, "the version line")
        XCTAssertTrue(drawer.buttons["sidebar-settings"].exists, "Settings at the drawer's foot (2026-11-20)")
        shot("smoke-06-sidebar")
        app.buttons["All Notes"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["All Notes"].waitForExistence(timeout: 5), "the All list")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout: 5), "back to Home")
    }

    /// Insights is pushed and pops back; Note Settings and Settings open and close.
    func testInsightsNoteSettingsAndSettings() {
        openSidebarRow("Insights")
        XCTAssertTrue(app.navigationBars["Insights"].waitForExistence(timeout: 5))
        shot("smoke-03-insights")
        if app.staticTexts["People"].exists {
            app.swipeUp()
            shot("smoke-03b-insights-people")
        }
        XCTAssertFalse(app.buttons["Send to Personal OS"].exists, "open loops are sent from the Mac only")
        app.navigationBars["Insights"].buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout: 5), "back to Home")

        openSidebarRow("All Notes")
        let first = app.scrollViews.buttons.element(boundBy: 0)
        if first.waitForExistence(timeout: 5) {
            first.tap()
            if app.buttons["Note Menu"].waitForExistence(timeout: 5) {
                app.buttons["Note Menu"].firstMatch.tap()
                app.buttons["Note Settings…"].firstMatch.tap()
                XCTAssertTrue(app.staticTexts["Note Settings"].waitForExistence(timeout: 5))
                shot("smoke-04-note-settings")
                app.buttons["Done"].firstMatch.tap()
            }
        }

        // Settings from the drawer's foot.
        goToSidebar()
        app.buttons["sidebar-settings"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Typewriter scrolling"].waitForExistence(timeout: 5))
        shot("smoke-05-settings")
        app.buttons["Done"].firstMatch.tap()
    }

    /// Voice: Home's Record tile opens the recording screen (the runner revokes the microphone,
    /// so no audio is captured); its destination picker remains available.
    func testTheFloatingMicOpensTheRecordingScreen() {
        let mic = app.buttons["Record"]
        XCTAssertTrue(mic.waitForExistence(timeout: 10), "Home's Record tile")
        XCTAssertTrue(mic.isHittable)
        shot("voice-01-home-record")

        mic.tap()
        XCTAssertTrue(app.buttons["Save to"].waitForExistence(timeout: 5), "the destination menu")
        XCTAssertTrue(app.buttons["Record"].waitForExistence(timeout: 5), "the big record button, back to Record: no microphone")
        XCTAssertFalse(app.buttons["Stop Recording"].exists, "the runner revokes the microphone: nothing is recorded")
        shot("voice-02-recording-screen")
        app.buttons["Save to"].tap()
        XCTAssertTrue(app.buttons["New note"].waitForExistence(timeout: 5), "the destinations")
        shot("voice-03-destinations")
        app.buttons["New note"].tap()
        let done = app.buttons["Done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()
        XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout: 5), "back to Home")

        goToSidebar()
        XCTAssertEqual(app.buttons.matching(identifier: "Record Voice Memo").allElementsBoundByIndex.filter(\.isHittable).count, 0,
                       "the drawer does not duplicate Home's capture tile")
        shot("voice-05-sidebar")
    }

    /// Projects on the iPhone: make one from the sidebar, its page (title row with + and …, Docs,
    /// Items, the Ask box pinned at the bottom with its mic), a new note from the + (in the Inbox,
    /// listed in the project), back to the page, the note
    /// opened from the project. Screenshots `projects-0N-…` (the brief's `phone-projects/`).
    func testSidebarProjectNote() {
        let tag = String(UUID().uuidString.prefix(4))
        let project = "Walk \(tag)", note = "Walk note \(tag)"
        goToSidebar()
        XCTAssertTrue(app.buttons["New Project"].waitForExistence(timeout: 5))
        shot("projects-01-sidebar")
        app.buttons["New Project"].firstMatch.tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the name prompt")
        field.typeText(project)
        app.alerts.buttons["Create"].tap()
        let box = app.textFields["Ask about \(project)"].firstMatch
        XCTAssertTrue(box.waitForExistence(timeout: 10), "the project's page with its Ask box")
        XCTAssertTrue(app.staticTexts[project].exists, "its name")
        XCTAssertTrue(app.buttons["Add to This Project"].exists, "the title row's +")
        XCTAssertTrue(app.buttons["Project Actions"].exists, "the title row's …")
        XCTAssertTrue(app.otherElements["Docs"].buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "My Doc")).firstMatch.exists,
                      "the Docs group's My Doc row")
        XCTAssertTrue(app.staticTexts["Items"].exists, "the Items section")
        XCTAssertGreaterThan(box.frame.minY, app.windows.firstMatch.frame.height * 0.75,
                             "the box is pinned at the bottom (the empty page's content ends far above it)")
        let mic = app.buttons["Dictate"].firstMatch
        XCTAssertTrue(mic.exists, "the box's mic")
        XCTAssertLessThan(abs(mic.frame.midY - box.frame.midY), mic.frame.height, "the mic sits in the box's row")
        shot("projects-02-project-list")

        // A new note from the title row's +.
        app.buttons["Add to This Project"].firstMatch.tap()
        XCTAssertTrue(app.buttons["New Note"].waitForExistence(timeout: 5), "the + menu")
        compose()
        let text = app.textViews.firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.tap()
        text.typeText("\(note)\n\nA note collected by the project.")
        XCTAssertTrue(editor(titled: note).waitForExistence(timeout: 5))
        shot("projects-03-new-note")

        app.navigationBars.buttons.element(boundBy: 0).tap()
        let item = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Note: \(note)")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10), "listed in the project")
        shot("projects-04-project-with-note")
        item.tap()
        XCTAssertTrue(editor(titled: note).waitForExistence(timeout: 5), "opened from the project")
        if app.keyboards.count > 0 { app.swipeDown() }
        shot("projects-05-note-from-project")

        // Clean up: the note to the Trash, the project too.
        trashOpenNote()
        goToSidebar()
        shot("projects-06-sidebar-with-project")
        let row = app.buttons[project].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.press(forDuration: 1.2)
        let trash = app.buttons["Move to Trash"].firstMatch
        XCTAssertTrue(trash.waitForExistence(timeout: 5))
        trash.tap()
    }
}
