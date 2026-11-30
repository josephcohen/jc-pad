import XCTest

/// The Mac's log showed five `HTTP 400 on notes/uuid(36)` lines on every Granola pass: the
/// meeting backfill picked the same five ledger ids Granola's API can't serve, forever, and the
/// meetings behind them were never reached. Synthetic meetings only; the client is the mock
/// protocol, which fails the test's expectations if an unservable id is ever asked for.
@MainActor
final class MeetingBackfillUnservableTests: XCTestCase {
    /// Six ledger ids in the old 36-character form (Get Note answers 400 for them).
    private let dead = (0..<6).map { String(format: "7f3c2a1b-9d8e-4f00-aa11-%012d", $0) }
    private let live = ["not_live0000000001", "not_live0000000002"]

    // MARK: MeetingBackfill.due (pure)

    func testUnservableIDsAreSkippedAndTakeNoneOfTheFivePlaces() {
        let base = Date(timeIntervalSince1970: 1_000_000)
        let projects = [
            MeetingBackfill.ProjectActivity(folder: "Projects/Old", modified: base, meetingIDs: dead),
            MeetingBackfill.ProjectActivity(folder: "Projects/New", modified: base.addingTimeInterval(1), meetingIDs: live),
        ]
        XCTAssertEqual(MeetingBackfill.due(projects, materialized: [], limit: 5), Array(dead.prefix(5)),
                       "without a predicate the dead ids fill every place (the bug)")
        XCTAssertEqual(MeetingBackfill.due(projects, materialized: [], limit: 5, isDue: GranolaNoteID.isWellFormed), live)
        XCTAssertEqual(MeetingBackfill.due(projects, materialized: [], limit: 1, isDue: GranolaNoteID.isWellFormed), [live[0]],
                       "a refused id does not count toward the limit")
        XCTAssertEqual(MeetingBackfill.due(projects, materialized: [live[0]], limit: 5, isDue: GranolaNoteID.isWellFormed), [live[1]])
    }

    // MARK: The app's paths

    @MainActor
    private struct Library {
        let root: URL
        let model: AppModel
        let granola: GranolaController
        func path(_ id: String) -> String { granola.ledger.entries[id]!.path }
    }

    /// A library with a project `Old` (older `project.md`) listing the six dead meetings and a
    /// project `New` listing `newIDs`, all pending in this device's ledger (never made into notes).
    /// `legacy` ids get a note on disk, the way an older folder sync left it (imported: hashed);
    /// those also in `summarized` already have a `## Summary`, i.e. are complete meeting notes.
    private func library(newIDs: [String], legacy: [String] = [], summarized: Set<String> = [],
                         failing: Set<String> = []) async throws -> Library {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-backfill-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let support = root.appendingPathComponent("support")
        var ledger = GranolaLedger()
        let date = try XCTUnwrap(GranolaSync.date("2026-10-12T14:00:00Z"))
        for (index, id) in (dead + newIDs + legacy).enumerated() {
            let path = "Meetings/2026-10-12 Meeting \(index).md"
            let isLegacy = legacy.contains(id)
            if isLegacy {
                let url = root.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let body = summarized.contains(id) ? "## Summary\n\nAn earlier summary.\n" : "Old synced words.\n"
                try Data("# Meeting \(index)\n\n\(body)".utf8).write(to: url)
            }
            ledger.entries[id] = .init(path: path, hash: isLegacy ? "synced" : "", title: "Meeting \(index)", date: date)
        }
        try ledger.save(to: support.appendingPathComponent("granola.json"))
        for (name, ids, age) in [("Old", dead + legacy, 2_000.0), ("New", newIDs, 1_000.0)] {
            let folder = root.appendingPathComponent("Projects/\(name)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let projectPath = "Projects/\(name)/project.md"
            var text = ProjectFile.initial(name: name)
            for id in ids {
                text = ProjectFile.adding(title: ledger.entries[id]!.title, target: ledger.entries[id]!.path,
                                          section: .conversations, to: text, path: projectPath)
            }
            let url = root.appendingPathComponent(projectPath)
            try Data(text.utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
        }
        MockGranolaProtocol.reset { request in
            let path = request.url!.path
            for id in newIDs + legacy where path.hasPrefix("/v1/notes/" + id) {
                if failing.contains(id) { return .init(status: 500, json: #"{"message":"synthetic failure"}"#) }
                if path.hasSuffix("/transcript") {
                    return .init(json: #"{"transcript":[{"text":"Raw synthetic words.","speaker":"Me"}]}"#)
                }
                return .init(json: #"{"id":"\#(id)","title":"Synthetic \#(id.suffix(2))","created_at":"2026-10-12T14:00:00Z","summary_markdown":"Synthetic summary."}"#)
            }
            // As Granola does for an id outside the spec's shape.
            return .init(status: 400, json: #"{"message":"Invalid path parameters"}"#)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGranolaProtocol.self]
        let api = GranolaClient(apiKey: "test-key", session: URLSession(configuration: config))
        let granola = GranolaController(clientProvider: { api }, ledgerURL: support.appendingPathComponent("granola.json"))
        let model = meetingAppModel(support: support, granola: granola)
        await model.openLibrary(root, persist: false)
        for _ in 0..<300 where model.project("Projects/Old") == nil || model.project("Projects/New") == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNotNil(model.project("Projects/New"))
        granola.refreshKeyState()
        XCTAssertTrue(granola.hasKey)
        return Library(root: root, model: model, granola: granola)
    }

    private func requested(_ id: String) -> Int { MockGranolaProtocol.paths.filter { $0.contains(id) }.count }
    private var deadRequests: Int { dead.reduce(0) { $0 + requested($1) } }

    func testBackfillReachesServableMeetingsBehindUnservableOnesAndNeverAsksForThem() async throws {
        let lib = try await library(newIDs: live)

        await lib.model.importPendingMeetings()

        XCTAssertEqual(deadRequests, 0, "no Get Note or transcript request for an unservable id")
        for id in live {
            XCTAssertEqual(lib.granola.ledger.entries[id]?.isMeetingNote, true, "the servable meeting behind them is reached")
            XCTAssertEqual(MockGranolaProtocol.paths.filter { $0 == "/v1/notes/" + id }.count, 1)
        }
        for id in dead {
            XCTAssertEqual(lib.granola.meetingStatus(for: lib.path(id)), GranolaNoteID.unservableStatus)
            XCTAssertEqual(lib.granola.ledger.entries[id]?.isMeetingNote, false, "the entry is left as it was")
        }

        let before = MockGranolaProtocol.paths.count
        await lib.model.importPendingMeetings()
        XCTAssertEqual(MockGranolaProtocol.paths.count, before, "the next pass asks Granola nothing")
    }

    func testTryAgainThePickerAndOpeningAskNothingForAnUnservableMeeting() async throws {
        let legacyID = "0b5e2c1d-1111-4222-8333-444455556666"
        let lib = try await library(newIDs: [], legacy: [legacyID])

        // What the status line's Try Again, the picker's add and a project's + run.
        guard case .failed = await lib.model.materializeMeeting(id: dead[0], addTo: nil, openWhenReady: true) else {
            return XCTFail("an unservable meeting can't be made")
        }
        let status = try XCTUnwrap(lib.granola.meetingStatus(for: lib.path(dead[0])))
        XCTAssertEqual(status, GranolaNoteID.unservableStatus)
        XCTAssertFalse(status.contains("Try Again"), "trying again can never work")

        // The picker: a listed meeting with such an id, not in the ledger.
        lib.model.showGranolaPicker = true
        XCTAssertNil(lib.model.pickGranolaMeeting(id: "9a9a9a9a-0000-4000-8000-000000000001"))
        XCTAssertEqual(lib.model.errorMessage, "Granola can't send this older meeting.")
        let nothing = await lib.granola.meetingEntry(forNoteID: "9a9a9a9a-0000-4000-8000-000000000001")
        XCTAssertNil(nothing)

        // A project's old synced note: it opens as it is at once; the import behind it (no
        // request) then finds no summary and says why it stays that way.
        let path = lib.path(legacyID)
        for _ in 0..<300 where !lib.model.snapshot.sheets.contains(where: { $0.path == path }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        lib.model.openProjectItem(ProjectItem(type: .meeting, title: "Meeting 6", target: path, subtitle: "",
                                              date: lib.granola.ledger.entries[legacyID]?.date))
        XCTAssertEqual(lib.model.selectedSheet, path)
        for _ in 0..<300 where lib.granola.meetingStatus(for: path) != GranolaNoteID.unservableStatus {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(lib.granola.meetingStatus(for: path), GranolaNoteID.unservableStatus)
        XCTAssertEqual(try String(contentsOf: lib.root.appendingPathComponent(path), encoding: .utf8),
                       "# Meeting 6\n\nOld synced words.\n", "the note is never changed")

        XCTAssertEqual(MockGranolaProtocol.paths, [], "no request at all")
    }

    func testACompleteOldNoteIsAdoptedWithoutARequestOrAStatus() async throws {
        let complete = "0b5e2c1d-1111-4222-8333-444455556666"
        let lib = try await library(newIDs: [], legacy: [complete], summarized: [complete])
        let path = lib.path(complete)
        let before = try String(contentsOf: lib.root.appendingPathComponent(path), encoding: .utf8)

        await lib.model.importPendingMeetings()

        XCTAssertEqual(lib.granola.ledger.entries[complete]?.isMeetingNote, true, "adopted as a meeting note")
        XCTAssertNil(lib.granola.meetingStatus(for: path), "a complete note says nothing")
        XCTAssertEqual(try String(contentsOf: lib.root.appendingPathComponent(path), encoding: .utf8), before)
        XCTAssertEqual(MockGranolaProtocol.paths, [], "no request at all")
    }

    func testAnIncompleteOldNoteGetsTheStatusOnceAndIsNotRunAgainThisLaunch() async throws {
        let incomplete = "0b5e2c1d-1111-4222-8333-444455556666"
        let lib = try await library(newIDs: live, legacy: [incomplete])
        let path = lib.path(incomplete)

        await lib.model.importPendingMeetings()
        XCTAssertEqual(lib.granola.meetingStatus(for: path), GranolaNoteID.unservableStatus)
        XCTAssertEqual(lib.granola.ledger.entries[incomplete]?.isMeetingNote, false)
        XCTAssertEqual(requested(incomplete), 0)
        for id in live { XCTAssertEqual(lib.granola.ledger.entries[id]?.isMeetingNote, true, "same pass") }
        XCTAssertFalse(lib.granola.claimUnservableBackfill(incomplete), "already run in this launch")

        // Statuses cleared: a pass that ran it again would set the status again.
        lib.granola.cancelMeetingWork()
        let requests = MockGranolaProtocol.paths.count
        await lib.model.importPendingMeetings()
        XCTAssertNil(lib.granola.meetingStatus(for: path), "not run again in this launch")
        XCTAssertEqual(MockGranolaProtocol.paths.count, requests)
    }

    func testAFailedServableMeetingWaitsForTheNextLaunchButTryAgainRunsAtOnce() async throws {
        let failing = live[0]
        let lib = try await library(newIDs: live, failing: [failing])

        await lib.model.importPendingMeetings()
        XCTAssertEqual(requested(failing), 1)
        XCTAssertEqual(lib.granola.meetingStatus(for: lib.path(failing)), "Couldn't prepare the meeting · Try Again")
        XCTAssertEqual(lib.granola.ledger.entries[live[1]]?.isMeetingNote, true)
        XCTAssertFalse(lib.granola.isMeetingBackfillDue(failing))

        await lib.model.importPendingMeetings()
        XCTAssertEqual(requested(failing), 1, "the backfill leaves it alone for the rest of the launch")

        // Try Again (`retryMeetingNote`) calls this directly: it still asks at once.
        _ = await lib.model.materializeMeeting(id: failing, addTo: nil, openWhenReady: false)
        XCTAssertEqual(requested(failing), 2)
        XCTAssertEqual(deadRequests, 0)
    }
}
