import AppKit
import XCTest

/// Margin notes' requests (`MarginNotesController`) with a fake transport, and the app wiring:
/// a reply becomes boxes beside the open note, and a box click seeds the Claude tab.
@MainActor
final class MarginNotesControllerTests: XCTestCase {
    typealias Fixture = MarginParagraphsTests

    /// A transport that answers margin requests with one comment on paragraph 1 and records them;
    /// any other request (Library AI analysis) fails without being counted.
    @MainActor
    final class FakeClaude {
        var margins: [(system: String, input: String)] = []
        var active = 0
        var maxActive = 0
        var latency: Duration = .zero
        var comment = "You walk the long way when something is on your mind."

        var request: AIRequest {
            { [unowned self] system, input in
                guard system.contains(AIPrompts.marginRules) else { throw LibraryAIError.http(503) }
                self.margins.append((system, input))
                self.active += 1
                self.maxActive = max(self.maxActive, self.active)
                defer { self.active -= 1 }
                if self.latency > .zero { try await Task.sleep(for: self.latency) }
                return #"{"comments":[{"paragraph":1,"kind":"pattern","text":"\#(self.comment)","quote":""}]}"#
            }
        }
        var structured: AIStructuredRequest {
            let request = request
            return { system, input, _ in try await request(system, input) }
        }
    }

    private var directories: [URL] = []

    override func tearDown() {
        for url in directories { try? FileManager.default.removeItem(at: url) }
        directories = []
        super.tearDown()
    }

    private func temporaryDirectory(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        directories.append(url)
        return url
    }

    private final class Settings {
        var allowed = true
        var persona = AIPersona.default
        var model = "claude-sonnet-5-5"
    }

    private func controller(_ fake: FakeClaude, _ settings: Settings, directory: URL,
                            delay: Duration = .milliseconds(20)) -> MarginNotesController {
        let margins = MarginNotesController(delay: delay)
        margins.configure(requestProvider: { _ in fake.structured }, persona: { settings.persona },
                          model: { settings.model }, allowed: { settings.allowed })
        margins.load(directory: directory)
        return margins
    }

    func testOpeningRequestsOnceThenTheSavedFingerprintNeedsNoRequest() async throws {
        let dir = try temporaryDirectory("ec-margins-open")
        let fake = FakeClaude(), settings = Settings()
        let margins = controller(fake, settings, directory: dir)
        var changed: [String] = []
        margins.onChange = { changed.append($0) }
        margins.context = { _ in .init(folder: "Work", related: ["Plan: a summary"], themes: ["Money"]) }

        margins.noteOpened(path: Fixture.path, text: Fixture.note)
        XCTAssertTrue(fake.margins.isEmpty, "Nothing before the debounce")
        await margins.finishPending()
        XCTAssertEqual(fake.margins.count, 1)
        XCTAssertTrue(fake.margins[0].system.contains(AIPrompts.marginRules))
        XCTAssertTrue(fake.margins[0].input.contains("<note>\n[1] \(Fixture.first)"))
        XCTAssertTrue(fake.margins[0].input.contains("This note's folder: Work"))
        let first = try XCTUnwrap(MarginParagraphs.split(Fixture.note, path: Fixture.path).first)
        XCTAssertEqual(margins.comments[Fixture.path], [MarginComment(paragraphID: first.id, kind: .pattern, text: fake.comment, quote: nil)])
        XCTAssertEqual(changed.last, Fixture.path)
        let file = MarginNotesState.url(for: Fixture.path, in: dir)
        XCTAssertEqual(MarginNotesState.load(file, path: Fixture.path)?.comments, margins.comments[Fixture.path])
        XCTAssertFalse(margins.isWorking)
        XCTAssertNil(margins.errorCode)

        // Opened again (a new launch): the saved comments at once, and no request.
        let again = controller(fake, settings, directory: dir)
        again.noteOpened(path: Fixture.path, text: Fixture.note)
        XCTAssertEqual(again.comments[Fixture.path]?.count, 1, "Shown from disk before any request")
        await again.finishPending()
        XCTAssertEqual(fake.margins.count, 1, "Same paragraphs, model and persona: no request")
        // Saved with an edit that leaves every paragraph alone: still none.
        again.noteSaved(path: Fixture.path, text: Fixture.note + "\n\nshort")
        await again.finishPending()
        XCTAssertEqual(fake.margins.count, 1)
    }

    func testSavesWithinTheDebounceCoalesce() async throws {
        let dir = try temporaryDirectory("ec-margins-save")
        let fake = FakeClaude(), settings = Settings()
        let margins = controller(fake, settings, directory: dir, delay: .milliseconds(150))
        for n in 1...3 {
            margins.noteSaved(path: Fixture.path, text: Fixture.note + "\n\nEdit number \(n) adds a paragraph with more than twelve words in it, to be read.")
        }
        await margins.finishPending()
        XCTAssertEqual(fake.margins.count, 1, "Three saves in a row: one request")
        XCTAssertTrue(fake.margins[0].input.contains("Edit number 3"))
        XCTAssertFalse(fake.margins[0].input.contains("Edit number 2"))
    }

    func testANewerSaveCancelsARequestInFlight() async throws {
        let dir = try temporaryDirectory("ec-margins-inflight")
        let fake = FakeClaude(), settings = Settings()
        fake.latency = .milliseconds(200)
        let margins = controller(fake, settings, directory: dir, delay: .milliseconds(10))
        margins.noteSaved(path: Fixture.path, text: Fixture.note)
        for _ in 0..<100 where fake.margins.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(fake.margins.count, 1)
        let edited = Fixture.note.replacingOccurrences(of: "harbor", with: "river")
        margins.noteSaved(path: Fixture.path, text: edited)
        await margins.finishPending()
        XCTAssertEqual(fake.margins.count, 2)
        let saved = MarginNotesState.load(MarginNotesState.url(for: Fixture.path, in: dir), path: Fixture.path)
        let firstEdited = try XCTUnwrap(MarginParagraphs.split(edited, path: Fixture.path).first)
        XCTAssertEqual(saved?.comments.map(\.paragraphID), [firstEdited.id], "Only the newer reply is kept")
        XCTAssertTrue(margins.isFresh(path: Fixture.path, text: edited))
    }

    func testPersonaOrModelChangeAsksAgain() async throws {
        let dir = try temporaryDirectory("ec-margins-persona")
        let fake = FakeClaude(), settings = Settings()
        let margins = controller(fake, settings, directory: dir)
        margins.noteOpened(path: Fixture.path, text: Fixture.note)
        await margins.finishPending()
        XCTAssertEqual(fake.margins.count, 1)

        settings.persona = AIPersona(text: "Read like a historian.")
        margins.settingsChanged()
        await margins.finishPending()
        XCTAssertEqual(fake.margins.count, 2, "A new persona: the open note is asked again")
        XCTAssertTrue(fake.margins[1].system.contains("Read like a historian."))

        settings.model = "claude-haiku-5-5"
        margins.settingsChanged()
        await margins.finishPending()
        XCTAssertEqual(fake.margins.count, 3, "A new reading model too")

        margins.settingsChanged()
        await margins.finishPending()
        XCTAssertEqual(fake.margins.count, 3, "Nothing changed: no request")
    }

    func testLockOrLibraryAIOffPreventsRequests() async throws {
        let dir = try temporaryDirectory("ec-margins-lock")
        let fake = FakeClaude(), settings = Settings()
        settings.allowed = false
        let margins = controller(fake, settings, directory: dir)
        margins.noteOpened(path: Fixture.path, text: Fixture.note)
        await margins.finishPending()
        margins.sweep([("Other.md", Fixture.note)])
        await margins.finishSweep()
        XCTAssertTrue(fake.margins.isEmpty)

        // Allowed when the request was scheduled, not when it would start: dropped.
        settings.allowed = true
        margins.noteSaved(path: Fixture.path, text: Fixture.note)
        settings.allowed = false
        await margins.finishPending()
        XCTAssertTrue(fake.margins.isEmpty)
    }

    /// iOS asks only while the notes can be seen (`wanted`): nothing while unseen, one request once
    /// they can be, and seeing them again while that request runs neither restarts nor repeats it.
    func testUnwantedNotesAreNotAskedAboutUntilTheyCanBeSeen() async throws {
        let dir = try temporaryDirectory("ec-margins-wanted")
        let fake = FakeClaude(), settings = Settings()
        fake.latency = .milliseconds(60)
        let margins = controller(fake, settings, directory: dir)
        var seen = false
        margins.wanted = { _ in seen }
        margins.noteOpened(path: Fixture.path, text: Fixture.note)
        await margins.finishPending()
        margins.noteSaved(path: Fixture.path, text: Fixture.note)
        await margins.finishPending()
        XCTAssertTrue(fake.margins.isEmpty, "Unseen: no request")
        margins.wantedChanged()
        await margins.finishPending()
        XCTAssertTrue(fake.margins.isEmpty, "Still unseen: wantedChanged asks nothing")

        seen = true
        margins.wantedChanged()
        for _ in 0..<200 where fake.active == 0 { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertEqual(fake.active, 1, "In flight")
        margins.wantedChanged()   // seen again (the sheet opened over the column) while it runs
        await margins.finishPending()
        XCTAssertEqual(fake.margins.count, 1, "One request")
        XCTAssertEqual(margins.visibleComments(Fixture.path).map(\.text), [fake.comment], "Its reply is kept")

        margins.wantedChanged()
        await margins.finishPending()
        XCTAssertEqual(fake.margins.count, 1, "Fresh: nothing more")

        // Unseen by the time the debounce ends: dropped, and asked once seen again.
        margins.noteSaved(path: Fixture.path, text: Fixture.note + "\n\nA new paragraph long enough to count as prose for the margin notes engine today.")
        seen = false
        await margins.finishPending()
        XCTAssertEqual(fake.margins.count, 1)
        seen = true
        margins.wantedChanged()
        await margins.finishPending()
        XCTAssertEqual(fake.margins.count, 2)
    }

    func testSweepAsksOneNoteAtATimeAndSkipsFreshAndOpenNotes() async throws {
        let dir = try temporaryDirectory("ec-margins-sweep")
        let fake = FakeClaude(), settings = Settings()
        fake.latency = .milliseconds(20)
        let margins = controller(fake, settings, directory: dir)
        let notes = ["a.md", "b.md", "c.md", "d.md"].map { (path: $0, text: Fixture.note) }
        margins.noteOpened(path: "a.md", text: Fixture.note)
        await margins.finishPending()
        XCTAssertEqual(fake.margins.count, 1)

        margins.sweep(notes)
        margins.sweep(notes)  // already sweeping: carries on, no second sweep
        await margins.finishSweep()
        XCTAssertEqual(fake.margins.count, 4, "b, c and d; a is open and fresh")
        XCTAssertEqual(fake.maxActive, 1, "One request at a time")
        for note in notes {
            XCTAssertTrue(FileManager.default.fileExists(atPath: MarginNotesState.url(for: note.path, in: dir).path), note.path)
        }

        let later = controller(fake, settings, directory: dir)
        later.sweep(notes)
        await later.finishSweep()
        XCTAssertEqual(fake.margins.count, 4, "Fresh files on disk: no requests")

        // A sweep that stops because requests are no longer allowed leaves the next one free to start.
        settings.allowed = true
        let stopped = controller(fake, settings, directory: try temporaryDirectory("ec-margins-sweep-stop"))
        fake.latency = .milliseconds(50)
        stopped.sweep(notes)
        for _ in 0..<100 where fake.margins.count < 5 { try await Task.sleep(for: .milliseconds(5)) }
        settings.allowed = false
        await stopped.finishSweep()
        let afterStop = fake.margins.count
        XCTAssertEqual(afterStop, 5, "The request in flight is dropped and the sweep stops")
        settings.allowed = true
        stopped.sweep(notes)
        await stopped.finishSweep()
        XCTAssertEqual(fake.margins.count, afterStop + 4, "A later sweep runs")
    }

    func testLibraryChangeLockAndPauseCancelThroughLibraryAI() async throws {
        let root = try temporaryDirectory("ec-margins-library")
        let suite = "ec-margins-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let fake = FakeClaude()
        let ai = LibraryAIController(requestProvider: { _ in fake.request }, location: { $0.appendingPathComponent("support/index.json") },
                                     defaults: defaults, marginsDelay: .milliseconds(100))
        defer { ai.cancel() }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("support"), withIntermediateDirectories: true)
        try Data(#"{"enabled":true}"#.utf8).write(to: root.appendingPathComponent("support/settings.json"))
        ai.update(sheets: [], library: root, unlocked: true)
        XCTAssertTrue(ai.enabled)
        XCTAssertEqual(ai.marginsDirectory, root.appendingPathComponent("support/margins", isDirectory: true))

        ai.margins.noteOpened(path: Fixture.path, text: Fixture.note)
        let other = try temporaryDirectory("ec-margins-library-other")
        ai.update(sheets: [], library: other, unlocked: true)
        await ai.margins.finishPending()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(fake.margins.isEmpty, "A library change cancels the waiting request")

        ai.update(sheets: [], library: root, unlocked: true)
        ai.margins.noteOpened(path: Fixture.path, text: Fixture.note)
        ai.update(sheets: [], library: root, unlocked: false)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(fake.margins.isEmpty, "Locked (background work not allowed): no request")

        ai.update(sheets: [], library: root, unlocked: true)
        ai.margins.noteOpened(path: Fixture.path, text: Fixture.note)
        ai.stop()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(fake.margins.isEmpty, "Paused: no request")

        ai.refresh()
        await ai.margins.finishPending()
        XCTAssertEqual(fake.margins.count, 1, "Refresh resumes the open note")
        XCTAssertNotNil(MarginNotesState.load(MarginNotesState.url(for: Fixture.path, in: try XCTUnwrap(ai.marginsDirectory)), path: Fixture.path))
    }

    /// After the sweep a library open owes, a Library AI pass that changed nothing sweeps no note,
    /// and a pass after one note changed looks at that note alone (2026-11-14: every pass walked
    /// and hashed every note on the main actor).
    func testAPassThatChangedNothingSweepsNoNote() async throws {
        let root = try temporaryDirectory("ec-margins-noop")
        let suite = "ec-margins-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let fake = FakeClaude()
        let margin = fake.request
        func encode<T: Encodable>(_ value: T) -> String { String(decoding: (try? JSONEncoder().encode(value)) ?? Data(), as: UTF8.self) }
        let request: AIRequest = { system, input in
            if system.contains(AIPrompts.marginRules) { return try await margin(system, input) }
            if system.contains("Propose the themes") { return #"{"themes":[{"name":"Shared","explanation":"S","noteCount":2}]}"# }
            if system.contains("Merge them into ONE") { return #"{"folders":[{"name":"Shared","explanation":"S"}]}"# }
            if system.contains("Put EACH note") {
                let rows = (try? JSONSerialization.jsonObject(with: Data(input.utf8)) as? [[String: String]]) ?? []
                return encode(["assignments": rows.map { ["id": $0["id"] ?? "", "folder": "Shared"] }])
            }
            if system.contains("Summarize EACH") {
                let sources = (try? JSONDecoder().decode([AIChunk].self, from: Data(input.utf8))) ?? []
                return encode(["summaries": sources.map { AIChunkSummary(id: $0.id, summary: $0.text, evidence: []) }])
            }
            return #"{"ids":[]}"#
        }
        let ai = LibraryAIController(requestProvider: { _ in request }, location: { $0.appendingPathComponent("support/index.json") },
                                     defaults: defaults, passDelay: .milliseconds(20), marginsDelay: .milliseconds(20))
        defer { ai.cancel() }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("support"), withIntermediateDirectories: true)
        try Data(#"{"enabled":true}"#.utf8).write(to: root.appendingPathComponent("support/settings.json"))
        var notes = (1...12).map { n in
            SheetMeta(path: "note-\(n).md", title: "Note \(n)", excerpt: "", mtime: Date(timeIntervalSince1970: Double(n)), group: "",
                      content: "# Note \(n)\n\nA long walk on day \(n) about the plan, the budget and what we keep putting off until next week.")
        }
        func pass(_ change: () -> Void) async throws {
            let passes = ai.finishedPasses
            change()
            for _ in 0..<500 where ai.finishedPasses == passes { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertGreaterThan(ai.finishedPasses, passes, "a pass ran")
            await ai.margins.finishSweep()
        }
        try await pass { ai.update(sheets: notes, library: root, unlocked: true) }
        XCTAssertEqual(ai.margins.sweepVisits, 12, "a library open looks at every note once")
        XCTAssertEqual(fake.margins.count, 12)
        XCTAssertFalse(ai.margins.owesFullSweep)

        // The lock and back: an up-to-date pass. Nothing changed, so no note is looked at.
        try await pass {
            ai.update(sheets: notes, library: root, unlocked: false)
            ai.update(sheets: notes, library: root, unlocked: true)
        }
        XCTAssertEqual(ai.margins.sweepVisits, 12, "a pass that changed nothing sweeps nothing")
        XCTAssertEqual(fake.margins.count, 12)

        // One note edited: the pass analyses it, and the sweep looks at that note alone.
        notes[3].content += "\n\nA new paragraph about the lease, the landlord and whether we should stay another year here."
        try await pass { ai.update(sheets: notes, library: root, unlocked: true) }
        XCTAssertEqual(ai.margins.sweepVisits, 13, "only the changed note")
        XCTAssertEqual(fake.margins.count, 13)
        XCTAssertTrue(fake.margins.last?.input.contains("the lease") == true)

        // A new reading persona owes every note a look again.
        ai.setPersona(AIPersona(text: "Read as a careful editor."))
        try await pass {
            ai.update(sheets: notes, library: root, unlocked: false)
            ai.update(sheets: notes, library: root, unlocked: true)
        }
        XCTAssertEqual(ai.margins.sweepVisits, 25, "settings changed: every note again")
    }

    /// A library's saved margin notes are read in one background pass; a note opened before it
    /// finishes is read on its own and keeps what it read.
    func testSavedMarginNotesAreReadInOneBackgroundPass() async throws {
        let dir = try temporaryDirectory("ec-margins-preload")
        let fake = FakeClaude(), settings = Settings()
        let first = controller(fake, settings, directory: dir)
        first.noteOpened(path: Fixture.path, text: Fixture.note)
        await first.finishPending()
        XCTAssertEqual(fake.margins.count, 1)
        let saved = try XCTUnwrap(first.comments[Fixture.path])

        let second = controller(fake, settings, directory: dir)
        await second.finishPreload()
        XCTAssertEqual(second.comments[Fixture.path], saved, "read without opening the note")
        XCTAssertTrue(second.isFresh(path: Fixture.path, text: Fixture.note))
        XCTAssertFalse(second.isFresh(path: "never.md", text: "# Never\n\nAsked about."), "no file: stale, with no read")
    }

    /// The app: opening a note shows Claude's reply beside it; a box click seeds the Claude tab.
    func testOpeningANoteShowsItsMarginNotesAndAClickOpensItsConversation() async throws {
        let defaultsStandard = UserDefaults.standard
        let savedFocus = defaultsStandard.object(forKey: AppModel.focusKey)
        let savedMargins = defaultsStandard.object(forKey: AppModel.marginsVisibleKey)
        defer {
            defaultsStandard.set(savedFocus, forKey: AppModel.focusKey)
            defaultsStandard.set(savedMargins, forKey: AppModel.marginsVisibleKey)
        }
        defaultsStandard.set(false, forKey: AppModel.focusKey)
        defaultsStandard.removeObject(forKey: AppModel.marginsVisibleKey)

        let root = try temporaryDirectory("ec-margins-app")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Work"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("support"), withIntermediateDirectories: true)
        try Data(Fixture.note.utf8).write(to: root.appendingPathComponent(Fixture.path))
        try Data(#"{"enabled":true}"#.utf8).write(to: root.appendingPathComponent("support/settings.json"))
        let suite = "ec-margins-app-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let fake = FakeClaude()
        let ai = LibraryAIController(requestProvider: { _ in fake.request }, location: { $0.appendingPathComponent("support/index.json") },
                                     defaults: defaults, marginsDelay: .milliseconds(20))
        defer { ai.cancel(); ai.margins.cancel() }
        let granola = GranolaController(clientProvider: { nil }, ledgerURL: root.appendingPathComponent("support/granola.json"))
        let model = AppModel(lock: AppLock(enabled: false), granola: granola,
                             connectionURL: { $0.appendingPathComponent("support/connections.json") }, libraryAI: ai)
        let stage = MarginOverlayTests.stage("", controller: model.editor, width: 1000)
        defer { stage.close() }
        await model.openLibrary(root, persist: false)
        for _ in 0..<100 where model.snapshot.sheets.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(ai.enabled)
        XCTAssertTrue(model.marginColumn)
        model.selectedSheet = Fixture.path
        XCTAssertEqual(model.editor.text, Fixture.note)
        await ai.margins.finishPending()
        XCTAssertEqual(fake.margins.count, 1)
        XCTAssertEqual(model.editor.marginNotes.count, 1, "The reply is beside the open note")
        let note = try XCTUnwrap(model.editor.marginNotes.first)
        XCTAssertEqual(note.comment, fake.comment)
        XCTAssertEqual((Fixture.note as NSString).substring(with: note.range), Fixture.first)
        stage.layout()
        XCTAssertFalse(stage.overlay.isHidden, "1000 pt pane: the column made room")

        let box = try XCTUnwrap(stage.box(note.id))
        XCTAssertNil(ai.exchange.answer)
        XCTAssertTrue(box.accessibilityPerformPress())
        // A click opens its conversation in the margin, the comment as the first turn (2026-10-16).
        let thread = try XCTUnwrap(model.threads.focusedID.flatMap { model.threads.thread($0) })
        XCTAssertEqual(thread.turns.map(\.text), [fake.comment])
        XCTAssertEqual(thread.quote, Fixture.first, "about the box's paragraph")
        XCTAssertNil(ai.exchange.answer, "the Claude tab is not involved")
        XCTAssertTrue(model.editor.marginNotes.isEmpty, "the box gives way to its conversation")
        XCTAssertNil(model.conversations.activeConversation, "No library conversation is stored")
        model.threads.collapse()
        XCTAssertEqual(model.editor.marginNotes.count, 1, "never sent: the box is back")

        // Another note: its own comments only.
        try Data("# Other\n\nSynthetic.".utf8).write(to: root.appendingPathComponent("Work/other.md"))
        await model.refresh()
        model.selectedSheet = "Work/other.md"
        XCTAssertTrue(model.editor.marginNotes.isEmpty)
    }
}
