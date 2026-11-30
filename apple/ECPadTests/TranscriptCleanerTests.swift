import XCTest

/// Transcript cleanup uses the reading transport with no persona and a private on-disk cache.
@MainActor
final class TranscriptCleanerTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-cleaner-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    func testChunksOnlyBetweenTurnsAndMapsOneOtherAttendee() {
        let entries = [
            GranolaTranscriptEntry(text: String(repeating: "a", count: 8), speaker: "Me"),
            GranolaTranscriptEntry(text: String(repeating: "b", count: 8), speaker: "Me"),
            GranolaTranscriptEntry(text: String(repeating: "c", count: 8), speaker: "Them"),
        ]
        let turns = TranscriptCleaner.turns(entries, attendees: ["Dana Lee"])
        let chunks = TranscriptCleaner.chunks(turns, targetCharacters: 20)

        XCTAssertEqual(turns.map(\.speaker), ["Me", "Dana Lee"])
        XCTAssertEqual(chunks.count, 2)
        XCTAssertTrue(chunks[0].contains(String(repeating: "a", count: 8)))
        XCTAssertTrue(chunks[0].contains(String(repeating: "b", count: 8)))
        XCTAssertFalse(chunks[0].contains(String(repeating: "c", count: 8)))
    }

    func testRulesContinuityAssemblyProgressAndCache() async throws {
        let entries = [
            GranolaTranscriptEntry(text: String(repeating: "First topic. ", count: 8), speaker: "Me"),
            GranolaTranscriptEntry(text: String(repeating: "Second topic. ", count: 8), speaker: "Them"),
        ]
        var requests: [(String, String)] = []
        var progress: [String] = []
        let request: AIRequest = { system, input in
            requests.append((system, input))
            if requests.count == 1 { return "### Budget\n\n**Me:** First topic." }
            return "### Timing\n\n**Dana Lee:** Second topic."
        }
        let cleaner = TranscriptCleaner(cacheURL: root.appendingPathComponent("cache.json"), targetCharacters: 100)
        let first = try await cleaner.clean(entries: entries, attendees: ["Dana Lee"], request: request,
                                            isCurrent: { true }, progress: { progress.append($0) })

        XCTAssertEqual(requests.count, 2)
        XCTAssertTrue(requests[0].0.contains(AIPrompts.transcriptCleanupRules))
        XCTAssertFalse(requests[0].0.contains(AIPersona.default.effectiveText), "cleanup is persona-free")
        XCTAssertTrue(requests[1].1.contains("Previous chunk's last topic heading: Budget"), requests[1].1)
        XCTAssertEqual(progress, ["Cleaning the transcript… 1 of 2", "Cleaning the transcript… 2 of 2"])
        XCTAssertEqual(first, "### Budget\n\n**Me:** First topic.\n\n### Timing\n\n**Dana Lee:** Second topic.")

        let cached = try await cleaner.clean(entries: entries, attendees: ["Dana Lee"], request: { _, _ in
            XCTFail("the same transcript should be read from the cache")
            return ""
        }, isCurrent: { true }, progress: { _ in })
        XCTAssertEqual(cached, first)
        XCTAssertEqual(requests.count, 2)
    }

    func testNoKeyNeverBuildsARequestAndCancellationDropsReply() async throws {
        let entries = [GranolaTranscriptEntry(text: "Synthetic words.", speaker: "Me")]
        let cleaner = TranscriptCleaner(cacheURL: root.appendingPathComponent("cache.json"))
        do {
            _ = try await cleaner.clean(entries: entries, attendees: [], request: nil,
                                        isCurrent: { true }, progress: { _ in })
            XCTFail("missing key must stop before any transcript request")
        } catch {
            XCTAssertEqual(error as? TranscriptCleaner.Error, .noKey)
        }

        var current = true
        let request: AIRequest = { _, _ in current = false; return "### Topic\n\n**Me:** Synthetic words." }
        do {
            _ = try await cleaner.clean(entries: entries, attendees: [], request: request,
                                        isCurrent: { current }, progress: { _ in })
            XCTFail("a lock/library change cancels cleanup")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("cache.json").path))
    }
}
