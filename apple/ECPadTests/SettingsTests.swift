import XCTest

final class SettingsTests: XCTestCase {
    private let folders = [
        GranolaFolder(id: "rushmore-east-1234", name: "Rushmore", spaceID: nil),
        GranolaFolder(id: "rushmore-west-9876", name: "Rushmore", spaceID: nil),
        GranolaFolder(id: "journal", name: "Journal", spaceID: nil),
    ]

    func testFolderSearchIsCaseAndDiacriticInsensitive() {
        let choices = GranolaFolderChoices(folders: folders + [
            GranolaFolder(id: "cafe", name: "Café planning", spaceID: nil),
        ])

        XCTAssertEqual(choices.filtered(by: "RUSH").map(\.folder.id), ["rushmore-east-1234", "rushmore-west-9876"])
        XCTAssertEqual(choices.filtered(by: "cafe").map(\.folder.id), ["cafe"])
        XCTAssertEqual(choices.filtered(by: "  ").count, 4)
    }

    func testOnlyDuplicateFolderNamesGetStableDisambiguators() {
        let choices = GranolaFolderChoices(folders: folders)

        XCTAssertNil(choices.rows.first { $0.folder.id == "journal" }?.detail)
        XCTAssertEqual(choices.rows.first { $0.folder.id == "rushmore-east-1234" }?.detail, "ID …1234")
        XCTAssertEqual(choices.rows.first { $0.folder.id == "rushmore-west-9876" }?.detail, "ID …9876")
    }

    func testSettingsIdealHeightIsClampedBelowVisibleScreen() {
        XCTAssertEqual(SettingsPane.general.idealHeight(visibleScreenHeight: 1_000), 420)
        XCTAssertEqual(SettingsPane.granola.idealHeight(visibleScreenHeight: 1_000), 720)
        XCTAssertEqual(SettingsPane.granola.idealHeight(visibleScreenHeight: 700), 600)
        XCTAssertEqual(SettingsPane.granola.idealHeight(visibleScreenHeight: 480), 420)
    }
}
