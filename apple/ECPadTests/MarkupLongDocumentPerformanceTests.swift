import AppKit
import SwiftUI
import XCTest

#if SDK27 // the markup bar's PaperKit code is only built with the 27 SDK
/// Opening a long PDF in Mark Up on the Mac (2026-11-24): the real `MacMarkupView` in an offscreen
/// window on a temp library, the time until the first page shows its picture and the process's
/// peak footprint while it opens and while the pages are scrolled to the end. Prints
/// `PERF markup-<pages>-… <value>` lines (recorded in tasks/todo.md). Sizes past 150 pages run only
/// with `TEST_RUNNER_ECPAD_MARKUP_PERF=1` (they take minutes).
@available(macOS 27, *)
@MainActor
final class MarkupLongDocumentPerformanceTests: XCTestCase {
    override func setUpWithError() throws {
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 { throw XCTSkip("macOS 27") }
    }

    private var folders: [URL] = []

    override func tearDown() {
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        folders = []
        super.tearDown()
    }

    private static var heavy: Bool { ProcessInfo.processInfo.environment["ECPAD_MARKUP_PERF"] == "1" }

    private func report(_ name: String, _ value: Double) { print(String(format: "PERF %@ %.1f", name, value)) }

    /// A library with one imported `pages`-page PDF.
    private func library(pages: Int) async throws -> (AppModel, MarkupPackage) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-long-\(UUID().uuidString)")
        folders.append(root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/c.json") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        await model.openLibrary(root, persist: false)
        await model.markup.waitForReload()
        let source = root.appendingPathComponent("Long.pdf")
        try MarkupLongDocumentFixture.pdf(pages: pages).write(to: source)
        let package = try await model.markup.importPDF(from: source, title: "Long", sourceFile: "Long.pdf")
        return (model, package)
    }

    private func spin() { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, scroll.documentView != nil, scroll.frame.height > 300 { return scroll }
        for sub in view.subviews { if let found = scrollView(in: sub) { return found } }
        return nil
    }

    /// The first page is on screen with its picture.
    private func firstPageShown(_ host: NSView, _ model: AppModel) -> Bool {
        guard let session = model.markup.documentSession as? MarkupPaperSession, session.isLoaded else { return false }
        return MacMarkupViewTests.canvases(in: host).contains { $0.index == 0 && $0.window != nil && $0.hasPicture }
    }

    private func measureOpen(pages: Int, scrollSteps: Int) async throws {
        let (model, package) = try await library(pages: pages)
        let sampler = FootprintSampler()
        let before = FootprintSampler.now()
        sampler.start()
        let start = DispatchTime.now().uptimeNanoseconds
        model.markup.selected = package
        let view = MacMarkupView(package: package).environment(model).environment(\.theme, .standard).environment(\.solidGlass, true)
        let host = NSHostingView(rootView: AnyView(view))
        host.frame = NSRect(x: 0, y: 0, width: 1040, height: 860)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        var shown = false
        for _ in 0..<12_000 {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            if firstPageShown(host, model) { shown = true; break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(shown, "the first page shows")
        let first = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        let openPeak = sampler.peak
        // Scrolled to the end in steps, each step drawn.
        if let scroll = Self.scrollView(in: host), let document = scroll.documentView, scrollSteps > 0 {
            let end = max(document.frame.height - scroll.contentView.bounds.height, 0)
            for step in 1...scrollSteps {
                scroll.contentView.scroll(to: CGPoint(x: 0, y: end * CGFloat(step) / CGFloat(scrollSteps)))
                scroll.reflectScrolledClipView(scroll.contentView)
                for _ in 0..<4 {
                    host.layoutSubtreeIfNeeded()
                    host.displayIfNeeded()
                    try await Task.sleep(for: .milliseconds(10))
                }
            }
        }
        let peak = sampler.stop()
        report("markup-\(pages)-first-page-ms", first)
        report("markup-\(pages)-open-peak-mb", FootprintSampler.megabytes(openPeak))
        report("markup-\(pages)-scroll-peak-mb", FootprintSampler.megabytes(peak))
        report("markup-\(pages)-before-mb", FootprintSampler.megabytes(before))
        report("markup-\(pages)-growth-mb", FootprintSampler.megabytes(peak) - FootprintSampler.megabytes(before))
        let canvases = MacMarkupViewTests.canvases(in: host)
        report("markup-\(pages)-live-canvases", Double(canvases.count))
        report("markup-\(pages)-canvases-with-pictures", Double(canvases.filter(\.hasPicture).count))
        if let session = model.markup.documentSession as? MarkupPaperSession {
            report("markup-\(pages)-pictures-drawn", Double(await session.picturesDrawn))
            // A box deep in the document saved with its highlights read (every page's marks walked).
            session.settings = MarkupToolSettings(tool: .box, color: .red, size: .medium)
            XCTAssertTrue(session.drawShape(page: pages * 7 / 10, from: CGPoint(x: 200, y: 200), to: CGPoint(x: 600, y: 500)))
            let saveStart = DispatchTime.now().uptimeNanoseconds
            let saved = await session.save()
            XCTAssertNotNil(saved)
            report("markup-\(pages)-save-deep-page-ms", Double(DispatchTime.now().uptimeNanoseconds - saveStart) / 1_000_000)
        }
        // The per-page marks built at open, alone: a blank `PaperMarkup` for every page.
        let markStart = DispatchTime.now().uptimeNanoseconds
        let blanks = (0..<pages).map { _ in MarkupPaper.blank(size: CGSize(width: 1236, height: 1600)) }
        report("markup-\(pages)-blank-marks-ms", Double(DispatchTime.now().uptimeNanoseconds - markStart) / 1_000_000)
        XCTAssertEqual(blanks.count, pages)
        model.markup.selected = nil
    }

    /// The marked PDF (Share, Save PDF to…, the file's own view) of a 1,000-page document with a box
    /// on 200 pages: its time and peak footprint (each page's marks drawn as that page is written).
    func testExportingALongDocumentWithManyMarkedPages() async throws {
        try XCTSkipUnless(Self.heavy, "TEST_RUNNER_ECPAD_MARKUP_PERF=1")
        let (model, package) = try await library(pages: 1_000)
        let session = MarkupPaperSession(package: package, model: model, defaults: UserDefaults(suiteName: "ec-long-\(UUID().uuidString)")!)
        session.autosaveDelay = .seconds(600)
        await session.load()
        session.settings = MarkupToolSettings(tool: .box, color: .red, size: .medium)
        for page in stride(from: 0, to: 1_000, by: 5) {
            session.drawShape(page: page, from: CGPoint(x: 200, y: 200), to: CGPoint(x: 600, y: 500))
        }
        let saveStart = DispatchTime.now().uptimeNanoseconds
        let savedPackage = await session.save(highlights: false)
        let saved = try XCTUnwrap(savedPackage)
        report("markup-1000-save-200-pages-ms", Double(DispatchTime.now().uptimeNanoseconds - saveStart) / 1_000_000)
        let item = try XCTUnwrap(model.markup.shareItem(saved))
        let sampler = FootprintSampler()
        let before = FootprintSampler.now()
        sampler.start()
        let start = DispatchTime.now().uptimeNanoseconds
        let data = try await Task.detached { try await item.pdfData() }.value
        let peak = sampler.stop()
        report("markup-1000-export-200-marked-ms", Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        report("markup-1000-export-200-marked-growth-mb", FootprintSampler.megabytes(peak) - FootprintSampler.megabytes(before))
        report("markup-1000-export-200-marked-pdf-mb", FootprintSampler.megabytes(UInt64(data.count)))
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
