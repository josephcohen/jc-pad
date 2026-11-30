import SwiftUI

/// Dedicated Project Debate Doc in the detail column (`ProjectMasterDocs.debatePath(folder)`):
/// Fable 5.2 and Google Neon debate the whole project (AI Doc, My Doc, highlights, and items) in
/// the full centered reading column (`MarkdownEditor`), with point highlighting, live iCloud sync
/// across Mac and iPhone, writer-steered follow-up rounds, and Conclusion Doc generation.
struct ProjectDebateView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let item: ProjectItem

    @State private var focusText = ""
    @State private var interjectionText = ""

    private var folder: String { (item.target as NSString).deletingLastPathComponent }
    private var debate: DebateController { model.noteDebate }
    private var showing: Bool { debate.sourcePath == item.target }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
            controlsBar
            if model.showsDebateResult {
                if model.debateTab == .conclusion && model.showsDebateConclusion {
                    conclusionBody
                } else {
                    transcriptBody
                }
            } else {
                emptyBody
            }
        }
        .font(theme.ui(theme.uiSize))
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(theme.mainBg.color)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Debate · \(item.subtitle)")
        .onAppear {
            syncFocus()
            model.showDebateStream()
            model.showDebateConclusionStream()
            model.loadOpenDebate()
        }
        .onChange(of: item.target) {
            interjectionText = ""
            model.debateTab = .debate
            syncFocus()
            model.showDebateStream()
            model.showDebateConclusionStream()
            model.loadOpenDebate()
        }
        .onChange(of: debate.focus) {
            if showing, !debate.focus.isEmpty, focusText != debate.focus { focusText = debate.focus }
        }
        .onChange(of: model.typography) {
            model.showDebateStream()
            model.showDebateConclusionStream()
        }
        .task(id: item.target) {
            let path = item.target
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

    private var topInset: CGFloat {
        #if os(macOS)
        theme.titleBarHeight + theme.space2
        #else
        theme.space3
        #endif
    }

    /// Matches `SynthesisPreview`'s clean top bar (title, participants, AI Doc & Back links on Mac).
    private var headerBar: some View {
        HStack(alignment: .firstTextBaseline, spacing: theme.space3) {
            Text(verbatim: "Debate · " + item.subtitle)
                .font(theme.ui(theme.uiSize, .medium))
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(1)
            Text("Fable 5.2 & Google Neon")
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
                .lineLimit(1)
            Spacer(minLength: theme.space2)
            #if os(macOS)
            if model.projectSynthesisText(folder) != nil {
                Button("Open AI Doc") { model.openProjectSynthesis(folder) }
                    .buttonStyle(.plain)
                    .font(theme.ui(theme.uiSizeSm, .medium))
                    .foregroundStyle(theme.textMuted.color)
            }
            Button("Back to Project") { model.openProject(folder) }
                .buttonStyle(.plain)
                .font(theme.ui(theme.uiSizeSm, .medium))
                .foregroundStyle(theme.textMuted.color)
            #endif
        }
        .padding(.horizontal, theme.space6)
        .padding(.top, topInset)
        .padding(.bottom, theme.space3)
    }

    /// Centered controls aligned with the reading measure (`editorMeasure`).
    private var controlsBar: some View {
        VStack(alignment: .leading, spacing: theme.space3) {
            HStack(alignment: .center, spacing: theme.space3) {
                TextField("What question or decision should they debate? Leave empty for this project's core strategy",
                          text: $focusText, axis: .vertical)
                    .lineLimit(1...3)
                    .textFieldStyle(.roundedBorder)
                    .disabled(model.isDebateBusyOpenNote)
                    .accessibilityLabel("Project debate angle")
                primaryControl
            }
            HStack(spacing: theme.space3) {
                statusView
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
                    .accessibilityLabel("Project debate view")
                }
            }
        }
        .controlSize(.small)
        .frame(maxWidth: theme.editorMeasure, alignment: .leading)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, theme.space6)
        .padding(.bottom, theme.space3)
    }

    @ViewBuilder
    private var primaryControl: some View {
        if model.isDebatingOpenNote || model.isGeneratingDebateConclusionOnOpenNote {
            Button("Stop") { debate.cancel() }
                .secondaryAction()
                .keyboardShortcut(.cancelAction)
        } else if model.isDebatingRemotelyOnOpenNote {
            Button("New Debate") { startDebate() }
                .secondaryAction()
                .disabled(true)
        } else if showing && debate.finishedMarkdown != nil {
            Button("New Debate") { startDebate() }
                .secondaryAction()
                .disabled(!model.canDebateProject(folder))
        } else {
            Button("Debate") { startDebate() }
                .primaryAction(theme)
                .disabled(!model.canDebateProject(folder))
        }
    }

    @ViewBuilder
    private var statusView: some View {
        if model.isDebatingOpenNote || model.isGeneratingDebateConclusionOnOpenNote {
            HStack(spacing: theme.space2) {
                BusySpinner(label: debate.statusLine.isEmpty ? "Working" : debate.statusLine)
                Text(verbatim: debate.statusLine.isEmpty ? "Working…" : debate.statusLine)
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                    .lineLimit(2)
            }
        } else if model.isDebatingRemotelyOnOpenNote {
            let line = debate.statusLine.isEmpty ? "Running on another device…" : "Running on another device · \(debate.statusLine)"
            HStack(spacing: theme.space2) {
                BusySpinner(label: line)
                Text(verbatim: line)
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                    .lineLimit(2)
            }
        } else if showing, debate.isDownloading {
            HStack(spacing: theme.space2) {
                BusySpinner(label: "Downloading debate from iCloud")
                Text("Downloading debate from iCloud…")
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
            }
        } else if showing, debate.needsKey {
            HStack(spacing: theme.space3) {
                Text(verbatim: DebateEngine.missingKeysMessage(debate.missingKeys))
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                #if os(macOS)
                SettingsLink { Text("Configure Keys…") }
                #else
                Button("Configure Keys…") { model.showSettings = true }
                #endif
            }
        } else if showing, let error = debate.error {
            Text(verbatim: error)
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
        } else if showing, let notice = debate.notice {
            Text(verbatim: notice)
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var emptyBody: some View {
        VStack(alignment: .leading, spacing: theme.space3) {
            theme.mdHr.color.frame(height: theme.notePanelDividerWidth)
            VStack(alignment: .leading, spacing: theme.space3) {
                Text("Fable 5.2 and Google Neon read this project's AI Doc, My Doc, notes, and highlights, write blind opening takes, challenge each other's weakest assumptions, and name the crux.")
                    .foregroundStyle(theme.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Highlight any point to weigh it into a Conclusion Doc. Syncs live across your Mac and iPhone. Sends project material to Anthropic and Google using your API keys.")
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: theme.editorMeasure, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, theme.space6)
            .padding(.top, theme.space6)
            Spacer(minLength: 0)
        }
    }

    private var transcriptBody: some View {
        VStack(spacing: 0) {
            theme.mdHr.color.frame(height: theme.notePanelDividerWidth)
            highlightActionBar
            theme.mdHr.color.frame(height: theme.notePanelDividerWidth)
            MarkdownEditor(controller: model.debateEditor)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if debate.canContinue {
                theme.mdHr.color.frame(height: theme.notePanelDividerWidth)
                HStack(alignment: .bottom, spacing: theme.space3) {
                    TextField("Steer the next round (optional)", text: $interjectionText, axis: .vertical)
                        .lineLimit(1...3)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Steer the next round")
                        .onSubmit { if debate.canContinue { continueDebate() } }
                    Button("Another Round") { continueDebate() }
                        .secondaryAction()
                        .disabled(!model.canDebateProject(folder) || !debate.canContinue)
                }
                .controlSize(.small)
                .frame(maxWidth: theme.editorMeasure)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, theme.space6)
                .padding(.vertical, theme.space3)
            }
            if debate.finishedMarkdown != nil {
                theme.mdHr.color.frame(height: theme.notePanelDividerWidth)
                transcriptFooter
            }
        }
        .onChange(of: debate.turns) { model.showDebateStream() }
        .onChange(of: debate.activeSpeakers) { model.showDebateStream() }
        .onChange(of: debate.highlights) { model.pushDebateHighlights() }
        .onAppear { model.showDebateStream() }
    }

    private var highlightActionBar: some View {
        let count = debate.highlights.count
        return HStack(spacing: theme.space3) {
            switch model.debateHighlightAction {
            case .highlight:
                Button { model.highlightDebateSelection() } label: {
                    Label("Highlight", systemImage: "highlighter")
                }
                .secondaryAction()
                .keyboardShortcut("h", modifiers: [.shift, .command])
            case .remove:
                Button { model.removeDebateSelectionHighlight() } label: {
                    Label("Remove Highlight", systemImage: "highlighter")
                }
                .secondaryAction()
                .keyboardShortcut("h", modifiers: [.shift, .command])
            case .none:
                if count > 0 {
                    Label("\(count) highlighted", systemImage: "highlighter")
                        .font(theme.ui(theme.uiSizeSm))
                        .foregroundStyle(theme.textMuted.color)
                } else {
                    Text("Select any point to highlight")
                        .font(theme.ui(theme.uiSizeSm))
                        .foregroundStyle(theme.textMuted.color)
                }
            }
            Spacer(minLength: theme.space2)
            if debate.canGenerateConclusion {
                if model.showsDebateConclusion {
                    Button("Update Conclusion") { model.generateProjectDebateConclusion(folder) }
                        .secondaryAction()
                } else {
                    Button("Conclusion Doc") { model.generateProjectDebateConclusion(folder) }
                        .primaryAction(theme)
                }
            }
        }
        .controlSize(.small)
        .frame(maxWidth: theme.editorMeasure)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, theme.space6)
        .padding(.vertical, theme.space2)
    }

    private var transcriptFooter: some View {
        let stats = DebateEngine.stats(turns: debate.completedTurns)
        let meta = "\(stats.rounds) \(stats.rounds == 1 ? "round" : "rounds") · \(stats.words) \(stats.words == 1 ? "word" : "words")"
        return HStack(spacing: theme.space3) {
            Text(verbatim: meta)
                .font(theme.ui(theme.uiSizeSm).monospacedDigit())
                .foregroundStyle(theme.textMuted.color)
            Spacer(minLength: theme.space2)
            Button("Save as Project Note") { model.keepProjectDebateAsNote(folder) }
                .secondaryAction()
                .disabled(debate.finishedMarkdown == nil)
        }
        .controlSize(.small)
        .frame(maxWidth: theme.editorMeasure)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, theme.space6)
        .padding(.vertical, theme.space2)
        .frame(minHeight: theme.statusbarHeight)
        .background(theme.statusbarBg.color)
    }

    private var conclusionBody: some View {
        let words = MarkdownText.stats(debate.finishedConclusion ?? "").words
        let count = debate.highlights.count
        let meta = count > 0 ? "\(words) words · \(count) highlighted" : "Conclusion · \(words) words"
        return VStack(spacing: 0) {
            theme.mdHr.color.frame(height: theme.notePanelDividerWidth)
            MarkdownEditor(controller: model.debateConclusionEditor)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if debate.finishedConclusion != nil {
                theme.mdHr.color.frame(height: theme.notePanelDividerWidth)
                HStack(spacing: theme.space3) {
                    Text(verbatim: meta)
                        .font(theme.ui(theme.uiSizeSm).monospacedDigit())
                        .foregroundStyle(theme.textMuted.color)
                    Spacer(minLength: theme.space2)
                    Button("Regenerate") { model.generateProjectDebateConclusion(folder) }
                        .secondaryAction()
                        .disabled(!debate.canGenerateConclusion)
                    Button("Save as Project Note") { model.keepProjectDebateConclusionAsNote(folder) }
                        .primaryAction(theme)
                        .disabled(debate.finishedConclusion == nil)
                }
                .controlSize(.small)
                .frame(maxWidth: theme.editorMeasure)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, theme.space6)
                .padding(.vertical, theme.space2)
                .frame(minHeight: theme.statusbarHeight)
                .background(theme.statusbarBg.color)
            }
        }
        .onChange(of: debate.conclusion) { model.showDebateConclusionStream() }
        .onChange(of: debate.isGeneratingConclusion) { model.showDebateConclusionStream() }
        .onAppear { model.showDebateConclusionStream() }
    }

    private func syncFocus() {
        if showing, !debate.focus.isEmpty { focusText = debate.focus }
        else if !showing { focusText = "" }
    }

    private func startDebate() {
        interjectionText = ""
        model.debateProject(folder, focus: focusText)
    }

    private func continueDebate() {
        let steer = interjectionText
        interjectionText = ""
        model.continueProjectDebate(folder, interjection: steer)
    }
}
