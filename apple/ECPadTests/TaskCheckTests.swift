import AppKit
import XCTest

/// Tap or click a task's box to check it (2026-10-31; the owner: EC Pad must feel seamless on the
/// phone, and a checklist had no way to tick an item there). Pure: which `[ ]` / `[x]` a line has
/// and the one-character edit. Layout: the hit target comes from the geometry the box is drawn
/// with, grown to a 44 pt touch target on iOS but never over text. Editor: one named undo step,
/// the caret and the viewport stay; a click on the Mac goes through `mouseDown`.
@MainActor
final class TaskCheckTests: XCTestCase {
    // MARK: The source

    private func box(_ text: String, at s: String, offset: Int = 0) -> TaskCheck.Box? {
        let ns = text as NSString
        return TaskCheck.box(onLineAt: ns.range(of: s).location + offset, in: ns)
    }

    func testABoxIsTheCharacterBetweenTheBrackets() throws {
        let text = "Intro\n- [ ] milk\n- [x] eggs\n  - [X] nested\n1. [ ] numbered\n* [ ] star\n- plain\n- [ ]"
        let ns = text as NSString
        let milk = try XCTUnwrap(box(text, at: "- [ ] milk"))
        XCTAssertEqual(milk.range, NSRange(location: ns.range(of: "- [ ] milk").location + 3, length: 1))
        XCTAssertFalse(milk.checked)
        XCTAssertEqual(box(text, at: "- [ ] milk", offset: 8), milk, "anywhere on the line")
        XCTAssertEqual(box(text, at: "- [x] eggs")?.checked, true)
        let nested = try XCTUnwrap(box(text, at: "  - [X] nested"))
        XCTAssertEqual(ns.substring(with: nested.range), "X")
        XCTAssertTrue(nested.checked, "uppercase X is checked")
        let numbered = try XCTUnwrap(box(text, at: "1. [ ] numbered"))
        XCTAssertEqual(numbered.range.location, ns.range(of: "1. [ ] numbered").location + 4)
        XCTAssertNotNil(box(text, at: "* [ ] star"))
        XCTAssertNil(box(text, at: "Intro"), "prose")
        XCTAssertNil(box(text, at: "- plain"), "a bullet without a box")
        XCTAssertNil(TaskCheck.box(onLineAt: ns.length, in: ns), "a box with nothing after it is not a task (the highlighter draws none either)")
    }

    func testTheEditFlipsOneCharacter() throws {
        let open = try XCTUnwrap(TaskCheck.box(onLineAt: 0, in: "- [ ] a"))
        XCTAssertEqual(open.replacement, "x")
        XCTAssertEqual(open.actionName, "Check Item")
        let done = try XCTUnwrap(TaskCheck.box(onLineAt: 0, in: "- [X] a"))
        XCTAssertEqual(done.replacement, " ")
        XCTAssertEqual(done.actionName, "Uncheck Item")
    }

    // MARK: The editor

    private func makeEditor(_ text: String, width: CGFloat = 800) -> (EditorController, NSWindow) {
        let controller = EditorController()
        let scroll = controller.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 600), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        controller.load(text, editable: true)
        window.makeFirstResponder(controller.textView)
        if let tv = controller.textView, let lm = tv.layoutManager, let tc = tv.textContainer { lm.ensureLayout(for: tc) }
        return (controller, window)
    }

    private struct Geometry {
        let lm: MarkdownLayoutManager
        let ns: NSString

        func fragment(_ index: Int) -> CGRect {
            lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: index), effectiveRange: nil)
        }

        /// Where the text of the line holding `s` starts (container coordinates).
        func textX(_ s: String, word: String) -> CGFloat {
            let index = ns.range(of: word, range: NSRange(location: ns.range(of: s).location, length: ns.length - ns.range(of: s).location)).location
            let glyph = lm.glyphIndexForCharacter(at: index)
            return fragment(index).minX + lm.location(forGlyphAt: glyph).x
        }

        func box(_ s: String) -> CGRect? { lm.taskBoxRect(onLineAt: ns.range(of: s).location) }
    }

    private func geometry(_ c: EditorController, _ text: String) throws -> Geometry {
        Geometry(lm: try XCTUnwrap(c.markdownLayout), ns: text as NSString)
    }

    private let touch = CGSize(width: 44, height: 44)

    func testTheBoxIsHitWhereItIsDrawnAndTheTextIsNot() throws {
        let text = "Prose line\n- [ ] milk\n- [x] eggs"
        let (c, window) = makeEditor(text)
        defer { window.close() }
        let g = try geometry(c, text)
        let milkBox = try XCTUnwrap(g.box("- [ ] milk"))
        let milkX = g.textX("- [ ] milk", word: "milk")
        XCTAssertLessThan(milkBox.maxX, milkX, "the box sits in the gutter, left of the text")
        XCTAssertEqual(milkBox.width, (17 * Theme.standard.taskBoxSize).rounded(), "the drawn size")
        let center = CGPoint(x: milkBox.midX, y: milkBox.midY)
        let milk = try XCTUnwrap(TaskCheck.box(onLineAt: g.ns.range(of: "- [ ] milk").location, in: g.ns))
        for size in [CGSize.zero, touch] {
            XCTAssertEqual(g.lm.taskBox(atContainerPoint: center, minimumTarget: size), milk)
            XCTAssertNil(g.lm.taskBox(atContainerPoint: CGPoint(x: milkX + 3, y: center.y), minimumTarget: size),
                         "a tap on the item's text places the caret")
            XCTAssertNil(g.lm.taskBox(atContainerPoint: CGPoint(x: milkX + 60, y: center.y), minimumTarget: size))
        }
        let eggsBox = try XCTUnwrap(g.box("- [x] eggs"))
        XCTAssertEqual(g.lm.taskBox(atContainerPoint: CGPoint(x: eggsBox.midX, y: eggsBox.midY), minimumTarget: touch)?.checked, true)
        XCTAssertNil(g.lm.taskBox(atContainerPoint: CGPoint(x: 4, y: g.fragment(0).midY), minimumTarget: touch), "prose")
    }

    func testTheTouchTargetGrowsOnlyWhereNothingElseIsTapped() throws {
        // A long item wraps; a nested task leaves its parent's gutter column empty on its line.
        let long = "- [ ] a long task that runs on and on until it wraps onto a second line under its text, and further still"
        let text = "Prose line right above\n\(long)\n- [ ] short\n  - [ ] nested\n- next bullet"
        let (c, window) = makeEditor(text, width: 520)
        defer { window.close() }
        let g = try geometry(c, text)
        let longStart = g.ns.range(of: long).location
        let wrapped = g.ns.range(of: "further").location
        XCTAssertGreaterThan(g.fragment(wrapped).minY, g.fragment(longStart).minY, "the item wraps")
        let longBox = try XCTUnwrap(g.box(long))
        let first = g.fragment(longStart)

        // Mac: the drawn box plus a few points. iOS: 44 pt, in the gutter.
        let left = CGPoint(x: longBox.minX - 8, y: longBox.midY)
        XCTAssertNil(g.lm.taskBox(atContainerPoint: left, minimumTarget: .zero), "a click is precise")
        XCTAssertNotNil(g.lm.taskBox(atContainerPoint: left, minimumTarget: touch), "a finger gets 44 pt")
        XCTAssertNotNil(g.lm.taskBox(atContainerPoint: CGPoint(x: longBox.midX, y: first.minY + 1), minimumTarget: touch),
                        "the whole height of its line")

        // Not on the wrapped second line, not on the prose line above (its text is in that column).
        let second = g.fragment(wrapped)
        XCTAssertNil(g.lm.taskBox(atContainerPoint: CGPoint(x: longBox.midX, y: second.minY + 2), minimumTarget: touch),
                     "the item's own second line places the caret")
        XCTAssertNil(g.lm.taskBox(atContainerPoint: CGPoint(x: longBox.midX, y: second.midY), minimumTarget: touch))
        XCTAssertNil(g.lm.taskBox(atContainerPoint: CGPoint(x: longBox.midX, y: first.minY - 2), minimumTarget: touch),
                     "the prose line above")

        // A nested task: its box, and the empty indent left of it, reach it; nearest box wins between neighbours.
        let nestedBox = try XCTUnwrap(g.box("  - [ ] nested"))
        let shortBox = try XCTUnwrap(g.box("- [ ] short"))
        XCTAssertGreaterThan(nestedBox.minX, shortBox.maxX, "nested one gutter in")
        let nested = try XCTUnwrap(TaskCheck.box(onLineAt: g.ns.range(of: "  - [ ] nested").location, in: g.ns))
        let short = try XCTUnwrap(TaskCheck.box(onLineAt: g.ns.range(of: "- [ ] short").location, in: g.ns))
        XCTAssertEqual(g.lm.taskBox(atContainerPoint: CGPoint(x: nestedBox.midX, y: nestedBox.midY), minimumTarget: touch), nested)
        XCTAssertEqual(g.lm.taskBox(atContainerPoint: CGPoint(x: shortBox.midX, y: nestedBox.midY), minimumTarget: touch), nested,
                       "the empty indent beside a nested box")
        XCTAssertEqual(g.lm.taskBox(atContainerPoint: CGPoint(x: shortBox.midX, y: shortBox.midY), minimumTarget: touch), short)
        // The bullet below: its text starts left of the nested target's edge, so the nested box stops at its own line.
        let bullet = g.fragment(g.ns.range(of: "- next bullet").location)
        XCTAssertNil(g.lm.taskBox(atContainerPoint: CGPoint(x: nestedBox.midX, y: bullet.minY + 3), minimumTarget: touch))
    }

    func testCodeAndNumberedItemsDrawNoBoxToHit() throws {
        let text = "```\n- [ ] in code\n```\n\n1. [ ] numbered"
        let (c, window) = makeEditor(text)
        defer { window.close() }
        let g = try geometry(c, text)
        XCTAssertNil(g.box("- [ ] in code"), "code is code")
        XCTAssertNil(g.box("1. [ ] numbered"), "a numbered task keeps its [ ] as text")
        for s in ["- [ ] in code", "1. [ ] numbered"] {
            let line = g.fragment(g.ns.range(of: s).location)
            for x in stride(from: CGFloat(-10), to: 40, by: 4) {
                XCTAssertNil(c.taskBox(atContainerPoint: CGPoint(x: x, y: line.midY)), "\(s) at \(x)")
            }
        }
        c.selection = NSRange(location: g.ns.range(of: "in code").location, length: 0)
        XCTAssertNil(c.taskOnCaretLine(), "never toggled in code")
        XCTAssertFalse(c.toggleTask(try XCTUnwrap(TaskCheck.box(onLineAt: g.ns.range(of: "in code").location, in: g.ns))))
        XCTAssertEqual(c.text, text)
        c.selection = NSRange(location: g.ns.range(of: "numbered").location, length: 0)
        XCTAssertEqual(c.taskOnCaretLine()?.actionName, "Check Item", "VoiceOver can still check a numbered task")
    }

    func testAClickChecksAndUnchecksAsOneUndoStepAndTheCaretStays() throws {
        let text = "Groceries\n\n- [ ] milk\n- [X] eggs\n\nAfter the list."
        let (c, window) = makeEditor(text)
        defer { window.close() }
        let tv = try XCTUnwrap(c.textView)
        let g = try geometry(c, text)
        let caret = NSRange(location: g.ns.range(of: "the list").location + 3, length: 0)
        c.selection = caret
        let milkBox = try XCTUnwrap(g.box("- [ ] milk"))
        let center = CGPoint(x: milkBox.midX, y: milkBox.midY)
        XCTAssertTrue(c.toggleTask(atContainerPoint: center))
        XCTAssertEqual(c.text, "Groceries\n\n- [x] milk\n- [X] eggs\n\nAfter the list.")
        XCTAssertEqual(c.selection, caret, "the caret does not move")
        XCTAssertEqual(tv.undoManager?.undoActionName, "Check Item")
        tv.undoManager?.undo()
        XCTAssertEqual(c.text, text, "one undo step")
        XCTAssertEqual(tv.undoManager?.canUndo, false)
        XCTAssertEqual(tv.undoManager?.redoActionName, "Check Item")
        tv.undoManager?.redo()
        XCTAssertEqual(c.text, "Groceries\n\n- [x] milk\n- [X] eggs\n\nAfter the list.", "one redo step")

        c.selection = caret // undo / redo put the caret at the change
        let eggsBox = try XCTUnwrap(g.box("- [X] eggs"))
        XCTAssertTrue(c.toggleTask(atContainerPoint: CGPoint(x: eggsBox.midX, y: eggsBox.midY)))
        XCTAssertEqual(c.text, "Groceries\n\n- [x] milk\n- [ ] eggs\n\nAfter the list.", "an uppercase X unchecks")
        XCTAssertEqual(tv.undoManager?.undoActionName, "Uncheck Item")
        XCTAssertEqual(c.selection, caret)
        XCTAssertFalse(c.toggleTask(atContainerPoint: CGPoint(x: 300, y: milkBox.midY)), "off the box nothing changes")

        c.isEditable = false
        XCTAssertNil(c.taskBox(atContainerPoint: center), "a read-only note is not edited")
        XCTAssertFalse(c.toggleTask(atContainerPoint: center))
    }

    func testTheTextAroundTheBoxDoesNotMove() throws {
        let text = "- [ ] milk\n- [ ] eggs"
        let (c, window) = makeEditor(text)
        defer { window.close() }
        let g = try geometry(c, text)
        let before = (g.textX("- [ ] eggs", word: "eggs"), g.fragment(g.ns.range(of: "eggs").location))
        let box = try XCTUnwrap(g.box("- [ ] milk"))
        XCTAssertTrue(c.toggleTask(atContainerPoint: CGPoint(x: box.midX, y: box.midY)))
        let after = Geometry(lm: g.lm, ns: c.text as NSString)
        // The hidden prefix is set in a 0.01 pt font: “x” is 0.002 pt wider than “ ” there, far below a pixel.
        XCTAssertEqual(after.textX("- [x] milk", word: "milk"), g.textX("- [ ] eggs", word: "eggs"), accuracy: 0.01, "no reflow")
        XCTAssertEqual(after.textX("- [ ] eggs", word: "eggs"), before.0)
        XCTAssertEqual(after.fragment(after.ns.range(of: "eggs").location), before.1)
        XCTAssertEqual(after.box("- [x] milk"), box, "the box stays put; only its drawing changes")
    }

    func testAMacClickOnTheBoxTogglesBeforeAnySelection() throws {
        let text = "- [ ] milk\n\nEnd"
        let (c, window) = makeEditor(text)
        defer { window.close() }
        let tv = try XCTUnwrap(c.textView as? EditorTextView)
        let g = try geometry(c, text)
        let caret = NSRange(location: (text as NSString).length, length: 0)
        c.selection = caret
        let box = try XCTUnwrap(g.box("- [ ] milk"))
        func click(_ p: CGPoint) throws {
            let inView = CGPoint(x: p.x + tv.textContainerOrigin.x, y: p.y + tv.textContainerOrigin.y)
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: tv.convert(inView, to: nil), modifierFlags: [],
                                                 timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                 eventNumber: 0, clickCount: 1, pressure: 1))
            }
            // The test window's own queue (in process, offscreen): if the click ever fell through to
            // NSTextView's selection tracking, that loop ends on this mouse-up instead of waiting forever.
            window.postEvent(try event(.leftMouseUp), atStart: false)
            tv.mouseDown(with: try event(.leftMouseDown))
        }
        try click(CGPoint(x: box.midX, y: box.midY))
        XCTAssertEqual(c.text, "- [x] milk\n\nEnd")
        XCTAssertEqual(c.selection, caret, "no selection began")
        XCTAssertTrue(tv.isPointingAtTaskBox(CGPoint(x: box.midX, y: box.midY)), "the arrow cursor there")
        XCTAssertFalse(tv.isPointingAtTaskBox(CGPoint(x: box.maxX + 40, y: box.midY)))
    }

    // MARK: Seeing it

    /// `apple/build/snapshots/task-check-{before,after}[-dark].png`: a checklist before and after a
    /// click on its second box (the text must not move; only that box fills).
    func testSnapshotBeforeAndAfterAClick() throws {
        let text = "# Errands\n\n- [ ] Pick up the dry cleaning before six\n- [ ] Call the plumber about the kitchen sink, which still drips at night\n  - [ ] Ask about the shutoff valve\n- [x] Return the library books\n\nNotes after the list."
        for dark in [false, true] {
            let suffix = dark ? "-dark" : ""
            let before = try XCTUnwrap(EditorSnapshotTests.render(text, dark: dark, size: NSSize(width: 700, height: 420)))
            var clicked = ""
            let after = try XCTUnwrap(EditorSnapshotTests.render(text, dark: dark, size: NSSize(width: 700, height: 420)) { c in
                guard let tv = c.textView, let lm = c.markdownLayout, let tc = tv.textContainer else { return }
                lm.ensureLayout(for: tc)
                guard let box = lm.taskBoxRect(onLineAt: (text as NSString).range(of: "- [ ] Call").location) else { return }
                c.toggleTask(atContainerPoint: CGPoint(x: box.midX, y: box.midY))
                clicked = c.text
            })
            XCTAssertTrue(clicked.contains("- [x] Call the plumber"), clicked)
            XCTAssertNotEqual(before, after, "the box filled")
            print("snapshot:", try EditorSnapshotTests.write(before, name: "task-check-before\(suffix)").path)
            print("snapshot:", try EditorSnapshotTests.write(after, name: "task-check-after\(suffix)").path)
        }
    }

    // MARK: VoiceOver

    func testVoiceOverChecksTheCaretsItem() throws {
        let text = "Plain\n- [ ] milk"
        let (c, window) = makeEditor(text)
        defer { window.close() }
        let tv = try XCTUnwrap(c.textView)
        c.selection = NSRange(location: 2, length: 0)
        XCTAssertFalse((tv.accessibilityCustomActions() ?? []).contains { $0.name.hasSuffix("Item") }, "off a task")
        c.selection = NSRange(location: (text as NSString).range(of: "milk").location, length: 0)
        let action = try XCTUnwrap(tv.accessibilityCustomActions()?.first { $0.name == "Check Item" })
        XCTAssertTrue(action.handler?() ?? false)
        XCTAssertEqual(c.text, "Plain\n- [x] milk")
        XCTAssertNotNil(tv.accessibilityCustomActions()?.first { $0.name == "Uncheck Item" })
    }
}
