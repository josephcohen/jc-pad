import PencilKit
import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// Mark Up's Done on the iPhone Duo unfolded in landscape (2026-11-17; Eddie, on the vertical bar
/// at the right edge holding only “…”: “the done button should be in side bar under the three
/// dots”): the vertical bar draws only items with a symbol, so the text Done had no place in it.
/// On both Mark Up screens (the note's live Mark Up and the PDF annotator) Done is now the
/// checkmark directly under “…” in that bar; in portrait (a horizontal bar) it stays the text
/// Done where it was (and, 2026-11-17, the bar has no Revise with Claude: Done hands the marks to
/// Claude). The hosted Duo's vertical bar sits at the outer display's edge (x ≈ 399 pt,
/// tasks/lessons.md 2026-11-12): judged by its items' order, not its x.
@MainActor
final class MarkupDoneBarTests: XCTestCase {
    /// The drawn system symbols named `name`, in window points.
    private func symbols(_ name: String, in shell: PhoneScreenShell) -> [CGRect] {
        shell.views(UIImageView.self)
            .filter { $0.window != nil && PhoneScreenShell.drawn($0) && ($0.image?.description.contains("symbol(system: \(name))") == true) }
            .map { $0.convert($0.bounds, to: shell.window) }
    }

    private func assertDoneUnderMore(_ shell: PhoneScreenShell, _ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let done = symbols(MarkupDonePlacement.symbol, in: shell)
        XCTAssertEqual(done.count, 1, "\(name): Done is the checkmark in the vertical bar", file: file, line: line)
        guard let check = done.first else { return }
        // The bar's items in the checkmark's column, top to bottom: system buttons and the custom
        // items SwiftUI hosts (the “…” menu is one).
        let column = shell.views(UIView.self).filter { view in
            guard view.window != nil, PhoneScreenShell.drawn(view) else { return false }
            let cls = NSStringFromClass(type(of: view))
            guard cls.hasSuffix("_UIButtonBarButton") || cls.contains("UIKitBarItemHost") else { return false }
            return abs(view.convert(view.bounds, to: shell.window).midX - check.midX) < 3
        }.map { (frame: $0.convert($0.bounds, to: shell.window), custom: NSStringFromClass(type(of: $0)).contains("UIKitBarItemHost")) }
            .sorted { $0.frame.minY < $1.frame.minY }
        print("bar \(name): " + column.map { "\($0.custom ? "…" : "button") \(Int($0.frame.minY))–\(Int($0.frame.maxY))" }.joined(separator: ", "))
        guard let index = column.firstIndex(where: { $0.frame.contains(CGPoint(x: check.midX, y: check.midY)) && !$0.custom }) else {
            return XCTFail("\(name): the checkmark is a bar button", file: file, line: line)
        }
        XCTAssertGreaterThan(index, 0, "\(name): an item above Done", file: file, line: line)
        guard index > 0 else { return }
        let above = column[index - 1]
        XCTAssertTrue(above.custom, "\(name): right under the “…” menu", file: file, line: line)
        XCTAssertLessThan(column[index].frame.minY - above.frame.maxY, 20, "\(name): directly under it", file: file, line: line)
    }

    private func importDeck(_ shell: PhoneScreenShell) async throws -> MarkupPackage {
        let source = shell.root.appendingPathComponent("Deck.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 792, height: 612)).pdfData { context in
            context.beginPage()
            ("Slide 1" as NSString).draw(at: CGPoint(x: 60, y: 60), withAttributes: [.font: UIFont.systemFont(ofSize: 28)])
        }.write(to: source)
        return try await shell.model.markup.importPDF(from: source, title: "Deck")
    }

    func testDoneIsUnderTheMoreButtonInTheDuosVerticalBar() async throws {
        XCTAssertTrue(MarkupDonePlacement.verticalBar(pad: false, size: CGSize(width: 951, height: 669)), "the Duo unfolded, landscape")
        XCTAssertTrue(MarkupDonePlacement.verticalBar(pad: false, size: CGSize(width: 678, height: 466)), "the Duo folded, landscape")
        XCTAssertFalse(MarkupDonePlacement.verticalBar(pad: false, size: CGSize(width: 669, height: 951)), "portrait")
        XCTAssertFalse(MarkupDonePlacement.verticalBar(pad: true, size: CGSize(width: 1210, height: 834)), "an iPad")

        for display in [PhoneScreenShell.Display.duoInnerLandscape, .duoInner] {
            let shell = try await PhoneScreenShell(display)
            defer { shell.close() }
            let landscape = display == .duoInnerLandscape
            try await PhoneScreenSnapshotTests.show(.note, in: shell, regular: display.regular)
            try await shell.settle(1)
            shell.model.markUpCurrentNote()
            try await shell.settle(1.5)
            _ = shell.attach(self, name: "ios-markup-done-\(display.rawValue)")
            if landscape {
                assertDoneUnderMore(shell, "Mark Up")
            } else {
                XCTAssertTrue(symbols(MarkupDonePlacement.symbol, in: shell).isEmpty, "portrait: the text Done, where it was")
            }
            // 2026-11-17: Done hands the marks to Claude; the bar's Revise with Claude (a text item
            // the vertical bar could not draw) is gone: the bar holds Done and “…”, nothing else
            // (its title aside). The items are SwiftUI-hosted or system bar buttons with no text
            // to read here, so they are counted.
            let items = shell.views(UIView.self).filter { view in
                guard view.window != nil, PhoneScreenShell.drawn(view) else { return false }
                let cls = NSStringFromClass(type(of: view))
                guard cls.hasSuffix("_UIButtonBarButton") || cls.contains("UIKitBarItemHost") else { return false }
                // Not the title (“Mark Up”, hosted in the bar's title control).
                var ancestor = view.superview
                while let parent = ancestor {
                    if NSStringFromClass(type(of: parent)).contains("TitleControl") { return false }
                    ancestor = parent.superview
                }
                return true
            }
            XCTAssertEqual(items.count, 2, "\(display.rawValue): Done and “…” only (\(items.map { $0.convert($0.bounds, to: shell.window) }))")
            shell.model.doneMarkUp()
            try await shell.settle(0.8)

            shell.model.markup.selected = try await importDeck(shell)
            try await shell.settle(2)
            _ = shell.attach(self, name: "ios-annotator-done-\(display.rawValue)")
            if landscape {
                assertDoneUnderMore(shell, "the PDF annotator")
            } else {
                XCTAssertTrue(symbols(MarkupDonePlacement.symbol, in: shell).isEmpty, "portrait: the text Done, where it was")
            }
            shell.model.markup.selected = nil
            try await shell.settle(0.8)
        }
    }
}
