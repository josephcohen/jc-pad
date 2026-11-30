import AppKit
import SwiftUI
import XCTest

/// The iPhone recording screen and the Mac sheet mid-recording (finalized words in ink, the tail
/// muted, the level meter), rendered offscreen with a fake recorder (never the microphone) in a
/// temp library; glass drawn as its solid fallback (`cacheDisplay` draws no glass).
@MainActor
final class VoiceScreenTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-voice-screen-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    static let t0 = Date(timeIntervalSince1970: 1_792_000_000)

    /// A library with a journal, a recorder that has heard two sentences and is hearing a third,
    /// 1:52 in.
    private func recordingModel(clock: @escaping () -> Date) async throws -> (AppModel, VoiceMemoTests.FakeRecorder) {
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: library.appendingPathComponent("Deal"), withIntermediateDirectories: true)
        try Data("# Journal\n".utf8).write(to: library.appendingPathComponent("journal.md"))
        try Data("# Kickoff\n".utf8).write(to: library.appendingPathComponent("Deal/kickoff.md"))
        let recorder = VoiceMemoTests.FakeRecorder()
        let voice = VoiceMemoController(recorder: recorder, transcriber: VoiceMemoTests.UnusedTranscriber(),
                                        directory: { support.appendingPathComponent("voice") }, now: clock)
        let suite = "ec-voice-screen-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let ai = LibraryAIController(requestProvider: { _ in nil }, location: { _ in support.appendingPathComponent("index.json") }, defaults: defaults)
        addTeardownBlock { @MainActor in ai.cancel() }
        let model = AppModel(lock: AppLock(enabled: false), granola: GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("g.json")),
                             voice: voice, connectionURL: { _ in support.appendingPathComponent("c.json") }, libraryAI: ai,
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        // Label New Recordings Automatically: fake passes and temp folders, never this Mac's own.
        model.autoLabelDirectory = { support.appendingPathComponent("auto-label") }
        model.voiceprintDirectory = { support.appendingPathComponent("voiceprint") }
        model.speakerLabelEngine = SpeakerLabelFixture.engine()
        await model.openLibrary(library, persist: false)
        for _ in 0..<400 where model.snapshot.sheets.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        model.selectedSheet = "journal.md"
        for _ in 0..<400 where model.openSheet?.path != "journal.md" { try await Task.sleep(for: .milliseconds(10)) }
        model.setCurrentNoteAsJournal(true)
        model.selectedSheet = nil
        return (model, recorder)
    }

    private func speak(_ recorder: VoiceMemoTests.FakeRecorder) {
        for level: Float in [0.1, 0.3, 0.6, 0.8, 0.5, 0.7, 0.9, 0.4, 0.2, 0.5, 0.75, 0.6, 0.35, 0.15, 0.4, 0.65, 0.85, 0.55, 0.3, 0.6, 0.7, 0.45, 0.25, 0.5] {
            recorder.events.level(level)
        }
        recorder.events.speech(" I walked down to the harbor this morning before anyone was up. The light was low and the water was completely still.",
                               " And I kept thinking about the pricing call")
    }

    /// No greyed Done while recording or paused (Stop finishes); Done before a start, while the
    /// words are written and after a failure; once saved it sits beside Open instead (2026-11-14).
    func testTheTopDoneShowsOnlyWhenThereIsSomethingToFinish() {
        XCTAssertFalse(VoiceRecordingScreen.showsTopDone(.recording))
        XCTAssertFalse(VoiceRecordingScreen.showsTopDone(.done))
        for stage: VoiceMemoController.Stage in [.idle, .transcribing, .writing, .failed("x")] {
            XCTAssertTrue(VoiceRecordingScreen.showsTopDone(stage), "\(stage)")
        }
    }

    func testThePhoneRecordingScreenMidRecording() async throws {
        var now = Self.t0
        let (model, recorder) = try await recordingModel(clock: { now })
        model.openVoiceMemo()
        XCTAssertEqual(model.voice.destination, .journal, "the journal by default")
        XCTAssertEqual(model.voiceDestinationName(.journal), "Journal")
        XCTAssertEqual(model.voiceDestinationName(.newNote(GroupID.inbox)), "New Note")
        XCTAssertEqual(model.voiceDestinationName(.project("Projects/Deal")), "Deal")
        XCTAssertEqual(model.voiceDestinationName(.note("Deal/kickoff.md")), "Kickoff")
        await model.voice.start()
        speak(recorder)
        now = Self.t0.addingTimeInterval(112)
        for dark in [false, true] {
            let png = try XCTUnwrap(Self.render(VoiceRecordingScreen().environment(model), size: NSSize(width: 393, height: 852), dark: dark))
            let url = try EditorSnapshotTests.write(png, name: "voice-live-phone-\(dark ? "dark" : "light")")
            print("snapshot: \(url.path)")
        }
        // Stopped: the words stay, “Saved” with Open and Done (a new Inbox note: no Claude key, his raw words).
        model.voice.destination = .newNote(GroupID.inbox)
        recorder.live = " I walked down to the harbor this morning before anyone was up."
        await model.voice.stop()
        XCTAssertEqual(model.voice.stage, .done)
        let saved = try XCTUnwrap(Self.render(VoiceRecordingScreen().environment(model), size: NSSize(width: 393, height: 852), dark: false))
        _ = try EditorSnapshotTests.write(saved, name: "voice-saved-phone-light")
    }

    /// `voice-live-mac-dark.png`: the Mac sheet mid-recording (the same live words and meter).
    func testTheMacSheetMidRecording() async throws {
        var now = Self.t0
        let (model, recorder) = try await recordingModel(clock: { now })
        model.openVoiceMemo()
        await model.voice.start()
        speak(recorder)
        now = Self.t0.addingTimeInterval(112)
        let png = try XCTUnwrap(Self.render(VoiceMemoSheet().environment(model),
                                            size: NSSize(width: Theme.standard.settingsWidth, height: Theme.standard.voiceSheetHeight), dark: true))
        let url = try EditorSnapshotTests.write(png, name: "voice-live-mac-dark")
        print("snapshot: \(url.path)")
        await model.voice.discard()
    }

    /// An NSHostingView drawn with `cacheDisplay` (scroll views draw; glass is its solid fallback).
    static func render<V: View>(_ view: V, size: NSSize, dark: Bool) -> Data? {
        let host = NSHostingView(rootView: view.environment(\.theme, .standard).environment(\.solidGlass, true))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.appearance = appearance
        window.contentView = host
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        window.close()
        return data
    }
}
