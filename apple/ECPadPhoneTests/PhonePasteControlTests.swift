import XCTest
import UniformTypeIdentifiers
@testable import EC_Pad

/// The project box shows the system's Paste control only while the pasteboard holds a file or a
/// PDF: with nothing to paste it drew a grey disc beside Send that did nothing.
@MainActor
final class PhonePasteControlTests: XCTestCase {
    func testOnlyAFileOrAPDFOnThePasteboardShowsThePasteControl() {
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        XCTAssertFalse(ProjectBoxView.holdsFiles(board), "an empty pasteboard")
        board.string = "some words"
        XCTAssertFalse(ProjectBoxView.holdsFiles(board), "text is pasted into the field, not added as a file")
        board.setData(Data("%PDF-1.4".utf8), forPasteboardType: UTType.pdf.identifier)
        XCTAssertTrue(ProjectBoxView.holdsFiles(board), "a PDF")
        board.items = []
        board.setData(Data(URL(fileURLWithPath: "/tmp/report.docx").absoluteString.utf8), forPasteboardType: UTType.fileURL.identifier)
        XCTAssertTrue(ProjectBoxView.holdsFiles(board), "a file")
    }
}
