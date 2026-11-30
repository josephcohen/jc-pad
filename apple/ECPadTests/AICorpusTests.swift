import XCTest

final class AICorpusTests: XCTestCase {
    private func sheet(_ text: String, path: String = "note.md", title: String = "Note") -> SheetMeta {
        SheetMeta(path: path, title: title, excerpt: "", mtime: .distantPast, group: "", content: text)
    }

    func testIncludesEntireLongNoteWithStableSourceOffsets() {
        let text = String(repeating: "A paragraph about ideas.\n\n", count: 900) + "Final connection."
        let chunks = AICorpus.chunks(from: [sheet(text)])
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertEqual(chunks.map(\.text).joined(), text)
        XCTAssertTrue(chunks.allSatisfy { $0.text.count <= 6000 })
        for chunk in chunks {
            XCTAssertEqual((text as NSString).substring(with: NSRange(location: chunk.location, length: chunk.text.utf16.count)), chunk.text)
            XCTAssertEqual(chunk.path, "note.md")
            XCTAssertEqual(chunk.title, "Note")
        }
    }

    func testDoesNotSplitUnicodeGraphemesAndUsesUTF16Locations() {
        let text = "👩🏽‍💻e\u{301}🇨🇦\r\nZ😀"
        let chunks = AICorpus.chunks(from: [sheet(text)], maxCharacters: 1)
        XCTAssertEqual(chunks.map(\.text), ["👩🏽‍💻", "e\u{301}", "🇨🇦", "Z", "😀"])
        XCTAssertEqual(chunks.map(\.location), [0, 7, 9, 15, 16])
    }

    func testPrefersParagraphThenLineBoundariesNearLimit() {
        XCTAssertEqual(AICorpus.chunks(from: [sheet("aaaa\n\nbbbbbbbb")], maxCharacters: 10).first?.text, "aaaa\n\n")
        XCTAssertEqual(AICorpus.chunks(from: [sheet("aaaaaa\nbbbbbb")], maxCharacters: 10).first?.text, "aaaaaa\n")
    }

    func testExcludesTrashAndBlankNotesWithoutConfusingSimilarFolderNames() {
        let chunks = AICorpus.chunks(from: [sheet("secret", path: ".trash/deep/note.md"), sheet(" \t\r\n"), sheet("keep", path: ".trash-like/note.md")])
        XCTAssertEqual(chunks.map(\.path), [".trash-like/note.md"])
    }

    func testIdentityStableAcrossOrderAndMetadataButChangesWithSource() throws {
        let original = try XCTUnwrap(AICorpus.chunks(from: [sheet("same")]).first)
        let metadataChanged = AICorpus.chunks(from: [sheet("other", path: "other.md"), sheet("same", title: "New title")])[1]
        XCTAssertEqual(original.id, metadataChanged.id)
        XCTAssertNotEqual(original.id, AICorpus.chunks(from: [sheet("edited")])[0].id)
        XCTAssertNotEqual(original.id, AICorpus.chunks(from: [sheet("same", path: "moved.md")])[0].id)
        let repeated = AICorpus.chunks(from: [sheet("xxxxxxxx")], maxCharacters: 2)
        XCTAssertEqual(Set(repeated.map(\.id)).count, repeated.count)
    }

    func testInvalidLimitsMakeProgressAndWhitespaceGapsRetainOriginalLocations() {
        XCTAssertEqual(AICorpus.chunks(from: [sheet("ab")], maxCharacters: 0).map(\.text), ["a", "b"])
        XCTAssertEqual(AICorpus.chunks(from: [sheet("ab")], maxCharacters: -10).map(\.text), ["a", "b"])
        let chunks = AICorpus.chunks(from: [sheet("x      y")], maxCharacters: 2)
        XCTAssertEqual(chunks.last?.location, 6)
        XCTAssertEqual(chunks.map(\.text).joined().filter { !$0.isWhitespace }, "xy")
    }

    func testLocatesExactQuoteNearestHintWithEarlierTieBreakAndOverlaps() {
        XCTAssertEqual(AICorpus.locate(quote: "same", in: "same....same", near: 7), NSRange(location: 8, length: 4))
        XCTAssertEqual(AICorpus.locate(quote: "same", in: "same....same", near: 4), NSRange(location: 0, length: 4))
        XCTAssertEqual(AICorpus.locate(quote: "aaa", in: "aaaaa", near: 2), NSRange(location: 2, length: 3))
        XCTAssertEqual(AICorpus.locate(quote: "same", in: "same....same", near: Int.max), NSRange(location: 8, length: 4))
        XCTAssertEqual(AICorpus.locate(quote: "same", in: "same....same", near: Int.min), NSRange(location: 0, length: 4))
    }

    func testQuoteMatchingIsLiteralAndReturnsUTF16Ranges() {
        XCTAssertEqual(AICorpus.locate(quote: "[a].*", in: "😀 [a].*", near: 0), NSRange(location: 3, length: 5))
        XCTAssertNil(AICorpus.locate(quote: "", in: "note", near: 0))
        XCTAssertNil(AICorpus.locate(quote: "missing", in: "note", near: 0))
        XCTAssertNil(AICorpus.locate(quote: "NOTE", in: "note", near: 0))
        XCTAssertNil(AICorpus.locate(quote: "é", in: "e\u{301}", near: 0))
    }

    func testChunkRoundTripsThroughJSON() throws {
        let chunk = try XCTUnwrap(AICorpus.chunks(from: [sheet("source")]).first)
        XCTAssertEqual(try JSONDecoder().decode(AIChunk.self, from: JSONEncoder().encode(chunk)), chunk)
    }
}
