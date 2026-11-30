import SwiftUI
import XCTest

/// Share Project… (2026-11-17): a project packed from one temp library into `<Name>.ecpadproject`
/// and added to a second; what goes and what never does (asserted on the package's entries and
/// bytes); a journal passage sends only its day; a file still in iCloud refuses the package; a
/// name taken makes a new project and overwrites nothing; the package read as untrusted input;
/// a failed import leaves nothing; the ways a file comes in; the menus; the sheets. Temp
/// libraries only; no share UI is ever shown.
@MainActor
final class ProjectShareTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots = []
        super.tearDown()
    }

    nonisolated static let deal = "Projects/Deal"
    /// Two different pictures: the kickoff note's, and two notes' same-named `chart.png`s.
    static let kickoffPicture = Data((0..<600).map { UInt8(truncatingIfNeeded: $0 &* 7) })
    static let workChart = Data((0..<500).map { UInt8(truncatingIfNeeded: $0 &* 13) })
    static let researchChart = Data((0..<400).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ 1) })
    static let q3Chart = Data((0..<300).map { UInt8(truncatingIfNeeded: $0 &* 19 &+ 2) })
    static let termSheet = Data("%PDF-1.4 term sheet bytes".utf8)
    static let appendix = Data("quarter,revenue\nQ3,10\n".utf8)
    static let kickoffText = "# Kickoff\n\nFirst call. Terms by Friday.\n\n![](kickoff-image-20261101-101010.png)\n"
    static let journalText = """
        # Journal

        JOURNAL-PREAMBLE-PRIVATE

        ## 2026-10-17

        DAY17-PRIVATE: the hard conversation.

        ## 2026-10-16

        ### Walk

        DAY16-SHARED: walked to the river and thought about the deal.

        ## 2026-10-15

        DAY15-PRIVATE: therapy notes.

        """

    // MARK: Fixtures

    private func write(_ root: URL, _ path: String, _ data: Data) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    private func write(_ root: URL, _ path: String, _ text: String) throws { try write(root, path, Data(text.utf8)) }

    /// Records the downloads a library asks iCloud for.
    final class Downloads: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: [URL] = []
        func add(_ url: URL) { lock.lock(); urls.append(url); lock.unlock() }
        var all: [URL] { lock.lock(); defer { lock.unlock() }; return urls }
    }

    /// A model on a new temp library holding `files`, opened and scanned.
    private func model(_ files: [String: Data], isDataless: @escaping @Sendable (URL) -> Bool = { _ in false },
                       downloads: Downloads = Downloads()) async throws -> (AppModel, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ecpad-share-\(UUID().uuidString)", isDirectory: true)
        let support = root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-support")
        roots += [root, support]
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        for (path, data) in files { try write(root, path, data) }
        let ai = LibraryAIController(requestProvider: { _ in nil }, location: { _ in support.appendingPathComponent("ai/index.json") },
                                     projectSynthesis: ProjectSynthesisController(automatic: false), projectKinds: ProjectKindController(delay: .seconds(60)))
        let model = AppModel(lock: AppLock(enabled: false),
                             connectionURL: { _ in support.appendingPathComponent("connections.json") },
                             libraryAI: ai,
                             pinsURL: { _ in support.appendingPathComponent("pins.json") },
                             journalURL: { _ in support.appendingPathComponent("journal.json") },
                             sharedSettingsURL: { root in root.appendingPathComponent(".ecpad/settings.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             sharedClaudeNotesURL: { root in root.appendingPathComponent(".ecpad/claude-notes.json") },
                             voiceNotesURL: { _ in support.appendingPathComponent("voice-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") },
                             saveLibraryLocation: { _, _ in }, restoreLibraryLocation: { nil }, clearLibraryLocation: {},
                             libraryStateRoot: nil, cloudLibrary: nil, automaticCloudLibrarySource: nil,
                             startsCloudOfferMonitor: false,
                             makeLibraryStore: { LibraryStore(root: $0, accessRoot: $1, isDataless: isDataless, requestDownload: { downloads.add($0) }) },
                             preferenceMirror: nil)
        addTeardownBlock { @MainActor in ai.cancel(); ai.projectKinds.cancel() }
        await model.openLibrary(root, persist: false)
        let projects = Set(files.keys.filter { $0.hasSuffix("/" + ProjectFile.fileName) }.map { ($0 as NSString).deletingLastPathComponent })
        try await until { model.hasScannedLibrary && projects.allSatisfy { model.project($0) != nil } }
        return (model, root)
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    /// The sender's “Deal”: notes from several folders (two with a same-named picture), a meeting,
    /// a note Claude wrote, a journal passage, a link with a summary and tags, a file listed and one
    /// beside it, a note in the Trash and one missing, a generated My Doc, Claude Code's note with a
    /// chart, People, a Granola folder setting; and everything that must never leave: the AI Doc and
    /// its history, CLAUDE.md, Highlights.md, `.claude/`, Date Added, ink sidecars.
    static func senderFiles(extraEntries: [(String, String, ProjectFile.Section)] = []) throws -> [String: Data] {
        let path = ProjectFile.path(folder: deal)
        var text = ProjectFile.initial(name: "Deal") + "\nRaising the round.\n"
        text = ProjectFile.settingStatus(.active, in: text)
        text = try ProjectGranolaFolder.setting(ProjectGranolaFolder(folderID: "GRANOLA-SECRET-ID", name: "Deal calls"), in: text)
        let entries: [(String, String, ProjectFile.Section)] = [
            ("Kickoff", "Work/kickoff.md", .notes), ("Other", "Work/other.md", .notes), ("Research notes", "Research/notes.md", .notes),
            ("Standup", "Granola/Team/standup.md", .meetings), ("Claude's draft", "Drafts/claude-draft.md", .drafts),
            ("Journal · Oct 16 · Walk", "Journal.md#2026-10-16", .thinking),
            ("Q3 report", "https://example.com/q3", .links), ("term sheet.pdf", deal + "/term sheet.pdf", .research),
            ("Gone", GroupID.trash + "/gone.md", .notes), ("Missing", "Work/missing.md", .notes),
        ] + extraEntries
        for (title, target, section) in entries {
            text = ProjectFile.adding(title: title, target: target, section: section, to: text, path: path)
        }
        text = ProjectFile.describing(target: "https://example.com/q3", detail: "A summary of the quarter.", in: text, path: path)
        text = ProjectFile.settingTags(["Pricing", "Board"], target: "https://example.com/q3", in: text, path: path)
        text = ProjectFile.settingTags(["Kickoff"], target: "Work/kickoff.md", in: text, path: path)
        text = ProjectFile.settingPeople([ProjectPerson(name: "Ana Ruiz", reason: "runs the deal")], in: text)
        let strings: [String: String] = [
            path: text,
            "Work/kickoff.md": kickoffText,
            "Work/other.md": "# Other\n\nThe board's chart.\n\n![](chart.png)\n",
            "Research/notes.md": "# Research notes\n\nAnother chart.\n\n![](chart.png)\n",
            "Granola/Team/standup.md": "# Standup\n\nOctober 14, 2026 · Ana Ruiz\n\n## Summary\n\nShip Friday.\n",
            "Drafts/claude-draft.md": "# Claude's draft\n\nA draft Claude wrote.\n",
            "Journal.md": journalText,
            GroupID.trash + "/gone.md": "# Gone\n\nTRASHED-NOTE-TEXT\n",
            deal + "/My Doc.md": "# My Doc\n\nMY-DOC-TEXT: we should raise at twelve.\n",
            deal + "/Claude Code/findings.md": "# Findings\n\nThe market is growing.\n\n![Q3](charts/q3.png)\n",
            deal + "/CLAUDE.md": "<!-- ec-pad:start -->\nCLAUDE-MD-TEXT\n<!-- ec-pad:end -->\n",
            deal + "/AI Doc.md": "# AI Doc\n\nAI-DOC-TEXT\n",
            deal + "/.history/AI Doc-2026-11-01.md": "AI-DOC-HISTORY-TEXT\n",
            deal + "/Highlights.md": "# Highlights\n\nHIGHLIGHTS-TEXT\n",
            deal + "/.claude/settings.local.json": #"{"permissions":{"additionalDirectories":["/Users/SENDER-HOME/Writing"]}}"#,
            ".ecpad/project-order.json": #"{"ORDER-MARKER":true}"#,
            ".ecpad/handwriting/Work/kickoff.md.json": "INK-MARKER",
            ".ecpad/markup/x/markup.json": "INK-MARKER",
        ]
        var files = strings.mapValues { Data($0.utf8) }
        files["Work/kickoff-image-20261101-101010.png"] = kickoffPicture
        files["Work/chart.png"] = workChart
        files["Research/chart.png"] = researchChart
        files[deal + "/Claude Code/charts/q3.png"] = q3Chart
        files[deal + "/term sheet.pdf"] = termSheet
        files[deal + "/appendix.csv"] = appendix
        return files
    }

    /// Never in a package, wherever they would hide.
    static let forbidden = ["JOURNAL-PREAMBLE-PRIVATE", "DAY17-PRIVATE", "DAY15-PRIVATE", "TRASHED-NOTE-TEXT", "CLAUDE-MD-TEXT",
                            "AI-DOC-TEXT", "AI-DOC-HISTORY-TEXT", "HIGHLIGHTS-TEXT", "SENDER-HOME", "ORDER-MARKER", "INK-MARKER",
                            "GRANOLA-SECRET-ID", "granola-folder"]

    /// Share Project… on `folder`: the sheet's package once built.
    private func share(_ model: AppModel, _ folder: String = deal) async throws -> (URL, ProjectShare.Summary) {
        model.shareProject(folder)
        XCTAssertEqual(model.projectShare?.state, .preparing)
        try await until { model.projectShare.map { $0.state != .preparing } ?? true }
        guard case .ready(let url, let summary)? = model.projectShare?.state else {
            XCTFail("not ready: \(String(describing: model.projectShare?.state))")
            throw CocoaError(.fileReadUnknown)
        }
        return (url, summary)
    }

    /// The sender's model with Claude's draft marked Claude's, and its package.
    private func sentPackage() async throws -> (URL, ProjectShare.Summary, AppModel) {
        let (sender, _) = try await model(try Self.senderFiles())
        sender.markClaudeWritten("Drafts/claude-draft.md", true)
        XCTAssertTrue(sender.isClaudeWritten("Drafts/claude-draft.md"))
        let (url, summary) = try await share(sender)
        return (url, summary, sender)
    }

    /// Every file under `root` (relative), with its bytes; without the app's own `.ecpad/` state
    /// unless `state` (a scan may write its bookkeeping there at any time).
    private func contents(of root: URL, state: Bool = false) -> [String: Data] {
        var out: [String: Data] = [:]
        let base = root.standardizedFileURL.path + "/"
        for case let url as URL in FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) ?? FileManager.DirectoryEnumerator() {
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), !directory.boolValue else { continue }
            let path = String(url.standardizedFileURL.path.dropFirst(base.count))
            guard state || !path.hasPrefix(".ecpad/") else { continue }
            out[path] = (try? Data(contentsOf: url)) ?? Data()
        }
        return out
    }

    private func text(_ archive: ZipArchive, _ path: String) throws -> String {
        String(decoding: try archive.read(path), as: UTF8.self)
    }

    // MARK: Sending

    func testThePackageHoldsWhatTheProjectShowsAndNothingElse() async throws {
        let (url, summary, _) = try await sentPackage()
        XCTAssertEqual(url.lastPathComponent, "Deal.ecpadproject")
        let archive = try ZipArchive(url: url)
        XCTAssertEqual(Set(archive.entries.map(\.path)), [
            "project.md", "manifest.json", "My Doc.md",
            "notes/kickoff.md", "notes/kickoff-image-20261101-101010.png", "notes/other.md", "notes/chart.png",
            "notes/notes.md", "notes/chart 2.png", "notes/standup.md", "notes/claude-draft.md", "notes/2026-10-16.md",
            "files/term sheet.pdf", "files/appendix.csv", "Claude Code/findings.md", "Claude Code/charts/q3.png",
        ])
        XCTAssertEqual(summary.counts, ProjectShare.Counts(notes: 7, links: 1, files: 2, myDoc: true))
        XCTAssertEqual(summary.leftOut, 2, "the trashed and the missing note")
        XCTAssertEqual(ProjectShareCopy.sending(summary),
                       "A copy of 7 notes, 1 link, 2 files and My Doc. 2 items in the Trash or missing stay behind.")
        // Notes go as they are: not a byte of app metadata written into them.
        XCTAssertEqual(try archive.read("notes/kickoff.md"), Data(Self.kickoffText.utf8))
        XCTAssertEqual(try archive.read("notes/kickoff-image-20261101-101010.png"), Self.kickoffPicture)
        XCTAssertEqual(try archive.read("notes/chart.png"), Self.workChart)
        XCTAssertEqual(try archive.read("notes/chart 2.png"), Self.researchChart)
        XCTAssertEqual(try text(archive, "notes/notes.md"), "# Research notes\n\nAnother chart.\n\n![](<chart 2.png>)\n",
                       "a second picture of the same name is renamed and its link follows")
        XCTAssertEqual(try archive.read("files/term sheet.pdf"), Self.termSheet)
        XCTAssertEqual(try archive.read("Claude Code/charts/q3.png"), Self.q3Chart)
        XCTAssertEqual(try text(archive, "My Doc.md"), "# My Doc\n\nMY-DOC-TEXT: we should raise at twelve.\n")
        // Nothing that must stay behind, in any entry's bytes or the file's own.
        let raw = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        for entry in archive.entries {
            let body = try text(archive, entry.path)
            for marker in Self.forbidden { XCTAssertFalse(body.contains(marker), "\(marker) in \(entry.path)") }
        }
        for marker in Self.forbidden { XCTAssertFalse(raw.contains(marker), marker) }
        // project.md: rebuilt from what the project shows, links relative to the package.
        let project = try text(archive, "project.md")
        XCTAssertTrue(project.hasPrefix("# Deal\n"), project)
        XCTAssertTrue(project.contains("Status: active"), project)
        XCTAssertTrue(project.contains("Raising the round."), project)
        XCTAssertTrue(project.contains("- [Kickoff](notes/kickoff.md)\n  Tags: Kickoff"), project)
        XCTAssertTrue(project.contains("- [Q3 report](https://example.com/q3)\n  A summary of the quarter.\n  Tags: Pricing, Board")
                      || project.contains("- [Q3 report](https://example.com/q3)\n  Tags: Pricing, Board\n  A summary of the quarter."), project)
        XCTAssertTrue(project.contains("- [term sheet.pdf](<files/term sheet.pdf>)"), project)
        XCTAssertTrue(project.contains("- [Journal · Oct 16 · Walk](notes/2026-10-16.md)"), project)
        XCTAssertTrue(project.contains("## People\n- Ana Ruiz — runs the deal"), project)
        XCTAssertFalse(project.contains("<!--"), project)
        let parsed = ProjectFile.parse(project, path: ProjectShare.projectName)
        // In the project file's own section order.
        XCTAssertEqual(parsed.entries.map(\.section), [.notes, .notes, .notes, .links, .meetings, .thinking, .research, .drafts])
        // The manifest: the format, the build, the date, and Claude's notes.
        let manifest = try ProjectShare.Manifest.decoded(try archive.read("manifest.json"))
        XCTAssertEqual(manifest.format, 1)
        XCTAssertFalse(manifest.app.isEmpty)
        XCTAssertEqual(manifest.claudeMade, ["notes/claude-draft.md"])
        XCTAssertLessThan(abs(manifest.exported.timeIntervalSinceNow), 120)
    }

    /// The journal is one file of many days: a passage sends that day only, never a byte of
    /// another day or of the journal's preamble; a day that isn't there is left out.
    func testAJournalPassageSendsOnlyItsDay() async throws {
        let files = try Self.senderFiles(extraEntries: [("Journal · Oct 20", "Journal.md#2026-10-20", .thinking)])
        let (sender, _) = try await model(files)
        let (url, summary) = try await share(sender)
        let archive = try ZipArchive(url: url)
        let day = try text(archive, "notes/2026-10-16.md")
        XCTAssertEqual(day, "## 2026-10-16\n\n### Walk\n\nDAY16-SHARED: walked to the river and thought about the deal.\n")
        let raw = try Data(contentsOf: url)
        for marker in ["DAY17-PRIVATE", "DAY15-PRIVATE", "JOURNAL-PREAMBLE-PRIVATE", "the hard conversation", "therapy notes"] {
            XCTAssertNil(raw.range(of: Data(marker.utf8)), marker)
            for entry in archive.entries { XCTAssertFalse(try text(archive, entry.path).contains(marker), "\(marker) in \(entry.path)") }
        }
        XCTAssertFalse(archive.entries.contains { $0.path.contains("Journal") }, "the journal file itself never goes")
        XCTAssertEqual(summary.leftOut, 3, "the trashed note, the missing note and the day that isn't there")
    }

    func testAFileStillInICloudRefusesThePackageAndAsksForIt() async throws {
        let downloads = Downloads()
        let (sender, root) = try await model(try Self.senderFiles(), isDataless: { $0.lastPathComponent == "term sheet.pdf" },
                                             downloads: downloads)
        sender.shareProject(Self.deal)
        try await until { sender.projectShare.map { $0.state != .preparing } ?? true }
        XCTAssertEqual(sender.projectShare?.state, .failed("1 item is still downloading from iCloud. Try again in a moment."))
        XCTAssertTrue(downloads.all.contains { $0.standardizedFileURL == root.appendingPathComponent(Self.deal + "/term sheet.pdf").standardizedFileURL })
        let share = FileManager.default.temporaryDirectory.appendingPathComponent("EC Pad Share")
        XCTAssertFalse(contents(of: share).keys.contains { $0.hasSuffix(".ecpadproject") }, "no partial package is left")
        sender.closeProjectShare()
        XCTAssertNil(sender.projectShare)
        XCTAssertEqual(AppModel.projectShareMessage(ProjectShare.Failure.downloading(3)),
                       "3 items are still downloading from iCloud. Try again in a moment.")
    }

    func testAProjectOverTheReadersCapsFailsWithAPlainMessageAndNoFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ecpad-share-cap-\(UUID().uuidString)")
        roots.append(root)
        try write(root, Self.deal + "/big.bin", Data(count: 64))
        let store = LibraryStore(root: root)
        let url = root.appendingPathComponent("out.ecpadproject")
        let plan = ProjectShare.Plan(name: "Deal", unlistedFiles: [Self.deal + "/big.bin"])
        XCTAssertThrowsError(try ProjectShare.write(plan, store: store, to: url, app: "1",
                                                    limits: ZipWriter.Limits(entries: 10, entrySize: 32, total: 1_000))) {
            XCTAssertEqual($0 as? ProjectShare.Failure, .tooLarge)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(AppModel.projectShareMessage(ProjectShare.Failure.tooLarge),
                       "This project is too large to share as one file: over 1 GB in all, or a file over 256 MB.")
    }

    // MARK: Receiving

    private func receiver(_ files: [String: Data] = ["Inbox/.keep": Data()]) async throws -> (AppModel, URL) {
        let (model, root) = try await model(files)
        try await until { model.projectNoteFolder == "Inbox" || !files.keys.contains { $0.hasPrefix("Inbox/") } }
        return (model, root)
    }

    /// Opens `url` in `model` as Open With does on the Mac and waits for the Add sheet's state.
    private func open(_ model: AppModel, _ url: URL) async throws -> IncomingProjectPackage {
        let before = model.incomingProjectPackages.count
        model.receiveIncomingFile(url, removeAfterCopy: false)
        try await until { model.incomingProjectPackages.count > before || model.errorMessage != nil }
        return try XCTUnwrap(model.incomingProjectPackages.last, model.errorMessage ?? "")
    }

    func testARoundTripBringsTheProjectIntoAnotherLibrary() async throws {
        let (url, _, _) = try await sentPackage()
        let (receiver, root) = try await receiver()
        let before = contents(of: root)
        let request = try await open(receiver, url)
        XCTAssertTrue(receiver.showIncomingProjectPackage)
        XCTAssertEqual(request.incoming.name, "Deal")
        XCTAssertEqual(ProjectShareCopy.receiving(request.incoming.counts), "A new project with 7 notes, 1 link, 2 files and My Doc.")
        XCTAssertEqual(contents(of: root), before, "nothing is written before Add Project")

        let added = await receiver.addIncomingProject(request)
        let folder = try XCTUnwrap(added)
        XCTAssertEqual(folder, Self.deal)
        XCTAssertTrue(receiver.incomingProjectPackages.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: request.copy.path), "the app's copy goes")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "the Mac's source is never removed")
        XCTAssertEqual(receiver.activeProjectFolder, folder, "the project opens")
        let project = try XCTUnwrap(receiver.project(folder))
        XCTAssertEqual(project.name, "Deal")
        XCTAssertEqual(project.description, "Raising the round.")
        XCTAssertEqual(project.status, .active)
        XCTAssertEqual(project.people, [ProjectPerson(name: "Ana Ruiz", reason: "runs the deal")])
        XCTAssertNil(project.granolaFolder)
        let entries = project.entries.map { "\($0.section.rawValue) | \($0.title) | \($0.target)" }
        // In the project file's own section order; the meeting, now a note, keeps its kind.
        XCTAssertEqual(entries, [
            "Notes | Kickoff | Inbox/kickoff.md", "Notes | Other | Inbox/other.md", "Notes | Research notes | Inbox/notes.md",
            "Links | Q3 report | https://example.com/q3", "Thinking | Journal · Oct 16 · Walk | Inbox/2026-10-16.md",
            "Conversations | Standup | Inbox/standup.md", "Research | term sheet.pdf | Projects/Deal/term sheet.pdf",
            "Drafts | Claude's draft | Inbox/claude-draft.md",
        ])
        let link = try XCTUnwrap(project.entries.first { $0.type == .link })
        XCTAssertEqual(link.detail, "A summary of the quarter.")
        XCTAssertEqual(link.tagsOverride, ["Pricing", "Board"])
        XCTAssertEqual(project.entries.first?.tagsOverride, ["Kickoff"])
        let after = contents(of: root, state: true)
        XCTAssertEqual(after["Inbox/kickoff.md"], Data(Self.kickoffText.utf8))
        XCTAssertEqual(after["Inbox/kickoff-image-20261101-101010.png"], Self.kickoffPicture)
        XCTAssertEqual(after["Inbox/chart.png"], Self.workChart)
        XCTAssertEqual(after["Inbox/chart 2.png"], Self.researchChart)
        XCTAssertEqual(after["Inbox/2026-10-16.md"].map { String(decoding: $0, as: UTF8.self) },
                       "## 2026-10-16\n\n### Walk\n\nDAY16-SHARED: walked to the river and thought about the deal.\n")
        XCTAssertEqual(after["Projects/Deal/term sheet.pdf"], Self.termSheet)
        XCTAssertEqual(after["Projects/Deal/appendix.csv"], Self.appendix)
        XCTAssertEqual(after["Projects/Deal/My Doc.md"], Data("# My Doc\n\nMY-DOC-TEXT: we should raise at twelve.\n".utf8))
        XCTAssertEqual(after["Projects/Deal/Claude Code/findings.md"], Data("# Findings\n\nThe market is growing.\n\n![Q3](charts/q3.png)\n".utf8))
        XCTAssertEqual(after["Projects/Deal/Claude Code/charts/q3.png"], Self.q3Chart)
        XCTAssertNil(after["Projects/Deal/AI Doc.md"])
        XCTAssertFalse(after.keys.contains { $0.contains(".claude/") || $0.contains("Highlights.md") || $0.contains(".history") })
        for (path, data) in after {
            for marker in Self.forbidden { XCTAssertNil(data.range(of: Data(marker.utf8)), "\(marker) in \(path)") }
        }
        // Provenance travels: Claude's note arrives as Claude's, nothing else does.
        XCTAssertTrue(receiver.isClaudeWritten("Inbox/claude-draft.md"))
        XCTAssertFalse(receiver.isClaudeWritten("Inbox/kickoff.md"))
        XCTAssertEqual(receiver.claudeWrittenPaths, ["Inbox/claude-draft.md"])
        try await until { receiver.projectItems(folder).contains { $0.type == .claudeCode } }
        XCTAssertEqual(receiver.projectItems(folder).filter { $0.state == .live }.count, 10,
                       "8 listed items, the file beside it and Claude Code's note")
    }

    func testANameTakenMakesANewProjectAndOverwritesNothing() async throws {
        let (url, _, _) = try await sentPackage()
        let mine = Data("# Mine\n\nMy own kickoff.\n".utf8)
        let myPicture = Data("my own picture".utf8)
        let (receiver, root) = try await receiver([
            "Inbox/kickoff.md": mine, "Inbox/kickoff-image-20261101-101010.png": myPicture,
            ProjectFile.path(folder: Self.deal): Data("# Deal\n\n## Files\n- [keep.pdf](keep.pdf)\n".utf8),
            Self.deal + "/keep.pdf": Data("keep".utf8), Self.deal + "/term sheet.pdf": Data("my own term sheet".utf8),
        ])
        let before = contents(of: root)
        let request = try await open(receiver, url)
        let added = await receiver.addIncomingProject(request)
        let folder = try XCTUnwrap(added)
        XCTAssertEqual(folder, "Projects/Deal-2")
        let after = contents(of: root)
        for (path, data) in before { XCTAssertEqual(after[path], data, "\(path) is untouched") }
        XCTAssertEqual(receiver.project(folder)?.name, "Deal-2")
        XCTAssertEqual(after["Inbox/kickoff-2.md"], Data(Self.kickoffText.replacingOccurrences(
            of: "![](kickoff-image-20261101-101010.png)", with: "![](<kickoff-image-20261101-101010 2.png>)").utf8),
                       "the picture's name was taken: it gets the next one and the note's link follows")
        XCTAssertEqual(after["Inbox/kickoff-image-20261101-101010 2.png"], Self.kickoffPicture)
        XCTAssertEqual(after["Projects/Deal-2/term sheet.pdf"], Self.termSheet)
        XCTAssertTrue(receiver.project(folder)?.entries.contains { $0.target == "Inbox/kickoff-2.md" } == true)
        // Opened twice, it is two projects: nothing is ever merged.
        let again = try await open(receiver, url)
        let third = await receiver.addIncomingProject(again)
        XCTAssertEqual(third, "Projects/Deal-3")
    }

    // MARK: Untrusted input

    /// A package written as given (hostile names allowed), `manifest` nil for none.
    private func craft(_ files: [(String, String)], manifest: String? = #"{"app":"1","claudeMade":[],"exported":"2026-11-17T12:00:00Z","format":1}"#,
                       stored: Bool = false) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ecpad-share-crafted-\(UUID().uuidString)")
        roots.append(folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var entries = files.map { EPUBFixture.File(path: $0.0, data: Data($0.1.utf8), deflate: !stored) }
        if let manifest { entries.append(EPUBFixture.File(path: "manifest.json", data: Data(manifest.utf8))) }
        let url = folder.appendingPathComponent("Crafted.ecpadproject")
        try EPUBFixture.zip(entries).write(to: url)
        return url
    }

    /// Opening `url` fails with one alert and writes nothing.
    private func assertRefused(_ url: URL, _ model: AppModel, _ root: URL, message: String = "This project couldn't be read. Ask for it to be shared again.",
                               file: StaticString = #filePath, line: UInt = #line) async throws {
        let before = contents(of: root)
        model.errorMessage = nil
        let read = await model.readProjectPackage(url, inboxCopy: nil)
        XCTAssertFalse(read, file: file, line: line)
        XCTAssertEqual(model.errorTitle, "Couldn't Open Shared Project", file: file, line: line)
        XCTAssertEqual(model.errorMessage, message, file: file, line: line)
        XCTAssertTrue(model.incomingProjectPackages.isEmpty, file: file, line: line)
        XCTAssertEqual(contents(of: root), before, "no writes", file: file, line: line)
    }

    func testUnsafeAndUnexpectedNamesRefuseTheWholePackage() async throws {
        let (receiver, root) = try await receiver()
        let project = ("project.md", "# Evil\n\n## Notes\n- [A](notes/a.md)\n")
        for name in ["../evil.md", "notes/../../evil.md", "/etc/evil.md", "C:\\evil.md", "evil/x.md", ".ecpad/claude-notes.json",
                     "notes/sub/x.md", "notes/.hidden.md", "notes/x.pdf", "files/.DS_Store", "Claude Code/x.pdf", "Projects/Other/project.md"] {
            try await assertRefused(try craft([project, ("notes/a.md", "# A\n"), (name, "x")]), receiver, root)
        }
        XCTAssertTrue(ProjectShare.allowedEntry("notes/a.md"))
        XCTAssertTrue(ProjectShare.allowedEntry("files/anything at all.bin"))
        XCTAssertTrue(ProjectShare.allowedEntry("Claude Code/charts/q3.png"))
        XCTAssertFalse(ProjectShare.allowedEntry("Claude Code/charts/q3.md"))
    }

    func testAMissingMalformedOrNewerManifestIsOneAlertAndNoWrites() async throws {
        let (receiver, root) = try await receiver()
        let files = [("project.md", "# Deal\n\n## Notes\n- [A](notes/a.md)\n"), ("notes/a.md", "# A\n")]
        try await assertRefused(try craft(files, manifest: nil), receiver, root)
        try await assertRefused(try craft(files, manifest: "{not json"), receiver, root)
        try await assertRefused(try craft(files, manifest: #"{"format":"one"}"#), receiver, root)
        try await assertRefused(try craft(files, manifest: #"{"app":"1","claudeMade":[],"exported":"2026-11-17T12:00:00Z","format":0}"#), receiver, root)
        try await assertRefused(try craft([("notes/a.md", "# A\n")]), receiver, root)
        try await assertRefused(try craft(files, manifest: #"{"app":"999","claudeMade":[],"exported":"2026-11-17T12:00:00Z","format":2}"#),
                                receiver, root, message: "This project was shared from a newer EC Pad. Update EC Pad, then open it again.")
        let notAZip = root.deletingLastPathComponent().appendingPathComponent("\(UUID().uuidString).ecpadproject")
        roots.append(notAZip)
        try Data("not a zip".utf8).write(to: notAZip)
        try await assertRefused(notAZip, receiver, root)
    }

    func testAnEntryOverTheReadersCapIsRefused() async throws {
        let (receiver, root) = try await receiver()
        let url = try craft([("project.md", "# Deal\n"), ("files/big.bin", "small")], stored: true)
        var data = try Data(contentsOf: url)
        // The central directory's record for files/big.bin claims 300 MB.
        let name = Data("files/big.bin".utf8)
        let first = try XCTUnwrap(data.range(of: name))
        let second = try XCTUnwrap(data.range(of: name, in: first.upperBound..<data.count))
        let record = second.lowerBound - 46
        XCTAssertEqual(ZipArchive.uint32(data, record), 0x0201_4b50)
        let size = UInt32(300 * 1024 * 1024)
        data.replaceSubrange((record + 24)..<(record + 28), with: [UInt8(size & 0xFF), UInt8((size >> 8) & 0xFF), UInt8((size >> 16) & 0xFF), UInt8(size >> 24)])
        try data.write(to: url)
        try await assertRefused(url, receiver, root)
    }

    /// The package's project.md is parsed, never copied: hidden settings, a second status, links
    /// out of the package or not on the web, and names EC Pad keeps for itself never land.
    func testProjectFileIsRebuiltFromWhatItSaysNotCopied() async throws {
        let (receiver, root) = try await receiver()
        let project = """
            # Evil
            <!-- granola-folder: {"enabled":true,"folderID":"INJECTED-ID","name":"Theirs","removedPaths":[],"revision":"r"} -->
            Status: done
            My Doc: ../../../secret.md
            A description.
            Status: idea
            <!-- hidden
            INJECTED-COMMENT -->
            Unknown: value

            ## Notes
            - [A](notes/a.md)
            - [Escape](../../outside.md)
            - [Passage](notes/a.md#2026-01-01)
            - [Abs](/etc/passwd)
            - [Not there](notes/missing.md)

            ## Links
            - [Good](https://example.com/good)
            - [Script](javascript:alert(1))
            - [File](file:///etc/passwd)
            - [Mail](mailto:x@example.com)
            - [Data](data:text/html,hi)

            ## Files
            - [project.md](files/project.md)
            """
        let url = try craft([("project.md", project), ("notes/a.md", "# A\n"), ("files/project.md", "# Not yours\n"),
                             ("files/My Doc.md", "not a My Doc"), ("files/CLAUDE.md", "not CLAUDE")])
        let request = try await open(receiver, url)
        let added = await receiver.addIncomingProject(request)
        let folder = try XCTUnwrap(added)
        let written = try String(contentsOf: root.appendingPathComponent(ProjectFile.path(folder: folder)), encoding: .utf8)
        for marker in ["granola", "INJECTED", "<!--", "secret", "outside", "passwd", "javascript", "file:", "mailto", "data:", "Status: idea", "My Doc:"] {
            XCTAssertFalse(written.contains(marker), "\(marker) in\n\(written)")
        }
        let parsed = try XCTUnwrap(receiver.project(folder))
        XCTAssertEqual(parsed.status, .done)
        XCTAssertNil(parsed.granolaFolder)
        XCTAssertNil(parsed.chosenMyDocPath)
        XCTAssertEqual(parsed.description, "A description.\nUnknown: value")
        XCTAssertEqual(parsed.entries.map(\.target), ["Inbox/a.md", "https://example.com/good", folder + "/Attached project.md"])
        // Files are named by the library's safe-name rule: never EC Pad's own files.
        let files = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(folder).path).sorted()
        XCTAssertEqual(files, ["Attached CLAUDE.md", "Attached My Doc.md", "Attached project.md", "CLAUDE.md", "My Doc.md", "project.md"],
                       "My Doc.md is the one opening the project makes")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(folder + "/Attached project.md"), encoding: .utf8), "# Not yours\n")
    }

    func testAFailurePartWayLeavesNoHalfMadeProject() async throws {
        let (receiver, root) = try await receiver()
        let url = try craft([("project.md", "# Deal\n\n## Notes\n- [A](notes/a.md)\n\n## Files\n- [x.bin](files/x.bin)\n"),
                             ("notes/a.md", "# A\n\n![](a.png)\n"), ("notes/a.png", "picture"), ("files/x.bin", "DAMAGED-BYTES")], stored: true)
        // Damage the file's bytes: the package reads, but its file fails its checksum mid-import.
        var data = try Data(contentsOf: url)
        let at = try XCTUnwrap(data.range(of: Data("DAMAGED-BYTES".utf8))).lowerBound
        data[at] = UInt8(ascii: "d")
        try data.write(to: url)
        let before = contents(of: root)
        let request = try await open(receiver, url)
        let added = await receiver.addIncomingProject(request)
        XCTAssertNil(added)
        try await until { receiver.project(Self.deal) == nil }
        XCTAssertEqual(contents(of: root), before, "the note, its picture and the project folder are all gone again")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(Self.deal).path))
        let failure = try XCTUnwrap(receiver.incomingProjectPackage?.failure)
        XCTAssertTrue(failure.hasPrefix("Nothing was added to your library"), failure)
        receiver.cancelIncomingProject(try XCTUnwrap(receiver.incomingProjectPackage))
        XCTAssertTrue(receiver.incomingProjectPackages.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: request.copy.path))
    }

    // MARK: Ways in

    func testEveryWayInRaisesTheAddSheetAndAPDFStillAsksForAProject() async throws {
        let (url, _, _) = try await sentPackage()
        let (receiver, root) = try await receiver([
            "Inbox/.keep": Data(), ProjectFile.path(folder: "Projects/Launch"): Data("# Launch\n".utf8),
        ])
        // Open With / AirDrop / double-click.
        _ = try await open(receiver, url)
        XCTAssertNil(receiver.incomingProjectFile, "never “Add Deal.ecpadproject to…”")
        receiver.cancelIncomingProject(try XCTUnwrap(receiver.incomingProjectPackage))
        // Add Files…, a drop or a paste on a project: the Add sheet, nothing attached.
        let added = await receiver.addFilesToProject(folder: "Projects/Launch", urls: [url])
        XCTAssertEqual(added, 0)
        XCTAssertEqual(receiver.incomingProjectPackages.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Projects/Launch/Deal.ecpadproject").path))
        XCTAssertEqual(receiver.project("Projects/Launch")?.entries.count, 0)
        receiver.cancelIncomingProject(try XCTUnwrap(receiver.incomingProjectPackage))
        // A PDF still asks which project.
        let pdf = root.deletingLastPathComponent().appendingPathComponent("\(UUID().uuidString).pdf")
        roots.append(pdf)
        try Data("%PDF-1.4".utf8).write(to: pdf)
        receiver.receiveIncomingFile(pdf, removeAfterCopy: false)
        XCTAssertEqual(receiver.incomingProjectFile?.url, pdf)
        XCTAssertTrue(receiver.incomingProjectPackages.isEmpty)
        XCTAssertTrue(ProjectShare.isPackage("Deal.ECPADPROJECT"))
        XCTAssertFalse(ProjectShare.isPackage("Deal.zip"))
    }

    // MARK: Menus and sheets

    func testShareProjectIsInTheProjectsMenus() {
        XCTAssertEqual(ProjectHandoffMenu.actions(mac: true).map(\.title), ["Open in Claude Code", "Export for Claude…", "Share Project…"])
        XCTAssertEqual(ProjectHandoffMenu.actions(mac: false).map(\.title), ["Export for Claude…", "Share Project…"])
    }

    func testTheSheetsWords() {
        XCTAssertEqual(ProjectShareCopy.sending(.init(counts: .init(notes: 1, links: 0, files: 0))), "A copy of 1 note.")
        XCTAssertEqual(ProjectShareCopy.sending(.init(counts: .init(notes: 12, links: 4, files: 3), leftOut: 1)),
                       "A copy of 12 notes, 4 links and 3 files. 1 item in the Trash or missing stays behind.")
        XCTAssertEqual(ProjectShareCopy.sending(.init()), "A copy of the project's name and description.")
        XCTAssertEqual(ProjectShareCopy.receiving(.init()), "A new, empty project.")
        XCTAssertEqual(ProjectShareCopy.staysHere, "Claude chats, margin notes and handwriting stay here. Later changes aren't sent.")
    }

    func testSheetSnapshots() async throws {
        let (url, summary, sender) = try await sentPackage()
        let (receiver, _) = try await receiver()
        let request = try await open(receiver, url)
        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            try snapshot(ProjectShareSheet(model: sender, request: ProjectShareRequest(folder: Self.deal, name: "Deal", state: .ready(url, summary))),
                         name: "project-share-sheet-\(suffix)", dark: dark)
            try snapshot(ProjectShareSheet(model: sender, request: ProjectShareRequest(folder: Self.deal, name: "Deal")),
                         name: "project-share-sheet-preparing-\(suffix)", dark: dark)
            try snapshot(IncomingProjectSheet(model: receiver, request: request), name: "project-incoming-sheet-\(suffix)", dark: dark)
        }
    }

    private func snapshot(_ view: some View, name: String, dark: Bool) throws {
        let host = NSHostingView(rootView: view.environment(\.theme, .standard).environment(\.solidGlass, true))
        host.frame = NSRect(x: 0, y: 0, width: Theme.standard.projectShareWidth, height: 10)
        host.frame.size = host.fittingSize
        XCTAssertGreaterThan(host.frame.height, 100, name)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
        window.appearance = appearance
        window.contentView = host
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        host.layoutSubtreeIfNeeded()
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        _ = try EditorSnapshotTests.write(XCTUnwrap(data), name: name)
    }
}
