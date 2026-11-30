import AppKit
import SwiftUI
import XCTest

/// A freshly opened note shows its first line at its designed top (the room above it off screen),
/// in the window as the app lays it out: `ContentView` in a titled window, the editor's view made
/// by SwiftUI at size zero and then sized (2026-11-14: a short note opened with its title ~400 pt
/// down the window when the view was made after the note had loaded, as at launch).
@MainActor
final class NoteOpensAtStartTests: XCTestCase {
    private static let long = (0..<80).map { "Paragraph \($0) with enough words to wrap once or twice in the column." }
        .joined(separator: "\n\n")
    private static let notes: [(String, String)] = [
        ("short.md", "# Short note\n\nOne line under the title."),
        ("plain.md", "Just a sentence, no heading."),
        ("long.md", "# A long note\n\n" + long),
    ]

    private var root: URL?
    private var window: NSWindow?
    private var suite: String?

    override func tearDown() {
        window?.close()
        window = nil
        if let root { try? FileManager.default.removeItem(at: root) }
        root = nil
        if let suite { UserDefaults.standard.removePersistentDomain(forName: suite) }
        super.tearDown()
    }

    private func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    private func makeModel() async throws -> AppModel {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-start-\(UUID().uuidString)")
        self.root = root
        for (path, text) in Self.notes {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let suite = "ec-start-\(UUID().uuidString)"
        self.suite = suite
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let stateURL = root.appendingPathComponent(".ai-test/index.json")
        let ai = LibraryAIController(requestProvider: { nil }, location: { _ in stateURL }, defaults: defaults)
        addTeardownBlock { @MainActor in ai.cancel() }
        let model = AppModel(lock: AppLock(enabled: false), libraryAI: ai,
                             journalURL: { $0.appendingPathComponent(".test-journal.json") },
                             draftsURL: { _ in root.appendingPathComponent(".test-drafts") }, scopeDefaults: defaults)
        await model.openLibrary(root, persist: false)
        for _ in 0..<100 where model.snapshot.sheets.count < Self.notes.count { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(model.snapshot.sheets.count, Self.notes.count)
        model.scope = .all
        return model
    }

    /// The app's window: `ContentView` hosted in a titled, full-size-content window (never ordered front).
    private func showWindow(_ model: AppModel) {
        let size = NSSize(width: 1280, height: 800)
        let root = ContentView().environment(model).environment(\.theme, .standard).environment(\.lockAutoPrompt, false)
        let controller = NSHostingController(rootView: root)
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.contentViewController = controller
        window.setContentSize(size)
        self.window = window
        settle()
    }

    private func settle() {
        spin(0.5)
        window?.contentView?.superview?.layoutSubtreeIfNeeded()
        spin(0.1)
    }

    private func open(_ model: AppModel, _ path: String) async throws {
        model.selectedSheet = path
        let text = try XCTUnwrap(Self.notes.first { $0.0 == path }?.1)
        for _ in 0..<100 where model.editor.text != text { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.editor.text, text, "\(path) opened")
    }

    /// Where the open note's first line sits: its container's top below the viewport's top, the
    /// clip's place against its resting start (`topRoom`), and the first glyph's top in the window.
    private struct Place { let containerTop: CGFloat; let clipY: CGFloat; let room: CGFloat; let windowY: CGFloat }

    private func place(_ model: AppModel) throws -> Place {
        let tv = try XCTUnwrap(model.editor.textView as? EditorTextView)
        let clip = try XCTUnwrap(tv.enclosingScrollView?.contentView)
        let layout = try XCTUnwrap(tv.layoutManager)
        layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: min(1, tv.textStorage?.length ?? 0)))
        let used = layout.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil)
        let point = tv.convert(NSPoint(x: 0, y: tv.textContainerOrigin.y + used.minY), to: nil)
        let height = tv.window?.contentView?.bounds.height ?? 0
        return Place(containerTop: tv.textContainerOrigin.y - clip.bounds.minY, clipY: clip.bounds.minY,
                     room: tv.topRoom, windowY: height - point.y)
    }

    private func assertAtStart(_ model: AppModel, _ name: String, nearTop: Bool = true,
                               file: StaticString = #filePath, line: UInt = #line) throws {
        let p = try place(model)
        print("first line [\(name)]: \(p.windowY) pt from the window top; clip \(p.clipY), room \(p.room), container top \(p.containerTop)")
        XCTAssertEqual(p.clipY, p.room, accuracy: 0.5, "\(name): rests at its start", file: file, line: line)
        if nearTop {
            // Its designed top: level with the list's title beside the list, else `editorPadTop`.
            let designed = model.editor.firstLineTop ?? Theme.standard.editorPadTop
            XCTAssertEqual(p.windowY, designed, accuracy: 1, "\(name): the first line at its designed top", file: file, line: line)
        }
    }

    /// The note already open when the window (and so the editor's view) is made: launch, and any
    /// time SwiftUI makes the editor's view again.
    func testANoteOpenBeforeItsViewIsMadeStartsAtItsStart() async throws {
        let model = try await makeModel()
        model.setDrawer(open: true)
        try await open(model, "short.md")
        showWindow(model)
        try assertAtStart(model, "short, view made after the load")
        // Another note in the same view.
        try await open(model, "plain.md")
        settle()
        try assertAtStart(model, "plain, opened in the view")
        try await open(model, "long.md")
        settle()
        try assertAtStart(model, "long, opened in the view")
        // Focus: the same view, the chrome gone.
        model.isFocus = true
        settle()
        try await open(model, "short.md")
        settle()
        try assertAtStart(model, "short, Focus")
        model.isFocus = false
        settle()
    }

    /// The window first, then the note (nothing selected at launch, then a click).
    func testANoteOpenedIntoAFreshWindowStartsAtItsStart() async throws {
        let model = try await makeModel()
        model.setDrawer(open: true)
        model.selectedSheet = nil
        showWindow(model)
        try await open(model, "short.md")
        settle()
        try assertAtStart(model, "short, window first")
    }

    /// Focus already on when the view is made, and Typewriter.
    func testFocusAndTypewriterOpenAtTheirStart() async throws {
        let model = try await makeModel()
        model.isFocus = true
        try await open(model, "short.md")
        showWindow(model)
        try assertAtStart(model, "short, Focus, view made after the load")
        try await open(model, "long.md")
        settle()
        try assertAtStart(model, "long, Focus")
        model.isFocus = false
        let saved = model.typewriterScrolling
        defer { model.typewriterScrolling = saved }
        model.typewriterScrolling = true
        settle()
        try await open(model, "short.md")
        settle()
        // Typewriter opens with the first line at its writing position (`TypewriterTests`), the clip at 0.
        try assertAtStart(model, "short, Typewriter", nearTop: false)
        let tv = try XCTUnwrap(model.editor.textView as? EditorTextView)
        XCTAssertEqual(tv.topRoom, 0, "Typewriter has no room above")
    }

    /// A reader's place is never moved: a long note scrolled down stays where it is through a resize.
    func testAScrolledNoteKeepsItsPlaceThroughAResize() async throws {
        let model = try await makeModel()
        model.setDrawer(open: true)
        try await open(model, "long.md")
        showWindow(model)
        let tv = try XCTUnwrap(model.editor.textView as? EditorTextView)
        let clip = try XCTUnwrap(tv.enclosingScrollView?.contentView)
        clip.scroll(to: NSPoint(x: 0, y: tv.topRoom + 600))
        tv.enclosingScrollView?.reflectScrolledClipView(clip)
        let before = tv.textContainerOrigin.y - clip.bounds.minY
        window?.setContentSize(NSSize(width: 1280, height: 900))
        settle()
        XCTAssertEqual(tv.textContainerOrigin.y - clip.bounds.minY, before, accuracy: 1, "the text stays put on screen")
    }
}
