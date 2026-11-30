import XCTest

/// Every passage's written day: day heading, else the note's first line or title, else its
/// creation date, else its modification date. Synthetic text only.
final class WrittenDateTests: XCTestCase {
    private let utc = TimeZone(secondsFromGMT: 0)!
    private let created = Date(timeIntervalSince1970: 1_767_268_800) // 2026-01-01 12:00 UTC
    private let modified = Date(timeIntervalSince1970: 1_772_366_400) // 2026-03-01 12:00 UTC

    private func sheet(_ text: String, path: String = "a.md", created: Date? = nil) -> SheetMeta {
        SheetMeta(path: path, title: MarkdownText.titleFor(text, filename: path), excerpt: "", mtime: modified,
                  group: "", content: text, created: created)
    }

    func testDayHeadingWinsOverTitleAndFileDates() {
        let text = "# March 3, 2026\n\nIntro.\n\n## October 4, 2026\n\nWalked to the harbor.\n"
        let chunks = AICorpus.chunks(from: [sheet(text, created: created)], maxCharacters: 20)
        let harbor = chunks.first { $0.text.contains("harbor") }
        XCTAssertEqual(harbor?.writtenDay, "2026-10-04", "The day heading the passage sits under")
        XCTAssertEqual(chunks.first { $0.text.contains("Intro") }?.writtenDay, "2026-03-03", "An H1 date is a day too")
    }

    func testTitleDateThenCreationThenModification() {
        XCTAssertEqual(WrittenDate.noteDay(text: "Meeting 2026-02-14\n\nBody", title: "x", created: created, modified: modified, timeZone: utc),
                       "2026-01-01", "A first line that is not only a date is no date")
        XCTAssertEqual(WrittenDate.noteDay(text: "# 2/14/2026 - Planning\n\nBody", title: "x", created: created, modified: modified, timeZone: utc),
                       "2026-02-14", "First line date (with a trailing title)")
        XCTAssertEqual(WrittenDate.noteDay(text: "Body only", title: "Feb 14, 2026", created: created, modified: modified, timeZone: utc),
                       "2026-02-14", "Title date")
        XCTAssertEqual(WrittenDate.noteDay(text: "Body only", title: "Body only", created: created, modified: modified, timeZone: utc),
                       "2026-01-01", "Creation date")
        XCTAssertEqual(WrittenDate.noteDay(text: "Body only", title: "Body only", created: nil, modified: modified, timeZone: utc),
                       "2026-03-01", "Modification date when creation is unknown")
    }

    func testDaysRunUntilNextDateOrShallowerHeading() {
        let text = """
        # Journal

        ## 10.5.26

        Morning.

        ### Notes

        Still the fifth.

        ## 10.4.26

        The fourth.

        # Appendix

        Undated.
        """
        let marks = WrittenDate.marks(in: text)
        let ns = text as NSString
        func day(_ needle: String) -> String {
            WrittenDate.day(at: ns.range(of: needle).location, marks: marks, fallback: "fallback")
        }
        XCTAssertEqual(day("Journal"), "fallback")
        XCTAssertEqual(day("Morning."), "2026-10-05")
        XCTAssertEqual(day("Still the fifth."), "2026-10-05", "A deeper heading stays in its day")
        XCTAssertEqual(day("The fourth."), "2026-10-04")
        XCTAssertEqual(day("Undated."), "fallback", "A shallower heading ends the day")
    }

    func testPeerHeadingStaysInDayAndFencesAreIgnored() {
        let text = "## Oct 3, 2026\n\nA.\n\n## Ideas\n\nB.\n\n```\n## 2020-01-01\n```\n\nC.\n"
        let marks = WrittenDate.marks(in: text)
        XCTAssertEqual(marks.map(\.day), ["2026-10-03"], "Peer headings stay in the day (as the outline nests them); fenced headings never count")
        let ns = text as NSString
        XCTAssertEqual(WrittenDate.day(at: ns.range(of: "C.").location, marks: marks, fallback: "x"), "2026-10-03")
    }

    func testChunkRunsAndQuoteDays() throws {
        let text = "# Journal\n\n## 2026-10-05\n\nToday text.\n\n## 2026-10-01\n\nOlder text.\n"
        let chunk = try XCTUnwrap(AICorpus.chunks(from: [sheet(text, created: created)]).first)
        XCTAssertEqual(chunk.writtenDay, "2026-10-05", "The title line gives way to the day its text is in")
        XCTAssertEqual(chunk.dayRuns.map(\.day), ["2026-01-01", "2026-10-05", "2026-10-01"])
        XCTAssertEqual(chunk.day(of: "Older text."), "2026-10-01")
        XCTAssertEqual(chunk.day(of: "Today text."), "2026-10-05")
        XCTAssertEqual(chunk.day(of: "Journal"), "2026-01-01")
    }

    func testYearlessHeadingsResolveAgainstToday() throws {
        let today = try XCTUnwrap(WrittenDate.parse("2026-02-10"))
        let chunk = try XCTUnwrap(AICorpus.chunks(from: [sheet("## December 30\n\nLate year.\n")], today: today).first)
        XCTAssertEqual(chunk.writtenDay, "2025-12-30")
    }

    func testDatesNeverChangeIDsOrRequests() throws {
        let text = "## 2026-10-05\n\nSame words.\n"
        let a = try XCTUnwrap(AICorpus.chunks(from: [sheet(text, created: created)]).first)
        let b = try XCTUnwrap(AICorpus.chunks(from: [sheet(text, created: nil)]).first)
        XCTAssertEqual(a.id, b.id)
        let json = String(decoding: try JSONEncoder().encode(a), as: UTF8.self)
        XCTAssertFalse(json.contains("writtenDay") || json.contains("dayRuns"), "Request input is unchanged")
        XCTAssertEqual(try JSONDecoder().decode(AIChunk.self, from: Data(json.utf8)).id, a.id)
    }

    func testStoreReadsCreationDate() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-written-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("note.md")
        try Data("Plain words.".utf8).write(to: url)
        try FileManager.default.setAttributes([.creationDate: created, .modificationDate: modified], ofItemAtPath: url.path)
        let meta = try XCTUnwrap(LibraryStore(root: root).scan().sheets.first)
        XCTAssertEqual(meta.created.map { WrittenDate.day($0, utc) }, "2026-01-01")
        XCTAssertEqual(AICorpus.chunks(from: [meta]).first?.writtenDay, WrittenDate.day(created))
    }

    func testDisplayAndMonth() {
        XCTAssertEqual(WrittenDate.display("2026-10-05"), "Oct 5, 2026")
        XCTAssertEqual(WrittenDate.month("2026-10-05"), "2026-10")
    }
}
