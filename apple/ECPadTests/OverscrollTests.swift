import AppKit
import XCTest

/// 2026-10-22, "allow me to scroll way past the bottom. I want the text to be in the middle":
/// the Mac editor leaves half the visible height below the last line (`editorPadBottom`, as on
/// iOS), so scrolling to the end brings the last line to the middle of the window. The first
/// line stays where it was, and opening a note does not scroll. Offscreen windows only.
@MainActor
final class OverscrollTests: XCTestCase {
    private let theme = Theme.standard
    private static let longNote = (0..<120).map { "Paragraph \($0) with enough words to wrap once or twice in the column." }
        .joined(separator: "\n\n")

    @MainActor private struct Harness {
        let controller: EditorController
        let window: NSWindow
        let scroll: NSScrollView
        var tv: NSTextView { controller.textView! }
        var clip: NSClipView { scroll.contentView }
    }

    private func harness(_ text: String, height: CGFloat = 600, typewriter: Bool = false) -> Harness {
        let controller = EditorController()
        controller.typewriterScrollDuration = 0
        let scroll = controller.makeScrollView()
        let size = NSSize(width: 900, height: height)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = NSRect(origin: .zero, size: size)
        window.contentView = scroll
        controller.load(text, editable: true)
        if typewriter { controller.typewriter = TypewriterOptions(scrolling: true, position: .middle, focus: .off) }
        let h = Harness(controller: controller, window: window, scroll: scroll)
        settle(h)
        return h
    }

    private func settle(_ h: Harness) {
        h.controller.markdownLayout!.ensureLayout(for: h.tv.textContainer!)
        h.scroll.layoutSubtreeIfNeeded()
        h.tv.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }

    /// The last line's bottom, in viewport coordinates, with the view scrolled as far as it goes.
    private func lastLineBottomAtEnd(_ h: Harness) -> CGFloat {
        let maxY = max(0, h.tv.frame.height - h.clip.bounds.height)
        h.clip.scroll(to: NSPoint(x: 0, y: maxY))
        h.scroll.reflectScrolledClipView(h.clip)
        let used = h.controller.markdownLayout!.usedRect(for: h.tv.textContainer!)
        return used.maxY + h.tv.textContainerOrigin.y - h.clip.bounds.origin.y
    }

    /// The first line's top, in viewport coordinates.
    private func firstLineTop(_ h: Harness) -> CGFloat {
        h.tv.textContainerOrigin.y - h.clip.bounds.origin.y
    }

    func testTheLastLineScrollsUpToTheMiddle() {
        let h = harness(Self.longNote)
        defer { h.window.close() }
        XCTAssertEqual(firstLineTop(h), h.controller.topPadding ?? theme.editorPadTop, accuracy: 0.5, "opening a note shows its first line at its padding")
        XCTAssertEqual(lastLineBottomAtEnd(h), h.clip.bounds.height / 2, accuracy: 2)
    }

    /// Eddie, 2026-10-25: "scroll up and have negative vertical space on top": the note opens with
    /// the first line at its padding; scrolling up brings it down to the middle of the window.
    func testTheFirstLineScrollsDownToTheMiddle() {
        let h = harness(Self.longNote)
        defer { h.window.close() }
        let pad = h.controller.topPadding ?? theme.editorPadTop
        XCTAssertEqual(h.clip.bounds.origin.y, h.clip.bounds.height / 2 - pad, accuracy: 1, "the room above is off screen at rest")
        h.clip.scroll(to: .zero)
        h.scroll.reflectScrolledClipView(h.clip)
        XCTAssertEqual(firstLineTop(h), h.clip.bounds.height / 2, accuracy: 1, "scrolled all the way up, the first line sits mid-window")
        // The room follows the window; the first line keeps its place on screen through a resize.
        h.clip.scroll(to: NSPoint(x: 0, y: h.clip.bounds.height / 2 - pad))
        h.scroll.reflectScrolledClipView(h.clip)
        let before = firstLineTop(h)
        h.window.setContentSize(NSSize(width: 900, height: 1_000))
        h.scroll.frame = NSRect(x: 0, y: 0, width: 900, height: 1_000)
        settle(h)
        XCTAssertEqual(firstLineTop(h), before, accuracy: 1)
        XCTAssertEqual(h.clip.bounds.origin.y, 500 - pad, accuracy: 1)
    }

    func testTheRoomFollowsTheWindowHeight() {
        let h = harness(Self.longNote)
        defer { h.window.close() }
        h.window.setContentSize(NSSize(width: 900, height: 1_000))
        h.scroll.frame = NSRect(x: 0, y: 0, width: 900, height: 1_000)
        settle(h)
        XCTAssertEqual(h.clip.bounds.height, 1_000, accuracy: 1)
        XCTAssertEqual(lastLineBottomAtEnd(h), 500, accuracy: 2)
    }

    func testTheFirstLineStaysPut() {
        let h = harness(Self.longNote)
        defer { h.window.close() }
        XCTAssertEqual(firstLineTop(h), h.controller.topPadding ?? theme.editorPadTop, accuracy: 0.5)
        XCTAssertEqual(theme.editorPadBottom, 0.5)
        // A second note opens the same way.
        h.controller.load("# Short\n\nOne line.", editable: true)
        settle(h)
        XCTAssertEqual(firstLineTop(h), h.controller.topPadding ?? theme.editorPadTop, accuracy: 0.5)
    }

    func testTypewriterKeepsItsOwnInsets() {
        let h = harness(Self.longNote, typewriter: true)
        defer { h.window.close() }
        let t = Typewriter.insets(viewportHeight: h.clip.bounds.height, fraction: theme.typewriterMiddle,
                                  lineHeight: theme.editorSize * theme.editorLineHeight, minimum: theme.editorPadTop)
        XCTAssertEqual(h.tv.textContainerOrigin.y, t.top, accuracy: 0.5, "Typewriter's own room, no extra above")
        XCTAssertGreaterThanOrEqual(h.tv.frame.height - h.controller.markdownLayout!.usedRect(for: h.tv.textContainer!).maxY
                                    - h.tv.textContainerOrigin.y, max(t.bottom, h.clip.bounds.height / 2) - 1)
    }
}
