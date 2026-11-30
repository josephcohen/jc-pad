#if os(macOS)
import Combine
import SwiftUI

/// Record Voice Memo… on the Mac (File menu ⌃⌘R; the title row's mic): where the words go (the
/// journal as today's entry, this note, a new note in a project or a new note; defaulted by context,
/// changeable until the words are written) and, beside it except for the journal, their format
/// (`VoiceFormat`, read with the destination), the words as they are spoken (`LiveTranscriptView`),
/// the level meter, then one button. Record, talk, stop; the live words are written there (the
/// file is transcribed on this Mac only when the live transcription failed). The recording is
/// kept in Application Support. The iPhone has its own screen (`VoiceRecordingScreen`).
/// Rendering never reads credentials or starts a request.
struct VoiceMemoSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    /// Ticks the elapsed time while recording.
    @State private var tick = Date()
    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    var height: CGFloat?

    private var voice: VoiceMemoController { model.voice }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: theme.space1) {
                    Text("Voice Memo").font(theme.ui(theme.aiWindowTitleSize, .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(Self.subtitle(voice.destination))
                        .font(theme.ui(theme.uiSizeSm))
                        .foregroundStyle(theme.textMuted.color)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(voice.stage == .recording)
            }
            .padding([.horizontal, .top], theme.space5)
            HStack(spacing: theme.space5) {
                destinationMenu
                if voice.destination.offersFormat { formatMenu }
            }
            .padding(.horizontal, theme.space5)
            .padding(.top, theme.space4)
            if voice.destination == .journal && !model.hasJournal {
                Text(VoiceMemoError.noJournal.localizedDescription)
                    .foregroundStyle(theme.textMuted.color)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(theme.space5)
            } else {
                LiveTranscriptView(transcript: voice.transcript, size: theme.voiceTranscriptSizeMac, placeholder: placeholder)
                    .frame(height: theme.voiceTranscriptMacHeight)
                    .padding(.horizontal, theme.space5)
                    .padding(.top, theme.space5)
                controls
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(theme.space5)
            }
        }
        .font(theme.ui(theme.uiSize))
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .background(theme.mainBg.color)
        .frame(width: theme.settingsWidth, height: height ?? theme.voiceSheetHeight)
        .onReceive(clock) { tick = $0 }
    }

    private var placeholder: String {
        if voice.transcript.failed { return "Live words aren't available right now. The recording is transcribed when you stop." }
        if voice.isRecording { return "Listening…" }
        return voice.stage == .idle || { if case .failed = voice.stage { true } else { false } }()
            ? "Your words appear here as you speak, transcribed on this Mac." : ""
    }

    /// The meter while recording, then Record/Stop, the status, Discard or Open.
    private var controls: some View {
        VStack(spacing: theme.space4) {
            if voice.isRecording {
                VoiceLevelMeter(levels: voice.levels, active: !voice.isPaused)
            }
            recordButton
            Text(status)
                .font(theme.ui(theme.uiSizeSm).monospacedDigit())
                .foregroundStyle(theme.textMuted.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if voice.isRecording {
                Button("Discard") { Task { await voice.discard() } }
                    .controlSize(.small)
            }
            if voice.stage == .done, let path = model.lastVoiceMemoPath {
                Button(model.isJournalPath(path) ? "Open Journal" : "Open Note") {
                    dismiss()
                    if model.isJournalPath(path) { model.openTodaysJournalEntry() } else { model.openFromDrawer(path) }
                }
                .controlSize(.small)
            }
        }
    }

    /// Where the words go; changeable until they are written.
    private var destinationMenu: some View {
        Picker("Save to", selection: Binding(get: { voice.destination }, set: { model.chooseVoiceDestination($0) })) {
            ForEach(model.voiceDestinations, id: \.destination) { option in
                Text(verbatim: option.label).tag(option.destination)
            }
        }
        .pickerStyle(.menu)
        .fixedSize()
        .disabled(voice.stage == .writing || voice.stage == .done)
        .accessibilityLabel("Save to")
    }

    /// How the words are written (not for the journal); changeable until they are written.
    private var formatMenu: some View {
        Picker("Format", selection: Binding(get: { voice.format }, set: { voice.chooseFormat($0) })) {
            ForEach(VoiceFormat.allCases) { format in
                Text(verbatim: format.title).tag(format)
            }
        }
        .pickerStyle(.menu)
        .fixedSize()
        .disabled(voice.stage == .writing || voice.stage == .done)
        .accessibilityLabel("Format")
    }

    static func subtitle(_ destination: VoiceDestination) -> String {
        switch destination {
        case .journal: "Into your journal as today's entry, in your words"
        case .note: "At the end of the note, the transcript folded under it"
        case .project, .newNote: "A new note of yours, titled by Claude, the transcript folded under it"
        }
    }

    /// One circle: Record (a dot), Stop (a square) while recording, a spinner while busy.
    private var recordButton: some View {
        Button {
            Task {
                if voice.stage == .recording { await voice.stop() } else { await voice.start() }
            }
        } label: {
            ZStack {
                Circle()
                    .stroke(theme.iconFg.color, lineWidth: 2)
                    .frame(width: theme.voiceButtonSize, height: theme.voiceButtonSize)
                if voice.isBusy {
                    ProgressView().controlSize(.small)
                } else if voice.stage == .recording {
                    RoundedRectangle(cornerRadius: theme.radiusSm)
                        .fill(theme.textPrimary.color)
                        .frame(width: theme.voiceButtonSize * 0.36, height: theme.voiceButtonSize * 0.36)
                } else {
                    Circle()
                        .fill(theme.textPrimary.color)
                        .frame(width: theme.voiceButtonSize * 0.5, height: theme.voiceButtonSize * 0.5)
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(voice.isBusy || !model.canRecordVoiceMemo)
        .keyboardShortcut(.space, modifiers: [])
        .accessibilityLabel(voice.stage == .recording ? "Stop recording" : "Record")
        .help(voice.stage == .recording ? "Stop and write the entry (Space)" : "Start recording (Space)")
    }

    private var status: String {
        switch voice.stage {
        case .idle: "Press Record and talk. Stop when you're done."
        case .recording: "Recording · " + elapsed
        case .transcribing: "Transcribing on this Mac…"
        case .writing: voice.destination == .journal ? model.journalPath.flatMap { model.granola.noteStatuses[$0] } ?? "Writing your entry with Claude…" : "Saving to \(model.voiceDestinationName(voice.destination))…"
        case .done: [voice.result ?? "Saved.", model.autoLabelLineForLastRecording].compactMap { $0 }.joined(separator: "\n")
        case .failed(let message): message
        }
    }

    private var elapsed: String {
        _ = tick
        return VoiceMemoController.clock(voice.elapsed())
    }
}
#endif
