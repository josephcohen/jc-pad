import XCTest

private actor DatingTransportFixture: DatingIntakeTransport {
    var records: [DatingEnvelope] = []
    var manifests: [DatingManifest] = []
    var mismatch = false
    var failSegment: Int?
    var gate = false
    var continuation: CheckedContinuation<Void, Never>?
    var pairs = 0
    var manifestConflict = false
    func setManifestConflict(_ value: Bool) { manifestConflict = value }
    func configure(mismatch: Bool = false, failSegment: Int? = nil, gate: Bool = false) {
        self.mismatch = mismatch; self.failSegment = failSegment; self.gate = gate
    }
    func release() { continuation?.resume(); continuation = nil }
    func pair(code: String, scope: String) -> DatingPairReply {
        pairs += 1
        return DatingPairReply(token: "synthetic-scoped-token", stateId: "synthetic-source")
    }
    func record(_ record: DatingEnvelope, token: String) async throws -> DatingRecordReply {
        records.append(record)
        if gate { await withCheckedContinuation { continuation = $0 } }
        if record.segmentIndex == failSegment { throw DatingIntakeError.conflict }
        return DatingRecordReply(accepted: true, externalId: mismatch ? "wrong" : record.externalId,
            revision: record.revision, segmentIndex: record.segmentIndex, documentVersion: record.documentVersion,
            complete: record.segmentIndex == record.segmentCount - 1)
    }
    func manifest(_ manifest: DatingManifest, token: String) throws -> DatingManifestReply {
        manifests.append(manifest)
        if manifestConflict { throw DatingIntakeError.conflict }
        return DatingManifestReply(accepted: true, generation: manifest.generation, complete: manifest.complete)
    }
    func status(token: String) -> DatingSourceStatus {
        DatingSourceStatus(enabled: true, status: "up_to_date", lastSuccessAt: nil, backlog: 0, error: nil)
    }
}

@MainActor
final class DatingExportTests: XCTestCase {
    @MainActor private final class Fixture {
        let base: URL
        let root: URL
        let metadata: URL
        let transport = DatingTransportFixture()
        let controller: DatingExportController
        var store: LibraryStore { LibraryStore(root: root) }
        init(paired: Bool = true, debounce: Duration = .seconds(300), heal: Duration = .seconds(3600)) throws {
            base = FileManager.default.temporaryDirectory.appendingPathComponent("dating-export-\(UUID())")
            root = base.appendingPathComponent("library")
            metadata = base.appendingPathComponent("state.json")
            try FileManager.default.createDirectory(at: root.appendingPathComponent("Journal"), withIntermediateDirectories: true)
            var state = DatingExportState()
            state.origin = "https://personal.example"; state.stateID = paired ? "synthetic" : nil
            state.folders = ["Journal"]
            try state.save(metadata)
            let location = metadata, transport = transport
            controller = DatingExportController(location: { _ in location }, client: { _ in transport },
                readToken: { _ in "synthetic-token" }, saveToken: { _, _ in true }, debounce: debounce, heal: heal)
        }
        func update(unlocked: Bool = true, excluded: Set<String> = [], automatic: Set<String> = [], snapshot: LibrarySnapshot? = nil) throws {
            controller.update(snapshot: try snapshot ?? store.scan(), library: root, unlocked: unlocked, excluded: excluded, automatic: automatic)
        }
        func write(_ text: String, _ path: String = "Journal/note.md") throws {
            _ = try store.writeFile(path, content: text)
        }
        func cleanup() { controller.cancel(); try? FileManager.default.removeItem(at: base) }
    }

    private func eventually(_ predicate: () async -> Bool) async throws {
        for _ in 0..<400 {
            if await predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Synthetic export did not finish")
    }
    private func sync(_ fixture: Fixture) async throws {
        let before = fixture.controller.state.generation
        fixture.controller.syncNow()
        try await eventually { fixture.controller.state.generation > before && !fixture.controller.working }
    }

    /// Full transcripts stay on the Mac: the uploaded text is the note without them, and adding
    /// or removing one changes no revision, so nothing is uploaded again.
    /// A note Claude wrote is never exported, even inside a selected folder, and the flag is not
    /// recorded as an import (unmarked, it is exported again).
    func testClaudeWrittenNotesAreNotExported() throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        try fixture.write("# Memo\n\nClaude's words.")
        let snapshot = try fixture.store.scan()
        fixture.controller.update(snapshot: snapshot, library: fixture.root, unlocked: true, excluded: [], neverExported: ["Journal/note.md"])
        XCTAssertFalse(fixture.controller.isSelected("Journal/note.md"))
        fixture.controller.remap(from: "Journal/note.md", to: "Journal/memo.md", descendants: false)
        XCTAssertFalse(fixture.controller.state.excludedPaths.contains("Journal/memo.md"))
        fixture.controller.update(snapshot: snapshot, library: fixture.root, unlocked: true, excluded: [])
        XCTAssertTrue(fixture.controller.isSelected("Journal/note.md"))
    }

    func testFullTranscriptsNeverLeaveForPersonalOS() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let full = TranscriptExclusionTests.withTranscripts()
        try fixture.write(full); try fixture.update(); try await sync(fixture)
        let records = await fixture.transport.records
        XCTAssertFalse(records.isEmpty)
        XCTAssertFalse(records.contains { $0.text.contains(TranscriptExclusionTests.secret) || $0.text.contains("Full transcript") })
        XCTAssertEqual(records.map(\.text).joined(), TranscriptFold.removing(from: full))
        let revision = fixture.controller.state.documents["Journal/note.md"]?.revision
        XCTAssertEqual(revision, GranolaLedger.hash(TranscriptFoldTests.note))
        try fixture.write(TranscriptFoldTests.note); try fixture.update(); try await sync(fixture)
        let after = await fixture.transport.records
        XCTAssertEqual(after.count, records.count, "the same text is not uploaded again")
        XCTAssertEqual(fixture.controller.state.documents["Journal/note.md"]?.revision, revision)
    }

    func testScalarSegmentsPreserveExactDigestAndBoundaries() throws {
        let text = String(repeating: "a", count: 11_999) + "😀e\u{301}\r\n" + String(repeating: "z", count: 24_000)
        let parts = try DatingEnvelope.segments(text)
        XCTAssertEqual(parts.joined().utf8.elementsEqual(text.utf8), true)
        XCTAssertTrue(parts.allSatisfy { $0.utf16.count <= 12_000 })
        XCTAssertEqual(GranolaLedger.hash(parts.joined()), GranolaLedger.hash(text))
        XCTAssertEqual(try DatingEnvelope.segments(""), [""])
        XCTAssertThrowsError(try DatingEnvelope.segments("Null\0character"))
        XCTAssertEqual(DatingEnvelope.boundedTitle(String(repeating: "😀", count: 200)).utf16.count, 200)
        XCTAssertThrowsError(try DatingEnvelope.segments(String(repeating: "a", count: 12_000 * 128 + 1)))
        let record = DatingEnvelope(externalId: "test", documentVersion: 1, revision: GranolaLedger.hash(text),
            segmentIndex: 0, segmentCount: parts.count, text: parts[0], title: "Synthetic")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        XCTAssertTrue(json["occurredAt"] is NSNull)
        XCTAssertTrue(json["url"] is NSNull)
        XCTAssertTrue(json["evidenceFamily"] is NSNull)
    }

    func testOriginAndRedirectPolicy() throws {
        for bad in ["http://host", "https://user:secret@host", "https://host/path", "https://host?token=x", "https://host#fragment"] {
            XCTAssertThrowsError(try DatingIntakeClient.validatedOrigin(bad))
        }
        XCTAssertEqual(try DatingIntakeClient.validatedOrigin("https://personal.example").host, "personal.example")
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let from = URL(string: "https://personal.example/api/dating/intake/records")!
        for target in ["https://evil.example", "https://personal.example/redirect", "http://personal.example"] {
            var called = false
            DatingNoRedirects().urlSession(session, task: session.dataTask(with: from),
                willPerformHTTPRedirection: HTTPURLResponse(url: from, statusCode: 307, httpVersion: nil, headerFields: nil)!,
                newRequest: URLRequest(url: URL(string: target)!)) { request in
                    called = true; XCTAssertNil(request)
                }
            XCTAssertTrue(called)
        }
    }

    func testMultipartCheckpointsRetryOnlyAcknowledgedSegmentsAndVersionEdits() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let text = String(repeating: "Synthetic journal. ", count: 1600)
        try fixture.write(text); try fixture.update()
        await fixture.transport.configure(failSegment: 1)
        fixture.controller.syncNow()
        try await eventually { fixture.controller.error != nil }
        XCTAssertEqual(fixture.controller.state.documents["Journal/note.md"]?.acknowledgedSegments, [0])
        XCTAssertEqual(fixture.controller.state.acknowledgedGeneration, 0)
        let partial = await fixture.transport.manifests
        XCTAssertTrue(partial.isEmpty)
        await fixture.transport.configure()
        try await sync(fixture)
        let records = await fixture.transport.records
        XCTAssertEqual(records.filter { $0.segmentIndex == 0 }.count, 1)
        let old = try XCTUnwrap(fixture.controller.state.documents["Journal/note.md"])
        try fixture.write("Edited synthetic journal."); try fixture.update(); try await sync(fixture)
        let edited = try XCTUnwrap(fixture.controller.state.documents["Journal/note.md"])
        XCTAssertEqual(edited.id, old.id)
        XCTAssertEqual(edited.version, old.version + 1)
        XCTAssertNotEqual(edited.revision, old.revision)
        XCTAssertEqual(try DatingExportState.load(fixture.metadata).documents["Journal/note.md"]?.acknowledgedRevision, edited.revision)
        XCTAssertFalse(String(decoding: try Data(contentsOf: fixture.metadata), as: UTF8.self).contains("Edited synthetic journal"))
    }

    /// A save or rescan that leaves the selected notes as they were starts no pass (2026-11-14: a
    /// manifest POST and a status GET ran 3 s after every one); a change to one does; an
    /// unchanged pass saves state.json once with its manifest, not once per note; and the hourly
    /// pass still runs with nothing changed.
    func testAnUnchangedLibraryStartsNoPassButTheHourlyOneStillRuns() async throws {
        let fixture = try Fixture(debounce: .milliseconds(20)); defer { fixture.cleanup() }
        try fixture.write("Synthetic day one.")
        try fixture.write("Synthetic day two.", "Journal/two.md")
        try fixture.update()
        try await eventually { fixture.controller.state.generation == 1 && !fixture.controller.working }
        XCTAssertEqual(fixture.controller.passes, 1)

        // An autosave of a note outside the selection, then a rescan with nothing new: no pass.
        try fixture.write("Not a journal.", "Elsewhere/plan.md")
        try fixture.update()
        try fixture.update()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(fixture.controller.passes, 1, "nothing selected changed")
        var manifests = await fixture.transport.manifests
        XCTAssertEqual(manifests.count, 1)

        // A selected note changed: one pass.
        try await Task.sleep(for: .milliseconds(20))
        try fixture.write("Synthetic day two, edited.", "Journal/two.md")
        try fixture.update()
        try await eventually { fixture.controller.state.generation == 2 && !fixture.controller.working }
        XCTAssertEqual(fixture.controller.passes, 2)

        // Sync Now still asks; the pass over unchanged notes saves only with its manifest.
        let persists = fixture.controller.persists
        try await sync(fixture)
        XCTAssertEqual(fixture.controller.persists - persists, 2, "the manifest before it is sent and after it is accepted, no save per note")
        manifests = await fixture.transport.manifests
        XCTAssertEqual(manifests.count, 3)

        // The hourly pass runs with nothing changed.
        let healing = try Fixture(debounce: .milliseconds(20), heal: .milliseconds(150)); defer { healing.cleanup() }
        try healing.write("Synthetic")
        try healing.update()
        try await eventually { healing.controller.state.generation == 1 && !healing.controller.working }
        try await eventually { healing.controller.state.generation == 2 && !healing.controller.working }
        XCTAssertEqual(healing.controller.passes, 2, "a pass after the heal interval, nothing changed")
    }

    func testWrongAcknowledgmentNeverAdvancesProgress() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        try fixture.write("Synthetic"); try fixture.update()
        await fixture.transport.configure(mismatch: true)
        fixture.controller.syncNow()
        try await eventually { fixture.controller.error != nil }
        XCTAssertTrue(fixture.controller.state.documents["Journal/note.md"]?.acknowledgedSegments.isEmpty == true)
        XCTAssertEqual(fixture.controller.state.acknowledgedGeneration, 0)
    }

    func testExpiredServerRevisionCanReuploadWithoutChangingVersion() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        try fixture.write("Synthetic"); try fixture.update(); try await sync(fixture)
        let original = try XCTUnwrap(fixture.controller.state.documents["Journal/note.md"])
        await fixture.transport.setManifestConflict(true)
        fixture.controller.syncNow()
        try await eventually { fixture.controller.error != nil }
        XCTAssertTrue(fixture.controller.state.documents["Journal/note.md"]?.acknowledgedSegments.isEmpty == true)
        await fixture.transport.setManifestConflict(false)
        try await sync(fixture)
        let restored = try XCTUnwrap(fixture.controller.state.documents["Journal/note.md"])
        XCTAssertEqual(restored.version, original.version)
        XCTAssertEqual(restored.revision, original.revision)
        let uploads = await fixture.transport.records
        XCTAssertEqual(uploads.count, 2)
    }

    func testSourceReaderRejectsSymlinkAndInvalidUTF8() throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        let outside = fixture.base.appendingPathComponent("outside.md")
        try Data("Synthetic outside library".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: fixture.root.appendingPathComponent("Journal/link.md"), withDestinationURL: outside)
        XCTAssertThrowsError(try fixture.store.readDatingSource("Journal/link.md"))
        try Data([0xff, 0xfe, 0xff]).write(to: fixture.root.appendingPathComponent("Journal/invalid.md"))
        XCTAssertThrowsError(try fixture.store.readDatingSource("Journal/invalid.md"))
    }

    func testMovedGranolaImportRemainsExcludedAcrossReload() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        try fixture.write("Synthetic imported meeting", "Granola/meeting.md")
        try fixture.update()
        try FileManager.default.moveItem(at: fixture.root.appendingPathComponent("Granola/meeting.md"), to: fixture.root.appendingPathComponent("Journal/moved.md"))
        fixture.controller.remap(from: "Granola/meeting.md", to: "Journal/moved.md", descendants: false)
        try fixture.write("Synthetic imported meeting", "Journal/copy.md")
        fixture.controller.duplicated(from: "Journal/moved.md", to: "Journal/copy.md")
        try fixture.update(); try await sync(fixture)
        let records = await fixture.transport.records
        XCTAssertTrue(records.isEmpty)
        XCTAssertTrue(try DatingExportState.load(fixture.metadata).excludedPaths.contains("Journal/moved.md"))
    }

    func testSelectionGranolaExclusionUnavailableAndScopeRemovalPreserveEvidence() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        try fixture.write("Synthetic")
        try fixture.write("Never upload", "Journal/connected.md")
        try fixture.write("Never upload", "Granola/meeting.md")
        try fixture.write("Never upload", "private.md")
        try fixture.update(excluded: ["Journal/connected.md"])
        try await sync(fixture)
        let firstRecords = await fixture.transport.records
        XCTAssertEqual(firstRecords.count, 1)
        let id = try XCTUnwrap(fixture.controller.state.documents["Journal/note.md"]?.id)
        var snapshot = try fixture.store.scan()
        snapshot.sheets = snapshot.sheets.map { sheet in
            var value = sheet
            if value.path == "Journal/note.md" { value.contentAvailable = false; value.content = "" }
            return value
        }
        try fixture.update(excluded: ["Journal/connected.md"], snapshot: snapshot)
        try await sync(fixture)
        let unavailable = await fixture.transport.manifests.last
        XCTAssertEqual(unavailable?.unavailableIds, [id])
        XCTAssertTrue(unavailable?.documents.isEmpty == true)
        fixture.controller.setSelected("Journal", folder: true, selected: false)
        try await sync(fixture)
        let deselected = await fixture.transport.manifests.last
        XCTAssertEqual(deselected?.unavailableIds, [id])
    }

    func testMovesKeepIdentityDuplicatesDoNotAndTrashWithdraws() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        try fixture.write("Synthetic"); try fixture.update(); try await sync(fixture)
        let id = try XCTUnwrap(fixture.controller.state.documents["Journal/note.md"]?.id)
        try FileManager.default.moveItem(at: fixture.root.appendingPathComponent("Journal/note.md"), to: fixture.root.appendingPathComponent("Journal/renamed.md"))
        fixture.controller.remap(from: "Journal/note.md", to: "Journal/renamed.md", descendants: false)
        try fixture.write("Synthetic", "Journal/copy.md")
        try fixture.update(); try await sync(fixture)
        XCTAssertEqual(fixture.controller.state.documents["Journal/renamed.md"]?.id, id)
        XCTAssertNotEqual(fixture.controller.state.documents["Journal/copy.md"]?.id, id)
        let trashPath = try fixture.store.trashSheet("Journal/renamed.md")
        fixture.controller.remap(from: "Journal/renamed.md", to: trashPath, descendants: false)
        try fixture.update(); try await sync(fixture)
        let manifest = await fixture.transport.manifests.last
        XCTAssertFalse(manifest?.unavailableIds.contains(id) == true)
        XCTAssertFalse(manifest?.documents.contains { $0.externalId == id } == true)
        let restoredPath = try fixture.store.restoreSheet(trashPath)
        fixture.controller.remap(from: trashPath, to: restoredPath, descendants: false)
        fixture.controller.setSelected(restoredPath, folder: false, selected: true)
        try fixture.update(); try await sync(fixture)
        XCTAssertEqual(fixture.controller.state.documents[restoredPath]?.id, id)
        XCTAssertEqual(fixture.controller.state.documents[restoredPath]?.version, 2)
    }

    func testPartialScanCannotAdvanceCompleteManifestAndUnknownMissingPathProtected() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        try fixture.write("Synthetic"); try fixture.update(); try await sync(fixture)
        let checkpoint = fixture.controller.state.acknowledgedGeneration
        let id = try XCTUnwrap(fixture.controller.state.documents["Journal/note.md"]?.id)
        var snapshot = LibrarySnapshot.empty; snapshot.unreadableCount = 1
        try fixture.update(snapshot: snapshot)
        fixture.controller.syncNow()
        try await eventually { fixture.controller.state.generation > checkpoint && !fixture.controller.working }
        XCTAssertEqual(fixture.controller.state.acknowledgedGeneration, checkpoint)
        let manifest = await fixture.transport.manifests.last
        XCTAssertEqual(manifest?.complete, false)
        XCTAssertEqual(manifest?.unavailableIds, [id])
    }

    func testMissingSelectedPathWithoutScanErrorStillReportsIncomplete() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        try fixture.write("Synthetic"); try fixture.update(); try await sync(fixture)
        let checkpoint = fixture.controller.state.acknowledgedGeneration
        let id = try XCTUnwrap(fixture.controller.state.documents["Journal/note.md"]?.id)
        // An external rename has no reliable identity mapping and must remain unresolved.
        try fixture.update(snapshot: .empty)
        fixture.controller.syncNow()
        try await eventually { fixture.controller.state.generation > checkpoint && !fixture.controller.working }
        let manifest = await fixture.transport.manifests.last
        XCTAssertEqual(manifest?.complete, false)
        XCTAssertEqual(manifest?.unavailableIds, [id])
        XCTAssertEqual(fixture.controller.state.acknowledgedGeneration, checkpoint)
        fixture.controller.setSelected("Journal", folder: true, selected: false)
        try await sync(fixture)
        let deselected = await fixture.transport.manifests.last
        XCTAssertEqual(deselected?.complete, true)
        XCTAssertEqual(deselected?.unavailableIds, [id])
    }

    func testLockPauseDisconnectAndLibrarySwitchCancelLateAcknowledgment() async throws {
        for action in ["lock", "pause", "disconnect", "switch"] {
            let fixture = try Fixture(); defer { fixture.cleanup() }
            try fixture.write("Synthetic"); try fixture.update()
            await fixture.transport.configure(gate: true)
            fixture.controller.syncNow()
            try await eventually { await fixture.transport.continuation != nil }
            switch action {
            case "lock": try fixture.update(unlocked: false)
            case "pause": fixture.controller.setPaused(true)
            case "disconnect": fixture.controller.disconnect()
            default: fixture.controller.update(snapshot: .empty, library: nil, unlocked: true, excluded: [])
            }
            await fixture.transport.release()
            try await Task.sleep(for: .milliseconds(30))
            XCTAssertEqual(fixture.controller.state.acknowledgedGeneration, 0, action)
            XCTAssertFalse(fixture.controller.state.documents.values.contains { !$0.acknowledgedSegments.isEmpty }, action)
            let manifests = await fixture.transport.manifests
            XCTAssertTrue(manifests.isEmpty, action)
        }
    }

    func testUnpairedAndPausedNeverReadOrUploadAndPairCodeValidated() async throws {
        let fixture = try Fixture(paired: false); defer { fixture.cleanup() }
        try fixture.write("Synthetic"); try fixture.update()
        fixture.controller.syncNow()
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertTrue(fixture.controller.state.documents.isEmpty)
        fixture.controller.pair(origin: "http://invalid", code: "invalid")
        XCTAssertNotNil(fixture.controller.error)
        let pairs = await fixture.transport.pairs
        XCTAssertEqual(pairs, 0)
        fixture.controller.pair(origin: "https://personal.example", code: String(repeating: "a", count: 32))
        try await eventually { fixture.controller.connected && fixture.controller.state.acknowledgedGeneration > 0 }
    }

    // MARK: Automatic sources (journal and therapy notes)

    func testAutomaticSourcesAreSelectedWithoutAToggleAndFollowMoves() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        try fixture.write("Synthetic journal day.", "diary.md")
        try fixture.write("Synthetic therapy session.", "Inbox/therapy.md")
        try fixture.write("Synthetic other meeting.", "connected.md")
        try fixture.write("Synthetic meeting file.", "Granola/meeting.md")
        let automatic: Set<String> = ["diary.md", "Inbox/therapy.md", "Granola/meeting.md"]
        // The app excludes connected notes except the automatic ones.
        try fixture.update(excluded: ["connected.md"], automatic: automatic)
        XCTAssertTrue(fixture.controller.state.notes.isEmpty, "no manual selection")
        XCTAssertTrue(fixture.controller.isSelected("diary.md"))
        XCTAssertTrue(fixture.controller.isSelected("Inbox/therapy.md"))
        XCTAssertFalse(fixture.controller.isSelected("connected.md"), "other connected notes stay excluded")
        XCTAssertFalse(fixture.controller.isSelected("Granola/meeting.md"), "Granola meeting files stay excluded")
        XCTAssertEqual(fixture.controller.automaticSheets.map(\.path), ["Inbox/therapy.md", "diary.md"])
        try await sync(fixture)
        var texts = await fixture.transport.records.map(\.text)
        XCTAssertEqual(Set(texts), ["Synthetic journal day.", "Synthetic therapy session."])
        // Unchanged text is not sent again (checkpoints apply unchanged).
        try await sync(fixture)
        texts = await fixture.transport.records.map(\.text)
        XCTAssertEqual(texts.count, 2)
        // A move follows: the app remaps, then recomputes the sources; the note is not recorded as an import.
        let id = try XCTUnwrap(fixture.controller.state.documents["diary.md"]?.id)
        try FileManager.default.moveItem(at: fixture.root.appendingPathComponent("diary.md"), to: fixture.root.appendingPathComponent("journal.md"))
        fixture.controller.remap(from: "diary.md", to: "journal.md", descendants: false)
        try fixture.update(excluded: ["connected.md"], automatic: ["journal.md", "Inbox/therapy.md"])
        XCTAssertTrue(fixture.controller.isSelected("journal.md"))
        XCTAssertFalse(fixture.controller.state.excludedPaths.contains("journal.md"))
        XCTAssertEqual(fixture.controller.state.documents["journal.md"]?.id, id, "same document identity")
        try await sync(fixture)
        texts = await fixture.transport.records.map(\.text)
        XCTAssertEqual(texts.count, 2, "a move alone uploads nothing")
        // Un-designating drops it from the selection.
        try fixture.update(excluded: ["connected.md"], automatic: ["Inbox/therapy.md"])
        XCTAssertFalse(fixture.controller.isSelected("journal.md"))
        XCTAssertEqual(fixture.controller.selectedCount, 1)
    }

    func testAutomaticSourcesSendNothingUnpaired() async throws {
        let fixture = try Fixture(paired: false); defer { fixture.cleanup() }
        try fixture.write("Synthetic journal day.", "diary.md")
        try fixture.update(automatic: ["diary.md"])
        XCTAssertTrue(fixture.controller.isSelected("diary.md"))
        fixture.controller.syncNow()
        try await Task.sleep(for: .milliseconds(50))
        let records = await fixture.transport.records
        XCTAssertTrue(records.isEmpty)
        XCTAssertTrue(fixture.controller.state.documents.isEmpty)
        XCTAssertEqual(PersonalOSSettingsSection.automaticUnpairedHint,
                       "When paired, your journal and therapy notes add context to the dating board automatically.")
        XCTAssertEqual(PersonalOSSettingsSection.automaticLine(["Journal", "Therapy"]), "Automatically included: Journal, Therapy")
    }

    /// The app's sources: the journal and therapy-connected notes; other connected notes stay excluded.
    func testAppModelComputesAutomaticSources() async throws {
        let key = GranolaController.therapyNamedFoldersKey
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        UserDefaults.standard.set(["named-therapy"], forKey: key)
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("dating-sources-\(UUID())")
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Granola"), withIntermediateDirectories: true)
        for name in ["journal.md", "ledger-therapy.md", "named-therapy.md", "work.md", "Granola/meeting.md"] {
            try Data("# \(name)\n\nSynthetic.".utf8).write(to: root.appendingPathComponent(name))
        }
        let granola = GranolaController(clientProvider: { nil }, ledgerURL: base.appendingPathComponent("ledger.json"))
        let model = AppModel(lock: AppLock(enabled: false), granola: granola,
                             connectionURL: { _ in base.appendingPathComponent("connections.json") },
                             pinsURL: { _ in base.appendingPathComponent("pins.json") },
                             journalURL: { _ in base.appendingPathComponent("journal.json") })
        await model.openLibrary(root, persist: false)
        for _ in 0..<200 where model.snapshot.sheets.count < 5 { try await Task.sleep(for: .milliseconds(10)) }
        _ = try XCTUnwrap(model.noteConnections).connect(path: "ledger-therapy.md", folderID: "therapy-ledger", usesTherapyLedger: true)
        _ = try XCTUnwrap(model.noteConnections).connect(path: "named-therapy.md", folderID: "named-therapy")
        _ = try XCTUnwrap(model.noteConnections).connect(path: "work.md", folderID: "work-folder")
        model.selectedSheet = "journal.md"
        model.setCurrentNoteAsJournal(true)
        XCTAssertEqual(model.datingAutomaticPaths, ["journal.md", "ledger-therapy.md", "named-therapy.md"])
        XCTAssertTrue(model.datingExcludedPaths.contains("work.md"))
        XCTAssertTrue(model.datingExcludedPaths.isDisjoint(with: model.datingAutomaticPaths))
        // JC Pad never hands the library to the dating export (it never starts).
        XCTAssertEqual(model.datingExport.automatic, [])
        XCTAssertFalse(model.datingExport.isSelected("Granola/meeting.md"))
        model.setCurrentNoteAsJournal(false)
        XCTAssertEqual(model.datingAutomaticPaths, ["ledger-therapy.md", "named-therapy.md"])
        XCTAssertFalse(model.datingExport.automatic.contains("journal.md"))
    }
}
