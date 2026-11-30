import XCTest

@MainActor
final class NoteConnectionSyncTests: XCTestCase {
    nonisolated private func fixture(_ request: URLRequest) -> MockGranolaProtocol.Reply {
        switch request.url!.path {
        case "/v1/notes":
            return .init(json: #"{"notes":[{"id":"old","created_at":"2020-01-01T12:00:00Z"}],"hasMore":false}"#)
        case "/v1/notes/old":
            return .init(json: #"{"id":"old","title":"A meeting","created_at":"2020-01-01T12:00:00Z","folder_membership":[{"id":"folder","name":"Folder"}]}"#)
        case "/v1/notes/old/transcript":
            return .init(json: #"{"transcript":[{"text":"The complete transcript.","speaker":"Me"}]}"#)
        default: return .init(status: 404, json: "{}")
        }
    }

    private func client() -> GranolaClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGranolaProtocol.self]
        return GranolaClient(apiKey: "test", session: URLSession(configuration: config))
    }

    func testConnectedFolderFilterIsRetainedOnEveryPageAndMembershipStillGatesTranscripts() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(root: root)
        _ = try store.writeFile("note.md", content: "# Notes\n")
        var collection = TherapyNotesCollection(store: store, ledgerURL: root.appendingPathComponent("ledger.json"))
        collection.destination = "note.md"
        collection.adoptsExisting = true
        MockGranolaProtocol.reset { request in
            if request.url!.path == "/v1/notes" {
                let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
                XCTAssertEqual(items.first { $0.name == "folder_id" }?.value, "folder")
                XCTAssertEqual(items.first { $0.name == "page_size" }?.value, "30")
                XCTAssertEqual(items.first { $0.name == "created_after" }?.value, "2024-01-01T00:00:00Z")
                if let cursor = items.first(where: { $0.name == "cursor" })?.value {
                    XCTAssertEqual(cursor, "next+page&2")
                    return .init(json: #"{"notes":[{"id":"old","created_at":"2020-01-01T12:00:00Z"}],"hasMore":false}"#)
                }
                return .init(json: #"{"notes":[{"id":"child","created_at":"2025-03-01T12:00:00Z"}],"hasMore":true,"cursor":"next+page&2"}"#)
            }
            if request.url!.path == "/v1/notes/child" {
                return .init(json: #"{"id":"child","folder_membership":[{"id":"different-folder","name":"Child folder"}]}"#)
            }
            return self.fixture(request)
        }
        let report = try await TherapyNotesSync(client: client(), collection: collection, folderID: "folder", allHistory: true)
            .run(canAppend: { true })
        XCTAssertEqual(report.written.count, 1)
        XCTAssertEqual(report.earliestCreated, "2020-01")
        XCTAssertEqual(report.latestCreated, "2025-03")
        XCTAssertEqual(MockGranolaProtocol.paths.filter { $0.hasPrefix("/v1/notes?") }.count, 2)
        XCTAssertFalse(MockGranolaProtocol.paths.contains("/v1/notes/child/transcript"))
        XCTAssertTrue(try store.read("note.md").0.contains("The complete transcript."))
    }

    /// A Summary connection to therapy sessions: the session's full transcript goes into its
    /// excerpts fold, Granola's other side named "Therapist".
    func testSummaryConnectionFoldsTheFullTranscript() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(root: root)
        _ = try store.writeFile("note.md", content: "# Therapy\n")
        let connections = try NoteConnections(url: root.appendingPathComponent("support/connections.json"))
        try connections.connect(path: "note.md", folderID: "folder", usesTherapyLedger: true)
        try connections.setStyle(.summary, path: "note.md")
        MockGranolaProtocol.reset { request in
            switch request.url!.path {
            case "/v1/notes/old":
                return .init(json: #"{"id":"old","title":"Therapy","created_at":"2026-09-28T12:00:00Z","web_url":"https://notes.granola.ai/d/old","folder_membership":[{"id":"folder","name":"Therapy"}]}"#)
            case "/v1/notes/old/transcript":
                return .init(json: #"{"transcript":[{"text":"I will be away next week.","speaker":{"source":"microphone"}},{"text":"Thank you for telling me.","speaker":{"source":"speaker"}}]}"#)
            default: return self.fixture(request)
            }
        }
        let api = client()
        let controller = GranolaController(clientProvider: { api }, ledgerURL: root.appendingPathComponent("support/ordinary.json"),
                                           therapyLedgerURL: { _ in root.appendingPathComponent("support/therapy.json") })
        let previous = (controller.allowedFolderIDs, controller.therapyFolderID)
        defer { controller.allowedFolderIDs = previous.0; controller.therapyFolderID = previous.1 }
        controller.allowedFolderIDs = []; controller.therapyFolderID = ""
        let request: AIRequest = { _, input in
            let chunk = try XCTUnwrap(try JSONDecoder().decode([AIChunk].self, from: Data(input.utf8)).first)
            let point = TranscriptSummaryEngine.Point(category: "Key points", text: "I will be away next week.",
                                                      evidence: [.init(chunkID: chunk.id, quote: "I will be away next week.")])
            return String(decoding: try JSONEncoder().encode(["points": [point]]), as: UTF8.self)
        }
        await controller.sync(into: store, connections: connections, summaryRequest: { request }) { _ in }
        let note = try store.read("note.md").content
        XCTAssertTrue(note.contains("**Supporting excerpts**\n\n> [1] I will be away next week.\n\n> **Full transcript**\n\n"
                                    + "> **Me:** I will be away next week.\n\n> **Therapist:** Thank you for telling me.\n"), note)
        XCTAssertFalse(TranscriptFold.removing(from: note).contains("Thank you for telling me"))
    }

    /// The regular sync backfills sessions imported before transcripts were folded in, and shows
    /// the count in the note's Granola settings; nothing is summarized again.
    func testSyncBackfillsEarlierSessionsAndReportsTheCount() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(root: root)
        let original = "# Therapy\n\n## 2026-09-28\n\n### Therapy\n\n[Open in Granola](https://notes.granola.ai/d/old)\n\n"
            + "**Key points**\n\n- A point. [1]\n\n**Supporting excerpts**\n\n> [1] A quote.\n"
        _ = try store.writeFile("note.md", content: original)
        let connections = try NoteConnections(url: root.appendingPathComponent("support/connections.json"))
        try connections.connect(path: "note.md", folderID: "folder", usesTherapyLedger: true)
        try connections.setStyle(.summary, path: "note.md")
        let therapyLedger = root.appendingPathComponent("support/therapy.json")
        try JSONSerialization.data(withJSONObject: ["created": true, "imported": ["old"]]).write(to: therapyLedger)
        MockGranolaProtocol.reset { request in
            switch request.url!.path {
            case "/v1/notes":
                return .init(json: #"{"notes":[{"id":"old","created_at":"2026-09-28T12:00:00Z"}],"hasMore":false}"#)
            case "/v1/notes/old":
                return .init(json: #"{"id":"old","web_url":"https://notes.granola.ai/d/old","folder_membership":[{"id":"folder","name":"Therapy"}]}"#)
            case "/v1/notes/old/transcript":
                return .init(json: #"{"transcript":[{"text":"A quote.","speaker":{"source":"microphone"}},{"text":"Go on.","speaker":{"source":"speaker"}}]}"#)
            default: return .init(status: 404, json: "{}")
            }
        }
        let api = client()
        let controller = GranolaController(clientProvider: { api }, ledgerURL: root.appendingPathComponent("support/ordinary.json"),
                                           therapyLedgerURL: { _ in therapyLedger })
        let previous = (controller.allowedFolderIDs, controller.therapyFolderID)
        defer { controller.allowedFolderIDs = previous.0; controller.therapyFolderID = previous.1 }
        controller.allowedFolderIDs = []; controller.therapyFolderID = ""
        var asked: [String] = []
        var writes: [URL] = []
        await controller.sync(into: store, connections: connections,
                              summaryRequest: { XCTFail("an imported session is not summarized again"); return nil },
                              applyInEditor: { path, _, _ in asked.append(path); return nil }) { writes += $0 }
        XCTAssertEqual(asked, ["note.md"])
        XCTAssertEqual(writes.map(\.lastPathComponent), ["note.md"])
        let note = try store.read("note.md").content
        XCTAssertTrue(note.hasSuffix("> [1] A quote.\n\n> **Full transcript**\n\n> **Me:** A quote.\n\n> **Therapist:** Go on.\n"), note)
        XCTAssertEqual(controller.transcriptStatuses["note.md"], "Full transcripts: 1 session added · 0 not available from Granola")
        controller.clearNoteStatus(path: "note.md")
        XCTAssertNil(controller.transcriptStatuses["note.md"])
    }

    func testRejectedFolderFilterDoesNotFallBackToAccountWideScan() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let collection = TherapyNotesCollection(store: LibraryStore(root: root), ledgerURL: root.appendingPathComponent("ledger.json"))
        MockGranolaProtocol.reset { _ in .init(status: 400, json: "{}") }
        do {
            _ = try await TherapyNotesSync(client: client(), collection: collection, folderID: "folder", allHistory: true)
                .run(canAppend: { true })
            XCTFail("Rejected filter should surface an error")
        } catch { XCTAssertEqual(error as? GranolaError, .http(400)) }
        XCTAssertEqual(MockGranolaProtocol.paths.count, 1)
        XCTAssertTrue(MockGranolaProtocol.paths.first?.contains("folder_id=folder") == true)
    }

    func testMultipleNoteDestinationsAllHistoryAndReconnectDeduplication() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(root: root)
        let connections = try NoteConnections(url: root.appendingPathComponent("support/connections.json"))
        for path in ["first.md", "second.md"] {
            _ = try store.writeFile(path, content: "# Original\n")
            try connections.connect(path: path, folderID: "folder")
        }
        let api = client()
        MockGranolaProtocol.reset { self.fixture($0) }
        let controller = GranolaController(clientProvider: { api }, ledgerURL: root.appendingPathComponent("support/ordinary.json"))
        let previous = (controller.allowedFolderIDs, controller.therapyFolderID)
        defer { controller.allowedFolderIDs = previous.0; controller.therapyFolderID = previous.1 }
        controller.allowedFolderIDs = []; controller.therapyFolderID = ""
        var written: [URL] = []
        await controller.sync(into: store, connections: connections) { written += $0 }
        XCTAssertEqual(written.count, 2)
        let listings = MockGranolaProtocol.paths.filter { $0.hasPrefix("/v1/notes?") }
        XCTAssertFalse(listings.isEmpty)
        XCTAssertTrue(listings.allSatisfy { $0.contains("created_after=2024-01-01T00:00:00Z") })
        let first = try store.read("first.md").0
        XCTAssertTrue(first.hasPrefix("# Original\n"))
        XCTAssertTrue(first.contains("### A meeting\n"))
        try connections.disconnect(path: "first.md")
        try connections.connect(path: "first.md", folderID: "folder")
        written = []
        await controller.sync(into: store, connections: connections) { written += $0 }
        XCTAssertTrue(written.isEmpty)
        XCTAssertEqual(try store.read("first.md").0, first)
    }

    func testPostFetchGuardDefersUnsavedNoteAndConfigurationChanges() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(root: root)
        _ = try store.writeFile("note.md", content: "# Notes\n")
        let connections = try NoteConnections(url: root.appendingPathComponent("support/connections.json"))
        try connections.connect(path: "note.md", folderID: "folder")
        let api = client()
        MockGranolaProtocol.reset { self.fixture($0) }
        let controller = GranolaController(clientProvider: { api }, ledgerURL: root.appendingPathComponent("support/ordinary.json"))
        let previous = (controller.allowedFolderIDs, controller.therapyFolderID)
        defer { controller.allowedFolderIDs = previous.0; controller.therapyFolderID = previous.1 }
        controller.allowedFolderIDs = []; controller.therapyFolderID = ""
        await controller.sync(into: store, connections: connections, canAppendNote: { _ in false }) { _ in XCTFail("Dirty target must defer") }
        XCTAssertEqual(try store.read("note.md").0, "# Notes\n")
        XCTAssertTrue(controller.noteStatuses["note.md"]?.contains("Waiting") == true)
        var checks = 0
        await controller.sync(into: store, canUseLibrary: {
            checks += 1
            if checks == 3 { try? connections.disconnect(path: "note.md") }
            return true
        }, connections: connections) { _ in XCTFail("Disconnected target must not write") }
        XCTAssertEqual(try store.read("note.md").0, "# Notes\n")
        XCTAssertEqual(connections.record(for: "note.md")?.folderID, "")
    }

    func testOpenEditorDefersDirtyTextThenRefreshesAfterSuccessfulSync() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(root: root)
        _ = try store.writeFile("note.md", content: "# Notes\n")
        let api = client()
        MockGranolaProtocol.reset { self.fixture($0) }
        let controller = GranolaController(clientProvider: { api }, ledgerURL: root.appendingPathComponent("support/ordinary.json"))
        let previous = (controller.allowedFolderIDs, controller.therapyFolderID)
        defer { controller.allowedFolderIDs = previous.0; controller.therapyFolderID = previous.1 }
        controller.allowedFolderIDs = []; controller.therapyFolderID = ""
        let model = AppModel(lock: AppLock(enabled: false), granola: controller,
            connectionURL: { $0.appendingPathComponent("support/connections.json") })
        await model.openLibrary(root, persist: false)
        model.selectedSheet = "note.md"
        model.editor.storage.replaceCharacters(in: NSRange(location: model.editor.storage.length, length: 0), with: "My own writing.\n")
        model.editor.onChange?()
        model.connectCurrentNote(folderID: "folder")
        for _ in 0..<40 where controller.noteStatuses["note.md"]?.contains("Waiting") != true {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(controller.noteStatuses["note.md"]?.contains("Waiting") == true)
        XCTAssertEqual(try store.read("note.md").0, "# Notes\n")
        XCTAssertTrue(model.editor.text.contains("My own writing."))
        model.flushSave()
        model.syncGranola()
        for _ in 0..<100 where controller.noteStatuses["note.md"]?.contains("Folder check finished") != true {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(controller.noteStatuses["note.md"]?.contains("Folder check finished") == true)
        XCTAssertTrue(model.editor.text.contains("The complete transcript."))
        XCTAssertTrue(model.editor.text.contains("My own writing."))
        XCTAssertEqual(model.editor.text, try store.read("note.md").0)
        XCTAssertEqual(model.outline.map(\.level), [1, 2, 3])
        XCTAssertEqual(model.saveState, .saved)
    }

    func testEachAppendPublishesCommittedContentBeforeTheNextMeeting() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(root: root)
        var current = "# Notes\n"
        _ = try store.writeFile("note.md", content: current)
        var collection = TherapyNotesCollection(store: store, ledgerURL: root.appendingPathComponent("ledger.json"))
        collection.destination = "note.md"
        collection.adoptsExisting = true
        var published: [String] = []
        collection.didWriteContent = { text in
            current = text
            published.append(text)
        }
        MockGranolaProtocol.reset { request in
            switch request.url!.path {
            case "/v1/notes":
                return .init(json: #"{"notes":[{"id":"old","created_at":"2020-01-01T12:00:00Z"},{"id":"next","created_at":"2020-01-02T12:00:00Z"}],"hasMore":false}"#)
            case "/v1/notes/next":
                return .init(json: #"{"id":"next","title":"Next meeting","created_at":"2020-01-02T12:00:00Z","folder_membership":[{"id":"folder","name":"Folder"}]}"#)
            case "/v1/notes/next/transcript":
                return .init(json: #"{"transcript":[{"text":"The next transcript.","speaker":"Me"}]}"#)
            default: return self.fixture(request)
            }
        }
        var writes = 0
        let report = try await TherapyNotesSync(client: client(), collection: collection, folderID: "folder", allHistory: true)
            .run(expectedContent: { current }, didWrite: { _ in
                writes += 1
                XCTAssertEqual(published.count, writes, "content publishes before the write notification")
            }, canAppend: { true })

        XCTAssertEqual(report.written.count, 2)
        XCTAssertEqual(published.count, 2)
        XCTAssertTrue(current.contains("The complete transcript."))
        XCTAssertTrue(current.contains("The next transcript."))
        XCTAssertEqual(current, try store.read("note.md").content)

        let repeated = try await TherapyNotesSync(client: client(), collection: collection, folderID: "folder", allHistory: true)
            .run(expectedContent: { current }, canAppend: { true })
        XCTAssertTrue(repeated.written.isEmpty)
        XCTAssertEqual(published.count, 2, "an unchanged file must not publish a write")
    }

    func testLegacyHistoryIsReusedAndDisconnectCannotResumeLegacyRoute() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(root: root)
        let ledger = root.appendingPathComponent("support/therapy.json")
        let collection = TherapyNotesCollection(store: store, ledgerURL: ledger)
        try collection.append(meetingID: "old", title: "Already imported", date: Date(), sourceURL: nil,
            transcript: [.init(text: "Original transcript", speaker: "Me")])
        let original = try store.read(TherapyNotesCollection.path).0
        let connections = try NoteConnections(url: root.appendingPathComponent("support/connections.json"))
        let api = client()
        MockGranolaProtocol.reset { self.fixture($0) }
        let controller = GranolaController(clientProvider: { api }, ledgerURL: root.appendingPathComponent("support/ordinary.json"), therapyLedgerURL: { _ in ledger })
        let previous = (controller.allowedFolderIDs, controller.therapyFolderID)
        defer { controller.allowedFolderIDs = previous.0; controller.therapyFolderID = previous.1 }
        controller.allowedFolderIDs = []; controller.therapyFolderID = ""
        let model = AppModel(lock: AppLock(enabled: false), granola: controller,
            connectionURL: { _ in connections.url })
        await model.openLibrary(root, persist: false)
        model.selectedSheet = TherapyNotesCollection.path
        model.connectCurrentNote(folderID: "folder")
        XCTAssertEqual(model.currentNoteConnection?.usesTherapyLedger, true)
        // Reload the durable record, proving adoption survives restart even with legacy sync off.
        let adopted = try NoteConnections(url: connections.url)
        await controller.sync(into: store, connections: adopted) { _ in XCTFail("Existing history must deduplicate") }
        XCTAssertEqual(try store.read(TherapyNotesCollection.path).0, original)
        try adopted.disconnect(path: TherapyNotesCollection.path)
        controller.therapyFolderID = "folder"
        await controller.sync(into: store, connections: adopted) { _ in XCTFail("Disconnect must suppress legacy route") }
        XCTAssertEqual(try store.read(TherapyNotesCollection.path).0, original)
    }

    func testJournalFolderDefaultsStyleAndJournalOnlyWhenNothingWasChosen() async throws {
        XCTAssertTrue(GranolaFolder(id: "a", name: "Morning JOURNAL").isJournal)
        XCTAssertFalse(GranolaFolder(id: "b", name: "Work").isJournal)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(root: root)
        for path in ["work.md", "summary.md", "journal.md", "second.md", "nokey.md"] { _ = try store.writeFile(path, content: "# Notes\n") }
        let api = client()
        MockGranolaProtocol.reset { request in
            switch request.url!.path {
            case "/v1/folders":
                return .init(json: #"{"folders":[{"id":"j","name":"Journal"},{"id":"w","name":"Work"}],"hasMore":false}"#)
            case "/v1/notes": return .init(json: #"{"notes":[],"hasMore":false}"#)
            default: return .init(status: 404, json: "{}")
            }
        }
        let controller = GranolaController(clientProvider: { api }, ledgerURL: root.appendingPathComponent("support/ordinary.json"))
        let previous = (controller.allowedFolderIDs, controller.therapyFolderID)
        defer { controller.allowedFolderIDs = previous.0; controller.therapyFolderID = previous.1 }
        controller.allowedFolderIDs = []; controller.therapyFolderID = ""
        await controller.testConnection()
        XCTAssertEqual(controller.folders.map(\.name), ["Journal", "Work"])
        var keySaved = true
        let ai = LibraryAIController(requestProvider: { keySaved ? { _, _ in "{}" } : nil },
            location: { _ in root.appendingPathComponent("support/ai.json") })
        let model = AppModel(lock: AppLock(enabled: false), granola: controller,
            connectionURL: { _ in root.appendingPathComponent("support/connections.json") },
            libraryAI: ai,
            pinsURL: { _ in root.appendingPathComponent("support/pins.json") },
            journalURL: { _ in root.appendingPathComponent("support/journal.json") })
        await model.openLibrary(root, persist: false)
        func connect(_ path: String, _ folderID: String) async throws {
            model.selectedSheet = path
            model.connectCurrentNote(folderID: folderID)
            for _ in 0..<200 where controller.noteStatuses[path] == nil || controller.isSyncing {
                try await Task.sleep(for: .milliseconds(10))
            }
        }

        // An ordinary folder is untouched.
        try await connect("work.md", "w")
        XCTAssertNil(model.currentNoteConnection?.importStyle)
        XCTAssertNil(model.journalPath)
        XCTAssertNil(model.connectionNotices["work.md"])

        // An explicitly chosen style is kept.
        model.selectedSheet = "summary.md"
        model.setGranolaImportStyle(.summary)
        try await connect("summary.md", "j")
        XCTAssertEqual(model.currentNoteConnection?.style, .summary)
        XCTAssertNil(model.journalPath)
        XCTAssertNil(model.connectionNotices["summary.md"])

        // First connection to the Journal folder: journal style, and this note becomes the journal.
        try await connect("journal.md", "j")
        XCTAssertEqual(model.currentNoteConnection?.importStyle, .journal)
        XCTAssertEqual(model.currentNoteConnection?.folderID, "j")
        XCTAssertEqual(model.journalPath, "journal.md")
        XCTAssertEqual(model.connectionNotices["journal.md"],
                       "Journal folder: Journal entry style and ⇧⌘J journal set for this note.")

        // A second note in the same folder gets the style but does not take the journal.
        try await connect("second.md", "j")
        XCTAssertEqual(model.currentNoteConnection?.importStyle, .journal)
        XCTAssertEqual(model.journalPath, "journal.md")
        XCTAssertEqual(model.connectionNotices["second.md"], "Journal folder: Journal entry style set for this note.")

        // Later changes stick: reconnecting does not reapply the defaults.
        model.selectedSheet = "journal.md"
        model.setGranolaImportStyle(.transcript)
        model.setCurrentNoteAsJournal(false)
        XCTAssertNil(model.connectionNotices["journal.md"])
        model.disconnectCurrentNote()
        try await connect("journal.md", "j")
        XCTAssertEqual(model.currentNoteConnection?.style, .transcript)
        XCTAssertNil(model.journalPath)
        XCTAssertNil(model.connectionNotices["journal.md"])

        // Without a Claude key the connection stays Transcript; the journal default still applies.
        keySaved = false
        try await connect("nokey.md", "j")
        XCTAssertNil(model.currentNoteConnection?.importStyle)
        XCTAssertEqual(model.currentNoteConnection?.style, .transcript)
        XCTAssertEqual(model.journalPath, "nokey.md")
        XCTAssertEqual(model.connectionNotices["nokey.md"],
                       "Journal folder: add a Claude key in Settings to get journal entries instead of transcripts.")
    }
}
