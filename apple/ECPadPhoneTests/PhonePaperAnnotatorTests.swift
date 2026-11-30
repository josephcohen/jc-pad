import PaperKit
import PencilKit
import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

#if SDK27 // the markup bar's PaperKit code is only built with the 27 SDK
/// The markup bar on iPhone and the Duo (2026-11-18, Eddie: “for marking up documents, i want them
/// to be like clean shot”): a PDF opens on PaperKit pages fitted to their width with the bar at
/// the bottom, Undo and Redo at the top; marks (ink and shapes) save on a pause, when the document
/// is left, when the app leaves and through the Duo folding, and are back when it opens again.
/// The real app shell; temp libraries only. A stroke goes in as PaperKit reports one (the canvas's
/// markup changed, its delegate told).
@available(iOS 27, *)
@MainActor
final class PhonePaperAnnotatorTests: XCTestCase {
    /// PaperKit's marks need iOS 27 (an older system runs the class anyway: skipped).
    override func setUpWithError() throws {
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 { throw XCTSkip("iOS 27") }
    }

    private func importDeck(_ shell: PhoneScreenShell, pages: Int = 2) async throws -> MarkupPackage {
        let source = shell.root.appendingPathComponent("Deck.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 792, height: 612)).pdfData { context in
            for index in 0..<pages {
                context.beginPage()
                ("Slide \(index + 1)" as NSString).draw(at: CGPoint(x: 60, y: 60), withAttributes: [.font: UIFont.systemFont(ofSize: 28)])
            }
        }.write(to: source)
        return try await shell.model.markup.importPDF(from: source, title: "Deck")
    }

    private func hosts(_ shell: PhoneScreenShell) -> [PaperPageHost] {
        shell.views(PaperPageHost.self).filter { $0.window != nil && PhoneScreenShell.drawn($0) }
            .sorted { $0.convert(CGPoint.zero, to: shell.window).y < $1.convert(CGPoint.zero, to: shell.window).y }
    }

    private func open(_ package: MarkupPackage, in shell: PhoneScreenShell) async throws -> PaperPageHost {
        shell.model.markup.selected = package
        for _ in 0..<200 where hosts(shell).isEmpty { try await shell.settle(0.05) }
        try await shell.settle(0.8)
        return try XCTUnwrap(hosts(shell).first, "the first page's canvas")
    }

    private func session(_ shell: PhoneScreenShell) throws -> MarkupPaperSession {
        try XCTUnwrap(shell.model.markup.documentSession as? MarkupPaperSession)
    }

    /// A pen stroke on the first page, as PaperKit reports one drawn on its canvas.
    private func draw(on host: PaperPageHost) throws {
        var markup = try XCTUnwrap(host.controller.markup)
        let points = [CGPoint(x: 300, y: 150), CGPoint(x: 900, y: 220)].enumerated().map { index, point in
            PKStrokePoint(location: point, timeOffset: Double(index) * 0.1, size: CGSize(width: 8, height: 8),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        markup.subelements.append(PKStroke(ink: PKInk(.pen, color: .red), path: PKStrokePath(controlPoints: points, creationDate: Date())))
        host.controller.markup = markup
        host.controller.delegate?.paperMarkupViewControllerDidChangeMarkup(host.controller)
    }

    private func saved(_ shell: PhoneScreenShell, _ package: MarkupPackage) -> MarkupPackage {
        shell.model.markup.latest(package)
    }

    private func savedStrokes(_ shell: PhoneScreenShell, _ package: MarkupPackage) -> Int {
        let markup = shell.model.markup
        return (markup.savedDrawings(markup.latest(package))[0]).flatMap { try? PKDrawing(data: $0) }?.strokes.count ?? 0
    }

    func testAPageIsFittedToItsWidthAndTapsLandInPageSpace() async throws {
        let shell = try await PhoneScreenShell(.duoOuter)
        defer { shell.close() }
        let package = try await importDeck(shell)
        let host = try await open(package, in: shell)
        let session = try session(shell)
        let pageWidth = session.pageSizes[0].width
        XCTAssertEqual(pageWidth, 1600, "a landscape slide: its long side across")
        XCTAssertEqual(host.controller.scrollConfiguration.zoomScale, host.bounds.width / pageWidth, accuracy: 0.001)
        XCTAssertEqual(host.bounds.height / host.bounds.width, session.pageSizes[0].height / pageWidth, accuracy: 0.01)
        XCTAssertFalse(host.controller.scrollConfiguration.isScrollEnabled, "the pages scroll, not the canvas")
        let middle = host.capture.pagePoint(CGPoint(x: host.bounds.midX, y: host.bounds.midY))
        XCTAssertEqual(middle.x, pageWidth / 2, accuracy: 1)
        XCTAssertEqual(middle.y, session.pageSizes[0].height / 2, accuracy: 1)
        // The capture layer takes input only for the shape, Text and Number tools.
        session.choose(.box)
        try await shell.settle(0.2)
        XCTAssertTrue(host.capture.isUserInteractionEnabled)
        session.choose(.pen)
        try await shell.settle(0.2)
        XCTAssertFalse(host.capture.isUserInteractionEnabled)
        XCTAssertEqual(host.controller.directTouchMode, .drawing)
        XCTAssertEqual((host.controller.drawingTool as? PKInkingTool)?.inkType, .pen)
        session.choose(.highlighter)
        try await shell.settle(0.2)
        XCTAssertEqual((host.controller.drawingTool as? PKInkingTool)?.inkType, .marker)
        session.choose(.select)
        try await shell.settle(0.2)
        XCTAssertEqual(host.controller.directTouchMode, .selection)
        shell.model.markup.selected = nil
        try await shell.settle(0.5)
    }

    func testMarksSaveOnAPauseAndWhenLeftAndOpenAgain() async throws {
        let shell = try await PhoneScreenShell(.iphone)
        defer { shell.close() }
        let package = try await importDeck(shell)
        let host = try await open(package, in: shell)
        try draw(on: host)
        let session = try session(shell)
        session.choose(.arrow)
        XCTAssertTrue(session.drawShape(page: 0, from: CGPoint(x: 200, y: 600), to: CGPoint(x: 900, y: 900)))
        try await shell.settle(0.3)
        XCTAssertEqual(host.controller.markup?.subelements.count, 2, "the arrow is on the canvas")
        try await shell.settle(1.2)
        XCTAssertEqual(savedStrokes(shell, package), 1, "saved after the pause, still open")
        XCTAssertEqual(saved(shell, package).schema, MarkupPackage.shapesSchema)
        XCTAssertNotNil(shell.model.markup.selected, "still open")
        _ = shell.attach(self, name: "ios-markup-annotator-iphone")

        // Undo takes the arrow away, Redo brings it back.
        session.undo()
        try await shell.settle(0.3)
        XCTAssertEqual(host.controller.markup?.subelements.count, 1)
        session.redo()
        try await shell.settle(0.3)
        XCTAssertEqual(host.controller.markup?.subelements.count, 2)

        // A Number and the PDF left at once (no Done, no pause).
        session.placeNumber(page: 0, at: CGPoint(x: 1200, y: 300))
        shell.model.markup.selected = nil
        try await shell.settle(1)
        XCTAssertNil(shell.model.markup.selected, "left, not reopened by its save")
        let papers = shell.model.markup.savedPapers(saved(shell, package))
        let page = try PaperMarkup(dataRepresentation: try XCTUnwrap(papers[0]))
        XCTAssertEqual(page.subelements.count, 3, "kept when left: the stroke, the arrow and the badge")

        let again = try await open(saved(shell, package), in: shell)
        XCTAssertEqual(again.controller.markup?.subelements.count, 3, "opened again with its marks")
        shell.model.markup.selected = nil
        try await shell.settle(0.5)
    }

    func testMarksAreKeptWhenTheAppLeaves() async throws {
        let shell = try await PhoneScreenShell(.iphone)
        defer { shell.close() }
        let package = try await importDeck(shell)
        let host = try await open(package, in: shell)
        try draw(on: host)
        shell.model.flushSave()
        try await shell.settle(0.5)
        XCTAssertEqual(savedStrokes(shell, package), 1, "saved as the app left")
        shell.model.markup.selected = nil
        try await shell.settle(0.5)
    }

    func testMarksWaitingForThePauseAreKeptThroughTheDuoFolding() async throws {
        let shell = try await PhoneScreenShell(.duoInner)
        defer { shell.close() }
        let package = try await importDeck(shell)
        let host = try await open(package, in: shell)
        try draw(on: host)
        try session(shell).choose(.box)
        try session(shell).drawShape(page: 0, from: CGPoint(x: 100, y: 500), to: CGPoint(x: 600, y: 800))
        _ = shell.attach(self, name: "ios-markup-annotator-duo-inner")
        shell.display(PhoneScreenShell.Display.duoOuter.size, .compact)
        try await shell.settle(1.5)
        XCTAssertNotNil(shell.model.markup.selected, "still open")
        XCTAssertEqual(hosts(shell).first?.controller.markup?.subelements.count, 2, "still shown folded")
        XCTAssertEqual(savedStrokes(shell, package), 1, "saved through the fold")
        _ = shell.attach(self, name: "ios-markup-annotator-duo-outer")
        shell.display(PhoneScreenShell.Display.duoInnerLandscape.size, .regular)
        try await shell.settle(1.5)
        XCTAssertEqual(hosts(shell).first?.controller.markup?.subelements.count, 2, "still shown unfolded")
        _ = shell.attach(self, name: "ios-markup-annotator-duo-inner-landscape")
        try session(shell).undo()
        try await shell.settle(0.3)
        XCTAssertEqual(hosts(shell).first?.controller.markup?.subelements.count, 1, "Undo survives the fold")
        shell.model.markup.selected = nil
        try await shell.settle(0.5)
    }

    func testTheBarAndUndoRedoAreThereWithASelection() async throws {
        let shell = try await PhoneScreenShell(.duoOuter)
        defer { shell.close() }
        let package = try await importDeck(shell, pages: 1)
        let host = try await open(package, in: shell)
        let session = try session(shell)
        session.choose(.box)
        session.drawShape(page: 0, from: CGPoint(x: 200, y: 200), to: CGPoint(x: 700, y: 500))
        session.choose(.select)
        let id = try XCTUnwrap(MarkupPaper.ids(session.markups[0]).first)
        session.select(page: 0, ids: [id])
        try await shell.settle(0.6)
        XCTAssertEqual(host.controller.selection, [id], "the selection is PaperKit's, with its handles")
        let labels = Set(shell.views(UIView.self).compactMap(\.accessibilityLabel))
        print("annotator labels: \(labels.sorted())")
        _ = shell.attach(self, name: "ios-markup-annotator-selection-duo-outer")
        session.deleteSelection()
        try await shell.settle(0.4)
        XCTAssertEqual(host.controller.markup?.subelements.count, 0, "Delete removes the selected mark")
        XCTAssertTrue(host.controller.selection.isEmpty)
        shell.model.markup.selected = nil
        try await shell.settle(0.5)
    }

    /// Two-finger pinch-to-zoom (up to 5×) with Apple Pencil: Pencil is excluded from scroll/pinch,
    /// zooming in keeps shape & stroke coordinates accurate in Pencil space, a second finger cancels
    /// shape capture so pinch works with every tool, and holding/scrollRectToVisible never jumps.
    func testPinchZoomZoomedDrawingAndHoldWithoutJump() async throws {
        let shell = try await PhoneScreenShell(.duoOuter)
        defer { shell.close() }
        let package = try await importDeck(shell, pages: 4)
        let host = try await open(package, in: shell)
        let session = try session(shell)
        let scroll = try XCTUnwrap(shell.views(PaperDocumentScrollView.self).first { $0.window != nil },
                                   "the zooming document scroll view")
        XCTAssertEqual(scroll.minimumZoomScale, 1, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(scroll.maximumZoomScale, 4)
        let pencilType = NSNumber(value: UITouch.TouchType.pencil.rawValue)
        XCTAssertFalse(scroll.panGestureRecognizer.allowedTouchTypes.contains(pencilType), "Pencil never pans the document")
        let pinch = try XCTUnwrap(scroll.pinchGestureRecognizer, "native two-finger pinch recognizer")
        XCTAssertFalse(pinch.allowedTouchTypes.contains(pencilType), "Pencil never pinches the document")
        XCTAssertTrue(pinch.isEnabled, "two-finger pinch starts enabled")
        XCTAssertFalse(host.controller.scrollConfiguration.scrollsToTop, "internal PaperKit scroll view never hijacks scroll-to-top")

        // After the first Pencil touch, fingers never auto-draw ink (they scroll and pinch-zoom).
        let detector = try XCTUnwrap(host.gestureRecognizers?.first { $0 is PencilTouchDetector } as? PencilTouchDetector)
        let pencilTap = PlacedTouch(host.convert(CGPoint(x: 80, y: 80), to: shell.window), in: shell.window, kind: .pencil)
        detector.touchesBegan([pencilTap], with: UIEvent())
        detector.touchesEnded([pencilTap], with: UIEvent())
        try await shell.settle(0.4)
        XCTAssertEqual(host.capture.policy, .pencilOnly)
        session.choose(.pen)
        try await shell.settle(0.3)
        XCTAssertFalse(host.controller.directTouchAutomaticallyDraws, "once Pencil is seen, fingers scroll/zoom instead of drawing")

        // Zoom in to 3× and pan into page 1; draw a box with Pencil while zoomed and verify Pencil-space accuracy.
        scroll.setZoomScale(3.0, animated: false)
        scroll.setContentOffset(CGPoint(x: 120, y: 140), animated: false)
        scroll.layoutIfNeeded()
        try await shell.settle(0.4)
        XCTAssertEqual(scroll.zoomScale, 3.0, accuracy: 0.01)

        session.choose(.box)
        try await shell.settle(0.3)
        let startWindow = host.convert(CGPoint(x: host.bounds.width * 0.2, y: host.bounds.height * 0.2), to: shell.window)
        let endWindow = host.convert(CGPoint(x: host.bounds.width * 0.6, y: host.bounds.height * 0.5), to: shell.window)
        let dragTouch = PlacedTouch(startWindow, in: shell.window, kind: .pencil)
        host.capture.touchesBegan([dragTouch], with: nil)
        dragTouch.point = endWindow
        host.capture.touchesMoved([dragTouch], with: nil)
        host.capture.touchesEnded([dragTouch], with: nil)
        try await shell.settle(0.3)
        XCTAssertEqual(session.markups[0].subelements.count, 1, "shape drawn while zoomed 3×")
        let box = try XCTUnwrap(session.markups[0].subelements.first as? ShapeMarkup)
        XCTAssertEqual(box.frame.minX, session.pageSizes[0].width * 0.2, accuracy: 4)
        XCTAssertEqual(box.frame.maxX, session.pageSizes[0].width * 0.6, accuracy: 4)
        _ = shell.attach(self, name: "ios-markup-annotator-zoomed-3x")

        // Two fingers on the capture layer cancel any in-progress shape drag and leave panning/zooming enabled.
        host.capture.policy = .anyInput
        let f1 = PlacedTouch(startWindow, in: shell.window, kind: .direct)
        let f2 = PlacedTouch(endWindow, in: shell.window, kind: .direct)
        host.capture.touchesBegan([f1], with: nil)
        XCTAssertTrue(host.capture.isCapturing)
        host.capture.touchesBegan([f1, f2], with: nil)
        XCTAssertFalse(host.capture.isCapturing, "second finger cancels capture for pinch-zoom")
        XCTAssertTrue(scroll.panGestureRecognizer.isEnabled, "pan stays enabled for pinch-zoom")
        host.capture.touchesEnded([f1, f2], with: nil)
        XCTAssertEqual(session.markups[0].subelements.count, 1, "cancelled pinch drew no stray shape")

        // Holding on the screen after scrolling or PaperKit calling scrollRectToVisible must never jump the viewport.
        scroll.setZoomScale(1.0, animated: false)
        scroll.setContentOffset(CGPoint(x: 0, y: 260), animated: false)
        scroll.layoutIfNeeded()
        let beforeHold = scroll.contentOffset
        scroll.scrollRectToVisible(CGRect(x: 0, y: 0, width: 100, height: 100), animated: false)
        XCTAssertEqual(scroll.contentOffset.y, beforeHold.y, accuracy: 0.5, "scrollRectToVisible never jumps the document")

        let palmGuard = try XCTUnwrap(scroll.gestureRecognizers?.first { $0 is PalmGuardRecognizer } as? PalmGuardRecognizer)
        let holdFinger = PlacedTouch(CGPoint(x: 200, y: 300), in: shell.window, kind: .direct)
        palmGuard.touchesBegan([holdFinger], with: UIEvent())
        // Simulate scrolling down 220 pt while holding, then bringing the Pencil down.
        scroll.setContentOffset(CGPoint(x: 0, y: 480), animated: false)
        let pencilAfterScroll = PlacedTouch(CGPoint(x: 240, y: 320), in: shell.window, kind: .pencil)
        palmGuard.touchesBegan([pencilAfterScroll], with: UIEvent())
        XCTAssertEqual(scroll.contentOffset.y, 480, accuracy: 0.5, "touching Pencil after scrolling/holding never jumps back")
        XCTAssertFalse(pinch.isEnabled, "pinch disabled while Pencil is physically down")
        palmGuard.touchesEnded([pencilAfterScroll], with: UIEvent())
        XCTAssertTrue(pinch.isEnabled, "pinch re-enabled as soon as Pencil lifts (no grace lockout)")
        palmGuard.touchesEnded([holdFinger], with: UIEvent())

        shell.model.markup.selected = nil
        try await shell.settle(0.5)
    }
}
#endif // SDK27
