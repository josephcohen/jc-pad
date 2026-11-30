import XCTest

/// The book reader end to end on the Simulator (scheme `ECPadPhoneUITests`): the fixture book
/// (`-ecpad.bookTestFixture YES` writes it into the Simulator library's `Books/`) opens from
/// Folders › Books, turns a page by its edge and by the footer, takes a highlight from a stroke
/// over its words (`-ecpad.bookTestFingerInk YES`: a finger stands in for the Pencil, which the
/// Simulator lacks), lists it on the Highlights page, opens there from it, and reopens at the
/// same page. `ECPAD_SHOTS` saves each step's screenshot.
final class PhoneBookUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["-ecpad.requireAuth", "NO", "-ecpad.bookTestFixture", "YES", "-ecpad.bookTestFingerInk", "YES"]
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

    private func backButton() -> XCUIElement? {
        let system = app.buttons["BackButton"].firstMatch
        if system.waitForExistence(timeout: 2), system.isHittable { return system }
        let bar = app.navigationBars.buttons.element(boundBy: 0)
        return bar.waitForExistence(timeout: 3) ? bar : nil
    }

    private func goToSidebar() {
        for _ in 0..<4 where !app.buttons["Library"].isHittable {
            guard let back = backButton() else { break }
            back.tap()
            _ = app.buttons["Library"].waitForExistence(timeout: 2)
        }
        // The drawer's version line (Settings is in every screen's top-right corner since 2026-11-17).
        let version = app.buttons["sidebar-version"]
        if !(version.exists && version.isHittable) { app.buttons["Library"].firstMatch.tap() }
        XCTAssertTrue(version.waitForExistence(timeout: 5), "the Library drawer")
    }

    /// A point of `element` in the window's coordinates (an element-relative tap on the page
    /// view is not delivered to it by XCUITest; the same point from the window is).
    private func point(_ element: XCUIElement, _ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        let frame = element.frame
        return app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.minX + frame.width * x, dy: frame.minY + frame.height * y))
    }

    /// The chapter is laid out (the page number's value says so).
    private func waitUntilReady(_ timeout: TimeInterval = 20) -> Bool {
        waitUntil(timeout) { (self.app.staticTexts["book-page-number"].value as? String) == "ready" && self.pageNumber() >= 1 }
    }

    /// Undo is in the bar at regular width, in “…” on a phone's width.
    private func undoEnabled() -> Bool {
        let bar = app.buttons["book-undo"].firstMatch
        if bar.exists && bar.isHittable { return waitUntil { bar.isEnabled } }
        app.buttons["book-more"].firstMatch.tap()
        let item = app.buttons["book-undo"].firstMatch
        let enabled = item.waitForExistence(timeout: 5) && item.isEnabled
        // Close the menu without choosing.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)).tap()
        return enabled
    }

    /// “3 of 6 · 13%” → 3.
    private func pageNumber() -> Int {
        let label = app.staticTexts["book-page-number"].label
        return Int(label.split(separator: " ").first ?? "") ?? -1
    }

    private func waitUntil(_ timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
    }

    private func openBookFromFolders() {
        goToSidebar()
        // The Books folder from All's filter (2026-11-20: no Folders space).
        app.buttons["All Notes"].firstMatch.tap()
        let filter = app.buttons["folder-filter"].firstMatch
        XCTAssertTrue(filter.waitForExistence(timeout: 10), "All's folder filter")
        filter.tapMenu()
        let folder = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Books")).firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 15), "the Books folder")
        folder.tap()
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Book: The Mill at Evening")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 15), "the book's card")
        shot("book-01-card")
        card.tap()
        XCTAssertTrue(app.staticTexts["book-page-number"].waitForExistence(timeout: 20), "the reader")
        XCTAssertTrue(waitUntilReady(), "laid out")
    }

    func testReadTurnHighlightAndReopenAtTheSamePlace() throws {
        openBookFromFolders()
        // Start from the chapter's first page whatever an earlier run left.
        let previous = app.buttons["book-previous"]
        for _ in 0..<12 where pageNumber() > 1 && previous.isEnabled { previous.tap(); _ = waitUntilReady(5) }
        if pageNumber() > 1 { app.buttons["book-contents"].tap(); app.buttons["book-contents-row"].firstMatch.tap() }
        XCTAssertTrue(waitUntil { self.pageNumber() == 1 })
        shot("book-02-reader")

        // An edge tap turns, then the footer's Next Page.
        let page = app.otherElements["book-page-area"].firstMatch
        XCTAssertTrue(page.exists)
        point(page, 0.95, 0.5).tap()
        XCTAssertTrue(waitUntil { self.pageNumber() == 2 }, "an edge tap turns the page: \(app.staticTexts["book-page-number"].label)")
        app.buttons["book-next"].tap()
        XCTAssertTrue(waitUntil { self.pageNumber() == 3 }, "Next Page")
        app.buttons["book-previous"].tap()
        XCTAssertTrue(waitUntil { self.pageNumber() == 2 })

        // A stroke across a line of text (the middle of the page) becomes a highlight.
        point(page, 0.3, 0.42).press(forDuration: 0.05, thenDragTo: point(page, 0.7, 0.42))
        shot("book-03-highlight")
        XCTAssertTrue(undoEnabled(), "the highlight can be undone")

        // Done; the Highlights page lists it under the book.
        app.buttons["book-done"].tap()
        XCTAssertTrue(app.staticTexts["book-page-number"].waitForNonExistence(timeout: 10))
        goToSidebar()
        let highlights = app.buttons["Highlights"].firstMatch
        XCTAssertTrue(highlights.waitForExistence(timeout: 10), "the Highlights row")
        highlights.tap()
        let source = app.buttons["The Mill at Evening"].firstMatch
        _ = source.waitForExistence(timeout: 10)
        shot("book-04-highlights-page")
        XCTAssertTrue(source.exists, "the book among the sources: \(app.debugDescription.prefix(3000))")
        XCTAssertTrue(app.staticTexts["Book"].firstMatch.exists, "named as a book")

        // Its title opens the book where the passage is.
        source.tap()
        XCTAssertTrue(app.staticTexts["book-page-number"].waitForExistence(timeout: 20))
        XCTAssertTrue(waitUntilReady() && waitUntil(15) { self.pageNumber() == 2 }, "at the passage: \(app.staticTexts["book-page-number"].label)")
        shot("book-05-from-highlights")
        app.buttons["book-done"].tap()

        // Reopened from its card: the same page.
        app.terminate()
        app.launch()
        openBookFromFolders()
        XCTAssertTrue(waitUntil(15) { self.pageNumber() == 2 }, "reopened at the same place after relaunch")
        shot("book-06-reopened")
        app.buttons["book-done"].tap()

        // Clean up: remove the passage on the Highlights page.
        goToSidebar()
        app.buttons["Highlights"].firstMatch.tap()
        let passage = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "the")).element(boundBy: 1)
        if passage.waitForExistence(timeout: 5) {
            passage.press(forDuration: 1.2)
            let remove = app.buttons["Remove Highlight"].firstMatch
            if remove.waitForExistence(timeout: 5) { remove.tap() }
        }
    }
}
