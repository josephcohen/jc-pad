import Foundation
import XCTest
@testable import SelfDriveKit

final class ChangelogSectionsTests: XCTestCase {
    private func item(_ n: Int, _ status: String, _ created: String, resolution: String? = nil) -> FeedbackItem {
        let id = "00000000-0000-4000-8000-" + String(repeating: "0", count: 12 - String(n).count) + String(n)
        return FeedbackItem(id: id, text: "Item \(n)", status: status, resolution: resolution,
                            createdAt: SelfDriveJSON.parseDate(created)!)
    }

    private func texts(_ items: [FeedbackItem]) -> [String] { items.map(\.text) }

    func testNeedsAnswerIsNewestFirst() {
        let sections = ChangelogSections(items: [
            item(1, "needs_input", "2026-11-01T10:00:00.000Z"),
            item(2, "needs_input", "2026-11-03T10:00:00.000Z"),
            item(3, "new", "2026-11-04T10:00:00.000Z"),
        ], builds: [])
        XCTAssertEqual(texts(sections.needsAnswer), ["Item 2", "Item 1"])
    }

    func testUpcomingByStatusThenNewestFirst() {
        let sections = ChangelogSections(items: [
            item(1, "new", "2026-11-05T10:00:00.000Z"),
            item(2, "planned", "2026-11-01T10:00:00.000Z"),
            item(3, "in_progress", "2026-11-01T09:00:00.000Z"),
            item(4, "planned", "2026-11-02T10:00:00.000Z"),
            item(5, "something_new", "2026-11-09T10:00:00.000Z"),
            item(6, "done", "2026-11-09T10:00:00.000Z"),
            item(7, "wont_do", "2026-11-09T10:00:00.000Z"),
            item(8, "needs_input", "2026-11-09T10:00:00.000Z"),
        ], builds: [])
        XCTAssertEqual(texts(sections.upcoming), ["Item 3", "Item 4", "Item 2", "Item 1", "Item 5"])
    }

    func testDoneFilesItemsUnderTheBuildTheyMention() {
        let builds = [
            ChangelogBuild(build: 12, date: "2026-11-05", items: ["Wider drawer"]),
            ChangelogBuild(build: 11, date: "2026-11-03", items: ["Faster search"]),
        ]
        let sections = ChangelogSections(items: [
            item(1, "done", "2026-11-04T10:00:00.000Z", resolution: "Shipped in Build 12."),
            item(2, "done", "2026-11-02T10:00:00.000Z", resolution: "build 11"),
            // Mentions a build the changelog doesn't have: stands on its own.
            item(3, "done", "2026-11-04T08:00:00.000Z", resolution: "Build 99"),
            // Won't do never ties to a build, even when its note mentions one.
            item(4, "wont_do", "2026-11-03T12:00:00.000Z", resolution: "Not after Build 11"),
            item(5, "done", "2026-11-05T12:00:00.000Z", resolution: "rebuild 12 and builds 12 are not mentions"),
        ], builds: builds)

        XCTAssertEqual(sections.done.map(\.id), [
            "build-12",                                         // 2026-11-05, a build before feedback
            "feedback-00000000-0000-4000-8000-000000000005",    // 2026-11-05
            "feedback-00000000-0000-4000-8000-000000000003",    // 2026-11-04
            "build-11",                                         // 2026-11-03
            "feedback-00000000-0000-4000-8000-000000000004",    // 2026-11-03
        ])
        guard case .build(let twelve, let tied12) = sections.done[0], case .build(_, let tied11) = sections.done[3] else {
            return XCTFail("Expected builds")
        }
        XCTAssertEqual(twelve.items, ["Wider drawer"])
        XCTAssertEqual(texts(tied12), ["Item 1"])
        XCTAssertEqual(texts(tied11), ["Item 2"])
        XCTAssertTrue(sections.needsAnswer.isEmpty)
        XCTAssertTrue(sections.upcoming.isEmpty)
    }

    func testEmptyBuildsStillListed() {
        let sections = ChangelogSections(items: [], builds: [ChangelogBuild(build: 1, date: "2026-12-01", items: ["First"])])
        XCTAssertEqual(sections.done.map(\.id), ["build-1"])
        XCTAssertFalse(sections.isEmpty)
        XCTAssertTrue(ChangelogSections(items: [], builds: []).isEmpty)
    }

    func testDoneDayIsTheUTCDay() {
        // 23:30 in UTC on the 3rd files under the 3rd, after a build of the 4th.
        let sections = ChangelogSections(items: [item(1, "done", "2026-11-03T23:30:00.000Z")],
                                         builds: [ChangelogBuild(build: 2, date: "2026-11-04", items: ["Later"])])
        XCTAssertEqual(sections.done.map(\.id), ["build-2", "feedback-00000000-0000-4000-8000-000000000001"])
    }

    func testBuildsMentioned() {
        XCTAssertEqual(ChangelogSections.buildsMentioned(in: "Done in Build 14, then build  15."), [14, 15])
        XCTAssertEqual(ChangelogSections.buildsMentioned(in: "rebuild 3, builds 4, build5"), [])
        XCTAssertEqual(ChangelogSections.buildsMentioned(in: nil), [])
        XCTAssertEqual(ChangelogSections.buildsMentioned(in: "Build 7"), [7])
    }
}
