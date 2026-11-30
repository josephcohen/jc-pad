import Foundation
import XCTest
@testable import SelfDriveKit

final class FeedbackDecodingTests: XCTestCase {
    static let listJSON = """
    {"items": [
      {"id": "0b9d6f0e-6c1a-4c55-9a52-2b1f3f6f0a11", "text": "Make the drawer wider", "platform": "ios",
       "appVersion": "1.0 (195)", "status": "in_progress", "resolution": null, "replyTo": null, "hasMedia": true,
       "createdAt": "2026-11-03T14:05:00.123Z", "updatedAt": "2026-11-03T15:00:00.000Z",
       "tasks": [
         {"id": "5d1b0c51-7f0e-4a4e-8d4c-3a7d9b1e2f01", "title": "Widen the drawer", "status": "done",
          "detail": null, "commitRef": "abc1234", "updatedAt": "2026-11-03T14:30:00.000Z"},
         {"id": "5d1b0c51-7f0e-4a4e-8d4c-3a7d9b1e2f02", "title": "Add a test", "status": "doing",
          "detail": "Snapshot", "commitRef": null, "updatedAt": "2026-11-03T14:40:00.500Z"}
       ]},
      {"id": "1c2d3e4f-0000-4000-8000-000000000002", "text": "Yes, the left one", "platform": "macos",
       "appVersion": "1.0 (194)", "status": "new", "resolution": null,
       "replyTo": "0b9d6f0e-6c1a-4c55-9a52-2b1f3f6f0a11", "hasMedia": false,
       "createdAt": "2026-11-02T09:00:00Z", "updatedAt": "2026-11-02T09:00:00Z", "tasks": []}
    ]}
    """

    func testDecodesTheList() throws {
        let items = try SelfDriveJSON.decoder().decode(FeedbackList.self, from: Data(Self.listJSON.utf8)).items
        XCTAssertEqual(items.count, 2)

        let first = items[0]
        XCTAssertEqual(first.id, "0b9d6f0e-6c1a-4c55-9a52-2b1f3f6f0a11")
        XCTAssertEqual(first.text, "Make the drawer wider")
        XCTAssertEqual(first.platform, "ios")
        XCTAssertEqual(first.appVersion, "1.0 (195)")
        XCTAssertEqual(first.status, "in_progress")
        XCTAssertEqual(first.statusLabel, "In progress")
        XCTAssertNil(first.resolution)
        XCTAssertNil(first.replyTo)
        XCTAssertFalse(first.isAnswer)
        XCTAssertTrue(first.hasMedia)
        XCTAssertEqual(first.createdAt.timeIntervalSince1970, 1_793_714_700.123, accuracy: 0.0005)
        XCTAssertEqual(first.updatedAt.timeIntervalSince1970, 1_793_718_000, accuracy: 0.0005)
        XCTAssertEqual(first.tasks.map(\.title), ["Widen the drawer", "Add a test"])
        XCTAssertEqual(first.tasks[0].commitRef, "abc1234")
        XCTAssertNil(first.tasks[0].detail)
        XCTAssertEqual(first.tasks[1].detail, "Snapshot")
        XCTAssertEqual(try XCTUnwrap(first.tasks[1].updatedAt).timeIntervalSince1970, 1_793_716_800.5, accuracy: 0.0005)

        let answer = items[1]
        XCTAssertTrue(answer.isAnswer)
        XCTAssertEqual(answer.replyTo, first.id)
        XCTAssertFalse(answer.hasMedia)
        XCTAssertEqual(answer.createdAt.timeIntervalSince1970, 1_793_610_000, accuracy: 0.0005)
        XCTAssertTrue(answer.tasks.isEmpty)
    }

    func testMissingOptionalFieldsHaveDefaults() throws {
        let json = #"{"items": [{"id": "1c2d3e4f-0000-4000-8000-000000000003", "text": "Hi", "status": "done", "createdAt": "2026-11-02T09:00:00.000Z"}]}"#
        let item = try XCTUnwrap(SelfDriveJSON.decoder().decode(FeedbackList.self, from: Data(json.utf8)).items.first)
        XCTAssertFalse(item.hasMedia)
        XCTAssertTrue(item.tasks.isEmpty)
        XCTAssertEqual(item.updatedAt, item.createdAt)
        XCTAssertNil(item.platform)
    }

    func testABadDateFailsTheDecode() {
        let json = #"{"items": [{"id": "x", "text": "Hi", "status": "new", "createdAt": "yesterday"}]}"#
        XCTAssertThrowsError(try SelfDriveJSON.decoder().decode(FeedbackList.self, from: Data(json.utf8)))
    }

    func testParsesDateForms() throws {
        let plain = try XCTUnwrap(SelfDriveJSON.parseDate("2026-11-03T14:05:00Z"))
        let millis = try XCTUnwrap(SelfDriveJSON.parseDate("2026-11-03T14:05:00.250Z"))
        let offset = try XCTUnwrap(SelfDriveJSON.parseDate("2026-11-03T15:05:00.250+01:00"))
        XCTAssertEqual(millis.timeIntervalSince(plain), 0.25, accuracy: 0.0005)
        XCTAssertEqual(offset.timeIntervalSince(millis), 0, accuracy: 0.0005)
        XCTAssertNil(SelfDriveJSON.parseDate("2026-11-03"))
        XCTAssertEqual(SelfDriveJSON.day(of: plain), "2026-11-03")
    }

    func testStatusLabels() {
        XCTAssertEqual(FeedbackItem.label(for: "needs_input"), "Needs your answer")
        XCTAssertEqual(FeedbackItem.label(for: "wont_do"), "Won\u{2019}t do")
        XCTAssertEqual(FeedbackItem.label(for: "something_new"), "something_new")
    }
}
