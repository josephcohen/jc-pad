// Recorded feedback, ported from Panther. The app records its own screen and the owner's voice
// with ReplayKit while they use it, and they can draw on the screen or tap to point as they talk.
// On iPhone the controls and the drawing sit in a window of their own above everything (sheets
// included) and let touches through unless Draw is on; on the Mac they sit over the main window
// (selfDriveEnabled adds them), which ReplayKit records as it is. When it stops, the video is made
// smaller with the marks painted in, what was said is written out on the device, and the owner
// checks the text before sending. On iPhone the review also gets its own window, so it shows
// whatever the app has presented meanwhile.
import AVFoundation
import Foundation
import Observation
import ReplayKit
import Speech
import SwiftUI
#if os(iOS)
import UIKit
#endif

@MainActor
@Observable
final class SelfDriveRecorder {
    enum Phase: Equatable { case idle, starting, recording, finishing, review, sending }

    struct Stroke: Identifiable {
        let id = UUID()
        var points: [CGPoint]
        var ended: Date?
    }

    struct Tap: Identifiable {
        let id = UUID()
        let point: CGPoint
        let at: Date
    }

    private(set) var phase: Phase = .idle
    private(set) var startedAt: Date?
    /// Draw on: touches draw instead of reaching the app.
    var drawing = false
    private(set) var strokes: [Stroke] = []
    private(set) var taps: [Tap] = []
    /// Where the control bar is, in window coordinates, so its buttons always get touches.
    var controlFrame: CGRect = .zero
    var error: String?
    /// After stopping: the smaller video, how long it is, and the editable transcript.
    private(set) var video: URL?
    private(set) var duration: Double = 0
    var transcript = ""

    /// How long a finished stroke stays before it fades, and how long the fade takes.
    static let strokeHold: Double = FeedbackVideo.hold
    static let strokeFade: Double = FeedbackVideo.fade
    static let tapLife: Double = FeedbackVideo.tapLife

    /// Sends the recording; set by the session that owns this recorder.
    @ObservationIgnored weak var session: SelfDriveSession?
    @ObservationIgnored private var lastTapTime: TimeInterval = 0
    /// Every stroke and tap with its time, painted into the video when it stops.
    @ObservationIgnored private var marks = RecordingMarks()
    #if os(iOS)
    @ObservationIgnored private var overlayWindow: RecorderOverlayWindow?
    @ObservationIgnored private var reviewWindow: UIWindow?
    @ObservationIgnored private weak var previousKeyWindow: UIWindow?
    #endif

    init() {}

    var isActive: Bool { phase == .starting || phase == .recording }

    /// Whether ReplayKit can record on this device now (and nothing else is recording).
    var canRecord: Bool { phase == .idle && RPScreenRecorder.shared().isAvailable }

    /// The Mac's review sheet (on iPhone the review has its own window).
    var showReview: Bool {
        get { phase == .review || phase == .sending }
        set { if !newValue, phase == .review { discard() } }
    }

    // MARK: Recording

    func start() {
        guard phase == .idle else { return }
        // Tests never record the screen or ask for the microphone.
        guard !SelfDriveKeychain.isTestHost,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        let recorder = RPScreenRecorder.shared()
        guard recorder.isAvailable else {
            error = "Screen recording isn't available right now."
            return
        }
        error = nil
        phase = .starting
        strokes = []
        taps = []
        marks = RecordingMarks()
        drawing = false
        recorder.isMicrophoneEnabled = true
        recorder.startRecording { @Sendable [weak self] failure in
            let message = failure?.localizedDescription
            Task { @MainActor in self?.started(error: message) }
        }
    }

    private func started(error message: String?) {
        if let message {
            phase = .idle
            error = "Couldn't start recording: \(message)"
            return
        }
        phase = .recording
        startedAt = Date()
        #if os(iOS)
        showOverlayWindow()
        #endif
    }

    func stop() {
        guard phase == .recording else { return }
        phase = .finishing
        drawing = false
        #if os(iOS)
        marks.canvas = overlayWindow?.bounds.size ?? .zero
        hideOverlayWindow()
        #endif
        let raw = FileManager.default.temporaryDirectory.appendingPathComponent("selfdrive-\(UUID().uuidString).mp4")
        RPScreenRecorder.shared().stopRecording(withOutput: raw) { @Sendable [weak self] failure in
            let message = failure?.localizedDescription
            Task { @MainActor in await self?.finish(raw: raw, error: message) }
        }
    }

    private func finish(raw: URL, error message: String?) async {
        if let message {
            phase = .idle
            error = "The recording didn't save: \(message)"
            return
        }
        let small = FileManager.default.temporaryDirectory.appendingPathComponent("selfdrive-\(UUID().uuidString)-small.mp4")
        // iPhone: the drawing window isn't in ReplayKit's video, so the marks are painted in. The
        // Mac draws over the main window, which is recorded as it is.
        #if os(iOS)
        let painted = marks
        #else
        let painted = RecordingMarks()
        #endif
        var made = await FeedbackVideo.export(raw, to: small, marks: painted)
        if !made {
            try? FileManager.default.removeItem(at: small)
            made = await FeedbackVideo.compress(raw, to: small)
        }
        let output = made ? small : raw
        if output != raw { try? FileManager.default.removeItem(at: raw) }
        duration = await FeedbackVideo.seconds(of: output)
        video = output
        transcript = await SelfDriveTranscriber.transcribe(output, seconds: duration) ?? ""
        phase = .review
        #if os(iOS)
        showReviewWindow()
        #endif
    }

    func discard() {
        if let video { try? FileManager.default.removeItem(at: video) }
        video = nil
        transcript = ""
        phase = .idle
        #if os(iOS)
        hideReviewWindow()
        #endif
    }

    /// Sends the video and the (edited) transcript. Returns true when it went.
    @discardableResult
    func send() async -> Bool {
        guard let session, let video, phase == .review else { return false }
        phase = .sending
        do {
            try await session.sendRecording(text: transcript, video: video)
            error = nil
            discard()
            return true
        } catch {
            self.error = "Couldn't send the recording. " + SelfDriveSession.message(error)
            phase = .review
            return false
        }
    }

    // MARK: Drawing and pointing

    /// Seconds since the recording started.
    private var elapsed: Double { startedAt.map { Date().timeIntervalSince($0) } ?? 0 }

    func draw(to point: CGPoint) {
        if let last = strokes.indices.last, strokes[last].ended == nil {
            strokes[last].points.append(point)
            if !marks.lines.isEmpty {
                marks.lines[marks.lines.count - 1].points.append(point)
                marks.lines[marks.lines.count - 1].end = elapsed
            }
        } else {
            prune()
            strokes.append(Stroke(points: [point]))
            marks.lines.append(RecordingMarks.Line(points: [point], start: elapsed, end: elapsed))
        }
    }

    func endStroke() {
        if let last = strokes.indices.last, strokes[last].ended == nil { strokes[last].ended = Date() }
        if !marks.lines.isEmpty { marks.lines[marks.lines.count - 1].end = elapsed }
    }

    func clear() {
        strokes = []
        taps = []
        let now = elapsed
        for i in marks.lines.indices where marks.lines[i].clearedAt == nil { marks.lines[i].clearedAt = now }
    }

    /// A touch that went through to the app: a ring where it landed, so the video shows it.
    func tapped(at point: CGPoint, time: TimeInterval) {
        guard time != lastTapTime else { return }
        lastTapTime = time
        prune()
        taps.append(Tap(point: point, at: Date()))
        marks.touches.append(RecordingMarks.Touch(point: point, at: elapsed))
    }

    private func prune() {
        let now = Date()
        strokes.removeAll { s in s.ended.map { now.timeIntervalSince($0) > Self.strokeHold + Self.strokeFade } ?? false }
        taps.removeAll { now.timeIntervalSince($0.at) > Self.tapLife }
    }
}

#if os(iOS)
// MARK: The iPhone's windows

extension SelfDriveRecorder {
    private func activeScene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }

    fileprivate func showOverlayWindow() {
        guard overlayWindow == nil, let scene = activeScene() else { return }
        let overlay = RecorderOverlayWindow(windowScene: scene)
        overlay.recorder = self
        overlay.windowLevel = .alert + 1
        overlay.backgroundColor = .clear
        let host = UIHostingController(rootView: RecorderOverlay(recorder: self))
        host.view.backgroundColor = .clear
        overlay.rootViewController = host
        overlay.isHidden = false
        overlayWindow = overlay
    }

    fileprivate func hideOverlayWindow() {
        overlayWindow?.isHidden = true
        overlayWindow = nil
    }

    /// The review as a sheet in a window above everything, so a sheet the app has open can't
    /// block it.
    fileprivate func showReviewWindow() {
        guard reviewWindow == nil, let scene = activeScene() else { return }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert
        window.backgroundColor = .clear
        let root = UIViewController()
        root.view.backgroundColor = .clear
        window.rootViewController = root
        previousKeyWindow = scene.keyWindow
        window.makeKeyAndVisible()
        reviewWindow = window
        let host = UIHostingController(rootView: RecordedFeedbackSheet(recorder: self))
        host.isModalInPresentation = true
        Task { @MainActor in
            await Task.yield()
            root.present(host, animated: true)
        }
    }

    fileprivate func hideReviewWindow() {
        guard let window = reviewWindow else { return }
        reviewWindow = nil
        let previous = previousKeyWindow
        previousKeyWindow = nil
        if let root = window.rootViewController, root.presentedViewController != nil {
            root.dismiss(animated: true) {
                window.isHidden = true
                previous?.makeKey()
            }
        } else {
            window.isHidden = true
            previous?.makeKey()
        }
    }
}

/// Lets touches through to the app below, except on the control bar or while drawing; a touch
/// that goes through leaves a ring.
final class RecorderOverlayWindow: UIWindow {
    weak var recorder: SelfDriveRecorder?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        guard let recorder else { return nil }
        if recorder.drawing || recorder.controlFrame.contains(point) { return hit }
        if let event, event.type == .touches { recorder.tapped(at: point, time: event.timestamp) }
        return nil
    }
}
#endif

// MARK: Transcription

/// What was said in a recording, written out on this device; nil when it can't be (no
/// permission, no on-device model for the language, no speech). SpeechAnalyzer first, then the
/// older recognizer, on the device only.
enum SelfDriveTranscriber {
    static func transcribe(_ url: URL, seconds: Double) async -> String? {
        guard await authorized() else { return nil }
        if let text = await longForm(url) { return text }
        return await recognize(url, seconds: seconds)
    }

    /// Asks for speech recognition permission if it has not been decided yet.
    static func authorized() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .notDetermined:
            return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                SFSpeechRecognizer.requestAuthorization { status in continuation.resume(returning: status == .authorized) }
            }
        default: return false
        }
    }

    /// iOS 26 and macOS 26 on-device transcription, made for long, natural speech.
    static func longForm(_ url: URL) async -> String? {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) else { return nil }
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent("selfdrive-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: audio) }
        do {
            if let install = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await install.downloadAndInstall()
            }
            // The audio track on its own, as a file AVAudioFile reads.
            guard let export = AVAssetExportSession(asset: AVURLAsset(url: url), presetName: AVAssetExportPresetAppleM4A) else { return nil }
            try await export.export(to: audio, as: .m4a)
            let file = try AVAudioFile(forReading: audio)
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            async let heard: String = {
                var text = ""
                for try await result in transcriber.results where result.isFinal {
                    text += String(result.text.characters)
                }
                return text
            }()
            if let end = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: end)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            let text = try await heard.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        } catch {
            return nil
        }
    }

    /// The older recognizer (SFSpeechRecognizer), on-device only.
    static func recognize(_ url: URL, seconds: Double) async -> String? {
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else { return nil }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        let once = ResumeOnce()
        // Never wait forever: a recording with no speech may get no final result.
        let limit = max(30, seconds * 1.5)
        let timeout = Task {
            try? await Task.sleep(for: .seconds(limit))
            once.resume(nil)
        }
        let text = await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            once.set(continuation)
            once.task = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    once.resume(result.bestTranscription.formattedString)
                } else if error != nil {
                    once.resume(nil)
                }
            }
        }
        timeout.cancel()
        return text
    }
}

/// Resumes a continuation exactly once, whichever callback gets there first.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String?, Never>?
    private var storedTask: SFSpeechRecognitionTask?

    /// The recognition task, kept alive until it finishes.
    var task: SFSpeechRecognitionTask? {
        get { lock.withLock { storedTask } }
        set { lock.withLock { storedTask = newValue } }
    }

    func set(_ c: CheckedContinuation<String?, Never>) {
        lock.withLock { continuation = c }
    }

    func resume(_ value: String?) {
        let (c, running): (CheckedContinuation<String?, Never>?, SFSpeechRecognitionTask?) = lock.withLock {
            let pair = (continuation, storedTask)
            continuation = nil
            storedTask = nil
            return pair
        }
        if value == nil { running?.cancel() }
        c?.resume(returning: value)
    }
}
