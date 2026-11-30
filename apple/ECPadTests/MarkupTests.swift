import AppKit
import CoreImage
import PDFKit
import PencilKit
import SwiftUI
import Vision
import XCTest

@MainActor
final class MarkupTests: XCTestCase {
    actor BatchProbe {
        var active = 0
        var maximum = 0
        func started() { active += 1; maximum = max(maximum, active) }
        func finished() { active -= 1 }
    }

    private var root: URL!
    private let created = Date(timeIntervalSince1970: 1_800_000_000)
    private let note = """
    # Field Notes

    The first paragraph has enough words to stand on its own and receive a handwritten correction.

    The second paragraph is deliberately short.
    """

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-markup-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func package(id: String = "abc123") -> MarkupPackage {
        MarkupPackage.make(id: id, notePath: "Ideas/field-notes.md", text: note, created: created)
    }

    /// iPad / iPhone Duo inner display: the review sits beside the note only while the note keeps an
    /// iPhone's width; the Duo's 669 pt inner display (even with the columns hidden) gets the sheet.
    func testTheReviewPanelYieldsToASheetOnNarrowRegularWidths() {
        let theme = Theme.standard
        XCTAssertFalse(theme.markupReviewFitsBeside(detailWidth: 669), "the Duo's inner display, columns hidden")
        XCTAssertFalse(theme.markupReviewFitsBeside(detailWidth: 429), "the Duo's inner display beside the sidebar")
        XCTAssertFalse(theme.markupReviewFitsBeside(detailWidth: 660), "an 11 inch iPad in landscape with sidebar and list")
        XCTAssertTrue(theme.markupReviewFitsBeside(detailWidth: 846), "a 13 inch iPad in landscape with sidebar and list")
        let edge = theme.markupReviewMinNoteWidth + theme.markupReviewPanelWidth + theme.glassBorderWidth
        XCTAssertTrue(theme.markupReviewFitsBeside(detailWidth: edge))
        XCTAssertFalse(theme.markupReviewFitsBeside(detailWidth: edge - 1))
        XCTAssertTrue(theme.markupReviewFitsBeside(detailWidth: .infinity), "unmeasured: beside, as before")
    }

    func testSidecarRoundTripPreservesExactTextAndParagraphMap() throws {
        var value = package()
        value.typedComments = ["legacy typed note"]
        try MarkupStore.write(value, in: root, coordinated: false)
        let loaded = try XCTUnwrap(MarkupStore.load(id: value.id, in: root))
        XCTAssertEqual(loaded, value)
        XCTAssertEqual(loaded.noteText, note)
        XCTAssertEqual(loaded.typedComments, ["legacy typed note"])
        XCTAssertEqual(loaded.paragraphs.map(\.label), ["¶1", "¶2", "¶3"])
        XCTAssertEqual(MarkupStore.folder(id: value.id, in: root).lastPathComponent, value.id)
    }

    func testPencilSavePathNeedsOnlyDrawingsAndFlattenedPages() throws {
        let controller = MarkupController()
        XCTAssertThrowsError(try controller.saveAnnotatedPages([], for: package())) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileNoSuchFile)
        }
    }

    func testPDFHasPagesParagraphNumbersFooterAndDecodableQR() throws {
        let value = package(id: "roundtrip-42")
        let data = try MarkupDocument.render(value)
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertGreaterThanOrEqual(pdf.pageCount, 1)
        let text = (0..<pdf.pageCount).compactMap { pdf.page(at: $0)?.string }.joined(separator: "\n")
        XCTAssertTrue(text.contains("¶1"))
        XCTAssertTrue(text.contains("JC Pad markup · roundtrip-42 · page 1/"))

        let page = try XCTUnwrap(pdf.page(at: 0))
        let rep = try render(page)
        let cg = try XCTUnwrap(rep.cgImage)
        XCTAssertEqual(MarkupScanner.detectID(cg), value.id)

        try FileManager.default.createDirectory(at: EditorSnapshotTests.snapshotDir, withIntermediateDirectories: true)
        let snapshot = EditorSnapshotTests.snapshotDir.appendingPathComponent("markup-pdf-page.png")
        try rep.representation(using: .png, properties: [:])?.write(to: snapshot)
        print("snapshot: \(snapshot.path)")
    }

    func testProviderVisionPayloadsUseDocumentedImageBlocks() throws {
        let png = Data([0, 1, 2, 3])
        let anthropic = try AIClient(apiKey: "test", model: "claude-test").makeVisionRequest(
            system: "rules", input: "note", images: [AIImage(png: png)], outputSchema: MarkupReader.schema
        )
        let aBody = try body(anthropic)
        let messages = try XCTUnwrap(aBody["messages"] as? [[String: Any]])
        let content = try XCTUnwrap(messages.first?["content"] as? [[String: Any]])
        XCTAssertEqual(content.map { $0["type"] as? String }, ["text", "image"])
        XCTAssertEqual((content[0]["cache_control"] as? [String: String])?["type"], "ephemeral")
        XCTAssertEqual((content[1]["source"] as? [String: Any])?["media_type"] as? String, "image/png")
        XCTAssertEqual((content[1]["source"] as? [String: Any])?["data"] as? String, png.base64EncodedString())

        let google = try GeminiClient(apiKey: "test", model: "gemini-test").makeVisionRequest(
            system: "rules", input: "note", images: [AIImage(png: png)], outputSchema: MarkupReader.schema
        )
        let gBody = try body(google)
        let contents = try XCTUnwrap(gBody["contents"] as? [[String: Any]])
        let parts = try XCTUnwrap(contents.first?["parts"] as? [[String: Any]])
        XCTAssertEqual(parts.first?["text"] as? String, "note")
        XCTAssertEqual((parts[1]["inline_data"] as? [String: Any])?["mime_type"] as? String, "image/png")
        XCTAssertEqual((parts[1]["inline_data"] as? [String: Any])?["data"] as? String, png.base64EncodedString())
    }

    func testMarkupSchemasUseTheSharedStrictObjectShape() throws {
        XCTAssertEqual(MarkupReader.revisionSchema["required"] as? [String], ["changes", "summary"])
        let properties = try XCTUnwrap(MarkupReader.revisionSchema["properties"] as? [String: Any])
        let changes = try XCTUnwrap(properties["changes"] as? [String: Any])
        let edit = try XCTUnwrap(changes["items"] as? [String: Any])
        XCTAssertEqual(edit["additionalProperties"] as? Bool, false)
        XCTAssertEqual(edit["required"] as? [String],
                       ["kind", "original", "paragraph", "rationale", "revised", "understood_mark"])
    }

    func testRouterSelectsTheVisionTransportForBothProviders() async throws {
        var providers: [AIProvider] = []
        let router = AIRouter(key: { _ in "synthetic" }, transport: { provider, _, _ in
            providers.append(provider)
            return AITransport(generate: { _, _, _ in "" },
                               stream: { _, _, _ in AsyncThrowingStream { $0.finish() } },
                               live: { _ in AsyncThrowingStream { $0.finish() } },
                               vision: { _, _, images, _ in "\(images.count)" })
        })
        let image = AIImage(png: Data([1]))
        let anthropic = try await router.vision(model: "claude-opus-5-5")?("s", "i", [image], nil)
        let google = try await router.vision(model: "gemini-4-argon")?("s", "i", [image], nil)
        XCTAssertEqual(anthropic, "1")
        XCTAssertEqual(google, "1")
        XCTAssertEqual(providers, [.anthropic, .google])
    }

    func testReaderCapsPagesBuildsRulesAndRejectsUngroundedReplace() async throws {
        let value = package()
        var capturedSystem = ""
        var capturedInput = ""
        var capturedCount = 0
        let reply = #"{"edits":[{"paragraph":"¶2","action":"replace","before":"not in the note","after":"new","note":"rewrite"},{"paragraph":"¶3","action":"comment","before":"","after":"","note":"unclear: maybe cut"}]}"#
        let reader = MarkupReader(transport: .structured { system, input, images, _ in
            capturedSystem = system
            capturedInput = input
            capturedCount = images.count
            return reply
        })
        let result = try await reader.read(value, pages: Array(repeating: AIImage(png: Data([1])), count: 10))
        XCTAssertEqual(capturedCount, 8)
        XCTAssertTrue(capturedSystem.contains("strikethroughs"))
        XCTAssertTrue(capturedSystem.contains("ambiguous"))
        XCTAssertTrue(capturedInput.contains("<paragraph id=\"¶1\">"))
        XCTAssertEqual(result, [MarkupEdit(paragraph: "¶3", action: .comment, before: "", after: "", note: "unclear: maybe cut")])
    }

    func testRevisionStreamParsesCardsAsChunksArriveAndToleratesNoise() throws {
        var parser = MarkupRevisionStreamParser()
        XCTAssertEqual(parser.feed("preface that is not JSON {\"summary\":\"I tightened the opening and expanded the reason.\",\"changes\":[{\"paragraph\":\"¶2\",\"understood_mark\":\"say more\",\"original\":\"The first paragraph has enough words to stand on its own and receive a handwritten correction.\",\"revised\":\"The first paragraph has enough words to stand on its own because the correction clarifies its purpose.\",\"kind\":\"elaborate\",\"rationale\":\"Carries out the margin note without inventing a new fact.\"},garbage").map(\.kind), [.elaborate])
        let next = parser.feed(", {\"paragraph\":\"¶3\",\"understood_mark\":\"why?\",\"original\":\"The second paragraph is deliberately short.\",\"revised\":\"The second paragraph is deliberately short.\",\"kind\":\"comment\",\"rationale\":\"It is short because the note presents it as a contrast.\"},{\"paragraph\":\"¶3\",\"understood_mark\":\"consider an example\",\"original\":\"The second paragraph is deliberately short.\",\"revised\":\"The second paragraph is deliberately short. [add: a concrete example]\",\"kind\":\"suggestion\",\"rationale\":\"Optional improvement.\"}]}")
        XCTAssertEqual(next.map(\.kind), [.comment, .suggestion])
        XCTAssertEqual(parser.summary, "I tightened the opening and expanded the reason.")
        XCTAssertEqual(parser.changes.count, 3)
        XCTAssertEqual(parser.changes[0].understoodMark, "say more")
    }

    func testIncrementalJSONObjectDecoderConsumesEachObjectOnceAcrossChunks() {
        var decoder = IncrementalJSONObjectDecoder<MarkupEdit>()
        let first = #"noise [{"paragraph":"¶1","understood_mark":"tighten","original":"Old","revised":"New","kind":"edit","rationale":"Clearer"}, {"paragraph":"¶2""#
        XCTAssertEqual(decoder.feed(first).map(\.paragraph), ["¶1"])
        let second = #", "understood_mark":"cut","original":"Extra","revised":"","kind":"cut","rationale":"Marked out"}] trailing"#
        XCTAssertEqual(decoder.feed(second).map(\.paragraph), ["¶2"])
        XCTAssertTrue(decoder.feed("").isEmpty)
        XCTAssertLessThan(decoder.bufferedByteCount, 32)
    }

    func testControllerKeepsStableArrivalOrderAndCachesRedlines() {
        let controller = MarkupController()
        let suggestion = MarkupEdit(paragraph: "¶3", understoodMark: "Suggestion", original: "C", revised: "C+",
                                    kind: .suggestion, rationale: "Optional")
        let first = MarkupEdit(paragraph: "¶1", understoodMark: "tighten", original: "A", revised: "A+",
                               kind: .edit, rationale: "Clearer")
        let second = MarkupEdit(paragraph: "¶2", understoodMark: "expand", original: "B", revised: "B+",
                                kind: .elaborate, rationale: "More context")
        controller.replaceProposals([suggestion, first])
        controller.appendProposals([second])
        XCTAssertEqual(controller.proposals.map(\.id), [first.id, second.id, suggestion.id])
        XCTAssertEqual(controller.redlineRuns(for: first), MarkupRedline.diff(original: first.original, revised: first.revised))
    }

    func testRevisionPromptUsesOneCanonicalParagraphMapAndEightPageBatches() async throws {
        let value = package()
        var calls: [(String, String, Int)] = []
        let callsLock = NSLock()
        let stream: AIImageStreamingRequest = { system, input, images, _ in
            callsLock.withLock { calls.append((system, input, images.count)) }
            return AsyncThrowingStream { continuation in
                continuation.yield(#"{"summary":"Revised the marked paragraph.","changes":[]}"#)
                continuation.finish()
            }
        }
        _ = try await MarkupReader(transport: .streaming(stream)).revise(value, pages: Array(repeating: AIImage(png: Data([1])), count: 10))
        let capturedCalls = callsLock.withLock { calls }
        XCTAssertEqual(capturedCalls.map(\.2).sorted(), [2, 8])
        XCTAssertTrue(capturedCalls.allSatisfy { $0.0.contains("first person") && $0.0.contains("[add:") })
        XCTAssertTrue(capturedCalls.allSatisfy { !$0.1.contains("<full_note>") && $0.1.contains("<paragraph id=\"¶2\">") })
        XCTAssertTrue(capturedCalls.allSatisfy {
            $0.1.components(separatedBy: "The second paragraph is deliberately short.").count - 1 == 1
        })
    }

    func testRevisionRunsAtMostThreeBatchesConcurrentlyAndMergesByBatchIndex() async throws {
        let probe = BatchProbe()
        let pages = (0..<25).map { AIImage(png: Data([UInt8($0)])) }
        let stream: AIImageStreamingRequest = { _, _, images, _ in
            let batch = Int(images[0].png[0]) / MarkupReader.maxPages
            return AsyncThrowingStream { continuation in
                Task {
                    await probe.started()
                    try? await Task.sleep(for: .milliseconds(20 * (4 - batch)))
                    continuation.yield(#"{"summary":"Batch \#(batch)","changes":[]}"#)
                    continuation.finish()
                    await probe.finished()
                }
            }
        }
        let revision = try await MarkupReader(transport: .streaming(stream)).revise(package(), pages: pages)
        XCTAssertEqual(revision.summary, "Batch 0 Batch 1 Batch 2 Batch 3")
        let maximum = await probe.maximum
        XCTAssertGreaterThan(maximum, 1)
        XCTAssertLessThanOrEqual(maximum, 3)
    }

    func testMarkupFeaturePolicyRoutesReadAndReviseThroughHighEffortOpus() {
        var routed: [(AIProvider, String)] = []
        let router = AIRouter(key: { $0 == .anthropic ? "synthetic" : nil }, transport: { provider, _, model in
            routed.append((provider, model))
            return AITransport(generate: { _, _, _ in "" },
                               stream: { _, _, _ in AsyncThrowingStream { $0.finish() } },
                               live: { _ in AsyncThrowingStream { $0.finish() } },
                               vision: { _, _, _, _ in "" },
                               visionStream: { _, _, _, _ in AsyncThrowingStream { $0.finish() } })
        })
        XCTAssertEqual(AIRouter.policy(for: .markupRevision).effort, .extended)
        XCTAssertNotNil(router.vision(for: .markupRevision))
        XCTAssertNotNil(router.visionStream(for: .markupRevision))
        XCTAssertEqual(routed.map(\.1), ["claude-opus-5-5", "claude-opus-5-5"])
        XCTAssertEqual(routed.map(\.0), [.anthropic, .anthropic])
    }

    func testMissingAnthropicKeyOpensDedicatedSettingsStateWithoutFallback() {
        var requested = 0
        let model = AppModel(lock: AppLock(enabled: false), preferenceMirror: nil, markupRevisionRequest: {
            requested += 1
            return nil
        })
        let value = package()
        model.reviseMarkup(value)
        XCTAssertEqual(requested, 1)
        XCTAssertTrue(model.markup.needsClaudeKey)
        XCTAssertEqual(model.markup.reviewPackage, value)
        XCTAssertFalse(model.markup.isReading)
    }

    func testReviseUsesInjectedOpusStreamAfterAnnotatedPagesAreSaved() async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var requests = 0
        let model = AppModel(lock: AppLock(enabled: false), preferenceMirror: nil, markupRevisionRequest: {
            requests += 1
            return { _, _, images, _ in
                XCTAssertEqual(images.count, 1)
                return AsyncThrowingStream { continuation in
                    continuation.yield(#"{"summary":"Expanded the marked thought.","changes":[]}"#)
                    continuation.finish()
                }
            }
        })
        let store = MarkupStore.root(in: root)
        var saved = package(id: "saved-annotation")
        saved.pageImages = ["page-1.png"]
        try MarkupStore.write(saved, in: store, coordinated: false)
        try Data([1]).write(to: MarkupStore.folder(id: saved.id, in: store).appendingPathComponent("page-1.png"))
        model.markup.open(library: root)
        model.reviseMarkup(saved)
        while model.markup.isReading { await Task.yield() }
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(model.markup.summary, "Expanded the marked thought.")
        XCTAssertEqual(model.markup.reviewPackage?.id, saved.id)
    }

    func testOpusVisionRequestUsesExtendedThinkingAndLegibleImages() throws {
        let client = AIClient(apiKey: "test", model: "claude-opus-5-5")
        let request = try client.makeVisionRequest(system: "rules", input: "note", images: [AIImage(png: Data([1]))],
                                                   outputSchema: MarkupReader.revisionSchema, mode: .streamingExtendedThinking)
        let payload = try body(request)
        XCTAssertEqual((payload["thinking"] as? [String: Any])?["type"] as? String, "enabled")
        XCTAssertGreaterThanOrEqual((payload["thinking"] as? [String: Any])?["budget_tokens"] as? Int ?? 0, 8_000)
        XCTAssertEqual(payload["stream"] as? Bool, true)
    }

    func testWordRedlineKeepsEqualRunsAndMarksInsertionsAndDeletions() {
        let runs = MarkupRedline.diff(original: "This is very short.", revised: "This is deliberately concise.")
        XCTAssertEqual(runs, [
            .init(text: "This is ", kind: .equal),
            .init(text: "very short", kind: .deleted),
            .init(text: "deliberately concise", kind: .inserted),
            .init(text: ".", kind: .equal)
        ])
    }

    func testRevisionApplyUsesWholeParagraphAndSuggestionsRequireSelection() {
        let original = "One sentence.\n\nTwo sentence."
        let value = MarkupPackage.make(id: "revision", notePath: "p.md", text: original, created: created)
        let ordinary = MarkupEdit(paragraph: "¶1", understoodMark: "rewrite", original: "One sentence.", revised: "Opening sentence.", kind: .edit, rationale: "Clearer.")
        let suggestion = MarkupEdit(paragraph: "¶2", understoodMark: "Suggestion", original: "Two sentence.", revised: "Second sentence.", kind: .suggestion, rationale: "Grammar.")
        let unchecked = MarkupApply.plan([ordinary, suggestion], package: value, currentText: original, selectedSuggestions: [])
        XCTAssertEqual(MarkupApply.applying(unchecked.changes, to: original), "Opening sentence.\n\nTwo sentence.")
        let checked = MarkupApply.plan([ordinary, suggestion], package: value, currentText: original, selectedSuggestions: [suggestion.id])
        XCTAssertEqual(MarkupApply.applying(checked.changes, to: original), "Opening sentence.\n\nSecond sentence.")
    }

    func testAcceptAllAppliesOrdinaryChangesAsOneUndoAndLeavesSuggestionUnchecked() throws {
        let editor = EditorController()
        let scroll = editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { window.close() }
        editor.load(note, editable: true)
        let value = MarkupPackage.make(id: "accept-all", notePath: "field-notes.md", text: note, created: created)
        let paragraph = value.paragraphs[1]
        let ordinary = MarkupEdit(paragraph: paragraph.label, understoodMark: "tighten", original: paragraph.text,
                                  revised: "The opening paragraph is ready for a handwritten correction.", kind: .edit,
                                  rationale: "Tighter.")
        let suggestion = MarkupEdit(paragraph: value.paragraphs[2].label, understoodMark: "Suggestion",
                                    original: value.paragraphs[2].text, revised: "A suggested rewrite.", kind: .suggestion,
                                    rationale: "Optional.")
        let plan = MarkupApply.plan([ordinary, suggestion], package: value, currentText: note,
                                    selectedSuggestions: [])
        MarkupApply.applyAll(plan, to: editor)
        XCTAssertTrue(editor.text.contains(ordinary.revised))
        XCTAssertTrue(editor.text.contains(suggestion.original))
        XCTAssertFalse(editor.text.contains(suggestion.revised))
        XCTAssertEqual(editor.textView?.undoManager?.undoActionName, "Apply Markup")
        editor.textView?.undoManager?.undo()
        XCTAssertEqual(editor.text, note)
    }

    /// A Pencil line through some words is a `cut` of just those words (the paragraph without
    /// them); a whole paragraph struck through goes. The prompt names cross-outs as cuts.
    func testACrossOutIsACutOfJustThoseWords() {
        XCTAssertTrue(MarkupReader.revisionRules.contains("A line struck through words (a strikethrough, cross-out or\nscribble) deletes exactly those words: kind `cut`"))
        XCTAssertTrue(MarkupReader.revisionRules.contains("empty when the whole paragraph is struck through"))
        XCTAssertTrue(MarkupEdit.Kind.allCases.map(\.rawValue).contains("cut"), "the schema offers `cut`")
        let original = "Margin holds at the new price, very comfortably.\n\nGone entirely."
        let value = MarkupPackage.make(id: "cut", notePath: "Projects/P/Claude Code/n.md", text: original, created: created)
        let words = MarkupEdit(paragraph: "¶1", understoodMark: "struck “, very comfortably”", original: value.paragraphs[0].text,
                               revised: "Margin holds at the new price.", kind: .cut, rationale: "Cut.")
        let whole = MarkupEdit(paragraph: "¶2", understoodMark: "paragraph struck", original: value.paragraphs[1].text,
                               revised: "", kind: .cut, rationale: "Cut.")
        XCTAssertEqual(words.action, .replace)
        XCTAssertEqual(whole.action, .delete)
        let plan = MarkupApply.plan([words, whole], package: value, currentText: original)
        XCTAssertTrue(plan.conflicts.isEmpty)
        XCTAssertEqual(MarkupApply.applying(plan.changes, to: original), "Margin holds at the new price.\n\n")
    }

    func testEditPlanningReplaceInsertDeleteAndConflict() {
        let original = "One sentence.\n\nTwo sentence.\n\nThree sentence."
        let value = MarkupPackage.make(id: "p", notePath: "p.md", text: original, created: created)
        let edits = [
            MarkupEdit(paragraph: "¶1", action: .replace, before: "One", after: "First", note: "first"),
            MarkupEdit(paragraph: "¶2", action: .insertAfter, before: "Two sentence.", after: "Added paragraph.", note: "add"),
            MarkupEdit(paragraph: "¶3", action: .delete, before: "Three sentence.", after: "", note: "cut")
        ]
        let plan = MarkupApply.plan(edits, package: value, currentText: original)
        XCTAssertTrue(plan.conflicts.isEmpty)
        XCTAssertEqual(MarkupApply.applying(plan.changes, to: original), "First sentence.\n\nTwo sentence.\n\nAdded paragraph.\n\n")

        let changed = original.replacingOccurrences(of: "One sentence.", with: "Already rewritten.")
        let conflict = MarkupApply.plan([edits[0]], package: value, currentText: changed)
        XCTAssertTrue(conflict.changes.isEmpty)
        XCTAssertEqual(conflict.conflicts.map(\.paragraph), ["¶1"])
    }

    func testAcceptedChangeIsOneUndoStep() throws {
        let controller = EditorController()
        let scroll = controller.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { window.close() }
        let original = "First paragraph.\n\nSecond paragraph."
        controller.load(original, editable: true)
        let range = (original as NSString).range(of: "First")
        controller.replace(range, with: "Opening", selecting: NSRange(location: 7, length: 0), undoName: "Apply Markup")
        XCTAssertEqual(controller.text, "Opening paragraph.\n\nSecond paragraph.")
        XCTAssertEqual(controller.textView?.undoManager?.undoActionName, "Apply Markup")
        controller.textView?.undoManager?.undo()
        XCTAssertEqual(controller.text, original)
    }

    func testMarkupFlowSnapshotsLightAndDarkAtMacIPadAndIPhoneSizes() throws {
        let model = AppModel(lock: AppLock(enabled: false))
        let value = package()
        model.markup.reviewPackage = value
        model.markup.summary = "I read the request to tighten the opening and expand why the short paragraph matters. I kept the note's facts and left one optional suggestion unchecked."
        model.markup.replaceProposals([
            MarkupEdit(paragraph: "¶2", understoodMark: "tighten this", original: "The first paragraph has enough words to stand on its own and receive a handwritten correction.", revised: "The first paragraph stands on its own and is ready for correction.", kind: .edit, rationale: "Removes repetition."),
            MarkupEdit(paragraph: "¶3", understoodMark: "say more", original: "The second paragraph is deliberately short.", revised: "The second paragraph is deliberately short so it can provide a clear contrast.", kind: .elaborate, rationale: "Explains the implied purpose without adding a new fact."),
            MarkupEdit(paragraph: "¶3", understoodMark: "why?", original: "The second paragraph is deliberately short.", revised: "The second paragraph is deliberately short.", kind: .comment, rationale: "The note presents its brevity as a deliberate contrast."),
            MarkupEdit(paragraph: "¶3", understoodMark: "Suggestion", original: "The second paragraph is deliberately short.", revised: "The second paragraph is deliberately short. [add: a concrete example]", kind: .suggestion, rationale: "An example could make the contrast tangible.")
        ])
        let sizes: [(String, NSSize, Bool)] = [
            ("mac", NSSize(width: 620, height: 760), false),
            ("ipad", NSSize(width: 360, height: 820), true),
            ("iphone", NSSize(width: 390, height: 844), true)
        ]
        for dark in [false, true] {
            for (device, size, sidePanel) in sizes {
                try snapshot(MarkupReviewView(sidePanel: sidePanel).environment(model), size: size, dark: dark,
                             name: "markup-review-\(device)-\(dark ? "dark" : "light")")
            }
            let page = VStack(spacing: Theme.standard.space5) {
                MarkupPencilHint()
                RoundedRectangle(cornerRadius: 4).fill(Color.white).overlay(Text("¶1\n\nA numbered page ready for Pencil.").foregroundStyle(Color.black))
                HStack { Button("Cancel") {}; Spacer(); Text("•••"); Button("Revise with Claude") {} }
            }.padding().background(Theme.standard.drawerBg.color)
            try snapshot(page, size: NSSize(width: 768, height: 900), dark: dark,
                         name: "markup-page-ipad-\(dark ? "dark" : "light")")
            try snapshot(page, size: NSSize(width: 390, height: 844), dark: dark,
                         name: "markup-page-iphone-\(dark ? "dark" : "light")")
            try snapshot(MarkupReadingStatus(), size: NSSize(width: 620, height: 240), dark: dark,
                         name: "markup-progress-mac-\(dark ? "dark" : "light")")
            try snapshot(MarkupReadingStatus(), size: NSSize(width: 360, height: 240), dark: dark,
                         name: "markup-progress-ipad-\(dark ? "dark" : "light")")
            try snapshot(MarkupReadingStatus(), size: NSSize(width: 390, height: 240), dark: dark,
                         name: "markup-progress-iphone-\(dark ? "dark" : "light")")
        }
    }

    /// The annotator's full-screen cover can't present over the sheet: the import opens once the
    /// sheet has gone (its onDismiss), exactly once.
    func testAnImportOpensOnlyAfterTheSheetHasGone() {
        let model = AppModel(lock: AppLock(enabled: false), preferenceMirror: nil)
        let document = MarkupPackage.document(id: "doc", title: "Reading", created: created)
        model.showAnnotateImport = true
        model.finishAnnotateImport(.document(document))
        XCTAssertFalse(model.showAnnotateImport)
        XCTAssertNil(model.markup.selected, "not while the sheet is still on screen")
        model.annotateImportDismissed()
        XCTAssertEqual(model.markup.selected, document)
        model.markup.selected = nil
        model.annotateImportDismissed()
        XCTAssertNil(model.markup.selected, "a plain Cancel opens nothing")
    }

    /// Import to Annotate's sheet (empty, with an error, mid-import) and the inbox with a document
    /// row beside a note row, light and dark (Mac rendering of the shared views).
    func testImportToAnnotateSheetAndInboxSnapshots() async throws {
        let model = AppModel(lock: AppLock(enabled: false), preferenceMirror: nil)
        let store = MarkupStore.root(in: root)
        let source = try writePDF(Self.pdfData(pages: 2))
        _ = try MarkupStore.importPDF(from: source, title: "Attention Is All You Need — annotated reading for the seminar",
                                      in: store, id: "doc", created: created.addingTimeInterval(60), coordinated: false)
        try MarkupStore.write(package(id: "note"), in: store, coordinated: false)
        model.markup.open(library: root)
        await model.markup.waitForReload()
        XCTAssertEqual(model.markup.packages.map(\.id), ["doc", "note"])
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            try snapshot(AnnotateImportSheet().environment(model), size: NSSize(width: 420, height: 520), dark: dark,
                         name: "annotate-import-sheet-\(mode)")
            try snapshot(AnnotateImportSheet(previewError: AnnotateImportError.notShared.localizedDescription,
                                             previewLink: "https://www.notion.so/Field-Notes-0123456789abcdef0123456789abcdef")
                            .environment(model),
                         size: NSSize(width: 420, height: 560), dark: dark, name: "annotate-import-sheet-error-\(mode)")
            try snapshot(AnnotateImportSheet(previewWorking: .notion, previewLink: "https://www.notion.so/Field-Notes")
                            .environment(model),
                         size: NSSize(width: 420, height: 560), dark: dark, name: "annotate-import-sheet-working-\(mode)")
            try snapshot(AnnotateImportSheet(previewWorking: .slides,
                                             previewLink: "https://docs.google.com/presentation/d/1jnTELD4Vi1UyFxsaXxmgU_q-_P60e7G_nEZPgBl0nL4/edit")
                            .environment(model),
                         size: NSSize(width: 420, height: 560), dark: dark, name: "annotate-import-sheet-slides-\(mode)")
            try snapshot(AnnotateImportSheet(previewError: AnnotateImportError.slidesNotShared.localizedDescription,
                                             previewLink: "https://docs.google.com/presentation/d/1jnTELD4Vi1UyFxsaXxmgU_q-_P60e7G_nEZPgBl0nL4/edit")
                            .environment(model),
                         size: NSSize(width: 420, height: 600), dark: dark, name: "annotate-import-sheet-slides-error-\(mode)")
            try snapshot(MarkupInboxView().environment(model), size: NSSize(width: 420, height: 420), dark: dark,
                         name: "annotate-inbox-\(mode)")
        }
    }

    private func snapshot<V: View>(_ view: V, size: NSSize, dark: Bool, name: String) throws {
        let host = NSHostingView(rootView: view.environment(\.theme, .standard).environment(\.solidGlass, true))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(png.count, 1_000)
        let url = try EditorSnapshotTests.write(png, name: name)
        print("snapshot: \(url.path)")
        window.close()
    }

    func testCommentBecomesAStoredMarginThreadWithoutCallingAI() throws {
        let value = package()
        let paragraph = try XCTUnwrap(value.paragraphs.last)
        let directory = root.appendingPathComponent("threads")
        let controller = MarginThreadsController(now: { self.created })
        controller.directoryProvider = { directory }
        controller.open(value.notePath)
        let edit = MarkupEdit(paragraph: paragraph.label, action: .comment, before: "", after: "", note: "Move this earlier")
        MarkupApply.addComments([edit], package: value, to: controller)
        let saved = MarginThreadStore.load(value.notePath, in: directory)
        XCTAssertEqual(saved.first?.paragraphID, paragraph.id)
        XCTAssertEqual(saved.first?.turns.map(\.text), ["Move this earlier"])
        XCTAssertEqual(saved.first?.turns.map(\.author), [.writer])
    }

    func testCleanupRemovesDiscardedAndAppliedOlderThanThirtyDays() throws {
        var discarded = package(id: "discarded")
        discarded.state = .discarded
        try MarkupStore.write(discarded, in: root, coordinated: false)
        var old = package(id: "old")
        old.state = .applied(created.addingTimeInterval(-31 * 86_400))
        try MarkupStore.write(old, in: root, coordinated: false)
        var recent = package(id: "recent")
        recent.state = .applied(created.addingTimeInterval(-29 * 86_400))
        try MarkupStore.write(recent, in: root, coordinated: false)

        try MarkupStore.cleanup(in: root, now: created, coordinated: false)
        XCTAssertNil(MarkupStore.load(id: discarded.id, in: root))
        XCTAssertNil(MarkupStore.load(id: old.id, in: root))
        XCTAssertNotNil(MarkupStore.load(id: recent.id, in: root))
    }

    // MARK: Imported documents (Import to Annotate)

    /// A PDF of `pages` blank pages (Letter, or landscape), made in the test.
    static func pdfData(pages: Int, size: CGSize = CGSize(width: 612, height: 792)) -> Data {
        let data = NSMutableData()
        let consumer = CGDataConsumer(data: data as CFMutableData)!
        let context = CGContext(consumer: consumer, mediaBox: nil, nil)!
        for index in 0..<pages {
            var media = CGRect(origin: .zero, size: size)
            context.beginPDFPage([kCGPDFContextMediaBox as String: NSData(bytes: &media, length: MemoryLayout<CGRect>.size)] as CFDictionary)
            context.setFillColor(CGColor(gray: 0.2, alpha: 1))
            context.fill(CGRect(x: 40, y: 40 + CGFloat(index), width: 120, height: 20))
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    private func writePDF(_ data: Data, name: String = "Reading.pdf") throws -> URL {
        let folder = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    /// Ink lives in each page's Pencil space (longest side 1600 px, the page as displayed), not the
    /// canvas's points, so it lines up on the flattened page at any screen width.
    func testPencilPageSpaceIsTheDisplayedPageAtSixteenHundredPixels() throws {
        XCTAssertEqual(MarkupExport.pixelSize(forPoints: CGSize(width: 612, height: 792)), CGSize(width: 1236, height: 1600))
        XCTAssertEqual(MarkupExport.pixelSize(forPoints: CGSize(width: 792, height: 612)), CGSize(width: 1600, height: 1236))
        XCTAssertEqual(MarkupExport.pixelSize(forPoints: .zero), .zero)
        let document = try XCTUnwrap(PDFDocument(data: Self.pdfData(pages: 1)))
        let page = try XCTUnwrap(document.page(at: 0))
        XCTAssertEqual(MarkupExport.displaySize(of: page), CGSize(width: 612, height: 792))
        page.rotation = 90
        XCTAssertEqual(MarkupExport.displaySize(of: page), CGSize(width: 792, height: 612), "a turned page is drawn turned")
        XCTAssertEqual(MarkupExport.drawingName(page: 0), "page-1.drawing")

        // A mark at the middle of a 400 pt wide canvas is at the middle of the 1236 px page, and back.
        let mark = Self.stroke(from: CGPoint(x: 190, y: 250), to: CGPoint(x: 210, y: 270))
        let onPage = MarkupExport.pageDrawing(mark, canvasWidth: 400, pageWidth: 1236)
        XCTAssertEqual(onPage.bounds.midX, mark.bounds.midX * 1236 / 400, accuracy: 1)
        XCTAssertEqual(onPage.bounds.midY, mark.bounds.midY * 1236 / 400, accuracy: 1)
        // Shown again on the Duo's wider inner display, it lands proportionally.
        let wide = MarkupExport.canvasDrawing(onPage, canvasWidth: 637, pageWidth: 1236)
        XCTAssertEqual(wide.bounds.midX / 637, mark.bounds.midX / 400, accuracy: 0.002)
    }

    /// A one-stroke drawing from `start` to `end` (black pen, 4 pt).
    static func stroke(from start: CGPoint, to end: CGPoint) -> PKDrawing {
        let points = [start, end].enumerated().map { index, point in
            PKStrokePoint(location: point, timeOffset: TimeInterval(index) * 0.1, size: CGSize(width: 4, height: 4),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        let path = PKStrokePath(controlPoints: points, creationDate: Date())
        return PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black), path: path)])
    }

    func testANotePackageEncodesExactlyAsBeforeAndAnOldSidecarStillDecodes() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let json = try XCTUnwrap(String(data: encoder.encode(package()), encoding: .utf8))
        for key in ["kind", "title", "sourceURL"] { XCTAssertFalse(json.contains("\"\(key)\""), key) }

        // A sidecar exactly as builds up to 124 wrote it.
        let old = """
        {"created":"2027-01-15T08:00:00Z","drawingFiles":["page-1.drawing"],"id":"old-copy","noteText":"# A\\n\\nBody.","notePath":"Ideas\\/a.md","pageImages":["page-1.png"],"paragraphs":[{"id":"p1","label":"¶1","length":3,"location":0,"text":"# A"}],"schema":1,"state":{"waiting":{}},"typedComments":[]}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(MarkupPackage.self, from: Data(old.utf8))
        XCTAssertEqual(decoded.notePath, "Ideas/a.md")
        XCTAssertFalse(decoded.isDocument)
        XCTAssertNil(decoded.title)
        XCTAssertEqual(decoded.displayTitle, "a")
        XCTAssertEqual(decoded.drawingFiles, ["page-1.drawing"])
    }

    /// Build 124's decoder ignores the new keys: a document still decodes with every key it requires.
    func testADocumentPackageRoundTripsAndKeepsEveryKeyAnOlderBuildRequires() throws {
        var value = MarkupPackage.document(id: "doc-1", title: "Field Guide", sourceURL: "https://example.com/a.pdf", created: created)
        value.drawingFiles = ["page-2.drawing"]
        try MarkupStore.update(value, in: root, coordinated: false)
        try Self.pdfData(pages: 2).write(to: MarkupStore.folder(id: value.id, in: root).appendingPathComponent(MarkupStore.pdfName))
        try Data().write(to: MarkupStore.folder(id: value.id, in: root).appendingPathComponent("page-2.drawing"))
        let loaded = try XCTUnwrap(MarkupStore.load(id: value.id, in: root))
        XCTAssertEqual(loaded, value)
        XCTAssertTrue(loaded.isDocument)
        XCTAssertEqual(loaded.displayTitle, "Field Guide")
        let sidecar = try Data(contentsOf: MarkupStore.folder(id: value.id, in: root).appendingPathComponent(MarkupStore.sidecarName))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: sidecar) as? [String: Any])
        for key in ["schema", "id", "notePath", "noteText", "paragraphs", "created", "state", "pageImages", "drawingFiles", "typedComments"] {
            XCTAssertNotNil(object[key], key)
        }
        XCTAssertEqual(object["schema"] as? Int, 1)
        XCTAssertEqual(object["kind"] as? String, "document")
    }

    func testImportPDFCopiesTheFileAsTheMarkupPDFAndLeavesTheSourceAlone() throws {
        let original = Self.pdfData(pages: 3)
        let source = try writePDF(original)
        let imported = try MarkupStore.importPDF(from: source, title: "  Reading  ", in: root, id: "imported", created: created,
                                                 coordinated: false)
        XCTAssertEqual(imported.title, "Reading")
        XCTAssertTrue(imported.isDocument)
        XCTAssertEqual(imported.notePath, "")
        XCTAssertTrue(imported.paragraphs.isEmpty)
        let pdf = MarkupStore.folder(id: imported.id, in: root).appendingPathComponent(MarkupStore.pdfName)
        XCTAssertEqual(try Data(contentsOf: pdf), original)
        XCTAssertEqual(try Data(contentsOf: source), original)
        XCTAssertEqual(MarkupStore.all(in: root), [imported])
        // Saving a flattened page re-writes the sidecar but never renders a note PDF over the import.
        var saved = imported
        try MarkupStore.savePage(Data([1, 2]), page: 0, package: &saved, in: root)
        XCTAssertEqual(try Data(contentsOf: pdf), original)
        XCTAssertEqual(PDFDocument(url: pdf)?.pageCount, 3)

        let untitled = try MarkupStore.importPDF(from: source, title: "", in: root, id: "untitled", coordinated: false)
        XCTAssertEqual(untitled.displayTitle, "Reading", "the file name when no title is given")
    }

    func testImportPDFRefusesLockedEmptyAndUnreadableFiles() throws {
        let locked = try XCTUnwrap(PDFDocument(data: Self.pdfData(pages: 1)))
        let lockedURL = root.appendingPathComponent("source/locked.pdf")
        try FileManager.default.createDirectory(at: lockedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        XCTAssertTrue(locked.write(to: lockedURL, withOptions: [.userPasswordOption: "secret", .ownerPasswordOption: "secret"]))
        let cases: [(URL, MarkupError)] = [
            (lockedURL, .lockedPDF),
            (try writePDF(Data("not a pdf".utf8), name: "text.pdf"), .unreadablePDF)
        ]
        for (url, expected) in cases {
            XCTAssertThrowsError(try MarkupStore.importPDF(from: url, title: "x", in: root, coordinated: false)) { error in
                XCTAssertEqual(error as? MarkupError, expected, url.lastPathComponent)
            }
        }
        // A document with no pages (a zero-page file on disk does not even open: unreadable).
        XCTAssertThrowsError(try MarkupStore.validate(PDFDocument())) { XCTAssertEqual($0 as? MarkupError, .emptyPDF) }
        XCTAssertTrue(MarkupStore.all(in: root).isEmpty, "nothing is written for a refused PDF")
    }

    /// Any length imports (2026-11-24: Mark Up draws pages as they are shown; 150 was the limit).
    func testImportPDFTakesALongDocument() throws {
        for pages in [151, 212, 1_000] {
            let source = try writePDF(Self.pdfData(pages: pages), name: "long-\(pages).pdf")
            let imported = try MarkupStore.importPDF(from: source, title: "Long", in: root, coordinated: false)
            let pdf = MarkupStore.folder(id: imported.id, in: root).appendingPathComponent(MarkupStore.pdfName)
            XCTAssertEqual(PDFDocument(url: pdf)?.pageCount, pages)
        }
    }

    func testControllerImportsOffMainListsTheDocumentAndCleanupKeepsIt() async throws {
        let controller = MarkupController()
        controller.open(library: root)
        await controller.waitForReload()
        let source = try writePDF(Self.pdfData(pages: 2))
        let imported = try await controller.importPDF(from: source, title: "Reading")
        await controller.waitForReload()
        XCTAssertEqual(controller.packages.map(\.id), [imported.id])
        XCTAssertEqual(controller.waitingCount, 1)

        // Weeks later: a waiting document is never cleaned up (it has no note to be applied to).
        try MarkupStore.cleanup(in: MarkupStore.root(in: root), now: created.addingTimeInterval(400 * 86_400))
        XCTAssertNotNil(MarkupStore.load(id: imported.id, in: MarkupStore.root(in: root)))
        try controller.discard(imported)
        XCTAssertNil(MarkupStore.load(id: imported.id, in: MarkupStore.root(in: root)))
    }

    func testDocumentsNeverCountAsTheOpenNotesMarkupAndClaudeSkipsThem() {
        let model = AppModel(lock: AppLock(enabled: false), preferenceMirror: nil, markupRevisionRequest: {
            XCTFail("a document never reaches Claude")
            return nil
        })
        let document = MarkupPackage.document(id: "doc", title: "Reading", created: created)
        model.reviseMarkup(document)
        model.readMarkup(document)
        XCTAssertFalse(model.markup.needsClaudeKey)
        XCTAssertNil(model.markup.reviewPackage)
        XCTAssertFalse(model.openNoteHasMarkup)
    }

    func testLibraryTransferCarriesDocumentsWithoutANoteMapping() throws {
        let source = root.appendingPathComponent("from", isDirectory: true)
        let destination = root.appendingPathComponent("to", isDirectory: true)
        let pdf = try writePDF(Self.pdfData(pages: 1))
        let document = try MarkupStore.importPDF(from: pdf, title: "Reading", in: source, id: "doc", created: created,
                                                 coordinated: false)
        try MarkupStore.write(package(id: "unmapped"), in: source, coordinated: false)
        try MarkupStore.importPackages(from: source, to: destination, notePaths: [:]) { from, to, _ in
            try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: from, to: to)
        }
        XCTAssertEqual(MarkupStore.all(in: destination), [document], "the document moves; the unmapped note copy does not")
    }

    /// Done keeps a document's ink by page; reopening reads it back; Share writes one PDF of the
    /// original pages (portrait and landscape keep their size) with the ink drawn on its page.
    func testDocumentInkIsSavedRestoredAndFlattenedIntoOneSharedPDF() async throws {
        let controller = MarkupController()
        controller.open(library: root)
        await controller.waitForReload()
        let portrait = Self.pdfData(pages: 2)
        let document = try XCTUnwrap(PDFDocument(data: portrait))
        let landscape = try XCTUnwrap(PDFDocument(data: Self.pdfData(pages: 1, size: CGSize(width: 792, height: 612))))
        document.insert(try XCTUnwrap(landscape.page(at: 0)), at: 2)
        let source = root.appendingPathComponent("three-pages.pdf")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        XCTAssertTrue(document.write(to: source))
        let imported = try await controller.importPDF(from: source, title: "Field Guide: Part 1/2")

        // Ink on page 2 only, in its Pencil space (1236 × 1600): a bar across the middle.
        let ink = Self.stroke(from: CGPoint(x: 300, y: 800), to: CGPoint(x: 900, y: 800))
        try controller.savePages([1: (drawing: ink.dataRepresentation(), png: Data([1]))], for: imported)
        let saved = try XCTUnwrap(controller.selected)
        XCTAssertEqual(saved.drawingFiles, ["page-2.drawing"])
        XCTAssertEqual(saved.pageImages, ["page-2.png"])
        let restored = controller.savedDrawings(saved)
        XCTAssertEqual(Array(restored.keys), [1])
        XCTAssertEqual(try PKDrawing(data: XCTUnwrap(restored[1])).strokes.count, 1)
        let pdfURL = try XCTUnwrap(controller.pdfURL(saved))
        XCTAssertEqual(try Data(contentsOf: pdfURL), try Data(contentsOf: source), "the import itself is never rewritten")

        let shared = try await controller.annotatedPDF(saved)
        XCTAssertEqual(shared.lastPathComponent, "Field Guide- Part 1-2 (annotated).pdf")
        let output = try XCTUnwrap(PDFDocument(url: shared))
        XCTAssertEqual(output.pageCount, 3)
        XCTAssertEqual(output.page(at: 0)?.bounds(for: .mediaBox).size, CGSize(width: 612, height: 792))
        XCTAssertEqual(output.page(at: 2)?.bounds(for: .mediaBox).size, CGSize(width: 792, height: 612))
        // The bar sits across the middle of page 2 (Pencil y 800 of 1600 = halfway down), and page 1 is clean.
        let marked = try render(XCTUnwrap(output.page(at: 1)), scale: 1)
        let clean = try render(XCTUnwrap(output.page(at: 0)), scale: 1)
        XCTAssertLessThan(try XCTUnwrap(marked.colorAt(x: 306, y: 396)).brightnessComponent, 0.5, "ink at the page's centre")
        XCTAssertGreaterThan(try XCTUnwrap(clean.colorAt(x: 306, y: 396)).brightnessComponent, 0.9)
        _ = try EditorSnapshotTests.write(try XCTUnwrap(marked.representation(using: .png, properties: [:])),
                                          name: "annotate-shared-page-2")
    }

    /// PencilKit draws black ink white in Dark Mode; on the white page it must stay black.
    func testInkRendersAsOnPaperInDarkMode() throws {
        let ink = Self.stroke(from: CGPoint(x: 10, y: 50), to: CGPoint(x: 90, y: 50))
        var image: CGImage?
        try XCTUnwrap(NSAppearance(named: .darkAqua)).performAsCurrentDrawingAppearance {
            image = MarkupExport.inkImage(ink, size: CGSize(width: 100, height: 100))
        }
        let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(image))
        let color = try XCTUnwrap(rep.colorAt(x: 50, y: 50))
        XCTAssertGreaterThan(color.alphaComponent, 0.9)
        XCTAssertLessThan(color.brightnessComponent, 0.2)
    }

    /// iPhone (the Duo): a finger draws until the first Pencil touch, then a finger scrolls. iPad: always Pencil only.
    func testPencilPolicyTurnsPencilOnlyAfterTheFirstPencilTouchOnThePhone() {
        XCTAssertEqual(PencilInputPolicy.make(isPad: false, sawPencil: false), .anyInput)
        XCTAssertEqual(PencilInputPolicy.make(isPad: false, sawPencil: true), .pencilOnly)
        XCTAssertEqual(PencilInputPolicy.make(isPad: true, sawPencil: false), .pencilOnly)
        XCTAssertEqual(PencilInputPolicy.make(isPad: true, sawPencil: true), .pencilOnly)
    }

    func testAnnotatedFileNamesAreSafeAndDrawingNamesMapToPages() {
        XCTAssertEqual(MarkupExport.fileName("  "), "Document (annotated).pdf")
        XCTAssertEqual(MarkupExport.fileName("a/b:c"), "a-b-c (annotated).pdf")
        XCTAssertEqual(MarkupExport.pageIndex(drawing: "page-12.drawing"), 11)
        XCTAssertNil(MarkupExport.pageIndex(drawing: "page-0.drawing"))
        XCTAssertNil(MarkupExport.pageIndex(drawing: "page-1.png"))
    }

    func testAppliedMarkupMovesOutOfTheInbox() async throws {
        let store = MarkupStore.root(in: root)
        let waiting = package(id: "waiting")
        var applied = package(id: "applied")
        applied.state = .applied(Date())
        try MarkupStore.write(waiting, in: store, coordinated: false)
        try MarkupStore.write(applied, in: store, coordinated: false)
        let controller = MarkupController()
        controller.open(library: root)
        await controller.waitForReload()
        XCTAssertEqual(controller.packages.map(\.id), [waiting.id])
    }

    func testAllSkipsEvictedSidecarAndRetriesWhenMaterialized() throws {
        let value = package()
        try MarkupStore.write(value, in: root, coordinated: false)
        let sidecar = MarkupStore.folder(id: value.id, in: root).appendingPathComponent(MarkupStore.sidecarName)
        var requested: [URL] = []
        XCTAssertTrue(MarkupStore.all(in: root, isDataless: { $0 == sidecar },
                                     requestDownload: { requested.append($0) }).isEmpty)
        XCTAssertEqual(requested, [sidecar])
        XCTAssertEqual(MarkupStore.all(in: root, isDataless: { _ in false }), [value])
    }

    func testAllSkipsEvictedPagesAndDrawingsAndRequestsEveryAsset() throws {
        var value = package()
        value.pageImages = ["page-1.png"]
        value.drawingFiles = ["page-1.drawing"]
        try MarkupStore.write(value, in: root, coordinated: false)
        let folder = MarkupStore.folder(id: value.id, in: root)
        let evicted = Set((value.pageImages + value.drawingFiles).map { folder.appendingPathComponent($0) })
        var requested: Set<URL> = []
        XCTAssertTrue(MarkupStore.all(in: root, isDataless: { evicted.contains($0) },
                                     requestDownload: { requested.insert($0) }).isEmpty)
        XCTAssertEqual(requested, evicted)
    }

    func testReloadRunsOffMainAndIgnoresThePreviousLibrary() async throws {
        let value = package()
        let first = root.appendingPathComponent("first")
        let second = root.appendingPathComponent("second")
        let started = expectation(description: "Old library load started")
        let release = DispatchSemaphore(value: 0)
        let controller = MarkupController { url in
            XCTAssertFalse(Thread.isMainThread)
            if url == MarkupStore.root(in: first) {
                started.fulfill()
                release.wait()
                return [value]
            }
            return []
        }
        controller.open(library: first)
        await fulfillment(of: [started], timeout: 2)
        controller.open(library: second)
        release.signal()
        await controller.waitForReload()
        XCTAssertTrue(controller.packages.isEmpty)
    }

    private func body(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }

    private func render(_ page: PDFPage, scale: CGFloat = 2) throws -> NSBitmapImageRep {
        let bounds = page.bounds(for: .mediaBox)
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * scale),
                                                pixelsHigh: Int(bounds.height * scale), bitsPerSample: 8,
                                                samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let graphics = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        graphics.cgContext.setFillColor(NSColor.white.cgColor)
        graphics.cgContext.fill(CGRect(origin: .zero, size: CGSize(width: bounds.width * scale, height: bounds.height * scale)))
        graphics.cgContext.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: graphics.cgContext)
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }
}
