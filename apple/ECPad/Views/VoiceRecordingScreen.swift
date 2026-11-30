import Combine
import SwiftUI

/// The iPhone's recording screen (a full-screen cover: the floating mic, the drawer's mic, a
/// Shortcut; Home's Record tile and a project's “+” push or open the same screen). At the top where
/// the words go and, except for the journal, their format (`VoiceFormatMenu`); in the middle the
/// words as they are spoken; at the bottom the level meter, the time, and Discard · Record/Stop · Pause. After Stop: “Saving to …”,
/// then “Saved” with Open and Done; Claude's part carries on if the screen is closed sooner.
/// Rendering never reads credentials or starts a request.
struct VoiceRecordingScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    /// Ticks the elapsed time.
    @State private var tick = Date()
    @State private var confirmDiscard = false
    private let clock = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    private var voice: VoiceMemoController { model.voice }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            LiveTranscriptView(transcript: voice.transcript, size: theme.voiceTranscriptSize, placeholder: placeholder)
                .padding(.horizontal, theme.space6)
                .padding(.top, theme.space6)
                .frame(maxHeight: .infinity)
            controls
                .padding(.top, theme.space5)
                .padding(.bottom, theme.space7)
        }
        .frame(maxWidth: theme.insightsMeasure)
        .frame(maxWidth: .infinity)
        .background(theme.mainBg.color.ignoresSafeArea())
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .onReceive(clock) { tick = $0 }
        #if os(iOS)
        // Recording starting and stopping is felt (whichever way the screen opened: the floating
        // mic, Home's Record, a Shortcut), 2026-11-14.
        .sensoryFeedback(trigger: voice.stage) { old, new in Self.feedback(from: old, to: new) }
        #endif
        .confirmationDialog("Discard this recording?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { Task { await voice.discard() } }
            Button("Keep Recording", role: .cancel) {}
        } message: {
            Text("The audio and its words are deleted.")
        }
    }

    #if os(iOS)
    /// Start as the recorder starts, stop as it stops (Stop, or Discard while recording); nothing else.
    static func feedback(from old: VoiceMemoController.Stage, to new: VoiceMemoController.Stage) -> SensoryFeedback? {
        if new == .recording && old != .recording { return .start }
        if old == .recording && new != .recording { return .stop }
        return nil
    }
    #endif

    /// Where the words go, Done; under them their format (not for the journal, which writes an entry).
    private var topBar: some View {
        VStack(alignment: .leading, spacing: theme.space3) {
            HStack {
                VoiceDestinationMenu()
                Spacer(minLength: theme.space4)
                if Self.showsTopDone(voice.stage) {
                    doneButton
                }
            }
            if voice.destination.offersFormat {
                VoiceFormatMenu()
            }
        }
        .padding(.horizontal, theme.space5)
        .padding(.top, theme.space4)
    }

    /// The top bar's Done appears when there is something to finish: never while recording (Stop
    /// is the way out, and a greyed Done read as broken, 2026-11-14), and not once saved, where
    /// Done sits beside Open at the bottom.
    static func showsTopDone(_ stage: VoiceMemoController.Stage) -> Bool {
        stage != .recording && stage != .done
    }

    private var doneButton: some View {
        Button("Done") { model.dismissVoiceMemo() }
            .buttonStyle(.borderless)
            .font(theme.ui(theme.voiceMenuSize, theme.uiWeightStrong))
            .foregroundStyle(theme.textPrimary.color)
    }

    private var placeholder: String {
        if voice.transcript.failed { return "Live words aren't available right now. Your recording is transcribed when you stop." }
        switch voice.stage {
        case .recording: return voice.isPaused ? "Paused — tap to resume" : "Listening…"
        case .idle, .failed: return "Tap the mic and talk. Your words appear here as you speak, transcribed on this device."
        default: return ""
        }
    }

    @ViewBuilder private var controls: some View {
        VStack(spacing: theme.space4) {
            if voice.isRecording {
                VoiceLevelMeter(levels: voice.levels, active: !voice.isPaused)
            }
            status
            if voice.stage == .done {
                HStack(spacing: theme.space4) {
                    if let path = model.lastVoiceMemoPath {
                        Button(model.isJournalPath(path) ? "Open Journal" : "Open Note") {
                            model.dismissVoiceMemo()
                            if model.isJournalPath(path) { model.openTodaysJournalEntry() } else { model.openFromDrawer(path) }
                        }
                        .primaryAction(theme, large: true)
                    }
                    Button("Done") { model.dismissVoiceMemo() }
                        .secondaryAction()
                        .controlSize(.large)
                }
                .font(theme.ui(theme.uiSize, theme.uiWeightStrong))
            } else {
                HStack(spacing: 0) {
                    side {
                        if voice.isRecording {
                            sideButton("xmark", label: "Discard") { confirmDiscard = true }
                        }
                    }
                    recordButton
                    side {
                        if voice.isRecording {
                            sideButton(voice.isPaused ? "play.fill" : "pause.fill", label: voice.isPaused ? "Resume" : "Pause") {
                                if voice.isPaused { voice.resume() } else { voice.pause() }
                            }
                        }
                    }
                }
                .padding(.horizontal, theme.space5)
            }
        }
    }

    /// The time while recording; after Stop where the words are going, then where they went.
    @ViewBuilder private var status: some View {
        switch voice.stage {
        case .recording:
            Text(voice.isPaused ? "Paused — tap to resume · " + elapsed
                 : voice.missedTimeAway ? "Part of the time away wasn't recorded · " + elapsed
                 : voice.isCatchingUp ? "Recording in the background · " + elapsed : elapsed)
                .font(theme.ui(theme.voiceMenuSize, theme.uiWeightStrong).monospacedDigit())
                .foregroundStyle((voice.isPaused ? theme.textMuted : theme.textPrimary).color)
        case .done:
            // “Saved as “…”.”, “Added to your journal under …”.
            VStack(spacing: theme.space2) {
                Text(verbatim: voice.result ?? "Saved.")
                    .font(theme.ui(theme.voiceMenuSize, theme.uiWeightStrong))
                // Label New Recordings Automatically: what it is doing, then what it did.
                if let line = model.autoLabelLineForLastRecording {
                    Text(verbatim: line)
                        .font(theme.ui(theme.uiSize))
                        .foregroundStyle(theme.textMuted.color)
                        .accessibilityIdentifier("auto-label-line")
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, theme.space6)
        default:
            Text(statusLine)
                .font(theme.ui(theme.uiSize))
                .foregroundStyle(theme.textMuted.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, theme.space6)
        }
    }

    private var statusLine: String {
        switch voice.stage {
        case .idle: "Tap to record"
        case .transcribing: "Transcribing on this device…"
        case .writing: "Saving to \(model.voiceDestinationName(voice.destination))…"
        case .failed(let message): message
        case .recording, .done: ""
        }
    }

    private var elapsed: String {
        _ = tick
        return VoiceMemoController.clock(voice.elapsed())
    }

    /// Record (mic) or Stop (square): the screen's one big glass control; a spinner while saving.
    private var recordButton: some View {
        Button {
            Task { if voice.isRecording { await voice.stop() } else { await voice.start() } }
        } label: {
            ZStack {
                if voice.isBusy {
                    ProgressView()
                } else {
                    Image(systemName: voice.isRecording ? "stop.fill" : "mic.fill")
                        .font(.system(size: theme.voiceRecordGlyphSize, weight: .medium))
                }
            }
            .foregroundStyle(theme.textPrimary.color)
            .frame(width: theme.voiceRecordButtonSize, height: theme.voiceRecordButtonSize)
            .ecGlass(.control, in: Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(voice.isBusy || !model.canRecordVoiceMemo || (voice.destination == .journal && !model.hasJournal))
        .keyboardShortcut(.space, modifiers: [])
        .accessibilityLabel(voice.isRecording ? "Stop Recording" : "Record")
    }

    private func side<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content().frame(maxWidth: .infinity)
    }

    /// Discard or Pause: a smaller glass circle, level with Record, its name under it.
    private func sideButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: theme.floatingIconSize, weight: .medium))
                .foregroundStyle(theme.textPrimary.color)
                .frame(width: theme.voiceSideButtonSize, height: theme.voiceSideButtonSize)
                .ecGlass(.control, in: Circle())
                .contentShape(Circle())
                .overlay(alignment: .top) {
                    Text(label).font(theme.ui(theme.uiSizeSm)).foregroundStyle(theme.textMuted.color)
                        .fixedSize()
                        .offset(y: theme.voiceSideButtonSize + theme.space2)
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
