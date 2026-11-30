import XCTest

/// The Mac's Insights shared with the iPhone through `<library>/.ecpad/insights.json`.
@MainActor
final class SharedInsightsTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("shared-insights-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var library: URL { root.appendingPathComponent("Library", isDirectory: true) }

    private func written(_ updated: Date = Date(timeIntervalSince1970: 1_791_000_000.25)) -> InsightsState {
        var state = InsightsState(model: "claude-test")
        state.updated = updated
        let quote = InsightQuote(chunkID: "c1", quote: "Walked by the river.", day: "2026-10-04", path: "Journal.md", title: "Journal")
        state.recent = [InsightItem(label: "This week", title: "Walking", body: "You walked more.", quotes: [quote])]
        state.people = [PersonTrend(name: "Maya", mentions: 2, lastDay: "2026-10-04", change: "", quotes: [quote])]
        state.fromClaude = [ClaudeNote(kind: .question, title: "Why the river?", body: "You walk there when deciding.", quote: quote)]
        state.fingerprints = ["recent": "abc"]
        state.passageThemes = ["c1": "Walks"]
        state.writtenDays = ["c1": "2026-10-04"]
        return state
    }

    func testWriteThenReadKeepsOnlyWhatThePageShows() throws {
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let state = written()
        XCTAssertTrue(try SharedInsights.write(state, to: library))
        let url = SharedInsights.url(in: library)
        XCTAssertEqual(url.path, library.appendingPathComponent(".ecpad/insights.json").path)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["schema", "updated", "recent", "themes", "people", "patterns", "fromClaude"],
                       "no index data, fingerprints, model or credentials")
        guard case .available(let shared) = SharedInsights.read(library, requestDownload: { _ in XCTFail("no download") }) else {
            return XCTFail("readable")
        }
        XCTAssertEqual(shared.updated, state.updated, "the date survives exactly")
        XCTAssertEqual(shared.state.recent, state.recent)
        XCTAssertEqual(shared.state.people, state.people)
        XCTAssertEqual(shared.state.fromClaude, state.fromClaude)
        XCTAssertTrue(shared.state.fingerprints.isEmpty)
        XCTAssertFalse(try SharedInsights.write(state, to: library), "an unchanged copy is not written again")
        XCTAssertFalse(try SharedInsights.write(InsightsState(model: "claude-test"), to: library), "nothing written yet: nothing shared")
    }

    // MARK: Personal OS people on the iPhone

    private static let ada = PersonalOSLink(name: "Ada Lovelace", url: "https://personal.example/friends?person=p-ada")

    /// The optional field: copies without it read as before, and a reader without it (an older
    /// build, mirrored here by the schema-1 fields alone) reads a copy that has it.
    func testPersonalOSLinksAreOptionalBothWays() throws {
        var state = written()
        state.people[0].personalOS = Self.ada
        let withLinks = try JSONEncoder().encode(XCTUnwrap(SharedInsights(state)))
        struct OldPerson: Decodable { let name: String; let aliases: [String]; let mentions: Int; let lastDay: String; let change: String; let quotes: [InsightQuote] }
        struct OldCopy: Decodable { let schema: Int; let updated: Date; let people: [OldPerson] }
        XCTAssertEqual(try JSONDecoder().decode(OldCopy.self, from: withLinks).people.map(\.name), ["Maya"], "older readers ignore it")
        XCTAssertEqual(SharedInsights.decode(withLinks)?.people.first?.personalOS, Self.ada)

        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: withLinks) as? [String: Any])
        var people = try XCTUnwrap(json["people"] as? [[String: Any]])
        people[0].removeValue(forKey: "personalOS")
        json["people"] = people
        let without = try JSONSerialization.data(withJSONObject: json)
        let decoded = try XCTUnwrap(SharedInsights.decode(without), "copies from before the field still read")
        XCTAssertNil(decoded.people.first?.personalOS)
        XCTAssertEqual(SharedInsights.currentSchema, 1, "same schema: no reader is cut off")

        XCTAssertEqual(Self.ada.profileURL?.absoluteString, "https://personal.example/friends?person=p-ada")
        XCTAssertNil(PersonalOSLink(name: "A", url: "http://personal.example/friends").profileURL, "HTTPS only")
        XCTAssertNil(PersonalOSLink(name: "A", url: "javascript:alert(1)").profileURL)
        XCTAssertNil(PersonalOSLink(name: "A", url: nil).profileURL)
    }

    /// The Mac adds links when it shares; a same-day copy is rewritten only for new links; an
    /// unread directory (nil) keeps the copy's links; a read, empty directory (unpaired) clears them.
    func testTheMacSharesLinksAndRelinksASameDayCopy() throws {
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let state = written()
        func shared() throws -> SharedInsights {
            guard case .available(let copy) = SharedInsights.read(library, requestDownload: { _ in }) else { throw CocoaError(.fileReadNoSuchFile) }
            return copy
        }
        XCTAssertTrue(try SharedInsights.write(state, to: library, links: nil))
        XCTAssertNil(try shared().people.first?.personalOS)
        XCTAssertTrue(try SharedInsights.write(state, to: library, links: ["Maya": Self.ada]), "same day, new link: rewritten")
        XCTAssertEqual(try shared().people.first?.personalOS, Self.ada)
        XCTAssertFalse(try SharedInsights.write(state, to: library, links: ["Maya": Self.ada]), "unchanged")
        XCTAssertFalse(try SharedInsights.write(state, to: library, links: nil), "directory not read yet: links kept")
        XCTAssertEqual(try shared().people.first?.personalOS, Self.ada)

        var running = state
        running.people.append(PersonTrend(name: "Ben", mentions: 1, lastDay: "2026-10-01", change: "", quotes: []))
        XCTAssertFalse(try SharedInsights.write(running, to: library, links: [:]), "a run in progress never shares partial sections")
        XCTAssertEqual(try shared().people.map(\.name), ["Maya"])

        XCTAssertTrue(try SharedInsights.write(state, to: library, links: [:]), "unpaired: links cleared")
        XCTAssertNil(try shared().people.first?.personalOS)

        var next = state
        next.updated = Date(timeIntervalSince1970: 1_791_100_000)
        XCTAssertTrue(try SharedInsights.write(next, to: library, links: nil), "a new day carries the copy's links by name")
        XCTAssertNil(try shared().people.first?.personalOS)
        XCTAssertTrue(try SharedInsights.write(next, to: library, links: ["Maya": Self.ada]))
        next.updated = Date(timeIntervalSince1970: 1_791_200_000)
        XCTAssertTrue(try SharedInsights.write(next, to: library, links: nil))
        XCTAssertEqual(try shared().people.first?.personalOS, Self.ada)
    }

    /// End to end: the Mac controller asks for links when it shares and relinks once the directory
    /// is read; the iPhone picks up a same-day copy whose links changed.
    func testTheIPhoneGetsLinksTheMacAddsLater() async throws {
        let cache = root.appendingPathComponent("support/insights.json")
        try written().save(cache)
        let mac = InsightsController(readsFromMac: false, readShared: { _ in .missing })
        var links: [String: PersonalOSLink]? = nil
        mac.personalOSLinks = { people in
            XCTAssertEqual(people.map(\.name), ["Maya"])
            return links
        }
        mac.load(cache, model: "claude-test", library: library)
        await mac.finishSharing()

        let phone = InsightsController(readsFromMac: true)
        phone.load(root.appendingPathComponent("phone/insights.json"), model: "claude-test", library: library)
        await phone.refreshFromMac()
        XCTAssertNil(phone.state.people.first?.personalOS)

        links = ["Maya": Self.ada]
        mac.shareLinks()
        await mac.finishSharing()
        await phone.refreshFromMac()
        XCTAssertEqual(phone.state.people.first?.personalOS, Self.ada, "same date, new links: the iPhone updates")
    }

    func testAPlaceholderAsksICloudToDownloadIt() throws {
        let folder = library.appendingPathComponent(".ecpad", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent(".insights.json.icloud"))
        var requested: [URL] = []
        XCTAssertEqual(SharedInsights.read(library, requestDownload: { requested.append($0) }), .downloading)
        XCTAssertEqual(requested.map(\.lastPathComponent), ["insights.json"])
    }

    func testAMissingDamagedOrNewerCopyIsIgnored() throws {
        XCTAssertEqual(SharedInsights.read(library, requestDownload: { _ in }), .missing, "no copy")
        let url = SharedInsights.url(in: library)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)
        XCTAssertEqual(SharedInsights.read(library, requestDownload: { _ in }), .missing, "damaged")
        var shared = try XCTUnwrap(SharedInsights(written()))
        shared.schema = SharedInsights.currentSchema + 1
        try JSONEncoder().encode(shared).write(to: url)
        XCTAssertEqual(SharedInsights.read(library, requestDownload: { _ in }), .missing, "another schema")
    }

    func testTheLibraryScanAndWatcherIgnoreTheSharedCopy() throws {
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try Data("# Note\n".utf8).write(to: library.appendingPathComponent("Note.md"))
        XCTAssertTrue(try SharedInsights.write(written(), to: library))
        let snapshot = try LibraryStore(root: library).scan()
        XCTAssertEqual(snapshot.sheets.map(\.path), ["Note.md"])
        XCTAssertTrue(snapshot.root.groups.isEmpty, "no folder for .ecpad")
        XCTAssertTrue(LibraryWatcher.ignores(SharedInsights.url(in: library)))
        XCTAssertTrue(LibraryWatcher.ignores(library.appendingPathComponent(".ecpad", isDirectory: true)))
    }

    func testTheMacSharesItsCacheWhenTheLibraryLoads() async throws {
        let cache = root.appendingPathComponent("support/insights.json")
        let state = written()
        try state.save(cache)
        let mac = InsightsController(readsFromMac: false, readShared: { _ in XCTFail("the Mac never reads the copy"); return .missing })
        mac.load(cache, model: "claude-test", library: library)
        await mac.finishSharing()
        guard case .available(let shared) = SharedInsights.read(library, requestDownload: { _ in }) else { return XCTFail("shared") }
        XCTAssertEqual(shared.updated, state.updated)
        XCTAssertEqual(InsightsState.load(cache, model: "claude-test").fingerprints, state.fingerprints, "the Mac's cache is untouched")
    }

    func testTheIPhoneShowsTheMacCopyAndKeepsTheLastOneRead() async throws {
        let lastRead = root.appendingPathComponent("phone/insights.json")
        let shared = try XCTUnwrap(SharedInsights(written()))
        final class Box: @unchecked Sendable { var result: SharedInsights.ReadResult = .missing }
        let box = Box()
        let phone = InsightsController(readsFromMac: true, readShared: { _ in box.result })

        phone.load(lastRead, model: "claude-test", library: library)
        await phone.refreshFromMac()
        XCTAssertNil(phone.state.updated, "no copy yet")
        XCTAssertFalse(phone.isDownloadingFromMac)

        box.result = .available(shared)
        await phone.refreshFromMac()
        XCTAssertEqual(phone.state.updated, shared.updated)
        XCTAssertEqual(phone.state.people.map(\.name), ["Maya"])

        box.result = .downloading
        phone.reloadFromMac()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(phone.isDownloadingFromMac)
        XCTAssertEqual(phone.state.updated, shared.updated, "the last copy stays while iCloud downloads")

        box.result = .missing
        let relaunched = InsightsController(readsFromMac: true, readShared: { _ in box.result })
        relaunched.load(lastRead, model: "another-model", library: library)
        XCTAssertEqual(relaunched.state.updated, shared.updated, "the last copy read is shown at once, whatever the model")
        await relaunched.refreshFromMac()
        XCTAssertEqual(relaunched.state.updated, shared.updated, "a library without a copy changes nothing")
    }

    func testTheUpdatedLineNamesTheMac() {
        let date = Date(timeIntervalSince1970: 1_791_000_000)
        let base = "Updated \(date.formatted(date: .abbreviated, time: .shortened))"
        XCTAssertEqual(InsightsPage.updatedLine(updated: date, status: nil, fromMac: false, downloading: false), base)
        XCTAssertEqual(InsightsPage.updatedLine(updated: date, status: nil, fromMac: true, downloading: false), base + " on your Mac")
        XCTAssertEqual(InsightsPage.updatedLine(updated: date, status: nil, fromMac: true, downloading: true), base + " on your Mac · Downloading newer…")
        XCTAssertEqual(InsightsPage.updatedLine(updated: nil, status: nil, fromMac: true, downloading: true), "Not written yet")
        XCTAssertEqual(InsightsPage.updatedLine(updated: date, status: "Writing insights…", fromMac: false, downloading: false), "Writing insights…")
    }
}
