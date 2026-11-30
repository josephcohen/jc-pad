import AppIntents
import AppKit
import SwiftUI
import XCTest

/// One tap to record on the iPhone: the floating mic's placement, `recordVoiceMemo(to:)`, and
/// `RecordVoiceMemoIntent` (Shortcuts, Spotlight, the Action Button) opening the recording screen
/// already recording into the default destination, waiting while EC Pad is locked or in the
/// background. A fake recorder (never the microphone), a temp library.
@MainActor
final class VoiceShortcutTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-voice-shortcut-\(UUID().uuidString)")
    }

    override func tearDown() {
        VoiceShortcutInbox.model = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    /// A fresh library each call (journal.md, garden.md), the journal designated when asked, `open`
    /// opened (else the app opens the last or first note itself).
    private func makeModel(lock: AppLock? = nil, journal: Bool, open: String? = "garden.md") async throws -> (AppModel, VoiceMemoTests.FakeRecorder) {
        let base = root.appendingPathComponent(UUID().uuidString)
        let library = base.appendingPathComponent("library"), support = base.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try Data("# Journal\n".utf8).write(to: library.appendingPathComponent("journal.md"))
        try Data("# Garden\n\nTomatoes.".utf8).write(to: library.appendingPathComponent("garden.md"))
        if journal { try Data(#"{"path":"journal.md"}"#.utf8).write(to: support.appendingPathComponent("j.json")) }
        let recorder = VoiceMemoTests.FakeRecorder()
        let voice = VoiceMemoController(recorder: recorder, transcriber: VoiceMemoTests.UnusedTranscriber(),
                                        directory: { support.appendingPathComponent("voice") })
        let suite = "ec-voice-shortcut-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let ai = LibraryAIController(requestProvider: { _ in nil }, location: { _ in support.appendingPathComponent("index.json") }, defaults: defaults)
        addTeardownBlock { @MainActor in ai.cancel() }
        let model = AppModel(lock: lock ?? AppLock(enabled: false), granola: GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("g.json")),
                             voice: voice, connectionURL: { _ in support.appendingPathComponent("c.json") }, libraryAI: ai,
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count == 2 }
        XCTAssertEqual(model.journalPath, journal ? "journal.md" : nil)
        if let open {
            model.selectedSheet = open
            try await until { model.openSheet?.path == open }
        }
        return (model, recorder)
    }

    private func lockedLock() throws -> AppLock {
        let suite = "ec-voice-lock-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return AppLock(defaults: defaults, enabled: true, relockAfter: 0, authenticate: { _ in true }, passwords: .memory())
    }

    /// The intent opens the recording screen, recording at once into the journal (designated) or a
    /// new Inbox note, whatever note is open; it is a foreground-only App Shortcut.
    func testTheIntentRecordsIntoTheDefaultDestination() async throws {
        let (model, recorder) = try await makeModel(journal: true)
        model.usesPhoneStack = true
        model.phonePath = []
        VoiceShortcutInbox.model = model
        XCTAssertEqual(model.defaultVoiceDestination, .note("garden.md"), "the sheet's own default is by context")
        _ = try await RecordVoiceMemoIntent().perform()
        XCTAssertTrue(model.showVoiceMemo, "the recording screen, never unseen")
        XCTAssertTrue(model.phonePath.isEmpty, "the intent's full-screen cover presents over Home")
        try await until { model.voice.stage == .recording }
        XCTAssertEqual(model.voice.destination, .journal, "a Shortcut records into the journal")
        XCTAssertEqual(recorder.started.count, 1)
        await model.voice.discard()

        let (inbox, _) = try await makeModel(journal: false)
        VoiceShortcutInbox.model = inbox
        _ = try await RecordVoiceMemoIntent().perform()
        try await until { inbox.voice.stage == .recording }
        XCTAssertEqual(inbox.voice.destination, .newNote(GroupID.inbox), "no journal: a new note in the Inbox")
        await inbox.voice.discard()

        XCTAssertEqual(RecordVoiceMemoIntent.supportedModes, .foreground(.immediate))
        XCTAssertEqual(String(localized: RecordVoiceMemoIntent.title), "Record Voice Memo")
        XCTAssertEqual(ECPadShortcuts.appShortcuts.count, 2, "Record Voice Memo and Give Feedback")
    }

    func testHomeRecordPushesTheRecorderAndAlwaysTargetsUnfiled() async throws {
        let (model, recorder) = try await makeModel(journal: true)
        model.usesPhoneStack = true
        model.phonePath = [.list]

        model.recordVoiceMemoFromHome()

        try await until { model.voice.stage == .recording }
        XCTAssertEqual(model.phonePath, [.recording])
        XCTAssertEqual(model.voice.destination, .newNote(GroupID.inbox))
        XCTAssertEqual(recorder.started.count, 1)
        await model.voice.discard()
        model.dismissVoiceMemo()
        XCTAssertTrue(model.phonePath.isEmpty)
    }

    /// A request before the app's model exists waits in the inbox and starts on attach.
    func testARequestBeforeLaunchWaits() async throws {
        VoiceShortcutInbox.model = nil
        VoiceShortcutInbox.post()
        XCTAssertTrue(VoiceShortcutInbox.pending)
        let (model, recorder) = try await makeModel(journal: true)
        VoiceShortcutInbox.model = model
        XCTAssertFalse(VoiceShortcutInbox.pending)
        try await until { model.voice.stage == .recording }
        XCTAssertEqual(recorder.started.count, 1)
        await model.voice.discard()
    }

    /// Locked, nothing records and the screen stays shut until the unlock; in the background the
    /// recording waits for the app to come to the front.
    func testTheShortcutWaitsForUnlockAndTheForeground() async throws {
        let lock = try lockedLock()
        let (model, recorder) = try await makeModel(lock: lock, journal: true, open: nil)
        XCTAssertTrue(lock.isLocked)
        model.recordVoiceMemoFromShortcut()
        XCTAssertTrue(model.voiceShortcutPending)
        XCTAssertFalse(model.showVoiceMemo, "nothing over the lock screen")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(recorder.started.isEmpty, "never records while locked")
        lock.unlock()
        try await until { model.voice.stage == .recording }
        XCTAssertTrue(model.showVoiceMemo)
        XCTAssertFalse(model.voiceShortcutPending)
        XCTAssertEqual(model.voice.destination, .journal)
        await model.voice.discard()
        model.showVoiceMemo = false

        // In the background: waits for the front (where the relock comes first, then the unlock).
        model.appWentAway()
        model.recordVoiceMemoFromShortcut()
        XCTAssertTrue(model.voiceShortcutPending)
        XCTAssertFalse(model.showVoiceMemo)
        model.appCameBack()
        XCTAssertTrue(lock.isLocked, "relocked on return")
        XCTAssertTrue(model.voiceShortcutPending, "still waiting: locked")
        XCTAssertFalse(model.showVoiceMemo)
        lock.unlock()
        try await until { model.voice.stage == .recording }
        XCTAssertEqual(recorder.started.count, 2)
        await model.voice.discard()
    }

    /// Eddie, 2026-11-28: “EC pad recorder is not working when I lock my phone”. Back after the
    /// relock time, the lock closed the recording screen (it shows the words) and nothing said
    /// the recording went on. It still closes over the lock screen, the recording keeps running,
    /// and the screen comes back with the unlock; a memo already finished does not reopen.
    func testARecordingHiddenByTheRelockComesBackAtTheUnlock() async throws {
        let lock = try lockedLock()
        lock.unlock()
        let (model, recorder) = try await makeModel(lock: lock, journal: true)
        model.recordVoiceMemo()
        try await until { model.voice.stage == .recording }
        XCTAssertTrue(model.showVoiceMemo)

        model.appWentAway()
        model.appCameBack()
        XCTAssertTrue(lock.isLocked, "relocked on return")
        XCTAssertFalse(model.showVoiceMemo, "nothing over the lock screen")
        XCTAssertEqual(model.voice.stage, .recording, "the recording went on behind the lock")
        XCTAssertEqual(recorder.stops, 0)
        lock.unlock()
        try await until { !lock.isLocked }
        XCTAssertTrue(model.showVoiceMemo, "the recording screen is back with the unlock")
        XCTAssertEqual(model.voice.stage, .recording)
        XCTAssertEqual(recorder.started.count, 1, "the same recording, not a new one")

        // Closed by hand before the lock: stays closed.
        model.showVoiceMemo = false
        model.appWentAway()
        model.appCameBack()
        lock.unlock()
        try await until { !lock.isLocked }
        XCTAssertFalse(model.showVoiceMemo, "only a screen the lock closed comes back")

        // Nothing recording: the lock closes the screen and the unlock leaves it closed.
        await model.voice.discard()
        model.showVoiceMemo = true
        model.appWentAway()
        model.appCameBack()
        XCTAssertFalse(model.showVoiceMemo)
        lock.unlock()
        try await until { !lock.isLocked }
        XCTAssertFalse(model.showVoiceMemo, "an idle screen does not return")
    }

    /// The floating mic: centred over the empty state, trailing over a note; hidden with the
    /// keyboard, the drawer, the recording screen, Insights, Focus and the lock. One tap records.
    func testFloatingMicVisibilityPolicy() {
        XCTAssertEqual(FloatingMic.placement(usable: true, noteOpen: false, noteAtRestAtEnd: false,
                                             keyboardUp: false, drawerVisible: false, covered: false), .center)
        XCTAssertEqual(FloatingMic.placement(usable: true, noteOpen: true, noteAtRestAtEnd: true,
                                             keyboardUp: false, drawerVisible: false, covered: false), .trailing)
        XCTAssertNil(FloatingMic.placement(usable: true, noteOpen: true, noteAtRestAtEnd: false,
                                           keyboardUp: false, drawerVisible: false, covered: false),
                     "a note scrolled away from its end hides the mic")
        XCTAssertNil(FloatingMic.placement(usable: true, noteOpen: true, noteAtRestAtEnd: true,
                                           keyboardUp: true, drawerVisible: false, covered: false))
        XCTAssertNil(FloatingMic.placement(usable: true, noteOpen: false, noteAtRestAtEnd: false,
                                           keyboardUp: false, drawerVisible: true, covered: false))
        XCTAssertNil(FloatingMic.placement(usable: false, noteOpen: false, noteAtRestAtEnd: false,
                                           keyboardUp: false, drawerVisible: false, covered: false))
    }

    func testTheFloatingMic() async throws {
        let (model, recorder) = try await makeModel(journal: true)
        XCTAssertEqual(model.floatingMicPlacement(keyboardUp: false, drawerVisible: false, noteAtRestAtEnd: true), .trailing,
                       "over the open note at rest at its end")
        XCTAssertNil(model.floatingMicPlacement(keyboardUp: false, drawerVisible: false, noteAtRestAtEnd: false),
                     "hidden after scrolling away from the end")
        XCTAssertNil(model.floatingMicPlacement(keyboardUp: true, drawerVisible: false), "the keyboard is up")
        XCTAssertNil(model.floatingMicPlacement(keyboardUp: false, drawerVisible: true), "the drawer is open")
        model.toggleFocus()
        XCTAssertNil(model.floatingMicPlacement(keyboardUp: false, drawerVisible: false), "Focus")
        model.toggleFocus()
        model.openInsights()
        XCTAssertNil(model.floatingMicPlacement(keyboardUp: false, drawerVisible: false), "Insights")
        model.closeInsights()
        XCTAssertEqual(model.floatingMicPlacement(keyboardUp: false, drawerVisible: false), .trailing)

        try await recordsAtOnce(model, recorder)

        let (empty, _) = try await emptyStateModel()
        XCTAssertEqual(empty.floatingMicPlacement(keyboardUp: false, drawerVisible: false), .center, "over the empty state")
        empty.recordVoiceMemo()
        try await until { empty.voice.stage == .recording }
        XCTAssertEqual(empty.voice.destination, .journal, "nothing open: the journal")
        await empty.voice.discard()
    }

    func testPhoneFooterShowsOnlyTheWordCount() {
        XCTAssertEqual(StatusBar.visibleItems(phoneLayout: true), [.wordCount])
        XCTAssertTrue(StatusBar.visibleItems(phoneLayout: false).contains(.projects))
    }

    func testFloatingMicRecognizesTheRestingEndOfTheEditor() {
        XCTAssertTrue(FloatingMic.isAtEnd(offsetY: 520, contentHeight: 1_000, viewportHeight: 500,
                                          topInset: 0, bottomInset: 20))
        XCTAssertFalse(FloatingMic.isAtEnd(offsetY: 300, contentHeight: 1_000, viewportHeight: 500,
                                           topInset: 0, bottomInset: 20))
        XCTAssertTrue(FloatingMic.isAtEnd(offsetY: -24, contentHeight: 100, viewportHeight: 500,
                                          topInset: 24, bottomInset: 30), "a short or empty note is already at its end")
    }

    /// The empty state: the open note was moved to the Trash (a library always has a note to open).
    private func emptyStateModel() async throws -> (AppModel, VoiceMemoTests.FakeRecorder) {
        let (model, recorder) = try await makeModel(journal: true)
        model.trash(try XCTUnwrap(model.snapshot.sheets.first { $0.path == "garden.md" }))
        try await until { model.openSheet == nil }
        return (model, recorder)
    }

    private func recordsAtOnce(_ model: AppModel, _ recorder: VoiceMemoTests.FakeRecorder) async throws {
        model.selectedSheet = "journal.md"
        try await until { model.openSheet?.path == "journal.md" }
        model.recordVoiceMemo()
        XCTAssertTrue(model.showVoiceMemo)
        XCTAssertNil(model.floatingMicPlacement(keyboardUp: false, drawerVisible: false), "under the recording screen")
        try await until { model.voice.stage == .recording }
        XCTAssertEqual(model.voice.destination, .journal, "the journal open: the journal")
        model.recordVoiceMemo(to: .newNote(GroupID.inbox))
        XCTAssertEqual(model.voice.destination, .journal, "a second tap shows the recording, it does not restart it")
        XCTAssertEqual(recorder.started.count, 1)
        await model.voice.discard()
        model.recordVoiceMemo(to: .newNote(GroupID.inbox))
        try await until { model.voice.stage == .recording }
        XCTAssertEqual(model.voice.destination, .newNote(GroupID.inbox), "the long-press menu's choice")
        await model.voice.discard()
    }

    /// `phone-floating-mic-light.png`: the mic at the bottom trailing corner over a note, above the
    /// word count; `phone-floating-mic-empty-light.png`: centred over the empty state (iPhone size).
    func testFloatingMicSnapshots() async throws {
        let (model, _) = try await makeModel(journal: true)
        let note = ZStack { NotePane(); FloatingMicLayer(placement: .trailing) }.environment(model)
        let png = try XCTUnwrap(VoiceScreenTests.render(note, size: NSSize(width: 393, height: 852), dark: false))
        let url = try EditorSnapshotTests.write(png, name: "phone-floating-mic-light")
        print("snapshot: \(url.path)")
        let (empty, _) = try await emptyStateModel()
        let none = ZStack { NotePane(); FloatingMicLayer(placement: .center) }.environment(empty)
        _ = try EditorSnapshotTests.write(try XCTUnwrap(VoiceScreenTests.render(none, size: NSSize(width: 393, height: 852), dark: false)),
                                          name: "phone-floating-mic-empty-light")
    }
}
