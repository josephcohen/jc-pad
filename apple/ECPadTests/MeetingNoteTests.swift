import AppKit
import XCTest

/// A Granola meeting becomes a normal Markdown note. Synthetic transcript only; no network/key.
final class MeetingNoteTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!

    private func tempRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-meeting-note-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func materializer(store: LibraryStore, source: MeetingNoteSource, cleaner: TranscriptCleaner) -> MeetingNoteMaterializer {
        MeetingNoteMaterializer(store: store, source: source, cleaner: cleaner, timeZone: utc,
            readOverride: { path in
                let url = store.root.appendingPathComponent(path)
                return FileManager.default.fileExists(atPath: url.path) ? try String(contentsOf: url, encoding: .utf8) : nil
            }, replaceOverride: { oldPath, newPath, expectedHash, content in
                let old = store.root.appendingPathComponent(oldPath)
                let target = store.root.appendingPathComponent(newPath)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                if old != target, FileManager.default.fileExists(atPath: old.path),
                   GranolaLedger.hash(try String(contentsOf: old, encoding: .utf8)) == expectedHash {
                    try FileManager.default.moveItem(at: old, to: target)
                }
                try Data(content.utf8).write(to: target, options: .atomic)
                return target
            })
    }

    @MainActor
    func testMeetingNoteSnapshots() throws {
        let text = """
        # Partnership concerns and funding

        Sunday, October 18, 2026 · 10:30 AM · Dana Lee, Sam Ortiz

        ## Summary

        The team agreed to narrow the partnership proposal and preserve six months of runway. Dana will circulate the revised terms before Friday.

        ## Transcript

        ### Partnership structure

        **Me:** The current structure gives away too much control before the partnership has proven demand.

        **Dana Lee:** We can make the first phase smaller and tie the expansion to revenue milestones.

        ### Funding plan

        **Sam Ortiz:** The revised budget protects six months of runway while we test the new channel.

        **Me:** Let's use that version for Friday's conversation.

        **Full transcript**

        > **Full transcript**

        > **Me:** Um, the current structure gives away too much control before, before the partnership has proven demand.

        > **Dana Lee:** We can, like, make the first phase smaller and tie the expansion to revenue milestones.

        > **Sam Ortiz:** The revised budget protects six months of runway while we test the new channel.
        """
        for dark in [false, true] {
            let data = try XCTUnwrap(EditorSnapshotTests.render(text, dark: dark, size: NSSize(width: 900, height: 1_200)))
            _ = try EditorSnapshotTests.write(data, name: "meeting-note-\(dark ? "dark" : "light")")
        }
        let phone = try XCTUnwrap(EditorSnapshotTests.render(text, dark: false, size: NSSize(width: 393, height: 852)))
        _ = try EditorSnapshotTests.write(phone, name: "phone-meeting-light")
    }

    func testDocumentUsesReadableNameAndContainsNoGranolaMetadata() throws {
        let date = try XCTUnwrap(GranolaSync.date("2026-09-20T15:05:00Z"))
        let detail = GranolaNoteDetail(
            id: "private-granola-id", title: "Weekly Sync", createdAt: nil, updatedAt: nil,
            webURL: "https://notes.granola.ai/d/private-granola-id",
            attendees: [.init(name: "Dana Lee", email: nil), .init(name: "Eddie Cohen", email: nil), .init(name: "Sam", email: nil)],
            owner: .init(name: "Eddie Cohen", email: nil), folderMembership: nil, summaryText: nil,
            summaryMarkdown: "We agreed to ship on Friday."
        )
        let raw = [
            GranolaTranscriptEntry(text: "Um, we should ship Friday.", speaker: "Me"),
            GranolaTranscriptEntry(text: "Yes, Friday works.", speaker: "Dana Lee"),
        ]
        let cleaned = "### Shipping\n\n**Me:** We should ship Friday.\n\n**Dana Lee:** Yes, Friday works."

        let path = MeetingNoteDocument.path(
            replacing: "Granola/Team/2026-09-20-weekly-sync.md", title: "Weekly Sync",
            date: date, timeZone: utc
        )
        let text = MeetingNoteDocument.markdown(
            detail: detail, date: date, cleanedTranscript: cleaned, rawTranscript: raw,
            timeZone: utc, locale: Locale(identifier: "en_US_POSIX")
        )

        XCTAssertEqual(path, "Granola/Team/2026-09-20 Weekly Sync.md")
        XCTAssertTrue(text.hasPrefix("# Weekly Sync\n\nSunday, September 20, 2026 · 3:05 PM · Dana Lee, Sam\n\n## Summary\n\nWe agreed to ship on Friday.\n\n## Transcript\n\n### Shipping"), text)
        XCTAssertTrue(text.contains("**Full transcript**\n\n> **Full transcript**"), text)
        XCTAssertFalse(text.contains("**Supporting excerpts**"), text)
        XCTAssertTrue(text.contains("> **Me:** Um, we should ship Friday."), text)
        XCTAssertFalse(text.contains("private-granola-id"), text)
        XCTAssertFalse(text.contains("notes.granola.ai"), text)
    }

    func testProjectMeetingIsRewrittenOnceUnderConversations() {
        let projectPath = "Projects/Deal/project.md"
        let old = "Granola/Team/2026-09-20-weekly-sync.md"
        let new = "Granola/Team/2026-09-20 Weekly Sync.md"
        var text = ProjectFile.initial(name: "Deal")
        text = ProjectFile.adding(title: "Weekly Sync", target: old, section: .meetings, to: text, path: projectPath)

        text = MeetingProjectEntry.rewriting(
            granolaID: "meeting-1", oldPaths: [old], newPath: new, title: "Weekly Sync",
            in: text, projectPath: projectPath
        )
        let repeated = MeetingProjectEntry.rewriting(
            granolaID: "meeting-1", oldPaths: [old, new], newPath: new, title: "Weekly Sync",
            in: text, projectPath: projectPath
        )
        let entries = ProjectFile.parse(repeated, path: projectPath).entries

        XCTAssertEqual(repeated, text)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.target, new)
        XCTAssertEqual(entries.first?.section, .conversations)
        XCTAssertEqual(entries.first?.kindOverride, .conversations)
        XCTAssertFalse(repeated.contains("meeting-1"))
    }

    func testSynthesisInputKeepsSummaryAndCleanedTranscriptButDropsFoldedRaw() {
        let text = """
        # Weekly Sync

        ## Summary

        We agreed to ship Friday.

        ## Transcript

        ### Shipping

        **Me:** We should ship Friday.

        **Full transcript**

        > **Full transcript**

        > **Me:** Um, we should, we should ship Friday.
        """
        let synthesis = TranscriptFold.removing(from: text)
        XCTAssertTrue(synthesis.contains("We agreed to ship Friday."))
        XCTAssertTrue(synthesis.contains("### Shipping"))
        XCTAssertTrue(synthesis.contains("**Me:** We should ship Friday."))
        XCTAssertFalse(synthesis.contains("Full transcript"))
        XCTAssertFalse(synthesis.contains("Um, we should"))
    }

    @MainActor
    func testOpeningMaterializedMeetingOpensNoteAndNeverExternalURL() async throws {
        let root = try tempRoot()
        let support = root.appendingPathComponent("support")
        let path = "Granola/Team/2026-09-20 Weekly Sync.md"
        let note = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: note.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("# Weekly Sync\n\n## Summary\n\nSynthetic.\n".utf8).write(to: note)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let ledgerURL = support.appendingPathComponent("granola.json")
        var ledger = GranolaLedger()
        ledger.entries["meeting-1"] = .init(path: path, hash: "owned", title: "Weekly Sync",
                                             date: Date(timeIntervalSince1970: 1_000), meetingNote: true)
        try ledger.save(to: ledgerURL)
        let ai = LibraryAIController(requestProvider: { _ in nil },
                                     location: { _ in support.appendingPathComponent("ai/index.json") },
                                     projectSynthesis: ProjectSynthesisController(automatic: false),
                                     projectKinds: ProjectKindController(delay: .seconds(60)))
        let granola = GranolaController(clientProvider: { nil }, ledgerURL: ledgerURL)
        var opened: [URL] = []
        let model = AppModel(lock: AppLock(enabled: false), granola: granola,
                             connectionURL: { _ in support.appendingPathComponent("connections.json") },
                             libraryAI: ai, pinsURL: { _ in support.appendingPathComponent("pins.json") },
                             journalURL: { _ in support.appendingPathComponent("journal.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") },
                             externalURLOpener: { opened.append($0); return true })
        addTeardownBlock { @MainActor in ai.cancel(); ai.projectKinds.cancel() }
        await model.openLibrary(root, persist: false)
        for _ in 0..<300 where !model.snapshot.sheets.contains(where: { $0.path == path }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard model.snapshot.sheets.contains(where: { $0.path == path }) else {
            throw XCTSkip("direct xctest cannot access the file-coordination service")
        }
        do { _ = try LibraryStore(root: root).read(path) }
        catch { throw XCTSkip("direct xctest cannot open a coordinated note") }

        model.openProjectItem(ProjectItem(type: .meeting, title: "Weekly Sync", target: path, subtitle: "",
                                          date: Date(timeIntervalSince1970: 1_000)))

        XCTAssertEqual(model.selectedSheet, path)
        XCTAssertTrue(opened.isEmpty)
    }

    func testBackfillChoosesFiveOldestProjectActivitiesAndDedupesIDs() {
        XCTAssertEqual(GranolaMeetingLink.iphoneMissingSubtitle,
                       "The Mac brings in this meeting's transcript the next time it syncs.")
        let base = Date(timeIntervalSince1970: 1_000_000)
        let projects = (0..<7).map { index in
            MeetingBackfill.ProjectActivity(
                folder: "Projects/P\(index)", modified: base.addingTimeInterval(Double(index)),
                meetingIDs: index == 6 ? ["m0", "m6"] : ["m\(index)"]
            )
        }
        XCTAssertEqual(MeetingBackfill.due(projects, materialized: ["m2"], limit: 5), ["m0", "m1", "m3", "m4", "m5"])
    }

    func testGranolaShareResolverUsesDocumentIDThenTitleAndDateFallback() async throws {
        let wantedDate = try XCTUnwrap(GranolaSync.date("2026-10-12T14:00:00Z"))
        var requested: [String] = []
        let resolver = GranolaMeetingLinkResolver(
            note: { id in
                requested.append(id)
                guard id == "account-id" else { throw GranolaError.http(404) }
                return GranolaNoteDetail(id: id, title: "Partnership concerns and funding",
                    createdAt: "2026-10-12T14:00:00Z", updatedAt: nil,
                    webURL: "https://notes.granola.ai/d/public-id", attendees: [], owner: nil,
                    folderMembership: [.init(id: "work", name: "Work", spaceID: nil)],
                    summaryText: nil, summaryMarkdown: "Funding notes.")
            },
            notes: {
                [
                    GranolaNoteSummary(id: "wrong-day", title: "Partnership concerns and funding",
                                       createdAt: "2026-10-11T14:00:00Z", updatedAt: nil),
                    GranolaNoteSummary(id: "account-id", title: "Partnership concerns and funding",
                                       createdAt: "2026-10-12T14:00:00Z", updatedAt: nil),
                ]
            }, timeZone: utc
        )

        guard case .found(let detail) = await resolver.resolution(address: "https://notes.granola.ai/d/public-id",
            title: "Partnership concerns and funding", date: wantedDate) else {
            return XCTFail("the title and day must resolve")
        }
        XCTAssertEqual(detail.id, "account-id")
        XCTAssertEqual(requested, ["public-id", "account-id"])
    }

    @MainActor
    func testMaterializerRepairsOwnedImportAndReturnsLedgerMetadataOnly() async throws {
        let root = try tempRoot()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Granola/Team"), withIntermediateDirectories: true)
        let store = LibraryStore(root: root)
        let oldPath = "Granola/Team/2026-09-20-weekly-sync.md"
        let oldText = "# Weekly Sync\n\n## Transcript\n\n**Me:** Keep the saved transcript.\n"
        try Data(oldText.utf8).write(to: root.appendingPathComponent(oldPath))
        let date = try XCTUnwrap(GranolaSync.date("2026-09-20T15:05:00Z"))
        let entry = GranolaLedger.Entry(path: oldPath, hash: GranolaLedger.hash(oldText), title: "Weekly Sync", date: date)
        let source = MeetingNoteSource(
            note: { id in
                XCTAssertEqual(id, "meeting-1")
                return GranolaNoteDetail(id: id, title: "Weekly Sync", createdAt: "2026-09-20T15:05:00Z",
                    updatedAt: nil, webURL: "https://notes.granola.ai/d/meeting-1",
                    attendees: [.init(name: "Dana Lee", email: nil)], owner: nil, folderMembership: nil,
                    summaryText: nil, summaryMarkdown: "A Markdown summary.")
            },
            transcript: { _ in [GranolaTranscriptEntry(text: "Raw synthetic words.", speaker: "Me")] }
        )
        let result = try await materializer(
            store: store, source: source, cleaner: TranscriptCleaner(cacheURL: root.appendingPathComponent("support/cache.json"))
        ).run(id: "meeting-1", entry: entry, request: nil, cleanupRequest: { _, _ in "### Topic\n\n**Me:** Clean synthetic words." },
              isCurrent: { true }, progress: { _ in })

        XCTAssertEqual(result.entry.path, oldPath)
        XCTAssertTrue(result.entry.isMeetingNote)
        XCTAssertNil(result.entry.legacyPaths)
        XCTAssertEqual(result.entry.webURL, "https://notes.granola.ai/d/meeting-1")
        let note = try String(contentsOf: root.appendingPathComponent(result.entry.path), encoding: .utf8)
        XCTAssertTrue(note.contains("## Summary\n\nA Markdown summary."))
        XCTAssertTrue(note.contains("**Me:** Keep the saved transcript."))
        XCTAssertFalse(note.contains("### Topic"), "repair never rebuilds the saved transcript")
        XCTAssertFalse(note.contains("meeting-1"), note)
    }

    @MainActor
    func testCleanupFailureKeepsFoldedRawTranscriptForRetry() async throws {
        enum FixtureError: Error { case cleanup }
        let root = try tempRoot()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Granola/Team"), withIntermediateDirectories: true)
        let store = LibraryStore(root: root)
        let date = try XCTUnwrap(GranolaSync.date("2026-09-20T15:05:00Z"))
        let path = "Granola/Team/old.md"
        let entry = GranolaLedger.Entry(path: path, hash: "", title: "Weekly Sync", date: date)
        let source = MeetingNoteSource(
            note: { id in
                GranolaNoteDetail(id: id, title: "Weekly Sync", createdAt: "2026-09-20T15:05:00Z",
                                  updatedAt: nil, webURL: nil, attendees: [], owner: nil,
                                  folderMembership: nil, summaryText: "Summary", summaryMarkdown: nil)
            },
            transcript: { _ in [GranolaTranscriptEntry(text: "Raw synthetic words.", speaker: "Me")] }
        )

        let result = try await materializer(
            store: store, source: source, cleaner: TranscriptCleaner(cacheURL: root.appendingPathComponent("cache.json"))
        ).run(id: "meeting-1", entry: entry, request: nil, cleanupRequest: { _, _ in throw FixtureError.cleanup },
              isCurrent: { true }, progress: { _ in })

        XCTAssertTrue(result.cleanupFailed)
        let note = try String(contentsOf: root.appendingPathComponent(result.entry.path), encoding: .utf8)
        XCTAssertTrue(note.contains("**Full transcript**\n\n> **Full transcript**"), note)
        XCTAssertFalse(note.contains("**Supporting excerpts**"), note)
        XCTAssertTrue(note.contains("> **Me:** Raw synthetic words."), note)
    }

    func testTranscriptNotFoundImportsTheNoteWithItsSavedSummary() async throws {
        let root = try tempRoot()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Granola/Therapy"), withIntermediateDirectories: true)
        let store = LibraryStore(root: root)
        let date = try XCTUnwrap(GranolaSync.date("2026-11-02T15:05:00Z"))
        let entry = GranolaLedger.Entry(path: "Granola/Therapy/pending.md", hash: "", title: "Session", date: date)
        let source = MeetingNoteSource(
            note: { id in
                GranolaNoteDetail(id: id, title: "Session", createdAt: "2026-11-02T15:05:00Z", updatedAt: nil, webURL: nil,
                                  attendees: [], owner: nil, folderMembership: nil, summaryText: nil,
                                  summaryMarkdown: "## Themes\n\nSynthetic saved summary.")
            },
            transcript: { _ in throw GranolaError.http(404) }
        )

        let result = try await materializer(
            store: store, source: source, cleaner: TranscriptCleaner(cacheURL: root.appendingPathComponent("cache.json"))
        ).run(id: "meeting-404", entry: entry, request: nil, isCurrent: { true }, progress: { _ in })

        XCTAssertFalse(result.cleanupFailed)
        XCTAssertEqual(result.entry.path, "Granola/Therapy/2026-11-02 Session.md")
        let note = try String(contentsOf: root.appendingPathComponent(result.entry.path), encoding: .utf8)
        XCTAssertTrue(note.contains("## Summary\n\n## Themes\n\nSynthetic saved summary."), note)
        XCTAssertFalse(note.contains("Full transcript"), note)
    }

    func testOtherTranscriptFailuresNameTheStep() async throws {
        let root = try tempRoot()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Granola/Team"), withIntermediateDirectories: true)
        let store = LibraryStore(root: root)
        let entry = GranolaLedger.Entry(path: "Granola/Team/pending.md", hash: "", title: "Weekly", date: Date())
        let source = MeetingNoteSource(
            note: { id in GranolaNoteDetail(id: id, title: "Weekly", createdAt: nil, updatedAt: nil, webURL: nil, attendees: [],
                                            owner: nil, folderMembership: nil, summaryText: "Summary", summaryMarkdown: nil) },
            transcript: { _ in throw GranolaError.http(502) }
        )
        do {
            _ = try await materializer(store: store, source: source, cleaner: TranscriptCleaner(cacheURL: root.appendingPathComponent("cache.json")))
                .run(id: "meeting-502", entry: entry, request: nil, isCurrent: { true }, progress: { _ in })
            XCTFail("a 502 on the transcript must still fail the import")
        } catch {
            XCTAssertEqual(GranolaController.errorKind(error), "transcript GranolaError.http 502")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Granola/Team/pending.md").path))
    }

    private func summarySource(markdown: String? = " \n", text: String? = nil, therapy: Bool = false) -> MeetingNoteSource {
        MeetingNoteSource(note: { id in
            GranolaNoteDetail(id: id, title: "Session", createdAt: "2026-10-12T15:00:00Z", updatedAt: nil,
                webURL: nil, attendees: [], owner: nil,
                folderMembership: [.init(id: "folder", name: therapy ? "Therapy" : "Team", spaceID: nil)],
                summaryText: text, summaryMarkdown: markdown)
        }, transcript: { _ in [.init(text: "I made time to rest.", speaker: "Me")] })
    }

    @MainActor
    func testMissingGranolaSummaryUsesSharedTherapySummaryEngine() async throws {
        let root = try tempRoot()
        let entry = GranolaLedger.Entry(path: "Sessions/pending.md", hash: "", title: "Session", date: .distantPast)
        var prompts: [String] = []
        let result = try await materializer(store: LibraryStore(root: root), source: summarySource(therapy: true),
            cleaner: TranscriptCleaner(cacheURL: root.appendingPathComponent("cache.json")))
            .run(id: "session", entry: entry, request: { system, _ in
                prompts.append(system)
                return #"{"points":[{"category":"My reflections","text":"I made time to rest.","evidence":[{"chunkID":"source-1","quote":"I made time to rest."}]}]}"#
            }, isCurrent: { true }, progress: { _ in })
        let note = try String(contentsOf: result.writtenURL, encoding: .utf8)
        XCTAssertTrue(prompts.contains { $0.contains("Write every point in the first person") })
        XCTAssertTrue(note.contains("## Summary\n\n**My reflections**"))
        XCTAssertTrue(note.contains("- I made time to rest. [1]"))
        XCTAssertTrue(note.contains("> **Me:** I made time to rest."))
    }

    @MainActor
    func testMissingGeneralSummaryUsesNeutralPerspective() async throws {
        let root = try tempRoot()
        let entry = GranolaLedger.Entry(path: "Meetings/pending.md", hash: "", title: "Session", date: .distantPast)
        var prompts: [String] = []
        let result = try await materializer(store: LibraryStore(root: root), source: summarySource(),
            cleaner: TranscriptCleaner(cacheURL: root.appendingPathComponent("cache.json")))
            .run(id: "session", entry: entry, request: { system, _ in
                prompts.append(system)
                return #"{"points":[{"category":"Key points","text":"The discussion covered making time to rest.","evidence":[{"chunkID":"source-1","quote":"I made time to rest."}]}]}"#
            }, isCurrent: { true }, progress: { _ in })
        XCTAssertTrue(prompts.contains { $0.contains("neutral") && !$0.contains("Write every point in the first person") })
        XCTAssertTrue(try String(contentsOf: result.writtenURL, encoding: .utf8).contains("The discussion covered making time to rest."))
    }

    func testBlankMarkdownFallsBackToSummaryTextAndNoSummaryOmitsSection() async throws {
        let detail = try await summarySource(text: "Saved summary.").note("session")
        let date = try XCTUnwrap(GranolaSync.date("2026-10-12T15:00:00Z"))
        XCTAssertTrue(MeetingNoteDocument.markdown(detail: detail, date: date, cleanedTranscript: nil, rawTranscript: [])
            .contains("## Summary\n\nSaved summary."))
        let empty = try await summarySource().note("session")
        XCTAssertFalse(MeetingNoteDocument.markdown(detail: empty, date: date, cleanedTranscript: nil, rawTranscript: [])
            .contains("## Summary"))
    }

    @MainActor
    func testRepickRepairsOnlyMissingSummaryInPlaceThenDoesNothing() async throws {
        for summary in ["", "## Summary\n\n"] {
            let root = try tempRoot()
            let path = "2026-10-12-session.md"
            let original = "# My session\n\nPersonal introduction.\n\n\(summary)## Transcript\n\n**Me:** My saved transcript.\n"
            try Data(original.utf8).write(to: root.appendingPathComponent(path))
            // An edited import must keep its title, transcript and writing, even when its ledger hash is stale.
            var entry = GranolaLedger.Entry(path: path, hash: "old-import-hash", title: "Session", date: .distantPast, meetingNote: true)
            let runner = materializer(store: LibraryStore(root: root), source: summarySource(text: "Saved summary."),
                cleaner: TranscriptCleaner(cacheURL: root.appendingPathComponent("cache.json")))
            let result = try await runner.run(id: "session", entry: entry, request: nil, isCurrent: { true }, progress: { _ in })
            XCTAssertEqual(result.entry.path, path)
            let repaired = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
            XCTAssertEqual(repaired, original.replacingOccurrences(of: summary + "## Transcript",
                with: "## Summary\n\nSaved summary.\n\n## Transcript"))
            entry = result.entry
            let noFetch = materializer(store: LibraryStore(root: root),
                source: .init(note: { _ in XCTFail("A summarized note must not be fetched again"); throw CancellationError() },
                              transcript: { _ in XCTFail("A summarized note must not fetch a transcript"); return [] }),
                cleaner: TranscriptCleaner(cacheURL: root.appendingPathComponent("cache.json")))
            _ = try await noFetch.run(id: "session", entry: entry, request: nil, isCurrent: { true }, progress: { _ in })
            XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8), repaired)
        }
    }

    @MainActor
    func testLegacySlugImportIsRepairedWithoutRenaming() async throws {
        let root = try tempRoot()
        let path = "2026-10-12-session.md"
        let original = "# Session\n\n## Transcript\n\n**Me:** Keep my transcript.\n"
        try Data(original.utf8).write(to: root.appendingPathComponent(path))
        let entry = GranolaLedger.Entry(path: path, hash: GranolaLedger.hash(original), title: "Session", date: .distantPast)
        let result = try await materializer(store: LibraryStore(root: root), source: summarySource(text: "Saved summary."),
            cleaner: TranscriptCleaner(cacheURL: root.appendingPathComponent("cache.json")))
            .run(id: "session", entry: entry, request: nil, isCurrent: { true }, progress: { _ in })
        XCTAssertEqual(result.entry.path, path)
        XCTAssertTrue(result.entry.isMeetingNote)
        XCTAssertTrue(try String(contentsOf: result.writtenURL, encoding: .utf8).contains("## Summary\n\nSaved summary."))
    }

    @MainActor
    func testNoAIKeepsNewNotesWithoutAnEmptySummaryAndCanRetryLater() async throws {
        let root = try tempRoot()
        let entry = GranolaLedger.Entry(path: "Meetings/pending.md", hash: "", title: "Session", date: .distantPast)
        let runner = materializer(store: LibraryStore(root: root), source: summarySource(),
            cleaner: TranscriptCleaner(cacheURL: root.appendingPathComponent("cache.json")))
        let result = try await runner.run(id: "session", entry: entry, request: nil, isCurrent: { true }, progress: { _ in })
        let original = try String(contentsOf: result.writtenURL, encoding: .utf8)
        XCTAssertFalse(original.contains("## Summary"))
        XCTAssertTrue(original.contains("> **Me:** I made time to rest."))
        XCTAssertTrue(result.summaryFailed)
        XCTAssertEqual(MarkdownText.excerpt(original), "")
        let repeated = try await runner.run(id: "session", entry: result.entry, request: nil, isCurrent: { true }, progress: { _ in })
        XCTAssertFalse(repeated.changed)
        XCTAssertEqual(repeated.entry.path, result.entry.path)
        XCTAssertEqual(try String(contentsOf: result.writtenURL, encoding: .utf8), original)
    }

    @MainActor
    func testRepairCancelsWhenTextChangesDuringSummaryRequest() async throws {
        let root = try tempRoot()
        let path = "session.md"
        let original = "# Session\n\n## Transcript\n\n**Me:** Keep my transcript.\n"
        let edited = original + "\nMy new writing.\n"
        let url = root.appendingPathComponent(path)
        try Data(original.utf8).write(to: url)
        let entry = GranolaLedger.Entry(path: path, hash: GranolaLedger.hash(original), title: "Session",
                                       date: .distantPast, meetingNote: true)
        let runner = materializer(store: LibraryStore(root: root), source: summarySource(),
            cleaner: TranscriptCleaner(cacheURL: root.appendingPathComponent("cache.json")))
        do {
            _ = try await runner.run(id: "session", entry: entry, request: { _, _ in
                try Data(edited.utf8).write(to: url)
                return #"{"points":[{"category":"Key points","text":"The session covered rest.","evidence":[{"chunkID":"source-1","quote":"I made time to rest."}]}]}"#
            }, isCurrent: { true }, progress: { _ in })
            XCTFail("A changed note must cancel repair")
        } catch TranscriptSummaryError.changedSource {}
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), edited)
    }

    func testSummaryRepairPreservesFoldedTranscriptWithoutTranscriptHeading() {
        let raw = "**Full transcript**\n\n> **Full transcript**\n\n> **Me:** Synthetic raw words.\n"
        for heading in ["", "## Summary\n\n"] {
            let note = "# Session\n\n" + heading + raw
            let repaired = MeetingNoteDocument.fillingSummary("Saved summary.", in: note)
            XCTAssertEqual(repaired, "# Session\n\n## Summary\n\nSaved summary.\n\n" + raw)
        }
        for heading in ["Summary", "Summary (Claude)", "Therapy notes (Claude)"] {
            XCTAssertTrue(MeetingNoteDocument.hasSummary("# Session\n\n## \(heading)\n\nI made time to rest."))
        }
    }

    @MainActor
    func testPendingNameCollisionDoesNotRepairAnUnrelatedNote() async throws {
        let root = try tempRoot()
        let path = "Meetings/2026-10-12 Session.md"
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let unrelated = "# My unrelated note\n\n## Summary\n\nMy own summary.\n"
        try Data(unrelated.utf8).write(to: url)
        let entry = GranolaLedger.Entry(path: path, hash: "", title: "Session", date: .distantPast)
        let result = try await materializer(store: LibraryStore(root: root), source: summarySource(text: "Meeting summary."),
            cleaner: TranscriptCleaner(cacheURL: root.appendingPathComponent("cache.json")))
            .run(id: "session", entry: entry, request: nil, isCurrent: { true }, progress: { _ in })
        XCTAssertEqual(result.entry.path, "Meetings/2026-10-12 Session 2.md")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), unrelated)
        XCTAssertTrue(try String(contentsOf: result.writtenURL, encoding: .utf8).contains("Meeting summary."))
    }
}
