import XCTest

/// iPad and a Max iPhone in landscape (the regular-width split the iPhone Duo shows unfolded): one labeled sidebar button, at the
/// top leading corner whether the sidebar is open or away, in landscape and portrait. Hide puts the
/// sidebar and list away; Show brings the sidebar itself back; a left swipe over the sidebar hides
/// it, and where it slides over the note (portrait), a tap on the note does too.
final class SplitSidebarUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        // The argument domain overrides the stored settings for this launch only: the columns open.
        app.launchArguments += ["-ecpad.requireAuth", "NO", "-ecpad.drawerOpen", "YES", "-ecpad.focus", "NO"]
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

    private func sidebarButtons() -> [XCUIElement] {
        app.buttons.matching(NSPredicate(format: "label == 'Hide Sidebar' OR label == 'Show Sidebar'"))
            .allElementsBoundByIndex.filter { $0.exists && $0.isHittable }
    }

    /// The one visible sidebar button, named `label`.
    @discardableResult
    private func onlySidebarButton(_ label: String, _ step: String) -> XCUIElement {
        let button = app.buttons[label].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5), "\(step): \(label)")
        let visible = sidebarButtons()
        XCTAssertEqual(visible.count, 1, "\(step): exactly one sidebar button (\(visible.map(\.label)))")
        XCTAssertEqual(visible.first?.label, label, step)
        return visible.first ?? button
    }

    /// The sidebar itself (its version line), not only the list.
    private var sidebarShows: Bool {
        let version = app.buttons["sidebar-version"].firstMatch
        return version.exists && version.isHittable
    }

    func testLandscape() throws { try cycle(.landscapeLeft, "landscape") }

    func testPortrait() throws { try cycle(.portrait, "portrait") }

    /// A Last 7 Days note opened from the sidebar: sidebar | note, no list.
    func testLandscapeSidebarAndNote() throws { try cycle(.landscapeLeft, "landscape-two", sidebarNote: true) }

    func testPortraitSidebarAndNote() throws { try cycle(.portrait, "portrait-two", sidebarNote: true) }

    private func cycle(_ orientation: UIDeviceOrientation, _ tag: String, sidebarNote: Bool = false) throws {
        XCUIDevice.shared.orientation = orientation
        app.launch()
        guard app.windows.firstMatch.frame.width >= 700 else { throw XCTSkip("the split is regular width only (iPad, the unfolded Duo, a Max iPhone in landscape)") }
        if sidebarNote {
            guard app.windows.firstMatch.frame.height >= 600 else { throw XCTSkip("a Max iPhone in landscape: the sidebar | note variant is covered on iPad") }
            // The first note under the sidebar's Last 7 Days header.
            onlySidebarButton("Hide Sidebar", "\(tag) before choosing the note")
            sleep(1)   // the columns settle
            XCTAssertTrue(app.buttons["New Project"].firstMatch.waitForExistence(timeout: 3), "\(tag): the Projects header")
            let header = app.buttons["sidebar-group-recent"].firstMatch   // the group header is a button (2026-11-20)
            guard header.waitForExistence(timeout: 5) else { throw XCTSkip("no recent note in this library's sidebar") }
            let row = app.buttons.allElementsBoundByIndex.filter {
                // In the sidebar column (≤ 340 pt), not the list's See All Notes beside or under it.
                $0.frame.minY >= header.frame.maxY && $0.frame.minX < header.frame.minX + 20 && $0.frame.maxX <= 340 && $0.isHittable
            }.min { $0.frame.minY < $1.frame.minY }
            try XCTUnwrap(row, "a Last 7 Days note in the sidebar").tap()
            XCTAssertTrue(app.buttons["See All Notes"].waitForNonExistence(timeout: 5), "\(tag): sidebar | note, the list away")
            sleep(1)
            shot("\(tag)-0-sidebar-note")
            let today = app.staticTexts["Today"].firstMatch
            XCTAssertFalse(today.exists && today.isHittable, "\(tag): no list's date headers on screen")
        }
        let window = app.windows.firstMatch.frame
        let hide = onlySidebarButton("Hide Sidebar", "\(tag) open")
        XCTAssertTrue(sidebarShows, "\(tag): the sidebar is open")
        let open = hide.frame
        // At the leading edge (inside the safe area: an iPhone in landscape has the island there).
        XCTAssertLessThan(open.minX, window.width * 0.12, "\(tag): at the leading edge (\(open))")
        shot("\(tag)-1-open")
        // The open sidebar's rows are reachable (beside the note or over it): the Projects header's +
        // (a Max iPhone's 440 pt landscape sidebar may scroll it away).
        if window.height >= 600 {
            let add = app.buttons["New Project"].firstMatch
            XCTAssertTrue(add.waitForExistence(timeout: 3) && add.isHittable, "\(tag): the Projects header's +")
        }

        hide.tap()
        let show = onlySidebarButton("Show Sidebar", "\(tag) hidden")
        sleep(1)
        XCTAssertFalse(sidebarShows, "\(tag): the sidebar is away")
        XCTAssertEqual(show.frame.minX, open.minX, accuracy: 32, "\(tag): the same place (\(show.frame) vs \(open))")
        XCTAssertEqual(show.frame.midY, open.midY, accuracy: 8, "\(tag): the same place")
        shot("\(tag)-2-hidden")

        show.tap()
        onlySidebarButton("Hide Sidebar", "\(tag) shown again")
        sleep(1)
        XCTAssertTrue(sidebarShows, "\(tag): the sidebar itself is back, not only the list")
        shot("\(tag)-3-shown-again")

        // A left swipe over the sidebar hides it.
        let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 180, dy: window.height * 0.6))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -160, dy: 0)))
        onlySidebarButton("Show Sidebar", "\(tag) swiped")
        XCTAssertFalse(sidebarShows)
        shot("\(tag)-4-swiped")

        app.buttons["Show Sidebar"].firstMatch.tap()
        onlySidebarButton("Hide Sidebar", "\(tag) shown for the tap")
        sleep(1)
        // Beside the note, the note's text starts right of the columns; over it, under them.
        guard app.textViews.firstMatch.exists else { return }   // no note open in this library
        let overNote = app.textViews.firstMatch.frame.minX < 200
        // A tap on the note's far side: where the columns slide over it, that puts them away.
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.width - 60, dy: window.height * 0.7)).tap()
        sleep(1)
        shot("\(tag)-5-tapped-note")
        if overNote {
            onlySidebarButton("Show Sidebar", "\(tag) tapped the note")
            XCTAssertFalse(sidebarShows)
        } else {
            onlySidebarButton("Hide Sidebar", "\(tag) tiles stay")
            XCTAssertTrue(sidebarShows)
        }
    }
}
