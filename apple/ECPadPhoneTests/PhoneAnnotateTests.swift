import PencilKit
import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// Import to Annotate on the iPhone Duo: an imported PDF reopens with its saved ink where it was
/// written, on the outer display and after unfolding to the inner one (ink is kept in the page's
/// Pencil space, not the canvas's points). Real PencilKit canvases in the host app; temp libraries only.
@MainActor
final class PhoneAnnotateTests: XCTestCase {
    /// iOS 27 annotates a PDF or a picture with the markup bar (`PhonePaperAnnotatorTests`); the
    /// Pencil pages these tests drive are iOS 26's (and a note's paper copy's).
    override func setUpWithError() throws {
        if #available(iOS 27, *) { throw XCTSkip("iOS 27: the markup bar's annotator (PhonePaperAnnotatorTests)") }
    }

    private func settle(_ seconds: Double = 0.3) async throws { try await Task.sleep(for: .seconds(seconds)) }

    private static func pdf(pages: Int) -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792)).pdfData { context in
            for index in 0..<pages {
                context.beginPage()
                ("Page \(index + 1)" as NSString).draw(at: CGPoint(x: 60, y: 60),
                                                       withAttributes: [.font: UIFont.systemFont(ofSize: 28)])
            }
        }
    }

    private func canvases(in view: UIView) -> [PKCanvasView] {
        (view as? PKCanvasView).map { [$0] } ?? view.subviews.flatMap(canvases)
    }

    func testADocumentReopensWithItsInkInPlaceFoldedAndUnfolded() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-annotate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Reading.pdf")
        try Self.pdf(pages: 2).write(to: source)

        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        model.markup.open(library: root)
        await model.markup.waitForReload()
        let imported = try await model.markup.importPDF(from: source, title: "Reading")
        // A stroke across the middle of page 1, in its Pencil space (1236 × 1600).
        let points = [CGPoint(x: 418, y: 800), CGPoint(x: 818, y: 800)].enumerated().map { index, point in
            PKStrokePoint(location: point, timeOffset: Double(index) * 0.1, size: CGSize(width: 8, height: 8),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        let ink = PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black),
                                               path: PKStrokePath(controlPoints: points, creationDate: Date()))])
        try model.markup.savePages([0: (drawing: ink.dataRepresentation(), png: Data([1]))], for: imported)
        let saved = try XCTUnwrap(model.markup.selected)

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        window.frame = CGRect(origin: .zero, size: PhoneFoldEditorTests.outer)
        let host = UIHostingController(rootView: MarkupAnnotatorView(package: saved).environment(model)
            .environment(\.theme, .standard))
        window.rootViewController = host
        window.makeKeyAndVisible()

        func firstCanvas() -> PKCanvasView? { canvases(in: window).min { $0.convert(CGPoint.zero, to: window).y < $1.convert(CGPoint.zero, to: window).y } }
        for _ in 0..<200 where firstCanvas()?.drawing.strokes.isEmpty != false { try await settle(0.05) }
        let canvas = try XCTUnwrap(firstCanvas(), "page 1's canvas")
        let outer = (bounds: canvas.bounds, drawing: canvas.drawing)
        XCTAssertEqual(outer.drawing.strokes.count, 1, "the saved ink is back")
        // Centred on the page as drawn, whatever its width.
        XCTAssertEqual(outer.drawing.bounds.midX / outer.bounds.width, 0.5, accuracy: 0.02)
        XCTAssertEqual(outer.drawing.bounds.midY / outer.bounds.height, 0.5, accuracy: 0.02)
        try attach(window, name: "annotate-duo-outer")
        // The bar fits the outer display: Cancel, the title, one “…” menu (Share, Save PDF to…) and
        // Done; four text items once squeezed the title to “Re…” (2026-11-14).
        let titles = Self.views(UILabel.self, in: window).filter { $0.window != nil && $0.text == "Reading" }
        let title = try XCTUnwrap(titles.first, "the document's title in the bar")
        XCTAssertFalse(title.isTruncated, "the title reads in full on the outer display")
        print("annotator bar title: \(title.frame.width) pt wide, needs \(title.intrinsicContentSize.width)")

        // Unfold: the inner display draws the page wider; the ink scales with it.
        window.frame = CGRect(origin: .zero, size: PhoneFoldEditorTests.inner)
        try await settle(0.8)
        let inner = try XCTUnwrap(firstCanvas())
        XCTAssertGreaterThan(inner.bounds.width, outer.bounds.width + 100, "outer \(outer.bounds.width), inner \(inner.bounds.width)")
        XCTAssertEqual(inner.drawing.bounds.midX / inner.bounds.width, 0.5, accuracy: 0.02)
        XCTAssertEqual(inner.drawing.bounds.width / inner.bounds.width, 400 / 1236, accuracy: 0.03)
        try attach(window, name: "annotate-duo-inner")
        XCTAssertEqual(model.markup.savedDrawings(saved).count, 1, "showing it again wrote nothing")
    }

    private static func views<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }

    private func attach(_ window: UIWindow, name: String) throws {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let png = try XCTUnwrap(image.pngData())
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        // .../apple/ECPadPhoneTests/PhoneAnnotateTests.swift -> .../apple/build/snapshots
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("build/snapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? png.write(to: directory.appendingPathComponent("\(name).png"))
    }
}

private extension UILabel {
    /// Narrower than its text needs (drawn with an ellipsis).
    var isTruncated: Bool { bounds.width + 0.5 < intrinsicContentSize.width }
}
