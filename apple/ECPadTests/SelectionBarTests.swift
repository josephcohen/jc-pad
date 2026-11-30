import AppKit
import SwiftUI
import XCTest

final class SelectionBarTests: XCTestCase {
    func testVisibilityRequiresSettledSelectionAndUnobstructedEditor() {
        var rule = SelectionBarVisibility(selectionLength: 4, settled: true)
        XCTAssertTrue(rule.isVisible)
        rule.selectionLength = 0
        XCTAssertFalse(rule.isVisible)
        rule.selectionLength = 4
        rule.settled = false
        XCTAssertFalse(rule.isVisible)
        rule.settled = true
        for condition in [\SelectionBarVisibility.dragging, \.focusMode, \.tableEditing,
                          \.popoverOpen, \.systemMenuOpen] {
            rule[keyPath: condition] = true
            XCTAssertFalse(rule.isVisible)
            rule[keyPath: condition] = false
        }
    }

    func testAnchorClampsToViewportAndFallsBelowFirstLine() {
        let viewport = CGRect(x: 0, y: 0, width: 390, height: 600)
        let size = CGSize(width: 350, height: 34)
        let above = SelectionBarPlacement.frame(anchor: CGRect(x: 380, y: 100, width: 8, height: 20),
                                                viewport: viewport, size: size, gap: 8)
        XCTAssertEqual(above.maxX, 390)
        XCTAssertEqual(above.maxY, 92)
        let below = SelectionBarPlacement.frame(anchor: CGRect(x: 0, y: 2, width: 80, height: 20),
                                                viewport: viewport, size: size, gap: 8)
        XCTAssertEqual(below.minY, 30)
    }

    private func apply(_ change: MarkdownFormat.Change, to text: String) -> String {
        (text as NSString).replacingCharacters(in: change.range, with: change.replacement)
    }

    func testInlineActionsToggleOnAndOffKeepingPassageSelected() {
        for marker in ["**", "*", "~~", "`"] {
            let note = "Before café 🌊 after"
            let selection = (note as NSString).range(of: "café 🌊")
            let on = MarkdownFormat.toggleInline(marker, in: note as NSString, selection: selection)
            let formatted = apply(on, to: note)
            XCTAssertEqual(formatted, "Before \(marker)café 🌊\(marker) after")
            XCTAssertTrue(MarkdownFormat.inlineActive(marker, in: formatted as NSString, selection: on.selection))
            XCTAssertEqual((formatted as NSString).substring(with: on.selection), "café 🌊")
            let off = MarkdownFormat.toggleInline(marker, in: formatted as NSString, selection: on.selection)
            XCTAssertEqual(apply(off, to: formatted), note)
            XCTAssertEqual(off.selection, selection)
        }
    }

    /// 2026-11-12: Highlight is the stored highlight; the commands never wrap a selection in `==`
    /// (a heading, a paragraph and a table once came out `## ==…==` and `==| … |==`).
    func testNoCommandWrapsASelectionInHighlightMarkers() {
        let note = "## Title\n\nWords.\n\n| a | b |\n| --- | --- |\n| 1 | 2 |"
        let all = NSRange(location: 0, length: (note as NSString).length)
        let change = MarkdownFormat.toggleInline("==", in: note as NSString, selection: all)
        XCTAssertEqual(apply(change, to: note), note)
        XCTAssertEqual(change.selection, all)
        XCTAssertFalse(MarkdownFormat.pairs.contains("=="))
        XCTAssertEqual(SelectionBarState(text: "==marked==" as NSString, selection: NSRange(location: 2, length: 6)).activeMarkers, [],
                       "typed `==` still renders, but is not a toolbar state")
    }

    func testInlineActionsToggleMultipleLinesAndInspectPartialSelections() {
        let text = "one\ntwo"
        for marker in ["**", "*", "~~", "`"] {
            let on = MarkdownFormat.toggleInline(marker, in: text as NSString, selection: NSRange(location: 0, length: 7))
            let formatted = apply(on, to: text)
            let off = MarkdownFormat.toggleInline(marker, in: formatted as NSString, selection: on.selection)
            XCTAssertEqual(apply(off, to: formatted), text)
        }
        let bold = "**two words**"
        let word = (bold as NSString).range(of: "words")
        XCTAssertTrue(MarkdownFormat.inlineActive("**", in: bold as NSString, selection: word))
        XCTAssertFalse(MarkdownFormat.inlineActive("*", in: bold as NSString, selection: word))
        let off = MarkdownFormat.toggleInline("**", in: bold as NSString, selection: word)
        XCTAssertEqual(apply(off, to: bold), "two words")
        XCTAssertEqual(off.selection, NSRange(location: 4, length: 5))
        XCTAssertTrue(MarkdownFormat.inlineActive("*", in: "_words_" as NSString, selection: NSRange(location: 1, length: 5)))
        XCTAssertTrue(MarkdownFormat.inlineActive("*", in: "***words***" as NSString, selection: NSRange(location: 3, length: 5)))
        let multiple = "**one**\n**two**"
        let partial = NSRange(location: 2, length: 11)
        XCTAssertTrue(MarkdownFormat.inlineActive("**", in: multiple as NSString, selection: partial))
        let unwrapped = MarkdownFormat.toggleInline("**", in: multiple as NSString, selection: partial)
        XCTAssertEqual(apply(unwrapped, to: multiple), "one\ntwo")
        XCTAssertEqual(unwrapped.selection, NSRange(location: 0, length: 7))
    }

    func testInlineActionsKeepHeadingListAndQuotePrefixesOutsideMarkers() {
        let note = "# title\n- item\n> quote"
        for marker in ["**", "*", "~~", "`"] {
            let on = MarkdownFormat.toggleInline(marker, in: note as NSString,
                                                 selection: NSRange(location: 0, length: (note as NSString).length))
            let formatted = apply(on, to: note)
            XCTAssertEqual(formatted, "# \(marker)title\(marker)\n- \(marker)item\(marker)\n> \(marker)quote\(marker)")
            XCTAssertTrue(MarkdownFormat.inlineActive(marker, in: formatted as NSString, selection: on.selection))
            let off = MarkdownFormat.toggleInline(marker, in: formatted as NSString, selection: on.selection)
            XCTAssertEqual(apply(off, to: formatted), note)
        }
    }

    func testHeadingActionsAndCurrentHeading() {
        for level in 1...3 {
            let on = MarkdownFormat.setHeading(level, in: "Passage" as NSString, selection: NSRange(location: 0, length: 7))
            XCTAssertEqual(on.replacement, String(repeating: "#", count: level) + " Passage")
            XCTAssertEqual(MarkdownFormat.headingLevel(in: on.replacement as NSString, selection: on.selection), level)
            let plain = MarkdownFormat.setHeading(0, in: on.replacement as NSString, selection: on.selection)
            XCTAssertEqual(plain.replacement, "Passage")
            XCTAssertEqual(plain.selection, NSRange(location: 0, length: 7))
        }
    }

    func testHeadingKeepsPartialMultilineSelectionAndTrailingNewline() {
        let note = "first line\nsecond line\nlast"
        let selection = (note as NSString).range(of: "line\nsecond")
        let heading = MarkdownFormat.setHeading(2, in: note as NSString, selection: selection)
        let formatted = apply(heading, to: note)
        XCTAssertEqual(formatted, "## first line\n## second line\nlast")
        XCTAssertEqual((formatted as NSString).substring(with: heading.selection), "line\n## second")
        let plain = MarkdownFormat.setHeading(0, in: formatted as NSString, selection: heading.selection)
        XCTAssertEqual(apply(plain, to: formatted), note)
        XCTAssertEqual(plain.selection, selection)

        let wholeLines = NSRange(location: 0, length: 23)
        let twoHeadings = "## one\n## two\nlast"
        let firstTwo = NSRange(location: 3, length: 11)
        let changed = MarkdownFormat.setHeading(1, in: twoHeadings as NSString, selection: firstTwo)
        XCTAssertEqual(apply(changed, to: twoHeadings), "# one\n# two\nlast")
        XCTAssertEqual(changed.selection, NSRange(location: 2, length: 10))
        // A selection including the newline must not silently lose that newline.
        let all = MarkdownFormat.setHeading(1, in: note as NSString, selection: wholeLines)
        XCTAssertTrue((apply(all, to: note) as NSString).substring(with: all.selection).hasSuffix("\n"))
    }

    func testListKeepsPartialSelectionAndReplacesExistingListKind() {
        let note = "- first line\n- second line\nlast"
        let selection = (note as NSString).range(of: "line\n- second")
        let change = MarkdownFormat.toggleList(.task, in: note as NSString, selection: selection)
        let formatted = apply(change, to: note)
        XCTAssertEqual(formatted, "- [ ] first line\n- [ ] second line\nlast")
        XCTAssertEqual((formatted as NSString).substring(with: change.selection), "line\n- [ ] second")
    }

    func testListActionsToggleEachSelectedLineAndLeaveFollowingLineAlone() {
        for (kind, expected) in [(MarkdownFormat.ListKind.bullet, "- one\n- two\nlast"),
                                 (.numbered, "1. one\n2. two\nlast"), (.task, "- [ ] one\n- [ ] two\nlast")] {
            let note = "one\ntwo\nlast"
            let on = MarkdownFormat.toggleList(kind, in: note as NSString, selection: NSRange(location: 0, length: 8))
            let formatted = apply(on, to: note)
            XCTAssertEqual(formatted, expected)
            let off = MarkdownFormat.toggleList(kind, in: formatted as NSString, selection: on.selection)
            XCTAssertEqual(apply(off, to: formatted), note)
        }
        let checked = "- [x] done"
        XCTAssertEqual(MarkdownFormat.toggleList(.task, in: checked as NSString,
                                                selection: NSRange(location: 6, length: 4)).replacement, "done")
    }

    func testLinkUsesClipboardURLOrLeavesCaretInEmptyDestination() {
        let note = "read this"
        let selection = NSRange(location: 5, length: 4)
        let url = MarkdownFormat.selectionLink(clipboard: " https://example.com/a ", in: note as NSString, selection: selection)
        XCTAssertEqual(apply(url, to: note), "read [this](https://example.com/a)")
        XCTAssertEqual(url.selection, NSRange(location: 6, length: 4))
        for clipboard: String? in [nil, "ordinary text"] {
            let empty = MarkdownFormat.selectionLink(clipboard: clipboard, in: note as NSString, selection: selection)
            XCTAssertEqual(apply(empty, to: note), "read [this]()")
            XCTAssertEqual(empty.selection, NSRange(location: 12, length: 0))
        }
    }
}

@MainActor
final class SelectionBarRenderingTests: XCTestCase {
    func testHighlightHidesMarkersAndPreservesCode() {
        let storage = MarkdownTextStorage()
        storage.load("==quiet== and `==code==`")
        XCTAssertEqual(storage.attribute(.mdHidden, at: 0, effectiveRange: nil) as? String, HiddenKind.open.rawValue)
        XCTAssertEqual(storage.attribute(.mdHidden, at: 7, effectiveRange: nil) as? String, HiddenKind.close.rawValue)
        XCTAssertNotNil(storage.attribute(.mdHighlight, at: 2, effectiveRange: nil), "drawn by the layout manager (2026-11-12)")
        XCTAssertNil(storage.attribute(.backgroundColor, at: 2, effectiveRange: nil))
        XCTAssertNil(storage.attribute(.mdHighlight, at: 18, effectiveRange: nil), "not inside code")
        XCTAssertNil(storage.attribute(.mdHidden, at: 15, effectiveRange: nil))
        XCTAssertEqual(MarkdownText.plain("a ==quiet== passage"), "a quiet passage")
        XCTAssertEqual(MarkdownText.plain("a = b"), "a = b")
    }

    func testToolbarCommandsUseUndoableTextViewAndKeepHiddenLinkCaret() throws {
        let editor = EditorController()
        let scroll = editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { window.close() }
        let textView = try XCTUnwrap(editor.textView)
        editor.ownUndoManager = UndoManager()
        editor.ownUndoManager?.groupsByEvent = false
        window.makeFirstResponder(textView)
        let commands: [(EditorController) -> Void] = [
            { $0.toggleInline("**") }, { $0.toggleInline("*") }, { $0.toggleInline("~~") },
            { $0.toggleInline("`") }, { $0.setHeading(2) },
            { $0.toggleList(.bullet) }, { $0.toggleList(.numbered) }, { $0.toggleList(.task) },
            { $0.linkSelection(clipboard: "https://example.com") }, { $0.linkSelection(clipboard: nil) }
        ]
        for command in commands {
            editor.load("A passage", editable: true)
            editor.selection = NSRange(location: 2, length: 7)
            editor.ownUndoManager?.beginUndoGrouping()
            command(editor)
            editor.ownUndoManager?.endUndoGrouping()
            XCTAssertNotEqual(editor.text, "A passage")
            if editor.text == "A [passage]()" {
                XCTAssertEqual(editor.selection, NSRange(location: 12, length: 0))
                XCTAssertNotNil(editor.storage.attribute(.mdHidden, at: 11, effectiveRange: nil))
            } else {
                XCTAssertEqual((editor.text as NSString).substring(with: editor.selection), "passage")
            }
            editor.ownUndoManager?.undo()
            XCTAssertEqual(editor.text, "A passage")
        }
    }

    func testSettledBarDoesNotTakeFirstResponderAndDismissesForFocus() async throws {
        let editor = EditorController()
        editor.onSelectionCommand = { _ in }
        let scroll = editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { editor.selectionBar.dismiss(); window.close() }
        editor.load("A passage", editable: true)
        let tv = try XCTUnwrap(editor.textView)
        window.makeFirstResponder(tv)
        editor.selection = NSRange(location: 2, length: 7)
        editor.selectionBar.beginSelecting()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(editor.selectionBar.isVisible)
        editor.selectionBar.endSelecting()
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertTrue(editor.selectionBar.isVisible)
        XCTAssertTrue(window.firstResponder === tv)
        editor.selectionBarFocusMode = true
        XCTAssertFalse(editor.selectionBar.isVisible)
    }

    func testDismissalCancelsPendingBarAndSystemMenuResume() async throws {
        let editor = EditorController()
        editor.onSelectionCommand = { _ in }
        let scroll = editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { editor.selectionBar.detach(); window.close() }
        editor.load("A passage", editable: true)
        window.makeFirstResponder(try XCTUnwrap(editor.textView))
        editor.selection = NSRange(location: 2, length: 7)
        editor.selectionBar.selectionChanged()
        editor.selectionBar.dismiss()
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertFalse(editor.selectionBar.isVisible)
        editor.selectionBar.systemMenuOpen = true
        editor.selectionBar.systemMenuOpen = false
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertTrue(editor.selectionBar.isVisible)
        editor.selectionBar.systemMenuOpen = true
        editor.selectionBar.dismiss() // scrolling or an outside tap while the menu closes
        editor.selectionBar.systemMenuOpen = false
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertFalse(editor.selectionBar.isVisible)
    }

    func testSelectionBarLightAndDarkSnapshots() throws {
        let bar = SelectionBar(state: .init(heading: 2, activeMarkers: ["**"], highlighted: true), canComment: true) { _ in }
        for dark in [false, true] {
            let png = try XCTUnwrap(VoiceScreenTests.render(bar.padding(Theme.standard.space3),
                size: NSSize(width: 390, height: 54), dark: dark))
            _ = try EditorSnapshotTests.write(png, name: "selection-bar-\(dark ? "dark" : "light")")
        }
    }
}
