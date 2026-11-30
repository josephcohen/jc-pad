import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Format Voice Note › Label Speakers… (2026-11-24, Mac and iOS): tells the voices of a voice
/// memo's recording apart on this device. Step 1: the recording (picked by him when it is not
/// certain which kept recording is the note's) and how many voices. Step 2: the passes, in plain
/// words, cancellable; on iOS the screen stays awake and leaving the app stops them cleanly. Step
/// 3: who is speaking (each voice's share, a few of its longer turns and a “This is” menu: Me, a
/// remembered person, New Person… with a name field, or Unnamed) and how to rewrite the note, then
/// Label (`AppModel.applySpeakerLabels`, one undo step). One voice only is a result with Back and
/// Done. Theme tokens only.
struct LabelSpeakersSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var session: SpeakerLabelSession
    /// Whether the voice model had to be downloaded for this run (step 2 lists that step only then).
    @State private var downloads = false
    /// The New Person field being typed in (by voice id).
    @FocusState private var focusedName: String?
    var height: CGFloat?

    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 0) {
            header
            scroll
            HStack(spacing: theme.space3) {
                Spacer()
                secondaryButton
                primaryButton
            }
            .controlSize(.large)
            .padding(theme.space5)
        }
        .modifier(SheetLook())
        .frame(width: theme.settingsWidth, height: height ?? theme.noteSettingsHeight)
        .accessibilityIdentifier("label-speakers-sheet")
        #else
        // iOS: the title in the bar, Cancel leading and the step's one action trailing (HIG sheets).
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                subtitle
                    .padding([.horizontal, .top], theme.space5)
                scroll
            }
            .modifier(SheetLook())
            .navigationTitle("Label Speakers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { secondaryButton }
                ToolbarItem(placement: .confirmationAction) { primaryButton }
            }
        }
        // The bar's buttons sit outside the content: they take the monochrome accent here too.
        .tint(theme.accent.color)
        .presentationDetents([.large])
        .interactiveDismissDisabled(session.isWorking || session.stage == .applying)
        .onChange(of: session.isWorking, initial: true) { UIApplication.shared.isIdleTimerDisabled = session.isWorking }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .onChange(of: scenePhase) { if scenePhase == .background { session.stopForBackground() } }
        .accessibilityIdentifier("label-speakers-sheet")
        #endif
    }

    private struct SheetLook: ViewModifier {
        @Environment(\.theme) private var theme
        func body(content: Content) -> some View {
            content
                .font(theme.ui(theme.uiSize))
                .foregroundStyle(theme.textPrimary.color)
                .tint(theme.accent.color)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(theme.mainBg.color)
        }
    }

    private var scroll: some View {
        ScrollViewReader { proxy in
            ScrollView {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, theme.space5)
                    .padding(.vertical, theme.space4)
            }
            // A name field being typed in stays in view (above the iOS keyboard), and leaving one
            // checks its name (HIG: validate on leaving the field).
            .onChange(of: focusedName) { left, now in
                if let left, left != now { session.leftNames.insert(left) }
                if let now { withAnimation { proxy.scrollTo(Self.nameAnchor(now), anchor: .center) } }
            }
        }
    }

    private static func nameAnchor(_ voice: String) -> String { "label-speakers-name-" + voice }

    private var header: some View {
        VStack(alignment: .leading, spacing: theme.space1) {
            Text("Label Speakers").font(theme.ui(theme.aiWindowTitleSize, .semibold))
                .accessibilityAddTraits(.isHeader)
            subtitle
        }
        .padding([.horizontal, .top], theme.space5)
    }

    private var subtitle: some View {
        Text("Tells the voices in the recording apart, on this device.")
            .font(theme.ui(theme.uiSizeSm))
            .foregroundStyle(theme.textMuted.color)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var content: some View {
        switch session.stage {
        case .choose: choose
        case .working(let step, let fraction): working(step, fraction)
        case .review: review
        case .oneVoice(let isYou): oneVoice(isYou)
        case .applying: applying
        case .failed(let message): failed(message)
        }
    }

    // MARK: Step 1

    private var choose: some View {
        VStack(alignment: .leading, spacing: theme.space5) {
            VStack(alignment: .leading, spacing: theme.space2) {
                sectionTitle("Recording")
                if session.isCertain, let recording = session.selected {
                    Text(verbatim: recording.label)
                        .accessibilityIdentifier("label-speakers-recording")
                } else {
                    Text("Choose this note's recording. This device keeps recordings for 30 days.")
                        .font(theme.ui(theme.uiSizeSm))
                        .foregroundStyle(theme.textMuted.color)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(session.recordings) { recording in
                        ChoiceRow(selected: session.selected?.url == recording.url) {
                            Text(verbatim: recording.label)
                        } action: {
                            session.selected = recording
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: theme.space2) {
                sectionTitle("Speakers")
                Picker("Speakers", selection: $session.speakers) {
                    ForEach(SpeakerLabelSession.SpeakerCount.allCases) { Text(verbatim: $0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel("Speakers")
                Text(session.keepVoicesApart
                     ? "This time EC Pad keeps apart every voice it finds, even voices that sound alike."
                     : "Saying how many voices there are works better than letting EC Pad guess.")
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("label-speakers-count-hint")
            }
            Text(model.speakerLabelEngine.diarizer.isModelPresent()
                 ? "The recording never leaves this device."
                 : "The first time, EC Pad downloads its voice model (about 21 MB). The recording never leaves this device.")
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Step 2

    private func working(_ step: SpeakerLabelEngine.Step, _ fraction: Double) -> some View {
        VStack(alignment: .leading, spacing: theme.space4) {
            ForEach(steps, id: \.step) { item in
                HStack(spacing: theme.space3) {
                    Image(systemName: symbol(item.step, current: step))
                        .foregroundStyle(item.step == step ? theme.textPrimary.color : theme.textMuted.color)
                        .frame(width: theme.drawerIconSize)
                    Text(verbatim: item.title)
                        .foregroundStyle(item.step == step ? theme.textPrimary.color : theme.textMuted.color)
                }
            }
            ProgressView(value: min(1, max(0, fraction)))
                .tint(theme.textMuted.color)
                .accessibilityLabel(steps.first { $0.step == step }?.title ?? "Working")
            Text(stepHint(step))
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { if step == .downloading { downloads = true } }
        .onChange(of: step) { if step == .downloading { downloads = true } }
    }

    private var steps: [(step: SpeakerLabelEngine.Step, title: String)] {
        var steps: [(SpeakerLabelEngine.Step, String)] = []
        if downloads { steps.append((.downloading, "Downloading the voice model (once)")) }
        steps.append((.reading, "Reading the recording"))
        steps.append((.separating, "Separating the voices"))
        return steps
    }

    private func symbol(_ step: SpeakerLabelEngine.Step, current: SpeakerLabelEngine.Step) -> String {
        let order: [SpeakerLabelEngine.Step] = [.downloading, .reading, .separating]
        let at = order.firstIndex(of: current) ?? 0, mine = order.firstIndex(of: step) ?? 0
        return mine < at ? "checkmark.circle" : mine == at ? "circle.dotted" : "circle"
    }

    private func stepHint(_ step: SpeakerLabelEngine.Step) -> String {
        #if os(iOS)
        let stay = " Keep EC Pad open until it finishes."
        #else
        let stay = ""
        #endif
        switch step {
        case .downloading: return "Only this once. Nothing else goes over the network." + stay
        case .reading, .separating: return "A long recording takes a few minutes. Nothing is written until you apply it." + stay
        }
    }

    // MARK: Step 3

    private var review: some View {
        VStack(alignment: .leading, spacing: theme.space5) {
            VStack(alignment: .leading, spacing: theme.space3) {
                sectionTitle("Who is speaking?")
                let percents = SpeakerSummaries.percentages(session.voices)
                ForEach(Array(session.voices.enumerated()), id: \.element.id) { index, voice in
                    voiceRow(index, voice, percent: percents[index])
                }
                if let problem = session.labelProblem {
                    // Why Label waits, said near the rows (never a silently dead button).
                    Label { Text(verbatim: problem) } icon: { Image(systemName: "info.circle") }
                        .font(theme.ui(theme.uiSizeSm))
                        .foregroundStyle(theme.textPrimary.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("label-speakers-reason")
                }
                if session.wordsDiffer {
                    Text("These words differ from the note's transcript. Check that this is the note's recording.")
                        .font(theme.ui(theme.uiSizeSm))
                        .foregroundStyle(theme.textPrimary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Toggle("Remember Voices on This Device", isOn: $session.rememberVoice)
                    .padding(.top, theme.space2)
                    .accessibilityIdentifier("label-speakers-remember-voice")
                Text("EC Pad keeps a numeric fingerprint of your voice and of each voice you name on this device so it can pick them next time. Nothing is sent anywhere.")
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: theme.space2) {
                sectionTitle("Rewrite the note as")
                Picker("Rewrite the note as", selection: $session.rewrite) {
                    ForEach(SpeakerLabelSession.Rewrite.all) { Text(verbatim: $0.title).tag($0) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("Rewrite the note as")
                Text("The transcript becomes the recording's words with who said them. A rewrite sends that transcript, names included, to Claude, as Format Voice Note does. Undo puts the note back.")
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// One voice: its share, who it was recognized as (in words, no percentages), a few longer
    /// turns, the “This is” menu and, for a New Person, the labeled name field with its message.
    private func voiceRow(_ index: Int, _ voice: SpeakerSummary, percent: Int) -> some View {
        let choice = session.choice(voice.id)
        return VStack(alignment: .leading, spacing: theme.space2) {
            Text(verbatim: "Voice \(index + 1) · \(percent)% of the talking")
                .font(theme.ui(theme.uiSize, .medium))
            if let person = session.recognizedPerson(voice.id) {
                Label(person.isMe ? "Recognized as you" : "Recognized as \(person.name)", systemImage: "person.crop.circle.badge.checkmark")
                    .font(theme.ui(theme.uiSizeSm, .medium))
                    .foregroundStyle(theme.textPrimary.color)
                    .accessibilityIdentifier("label-speakers-recognized")
            }
            ForEach(Array(voice.excerpts.enumerated()), id: \.offset) { _, excerpt in
                Text(verbatim: "“\(excerpt)”")
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: theme.space3) {
                Text("This is")
                Picker("This is", selection: Binding(get: { session.choice(voice.id) }, set: { new in
                    session.choose(new, for: voice.id)
                    if new == .newPerson { focusedName = voice.id }
                })) {
                    Text("Me").tag(SpeakerLabelSession.Choice.me)
                    ForEach(session.people) { person in
                        Text(verbatim: person.name).tag(SpeakerLabelSession.Choice.person(person.id))
                    }
                    Divider()
                    Text("New Person…").tag(SpeakerLabelSession.Choice.newPerson)
                    Text("Unnamed").tag(SpeakerLabelSession.Choice.unnamed)
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("Voice \(index + 1) is")
                .accessibilityIdentifier("label-speakers-this-is-\(index + 1)")
                #if os(iOS)
                .frame(minHeight: theme.minimumHitTarget)
                #endif
            }
            .padding(.top, theme.space1)
            if choice == .newPerson {
                nameField(index, voice.id)
            }
        }
        .padding(.horizontal, theme.drawerRowPadX)
        .padding(.vertical, theme.space3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.drawerRowRadius).fill(theme.rowHover.color))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("label-speakers-voice-\(index + 1)")
    }

    /// A New Person's name: a visible label, the field (pasting works; Return labels when all is
    /// well), and the name's problem beside it once he has left the field.
    private func nameField(_ index: Int, _ voice: String) -> some View {
        VStack(alignment: .leading, spacing: theme.space1) {
            HStack(spacing: theme.space3) {
                Text("Name")
                TextField("Name", text: Binding(get: { session.newNames[voice] ?? "" }, set: { session.newNames[voice] = $0 }),
                          prompt: Text("Their name"))
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedName, equals: voice)
                    .onSubmit {
                        session.leftNames.insert(voice)
                        if session.canApply { model.applySpeakerLabels(session) }
                    }
                    #if os(iOS)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .textContentType(.name)
                    .submitLabel(.done)
                    .frame(minHeight: theme.minimumHitTarget)
                    #endif
                    .accessibilityLabel("Name for Voice \(index + 1)")
                    .accessibilityIdentifier("label-speakers-name-\(index + 1)")
            }
            if let problem = session.shownNameProblem(voice) {
                Label { Text(verbatim: problem) } icon: { Image(systemName: "exclamationmark.circle") }
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("label-speakers-name-problem-\(index + 1)")
            }
        }
        .id(Self.nameAnchor(voice))
    }

    /// One voice after the same-person join: a result, not an error. Done closes; Back runs it
    /// again with every voice kept apart, in case two people really are speaking.
    private func oneVoice(_ isYou: Bool) -> some View {
        VStack(alignment: .leading, spacing: theme.space2) {
            Label {
                Text(isYou ? "Only your voice is in this recording, so there is nothing to label."
                     : "Only one voice is in this recording, so there is nothing to label.")
            } icon: {
                Image(systemName: isYou ? "person.crop.circle.badge.checkmark" : "person.crop.circle")
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("label-speakers-one-voice")
            Text("Nothing was written to the note. If someone else is speaking too, go back and run it again: EC Pad then keeps apart every voice it finds.")
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var applying: some View {
        HStack(spacing: theme.space3) {
            ProgressView().controlSize(.small)
            Text(verbatim: { if case .format(let format) = session.rewrite { "Rewriting the note as \(format.title) with Claude…" } else { "Labeling…" } }())
                .foregroundStyle(theme.textMuted.color)
        }
    }

    private func failed(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: theme.space2) {
            Label { Text(verbatim: message) } icon: { Image(systemName: "exclamationmark.circle") }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("label-speakers-message")
            Text("Nothing was written to the note.")
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
        }
    }

    // MARK: Parts

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(theme.ui(theme.uiSizeSm, .semibold)).foregroundStyle(theme.textMuted.color)
            .accessibilityAddTraits(.isHeader)
    }

    /// Cancel at every step but Apply's wait: it closes the sheet (while the passes run it stops
    /// them and goes back to the first step). Nothing is written until Label (the last step).
    /// After a one-voice result: Back, to run it again with every voice kept apart.
    @ViewBuilder
    private var secondaryButton: some View {
        switch session.stage {
        case .choose, .review, .failed:
            Button("Cancel") { model.closeLabelSpeakers() }
                .keyboardShortcut(.cancelAction)
        case .working:
            Button("Cancel") { session.cancel() }
                .keyboardShortcut(.cancelAction)
        case .oneVoice:
            Button("Back") { session.goBackKeepingVoicesApart() }
                .accessibilityIdentifier("label-speakers-back")
        case .applying:
            EmptyView()
        }
    }

    /// The step's one primary action: Find Voices, Label, Try Again after a failure, or Done after
    /// a one-voice result.
    @ViewBuilder
    private var primaryButton: some View {
        switch session.stage {
        case .choose:
            Button("Find Voices") { model.labelSpeakers(session) }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!session.canLabel)
        case .review:
            Button("Label") { model.applySpeakerLabels(session) }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!session.canApply)
        case .failed:
            Button("Try Again") { session.retry() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
        case .oneVoice:
            // A result: Done closes (Return), and so does Esc; nothing was written.
            Button("Done") { model.closeLabelSpeakers() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .background {
                    // Esc closes too (no Cancel: there is nothing to cancel).
                    Button("Close") { model.closeLabelSpeakers() }
                        .keyboardShortcut(.cancelAction)
                        .opacity(0)
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                }
        case .working, .applying:
            EmptyView()
        }
    }
}

/// A row to pick one of: the content, a check when chosen, the selection's quiet fill; at least
/// 44 pt tall on iOS.
private struct ChoiceRow<Content: View>: View {
    @Environment(\.theme) private var theme
    let selected: Bool
    @ViewBuilder let content: () -> Content
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: theme.space3) {
                // Sized by the text (no fixed column), so it keeps its gap at large text sizes.
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(theme.ui(theme.uiSize))
                    .foregroundStyle(selected ? theme.textPrimary.color : theme.iconFg.color)
                    .padding(.top, theme.space1)
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, theme.drawerRowPadX)
            .padding(.vertical, theme.space2)
            #if os(iOS)
            .frame(minHeight: theme.minimumHitTarget)
            #else
            .frame(minHeight: theme.drawerRowHeight)
            #endif
            .background(RoundedRectangle(cornerRadius: theme.drawerRowRadius).fill(selected ? theme.rowHighlight.color : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
