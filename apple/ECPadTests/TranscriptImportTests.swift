import XCTest

/// Pasted Granola transcripts: parsing, date-ordered insertion, and the controller flow.
@MainActor
final class TranscriptImportTests: XCTestCase {
    private var root: URL!
    private var store: LibraryStore!
    private var ledgerURL: URL!
    private let utc = TimeZone(secondsFromGMT: 0)!
    private let spoken = "Private opening. We agreed to review Friday. Private ending."

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-transcript-import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = LibraryStore(root: root)
        ledgerURL = root.appendingPathComponent("support/ledger.json")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func day(_ text: String, in zone: TimeZone? = nil) -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone ?? utc
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.date(from: text + " 12:00")!
    }

    private func collection(_ path: String = "note.md") -> TherapyNotesCollection {
        var target = TherapyNotesCollection(store: store, ledgerURL: ledgerURL)
        target.destination = path
        target.adoptsExisting = true
        return target
    }

    @discardableResult
    private func insert(_ date: String, id: String? = nil, link: String? = nil, text: String = "Hello.",
                        into target: TherapyNotesCollection? = nil) throws -> URL? {
        try (target ?? collection()).insert(manualID: id ?? "manual:\(date)", title: "Therapy", date: day(date),
            sourceURL: link, transcript: [.init(text: text, speaker: "Me")], summary: nil, timeZone: utc)
    }

    // MARK: parseTranscript

    func testParsesLabeledParagraphsAndContinuations() {
        let entries = TherapyNotesCollection.parseTranscript("""
        Me: I have been thinking
        about the week.

        Them: Tell me more.

        It sounded hard.

        Dr. Rivera Smith: Say more about Friday.
        """)
        XCTAssertEqual(entries, [
            .init(text: "I have been thinking about the week.", speaker: "Me"),
            .init(text: "Tell me more.", speaker: "Them"),
            .init(text: "It sounded hard.", speaker: "Them"),
            .init(text: "Say more about Friday.", speaker: "Dr. Rivera Smith")
        ])
        XCTAssertEqual(TherapyNotesCollection.transcriptParagraphs(entries),
                       "**Me:** I have been thinking about the week.\n\n**Them:** Tell me more. It sounded hard.\n\n**Dr. Rivera Smith:** Say more about Friday.")
    }

    func testParsesSingleNewlineLinesUnlabeledStartAndLimits() {
        XCTAssertEqual(TherapyNotesCollection.parseTranscript("Opening words.\nThem: Hi.\r\nMe: Hello.\nAt 10:32 we began."), [
            .init(text: "Opening words.", speaker: "Me"),
            .init(text: "Hi.", speaker: "Them"),
            .init(text: "Hello. At 10:32 we began.", speaker: "Me")
        ])
        XCTAssertEqual(TherapyNotesCollection.parseTranscript(""), [])
        XCTAssertEqual(TherapyNotesCollection.parseTranscript(" \n\n  \n"), [])
        let long = String(repeating: "x", count: 41)
        XCTAssertEqual(TherapyNotesCollection.parseTranscript("\(long): not a label"),
                       [.init(text: "\(long): not a label", speaker: "Me")])
        let forty = String(repeating: "y", count: 40)
        XCTAssertEqual(TherapyNotesCollection.parseTranscript("\(forty): a label"), [.init(text: "a label", speaker: forty)])
        XCTAssertEqual(TherapyNotesCollection.parseTranscript("10:32\nhttps://notes.granola.ai/d/x"),
                       [.init(text: "10:32 https://notes.granola.ai/d/x", speaker: "Me")])
    }

    // MARK: pastedSessions (batch mode)

    func testSinglePasteUsesTheFormFields() {
        let date = day("2025-03-04")
        let paste = TherapyNotesCollection.pastedSessions("Some preamble\nMe: Hi.", title: " Therapy ", date: date,
                                                          sourceURL: " https://notes.granola.ai/d/a ", timeZone: utc)
        XCTAssertFalse(paste.isBatch)
        XCTAssertEqual(paste.sessions, [.init(date: date, title: "Therapy", sourceURL: "https://notes.granola.ai/d/a",
                                              text: "Some preamble\nMe: Hi.")])
        XCTAssertEqual(TherapyNotesCollection.pastedSessions("Me: Hi.", title: "", date: date, sourceURL: nil).sessions.first?.title, "Meeting")
    }

    func testBatchSplitsHeadersTitlesLinksAndSortsByDate() {
        let paste = TherapyNotesCollection.pastedSessions("""
        Ignored preamble before the first session.
        ## 2025-09-29 Therapy check-in
        https://notes.granola.ai/d/late

        Me: Later session.


        ## 2025-03-04
        Me: Earlier session.
        Them: Reply.

        ##   2025-06-10   Couples
        Not a link: https://notes.granola.ai/d/inline
        ## 2025-13-40 Not a date
        """, title: "Therapy", date: day("2026-01-01"), sourceURL: "https://ignored.example/x", timeZone: utc)
        XCTAssertTrue(paste.isBatch)
        XCTAssertEqual(paste.sessions.map { GranolaSync.day($0.date, utc) }, ["2025-03-04", "2025-06-10", "2025-09-29"])
        XCTAssertEqual(paste.sessions.map(\.title), ["Therapy", "Couples", "Therapy check-in"])
        XCTAssertEqual(paste.sessions.map(\.sourceURL), [nil, nil, "https://notes.granola.ai/d/late"])
        XCTAssertEqual(TherapyNotesCollection.parseTranscript(paste.sessions[0].text),
                       [.init(text: "Earlier session.", speaker: "Me"), .init(text: "Reply.", speaker: "Them")])
        XCTAssertFalse(paste.sessions[0].text.contains("Ignored preamble"))
        XCTAssertTrue(paste.sessions[1].text.contains("Not a link: https://notes.granola.ai/d/inline"))
        XCTAssertTrue(paste.sessions[1].text.contains("## 2025-13-40 Not a date"))
        XCTAssertEqual(TherapyNotesCollection.parseTranscript(paste.sessions[2].text), [.init(text: "Later session.", speaker: "Me")])
    }

    func testBatchTextFromChosenFiles() {
        let batch = TherapyNotesCollection.batchText
        XCTAssertEqual(batch("2025-09-29 Therapy check-in.md", "\nMe: Hi.\n", "Therapy"),
                       "## 2025-09-29 Therapy check in\n\nMe: Hi.")
        XCTAssertEqual(batch("2025-09-29_couples__session.txt", "Me: Hi.", "Therapy"), "## 2025-09-29 couples session\n\nMe: Hi.")
        XCTAssertEqual(batch("2025-09-29.md", "Me: Hi.", " Therapy "), "## 2025-09-29 Therapy\n\nMe: Hi.")
        XCTAssertEqual(batch("2025-09-29.md", "Me: Hi.", ""), "## 2025-09-29\n\nMe: Hi.")
        XCTAssertEqual(batch("Therapy notes.md", "Me: Hi.\n", "Therapy"), "Me: Hi.")
        XCTAssertEqual(batch("2025-09-29 Therapy.md", "\n## 2025-03-04 Earlier\nMe: Hi.", "Therapy"),
                       "## 2025-03-04 Earlier\nMe: Hi.")
        XCTAssertEqual(batch("2025-09-29 Therapy.md", "Me: Hi.\r\nThem: Hello.\r\n", "Therapy"),
                       "## 2025-09-29 Therapy\n\nMe: Hi.\nThem: Hello.")
        XCTAssertEqual(batch("notes.md", "## 2025-03-04 Earlier\r\nMe: Hi.\r\n", "Therapy"), "## 2025-03-04 Earlier\nMe: Hi.")
        // Two named files joined by a blank line parse as a two-session batch.
        let joined = batch("2025-09-29 Therapy.md", "Me: Later.", "") + "\n\n" + batch("2025-03-04 Couples.md", "Me: Earlier.", "")
        let paste = TherapyNotesCollection.pastedSessions(joined, title: "Therapy", date: day("2026-01-01"), sourceURL: nil, timeZone: utc)
        XCTAssertTrue(paste.isBatch)
        XCTAssertEqual(paste.sessions.map(\.title), ["Couples", "Therapy"])
    }

    // MARK: insert ordering

    func testInsertIntoEmptyTitledNote() throws {
        _ = try store.writeFile("note.md", content: "# Therapy\n")
        try insert("2025-03-04")
        XCTAssertEqual(try store.read("note.md").content, "# Therapy\n\n## 2025-03-04\n\n### Therapy\n\n**Me:** Hello.\n")
    }

    func testInsertBeforeBetweenAndAfterDatesWithOneBlankLine() throws {
        let later = "## 2025-09-29\n\n### Therapy\n\nLater.\n"
        let earlier = "## 2025-01-07\n\n### Therapy\n\nEarlier.\n"
        _ = try store.writeFile("note.md", content: "# Therapy\n\nIntro.\n\n" + later)
        try insert("2025-03-04", link: "https://notes.granola.ai/d/mid")
        let section = "## 2025-03-04\n\n### Therapy\n\n[Open in Granola](https://notes.granola.ai/d/mid)\n\n**Me:** Hello.\n"
        XCTAssertEqual(try store.read("note.md").content, "# Therapy\n\nIntro.\n\n" + section + "\n" + later)
        // Between two dates, and a note that is missing the blank line before the later date.
        _ = try store.writeFile("other.md", content: "# Therapy\n" + earlier + later)
        try insert("2025-03-04", id: "other", into: collection("other.md"))
        XCTAssertEqual(try store.read("other.md").content,
                       "# Therapy\n" + earlier + "\n## 2025-03-04\n\n### Therapy\n\n**Me:** Hello.\n\n" + later)
        // After every date (and after an equal date): appended at the end.
        try insert("2025-09-29", id: "same-day", text: "Same day.", into: collection("other.md"))
        XCTAssertTrue(try store.read("other.md").content.hasSuffix(later + "\n## 2025-09-29\n\n### Therapy\n\n**Me:** Same day.\n"))
        // Non-date and level-3 date headings never become insertion points.
        _ = try store.writeFile("third.md", content: "# T\n\n## Notes\n\n### 2026-01-01\n\nText.\n")
        try insert("2025-03-04", id: "third", into: collection("third.md"))
        XCTAssertEqual(try store.read("third.md").content,
                       "# T\n\n## Notes\n\n### 2026-01-01\n\nText.\n\n## 2025-03-04\n\n### Therapy\n\n**Me:** Hello.\n")
    }

    func testDateOrderReadsFirstAndLastDatedLevelTwoHeadings() {
        typealias C = TherapyNotesCollection
        XCTAssertNil(C.dateOrder(of: "# Therapy\n\nNo dates.\n"))
        XCTAssertNil(C.dateOrder(of: "# T\n\n## 2025-03-04\n\nOne.\n"))
        XCTAssertNil(C.dateOrder(of: "## 2025-03-04\n\n## Notes\n\n## 2025-03-04\n"), "equal first and last")
        XCTAssertEqual(C.dateOrder(of: "## 2025-03-04\n\n## 2025-09-29\n"), .ascending)
        XCTAssertEqual(C.dateOrder(of: "## 2025-09-29\n\n## 2025-03-04\n"), .descending)
        // Handwritten formats, non-date and level-3 headings, and fenced code are ignored or normalized.
        XCTAssertEqual(C.dateOrder(of: "## September 27, 2026\n\n### 2020-01-01\n\n## Notes\n\n## 9.20.26\n"), .descending)
        XCTAssertEqual(C.dateOrder(of: "## 9.20.26\n\n```\n## 2020-01-01\n```\n\n## September 27, 2026\n"), .ascending)
    }

    func testDescendingNotePlacesNewerAtTopOlderAtBottomAndMiddleBetween() throws {
        let intro = "# Therapy\n\nIntro.\n\n"
        let late = "## 2025-09-29\n\n### Therapy\n\nLate.\n"
        let early = "## 2025-01-07\n\n### Therapy\n\nEarly.\n"
        func section(_ date: String, _ text: String = "Hello.") -> String { "## \(date)\n\n### Therapy\n\n**Me:** \(text)\n" }
        _ = try store.writeFile("note.md", content: intro + late + "\n" + early)
        try insert("2025-12-01")
        XCTAssertEqual(try store.read("note.md").content, intro + section("2025-12-01") + "\n" + late + "\n" + early)
        try insert("2024-06-01")
        XCTAssertEqual(try store.read("note.md").content,
                       intro + section("2025-12-01") + "\n" + late + "\n" + early + "\n" + section("2024-06-01"))
        try insert("2025-03-04")
        XCTAssertEqual(try store.read("note.md").content,
                       intro + section("2025-12-01") + "\n" + late + "\n" + section("2025-03-04") + "\n" + early + "\n" + section("2024-06-01"))
        // Same day as an existing section: after it, in arrival order, in either direction.
        try insert("2025-09-29", id: "same-1", text: "Same one.")
        try insert("2025-09-29", id: "same-2", text: "Same two.")
        let descending = try store.read("note.md").content
        XCTAssertTrue(descending.contains(late + "\n" + section("2025-09-29", "Same one.") + "\n" + section("2025-09-29", "Same two.") + "\n" + section("2025-03-04")))
        _ = try store.writeFile("asc.md", content: intro + early + "\n" + late)
        try insert("2025-01-07", id: "asc-same-1", text: "Same one.", into: collection("asc.md"))
        try insert("2025-01-07", id: "asc-same-2", text: "Same two.", into: collection("asc.md"))
        XCTAssertEqual(try store.read("asc.md").content,
                       intro + early + "\n" + section("2025-01-07", "Same one.") + "\n" + section("2025-01-07", "Same two.") + "\n" + late)
    }

    func testInsertNeverDuplicatesByLinkOrManualID() throws {
        let original = "# Therapy\n\n## March 4, 2025\nMy notes. [Link](https://notes.granola.ai/d/kept)\n"
        _ = try store.writeFile("note.md", content: original)
        XCTAssertNil(try insert("2025-03-04", id: "manual:https://notes.granola.ai/d/kept", link: "https://notes.granola.ai/d/kept"))
        XCTAssertEqual(try store.read("note.md").content, original)
        XCTAssertNotNil(try insert("2025-05-05", id: "manual:once"))
        let once = try store.read("note.md").content
        XCTAssertNil(try insert("2025-05-05", id: "manual:once"))
        XCTAssertEqual(try store.read("note.md").content, once)
        XCTAssertEqual(try collection().importedIDs(), ["manual:https://notes.granola.ai/d/kept", "manual:once"])
        let a = TherapyNotesCollection.manualID(date: day("2025-05-05"), sourceURL: nil, transcript: " Me: Hi.\n", timeZone: utc)
        XCTAssertEqual(a, TherapyNotesCollection.manualID(date: day("2025-05-05"), sourceURL: "", transcript: "Me: Hi.", timeZone: utc))
        XCTAssertTrue(a.hasPrefix("manual:2025-05-05:"))
        XCTAssertEqual(TherapyNotesCollection.manualID(date: Date(), sourceURL: "https://x.test/a", transcript: ""), "manual:https://x.test/a")
    }

    func testInsertSharesPendingIntentRecoveryWithAppend() throws {
        _ = try store.writeFile("note.md", content: "# Therapy\n\n## 2025-09-29\n\nLater.\n")
        var target = collection()
        var saves = 0
        target.persist = { data, url in
            saves += 1
            if saves == 2 { throw CocoaError(.fileWriteNoPermission) }
            try TherapyNotesCollection.persistLedger(data, to: url)
        }
        XCTAssertThrowsError(try insert("2025-03-04", into: target))
        let written = try store.read("note.md").content
        XCTAssertTrue(written.contains("## 2025-03-04"))
        // A fresh append recovers the interrupted insert through the shared ledger path.
        XCTAssertNotNil(try collection().append(meetingID: "api-meeting", title: "Later", date: day("2025-10-01"), sourceURL: nil,
            transcript: [.init(text: "New.", speaker: "Me")], timeZone: utc))
        XCTAssertTrue(try store.read("note.md").content.hasPrefix(written))
        XCTAssertEqual(try collection().importedIDs(), ["manual:2025-03-04", "api-meeting"])
        XCTAssertNil(try insert("2025-03-04"))
        // An edit after an interrupted insert is never overwritten.
        saves = 0
        _ = try store.writeFile("fresh.md", content: "# Fresh\n")
        var fresh = target
        fresh.destination = "fresh.md"
        XCTAssertThrowsError(try insert("2025-01-01", id: "fresh", into: fresh))
        let edited = try store.read("fresh.md").content + "\nAdded after crash.\n"
        _ = try store.writeFile("fresh.md", content: edited)
        XCTAssertThrowsError(try insert("2025-02-02", id: "next", into: collection("fresh.md")))
        XCTAssertEqual(try store.read("fresh.md").content, edited)
    }

    // MARK: reorder

    func testReorderedTurnsAnAscendingNoteNewestFirst() throws {
        let preamble = "# Therapy\n\nIntro I wrote.\n\n"
        let early = "## 2025-01-07\n\n### Therapy\n\nEarly.\n"
        let mid = "## March 4, 2025\n\nMy handwritten notes.\n"
        let late = "## 9.29.25\n\n### Therapy\n\nLate.\n"
        let text = preamble + early + "\n\n\n" + mid + late
        let result = try XCTUnwrap(TherapyNotesCollection.reordered(text, newestFirst: true))
        XCTAssertEqual(result, preamble + late + "\n" + mid + "\n" + early)
        XCTAssertEqual(TherapyNotesCollection.dateOrder(of: result), .descending)
        XCTAssertNil(TherapyNotesCollection.reordered(result, newestFirst: true), "already newest first")
        XCTAssertEqual(TherapyNotesCollection.reordered(result, newestFirst: false), preamble + early + "\n" + mid + "\n" + late)
        XCTAssertNil(TherapyNotesCollection.reordered(preamble + early, newestFirst: true), "one section")
        XCTAssertNil(TherapyNotesCollection.reordered("# Therapy\n\nNo dates.\n", newestFirst: true))
        // No preamble: the first section starts the file.
        XCTAssertEqual(TherapyNotesCollection.reordered(early + late, newestFirst: true), late + "\n" + early)
    }

    func testReorderedKeepsSectionContentsByteIdentical() throws {
        let rich = """
        ## 2025-01-07

        ### Therapy

        [Open in Granola](https://notes.granola.ai/d/a)

        > A quote line
        > continues here.

        <details>
        <summary>Excerpts</summary>

        **Me:** Folded.

        </details>

        ## Reflections

        Not a date, so it stays with January.

        ```
        ## 2030-01-01
        fenced, never a section
        ```

        """
        let second = "## 2025-02-02\n\n### Therapy\n\nFebruary.   \nTrailing spaces kept.\n"
        let result = try XCTUnwrap(TherapyNotesCollection.reordered("# T\n\n" + rich + "\n\n" + second, newestFirst: true))
        XCTAssertEqual(result, "# T\n\n" + second + "\n" + rich)
    }

    func testReorderedKeepsEqualDateSectionsInTheirOrder() throws {
        let a = "## 2025-05-05\n\nFirst of the day.\n"
        let b = "## May 5, 2025\n\nSecond of the day.\n"
        let c = "## 2025-06-06\n\nJune.\n"
        XCTAssertEqual(TherapyNotesCollection.reordered(a + "\n" + b + "\n" + c, newestFirst: true), c + "\n" + a + "\n" + b)
        XCTAssertEqual(TherapyNotesCollection.reordered(c + "\n" + b + "\n" + a, newestFirst: false), b + "\n" + a + "\n" + c)
        XCTAssertNil(TherapyNotesCollection.reordered(a + "\n" + b, newestFirst: true))
    }

    func testReorderRefusesPendingIntentAndChangedContent() throws {
        _ = try store.writeFile("note.md", content: "# Therapy\n\n## 2025-09-29\n\nLater.\n")
        var target = collection()
        var saves = 0
        target.persist = { data, url in
            saves += 1
            if saves == 2 { throw CocoaError(.fileWriteNoPermission) }
            try TherapyNotesCollection.persistLedger(data, to: url)
        }
        XCTAssertThrowsError(try insert("2025-03-04", into: target))
        let interrupted = try store.read("note.md").content
        XCTAssertThrowsError(try collection().reorder(newestFirst: true)) { error in
            XCTAssertEqual(error as? TherapyNotesError, .recoveryConflict)
        }
        XCTAssertEqual(try store.read("note.md").content, interrupted)
        // Recovered by the next import, then an out-of-date editor copy is refused.
        XCTAssertNil(try insert("2025-03-04"))
        XCTAssertThrowsError(try collection().reorder(newestFirst: true, expectedContent: "# Therapy\n")) { error in
            XCTAssertEqual(error as? TherapyNotesError, .changedFile)
        }
        var reported: [URL] = []
        XCTAssertEqual(try collection().reorder(newestFirst: true, expectedContent: interrupted) { reported.append($0) }, .sorted)
        XCTAssertEqual(reported.map(\.lastPathComponent), ["note.md"])
        XCTAssertTrue(try store.read("note.md").content.hasPrefix("# Therapy\n\n## 2025-09-29"))
        XCTAssertEqual(try collection().reorder(newestFirst: true), .unchanged)
    }

    // MARK: controller

    private func response(_ input: String) throws -> String {
        let chunk = try XCTUnwrap(try JSONDecoder().decode([AIChunk].self, from: Data(input.utf8)).first)
        let point = TranscriptSummaryEngine.Point(category: "Next steps", text: "Review on Friday.",
            evidence: [.init(chunkID: chunk.id, quote: "We agreed to review Friday.")])
        return String(decoding: try JSONEncoder().encode(["points": [point]]), as: UTF8.self)
    }

    private func connected(_ style: GranolaImportStyle, content: String = "# Therapy\n") throws -> (NoteConnections, GranolaController) {
        _ = try store.writeFile("note.md", content: content)
        let connections = try NoteConnections(url: root.appendingPathComponent("support/connections.json"))
        _ = try connections.connect(path: "note.md", folderID: "folder")
        try connections.setStyle(style, path: "note.md")
        let controller = GranolaController(clientProvider: {
            XCTFail("Pasted transcripts never contact Granola"); return nil
        }, ledgerURL: root.appendingPathComponent("support/ordinary.json"))
        return (connections, controller)
    }

    private func run(_ controller: GranolaController, _ connections: NoteConnections, text: String,
                     date: String = "2025-03-04", link: String? = nil, request: AIRequest? = nil,
                     canUseLibrary: @escaping () -> Bool = { true }, writes: @escaping ([URL]) -> Void = { _ in }) async {
        await controller.importTranscript(into: store, connections: connections, path: "note.md", title: "Therapy",
            date: day(date, in: .current), sourceURL: link, transcript: text,
            summaryRequest: { request ?? { _, _ in XCTFail("Transcript style never calls Claude"); return "" } },
            canUseLibrary: canUseLibrary, canAppendNote: { _ in true }, expectedNoteContent: { _ in nil }, didWrite: writes)
    }

    func testSummaryStyleSummarizesOnceAndInsertsSummaryWithLink() async throws {
        let (connections, controller) = try connected(.summary)
        var calls = 0
        let request: AIRequest = { _, input in
            calls += 1
            XCTAssertTrue(input.contains(self.spoken))
            return try self.response(input)
        }
        var writes = 0
        await run(controller, connections, text: "Me: \(spoken)", link: "https://notes.granola.ai/d/abc", request: request, writes: { writes += $0.count })
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(writes, 1)
        let note = try store.read("note.md").content
        XCTAssertTrue(note.hasPrefix("# Therapy\n\n## 2025-03-04\n\n### Therapy\n\n[Open in Granola](https://notes.granola.ai/d/abc)\n\n**Next steps**"))
        XCTAssertTrue(note.contains("Review on Friday."))
        // The pasted transcript goes into the excerpts fold, not into the visible text.
        XCTAssertFalse(note.contains("\n**Me:**"))
        XCTAssertTrue(note.hasSuffix("> **Full transcript**\n\n> **Me:** \(spoken)\n\n"), note)
        XCTAssertEqual(controller.noteStatuses["note.md"], "Added 2025-03-04 · Therapy")
        XCTAssertFalse(controller.isSyncing)
        await run(controller, connections, text: "Me: \(spoken) Edited.", link: "https://notes.granola.ai/d/abc", request: request)
        XCTAssertEqual(calls, 1, "A session already in the note is not sent to Claude again")
        XCTAssertEqual(controller.noteStatuses["note.md"], "Already in this note.")
        XCTAssertEqual(try store.read("note.md").content, note)
    }

    func testJournalStyleInsertsProseEntryWithoutLinkOrClaudeHeading() async throws {
        let (connections, controller) = try connected(.journal, content: "# Journal\n")
        var calls = 0
        let request: AIRequest = { system, input in
            calls += 1
            XCTAssertTrue(system.contains("spoken journal entry"))
            let chunk = try XCTUnwrap(try JSONDecoder().decode([AIChunk].self, from: Data(input.utf8)).first)
            let point = TranscriptSummaryEngine.Point(category: "Entry", text: "I agreed to review it on Friday.",
                evidence: [.init(chunkID: chunk.id, quote: "We agreed to review Friday.")])
            return String(decoding: try JSONEncoder().encode(["points": [point]]), as: UTF8.self)
        }
        await run(controller, connections, text: "Me: \(spoken)", link: "https://notes.granola.ai/d/abc", request: request)
        XCTAssertEqual(calls, 1)
        let note = try store.read("note.md").content
        XCTAssertTrue(note.hasPrefix("# Journal\n\n## 2025-03-04\n\n### Therapy\n\nI agreed to review it on Friday. [1]\n\n**Supporting excerpts**"))
        XCTAssertFalse(note.contains("Open in Granola"))
        // The ledger alone keeps the same paste from being added twice.
        await run(controller, connections, text: "Me: \(spoken)", link: "https://notes.granola.ai/d/abc", request: request)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(try store.read("note.md").content, note)
        XCTAssertFalse(note.contains("**Entry**"))
        XCTAssertFalse(note.contains("(Claude)"))
        XCTAssertFalse(note.contains("**Me:**"))
    }

    func testTranscriptStyleInsertsSpeakerParagraphsWithoutClaude() async throws {
        let (connections, controller) = try connected(.transcript, content: "# Therapy\n\n## 2025-09-29\n\n### Therapy\n\nLater.\n")
        await run(controller, connections, text: "Me: First thought.\n\nThem: A reply.")
        XCTAssertEqual(try store.read("note.md").content,
            "# Therapy\n\n## 2025-03-04\n\n### Therapy\n\n**Me:** First thought.\n\n**Them:** A reply.\n\n## 2025-09-29\n\n### Therapy\n\nLater.\n")
    }

    func testEmptyPasteWritesNothing() async throws {
        let (connections, controller) = try connected(.summary)
        await run(controller, connections, text: "  \n\n ", request: { _, _ in XCTFail("No Claude for empty text"); return "" },
                  writes: { _ in XCTFail("No write") })
        XCTAssertEqual(try store.read("note.md").content, "# Therapy\n")
        XCTAssertEqual(controller.noteStatuses["note.md"], "Nothing to add: the pasted transcript is empty.")
    }

    func testImportQueuesBehindActiveWorkAndChangedConnectionCancels() async throws {
        let (connections, controller) = try connected(.summary)
        var release = false
        var entered = false
        let request: AIRequest = { _, input in
            entered = true
            while !release { try await Task.sleep(for: .milliseconds(10)) }
            return try self.response(input)
        }
        let first = Task { await self.run(controller, connections, text: "Me: \(self.spoken)", date: "2025-09-29", request: request) }
        for _ in 0..<200 where !entered { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(entered)
        XCTAssertTrue(controller.isSyncing)
        XCTAssertTrue(controller.noteStatuses["note.md"]?.contains("Summarizing pasted transcript with Claude · ") == true)
        let second = Task { await self.run(controller, connections, text: "Me: \(self.spoken) Again.", date: "2025-03-04", request: request) }
        for _ in 0..<200 where !controller.pendingNotePaths.contains("note.md") { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(controller.noteStatuses["note.md"], "Import queued. Waiting for the current sync to finish…")
        XCTAssertEqual(try store.read("note.md").content, "# Therapy\n")
        release = true
        await first.value
        await second.value
        XCTAssertFalse(controller.isSyncing)
        XCTAssertTrue(controller.pendingNotePaths.isEmpty)
        let note = try store.read("note.md").content
        let early = try XCTUnwrap(note.range(of: "## 2025-03-04"))
        let late = try XCTUnwrap(note.range(of: "## 2025-09-29"))
        XCTAssertLessThan(early.lowerBound, late.lowerBound)

        // A connection change during the summary cancels without writing.
        release = false
        entered = false
        let cancelled = Task { await self.run(controller, connections, text: "Me: \(self.spoken) Third.", date: "2025-12-01", request: request) }
        for _ in 0..<200 where !entered { try await Task.sleep(for: .milliseconds(10)) }
        try connections.disconnect(path: "note.md")
        release = true
        await cancelled.value
        XCTAssertEqual(try store.read("note.md").content, note)
        XCTAssertFalse(controller.isSyncing)
    }

    func testBatchImportsReversePasteInDateOrder() async throws {
        let (connections, controller) = try connected(.transcript)
        let paste = """
        ## 2025-09-29 Therapy
        https://notes.granola.ai/d/late

        Me: The later session.

        ## 2025-03-04

        Them: The earlier session.
        """
        var writes = 0
        await run(controller, connections, text: paste, date: "2026-01-01", link: "https://ignored.example/x", writes: { writes += $0.count })
        XCTAssertEqual(writes, 2)
        let expected = "# Therapy\n\n## 2025-03-04\n\n### Therapy\n\n**Them:** The earlier session.\n\n" +
            "## 2025-09-29\n\n### Therapy\n\n[Open in Granola](https://notes.granola.ai/d/late)\n\n**Me:** The later session.\n"
        XCTAssertEqual(try store.read("note.md").content, expected)
        XCTAssertEqual(controller.noteStatuses["note.md"], "Added 2 sessions · 0 skipped as already in this note")
        await run(controller, connections, text: paste, writes: { _ in XCTFail("No duplicates") })
        XCTAssertEqual(controller.noteStatuses["note.md"], "Added 0 sessions · 2 skipped as already in this note")
        XCTAssertEqual(try store.read("note.md").content, expected)
    }

    func testReversePastedBatchKeepsADescendingNoteDescending() async throws {
        let (connections, controller) = try connected(.transcript,
            content: "# Therapy\n\n## 2025-06-01\n\nJune.\n\n## 2025-05-01\n\nMay.\n")
        let paste = """
        ## 2025-04-04
        Me: April.
        ## 2025-09-29
        Me: September.
        ## 2025-07-07
        Me: July.
        ## 2025-05-15
        Me: Mid May.
        """
        await run(controller, connections, text: paste)
        let note = try store.read("note.md").content
        XCTAssertEqual(note.components(separatedBy: "\n").filter { $0.hasPrefix("## ") },
                       ["## 2025-09-29", "## 2025-07-07", "## 2025-06-01", "## 2025-05-15", "## 2025-05-01", "## 2025-04-04"])
        XCTAssertFalse(note.contains("\n\n\n"))
        XCTAssertTrue(note.hasPrefix("# Therapy\n\n## 2025-09-29\n\n### Therapy\n\n**Me:** September.\n\n## 2025-07-07"))
    }

    func testReorderNoteReportsAndRefusesUnsavedEdits() async throws {
        let ascending = "# Therapy\n\n## 2025-03-04\n\nMarch.\n\n## 2025-09-29\n\nSeptember.\n"
        let (connections, controller) = try connected(.transcript, content: ascending)
        func reorder(canAppend: Bool) async -> Int {
            var writes = 0
            await controller.reorderNote(into: store, connections: connections, path: "note.md", newestFirst: true,
                canUseLibrary: { true }, canAppendNote: { _ in canAppend }, expectedNoteContent: { _ in nil },
                didWrite: { writes += $0.count })
            return writes
        }
        let unsaved = await reorder(canAppend: false)
        XCTAssertEqual(unsaved, 0)
        XCTAssertEqual(try store.read("note.md").content, ascending)
        XCTAssertEqual(controller.noteStatuses["note.md"], "Reorder cancelled: the note has unsaved edits.")
        let first = await reorder(canAppend: true)
        XCTAssertEqual(first, 1)
        XCTAssertEqual(try store.read("note.md").content, "# Therapy\n\n## 2025-09-29\n\nSeptember.\n\n## 2025-03-04\n\nMarch.\n")
        XCTAssertEqual(controller.noteStatuses["note.md"], "Sections are now newest first.")
        XCTAssertFalse(controller.isSyncing)
        let again = await reorder(canAppend: true)
        XCTAssertEqual(again, 0)
        XCTAssertEqual(controller.noteStatuses["note.md"], "Already newest first.")
    }

    func testBatchSummaryFailureListsDatesAndContinues() async throws {
        let (connections, controller) = try connected(.summary)
        let request: AIRequest = { _, input in
            input.contains("Unreadable") ? "not json" : try self.response(input)
        }
        await run(controller, connections, text: "## 2025-05-05\nMe: Unreadable \(spoken)\n## 2025-04-04\nMe: \(spoken)", request: request)
        let status = try XCTUnwrap(controller.noteStatuses["note.md"])
        XCTAssertTrue(status.hasPrefix("Added 1 session · 0 skipped as already in this note"), status)
        XCTAssertTrue(status.contains("Could not summarize: 2025-05-05."), status)
        let note = try store.read("note.md").content
        XCTAssertTrue(note.contains("## 2025-04-04"))
        XCTAssertFalse(note.contains("## 2025-05-05"))
    }
}
