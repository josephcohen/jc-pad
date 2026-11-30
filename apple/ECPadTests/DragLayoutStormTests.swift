import AppKit
import SwiftUI
import UniformTypeIdentifiers
import XCTest

/// Build 99/100: “it freezes when I try to drag a note into a project.” The whole window
/// (ContentView) is hosted offscreen with a 2,100-word note open beside Home, and a note drag is
/// fed to the window's real SwiftUI drop targets (the Projects | Folders segments and every
/// project row) through `NSDraggingDestination`: an in-process call, no event reaches the desktop.
/// A drag's hover states and its drop must never lay the open note out again. Temp libraries only.
@MainActor
final class DragLayoutStormTests: XCTestCase {
    private var root: URL!
    private var window: NSWindow?

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-drag-storm-\(UUID().uuidString)")
    }

    override func tearDown() {
        window?.close()
        window = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func spin(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    /// A long note shaped like real writing: headings, styled paragraphs with links, quotes, lists.
    static func longNote(words target: Int = 2_100) -> String {
        let vocabulary = ["morning", "quiet", "harbor", "walked", "the", "light", "notes", "about", "a", "long",
                          "conversation", "with", "Sam", "and", "how", "it", "felt", "to", "finally", "say",
                          "what", "I", "meant", "plan", "for", "next", "week", "is", "simple", "write"]
        var out = "# A long note\n\n"
        var words = 3, i = 0, section = 1
        while words < target {
            out += "## Section \(section)\n\n"
            section += 1
            for paragraph in 0..<4 {
                var line: [String] = []
                for _ in 0..<(28 + paragraph * 3) {
                    line.append(vocabulary[i % vocabulary.count])
                    i += 7
                }
                line[2] = "**\(line[2])**"
                line[5] = "*\(line[5])*"
                line[9] = "[\(line[9])](https://example.com/\(i))"
                words += line.count
                out += (paragraph == 3 ? "> " : "") + line.joined(separator: " ") + ".\n\n"
            }
            out += "- first point\n- second point with `code`\n- third\n\n"
            words += 8
        }
        return out
    }

    private func makeModel() async throws -> AppModel {
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        let notes = ["Work/long.md": Self.longNote(), "Work/plan.md": "# Plan\n\nShort.", "idea.md": "# Idea\n\nAnother."]
        for (path, text) in notes {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        for name in ["Deal", "Launch", "Garden", "Reading"] { try ProjectPageTests.writeProject(library, name: name) }
        let suite = "ec-drag-storm-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") }, scopeDefaults: defaults)
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        await model.openLibrary(library, persist: false)
        for _ in 0..<200 where !(model.snapshot.sheets.count == notes.count && model.projects.count == 4) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(model.projects.count, 4)
        return model
    }

    /// The whole window, offscreen and never ordered front.
    private func host(_ model: AppModel) -> NSWindow {
        let rootView = ContentView()
            .environment(model)
            .environment(\.theme, .standard).environment(\.solidGlass, true)
            .environment(\.lockAutoPrompt, false)
        let controller = NSHostingController(rootView: rootView)
        controller.sceneBridgingOptions = [.toolbars, .title]
        let size = NSSize(width: 1280, height: 800)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.contentViewController = controller
        window.setContentSize(size)
        self.window = window
        return window
    }

    /// SwiftUI's `onDrop` targets (one native view per sidebar row and segment).
    private func dropTargets(in view: NSView) -> [NSView] {
        let mine = String(describing: type(of: view)).hasPrefix("_PlatformDraggingDestinationView") && !view.isHiddenOrHasHiddenAncestor
        return (mine ? [view] : []) + view.subviews.flatMap(dropTargets)
    }

    /// Synchronous on purpose: SwiftUI's drop targets driven from inside an async test's task
    /// corrupted that task's allocator ("freed pointer was not the last allocation").
    func testDraggingANoteOverTheSidebarAndDroppingItNeverLaysTheOpenNoteOutAgain() throws {
        var opened: AppModel?
        let ready = expectation(description: "library open")
        Task { @MainActor in
            opened = try? await self.makeModel()
            ready.fulfill()
        }
        wait(for: [ready], timeout: 30)
        let model = try XCTUnwrap(opened)
        model.selectedSheet = "Work/long.md"
        model.showHome()
        let window = host(model)
        let frameView = try XCTUnwrap(window.contentView?.superview)
        for _ in 0..<20 { spin(0.05); frameView.display() }

        let editor = model.editor
        let tv = try XCTUnwrap(editor.textView as? EditorTextView)
        XCTAssertTrue(tv.window === window, "the open note is in the window, beside Home")
        XCTAssertEqual(editor.storage.string, Self.longNote())
        let lm = try XCTUnwrap(editor.markdownLayout)
        let typesetter = CountingTypesetter()
        lm.typesetter = typesetter
        lm.ensureLayout(for: try XCTUnwrap(tv.textContainer))
        let paragraphs = typesetter.paragraphs
        XCTAssertGreaterThan(paragraphs, 200, "the counter sees the note's layout")
        frameView.display()
        typesetter.reset()

        // Home's card is in flight (its preview sets `draggedNote`) with the note's pasteboard.
        let item = NoteDragItem(path: "Work/long.md", title: "A long note")
        let pasteboard = NSPasteboard(name: .init("ecpad-drag-storm-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        let pbItem = NSPasteboardItem()
        pbItem.setData(try JSONEncoder().encode(item), forType: .init(UTType.ecPadNote.identifier))
        pbItem.setString(item.path, forType: .string)
        XCTAssertTrue(pasteboard.writeObjects([pbItem]))
        let info = FakeDraggingInfo(window: window, pasteboard: pasteboard)
        model.draggedNote = item

        // Three passes over every target (every project row; no Projects | Folders segments since
        // 2026-11-20), many hover enters/exits and updates.
        var accepted = 0
        for _ in 0..<3 {
            for target in dropTargets(in: frameView) {
                let rect = target.convert(target.bounds, to: nil)
                info.location = NSPoint(x: rect.midX, y: rect.midY)
                if !target.draggingEntered(info).isEmpty { accepted += 1 }
                for _ in 0..<6 {
                    _ = target.draggingUpdated(info)
                    spin(0.04)
                    frameView.display()
                }
                target.draggingExited(info)
            }
        }
        XCTAssertGreaterThan(accepted, 0, "the project rows took the drag")

        // The drop on a project row (what its delegate does with the decoded note).
        XCTAssertTrue(model.dropOnProject([item], folder: "Projects/Launch", keepBoth: false))
        model.draggedNote = nil
        for _ in 0..<10 { spin(0.05); frameView.display() }
        XCTAssertTrue(model.isInProject("Work/long.md", "Projects/Launch"))

        XCTAssertTrue(editor.textView === tv, "the editor's view was never rebuilt")
        XCTAssertTrue(editor.markdownLayout === lm, "the note kept its layout manager")
        XCTAssertLessThanOrEqual(typesetter.paragraphs, paragraphs / 10,
                                 "a drag over the sidebar and its drop must not lay the open note out again")
    }
}

/// Counts the paragraphs TextKit actually lays out, whatever invalidated them.
final class CountingTypesetter: NSATSTypesetter {
    private(set) var paragraphs = 0
    func reset() { paragraphs = 0 }
    override func layoutParagraph(at lineFragmentOrigin: UnsafeMutablePointer<NSPoint>) -> Int {
        paragraphs += 1
        return super.layoutParagraph(at: lineFragmentOrigin)
    }
}

/// A drag in flight over the window, handed straight to its drop targets.
final class FakeDraggingInfo: NSObject, NSDraggingInfo {
    let window: NSWindow
    let pasteboard: NSPasteboard
    var location = NSPoint.zero
    private let sequence = Int.random(in: 1_000...100_000)

    init(window: NSWindow, pasteboard: NSPasteboard) {
        self.window = window
        self.pasteboard = pasteboard
    }

    var draggingDestinationWindow: NSWindow? { window }
    var draggingSourceOperationMask: NSDragOperation { [.copy, .move, .generic] }
    var draggingLocation: NSPoint { location }
    var draggedImageLocation: NSPoint { location }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { pasteboard }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { sequence }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?,
                                classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
    // SwiftUI's drop targets call these private AppKit methods on the info.
    private var lastOperation: UInt = NSDragOperation.copy.rawValue
    @objc func _lastDragDestinationOperation() -> UInt { lastOperation }
    @objc func _setLastDragDestinationOperation(_ operation: UInt) { lastOperation = operation }
}
