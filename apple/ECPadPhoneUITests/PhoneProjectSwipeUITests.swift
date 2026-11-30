import XCTest

/// A project's Items swipe like every note list (2026-10-19, Eddie: “When I'm in a project and I
/// swipe to remove a note, it does not remove the note”). On the fixture library (`ECPAD_FIXTURE=1`):
/// Remove takes a note off “IM 2026 Thinking” for good while the note stays under All; Delete
/// takes another to the Trash. Each card must leave at once and stay gone.
final class PhoneProjectSwipeUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ECPAD_FIXTURE"] == "1", "needs the fixture library in the app's container")
        app = XCUIApplication()
        app.launchArguments += ["-ecpad.requireAuth", "NO"]
        app.launch()
    }

    /// `ECPAD_SHOTS=<dir>` also writes each step as `project-swipe-….png`.
    private func shot(_ name: String) {
        let png = app.screenshot().pngRepresentation
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["ECPAD_SHOTS"] {
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("project-swipe-\(name).png"))
        }
    }

    private func toHome() {
        for _ in 0..<4 where !app.buttons["Library"].isHittable {
            let back = app.navigationBars.buttons.element(boundBy: 0)
            guard back.waitForExistence(timeout: 5) else { break }
            back.tap()
            _ = app.buttons["Library"].waitForExistence(timeout: 2)
        }
        XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout: 10), "Home")
    }

    private func openLibrary() {
        toHome()
        app.buttons["Library"].firstMatch.tap()
        XCTAssertTrue(app.buttons["sidebar-version"].waitForExistence(timeout: 5), "the Library drawer")
    }

    /// The project's card for the note titled `title` (its label starts “Note: <title>, ”).
    private func card(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Note: \(title), ")).firstMatch
    }

    /// Scrolls the page until `element` sits in the screen's middle (clear of the navigation bar
    /// and the pinned Ask box), where a swipe reaches it.
    private func reveal(_ element: XCUIElement, _ name: String) {
        let height = app.windows.firstMatch.frame.height
        func placed() -> Bool {
            element.exists && element.isHittable && element.frame.minY > height * 0.2 && element.frame.maxY < height * 0.8
        }
        for _ in 0..<10 where !placed() {
            if element.exists && element.frame.minY <= height * 0.2 { app.swipeDown(velocity: .slow) }
            else { app.swipeUp(velocity: .slow) }
        }
        XCTAssertTrue(placed(), name)
    }

    /// Opens the card's trailing swipe actions without a full swipe, then taps `action`.
    private func swipe(_ element: XCUIElement, tap action: String) {
        let start = element.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: element.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5)))
        let button = app.buttons[action].firstMatch
        let shown = button.waitForExistence(timeout: 3)
        shot("actions-\(action.lowercased())")
        XCTAssertTrue(shown, "the \(action) swipe action")
        button.tap()
    }

    func testRemoveAndDeleteANoteFromAProject() {
        openLibrary()
        let project = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "IM 2026 Thinking")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 5))
        project.tap()
        XCTAssertTrue(app.textFields["Ask about IM 2026 Thinking"].waitForExistence(timeout: 5), "the project page")

        // Remove: off the project at once and for good.
        let risks = card("Risks")
        reveal(risks, "the Risks card")
        swipe(risks, tap: "Remove")
        XCTAssertTrue(risks.waitForNonExistence(timeout: 5), "Remove takes the card off at once")
        Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(card("Risks").exists, "the next render must not bring the removed card back")

        // Delete: to the Trash, gone at once and for good.
        let pricing = card("Pricing")
        reveal(pricing, "the Pricing card")
        swipe(pricing, tap: "Delete")
        XCTAssertTrue(pricing.waitForNonExistence(timeout: 5), "Delete takes the card off at once")
        Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(card("Pricing").exists, "the rescan must not bring the deleted card back as In Trash")
        XCTAssertTrue(app.textFields["Ask about IM 2026 Thinking"].exists, "still on the project page")

        // The removed note itself is untouched: still under All.
        openLibrary()
        app.swipeDown()
        let all = app.buttons["All Notes"].firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        all.tap()
        let note = app.buttons["Risks"].firstMatch
        for _ in 0..<10 where !note.exists { app.swipeUp() }
        XCTAssertTrue(note.exists, "Remove never deletes the note")
    }
}
