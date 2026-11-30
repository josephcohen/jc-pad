import XCTest

/// A long voice memo is cleaned in parts (`VoiceNoteEngine.parts`, pure): a short memo is one part,
/// unchanged; a long one is cut into parts of at most `maxPartWords` words at sentence ends (else at
/// whitespace), of similar size, losing and moving no word; odd input always ends. Synthetic words.
final class VoiceMemoPartsTests: XCTestCase {
    /// `count` words in sentences of varying length (`.`, `?`, `!`, `!”`), on one unbroken line
    /// like a dictated transcript: “word0 word1 … word6. word7 …”.
    static func sentences(words count: Int) -> String {
        let lengths = [7, 12, 19, 4, 26, 9, 15], marks = [".", "?", "!", "!\u{201D}"]
        var words: [String] = [], sentence = 0
        while words.count < count {
            let length = min(lengths[sentence % lengths.count], count - words.count)
            for index in 0..<length {
                words.append("word\(words.count)" + (index == length - 1 ? marks[sentence % marks.count] : ""))
            }
            sentence += 1
        }
        return words.joined(separator: " ")
    }

    private func words(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }

    private func endsSentence(_ part: String) -> Bool {
        let last = part.reversed().first { !"\"'”’»)]".contains($0) }
        return last == "." || last == "?" || last == "!"
    }

    /// Every part non-empty, trimmed, at most `maxPartWords` words, a run of the transcript's own
    /// text; joined with one space, the transcript's words in order.
    private func assertWellFormed(_ parts: [String], of transcript: String, file: StaticString = #filePath, line: UInt = #line) {
        for part in parts {
            XCTAssertFalse(part.isEmpty, file: file, line: line)
            XCTAssertEqual(part, part.trimmingCharacters(in: .whitespacesAndNewlines), file: file, line: line)
            XCTAssertLessThanOrEqual(words(part).count, VoiceNoteEngine.maxPartWords, file: file, line: line)
            XCTAssertTrue(transcript.contains(part), "the transcript's own text", file: file, line: line)
        }
        XCTAssertEqual(words(parts.joined(separator: " ")), words(transcript), "no word lost, added or moved", file: file, line: line)
    }

    func testAShortMemoIsOnePartUnchanged() {
        XCTAssertEqual(VoiceNoteEngine.maxPartWords, 1_500)
        XCTAssertEqual(VoiceNoteEngine.parts("  um the price is fine\n"), ["um the price is fine"])
        let limit = Self.sentences(words: VoiceNoteEngine.maxPartWords)
        XCTAssertEqual(VoiceNoteEngine.parts("\n" + limit + "  "), [limit], "exactly the limit: still one part")
        let lines = "first line.\n\nsecond   line"
        XCTAssertEqual(VoiceNoteEngine.parts(lines), [lines], "its own spacing kept")
    }

    func testALongMemoIsCutAtSentenceEndsIntoSimilarParts() {
        let transcript = Self.sentences(words: 7_200)
        let parts = VoiceNoteEngine.parts(transcript)
        assertWellFormed(parts, of: transcript)
        XCTAssertEqual(parts.count, 5, "7,200 words: five parts, not six with a sliver")
        for part in parts { XCTAssertTrue(endsSentence(part), "cut after a sentence end: …\(part.suffix(12))") }
        let sizes = parts.map { words($0).count }
        XCTAssertGreaterThan(sizes.min() ?? 0, 1_300, "similar sizes: \(sizes)")

        let justOver = Self.sentences(words: VoiceNoteEngine.maxPartWords + 1)
        let two = VoiceNoteEngine.parts(justOver)
        assertWellFormed(two, of: justOver)
        XCTAssertEqual(two.count, 2)
        XCTAssertGreaterThan(two.map { words($0).count }.min() ?? 0, 600, "no one-word last part")
    }

    func testWithoutPunctuationItCutsAtWhitespace() {
        let transcript = (0..<4_000).map { "word\($0)" }.joined(separator: " ")
        let parts = VoiceNoteEngine.parts(transcript)
        assertWellFormed(parts, of: transcript)
        XCTAssertEqual(parts.map { words($0).count }, [1_334, 1_333, 1_333])
        XCTAssertTrue(parts[0].hasSuffix("word1333"), "cut between whole words")
        XCTAssertTrue(parts[1].hasPrefix("word1334 "))
    }

    func testOddInputEnds() {
        XCTAssertEqual(VoiceNoteEngine.parts(""), [])
        XCTAssertEqual(VoiceNoteEngine.parts(" \n\t  \n"), [], "only whitespace: no parts")
        let token = String(repeating: "a", count: 200_000)
        XCTAssertEqual(VoiceNoteEngine.parts(token), [token], "one giant token: one part")
        let tokens = (0..<3).map { _ in token }.joined(separator: " ")
        XCTAssertEqual(VoiceNoteEngine.parts(tokens), [tokens], "three giant tokens are three words")

        let dots = Array(repeating: ".", count: 4_501).joined(separator: " ")
        let dotParts = VoiceNoteEngine.parts(dots)
        assertWellFormed(dotParts, of: dots)
        XCTAssertEqual(dotParts.count, 4, "every word ends a sentence")

        let quotes = Array(repeating: "”", count: 3_001).joined(separator: " ")
        assertWellFormed(VoiceNoteEngine.parts(quotes), of: quotes)

        // One sentence end right at the start, then none: never a run of one-word parts.
        let early = "Yes. " + (0..<5_000).map { "word\($0)" }.joined(separator: "\n")
        let earlyParts = VoiceNoteEngine.parts(early)
        assertWellFormed(earlyParts, of: early)
        XCTAssertEqual(earlyParts.count, 4)
        XCTAssertGreaterThan(earlyParts.map { words($0).count }.min() ?? 0, 1_000)
    }
}
