import XCTest

/// Per-library state survives the iOS app container moving (reinstall, update).
final class LibraryStorageKeyTests: XCTestCase {
    func testALibraryInsideTheContainerKeepsItsKeyWhenTheContainerMoves() {
        let before = LibraryLocation.storageKey(for: URL(fileURLWithPath: "/var/mobile/Containers/Data/Application/AAAA/Documents"),
                                                containerHome: "/var/mobile/Containers/Data/Application/AAAA")
        let after = LibraryLocation.storageKey(for: URL(fileURLWithPath: "/var/mobile/Containers/Data/Application/BBBB/Documents"),
                                               containerHome: "/var/mobile/Containers/Data/Application/BBBB")
        XCTAssertEqual(before, after)
        XCTAssertNotEqual(before, LibraryLocation.storageKey(for: URL(fileURLWithPath: "/var/mobile/Containers/Data/Application/BBBB/Documents/Other"),
                                                             containerHome: "/var/mobile/Containers/Data/Application/BBBB"))
    }

    func testOtherLibrariesAndTheMacKeepTheirAbsolutePathKey() {
        let icloud = URL(fileURLWithPath: "/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs/Writing")
        XCTAssertEqual(LibraryLocation.storageKey(for: icloud, containerHome: "/var/mobile/Containers/Data/Application/AAAA"),
                       GranolaLedger.hash(icloud.standardizedFileURL.path))
        let mac = URL(fileURLWithPath: "/Users/someone/Documents/Writing")
        XCTAssertEqual(LibraryLocation.storageKey(for: mac), GranolaLedger.hash(mac.path), "macOS keys never change")
        XCTAssertEqual(LibraryLocation.storageKey(for: mac, containerHome: "/Users/someone/Documents/Wri"),
                       GranolaLedger.hash(mac.path), "a sibling prefix is not inside the container")
    }
}
