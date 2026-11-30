import XCTest

@MainActor
final class GranolaImportStyleTests: XCTestCase {
    private let spoken = "Private opening. We agreed to review Friday. Private ending."

    /// A journal prompt only allows the Entry category; other styles get Next steps.
    private func response(_ input: String, system: String = "") throws -> String {
        let chunk = try XCTUnwrap(try JSONDecoder().decode([AIChunk].self, from: Data(input.utf8)).first)
        let category = system.contains("spoken journal entry") ? "Entry" : "Next steps"
        let point = TranscriptSummaryEngine.Point(category: category, text: "Review on Friday.",
            evidence: [.init(chunkID: chunk.id, quote: "We agreed to review Friday.")])
        return String(decoding: try JSONEncoder().encode(["points": [point]]), as: UTF8.self)
    }

    private func client() -> GranolaClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGranolaProtocol.self]
        return GranolaClient(apiKey: "test", session: URLSession(configuration: config))
    }

    private func fixture(_ request: URLRequest) -> MockGranolaProtocol.Reply {
        switch request.url!.path {
        case "/v1/notes":
            return .init(json: #"{"notes":[{"id":"meeting","created_at":"2026-09-28T12:00:00Z"}],"hasMore":false}"#)
        case "/v1/notes/meeting":
            return .init(json: #"{"id":"meeting","title":"Weekly plans","created_at":"2026-09-28T12:00:00Z","folder_membership":[{"id":"folder","name":"Work"}],"summary_text":"Granola's own summary."}"#)
        case "/v1/notes/meeting/transcript":
            return .init(json: "{\"transcript\":[{\"text\":\"\(spoken)\",\"speaker\":\"Alex\"}]}")
        default: return .init(status: 404, json: "{}")
        }
    }

    private func withLibrary(_ body: (URL, LibraryStore, NoteConnections, GranolaController) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let connections = try NoteConnections(url: root.appendingPathComponent("support/connections.json"))
        let api = client()
        MockGranolaProtocol.reset { self.fixture($0) }
        let controller = GranolaController(clientProvider: { api }, ledgerURL: root.appendingPathComponent("support/ordinary.json"))
        let previous = (controller.allowedFolderIDs, controller.therapyFolderID, controller.importStyle)
        defer {
            controller.allowedFolderIDs = previous.0; controller.therapyFolderID = previous.1; controller.importStyle = previous.2
        }
        controller.allowedFolderIDs = []; controller.therapyFolderID = ""; controller.importStyle = .transcript
        try await body(root, LibraryStore(root: root), connections, controller)
    }

    /// A sync that adds nothing leaves the ledger file alone (2026-11-14: it was rewritten on
    /// every 15-minute tick), and the timer allows a minute's slack.
    func testASyncThatAddsNothingWritesNoLedger() async throws {
        try await withLibrary { root, store, connections, controller in
            _ = try store.writeFile("work.md", content: "# My note\n\nMy introduction.\n")
            try connections.setStyle(.transcript, path: "work.md")
            try connections.connect(path: "work.md", folderID: "folder")
            var writes = 0
            await controller.sync(into: store, connections: connections) { writes += $0.count }
            XCTAssertEqual(writes, 1)
            await controller.sync(into: store, connections: connections) { writes += $0.count }
            XCTAssertEqual(writes, 1, "nothing new")
            XCTAssertEqual(controller.ledgerSaves, 0, "an unchanged ledger is not written again")
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("support/ordinary.json").path))
            controller.startTimer {}
            XCTAssertTrue(controller.isTimerScheduled)
            XCTAssertEqual(controller.timerTolerance, 60)
            controller.stopTimer()
        }
    }

    func testEachConnectedNoteImportsItsOwnStyleAndDoesNotRewriteOldSessions() async throws {
        try await withLibrary { _, store, connections, controller in
            for (path, style) in [("therapy.md", GranolaImportStyle.summary), ("work.md", .transcript)] {
                _ = try store.writeFile(path, content: "# My note\n\nMy introduction.\n")
                try connections.setStyle(style, path: path)
                try connections.connect(path: path, folderID: "folder")
            }
            var calls = 0
            let request: AIRequest = { system, input in
                calls += 1
                XCTAssertTrue(system.contains("first person"))
                XCTAssertTrue(system.contains("Never write \"the client\""))
                return try self.response(input)
            }
            var writes = 0
            await controller.sync(into: store, connections: connections, summaryRequest: { request }) { writes += $0.count }
            XCTAssertEqual(writes, 2)
            XCTAssertEqual(calls, 1)
            let summary = try store.read("therapy.md").0
            XCTAssertTrue(summary.hasPrefix("# My note\n\nMy introduction."))
            XCTAssertTrue(summary.contains("## 2026-09-28"))
            XCTAssertTrue(summary.contains("### Weekly plans"))
            XCTAssertFalse(summary.contains("Summary (Claude)"))
            XCTAssertTrue(summary.contains("### Weekly plans\n\n**Next steps**\n\n- Review on Friday. [1]"))
            XCTAssertTrue(summary.contains("Review on Friday."))
            // The full transcript is only in the excerpts fold; the visible summary quotes the excerpt.
            XCTAssertFalse(TranscriptFold.removing(from: summary).contains("Private opening."))
            XCTAssertFalse(TranscriptFold.removing(from: summary).contains("Private ending."))
            XCTAssertTrue(summary.contains("> **Full transcript**\n\n> **Alex:** " + self.spoken))
            let transcript = try store.read("work.md").0
            XCTAssertTrue(transcript.contains("**Alex:** " + self.spoken))
            XCTAssertFalse(transcript.contains("Summary (Claude)"))
            try connections.setStyle(.summary, path: "work.md")
            await controller.sync(into: store, connections: connections,
                summaryRequest: { XCTFail("Previously imported sessions must not be summarized again"); return nil }) { _ in XCTFail("No duplicate sessions") }
            XCTAssertEqual(try store.read("work.md").0, transcript)
        }
    }

    /// Detail for "meeting" with the given extra JSON fields (no Granola summary by default).
    private func detail(_ extra: String = "") -> MockGranolaProtocol.Reply {
        .init(json: #"{"id":"meeting","title":"Weekly plans","created_at":"2026-09-28T12:00:00Z","web_url":"https://notes.granola.ai/d/meeting","folder_membership":[{"id":"folder","name":"Work"}]"# + extra + "}")
    }

    private let granolaNotes = ##","summary_markdown":"# Weekly plans\n\nI walked to the river and thought about the week.\n\n\n\n### What I noticed\n\nI felt calmer by the end.\n""##

    private func claude(_ request: @escaping AIRequest) -> GranolaImportContext {
        GranolaImportContext(request: { request }, isCurrent: { true })
    }

    func testJournalAsksClaudeDespiteGranolaNotesWithoutLinkAndTranscriptNoteIsUnaffected() async throws {
        try await withLibrary { _, store, connections, controller in
            MockGranolaProtocol.reset { request in
                request.url!.path == "/v1/notes/meeting" ? self.detail(self.granolaNotes) : self.fixture(request)
            }
            for (path, style) in [("journal.md", GranolaImportStyle.journal), ("work.md", .transcript)] {
                _ = try store.writeFile(path, content: "# Journal\n")
                try connections.setStyle(style, path: path)
                try connections.connect(path: path, folderID: "folder")
            }
            var calls = 0
            let request: AIRequest = { system, input in
                calls += 1
                XCTAssertTrue(system.contains("spoken journal entry"))
                XCTAssertTrue(system.contains("Allowed categories: Entry."))
                return try self.response(input, system: system)
            }
            await controller.sync(into: store, connections: connections, summaryRequest: { request }) { _ in }
            XCTAssertEqual(calls, 1)
            let journal = try store.read("journal.md").0
            XCTAssertTrue(journal.hasPrefix("# Journal\n\n## 2026-09-28\n\n### Weekly plans\n\nReview on Friday. [1]\n\n**Supporting excerpts**"))
            XCTAssertFalse(journal.contains("Open in Granola"))
            XCTAssertTrue(MockGranolaProtocol.paths.contains("/v1/notes/meeting/transcript"))
            XCTAssertFalse(journal.contains("**Entry**"))
            XCTAssertFalse(journal.contains("- Review"))
            XCTAssertFalse(journal.contains("(Claude)"))
            XCTAssertFalse(journal.contains("Private opening."))
            XCTAssertFalse(journal.contains("I walked to the river"), "Granola's saved note is never the entry")
            let work = try store.read("work.md").0
            XCTAssertTrue(work.contains("**Alex:** " + self.spoken))
            XCTAssertTrue(work.contains("[Open in Granola](https://notes.granola.ai/d/meeting)"), "Other styles keep the link")
            XCTAssertFalse(work.contains("(Claude)"))
        }
    }

    func testJournalWritesClaudeEntryFromTranscriptNotGranolaNotesAndNoLink() async throws {
        try await withLibrary { root, store, _, _ in
            MockGranolaProtocol.reset { request in
                request.url!.path == "/v1/notes/meeting" ? self.detail(self.granolaNotes) : self.fixture(request)
            }
            _ = try store.writeFile("journal.md", content: "# Journal\n")
            var collection = TherapyNotesCollection(store: store, ledgerURL: root.appendingPathComponent("support/journal.json"))
            collection.destination = "journal.md"
            collection.adoptsExisting = true
            var messages: [String] = []
            var calls = 0
            let request: AIRequest = { system, input in calls += 1; return try self.response(input, system: system) }
            let report = try await TherapyNotesSync(client: client(), collection: collection, folderID: "folder",
                allHistory: true, style: .journal, importContext: self.claude(request))
                .run(progress: { messages.append($0) }, canAppend: { true })
            XCTAssertEqual(report.written.count, 1)
            XCTAssertEqual(calls, 1)
            let journal = try store.read("journal.md").0
            XCTAssertTrue(journal.hasPrefix("# Journal\n\n## 2026-09-28\n\n### Weekly plans\n\nReview on Friday. [1]\n\n**Supporting excerpts**"))
            XCTAssertFalse(journal.contains("I walked to the river"))
            XCTAssertFalse(journal.contains("**What I noticed**"))
            XCTAssertFalse(journal.contains("Open in Granola"))
            XCTAssertTrue(MockGranolaProtocol.paths.contains("/v1/notes/meeting/transcript"))
            XCTAssertTrue(messages.contains { $0.contains("Fetching transcript") })
            XCTAssertTrue(messages.contains { $0.contains("Summarizing with Claude") })
            XCTAssertFalse(messages.contains { $0.contains("Adding Granola notes") })
            XCTAssertEqual(try collection.importedIDs(), ["meeting"])
        }
    }

    func testGranolaJournalEntryNormalizesTitleHeadingsAndBlankLines() {
        let entry = GranolaNoteDetail.journalEntry("""

        ## date with natasha REFLECTIONS ##

        I was nervous at first.



        ## The walk
        We went along the river.
        #### Later ###

        ```
        # not a heading
        ```
        """, title: "Date with Natasha reflections")
        XCTAssertEqual(entry, "I was nervous at first.\n\n**The walk**\nWe went along the river.\n**Later**\n\n```\n# not a heading\n```")
        XCTAssertEqual(GranolaNoteDetail.journalEntry("# Another title\n\nText.", title: "Walk"), "**Another title**\n\nText.")
        XCTAssertEqual(GranolaNoteDetail.journalEntry("### Walk\n\nText.", title: "Walk"), "**Walk**\n\nText.", "Only an H1/H2 title is dropped")
        XCTAssertNil(GranolaNoteDetail.journalEntry("# Walk\n\n \n", title: "Walk"))
        let detail = GranolaNoteDetail(id: "n", summaryText: "Plain prose.", summaryMarkdown: "\n# Walk\n")
        XCTAssertEqual(detail.journalEntry(title: "Walk"), "Plain prose.", "An empty Markdown summary falls back to the text")
    }

    func testGranolaJournalEntryHygiene() throws {
        XCTAssertEqual(GranolaNoteDetail.journalEntry("# Walk\rFirst.\r\rSecond.\r\nThird.", title: "Walk"),
                       "First.\n\nSecond.\nThird.", "Lone carriage returns are line breaks")
        XCTAssertEqual(GranolaNoteDetail.journalEntry("Before.\n\n##\n\nAfter.\n###\nEnd.", title: "Walk"),
                       "Before.\n\nAfter.\n\nEnd.", "A bare ## or ### never becomes a heading")
        XCTAssertEqual(GranolaNoteDetail.journalEntry("## Stars * and snake_case **bold**\n\nText.", title: "Walk"),
                       "**Stars \\* and snake\\_case \\*\\*bold\\*\\***\n\nText.", "Bold never breaks")
        // Over 20,000 characters: cut at the last paragraph boundary that fits, nothing appended.
        let paragraph = String(repeating: "word ", count: 199) + "end."
        let long = Array(repeating: paragraph, count: 30).joined(separator: "\n\n")
        let capped = try XCTUnwrap(GranolaNoteDetail.journalEntry(long, title: "Walk"))
        XCTAssertLessThanOrEqual(capped.count, GranolaNoteDetail.maximumJournalEntry)
        XCTAssertTrue(capped.hasSuffix("end."))
        XCTAssertTrue(long.hasPrefix(capped + "\n\n"))
        XCTAssertEqual(capped.components(separatedBy: "\n\n").count, 19)
        // One huge paragraph with no boundary: a hard cut at the limit.
        let wall = String(repeating: "x", count: 25_000)
        XCTAssertEqual(GranolaNoteDetail.journalEntry(wall, title: "Walk")?.count, GranolaNoteDetail.maximumJournalEntry)
        XCTAssertEqual(GranolaNoteDetail.journalEntry("Short.", title: "Walk"), "Short.")
    }

    /// A reinstall or a second Mac starts with an empty ledger: the day's `### title` line
    /// already in the journal means the meeting is there; a different title is still added.
    func testJournalFreshLedgerFindsTheEntryByDayAndTitle() async throws {
        try await withLibrary { root, store, _, _ in
            MockGranolaProtocol.reset { request in
                request.url!.path == "/v1/notes/meeting" ? self.detail(self.granolaNotes) : self.fixture(request)
            }
            let request: AIRequest = { system, input in try self.response(input, system: system) }
            func sync(_ journal: String) async throws -> (TherapyNotesSync.Report, String, Set<String>) {
                _ = try store.writeFile("journal.md", content: journal)
                var collection = TherapyNotesCollection(store: store,
                    ledgerURL: root.appendingPathComponent("support/fresh-\(UUID().uuidString).json"))
                collection.destination = "journal.md"
                collection.adoptsExisting = true
                let report = try await TherapyNotesSync(client: self.client(), collection: collection, folderID: "folder",
                    allHistory: true, style: .journal, importContext: self.claude(request)).run(canAppend: { true })
                return (report, try store.read("journal.md").0, try collection.importedIDs())
            }
            let present = "# Journal\n\n## 2026-09-29\n\nLater.\n\n## 2026-09-28\n\nMorning.\n\n###   weekly PLANS \n\nMy edited entry.\n"
            let (same, sameText, sameIDs) = try await sync(present)
            XCTAssertEqual(same.written.count, 0)
            XCTAssertEqual(sameText, present, "Nothing is added")
            XCTAssertEqual(sameIDs, ["meeting"], "The ID is recorded")
            // The title under another day does not count.
            let otherDay = "# Journal\n\n## 2026-09-29\n\n### Weekly plans\n\nAnother day.\n\n## 2026-09-28\n\nMorning.\n"
            let (moved, movedText, _) = try await sync(otherDay)
            XCTAssertEqual(moved.written.count, 1)
            XCTAssertEqual(movedText.components(separatedBy: "### Weekly plans").count, 3)
            let different = "# Journal\n\n## 2026-09-28\n\n### Lunch\n\nNoon.\n"
            let (added, addedText, addedIDs) = try await sync(different)
            XCTAssertEqual(added.written.count, 1, "A different title on the same day is added")
            XCTAssertTrue(addedText.hasPrefix(different + "\n## 2026-09-28\n\n### Weekly plans\n\nReview on Friday. [1]"))
            XCTAssertEqual(addedIDs, ["meeting"])
        }
    }

    /// The journal's day note with the meeting's title as a section already holds it (fresh ledger).
    func testJournalFreshLedgerFindsTheEntryInTheDayNoteByTitle() async throws {
        try await withLibrary { root, store, _, _ in
            MockGranolaProtocol.reset { request in
                request.url!.path == "/v1/notes/meeting" ? self.detail(self.granolaNotes) : self.fixture(request)
            }
            let existing = "# 2026-09-28\n\n##   weekly PLANS \n\nMy edited entry.\n"
            _ = try store.writeFile("2026-09-28.md", content: existing)
            var collection = TherapyNotesCollection(store: store, ledgerURL: root.appendingPathComponent("support/fresh.json"))
            collection.destination = "journal.md"
            collection.dailyDestination = { _ in "2026-09-28.md" }
            let request: AIRequest = { system, input in try self.response(input, system: system) }
            let report = try await TherapyNotesSync(client: self.client(), collection: collection, folderID: "folder",
                allHistory: true, style: .journal, importContext: self.claude(request)).run(canAppend: { true })
            XCTAssertEqual(report.written.count, 0)
            XCTAssertEqual(try store.read("2026-09-28.md").content, existing)
            XCTAssertEqual(try collection.importedIDs(), ["meeting"])
        }
    }

    /// The journal's own connection writes each recording into that day's note (created the
    /// way daily mode creates it), never into the old journal note, and never twice.
    func testJournalConnectionWritesIntoTheDayNoteOnce() async throws {
        try await withLibrary { root, store, connections, controller in
            MockGranolaProtocol.reset { request in
                request.url!.path == "/v1/notes/meeting" ? self.detail(self.granolaNotes) : self.fixture(request)
            }
            _ = try store.writeFile("journal.md", content: "# Journal\n\n## 2026-09-01\n\nAn older day.\n")
            try connections.connect(path: "journal.md", folderID: "folder")
            try connections.setStyle(.journal, path: "journal.md")
            let journal = try JournalNote(url: root.appendingPathComponent("support/journal-note.json"))
            try journal.set(path: "journal.md")
            let daily: (Date) throws -> String = { try journal.ensureDailyPath(for: $0, store: store) }
            let request: AIRequest = { system, input in try self.response(input, system: system) }
            let noClaude: () -> AIRequest? = { XCTFail("Imported meetings are not summarized again"); return nil }
            await controller.sync(into: store, connections: connections, journalPath: "journal.md", dailyJournalPath: daily,
                                  summaryRequest: { request }) { _ in }
            let day = try store.read("2026-09-28.md").0
            XCTAssertTrue(day.hasPrefix("# 2026-09-28\n\n## Weekly plans\n\nReview on Friday. [1]"), day)
            XCTAssertFalse(day.contains("Private opening."), "Journal entries carry no transcript")
            XCTAssertEqual(try store.read("journal.md").0, "# Journal\n\n## 2026-09-01\n\nAn older day.\n")
            XCTAssertEqual(journal.dailyPath(for: "2026-09-28"), "2026-09-28.md")
            XCTAssertEqual(journal.legacyPaths, ["journal.md"])
            await controller.sync(into: store, connections: connections, journalPath: nil,
                                  dailyJournalPaths: journal.dailyPaths.union(journal.legacyPaths), dailyJournalPath: daily,
                                  summaryRequest: noClaude) { _ in XCTFail("Ledger hit: no duplicate") }
            XCTAssertEqual(try store.read("2026-09-28.md").0, day)
        }
    }

    func testJournalWithGranolaNotesButNoTranscriptIsUnavailable() async throws {
        try await withLibrary { _, store, connections, controller in
            MockGranolaProtocol.reset { request in
                switch request.url!.path {
                case "/v1/notes/meeting": return self.detail(self.granolaNotes)
                case "/v1/notes/meeting/transcript": return .init(json: #"{"transcript":[]}"#)
                default: return self.fixture(request)
                }
            }
            _ = try store.writeFile("journal.md", content: "# Journal\n")
            try connections.connect(path: "journal.md", folderID: "folder")
            try connections.setStyle(.journal, path: "journal.md")
            await controller.sync(into: store, connections: connections, onlyNotePath: "journal.md",
                summaryRequest: { XCTFail("No Claude request without a transcript"); return nil }) { _ in XCTFail("No write") }
            XCTAssertEqual(try store.read("journal.md").0, "# Journal\n")
            XCTAssertTrue(controller.noteStatuses["journal.md"]?.contains("1 transcript unavailable") == true)
            XCTAssertTrue(controller.noteStatuses["journal.md"]?.contains("Weekly plans") == true)
        }
    }

    func testJournalImportWithoutLinkNeverDuplicatesOnSyncOrBackfill() async throws {
        try await withLibrary { _, store, connections, controller in
            MockGranolaProtocol.reset { request in
                request.url!.path == "/v1/notes/meeting" ? self.detail(self.granolaNotes) : self.fixture(request)
            }
            _ = try store.writeFile("journal.md", content: "# Journal\n")
            try connections.connect(path: "journal.md", folderID: "folder")
            try connections.setStyle(.journal, path: "journal.md")
            let request: AIRequest = { system, input in try self.response(input, system: system) }
            let noClaude: () -> AIRequest? = { XCTFail("Imported meetings are not summarized again"); return nil }
            var writes = 0
            await controller.sync(into: store, connections: connections, summaryRequest: { request }) { writes += $0.count }
            XCTAssertEqual(writes, 1)
            let imported = try store.read("journal.md").0
            XCTAssertFalse(imported.contains("Open in Granola"))
            XCTAssertFalse(imported.contains("notes.granola.ai"))
            // Automatic sync: the ledger is authoritative.
            await controller.sync(into: store, connections: connections, summaryRequest: noClaude) { _ in XCTFail("Ledger hit: no duplicate") }
            XCTAssertEqual(try store.read("journal.md").0, imported)
            XCTAssertTrue(controller.noteStatuses["journal.md"]?.contains("1 previously imported") == true)
            // Explicit backfill: the entry was rewritten, but its date heading remains, so nothing is re-added.
            let edited = "# Journal\n\n## 2026-09-28\n\nMy own rewrite of that evening.\n"
            _ = try store.writeFile("journal.md", content: edited)
            await controller.sync(into: store, connections: connections, onlyNotePath: "journal.md",
                                  summaryRequest: noClaude) { _ in XCTFail("Date heading kept: no duplicate on backfill") }
            XCTAssertEqual(try store.read("journal.md").0, edited)
        }
    }

    func testUnavailableTranscriptDoesNotBlockLaterMeetingsAndRetriesWithoutDuplicates() async throws {
        for style in GranolaImportStyle.allCases {
            for missingStatus in [200, 404] {
                try await withLibrary { _, store, connections, controller in
                    _ = try store.writeFile("note.md", content: "# My writing\n")
                    try connections.connect(path: "note.md", folderID: "folder")
                    try connections.setStyle(style, path: "note.md")
                    @MainActor func configure(available: Bool) {
                        MockGranolaProtocol.reset { request in
                            switch request.url!.path {
                            case "/v1/notes":
                                return .init(json: #"{"notes":[{"id":"missing","created_at":"2020-01-01T12:00:00Z"},{"id":"meeting","created_at":"2026-09-28T12:00:00Z"}],"hasMore":false}"#)
                            case "/v1/notes/missing":
                                return .init(json: #"{"id":"missing","title":"Older session","created_at":"2020-01-01T12:00:00Z","folder_membership":[{"id":"folder","name":"Work"}]}"#)
                            case "/v1/notes/missing/transcript":
                                return available ? .init(json: "{\"transcript\":[{\"text\":\"\(self.spoken)\",\"speaker\":\"Alex\"}]}")
                                    : .init(status: missingStatus, json: #"{"transcript":[{"text":"  \n","speaker":"Alex"}]}"#)
                            default: return self.fixture(request)
                            }
                        }
                    }
                    configure(available: false)
                    var claudeCalls = 0
                    let request: AIRequest = { system, input in claudeCalls += 1; return try self.response(input, system: system) }
                    await controller.sync(into: store, connections: connections, onlyNotePath: "note.md", summaryRequest: { request }) { _ in }
                    let first = try store.read("note.md").0
                    XCTAssertTrue(first.hasPrefix("# My writing\n"))
                    XCTAssertTrue(first.contains("### Weekly plans"))
                    XCTAssertFalse(first.contains("### Older session"))
                    XCTAssertEqual(claudeCalls, style.usesClaude ? 1 : 0)
                    let status = try XCTUnwrap(controller.noteStatuses["note.md"])
                    XCTAssertTrue(status.contains("2 meetings available from Granola · 0 previously imported"))
                    XCTAssertTrue(status.contains("1 meeting added"))
                    XCTAssertTrue(status.contains("1 transcript unavailable"))
                    XCTAssertTrue(status.contains("Older session"))
                    XCTAssertFalse(status.contains("Up to date"))
                    let record = try XCTUnwrap(connections.record(for: "note.md"))
                    let collection = TherapyNotesCollection(store: store, ledgerURL: connections.ledgerURL(for: record))
                    XCTAssertEqual(try collection.importedIDs(), ["meeting"])
                    configure(available: true)
                    await controller.sync(into: store, connections: connections, onlyNotePath: "note.md", summaryRequest: { request }) { _ in }
                    let second = try store.read("note.md").0
                    // The older meeting lands above the newer one (date order); earlier text is untouched.
                    let intro = "# My writing\n\n"
                    XCTAssertTrue(second.hasPrefix(intro + "## 2020-01-01\n\n### Older session\n\n"))
                    XCTAssertTrue(second.hasSuffix("\n\n" + first.dropFirst(intro.count)))
                    XCTAssertEqual(second.components(separatedBy: "### Weekly plans").count, 2)
                    XCTAssertEqual(try collection.importedIDs(), ["missing", "meeting"])
                    XCTAssertEqual(claudeCalls, style.usesClaude ? 2 : 0)
                    XCTAssertTrue(controller.noteStatuses["note.md"]?.contains("2 meetings available from Granola · 1 previously imported") == true)
                    XCTAssertTrue(controller.noteStatuses["note.md"]?.contains("Folder check finished") == true)
                }
            }
        }
    }

    func testExplicitBackfillRestoresClearedNoteButAutomaticSyncDoesNot() async throws {
        try await withLibrary { root, store, connections, controller in
            _ = try store.writeFile("note.md", content: "# Notes\n")
            try connections.connect(path: "note.md", folderID: "folder")
            await controller.sync(into: store, connections: connections) { _ in }
            let initial = try store.read("note.md").0
            _ = try store.writeFile("note.md", content: "# Notes\n\n")
            await controller.sync(into: store, connections: connections) { _ in XCTFail("Automatic sync must honor deletion") }
            XCTAssertEqual(try store.read("note.md").0, "# Notes\n\n")
            XCTAssertTrue(controller.noteStatuses["note.md"]?.contains("This note is empty") == true)
            await controller.sync(into: store, connections: connections, onlyNotePath: "note.md") { _ in }
            XCTAssertEqual(try store.read("note.md").0, initial)
            let backups = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("support"), includingPropertiesForKeys: nil)
            XCTAssertEqual(backups.filter { $0.lastPathComponent.contains("before-restore") }.count, 1)
        }
    }

    func testRejectedSummaryDoesNotBlockLaterMeetingOrConsumeHistory() async throws {
        try await withLibrary { _, store, connections, controller in
            _ = try store.writeFile("note.md", content: "# Notes\n")
            try connections.connect(path: "note.md", folderID: "folder")
            try connections.setStyle(.summary, path: "note.md")
            MockGranolaProtocol.reset { request in
                switch request.url!.path {
                case "/v1/notes":
                    return .init(json: #"{"notes":[{"id":"bad","created_at":"2025-01-01T12:00:00Z"},{"id":"meeting","created_at":"2026-09-28T12:00:00Z"}],"hasMore":false}"#)
                case "/v1/notes/bad":
                    return .init(json: #"{"id":"bad","title":"Failed summary","created_at":"2025-01-01T12:00:00Z","folder_membership":[{"id":"folder","name":"Work"}]}"#)
                case "/v1/notes/bad/transcript":
                    return .init(json: #"{"transcript":[{"text":"Synthetic rejected summary source.","speaker":"Alex"}]}"#)
                default: return self.fixture(request)
                }
            }
            var rejected = 0
            let request: AIRequest = { _, input in
                if input.contains("Synthetic rejected") { rejected += 1; return "invalid JSON" }
                return try self.response(input)
            }
            await controller.sync(into: store, connections: connections, onlyNotePath: "note.md", summaryRequest: { request }) { _ in }
            XCTAssertEqual(rejected, 2, "Retry is bounded")
            XCTAssertTrue(try store.read("note.md").0.contains("### Weekly plans"))
            XCTAssertFalse(try store.read("note.md").0.contains("### Failed summary"))
            XCTAssertTrue(controller.noteStatuses["note.md"]?.contains("1 meeting(s) could not be summarized") == true)
            let record = try XCTUnwrap(connections.record(for: "note.md"))
            XCTAssertEqual(try TherapyNotesCollection(store: store, ledgerURL: connections.ledgerURL(for: record)).importedIDs(), ["meeting"])
        }
    }

    func testAllTranscriptsUnavailableReportsNoImportsAndDoesNotAskClaude() async throws {
        try await withLibrary { _, store, connections, controller in
            _ = try store.writeFile("note.md", content: "# Notes\n")
            try connections.connect(path: "note.md", folderID: "folder")
            try connections.setStyle(.summary, path: "note.md")
            MockGranolaProtocol.reset { request in
                if request.url!.path.hasSuffix("/transcript") { return .init(json: #"{"transcript":[]}"#) }
                return self.fixture(request)
            }
            await controller.sync(into: store, connections: connections, onlyNotePath: "note.md",
                                  summaryRequest: { XCTFail("No Claude request for unavailable transcripts"); return nil }) { _ in XCTFail("No write") }
            XCTAssertEqual(try store.read("note.md").0, "# Notes\n")
            XCTAssertTrue(controller.noteStatuses["note.md"]?.contains("0 meetings added") == true)
            XCTAssertTrue(controller.noteStatuses["note.md"]?.contains("1 transcript unavailable") == true)
            XCTAssertFalse(controller.noteStatuses["note.md"]?.contains("Up to date") == true)
        }
    }

    func testExplicitBackfillRestoresMissingSectionWhenOtherMeetingsRemain() async throws {
        try await withLibrary { root, store, connections, controller in
            _ = try store.writeFile("note.md", content: "# Notes\n")
            try connections.connect(path: "note.md", folderID: "folder")
            await controller.sync(into: store, connections: connections) { _ in }
            let remaining = "# Notes\n\n## 2026-08-10\n\n### Another meeting\n\nMy edited summary stays.\n"
            _ = try store.writeFile("note.md", content: remaining)
            await controller.sync(into: store, connections: connections) { _ in XCTFail("Automatic sync must respect removed sections") }
            XCTAssertEqual(try store.read("note.md").content, remaining)
            var writes = 0
            await controller.sync(into: store, connections: connections, onlyNotePath: "note.md") { writes += $0.count }
            XCTAssertEqual(writes, 1, "Explicit backfill must restore a missing section despite old import history")
            let restored = try store.read("note.md").content
            XCTAssertTrue(restored.hasPrefix(remaining))
            XCTAssertTrue(restored.contains(self.spoken))
            let backups = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("support"), includingPropertiesForKeys: nil)
            XCTAssertTrue(backups.contains { $0.lastPathComponent.contains("before-restore") })
            await controller.sync(into: store, connections: connections, onlyNotePath: "note.md") { _ in XCTFail("No duplicate recovery") }
            XCTAssertEqual(try store.read("note.md").content, restored)
        }
    }

    func testBackfillOnlyWritesRequestedNoteAndDeduplicatesAcrossAllDates() async throws {
        try await withLibrary { root, store, connections, controller in
            for path in ["first.md", "second.md"] {
                _ = try store.writeFile(path, content: "# My writing\n")
                try connections.connect(path: path, folderID: "folder")
            }
            controller.allowedFolderIDs = ["ordinary"]
            controller.therapyFolderID = "legacy"
            var writes: [URL] = []
            await controller.sync(into: store, connections: connections, onlyNotePath: "second.md") { writes += $0 }
            XCTAssertEqual(writes.map(\.lastPathComponent), ["second.md"])
            XCTAssertEqual(try store.read("first.md").0, "# My writing\n")
            XCTAssertNil(controller.noteStatuses["first.md"])
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("support/ordinary.json").path))
            XCTAssertEqual(MockGranolaProtocol.paths.filter { $0 == "/v1/notes" || $0.hasPrefix("/v1/notes?") }.count, 1)
            XCTAssertTrue(MockGranolaProtocol.paths.filter { $0.hasPrefix("/v1/notes?") }
                .allSatisfy { $0.contains("created_after=2024-01-01T00:00:00Z") })
            XCTAssertTrue(controller.noteStatuses["second.md"]?.contains("1 meeting available from Granola") == true)
            let saved = try store.read("second.md").0
            await controller.sync(into: store, connections: connections, onlyNotePath: "second.md") { _ in XCTFail("No duplicate backfill") }
            XCTAssertEqual(try store.read("second.md").0, saved)
        }
    }

    func testBackfillQueuesDuringSummaryAndCancelsIfDestinationDisconnects() async throws {
        for disconnect in [false, true] {
            try await withLibrary { _, store, connections, controller in
                for path in ["first.md", "second.md"] {
                    _ = try store.writeFile(path, content: "# Notes\n")
                    try connections.connect(path: path, folderID: "folder")
                }
                try connections.setStyle(.summary, path: "first.md")
                var releaseSummary = false
                var enteredSummary = false
                let request: AIRequest = { _, input in
                    enteredSummary = true
                    while !releaseSummary { try await Task.sleep(for: .milliseconds(10)) }
                    return try self.response(input)
                }
                let first = Task {
                    await controller.sync(into: store, connections: connections, onlyNotePath: "first.md", summaryRequest: { request }) { _ in }
                }
                for _ in 0..<200 where !enteredSummary { try await Task.sleep(for: .milliseconds(10)) }
                XCTAssertTrue(enteredSummary)
                XCTAssertEqual(controller.syncingNotePath, "first.md")
                XCTAssertTrue(controller.noteStatuses["first.md"]?.contains("Summarizing with Claude · Reading the full transcript") == true)
                let second = Task {
                    await controller.sync(into: store, connections: connections, onlyNotePath: "second.md") { _ in }
                }
                for _ in 0..<200 where !controller.pendingNotePaths.contains("second.md") { try await Task.sleep(for: .milliseconds(10)) }
                XCTAssertTrue(controller.noteStatuses["second.md"]?.contains("queued") == true)
                XCTAssertEqual(try store.read("second.md").0, "# Notes\n")
                if disconnect { try connections.disconnect(path: "second.md") }
                releaseSummary = true
                await first.value
                await second.value
                XCTAssertTrue(controller.pendingNotePaths.isEmpty)
                XCTAssertNil(controller.syncingNotePath)
                XCTAssertFalse(controller.isSyncing)
                XCTAssertEqual(try store.read("second.md").0.contains(self.spoken), !disconnect)
            }
        }
    }

    func testBackfillQueuesBehindAutomaticSyncOfTheSameNoteWithoutDuplicateImports() async throws {
        try await withLibrary { _, store, connections, controller in
            _ = try store.writeFile("note.md", content: "# Notes\n")
            try connections.connect(path: "note.md", folderID: "folder")
            try connections.setStyle(.summary, path: "note.md")
            var releaseSummary = false
            var summaryCalls = 0
            var writes = 0
            let request: AIRequest = { _, input in
                summaryCalls += 1
                while !releaseSummary { try await Task.sleep(for: .milliseconds(10)) }
                return try self.response(input)
            }
            let automatic = Task {
                await controller.sync(into: store, connections: connections, summaryRequest: { request }) { writes += $0.count }
            }
            for _ in 0..<200 where summaryCalls == 0 { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(controller.syncingNotePath, "note.md")
            XCTAssertTrue(controller.pendingNotePaths.isEmpty)
            let backfill = Task {
                await controller.sync(into: store, connections: connections, onlyNotePath: "note.md",
                                      summaryRequest: { request }) { writes += $0.count }
            }
            for _ in 0..<200 where !controller.pendingNotePaths.contains("note.md") { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(controller.pendingNotePaths.contains("note.md"))
            XCTAssertTrue(controller.noteStatuses["note.md"]?.contains("queued") == true)
            XCTAssertEqual(writes, 0)
            releaseSummary = true
            await automatic.value
            await backfill.value
            XCTAssertFalse(controller.isSyncing)
            XCTAssertTrue(controller.pendingNotePaths.isEmpty)
            XCTAssertEqual(summaryCalls, 1)
            XCTAssertEqual(writes, 1)
            XCTAssertEqual(MockGranolaProtocol.paths.filter { $0.hasPrefix("/v1/notes?") || $0 == "/v1/notes" }.count, 2,
                           "The queued request must run a fresh folder check after automatic sync")
            XCTAssertTrue(try store.read("note.md").0.contains("Review on Friday."))
        }
    }

    func testMissingClaudeDoesNotImportOrConsumeMeetingAndTranscriptNeedsNoClaude() async throws {
        try await withLibrary { _, store, connections, controller in
            _ = try store.writeFile("note.md", content: "# Notes\n")
            try connections.connect(path: "note.md", folderID: "folder")
            try connections.setStyle(.summary, path: "note.md")
            await controller.sync(into: store, connections: connections) { _ in XCTFail("No summary without Claude") }
            XCTAssertTrue(controller.noteStatuses["note.md"]?.contains("Claude API key") == true)
            XCTAssertEqual(try store.read("note.md").0, "# Notes\n")
            try connections.setStyle(.transcript, path: "note.md")
            await controller.sync(into: store, connections: connections,
                summaryRequest: { XCTFail("Transcript imports do not obtain Claude credentials"); return nil }) { _ in }
            XCTAssertTrue(try store.read("note.md").0.contains(self.spoken))
        }
    }

    func testStyleChangeDuringClaudeRequestDiscardsSummaryAndRetriesCorrectly() async throws {
        try await withLibrary { _, store, connections, controller in
            _ = try store.writeFile("note.md", content: "# Notes\n")
            try connections.connect(path: "note.md", folderID: "folder")
            try connections.setStyle(.summary, path: "note.md")
            let request: AIRequest = { _, input in
                try connections.setStyle(.transcript, path: "note.md")
                return try self.response(input)
            }
            await controller.sync(into: store, connections: connections, summaryRequest: { request }) { _ in XCTFail("Changed style must not commit") }
            XCTAssertEqual(try store.read("note.md").0, "# Notes\n")
            await controller.sync(into: store, connections: connections) { _ in }
            XCTAssertTrue(try store.read("note.md").0.contains(self.spoken))
            XCTAssertFalse(try store.read("note.md").0.contains("Summary (Claude)"))
        }
    }

    func testIndividualMeetingFilesUseOnlyTheChosenImportStyle() async throws {
        for style in GranolaImportStyle.allCases {
            try await withLibrary { _, store, _, controller in
                controller.allowedFolderIDs = ["folder"]
                controller.importStyle = style
                var calls = 0
                let request: AIRequest = { system, input in calls += 1; return try self.response(input, system: system) }
                await controller.sync(into: store, summaryRequest: {
                    if style == .transcript { XCTFail("Transcript does not use Claude") }
                    return request
                }) { _ in }
                let entry = try XCTUnwrap(controller.ledger.entries["meeting"])
                XCTAssertEqual(entry.importStyle, style)
                let text = try store.read(entry.path).0
                let heading = switch style {
                case .transcript: "## Transcript"
                case .summary: "## Summary (Claude)"
                case .journal: "## Journal entry (Claude)"
                }
                XCTAssertTrue(text.contains(heading))
                XCTAssertEqual(text.contains("## Transcript"), style == .transcript)
                XCTAssertFalse(text.contains("Granola's own summary."))
                XCTAssertEqual(text.contains("Private opening."), style == .transcript)
                XCTAssertEqual(calls, style.usesClaude ? 1 : 0)
                XCTAssertTrue(MockGranolaProtocol.paths.contains { $0.hasSuffix("/transcript") })
            }
        }
    }

    /// A changed meeting rewrites its unedited journal file with Claude's entry again, never Granola's notes.
    func testUpdatedJournalMeetingFileStaysClaudesEntry() async throws {
        try await withLibrary { _, store, _, controller in
            var updated = "2026-09-28T13:00:00Z"
            MockGranolaProtocol.reset { request in
                switch request.url!.path {
                case "/v1/notes": .init(json: #"{"notes":[{"id":"meeting","created_at":"2026-09-28T12:00:00Z","updated_at":""# + updated + #""}],"hasMore":false}"#)
                case "/v1/notes/meeting": self.detail(self.granolaNotes + #","updated_at":""# + updated + #"""#)
                default: self.fixture(request)
                }
            }
            controller.allowedFolderIDs = ["folder"]
            controller.importStyle = .journal
            var calls = 0
            let request: AIRequest = { system, input in calls += 1; return try self.response(input, system: system) }
            await controller.sync(into: store, summaryRequest: { request }) { _ in }
            let entry = try XCTUnwrap(controller.ledger.entries["meeting"])
            let first = try store.read(entry.path).0
            updated = "2026-09-29T09:00:00Z"
            await controller.sync(into: store, summaryRequest: { request }) { _ in }
            XCTAssertEqual(calls, 2)
            let second = try store.read(entry.path).0
            XCTAssertEqual(second, first)
            XCTAssertTrue(second.contains("## Journal entry (Claude)"))
            XCTAssertFalse(second.contains("I walked to the river"))
            XCTAssertFalse(second.contains("## Transcript"))
            XCTAssertEqual(controller.ledger.entries["meeting"]?.updatedAt, updated)
        }
    }

    func testStylePersistsWithConnectionIdentityAndDefaultsToTranscriptForOldRecords() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("connections.json")
        let connections = try NoteConnections(url: url)
        let original = try connections.connect(path: "therapy-notes.md", folderID: "folder", usesTherapyLedger: true)
        XCTAssertEqual(original.style, .transcript)
        try connections.setStyle(.summary, path: original.path)
        try connections.remap(from: original.path, to: "Personal/sessions.md")
        let loaded = try NoteConnections(url: url)
        let moved = try XCTUnwrap(loaded.record(for: "Personal/sessions.md"))
        XCTAssertEqual(moved.id, original.id)
        XCTAssertTrue(moved.usesTherapyLedger)
        XCTAssertEqual(moved.style, .summary)
        XCTAssertNotEqual(moved.revision, original.revision)
        XCTAssertEqual(connections.ledgerURL(for: original), loaded.ledgerURL(for: moved))
    }

    func testLegacyCollectionKeepsItsFolderWhenStyleIsChosenAndDoesNotReconnectAfterDisconnect() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let connections = try NoteConnections(url: root.appendingPathComponent("connections.json"))
        try connections.setStyle(.summary, path: "therapy-notes.md", usesTherapyLedger: true, legacyFolderID: "legacy-folder")
        let first = try XCTUnwrap(connections.record(for: "therapy-notes.md"))
        XCTAssertEqual(first.folderID, "legacy-folder")
        XCTAssertTrue(first.usesTherapyLedger)
        XCTAssertEqual(first.hasConnectedFolder, true)
        try connections.disconnect(path: first.path)
        try connections.setStyle(.transcript, path: first.path, usesTherapyLedger: true, legacyFolderID: "legacy-folder")
        XCTAssertEqual(connections.record(for: first.path)?.folderID, "")
        XCTAssertEqual(connections.record(for: first.path)?.id, first.id)
    }

    func testMissingTranscriptDoesNotCreateOrConsumeAnIndividualMeeting() async throws {
        try await withLibrary { _, store, _, controller in
            MockGranolaProtocol.reset { request in
                switch request.url!.path {
                case "/v1/notes/meeting": return self.detail()
                case "/v1/notes/meeting/transcript": return .init(json: #"{"transcript":[]}"#)
                default: return self.fixture(request)
                }
            }
            controller.allowedFolderIDs = ["folder"]
            for style in GranolaImportStyle.allCases {
                controller.importStyle = style
                await controller.sync(into: store, summaryRequest: { XCTFail("Empty sources must not call Claude"); return nil }) { _ in XCTFail("No empty meeting file") }
                XCTAssertTrue(controller.ledger.entries.isEmpty)
                XCTAssertTrue(controller.lastError?.contains("no transcript") == true)
            }
            MockGranolaProtocol.reset { self.fixture($0) }
            controller.importStyle = .transcript
            await controller.sync(into: store) { _ in }
            XCTAssertNotNil(controller.ledger.entries["meeting"])
        }
    }

    func testSettingImportStyleKeepsNormalEditingAndDoesNotAdoptOldViewPreferences() async throws {
        try await withLibrary { root, store, connections, controller in
            let original = "# Therapy Notes\n\n## Summary (Claude)\nSaved summary.\n\n## Transcript\n" + self.spoken
            _ = try store.writeFile("note.md", content: original)
            let obsolete = NotePins.url(for: root).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("NoteViews/\(GranolaLedger.hash(root.standardizedFileURL.path)).json")
            try FileManager.default.createDirectory(at: obsolete.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(#"{"note.md":{"mode":"Summary","type":"Therapy"}}"#.utf8).write(to: obsolete)
            defer { try? FileManager.default.removeItem(at: obsolete) }
            let model = AppModel(lock: AppLock(enabled: false), granola: controller, connectionURL: { _ in connections.url })
            await model.openLibrary(root, persist: false)
            model.selectedSheet = "note.md"
            XCTAssertTrue(model.editor.isEditable)
            XCTAssertTrue(model.canFormat)
            XCTAssertEqual(model.editor.text, original)
            XCTAssertEqual(model.granolaImportStyle, .transcript, "A former view preference must not enable Claude imports")
            model.setGranolaImportStyle(.summary)
            XCTAssertTrue(model.editor.isEditable)
            XCTAssertEqual(model.granolaImportStyle, .summary)
            XCTAssertEqual(try store.read("note.md").0, original)
            XCTAssertFalse(model.datingExcludedPaths.contains("note.md"), "Style alone is not an imported source")
            XCTAssertEqual(model.outline.map(\.title), ["Therapy Notes", "Summary (Claude)", "Transcript"])
        }
    }
}
