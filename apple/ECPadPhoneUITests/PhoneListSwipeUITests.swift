import XCTest

/// Swipe to indent (2026-10-31, Eddie: “swipe to indent”): a sideways swipe on a list line nests
/// it (right) or un-nests it (left), bullets and numbered items alike, while a vertical swipe
/// still scrolls, a tap still edits and the left-edge swipe still goes back. Makes its own note.
/// UI tests can't see where a line sits in the text view, so the test finds its two nested items
/// by swiping left down the note (a left swipe can only un-nest; elsewhere it does nothing).
final class PhoneListSwipeUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["-ecpad.requireAuth", "NO"]
        app.launch()
    }

    /// `ECPAD_SHOTS=<dir>` also writes each step as `list-swipe-….png`.
    private func shot(_ name: String) {
        let png = app.screenshot().pngRepresentation
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["ECPAD_SHOTS"] {
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("list-swipe-\(name).png"))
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

    private func editor(titled title: String) -> XCUIElement {
        app.textViews.matching(NSPredicate(format: "label == %@", title)).firstMatch
    }

    private func text(_ element: XCUIElement) -> String { element.value as? String ?? "" }

    /// A horizontal drag of `dx` points at height `y` of the window, starting at `x`.
    private func swipe(atY y: CGFloat, fromX x: CGFloat, by dx: CGFloat, hold: TimeInterval = 0) {
        let origin = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: x, dy: y))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: dx, dy: 0)),
                    withVelocity: .default, thenHoldForDuration: hold)
    }

    private func swipeRight(atY y: CGFloat, hold: TimeInterval = 0) {
        swipe(atY: y, fromX: app.windows.firstMatch.frame.width * 0.3, by: 140, hold: hold)
    }

    private func swipeLeft(atY y: CGFloat) {
        swipe(atY: y, fromX: app.windows.firstMatch.frame.width * 0.7, by: -140)
    }

    /// Swipes left at each height from `from` down to `to` until the note changes: the height of
    /// the first nested item there, or nil.
    private func findNested(in note: XCUIElement, from: CGFloat, to: CGFloat) -> CGFloat? {
        let before = text(note)
        var y = from
        while y < to {
            swipeLeft(atY: y)
            if text(note) != before { return y }
            y += 9
        }
        return nil
    }

    func testSwipeIndentsAndOutdentsListItems() throws {
        let tag = String(UUID().uuidString.prefix(6))
        let title = "Swipe \(tag)"
        XCTAssertTrue(app.buttons.matching(identifier: "New Note").firstMatch.waitForExistence(timeout: 10))
        app.buttons.matching(identifier: "New Note").allElementsBoundByIndex.first { $0.isHittable }?.tap()
        let typing = app.textViews.firstMatch
        XCTAssertTrue(typing.waitForExistence(timeout: 5))
        typing.tap()
        // Return continues a list, Tab nests, Return on an empty item steps out or ends the list.
        typing.typeText("\(title)\n\n- Alpha\n\tBeta\n\nGamma\n\n\n1. One\n\tTwo\n\nThree")
        let note = editor(titled: title)
        XCTAssertTrue(note.waitForExistence(timeout: 5), "the note took its title")
        let original = text(note)
        XCTAssertTrue(original.hasSuffix("- Alpha\n  - Beta\n- Gamma\n\n1. One\n   1. Two\n2. Three"), original)
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Done"].firstMatch.waitForNonExistence(timeout: 5), "reading, keyboard down")
        shot("01-note")

        // Bullets: find “Beta”, un-nest it, then nest it again.
        let top = note.frame.minY + 40, bottom = min(note.frame.maxY, app.windows.firstMatch.frame.height * 0.75)
        let beta = try XCTUnwrap(findNested(in: note, from: top, to: bottom), "a left swipe un-nests a bullet")
        XCTAssertTrue(text(note).hasSuffix("- Alpha\n- Beta\n- Gamma\n\n1. One\n   1. Two\n2. Three"), text(note))
        shot("02-beta-outdented")
        swipeRight(atY: beta, hold: 1.0)
        XCTAssertEqual(text(note), original, "a right swipe nests it again")
        shot("03-beta-indented")

        // Numbered: find “Two” below, un-nest it (the list renumbers), nest it again.
        let two = try XCTUnwrap(findNested(in: note, from: beta + 30, to: bottom), "a left swipe un-nests a numbered item")
        XCTAssertTrue(text(note).hasSuffix("- Alpha\n  - Beta\n- Gamma\n\n1. One\n2. Two\n3. Three"), text(note))
        shot("04-two-outdented")
        swipeRight(atY: two)
        XCTAssertEqual(text(note), original, "nested again, renumbered from 1")

        // “Gamma”, just below Beta: a right swipe nests it under Alpha, a left swipe undoes it.
        var gamma: CGFloat?
        for y in stride(from: beta + 9, to: two, by: 9) {
            swipeRight(atY: y)
            if text(note) != original { gamma = y; break }
        }
        let gammaY = try XCTUnwrap(gamma, "a right swipe nests a top-level item")
        XCTAssertTrue(text(note).hasSuffix("- Alpha\n  - Beta\n  - Gamma\n\n1. One\n   1. Two\n2. Three"), text(note))
        shot("05-gamma-indented")
        swipeLeft(atY: gammaY)
        XCTAssertEqual(text(note), original)

        // A vertical swipe over the list scrolls and changes nothing.
        let before = note.screenshot().pngRepresentation
        let start = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.windows.firstMatch.frame.width * 0.5, dy: beta))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -160)))
        Thread.sleep(forTimeInterval: 1)
        XCTAssertNotEqual(note.screenshot().pngRepresentation, before, "the note scrolled")
        XCTAssertEqual(text(note), original, "a scroll indents nothing")
        shot("06-scrolled")

        // A tap still places the caret and edits.
        note.tap()
        XCTAssertTrue(app.buttons["Done"].firstMatch.waitForExistence(timeout: 5), "a tap edits")
        XCTAssertEqual(text(note), original)
        app.buttons["Done"].firstMatch.tap()

        // The left-edge swipe still goes back.
        let edge = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 2, dy: 0))
        edge.press(forDuration: 0.05, thenDragTo: edge.withOffset(CGVector(dx: app.windows.firstMatch.frame.width * 0.8, dy: 0)))
        XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout: 5), "back at Home")
        XCTAssertTrue(app.buttons["Library"].isHittable)
        shot("07-back")

        // Clean up: the note to the Trash.
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the note on Home")
        row.tap()
        XCTAssertTrue(app.buttons["Note Menu"].waitForExistence(timeout: 5))
        app.buttons["Note Menu"].firstMatch.tap()
        let trash = app.buttons["Move to Trash"].firstMatch
        XCTAssertTrue(trash.waitForExistence(timeout: 5))
        trash.tap()
        toHome()
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch.waitForExistence(timeout: 2),
                       "trashed")
    }
}
