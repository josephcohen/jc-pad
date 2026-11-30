import AppKit
import SwiftUI
import XCTest

/// The Highlights page and the sidebar's row, offscreen: `highlights-page-<light|dark>.png`
/// (a note and an imported PDF, multi-line passages), `window-highlights-<light|dark>.png`
/// (in the window, the row selected) and `sidebar-highlights-light.png`. Temp library only.
@MainActor
final class HighlightsSnapshotTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-highlights-snap-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func spin(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out")
    }

    func testHighlightsPageAndSidebarSnapshots() async throws {
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        let notes = [
            "Reading/selborne.md": """
            # Notes on Selborne

            White kept dated notes on one parish for forty years, and the small observations add up to a record of change no single season could show.

            The swifts arrive in the first week of May and leave by mid-August.
            """,
            "journal.md": "# Journal\n\nWalked to the harbor."
        ]
        for (path, text) in notes {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        // An imported PDF still in the Markup inbox.
        let source = root.appendingPathComponent("Field Guide.pdf")
        try MarkupTests.pdfData(pages: 3).write(to: source)
        let document = try MarkupStore.importPDF(from: source, title: "A Field Guide to Garden Birds",
                                                 in: MarkupStore.root(in: library), id: "snap-doc", coordinated: false)
        let day = Date(timeIntervalSince1970: 1_794_300_000)
        func passage(_ quote: String, package: String, note: String?, page: Int = 0, created: Date) -> Highlight {
            Highlight(id: Highlight.makeID(packageID: package, page: page, quote: quote), packageID: package, notePath: note,
                      documentTitle: note == nil ? document.displayTitle : nil, page: page,
                      paragraphLabel: note == nil ? nil : "¶2", paragraphID: nil, quote: quote, created: created)
        }
        let store = HighlightStore.root(in: library)
        try HighlightStore.write(HighlightFile(packageID: "snap-note", highlights: [
            passage("White kept dated notes on one parish for forty years, and the small observations add up to a record of change no single season could show.",
                    package: "snap-note", note: "Reading/selborne.md", created: day),
            passage("The swifts arrive in the first week of May", package: "snap-note", note: "Reading/selborne.md", created: day)
        ]), replacing: nil, in: store)
        try HighlightStore.write(HighlightFile(packageID: "snap-doc", highlights: [
            passage("A wren's song is louder, for its size, than almost any other bird's; listen for it in hedges from February.",
                    package: "snap-doc", note: nil, page: 1, created: day.addingTimeInterval(-86_400 * 3))
        ]), replacing: nil, in: store)

        let saved = UserDefaults.standard.string(forKey: "ecpad.lastSheet")
        UserDefaults.standard.set("journal.md", forKey: "ecpad.lastSheet")
        defer { UserDefaults.standard.set(saved, forKey: "ecpad.lastSheet") }
        let suite = "ec-highlights-snap-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") }, scopeDefaults: defaults)
        defer { model.libraryAI.cancel() }
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count == 2 && model.highlights.items.count == 3 && model.markup.packages.count == 1 }

        XCTAssertEqual(HighlightSource.group(model.highlights.items).map { model.highlightTitle($0.first) },
                       ["Notes on Selborne", "A Field Guide to Garden Birds"], "newest source first")
        XCTAssertEqual(HighlightSource.footer(model.highlights.items[2]).hasSuffix("· p. 2"), true)
        model.openHighlights()
        XCTAssertEqual(model.detailPage, .highlights)

        for dark in [false, true] {
            let page = try XCTUnwrap(render(HighlightsPage().environment(model), size: NSSize(width: 900, height: 900), dark: dark))
            _ = try EditorSnapshotTests.write(page, name: "highlights-page-\(dark ? "dark" : "light")")
            _ = try EditorSnapshotTests.write(XCTUnwrap(renderWindow(model, dark: dark)), name: "window-highlights-\(dark ? "dark" : "light")")
        }
        let sidebar = try XCTUnwrap(render(SidebarView().environment(model), size: NSSize(width: Theme.standard.sidebarWidth, height: 360), dark: false))
        _ = try EditorSnapshotTests.write(sidebar, name: "sidebar-highlights-light")
    }

    private func render<V: View>(_ view: V, size: NSSize, dark: Bool) -> Data? {
        let host = NSHostingView(rootView: view.environment(\.theme, .standard).environment(\.solidGlass, true)
            .environment(\.snapshotBackToNoteVisible, true))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.appearance = appearance
        window.contentView = host
        spin(0.4)
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        window.close()
        return data
    }

    private func renderWindow(_ model: AppModel, dark: Bool) -> Data? {
        let size = NSSize(width: 1280, height: 800)
        let controller = NSHostingController(rootView: ContentView().environment(model).environment(\.theme, .standard).environment(\.solidGlass, true)
            .environment(\.snapshotBackToNoteVisible, true)
            .environment(\.lockAutoPrompt, false))
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.appearance = appearance
        window.contentViewController = controller
        window.setContentSize(size)
        spin(0.5)
        guard let frame = window.contentView?.superview else { return nil }
        frame.layoutSubtreeIfNeeded()
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            guard let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return }
            frame.cacheDisplay(in: frame.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        window.close()
        return data
    }
}
