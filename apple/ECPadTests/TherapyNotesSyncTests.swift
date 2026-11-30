import XCTest

final class TherapyNotesSyncTests: XCTestCase {
    private var root: URL!
    private var store: LibraryStore!
    private var ledgerURL: URL!
    private let date = Date(timeIntervalSince1970: 1_790_467_200)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-therapy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = LibraryStore(root: root)
        ledgerURL = root.appendingPathComponent("support/therapy.json")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private var collection: TherapyNotesCollection { .init(store: store, ledgerURL: ledgerURL) }

    @discardableResult
    private func append(_ id: String = "session-1", to target: TherapyNotesCollection? = nil) throws -> URL? {
        try (target ?? collection).append(meetingID: id, title: "Session", date: date,
            sourceURL: "https://notes.granola.ai/d/\(id)",
            transcript: [.init(text: "First thought.", speaker: "Me"),
                         .init(text: "Second thought.", speaker: "Me"),
                         .init(text: "A response.", speaker: "Them")], timeZone: TimeZone(secondsFromGMT: 0)!)
    }

    func testCreatesOneNoteAndAppendsPreservingUserEdits() throws {
        XCTAssertEqual(try append()?.lastPathComponent, "therapy-notes.md")
        let first = try XCTUnwrap(store.readIfPresent("therapy-notes.md"))
        XCTAssertTrue(first.hasPrefix("# Therapy Notes\n\n## "))
        XCTAssertTrue(first.contains("**Me:** First thought. Second thought.\n\n**Them:** A response."))
        XCTAssertTrue(first.contains("[Open in Granola](https://notes.granola.ai/d/session-1)"))
        let edited = first + "\nMy own reflection.\n"
        _ = try store.writeFile("therapy-notes.md", content: edited)
        XCTAssertNil(try append())
        XCTAssertNotNil(try append("session-2"))
        let result = try XCTUnwrap(store.readIfPresent("therapy-notes.md"))
        XCTAssertTrue(result.hasPrefix(edited))
        XCTAssertEqual(result.components(separatedBy: "\n").filter { $0.hasPrefix("## ") }.count, 2)
        XCTAssertEqual(try collection.importedIDs(), ["session-1", "session-2"])
    }

    /// Summary imports put the full transcript after the excerpts, inside the fold, and mark it.
    func testSummaryImportFoldsTheFullTranscriptAfterTheExcerpts() throws {
        var target = collection
        target.foldsTranscripts = true
        target.otherSpeaker = "Therapist"
        let summary = "**Key points**\n\n- A point. [1]\n\n**Supporting excerpts**\n\n> [1] First thought.\n"
        try target.append(meetingID: "session-1", title: "Session", date: date, sourceURL: "https://notes.granola.ai/d/session-1",
                          transcript: [.init(text: "First thought.", speaker: "Me"), .init(text: "Second\nthought.", speaker: "Me"),
                                       .init(text: "A response.", speaker: "Them")],
                          summary: summary, timeZone: TimeZone(secondsFromGMT: 0)!)
        let note = try XCTUnwrap(store.readIfPresent("therapy-notes.md"))
        let tail = "> [1] First thought.\n\n> **Full transcript**\n\n> **Me:** First thought. Second thought.\n\n> **Therapist:** A response.\n"
        XCTAssertTrue(note.hasSuffix(tail + "\n"), note)
        XCTAssertEqual(TranscriptFold.ranges(in: note).count, 1)
        XCTAssertEqual(try target.transcriptMarks(), ["session-1": .init(state: .added)])
        // It opens collapsed with the excerpts: one fold from the label to the transcript's end.
        let styled = NSMutableAttributedString(string: note)
        _ = MarkdownHighlighter().highlight(styled, around: NSRange(location: 0, length: styled.length))
        let folds = HiddenMarkup.runs(in: styled, string: note as NSString, near: NSRange(location: 0, length: styled.length))
            .filter { $0.kind == .folded }
        let label = (note as NSString).range(of: TranscriptFold.label)
        XCTAssertEqual(folds.map(\.range), [NSRange(location: NSMaxRange(label), length: (note as NSString).length - 1 - NSMaxRange(label))],
                       "the blank line after the transcript stays visible")

        // Without folding (Transcript and Journal entry styles) nothing changes and nothing is marked.
        try append("session-2")
        XCTAssertEqual(TranscriptFold.ranges(in: try store.read("therapy-notes.md").content).count, 1)
        XCTAssertNil(try collection.transcriptMarks()["session-2"])
    }

    func testTranscriptMarksSurviveUnknownStatesAndOldLedgers() throws {
        try append()
        let data = try Data(contentsOf: ledgerURL)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(json["transcripts"], "no marks: the ledger is written as before")
        json["transcripts"] = ["session-1": ["state": "fromTheFuture", "attempts": 2], "session-0": ["state": "added"]]
        try JSONSerialization.data(withJSONObject: json).write(to: ledgerURL)
        XCTAssertEqual(try collection.transcriptMarks(), ["session-1": .init(state: .failed, attempts: 2), "session-0": .init(state: .added)])
        XCTAssertEqual(try collection.importedIDs(), ["session-1"])
    }

    func testEmptyNoteRestorePreservesWritingAndRejectsStaleContent() throws {
        try append()
        let original = try store.read("therapy-notes.md").content
        try collection.restoreEmptyNoteHistory()
        XCTAssertEqual(try collection.importedIDs(), ["session-1"])
        XCTAssertEqual(try store.read("therapy-notes.md").content, original)
        _ = try store.writeFile("therapy-notes.md", content: "# Title\nMy personal writing.\n")
        try collection.restoreEmptyNoteHistory()
        XCTAssertEqual(try collection.importedIDs(), ["session-1"])
        _ = try store.writeFile("therapy-notes.md", content: "# Title\n")
        XCTAssertThrowsError(try collection.restoreEmptyNoteHistory(expectedContent: "# Changed\n"))
        XCTAssertEqual(try collection.importedIDs(), ["session-1"])
    }

    func testPartialRecoveryPreservesEditedDateSectionsOrSourceLinks() throws {
        try append()
        for preserved in [
            "# Notes\n\n## 2026-09-27\n### Renamed session\nEdited summary.\n",
            "# Notes\n\n## 9.27.26\nMy handwritten summary.\n",
            "# Notes\n\n## September 27, 2026\nMy summary.\n",
            "# Notes\nRenamed date and title. [Source](https://notes.granola.ai/d/session-1)\n"
        ] {
            _ = try store.writeFile("therapy-notes.md", content: preserved)
            XCTAssertFalse(try collection.restoreMissingMeetingHistory(meetingID: "session-1", date: date,
                sourceURL: "https://notes.granola.ai/d/session-1", timeZone: TimeZone(secondsFromGMT: 0)!))
            XCTAssertEqual(try store.read("therapy-notes.md").content, preserved)
            XCTAssertEqual(try collection.importedIDs(), ["session-1"])
        }
    }

    func testPartialRecoveryRejectsStaleTextAndInterruptedWrites() throws {
        try append()
        let remaining = "# Notes\n\n## 2026-08-10\nMy other meeting.\n"
        _ = try store.writeFile("therapy-notes.md", content: remaining)
        XCTAssertThrowsError(try collection.restoreMissingMeetingHistory(meetingID: "session-1", date: date,
            sourceURL: nil, expectedContent: "# Stale"))
        XCTAssertEqual(try collection.importedIDs(), ["session-1"])
        var ledger = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: ledgerURL)) as? [String: Any])
        ledger["pending"] = ["meetingID": "other", "beforeHash": "before", "afterHash": "after"]
        try JSONSerialization.data(withJSONObject: ledger).write(to: ledgerURL)
        XCTAssertThrowsError(try collection.restoreMissingMeetingHistory(meetingID: "session-1", date: date,
            sourceURL: nil, expectedContent: remaining))
        XCTAssertEqual(try collection.importedIDs(), ["session-1"])
        XCTAssertEqual(try store.read("therapy-notes.md").content, remaining)
    }

    func testDateAndTitleAreSeparateHeadings() throws {
        try append()
        let text = try XCTUnwrap(store.readIfPresent("therapy-notes.md"))
        XCTAssertTrue(text.contains("## 2026-09-27\n\n### Session\n"))
    }

    func testExplicitConnectionAdoptsExistingNoteButNeverRecreatesIt() throws {
        let path = "Personal/collection.md"
        let original = "# My collection\n\nMy writing stays.\n"
        _ = try store.writeFile(path, content: original)
        var target = collection
        target.destination = path
        target.adoptsExisting = true
        try append(to: target)
        XCTAssertTrue(try XCTUnwrap(store.readIfPresent(path)).hasPrefix(original))
        XCTAssertNil(try store.readIfPresent(TherapyNotesCollection.path))
        XCTAssertNil(try append(to: target))
        try FileManager.default.removeItem(at: root.appendingPathComponent(path))
        XCTAssertThrowsError(try append("another", to: target))
        XCTAssertNil(try store.readIfPresent(path))
    }

    func testOpenNoteContentPreconditionProtectsExternalChanges() throws {
        let original = "# Notes\n"
        _ = try store.writeFile("notes.md", content: original + "An external edit.")
        var target = collection
        target.destination = "notes.md"
        target.adoptsExisting = true
        XCTAssertThrowsError(try target.append(meetingID: "one", title: "Title", date: date,
            sourceURL: nil, transcript: [.init(text: "Transcript", speaker: "Me")], expectedContent: original))
        XCTAssertEqual(try store.readIfPresent("notes.md"), original + "An external edit.")
        XCTAssertEqual(try target.importedIDs(), [])
    }

    func testSuccessfulDiskWriteIsReportedBeforeLedgerCommitFailure() throws {
        var target = collection
        var saves = 0
        target.persist = { data, url in
            saves += 1
            if saves == 2 { throw CocoaError(.fileWriteNoPermission) }
            try TherapyNotesCollection.persistLedger(data, to: url)
        }
        var editorContent = ""
        XCTAssertThrowsError(try target.append(meetingID: "one", title: "Title", date: date,
            sourceURL: nil, transcript: [.init(text: "Saved transcript", speaker: "Me")], didWrite: { url in
                editorContent = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            }))
        XCTAssertTrue(editorContent.contains("Saved transcript"))
        XCTAssertEqual(editorContent, try store.read(TherapyNotesCollection.path).0)
    }

    func testEmptyTranscriptIsRetriedAndCreatesNothing() throws {
        XCTAssertNil(try collection.append(meetingID: "empty", title: "Empty", date: date,
            sourceURL: nil, transcript: [.init(text: "  \n", speaker: "Me")]))
        XCTAssertNil(try store.readIfPresent("therapy-notes.md"))
        XCTAssertEqual(try collection.importedIDs(), [])
        XCTAssertNotNil(try append("empty"))
    }

    func testExistingFileIsNeverAdoptedOrOverwritten() throws {
        _ = try store.writeFile("therapy-notes.md", content: "# Therapy Notes\nMy writing.\n")
        XCTAssertThrowsError(try append())
        XCTAssertEqual(try store.readIfPresent("therapy-notes.md"), "# Therapy Notes\nMy writing.\n")
    }

    func testDeletedCollectionIsNotRecreated() throws {
        try append()
        try FileManager.default.removeItem(at: root.appendingPathComponent("therapy-notes.md"))
        XCTAssertThrowsError(try append("session-2"))
        XCTAssertNil(try store.readIfPresent("therapy-notes.md"))
    }

    func testFailureToPersistIntentWritesNoMarkdown() throws {
        var target = collection
        target.persist = { _, _ in throw CocoaError(.fileWriteNoPermission) }
        XCTAssertThrowsError(try append(to: target))
        XCTAssertNil(try store.readIfPresent("therapy-notes.md"))
        XCTAssertNotNil(try append())
    }

    func testFirstWriteRecoversAfterLedgerCommitFailureAcrossRestart() throws {
        var target = collection
        var saves = 0
        target.persist = { data, url in
            saves += 1
            if saves == 2 { throw CocoaError(.fileWriteNoPermission) }
            try TherapyNotesCollection.persistLedger(data, to: url)
        }
        XCTAssertThrowsError(try append(to: target))
        let written = try XCTUnwrap(store.readIfPresent("therapy-notes.md"))
        _ = try append() // a fresh collector reloads the pending write
        XCTAssertEqual(try store.readIfPresent("therapy-notes.md"), written)
        XCTAssertEqual(try collection.importedIDs(), ["session-1"])
    }

    func testPendingIntentRecoversWhenMarkdownWasNeverWritten() throws {
        var target = collection
        target.persist = { data, url in
            try TherapyNotesCollection.persistLedger(data, to: url)
            throw CocoaError(.fileWriteUnknown)
        }
        XCTAssertThrowsError(try append(to: target))
        XCTAssertNil(try store.readIfPresent("therapy-notes.md"))
        XCTAssertNotNil(try append())
        XCTAssertEqual(try collection.importedIDs(), ["session-1"])
    }

    @MainActor
    func testUnconfiguredSyncDoesNotAccessCredentials() async {
        var credentialReads = 0
        let controller = GranolaController(clientProvider: { credentialReads += 1; return nil },
            ledgerURL: root.appendingPathComponent("unused-ledger.json"))
        let previous = (controller.allowedFolderIDs, controller.therapyFolderID)
        defer { controller.allowedFolderIDs = previous.0; controller.therapyFolderID = previous.1 }
        controller.allowedFolderIDs = []
        controller.therapyFolderID = ""
        await controller.sync(into: store) { _ in XCTFail("Unconfigured sync cannot write") }
        XCTAssertEqual(credentialReads, 0)
    }

    @MainActor
    func testTherapyAloneIgnoresTranscriptsToggleAndPriorIndividualImport() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGranolaProtocol.self]
        let client = GranolaClient(apiKey: "test", session: URLSession(configuration: config))
        MockGranolaProtocol.reset { request in
            switch request.url!.path {
            case "/v1/notes":
                return .init(json: #"{"notes":[{"id":"session","created_at":"2026-09-26T10:00:00Z","updated_at":"unchanged"}],"hasMore":false}"#)
            case "/v1/notes/session":
                return .init(json: #"{"id":"session","title":"Session","created_at":"2026-09-26T10:00:00Z","folder_membership":[{"id":"therapy","name":"Therapy"}]}"#)
            case "/v1/notes/session/transcript":
                return .init(json: #"{"transcript":[{"text":"Complete session text.","speaker":"Me"}]}"#)
            default: return .init(status: 404, json: "{}")
            }
        }
        let oldPath = "Granola/Therapy/old.md"
        _ = try store.writeFile(oldPath, content: "My edited original.")
        let ordinaryURL = root.appendingPathComponent("ordinary.json")
        var ledger = GranolaLedger()
        ledger.entries["session"] = .init(path: oldPath, hash: "old", title: "Session", date: date, updatedAt: "unchanged", edited: true)
        try ledger.save(to: ordinaryURL)
        let therapyState = ledgerURL!
        let controller = GranolaController(clientProvider: { client }, ledgerURL: ordinaryURL, therapyLedgerURL: { _ in therapyState })
        let previous = (controller.allowedFolderIDs, controller.therapyFolderID, controller.includeTranscripts)
        defer {
            controller.allowedFolderIDs = previous.0
            controller.therapyFolderID = previous.1
            controller.includeTranscripts = previous.2
        }
        controller.allowedFolderIDs = []
        controller.therapyFolderID = "therapy"
        controller.includeTranscripts = false
        await controller.sync(into: store) { _ in }
        XCTAssertNil(controller.lastError)
        XCTAssertTrue(try XCTUnwrap(store.readIfPresent("therapy-notes.md")).contains("Complete session text."))
        XCTAssertEqual(try store.readIfPresent(oldPath), "My edited original.")
    }

    func testPendingRecoveryRefusesToOverwriteInterveningEdit() throws {
        var target = collection
        var saves = 0
        target.persist = { data, url in
            saves += 1
            if saves == 2 { throw CocoaError(.fileWriteNoPermission) }
            try TherapyNotesCollection.persistLedger(data, to: url)
        }
        XCTAssertThrowsError(try append(to: target))
        let edited = try XCTUnwrap(store.readIfPresent("therapy-notes.md")) + "\nAdded after crash.\n"
        _ = try store.writeFile("therapy-notes.md", content: edited)
        XCTAssertThrowsError(try append())
        XCTAssertEqual(try store.readIfPresent("therapy-notes.md"), edited)
    }

    func testCorruptLedgerFailsClosedAndLibraryLocationsAreDistinct() throws {
        try FileManager.default.createDirectory(at: ledgerURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("broken".utf8).write(to: ledgerURL)
        XCTAssertThrowsError(try append())
        XCTAssertNil(try store.readIfPresent("therapy-notes.md"))
        XCTAssertNotEqual(TherapyNotesCollection.ledgerURL(for: root),
                          TherapyNotesCollection.ledgerURL(for: root.appendingPathComponent("other")))
    }

    @MainActor
    func testCollectionFailureDoesNotBlockOrdinaryImports() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGranolaProtocol.self]
        let client = GranolaClient(apiKey: "test", session: URLSession(configuration: config))
        MockGranolaProtocol.reset { request in
            switch request.url!.path {
            case "/v1/notes":
                return .init(json: #"{"notes":[{"id":"therapy","title":"Session","created_at":"2026-09-26T10:00:00Z"},{"id":"work","title":"Work session","created_at":"2026-09-26T11:00:00Z"}],"hasMore":false}"#)
            case "/v1/notes/therapy":
                return .init(json: #"{"id":"therapy","title":"Session","created_at":"2026-09-26T10:00:00Z","folder_membership":[{"id":"therapy-folder","name":"Therapy"}]}"#)
            case "/v1/notes/work":
                return .init(json: #"{"id":"work","title":"Work session","created_at":"2026-09-26T11:00:00Z","folder_membership":[{"id":"work-folder","name":"Work"}],"summary_text":"Work summary."}"#)
            case "/v1/notes/therapy/transcript", "/v1/notes/work/transcript":
                return .init(json: #"{"transcript":[{"text":"A full transcript.","speaker":"Me"}]}"#)
            default: return .init(status: 404, json: "{}")
            }
        }
        let therapyState = ledgerURL!
        let controller = GranolaController(clientProvider: { client },
            ledgerURL: root.appendingPathComponent("ordinary.json"), therapyLedgerURL: { _ in therapyState })
        let previous = (controller.allowedFolderIDs, controller.therapyFolderID, controller.includeTranscripts, controller.importStyle)
        defer {
            controller.allowedFolderIDs = previous.0
            controller.therapyFolderID = previous.1
            controller.includeTranscripts = previous.2
            controller.importStyle = previous.3
        }
        controller.allowedFolderIDs = ["work-folder"]
        controller.therapyFolderID = "therapy-folder"
        controller.includeTranscripts = false
        controller.importStyle = .transcript
        _ = try store.writeFile("therapy-notes.md", content: "My existing writing.")
        var writes: [URL] = []
        await controller.sync(into: store) { writes += $0 }
        XCTAssertNotNil(controller.lastError)
        XCTAssertEqual(writes.count, 1)
        XCTAssertTrue(writes.first?.path.contains("Granola/Work/") == true)
        XCTAssertEqual(try store.readIfPresent("therapy-notes.md"), "My existing writing.")
    }

    @MainActor
    func testMeetingWhoseLinkIsAlreadyInTheNoteIsRecordedNotDuplicated() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGranolaProtocol.self]
        let client = GranolaClient(apiKey: "test", session: URLSession(configuration: config))
        MockGranolaProtocol.reset { request in
            switch request.url!.path {
            case "/v1/notes":
                return .init(json: #"{"notes":[{"id":"kept","title":"Session","created_at":"2025-03-04T10:00:00Z"}],"hasMore":false}"#)
            case "/v1/notes/kept":
                return .init(json: #"{"id":"kept","title":"Session","created_at":"2025-03-04T10:00:00Z","web_url":"https://notes.granola.ai/d/kept","folder_membership":[{"id":"therapy","name":"Therapy"}]}"#)
            case "/v1/notes/kept/transcript":
                return .init(json: #"{"transcript":[{"text":"A full transcript.","speaker":"Me"}]}"#)
            default: return .init(status: 404, json: "{}")
            }
        }
        let original = "# Notes\n\n## March 4, 2025\nMy own summary. [Granola](https://notes.granola.ai/d/kept)\n"
        _ = try store.writeFile("notes.md", content: original)
        var target = collection
        target.destination = "notes.md"
        target.adoptsExisting = true
        let sync = TherapyNotesSync(client: client, collection: target, folderID: "therapy", allHistory: true)
        let first = try await sync.run { true }
        XCTAssertTrue(first.written.isEmpty)
        XCTAssertEqual(first.previouslyImported, 1)
        XCTAssertEqual(try store.read("notes.md").content, original)
        XCTAssertEqual(try target.importedIDs(), ["kept"])
        MockGranolaProtocol.reset { request in
            if request.url!.path.hasSuffix("/transcript") { XCTFail("A recorded meeting must not be fetched again") }
            switch request.url!.path {
            case "/v1/notes":
                return .init(json: #"{"notes":[{"id":"kept","title":"Session","created_at":"2025-03-04T10:00:00Z"}],"hasMore":false}"#)
            default: return .init(status: 404, json: "{}")
            }
        }
        let second = try await sync.run { true }
        XCTAssertTrue(second.written.isEmpty)
        XCTAssertEqual(second.previouslyImported, 1)
        XCTAssertFalse(MockGranolaProtocol.paths.contains("/v1/notes/kept/transcript"))
        XCTAssertFalse(MockGranolaProtocol.paths.contains("/v1/notes/kept"))
        XCTAssertEqual(try store.read("notes.md").content, original)
    }

    func testNewMeetingsKeepANewestFirstNoteNewestFirst() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGranolaProtocol.self]
        let client = GranolaClient(apiKey: "test", session: URLSession(configuration: config))
        MockGranolaProtocol.reset { request in
            let path = request.url!.path
            if path == "/v1/notes" {
                // Listed newest first; the sync still processes oldest first.
                return .init(json: #"{"notes":[{"id":"late","title":"Late","created_at":"2025-07-28T10:00:00Z"},{"id":"early","title":"Early","created_at":"2025-07-07T10:00:00Z"}],"hasMore":false}"#)
            }
            for (id, day) in [("late", "2025-07-28"), ("early", "2025-07-07")] {
                if path == "/v1/notes/\(id)" {
                    return .init(json: #"{"id":""# + id + #"","title":""# + id.capitalized + #"","created_at":""# + day + #"T10:00:00Z","folder_membership":[{"id":"therapy","name":"Therapy"}]}"#)
                }
                if path == "/v1/notes/\(id)/transcript" {
                    return .init(json: #"{"transcript":[{"text":"Said on "# + day + #".","speaker":"Me"}]}"#)
                }
            }
            return .init(status: 404, json: "{}")
        }
        let original = "# Notes\n\n## 2025-06-01\n\nJune.\n\n## 5.1.25\n\nMay.\n"
        _ = try store.writeFile("notes.md", content: original)
        var target = collection
        target.destination = "notes.md"
        target.adoptsExisting = true
        let report = try await TherapyNotesSync(client: client, collection: target, folderID: "therapy", allHistory: true).run { true }
        XCTAssertEqual(report.written.count, 2)
        let note = try store.read("notes.md").content
        XCTAssertEqual(note.components(separatedBy: "\n").filter { $0.hasPrefix("## ") },
                       ["## 2025-07-28", "## 2025-07-07", "## 2025-06-01", "## 5.1.25"])
        XCTAssertTrue(note.hasPrefix("# Notes\n\n## 2025-07-28\n\n### Late\n\n"))
        XCTAssertTrue(note.hasSuffix("**Me:** Said on 2025-07-07.\n\n## 2025-06-01\n\nJune.\n\n## 5.1.25\n\nMay.\n"))
    }

    func testAppendInAnOldestFirstNoteStillGoesAtTheEnd() throws {
        let original = "# Therapy Notes\n\n## 2026-01-05\n\nJanuary.\n\n## 2026-02-05\n\nFebruary.\n"
        _ = try store.writeFile("therapy-notes.md", content: original)
        var target = collection
        target.adoptsExisting = true
        try append(to: target)
        let note = try store.read("therapy-notes.md").content
        XCTAssertTrue(note.hasPrefix(original + "\n## 2026-09-27\n\n### Session\n\n"))
    }

    @MainActor
    func testFolderGateAndOpenNoteDeferralAfterNetwork() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGranolaProtocol.self]
        let client = GranolaClient(apiKey: "test", session: URLSession(configuration: config))
        MockGranolaProtocol.reset { request in
            switch request.url!.path {
            case "/v1/notes":
                return .init(json: #"{"notes":[{"id":"yes","title":"Session","created_at":"2026-09-26T10:00:00Z"},{"id":"no","title":"Elsewhere","created_at":"2026-09-26T11:00:00Z"}],"hasMore":false}"#)
            case "/v1/notes/yes":
                return .init(json: #"{"id":"yes","title":"Session","created_at":"2026-09-26T10:00:00Z","folder_membership":[{"id":"therapy","name":"Therapy"}]}"#)
            case "/v1/notes/no":
                return .init(json: #"{"id":"no","folder_membership":[{"id":"work","name":"Work"}]}"#)
            case "/v1/notes/yes/transcript":
                return .init(json: #"{"transcript":[{"text":"A full transcript.","speaker":"Me"}]}"#)
            default: return .init(status: 404, json: "{}")
            }
        }
        let sync = TherapyNotesSync(client: client, collection: collection, folderID: "therapy")
        // The guard is evaluated after the transcript request, as if the user opened the note while fetching.
        let deferred = try await sync.run { !MockGranolaProtocol.paths.contains("/v1/notes/yes/transcript") }
        XCTAssertTrue(deferred.deferred)
        XCTAssertNil(try store.readIfPresent("therapy-notes.md"))
        let imported = try await sync.run { true }
        XCTAssertEqual(imported.written.count, 1)
        XCTAssertTrue(try XCTUnwrap(store.readIfPresent("therapy-notes.md")).contains("A full transcript."))
        XCTAssertFalse(MockGranolaProtocol.paths.contains("/v1/notes/no/transcript"))
        XCTAssertEqual(try collection.importedIDs(), ["yes"])
        let repeated = try await sync.run { true }
        XCTAssertEqual(repeated.written.count, 0)
    }
}
