import SwiftUI

/// Settings › Privacy › Remembered Voices (2026-11-25): shown only while this device remembers a
/// voice for the open library (or just forgot one). A row per voice (“You”, then names
/// alphabetically) with how many recordings it learned from and a Forget button (destructive,
/// immediate: labelling again with Remember Voices on learns it anew), then Forget All Voices,
/// confirmed since it removes several at once and cannot be undone. A quiet line says what was
/// forgotten. The footer keeps the promise: numbers kept only on this device, never sent.
/// Above it, always: Label New Recordings Automatically (2026-11-25, on by default) with its line.
struct VoiceprintSettingsSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    /// What was forgotten in this visit to Settings: the quiet line stays until Settings closes.
    @State private var forgotten: String?
    @State private var confirmsForgetAll = false
    /// Label New Recordings Automatically, mirrored here: the setting lives in this device's
    /// defaults, which SwiftUI does not observe.
    @State private var labelsAutomatically = true

    /// The switch's line: what it does, that it needs his voice, and what Remember Voices off means.
    static func automaticFooter(remembersVoices: Bool) -> String {
        let line = "After you stop recording, JC Pad tells the voices apart on this device. Once it knows your voice it labels them, rewriting the note in the same format; until then, or when it isn't sure, it asks."
        return remembersVoices ? line : line + " Remember Voices is off, so it can't recognize you and will always ask."
    }

    var body: some View {
        Group {
            Section {
                Toggle("Label New Recordings Automatically", isOn: $labelsAutomatically)
                    .onChange(of: labelsAutomatically) { _, on in model.labelsNewRecordingsAutomatically = on }
                    .accessibilityIdentifier("label-automatically")
            } footer: {
                Text(Self.automaticFooter(remembersVoices: model.voice.rememberMyVoice))
                    .foregroundStyle(theme.textMuted.color)
            }
            if !model.rememberedVoices.isEmpty || forgotten != nil {
                Section {
                    ForEach(model.rememberedVoices) { voice in
                        HStack(spacing: theme.space3) {
                            VStack(alignment: .leading, spacing: theme.space1) {
                                Text(verbatim: voice.title)
                                Text(voice.count == 1 ? "Learned from 1 recording" : "Learned from \(voice.count) recordings")
                                    .font(theme.ui(theme.uiSizeSm))
                                    .foregroundStyle(theme.textMuted.color)
                            }
                            Spacer()
                            Button("Forget", role: .destructive) {
                                model.forgetVoice(voice.id)
                                forgotten = voice.isMe ? "JC Pad forgot your voice on this device." : "JC Pad forgot \(voice.name)'s voice on this device."
                            }
                            // Destructive actions read red (HIG), the theme's one danger color.
                            .foregroundStyle(theme.menuDanger.color)
                            .accessibilityLabel(voice.isMe ? "Forget Your Voice" : "Forget \(voice.name)'s Voice")
                            .accessibilityIdentifier("forget-voice-\(voice.isMe ? "you" : voice.name)")
                        }
                    }
                    if let forgotten {
                        Text(verbatim: forgotten)
                            .foregroundStyle(theme.textMuted.color)
                            .accessibilityIdentifier("voice-forgotten")
                    }
                    if model.rememberedVoices.count > 1 {
                        Button("Forget All Voices…", role: .destructive) { confirmsForgetAll = true }
                            .foregroundStyle(theme.menuDanger.color)
                            .accessibilityIdentifier("forget-all-voices")
                    }
                } header: {
                    PaneSectionHeader("Remembered Voices")
                } footer: {
                    Text("Label Speakers recognizes you and the people you name from numeric fingerprints of their voices, kept only on this device. They are never sent anywhere.")
                        .foregroundStyle(theme.textMuted.color)
                }
                .alert("Forget All Voices?", isPresented: $confirmsForgetAll) {
                    Button("Forget All") {
                        model.forgetAllVoices()
                        forgotten = "JC Pad forgot every remembered voice on this device."
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Label Speakers will not recognize anyone until you label voices again. This can't be undone.")
                }
            }
        }
        .onAppear {
            labelsAutomatically = model.labelsNewRecordingsAutomatically
            model.refreshRememberedVoices()
        }
    }
}
