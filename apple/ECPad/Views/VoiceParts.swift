import SwiftUI

/// The words as they are spoken (the iPhone recording screen, the Mac sheet): the finalized words
/// in ink, the tail the transcriber is still recognizing muted, following the newest words.
struct LiveTranscriptView: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let transcript: LiveTranscript
    let size: CGFloat
    /// Shown muted until the first words.
    let placeholder: String

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if transcript.isEmpty {
                        Text(placeholder).foregroundStyle(theme.textMuted.color)
                    } else {
                        Text(words)
                    }
                    Color.clear.frame(height: 1).id(LiveTranscript.endID)
                }
                .font(theme.ui(size))
                .lineSpacing(size * theme.voiceTranscriptLineSpacing)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
            .scrollIndicators(.hidden)
            .onChange(of: transcript.revision) {
                withAnimation(Motion.animation(.easeOut(duration: theme.drawerAnimation), reduced: reduceMotion)) {
                    proxy.scrollTo(LiveTranscript.endID, anchor: .bottom)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Transcript")
        .accessibilityAddTraits(.updatesFrequently)
    }

    private var words: AttributedString {
        let shown = transcript.display
        var head = AttributedString(shown.finalized)
        head.foregroundColor = theme.textPrimary.color
        var tail = AttributedString(shown.volatile)
        tail.foregroundColor = theme.textMuted.color
        return head + tail
    }
}

/// The input level as a row of `VoiceLevels.count` bars, newest at the right: ink while
/// recording, muted while paused. Reduce Motion: one still bar.
struct VoiceLevelMeter: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let levels: VoiceLevels
    let active: Bool

    var body: some View {
        let color = (active ? theme.textPrimary : theme.textMuted).color
        Group {
            if reduceMotion {
                Capsule().fill(color)
                    .frame(width: theme.voiceMeterWidth, height: theme.voiceMeterBar)
            } else {
                HStack(spacing: theme.voiceMeterGap) {
                    ForEach(levels.values.indices, id: \.self) { index in
                        Capsule().fill(color)
                            .frame(width: theme.voiceMeterBar,
                                   height: max(theme.voiceMeterBar, CGFloat(levels.values[index]) * theme.voiceMeterHeight))
                    }
                }
            }
        }
        .frame(height: theme.voiceMeterHeight)
        .accessibilityHidden(true)
    }
}

/// “Save to: Journal ▾” (the iPhone recording screen): where the words go, changeable until they
/// are written; the same choices as the Mac sheet's menu.
struct VoiceDestinationMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let voice = model.voice!
        let name = model.voiceDestinationName(voice.destination)
        Menu {
            Picker("Save to", selection: Binding(get: { voice.destination }, set: { model.chooseVoiceDestination($0) })) {
                ForEach(model.voiceDestinations, id: \.destination) { option in
                    Text(verbatim: option.label).tag(option.destination)
                }
            }
            .pickerStyle(.inline)
        } label: {
            VoiceMenuLabel(caption: "Save to:", value: name)
        }
        .voiceMenu(disabled: voice.stage == .writing || voice.stage == .done)
        .accessibilityLabel("Save to")
        .accessibilityValue(name)
    }
}

/// “Format: Summary ▾” (the iPhone recording screen, under “Save to”; hidden for the journal): how
/// the words are written (`VoiceFormat`), changeable until they are written; the Mac sheet's choices.
struct VoiceFormatMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let voice = model.voice!
        Menu {
            Picker("Format", selection: Binding(get: { voice.format }, set: { voice.chooseFormat($0) })) {
                ForEach(VoiceFormat.allCases) { format in
                    Text(verbatim: format.title).tag(format)
                }
            }
            .pickerStyle(.inline)
        } label: {
            VoiceMenuLabel(caption: "Format:", value: voice.format.title)
        }
        .voiceMenu(disabled: voice.stage == .writing || voice.stage == .done)
        .accessibilityLabel("Format")
        .accessibilityValue(voice.format.title)
    }
}

/// A recording screen menu's glass capsule: the caption muted, the value strong, a chevron.
private struct VoiceMenuLabel: View {
    @Environment(\.theme) private var theme
    let caption: String
    let value: String

    var body: some View {
        HStack(spacing: theme.space2) {
            Text(caption).foregroundStyle(theme.textMuted.color)
            Text(verbatim: value).fontWeight(theme.uiWeightStrong).lineLimit(1)
            Image(systemName: "chevron.down")
                .font(theme.glyph(theme.uiSizeSm, .semibold))
                .foregroundStyle(theme.textMuted.color)
        }
        .font(theme.ui(theme.voiceMenuSize))
        .foregroundStyle(theme.textPrimary.color)
        .padding(.horizontal, theme.space4)
        .frame(minHeight: theme.voiceSideButtonSize * 0.75)
        .ecGlass(.control, in: Capsule())
        .contentShape(Capsule())
    }
}

private extension View {
    /// The recording screen's menus: a button-styled menu, no indicator, its own size.
    func voiceMenu(disabled: Bool) -> some View {
        self
            .menuStyle(.button)
            .buttonStyle(.plain)
            #if os(macOS)
            .menuIndicator(.hidden)
            #endif
            .fixedSize()
            .disabled(disabled)
    }
}
