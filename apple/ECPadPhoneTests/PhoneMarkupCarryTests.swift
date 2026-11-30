import PencilKit
import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// Done in Mark Up hands the pen marks to Claude (2026-11-17; Eddie: “when i markup a note in
/// markdown, claude should implement my changes, for example if i cross something out or leave a
/// note”): Done hands your pen marks to Claude, who carries them out in the note; highlights stay
/// highlights; Undo puts it back. The real editor and Mark Up canvas in the host app, a temp
/// library and a stand-in stream: no request reaches Claude.
@MainActor
final class PhoneMarkupCarryTests: XCTestCase {
    private static let note = """
    # Plan

    The first paragraph has enough words for a ring and a cut, very early indeed.

    The second paragraph holds another mark that Claude leaves alone.

    The third paragraph is where the caret waits while Claude works.
    """

    /// Claude, standing in: each request is held open until the test answers it.
    final class StandInClaude: @unchecked Sendable {
        private let lock = NSLock()
        private var held: [AsyncThrowingStream<String, Error>.Continuation] = []
        private var count = 0
        var requests: Int { lock.withLock { count } }

        var request: AIImageStreamingRequest {
            { [self] _, _, images, _ in
                XCTAssertFalse(images.isEmpty, "the note's pictures")
                return AsyncThrowingStream { continuation in
                    self.lock.withLock {
                        self.count += 1
                        self.held.append(continuation)
                    }
                }
            }
        }

        func answer(_ body: String) {
            guard let next = lock.withLock({ held.isEmpty ? nil : held.removeFirst() }) else { return XCTFail("no request to answer") }
            // In pieces, as a stream arrives.
            var rest = Substring(body)
            while !rest.isEmpty { next.yield(String(rest.prefix(41))); rest = rest.dropFirst(41) }
            next.finish()
        }

        func fail() {
            guard let next = lock.withLock({ held.isEmpty ? nil : held.removeFirst() }) else { return XCTFail("no request to fail") }
            next.finish(throwing: LibraryAIError.http(529))
        }
    }

    private func wait(_ what: String, timeout: TimeInterval = 20, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < end else { return XCTFail("timed out: \(what)") }
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    private func paragraph(_ prefix: String, in model: AppModel) throws -> MarkupParagraph {
        let paragraphs = MarkupParagraph.numbered(MarginParagraphs.blocks(model.editor.text, path: "note.md"))
        return try XCTUnwrap(paragraphs.first { $0.text.hasPrefix(prefix) })
    }

    private func pen(_ points: [CGPoint]) -> PKStroke {
        let path = points.enumerated().map { index, point in
            PKStrokePoint(location: point, timeOffset: Double(index) * 0.02, size: CGSize(width: 3, height: 3),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: path, creationDate: Date()))
    }

    /// Mark Up on the note with `ink(paragraphs, layout)` drawn, then Done.
    private func markUp(_ model: AppModel, _ editor: PhoneEditorHarness,
                        ink: (MarkupOverlayCanvas, MarkupInkLayout) -> PKDrawing) throws {
        model.markUpCurrentNote()
        editor.settle(0.3)
        let overlay = try XCTUnwrap(model.editor.markupOverlay, "Mark Up is on")
        let layout = try XCTUnwrap(overlay.layout)
        overlay.replaceInk(ink(overlay, layout))
        editor.settle()
        model.doneMarkUp()
        editor.settle(0.2)
    }

    /// The sample ink (a pen ring round the first paragraph's first words, a pen mark in each
    /// margin beside it, a highlighter stroke along its first line) and a pen stroke through the
    /// second paragraph.
    private func penAndHighlight(_ model: AppModel) -> (MarkupOverlayCanvas, MarkupInkLayout) -> PKDrawing {
        { overlay, layout in
            let sample = MarkupInkAnchoring.sampleInk(paragraphs: overlay.paragraphs, layout: layout)
            let second = overlay.paragraphs.first { $0.text.hasPrefix("The second") }!
            let line = layout.usedLine(of: second.location + 4)
            return PKDrawing(strokes: sample.strokes + [self.pen([CGPoint(x: 20, y: line.midY), CGPoint(x: 140, y: line.midY + 2)])])
        }
    }

    private func reply(_ summary: String, _ changes: [[String: String]]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: ["summary": summary, "changes": changes], options: [.sortedKeys]),
               as: UTF8.self)
    }

    private func change(_ paragraph: MarkupParagraph, _ kind: String, _ revised: String, _ mark: String,
                        rationale: String = "Read from the page.") -> [String: String] {
        ["paragraph": paragraph.label, "understood_mark": mark, "original": paragraph.text, "revised": revised,
         "kind": kind, "rationale": rationale]
    }

    private func line(_ model: AppModel) -> MarkupCarryLine? { model.markupCarryLine(for: "note.md")?.line }

    private func strokes(_ package: MarkupPackage?, on paragraph: MarkupParagraph) throws -> [PKInk.InkType] {
        let groups = try XCTUnwrap(package?.overlay?.groups).filter { $0.paragraph == paragraph.id }
        return try groups.flatMap { try PKDrawing(data: $0.drawing).strokes.map(\.ink.inkType) }
    }

    /// Done with pen ink: one read, the note stays editable with its ink while Claude reads and the
    /// footer says so; the returned cut and typed-out passage go in as one undo step (the caret
    /// stays in its word, the file is saved, History keeps the text before); that paragraph's pen
    /// strokes go in the same turn, its highlighter stroke and the other paragraph's mark stay; the
    /// line says what was done. Undo puts back the text and the ink, unread again.
    func testDoneCarriesOutThePenMarksAndUndoPutsThemBack() async throws {
        let editor = try await PhoneEditorHarness.withModel(Self.note)
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        let claude = StandInClaude()
        model.markupRevisionRequest = { claude.request }
        let library = try XCTUnwrap(model.libraryURL)
        let first = try paragraph("The first", in: model), second = try paragraph("The second", in: model)

        try markUp(model, editor, ink: penAndHighlight(model))
        XCTAssertFalse(model.isMarkingUp)
        XCTAssertEqual(line(model), .reading, "“Claude is reading your marks…”")
        XCTAssertTrue(editor.view.isEditable, "the note is the normal editable note")
        XCTAssertEqual(model.editor.text, Self.note)
        let before = try XCTUnwrap(model.markup.noteMarkup(for: "note.md"))
        XCTAssertTrue(before.needsReading)
        XCTAssertEqual(model.editor.markupInkSource?.overlay.groups, before.overlay?.groups, "the ink still shown")
        XCTAssertNil(model.markup.reviewPackage, "no review opens by itself")
        try await wait("the request") { claude.requests == 1 }

        // He keeps working while Claude reads: the caret in the third paragraph.
        let caretWord = (Self.note as NSString).range(of: "caret")
        editor.placeCaret(caretWord.location + 2)

        let third = try paragraph("The third", in: model)
        claude.answer(try reply("Cut the aside and typed out your margin note.", [
            change(first, "cut", "The first paragraph has enough words for a ring and a cut.", "“, very early indeed” struck through"),
            change(first, "transcribe", "Typed from the margin.", "Handwriting beside the first paragraph"),
            change(second, "comment", "", "a question mark", rationale: "It stays: it is the note's only example."),
            change(third, "suggestion", "The third paragraph is where the caret waits.", "Suggestion")
        ]))
        try await wait("carried out") { self.line(model) != .reading }
        XCTAssertEqual(line(model), .made(changes: 2, answers: 1, notApplied: 0))
        XCTAssertEqual(line(model)?.text, "Claude made 2 changes · 1 answer")
        XCTAssertEqual(line(model)?.actions, [.undo, .review])
        let expected = Self.note.replacingOccurrences(
            of: "The first paragraph has enough words for a ring and a cut, very early indeed.",
            with: "The first paragraph has enough words for a ring and a cut.\n\nTyped from the margin.")
        XCTAssertEqual(model.editor.text, expected, "the cut and the typed-out words; the suggestion and the answer are not inserted")
        XCTAssertEqual(claude.requests, 1)
        let caretNow = (expected as NSString).range(of: "caret")
        XCTAssertEqual(editor.view.selectedRange, NSRange(location: caretNow.location + 2, length: 0), "the caret stays in its word")
        XCTAssertEqual(editor.view.undoManager?.undoActionName, MarkupApply.undoName)
        XCTAssertEqual(try String(contentsOf: library.appendingPathComponent("note.md"), encoding: .utf8), expected, "saved")
        model.openHistory()
        XCTAssertTrue(model.historyVersions.contains { $0.reason == .beforeClaudeEdit }, "History keeps the text before")
        model.phonePath = []
        model.showHistorySheet = false

        let after = try XCTUnwrap(model.markup.noteMarkup(for: "note.md"))
        XCTAssertEqual(try strokes(after, on: first), [.marker], "the changed paragraph's pen marks go; its highlight stays")
        XCTAssertEqual(try strokes(after, on: second), [.pen], "the other paragraph's mark stays")
        XCTAssertFalse(after.needsReading, "read")
        XCTAssertEqual(after.readInk, after.penInkFingerprint)
        XCTAssertEqual(model.editor.markupInkSource?.overlay.groups, after.overlay?.groups, "the shown ink, in the same turn")
        XCTAssertEqual(MarkupStore.load(id: after.id, in: MarkupStore.root(in: library))?.overlay?.groups, after.overlay?.groups)

        // Undo: the text and the ink as they were, the marks unread again.
        let id = try XCTUnwrap(model.markupCarryLine(for: "note.md")?.id)
        model.markupCarryAction(.undo, id: id)
        XCTAssertEqual(model.editor.text, Self.note)
        XCTAssertNil(line(model))
        let restored = try XCTUnwrap(model.markup.noteMarkup(for: "note.md"))
        XCTAssertEqual(restored.overlay?.groups, before.overlay?.groups, "the ink as it was")
        XCTAssertTrue(restored.needsReading, "unread again")
        XCTAssertEqual(model.editor.markupInkSource?.overlay.groups, before.overlay?.groups, "shown again")
        XCTAssertEqual(try String(contentsOf: library.appendingPathComponent("note.md"), encoding: .utf8), Self.note)
    }

    /// Only a highlighter stroke: Done asks nothing. Pen ink read once: Done again with the same ink
    /// asks nothing; a line with nothing to see goes by itself. Typing takes a finished line away.
    func testDoneAsksOnlyForPenInkNotYetRead() async throws {
        let editor = try await PhoneEditorHarness.withModel(Self.note)
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        let claude = StandInClaude()
        model.markupRevisionRequest = { claude.request }

        try markUp(model, editor) { overlay, layout in
            PKDrawing(strokes: MarkupInkAnchoring.sampleInk(paragraphs: overlay.paragraphs, layout: layout).strokes
                .filter { $0.ink.inkType == .marker })
        }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(claude.requests, 0, "a highlight is not a mark for Claude")
        XCTAssertNil(line(model))
        XCTAssertNotNil(model.markup.noteMarkup(for: "note.md"), "the highlight is kept")

        try markUp(model, editor, ink: penAndHighlight(model))
        try await wait("the request") { claude.requests == 1 }
        claude.answer(#"{"summary":"Nothing here asks for a change.","changes":[]}"#)
        try await wait("read") { self.line(model) != .reading }
        XCTAssertEqual(line(model)?.text, "Claude found nothing to change")
        XCTAssertEqual(line(model)?.actions, [])
        XCTAssertEqual(model.editor.text, Self.note)
        XCTAssertFalse(try XCTUnwrap(model.markup.noteMarkup(for: "note.md")).needsReading)
        try await wait("the line goes by itself", timeout: 10) { self.line(model) == nil }

        // Mark Up again, nothing drawn: Done asks nothing.
        model.markUpCurrentNote()
        editor.settle(0.3)
        model.doneMarkUp()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(claude.requests, 1, "unchanged pen ink is read once")
        XCTAssertNil(line(model))
    }

    /// A failing stream changes nothing: text and ink stay, the marks unread, the line offers Try
    /// Again, which reads them again. No Claude key: the line says to add one and Settings opens
    /// Settings › Claude.
    func testAFailedReadChangesNothingAndOffersTryAgain() async throws {
        let editor = try await PhoneEditorHarness.withModel(Self.note)
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        let claude = StandInClaude()
        model.markupRevisionRequest = { claude.request }
        let first = try paragraph("The first", in: model)

        try markUp(model, editor, ink: penAndHighlight(model))
        let before = try XCTUnwrap(model.markup.noteMarkup(for: "note.md"))
        try await wait("the request") { claude.requests == 1 }
        claude.fail()
        try await wait("failed") { self.line(model) == .failed }
        XCTAssertEqual(line(model)?.text, "Couldn't read your marks")
        XCTAssertEqual(line(model)?.actions, [.tryAgain])
        XCTAssertEqual(model.editor.text, Self.note)
        XCTAssertEqual(model.markup.noteMarkup(for: "note.md")?.overlay?.groups, before.overlay?.groups)
        XCTAssertTrue(try XCTUnwrap(model.markup.noteMarkup(for: "note.md")).needsReading, "still unread")

        model.markupCarryAction(.tryAgain, id: try XCTUnwrap(model.markupCarryLine(for: "note.md")?.id))
        XCTAssertEqual(line(model), .reading)
        try await wait("asked again") { claude.requests == 2 }
        claude.answer(try reply("Cut the aside.", [
            change(first, "cut", "The first paragraph has enough words for a ring and a cut.", "struck")
        ]))
        try await wait("carried out") { self.line(model) != .reading }
        XCTAssertEqual(line(model)?.text, "Claude made 1 change")

        // A finished line goes when he types.
        editor.placeCaret((model.editor.text as NSString).length)
        editor.type("!")
        XCTAssertNil(line(model), "typing takes the line away")

        // No key.
        model.markupRevisionRequest = { nil }
        try markUp(model, editor) { overlay, layout in
            let line = layout.usedLine(of: overlay.paragraphs.last!.location)
            return PKDrawing(strokes: [self.pen([CGPoint(x: 10, y: line.midY), CGPoint(x: 90, y: line.midY)])])
        }
        XCTAssertEqual(line(model), .needsKey)
        XCTAssertEqual(line(model)?.text, "Add a Claude key to carry out marks")
        model.markupCarryAction(.settings, id: try XCTUnwrap(model.markupCarryLine(for: "note.md")?.id))
        XCTAssertTrue(model.showSettings, "Settings opens")
        XCTAssertEqual(UserDefaults.standard.string(forKey: SettingsPane.storageKey), SettingsPane.claude.rawValue, "on Claude")
        XCTAssertNil(line(model))
        model.showSettings = false
    }

    /// Mark Up entered again before the answer lands stops that read (its answer changes nothing);
    /// the next Done sends the marks again.
    func testMarkingUpAgainCancelsTheRead() async throws {
        let editor = try await PhoneEditorHarness.withModel(Self.note)
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        let claude = StandInClaude()
        model.markupRevisionRequest = { claude.request }
        let first = try paragraph("The first", in: model)

        try markUp(model, editor, ink: penAndHighlight(model))
        try await wait("the request") { claude.requests == 1 }
        model.markUpCurrentNote()
        editor.settle(0.3)
        XCTAssertTrue(model.isMarkingUp)
        XCTAssertNil(line(model), "the read stopped")
        claude.answer(try reply("Cut.", [change(first, "cut", "The first paragraph has enough words for a ring and a cut.", "struck")]))
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(model.editor.text, Self.note, "its answer changes nothing")
        model.doneMarkUp()
        try await wait("sent again") { claude.requests == 2 }
        XCTAssertEqual(line(model), .reading)
    }

    /// Another note opened before the answer lands: nothing is applied to either note; back on
    /// the marked note the answer is carried out, with its line.
    func testAnAnswerForANoteNotOpenWaitsForIt() async throws {
        let editor = try await PhoneEditorHarness.withModel(Self.note)
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        let claude = StandInClaude()
        model.markupRevisionRequest = { claude.request }
        let library = try XCTUnwrap(model.libraryURL)
        let other = "# Other\n\nA different note entirely."
        try Data(other.utf8).write(to: library.appendingPathComponent("other.md"))
        let first = try paragraph("The first", in: model)

        try markUp(model, editor, ink: penAndHighlight(model))
        try await wait("the request") { claude.requests == 1 }
        model.selectedSheet = "other.md"
        try await wait("the other note") { model.editor.text == other }
        claude.answer(try reply("Cut.", [change(first, "cut", "The first paragraph has enough words for a ring and a cut.", "struck")]))
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(model.editor.text, other, "nothing applied to the note on screen")
        XCTAssertEqual(try String(contentsOf: library.appendingPathComponent("note.md"), encoding: .utf8), Self.note, "nor to the file")
        XCTAssertNil(model.markupCarryLine(for: "other.md"))

        model.selectedSheet = "note.md"
        try await wait("back on the note") { model.openSheet?.path == "note.md" && model.editor.text != other }
        try await wait("carried out") { self.line(model) != .reading && self.line(model) != nil }
        XCTAssertEqual(line(model)?.text, "Claude made 1 change")
        XCTAssertTrue(model.editor.text.contains("The first paragraph has enough words for a ring and a cut.\n\nThe second"))
        XCTAssertEqual(claude.requests, 1)
    }

    /// A project's Claude Code note opened in the editor: Done carries its marks out the same way,
    /// written to its file in the project.
    func testAClaudeCodeNoteIsCarriedOutLikeANote() async throws {
        let path = "Projects/Pricing/Claude Code/plan.md"
        let editor = try await PhoneEditorHarness.withModel(Self.note, path: path)
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        XCTAssertTrue(model.isClaudeCodeNoteOpen)
        let claude = StandInClaude()
        model.markupRevisionRequest = { claude.request }
        let paragraphs = MarkupParagraph.numbered(MarginParagraphs.blocks(model.editor.text, path: path))
        let first = try XCTUnwrap(paragraphs.first { $0.text.hasPrefix("The first") })

        try markUp(model, editor, ink: penAndHighlight(model))
        XCTAssertEqual(model.markupCarryLine(for: path)?.line, .reading)
        try await wait("the request") { claude.requests == 1 }
        claude.answer(try reply("Typed it out.", [change(first, "transcribe", "Typed from the margin.", "handwriting")]))
        try await wait("carried out") { model.markupCarryLine(for: path)?.line != .reading }
        XCTAssertEqual(model.markupCarryLine(for: path)?.line.text, "Claude made 1 change")
        let saved = try String(contentsOf: try XCTUnwrap(model.libraryURL).appendingPathComponent(path), encoding: .utf8)
        XCTAssertTrue(saved.contains("very early indeed.\n\nTyped from the margin.\n\nThe second"), "saved to the Claude Code note")
    }

    /// Review after Done: the review opens in its usual place showing what was done; applied cards
    /// say Applied with nothing to accept, a comment is its answer, a suggestion can still be
    /// checked and accepted.
    func testReviewShowsWhatWasDone() async throws {
        let editor = try await PhoneEditorHarness.withModel(Self.note)
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        let claude = StandInClaude()
        model.markupRevisionRequest = { claude.request }
        let first = try paragraph("The first", in: model), second = try paragraph("The second", in: model)
        let third = try paragraph("The third", in: model)

        try markUp(model, editor, ink: penAndHighlight(model))
        try await wait("the request") { claude.requests == 1 }
        claude.answer(try reply("Cut the aside.", [
            change(first, "cut", "The first paragraph has enough words for a ring and a cut.", "struck"),
            change(second, "comment", "", "why?", rationale: "Because it is the only example."),
            change(third, "suggestion", "The third paragraph is where the caret waits.", "Suggestion")
        ]))
        try await wait("carried out") { self.line(model) != .reading }
        model.markupCarryAction(.review, id: try XCTUnwrap(model.markupCarryLine(for: "note.md")?.id))
        XCTAssertNil(line(model), "tapping one takes the line away")
        XCTAssertNotNil(model.markup.reviewPackage, "the review")
        XCTAssertTrue(model.markup.reviewIsCarriedOut)
        let cut = try XCTUnwrap(model.markup.proposals.first { $0.kind == .cut })
        let suggestion = try XCTUnwrap(model.markup.proposals.first { $0.kind == .suggestion })
        XCTAssertTrue(model.markup.accepted.contains(cut.id), "applied")
        XCTAssertFalse(model.markup.accepted.contains(suggestion.id))

        model.markup.selectedSuggestions.insert(suggestion.id)
        XCTAssertTrue(model.acceptMarkupEdit(suggestion, package: try XCTUnwrap(model.markup.reviewPackage)))
        XCTAssertTrue(model.editor.text.hasSuffix("The third paragraph is where the caret waits."))
        XCTAssertTrue(model.editor.text.contains("The first paragraph has enough words for a ring and a cut.\n\nThe second"))
        model.closeMarkupReview()
        XCTAssertFalse(model.markup.reviewIsCarriedOut)
    }

    /// The footer line in its three main states, light and dark, in the real `NotePane` as tall
    /// as the space above the keyboard: the editor's frame never moves when it comes and goes.
    /// `apple/build/snapshots/markup-carry-line-{reading,made,failed}-{light,dark}.png`.
    func testFooterLineSnapshots() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-carry-line-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(Self.note.utf8).write(to: root.appendingPathComponent("note.md"))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        model.markupRevisionRequest = { nil }
        model.isFocus = false
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; model.libraryAI.cancel() }
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 480)
        let host = UIHostingController(rootView: NotePane().environment(model).environment(\.phoneLayout, true)
            .environment(\.theme, .standard))
        window.rootViewController = host
        window.makeKeyAndVisible()
        await model.openLibrary(root, persist: false)
        model.selectedSheet = "note.md"
        // The editor's view comes with the render after the note opens.
        for _ in 0..<300 where model.editor.text != Self.note || model.editor.textView == nil { try await Task.sleep(for: .milliseconds(10)) }
        let view = try XCTUnwrap(model.editor.textView)
        func frame() async throws -> CGRect {
            try await Task.sleep(for: .milliseconds(450))
            host.view.layoutIfNeeded()
            return view.convert(view.bounds, to: window)
        }
        let plain = try await frame()
        let package = MarkupPackage.overlay(id: "shot", notePath: "note.md", text: Self.note)
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("build/snapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let result = MarkupCarryResult(revision: MarkupRevision(summary: "", changes: []), applied: [], conflicts: [],
                                       line: .made(changes: 3, answers: 1, notApplied: 0), before: nil)
        let states: [(String, MarkupCarry.Phase)] = [("reading", .reading), ("made", .done(result)), ("failed", .failed)]
        for style in [UIUserInterfaceStyle.light, .dark] {
            window.overrideUserInterfaceStyle = style
            for (name, phase) in states {
                model.markup.carries["shot"] = MarkupCarry(package: package, pen: nil, phase: phase,
                                                           editCount: model.editor.storage.characterEditCount)
                let shown = try await frame()
                XCTAssertEqual(shown, plain, "\(name): the editor's frame")
                let png = UIGraphicsImageRenderer(bounds: window.bounds).pngData { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                try png.write(to: directory.appendingPathComponent("markup-carry-line-\(name)-\(style == .dark ? "dark" : "light").png"))
            }
            model.markup.carries = [:]
            let gone = try await frame()
            XCTAssertEqual(gone, plain, "and when it goes")
        }
    }
}
