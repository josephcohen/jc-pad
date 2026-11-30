import PencilKit
import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// Ink on a PDF saves itself (2026-11-17; Eddie, on the iPhone Duo: “on my duo i dont see the
/// markups saving on a pdf”): the annotator's ink lived only on screen until Done, Share or Save
/// PDF to…. Now it is saved once drawing pauses, when the document is left any way, when the app
/// leaves, and through the Duo folding; opening the PDF again shows it. The real app shell (the
/// annotator's full-screen cover); temp libraries only; ink goes in on the page's canvas.
@MainActor
final class PhoneDocumentAutosaveTests: XCTestCase {
    /// iOS 27 annotates a PDF or a picture with the markup bar (`PhonePaperAnnotatorTests`); the
    /// Pencil pages these tests drive are iOS 26's (and a note's paper copy's).
    override func setUpWithError() throws {
        if #available(iOS 27, *) { throw XCTSkip("iOS 27: the markup bar's annotator (PhonePaperAnnotatorTests)") }
    }

    private func importDeck(_ shell: PhoneScreenShell) async throws -> MarkupPackage {
        let source = shell.root.appendingPathComponent("Deck.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 792, height: 612)).pdfData { context in
            for index in 0..<2 {
                context.beginPage()
                ("Slide \(index + 1)" as NSString).draw(at: CGPoint(x: 60, y: 60), withAttributes: [.font: UIFont.systemFont(ofSize: 28)])
            }
        }.write(to: source)
        return try await shell.model.markup.importPDF(from: source, title: "Deck")
    }

    /// The annotator's page canvases on screen, top first.
    private func pageCanvases(_ shell: PhoneScreenShell) -> [PKCanvasView] {
        shell.views(PKCanvasView.self)
            .filter { !($0 is HandwritingCanvasView) && !($0 is MarkupOverlayCanvasView) && $0.window != nil && PhoneScreenShell.drawn($0) }
            .sorted { $0.convert(CGPoint.zero, to: shell.window).y < $1.convert(CGPoint.zero, to: shell.window).y }
    }

    private func open(_ package: MarkupPackage, in shell: PhoneScreenShell) async throws -> PKCanvasView {
        shell.model.markup.selected = package
        for _ in 0..<100 where pageCanvases(shell).isEmpty { try await shell.settle(0.05) }
        try await shell.settle(0.8)
        return try XCTUnwrap(pageCanvases(shell).first, "the first page's canvas")
    }

    /// A highlighter-free pen stroke across the first page, in the canvas's own points.
    private func draw(on canvas: PKCanvasView) {
        let width = canvas.bounds.width
        let points = [CGPoint(x: width * 0.2, y: 60), CGPoint(x: width * 0.7, y: 90)].enumerated().map { index, point in
            PKStrokePoint(location: point, timeOffset: Double(index) * 0.1, size: CGSize(width: 6, height: 6),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        canvas.drawing = PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black),
                                                      path: PKStrokePath(controlPoints: points, creationDate: Date()))])
    }

    /// The first page's saved ink.
    private func savedStrokes(_ markup: MarkupController, _ package: MarkupPackage) -> Int {
        (markup.savedDrawings(markup.latest(package))[0]).flatMap { try? PKDrawing(data: $0) }?.strokes.count ?? 0
    }

    /// Drawn and left at once (no pause, no Done): kept, and back when the PDF opens again; drawn
    /// and left to pause: saved without leaving.
    func testInkIsKeptWhenThePDFIsLeftWithoutDoneAndReopensWithIt() async throws {
        let shell = try await PhoneScreenShell(.iphone)
        defer { shell.close() }
        let package = try await importDeck(shell)
        var canvas = try await open(package, in: shell)
        XCTAssertTrue(canvas.drawing.strokes.isEmpty)
        draw(on: canvas)
        try await shell.settle(1)
        XCTAssertEqual(savedStrokes(shell.model.markup, package), 1, "saved after the pause, still open")
        XCTAssertNotNil(shell.model.markup.selected, "still open")

        // More ink, and the PDF left at once (no Done, no pause).
        let more = PKDrawing(strokes: canvas.drawing.strokes + PKDrawing(strokes: canvas.drawing.strokes)
            .transformed(using: CGAffineTransform(translationX: 0, y: 40)).strokes)
        canvas.drawing = more
        shell.model.markup.selected = nil
        try await shell.settle(1)
        XCTAssertNil(shell.model.markup.selected, "left, not reopened by its save")
        XCTAssertEqual(savedStrokes(shell.model.markup, package), 2, "kept when left")
        XCTAssertEqual(shell.model.markup.packages.filter(\.isDocument).count, 1, "one markup for the PDF")

        canvas = try await open(shell.model.markup.latest(package), in: shell)
        XCTAssertEqual(canvas.drawing.strokes.count, 2, "opened again with its ink")
        shell.model.markup.selected = nil
        try await shell.settle(0.5)
    }

    /// Drawn and the app leaves before the pause (the scene going inactive: `flushSave`): the ink
    /// is on disk, and a fresh launch on the library shows it.
    func testInkIsKeptWhenTheAppLeavesAndAFreshLaunchShowsIt() async throws {
        let shell = try await PhoneScreenShell(.iphone)
        defer { shell.close() }
        let package = try await importDeck(shell)
        let canvas = try await open(package, in: shell)
        draw(on: canvas)
        shell.model.flushSave()
        XCTAssertEqual(savedStrokes(shell.model.markup, package), 1, "saved as the app left")

        let relaunched = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        addTeardownBlock { @MainActor in relaunched.libraryAI.cancel() }
        await relaunched.openLibrary(try XCTUnwrap(shell.model.libraryURL), persist: false)
        await relaunched.markup.waitForReload()
        let listed = try XCTUnwrap(relaunched.markup.packages.first { $0.id == package.id }, "listed after the relaunch")
        XCTAssertEqual(savedStrokes(relaunched.markup, listed), 1, "what the annotator opens with")
        shell.model.markup.selected = nil
        try await shell.settle(0.5)
    }

    /// The Duo folding and unfolding with ink waiting for its pause: saved, and still shown.
    func testInkWaitingForThePauseIsKeptThroughTheDuoFolding() async throws {
        let shell = try await PhoneScreenShell(.duoInner)
        defer { shell.close() }
        let package = try await importDeck(shell)
        let canvas = try await open(package, in: shell)
        draw(on: canvas)
        shell.display(PhoneScreenShell.Display.duoOuter.size, .compact)
        try await shell.settle(1.5)
        XCTAssertEqual(savedStrokes(shell.model.markup, package), 1, "saved through the fold")
        XCTAssertNotNil(shell.model.markup.selected, "still open")
        XCTAssertEqual(pageCanvases(shell).first?.drawing.strokes.count, 1, "still shown folded")
        shell.display(PhoneScreenShell.Display.duoInner.size, .regular)
        try await shell.settle(1.5)
        XCTAssertEqual(pageCanvases(shell).first?.drawing.strokes.count, 1, "still shown unfolded")
        XCTAssertEqual(savedStrokes(shell.model.markup, package), 1)
        shell.model.markup.selected = nil
        try await shell.settle(0.5)
    }
}
