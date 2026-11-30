import XCTest

/// EC Pad's mirror of the Personal OS validators (`PersonalOSRules`) against an independent port of
/// the server (`PersonalOSServerPort`), with the exact server limits; then the sync end to end through
/// a URLProtocol mock that applies the ported rules. Synthetic notes and people only.
@MainActor
final class PersonalOSRulesTests: XCTestCase {
    private let now = Date()
    private let key = "ecpad:" + String(repeating: "a", count: 64)
    private func iso(_ offset: TimeInterval) -> String { NoteActivities.iso(now.addingTimeInterval(offset)) }

    private func activity(key: String? = nil, personIds: [String] = ["p-ada"], occurredAt: String? = nil, kind: String = "dinner",
                          title: String = "Dinner with Ada", notes: String = "“Dinner with Ada”", sourceTitle: String = "Journal",
                          sourceRef: String? = "ecpad://note/Journal.md") -> NoteActivityPayload {
        NoteActivityPayload(externalKey: key ?? self.key, personIds: personIds, occurredAt: occurredAt ?? iso(-86_400), kind: kind,
                            title: title, notes: notes, sourceTitle: sourceTitle, sourceRef: sourceRef)
    }

    /// Both the client mirror and the server port reach `valid`.
    private func assertBoth(_ body: NoteActivitiesBody, valid: Bool, _ name: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let client = PersonalOSRules.problem(body) ?? body.activities.lazy.compactMap { PersonalOSRules.problem($0, now: self.now) }.first
        XCTAssertEqual(client == nil, valid, "client: \(name) (\(client ?? "accepted"))", file: file, line: line)
        var server: String?
        do { _ = try PersonalOSServerPort.activities(PersonalOSActivitiesAPI.encode(body), now: now) }
        catch let refusal as PersonalOSServerPort.Refusal { server = refusal.message }
        XCTAssertEqual(server == nil, valid, "server: \(name) (\(server ?? "accepted"))", file: file, line: line)
    }
    private func assertBoth(_ payload: NoteActivityPayload, valid: Bool, _ name: String, file: StaticString = #filePath, line: UInt = #line) throws {
        try assertBoth(NoteActivitiesBody(activities: [payload], deleted: []), valid: valid, name, file: file, line: line)
    }

    // MARK: JavaScript semantics

    func testUTF16PrefixAndJavaScriptTrim() {
        XCTAssertEqual("👨‍👩‍👧‍👦".count, 1)
        XCTAssertEqual("👨‍👩‍👧‍👦".utf16.count, 11, "JavaScript counts this one character as 11")
        XCTAssertEqual(PersonalOSRules.prefix("ab👨‍👩‍👧‍👦c", utf16: 12), "ab", "never splits a character")
        XCTAssertEqual(PersonalOSRules.prefix("ab👨‍👩‍👧‍👦c", utf16: 13), "ab👨‍👩‍👧‍👦")
        XCTAssertEqual(PersonalOSRules.prefix(String(repeating: "🎉", count: 70), utf16: 120).utf16.count, 120)
        XCTAssertEqual(PersonalOSRules.prefix("short", utf16: 120), "short")
        XCTAssertEqual(PersonalOSRules.jsTrim("\u{3000}\u{FEFF} x \u{2028}\n"), "x")
        XCTAssertTrue(PersonalOSRules.jsBlank(" \u{00A0}\u{2009}\t"))
        XCTAssertFalse(PersonalOSRules.jsBlank("\u{200B}"), "a zero-width space is not whitespace to JavaScript")
        let title = NoteActivities.cleanLine("  Dinner with Ada " + String(repeating: "🎉", count: 120), limit: 120)
        XCTAssertLessThanOrEqual(title.utf16.count, 120)
        XCTAssertTrue(title.hasPrefix("Dinner with Ada 🎉"))
        XCTAssertEqual(PersonalOSServerPort.trim("\u{3000} x\u{FEFF}"), "x")
    }

    // MARK: Activities (ecpad-activities.ts)

    func testActivityTextLimitsInUTF16Units() throws {
        // title: required, ≤ 120 (ecpad-activities.ts:13, :42-43, :98).
        try assertBoth(activity(title: String(repeating: "a", count: 120)), valid: true, "title 120")
        try assertBoth(activity(title: String(repeating: "a", count: 121)), valid: false, "title 121")
        try assertBoth(activity(title: String(repeating: "🎉", count: 60)), valid: true, "60 emoji = 120 units")
        try assertBoth(activity(title: String(repeating: "🎉", count: 60) + "a"), valid: false, "61 characters but 121 units")
        try assertBoth(activity(title: " \u{3000}\t"), valid: false, "blank title")
        try assertBoth(activity(title: "\u{200B}"), valid: true, "zero-width space is not blank to JavaScript")
        // notes: optional, ≤ 600 (:14, :49, :99).
        try assertBoth(activity(notes: String(repeating: "😀", count: 300)), valid: true, "notes 600 units")
        try assertBoth(activity(notes: String(repeating: "😀", count: 300) + "a"), valid: false, "notes 601 units")
        try assertBoth(activity(notes: ""), valid: true, "empty notes are null")
        // sourceTitle: optional, ≤ 200 (:15, :100).
        try assertBoth(activity(sourceTitle: String(repeating: "é", count: 200)), valid: true, "sourceTitle 200")
        try assertBoth(activity(sourceTitle: String(repeating: "🌟", count: 100) + "x"), valid: false, "sourceTitle 201 units")
        // sourceRef: optional, ≤ 1000, "ecpad://note/" (:16, :91-92).
        let ref = "ecpad://note/" + String(repeating: "a", count: 1000 - 13)
        try assertBoth(activity(sourceRef: ref), valid: true, "sourceRef 1000")
        try assertBoth(activity(sourceRef: ref + "a"), valid: false, "sourceRef 1001")
        try assertBoth(activity(sourceRef: "https://example.com/note"), valid: false, "sourceRef prefix")
        try assertBoth(activity(sourceRef: "  ecpad://note/x"), valid: true, "the prefix is checked after trim")
        try assertBoth(activity(sourceRef: nil), valid: true, "no sourceRef")
        try assertBoth(activity(sourceRef: ""), valid: true, "an empty sourceRef is null")
    }

    func testActivityPeopleKindAndKey() throws {
        // personIds: 1 to 20, each required and ≤ 200, unique after trim (:11, :86-89).
        try assertBoth(activity(personIds: []), valid: false, "no people")
        try assertBoth(activity(personIds: (0..<20).map { "p-\($0)" }), valid: true, "20 people")
        try assertBoth(activity(personIds: (0..<21).map { "p-\($0)" }), valid: false, "21 people")
        try assertBoth(activity(personIds: ["p-ada", "p-ada"]), valid: false, "duplicate person")
        try assertBoth(activity(personIds: ["p-ada", " p-ada"]), valid: false, "duplicate after trim")
        try assertBoth(activity(personIds: [String(repeating: "p", count: 200)]), valid: true, "id 200")
        try assertBoth(activity(personIds: [String(repeating: "p", count: 201)]), valid: false, "id 201")
        try assertBoth(activity(personIds: [" "]), valid: false, "blank id")
        // kind (:17, :90).
        for kind in PersonalOSRules.kinds { try assertBoth(activity(kind: kind), valid: true, kind) }
        try assertBoth(activity(kind: "party"), valid: false, "unknown kind")
        // externalKey: ecpad: + 64 lowercase hex (:20, :52-55).
        try assertBoth(activity(key: "ecpad:" + String(repeating: "a", count: 63)), valid: false, "63 hex")
        try assertBoth(activity(key: "ecpad:" + String(repeating: "A", count: 64)), valid: false, "uppercase hex")
        try assertBoth(activity(key: "other:" + String(repeating: "a", count: 64)), valid: false, "prefix")
        XCTAssertTrue(PersonalOSRules.validKey(NoteActivities.externalKey(path: "J.md", section: "2026-10-04#1", personIds: ["p"], chunk: "0.0")))
    }

    func testActivityDatesAreStrictISOWithinFiveYearsAndADay() throws {
        // ISO-8601 UTC, no rollover (:21, :56-63); ≤ now + 24 h, ≥ now − 5 × 365.25 days (:23, :64).
        try assertBoth(activity(occurredAt: iso(-3600)), valid: true, "an hour ago")
        try assertBoth(activity(occurredAt: String(iso(-3600).dropLast()) + ".123Z"), valid: true, "milliseconds")
        try assertBoth(activity(occurredAt: String(iso(-3600).dropLast()) + ".1234Z"), valid: false, "four fraction digits")
        try assertBoth(activity(occurredAt: String(iso(-3600).dropLast())), valid: false, "no Z")
        try assertBoth(activity(occurredAt: String(iso(-3600).dropLast()) + "+00:00"), valid: false, "an offset")
        try assertBoth(activity(occurredAt: String(iso(-3600).prefix(10))), valid: false, "a bare day")
        let year = Calendar(identifier: .gregorian).component(.year, from: now)
        try assertBoth(activity(occurredAt: "\(year)-02-31T12:00:00Z"), valid: false, "February 31 rolls over")
        try assertBoth(activity(occurredAt: iso(23 * 3600)), valid: true, "23 hours ahead")
        try assertBoth(activity(occurredAt: iso(25 * 3600)), valid: false, "25 hours ahead")
        try assertBoth(activity(occurredAt: iso(-PersonalOSRules.fiveYears + 86_400)), valid: true, "five years less a day")
        try assertBoth(activity(occurredAt: iso(-PersonalOSRules.fiveYears - 86_400)), valid: false, "five years and a day")
        try assertBoth(activity(occurredAt: iso(-5 * 366 * 86_400 + 86_400)), valid: false, "5 × 366 days (the old client bound) is too old")
        XCTAssertNotNil(PersonalOSRules.problem(activity(occurredAt: iso(-PersonalOSRules.fiveYears + 3600)), now: now, slack: PersonalOSRules.clockSlack),
                        "sending allows for the server's later clock")
    }

    func testRequestLevelRules() throws {
        let many = (0..<101).map { activity(key: "ecpad:" + GranolaLedger.hash("\($0)")) }
        try assertBoth(NoteActivitiesBody(activities: Array(many.prefix(100)), deleted: []), valid: true, "100 activities (:8-10, :77)")
        try assertBoth(NoteActivitiesBody(activities: many, deleted: []), valid: false, "101 activities")
        let deletes = (0..<501).map { "ecpad:" + GranolaLedger.hash("d\($0)") }
        try assertBoth(NoteActivitiesBody(activities: [], deleted: Array(deletes.prefix(500))), valid: true, "500 deletes (:79)")
        try assertBoth(NoteActivitiesBody(activities: [], deleted: deletes), valid: false, "501 deletes")
        try assertBoth(NoteActivitiesBody(activities: [], deleted: []), valid: false, "nothing to save (:81)")
        try assertBoth(NoteActivitiesBody(activities: [], deleted: ["ecpad:nope"]), valid: false, "invalid deleted key (:104)")
        try assertBoth(NoteActivitiesBody(activities: [activity()], deleted: [key]), valid: false, "a key in both lists (:105-106)")
        try assertBoth(NoteActivitiesBody(activities: [activity(), activity()], deleted: []), valid: false, "a key twice")
        // Each activity valid; together over 160,000 bytes (route.ts:27, readJSON).
        let heavy = (0..<100).map {
            activity(key: "ecpad:" + GranolaLedger.hash("h\($0)"), notes: String(repeating: "😀", count: 300),
                     sourceTitle: String(repeating: "\"", count: 200), sourceRef: "ecpad://note/" + String(repeating: "%", count: 987))
        }
        try assertBoth(NoteActivitiesBody(activities: heavy, deleted: []), valid: false, "over 160,000 bytes")
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: PersonalOSActivitiesAPI.encode(activity())) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["externalKey", "personIds", "occurredAt", "kind", "title", "notes", "sourceTitle", "sourceRef"], "no unknown fields (:85)")
        XCTAssertNil((try JSONSerialization.jsonObject(with: PersonalOSActivitiesAPI.encode(activity(sourceRef: nil))) as? [String: Any])?["sourceRef"])
    }

    // MARK: Call Sheet (capture.ts)

    private func record(personId: String = "p-ada", identityKey: String = String(repeating: "a", count: 64), epoch: String = "epoch-1",
                        capturedAt: String? = nil, coverageStart: String? = nil, lastContactAt: String?? = .none,
                        messages: [CallSheetRecord.Message]? = nil) -> CallSheetRecord {
        let messages = messages ?? [.init(guid: key, sentAt: iso(-86_400), fromMe: true, text: "Dinner with Ada.")]
        let last: String? = switch lastContactAt { case .none: messages.map(\.sentAt).max(); case .some(let value): value }
        return .person(personId: personId, identityKey: identityKey, sourceEpoch: epoch, capturedAt: capturedAt ?? iso(0),
                       coverageStart: coverageStart ?? iso(-90 * 86_400), lastContactAt: last, messages: messages)
    }
    private func message(_ guid: String = "g", _ offset: TimeInterval = -86_400, _ text: String = "t") -> CallSheetRecord.Message {
        .init(guid: guid, sentAt: iso(offset), fromMe: true, text: text)
    }
    private func assertBoth(_ record: CallSheetRecord, valid: Bool, _ name: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let client = PersonalOSRules.problem(record, now: now)
        XCTAssertEqual(client == nil, valid, "client: \(name) (\(client ?? "accepted"))", file: file, line: line)
        var server: String?
        do { try PersonalOSServerPort.callSheet(PersonalOSActivitiesAPI.encode(record), now: now) }
        catch let refusal as PersonalOSServerPort.Refusal { server = refusal.message }
        XCTAssertEqual(server == nil, valid, "server: \(name) (\(server ?? "accepted"))", file: file, line: line)
    }

    func testCallSheetRecordLimits() throws {
        try assertBoth(record(), valid: true, "one message")
        // capturedAt within 2 days back and 5 minutes ahead (capture.ts:45-57, :66).
        try assertBoth(record(capturedAt: iso(-3 * 86_400), coverageStart: iso(-80 * 86_400), messages: [message("g", -4 * 86_400)]), valid: false, "captured 3 days ago")
        try assertBoth(record(capturedAt: iso(600)), valid: false, "captured 10 minutes ahead")
        // sourceEpoch ≤ 100 (:67); personId ≤ 200 (:104); identityKey 64 hex (:105-107).
        try assertBoth(record(epoch: String(repeating: "e", count: 100)), valid: true, "epoch 100")
        try assertBoth(record(epoch: String(repeating: "e", count: 101)), valid: false, "epoch 101")
        try assertBoth(record(personId: String(repeating: "p", count: 201)), valid: false, "personId 201")
        try assertBoth(record(personId: " "), valid: false, "blank personId")
        try assertBoth(record(identityKey: String(repeating: "A", count: 64)), valid: false, "uppercase identity key")
        // ≤ 200 messages (:119-120), each guid ≤ 300 and text ≤ 20,000, ≤ 20,000 in all (:153-162).
        try assertBoth(record(messages: (0..<200).map { message("g\($0)") }), valid: true, "200 messages")
        try assertBoth(record(messages: (0..<201).map { message("g\($0)") }), valid: false, "201 messages")
        try assertBoth(record(messages: [message(String(repeating: "g", count: 300))]), valid: true, "guid 300")
        try assertBoth(record(messages: [message(String(repeating: "g", count: 301))]), valid: false, "guid 301")
        try assertBoth(record(messages: [message("g", -86_400, String(repeating: "😀", count: 10_000))]), valid: true, "text 20,000 units")
        try assertBoth(record(messages: [message("g", -86_400, String(repeating: "😀", count: 10_000) + "a")]), valid: false, "text 20,001 units")
        try assertBoth(record(messages: [message("a", -86_400, String(repeating: "😀", count: 5_000)), message("b", -86_400, String(repeating: "😀", count: 5_001))]),
                       valid: false, "20,002 units in all")
        try assertBoth(record(messages: [message("g", -86_400, " \n")]), valid: false, "blank text")
        try assertBoth(record(messages: [message("g"), message("g", -2 * 86_400)]), valid: false, "duplicate guid (:159)")
        // coverageStart ≤ 370 days back and ≤ capturedAt (:129-131).
        try assertBoth(record(coverageStart: iso(-369 * 86_400)), valid: true, "coverage 369 days")
        try assertBoth(record(coverageStart: iso(-371 * 86_400)), valid: false, "coverage 371 days")
        try assertBoth(record(capturedAt: iso(-3600), coverageStart: iso(-60), messages: []), valid: false, "coverage after capture")
        // lastContactAt within coverage and ≤ capturedAt (:132-139); agrees with the message count (:163).
        try assertBoth(record(lastContactAt: .some(iso(-100 * 86_400))), valid: false, "last contact before coverage")
        try assertBoth(record(capturedAt: iso(-7200), lastContactAt: .some(iso(-60)), messages: [message("g", -3 * 86_400)]), valid: false, "last contact after capture")
        try assertBoth(record(lastContactAt: .some(nil), messages: []), valid: true, "no contact, no messages")
        try assertBoth(record(lastContactAt: .some(iso(-3600)), messages: []), valid: false, "contact without messages")
        // Each sentAt ≤ 90 days back, within [coverageStart, lastContactAt] (:145-151).
        try assertBoth(record(coverageStart: iso(-100 * 86_400), messages: [message("g", -91 * 86_400)]), valid: false, "message 91 days old")
        try assertBoth(record(coverageStart: iso(-100 * 86_400), messages: [message("g", -89 * 86_400)]), valid: true, "message 89 days old")
        try assertBoth(record(lastContactAt: .some(iso(-2 * 86_400)), messages: [message("g", -86_400)]), valid: false, "message after last contact")
        XCTAssertNotNil(PersonalOSRules.problem(record(messages: [message("g", -90 * 86_400 + 3600)]), now: now, slack: PersonalOSRules.clockSlack),
                        "sending allows for the server's later clock")
        // Health (:68-88).
        try assertBoth(.health(status: "ready", sourceEpoch: "epoch-1", capturedAt: iso(0)), valid: true, "health")
        try assertBoth(.health(status: "done", sourceEpoch: "epoch-1", capturedAt: iso(0)), valid: false, "health status")
    }

    func testServerErrorIsOneShortLine() {
        XCTAssertEqual(PersonalOSCaptureClient.serverError(Data(#"{"error":"Each externalKey may appear only once"}"#.utf8)), "Each externalKey may appear only once")
        XCTAssertEqual(PersonalOSCaptureClient.serverError(Data(#"{"error":"a\nb"}"#.utf8)), "a b")
        XCTAssertEqual(PersonalOSCaptureClient.serverError(Data(("{\"error\":\"" + String(repeating: "x", count: 300) + "\"}").utf8)).count, 120)
        XCTAssertEqual(PersonalOSCaptureClient.serverError(Data("<html>".utf8)), "no message")
    }

    // MARK: End to end through the ported server

    private var stateURL: URL!
    private let library = URL(fileURLWithPath: "/tmp/ec-activities-rules-library")
    nonisolated(unsafe) private static var stored: Set<String> = []
    /// Call Sheet records accepted since the last `route` (person ids, or "health").
    nonisolated(unsafe) private static var evidence: [String] = []
    /// What the model stub answers for a passage; default: Ada, Bo and Ghost dinners.
    private var model: (String) -> [(personId: String, title: String, quote: String)] = { passage in
        [("p-ada", "Dinner with Ada", "Dinner with Ada"), ("p-bo", "Lunch with Bo", "Lunch with Bo"), ("p-ghost", "Dinner with Ghost", "Dinner with Ghost")]
            .filter { passage.contains($0.2) }
    }

    override func setUp() {
        stateURL = FileManager.default.temporaryDirectory.appendingPathComponent("ec-rules-\(UUID().uuidString)/state.json")
        Self.stored = []; Self.evidence = []
    }
    override func tearDown() { try? FileManager.default.removeItem(at: stateURL.deletingLastPathComponent()) }

    nonisolated private static let directoryJSON = """
        {"sources":{"ecpad":true},"sourceEpochs":{"ecpad":"epoch-1"},"people":[
          {"id":"p-ada","name":"Ada Lovelace","identityKey":"\(String(repeating: "a", count: 64))"},
          {"id":"p-bo","name":"Bo Synthetic","identityKey":"\(String(repeating: "b", count: 64))"}]}
        """

    /// People include "p-ghost", whom the server does not own (route.ts:28-32: a 400 for the whole batch).
    /// The server's clock runs an hour ahead of EC Pad's.
    private func route(activities status: Int? = nil, evidence: Bool = false, refuse person: String? = nil) {
        Self.evidence = []
        MockGranolaProtocol.reset { request in
            let ahead = Date().addingTimeInterval(3600)
            switch (request.url?.path, request.httpMethod) {
            case ("/api/capture/people/context", "GET"):
                return .init(json: #"{"people":[{"id":"p-ada","name":"Ada Lovelace"},{"id":"p-bo","name":"Bo Synthetic"},{"id":"p-ghost","name":"Ghost Person"}]}"#)
            case ("/api/capture/call-sheet", "GET"):
                return .init(json: evidence ? Self.directoryJSON : #"{"sources":{"ecpad":false},"people":[]}"#)
            case ("/api/capture/activities", "POST"):
                if let status { return .init(status: status, json: #"{"error":"unauthorized"}"#) }
                do {
                    let (keys, deleted) = try PersonalOSServerPort.activities(Self.data(request), now: ahead, owned: ["p-ada", "p-bo"])
                    Self.stored.formUnion(keys); Self.stored.subtract(deleted)
                    return .init(json: #"{"upserted":\#(keys.count),"deleted":\#(deleted.count)}"#)
                } catch let refusal as PersonalOSServerPort.Refusal { return PersonalOSServerPort.reply(refusal) }
                catch { return .init(status: 500, json: "{}") }
            case ("/api/capture/call-sheet", "POST"):
                do {
                    let data = Self.data(request)
                    let type = try PersonalOSServerPort.callSheet(data, now: ahead)
                    let body = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
                    let id = body["personId"] as? String ?? type
                    if id == person { return .init(status: 400, json: #"{"error":"Invalid text field"}"#) }
                    Self.evidence.append(id)
                    return .init(json: #"{"ok":true,"extracted":false}"#)
                } catch let refusal as PersonalOSServerPort.Refusal { return PersonalOSServerPort.reply(refusal) }
                catch { return .init(status: 500, json: "{}") }
            default:
                return .init(status: 500, json: "{}")
            }
        }
    }

    nonisolated private static func data(_ request: URLRequest) -> Data {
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
        return data
    }
    private var activityPosts: [URLRequest] {
        MockGranolaProtocol.requests.filter { $0.httpMethod == "POST" && $0.url?.path == "/api/capture/activities" }
    }

    private func client() throws -> PersonalOSCaptureClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGranolaProtocol.self]
        return try PersonalOSCaptureClient(origin: "https://personal.example", configuration: config)
    }

    private func controller() -> PersonalOSActivitiesController {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGranolaProtocol.self]
        let controller = PersonalOSActivitiesController(location: { [stateURL] _ in stateURL! },
            client: { try PersonalOSCaptureClient(origin: $0, configuration: config) },
            readToken: { "synthetic-token" }, debounce: .seconds(3600), interval: .seconds(3600))
        controller.origin = { "https://personal.example" }
        let stub: AIStructuredRequest = { [weak self] _, input, _ in
            let passage = input.components(separatedBy: "<passage>\n").last ?? ""
            let items = (self?.model(passage) ?? []).map { item -> String in
                let object: [String: Any] = ["personIds": [item.personId], "kind": "dinner", "title": item.title, "date": "", "quote": item.quote]
                return String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
            }
            return #"{"activities":[\#(items.joined(separator: ","))],"unknownNames":[]}"#
        }
        controller.request = { stub }
        return controller
    }

    private func run(_ controller: PersonalOSActivitiesController, journal: String, title: String = "Journal") async throws {
        let sheet = SheetMeta(path: "Journal.md", title: title, excerpt: "", mtime: Date(), group: "", content: journal)
        controller.update(snapshot: LibrarySnapshot(root: LibrarySnapshot.empty.root, sheets: [sheet], trash: []), library: library, unlocked: true)
        let before = controller.finishedRuns
        controller.syncNow()
        for _ in 0..<3000 where controller.finishedRuns == before { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(controller.finishedRuns, before + 1, "the run finished")
    }
    private func day(_ daysAgo: Int) -> String { NoteActivities.dayString(Date().addingTimeInterval(-Double(daysAgo) * 86_400)) }

    func testEmojiHeavyTitleAndNotesRefusedBeforeTheFixAndAcceptedAfter() async throws {
        let family = "👨‍👩‍👧‍👦"
        let quote = "Dinner with Ada " + String(repeating: family, count: 184)
        XCTAssertEqual(quote.count, 200, "within the 200 characters Claude is asked for")
        let longTitle = "Dinner with Ada " + String(repeating: "🎉", count: 120)
        let noteTitle = String(repeating: "🌟", count: 150)

        // Before: titles and notes were cut to a number of characters (Swift `count`).
        route()
        let old = NoteActivityPayload(externalKey: key, personIds: ["p-ada"], occurredAt: iso(-3600), kind: "dinner",
                                      title: String(longTitle.prefix(120)), notes: String(("“" + quote + "”").prefix(600)),
                                      sourceTitle: String(noteTitle.prefix(200)), sourceRef: "ecpad://note/Journal.md")
        do {
            _ = try await client().activities(NoteActivitiesBody(activities: [old], deleted: []), token: "synthetic-token")
            XCTFail("the server refuses a title of 120 characters but \(old.title.utf16.count) units")
        } catch PersonalOSCaptureError.status(let code) { XCTAssertEqual(code, 400) }
        XCTAssertGreaterThan(old.notes.utf16.count, 600)

        // After: the same note syncs.
        route()
        model = { passage in passage.contains(quote) ? [("p-ada", longTitle, quote)] : [] }
        let controller = controller()
        try await run(controller, journal: "## \(day(0))\n\(quote).\n", title: noteTitle)
        XCTAssertEqual(controller.status, "Up to date.")
        XCTAssertEqual(Self.stored.count, 1)
        let body = try XCTUnwrap(activityPosts.last.map(Self.data))
        let sent = try XCTUnwrap(((try JSONSerialization.jsonObject(with: body) as? [String: Any])?["activities"] as? [[String: Any]])?.first)
        let title = try XCTUnwrap(sent["title"] as? String), notes = try XCTUnwrap(sent["notes"] as? String)
        XCTAssertLessThanOrEqual(title.utf16.count, 120)
        XCTAssertTrue(title.hasPrefix("Dinner with Ada 🎉"))
        XCTAssertLessThanOrEqual(notes.utf16.count, 600)
        XCTAssertTrue(notes.hasPrefix("“Dinner with Ada " + family) && notes.hasSuffix(family + "”"), "cut between characters, quotes kept")
        XCTAssertLessThanOrEqual((sent["sourceTitle"] as? String ?? "").utf16.count, 200)
    }

    func testOneRefusedActivityAmongAHundredIsSkippedAndTheRunContinues() async throws {
        route()
        // 100 day sections: 99 dinners with Ada, one with a person Personal OS does not have.
        let journal = (0..<100).map { "## \(day($0))\nDinner with \($0 == 37 ? "Ghost" : "Ada").\n" }.joined()
        let controller = controller()
        try await run(controller, journal: journal)
        XCTAssertEqual(controller.status, "Up to date.", "a refused activity does not stop the run")
        XCTAssertEqual(Self.stored.count, 99, "every other activity landed")
        let rejected = controller.state.notes.values.flatMap(\.passages.values).flatMap { $0.rejected ?? [] }
        XCTAssertEqual(rejected.count, 1)
        let ghost = try XCTUnwrap(controller.state.notes["Journal.md"]?.passages["Journal.md|\(day(37))"])
        XCTAssertEqual(ghost.rejected, ghost.activities.map(\.key), "exactly the Ghost dinner")
        XCTAssertFalse(Self.stored.contains(ghost.activities[0].key))
        XCTAssertEqual(controller.state.activitiesSent, 99)
        XCTAssertTrue(controller.state.notes.values.allSatisfy { $0.passages.values.allSatisfy(\.synced) })
        XCTAssertLessThanOrEqual(activityPosts.count, 1 + 1 + 2 * 7, "the probe, the batch, then halves down to the one refused")

        // Remembered: the next run sends nothing.
        route()
        try await run(controller, journal: journal)
        XCTAssertTrue(activityPosts.isEmpty)

        // Until the passage changes: then it is read and tried again.
        route()
        try await run(controller, journal: journal.replacingOccurrences(of: "Dinner with Ghost.", with: "Dinner with Ghost and Ada."))
        XCTAssertEqual(controller.state.notes["Journal.md"]?.passages["Journal.md|\(day(37))"]?.rejected?.count, 1, "refused again, remembered again")
        XCTAssertEqual(controller.status, "Up to date.")
    }

    func testTheCaptureTokenStillStopsTheRun() async throws {
        route(activities: 401)
        let controller = controller()
        try await run(controller, journal: "## \(day(0))\nDinner with Ada.\n")
        XCTAssertEqual(controller.status, PersonalOSCaptureError.token.localizedDescription)
        XCTAssertEqual(activityPosts.count, 1, "the probe, then nothing")
        XCTAssertFalse(controller.state.notes.values.contains { $0.passages.values.contains(where: \.synced) })
    }

    func testRepeatedDaySectionsGetTheirOwnKeys() async throws {
        route()
        let controller = controller()
        try await run(controller, journal: "## \(day(1))\nDinner with Ada.\n## \(day(1))\nDinner with Ada.\n")
        let passages = try XCTUnwrap(controller.state.notes["Journal.md"]?.passages)
        XCTAssertEqual(passages.count, 2)
        XCTAssertEqual(Set(passages.values.flatMap(\.activities).map(\.key)).count, 2, "two sections of one day never share a key")
        XCTAssertEqual(Self.stored.count, 2)
        XCTAssertTrue(controller.state.notes.values.flatMap(\.passages.values).allSatisfy { ($0.rejected ?? []).isEmpty })
    }

    func testSharedKeysFromBeforeTheFixAreReadAgain() async throws {
        // A checkpoint written before keys carried `#n`: both sections hold the same key.
        let journal = "## \(day(1))\nDinner with Ada.\n## \(day(1))\nDinner with Ada.\n"
        let passages = NoteActivities.passages(of: "Journal.md", title: "Journal", text: journal)
        let shared = NoteActivities.externalKey(path: "Journal.md", section: day(1), personIds: ["p-ada"], chunk: "0.0")
        var state = NoteActivitiesState()
        for passage in passages {
            let location = (passage.text as NSString).range(of: "Dinner with Ada").location
            state.record(passage, activities: [FoundActivity(key: shared, personIds: ["p-ada"], kind: "dinner", title: "Dinner",
                                                             day: day(1), quoteLocation: location, quoteLength: 15)])
        }
        state.notes["Journal.md"]?.hash = GranolaLedger.hash(journal)
        try state.save(stateURL)

        route()
        var reads = 0
        model = { passage in reads += 1; return passage.contains("Dinner with Ada") ? [("p-ada", "Dinner", "Dinner with Ada")] : [] }
        let controller = controller()
        try await run(controller, journal: journal)
        XCTAssertEqual(reads, 1, "only the second section is read again")
        let keys = controller.state.notes["Journal.md"]?.passages.values.flatMap(\.activities).map(\.key) ?? []
        XCTAssertEqual(Set(keys).count, 2)
        XCTAssertEqual(Self.stored, Set(keys), "both sent; the shared key, still held by the first section, is never deleted")
        XCTAssertTrue(controller.state.pendingDeletes.isEmpty)
    }

    func testCallSheetRecordsStayWithinServerLimits() async throws {
        route(evidence: true, refuse: "p-bo")
        // 25 days with Ada, each section far over 2,000 units of emoji; one day 90 days back; Bo once.
        let filler = String(repeating: "🌟 ", count: 800)
        var journal = (0..<25).map { "## \(day($0))\n\(filler)\nDinner with Ada.\n\(filler)\n" }.joined()
        journal += "## \(day(90))\nDinner with Ada.\n## \(day(2))\nLunch with Bo.\n"
        let controller = controller()
        try await run(controller, journal: journal)
        XCTAssertEqual(controller.status, "Up to date.")
        XCTAssertEqual(Self.evidence, ["p-ada", "health"], "Ada passes every ported rule; Bo is refused and skipped; health follows")
        let ada = try XCTUnwrap(MockGranolaProtocol.requests.first { $0.url?.path == "/api/capture/call-sheet" && $0.httpMethod == "POST" }.map(Self.data))
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: ada) as? [String: Any])
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        let units = messages.map { ($0["text"] as? String ?? "").utf16.count }
        XCTAssertTrue(units.allSatisfy { $0 <= 2_000 })
        XCTAssertLessThanOrEqual(units.reduce(0, +), 20_000)
        XCTAssertLessThanOrEqual(messages.count, 20)
        XCTAssertFalse(messages.contains { ($0["sentAt"] as? String ?? "").hasPrefix(day(90)) }, "too close to the 90-day edge for the server's clock")
        XCTAssertEqual(controller.state.evidence["p-bo"]?.refused, true)

        // Bo stays skipped until his evidence changes; Ada is fresh.
        route(evidence: true, refuse: "p-bo")
        try await run(controller, journal: journal)
        XCTAssertTrue(Self.evidence.isEmpty)
    }
}
