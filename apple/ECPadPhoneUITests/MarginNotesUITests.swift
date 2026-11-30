import XCTest

/// Claude's margin notes on an iPad in landscape (the width of the unfolded Duo and more): Library
/// AI turned on in Settings › Claude, a new note with three paragraphs, the notes beside them
/// (answered on the device: `-ecpad.marginTestNotes`, no key, no network); a tap on a box shows
/// Reply and Hide without moving the caret or bringing up the keyboard; the note's "…" menu hides
/// and shows them. Screenshots light and dark. iPad only (skipped on narrower windows).
final class MarginNotesUITests: XCTestCase {
    private var app: XCUIApplication!
    static let paragraphs = [
        "The harbor was quiet this morning, and I walked the long way round to watch the boats come in.",
        "I keep coming back to the same question about work: what would I build if nobody were watching me?",
        "Dinner with Sam ran late. We talked about moving, about money, and about how tired we both are lately.",
    ]

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["-ecpad.requireAuth", "NO", "-ecpad.drawerOpen", "NO", "-ecpad.focus", "NO",
                                "-ecpad.margins.visible", "YES", "-ecpad.marginTestNotes", "YES"]
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func waitUntil(_ timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
    }

    private func hittable(_ query: XCUIElementQuery, _ label: String) -> XCUIElement? {
        let matches = query.matching(NSPredicate(format: "identifier == %@ OR label == %@", label, label))
        _ = matches.firstMatch.waitForExistence(timeout: 5)
        return matches.allElementsBoundByIndex.first { $0.isHittable }
    }

    /// Settings › Claude › Enable for this library, on (Settings at the sidebar's foot, 2026-11-20).
    private func enableLibraryAI() throws {
        if !(app.buttons["sidebar-settings"].exists && app.buttons["sidebar-settings"].isHittable) {
            if let show = hittable(app.buttons, "Show Sidebar") { show.tap() } else if let library = hittable(app.buttons, "Library") { library.tap() }
        }
        try XCTUnwrap(hittable(app.buttons, "sidebar-settings"), "Settings at the sidebar's foot").tap()
        let toggle = app.switches["Enable for this library"].firstMatch
        XCTAssertTrue(app.buttons["Done"].firstMatch.waitForExistence(timeout: 10), "Settings")
        sleep(1)
        // The form loads its rows as they scroll in.
        for _ in 0..<20 where !(toggle.exists && toggle.isHittable) {
            // A drag in the middle of the Settings sheet (the list behind it is a collection view too).
            let window = app.windows.firstMatch
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)))
        }
        shot("margins-settings-scrolled")
        XCTAssertTrue(toggle.exists, "Settings › Claude has the Library AI switch")
        if toggle.value as? String != "1" { toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap() }
        XCTAssertTrue(waitUntil(5) { toggle.value as? String == "1" }, "on")
        shot("margins-settings-switch")
        try XCTUnwrap(hittable(app.buttons, "Done"), "Done").tap()
        if let hide = hittable(app.buttons, "Hide Sidebar") { hide.tap() }
    }

    private func newNote(_ title: String) throws {
        XCTAssertTrue(app.buttons.matching(identifier: "New Note").firstMatch.waitForExistence(timeout: 10))
        try XCTUnwrap(app.buttons.matching(identifier: "New Note").allElementsBoundByIndex.first { $0.isHittable }, "New Note").tap()
        let text = app.textViews.firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.tap()
        text.typeText("\(title)\n\n" + Self.paragraphs.joined(separator: "\n\n"))
        XCTAssertTrue(app.textViews.matching(NSPredicate(format: "label == %@", title)).firstMatch.waitForExistence(timeout: 5))
        // Done: no keyboard over the screenshots; the save that follows asks for the notes.
        if let done = hittable(app.buttons, "Done") { done.tap() }
    }

    private func box(_ i: Int) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", String(Self.comments[i].prefix(30)))).firstMatch
    }

    static let comments = [
        "You walk the long way when something is on your mind",
        "This question came up twice last month",
        "Tiredness keeps appearing next to money",
    ]

    func testMarginNotesOnAnIPadInLandscapeLight() throws { try run(dark: false) }

    func testMarginNotesOnAnIPadInLandscapeDark() throws { try run(dark: true) }

    private func run(dark: Bool) throws {
        let tag = dark ? "dark" : "light"
        app.launchArguments += ["-ecpad.theme", dark ? "dark" : "light"]
        if dark {
            // The theme argument is saved as the app's setting: put the default back for later tests.
            addTeardownBlock {
                let reset = XCUIApplication()
                reset.launchArguments += ["-ecpad.requireAuth", "NO", "-ecpad.theme", "system"]
                reset.launch()
                reset.terminate()
            }
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        guard app.windows.firstMatch.frame.width >= 1000 else {
            throw XCTSkip("an iPad in landscape: the iPhones' panes are narrower than the column (hosted tests cover the Duo's sizes)")
        }
        try enableLibraryAI()
        let title = "Margins \(UUID().uuidString.prefix(6))"
        try newNote(title)
        for i in 0..<3 { XCTAssertTrue(box(i).waitForExistence(timeout: 20), "note \(i + 1) beside its paragraph") }
        let first = box(0), paragraph = app.textViews.firstMatch
        XCTAssertGreaterThan(first.frame.minX, paragraph.frame.minX + 500, "in the margin, right of the text")
        sleep(1)
        shot("margins-ipad-landscape-\(tag)")

        // A tap: Reply and Hide, no keyboard.
        first.tap()
        let reply = app.buttons["Reply to this comment"].firstMatch, hide = app.buttons["Hide this comment"].firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 5) && hide.exists, "Reply and Hide")
        XCTAssertGreaterThanOrEqual(hide.frame.height, 44)
        XCTAssertFalse(app.keyboards.firstMatch.exists, "a tap on a box never brings the keyboard")
        XCTAssertFalse(app.buttons["Done"].firstMatch.exists, "still reading, not editing")
        sleep(1)
        shot("margins-ipad-landscape-\(tag)-tapped")

        // A tap on the text (reading: no keyboard) puts it back.
        paragraph.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.9)).tap()
        if let done = hittable(app.buttons, "Done") { done.tap() }
        XCTAssertTrue(reply.waitForNonExistence(timeout: 5), "back to rest")

        // The note's "…" menu hides and shows them.
        try XCTUnwrap(hittable(app.buttons, "Note Menu"), "Note Menu").tap()
        try XCTUnwrap(hittable(app.buttons, "Hide Margin Notes"), "Hide Margin Notes in the note's menu").tap()
        XCTAssertTrue(first.waitForNonExistence(timeout: 5), "hidden")
        try XCTUnwrap(hittable(app.buttons, "Note Menu"), "Note Menu").tap()
        try XCTUnwrap(hittable(app.buttons, "Show Margin Notes"), "Show Margin Notes").tap()
        XCTAssertTrue(box(0).waitForExistence(timeout: 5), "shown again")

        // Clean up: the note to the Trash.
        try XCTUnwrap(hittable(app.buttons, "Note Menu"), "Note Menu").tap()
        let trash = app.buttons["Move to Trash"].firstMatch
        if trash.waitForExistence(timeout: 5) { trash.tap() }
    }
}
