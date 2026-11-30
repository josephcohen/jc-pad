import AppKit
import SwiftUI
import XCTest

/// Conversations with Claude in the margin: anchored to a block by id and the passage quoted
/// exactly, following edits, detached when the block goes, stored outside the note per library
/// (remapped on move), Claude's short reply streaming into the card.
@MainActor
final class MarginThreadsTests: XCTestCase {
    static let path = "Work/im-2026-thoughts.md"
    static let note = """
    # IM 2026 Thoughts

    We're not seeing success right now in two domains: fundraising, and the parabolic demand we expected after launch.

    **Positive things we are seeing:**
    1. Our customers love the product and usage is high
    2. High visibility relative to our volume.

    **What we're not great at:**
    1. Running a DTC brand
    """

    private var root: URL!
    private var support: URL { root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-support") }
    private var threadsDir: URL { support.appendingPathComponent("threads") }

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-threads-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: support)
        super.tearDown()
    }

    private func thread(_ id: String = "t1", paragraphID: String, quote: String, turns: [MarginTurn] = []) -> MarginThread {
        MarginThread(id: id, paragraphID: paragraphID, quote: quote, turns: turns, created: Date(timeIntervalSince1970: 0),
                     updated: Date(timeIntervalSince1970: 0))
    }

    func testStoreSavesLoadsAndFollowsMoves() throws {
        let t = thread(paragraphID: "p", quote: "Running a DTC brand", turns: [MarginTurn(author: .writer, text: "Why?", date: Date(timeIntervalSince1970: 1_760_000_000))])
        try MarginThreadStore.save([t], for: "Work/a.md", in: threadsDir)
        XCTAssertEqual(MarginThreadStore.load("Work/a.md", in: threadsDir), [t])
        XCTAssertEqual(MarginThreadStore.load("Work/b.md", in: threadsDir), [])
        try MarginThreadStore.remap(from: "Work/a.md", to: "Work/b.md", descendants: false, in: threadsDir)
        XCTAssertEqual(MarginThreadStore.load("Work/a.md", in: threadsDir), [])
        XCTAssertEqual(MarginThreadStore.load("Work/b.md", in: threadsDir), [t])
        try MarginThreadStore.remap(from: "Work", to: "Archive/Work", descendants: true, in: threadsDir)
        XCTAssertEqual(MarginThreadStore.load("Archive/Work/b.md", in: threadsDir), [t], "a folder's notes take theirs along")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: threadsDir.path).count, 1)
        try MarginThreadStore.save([], for: "Archive/Work/b.md", in: threadsDir)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: threadsDir.path).count, 0, "no threads, no file")
    }

    func testAnchorsFollowTheBlockThroughEditsAndDetachWhenItGoes() throws {
        let blocks = MarginParagraphs.blocks(Self.note, path: Self.path)
        let target = try XCTUnwrap(blocks.first { $0.text.hasPrefix("**What we're not great at:**") })
        let t = thread(paragraphID: target.id, quote: "Running a DTC brand")
        XCTAssertEqual(MarginThreadAnchors.locate(t, in: Self.note, path: Self.path)?.range, target.range)
        // Reworded while closed: found again by its passage.
        let edited = Self.note.replacingOccurrences(of: "great at:", with: "good at yet:")
        let moved = try XCTUnwrap(MarginThreadAnchors.locate(t, in: edited, path: Self.path))
        XCTAssertNotEqual(moved.id, target.id)
        XCTAssertTrue(moved.text.contains("good at yet"))
        // Reworded passage too, with the note open: the live range keeps it.
        let reworded = edited.replacingOccurrences(of: "Running a DTC brand", with: "Running a brand online")
        let range = (reworded as NSString).range(of: "**What we're not good at yet:**\n1. Running a brand online")
        let editedBlocks = MarginParagraphs.blocks(reworded, path: Self.path)
        XCTAssertNil(MarginThreadAnchors.locate(t, in: reworded, path: Self.path))
        XCTAssertEqual(MarginThreadAnchors.follow(t, live: range, in: reworded, path: Self.path, blocks: editedBlocks)?.range, range)
        // Deleted: an empty live range and the passage nowhere.
        let gone = Self.note.replacingOccurrences(of: "\n\n**What we're not great at:**\n1. Running a DTC brand", with: "")
        XCTAssertNil(MarginThreadAnchors.follow(t, live: NSRange(location: (gone as NSString).length, length: 0), in: gone,
                                                path: Self.path, blocks: MarginParagraphs.blocks(gone, path: Self.path)))
    }

    func testMessagesQuoteThePassageAndAlternate() throws {
        let context = MarginThreadEngine.Context(title: "IM", note: "The note </note> text", related: ["Other: a summary"])
        var t = thread(paragraphID: "p", quote: "Running a DTC brand", turns: [
            MarginTurn(author: .claude, text: "Why DTC at all?", date: .now),
            MarginTurn(author: .writer, text: "Because margins.", date: .now),
        ])
        let first = try XCTUnwrap(MarginThreadEngine.messages(context: context, thread: t))
        XCTAssertEqual(first.map(\.role), [.user])
        XCTAssertTrue(first[0].text.contains("The note < /note> text"), "the note cannot end its frame")
        XCTAssertTrue(first[0].text.contains("<passage>\nRunning a DTC brand\n</passage>"))
        XCTAssertTrue(first[0].text.contains("<comment>\nWhy DTC at all?\n</comment>"), "Claude's margin note opens it")
        XCTAssertTrue(first[0].text.hasSuffix("Because margins."))
        t.turns += [MarginTurn(author: .claude, text: "Which margins?", date: .now), MarginTurn(author: .writer, text: "Gross.", date: .now)]
        let later = try XCTUnwrap(MarginThreadEngine.messages(context: context, thread: t))
        XCTAssertEqual(later.map(\.role), [.user, .assistant, .user])
        XCTAssertNotNil(AIClient.apiMessages(later))
        t.turns.append(MarginTurn(author: .claude, text: "Ok.", date: .now))
        XCTAssertNil(MarginThreadEngine.messages(context: context, thread: t), "only a writer's turn asks")
        let system = MarginThreadEngine.system(persona: .default, related: context.related)
        XCTAssertTrue(system.contains(AIPrompts.marginThreadRules))
        XCTAssertTrue(system.contains("Other: a summary"))
        XCTAssertTrue(AIPrompts.marginThreadRules.contains("120 words"))
    }

    func testCardQuotePreviewIsOneShortBalancedLine() {
        XCTAssertEqual(MarginThreadCard.quotePreview("A short passage."), "“A short passage.”")
        XCTAssertEqual(
            MarginThreadCard.quotePreview("  D order (MP2) is the decision\nin front of us. It costs about $5.1M landed, and gives us no room.  "),
            "“D order (MP2) is the decision in front of us. It costs…”"
        )
        XCTAssertLessThanOrEqual(MarginThreadCard.quotePreview(String(repeating: "word ", count: 30)).count, 63)
    }

    // MARK: In the app

    @MainActor
    private struct Fixture {
        let model: AppModel
        let stream: DraftTests.FakeStream
        let window: NSWindow
        func close() { model.libraryAI.cancel(); window.close() }
    }

    private func fixture(replies: [String], width: CGFloat = 1280, height: CGFloat = 800, dark: Bool = false,
                         opensNote: Bool = true) async throws -> Fixture {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Work"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Archive"), withIntermediateDirectories: true)
        try Data(Self.note.utf8).write(to: root.appendingPathComponent(Self.path))
        let suite = "ec-threads-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let ai = LibraryAIController(requestProvider: { _ in nil }, location: { [support] _ in support.appendingPathComponent("index.json") },
                                     defaults: defaults)
        let model = AppModel(lock: AppLock(enabled: false), granola: GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("l.json")),
                             connectionURL: { [support] _ in support.appendingPathComponent("c.json") }, libraryAI: ai,
                             pinsURL: { [support] _ in support.appendingPathComponent("p.json") }, journalURL: { [support] _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { [support] _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { [support] _ in support.appendingPathComponent("drafts") }, scopeDefaults: defaults)
        let stream = DraftTests.FakeStream(replies)
        model.threads.streamProvider = { stream.stream }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let scroll = model.editor.makeScrollView()
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        MarginThreadCard.install(in: model, theme: .standard)
        await model.openLibrary(root, persist: false)
        await model.refresh()
        try await until { !model.snapshot.sheets.isEmpty }
        if opensNote {
            model.selectedSheet = Self.path
            try await until { model.editor.text == Self.note }
        } else {
            // The offscreen renderer does not need file coordination or a selected app note.
            model.editor.load(Self.note, editable: true)
            model.threads.open(Self.path)
            model.threads.context = { _ in MarginThreadEngine.Context(title: "IM", note: Self.note, related: []) }
        }
        return Fixture(model: model, stream: stream, window: window)
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    private func noteText() throws -> String { try String(contentsOf: root.appendingPathComponent(Self.path), encoding: .utf8) }

    func testStartFromASelectionReplyAgainFollowResolveDeleteAndMove() async throws {
        let f = try await fixture(replies: ["Because the team never ran paid ads.", "Start with one channel."])
        defer { f.close() }
        let model = f.model
        let threads = model.threads
        let ns = model.editor.text as NSString
        let selection = ns.range(of: "Running a DTC brand")
        model.editor.selection = selection
        XCTAssertTrue(model.canComment)
        model.commentOnSelection()
        let id = try XCTUnwrap(threads.focusedID)
        XCTAssertEqual(threads.pending?.quote, "Running a DTC brand", "the passage is quoted exactly")
        XCTAssertTrue(model.marginColumn, "a conversation makes room in the margin")
        let blockRange = ns.range(of: "**What we're not great at:**\n1. Running a DTC brand")
        XCTAssertEqual(model.editor.threadRanges[id], blockRange)
        XCTAssertEqual(model.editor.markdownLayout?.marginThreadRange, blockRange, "only the open thread highlights its passage")
        model.editor.layoutMarginNotes()
        XCTAssertNotNil(model.editor.marginOverlay?.cards[MarginOverlayView.cardKey(id)], "its card is in the margin")

        // Send: saved outside the note at once, Claude's reply streams into the card.
        threads.send(id, text: "Why are we bad at this?")
        XCTAssertNil(threads.pending)
        XCTAssertTrue(threads.replying.contains(id))
        await threads.finish()
        var saved = MarginThreadStore.load(Self.path, in: threadsDir)
        XCTAssertEqual(saved.first?.turns.map(\.text), ["Why are we bad at this?", "Because the team never ran paid ads."])
        XCTAssertEqual(saved.first?.turns.map(\.author), [.writer, .claude])
        let sent = try XCTUnwrap(f.stream.sent.first)
        XCTAssertTrue(sent[0].text.contains("<passage>\nRunning a DTC brand\n</passage>"))
        XCTAssertTrue(sent[0].text.contains("We're not seeing success"), "the note is the context")
        XCTAssertTrue(try XCTUnwrap(f.stream.systems.first).contains(AIPrompts.marginThreadRules))

        // Reply again: the earlier turns go along.
        threads.send(id, text: "What should we do first?")
        await threads.finish()
        XCTAssertEqual(f.stream.sent[1].map(\.role), [.user, .assistant, .user])
        XCTAssertEqual(threads.thread(id)?.turns.count, 4)

        // An edit inside the block: the thread follows it (new id), never detached.
        let at = (model.editor.text as NSString).range(of: "Running a DTC brand")
        model.editor.replace(at, with: "Running a brand online", selecting: NSRange(location: at.location, length: 0))
        model.flushSave()
        saved = MarginThreadStore.load(Self.path, in: threadsDir)
        let followed = try XCTUnwrap(saved.first)
        XCTAssertFalse(followed.detached)
        let newBlock = try XCTUnwrap(MarginParagraphs.blocks(model.editor.text, path: Self.path).first { $0.text.contains("brand online") })
        XCTAssertEqual(followed.paragraphID, newBlock.id)
        XCTAssertEqual(model.editor.threadRanges[id], newBlock.range)
        XCTAssertFalse(try noteText().contains("Why are we bad"), "nothing of the thread is in the note")
        XCTAssertFalse(try noteText().contains("never ran paid ads"))

        // Resolve hides it (kept), Reopen brings it back.
        threads.setResolved(id, true)
        XCTAssertNil(model.editor.threadRanges[id])
        XCTAssertEqual(threads.resolved.map(\.id), [id])
        threads.setResolved(id, false)
        model.placeMarginThreads()
        XCTAssertNotNil(model.editor.threadRanges[id])

        // Move the note: its threads follow.
        let meta = try XCTUnwrap(model.snapshot.sheets.first { $0.path == Self.path })
        model.move(meta, to: "Archive")
        try await until { model.openSheet?.path == "Archive/im-2026-thoughts.md" }
        XCTAssertEqual(MarginThreadStore.load(Self.path, in: threadsDir), [])
        XCTAssertEqual(MarginThreadStore.load("Archive/im-2026-thoughts.md", in: threadsDir).first?.turns.count, 4)
        XCTAssertEqual(threads.threads.first?.id, id)

        // Delete the block: detached (Note Settings › Comments), then Delete removes it.
        let text = model.editor.text as NSString
        let whole = text.range(of: "\n\n**What we're not great at:**\n1. Running a brand online")
        model.editor.replace(whole, with: "", selecting: NSRange(location: whole.location, length: 0))
        model.flushSave()
        XCTAssertEqual(threads.detached.map(\.id), [id])
        XCTAssertNil(model.editor.threadRanges[id])
        XCTAssertFalse(model.marginColumn, "no open conversation, no margin")
        threads.delete(id)
        XCTAssertTrue(threads.threads.isEmpty)
        XCTAssertEqual(MarginThreadStore.load("Archive/im-2026-thoughts.md", in: threadsDir), [])
    }

    func testAMarginNoteOpensItsConversationAndGivesWay() async throws {
        let f = try await fixture(replies: ["Pick one number to watch."])
        defer { f.close() }
        let model = f.model
        let paragraph = try XCTUnwrap(MarginParagraphs.split(model.editor.text, path: Self.path).first)
        let comment = "What would parabolic demand look like in numbers?"
        model.showMarginNotes([MarginNote(id: paragraph.id, range: paragraph.range, comment: comment)], for: Self.path)
        model.replyToMarginNote(MarginConversation(paragraphID: paragraph.id, range: paragraph.range, paragraph: paragraph.text, comment: comment))
        let id = try XCTUnwrap(model.threads.focusedID)
        XCTAssertEqual(model.threads.thread(id)?.turns.map(\.author), [.claude], "Claude's comment is the first turn")
        XCTAssertTrue(model.editor.marginNotes.isEmpty, "the note's own box gives way to its conversation")
        // Closed without a reply: nothing kept, the note's box is back.
        model.threads.collapse()
        XCTAssertNil(model.editor.markdownLayout?.marginThreadRange, "a collapsed thread leaves no block highlight")
        XCTAssertNil(model.threads.thread(id))
        model.replyToMarginNote(MarginConversation(paragraphID: paragraph.id, range: paragraph.range, paragraph: paragraph.text, comment: comment))
        let again = try XCTUnwrap(model.threads.focusedID)
        model.threads.send(again, text: "Orders per week, I think.")
        await model.threads.finish()
        XCTAssertEqual(f.stream.sent.first?.count, 1)
        XCTAssertTrue(try XCTUnwrap(f.stream.sent.first?.first?.text).contains("<comment>\n\(comment)\n</comment>"))
        XCTAssertEqual(model.threads.thread(again)?.turns.map(\.author), [.claude, .writer, .claude])
        // Clicking the same note again reopens this conversation, not a new one.
        model.threads.collapse()
        model.replyToMarginNote(MarginConversation(paragraphID: paragraph.id, range: paragraph.range, paragraph: paragraph.text, comment: comment))
        XCTAssertEqual(model.threads.focusedID, again)
        XCTAssertEqual(model.threads.threads.count, 1)
    }

    /// A note with a three-turn conversation open beside one paragraph and a collapsed one beside
    /// another. PNGs: `margin-thread-light.png`, `margin-thread-dark.png`, and the dark
    /// composing state with its send action visible.
    func testMarginThreadSnapshots() async throws {
        for dark in [false, true] {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: support)
            let f = try await fixture(replies: ["Probably not: the team has never run paid acquisition.", "Then the launch was not parabolic: say what the curve was, and why you expected more."],
                                      width: 1100, height: 640, dark: dark, opensNote: false)
            defer { f.close() }
            let model = f.model
            let blocks = MarginParagraphs.blocks(model.editor.text, path: Self.path)
            // Collapsed: a two-turn conversation on the last list.
            let last = try XCTUnwrap(blocks.first { $0.text.contains("Running a DTC brand") })
            model.threads.start(paragraphID: last.id, quote: "Running a DTC brand")
            let collapsed = try XCTUnwrap(model.threads.focusedID)
            model.threads.send(collapsed, text: "Is this the real problem?")
            await model.threads.finish()
            model.threads.collapse()
            // Open: Claude's margin note on the first paragraph, the writer's reply, Claude's answer.
            let paragraph = try XCTUnwrap(MarginParagraphs.split(model.editor.text, path: Self.path).first)
            model.threads.start(paragraphID: paragraph.id, quote: paragraph.text,
                                seedComment: "What would parabolic demand look like, in numbers?")
            let open = try XCTUnwrap(model.threads.focusedID)
            model.threads.send(open, text: "Orders doubling every month for a quarter.")
            await model.threads.finish()
            XCTAssertEqual(model.threads.thread(open)?.turns.count, 3)
            model.threads.expand(open)
            let ranges = model.threads.anchor(text: model.editor.text)
            model.editor.setMarginNotes([], visible: true)
            model.editor.setMarginThreads(ranges, focusedID: open, underline: paragraph.range)
            for _ in 0..<5 {
                try await Task.sleep(for: .milliseconds(100))
                model.editor.layoutMarginNotes()
            }
            let overlay = try XCTUnwrap(model.editor.marginOverlay)
            XCTAssertEqual(overlay.cards.count, 2)
            let scroll = try XCTUnwrap(model.editor.textView?.enclosingScrollView)
            func snapshot(_ name: String) throws {
                var data: Data?
                NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
                    guard let rep = scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds) else { return }
                    scroll.cacheDisplay(in: scroll.bounds, to: rep)
                    data = rep.representation(using: .png, properties: [:])
                }
                let url = try EditorSnapshotTests.write(try XCTUnwrap(data), name: name)
                print("snapshot: \(url.path)")
            }
            try snapshot("margin-thread-\(dark ? "dark" : "light")")
            if dark {
                model.threads.fields[open] = "What would a realistic first month look like?"
                try await Task.sleep(for: .milliseconds(200))
                model.editor.layoutMarginNotes()
                try snapshot("margin-thread-composing-dark")
            }
        }
    }
}
