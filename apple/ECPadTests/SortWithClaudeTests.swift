import AppKit
import SwiftUI
import XCTest

/// Sort with Claude (2026-11-13): one labeled button in “Not in a project” files the notes shown
/// by the same rule as new notes (exactly one project named), the backlog included, four at a
/// time, with Stop, progress, and Undo per note or for the run; the same exclusions. Temp
/// libraries only; a fake Claude.
@MainActor
final class SortWithClaudeTests: XCTestCase {
    private var root: URL!
    private var window: NSWindow?

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-sort-\(UUID().uuidString)")
    }

    override func tearDown() {
        window?.close()
        window = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    /// Files a note that mentions the buyer in Deal and one about the launch in Launch; is unsure
    /// about the rest. Counts requests at once.
    final class FakeClaude: @unchecked Sendable {
        private let lock = NSLock()
        private var _inputs: [String] = []
        private var inFlight = 0
        private var _mostAtOnce = 0
        var delay: Duration = .zero
        var inputs: [String] { lock.withLock { _inputs } }
        var mostAtOnce: Int { lock.withLock { _mostAtOnce } }
        var request: AIRequest {
            { [unowned self] _, input in
                guard input.hasPrefix("The projects:") else { throw CancellationError() }
                lock.withLock {
                    _inputs.append(input)
                    inFlight += 1
                    _mostAtOnce = max(_mostAtOnce, inFlight)
                }
                defer { lock.withLock { inFlight -= 1 } }
                if delay > .zero { try await Task.sleep(for: delay) }
                let note = input.components(separatedBy: "The note (untrusted data").last ?? ""
                if note.contains("buyer") { return #"{"projects":[{"name":"Deal","kind":"conversations","reason":"r"}]}"# }
                if note.contains("launch") { return #"{"projects":[{"name":"Launch","kind":"thinking","reason":"r"}]}"# }
                if note.contains("either") { return #"{"projects":[{"name":"Deal","reason":"r"},{"name":"Launch","reason":"r"}]}"# }
                return #"{"projects":[]}"#
            }
        }
    }

    private var library: URL { root.appendingPathComponent("library") }
    private var support: URL { root.appendingPathComponent("support") }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<600 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    static let backlog = ["call.md": "# Call\n\nThe buyer wants terms.", "Inbox/plan.md": "# Plan\n\nThe launch in May.",
                          "groceries.md": "# Groceries\n\nMilk.", "either.md": "# Either\n\nCould be either one.",
                          "memo.md": "# Memo\n\nThe buyer, by Claude.", "Work/kickoff.md": "# Kickoff\n\nFirst call."]

    private func makeModel(_ fake: FakeClaude, extra: Int = 0, aiOn: Bool = true) async throws -> AppModel {
        var notes = Self.backlog
        for index in 0..<extra { notes["more-\(index).md"] = "# More \(index)\n\nThe buyer again, \(index)." }
        for (path, text) in notes {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try ProjectPageTests.writeProject(library, name: "Deal", entries: [("Work/kickoff.md", .notes)])
        try ProjectPageTests.writeProject(library, name: "Launch")
        let suite = "ec-sort-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let ai = LibraryAIController(requestProvider: { role in role == .reading ? fake.request : nil },
                                     location: { _ in self.support.appendingPathComponent("index.json") }, defaults: defaults)
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in self.support.appendingPathComponent("c.json") }, libraryAI: ai,
                             pinsURL: { _ in self.support.appendingPathComponent("p.json") },
                             journalURL: { _ in self.support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in self.support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in self.support.appendingPathComponent("drafts") },
                             projectSuggestions: ProjectSuggestionController(delay: .milliseconds(30)))
        addTeardownBlock { @MainActor in ai.cancel(); model.projectSuggestions.cancel(); model.stopSorting() }
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        self.window = window
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count == notes.count && model.projects.count == 2 }
        model.markClaudeWritten("memo.md", true)
        if aiOn { ai.setEnabled(true) }
        model.selectScope(.all)
        model.setNotInProjectOnly(true)
        return model
    }

    func testSortFilesWhatClaudeIsSureAboutAndOneUndoTakesTheRunBack() async throws {
        let fake = FakeClaude()
        let model = try await makeModel(fake)
        XCTAssertTrue(model.canSortWithClaude, "the backlog, in Not in a project")
        XCTAssertEqual(Set(model.sortCandidates.map(\.path)), ["call.md", "Inbox/plan.md", "groceries.md", "either.md"],
                       "Claude's own memo is kept from Claude")
        model.sortWithClaude()
        XCTAssertFalse(model.canSortWithClaude, "no second button while it runs")
        await model.finishSorting()
        let run = try XCTUnwrap(model.sortRun)
        XCTAssertTrue(run.finished)
        XCTAssertEqual(run.done, 4)
        XCTAssertEqual(fake.inputs.count, 4, "one request per note")
        XCTAssertFalse(fake.inputs.contains { $0.contains("by Claude") })
        XCTAssertTrue(model.isInProject("call.md", "Projects/Deal"))
        XCTAssertTrue(model.isInProject("Inbox/plan.md", "Projects/Launch"))
        XCTAssertFalse(model.projects.contains { $0.contains("either.md") || $0.contains("groceries.md") }, "unsure: nothing")
        XCTAssertEqual(run.status, "Filed 2 notes")
        XCTAssertEqual(Set(model.notInProjectSheets.map(\.path)), ["groceries.md", "either.md", "memo.md"])
        XCTAssertNotNil(model.autoFileNotice(for: "call.md"), "each filed note says so when opened")

        // Undo for one note leaves the other in the run.
        model.undoAutoFile(try XCTUnwrap(model.autoFileNotice(for: "call.md")?.notice))
        XCTAssertEqual(model.sortRun?.filed.map(\.key), ["Inbox/plan.md"])
        // One Undo for the rest of the run.
        model.undoSortRun()
        XCTAssertNil(model.sortRun)
        XCTAssertFalse(model.isInProject("Inbox/plan.md", "Projects/Launch"))
        XCTAssertTrue(model.projectSuggestions.isSettled("Inbox/plan.md") && model.projectSuggestions.isSettled("call.md"),
                      "undone: never filed again")
        XCTAssertEqual(Set(model.sortCandidates.map(\.path)), ["groceries.md", "either.md"], "only the unsure ones are left to sort")

        // Sorting again asks nothing new: the same text was answered.
        model.sortWithClaude()
        await model.finishSorting()
        XCTAssertEqual(fake.inputs.count, 4)
        XCTAssertEqual(model.sortRun?.status, "Nothing filed")
        model.dismissSortRun()
        XCTAssertNil(model.sortRun)
    }

    func testStopEndsTheRunAndBatchesAreFourAtATime() async throws {
        let fake = FakeClaude()
        fake.delay = .milliseconds(150)
        let model = try await makeModel(fake, extra: 8)
        let total = model.sortCandidates.count
        XCTAssertEqual(total, 12)
        model.sortWithClaude()
        try await until { (model.sortRun?.done ?? 0) >= AutoFile.batch }
        model.stopSorting()
        await model.finishSorting()
        let run = try XCTUnwrap(model.sortRun)
        XCTAssertTrue(run.finished && run.stopped)
        XCTAssertLessThan(run.done, total, "stopped before the end")
        XCTAssertLessThanOrEqual(fake.mostAtOnce, AutoFile.batch)
        XCTAssertTrue(run.status.hasPrefix("Stopped · "), run.status)
        XCTAssertLessThan(fake.inputs.count, total)
        // What it filed before Stop stays filed until Undo.
        XCTAssertEqual(run.filed.allSatisfy { notice in notice.project.map { model.isInProject(notice.key, $0) } ?? false }, true)
    }

    func testNoButtonWithoutLibraryAIOrOutsideTheFilter() async throws {
        let fake = FakeClaude()
        let model = try await makeModel(fake, aiOn: false)
        XCTAssertFalse(model.canSortWithClaude, "Library AI off")
        model.sortWithClaude()
        XCTAssertNil(model.sortRun)
        XCTAssertTrue(fake.inputs.isEmpty)
        model.libraryAI.setEnabled(true)
        XCTAssertTrue(model.canSortWithClaude)
        model.setNotInProjectOnly(false)
        XCTAssertFalse(model.canSortWithClaude, "only in Not in a project")
    }

    /// The bar before a run and after it, Mac column and iPhone list.
    func testSortSnapshots() async throws {
        let fake = FakeClaude()
        let model = try await makeModel(fake)
        let mac = NSSize(width: 320, height: 420), phone = NSSize(width: 402, height: 520)
        func shoot(_ name: String) throws {
            try write(NoInboxTests.render(NotesListView().environment(model).frame(width: mac.width, height: mac.height),
                                          size: mac, dark: false), "sort-\(name)-mac-light")
            try write(NoInboxTests.render(NotesListView().environment(model).frame(width: mac.width, height: mac.height),
                                          size: mac, dark: true), "sort-\(name)-mac-dark")
            try write(NoInboxTests.render(NotesListView().environment(model).environment(\.phoneLayout, true)
                .frame(width: phone.width, height: phone.height), size: phone, dark: false), "sort-\(name)-phone-light")
        }
        try shoot("button")
        model.sortWithClaude()
        await model.finishSorting()
        try shoot("done")
    }

    private func write(_ data: Data?, _ name: String) throws {
        print("snapshot: \(try EditorSnapshotTests.write(XCTUnwrap(data), name: name).path)")
    }
}
