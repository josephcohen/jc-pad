import AppKit
import XCTest

/// A therapy note with every session's full transcript folded under its excerpts: 40 sessions,
/// ~70k characters of transcript each, ~3 MB. Prints `PERF <name> <ms>` lines (tasks/todo.md)
/// and asserts generous ceilings, like `PerformanceTests`.
@MainActor
final class TranscriptPerformanceTests: XCTestCase {
    nonisolated static let sessions = 40
    nonisolated static let transcriptCharacters = 70_000

    // MARK: The synthetic note

    struct RNG {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state >> 33
        }
        mutating func int(_ n: Int) -> Int { Int(next() % UInt64(max(n, 1))) }
    }

    private static let words = """
        i think that was really hard for me and i noticed it again this week when we talked about my family \
        the job the move sleeping better worry about it what do you feel when that happens maybe it is okay \
        right so let's stay with that for a moment you said something earlier about being away next week
        """.split(separator: " ").map(String.init)

    private static func sentence(_ rng: inout RNG) -> String {
        var out = (0..<(5 + rng.int(18))).map { _ in words[rng.int(words.count)] }
        out[0] = out[0].prefix(1).uppercased() + out[0].dropFirst()
        return out.joined(separator: " ") + (rng.int(5) == 0 ? "?" : ".")
    }

    /// One session as Summary imports write it, with its transcript after the excerpts.
    static func session(_ index: Int, transcript characters: Int, rng: inout RNG) -> String {
        let day = Calendar(identifier: .gregorian).date(byAdding: .day, value: -7 * index, to: Date(timeIntervalSince1970: 1_790_000_000))!
        var text = "## \(GranolaSync.day(day, TimeZone(identifier: "UTC")!))\n\n### Therapy\n\n"
        text += "[Open in Granola](https://notes.granola.ai/d/session-\(index))\n\n"
        for category in ["Key points", "Next steps"] {
            text += "**\(category)**\n\n" + (1...4).map { "- \(sentence(&rng)) [\($0)]" }.joined(separator: "\n") + "\n\n"
        }
        text += "**Supporting excerpts**\n\n" + (1...8).map { "> [\($0)] \(sentence(&rng))\n" }.joined(separator: "\n")
        guard characters > 0 else { return text + "\n" }
        let block = TranscriptFold.block(entries(characters: characters, rng: &rng), other: "Therapist")!
        return TranscriptFold.appending(block, to: text) + "\n"
    }

    /// About `characters` of speech, in turns of one to six sentences.
    static func entries(characters: Int, rng: inout RNG) -> [GranolaTranscriptEntry] {
        var entries: [GranolaTranscriptEntry] = []
        var length = 0
        while length < characters {
            let said = (0..<(1 + rng.int(6))).map { _ in sentence(&rng) }.joined(separator: " ")
            entries.append(.init(text: said, speaker: rng.int(2) == 0 ? "Me" : "Them"))
            length += said.count + 20
        }
        return entries
    }

    static func note(sessions: Int = sessions, transcript characters: Int = transcriptCharacters) -> String {
        var rng = RNG(state: 0x7E1A_9E5)
        return "# Therapy\n\n" + (0..<sessions).map { session($0, transcript: characters, rng: &rng) }.joined()
    }

    // MARK: Harness

    private func ms(_ body: () -> Void) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        body()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    private func report(_ name: String, _ value: Double) { print(String(format: "PERF %@ %.2f", name, value)) }

    @MainActor private struct Editor {
        let controller: EditorController
        let window: NSWindow
        var tv: NSTextView { controller.textView! }
        var scroll: NSScrollView { tv.enclosingScrollView! }
        var lm: NSLayoutManager { tv.layoutManager! }
    }

    private func editor() -> Editor {
        let controller = EditorController()
        let scroll = controller.makeScrollView()
        let size = NSSize(width: 1000, height: 800)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = NSRect(origin: .zero, size: size)
        window.contentView = scroll
        return Editor(controller: controller, window: window)
    }

    private func layoutVisible(_ e: Editor) {
        e.lm.ensureLayout(forBoundingRect: e.tv.visibleRect, in: e.tv.textContainer!)
    }

    /// The whole note's height once the scroll view has settled (a scroller appearing narrows the
    /// view and re-lays the text out).
    private func laidOutHeight(_ e: Editor) -> Double {
        e.lm.ensureLayout(for: e.tv.textContainer!)
        e.scroll.layoutSubtreeIfNeeded()
        e.lm.ensureLayout(for: e.tv.textContainer!)
        return e.lm.usedRect(for: e.tv.textContainer!).height
    }

    private func draw(_ e: Editor) {
        e.scroll.layoutSubtreeIfNeeded()
        if let rep = e.scroll.bitmapImageRepForCachingDisplay(in: e.scroll.bounds) { e.scroll.cacheDisplay(in: e.scroll.bounds, to: rep) }
    }

    private func typingCost(_ text: String, name: String, draw: Bool = false) -> Double {
        let e = editor()
        defer { e.window.close() }
        e.controller.load(text, editable: true)
        e.controller.storage.finishHighlighting()
        let at = (e.controller.text as NSString).range(of: "- ").location + 2
        e.controller.selection = NSRange(location: at, length: 0)
        layoutVisible(e)
        let keys = Array("the quick brown fox jumps over a lazy dog ")
        let cost = ms {
            for i in 0..<40 {
                e.tv.insertText(String(keys[i % keys.count]), replacementRange: e.tv.selectedRange())
                layoutVisible(e)
                if draw { e.tv.drawCaretParagraph() }
            }
        } / 40
        report(name, cost)
        XCTAssertEqual(e.tv.selectedRange().location, at + 40)
        return cost
    }

    // MARK: Measures

    func testTypingInThreeMegabyteNotesWithAndWithoutTables() {
        let plain = Self.note()
        let table = "| Session | State |\n| --- | --- |\n| One | Ready |\n"
        let withTables = (0..<10).reduce(plain) { text, index in
            text + "\n## Table \(index)\n\n" + table
        }
        XCTAssertLessThan(typingCost(plain, name: "therapy-typing-no-tables-3mb"), 24)
        XCTAssertLessThan(typingCost(withTables, name: "therapy-typing-10-tables-3mb"), 24)
        XCTAssertLessThan(typingCost(plain, name: "therapy-typing-drawn-no-tables-3mb", draw: true), 100)
        XCTAssertLessThan(typingCost(withTables, name: "therapy-typing-drawn-10-tables-3mb", draw: true), 100)
    }

    /// The backfill's single edit into the open note: 40 transcripts into the summaries-only note
    /// (planning, the file's new text, and the editor's quiet undoable replace with its layout).
    func testBackfillIntoTheOpenNote() throws {
        let plain = Self.note(transcript: 0)
        var rng = RNG(state: 0xB4CF_111)
        let inserts = (0..<Self.sessions).map { index in
            TherapyNotesCollection.TranscriptInsert(meetingID: "\(index)", sourceURL: "https://notes.granola.ai/d/session-\(index)",
                block: TranscriptFold.block(Self.entries(characters: Self.transcriptCharacters, rng: &rng), other: "Therapist")!)
        }
        var planned = TherapyNotesCollection.transcriptEdits([], in: plain)
        report("therapy-backfill-plan-3mb", ms { planned = TherapyNotesCollection.transcriptEdits(inserts, in: plain) })
        XCTAssertEqual(planned.placement.added.count, Self.sessions)
        var written = ""
        report("therapy-backfill-file-text-3mb", ms { written = NoteOutline.applying(planned.edits, to: plain) })
        let e = editor()
        defer { e.window.close() }
        e.controller.load(plain, editable: true); layoutVisible(e); draw(e)
        let apply = ms {
            XCTAssertTrue(e.controller.replaceQuietly(planned.edits, undoName: "Add Full Transcripts"))
            layoutVisible(e); draw(e)
        }
        report("therapy-backfill-editor-3mb", apply)
        XCTAssertEqual(e.controller.text, written)
        XCTAssertEqual(TranscriptFold.ranges(in: written).count, Self.sessions)
        XCTAssertLessThan(apply, 3000)
    }

    func testTherapyNoteWithFoldedTranscripts() throws {
        let text = Self.note()
        let plain = Self.note(transcript: 0)
        let length = (text as NSString).length
        print("therapy note: \(length) characters, \(text.utf8.count) bytes, \(TranscriptFold.ranges(in: text).count) transcripts; without: \((plain as NSString).length)")
        XCTAssertGreaterThan(text.utf8.count, 2_500_000)
        XCTAssertEqual(TranscriptFold.ranges(in: text).count, Self.sessions)

        let e = editor()
        defer { e.window.close() }
        // Warm fonts and caches on the small note.
        e.controller.load(plain, editable: true); layoutVisible(e); draw(e)

        // Open: load (top chunk highlighted), visible layout, one draw.
        let open = ms { e.controller.load(text, editable: true); layoutVisible(e); draw(e) }
        report("therapy-open-3mb", open)
        let highlight = ms { e.controller.storage.finishHighlighting() }
        report("therapy-highlight-rest-3mb", highlight)

        // Everything laid out (the background pass, or a jump to the end): glyphs, then typesetting.
        let glyphs = ms { e.lm.ensureGlyphs(forCharacterRange: NSRange(location: 0, length: e.controller.storage.length)) }
        report("therapy-glyphs-3mb", glyphs)
        let full = ms { e.lm.ensureLayout(for: e.tv.textContainer!) }
        report("therapy-full-layout-3mb", full)
        let height = laidOutHeight(e)

        // The same sessions without transcripts, for the height a folded transcript adds.
        let reference = editor()
        defer { reference.window.close() }
        reference.controller.load(plain, editable: true)
        reference.controller.storage.finishHighlighting()
        let plainHeight = laidOutHeight(reference)
        report("therapy-height-added-per-folded-transcript-pt", (height - plainHeight) / Double(Self.sessions))

        // Typing near the top (the first session's first point), visible layout after each key.
        let at = (e.controller.text as NSString).range(of: "- ").location + 2
        e.controller.selection = NSRange(location: at, length: 0)
        e.tv.scroll(.zero)
        layoutVisible(e)
        let keys = Array("the quick brown fox jumps over a lazy dog ")
        let typing = ms {
            for i in 0..<200 {
                e.tv.insertText(String(keys[i % keys.count]), replacementRange: e.tv.selectedRange())
                layoutVisible(e)
            }
        } / 200
        report("therapy-typing-top-3mb", typing)
        XCTAssertEqual(e.tv.selectedRange().location, at + 200)
        // The same, with the caret's paragraph drawn after each key (not asserted against 24).
        let drawnTyping = ms {
            for i in 0..<200 {
                e.tv.insertText(String(keys[i % keys.count]), replacementRange: e.tv.selectedRange())
                layoutVisible(e)
                e.tv.drawCaretParagraph()
            }
        } / 200
        report("therapy-typing-drawn-top-3mb", drawnTyping)
        XCTAssertEqual(e.tv.selectedRange().location, at + 400)

        // Unfold the first session's excerpts (with its transcript) and fold it again.
        let label = (e.controller.text as NSString).range(of: TranscriptFold.label).location
        let unfold = ms { _ = e.controller.toggleExcerpts(at: label); layoutVisible(e); draw(e) }
        report("therapy-unfold-3mb", unfold)
        let expandedHeight = laidOutHeight(e)
        let refold = ms { _ = e.controller.toggleExcerpts(at: label); layoutVisible(e); draw(e) }
        report("therapy-fold-3mb", refold)

        // Scrolling: 40 jumps spread over the whole note, each laid out and drawn.
        let total = e.tv.frame.height
        let clip = e.scroll.contentView
        var worst = 0.0
        let scrolling = ms {
            for step in 0..<40 {
                let y = total * Double(step) / 40
                worst = max(worst, ms { clip.scroll(to: NSPoint(x: 0, y: y)); e.scroll.reflectScrolledClipView(clip); layoutVisible(e); draw(e) })
            }
        } / 40
        report("therapy-scroll-step-3mb", scrolling)
        report("therapy-scroll-worst-step-3mb", worst)
        print("therapy heights: collapsed \(height), without transcripts \(plainHeight), first unfolded \(expandedHeight)")

        XCTAssertLessThan((height - plainHeight) / Double(Self.sessions), 5, "a folded transcript adds no visible height")
        XCTAssertLessThan(glyphs + full, 600, "folded text is cheap to lay out")
        XCTAssertLessThan(open, 450)
        XCTAssertLessThan(typing, 24)
        XCTAssertLessThan(scrolling, 200)
    }
}
