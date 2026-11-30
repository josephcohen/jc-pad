import SwiftUI

/// Debate (Fable 5.2 vs. Google Neon), anchored on the open note.
/// Renders both the debate transcript and its generated Conclusion Doc in native `MarkdownEditor`
/// views so they inherit the writer's full editor typography (font, measure, line height, OLED dark
/// inks, and native `mdHighlightBg` point highlighting). On macOS it sits inside `ClaudePane` under
/// “‹ Claude”; on iPhone and iPad it opens full screen over the Claude tab (`PhoneDebateView`).
/// Rendering never reads credentials or starts a request.
struct DebatePane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.drawsGlass) private var drawsGlass
    @State private var focusText = ""
    @State private var interjectionText = ""
    @State private var chosenScope: AppModel.DebateScope = .note
    @FocusState private var fieldFocused: Bool

    private var debate: DebateController { model.noteDebate }
    private var showing: Bool { debate.sourcePath != nil && debate.sourcePath == model.openSheet?.path }

    private var scope: AppModel.DebateScope {
        model.debateScopes.contains(chosenScope) ? chosenScope : .note
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            #if os(macOS)
            DebateHeader()
            #endif
            DebateControls(scope: scopeBinding, focusText: $focusText, fieldFocused: $fieldFocused,
                           onStart: startDebate)
            if model.showsDebateResult {
                if model.debateTab == .conclusion && model.showsDebateConclusion {
                    DebateConclusionSurface(onRegenerate: generateConclusion)
                } else {
                    DebateTranscriptSurface(interjectionText: $interjectionText,
                                            onContinue: continueDebate,
                                            onConclusion: generateConclusion)
                }
            } else {
                DebateEmptyIntro()
            }
        }
        .padding(.top, theme.space4)
        .font(theme.ui(theme.uiSize))
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(drawsGlass ? Color.clear : theme.mainBg.color)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Debate")
        .onAppear {
            syncFocusFromSaved()
            fieldFocused = !model.showsDebateResult
            model.showDebateStream()
            model.showDebateConclusionStream()
            model.loadOpenDebate()
        }
        .onChange(of: model.openSheet?.path) {
            chosenScope = .note
            interjectionText = ""
            model.debateTab = .debate
            syncFocusFromSaved()
            model.showDebateStream()
            model.showDebateConclusionStream()
            model.loadOpenDebate()
        }
        .onChange(of: debate.focus) {
            if showing, !debate.focus.isEmpty, focusText != debate.focus {
                focusText = debate.focus
            }
        }
        .onChange(of: model.typography) {
            model.showDebateStream()
            model.showDebateConclusionStream()
        }
        .task(id: model.openSheet?.path) {
            guard let path = model.openSheet?.path else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { break }
                if !model.noteDebate.isLocallyBusy {
                    await model.noteDebate.reloadIfChangedElsewhere(path: path)
                    model.showDebateStream()
                    model.showDebateConclusionStream()
                }
            }
        }
    }

    private var scopeBinding: Binding<AppModel.DebateScope> {
        Binding(get: { scope }, set: { chosenScope = $0 })
    }

    private func syncFocusFromSaved() {
        if showing, !debate.focus.isEmpty {
            focusText = debate.focus
        } else if !showing {
            focusText = ""
        }
    }

    private func startDebate() {
        interjectionText = ""
        model.debateOpenNote(scope: scope, focus: focusText)
    }

    private func continueDebate() {
        let steer = interjectionText
        interjectionText = ""
        model.continueDebateOnOpenNote(scope: scope, interjection: steer)
    }

    private func generateConclusion() {
        model.generateDebateConclusion(scope: scope)
    }
}

#if os(macOS)
private struct DebateHeader: View {
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space1) {
            Text("Debate")
                .font(theme.ui(theme.aiWindowTitleSize, .medium))
                .accessibilityAddTraits(.isHeader)
            Text("Fable 5.2 & Google Neon")
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
        }
        .padding(.leading, theme.space5)
        .padding(.trailing, theme.drawerInset)
        .padding(.bottom, theme.space4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif

private struct DebateControls: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Binding var scope: AppModel.DebateScope
    @Binding var focusText: String
    var fieldFocused: FocusState<Bool>.Binding
    let onStart: () -> Void

    private var debate: DebateController { model.noteDebate }
    private var showing: Bool { debate.sourcePath != nil && debate.sourcePath == model.openSheet?.path }
    private var hasFinished: Bool { showing && debate.finishedMarkdown != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space3) {
            if model.debateScopes.count > 1 {
                scopePicker
            }
            TextField("What angle or question should they debate? Leave empty for the note's main idea",
                      text: $focusText, axis: .vertical)
                .lineLimit(1...3)
                .textFieldStyle(.roundedBorder)
                .focused(fieldFocused)
                .disabled(model.isDebateBusyOpenNote)
                .accessibilityLabel("Debate angle")
            actionRow
            DebateStatusSection(showing: showing)
        }
        .padding([.horizontal, .bottom], theme.space4)
        .controlSize(.small)
    }

    private var scopePicker: some View {
        let picker = Picker("Material", selection: $scope) {
            Text("This note only").tag(AppModel.DebateScope.note)
            if let project = model.analysisProject {
                Text(verbatim: "Project " + model.draftProjectLabel(project.folder)).tag(AppModel.DebateScope.project)
            }
        }
        .disabled(model.isDebateBusyOpenNote)
        #if os(macOS)
        let radios = picker.pickerStyle(.radioGroup)
        return ViewThatFits(in: .horizontal) {
            radios.horizontalRadioGroupLayout().fixedSize()
            radios
        }
        #else
        return picker.pickerStyle(.menu).fixedSize()
        #endif
    }

    @ViewBuilder
    private var actionRow: some View {
        HStack(spacing: theme.space3) {
            if model.isDebatingOpenNote || model.isGeneratingDebateConclusionOnOpenNote {
                Button("Stop") { debate.cancel() }
                    .secondaryAction()
                    .keyboardShortcut(model.noteEditorFocused ? nil : .cancelAction)
                    .help("Stops the current run (Esc)")
            } else if model.isDebatingRemotelyOnOpenNote {
                Button("New Debate", action: onStart)
                    .secondaryAction()
                    .disabled(true)
                    .help("Another device is currently running this debate")
            } else if hasFinished {
                Button("New Debate", action: onStart)
                    .secondaryAction()
                    .keyboardShortcut(model.noteEditorFocused ? nil : KeyboardShortcut(.return, modifiers: .command))
                    .disabled(!model.canDebateNote)
                    .help("Starts a fresh 3-round debate on this note")
            } else {
                Button("Debate", action: onStart)
                    .primaryAction(theme)
                    .keyboardShortcut(model.noteEditorFocused ? nil : KeyboardShortcut(.return, modifiers: .command))
                    .disabled(!model.canDebateNote)
                    .help("Fable 5.2 and Google Neon debate this note in three rounds")
            }
            #if os(macOS)
            if !model.noteEditorFocused && !model.isDebateBusyOpenNote && !model.showsDebateConclusion {
                Text("⌘↩").font(theme.ui(theme.uiSizeSm)).foregroundStyle(theme.textMuted.color)
            }
            #endif
            Spacer(minLength: 0)
            if model.showsDebateConclusion {
                Picker("View", selection: Bindable(model).debateTab) {
                    ForEach(DebatePaneTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("Debate view")
            }
        }
    }
}

private struct DebateStatusSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let showing: Bool

    private var debate: DebateController { model.noteDebate }

    var body: some View {
        if model.isDebatingOpenNote || model.isGeneratingDebateConclusionOnOpenNote {
            HStack(spacing: theme.space3) {
                BusySpinner(label: debate.statusLine.isEmpty ? "Working" : debate.statusLine)
                Text(verbatim: debate.statusLine.isEmpty ? "Working…" : debate.statusLine)
                    .foregroundStyle(theme.textMuted.color)
                    .lineLimit(2)
            }
        } else if model.isDebatingRemotelyOnOpenNote {
            let line = debate.statusLine.isEmpty
                ? "Running on another device…"
                : "Running on another device · \(debate.statusLine)"
            HStack(spacing: theme.space3) {
                BusySpinner(label: line)
                Text(verbatim: line)
                    .foregroundStyle(theme.textMuted.color)
                    .lineLimit(2)
            }
        } else if showing, debate.isDownloading {
            HStack(spacing: theme.space3) {
                BusySpinner(label: "Downloading debate from iCloud")
                Text("Downloading debate from iCloud…")
                    .foregroundStyle(theme.textMuted.color)
            }
        }
        if showing, debate.needsKey {
            VStack(alignment: .leading, spacing: theme.space2) {
                Text(verbatim: DebateEngine.missingKeysMessage(debate.missingKeys))
                    .foregroundStyle(theme.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
                #if os(macOS)
                SettingsLink { Text("Configure Keys in Settings…") }
                #else
                Button("Configure Keys in Settings…") { model.showSettings = true }
                #endif
            }
        } else if showing, let error = debate.error {
            Text(verbatim: error)
                .foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
        } else if showing, let notice = debate.notice {
            Text(verbatim: notice)
                .foregroundStyle(theme.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct DebateEmptyIntro: View {
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space3) {
            Text("Fable 5.2 and Google Neon write blind opening takes on this note, challenge each other's weakest assumptions, and name the crux.")
                .foregroundStyle(theme.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
            Text("Highlight any point during or after the debate, then generate a Conclusion Doc anchored on what matters most. Sends this note to Anthropic and Google using your API keys.")
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, theme.space5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Debate transcript rendered in the writer's own editor typography (`MarkdownEditor`), with
/// point highlighting, Conclusion Doc generation, optional writer steer, and save footer.
private struct DebateTranscriptSurface: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Binding var interjectionText: String
    let onContinue: () -> Void
    let onConclusion: () -> Void

    private var debate: DebateController { model.noteDebate }

    var body: some View {
        VStack(spacing: 0) {
            theme.mdHr.color.frame(height: theme.notePanelDividerWidth)
            DebateHighlightBar(onConclusion: onConclusion)
            theme.mdHr.color.frame(height: theme.notePanelDividerWidth)
            MarkdownEditor(controller: model.debateEditor)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if debate.canContinue {
                DebateContinueBar(interjectionText: $interjectionText, onContinue: onContinue)
            }
            if debate.finishedMarkdown != nil {
                theme.mdHr.color.frame(height: theme.notePanelDividerWidth)
                DebateFooter()
            }
        }
        .onChange(of: debate.turns) { model.showDebateStream() }
        .onChange(of: debate.activeSpeakers) { model.showDebateStream() }
        .onChange(of: debate.highlights) { model.pushDebateHighlights() }
        .onAppear { model.showDebateStream() }
    }
}

/// Contextual Highlight / Remove Highlight bar + Conclusion Doc button right above the transcript.
private struct DebateHighlightBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let onConclusion: () -> Void

    private var debate: DebateController { model.noteDebate }
    private var highlightCount: Int { debate.highlights.count }

    var body: some View {
        HStack(spacing: theme.space3) {
            highlightControl
            Spacer(minLength: theme.space2)
            if debate.canGenerateConclusion {
                if model.showsDebateConclusion {
                    Button("Update Conclusion", action: onConclusion)
                        .secondaryAction()
                        .help("Regenerates the Conclusion Doc using the latest rounds and highlights")
                } else {
                    Button("Conclusion Doc", action: onConclusion)
                        .primaryAction(theme)
                        .help(highlightCount > 0
                              ? "Generates a Conclusion Doc weighing your \(highlightCount) highlighted \(highlightCount == 1 ? "point" : "points")"
                              : "Synthesizes this debate into a decision-ready Conclusion Doc")
                }
            }
        }
        .controlSize(.small)
        .padding(.horizontal, theme.space5)
        .padding(.vertical, theme.space2)
    }

    @ViewBuilder
    private var highlightControl: some View {
        switch model.debateHighlightAction {
        case .highlight:
            Button {
                model.highlightDebateSelection()
            } label: {
                Label("Highlight", systemImage: "highlighter")
            }
            .secondaryAction()
            .keyboardShortcut("h", modifiers: [.shift, .command])
            .help("Highlights the selected point so Conclusion Doc weighs it (⇧⌘H)")
        case .remove:
            Button {
                model.removeDebateSelectionHighlight()
            } label: {
                Label("Remove Highlight", systemImage: "highlighter")
            }
            .secondaryAction()
            .keyboardShortcut("h", modifiers: [.shift, .command])
            .help("Removes this highlight (⇧⌘H)")
        case .none:
            if highlightCount > 0 {
                Label("\(highlightCount) highlighted", systemImage: "highlighter")
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                    .lineLimit(1)
            } else {
                Text("Select any point to highlight")
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                    .lineLimit(1)
            }
        }
    }
}

private struct DebateContinueBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Binding var interjectionText: String
    let onContinue: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            theme.mdHr.color.frame(height: theme.notePanelDividerWidth)
            HStack(alignment: .bottom, spacing: theme.space3) {
                TextField("Steer the next round (optional)", text: $interjectionText, axis: .vertical)
                    .lineLimit(1...3)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Steer the next round")
                    .onSubmit {
                        if model.noteDebate.canContinue { onContinue() }
                    }
                Button("Another Round", action: onContinue)
                    .secondaryAction()
                    .disabled(!model.canDebateNote || !model.noteDebate.canContinue)
                    .help("Runs one more back-and-forth exchange between Fable 5.2 and Google Neon")
            }
            .controlSize(.small)
            .padding(.horizontal, theme.space5)
            .padding(.vertical, theme.space3)
        }
    }
}

private struct DebateFooter: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.drawsGlass) private var drawsGlass

    var body: some View {
        let stats = DebateEngine.stats(turns: model.noteDebate.completedTurns)
        let roundsText = "\(stats.rounds) \(stats.rounds == 1 ? "round" : "rounds")"
        let wordsText = "\(stats.words) \(stats.words == 1 ? "word" : "words")"
        return HStack(spacing: theme.space3) {
            Text(verbatim: "\(roundsText) · \(wordsText)")
                .font(theme.ui(theme.uiSizeSm).monospacedDigit())
                .foregroundStyle(theme.textMuted.color)
                .lineLimit(1)
            Spacer(minLength: theme.space2)
            Button("Keep as Note") { model.keepDebateAsNote() }
                .secondaryAction()
                .disabled(!model.canKeepDebate)
                .help("Saves the debate transcript as a note beside this one")
            Button("Add to Note") { model.addDebateToNote() }
                .secondaryAction()
                .disabled(!model.canAddDebateToNote)
                .help("Inserts the debate transcript into this note as its own section")
        }
        .controlSize(.small)
        .padding(.horizontal, theme.space5)
        .padding(.vertical, theme.space2)
        .frame(maxWidth: .infinity, minHeight: theme.statusbarHeight, alignment: .leading)
        .background(drawsGlass ? Color.clear : theme.statusbarBg.color)
    }
}

/// Generated Conclusion Doc rendered in native editor typography with Save / Add to Note footer.
private struct DebateConclusionSurface: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.drawsGlass) private var drawsGlass
    let onRegenerate: () -> Void

    private var debate: DebateController { model.noteDebate }

    var body: some View {
        VStack(spacing: 0) {
            theme.mdHr.color.frame(height: theme.notePanelDividerWidth)
            MarkdownEditor(controller: model.debateConclusionEditor)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if debate.finishedConclusion != nil {
                theme.mdHr.color.frame(height: theme.notePanelDividerWidth)
                footer
            }
        }
        .onChange(of: debate.conclusion) { model.showDebateConclusionStream() }
        .onChange(of: debate.isGeneratingConclusion) { model.showDebateConclusionStream() }
        .onAppear { model.showDebateConclusionStream() }
    }

    private var footer: some View {
        let words = MarkdownText.stats(debate.finishedConclusion ?? "").words
        let highlightCount = debate.highlights.count
        let meta = highlightCount > 0
            ? "\(words) words · \(highlightCount) highlighted"
            : "Conclusion · \(words) \(words == 1 ? "word" : "words")"
        let buttons = HStack(spacing: theme.space2) {
            Button("Regenerate", action: onRegenerate)
                .secondaryAction()
                .disabled(!debate.canGenerateConclusion)
                .help("Rewrites the Conclusion Doc from the current rounds and highlights")
            Button("Add to Note") { model.addDebateConclusionToNote() }
                .secondaryAction()
                .disabled(!model.canAddDebateConclusionToNote)
                .help("Inserts the Conclusion Doc into this note as its own section")
            Button("Keep as Note") { model.keepDebateConclusionAsNote() }
                .primaryAction(theme)
                .disabled(!model.canKeepDebateConclusion)
                .help("Saves the Conclusion Doc as a new note beside this one and opens it")
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: theme.space3) {
                Text(verbatim: meta)
                    .font(theme.ui(theme.uiSizeSm).monospacedDigit())
                    .foregroundStyle(theme.textMuted.color)
                    .lineLimit(1)
                Spacer(minLength: theme.space2)
                buttons
            }
            VStack(alignment: .leading, spacing: theme.space2) {
                Text(verbatim: meta)
                    .font(theme.ui(theme.uiSizeSm).monospacedDigit())
                    .foregroundStyle(theme.textMuted.color)
                    .lineLimit(1)
                buttons
            }
        }
        .controlSize(.small)
        .padding(.horizontal, theme.space5)
        .padding(.vertical, theme.space2)
        .frame(maxWidth: .infinity, minHeight: theme.statusbarHeight, alignment: .leading)
        .background(drawsGlass ? Color.clear : theme.statusbarBg.color)
    }
}

#if os(iOS)
/// iPhone and iPad: Debate opens full screen over the note's Claude tab, matching PhoneAnalysisView.
struct PhoneDebateView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            DebatePane()
                .navigationTitle(model.debateTab == .conclusion && model.showsDebateConclusion ? "Conclusion" : "Debate")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { model.showPhoneDebate = false }
                            .accessibilityLabel("Close Debate")
                    }
                }
        }
    }
}
#endif
