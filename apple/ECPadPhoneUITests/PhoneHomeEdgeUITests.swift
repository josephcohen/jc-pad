import XCTest

/// Home's left edge (2026-11-14, B7), on the Simulator's own library. Each run makes its own notes (a unique prefix) and moves them to the Trash after.
final class PhoneHomeEdgeUITests: XCTestCase {
    private var app: XCUIApplication!
    private let tag = "Edge \(UUID().uuidString.prefix(4))"

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["-ecpad.requireAuth", "NO"]
        // The largest text: Home is taller than the screen with a few cards, so a swipe scrolls it.
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
        app.launch()
        XCTAssertTrue(app.buttons["New Note"].firstMatch.waitForExistence(timeout: 10), "Home")
    }

    override func tearDown() {
        // The notes this run made go to the Trash.
        for _ in 0..<4 {
            guard app.buttons["Library"].exists, let card = cards().first else { break }
            card.tap()   // the note's own menu (a card's long press keeps the app busy for a minute)
            let menu = app.buttons["Note Menu"].firstMatch
            guard menu.waitForExistence(timeout: 5) else { break }
            menu.tap()
            let trash = app.buttons["Move to Trash"].firstMatch
            guard trash.waitForExistence(timeout: 3) else { break }
            trash.tap()
            if !app.buttons["Library"].waitForExistence(timeout: 3) { back() }
        }
        super.tearDown()
    }

    private func back() {
        let button = app.navigationBars.buttons.element(boundBy: 0)
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()
    }

    private func newNote(_ title: String) {
        app.buttons.matching(identifier: "New Note").allElementsBoundByIndex.first { $0.isHittable }?.tap()
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("\(title)\n\nA few words.")
        back()
        XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout: 5))
    }

    /// This run's cards on Home, top to bottom.
    private func cards() -> [XCUIElement] {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", tag)).allElementsBoundByIndex
            .filter { $0.exists && $0.frame.height > 0 }
            .sorted { $0.frame.minY < $1.frame.minY }
    }

    private func titles() -> [String] { cards().map(\.label) }

    /// B7: the left edge of Home is the cards' and the list's: a tap in the first card's leftmost
    /// points opens it, a swipe up from x = 10 scrolls; only a drag from the screen's edge opens
    /// the drawer.
    func testTheLeftEdgeTapsScrollsAndOnlyTheScreenEdgeOpensTheDrawer() throws {
        for n in 1...3 { newNote("\(tag) \(n)") }
        let window = app.windows.firstMatch
        let origin = window.coordinate(withNormalizedOffset: .zero)

        // A tap 4 pt inside the first card's left edge (inside the old 24 pt strip).
        let card = try XCTUnwrap(cards().first)
        XCTAssertLessThan(card.frame.minX + 4, 24, "inside where the strip was")
        origin.withOffset(CGVector(dx: card.frame.minX + 4, dy: card.frame.midY)).tap()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 5), "the note opened")
        back()
        XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout: 5))

        // A swipe up that starts at x = 10 scrolls Home.
        let first = try XCTUnwrap(cards().first)
        let before = first.frame.minY
        let start = origin.withOffset(CGVector(dx: 10, dy: window.frame.height * 0.8))
        start.press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: 10, dy: window.frame.height * 0.2)))
        XCTAssertLessThan(first.frame.minY, before - 40, "Home scrolled")
        app.swipeDown()
        app.swipeDown()

        // From the screen's edge: the drawer opens.
        let edge = origin.withOffset(CGVector(dx: 1, dy: window.frame.height * 0.5))
        edge.press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: window.frame.width * 0.7, dy: window.frame.height * 0.5)))
        let version = app.buttons["sidebar-version"].firstMatch
        XCTAssertTrue(version.waitForExistence(timeout: 5) && version.isHittable, "the drawer is open")
        origin.withOffset(CGVector(dx: window.frame.width - 20, dy: window.frame.height * 0.5)).tap()   // the dimmed Home closes it
        XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout: 5))
    }
}
