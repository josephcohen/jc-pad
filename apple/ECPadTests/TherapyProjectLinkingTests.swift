import XCTest

@MainActor
final class TherapyProjectLinkingTests: XCTestCase {
    private let latest = "Granola/Therapy/2026-10-26-block.md"
    private let older = "Granola/Therapy/2026-10-12-therapy.md"
    private let projectPath = "Projects/Therapy/project.md"

    private func write(_ text: String, at path: String, in root: URL) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func fixture(projects: [String: String], files: [String: String], entries: [String: GranolaLedger.Entry], locked: Bool = false) async throws -> (URL, AppModel) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-therapy-links-\(UUID().uuidString)")
        let support = root.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        for (path, text) in projects.merging(files, uniquingKeysWith: { _, file in file }) { try write(text, at: path, in: root) }
        var ledger = GranolaLedger()
        ledger.entries = entries
        let ledgerURL = support.appendingPathComponent("granola.json")
        try ledger.save(to: ledgerURL)
        let granola = GranolaController(clientProvider: { nil }, ledgerURL: ledgerURL)
        let model = AppModel(lock: AppLock(enabled: locked), granola: granola,
                             connectionURL: { _ in support.appendingPathComponent("connections.json") },
                             libraryAI: LibraryAIController(requestProvider: { nil }, location: { _ in support.appendingPathComponent("ai/index.json") }),
                             pinsURL: { _ in support.appendingPathComponent("pins.json") },
                             journalURL: { _ in support.appendingPathComponent("journal.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in
            model.libraryAI.cancel()
            try? FileManager.default.removeItem(at: root)
        }
        await model.openLibrary(root, persist: false)
        await model.refresh()
        return (root, model)
    }

    private func entry(_ path: String, title: String = "Block", tombstone: Bool = false) -> GranolaLedger.Entry {
        .init(path: path, hash: "fixture", title: title, date: Date(timeIntervalSince1970: 1_793_052_025), tombstone: tombstone)
    }

    func testRefreshCatchesUpAnImportedSessionAndPreservesExistingProjectDetails() async throws {
        let before = "# Therapy\n\nMy project description.\n\n## Conversations\n- [My preferred label](../../\(older))\n  Tags: Meeting notes\n\n## People\n- Someone — helpful context.\n"
        let note = "# Block\n\nSynthetic October session.\n"
        let (root, model) = try await fixture(projects: [projectPath: before], files: [latest: note, older: "# Therapy\n"],
                                             entries: ["latest": entry(latest), "older": entry(older, title: "Therapy")])
        let project = try XCTUnwrap(model.project("Projects/Therapy"))
        XCTAssertTrue(project.contains(latest), "an imported session must appear in the Therapy project")
        XCTAssertEqual(project.entries.filter { $0.target == latest }.map(\.section), [.meetings])
        XCTAssertEqual(project.entries.filter { $0.target == older }.map(\.section), [.conversations])
        XCTAssertTrue(project.text.contains("My project description."))
        XCTAssertTrue(project.text.contains("[My preferred label]"))
        XCTAssertTrue(project.text.contains("Tags: Meeting notes"))
        XCTAssertTrue(project.text.contains("Someone — helpful context."))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(latest), encoding: .utf8), note)

        let after = try String(contentsOf: root.appendingPathComponent(projectPath), encoding: .utf8)
        let modified = try root.appendingPathComponent(projectPath).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        await model.refresh()
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(projectPath), encoding: .utf8), after)
        XCTAssertEqual(try root.appendingPathComponent(projectPath).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, modified,
                       "a repeated scan must not write or duplicate links")
    }

    func testALaterArrivalIsLinkedAndUnrelatedDeletedAndMissingEntriesStayOut() async throws {
        let unrelated = "Granola/Team/standup.md", manual = "Granola/Therapy/manual.md", deleted = "Granola/Therapy/deleted.md"
        let (root, model) = try await fixture(projects: [projectPath: "# tHeRaPy\n"],
            files: [unrelated: "# Standup\n", manual: "# Personal note\n", deleted: "# Deleted import\n"],
            entries: ["other": entry(unrelated), "deleted": entry(deleted, tombstone: true), "missing": entry("Granola/Therapy/missing.md")])
        XCTAssertTrue(try XCTUnwrap(model.project("Projects/Therapy")).entries.isEmpty)
        try write("# Block\n\nSynthetic arrival.\n", at: latest, in: root)
        try model.granola.adopt(entries: ["new": entry(latest)])
        await model.refresh()
        XCTAssertEqual(model.project("Projects/Therapy")?.entries.map(\.target), [latest])
    }

    func testNoProjectIsCreatedAndAmbiguousTherapyProjectsAreLeftAlone() async throws {
        let (_, missing) = try await fixture(projects: ["Projects/Other/project.md": "# Other\n"],
                                             files: [latest: "# Block\n"], entries: ["new": entry(latest)])
        XCTAssertEqual(missing.projects.map(\.name), ["Other"])
        XCTAssertTrue(missing.projects.allSatisfy { $0.entries.isEmpty })
        let (_, ambiguous) = try await fixture(projects: [projectPath: "# Therapy\n", "Projects/Second/project.md": "# Therapy\n"],
                                               files: [latest: "# Block\n"], entries: ["new": entry(latest)])
        XCTAssertTrue(ambiguous.projects.allSatisfy { $0.entries.isEmpty })
    }

    /// Evicts `project.md` after the first scan (the snapshot still lists the project) and adopts
    /// a new session, so the next link has something to write. `placeholder`: iCloud's stand-in
    /// is left, so the file reads as downloading; without it the file is simply gone.
    private func evictedProjectFixture(placeholder: Bool) async throws -> (file: URL, text: Data, model: AppModel) {
        let (root, model) = try await fixture(projects: [projectPath: "# Therapy\n"], files: [latest: "# Block\n"], entries: [:])
        XCTAssertTrue(try XCTUnwrap(model.project("Projects/Therapy")).entries.isEmpty)
        XCTAssertNil(model.errorMessage)
        let file = root.appendingPathComponent(projectPath)
        let text = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        if placeholder { try Data().write(to: MaterializedFile.placeholderURL(for: file)) }
        try model.granola.adopt(entries: ["new": entry(latest)])
        return (file, text, model)
    }

    func testAProjectFileStillDownloadingRaisesNoAlertAndTheScanAfterItsDownloadLinks() async throws {
        let (file, text, model) = try await evictedProjectFixture(placeholder: true)
        model.linkTherapyImportsToProject()
        // The alert shows while `errorMessage` is set.
        XCTAssertNil(model.errorMessage, "background housekeeping must not alert while iCloud is still downloading the project")
        XCTAssertNotEqual(model.errorTitle, "Couldn't Update Therapy Project")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "nothing may be written in place of the pending file")

        // iCloud delivers the file: the next scan links the session.
        try FileManager.default.removeItem(at: MaterializedFile.placeholderURL(for: file))
        try text.write(to: file)
        await model.refresh()
        XCTAssertEqual(model.project("Projects/Therapy")?.entries.map(\.target), [latest])
        XCTAssertNil(model.errorMessage)
    }

    func testAGenuineProjectFileFailureStillReports() async throws {
        let (_, _, model) = try await evictedProjectFixture(placeholder: false)
        model.linkTherapyImportsToProject()
        XCTAssertEqual(model.errorTitle, "Couldn't Update Therapy Project")
        XCTAssertNotNil(model.errorMessage)
    }

    func testMacBackgroundSyncLinksWithoutUnlockingTheApp() async throws {
        let (_, model) = try await fixture(projects: [projectPath: "# Therapy\n"], files: [latest: "# Block\n"],
                                           entries: ["new": entry(latest)], locked: true)
        XCTAssertTrue(model.lock.isLocked)
        XCTAssertTrue(model.project("Projects/Therapy")?.contains(latest) == true)
        XCTAssertTrue(model.lock.isLocked, "background project maintenance must not unlock the app")
    }
}
