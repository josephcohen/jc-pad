import AppKit
import XCTest

/// The Mac margin overlay (`MarginOverlay.swift`) in a real editor in an offscreen window:
/// boxes level with their paragraphs' first lines, no effect on the text's layout, hidden when
/// there is no room, in Focus or when turned off, and a click reports its paragraph.
@MainActor
final class MarginOverlayTests: XCTestCase {
    typealias Fixture = MarginParagraphsTests

    @MainActor
    final class Stage {
        let controller: EditorController
        let window: NSWindow
        let scroll: NSScrollView
        init(controller: EditorController, window: NSWindow, scroll: NSScrollView) {
            self.controller = controller
            self.window = window
            self.scroll = scroll
        }
        var textView: NSTextView { controller.textView! }
        var overlay: MarginOverlayView { controller.marginOverlay! }
        var usedRect: NSRect {
            let tv = textView
            tv.layoutManager!.ensureLayout(for: tv.textContainer!)
            return tv.layoutManager!.usedRect(for: tv.textContainer!)
        }
        func layout() {
            let tv = textView
            tv.layoutManager!.ensureLayout(for: tv.textContainer!)
            scroll.layoutSubtreeIfNeeded()
            controller.layoutMarginNotes()
        }
        func box(_ id: String) -> MarginBoxView? { overlay.boxes[id] }
        func close() { window.close() }
    }

    /// The editor stack in a borderless offscreen window (never shown, nothing on the desktop).
    static func stage(_ text: String, controller: EditorController? = nil, width: CGFloat = 1200,
                      height: CGFloat = 900, dark: Bool = false) -> Stage {
        let controller = controller ?? EditorController()
        let scroll = controller.makeScrollView()
        // These geometry fixtures specify the text viewport's width, independent of the Mac's
        // Show scroll bars preference (legacy scrollers otherwise consume 17 points).
        scroll.scrollerStyle = .overlay
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.isReleasedWhenClosed = false
        scroll.frame = NSRect(x: 0, y: 0, width: width, height: height)
        window.contentView = scroll
        controller.load(text, editable: true)
        let stage = Stage(controller: controller, window: window, scroll: scroll)
        stage.layout()
        return stage
    }

    /// One note per paragraph of `text`, with `comments` in order.
    static func notes(_ text: String, _ comments: [String], path: String = Fixture.path) -> [MarginNote] {
        zip(MarginParagraphs.split(text, path: path), comments).map { MarginNote(id: $0.id, range: $0.range, comment: $1) }
    }

    static let comments = ["You walk the long way when something is on your mind.",
                           "This question came up twice last month.",
                           "Tiredness keeps appearing next to money."]

    private func assertAligned(_ stage: Stage, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertFalse(stage.overlay.isHidden, file: file, line: line)
        for note in stage.controller.marginNotes {
            let box = try XCTUnwrap(stage.box(note.id), "a box for \(note.comment)", file: file, line: line)
            let first = try XCTUnwrap(stage.controller.firstLineRect(of: note.range), file: file, line: line)
            XCTAssertEqual(box.frame.minY, first.minY, accuracy: 0.5, "\(note.comment)", file: file, line: line)
            XCTAssertEqual(box.comment, note.comment, file: file, line: line)
        }
    }

    func testBoxesSitLevelWithTheirParagraphsAndNeverMoveTheText() throws {
        let stage = Self.stage(Fixture.note)
        defer { stage.close() }
        let tv = stage.textView
        // The margin turned on (the column makes room once); then the notes arrive.
        stage.controller.setMarginNotes([], visible: true)
        stage.layout()
        let before = stage.usedRect
        let inset = tv.textContainerInset
        let origin = tv.textContainerOrigin
        let typing = tv.typingAttributes as NSDictionary
        let notes = Self.notes(Fixture.note, Self.comments)
        XCTAssertEqual(notes.count, 3)

        stage.controller.setMarginNotes(notes, visible: true)
        stage.layout()

        XCTAssertTrue(stage.overlay.superview === tv, "The overlay scrolls with the document")
        XCTAssertEqual(stage.overlay.boxes.count, 3)
        try assertAligned(stage)
        XCTAssertEqual(stage.usedRect, before, "Margin notes never reflow the text")
        XCTAssertEqual(tv.textContainerInset, inset)
        XCTAssertEqual(tv.textContainerOrigin, origin)
        XCTAssertEqual(tv.typingAttributes as NSDictionary, typing)
        let theme = Theme.standard
        for box in stage.overlay.boxes.values {
            XCTAssertEqual(box.frame.minX, origin.x + tv.textContainer!.size.width + theme.marginNoteGap, accuracy: 0.01)
            XCTAssertGreaterThan(box.frame.minX, origin.x + before.maxX, "Beside the text, never over it")
            XCTAssertEqual(box.frame.width, theme.marginNoteWidth)
            XCTAssertLessThanOrEqual(box.frame.maxX, tv.frame.width - theme.marginNoteGap)
            XCTAssertEqual(box.alphaValue, theme.marginNoteRestOpacity, accuracy: 0.01, "Half opacity at rest")
        }
    }

    func testTypingKeepsEachBoxOnItsParagraph() throws {
        let stage = Self.stage(Fixture.note)
        defer { stage.close() }
        stage.controller.setMarginNotes(Self.notes(Fixture.note, Self.comments), visible: true)
        stage.layout()
        let tv = stage.textView

        // A new paragraph typed above everything pushes every paragraph (and box) down.
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        tv.insertText("A new first line.\n\n", replacementRange: NSRange(location: NSNotFound, length: 0))
        // A character typed inside the second paragraph stretches its range.
        let second = (tv.string as NSString).range(of: "same question")
        tv.setSelectedRange(NSRange(location: second.location, length: 0))
        tv.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        stage.layout()

        let ns = tv.string as NSString
        let texts = stage.controller.marginNotes.map { ns.substring(with: $0.range) }
        XCTAssertEqual(texts, [Fixture.first, Fixture.second.replacingOccurrences(of: "same question", with: "xsame question"), Fixture.third])
        try assertAligned(stage)
    }

    func testNoRoomFocusOrOffHidesTheBoxes() throws {
        let stage = Self.stage(Fixture.note, width: 640)
        defer { stage.close() }
        let notes = Self.notes(Fixture.note, Self.comments)
        stage.controller.setMarginNotes(notes, visible: true)
        stage.layout()
        XCTAssertTrue(stage.overlay.isHidden, "640 wide: no room right of the column")

        // Wider: the frame change brings them back.
        stage.window.setContentSize(NSSize(width: 1200, height: 900))
        stage.scroll.frame = NSRect(x: 0, y: 0, width: 1200, height: 900)
        stage.layout()
        try assertAligned(stage)

        stage.controller.setMarginNotes(notes, visible: false)
        stage.layout()
        XCTAssertTrue(stage.overlay.isHidden, "Turned off")
        XCTAssertNil(stage.overlay.hitTest(NSPoint(x: stage.box(notes[0].id)!.frame.midX, y: stage.box(notes[0].id)!.frame.midY)))

        stage.controller.setMarginNotes(notes, visible: true)
        stage.layout()
        XCTAssertFalse(stage.overlay.isHidden)

        stage.controller.load("A different note with no comments at all, long enough to be a paragraph of its own.", editable: true)
        stage.layout()
        XCTAssertTrue(stage.controller.marginNotes.isEmpty, "A new note never shows the old one's notes")
        XCTAssertTrue(stage.overlay.isHidden)
        XCTAssertTrue(stage.overlay.boxes.isEmpty)
    }

    func testFocusAndTheToggleHideThemInTheApp() async throws {
        let defaults = UserDefaults.standard
        let savedFocus = defaults.object(forKey: AppModel.focusKey)
        let savedMargins = defaults.object(forKey: AppModel.marginsVisibleKey)
        defer {
            defaults.set(savedFocus, forKey: AppModel.focusKey)
            defaults.set(savedMargins, forKey: AppModel.marginsVisibleKey)
        }
        defaults.set(false, forKey: AppModel.focusKey)
        defaults.removeObject(forKey: AppModel.marginsVisibleKey)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-margins-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Work"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(Fixture.note.utf8).write(to: root.appendingPathComponent(Fixture.path))
        try Data("# Other\n\nSynthetic.".utf8).write(to: root.appendingPathComponent("Work/other.md"))
        // Library AI on (margin notes are its comments), with no key: nothing is requested.
        try FileManager.default.createDirectory(at: root.appendingPathComponent("support"), withIntermediateDirectories: true)
        try Data(#"{"enabled":true}"#.utf8).write(to: root.appendingPathComponent("support/settings.json"))
        let ai = LibraryAIController(requestProvider: { nil }, location: { $0.appendingPathComponent("support/index.json") })
        defer { ai.cancel() }
        let granola = GranolaController(clientProvider: { nil }, ledgerURL: root.appendingPathComponent("support/granola.json"))
        let model = AppModel(lock: AppLock(enabled: false), granola: granola,
                             connectionURL: { $0.appendingPathComponent("support/connections.json") }, libraryAI: ai)
        XCTAssertTrue(model.marginsVisible, "On by default")
        let stage = Self.stage("", controller: model.editor)
        defer { stage.close() }
        await model.openLibrary(root, persist: false)
        for _ in 0..<100 where model.snapshot.sheets.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        model.selectedSheet = Fixture.path
        XCTAssertEqual(model.editor.text, Fixture.note)

        let notes = Self.notes(Fixture.note, Self.comments)
        model.showMarginNotes(notes, for: "Work/other.md")
        XCTAssertTrue(model.marginNotes.isEmpty, "Notes for another note are ignored")
        model.showMarginNotes(notes, for: Fixture.path)
        stage.layout()
        try assertAligned(stage)

        model.isFocus = true
        stage.layout()
        XCTAssertTrue(stage.overlay.isHidden, "Focus hides margin notes")
        model.isFocus = false
        stage.layout()
        XCTAssertFalse(stage.overlay.isHidden)

        model.toggleMarginNotes()
        XCTAssertFalse(model.marginsVisible)
        XCTAssertEqual(defaults.object(forKey: AppModel.marginsVisibleKey) as? Bool, false)
        stage.layout()
        XCTAssertTrue(stage.overlay.isHidden, "⌃⌘M hides them")
        model.toggleMarginNotes()
        stage.layout()
        XCTAssertFalse(stage.overlay.isHidden)

        model.selectedSheet = "Work/other.md"
        stage.layout()
        XCTAssertTrue(model.marginNotes.isEmpty, "Opening another note drops the old note's comments")
        XCTAssertTrue(stage.overlay.isHidden)
    }

    // MARK: The column makes room

    func testColumnLeftCentresColumnAndMarginTogetherWhenTheyFit() {
        let theme = Theme.standard
        XCTAssertEqual(theme.marginNoteWidth, 180)
        XCTAssertEqual(theme.marginNoteMinWidth, 140)
        XCTAssertEqual(theme.marginPaneMinimum, 520 + 180 + 32 + 80)
        XCTAssertEqual(theme.editorColumnLeft(paneWidth: 900, margins: true), 92)
        XCTAssertEqual(theme.editorColumnLeft(paneWidth: 1000, margins: true), 142)
        XCTAssertEqual(theme.editorColumnLeft(paneWidth: 812, margins: true), 48)
        XCTAssertEqual(theme.editorColumnLeft(paneWidth: 811, margins: true), theme.editorPadXCompact, "Squeezed: the column at the compact pad")
        XCTAssertEqual(theme.editorColumnLeft(paneWidth: 740, margins: true), theme.editorPadXCompact, "A 1000 pt window with the drawer open")
        XCTAssertEqual(theme.editorColumnLeft(paneWidth: 731, margins: true), theme.editorColumnInset(paneWidth: 731), "Too narrow: centred")
        XCTAssertEqual(theme.editorColumnLeft(paneWidth: 1000, margins: false), theme.editorColumnInset(paneWidth: 1000))
        XCTAssertEqual(theme.editorColumnLeft(paneWidth: 901, margins: true), 92.5, "Half points")
        // Centred together: the room left of the column equals the room right of the box.
        let left = theme.editorColumnLeft(paneWidth: 1000, margins: true)
        XCTAssertEqual(1000 - (left + 520 + theme.marginNoteGap + theme.marginNoteWidth), left)
    }

    func testAt900ThePaneShowsTheMarginAndNotesNeverMoveTheText() throws {
        let stage = Self.stage(Fixture.note, width: 900)
        defer { stage.close() }
        let tv = stage.textView
        let theme = Theme.standard
        let centred = tv.textContainerOrigin
        XCTAssertEqual(centred.x, theme.editorColumnInset(paneWidth: 900), "Margins off: centred as before")
        let off = stage.usedRect

        stage.controller.setMarginNotes([], visible: true)
        stage.layout()
        XCTAssertEqual(tv.textContainerOrigin.x, 92, "Margins on: column and margin centred together")
        XCTAssertEqual(tv.textContainerOrigin.y, centred.y)
        XCTAssertEqual(tv.textContainer!.size.width, 520, "The measure is unchanged")
        XCTAssertEqual(stage.usedRect, off, "The lines never rewrap")
        let on = tv.textContainerOrigin

        let notes = Self.notes(Fixture.note, Self.comments)
        stage.controller.setMarginNotes(notes, visible: true)
        stage.layout()
        try assertAligned(stage)
        XCTAssertEqual(tv.textContainerOrigin, on, "Notes arriving never move the text")
        XCTAssertEqual(stage.usedRect.width, off.width)
        for box in stage.overlay.boxes.values {
            XCTAssertEqual(box.frame.minX, 92 + 520 + theme.marginNoteGap, accuracy: 0.01)
            XCTAssertEqual(box.frame.width, theme.marginNoteWidth)
            XCTAssertLessThanOrEqual(box.frame.maxX, 900 - theme.marginNoteGap)
        }

        stage.controller.setMarginNotes(notes, visible: false)
        stage.layout()
        XCTAssertEqual(tv.textContainerOrigin, centred, "Off again: centred")
        XCTAssertTrue(stage.overlay.isHidden)
    }

    func testANarrowPaneKeepsTheColumnCentredAndHidesTheMargin() {
        let stage = Self.stage(Fixture.note, width: 700)
        defer { stage.close() }
        stage.controller.setMarginNotes(Self.notes(Fixture.note, Self.comments), visible: true)
        stage.layout()
        XCTAssertEqual(stage.textView.textContainerOrigin.x, Theme.standard.editorColumnInset(paneWidth: 700))
        XCTAssertTrue(stage.overlay.isHidden)
    }

    func testASqueezedPanePutsTheColumnAtTheCompactPadAndShowsTheMargin() {
        let theme = Theme.standard
        let stage = Self.stage(Fixture.note, width: 740)
        defer { stage.close() }
        stage.controller.setMarginNotes(Self.notes(Fixture.note, Self.comments), visible: true)
        stage.layout()
        XCTAssertEqual(stage.textView.textContainerOrigin.x, theme.editorPadXCompact)
        XCTAssertFalse(stage.overlay.isHidden, "740 wide: the margin fits beside a column at the compact pad")
        for box in stage.overlay.boxes.values {
            XCTAssertGreaterThanOrEqual(box.frame.width, theme.marginNoteMinWidth)
            XCTAssertLessThanOrEqual(box.frame.maxX, 740 - theme.marginNoteGap)
            XCTAssertGreaterThanOrEqual(box.frame.minX, theme.editorPadXCompact + theme.editorMeasure)
        }
    }

    func testTogglingKeepsTheCaretAndTheFirstVisibleLine() throws {
        let long = (1...80).map { "Paragraph \($0). " + Fixture.first }.joined(separator: "\n\n")
        let stage = Self.stage(long, width: 1000, height: 500)
        defer { stage.close() }
        let tv = stage.textView
        let target = (long as NSString).range(of: "Paragraph 40.")
        tv.setSelectedRange(NSRange(location: target.location + 3, length: 0))
        tv.scrollRangeToVisible(target)
        stage.layout()
        let anchor = try XCTUnwrap(stage.controller.viewportAnchor())
        let selection = tv.selectedRange()
        XCTAssertGreaterThan(anchor.index, 0)

        stage.controller.setMarginNotes([], visible: true)
        stage.layout()
        // A long note shows a scroller, so the text view is a little narrower than the pane.
        XCTAssertEqual(tv.textContainerOrigin.x, Theme.standard.editorColumnLeft(paneWidth: tv.frame.width, margins: true))
        XCTAssertLessThan(tv.textContainerOrigin.x, Theme.standard.editorColumnInset(paneWidth: tv.frame.width), "The column moved")
        let after = try XCTUnwrap(stage.controller.viewportAnchor())
        XCTAssertEqual(after.index, anchor.index)
        XCTAssertEqual(after.offset, anchor.offset, accuracy: 0.5)
        XCTAssertEqual(tv.selectedRange(), selection)
    }

    func testAClickReportsItsParagraphAndComment() throws {
        let stage = Self.stage(Fixture.note)
        defer { stage.close() }
        let notes = Self.notes(Fixture.note, Self.comments)
        var opened: [MarginConversation] = []
        stage.controller.onOpenConversation = { opened.append($0) }
        stage.controller.setMarginNotes(notes, visible: true)
        stage.layout()

        let box = try XCTUnwrap(stage.box(notes[1].id))
        XCTAssertTrue(stage.overlay.hitTest(NSPoint(x: box.frame.midX, y: box.frame.midY)) === box, "A box takes its clicks")
        let text = try XCTUnwrap(stage.controller.firstLineRect(of: notes[1].range))
        XCTAssertNil(stage.overlay.hitTest(NSPoint(x: text.midX, y: text.midY)), "The text keeps its clicks")
        XCTAssertNil(stage.overlay.hitTest(NSPoint(x: box.frame.midX, y: box.frame.maxY + 300)), "So does the empty margin")

        XCTAssertTrue(box.accessibilityPerformPress())
        XCTAssertEqual(opened.count, 1)
        XCTAssertEqual(opened.first?.paragraphID, notes[1].id)
        XCTAssertEqual(opened.first?.paragraph, Fixture.second)
        XCTAssertEqual(opened.first?.range, notes[1].range)
        XCTAssertEqual(opened.first?.comment, Self.comments[1])
        XCTAssertEqual(box.accessibilityRole(), .button)
        XCTAssertEqual(box.accessibilityLabel(), Self.comments[1])
    }

    func testHoverShowsFullOpacity() throws {
        let stage = Self.stage(Fixture.note)
        defer { stage.close() }
        let notes = Self.notes(Fixture.note, Self.comments)
        stage.controller.setMarginNotes(notes, visible: true)
        stage.layout()
        let box = try XCTUnwrap(stage.box(notes[0].id))
        XCTAssertEqual(box.alphaValue, Theme.standard.marginNoteRestOpacity, accuracy: 0.01)
        box.setHovering(true)
        RunLoop.current.run(until: Date().addingTimeInterval(Theme.standard.marginNoteFade + 0.1))
        XCTAssertEqual(box.alphaValue, 1, accuracy: 0.01)
        box.setHovering(false)
        RunLoop.current.run(until: Date().addingTimeInterval(Theme.standard.marginNoteFade + 0.1))
        XCTAssertEqual(box.alphaValue, Theme.standard.marginNoteRestOpacity, accuracy: 0.01)
        XCTAssertEqual(Theme.standard.marginNoteRestAlpha(increaseContrast: true), 1, "Increase Contrast: full opacity at rest")
    }
}
