import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// Claude's margin notes on iOS (2026-11-12, Eddie chose "the Mac's margin column where the pane is
/// wide enough"): the phone asks for them itself, with the Mac's rules, only while they can be
/// seen. Real `ContentView` in the host's scene, a temp library, Library AI on with a stub
/// transport (no network).
@MainActor
final class PhoneMarginNotesTests: XCTestCase {
    private func settle(_ seconds: Double = 0.3) async throws { try await Task.sleep(for: .seconds(seconds)) }

    /// The outer display (and any iPhone): too narrow for the column, so nothing is asked until
    /// the Claude sheet opens on Margin Notes; then the list fills from the same data.
    func testTheClaudeSheetAsksForTheOpenNotesNotesAtAnyWidth() async throws {
        let shell = try await MarginShell(size: MarginShell.outer, sizeClass: .compact)
        defer { shell.close() }
        shell.model.phoneShowDetail()
        try await settle(1)
        XCTAssertFalse(shell.model.editor.marginRoom, "466 pt: no room for the column")
        try await settle(0.8)
        XCTAssertEqual(shell.claude.requests, 0, "Nothing is asked while the notes can't be seen")
        XCTAssertTrue(shell.model.margins.visibleComments(MarginShell.path).isEmpty)

        shell.model.notePanelTab = .margins
        shell.model.showNotePanelSheet = true
        try await shell.waitForComments()
        XCTAssertEqual(shell.claude.requests, 1, "Asked once the list shows")
        XCTAssertEqual(shell.model.margins.visibleComments(MarginShell.path).map(\.text), MarginStub.comments)

        shell.model.showNotePanelSheet = false
        try await settle(0.6)
        shell.model.showNotePanelSheet = true
        try await settle(0.8)
        XCTAssertEqual(shell.claude.requests, 1, "Fresh: the sheet opening again asks nothing")
        shell.model.showNotePanelSheet = false
        try await settle(0.6)
    }

    // MARK: The column

    /// The unfolded Duo in landscape with the note alone: the column and the margin centred
    /// together exactly as the Mac's at this pane width, each box level with its paragraph's first
    /// line (the second pushed below the first), the text column's width and lines unchanged.
    func testInTheDuosLandscapeTheColumnShowsBesideItsParagraphs() async throws {
        let shell = try await MarginShell(size: MarginShell.landscape, sizeClass: .regular)
        defer { shell.close() }
        shell.model.setDrawer(open: false)
        try await settle(1.2)
        let tv = try XCTUnwrap(shell.textView)
        let theme = Theme.standard
        let pane = tv.bounds.width
        print("margin-notes: 951x669 window, safe area \(shell.window.safeAreaInsets), note pane \(pane) pt, threshold \(theme.marginPaneSqueezed) pt")
        XCTAssertTrue(theme.marginColumnFits(paneWidth: pane), "the note pane (\(pane) pt) holds the column")
        XCTAssertTrue(shell.model.editor.marginRoom)
        try await shell.waitForComments()
        XCTAssertEqual(shell.claude.requests, 1)
        try await settle(0.3)
        try shell.assertColumn(paneWidth: pane, boxes: 3)
        try shell.attach(self, name: "margins-duo-landscape")
        // Saved: a later launch reads them from the device's cache with no request.
        XCTAssertNotNil(shell.model.libraryAI.marginsDirectory.flatMap {
            MarginNotesState.load(MarginNotesState.url(for: MarginShell.path, in: $0), path: MarginShell.path)
        })
    }

    /// The Duo's inner display in portrait (669 pt) and the outer display (466 pt): too narrow, so
    /// the column stays centred, no box shows and nothing is asked.
    func testPortraitAndTheOuterDisplayNeverShowTheColumn() async throws {
        for (size, sizeClass) in [(MarginShell.portrait, UIUserInterfaceSizeClass.regular), (MarginShell.outer, .compact)] {
            let shell = try await MarginShell(size: size, sizeClass: sizeClass)
            defer { shell.close() }
            if sizeClass == .compact { shell.model.phoneShowDetail() } else { shell.model.setDrawer(open: false) }
            try await settle(1.5)
            let tv = try XCTUnwrap(shell.textView)
            let tag = "\(Int(size.width))x\(Int(size.height))"
            XCTAssertFalse(shell.model.editor.marginRoom, tag)
            XCTAssertEqual(tv.textContainerInset.left, Theme.standard.editorColumnInset(paneWidth: tv.bounds.width), "\(tag): centred")
            XCTAssertEqual(tv.textContainerInset.left, tv.textContainerInset.right, "\(tag): centred")
            XCTAssertTrue(tv.marginOverlay.isHidden, tag)
            XCTAssertEqual(shell.claude.requests, 0, "\(tag): nothing asked")
            try shell.attach(self, name: "margins-\(tag)")
        }
    }

    /// Showing the sidebar beside the note narrows the pane below the threshold: the boxes go and
    /// the text column centres again; hiding it brings both back. The text keeps its lines, the
    /// caret, the text at the top of the screen and the keyboard throughout.
    func testShowingTheSidebarHidesTheColumnAndKeepsTheCaretScrollAndKeyboard() async throws {
        let shell = try await MarginShell(size: MarginShell.landscape, sizeClass: .regular)
        defer { shell.close() }
        shell.model.openProjectSidebarNote(MarginShell.path)   // sidebar | note: the sidebar sits beside it
        shell.model.setDrawer(open: false)
        try await settle(1.2)
        try await shell.waitForComments()
        try await settle(0.3)
        let tv = try XCTUnwrap(shell.textView)
        let wide = tv.bounds.width
        try shell.assertColumn(paneWidth: wide, boxes: 3)
        let shifted = tv.textContainerInset.left
        tv.becomeFirstResponder()
        try await settle(0.6)
        let length = (MarginShell.note as NSString).length
        tv.layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: length))
        tv.selectedRange = NSRange(location: length * 3 / 4, length: 0)
        tv.contentOffset.y = max(0, tv.contentSize.height - tv.bounds.height) * 0.6
        try await settle(0.4)
        let selection = tv.selectedRange
        let before = shell.model.editor.place(of: tv)
        let usedWidth = tv.layoutManager.usedRect(for: tv.textContainer).width
        XCTAssertTrue(tv.isFirstResponder)

        shell.model.setDrawer(open: true)
        try await settle(1.5)
        let narrow = try XCTUnwrap(shell.textView)
        print("margin-notes: sidebar shown beside the note, pane \(narrow.bounds.width) pt (was \(wide))")
        if Theme.standard.marginColumnFits(paneWidth: narrow.bounds.width) {
            throw XCTSkip("the sidebar slid over the note here (pane \(narrow.bounds.width) pt): nothing crosses the threshold")
        }
        XCTAssertFalse(shell.model.editor.marginRoom)
        XCTAssertTrue(narrow.marginOverlay.isHidden, "no room: the boxes go")
        XCTAssertEqual(narrow.textContainerInset.left, Theme.standard.editorColumnInset(paneWidth: narrow.bounds.width), "the column centres again")
        try shell.attach(self, name: "margins-duo-landscape-sidebar")
        XCTAssertEqual(narrow.selectedRange, selection, "the caret")
        XCTAssertTrue(narrow.isFirstResponder, "the keyboard")
        XCTAssertEqual(narrow.layoutManager.usedRect(for: narrow.textContainer).width, usedWidth, accuracy: 0.5, "no rewrap")
        let during = shell.model.editor.place(of: narrow)
        XCTAssertLessThan(abs(during.topCharacter - before.topCharacter), 200, "the same text at the top")

        shell.model.setDrawer(open: false)
        try await settle(1.5)
        let again = try XCTUnwrap(shell.textView)
        XCTAssertEqual(again.textContainerInset.left, shifted, "the column moves back for the margin")
        try shell.assertColumn(paneWidth: again.bounds.width, boxes: 3)
        XCTAssertEqual(again.selectedRange, selection, "the caret")
        XCTAssertTrue(again.isFirstResponder, "the keyboard")
        let after = shell.model.editor.place(of: again)
        XCTAssertLessThan(abs(after.topCharacter - before.topCharacter), 200, "the same text at the top")
        XCTAssertEqual(shell.claude.requests, 1, "fresh: crossing back asks nothing")
    }

    /// Rotating the Duo (landscape to portrait and back) crosses the threshold the same way.
    func testRotatingCrossesTheThreshold() async throws {
        let shell = try await MarginShell(size: MarginShell.landscape, sizeClass: .regular)
        defer { shell.close() }
        shell.model.setDrawer(open: false)
        try await settle(1.2)
        try await shell.waitForComments()
        try await settle(0.3)
        try shell.assertColumn(paneWidth: try XCTUnwrap(shell.textView).bounds.width, boxes: 3)
        shell.resize(MarginShell.portrait, .regular)
        try await settle(1.2)
        let portrait = try XCTUnwrap(shell.textView)
        XCTAssertTrue(portrait.marginOverlay.isHidden)
        XCTAssertEqual(portrait.textContainerInset.left, portrait.textContainerInset.right, "centred")
        shell.resize(MarginShell.landscape, .regular)
        try await settle(1.2)
        try shell.assertColumn(paneWidth: try XCTUnwrap(shell.textView).bounds.width, boxes: 3)
    }

    /// Touch instead of hover: a box rests at half opacity; a tap brings it up with Reply and Hide
    /// (44 pt targets, VoiceOver names); a tap elsewhere puts it back; Hide removes the note for
    /// good; Reply opens its conversation in the Claude sheet.
    func testATapRevealsReplyAndHideAndHideRemovesTheNote() async throws {
        let shell = try await MarginShell(size: MarginShell.landscape, sizeClass: .regular)
        defer { shell.close() }
        shell.model.setDrawer(open: false)
        try await settle(1.2)
        try await shell.waitForComments()
        try await settle(0.3)
        let tv = try XCTUnwrap(shell.textView)
        let theme = Theme.standard
        let notes = shell.model.editor.marginNotes
        XCTAssertEqual(notes.count, 3)
        let first = try XCTUnwrap(tv.marginOverlay.boxes[notes[0].id])
        let second = try XCTUnwrap(tv.marginOverlay.boxes[notes[1].id])
        XCTAssertEqual(first.alpha, theme.marginNoteRestAlpha(increaseContrast: UIAccessibility.isDarkerSystemColorsEnabled), accuracy: 0.01, "at rest")
        XCTAssertTrue(first.replyButton.isHidden && first.hideButton.isHidden, "actions hidden at rest")
        XCTAssertEqual(first.accessibilityLabel, ClaudeText.displayQuotes(MarginStub.comments[0]))
        XCTAssertTrue(first.accessibilityTraits.contains(.button))
        XCTAssertEqual(first.accessibilityCustomActions?.map(\.name), ["Reply", "Hide Comment"])
        let restHeight = first.frame.height
        XCTAssertTrue(first.point(inside: CGPoint(x: 10, y: restHeight / 2 - theme.marginNoteTouchTarget / 2 + 1), with: nil)
                      || restHeight >= theme.marginNoteTouchTarget, "a 44 pt target")

        first.sendActions(for: .touchUpInside)   // the tap
        try await settle(0.4)
        XCTAssertEqual(shell.model.editor.activeMarginNote, notes[0].id)
        XCTAssertEqual(first.alpha, 1, accuracy: 0.01, "full opacity")
        XCTAssertFalse(first.replyButton.isHidden || first.hideButton.isHidden, "Reply and Hide")
        XCTAssertGreaterThanOrEqual(first.replyButton.frame.height, theme.marginNoteTouchTarget)
        XCTAssertGreaterThanOrEqual(first.hideButton.frame.height, theme.marginNoteTouchTarget)
        XCTAssertGreaterThanOrEqual(first.hideButton.frame.width, theme.marginNoteTouchTarget)
        XCTAssertFalse(first.isAccessibilityElement, "up: VoiceOver reaches its comment and buttons")
        XCTAssertEqual(first.accessibilityElements?.count, 3)
        XCTAssertEqual(first.replyButton.accessibilityLabel, "Reply to this comment")
        XCTAssertEqual(first.hideButton.accessibilityLabel, "Hide this comment")
        XCTAssertGreaterThan(first.frame.height, restHeight, "the box grows for its actions")
        XCTAssertGreaterThanOrEqual(second.frame.minY, first.frame.maxY + theme.marginNoteStackGap - 0.01, "the next box makes way")
        try shell.attach(self, name: "margins-duo-landscape-tapped")

        shell.model.editor.restMarginNotes()     // a tap on the text
        try await settle(0.4)
        XCTAssertNil(shell.model.editor.activeMarginNote)
        XCTAssertTrue(first.replyButton.isHidden, "back to rest")

        first.sendActions(for: .touchUpInside)
        try await settle(0.3)
        first.hideButton.sendActions(for: .touchUpInside)
        try await settle(0.5)
        XCTAssertEqual(shell.model.editor.marginNotes.map(\.id), [notes[1].id, notes[2].id], "hidden for good")
        XCTAssertNil(tv.marginOverlay.boxes[notes[0].id])
        XCTAssertEqual(shell.model.margins.hiddenComments(MarginShell.path).map(\.text), [MarginStub.comments[0]])
        XCTAssertEqual(shell.claude.requests, 1, "hiding asks nothing")

        let reply = try XCTUnwrap(tv.marginOverlay.boxes[notes[1].id])
        reply.sendActions(for: .touchUpInside)
        try await settle(0.3)
        reply.replyButton.sendActions(for: .touchUpInside)
        try await settle(0.8)
        XCTAssertTrue(shell.model.showNotePanelSheet, "Reply opens the Claude sheet")
        XCTAssertEqual(shell.model.notePanelTab, .margins)
        XCTAssertEqual(shell.model.threads.visible.first?.turns.map(\.text), [MarginStub.comments[1]], "its conversation, the comment first")
        shell.model.showNotePanelSheet = false
        try await settle(0.8)
    }

    /// Mark Up: the notes stop drawing and the text column stays exactly where it was (the ink is
    /// anchored to it); ending the mode brings the notes back.
    func testMarkUpHidesTheNotesWithoutMovingTheText() async throws {
        let shell = try await MarginShell(size: MarginShell.landscape, sizeClass: .regular)
        defer { shell.close() }
        shell.model.setDrawer(open: false)
        try await settle(1.2)
        try await shell.waitForComments()
        try await settle(0.3)
        let tv = try XCTUnwrap(shell.textView)
        try shell.assertColumn(paneWidth: tv.bounds.width, boxes: 3)
        let inset = tv.textContainerInset
        let line = try XCTUnwrap(shell.model.editor.firstLineRect(of: shell.model.editor.marginNotes[0].range))

        shell.model.markUpCurrentNote()
        try await settle(1.2)
        XCTAssertTrue(shell.model.isMarkingUp)
        let marking = try XCTUnwrap(shell.textView)
        XCTAssertTrue(marking.marginOverlay.isHidden, "no notes over the Pencil's margins")
        XCTAssertEqual(marking.textContainerInset.left, inset.left, "the text column stays put")
        XCTAssertEqual(marking.textContainerInset.right, inset.right)
        let during = try XCTUnwrap(shell.model.editor.firstLineRect(of: shell.model.editor.marginNotes[0].range))
        XCTAssertEqual(during.minX, line.minX, accuracy: 0.01, "the paragraph has not moved sideways")
        try shell.attach(self, name: "margins-duo-landscape-markup")

        shell.model.doneMarkUp()
        try await settle(1.2)
        XCTAssertFalse(shell.model.isMarkingUp)
        try shell.assertColumn(paneWidth: try XCTUnwrap(shell.textView).bounds.width, boxes: 3)
    }

    /// Focus hides the column (the text centres), and the Show Margin Notes setting does too.
    func testFocusAndTheSettingHideTheColumn() async throws {
        let shell = try await MarginShell(size: MarginShell.landscape, sizeClass: .regular)
        defer { shell.close() }
        shell.model.setDrawer(open: false)
        try await settle(1.2)
        try await shell.waitForComments()
        try await settle(0.3)
        for (name, hide, show) in [("Focus", { shell.model.isFocus = true }, { shell.model.isFocus = false }),
                                   ("the setting", { shell.model.toggleMarginNotes() }, { shell.model.toggleMarginNotes() })] {
            hide()
            try await settle(0.8)
            let tv = try XCTUnwrap(shell.textView)
            XCTAssertTrue(tv.marginOverlay.isHidden, "\(name) hides the notes")
            XCTAssertEqual(tv.textContainerInset.left, tv.textContainerInset.right, "\(name): the column centres")
            show()
            try await settle(0.8)
            try shell.assertColumn(paneWidth: try XCTUnwrap(shell.textView).bounds.width, boxes: 3)
        }
    }
}

/// Answers margin-note requests with one comment on each of the fixture's three paragraphs; any
/// other request (Claude's reading, kinds…) fails without being counted.
@MainActor
final class MarginStub {
    static let comments = [
        "You walk the long way when something is on your mind; the last three times, a decision followed.",
        "This question came up twice last month, both times after a hard day at work.",
        "Tiredness keeps appearing next to money.",
    ]
    private(set) var requests = 0

    var transport: AIRequest {
        { [unowned self] system, _ in
            guard system.contains(AIPrompts.marginRules) else { throw LibraryAIError.http(503) }
            self.requests += 1
            let items = Self.comments.enumerated().map { #"{"paragraph":\#($0.offset + 1),"kind":"pattern","text":"\#($0.element)","quote":""}"# }
            return #"{"comments":["# + items.joined(separator: ",") + "]}"
        }
    }
}

/// `ContentView` in a window of `size`, a temp library with one note open, Library AI on with a
/// stub transport, margin notes shown and Focus off (the host's defaults put back after).
@MainActor
final class MarginShell {
    static let outer = CGSize(width: 466, height: 678)
    static let portrait = CGSize(width: 669, height: 951)
    static let landscape = CGSize(width: 951, height: 669)
    static let delay: Duration = .milliseconds(300)
    static let path = "note.md"
    static let paragraphs = [
        "The harbor was quiet this morning, and I walked the long way round to watch the boats come in.",
        "I keep coming back to the same question about work: what would I build if nobody were watching me?",
        "Dinner with Sam ran late. We talked about moving, about money, and about how tired we both are lately.",
    ]
    /// A note long enough to scroll, with the three paragraphs Claude comments on.
    static let note: String = {
        var text = "# Margins\n\n\(paragraphs[0])\n\n\(paragraphs[1])\n\n## Later\n\n\(paragraphs[2])\n"
        for i in 1...40 { text += "\nFiller line \(i), short.\n" }
        return text
    }()

    let model: AppModel
    let window: UIWindow
    let host: UIHostingController<AnyView>
    let claude = MarginStub()
    private let root: URL
    private let defaults: UserDefaults
    private let suite = "ec-phone-margins-\(UUID().uuidString)"
    private let saved: [String: Any?]

    init(size: CGSize, sizeClass: UIUserInterfaceSizeClass) async throws {
        let standard = UserDefaults.standard
        saved = [AppModel.focusKey: standard.object(forKey: AppModel.focusKey),
                 AppModel.marginsVisibleKey: standard.object(forKey: AppModel.marginsVisibleKey)]
        standard.set(false, forKey: AppModel.focusKey)
        standard.set(true, forKey: AppModel.marginsVisibleKey)
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-margins-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("support"), withIntermediateDirectories: true)
        try Data(Self.note.utf8).write(to: root.appendingPathComponent(Self.path))
        try Data(#"{"enabled":true}"#.utf8).write(to: root.appendingPathComponent("support/settings.json"))
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let claude = claude
        let ai = LibraryAIController(requestProvider: { _ in claude.transport }, location: { $0.appendingPathComponent("support/index.json") },
                                     defaults: defaults, marginsDelay: Self.delay)
        model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") }, libraryAI: ai)
        model.isFocus = false
        model.marginsVisible = true
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        host = UIHostingController(rootView: AnyView(ContentView().environment(model).environment(\.theme, .standard)))
        resize(size, sizeClass)
        window.rootViewController = host
        window.makeKeyAndVisible()
        await model.openLibrary(root, persist: false)
        for _ in 0..<300 where model.editor.text != Self.note { try await Task.sleep(for: .seconds(0.01)) }
        XCTAssertEqual(model.editor.text, Self.note, "the note opened")
        XCTAssertTrue(ai.enabled, "Library AI on")
        try await Task.sleep(for: .seconds(0.5))
    }

    /// The Duo's scene changes size and size class together (the fold can't be scripted).
    func resize(_ size: CGSize, _ sizeClass: UIUserInterfaceSizeClass) {
        window.frame = CGRect(origin: .zero, size: size)
        host.traitOverrides.horizontalSizeClass = sizeClass
        host.traitOverrides.verticalSizeClass = .regular
    }

    func close() {
        model.libraryAI.cancel()
        model.margins.cancel()
        window.isHidden = true
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: suite)
        for (key, value) in saved {
            if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
    }

    /// Waits for Claude's reply to reach the open note.
    func waitForComments(timeout: Double = 5) async throws {
        let end = Date().addingTimeInterval(timeout)
        while model.margins.visibleComments(Self.path).isEmpty, Date() < end { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(model.margins.visibleComments(Self.path).isEmpty, "Claude's reply arrived")
    }

    var textView: EditorTextView? { model.editor.textView as? EditorTextView }

    /// The column as the Mac places it at `paneWidth`: the text column at `editorColumnLeft`, its
    /// width the measure, `boxes` boxes right of it each at its paragraph's first line or pushed
    /// below the one above, inside the pane.
    func assertColumn(paneWidth pane: CGFloat, boxes count: Int, file: StaticString = #filePath, line: UInt = #line) throws {
        let tv = try XCTUnwrap(textView, file: file, line: line)
        tv.layoutIfNeeded()
        model.editor.layoutMarginNotes()
        let theme = Theme.standard
        XCTAssertTrue(theme.marginColumnFits(paneWidth: pane), "\(pane) pt holds the column", file: file, line: line)
        XCTAssertEqual(tv.textContainerInset.left, theme.editorColumnLeft(paneWidth: pane, margins: true), "the Mac's column left", file: file, line: line)
        XCTAssertEqual(tv.textContainer.size.width, pane - 2 * theme.editorColumnInset(paneWidth: pane), accuracy: 0.01, "the measure", file: file, line: line)
        XCTAssertFalse(tv.marginOverlay.isHidden, "the boxes show", file: file, line: line)
        XCTAssertEqual(tv.marginOverlay.boxes.count, count, file: file, line: line)
        let notes = model.editor.marginNotes
        XCTAssertEqual(notes.count, count, file: file, line: line)
        let x = tv.textContainerInset.left + tv.textContainer.size.width + theme.marginNoteGap
        var previousBottom: CGFloat?
        for (i, note) in notes.enumerated() {
            let box = try XCTUnwrap(tv.marginOverlay.boxes[note.id], file: file, line: line)
            let first = try XCTUnwrap(model.editor.firstLineRect(of: note.range), file: file, line: line)
            XCTAssertEqual((MarginShell.note as NSString).substring(with: note.range), MarginShell.paragraphs[i], "note \(i) on its paragraph", file: file, line: line)
            XCTAssertEqual(box.frame.minX, x, accuracy: 0.01, file: file, line: line)
            XCTAssertLessThanOrEqual(box.frame.maxX, pane - theme.marginNoteGap + 0.01, file: file, line: line)
            XCTAssertGreaterThanOrEqual(box.frame.width, theme.marginNoteMinWidth, file: file, line: line)
            let expected = previousBottom.map { max(first.minY, $0 + theme.marginNoteStackGap) } ?? first.minY
            XCTAssertEqual(box.frame.minY, expected, accuracy: 0.5, "box \(i) level with its paragraph's first line (or below the one above)", file: file, line: line)
            previousBottom = box.frame.maxY
        }
        // Centred together, as on the Mac: the room left of the column equals the room right of a full box.
        if pane >= theme.marginPaneMinimum {
            XCTAssertEqual(pane - (x + theme.marginNoteWidth), tv.textContainerInset.left, accuracy: 0.5, "column + margin centred", file: file, line: line)
        }
    }

    func attach(_ test: XCTestCase, name: String) throws {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let png = try XCTUnwrap(image.pngData())
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        test.add(attachment)
    }
}
