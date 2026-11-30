import XCTest

/// Granola links added to a project ("notes.granola.ai/t/<uuid>") are brought in by the one
/// meeting-import path every device runs. Synthetic meetings only; the client is the mock protocol.
@MainActor
final class ProjectMeetingImportTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private let link = "https://notes.granola.ai/t/12cfe30c-0000-4000-8000-00000000abcd"

    private func tempRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-project-meeting-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func detail(_ id: String, webURL: String?, title: String = "Partnership sync",
                        created: String = "2026-10-12T14:00:00Z") -> GranolaNoteDetail {
        GranolaNoteDetail(id: id, title: title, createdAt: created, updatedAt: nil, webURL: webURL,
                          attendees: [], owner: nil, folderMembership: [.init(id: "work", name: "Work", spaceID: nil)],
                          summaryText: nil, summaryMarkdown: "Synthetic summary.")
    }

    // MARK: Resolver

    func testShareLinkIsMatchedByTheWebAddressInTheNewestNotesDetails() async throws {
        var requested: [String] = []
        let resolver = GranolaMeetingLinkResolver(
            note: { id in
                requested.append(id)
                switch id {
                case "newer": return self.detail(id, webURL: "https://notes.granola.ai/d/someone-else")
                case "linked": return self.detail(id, webURL: self.link)
                default: throw GranolaError.http(404)   // the link's own id is not an API note id
                }
            },
            notes: {
                [GranolaNoteSummary(id: "linked", title: "Partnership sync", createdAt: "2026-10-12T14:00:00Z"),
                 GranolaNoteSummary(id: "newer", title: "Other", createdAt: "2026-10-13T09:00:00Z")]
            }, timeZone: utc)

        // The title "Add › Link…" first writes is the address itself: no title match is possible.
        guard case .found(let found) = await resolver.resolution(address: link, title: ProjectLinks.webTitle(link), date: nil) else {
            return XCTFail("the share address must resolve")
        }
        XCTAssertEqual(found.id, "linked")
        XCTAssertEqual(requested, ["12cfe30c-0000-4000-8000-00000000abcd", "newer", "linked"], "newest first")
    }

    func testListedWebAddressMatchesWithoutScanningDetails() async throws {
        var requested: [String] = []
        let resolver = GranolaMeetingLinkResolver(
            note: { id in
                requested.append(id)
                guard id == "linked" else { throw GranolaError.http(404) }
                return self.detail(id, webURL: self.link)
            },
            notes: {
                [GranolaNoteSummary(id: "newer", title: "Other", createdAt: "2026-10-13T09:00:00Z",
                                    webURL: "https://notes.granola.ai/t/another"),
                 GranolaNoteSummary(id: "linked", title: "Partnership sync", createdAt: "2026-10-12T14:00:00Z", webURL: self.link)]
            })

        guard case .found(let found) = await resolver.resolution(address: link, title: "", date: nil) else {
            return XCTFail("the listed share address must resolve")
        }
        XCTAssertEqual(found.id, "linked")
        XCTAssertEqual(requested, ["12cfe30c-0000-4000-8000-00000000abcd", "linked"])
    }

    func testResolutionPassReusesCandidateDetailsAndShareIDsAcrossLinks() async throws {
        var requested: [String] = []
        var listings = 0
        let resolver = GranolaMeetingLinkResolver(note: { id in
            requested.append(id)
            guard id == "candidate" else { throw GranolaError.http(404) }
            return self.detail(id, webURL: self.link)
        }, notes: {
            listings += 1
            return [GranolaNoteSummary(id: "candidate", title: "Meeting", createdAt: "2026-10-12T14:00:00Z")]
        })
        for id in ["missing-1", "missing-2"] {
            guard case .notFound(let checked) = await resolver.resolution(
                address: "https://notes.granola.ai/d/" + id, title: "", date: nil) else {
                return XCTFail("an unresolved link stays a definite miss")
            }
            XCTAssertEqual(checked, 1)
        }
        guard case .found(let found) = await resolver.resolution(address: link, title: "", date: nil) else {
            return XCTFail("a discovered share id must resolve")
        }
        XCTAssertEqual(found.id, "candidate")
        XCTAssertEqual(listings, 1)
        XCTAssertEqual(requested.filter { $0 == "candidate" }.count, 1)
    }

    func testMissAndUnreachableGranolaAreToldApart() async throws {
        let miss = GranolaMeetingLinkResolver(
            note: { id in
                guard id == "a" else { throw GranolaError.http(404) }
                return self.detail(id, webURL: "https://notes.granola.ai/d/a")
            },
            notes: { [GranolaNoteSummary(id: "a", title: "A", createdAt: "2026-10-12T14:00:00Z")] })
        guard case .notFound(let checked) = await miss.resolution(address: link, title: "", date: nil) else {
            return XCTFail("every route was tried")
        }
        XCTAssertEqual(checked, 1)

        let offline = GranolaMeetingLinkResolver(note: { _ in throw URLError(.notConnectedToInternet) }, notes: { [] })
        guard case .unavailable(let kind) = await offline.resolution(address: link, title: "", date: nil) else {
            return XCTFail("a network failure is not a miss")
        }
        XCTAssertEqual(kind, "NSURLErrorDomain -1009")
    }

    func testLinkGivesUpAfterThreeMissesUntilTryAgain() {
        var attempts = MeetingLinkAttempts()
        let start = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertTrue(attempts.isDue(link, now: start))
        attempts.record(link, missed: true, now: start)
        XCTAssertFalse(attempts.isDue(link, now: start.addingTimeInterval(60)), "not retried within minutes")
        XCTAssertTrue(attempts.isDue(link, now: start.addingTimeInterval(MeetingLinkAttempts.retryAfter)))
        attempts.record(link, missed: false, now: start)
        XCTAssertEqual(attempts.links[link]?.misses, 1, "an unreachable Granola does not count")
        attempts.record(link, missed: true, now: start)
        attempts.record(link, missed: true, now: start)
        XCTAssertTrue(attempts.gaveUp(link))
        XCTAssertFalse(attempts.isDue(link, now: start.addingTimeInterval(86_400)))
        XCTAssertEqual(attempts.gaveUpLinks, [link])
    }

    // MARK: Card

    func testPendingCardNeverShowsTheAddress() throws {
        let date = try XCTUnwrap(GranolaSync.date("2026-10-12T14:00:00Z"))
        XCTAssertEqual(GranolaMeetingLink.cardTitle(ProjectLinks.webTitle(link), address: link, date: nil), "Granola meeting")
        XCTAssertEqual(GranolaMeetingLink.cardTitle(link, address: link, date: date, timeZone: utc), "Granola meeting · Oct 12, 2026")
        XCTAssertEqual(GranolaMeetingLink.cardTitle("", address: link, date: nil), "Granola meeting")
        XCTAssertEqual(GranolaMeetingLink.cardTitle("Partnership sync", address: link, date: date), "Partnership sync")

        let projectPath = "Projects/Deal/project.md"
        let text = ProjectFile.adding(title: ProjectLinks.webTitle(link), target: link, section: .conversations,
                                      to: ProjectFile.initial(name: "Deal"), path: projectPath)
        let project = Project(folder: "Projects/Deal", text: text)
        func card(_ library: ProjectItems.Library) throws -> ProjectItem {
            try XCTUnwrap(ProjectItems.items(project, library: library).first { $0.target == link })
        }
        let noKey = try card(.init(sheets: [:]))
        XCTAssertEqual(noKey.title, "Granola meeting")
        XCTAssertFalse(noKey.title.contains("granola.ai"))
        XCTAssertEqual(noKey.subtitle, "Add your Granola key in Settings to bring this meeting in")
        var withKey = ProjectItems.Library(sheets: [:], meetingDates: [link: date])
        withKey.hasGranolaKey = true
        XCTAssertEqual(try card(withKey).subtitle, "Bringing this meeting in from Granola…")
        XCTAssertEqual(try card(withKey).date, date)
        XCTAssertTrue(try card(withKey).title.hasPrefix("Granola meeting · "))
        withKey.unfindableMeetings = [link]
        XCTAssertEqual(try card(withKey).subtitle, "Couldn't find this meeting in Granola")
    }

    // MARK: The one import path (Mac and iPhone/iPad)

    func testPendingProjectMeetingIsBroughtInAfterTheScanWithoutAnyAction() async throws {
        let root = try tempRoot()
        let support = root.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Projects/Deal"), withIntermediateDirectories: true)
        let projectPath = "Projects/Deal/project.md"
        try Data(ProjectFile.adding(title: ProjectLinks.webTitle(link), target: link, section: .conversations,
                                    to: ProjectFile.initial(name: "Deal"), path: projectPath).utf8)
            .write(to: root.appendingPathComponent(projectPath))
        let uuid = "12cfe30c-0000-4000-8000-00000000abcd"
        let shareLink = link
        MockGranolaProtocol.reset { request in
            switch request.url!.path {
            case "/v1/notes":
                return .init(json: #"{"notes":[{"id":"not_B0000000000000","title":"Partnership sync","created_at":"2026-10-12T14:00:00Z"},{"id":"not_A0000000000000","title":"Later","created_at":"2026-10-14T14:00:00Z"}],"hasMore":false}"#)
            case "/v1/notes/not_A0000000000000":
                return .init(json: #"{"id":"not_A0000000000000","title":"Later","created_at":"2026-10-14T14:00:00Z","web_url":"https://notes.granola.ai/d/elsewhere"}"#)
            case "/v1/notes/not_B0000000000000":
                return .init(json: #"{"id":"not_B0000000000000","title":"Partnership sync","created_at":"2026-10-12T14:00:00Z","web_url":"\#(shareLink)","folder_membership":[{"id":"work","name":"Work"}],"summary_markdown":"Synthetic summary."}"#)
            case "/v1/notes/not_B0000000000000/transcript":
                return .init(json: #"{"transcript":[{"text":"Raw synthetic words.","speaker":{"source":"microphone"}}]}"#)
            case "/v1/notes/\(uuid)": return .init(status: 404, json: "{}")
            default: return .init(status: 404, json: "{}")
            }
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGranolaProtocol.self]
        let api = GranolaClient(apiKey: "test-key", session: URLSession(configuration: config))
        let ai = LibraryAIController(requestProvider: { _ in { _, _ in "### Partnership\n\n**Me:** Clean synthetic words." } },
                                     location: { _ in support.appendingPathComponent("ai/index.json") },
                                     projectSynthesis: ProjectSynthesisController(automatic: false),
                                     projectKinds: ProjectKindController(delay: .seconds(60)))
        let granola = GranolaController(clientProvider: { api }, ledgerURL: support.appendingPathComponent("granola.json"))
        let model = meetingAppModel(support: support, granola: granola, libraryAI: ai)

        await model.openLibrary(root, persist: false)
        for _ in 0..<500 where granola.ledger.entries["not_B0000000000000"]?.isMeetingNote != true {
            try await Task.sleep(for: .milliseconds(10))
        }

        let entry = try XCTUnwrap(granola.ledger.entries["not_B0000000000000"], "the scan alone started the import")
        XCTAssertTrue(entry.isMeetingNote)
        XCTAssertEqual(MockGranolaProtocol.paths.filter { $0 == "/v1/notes/not_B0000000000000" }.count, 1,
                       "resolution passes its fetched detail to materialization")
        XCTAssertEqual(entry.path, "Granola/Work/2026-10-12 Partnership sync.md")
        let note = try String(contentsOf: root.appendingPathComponent(entry.path), encoding: .utf8)
        XCTAssertTrue(note.hasPrefix("# Partnership sync\n"), note)
        XCTAssertTrue(note.contains("## Summary\n\nSynthetic summary."), note)
        XCTAssertTrue(note.contains("## Transcript\n\n### Partnership\n\n**Me:** Clean synthetic words."), note)
        XCTAssertFalse(note.contains(uuid), "the source identity stays in the ledger")
        for _ in 0..<200 where (try? String(contentsOf: root.appendingPathComponent(projectPath), encoding: .utf8))?.contains(link) != false {
            try await Task.sleep(for: .milliseconds(10))
        }
        let project = try String(contentsOf: root.appendingPathComponent(projectPath), encoding: .utf8)
        XCTAssertFalse(project.contains(link), "the project lists the meeting note instead of the link")
        XCTAssertTrue(project.contains("Partnership sync"), project)
        XCTAssertFalse(MockGranolaProtocol.paths.contains { $0.contains("transcript") && !$0.contains("not_B0000000000000") })
    }

    func testWithoutAKeyNothingIsRequestedAndTheCardSaysWhy() async throws {
        let root = try tempRoot()
        let support = root.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Projects/Deal"), withIntermediateDirectories: true)
        let projectPath = "Projects/Deal/project.md"
        try Data(ProjectFile.adding(title: ProjectLinks.webTitle(link), target: link, section: .conversations,
                                    to: ProjectFile.initial(name: "Deal"), path: projectPath).utf8)
            .write(to: root.appendingPathComponent(projectPath))
        let granola = GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("granola.json"))
        let model = meetingAppModel(support: support, granola: granola)
        await model.openLibrary(root, persist: false)
        for _ in 0..<300 where model.project("Projects/Deal") == nil { try await Task.sleep(for: .milliseconds(10)) }
        await model.importPendingMeetings()

        let card = try XCTUnwrap(model.projectItems("Projects/Deal").first { $0.target == link })
        XCTAssertEqual(card.title, "Granola meeting")
        XCTAssertEqual(card.subtitle, GranolaMeetingLink.noKeySubtitle)
        XCTAssertTrue(granola.ledger.entries.isEmpty)
    }
}
