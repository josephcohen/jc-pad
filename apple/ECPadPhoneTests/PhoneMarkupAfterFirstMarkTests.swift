import PaperKit
import PencilKit
import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// A touch at a fixed place in the window, of a given kind (a finger or the Pencil), handed to a
/// view's or a recognizer's own touch handlers.
final class PlacedTouch: UITouch {
    var point: CGPoint
    let kind: UITouch.TouchType
    private weak var space: UIView?

    init(_ point: CGPoint, in window: UIView, kind: UITouch.TouchType) {
        self.point = point
        self.kind = kind
        self.space = window
        super.init()
    }

    override func location(in view: UIView?) -> CGPoint {
        guard let view, let space else { return point }
        return space.convert(point, to: view)
    }
    override func previousLocation(in view: UIView?) -> CGPoint { location(in: view) }
    override var type: UITouch.TouchType { kind }
    override var majorRadius: CGFloat { 8 }
}

#if SDK27 // the markup bar's PaperKit code is only built with the 27 SDK
/// “pad markup doesnt work after the first item on a pdf” (Eddie, 2026-11-19, build 170, the
/// iPhone Duo with the Pencil). The first Pencil stroke on a page makes it Pencil-only (a finger
/// scrolls from then on), and the page then took only touches that UIKit had already listed on
/// the event while it hit-tested; it never has (real touches in the Simulator: `allTouches` is
/// empty there), so after the first mark nothing reached the page, the Pencil included. The page
/// now always takes the touch; the shape layer leaves a finger to the scroll view once the Pencil
/// has been seen. The real app shell, a project's PDF opened with the pen; temp libraries only.
@available(iOS 27, *)
@MainActor
final class PhoneMarkupAfterFirstMarkTests: XCTestCase {
    override func setUpWithError() throws {
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 { throw XCTSkip("iOS 27") }
    }

    private func addDeck(_ shell: PhoneScreenShell, pages: Int = 3) async throws -> ProjectItem {
        let deck = shell.root.appendingPathComponent("Price.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792)).pdfData { context in
            for index in 0..<pages {
                context.beginPage()
                ("Page \(index + 1)" as NSString).draw(at: CGPoint(x: 60, y: 60), withAttributes: [.font: UIFont.systemFont(ofSize: 28)])
            }
        }.write(to: deck)
        let paths = await shell.model.addFilesToProjectReturningPaths(folder: PhoneScreenShell.project, urls: [deck])
        let path = try XCTUnwrap(paths.first, "the deck in the project")
        for _ in 0..<300 where shell.model.projectFileMetadata(path) == nil { try await Task.sleep(for: .milliseconds(10)) }
        return ProjectItem(type: .file, title: "Price", target: path, subtitle: "")
    }

    private func hosts(_ shell: PhoneScreenShell) -> [PaperPageHost] {
        shell.views(PaperPageHost.self).filter { $0.window != nil && PhoneScreenShell.drawn($0) }
            .sorted { $0.convert(CGPoint.zero, to: shell.window).y < $1.convert(CGPoint.zero, to: shell.window).y }
    }

    /// The project's PDF in the detail, then its markup bar opened with the pen.
    private func openAnnotator(_ shell: PhoneScreenShell, regular: Bool) async throws -> (ProjectItem, MarkupPaperSession) {
        let item = try await addDeck(shell)
        try await PhoneScreenSnapshotTests.show(.project, in: shell, regular: regular)
        shell.model.openProjectItem(item)
        if regular { shell.model.setDrawer(open: false) }
        try await shell.settle(0.8)
        shell.model.annotateProjectFile(item)
        for _ in 0..<300 where hosts(shell).isEmpty { try await shell.settle(0.05) }
        try await shell.settle(1)
        return (item, try XCTUnwrap(shell.model.markup.documentSession as? MarkupPaperSession))
    }

    /// `p` (a fraction of the page) in window points.
    private func point(_ p: CGPoint, on host: PaperPageHost, in shell: PhoneScreenShell) -> CGPoint {
        host.convert(CGPoint(x: host.bounds.width * p.x, y: host.bounds.height * p.y), to: shell.window)
    }

    /// An empty event with a monotonic timestamp, as UIKit passes during hit-testing before it
    /// lists touches on the event (bare `UIEvent()` repeats `timestamp == 0`, hitting `UIWindow`'s
    /// internal hit-test cache across tool changes when the page frame stays bit-for-bit stable).
    private final class HitTestEvent: UIEvent {
        private let stamp = ProcessInfo.processInfo.systemUptime
        override var timestamp: TimeInterval { stamp }
    }

    /// What a touch at `p` lands on, hit-tested as UIKit does it: the event lists no touches yet.
    private func landing(_ p: CGPoint, on host: PaperPageHost, in shell: PhoneScreenShell) -> UIView? {
        shell.window.hitTest(point(p, on: host, in: shell), with: HitTestEvent())
    }

    /// The first Pencil stroke on `host`'s page as its Pencil watcher sees one.
    private func pencilStroke(on host: PaperPageHost, in shell: PhoneScreenShell) throws {
        let detector = try XCTUnwrap(host.gestureRecognizers?.first { $0 is PencilTouchDetector } as? PencilTouchDetector)
        let touch = PlacedTouch(point(CGPoint(x: 0.5, y: 0.5), on: host, in: shell), in: shell.window, kind: .pencil)
        detector.touchesBegan([touch], with: UIEvent())
        detector.touchesEnded([touch], with: UIEvent())
    }

    /// A drag of `kind` from `a` to `b` (fractions of the page) delivered to whatever the window
    /// hit-tests there, when that is the shape layer. Returns what it landed on.
    @discardableResult
    private func drag(_ kind: UITouch.TouchType, on host: PaperPageHost, in shell: PhoneScreenShell,
                      from a: CGPoint, to b: CGPoint) -> UIView? {
        let hit = landing(a, on: host, in: shell)
        guard let capture = hit as? MarkupCaptureView else { return hit }
        let start = point(a, on: host, in: shell), end = point(b, on: host, in: shell)
        let touch = PlacedTouch(start, in: shell.window, kind: kind)
        capture.touchesBegan([touch], with: nil)
        for step in 1...6 {
            let t = CGFloat(step) / 6
            touch.point = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            capture.touchesMoved([touch], with: nil)
        }
        capture.touchesEnded([touch], with: nil)
        return hit
    }

    private func savedMarks(_ shell: PhoneScreenShell, _ item: ProjectItem, page: Int = 0) throws -> Int {
        let markup = shell.model.markup
        let package = try XCTUnwrap(markup.documentMarkup(forFile: item.target))
        guard let data = markup.savedPapers(package)[page] else { return 0 }
        return try PaperMarkup(dataRepresentation: data).subelements.count
    }

    /// After the first Pencil stroke every tool still reaches the page: the shape layer for Box
    /// (and the other shapes, Text, Number), PaperKit's canvas for Pen, Highlighter and Select.
    func testAfterThePencilEveryToolStillReachesThePage() async throws {
        for display in [PhoneScreenShell.Display.duoOuter, .duoInner] {
            let shell = try await PhoneScreenShell(display)
            defer { shell.close() }
            let (_, session) = try await openAnnotator(shell, regular: display.regular)
            let host = try XCTUnwrap(hosts(shell).first)
            let middle = CGPoint(x: 0.5, y: 0.5)
            session.choose(.box)
            try await shell.settle(0.3)
            XCTAssertTrue(landing(middle, on: host, in: shell) is MarkupCaptureView, "\(display): before the Pencil, the shape layer")

            try pencilStroke(on: host, in: shell)
            try await shell.settle(0.5)
            XCTAssertEqual(host.capture.policy, .pencilOnly, "\(display): the Pencil was seen")
            XCTAssertTrue(landing(middle, on: host, in: shell) is MarkupCaptureView, "\(display): after the Pencil, still the shape layer")
            for tool in [MarkupTool.pen, .highlighter, .select] {
                session.choose(tool)
                try await shell.settle(0.3)
                let hit = try XCTUnwrap(landing(middle, on: host, in: shell), "\(display) \(tool): something")
                XCTAssertTrue(hit.isDescendant(of: host.controller.view), "\(display) \(tool): PaperKit's canvas, not \(type(of: hit))")
            }
            shell.model.markup.selected = nil
            try await shell.settle(0.5)
        }
    }

    /// The scenario he hit: a box with the Pencil, the pause and its save, a library reload, then
    /// more boxes and an arrow with the Pencil, the pause again, Done. Every mark is kept; a finger
    /// on the shape layer after the Pencil draws nothing and leaves the pages free to scroll.
    func testMarksAfterTheFirstAreMadeAndKept() async throws {
        let shell = try await PhoneScreenShell(.duoOuter)
        defer { shell.close() }
        let (item, session) = try await openAnnotator(shell, regular: false)
        let host = try XCTUnwrap(hosts(shell).first)
        session.choose(.box)
        try await shell.settle(0.3)
        XCTAssertTrue(drag(.pencil, on: host, in: shell, from: CGPoint(x: 0.1, y: 0.1), to: CGPoint(x: 0.4, y: 0.25)) is MarkupCaptureView)
        try pencilStroke(on: host, in: shell)
        try await shell.settle(2)
        shell.model.markup.reload()
        await shell.model.markup.waitForReload()
        try await shell.settle(0.5)
        XCTAssertEqual(try savedMarks(shell, item), 1, "the first box, saved on the pause")

        let second = drag(.pencil, on: host, in: shell, from: CGPoint(x: 0.5, y: 0.1), to: CGPoint(x: 0.9, y: 0.25))
        XCTAssertTrue(second is MarkupCaptureView, "the second box reaches the page, not \(second.map { "\(type(of: $0))" } ?? "nil")")
        session.choose(.arrow)
        try await shell.settle(0.3)
        drag(.pencil, on: host, in: shell, from: CGPoint(x: 0.1, y: 0.5), to: CGPoint(x: 0.8, y: 0.6))
        XCTAssertEqual(session.markups[0].subelements.count, 3, "two boxes and an arrow")

        // A finger now scrolls: no mark, and the pages' scroll view keeps its pan.
        let scroll = try XCTUnwrap(sequence(first: host as UIView, next: \.superview).first { $0 is UIScrollView } as? UIScrollView)
        let capture = host.capture
        let touch = PlacedTouch(point(CGPoint(x: 0.2, y: 0.8), on: host, in: shell), in: shell.window, kind: .direct)
        capture.touchesBegan([touch], with: nil)
        XCTAssertTrue(scroll.panGestureRecognizer.isEnabled, "a finger leaves the pages free to scroll")
        touch.point = point(CGPoint(x: 0.8, y: 0.9), on: host, in: shell)
        capture.touchesMoved([touch], with: nil)
        capture.touchesEnded([touch], with: nil)
        XCTAssertEqual(session.markups[0].subelements.count, 3, "a finger draws no shape once the Pencil is seen")

        try await shell.settle(2)
        XCTAssertEqual(try savedMarks(shell, item), 3, "every mark saved on the pause")
        shell.model.markup.selected = nil
        try await shell.settle(1)
        XCTAssertEqual(try savedMarks(shell, item), 3, "kept after Done")
        _ = shell.attach(self, name: "ios-markup-after-first-mark-duo-outer")
    }
}
#endif // SDK27
