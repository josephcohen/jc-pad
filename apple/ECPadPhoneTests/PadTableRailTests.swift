import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// The iPad shows the project rail too (2026-11-17, the Mac's "fix this": a wide table drawn over
/// the rail): with the columns hidden, a wide table starts right of the rail and its gutter; with
/// them shown it is centred on the text column as before. iPad Simulator only (skipped on an
/// iPhone, which never shows the rail). Writes `apple/build/snapshots/ios/ios-ipad-table-rail-*.png`.
@MainActor
final class PadTableRailTests: XCTestCase {
    /// Invented numbers, bold row labels, wider than the iPad at 27 pt.
    static let wideTable = """
    # Business pivot thoughts

    | Type of expense | January | February | March | April | May | June | Total |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | **Payroll** | 41,000 | 41,000 | 43,500 | 43,500 | 43,500 | 46,000 | 258,500 |
    | **Vendors and other operating costs** | 12,400 | 12,400 | 12,900 | 13,100 | 13,100 | 13,600 | 77,500 |
    | **Rent, Long Island City** | 9,800 | 9,800 | 9,800 | 9,800 | 9,800 | 9,800 | 58,800 |
    | **Total** | 65,200 | 65,200 | 68,200 | 68,400 | 68,400 | 71,400 | 406,800 |

    The end of the note.
    """

    private struct Geometry {
        let rect: CGRect
        let block: TableBlock
        let containerLeft: CGFloat
        let containerWidth: CGFloat
        let paneWidth: CGFloat
        let windowMinX: CGFloat
        var paneMinX: CGFloat { rect.minX + containerLeft }
    }

    private func wideTable(_ model: AppModel, in window: UIWindow) throws -> Geometry {
        let view = try XCTUnwrap(model.editor.textView)
        view.layoutIfNeeded()
        let manager = try XCTUnwrap(model.editor.markdownLayout)
        let at = (model.editor.text as NSString).range(of: "| Type of expense")
        XCTAssertNotEqual(at.location, NSNotFound)
        let whole = try XCTUnwrap(manager.tableRange(at: at.location))
        manager.ensureLayout(forCharacterRange: whole)
        let block = try XCTUnwrap(model.editor.storage.attribute(.mdTable, at: whole.location, effectiveRange: nil) as? TableBlock)
        let rect = try XCTUnwrap(manager.tableRect(for: whole, block: block))
        let left = view.textContainerInset.left
        return Geometry(rect: rect, block: block, containerLeft: left, containerWidth: view.textContainer.size.width,
                        paneWidth: view.bounds.width, windowMinX: view.convert(CGPoint(x: rect.minX + left, y: 0), to: window).x)
    }

    func testAWideTableStartsRightOfTheRailOnTheIPad() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "the iPad Simulator")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let bounds = scene.effectiveGeometry.coordinateSpace.bounds
        let size = CGSize(width: max(bounds.width, bounds.height), height: min(bounds.width, bounds.height))
        let shell = try await PhoneScreenShell(size: size, regular: true)
        defer { shell.close() }
        let model = shell.model
        var big = TypographyPreferences.default
        big.size = 27  // the owner's size
        model.typography = big
        model.selectScope(.project(PhoneScreenShell.project))
        model.selectedSheet = PhoneScreenShell.note
        for _ in 0..<300 where model.openSheet?.path != PhoneScreenShell.note { try await Task.sleep(for: .milliseconds(10)) }
        model.setDrawer(open: false)
        try await shell.settle(1.2)
        model.editor.load(Self.wideTable, editable: true)
        try await shell.settle(1.2)

        let theme = Theme.standard
        let reserve = ProjectRail.reserve(theme)
        XCTAssertNotNil(model.projectRail(compact: false), "the project's note with the columns hidden")
        let railed = try wideTable(model, in: shell.window)
        print("ipad \(Int(size.width))×\(Int(size.height)) rail: table pane x \(railed.paneMinX), width \(railed.rect.width), right \(railed.paneMinX + railed.rect.width) of \(railed.paneWidth); column at \(railed.containerLeft), \(railed.containerWidth) wide")
        XCTAssertGreaterThanOrEqual(railed.containerLeft, reserve, "the rail fits left of the column")
        XCTAssertGreaterThan(railed.rect.width, railed.containerWidth, "a wide table")
        XCTAssertGreaterThanOrEqual(railed.paneMinX, reserve - 0.5, "right of the rail and its gutter")
        XCTAssertGreaterThanOrEqual(railed.windowMinX, reserve - 0.5, "the detail starts at the window's edge")
        XCTAssertLessThanOrEqual(railed.paneMinX + railed.rect.width, railed.paneWidth - theme.editorPadX + 0.5, "ends at the right gutter")
        XCTAssertGreaterThan(railed.block.contentWidth, railed.rect.width, "it scrolls in its grid")
        let hit = try XCTUnwrap(model.editor.markdownLayout?.tableCell(at: CGPoint(x: railed.rect.minX + 4, y: railed.rect.minY + 4)))
        XCTAssertEqual(hit.row, 0)
        XCTAssertEqual(hit.column, 0)
        XCTAssertNil(model.editor.markdownLayout?.tableCell(at: CGPoint(x: theme.projectRailGutter + theme.projectRailWidth / 2 - railed.containerLeft,
                                                                        y: railed.rect.minY + 4)), "the rail's area is no table's")
        shell.attach(self, name: "ios-ipad-table-rail-landscape-light")

        // The columns back: no rail, centred on the text column as before (no edit between).
        model.setDrawer(open: true)
        try await shell.settle(1.2)
        XCTAssertNil(model.projectRail(compact: false))
        let centred = try wideTable(model, in: shell.window)
        print("ipad columns: table pane x \(centred.paneMinX), width \(centred.rect.width) of \(centred.paneWidth)")
        XCTAssertEqual(centred.rect.minX, -max(0, (centred.rect.width - centred.containerWidth) / 2), accuracy: 0.5)
        XCTAssertEqual(centred.rect.width, min(centred.block.contentWidth, centred.paneWidth - 2 * theme.editorHorizontalGutter(paneWidth: centred.paneWidth)),
                       accuracy: 0.5)
        model.setDrawer(open: false)
        try await shell.settle(1.2)
        XCTAssertGreaterThanOrEqual(try wideTable(model, in: shell.window).paneMinX, reserve - 0.5, "hidden again: right of the rail again")
    }
}
