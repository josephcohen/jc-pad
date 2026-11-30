import XCTest

/// Making headings on the iPhone through the real keyboard path (`shouldChangeTextIn`, `insertText`,
/// `deleteBackward`). Each test writes its own new note (which starts as `# `) and trashes it.
/// `ECPAD_SHOTS` (`TEST_RUNNER_ECPAD_SHOTS` for xcodebuild) also saves each step's screenshot.
final class PhoneHeadingUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["-ecpad.requireAuth", "NO"]
        app.launch()
    }

    private func shot(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["ECPAD_SHOTS"] else { return }
        try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    private func newNote() -> XCUIElement {
        let compose = app.buttons.matching(identifier: "New Note")
        XCTAssertTrue(compose.firstMatch.waitForExistence(timeout: 10))
        compose.allElementsBoundByIndex.first { $0.isHittable }?.tap()
        let text = app.textViews.firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.tap()
        // The keyboard's first-run swipe-typing card can cover the text.
        if app.buttons["Continue"].waitForExistence(timeout: 1) { app.buttons["Continue"].tap() }
        return text
    }

    private func value(_ text: XCUIElement) -> String { text.value as? String ?? "" }

    private func trash() {
        if app.keyboards.count > 0 { app.swipeDown() }
        app.buttons["Note Menu"].firstMatch.tap()
        let trash = app.buttons["Move to Trash"].firstMatch
        XCTAssertTrue(trash.waitForExistence(timeout: 5))
        trash.tap()
    }

    /// Title, Return to body, `## ` + Return, a blank line, and Backspace on an emptied heading
    /// removing its hidden `## ` in one step.
    func testTypingHeadingsWithTheKeyboard() {
        let text = newNote()
        XCTAssertEqual(value(text), "# ", "a new note starts as a title heading")
        text.typeText("Title\nbody one\n## second\n\nafter")
        XCTAssertEqual(value(text), "# Title\nbody one\n## second\n\nafter")
        shot("headings-01-typed")
        text.typeText("\n## Sub")
        text.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3))
        XCTAssertEqual(value(text), "# Title\nbody one\n## second\n\nafter\n## ")
        text.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertEqual(value(text), "# Title\nbody one\n## second\n\nafter\n", "one Backspace takes the hidden prefix")
        trash()
    }

    /// A tap at the start of the title puts the caret after its hidden `# `; Return there moves the
    /// title down whole (it used to leave an empty `# ` above and turn the title into body text).
    func testReturnAtTheStartOfTheTitleMovesItDown() {
        let text = newNote()
        text.typeText("Title\nbody")
        // The title's first line: the column's left edge, half an H1 line below the text's top.
        text.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 18, dy: 40)).tap()
        text.typeText("Z")
        XCTAssertEqual(value(text), "# ZTitle\nbody", "the tap put the caret at the title's first letter")
        text.typeText(XCUIKeyboardKey.delete.rawValue)
        text.typeText("\n")
        XCTAssertEqual(value(text), "\n# Title\nbody", "the title moved down intact")
        text.typeText("Z")
        XCTAssertEqual(value(text), "\n# ZTitle\nbody", "the caret stayed at the title's first letter")
        shot("headings-02-return-at-title-start")
        trash()
    }
}
