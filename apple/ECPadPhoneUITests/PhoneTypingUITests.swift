import XCTest

/// Lists typed through the software keyboard's own keys (autocorrect, inline predictions and
/// auto-capitalization on), as the owner types (2026-10-31: a stray `12.` above "Featured").
/// The editor's caret and scroll behavior is in `ECPadPhoneTests`; this walks the real keyboard.
final class PhoneTypingUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["-ecpad.requireAuth", "NO"]
        app.launch()
    }

    private func newNote() -> XCUIElement {
        XCTAssertTrue(app.buttons["New Note"].firstMatch.waitForExistence(timeout: 10))
        app.buttons.matching(identifier: "New Note").allElementsBoundByIndex.first { $0.isHittable }?.tap()
        let text = app.textViews.firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        return text
    }

    /// Letters, space and Return by tapping the keyboard; anything else through `typeText`.
    private func keys(_ s: String, _ editor: XCUIElement) {
        for ch in s {
            if ch == " " { app.keyboards.keys["space"].tap(); continue }
            if ch == "\n" { app.keyboards.buttons["Return"].tap(); continue }
            guard ch.isLetter else { editor.typeText(String(ch)); continue }
            let lower = app.keyboards.keys[String(ch).lowercased()], upper = app.keyboards.keys[String(ch).uppercased()]
            if lower.exists { lower.tap() } else if upper.exists { upper.tap() } else { editor.typeText(String(ch)) }
        }
    }

    /// The note's text, lowercased (the keyboard capitalizes item starts on its own).
    private func text(_ editor: XCUIElement) -> String { ((editor.value as? String) ?? "").lowercased() }

    private func trashOpenNote() {
        if app.keyboards.count > 0 { app.buttons["Done"].firstMatch.tap() }
        app.buttons["Note Menu"].firstMatch.tap()
        let trash = app.buttons["Move to Trash"].firstMatch
        XCTAssertTrue(trash.waitForExistence(timeout: 5))
        trash.tap()
    }

    func testNumberedListReturnAndBackspaceOnTheKeyboard() {
        let editor = newNote()
        editor.typeText("List keys \(UUID().uuidString.prefix(4))\n\n10. ")
        keys("ten\neleven\n", editor)
        XCTAssertTrue(text(editor).hasSuffix("10. ten\n11. eleven\n12. "), text(editor).debugDescription)
        keys("\n", editor)
        XCTAssertTrue(text(editor).hasSuffix("11. eleven\n"), "Return on the empty 12 ends the list: \(text(editor).debugDescription)")
        keys("featured", editor)
        XCTAssertTrue(text(editor).hasSuffix("11. eleven\nfeatured"), text(editor).debugDescription)

        editor.typeText("\n\n1. ")
        keys("one\n", editor)
        XCTAssertTrue(text(editor).hasSuffix("1. one\n2. "), text(editor).debugDescription)
        app.keyboards.keys["delete"].tap()
        XCTAssertTrue(text(editor).hasSuffix("1. one\n"), "one backspace removes the new marker: \(text(editor).debugDescription)")
        trashOpenNote()
    }
}
