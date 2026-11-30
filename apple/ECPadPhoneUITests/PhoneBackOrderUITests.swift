import XCTest

/// The order of Home's cards after Back from a note just typed in (2026-11-14, B5), on the
/// Simulator's own library. Each run makes its own notes (a unique prefix) and moves them to the Trash after.
final class PhoneBackOrderUITests: XCTestCase {
    private var app: XCUIApplication!
    private let tag = "Order \(UUID().uuidString.prefix(4))"

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["-ecpad.requireAuth", "NO"]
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

    /// B5: Home's third card, typed in, then Back at once: it is first when the list appears and
    /// still first 1.5 s later (no re-sort under his eyes when the autosave lands).
    func testTheNoteJustTypedInIsFirstWhenHomeAppearsAndStaysFirst() {
        for n in 1...3 { newNote("\(tag) \(n)") }
        XCTAssertEqual(titles(), ["\(tag) 3", "\(tag) 2", "\(tag) 1"])
        cards()[2].tap()
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText(" more")
        back()
        XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout: 5))
        XCTAssertEqual(titles().first, "\(tag) 1", "first as Home appears")
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertEqual(titles().first, "\(tag) 1", "still first 1.5 s later")
    }
}
