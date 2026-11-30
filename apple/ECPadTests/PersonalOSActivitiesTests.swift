import SwiftUI
import XCTest

/// Synthetic notes, people and Personal OS replies (URLProtocol mock); no network, no Keychain.
@MainActor
final class PersonalOSActivitiesTests: XCTestCase {
    private var stateURL: URL!
    private let library = URL(fileURLWithPath: "/tmp/ec-activities-library")
    private var aiInputs: [String] = []
    private let today = NoteActivities.dayString(Date())
    private let yesterday = NoteActivities.dayString(Date().addingTimeInterval(-86_400))

    override func setUp() {
        stateURL = FileManager.default.temporaryDirectory.appendingPathComponent("ec-activities-\(UUID().uuidString)/state.json")
        aiInputs = []
    }
    override func tearDown() { try? FileManager.default.removeItem(at: stateURL.deletingLastPathComponent()) }

    nonisolated private static let peopleJSON = """
        {"people":[{"id":"p-ada","name":"Ada Lovelace","phone":"(415) 555-0100","email":null,"contextAt":null},
                   {"id":"p-bo","name":"Bo Synthetic","phone":null,"email":null,"contextAt":null}]}
        """
    nonisolated private static let directoryJSON = """
        {"sources":{"imessage":true,"whatsapp":false,"ecpad":false},"sourceEpochs":{"imessage":"i","whatsapp":"w","ecpad":"epoch-1"},"people":[
          {"id":"p-ada","name":"Ada Lovelace","phone":"(415) 555-0100","email":null,"identityKey":"\(String(repeating: "a", count: 64))"},
          {"id":"p-bo","name":"Bo Synthetic","phone":null,"email":null,"identityKey":"\(String(repeating: "b", count: 64))"}],
         "blockedHandles":[]}
        """
    nonisolated private static let evidenceDirectoryJSON = directoryJSON.replacingOccurrences(of: #""ecpad":false"#, with: #""ecpad":true"#)

    private func controller(token: String? = "synthetic-token", hasAI: Bool = true) -> PersonalOSActivitiesController {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGranolaProtocol.self]
        let controller = PersonalOSActivitiesController(location: { [stateURL] _ in stateURL! },
            client: { try PersonalOSCaptureClient(origin: $0, configuration: config) },
            readToken: { token }, debounce: .seconds(3600), interval: .seconds(3600))
        controller.origin = { "https://personal.example" }
        let stub: AIStructuredRequest = { [weak self] _, input, _ in self?.reply(to: input) ?? "" }
        controller.request = hasAI ? { stub } : { nil }
        return controller
    }

    /// The model stub: one activity per "with Ada" sentence it sees; a new name when one appears.
    private func reply(to input: String) -> String {
        aiInputs.append(input)
        let passage = input.components(separatedBy: "<passage>\n").last ?? ""
        var items: [String] = []
        for quote in ["Dinner with Ada", "Lunch with Ada"] where passage.contains(quote) {
            items.append(#"{"personIds":["p-ada"],"kind":"dinner","title":"Meal with Ada","date":"","quote":"\#(quote)"}"#)
        }
        let names = passage.contains("Carla Example") ? #"["Carla Example"]"# : "[]"
        return #"{"activities":[\#(items.joined(separator: ","))],"unknownNames":\#(names)}"#
    }

    private func sheet(_ path: String, _ text: String) -> SheetMeta {
        SheetMeta(path: path, title: (path as NSString).deletingPathExtension, excerpt: "", mtime: Date(), group: "", content: text)
    }
    private func snapshot(journal: String) -> LibrarySnapshot {
        LibrarySnapshot(root: LibrarySnapshot.empty.root, sheets: [
            sheet("Journal.md", journal),
            sheet("Granola/Standup.md", "Dinner with Ada at GRANOLA-ONLY."),
        ], trash: [sheet(".trash/Old.md", "Dinner with Ada TRASH-ONLY.")])
    }

    private func route(directory: String = directoryJSON, activities: Int = 200) {
        MockGranolaProtocol.reset { request in
            switch (request.url?.path, request.httpMethod) {
            case ("/api/capture/people/context", "GET"): .init(json: Self.peopleJSON)
            case ("/api/capture/call-sheet", "GET"): .init(json: directory)
            case ("/api/capture/call-sheet", "POST"): .init(json: #"{"ok":true,"extracted":true}"#)
            case ("/api/capture/smart/auto", "POST"):
                .init(json: Self.body(request)["text"] as? String == "New person: Carla Example" ? #"{"ok":true,"type":"person"}"# : #"{"ok":true,"type":"note"}"#)
            case ("/api/capture/activities", "POST"): .init(status: activities, json: activities == 200 ? #"{"upserted":0,"deleted":0}"# : #"{"error":"not found"}"#)
            default: .init(status: 500, json: "{}")
            }
        }
    }

    private static func body(_ request: URLRequest) -> [String: Any] {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
    private var posts: [(path: String, body: [String: Any])] {
        MockGranolaProtocol.requests.filter { $0.httpMethod == "POST" }.map { ($0.url?.path ?? "", Self.body($0)) }
    }

    private func run(_ controller: PersonalOSActivitiesController) async throws {
        let before = controller.finishedRuns
        controller.syncNow()
        for _ in 0..<1000 where controller.finishedRuns == before { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(controller.finishedRuns, before + 1, "the run finished")
    }

    /// A note Claude wrote is never read for activities; once it is the owner's, it is.
    func testClaudeWrittenNotesAreNotRead() async throws {
        route()
        let controller = controller()
        let journal = snapshot(journal: "## \(today)\nDinner with Ada.\n")
        controller.update(snapshot: journal, library: library, unlocked: true, excluded: ["Journal.md"])
        try await run(controller)
        XCTAssertTrue(aiInputs.isEmpty, "Claude's note is not read")
        XCTAssertNotEqual(PersonalOSActivitiesController.fingerprint(journal, excluded: ["Journal.md"]),
                          PersonalOSActivitiesController.fingerprint(journal), "flipping the flag is a change")
        controller.update(snapshot: journal, library: library, unlocked: true)
        try await run(controller)
        XCTAssertEqual(aiInputs.count, 1, "the owner's note is read")
    }

    func testNoRequestWhenUnpairedOrLocked() async throws {
        route()
        let unpaired = controller(token: nil)
        unpaired.update(snapshot: snapshot(journal: "## \(today)\nDinner with Ada.\n"), library: library, unlocked: true)
        try await run(unpaired)
        XCTAssertTrue(MockGranolaProtocol.requests.isEmpty)
        XCTAssertEqual(unpaired.status, "Save a capture token to add activities from your notes.")

        let locked = controller()
        locked.update(snapshot: snapshot(journal: "## \(today)\nDinner with Ada.\n"), library: library, unlocked: false)
        locked.syncNow()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(MockGranolaProtocol.requests.isEmpty)
        XCTAssertTrue(aiInputs.isEmpty)
        XCTAssertEqual(locked.status, "Waiting for EC Pad to unlock")
    }

    func testSyncsActivitiesThenDeletesWhatAnEditRemoved() async throws {
        route()
        let controller = controller()
        controller.update(snapshot: snapshot(journal: "# Journal\n## \(today)\nDinner with Ada.\n## \(yesterday)\nRead a book.\n"), library: library, unlocked: true)
        try await run(controller)
        XCTAssertEqual(controller.status, "Up to date.")
        XCTAssertEqual(aiInputs.count, 2, "two day sections; the Granola note and Trash are never read")
        XCTAssertFalse(aiInputs.contains { $0.contains("GRANOLA-ONLY") || $0.contains("TRASH-ONLY") })
        XCTAssertEqual(MockGranolaProtocol.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic-token")
        let first = posts.filter { $0.path == "/api/capture/activities" }
        XCTAssertEqual(first.count, 2, "an empty probe, then the upsert")
        XCTAssertNil(first[0].body["activities"], "the probe deletes a key no activity has")
        XCTAssertEqual(first[0].body["deleted"] as? [String], [PersonalOSActivitiesAPI.probeKey])
        XCTAssertNil(first[1].body["deleted"], "empty lists are left out")
        let activity = try XCTUnwrap((first[1].body["activities"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(activity.keys), ["externalKey", "personIds", "occurredAt", "kind", "title", "notes", "sourceTitle", "sourceRef"])
        XCTAssertEqual(activity["personIds"] as? [String], ["p-ada"])
        XCTAssertEqual(activity["kind"] as? String, "dinner")
        XCTAssertEqual(activity["notes"] as? String, "“Dinner with Ada”")
        XCTAssertEqual(activity["sourceTitle"] as? String, "Journal")
        XCTAssertEqual(activity["sourceRef"] as? String, "ecpad://note/Journal.md")
        XCTAssertNotNil(ISO8601DateFormatter().date(from: activity["occurredAt"] as? String ?? ""), "ISO-8601 with Z")
        let key = try XCTUnwrap(activity["externalKey"] as? String)
        XCTAssertTrue(key.hasPrefix("ecpad:"))
        XCTAssertEqual(controller.state.activitiesSent, 1)
        XCTAssertEqual(controller.state.notesRead, 1)
        XCTAssertFalse(posts.contains { $0.path == "/api/capture/call-sheet" }, "no Call Sheet evidence until Personal OS turns on the ecpad source")
        XCTAssertEqual(controller.callSheetHint, "Turn on EC Pad notes in Personal OS Call Sheet settings to add note topics.")

        // Edit: the dinner becomes a lunch. Only the edited day is read again.
        aiInputs = []
        route()
        controller.update(snapshot: snapshot(journal: "# Journal\n## \(today)\nLunch with Ada.\n## \(yesterday)\nRead a book.\n"), library: library, unlocked: true)
        try await run(controller)
        XCTAssertEqual(aiInputs.count, 1)
        let second = posts.filter { $0.path == "/api/capture/activities" }.last
        XCTAssertNil(second?.body["deleted"])
        let lunch = (second?.body["activities"] as? [[String: Any]])?.first
        XCTAssertEqual(lunch?["notes"] as? String, "“Lunch with Ada”")
        XCTAssertEqual(lunch?["externalKey"] as? String, key, "same person, day and part: the activity is replaced in place")

        // Edit: the meal is gone. Its key is deleted.
        aiInputs = []
        route()
        controller.update(snapshot: snapshot(journal: "# Journal\n## \(today)\nStayed in.\n## \(yesterday)\nRead a book.\n"), library: library, unlocked: true)
        try await run(controller)
        let third = posts.filter { $0.path == "/api/capture/activities" }.last
        XCTAssertEqual(third?.body["deleted"] as? [String], [key])
        XCTAssertNil(third?.body["activities"])
        XCTAssertTrue(controller.state.pendingDeletes.isEmpty)
        XCTAssertEqual(controller.state.activitiesSent, 0)

        // Nothing changed: no Claude request, no activities request.
        aiInputs = []
        route()
        try await run(controller)
        XCTAssertTrue(aiInputs.isEmpty)
        XCTAssertEqual(MockGranolaProtocol.paths, ["/api/capture/people/context", "/api/capture/call-sheet"])
    }

    func testUnsupportedPersonalOSBacksOffWithoutReadingNotes() async throws {
        route(activities: 404)
        let controller = controller()
        controller.update(snapshot: snapshot(journal: "## \(today)\nDinner with Ada.\n"), library: library, unlocked: true)
        try await run(controller)
        XCTAssertEqual(controller.status, "Personal OS needs an update for activities.")
        XCTAssertTrue(aiInputs.isEmpty, "inert: no Claude requests while nothing can receive them")
        let until = try XCTUnwrap(controller.state.unsupportedUntil)
        XCTAssertEqual(until.timeIntervalSinceNow, 6 * 3600, accuracy: 60)

        route()
        try await run(controller)
        XCTAssertEqual(MockGranolaProtocol.paths, ["/api/capture/people/context", "/api/capture/call-sheet"], "within the back-off, activities are not tried again")
        XCTAssertEqual(controller.status, "Personal OS needs an update for activities.")
    }

    func testCallSheetEvidenceRunsWhileActivitiesAreUnsupported() async throws {
        route(directory: Self.evidenceDirectoryJSON, activities: 404)
        let controller = controller()
        controller.update(snapshot: snapshot(journal: "## \(today)\nDinner with Ada.\n"), library: library, unlocked: true)
        try await run(controller)
        XCTAssertEqual(aiInputs.count, 1)
        let records = posts.filter { $0.path == "/api/capture/call-sheet" }.map(\.body)
        XCTAssertEqual(records.count, 2, "Ada (Bo has no note evidence), then health")
        XCTAssertNil(controller.callSheetHint)
        let ada = try XCTUnwrap(records.first { $0["personId"] as? String == "p-ada" })
        XCTAssertEqual(ada["type"] as? String, "person")
        XCTAssertEqual(ada["source"] as? String, "ecpad")
        XCTAssertEqual(ada["sourceEpoch"] as? String, "epoch-1")
        XCTAssertEqual(ada["handles"] as? [String], [], "notes carry no handles")
        XCTAssertEqual(ada["identityKey"] as? String, String(repeating: "a", count: 64))
        XCTAssertEqual(ada["messageCount"] as? Int, 1)
        XCTAssertNil(ada["extract"])
        let message = try XCTUnwrap((ada["messages"] as? [[String: Any]])?.first)
        XCTAssertEqual(message["fromMe"] as? Bool, true)
        XCTAssertEqual(message["text"] as? String, "## \(today)\nDinner with Ada.\n")
        XCTAssertEqual(message["sentAt"] as? String, ada["lastContactAt"] as? String)
        XCTAssertTrue((message["guid"] as? String ?? "").hasPrefix("ecpad:"))
        XCTAssertEqual(records.last?["type"] as? String, "health")
        XCTAssertEqual(records.last?["status"] as? String, "ready")

        // Unchanged evidence is not sent again the same day.
        route(directory: Self.evidenceDirectoryJSON, activities: 404)
        try await run(controller)
        XCTAssertFalse(posts.contains { $0.path == "/api/capture/call-sheet" })
    }

    /// Runs that keep failing the same way wait twice as long each time, up to two hours, and a
    /// run that finishes, a different failure or new capture settings start the wait over
    /// (2026-11-14: "activities run stopped" every ~16 minutes all night).
    func testRepeatedIdenticalFailuresBackOffUpToTwoHours() async throws {
        MockGranolaProtocol.reset { _ in .init(status: 500, json: "{}") }
        let controller = PersonalOSActivitiesController(location: { [stateURL] _ in stateURL! },
            client: { origin in
                let config = URLSessionConfiguration.ephemeral
                config.protocolClasses = [MockGranolaProtocol.self]
                return try PersonalOSCaptureClient(origin: origin, configuration: config)
            },
            readToken: { "synthetic-token" }, debounce: .seconds(3600), interval: .seconds(15 * 60))
        controller.origin = { "https://personal.example" }
        controller.update(snapshot: snapshot(journal: "## \(today)\nDinner with Ada.\n"), library: library, unlocked: true)
        var waits: [Int] = []
        for _ in 0..<5 {
            try await run(controller)
            waits.append(Int((controller.nextRunDelay ?? .zero).timeInterval / 60))
        }
        XCTAssertEqual(waits, [15, 30, 60, 120, 120], "doubling on the same failure, capped at two hours")
        controller.cancel()

        // An edit keeps the back-off; new capture settings start it over.
        controller.update(snapshot: snapshot(journal: "## \(today)\nDinner with Ada.\n"), library: library, unlocked: true)
        try await run(controller)
        XCTAssertEqual(controller.nextRunDelay, .seconds(2 * 3600))
        controller.update(snapshot: snapshot(journal: "## \(today)\nDinner with Ada, edited.\n"), library: library, unlocked: true)
        XCTAssertEqual(controller.nextRunDelay, .seconds(2 * 3600), "an edit does not bring a failing run forward")
        controller.settingsChanged()
        XCTAssertEqual(controller.nextRunDelay, .seconds(3600), "new settings: a run after the debounce")
        try await run(controller)
        XCTAssertEqual(controller.nextRunDelay, .seconds(15 * 60), "the wait starts over")

        // A run that finishes clears it.
        route()
        try await run(controller)
        try await run(controller)
        XCTAssertEqual(controller.nextRunDelay, .seconds(15 * 60))
        controller.cancel()
    }

    func testPauseStopsRuns() async throws {
        route()
        let controller = controller()
        controller.update(snapshot: snapshot(journal: "## \(today)\nDinner with Ada.\n"), library: library, unlocked: true)
        controller.setPaused(true)
        XCTAssertEqual(controller.status, "Paused on this Mac")
        controller.syncNow()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(MockGranolaProtocol.requests.isEmpty)
        XCTAssertTrue(try NoteActivitiesState.load(stateURL).paused, "remembered for this library")
    }

    func testReviewListAddsAndDismissesNewPeople() async throws {
        route()
        let controller = controller()
        controller.update(snapshot: snapshot(journal: "## \(today)\nDinner with Ada and Carla Example.\n## \(yesterday)\nWalk with Dee Sample, Carla Example.\n"),
                          library: library, unlocked: true)
        try await run(controller)
        XCTAssertEqual(controller.state.review.map(\.name), ["Carla Example"])
        XCTAssertEqual(controller.state.review.first?.passages.count, 2, "both days that named her")
        XCTAssertEqual(controller.state.review.first?.path, "Journal.md")

        route()
        let carla = try XCTUnwrap(controller.state.review.first)
        controller.add(carla)
        for _ in 0..<300 where controller.adding != nil { try await Task.sleep(for: .milliseconds(10)) }
        let capture = try XCTUnwrap(posts.first { $0.path == "/api/capture/smart/auto" })
        XCTAssertEqual(capture.body["text"] as? String, "New person: Carla Example")
        XCTAssertTrue(controller.state.review.isEmpty)
        XCTAssertTrue(controller.state.dismissed.contains("carla example"))
        XCTAssertEqual(controller.state.notes["Journal.md"]?.hash, "", "the note is read again on the next run")
        XCTAssertEqual(controller.status, "Added Carla Example. Notes that mention them are read again on the next run.")

        // Rereading never lists an added (or dismissed) name again.
        aiInputs = []
        route()
        try await run(controller)
        XCTAssertEqual(aiInputs.count, 2)
        XCTAssertTrue(controller.state.review.isEmpty)
    }

    func testReviewAddFiledAsSomethingElseKeepsTheName() async throws {
        route()
        let controller = controller()
        controller.update(snapshot: snapshot(journal: "## \(today)\nMet Carla Example.\n"), library: library, unlocked: true)
        try await run(controller)
        var item = try XCTUnwrap(controller.state.review.first)
        item.name = "Carla Other"
        controller.add(item)
        for _ in 0..<300 where controller.adding != nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(controller.status, "Personal OS filed it as note; add the person there.")
        XCTAssertEqual(controller.state.review.count, 1)

        controller.dismiss(try XCTUnwrap(controller.state.review.first))
        XCTAssertTrue(controller.state.review.isEmpty)
        XCTAssertTrue(try NoteActivitiesState.load(stateURL).dismissed.contains("carla example"), "remembered")
        controller.update(snapshot: snapshot(journal: "## \(today)\nMet Carla Example again.\n"), library: library, unlocked: true)
        route()
        try await run(controller)
        XCTAssertTrue(controller.state.review.isEmpty, "a dismissed name stays dismissed")
    }

    /// Settings › Personal OS with counts, status and two people to add. PNGs:
    /// `settings-personal-os-activities-<light|dark>.png`.
    func testActivitiesSettingsSnapshot() throws {
        var state = NoteActivitiesState()
        let passage = NotePassage(id: "Journal.md|2026-10-04", path: "Journal.md", title: "Journal", day: "2026-10-04", text: "Dinner with Ada.")
        state.record(passage, activities: [FoundActivity(key: "ecpad:" + String(repeating: "1", count: 64), personIds: ["p-ada"], kind: "dinner",
                                                         title: "Dinner", day: "2026-10-04", quoteLocation: 0, quoteLength: 6)])
        state.notes["Journal.md"]?.passages[passage.id]?.synced = true
        state.review = [.init(name: "Carla Example", path: "Journal.md"), .init(name: "Dee Sample", path: "Personal/Trip Notes.md")]
        state.lastRun = NoteActivities.date(ofDay: "2026-10-05")!.addingTimeInterval(9 * 3600 + 41 * 60)
        try state.save(stateURL)
        let controller = controller()
        controller.update(snapshot: .empty, library: library, unlocked: false)
        let model = AppModel(lock: AppLock(enabled: false), personalOSActivities: controller)
        let view = Form { PersonalOSActivitiesSection(reviewExpanded: true) }
            .formStyle(.grouped).environment(model).environment(\.theme, .standard).environment(\.solidGlass, true)
            .font(Theme.standard.ui(Theme.standard.uiSize)).scrollContentBackground(.hidden).background(Theme.standard.mainBg.color)
            .fixedSize(horizontal: false, vertical: true).frame(width: Theme.standard.settingsWidth)
        let size = NSHostingView(rootView: view).fittingSize
        for dark in [false, true] {
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
            window.appearance = appearance
            window.contentView = host
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            var data: Data?
            appearance.performAsCurrentDrawingAppearance {
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
                host.cacheDisplay(in: host.bounds, to: rep)
                data = rep.representation(using: .png, properties: [:])
            }
            window.close()
            _ = try EditorSnapshotTests.write(XCTUnwrap(data), name: "settings-personal-os-activities-\(dark ? "dark" : "light")")
        }
    }
}
