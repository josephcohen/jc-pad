import XCTest

@MainActor
final class NoteHistoryTests: XCTestCase {
    final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        func advance(_ seconds: TimeInterval) { now.addTimeInterval(seconds) }
    }

    private var root: URL!
    private var clock: Clock!
    private var history: NoteHistoryStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("note-history-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        clock = Clock()
        history = NoteHistoryStore(library: root, deviceName: "Test Mac", now: { self.clock.now }, coordinatesFiles: false)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// A version's word count is counted without a string per word and gives the same number as
    /// the word diff's tokens (2026-11-14), on varied text: punctuation, apostrophes, accents,
    /// scripts without spaces, emoji, combining marks, characters outside the BMP, line breaks.
    func testWordCountMatchesTheTokensOnVariedText() throws {
        func tokens(_ text: String) -> Int {
            text.components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'’")).inverted).filter { !$0.isEmpty }.count
        }
        var samples = ["", " ", "one", "  leading and trailing  ", "don't stop’n 'quoted'", "e-mail co-op re:do", "naïve café résumé",
                       "Straße ÆØÅ", "日本語のテキスト 中文 한국어", "emoji 😀 test 👩‍👩‍👧 done 🇨🇦", "combining e\u{301}t\u{301}e a\u{20DD}",
                       "math 𝐀𝐁𝐂 bold 𝟙𝟚", "x²+y³=z¹ ½", "tab\tsep\nnew\r\nline\u{2028}sep", "١٢٣ عربي עברית",
                       "hyphen‐dash—em–en", "under_score snake_case", "#heading **bold** `code` [link](https://x.y/z?q=1)",
                       "ⅫⅪ roman", "\u{200B}zero\u{200B}width\u{FEFF}", "ﬁ ligature ǅ", "123 4.5 6,7", "'''", "’’ ’a’"]
        samples.append(try String(contentsOf: BenchmarkLibrary.root.appendingPathComponent(BenchmarkLibrary.bigNote), encoding: .utf8))
        samples.append(TranscriptPerformanceTests.note(sessions: 3, transcript: 5_000))
        // Random strings over a mixed alphabet.
        let alphabet = Array("ab Z9'’-_.,\n\té日😀𝐀\u{301}²ⅫΩж")
        var state: UInt64 = 0x5EED
        for _ in 0..<300 {
            var text = ""
            for _ in 0..<40 {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                text.append(alphabet[Int((state >> 33) % UInt64(alphabet.count))])
            }
            samples.append(text)
        }
        for text in samples { XCTAssertEqual(NoteHistoryDiff.wordCount(text), tokens(text), text.prefix(80).debugDescription) }
    }

    func testEditingSessionUpdatesInPlaceThenAGapStartsANewSnapshot() throws {
        let first = try XCTUnwrap(history.snapshot(path: "Notes/Day.md", text: "one", reason: .edit))
        clock.advance(60)
        let updated = try XCTUnwrap(history.snapshot(path: "Notes/Day.md", text: "one two", reason: .edit))
        XCTAssertEqual(updated.id, first.id)
        XCTAssertEqual(try history.versions(for: "Notes/Day.md").count, 1)
        XCTAssertEqual(try history.content(path: "Notes/Day.md", versionID: first.id), "one two")

        clock.advance(601)
        let next = try XCTUnwrap(history.snapshot(path: "Notes/Day.md", text: "one two three", reason: .edit))
        XCTAssertNotEqual(next.id, first.id)
        XCTAssertEqual(try history.versions(for: "Notes/Day.md").count, 2)
    }

    func testForcedSnapshotsHaveLabelsAndIdenticalTextIsNeverStoredTwice() throws {
        let beforeClaude = try XCTUnwrap(history.snapshot(path: "Note.md", text: "original", reason: .beforeClaudeEdit))
        XCTAssertEqual(beforeClaude.label, "Before Claude edit")
        XCTAssertNil(try history.snapshot(path: "Note.md", text: "original", reason: .beforeRestore))
        clock.advance(1)
        let beforeRestore = try XCTUnwrap(history.snapshot(path: "Note.md", text: "changed", reason: .beforeRestore))
        XCTAssertEqual(beforeRestore.label, "Before restore")
        clock.advance(1)
        let external = try XCTUnwrap(history.snapshot(path: "Note.md", text: "elsewhere", reason: .externalChange("iPhone")))
        XCTAssertEqual(external.label, "From iPhone")
        XCTAssertEqual(try history.versions(for: "Note.md").count, 3)
    }

    func testRetentionThinsByHourDayAndWeekKeepsNamedVersionsAndCapsOrdinaryOnes() throws {
        let calendar = Calendar(identifier: .gregorian)
        let now = clock.now
        var versions: [NoteHistoryVersion] = []
        for offset in stride(from: 0, through: 110 * 24 * 60 * 60, by: 20 * 60) {
            let date = now.addingTimeInterval(-TimeInterval(offset))
            versions.append(NoteHistoryVersion(id: "v\(offset)", timestamp: date, device: "Mac", wordCount: 1,
                                               label: nil, pinned: false, reason: .edit, contentHash: "\(offset)"))
        }
        let named = NoteHistoryVersion(id: "named", timestamp: calendar.date(byAdding: .year, value: -2, to: now)!, device: "Mac",
                                       wordCount: 1, label: "First draft", pinned: true, reason: .edit, contentHash: "named")
        versions.append(named)

        let kept = NoteHistoryRetention.kept(versions, now: now, calendar: calendar)
        XCTAssertTrue(kept.contains(named))
        XCTAssertLessThanOrEqual(kept.filter { !$0.pinned }.count, 300)
        XCTAssertEqual(kept.filter { now.timeIntervalSince($0.timestamp) < 24 * 60 * 60 }.count,
                       versions.filter { now.timeIntervalSince($0.timestamp) < 24 * 60 * 60 }.count)
        let days = kept.filter { (7 * 24 * 60 * 60)..<(90 * 24 * 60 * 60) ~= now.timeIntervalSince($0.timestamp) }
        XCTAssertEqual(Set(days.map { calendar.startOfDay(for: $0.timestamp) }).count, days.count)
    }

    func testStableHistoryFollowsRenameMoveAndTrashThenEmptyTrashDeletesIt() throws {
        let first = try XCTUnwrap(history.snapshot(path: "Note.md", text: "one", reason: .edit))
        try history.remap(from: "Note.md", to: "Folder/Renamed.md")
        XCTAssertEqual(try history.versions(for: "Folder/Renamed.md").map(\.id), [first.id])
        XCTAssertTrue(try history.versions(for: "Note.md").isEmpty)
        try history.remap(from: "Folder", to: ".trash/Folder", descendants: true)
        XCTAssertEqual(try history.content(path: ".trash/Folder/Renamed.md", versionID: first.id), "one")
        try history.clearTrash()
        XCTAssertTrue(try history.versions(for: ".trash/Folder/Renamed.md").isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: history.root.path), "empty history root is removed")
    }

    /// Every autosave snapshots the note. Finding its history read and decoded every note's
    /// index (under a file coordinator) on the main thread: 40-78 ms per save for 28 histories in the
    /// iPhone Simulator (2026-10-31), growing with every note ever edited. It reads one index now.
    func testASnapshotDoesNotReadEveryNotesHistory() throws {
        func perSnapshot() throws -> Double {
            let start = CFAbsoluteTimeGetCurrent()
            for i in 0..<20 {
                clock.advance(5)
                try history.snapshot(path: "Notes/Open.md", text: "draft \(i)", reason: .edit)
            }
            return (CFAbsoluteTimeGetCurrent() - start) / 20
        }
        try history.snapshot(path: "Notes/Open.md", text: "start", reason: .edit)
        let alone = try perSnapshot()
        let other = NoteHistoryStore(library: root, deviceName: "Other", now: { self.clock.now }, coordinatesFiles: false)
        for i in 0..<400 { try other.snapshot(path: "Archive/note-\(i).md", text: "text \(i)", reason: .edit) }
        let among = try perSnapshot()
        XCTAssertLessThan(among, alone * 4 + 0.001, "a snapshot read other notes' history: \(among * 1000) ms vs \(alone * 1000) ms")
        XCTAssertEqual(try history.versions(for: "Notes/Open.md").count, 1, "one editing session")
        XCTAssertEqual(try history.versions(for: "Archive/note-7.md").count, 1)
    }

    /// The remembered folder is checked on use: another device's rename, or its history removed.
    func testARememberedHistoryFollowsChangesFromAnotherDevice() throws {
        let first = try XCTUnwrap(history.snapshot(path: "Note.md", text: "one", reason: .edit))
        let other = NoteHistoryStore(library: root, deviceName: "Other", now: { self.clock.now }, coordinatesFiles: false)
        try other.remap(from: "Note.md", to: "Renamed.md")
        XCTAssertTrue(try history.versions(for: "Note.md").isEmpty, "renamed elsewhere")
        XCTAssertEqual(try history.versions(for: "Renamed.md").map(\.id), [first.id])
        try other.remap(from: "Renamed.md", to: ".trash/Renamed.md")
        try other.clearTrash()
        clock.advance(700)
        let fresh = try XCTUnwrap(history.snapshot(path: "Renamed.md", text: "two", reason: .edit), "a new history after the old one was removed")
        XCTAssertEqual(try history.versions(for: "Renamed.md").map(\.id), [fresh.id])
    }

    func testNamingPinsAVersionAndPersistsTheLabel() throws {
        let version = try XCTUnwrap(history.snapshot(path: "Note.md", text: "one", reason: .edit))
        try history.name(path: "Note.md", versionID: version.id, label: "Opening")
        let named = try XCTUnwrap(history.versions(for: "Note.md").first)
        XCTAssertEqual(named.label, "Opening")
        XCTAssertTrue(named.pinned)
    }

    func testWordDiffReportsAndMarksAddedAndRemovedWords() {
        let diff = NoteHistoryDiff.make(version: "The small red fox", current: "The quick red fox jumps")
        XCTAssertEqual(diff.addedWords, 2)
        XCTAssertEqual(diff.removedWords, 1)
        XCTAssertTrue(diff.segments.contains { $0.kind == .added && $0.text == "quick" })
        XCTAssertTrue(diff.segments.contains { $0.kind == .removed && $0.text == "small" })
        XCTAssertEqual(diff.summary, "+2 / −1 words")
    }

    func testOpenAsNewNoteUsesTheVersionDateAndAHeadingInUnfiled() {
        let date = Calendar(identifier: .gregorian).date(from: DateComponents(timeZone: TimeZone(secondsFromGMT: 0), year: 2026, month: 6, day: 15))!
        let content = NoteHistoryDocument.openAsNewContent(version: "# Original\n\nOld words.",
                                                           currentTitle: "Plan", date: date,
                                                           locale: Locale(identifier: "en_US"),
                                                           timeZone: TimeZone(secondsFromGMT: 0)!)
        XCTAssertEqual(content, "# Plan (Jun 15 version)\n\nOld words.")
    }

    func testRestoreIsOneUndoStepAndSnapshotsTheCurrentTextFirst() async throws {
        let library = root.appendingPathComponent("Restore", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try Data("# Note\n\nCurrent words.".utf8).write(to: library.appendingPathComponent("Note.md"))
        let seeded = NoteHistoryStore(library: library, deviceName: "Test Mac", coordinatesFiles: false)
        let old = try XCTUnwrap(seeded.snapshot(path: "Note.md", text: "# Note\n\nEarlier words.", reason: .externalChange("iPhone")))
        let model = testModel(root: library)
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        // Restore edits through the editor's text view, as in the app.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroll = model.editor.makeScrollView()
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        defer { withExtendedLifetime(window) {} }
        await model.openLibrary(library, persist: false)
        for _ in 0..<200 where model.snapshot.sheets.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        model.selectedSheet = "Note.md"
        // The note opens asynchronously; restore acts on the open note.
        for _ in 0..<300 where model.openSheet?.path != "Note.md" || model.editor.text.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        model.openHistory()
        model.selectHistoryVersion(old.id)
        model.restoreHistoryVersion()

        XCTAssertEqual(model.editor.text, "# Note\n\nEarlier words.")
        XCTAssertEqual(model.editor.textView?.undoManager?.undoActionName, "Restore Version")
        let versions = try seeded.versions(for: "Note.md")
        let before = try XCTUnwrap(versions.first { $0.label == "Before restore" })
        XCTAssertEqual(try seeded.content(path: "Note.md", versionID: before.id), "# Note\n\nCurrent words.")
        model.editor.textView?.undoManager?.undo()
        XCTAssertEqual(model.editor.text, "# Note\n\nCurrent words.")
    }

    func testOpenVersionAsNewNoteCreatesItInUnfiled() async throws {
        let library = root.appendingPathComponent("OpenNew", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try Data("# Plan\n\nCurrent.".utf8).write(to: library.appendingPathComponent("Plan.md"))
        let seeded = NoteHistoryStore(library: library, deviceName: "Test Mac", coordinatesFiles: false)
        let old = try XCTUnwrap(seeded.snapshot(path: "Plan.md", text: "# Plan\n\nEarlier.", reason: .externalChange("iPhone")))
        let model = testModel(root: library)
        await model.openLibrary(library, persist: false)
        for _ in 0..<200 where model.snapshot.sheets.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        model.selectedSheet = "Plan.md"
        model.openHistory()
        model.selectHistoryVersion(old.id)
        model.openHistoryVersionAsNewNote()
        for _ in 0..<200 where model.snapshot.sheets.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        let created = try XCTUnwrap(model.snapshot.sheets.first { $0.path != "Plan.md" })
        XCTAssertTrue(created.group.isEmpty)
        XCTAssertTrue(created.title.hasPrefix("Plan ("))
        XCTAssertTrue(created.title.hasSuffix(" version)"))
    }

    /// An autosave's version is written on the history queue, off the main thread, in save order,
    /// and whatever reads history afterwards (the History pane, a move) sees every save made before
    /// it (2026-11-14).
    func testAutosavedVersionsAreQueuedInOrderAndReadersSeeThem() async throws {
        let library = root.appendingPathComponent("Queued", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try Data("# Note\n\nStart.".utf8).write(to: library.appendingPathComponent("Note.md"))
        let model = testModel(root: library)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroll = model.editor.makeScrollView()
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        defer { withExtendedLifetime(window) {} }
        await model.openLibrary(library, persist: false)
        for _ in 0..<200 where model.snapshot.sheets.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        model.selectedSheet = "Note.md"
        for _ in 0..<300 where model.openSheet?.path != "Note.md" || model.editor.text.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let tv = try XCTUnwrap(model.editor.textView)

        // Saves in quick succession: each queues its version; none is written on the main thread.
        var saved: [String] = []
        for word in [" one", " two", " three", " four"] {
            tv.insertText(word, replacementRange: NSRange(location: (model.editor.text as NSString).length, length: 0))
            model.flushSave()
            saved.append(model.editor.text)
        }
        XCTAssertEqual(try String(contentsOf: library.appendingPathComponent("Note.md"), encoding: .utf8), saved.last)

        // The pane reads after the queued writes: one editing session, holding the last save.
        model.openHistory()
        XCTAssertEqual(model.historyVersions.count, 1)
        XCTAssertEqual(model.selectedHistoryText, saved.last)
        XCTAssertEqual(model.historyVersions.first?.wordCount, NoteHistoryDiff.wordCount(saved.last ?? ""))

        // A later save, then a drain (what quitting does): its version is the newest on disk.
        tv.insertText(" five", replacementRange: NSRange(location: (model.editor.text as NSString).length, length: 0))
        model.flushSave()
        NoteHistoryQueue.shared.drain()
        let store = NoteHistoryStore(library: library, deviceName: "Test Mac", coordinatesFiles: false)
        let versions = try store.versions(for: "Note.md")
        XCTAssertEqual(try store.content(path: "Note.md", versionID: try XCTUnwrap(versions.first).id), model.editor.text)
    }

    private func testModel(root: URL) -> AppModel {
        let ai = LibraryAIController(requestProvider: { nil }, location: { $0.appendingPathComponent("support/index.json") })
        let granola = GranolaController(clientProvider: { nil }, ledgerURL: root.appendingPathComponent("support/granola.json"))
        return AppModel(lock: AppLock(enabled: false), granola: granola,
                        connectionURL: { $0.appendingPathComponent("support/connections.json") }, libraryAI: ai,
                        historyStore: { NoteHistoryStore(library: $0, accessRoot: $1, deviceName: "Test Mac", coordinatesFiles: false) },
                        saveLibraryLocation: { _, _ in })
    }
}

extension NoteHistoryStore {
    /// What a reader in the app sees (`NoteHistoryQueue`): the versions once every autosave version
    /// queued before the call is written.
    func versionsAfterQueue(for path: String) throws -> [NoteHistoryVersion] {
        NoteHistoryQueue.shared.drain()
        return try versions(for: path)
    }
}
