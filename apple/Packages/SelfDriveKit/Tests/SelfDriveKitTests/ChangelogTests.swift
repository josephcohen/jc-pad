import Foundation
import XCTest
@testable import SelfDriveKit

final class ChangelogTests: XCTestCase {
    private let sample = """
    [
      {"build": 3, "date": "2026-11-30", "items": ["Added the Changelog", "Fixed printing"]},
      {"build": 2, "date": "2026-11-29", "items": ["Send feedback from the sidebar"]},
      {"build": 1, "date": "2026-02-28", "items": ["First build"]}
    ]
    """

    private func entry(_ build: Int, _ date: String = "2026-11-30", _ items: [String] = ["A change"]) -> ChangelogBuild {
        ChangelogBuild(build: build, date: date, items: items)
    }

    private func assertRefused(_ builds: [ChangelogBuild], _ expected: ChangelogValidationError,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try ChangelogValidator.validate(builds: builds), file: file, line: line) { error in
            XCTAssertEqual(error as? ChangelogValidationError, expected, file: file, line: line)
        }
    }

    func testDecodesTheBundledFormat() throws {
        let builds = try JSONDecoder().decode([ChangelogBuild].self, from: Data(sample.utf8))
        XCTAssertEqual(builds.map(\.build), [3, 2, 1])
        XCTAssertEqual(builds[0].date, "2026-11-30")
        XCTAssertEqual(builds[0].items, ["Added the Changelog", "Fixed printing"])
        XCTAssertEqual(builds[0].id, 3)
        XCTAssertNoThrow(try ChangelogValidator.validate(builds: builds))
    }

    func testDecodingFailsWithoutItems() {
        let broken = #"[{"build": 1, "date": "2026-11-30"}]"#
        XCTAssertThrowsError(try JSONDecoder().decode([ChangelogBuild].self, from: Data(broken.utf8)))
    }

    func testRoundTrips() throws {
        let builds = [entry(2), entry(1, "2026-11-01", ["One", "Two"])]
        let data = try JSONEncoder().encode(builds)
        XCTAssertEqual(try JSONDecoder().decode([ChangelogBuild].self, from: data), builds)
    }

    func testEmptyIsRefused() {
        assertRefused([], .empty)
    }

    func testBuildsMustStrictlyDescend() {
        assertRefused([entry(2), entry(2)], .notDescending(build: 2, previous: 2))
        assertRefused([entry(2), entry(3)], .notDescending(build: 3, previous: 2))
        assertRefused([entry(5), entry(4), entry(9)], .notDescending(build: 9, previous: 4))
        XCTAssertNoThrow(try ChangelogValidator.validate(builds: [entry(10), entry(4), entry(1)]))
    }

    func testEveryBuildNeedsAnItem() {
        assertRefused([entry(2), entry(1, "2026-11-30", [])], .noItems(build: 1))
    }

    func testItemsMustNotBeEmpty() {
        assertRefused([entry(1, "2026-11-30", ["Fine", ""])], .emptyItem(build: 1))
        assertRefused([entry(1, "2026-11-30", ["   "])], .emptyItem(build: 1))
    }

    func testItemsAreAtMost140Characters() {
        let longest = String(repeating: "a", count: 140)
        XCTAssertNoThrow(try ChangelogValidator.validate(builds: [entry(1, "2026-11-30", [longest])]))
        assertRefused([entry(1, "2026-11-30", [longest + "b"])], .itemTooLong(build: 1, length: 141))
        // Counted as Unicode scalars, like the gate script's Python.
        let accented = String(repeating: "e\u{301}", count: 71)
        assertRefused([entry(1, "2026-11-30", [accented])], .itemTooLong(build: 1, length: 142))
    }

    func testItemsAreOneLine() {
        assertRefused([entry(1, "2026-11-30", ["Two\nlines"])], .lineBreak(build: 1))
    }

    func testDatesMustBeRealDays() {
        assertRefused([entry(1, "2026-11-3")], .invalidDate(build: 1, date: "2026-11-3"))
        assertRefused([entry(1, "30-11-2026")], .invalidDate(build: 1, date: "30-11-2026"))
        assertRefused([entry(1, "2026/11/30")], .invalidDate(build: 1, date: "2026/11/30"))
        assertRefused([entry(1, "2026-02-31")], .invalidDate(build: 1, date: "2026-02-31"))
        assertRefused([entry(1, "2026-13-01")], .invalidDate(build: 1, date: "2026-13-01"))
        assertRefused([entry(1, "")], .invalidDate(build: 1, date: ""))
        XCTAssertNoThrow(try ChangelogValidator.validate(builds: [entry(1, "2028-02-29")]))
    }

    func testParseDayIsMidnightUTC() throws {
        let day = try XCTUnwrap(ChangelogBuild.parseDay("2026-11-30"))
        XCTAssertEqual(SelfDriveJSON.day(of: day), "2026-11-30")
        XCTAssertEqual(day.timeIntervalSince1970.truncatingRemainder(dividingBy: 86_400), 0)
    }

    func testShownSkipsBuildsNewerThanTheRunningOne() {
        let builds = [entry(1), entry(3), entry(2)]
        XCTAssertEqual(SelfDriveChangelog.shown(builds, running: 2).map(\.build), [2, 1])
        XCTAssertEqual(SelfDriveChangelog.shown(builds, running: 0).map(\.build), [3, 2, 1])
    }

    func testErrorsDescribeThemselves() {
        XCTAssertTrue(ChangelogValidationError.itemTooLong(build: 4, length: 150).description.contains("140"))
        XCTAssertTrue(ChangelogValidationError.notDescending(build: 4, previous: 3).description.contains("Build 4"))
    }
}
