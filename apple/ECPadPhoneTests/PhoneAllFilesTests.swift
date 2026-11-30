import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// 2026-11-18 on the phone (the app's real `ContentView` hosted on the Simulator, the Duo's
/// outer display): a file All lists among its notes pushes over All like a note, Back returns to
/// All, and the pen on it opens the markup bar. Renders go to `apple/build/snapshots/ios/`.
@MainActor
final class PhoneAllFilesTests: XCTestCase {
    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    func testAFileInAllPushesOverTheListAndBackReturnsToAll() async throws {
        let display = PhoneScreenShell.Display.duoOuter
        let shell = try await PhoneScreenShell(display)
        defer { shell.close() }
        let model = shell.model
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792)).pdfData { context in
            for _ in 0..<2 {
                context.beginPage()
                ("Price list" as NSString).draw(at: CGPoint(x: 72, y: 72), withAttributes: [.font: UIFont.systemFont(ofSize: 28)])
            }
        }
        try pdf.write(to: shell.root.appendingPathComponent("library/Price list.pdf"))
        await model.refresh()
        model.selectScope(.all)
        model.phoneShowList()
        try await until { model.listedFiles.contains { $0.path == "Price list.pdf" } }
        try await shell.settle(1.2)
        if let url = shell.attach(self, name: "ios-all-with-pdf-\(display.rawValue)-light") { print("snapshot: \(url.path)") }

        let file = try XCTUnwrap(model.listedFiles.first { $0.path == "Price list.pdf" })
        model.openListedFile(file)
        try await shell.settle(1.2)
        XCTAssertEqual(model.phonePath, [.list, .detail], "pushed over All like a note")
        XCTAssertEqual(model.projectPreview?.target, "Price list.pdf")
        XCTAssertNotNil(model.penFile, "the pen draws on it")
        if let url = shell.attach(self, name: "ios-all-pdf-open-\(display.rawValue)-light") { print("snapshot: \(url.path)") }

        model.phonePath.removeLast()   // Back
        try await shell.settle(1.0)
        XCTAssertEqual(model.phonePath, [.list])
        XCTAssertNil(model.projectPreview)
        XCTAssertEqual(model.scope, .all, "Back returns to All, not to a project")
    }

    #if SDK27 // the markup bar is only built with the 27 SDK
    /// The pen on a PDF opened from All opens the markup bar's annotator (iOS 27, build 169) on
    /// the file's own markup, and Done leaves the PDF showing it.
    func testThePenOnAFileFromAllOpensTheMarkupBar() async throws {
        guard #available(iOS 27, *) else { throw XCTSkip("iOS 27") }
        let display = PhoneScreenShell.Display.duoOuter
        let shell = try await PhoneScreenShell(display)
        defer { shell.close() }
        let model = shell.model
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792)).pdfData { context in
            context.beginPage()
            ("Price list" as NSString).draw(at: CGPoint(x: 72, y: 72), withAttributes: [.font: UIFont.systemFont(ofSize: 28)])
        }
        try pdf.write(to: shell.root.appendingPathComponent("library/Price list.pdf"))
        await model.refresh()
        await model.markup.waitForReload()
        model.selectScope(.all)
        model.phoneShowList()
        try await until { model.listedFiles.contains { $0.path == "Price list.pdf" } }
        model.openListedFile(try XCTUnwrap(model.listedFiles.first { $0.path == "Price list.pdf" }))
        try await shell.settle(1.0)
        let pen = try XCTUnwrap(model.penFile, "the pen shows on a file opened from All")
        model.annotateProjectFile(pen)
        try await until { model.markup.selected != nil }
        XCTAssertEqual(model.markup.selected?.sourceFile, "Price list.pdf")
        let hosts = { shell.views(PaperPageHost.self).filter { $0.window != nil } }
        for _ in 0..<200 where hosts().isEmpty { try await shell.settle(0.05) }
        XCTAssertFalse(hosts().isEmpty, "the markup bar's pages, not the Pencil pages")
        try await shell.settle(0.8)
        if let url = shell.attach(self, name: "ios-all-pdf-markup-bar-\(display.rawValue)-light") { print("snapshot: \(url.path)") }
        model.markup.selected = nil
        try await shell.settle(1.0)
        XCTAssertEqual(model.projectPreview?.target, "Price list.pdf", "back on the file")
    }
    #endif
}
