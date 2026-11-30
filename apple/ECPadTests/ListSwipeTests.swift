import AppKit
import XCTest

/// Swipe to indent (iPhone/iPad, 2026-10-31, Eddie: “swipe to indent”): which pans qualify,
/// when one commits, how far the line follows, which line a touch hits and the edit itself.
/// The recognizer is iOS-only; everything it decides with is pure and tested here.
@MainActor
final class ListSwipeTests: XCTestCase {
    // MARK: Which pans qualify

    func testOnlyAClearlyHorizontalPanIsASwipe() {
        XCTAssertTrue(ListSwipe.isSwipe(dx: 12, dy: 0))
        XCTAssertTrue(ListSwipe.isSwipe(dx: -12, dy: 2), "left too")
        XCTAssertTrue(ListSwipe.isSwipe(dx: 30, dy: 11), "30 > 2.5 × 11")
        XCTAssertFalse(ListSwipe.isSwipe(dx: 30, dy: 12), "not more than 2.5 × as wide as tall")
        XCTAssertFalse(ListSwipe.isSwipe(dx: 12, dy: 5), "diagonal: a scroll")
        XCTAssertFalse(ListSwipe.isSwipe(dx: 0, dy: 40), "vertical: a scroll")
        XCTAssertTrue(ListSwipe.isSwipe(dx: 4, dy: 1), "UIKit begins a pan after about 4 pt")
        XCTAssertFalse(ListSwipe.isSwipe(dx: 4, dy: 2), "already drifting: a scroll")
        XCTAssertFalse(ListSwipe.isSwipe(dx: 2, dy: 0), "below the small threshold")
    }

    func testTheLeadingEdgeAndTheCaretAreLeftAlone() {
        let caret = CGRect(x: 200, y: 100, width: 2, height: 20)
        let zones = [ListSwipe.protectedZone(around: caret)]
        XCTAssertTrue(ListSwipe.mayStart(windowX: 120, viewX: 120, at: CGPoint(x: 120, y: 110), avoiding: zones))
        XCTAssertFalse(ListSwipe.mayStart(windowX: 10, viewX: 10, at: CGPoint(x: 10, y: 110), avoiding: []),
                       "the system back swipe starts at the window's leading edge")
        XCTAssertFalse(ListSwipe.mayStart(windowX: 300, viewX: 12, at: CGPoint(x: 12, y: 110), avoiding: []),
                       "the iPad's restore-sidebar swipe starts at the note's leading edge")
        XCTAssertFalse(ListSwipe.mayStart(windowX: 210, viewX: 210, at: CGPoint(x: 210, y: 110), avoiding: zones),
                       "dragging the caret moves the caret")
        XCTAssertFalse(ListSwipe.mayStart(windowX: 185, viewX: 185, at: CGPoint(x: 185, y: 95), avoiding: zones),
                       "a finger's width around it")
        XCTAssertTrue(ListSwipe.mayStart(windowX: 120, viewX: 120, at: CGPoint(x: 120, y: 110), avoiding: zones))
    }

    // MARK: Commit

    func testASwipeCommitsByDistanceOrFlick() {
        XCTAssertEqual(ListSwipe.outcome(dx: 40, velocityX: 0), .indent)
        XCTAssertEqual(ListSwipe.outcome(dx: -40, velocityX: 0), .outdent)
        XCTAssertNil(ListSwipe.outcome(dx: 20, velocityX: 100), "short and slow: settles back")
        XCTAssertEqual(ListSwipe.outcome(dx: 20, velocityX: 900), .indent, "a short flick")
        XCTAssertEqual(ListSwipe.outcome(dx: -20, velocityX: -900), .outdent)
        XCTAssertNil(ListSwipe.outcome(dx: 6, velocityX: 900), "a twitch is not a flick")
        XCTAssertNil(ListSwipe.outcome(dx: 40, velocityX: -900), "flicked back: cancelled")
    }

    func testTheLineFollowsALittleAndNeverPastOneLevel() {
        let step: CGFloat = 21
        XCTAssertEqual(ListSwipe.follow(dx: 0, step: step, movable: true), 0)
        let small = ListSwipe.follow(dx: 10, step: step, movable: true)
        XCTAssertGreaterThan(small, 3)
        XCTAssertLessThan(small, 10, "damped: slower than the finger")
        XCTAssertLessThanOrEqual(ListSwipe.follow(dx: 1000, step: step, movable: true), step)
        XCTAssertGreaterThan(ListSwipe.follow(dx: 1000, step: step, movable: true), step * 0.9)
        XCTAssertEqual(ListSwipe.follow(dx: -1000, step: step, movable: true), -ListSwipe.follow(dx: 1000, step: step, movable: true))
        XCTAssertLessThan(ListSwipe.follow(dx: 1000, step: step, movable: false), step / 2, "a level it can't go to resists")
        XCTAssertLessThan(ListSwipe.follow(dx: 20, step: step, movable: true), ListSwipe.follow(dx: 40, step: step, movable: true))
    }

    // MARK: The edit

    private func line(_ s: String, in text: String) -> NSRange {
        (text as NSString).range(of: s)
    }

    private func apply(_ c: MarkdownFormat.Change?, to text: String) -> (String, NSRange)? {
        guard let c else { return nil }
        return ((text as NSString).replacingCharacters(in: c.range, with: c.replacement), c.selection)
    }

    func testSwipingALineAwayFromTheCaretMovesOnlyThatLine() throws {
        let text = "- alpha\n- beta\n- gamma"
        let caret = NSRange(location: 4, length: 0) // in “alpha”
        let r = try XCTUnwrap(apply(ListSwipe.change(in: text as NSString, line: line("- beta", in: text), selection: caret, direction: .indent), to: text))
        XCTAssertEqual(r.0, "- alpha\n  - beta\n- gamma")
        XCTAssertEqual(r.1, caret, "the caret stays on the same text")

        let after = NSRange(location: (text as NSString).range(of: "gamma").location + 2, length: 0)
        let s = try XCTUnwrap(apply(ListSwipe.change(in: text as NSString, line: line("- beta", in: text), selection: after, direction: .indent), to: text))
        XCTAssertEqual(s.0, "- alpha\n  - beta\n- gamma")
        XCTAssertEqual((s.0 as NSString).substring(from: s.1.location), "mma", "a caret below shifts with its text")
    }

    func testSwipingTheCaretsLineIsTab() {
        let text = "- alpha\n- beta"
        let caret = NSRange(location: 12, length: 0)
        XCTAssertEqual(ListSwipe.change(in: text as NSString, line: line("- beta", in: text), selection: caret, direction: .indent),
                       ListEditing.indent(in: text as NSString, selection: caret, outdent: false))
    }

    func testSwipingInsideASelectionMovesEverySelectedItem() throws {
        let text = "- a\n- b\n- c\n- d"
        let sel = NSRange(location: 6, length: 5) // “b” through “c”
        let r = try XCTUnwrap(apply(ListSwipe.change(in: text as NSString, line: line("- c", in: text), selection: sel, direction: .indent), to: text))
        XCTAssertEqual(r.0, "- a\n  - b\n  - c\n- d")
        XCTAssertEqual((r.0 as NSString).substring(with: r.1), "b\n  - c", "the selection keeps its text")
    }

    func testSwipingOutsideASelectionKeepsTheSelectionOnItsText() throws {
        let text = "- a\n- b\n- c\n- d"
        let sel = NSRange(location: 2, length: 5) // “a” through “b”
        let r = try XCTUnwrap(apply(ListSwipe.change(in: text as NSString, line: line("- d", in: text), selection: sel, direction: .indent), to: text))
        XCTAssertEqual(r.0, "- a\n- b\n- c\n  - d")
        XCTAssertEqual((r.0 as NSString).substring(with: r.1), "a\n- b")
    }

    func testOutdentAndNumberedListsRenumberLikeTab() throws {
        let numbered = "1. one\n2. two\n3. three"
        let caret = NSRange(location: 3, length: 0)
        let r = try XCTUnwrap(apply(ListSwipe.change(in: numbered as NSString, line: line("2. two", in: numbered), selection: caret, direction: .indent), to: numbered))
        XCTAssertEqual(r.0, "1. one\n   1. two\n2. three")
        XCTAssertEqual(r.1, caret)

        let nested = "- a\n  - b\n- c"
        let back = try XCTUnwrap(apply(ListSwipe.change(in: nested as NSString, line: line("  - b", in: nested), selection: NSRange(location: 0, length: 0), direction: .outdent), to: nested))
        XCTAssertEqual(back.0, "- a\n- b\n- c")
        let tasks = "- [ ] a\n- [x] b"
        XCTAssertEqual(apply(ListSwipe.change(in: tasks as NSString, line: line("- [x] b", in: tasks), selection: NSRange(location: 0, length: 0), direction: .indent), to: tasks)?.0,
                       "- [ ] a\n  - [x] b", "checklists too")
    }

    func testNothingHappensOffAListOrWhereTheItemCannotMove() {
        let text = "Plain line\n- first\n- second"
        let caret = NSRange(location: 0, length: 0)
        XCTAssertNil(ListSwipe.change(in: text as NSString, line: line("Plain line", in: text), selection: caret, direction: .indent))
        XCTAssertNil(ListSwipe.change(in: text as NSString, line: line("- first", in: text), selection: caret, direction: .indent),
                     "the first item has nothing to nest under")
        XCTAssertNil(ListSwipe.change(in: text as NSString, line: line("- second", in: text), selection: caret, direction: .outdent),
                     "already at the left")
        XCTAssertNotNil(ListSwipe.change(in: text as NSString, line: line("- second", in: text), selection: caret, direction: .indent))
    }

    // MARK: Which line a touch hits

    private func layout(_ text: String, width: CGFloat = 200) -> (NSLayoutManager, NSTextContainer, NSTextStorage) {
        let storage = NSTextStorage(string: text, attributes: [.font: NSFont.systemFont(ofSize: 17)])
        let lm = NSLayoutManager()
        storage.addLayoutManager(lm)
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        lm.addTextContainer(container)
        lm.ensureLayout(for: container)
        return (lm, container, storage)
    }

    func testATouchHitsTheParagraphWhoseLinesItIsOn() throws {
        let text = "Title\n- one\n- a long item that wraps onto a second line here\n\n- last"
        let (lm, container, storage) = layout(text)
        func fragment(_ index: Int) -> CGRect { lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: index), effectiveRange: nil) }
        let ns = text as NSString
        let one = ns.range(of: "- one")
        XCTAssertEqual(lm.paragraph(atContainerPoint: CGPoint(x: 50, y: fragment(one.location).midY), in: container), one)
        XCTAssertEqual(lm.paragraph(atContainerPoint: CGPoint(x: -12, y: fragment(one.location).midY), in: container), one,
                       "the margin beside a line belongs to it")
        let long = ns.range(of: "- a long item that wraps onto a second line here")
        let lastWord = ns.range(of: "here").location
        XCTAssertGreaterThan(fragment(lastWord).minY, fragment(long.location).minY, "the item wraps")
        XCTAssertEqual(lm.paragraph(atContainerPoint: CGPoint(x: 10, y: fragment(lastWord).midY), in: container), long,
                       "its second line too")
        let blank = ns.range(of: "\n\n").location + 1
        XCTAssertEqual(lm.paragraph(atContainerPoint: CGPoint(x: 10, y: fragment(blank).midY), in: container)?.length, 0, "a blank line")
        let below = lm.usedRect(for: container).maxY + 40
        XCTAssertNil(lm.paragraph(atContainerPoint: CGPoint(x: 10, y: below), in: container), "below the text")
        XCTAssertNil(lm.paragraph(atContainerPoint: CGPoint(x: 10, y: -30), in: container), "above it")
        XCTAssertEqual(storage.length, ns.length)
    }

    // MARK: The editor

    private func makeEditor(_ text: String) -> (EditorController, NSWindow) {
        let controller = EditorController()
        let scroll = controller.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        controller.load(text, editable: true)
        window.makeFirstResponder(controller.textView)
        return (controller, window)
    }

    func testTheEditorFindsListLinesUnderAPoint() throws {
        let text = "Title\n\n- one\n- two\n\n```\n- code\n```"
        let (c, window) = makeEditor(text)
        defer { window.close() }
        let tv = try XCTUnwrap(c.textView)
        let lm = try XCTUnwrap(tv.layoutManager), container = try XCTUnwrap(tv.textContainer)
        lm.ensureLayout(for: container)
        let ns = text as NSString
        func point(_ s: String) -> CGPoint {
            let r = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: ns.range(of: s).location), effectiveRange: nil)
            return CGPoint(x: 40, y: r.midY)
        }
        XCTAssertEqual(c.listLine(atContainerPoint: point("- two")), ns.range(of: "- two"))
        XCTAssertNil(c.listLine(atContainerPoint: point("Title")), "not a list item")
        XCTAssertNil(c.listLine(atContainerPoint: point("- code")), "list syntax in a code block is code")
    }

    func testASwipeIsOneUndoStepAndKeepsTheSelection() throws {
        let text = "- alpha\n- beta\n- gamma"
        let (c, window) = makeEditor(text)
        defer { window.close() }
        let tv = try XCTUnwrap(c.textView)
        c.selection = NSRange(location: 4, length: 0)
        XCTAssertTrue(c.canSwipeList(line: line("- beta", in: text), direction: .indent))
        XCTAssertFalse(c.canSwipeList(line: line("- alpha", in: text), direction: .indent))
        XCTAssertTrue(c.swipeList(line: line("- beta", in: text), direction: .indent))
        XCTAssertEqual(tv.string, "- alpha\n  - beta\n- gamma")
        XCTAssertEqual(c.selection, NSRange(location: 4, length: 0), "the caret stays in “alpha”")
        XCTAssertEqual(tv.undoManager?.undoActionName, "Indent")
        tv.undoManager?.undo()
        XCTAssertEqual(tv.string, text, "one undo step")
        XCTAssertFalse(c.swipeList(line: line("- alpha", in: text), direction: .outdent), "nothing to do")
        XCTAssertEqual(tv.string, text)
    }

    // MARK: VoiceOver

    func testVoiceOverOffersTheMovesTheCaretsItemCanMake() {
        let text = "Plain\n- a\n- b\n  - c"
        func actions(at s: String) -> [ListSwipe.Direction] {
            EditorAccessibility.listActions(in: text as NSString, selection: NSRange(location: (text as NSString).range(of: s).location + 1, length: 0))
        }
        XCTAssertEqual(actions(at: "Plain"), [])
        XCTAssertEqual(actions(at: "- a"), [], "the first top-level item can't move")
        XCTAssertEqual(actions(at: "- b"), [.indent])
        XCTAssertEqual(actions(at: "  - c"), [.outdent])
        XCTAssertEqual(ListSwipe.Direction.indent.actionName, "Indent")
        XCTAssertEqual(ListSwipe.Direction.outdent.actionName, "Outdent")
    }
}
