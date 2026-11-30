import PencilKit
import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// The book reader in the host app on the Simulator (temp libraries only): a fixture EPUB in
/// `Books/` opens from the model, turns pages, takes a highlight from a Pencil-like stroke over
/// its words, lists it on the Highlights page, reopens at the same place after closing, and
/// leaves its state on disk; snapshots at the iPhone Duo's outer (466 × 678) and inner
/// (669 × 951, 951 × 669) sizes in light and dark (`apple/build/snapshots/book-reader-*`).
@MainActor
final class PhoneBookReaderTests: XCTestCase {
    static let outer = CGSize(width: 466, height: 678)
    static let inner = CGSize(width: 669, height: 951)
    static let innerLandscape = CGSize(width: 951, height: 669)

    private func wait(_ what: String, timeout: TimeInterval = 20, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < end else { return XCTFail("timed out: \(what)") }
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    private func library() async throws -> (AppModel, URL, String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-books-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Books"), withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try Data("# A note\n\nWritten first.\n".utf8).write(to: root.appendingPathComponent("note.md"))
        let path = "Books/The Mill at Evening.epub"
        try EPUBFixture.epub3().write(to: root.appendingPathComponent(path))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        await model.openLibrary(root, persist: false)
        try await wait("the scan lists the book") { model.snapshot.folderBooks.map(\.path) == [path] }
        XCTAssertFalse(model.snapshot.sheets.contains { $0.path.hasSuffix(".epub") }, "a book is never a note")
        return (model, root, path)
    }

    private func show(_ reader: BookReader, model: AppModel, size: CGSize, regular: Bool, dark: Bool) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        let host = UIHostingController(rootView: BookReaderView(reader: reader).environment(model).environment(\.theme, .standard))
        host.traitOverrides.horizontalSizeClass = regular ? .regular : .compact
        host.traitOverrides.verticalSizeClass = .regular
        window.rootViewController = host
        window.makeKeyAndVisible()
        return window
    }

    private func page(in view: UIView) -> BookPageContainer? {
        (view as? BookPageContainer) ?? view.subviews.lazy.compactMap { self.page(in: $0) }.first
    }

    func testOpenTurnHighlightReopenAndTheStateOnDisk() async throws {
        let (model, root, path) = try await library()
        model.openBook(path)
        try await wait("the reader") { model.books.reader != nil }
        let reader = try XCTUnwrap(model.books.reader)
        var window = try show(reader, model: model, size: Self.outer, regular: false, dark: false)
        try await wait("laid out") { reader.ready }
        XCTAssertEqual(reader.spine, 0)
        XCTAssertGreaterThan(reader.pages, 2)

        reader.nextPage()
        try await wait("page 2") { reader.page == 1 }
        reader.nextPage()
        try await wait("page 3") { reader.page == 2 }
        try await Task.sleep(for: .milliseconds(400))

        // A Pencil stroke across a word on this page (points in the page's coordinates).
        let container = try XCTUnwrap(page(in: window))
        let text = reader.chapterText as NSString
        let first = reader.currentOffset
        let word = text.range(of: "ledger", range: NSRange(location: first, length: text.length - first))
        let found = await container.page.call("return ecpad.rects(s, e)", ["s": word.location, "e": NSMaxRange(word)]) as? [[String: Any]]
        let rect = try XCTUnwrap(found?.first)
        let x = (rect["x"] as! NSNumber).doubleValue, y = (rect["y"] as! NSNumber).doubleValue
        let w = (rect["width"] as! NSNumber).doubleValue, h = (rect["height"] as! NSNumber).doubleValue
        let stroke = (0...8).map { CGPoint(x: x + 2 + (w - 4) * Double($0) / 8, y: y + h / 2) }
        let highlighted = await reader.highlightStroke(stroke)
        let highlight = try XCTUnwrap(highlighted)
        XCTAssertEqual(highlight.anchor.quote, "ledger")
        try await Task.sleep(for: .milliseconds(600))
        attach(window, "book-reader-highlight-outer-light")

        // The Highlights page lists it under the book.
        try await wait("on the Highlights page") { model.highlights.items.contains { $0.id == highlight.id } }
        let listed = try XCTUnwrap(model.highlights.items.first { $0.id == highlight.id })
        XCTAssertTrue(listed.isBook)
        XCTAssertEqual(model.highlightTitle(listed), "The Mill at Evening")
        XCTAssertTrue(model.canOpenHighlight(listed))

        // Close; the state on disk has the place and the highlight.
        let offset = reader.currentOffset
        model.closeBook()
        window.isHidden = true
        await model.books.waitForWrites()
        let bookID = reader.book.bookID
        let data = try Data(contentsOf: BookStore.url(bookID: bookID, in: BookStore.root(in: root)))
        let saved = try XCTUnwrap(BookStore.decode(data))
        XCTAssertEqual(saved.position?.spine, 0)
        XCTAssertEqual(saved.position?.offset, offset)
        XCTAssertEqual(saved.highlights.map(\.anchor.quote), ["ledger"])
        XCTAssertEqual(saved.path, path)
        XCTAssertEqual(saved.title, "The Mill at Evening")
        XCTAssertGreaterThan(saved.progress ?? 0, 0)
        let mirror = try XCTUnwrap(HighlightStore.load(packageID: BookStore.highlightPackageID(bookID), in: HighlightStore.root(in: root)))
        XCTAssertEqual(mirror.highlights.map(\.quote), ["ledger"])

        // Reopen: the same first word, now on the Duo's inner display (another layout).
        model.openBook(path)
        try await wait("reopened") { model.books.reader != nil && model.books.reader !== reader }
        let again = try XCTUnwrap(model.books.reader)
        window = try show(again, model: model, size: Self.inner, regular: true, dark: false)
        try await wait("laid out again") { again.ready }
        try await Task.sleep(for: .milliseconds(300))
        let reopened = try XCTUnwrap(page(in: window))
        let shownPage = await reopened.page.call("return ecpad.pageOfOffset(o)", ["o": offset]) as? NSNumber
        XCTAssertEqual(shownPage?.intValue, again.page, "the remembered words are on the page shown")
        XCTAssertEqual(again.chapterHighlights.map(\.highlight.id), [highlight.id], "its highlight is drawn again")
        model.closeBook()
        window.isHidden = true
    }

    private func canvas(in view: UIView) -> PKCanvasView? {
        (view as? PKCanvasView) ?? view.subviews.lazy.compactMap { self.canvas(in: $0) }.first
    }

    /// Ink written in the margin (the Duo unfolded) becomes a note anchored to the line beside
    /// it; turned sideways (another layout) the ink is drawn beside that line again.
    func testMarginInkIsKeptBesideItsLineThroughAReflow() async throws {
        UserDefaults.standard.set(true, forKey: "ecpad.book.marginRegular")
        let (model, root, path) = try await library()
        model.openBook(path)
        try await wait("the reader") { model.books.reader != nil }
        let reader = try XCTUnwrap(model.books.reader)
        var window = try show(reader, model: model, size: Self.inner, regular: true, dark: false)
        try await wait("laid out") { reader.ready }
        try await Task.sleep(for: .milliseconds(400))
        let margin = try XCTUnwrap(canvas(in: window), "the margin's canvas")
        XCTAssertEqual(margin.bounds.width, Theme.standard.bookMarginWidth, accuracy: 1)
        let pageView = try XCTUnwrap(page(in: window))
        XCTAssertEqual(margin.convert(CGPoint.zero, to: window).y, pageView.convert(CGPoint.zero, to: window).y, accuracy: 1,
                       "the margin's heights are the page's")

        // A short handwritten word beside the line at 300 pt (strokes as a Pencil makes them).
        let points = (0...12).map { index in
            PKStrokePoint(location: CGPoint(x: 24 + Double(index) * 8, y: 300 + sin(Double(index)) * 6), timeOffset: Double(index) * 0.02,
                          size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date()))
        margin.drawing = PKDrawing(strokes: [stroke])
        try await wait("kept as a note") { reader.state.marginNotes.count == 1 }
        let note = try XCTUnwrap(reader.state.marginNotes.first)
        XCTAssertTrue(note.hasInk)
        XCTAssertEqual(note.width, Double(Theme.standard.bookMarginWidth), accuracy: 0.5)
        XCTAssertEqual(note.chapter, "Chapter 1")
        let placedHere = await reader.marginPlacements()
        let lineTop = try XCTUnwrap(placedHere[note.id])
        XCTAssertLessThan(abs(lineTop - 300), 40, "anchored to the line beside it")
        try await wait("drawn at its line") { !margin.drawing.strokes.isEmpty }
        let written = margin.drawing.bounds.minY
        XCTAssertEqual(written, stroke.renderBounds.minY, accuracy: 1, "where it was written")
        attach(window, "book-reader-margin-ink-inner-light")

        // Sideways: wider page, other lines. The ink is drawn beside its line where it is now.
        window.isHidden = true
        window = try show(reader, model: model, size: Self.innerLandscape, regular: true, dark: false)
        try await Task.sleep(for: .milliseconds(300))
        try await wait("laid out sideways") { reader.ready }
        reader.open(note.anchor)
        var placed: [String: CGFloat] = [:]
        for _ in 0..<100 where placed[note.id] == nil {
            try await Task.sleep(for: .milliseconds(100))
            if reader.ready { placed = await reader.marginPlacements() }
        }
        let newTop = try XCTUnwrap(placed[note.id], "its line is on the page shown")
        let sideways = try XCTUnwrap(canvas(in: window))
        try await wait("drawn again") { !sideways.drawing.strokes.isEmpty }
        XCTAssertEqual(sideways.drawing.bounds.minY - newTop, written - lineTop, accuracy: 3, "the same distance from its line")
        attach(window, "book-reader-margin-ink-inner-landscape-light")
        model.closeBook()
        window.isHidden = true
        await model.books.waitForWrites()
        let saved = try XCTUnwrap(BookStore.decode(Data(contentsOf: BookStore.url(bookID: reader.book.bookID, in: BookStore.root(in: root)))))
        XCTAssertEqual(saved.marginNotes.map(\.id), [note.id], "on disk")
    }

    /// The reader at the Duo's sizes, light and dark: the page, the bar and the footer fit; the
    /// regular sizes centre a readable page.
    func testSnapshotsAtTheDuosSizes() async throws {
        UserDefaults.standard.set(true, forKey: "ecpad.book.marginRegular")
        UserDefaults.standard.set(false, forKey: "ecpad.book.marginCompact")
        let (model, _, path) = try await library()
        let sizes: [(String, CGSize, Bool)] = [("outer", Self.outer, false), ("inner", Self.inner, true),
                                               ("inner-landscape", Self.innerLandscape, true)]
        for (name, size, regular) in sizes {
            for dark in [false, true] {
                model.openBook(path)
                try await wait("the reader") { model.books.reader != nil }
                let reader = try XCTUnwrap(model.books.reader)
                let window = try show(reader, model: model, size: size, regular: regular, dark: dark)
                try await wait("laid out") { reader.ready }
                try await Task.sleep(for: .milliseconds(500))
                let container = try XCTUnwrap(page(in: window))
                XCTAssertLessThanOrEqual(container.bounds.width, size.width)
                XCTAssertGreaterThan(container.bounds.height, size.height * 0.6, "the page takes most of the height")
                attach(window, "book-reader-\(name)-\(dark ? "dark" : "light")")
                if !regular && !dark {
                    // The outer display with the margin toggled on (it narrows the page).
                    UserDefaults.standard.set(true, forKey: "ecpad.book.marginCompact")
                    try await Task.sleep(for: .milliseconds(800))
                    attach(window, "book-reader-outer-margin-light")
                    UserDefaults.standard.set(false, forKey: "ecpad.book.marginCompact")
                    try await Task.sleep(for: .milliseconds(300))
                }
                model.closeBook()
                window.isHidden = true
                try await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func attach(_ window: UIWindow, _ name: String) {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let png = image.pngData() else { return }
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("build/snapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? png.write(to: directory.appendingPathComponent("\(name).png"))
    }
}
