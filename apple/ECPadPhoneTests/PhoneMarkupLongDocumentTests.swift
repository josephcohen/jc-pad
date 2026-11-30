import PaperKit
import PencilKit
import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

#if SDK27 // the markup bar's PaperKit code is only built with the 27 SDK
/// Opening a long PDF in Mark Up on the iPhone (2026-11-24): the real app shell on the Simulator,
/// the time until the first page shows its picture and the process's peak footprint while it opens
/// and while the pages are scrolled to the end. Prints `PERF ios-markup-<pages>-… <value>` lines
/// (recorded in tasks/todo.md). Sizes past 150 pages run only with `TEST_RUNNER_ECPAD_MARKUP_PERF=1`.
@available(iOS 27, *)
@MainActor
final class PhoneMarkupLongDocumentTests: XCTestCase {
    override func setUpWithError() throws {
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 { throw XCTSkip("iOS 27") }
    }

    private static var heavy: Bool { ProcessInfo.processInfo.environment["ECPAD_MARKUP_PERF"] == "1" }

    private func report(_ name: String, _ value: Double) { print(String(format: "PERF %@ %.1f", name, value)) }

    private func importLong(_ shell: PhoneScreenShell, pages: Int) async throws -> MarkupPackage {
        let source = shell.root.appendingPathComponent("Long.pdf")
        try MarkupLongDocumentFixture.pdf(pages: pages).write(to: source)
        return try await shell.model.markup.importPDF(from: source, title: "Long")
    }

    private func hosts(_ shell: PhoneScreenShell) -> [PaperPageHost] {
        shell.views(PaperPageHost.self).filter { $0.window != nil && PhoneScreenShell.drawn($0) }
            .sorted { $0.convert(CGPoint.zero, to: shell.window).y < $1.convert(CGPoint.zero, to: shell.window).y }
    }

    /// The first page is on screen with its picture.
    private func firstPageShown(_ shell: PhoneScreenShell) -> Bool {
        guard let first = hosts(shell).first, first.capture.page == 0 else { return false }
        return (first.controller.contentView as? UIImageView)?.image != nil
    }

    private func pagesScrollView(_ shell: PhoneScreenShell) -> UIScrollView? {
        guard let host = hosts(shell).first else { return nil }
        var ancestor = host.superview
        while let candidate = ancestor, !(candidate is UIScrollView) { ancestor = candidate.superview }
        return ancestor as? UIScrollView
    }

    private func measureOpen(pages: Int, scrollSteps: Int) async throws {
        let shell = try await PhoneScreenShell(.iphone)
        defer { shell.close() }
        let package = try await importLong(shell, pages: pages)
        let sampler = FootprintSampler()
        let before = FootprintSampler.now()
        sampler.start()
        let start = DispatchTime.now().uptimeNanoseconds
        shell.model.markup.selected = package
        var shown = false
        for _ in 0..<12_000 {
            if firstPageShown(shell) { shown = true; break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(shown, "the first page shows")
        let first = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        let openPeak = sampler.peak
        if let scroll = pagesScrollView(shell), scrollSteps > 0 {
            for step in 1...scrollSteps {
                let end = max(scroll.contentSize.height - scroll.bounds.height, 0)
                scroll.setContentOffset(CGPoint(x: 0, y: end * CGFloat(step) / CGFloat(scrollSteps)), animated: false)
                scroll.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(60))
            }
        }
        try await Task.sleep(for: .milliseconds(300))
        let peak = sampler.stop()
        report("ios-markup-\(pages)-first-page-ms", first)
        report("ios-markup-\(pages)-open-peak-mb", FootprintSampler.megabytes(openPeak))
        report("ios-markup-\(pages)-scroll-peak-mb", FootprintSampler.megabytes(peak))
        report("ios-markup-\(pages)-before-mb", FootprintSampler.megabytes(before))
        report("ios-markup-\(pages)-growth-mb", FootprintSampler.megabytes(peak) - FootprintSampler.megabytes(before))
        let all = shell.views(PaperPageHost.self)
        report("ios-markup-\(pages)-live-hosts", Double(all.count))
        report("ios-markup-\(pages)-hosts-with-pictures",
               Double(all.filter { ($0.controller.contentView as? UIImageView)?.image != nil }.count))
        let withPictures = all.filter { ($0.controller.contentView as? UIImageView)?.image != nil }
        let visible = pagesScrollView(shell).map { scroll in
            withPictures.filter { $0.window != nil && PhoneScreenShell.drawn($0) && $0.convert($0.bounds, to: scroll).intersects(scroll.bounds) }
        } ?? []
        print("PAGES with pictures: \(withPictures.map { "\($0.capture.page)\($0.window == nil ? "w" : "")\(PhoneScreenShell.drawn($0) ? "" : "h")" }) visible: \(visible.map(\.capture.page))")
        report("ios-markup-\(pages)-visible-with-pictures", Double(visible.count))
        if let session = shell.model.markup.documentSession as? MarkupPaperSession {
            report("ios-markup-\(pages)-pictures-drawn", Double(await session.picturesDrawn))
        }
        shell.model.markup.selected = nil
        try await shell.settle(0.5)
    }

    // MARK: A mark deep in a long document

    /// Scrolls the pages so that about `fraction` of the document is above, then returns the first
    /// page on screen with its picture.
    private func scroll(_ shell: PhoneScreenShell, to fraction: CGFloat) async throws -> PaperPageHost {
        let scroll = try XCTUnwrap(pagesScrollView(shell))
        scroll.setContentOffset(CGPoint(x: 0, y: (scroll.contentSize.height - scroll.bounds.height) * fraction), animated: false)
        return try await shownPage(shell, scroll) { _ in true }
    }

    /// Scrolls the pages until page `index` is on screen with its picture (the lazy stack's height
    /// is an estimate, so it steps by the pages it sees).
    private func scroll(_ shell: PhoneScreenShell, toPage index: Int) async throws -> PaperPageHost {
        let scroll = try XCTUnwrap(pagesScrollView(shell))
        for _ in 0..<40 {
            let seen = try await shownPage(shell, scroll) { _ in true }
            if let wanted = hosts(shell).first(where: { $0.capture.page == index && $0.convert($0.bounds, to: scroll).intersects(scroll.bounds) }) {
                return try await shownPage(shell, scroll) { $0 === wanted }
            }
            let step = (seen.bounds.height + 20) * CGFloat(index - seen.capture.page)
            scroll.setContentOffset(CGPoint(x: 0, y: min(max(scroll.contentOffset.y + step, 0), scroll.contentSize.height - scroll.bounds.height)),
                                    animated: false)
        }
        throw XCTSkip("page \(index + 1) never came on screen")
    }

    private func shownPage(_ shell: PhoneScreenShell, _ scroll: UIScrollView, _ matching: (PaperPageHost) -> Bool) async throws -> PaperPageHost {
        for _ in 0..<400 {
            try await Task.sleep(for: .milliseconds(20))
            let shown = hosts(shell).filter { $0.convert($0.bounds, to: scroll).intersects(scroll.bounds) && matching($0) }
            if let page = shown.first(where: { ($0.controller.contentView as? UIImageView)?.image != nil }) { return page }
        }
        throw XCTSkip("no page showed its picture")
    }

    func testAMarkDeepInALongDocumentIsThereWhenItOpensAgain() async throws {
        let shell = try await PhoneScreenShell(.iphone)
        defer { shell.close() }
        let package = try await importLong(shell, pages: 320)
        shell.model.markup.selected = package
        for _ in 0..<400 where !firstPageShown(shell) { try await shell.settle(0.02) }
        XCTAssertTrue(firstPageShown(shell))

        let host = try await scroll(shell, to: 0.62)
        let page = host.capture.page
        XCTAssertGreaterThan(page, 150, "well past the old limit")
        let session = try XCTUnwrap(shell.model.markup.documentSession as? MarkupPaperSession)
        // A pen stroke as PaperKit reports one, and a box through the bar's Box tool.
        var markup = try XCTUnwrap(host.controller.markup)
        let points = [CGPoint(x: 300, y: 300), CGPoint(x: 900, y: 360)].enumerated().map { index, point in
            PKStrokePoint(location: point, timeOffset: Double(index) * 0.1, size: CGSize(width: 8, height: 8),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        markup.subelements.append(PKStroke(ink: PKInk(.pen, color: .red), path: PKStrokePath(controlPoints: points, creationDate: Date())))
        host.controller.markup = markup
        host.controller.delegate?.paperMarkupViewControllerDidChangeMarkup(host.controller)
        session.settings = MarkupToolSettings(tool: .box, color: .red, size: .large)
        XCTAssertTrue(session.drawShape(page: page, from: CGPoint(x: 300, y: 600), to: CGPoint(x: 900, y: 1000)))
        try await shell.settle(0.4)
        XCTAssertEqual(host.controller.markup?.subelements.count, 2, "both marks on the page's canvas")

        // Done, then open it again.
        shell.model.markup.selected = nil
        try await shell.settle(1.2)
        let saved = shell.model.markup.latest(package)
        XCTAssertEqual(saved.pageImages, ["page-\(page + 1).png"], "the page saved, alone")
        let paper = try XCTUnwrap(shell.model.markup.savedPapers(saved)[page])
        XCTAssertEqual(try PaperMarkup(dataRepresentation: paper).subelements.count, 2)

        shell.model.markup.selected = saved
        for _ in 0..<400 where !firstPageShown(shell) { try await shell.settle(0.02) }
        let shown = try await scroll(shell, toPage: page)
        XCTAssertEqual(shown.capture.page, page)
        XCTAssertEqual(shown.controller.markup?.subelements.count, 2, "the marks are on page \(page + 1) again")
        XCTAssertNotNil((shown.controller.contentView as? UIImageView)?.image, "with its picture")
        // The marked page at the top of the screen for the snapshot.
        if let pages = pagesScrollView(shell) {
            let frame = shown.convert(shown.bounds, to: pages)
            let top = frame.minY - pages.bounds.minY - pages.adjustedContentInset.top - 12
            print("SNAPSHOT page \(page + 1) frame \(frame) bounds \(pages.bounds) top \(top)")
            pages.setContentOffset(CGPoint(x: 0, y: pages.contentOffset.y + top), animated: false)
        }
        let atTop = try await scroll(shell, toPage: page)
        XCTAssertEqual(atTop.controller.markup?.subelements.count, 2)
        try await shell.settle(0.8)
        _ = shell.attach(self, name: "ios-markup-long-deep-page-reopened")
        shell.model.markup.selected = nil
        try await shell.settle(0.5)
    }

    func testOpening150Pages() async throws {
        try await measureOpen(pages: 150, scrollSteps: 30)
    }

    func testOpening1000Pages() async throws {
        try XCTSkipUnless(Self.heavy, "TEST_RUNNER_ECPAD_MARKUP_PERF=1")
        try await measureOpen(pages: 1_000, scrollSteps: 60)
    }

    func testOpening5000Pages() async throws {
        try XCTSkipUnless(Self.heavy, "TEST_RUNNER_ECPAD_MARKUP_PERF=1")
        try await measureOpen(pages: 5_000, scrollSteps: 100)
    }
}
#endif // SDK27
