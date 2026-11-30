import XCTest

final class RelatedNotesTests: XCTestCase {
    private func chunk(_ path: String, _ title: String, _ text: String, part: Int = 0) -> AIChunk {
        AIChunk(id: "\(path)#\(part)", path: path, title: title, location: part * 100, text: text)
    }

    private let library: [AIChunk] = [
        AIChunk(id: "open.md#0", path: "open.md", title: "Spring garden", location: 0, text: "Planting tomatoes and compost in the raised garden beds."),
        AIChunk(id: "beds.md#0", path: "beds.md", title: "Raised beds", location: 0, text: "Raised garden beds need compost before the tomatoes go in."),
        AIChunk(id: "soil.md#0", path: "soil.md", title: "Soil", location: 0, text: "Compost and soil for the garden."),
        AIChunk(id: "run.md#0", path: "run.md", title: "Marathon", location: 0, text: "Training plan for the marathon with long runs."),
    ]

    func testRanksSimilarNotesExcludesSelfAndUnrelated() {
        let related = RelatedNotes.rank(for: "open.md", chunks: library, summaries: [:], folders: [])
        XCTAssertEqual(related.map(\.path), ["beds.md", "soil.md"])
        XCTAssertFalse(related.contains { $0.path == "open.md" })
        XCTAssertTrue(related.allSatisfy { $0.score > 0 })
        XCTAssertTrue(related[0].reason.hasPrefix("Shares: "))
        let shared = related[0].reason.dropFirst("Shares: ".count).components(separatedBy: ", ")
        XCTAssertEqual(shared.count, 3)
        XCTAssertTrue(Set(shared).isSubset(of: ["raised", "garden", "beds", "compost", "tomatoes"]))
        XCTAssertTrue(RelatedNotes.rank(for: "missing.md", chunks: library, summaries: [:], folders: []).isEmpty)
        XCTAssertEqual(RelatedNotes.rank(for: "open.md", chunks: library, summaries: [:], folders: [], limit: 1).count, 1)
    }

    func testSameFolderBoostAddsAnOtherwiseUnrelatedNote() throws {
        let folders = [AIFolder(name: "Life", explanation: "", paths: ["open.md", "run.md"]),
                       AIFolder(name: "Other", explanation: "", paths: ["soil.md"])]
        let related = RelatedNotes.rank(for: "open.md", chunks: library, summaries: [:], folders: folders)
        let run = try XCTUnwrap(related.first { $0.path == "run.md" })
        XCTAssertEqual(run.score, RelatedNotes.folderBoost, accuracy: 0.0001)
        XCTAssertEqual(run.reason, "Same folder · Life")
        let unboosted = RelatedNotes.rank(for: "open.md", chunks: library, summaries: [:], folders: [])
        let boosted = try XCTUnwrap(RelatedNotes.rank(for: "open.md", chunks: library, summaries: [:],
            folders: [AIFolder(name: "Garden", explanation: "", paths: ["open.md", "soil.md"])]).first { $0.path == "soil.md" })
        let plain = try XCTUnwrap(unboosted.first { $0.path == "soil.md" })
        XCTAssertEqual(boosted.score - plain.score, RelatedNotes.folderBoost, accuracy: 0.0001)
    }

    func testStopwordsMarkdownAndShortWordsAreIgnored() {
        XCTAssertEqual(RelatedNotes.tokens("## The **Garden** and _this_ [link](x) is ok, with GARDEN’s 42 café—soil"),
                       ["garden", "link", "garden", "café", "soil"])
        let chunks = [chunk("a.md", "One", "The and with this that from there would could should."),
                      chunk("b.md", "Two", "The and with this that from there would could should.")]
        XCTAssertTrue(RelatedNotes.rank(for: "a.md", chunks: chunks, summaries: [:], folders: []).isEmpty)
    }

    func testSummariesStandInForPassageTextAndOrderIsDeterministic() {
        let chunks = [chunk("a.md", "Alpha", "zebra"), chunk("b.md", "Bravo", "unrelated words entirely"),
                      chunk("c.md", "Charlie", "unrelated words entirely")]
        let summaries = ["a.md#0": AIChunkSummary(id: "a.md#0", summary: "Pottery wheel glazes", evidence: []),
                         "b.md#0": AIChunkSummary(id: "b.md#0", summary: "Pottery wheel glazes", evidence: []),
                         "c.md#0": AIChunkSummary(id: "c.md#0", summary: "Pottery wheel glazes", evidence: [])]
        let first = RelatedNotes.rank(for: "a.md", chunks: chunks, summaries: summaries, folders: [])
        XCTAssertEqual(first.map(\.path), ["b.md", "c.md"], "Equal scores fall back to title order")
        for _ in 0..<5 { XCTAssertEqual(RelatedNotes.rank(for: "a.md", chunks: chunks, summaries: summaries, folders: []), first) }
        XCTAssertTrue(RelatedNotes.rank(for: "a.md", chunks: chunks, summaries: [:], folders: []).isEmpty)
    }

    /// 500 notes × 2 passages with summaries. Target 20 ms in the app (an optimized build measured
    /// 1.8 ms to build the index and 0.07 ms to rank); these ceilings are for the unoptimized test build.
    func testRankingFiveHundredNotesIsFast() {
        let vocabulary = ["garden", "tomato", "compost", "marathon", "training", "therapy", "family", "budget", "travel",
                          "project", "design", "writing", "reading", "sleep", "cooking", "friends", "career", "music",
                          "health", "money", "house", "school", "work", "meeting", "anxiety", "focus", "habit", "walk"]
        var chunks: [AIChunk] = []
        var summaries: [String: AIChunkSummary] = [:]
        for note in 0..<500 {
            for part in 0..<2 {
                let words = (0..<40).map { vocabulary[(note * 7 + part * 3 + $0 * ($0 % 5 + 1)) % vocabulary.count] }
                let item = chunk("note-\(note).md", "Note \(note)", String(repeating: "Passage text. ", count: 80), part: part)
                chunks.append(item)
                summaries[item.id] = AIChunkSummary(id: item.id, summary: words.joined(separator: " ") + ".", evidence: [])
            }
        }
        let folders = (0..<10).map { index in
            AIFolder(name: "Folder \(index)", explanation: "", paths: (0..<500).filter { $0 % 10 == index }.map { "note-\($0).md" })
        }
        var best = Double.infinity
        for _ in 0..<5 {
            let start = DispatchTime.now().uptimeNanoseconds
            let related = RelatedNotes.rank(for: "note-0.md", chunks: chunks, summaries: summaries, folders: folders)
            best = min(best, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            XCTAssertEqual(related.count, 5)
        }
        print(String(format: "PERF related-notes %.2f", best))
        XCTAssertLessThan(best, 120)
        // Switching notes reuses the index: ranking alone is a small fraction of the build.
        let index = RelatedNotes.Index(chunks: chunks, summaries: summaries)
        var rankOnly = Double.infinity
        for note in 0..<5 {
            let start = DispatchTime.now().uptimeNanoseconds
            XCTAssertEqual(RelatedNotes.rank(for: "note-\(note).md", in: index, folders: folders).count, 5)
            rankOnly = min(rankOnly, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        }
        print(String(format: "PERF related-notes-rank %.2f", rankOnly))
        XCTAssertLessThan(rankOnly, 30)
    }
}
