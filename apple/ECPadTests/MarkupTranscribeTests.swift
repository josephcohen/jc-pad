import AppKit
import XCTest

/// Claude types out handwriting (2026-11-17; Eddie, 2026-11-13: “when i mark up a note, claude
/// should take my notes and type them out”): words written for the note are a `transcribe` change
/// in the one revision request, grounded on the paragraph they were written beside and added after
/// it, never replacing text; marks about the text stay edits and cuts; highlighter strokes are not
/// instructions; a mark that can't be read is a comment saying so. Applying keeps the caret, the
/// selection and the text on screen. The stream is a stand-in: no request reaches Claude.
@MainActor
final class MarkupTranscribeTests: XCTestCase {
    private let created = Date(timeIntervalSince1970: 1_800_000_000)
    private let note = """
    # Trip plan

    ## Monday

    Train to Lyon at nine.

    ## Tuesday

    Markets in the morning, very early, before the crowds.
    """

    private func package() -> MarkupPackage {
        MarkupPackage.overlay(id: "trip", notePath: "trip.md", text: note, created: created)
    }

    private func paragraph(_ prefix: String, in value: MarkupPackage) throws -> MarkupParagraph {
        try XCTUnwrap(value.paragraphs.first { $0.text.hasPrefix(prefix) })
    }

    private func change(_ paragraph: MarkupParagraph, _ kind: String, _ revised: String, _ mark: String) -> [String: String] {
        ["paragraph": paragraph.label, "understood_mark": mark, "original": paragraph.text, "revised": revised,
         "kind": kind, "rationale": "Read from the page."]
    }

    private func reply(summary: String, _ changes: [[String: String]]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: ["summary": summary, "changes": changes], options: [.sortedKeys]), as: UTF8.self)
    }

    private func offscreenEditor(_ text: String) -> (EditorController, NSWindow) {
        let editor = EditorController()
        let scroll = editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        editor.load(text, editable: true)
        return (editor, window)
    }

    /// The one revision request asks for it: the schema offers `transcribe`; the rules say what is
    /// typed out (exactly, after the paragraph it was written beside), that instructions stay
    /// edits, that highlighter strokes are ignored and that an unreadable mark is not guessed.
    func testTheRevisionRequestAsksForHandwritingToBeTypedOut() async throws {
        XCTAssertTrue(MarkupEdit.Kind.allCases.map(\.rawValue).contains("transcribe"))
        let kinds = (((MarkupReader.revisionSchema["properties"] as? [String: Any])?["changes"] as? [String: Any])?["items"]
                     as? [String: Any]).flatMap { ($0["properties"] as? [String: Any])?["kind"] as? [String: Any] }?["enum"] as? [String]
        XCTAssertEqual(kinds?.contains("transcribe"), true, "the schema's kinds")
        let rules = MarkupReader.revisionRules
        XCTAssertTrue(rules.contains("`transcribe`, `original` is the paragraph it was written beside or under, `revised` is only the"))
        XCTAssertTrue(rules.contains("handwritten words, typed exactly as written, word for word, with no rewording, correction or"))
        XCTAssertTrue(rules.contains("Never transcribe words the note's typed text already holds."))
        XCTAssertTrue(rules.contains("instruction about the text (“expand”, “move up”, “shorter”) is carried out as an edit, elaboration,"))
        XCTAssertTrue(rules.contains("writer's highlights, not instructions: ignore them."))
        XCTAssertTrue(rules.contains("not guess: return it as kind `comment` whose rationale says what could not be read."))
        XCTAssertTrue(rules.contains("A line struck through words"), "the cut rule is unchanged")

        var captured: [String] = []
        let lock = NSLock()
        let stream: AIImageStreamingRequest = { system, _, _, _ in
            lock.withLock { captured.append(system) }
            return AsyncThrowingStream { $0.yield(#"{"summary":"Nothing.","changes":[]}"#); $0.finish() }
        }
        _ = try await MarkupReader(transport: .streaming(stream)).revise(package(), pages: [AIImage(png: Data([1]))])
        XCTAssertEqual(lock.withLock { captured }, [MarkupReader.revisionRules], "the same request, no second pipeline")
    }

    /// The stream parser takes a `transcribe` card (an unknown kind would fail to decode).
    func testTheStreamParserAcceptsATypedOutCard() throws {
        let value = package()
        let monday = try paragraph("## Monday", in: value)
        let body = try reply(summary: "Typed it out.", [change(monday, "transcribe", "Book the 9:04.", "Handwriting under Monday")])
        var parser = MarkupRevisionStreamParser()
        var cards: [MarkupEdit] = []
        var rest = Substring(body)
        while !rest.isEmpty { cards += parser.feed(String(rest.prefix(11))); rest = rest.dropFirst(11) }
        XCTAssertEqual(cards.map(\.kind), [.transcribe])
        XCTAssertEqual(cards.first?.revised, "Book the 9:04.")
    }

    /// A reply with handwriting under a heading, a cross-out, a comment, and three that must not
    /// survive (words already typed, a paragraph that isn't the note's, nothing read): the typed-out
    /// passage is kept after its heading, the cut stays a cut, and the review shows the passage as
    /// new words only.
    func testTypedOutHandwritingIsGroundedNextToEditingMarks() async throws {
        let value = package()
        let monday = try paragraph("## Monday", in: value)
        let markets = try paragraph("Markets", in: value)
        let train = try paragraph("Train", in: value)
        let body = try reply(summary: "Typed out your Monday note and cut the aside.", [
            change(monday, "transcribe", "- Pick up the rail pass\n- Call Anna about dinner", "Handwritten list under Monday"),
            change(markets, "cut", "Markets in the morning, before the crowds.", "“very early,” struck through"),
            change(monday, "transcribe", "Train to Lyon at nine.", "Words already typed"),
            ["paragraph": "¶9", "understood_mark": "note", "original": "Nowhere.", "revised": "Lost.", "kind": "transcribe", "rationale": ""],
            change(markets, "transcribe", "  ", "Smudge"),
            ["paragraph": train.label, "understood_mark": "a scribble beside the train", "original": train.text, "revised": "",
             "kind": "comment", "rationale": "I couldn't read the word written beside this line."]
        ])
        let stream: AIImageStreamingRequest = { _, _, _, _ in
            AsyncThrowingStream { continuation in
                // Arrives in pieces, as a stream does.
                var rest = Substring(body)
                while !rest.isEmpty { continuation.yield(String(rest.prefix(37))); rest = rest.dropFirst(37) }
                continuation.finish()
            }
        }
        let revision = try await MarkupReader(transport: .streaming(stream)).revise(value, pages: [AIImage(png: Data([1]))])
        XCTAssertEqual(revision.changes.map(\.kind), [.transcribe, .cut, .comment])
        let typed = revision.changes[0]
        XCTAssertEqual(typed.paragraph, monday.label)
        XCTAssertEqual(typed.action, .insertAfter)
        XCTAssertTrue(typed.appliesToNote)
        XCTAssertFalse(typed.isSuggestion)
        XCTAssertEqual(MarkupRedline.runs(for: typed), [.init(text: typed.revised, kind: .inserted)], "only new words")
        XCTAssertEqual(MarkupRedline.runs(for: revision.changes[1]),
                       MarkupRedline.diff(original: markets.text, revised: "Markets in the morning, before the crowds."))

        let controller = MarkupController()
        controller.replaceProposals(revision.changes)
        XCTAssertEqual(controller.redlineRuns(for: typed), [.init(text: typed.revised, kind: .inserted)], "the card")
    }

    /// Applied with the cut: the list goes under Monday, every other word stays where it was; a cut
    /// and a passage after the same paragraph don't conflict, nor do two passages after one.
    func testTypedOutTextGoesUnderItsParagraphWithoutTouchingTheNote() throws {
        let value = package()
        let monday = try paragraph("## Monday", in: value)
        let markets = try paragraph("Markets", in: value)
        let typed = MarkupEdit(paragraph: monday.label, understoodMark: "list under Monday", original: monday.text,
                               revised: "- Pick up the rail pass\n- Call Anna about dinner\n", kind: .transcribe, rationale: "")
        let cut = MarkupEdit(paragraph: markets.label, understoodMark: "struck", original: markets.text,
                             revised: "Markets in the morning, before the crowds.", kind: .cut, rationale: "")
        let expected = """
        # Trip plan

        ## Monday

        - Pick up the rail pass
        - Call Anna about dinner

        Train to Lyon at nine.

        ## Tuesday

        Markets in the morning, before the crowds.
        """
        let plan = MarkupApply.plan([cut, typed], package: value, currentText: note)
        XCTAssertTrue(plan.conflicts.isEmpty)
        XCTAssertEqual(MarkupApply.applying(plan.changes, to: note), expected)

        // Written under the last paragraph, which is also cut: added at the note's end.
        let end = MarkupEdit(paragraph: markets.label, understoodMark: "below the text", original: markets.text,
                             revised: "Dinner at Anna's.", kind: .transcribe, rationale: "")
        let both = MarkupApply.plan([cut, end], package: value, currentText: note)
        XCTAssertTrue(both.conflicts.isEmpty, "an edit and a passage after the same paragraph")
        XCTAssertTrue(MarkupApply.applying(both.changes, to: note).hasSuffix("Markets in the morning, before the crowds.\n\nDinner at Anna's."))

        // Two passages after one paragraph read in the order Claude gave them.
        let second = MarkupEdit(paragraph: monday.label, understoodMark: "second note", original: monday.text,
                                revised: "Pack the charger.", kind: .transcribe, rationale: "")
        let two = MarkupApply.plan([typed, second], package: value, currentText: note)
        XCTAssertTrue(two.conflicts.isEmpty)
        XCTAssertTrue(MarkupApply.applying(two.changes, to: note)
            .contains("## Monday\n\n- Pick up the rail pass\n- Call Anna about dinner\n\nPack the charger.\n\nTrain"))

        // The paragraph it was written beside changed meanwhile: a conflict, never forced.
        let edited = note.replacingOccurrences(of: "## Monday", with: "## Monday (holiday)")
        let stale = MarkupApply.plan([typed], package: value, currentText: edited)
        XCTAssertTrue(stale.changes.isEmpty)
        XCTAssertEqual(stale.conflicts.map(\.id), [typed.id])
    }

    /// Applying in the editor is one undo step that replaces only the changed spans: a caret after
    /// them moves with its words, a selection before them stays as it was.
    func testApplyingKeepsTheCaretAndTheSelectionAndIsOneUndoStep() throws {
        let value = package()
        let monday = try paragraph("## Monday", in: value)
        let markets = try paragraph("Markets", in: value)
        let typed = MarkupEdit(paragraph: monday.label, understoodMark: "note", original: monday.text,
                               revised: "Pack the charger.", kind: .transcribe, rationale: "")
        let cut = MarkupEdit(paragraph: markets.label, understoodMark: "struck", original: markets.text,
                             revised: "Markets in the morning, before the crowds.", kind: .cut, rationale: "")
        let plan = MarkupApply.plan([typed, cut], package: value, currentText: note)

        let (editor, window) = offscreenEditor(note)
        defer { window.close() }
        let tv = try XCTUnwrap(editor.textView)
        // The caret inside “Lyon” (between the two changes).
        let lyon = (note as NSString).range(of: "Lyon")
        tv.setSelectedRange(NSRange(location: lyon.location + 2, length: 0))
        XCTAssertTrue(MarkupApply.applyAll(plan, to: editor))
        let after = editor.text as NSString
        XCTAssertTrue(editor.text.contains("## Monday\n\nPack the charger.\n\nTrain to Lyon"))
        XCTAssertTrue(editor.text.hasSuffix("Markets in the morning, before the crowds."))
        XCTAssertEqual(tv.selectedRange(), NSRange(location: after.range(of: "Lyon").location + 2, length: 0), "the caret stays in its word")
        XCTAssertEqual(tv.undoManager?.undoActionName, "Apply Markup")
        tv.undoManager?.undo()
        XCTAssertEqual(editor.text, note, "one undo step")

        // A selection above both changes is kept exactly.
        let trip = (note as NSString).range(of: "Trip plan")
        tv.setSelectedRange(trip)
        XCTAssertTrue(MarkupApply.applyAll(MarkupApply.plan([typed, cut], package: value, currentText: editor.text), to: editor))
        XCTAssertEqual(tv.selectedRange(), trip, "the selection is where it was")
    }

    /// The whole path on a note's markup through the review: the injected stream proposes the
    /// typed-out passage; Accept All types it into the open note and saves it; the markup stays the
    /// note's. Accept All after a card was accepted doesn't plan that card again.
    func testAcceptAllTypesHandwritingIntoTheNote() async throws {
        let library = FileManager.default.temporaryDirectory.appendingPathComponent("ec-transcribe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: library) }
        try Data(note.utf8).write(to: library.appendingPathComponent("trip.md"))
        var value = package()
        value.pageImages = ["page-1.png"]
        let monday = try paragraph("## Monday", in: value)
        let train = try paragraph("Train", in: value)
        let body = try reply(summary: "Typed out the Monday note.", [
            change(monday, "transcribe", "Book the 9:04, not the 9:40.", "Handwriting under Monday"),
            change(train, "edit", "Train to Lyon at ten.", "nine → ten")
        ])
        let model = AppModel(lock: AppLock(enabled: false), preferenceMirror: nil, markupRevisionRequest: {
            { _, _, _, _ in AsyncThrowingStream { $0.yield(body); $0.finish() } }
        })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        // The editor in a window, as in the app (its text view applies the changes).
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = model.editor.makeScrollView()
        defer { window.close() }
        await model.openLibrary(library, persist: false)
        model.selectedSheet = "trip.md"
        for _ in 0..<300 where model.editor.text != note { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.editor.text, note)
        let store = MarkupStore.root(in: library)
        try MarkupStore.write(value, in: store)
        try Data([1]).write(to: MarkupStore.folder(id: value.id, in: store).appendingPathComponent("page-1.png"))
        model.markup.reload()
        await model.markup.waitForReload()

        model.reviseMarkup(value)
        while model.markup.isReading { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(Set(model.markup.proposals.map(\.kind)), [.edit, .transcribe])
        let edit = try XCTUnwrap(model.markup.proposals.first { $0.kind == .edit })
        XCTAssertTrue(model.acceptMarkupEdit(edit, package: value))
        model.acceptAllMarkup()
        XCTAssertFalse(model.markup.conflicts.contains(edit.id), "the accepted card is not planned again")
        XCTAssertTrue(model.editor.text.contains("## Monday\n\nBook the 9:04, not the 9:40.\n\nTrain to Lyon at ten."))
        XCTAssertTrue(model.editor.text.hasPrefix("# Trip plan\n\n## Monday"), "nothing before it changed")
        XCTAssertEqual(model.markup.result, "Applied 2 of 2 changes")
        let saved = try String(contentsOf: library.appendingPathComponent("trip.md"), encoding: .utf8)
        XCTAssertTrue(saved.contains("Book the 9:04, not the 9:40."), "saved to the note's file")
        XCTAssertEqual(MarkupStore.load(id: value.id, in: store)?.state, .waiting, "the markup is kept")
    }
}
