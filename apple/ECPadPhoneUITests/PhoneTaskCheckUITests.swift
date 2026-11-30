import XCTest

/// Tap a task's box to check it (2026-10-31; the owner: EC Pad must feel seamless on the phone).
/// With the keyboard up the tick leaves the caret where it was; with the keyboard down it stays
/// down; a tap on the item's text still edits. Makes its own note. UI tests can't see where a
/// box is drawn, so the test finds the boxes in its own screenshot (re-measured after every
/// keyboard change: the note's position moves with it).
final class PhoneTaskCheckUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["-ecpad.requireAuth", "NO"]
        app.launch()
    }

    /// `ECPAD_SHOTS=<dir>` also writes each step as `task-check-….png`.
    private func shot(_ name: String) {
        let png = app.screenshot().pngRepresentation
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["ECPAD_SHOTS"] {
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("task-check-\(name).png"))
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

    private func tap(x: CGFloat, y: CGFloat) {
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)).tap()
    }

    private var keyboardUp: Bool { app.keyboards.firstMatch.exists }

    /// The box column, in points from the window's leading edge: the right edge of each drawn box
    /// (a 12 pt dark run there; the heading's letters and the text start elsewhere).
    private let boxColumn: ClosedRange<CGFloat> = 31...36
    /// Where to tap a box (its center is about 29 pt in on an iPhone at the default text size).
    private let boxX: CGFloat = 29

    /// The vertical centers (window points) of the task boxes on screen, top to bottom.
    private func boxCenters() -> [CGFloat] {
        let window = app.windows.firstMatch.frame
        guard let image = app.screenshot().image.cgImage else { return [] }
        let scale = CGFloat(image.width) / window.width
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height)
        guard let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return [] }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bottom = keyboardUp ? app.keyboards.firstMatch.frame.minY : window.maxY - 60
        let columns = Int(boxColumn.lowerBound * scale)...Int(boxColumn.upperBound * scale)
        var runs: [(start: Int, end: Int)] = []
        for row in Int(120 * scale)..<min(height, Int(bottom * scale)) {
            guard columns.contains(where: { pixels[row * width + $0] < 200 }) else { continue }
            if let last = runs.last, row - last.end <= 2 { runs[runs.count - 1].end = row } else { runs.append((row, row)) }
        }
        // A box: about 12 pt tall, and across its middle row a 10–13 pt wide shape starting right of
        // the text column's edge (a letter there, like “End”'s, is shorter or reaches further).
        return runs.compactMap { run in
            let tall = CGFloat(run.end - run.start + 1) / scale
            guard (10.5...13.5).contains(tall) else { return nil }
            let middle = (run.start + run.end) / 2
            let dark = (Int(18 * scale)..<Int(41 * scale)).filter { pixels[middle * width + $0] < 200 }
            guard let left = dark.first, let right = dark.last else { return nil }
            let minX = CGFloat(left) / scale, maxX = CGFloat(right) / scale
            return minX >= 22 && maxX <= 36 ? CGFloat(run.start + run.end) / 2 / scale : nil
        }
    }

    private func firstBox() throws -> CGFloat {
        Thread.sleep(forTimeInterval: 0.6) // the keyboard's animation and the note's settling
        return try XCTUnwrap(boxCenters().first, "a task box on screen")
    }

    func testTappingABoxChecksItWithoutTouchingTheKeyboardOrTheCaret() throws {
        let tag = String(UUID().uuidString.prefix(6))
        let title = "Tasks \(tag)"
        XCTAssertTrue(app.buttons.matching(identifier: "New Note").firstMatch.waitForExistence(timeout: 10))
        app.buttons.matching(identifier: "New Note").allElementsBoundByIndex.first { $0.isHittable }?.tap()
        let typing = app.textViews.firstMatch
        XCTAssertTrue(typing.waitForExistence(timeout: 5))
        typing.tap()
        // Return continues a checklist with an open box; Return on an empty item ends it.
        typing.typeText("\(title)\n\n- [ ] Milk\nEggs\n\n\nEnd")
        let note = editor(titled: title)
        XCTAssertTrue(note.waitForExistence(timeout: 5), "the note took its title")
        let original = text(note)
        XCTAssertTrue(original.hasSuffix("- [ ] Milk\n- [ ] Eggs\n\nEnd"), original)
        XCTAssertEqual(boxCenters().count, 2, "Milk's and Eggs' boxes")
        shot("01-typed")

        // Keyboard up, caret at the end: the tick keeps both.
        var milk = try firstBox()
        tap(x: boxX, y: milk)
        XCTAssertTrue(text(note).hasSuffix("- [x] Milk\n- [ ] Eggs\n\nEnd"), text(note))
        XCTAssertTrue(keyboardUp, "the keyboard stays up")
        shot("02-checked-keyboard-up")
        typing.typeText("!")
        XCTAssertTrue(text(note).hasSuffix("- [x] Milk\n- [ ] Eggs\n\nEnd!"), "typing goes where the caret was: \(text(note))")
        typing.typeText(XCUIKeyboardKey.delete.rawValue)

        // Keyboard down: a tick keeps it down; a second tap unticks.
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Done"].firstMatch.waitForNonExistence(timeout: 5), "reading, keyboard down")
        milk = try firstBox()
        tap(x: boxX, y: milk)
        XCTAssertEqual(text(note), original, "unticked")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(keyboardUp, "the keyboard stays down")
        XCTAssertFalse(app.buttons["Done"].firstMatch.exists, "still reading")
        shot("03-unchecked-keyboard-down")
        tap(x: boxX, y: milk)
        XCTAssertTrue(text(note).hasSuffix("- [x] Milk\n- [ ] Eggs\n\nEnd"), text(note))
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(keyboardUp)
        shot("04-checked-keyboard-down")

        // A tap on the item's text still places the caret and ticks nothing.
        tap(x: boxX + 60, y: milk)
        XCTAssertTrue(app.buttons["Done"].firstMatch.waitForExistence(timeout: 5), "a tap on the text edits")
        XCTAssertTrue(text(note).hasSuffix("- [x] Milk\n- [ ] Eggs\n\nEnd"), text(note))
        shot("05-text-tap-edits")
        app.buttons["Done"].firstMatch.tap()

        // Clean up: the note to the Trash.
        toHome()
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
