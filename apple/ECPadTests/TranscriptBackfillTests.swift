import AppKit
import XCTest

/// The one-time full-transcript backfill (`TranscriptBackfill` + `TherapyNotesCollection.addTranscripts`):
/// placement, the privacy gate, idempotency, ledger marks and retries, guarded writes, the one-time
/// backup and the open editor's single undo step. Granola is a mock (`MockGranolaProtocol`).
@MainActor
final class TranscriptBackfillTests: XCTestCase {
    private var root: URL!
    private var store: LibraryStore!
    private var ledgerURL: URL { root.appendingPathComponent("support/connection.json") }
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private let original = TranscriptFoldTests.note

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-transcript-backfill-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = LibraryStore(root: root)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private var collection: TherapyNotesCollection {
        var collection = TherapyNotesCollection(store: store, ledgerURL: ledgerURL)
        collection.destination = "therapy.md"
        collection.adoptsExisting = true
        return collection
    }

    private func client() -> GranolaClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGranolaProtocol.self]
        return GranolaClient(apiKey: "test", session: URLSession(configuration: config), sleep: { _ in }, maxRetries: 1)
    }

    private func backfill() -> TranscriptBackfill {
        TranscriptBackfill(client: client(), collection: collection, folderID: "folder", otherSpeaker: "Therapist")
    }

    /// The note plus a ledger that imported `imported` (as sync wrote it), no transcript marks.
    private func seed(_ note: String? = nil, imported: [String]) throws {
        _ = try store.writeFile("therapy.md", content: note ?? original)
        try FileManager.default.createDirectory(at: ledgerURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["created": true, "imported": imported]).write(to: ledgerURL)
    }

    private static let everyone = ["aaa", "bbb", "ccc", "gone", "moved", "manual:https://notes.granola.ai/d/old"]

    /// aaa and bbb have transcripts; ccc's is missing (404) unless `cccReady`; gone's session is not
    /// in the note; moved left the folder; `limited` answers 429 for those transcripts.
    nonisolated private static func granola(cccReady: Bool = false, limited: Set<String> = []) -> (URLRequest) -> MockGranolaProtocol.Reply {
        { request in
            let parts = request.url!.path.split(separator: "/").map(String.init)  // v1, notes, id[, transcript]
            guard parts.count >= 3, parts[1] == "notes" else { return .init(status: 404, json: "{}") }
            let id = parts[2]
            if parts.count == 4 {
                if limited.contains(id) { return .init(status: 429, json: "{}") }
                guard ["aaa", "bbb"].contains(id) || (id == "ccc" && cccReady) else { return .init(status: 404, json: "{}") }
                return .init(json: #"{"transcript":[{"text":"I said \#(id) out loud.","speaker":{"source":"microphone"}},"#
                             + #"{"text":"Noted,\n\#(id).","speaker":{"source":"speaker"}}]}"#)
            }
            let folder = id == "moved" ? "elsewhere" : "folder"
            return .init(json: #"{"id":"\#(id)","title":"Therapy","web_url":"https://notes.granola.ai/d/\#(id)","folder_membership":[{"id":"\#(folder)","name":"Therapy"}]}"#)
        }
    }

    private func transcriptRequests() -> [String] { MockGranolaProtocol.paths.filter { $0.hasSuffix("/transcript") } }

    // MARK: The pass

    func testEachSessionGetsItsTranscriptOnceAfterABackup() async throws {
        try seed(imported: Self.everyone)
        MockGranolaProtocol.reset(Self.granola())
        var writes: [URL] = []
        let report = try await backfill().run(now: now, didWrite: { writes.append($0) }, canAppend: { true })
        let note = try store.read("therapy.md").content
        XCTAssertEqual(writes.map(\.lastPathComponent), ["therapy.md"], "one write for the whole pass")
        XCTAssertEqual(report.written, 2)
        XCTAssertEqual(report.status, "Full transcripts: 2 sessions added · 3 not available from Granola · 1 not found in this note")
        XCTAssertTrue(note.contains("> [2] Back on the sixth.\n\n> **Full transcript**\n\n> **Me:** I said aaa out loud.\n\n> **Therapist:** Noted, aaa.\n\n## 2026-09-21"))
        XCTAssertTrue(note.contains("Notes I wrote myself.\n\n**Supporting excerpts**\n\n> **Full transcript**\n\n> **Me:** I said bbb out loud.\n\n> **Therapist:** Noted, bbb.\n\n## 2026-09-14"))
        XCTAssertEqual(TranscriptFold.removing(from: note), original, "nothing else in the note changed")
        // The privacy gate and the local checks: no transcript for a meeting outside the folder,
        // one whose session is gone, or a pasted one.
        XCTAssertEqual(Set(transcriptRequests()), ["/v1/notes/aaa/transcript", "/v1/notes/bbb/transcript", "/v1/notes/ccc/transcript"])
        XCTAssertFalse(MockGranolaProtocol.paths.contains { $0.contains("manual") || $0.contains("old") })
        XCTAssertEqual(try String(contentsOf: collection.transcriptBackupURL, encoding: .utf8), original)
        XCTAssertFalse(collection.transcriptBackupURL.path.hasPrefix(root.appendingPathComponent("therapy").path))
        let marks = try collection.transcriptMarks()
        XCTAssertEqual(marks["aaa"], .init(state: .added))
        XCTAssertEqual(marks["bbb"], .init(state: .added))
        XCTAssertEqual(marks["ccc"], .init(state: .unavailable, attempts: 1, retryAfter: now.addingTimeInterval(86_400)))
        XCTAssertEqual(marks["gone"], .init(state: .notInNote))
        XCTAssertEqual(marks["moved"]?.state, .unavailable)
        XCTAssertEqual(marks["manual:https://notes.granola.ai/d/old"]?.state, .unavailable)

        // Nothing is due an hour later: no request, no write.
        MockGranolaProtocol.reset(Self.granola())
        let again = try await backfill().run(now: now.addingTimeInterval(3600), didWrite: { _ in XCTFail("no write") }, canAppend: { true })
        XCTAssertEqual(MockGranolaProtocol.paths, [])
        XCTAssertEqual(again.status, report.status)
        XCTAssertEqual(try store.read("therapy.md").content, note)

        // Two days later ccc's transcript is there: only the due sessions are asked for; the backup stays the first one.
        MockGranolaProtocol.reset(Self.granola(cccReady: true))
        let later = try await backfill().run(now: now.addingTimeInterval(2 * 86_400), canAppend: { true })
        XCTAssertEqual(Set(MockGranolaProtocol.paths), ["/v1/notes/ccc", "/v1/notes/ccc/transcript", "/v1/notes/moved"])
        XCTAssertEqual(later.status, "Full transcripts: 3 sessions added · 2 not available from Granola · 1 not found in this note")
        let final = try store.read("therapy.md").content
        XCTAssertEqual(TranscriptFold.ranges(in: final).count, 3)
        XCTAssertEqual(TranscriptFold.removing(from: final), original)
        XCTAssertTrue(final.hasSuffix("> [1] A quote.\n\n> **Full transcript**\n\n> **Me:** I said ccc out loud.\n\n> **Therapist:** Noted, ccc.\n"))
        XCTAssertEqual(try String(contentsOf: collection.transcriptBackupURL, encoding: .utf8), original)
        XCTAssertEqual(try collection.transcriptMarks()["moved"]?.attempts, 2)
    }

    /// A transcript already in the note (a crash before the ledger was marked) and a session
    /// imported in Transcript style are marked, never duplicated or fetched.
    func testSessionsThatAlreadyHoldTheirTranscriptAreOnlyMarked() async throws {
        let aaa = try XCTUnwrap(TranscriptFold.block([.init(text: "Earlier.", speaker: "Me")]))
        let session = try XCTUnwrap(TranscriptFold.session(linkedTo: "https://notes.granola.ai/d/aaa", in: original))
        let place = try XCTUnwrap(TranscriptFold.insertion(of: aaa, session: session, in: original))
        var note = (original as NSString).replacingCharacters(in: NSRange(location: place.location, length: 0), with: place.text)
        note = note.replacingOccurrences(of: "Notes I wrote myself.\n", with: "**Me:** One.\n\n**Them:** Two.\n\n**Me:** Three.\n")
        try seed(note, imported: ["aaa", "bbb"])
        MockGranolaProtocol.reset(Self.granola())
        let report = try await backfill().run(now: now, didWrite: { _ in XCTFail("no write") }, canAppend: { true })
        XCTAssertEqual(transcriptRequests(), [])
        XCTAssertEqual(try store.read("therapy.md").content, note)
        XCTAssertEqual(report.status, "Full transcripts: 2 sessions added · 0 not available from Granola")
        XCTAssertFalse(FileManager.default.fileExists(atPath: collection.transcriptBackupURL.path), "no write, no backup")
    }

    func testRateLimitEndsThePassAndIsRetriedLater() async throws {
        try seed(imported: ["aaa", "bbb", "ccc"])
        MockGranolaProtocol.reset(Self.granola(limited: ["bbb"]))
        let report = try await backfill().run(now: now, canAppend: { true })
        XCTAssertFalse(MockGranolaProtocol.paths.contains { $0.contains("ccc") }, "the pass stops at the rate limit")
        XCTAssertEqual(report.written, 1)
        XCTAssertEqual(report.status, "Full transcripts: 1 session added · 0 not available from Granola · 2 will retry")
        XCTAssertEqual(try collection.transcriptMarks()["bbb"], .init(state: .failed, attempts: 1, retryAfter: now.addingTimeInterval(15 * 60)))
        MockGranolaProtocol.reset(Self.granola(cccReady: true))
        _ = try await backfill().run(now: now.addingTimeInterval(20 * 60), canAppend: { true })
        XCTAssertEqual(TranscriptFold.ranges(in: try store.read("therapy.md").content).count, 3)
        XCTAssertEqual(TranscriptBackfill.retryAfter(.failed, attempts: 9, now: now), now.addingTimeInterval(86_400))
        XCTAssertEqual(TranscriptBackfill.retryAfter(.unavailable, attempts: 9, now: now), now.addingTimeInterval(7 * 86_400))
    }

    // MARK: Guards

    func testUnsavedOrChangedNotesAreNeverOverwritten() async throws {
        try seed(imported: ["aaa", "bbb"])
        MockGranolaProtocol.reset(Self.granola())
        // The open note has unsaved edits: nothing is fetched or written.
        let waiting = try await backfill().run(now: now, canAppend: { false })
        XCTAssertTrue(waiting.deferred)
        XCTAssertEqual(MockGranolaProtocol.paths, [])
        // The open note's saved text is not what is on disk: refused, nothing marked.
        do {
            _ = try await backfill().run(now: now, expectedContent: { "# Something else\n" }, canAppend: { true })
            XCTFail("a changed note must not be written")
        } catch { XCTAssertEqual(error as? TherapyNotesError, .changedFile) }
        XCTAssertEqual(try store.read("therapy.md").content, original)
        XCTAssertNil(try collection.transcriptMarks()["aaa"])
        // The editor's text moved on: refused too.
        do {
            _ = try await backfill().run(now: now, applyInEditor: { _, _ in false }, canAppend: { true })
            XCTFail("a changed editor must not be overwritten")
        } catch { XCTAssertEqual(error as? TherapyNotesError, .changedFile) }
        XCTAssertEqual(try store.read("therapy.md").content, original)
        // Open, saved and idle: the editor applies the edits; the file is left to its autosave.
        var applied: [(range: NSRange, replacement: String)] = []
        let report = try await backfill().run(now: now, expectedContent: { self.original },
                                              applyInEditor: { current, edits in
                                                  XCTAssertEqual(current, self.original); applied = edits; return true
                                              }, didWrite: { _ in XCTFail("the editor saves it") }, canAppend: { true })
        XCTAssertEqual(applied.count, 2)
        XCTAssertEqual(report.written, 2)
        XCTAssertEqual(try store.read("therapy.md").content, original)
        XCTAssertEqual(try collection.transcriptMarks()["aaa"]?.state, .added)
        XCTAssertTrue(FileManager.default.fileExists(atPath: collection.transcriptBackupURL.path))
    }

    /// In the open editor the whole backfill is one undo step, and the folds cover the transcripts.
    func testTheOpenEditorGetsOneUndoStep() throws {
        let inserts = ["aaa", "bbb", "ccc"].map { id in
            TherapyNotesCollection.TranscriptInsert(meetingID: id, sourceURL: "https://notes.granola.ai/d/\(id)",
                block: TranscriptFold.block([.init(text: "Words of \(id).", speaker: "Me"), .init(text: "Reply.", speaker: "Them")])!)
        }
        let planned = TherapyNotesCollection.transcriptEdits(inserts, in: original)
        XCTAssertEqual(planned.placement.added, ["aaa", "bbb", "ccc"])
        let c = EditorController()
        let scroll = c.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 900), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = NSRect(x: 0, y: 0, width: 900, height: 900)
        window.contentView = scroll
        defer { window.close() }
        c.load(original, editable: true)
        XCTAssertTrue(c.replaceQuietly(planned.edits, undoName: "Add Full Transcripts"))
        XCTAssertEqual(c.text, NoteOutline.applying(planned.edits, to: original))
        let folds = HiddenMarkup.runs(in: c.storage, string: c.storage.nsString, near: NSRange(location: 0, length: c.storage.length))
            .filter { $0.kind == .folded }
        XCTAssertEqual(folds.count, 3)
        for range in TranscriptFold.ranges(in: c.text) {
            let marker = (c.text as NSString).range(of: TranscriptFold.marker, range: range)
            XCTAssertTrue(folds.contains { NSLocationInRange(marker.location, $0.range) && NSMaxRange(range) <= NSMaxRange($0.range) },
                          "the transcript is inside a fold")
        }
        let undo = try XCTUnwrap(c.textView?.undoManager)
        XCTAssertEqual(undo.undoActionName, "Add Full Transcripts")
        undo.undo()
        XCTAssertEqual(c.text, original)
    }
}
