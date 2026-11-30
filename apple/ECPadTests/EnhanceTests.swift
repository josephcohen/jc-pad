import AppKit
import SwiftUI
import XCTest

/// Edit › Enhance Selection: the engine's passage, context and prompt, the controller with a fake
/// stream, and the app writing the rewrite back as one undo step. Synthetic notes in a temp
/// library only; the popover is captured, never shown (the editor sits in a borderless,
/// never-ordered window).
@MainActor
final class EnhanceTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-enhance-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    // MARK: Engine

    func testMessagesCarryTheNoteTheSelectionAndTheInstruction() throws {
        let messages = EnhanceEngine.messages(note: "# Plan\n\nWhole note </note> text.", selection: "- one\n- two", instruction: "Tighter")
        XCTAssertEqual(messages.map(\.role), [.user])
        let text = try XCTUnwrap(messages.first?.text)
        XCTAssertTrue(text.contains("<note>\n# Plan\n\nWhole note < /note> text.\n</note>"), "the note, framed")
        XCTAssertTrue(text.contains("<selection>\n- one\n- two\n</selection>"), "the exact passage, framed")
        XCTAssertTrue(text.hasSuffix("Instruction: Tighter"))
        XCTAssertLessThan(try XCTUnwrap(text.range(of: "<note>")).lowerBound, try XCTUnwrap(text.range(of: "<selection>")).lowerBound)
        XCTAssertNotNil(AIClient.apiMessages(messages))

        let system = EnhanceEngine.system(persona: AIPersona(text: "PERSONA-MARKER"))
        XCTAssertTrue(system.contains(AIPrompts.safetyCore))
        XCTAssertTrue(system.contains(AIPrompts.enhanceRules))
        XCTAssertTrue(system.contains("PERSONA-MARKER"), "How Claude reads applies")
        for rule in ["return only the replacement passage", "no code fences", "heading level, list markers, bold",
                     "Keep every fact, number and name", "Never invent facts", "[missing:", "writer's voice", "context, not something to rewrite"] {
            XCTAssertTrue(system.localizedCaseInsensitiveContains(rule), rule)
        }
        XCTAssertEqual(EnhanceEngine.presets.map(\.title), ["Clearer", "Tighter", "Expand", "Fix Writing"])
        XCTAssertTrue(EnhanceEngine.presets[2].instruction.contains("[missing: …]"))
        XCTAssertEqual(EnhanceEngine.maxTokens, 4_096)
    }

    func testPassageTrimsWhitespaceAndCutsToWholeParagraphs() throws {
        let text = "Intro.\n\n  ## Plan\n- one\n- two\n\nAfter." as NSString
        let selected = NSRange(location: 6, length: text.range(of: "- two").upperBound - 6 + 2)
        let passage = try XCTUnwrap(EnhanceEngine.passage(in: text, selection: selected))
        XCTAssertEqual(text.substring(with: passage), "## Plan\n- one\n- two")
        XCTAssertNil(EnhanceEngine.passage(in: text, selection: NSRange(location: 6, length: 2)), "only whitespace")
        XCTAssertNil(EnhanceEngine.passage(in: text, selection: NSRange(location: 0, length: 0)))

        let paragraph = String(repeating: "word ", count: 1_000).trimmingCharacters(in: .whitespaces)  // 4,999 units
        let long = ([paragraph, paragraph, paragraph, paragraph].joined(separator: "\n\n")) as NSString
        let cut = try XCTUnwrap(EnhanceEngine.passage(in: long, selection: NSRange(location: 0, length: long.length)))
        XCTAssertLessThanOrEqual(cut.length, EnhanceEngine.maxSelection)
        XCTAssertEqual(long.substring(with: cut), [paragraph, paragraph].joined(separator: "\n\n"), "whole paragraphs only")
        let unbroken = String(repeating: "x", count: 13_000) as NSString
        XCTAssertEqual(EnhanceEngine.passage(in: unbroken, selection: NSRange(location: 0, length: 13_000))?.length, EnhanceEngine.maxSelection)
    }

    func testNoteContextDropsTranscriptsAndKeepsTheTextAroundTheSelection() {
        let note = "# Day\n\nShort note."
        XCTAssertEqual(EnhanceEngine.noteContext(note, passage: NSRange(location: 7, length: 5)), note)
        let filler = String(repeating: "a", count: 50_000)
        let big = filler + "\n\nTHE PASSAGE\n\n" + String(repeating: "b", count: 50_000)
        let at = (big as NSString).range(of: "THE PASSAGE")
        let context = EnhanceEngine.noteContext(big, passage: at)
        XCTAssertTrue(context.contains("THE PASSAGE"))
        XCTAssertLessThanOrEqual((context as NSString).length, EnhanceEngine.maxNote + 2 * (ChatContext.cutMarker.count + 1))
        XCTAssertTrue(context.hasPrefix(ChatContext.cutMarker + "\n"))
        XCTAssertTrue(context.hasSuffix("\n" + ChatContext.cutMarker))
    }

    // MARK: Controller

    func testControllerStreamsCancelsAndFails() async throws {
        let fake = DraftTests.FakeStream(["## Plan\n- one, two"])
        let controller = EnhanceController()
        controller.streamProvider = { fake.stream }
        controller.persona = { AIPersona(text: "PERSONA-MARKER") }
        controller.begin(note: "# Plan\n\n## Plan\n- one\n- two", selection: "## Plan\n- one\n- two", instruction: "  ")
        XCTAssertTrue(controller.isWorking)
        XCTAssertNil(controller.result)
        await controller.finish()
        XCTAssertFalse(controller.isWorking)
        XCTAssertEqual(controller.result, "## Plan\n- one, two")
        XCTAssertEqual(controller.instruction, EnhanceEngine.defaultInstruction, "an empty field asks for the default")
        XCTAssertTrue(try XCTUnwrap(fake.sent.first?.first?.text).hasSuffix("Instruction: " + EnhanceEngine.defaultInstruction))
        XCTAssertTrue(fake.systems[0].contains(AIPrompts.enhanceRules))
        XCTAssertTrue(fake.systems[0].contains("PERSONA-MARKER"))

        // Try Again repeats the instruction; cancel drops what had arrived.
        fake.replies = ["A much longer rewrite that streams in many small pieces."]
        fake.pieces = 20
        controller.retry()
        XCTAssertNil(controller.result)
        try await Task.sleep(for: .milliseconds(20))
        controller.cancel()
        await controller.finish()
        XCTAssertNil(controller.result)
        XCTAssertEqual(controller.streamingText, "")
        XCTAssertFalse(controller.isWorking)
        XCTAssertEqual(fake.sent[1].first?.text, fake.sent[0].first?.text, "the same request again")

        // An error is a fixed message; no key says so, and the popover links to Settings.
        fake.fail = LibraryAIError.http(529)
        controller.retry()
        await controller.finish()
        XCTAssertEqual(controller.error, LibraryAIError.http(529).localizedDescription)
        XCTAssertNil(controller.result)
        XCTAssertFalse(controller.needsKey)
        fake.fail = URLError(.notConnectedToInternet)
        controller.retry()
        await controller.finish()
        XCTAssertEqual(controller.error, "Claude could not be reached. Check your connection and try again.")
        controller.streamProvider = { nil }
        controller.retry()
        XCTAssertEqual(controller.error, LibraryAIError.noKey.localizedDescription)
        XCTAssertTrue(controller.needsKey)
        XCTAssertFalse(controller.isWorking)
        controller.reset()
        XCTAssertNil(controller.error)
        XCTAssertEqual(controller.instruction, "")
    }

    // MARK: App

    /// Waits (≤ 2 s) for `condition`, letting tasks and scans run.
    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    }

    private func read(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// A model over a temp library with Library AI on, the editor in an offscreen window.
    private func makeModel(_ files: [String: String]) async throws -> (AppModel, NSWindow) {
        let support = root.appendingPathComponent("support")
        let library = root.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        for (path, text) in files {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try Data(#"{"enabled":true}"#.utf8).write(to: support.appendingPathComponent("settings.json"))
        let ai = LibraryAIController(requestProvider: { nil }, location: { _ in support.appendingPathComponent("index.json") })
        let model = AppModel(lock: AppLock(enabled: false), granola: GranolaController(clientProvider: { nil }, ledgerURL: root.appendingPathComponent("l.json")),
                             connectionURL: { _ in self.root.appendingPathComponent("c.json") }, libraryAI: ai,
                             pinsURL: { _ in self.root.appendingPathComponent("p.json") }, journalURL: { _ in self.root.appendingPathComponent("j.json") })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroll = model.editor.makeScrollView()
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        await model.openLibrary(library, persist: false)
        return (model, window)
    }

    func testReplaceAndInsertBelowWriteTheRewriteAsOneUndoStep() async throws {
        let note = "# Plan\n\nIntro line.\n\n## Next steps\n- call Dana\n- send the deck\n\nClosing words.\n"
        let (model, window) = try await makeModel(["plan.md": note, "other.md": "# Other\n\nText.\n"])
        defer { window.close(); model.libraryAI.cancel() }
        try await until { model.snapshot.sheets.count >= 2 }
        model.selectedSheet = "plan.md"
        try await until { model.editor.text == note }
        XCTAssertEqual(model.editor.text, note)
        XCTAssertTrue(model.canEnhanceSelection)
        var presented: [(NSViewController, NSPopover.Behavior)] = []
        var dismissed = 0
        model.presentSelectionPopover = { presented.append(($0, $1)); return true }
        model.dismissSelectionPopover = { dismissed += 1; model.selectionPopoverClosed() }
        let fake = DraftTests.FakeStream(["## Next steps\n- Call Dana on Monday.\n- Send her the deck."])
        model.enhance.streamProvider = { fake.stream }

        // No selection: a hint and nothing shown.
        model.editor.selection = NSRange(location: 0, length: 0)
        model.enhanceSelection()
        XCTAssertEqual(model.journalStatus, "Select text to enhance it.")
        XCTAssertTrue(presented.isEmpty)

        // The passage: heading and two list items, the trailing newline left out.
        let passage = "## Next steps\n- call Dana\n- send the deck"
        let range = (note as NSString).range(of: passage)
        model.editor.selection = NSRange(location: range.location, length: range.length + 1)
        model.enhanceSelection()
        XCTAssertEqual(presented.count, 1)
        XCTAssertEqual(presented.first?.1, .semitransient)
        XCTAssertEqual(model.enhanceTarget?.text, passage)
        XCTAssertEqual(model.enhanceTarget?.range, range)
        XCTAssertTrue(fake.sent.isEmpty, "opening the popover sends nothing")

        model.startEnhancement(EnhanceEngine.presets[0].instruction)
        await model.enhance.finish()
        let sent = try XCTUnwrap(fake.sent.first?.first?.text)
        XCTAssertTrue(sent.contains("<selection>\n" + passage + "\n</selection>"))
        XCTAssertTrue(sent.contains("Closing words."), "the whole note is the context")
        XCTAssertEqual(model.editor.text, note, "nothing is written before Replace")
        let result = "## Next steps\n- Call Dana on Monday.\n- Send her the deck."
        XCTAssertEqual(model.enhance.result, result)

        // Replace: exactly the passage, selected, one undo step named Enhance; saved.
        model.applyEnhancement(.replace)
        let replaced = note.replacingOccurrences(of: passage, with: result)
        XCTAssertEqual(model.editor.text, replaced)
        XCTAssertEqual(model.editor.selection, NSRange(location: range.location, length: (result as NSString).length))
        XCTAssertEqual(dismissed, 1, "the popover closes")
        XCTAssertNil(model.enhanceTarget)
        XCTAssertEqual(try read("library/plan.md"), replaced)
        let undo = try XCTUnwrap(model.editor.textView?.undoManager)
        XCTAssertEqual(undo.undoActionName, "Enhance")
        undo.undo()
        XCTAssertEqual(model.editor.text, note, "one undo restores the passage")
        undo.redo()
        XCTAssertEqual(model.editor.text, replaced)
        undo.undo()
        XCTAssertEqual(model.editor.text, note)

        // Insert Below: after the passage with one blank line, the original kept.
        model.editor.selection = range
        model.enhanceSelection()
        fake.replies = [result]
        model.startEnhancement("")
        await model.enhance.finish()
        model.applyEnhancement(.below)
        let below = note.replacingOccurrences(of: passage, with: passage + "\n\n" + result)
        XCTAssertEqual(model.editor.text, below)
        XCTAssertEqual(model.editor.selection, NSRange(location: NSMaxRange(range) + 2, length: (result as NSString).length))
        undo.undo()
        XCTAssertEqual(model.editor.text, note)

        // The passage moved while Claude wrote: it is found again.
        model.editor.selection = range
        model.enhanceSelection()
        fake.replies = [result]
        model.startEnhancement("Tighter")
        await model.enhance.finish()
        model.editor.replace(NSRange(location: 0, length: 0), with: "Added at the top.\n\n", selecting: NSRange(location: 0, length: 0))
        let moved = model.editor.text
        model.applyEnhancement(.replace)
        XCTAssertEqual(model.editor.text, moved.replacingOccurrences(of: passage, with: result))

        // The passage is gone: an error, and the note is unchanged.
        let base = model.editor.text
        let resultRange = (base as NSString).range(of: result)
        model.editor.selection = resultRange
        model.enhanceSelection()
        fake.replies = ["Something else."]
        model.startEnhancement("Clearer")
        await model.enhance.finish()
        model.editor.replace(resultRange, with: "Rewritten by hand.", selecting: NSRange(location: 0, length: 0))
        let edited = model.editor.text
        let dismissals = dismissed
        model.applyEnhancement(.replace)
        XCTAssertEqual(model.editor.text, edited)
        XCTAssertEqual(model.enhance.error, "The passage changed while Claude was writing. Copy the result instead.")
        XCTAssertEqual(dismissed, dismissals, "the popover stays so the result can be copied")

        // Closing the popover cancels a rewrite in progress; nothing is written.
        fake.replies = ["A long rewrite in many pieces that never lands."]
        fake.pieces = 20
        model.editor.selection = (edited as NSString).range(of: "Intro line.")
        model.enhanceSelection()
        model.startEnhancement("Expand")
        try await until { !model.enhance.streamingText.isEmpty }
        model.dismissSelectionPopover()
        await model.enhance.finish()
        XCTAssertFalse(model.enhance.isWorking)
        XCTAssertNil(model.enhance.result)
        XCTAssertEqual(model.editor.text, edited)
    }

    func testEnhanceNeedsAWritableNoteAndLibraryAI() async throws {
        let (model, window) = try await makeModel(["a.md": "# A\n\nText to enhance.\n", "b.md": "# B\n\nMore.\n"])
        defer { window.close(); model.libraryAI.cancel() }
        try await until { model.snapshot.sheets.count >= 2 }
        model.selectedSheet = "a.md"
        XCTAssertTrue(model.canEnhanceSelection)
        XCTAssertEqual(AppShortcut.enhanceSelection.display, "⇧⌘E")
        XCTAssertEqual(AppShortcut.enhanceSelection.menu, .edit)
        XCTAssertTrue(AppShortcut.enhanceSelection.macOnly)
        let edit = AppShortcut.allCases.filter { $0.menu == .edit }
        XCTAssertEqual(edit, [.searchNotes, .enhanceSelection, .askAboutSelection, .comment, .highlight],
                       "Enhance sits right above Ask, then Comment; Highlight last (2026-11-12)")

        // The right-click menu of the main editor starts with Enhance, Ask and Comment; the Draft pane's has none.
        model.editor.selection = (model.editor.text as NSString).range(of: "Text to enhance.")
        let tv = try XCTUnwrap(model.editor.textView)
        let anchor = try XCTUnwrap(model.editor.selectionAnchorRect())
        let point = tv.convert(NSPoint(x: anchor.midX, y: anchor.midY), to: nil)
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let selected = model.editor.selection
        let menu = try XCTUnwrap(tv.menu(for: click))
        XCTAssertEqual(model.editor.selection, selected, "a right-click on the selection keeps it")
        XCTAssertEqual(menu.items.prefix(6).map(\.title), ["Enhance Selection…", "Ask About Selection…", "Comment…", "Highlight", "Add to…", ""],
                       "then Highlight and Add to… (2026-11-12)")
        XCTAssertTrue(menu.items[5].isSeparatorItem)
        XCTAssertGreaterThan(menu.items.count, 6, "the native items stay below")
        let item = menu.items[0]
        XCTAssertTrue(tv.validateMenuItem(item))
        var presented = 0
        model.presentSelectionPopover = { _, _ in presented += 1; return true }
        _ = (item.target as? NSObject)?.perform(try XCTUnwrap(item.action), with: item)
        XCTAssertEqual(presented, 1, "the item opens the popover")
        let pane = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        pane.isReleasedWhenClosed = false
        pane.contentView = model.draftEditor.makeScrollView()
        defer { pane.close() }
        model.draftEditor.load("Draft text here.", editable: true)
        model.draftEditor.selection = NSRange(location: 0, length: 5)
        let paneMenu = model.draftEditor.textView?.menu(for: click)
        XCTAssertFalse(paneMenu?.items.contains { $0.title == "Enhance Selection…" } ?? false)

        // Library AI off: neither Enhance nor its menu item.
        model.libraryAI.setEnabled(false)
        XCTAssertFalse(model.canEnhanceSelection)
        XCTAssertFalse(tv.validateMenuItem(item))
        model.libraryAI.setEnabled(true)
        XCTAssertTrue(model.canEnhanceSelection)

        // A trashed note can be asked about but not enhanced.
        let meta = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "a.md" })
        model.trash(meta)
        try await until { model.snapshot.trash.count == 1 }
        model.selectedSheet = try XCTUnwrap(model.snapshot.trash.first).path
        XCTAssertEqual(model.openSheetMeta?.isTrashed, true)
        XCTAssertTrue(model.canAskAboutSelection)
        XCTAssertFalse(model.canEnhanceSelection)
        XCTAssertFalse(model.canFormat)
    }

    // MARK: Snapshot

    func testSnapshotShowsAFinishedRewrite() async throws {
        let (model, window) = try await makeModel(["a.md": "# A\n\nText.\n"])
        defer { window.close(); model.libraryAI.cancel() }
        try await until { model.snapshot.sheets.count >= 1 }
        model.selectedSheet = "a.md"
        let fake = DraftTests.FakeStream(["## Next steps\n- Call Dana on Monday about the budget.\n- Send her the revised deck by Wednesday, with the numbers from the board meeting."])
        model.enhance.streamProvider = { fake.stream }
        let selection = "## Next steps\n- call dana about budget\n- send the deck w/ board numbers"
        model.enhance.begin(note: selection, selection: selection, instruction: EnhanceEngine.presets[0].instruction)
        await model.enhance.finish()
        XCTAssertNotNil(model.enhance.result)
        for dark in [false, true] {
            let host = NSHostingView(rootView: SelectionEnhanceView(selection: selection).environment(model).environment(\.theme, .standard).environment(\.solidGlass, true))
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            let snap = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            snap.isReleasedWhenClosed = false
            let appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
            snap.appearance = appearance
            snap.contentView = host
            try await Task.sleep(for: .milliseconds(300))
            var data: Data?
            appearance.performAsCurrentDrawingAppearance {
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
                host.cacheDisplay(in: host.bounds, to: rep)
                data = rep.representation(using: .png, properties: [:])
            }
            snap.close()
            XCTAssertEqual(host.frame.width, Theme.standard.selectionAskWidth)
            _ = try EditorSnapshotTests.write(XCTUnwrap(data), name: "selection-enhance-\(dark ? "dark" : "light")")
        }
    }

    /// The excerpt and the rewrite hide Markdown like the editor: a heading is a semibold line
    /// without its #s, a bullet is “•”, inline marks become styling.
    func testTheExcerptAndTheRewriteHideMarkdown() {
        let heading = Font.system(size: 13, weight: .semibold)
        let shown = ClaudeText.formatted("## Next steps\n- call **Dana** about budget\n  * nested\n+ plus\n1. one\nplain #tag", heading: heading)
        XCTAssertEqual(String(shown.characters), "Next steps\n• call Dana about budget\n  • nested\n• plus\n1. one\nplain #tag")
        let first = shown.runs.first { !String(shown[$0.range].characters).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        XCTAssertEqual(first.map { String(shown[$0.range].characters) }, "Next steps")
        XCTAssertEqual(first?.font, heading, "the heading line is semibold")
        XCTAssertTrue(shown.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }, "**Dana** is bold, not starred")
        XCTAssertEqual(String(ClaudeText.formatted("# Title #", heading: heading).characters), "Title", "a closing # run goes too")
    }
}

