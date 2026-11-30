import XCTest

/// Full transcripts in excerpts folds stay out of every Claude and Personal OS pipeline (one rule,
/// `TranscriptFold.ranges`), while ⌘K still finds their words. The request-level checks live with
/// their fixtures: `LibraryAIControllerTests.testAnalysisAndAskNeverSendAFullTranscript` and
/// `DatingExportTests.testFullTranscriptsNeverLeaveForPersonalOS`.
@MainActor
final class TranscriptExclusionTests: XCTestCase {
    /// A word only the transcripts say.
    static let secret = "zanzibarquokka"

    /// `TranscriptFoldTests.note` with a transcript in every session.
    static func withTranscripts(_ base: String = TranscriptFoldTests.note) -> String {
        var text = base
        for id in ["aaa", "bbb", "ccc"] {
            let block = TranscriptFold.block([.init(text: "I said \(secret) in \(id).", speaker: "Me"),
                                              .init(text: "You said \(secret) too.", speaker: "Them")], other: "Therapist")!
            let session = TranscriptFold.session(linkedTo: "https://notes.granola.ai/d/\(id)", in: text)!
            let place = TranscriptFold.insertion(of: block, session: session, in: text)!
            text = (text as NSString).replacingCharacters(in: NSRange(location: place.location, length: 0), with: place.text)
        }
        return text
    }

    func testLibraryAIPassagesLeaveTranscriptsOut() {
        let text = Self.withTranscripts()
        XCTAssertTrue(text.contains(Self.secret))
        let sheet = SheetMeta(path: "therapy.md", title: "Therapy", excerpt: "", mtime: .distantPast, group: "", content: text)
        for limit in [6000, 120] {
            let chunks = AICorpus.chunks(from: [sheet], maxCharacters: limit)
            XCTAssertFalse(chunks.isEmpty)
            for chunk in chunks {
                XCTAssertFalse(chunk.text.contains(Self.secret), chunk.text)
                XCTAssertFalse(chunk.text.contains("Full transcript"))
                // A passage is still exactly the note's text at its location.
                XCTAssertEqual((text as NSString).substring(with: NSRange(location: chunk.location, length: chunk.text.utf16.count)), chunk.text)
            }
            XCTAssertEqual(chunks.map(\.text).joined().filter { !$0.isWhitespace },
                           TranscriptFold.removing(from: text).filter { !$0.isWhitespace })
            let mine = chunks.first { $0.text.contains("Notes I wrote myself") }
            XCTAssertEqual(mine?.day(of: "Notes I wrote myself"), "2026-09-21", "written days still come from the headings")
        }
        // A note without transcripts is chunked exactly as before.
        let plain = SheetMeta(path: "therapy.md", title: "Therapy", excerpt: "", mtime: .distantPast, group: "", content: TranscriptFoldTests.note)
        XCTAssertEqual(AICorpus.chunks(from: [plain]).map(\.location), [0])
    }

    /// Activities and Call Sheet evidence read the same passages as before the transcripts went
    /// in: same ids, same hashes (no reread), no transcript words.
    func testActivityPassagesAreUnchangedByTranscripts() {
        let with = NoteActivities.passages(of: "therapy.md", title: "Therapy", text: Self.withTranscripts())
        let without = NoteActivities.passages(of: "therapy.md", title: "Therapy", text: TranscriptFoldTests.note)
        XCTAssertEqual(with.count, 3)
        XCTAssertEqual(with.map(\.id), without.map(\.id))
        XCTAssertEqual(with.map(\.hash), without.map(\.hash))
        for passage in with {
            XCTAssertFalse(passage.text.contains(Self.secret))
            for chunk in NoteActivities.chunks(of: passage) { XCTAssertFalse(chunk.text.contains(Self.secret)) }
        }
    }

    func testJournalTitlesAndNoteSummariesLeaveTranscriptsOut() {
        let body = "I walked a long way today.\n\n**Supporting excerpts**\n\n> [1] A quote.\n\n> **Full transcript**\n\n> **Me:** \(Self.secret)\n"
        XCTAssertEqual(JournalTitles.prose(of: body), "I walked a long way today.")
        // Even with its label deleted, a transcript is not prose.
        let bare = "Prose here.\n\n> **Full transcript**\n\n> **Me:** \(Self.secret)\n\nMore prose."
        XCTAssertEqual(JournalTitles.prose(of: bare), "Prose here.\n\nMore prose.")
        let note = "## 2026-09-28\n\nThe session went well and I felt lighter afterwards.\n\n> **Full transcript**\n\n> **Me:** \(Self.secret)\n"
        let sessions = TranscriptSections.pending(in: note)
        XCTAssertEqual(sessions.count, 1)
        XCTAssertFalse(sessions.contains { $0.text.contains(Self.secret) })
        XCTAssertTrue(sessions[0].text.contains("felt lighter"))
    }

    /// ⌘K reads the whole note on this device: transcript words are found.
    func testSearchStillFindsTranscriptWords() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-transcript-search-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(root: root)
        _ = try store.writeFile("therapy.md", content: Self.withTranscripts())
        _ = try store.writeFile("other.md", content: "# Other\n\nNothing here.\n")
        let hits = try store.scan().search(Self.secret)
        XCTAssertEqual(hits.map(\.sheet.path), ["therapy.md"])
        XCTAssertTrue(hits[0].snippet.contains(Self.secret))
    }
}
