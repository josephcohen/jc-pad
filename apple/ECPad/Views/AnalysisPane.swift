import SwiftUI

/// The page behind the Claude pane's two items (2026-11-17), Analyze and Synthesize, one page in
/// two modes (`AppModel.analysisMode`): its title says which (“Analysis” / “Synthesis”), the
/// scope is said once by the picker, then an optional focus and the mode's button. Analyze takes
/// the open note apart against its project, all notes or nothing (this note by default; a therapy
/// session reads against the earlier sessions, as the automatic analysis does); Synthesize puts it
/// together with its project (the default), the notes related to it (the default outside a
/// project) or all notes. Claude (the thinking model) streams one result into the page
/// (`NoteAnalysisController`, one per mode, so a note keeps both); Add to Note writes it into the
/// note as its section (one undo step) and Keep as Note makes it a Claude-written note beside it.
/// Each mode's last result of a note is kept as it streams and comes back after a relaunch. On the
/// Mac it fills the Claude pane under “‹ Claude”; on iPhone and iPad it is a full-screen page over
/// the Claude tab (`PhoneAnalysisView`). Rendering never reads credentials or starts a request.
struct AnalysisPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.drawsGlass) private var drawsGlass
    @State private var focusText = ""
    /// The material chosen; nil (or one this mode does not offer): the mode's default.
    @State private var chosenScope: AppModel.AnalysisScope?
    @FocusState private var fieldFocused: Bool

    private var mode: NoteAnalysisMode { model.analysisMode }
    private var analysis: NoteAnalysisController { model.noteWork }
    /// The page's result is the open note's (another note's stays in memory until replaced).
    private var showing: Bool { analysis.sourcePath != nil && analysis.sourcePath == model.openSheet?.path }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            #if os(macOS)
            header
            #endif
            VStack(alignment: .leading, spacing: theme.space3) {
                scopePicker
                focusSection
                status
            }
            .padding([.horizontal, .bottom], theme.space5)
            .controlSize(.small)
            // The result streams in its own view: a new piece re-renders it, not the controls above.
            if model.showsAnalysisResult {
                AnalysisResult()
            } else {
                Spacer(minLength: 0)
            }
        }
        .padding(.top, theme.space4)
        .font(theme.ui(theme.uiSize))
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(drawsGlass ? Color.clear : theme.mainBg.color)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(mode.title)
        .onChange(of: model.openSheet?.path) { model.showAnalysisStream() }
        .onChange(of: mode) {
            chosenScope = nil
            focusText = ""
            model.showAnalysisStream()
        }
        .onAppear {
            model.showAnalysisStream()
            fieldFocused = true
        }
    }

    #if os(macOS)
    /// One title: “‹ Claude” above already says whose result it is; the material is said once, by the picker.
    private var header: some View {
        Text(mode.title).font(theme.ui(theme.aiWindowTitleSize, .semibold))
            .accessibilityAddTraits(.isHeader)
            .padding(.leading, theme.space5)
            .padding(.trailing, theme.drawerInset)
            .padding(.bottom, theme.space4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
    #endif

    /// The scope in effect: the one chosen when this mode offers it, else the mode's default.
    private var scope: AppModel.AnalysisScope {
        guard let chosenScope, model.analysisScopes(mode).contains(chosenScope) else { return model.defaultAnalysisScope(mode) }
        return chosenScope
    }

    /// Project “X” (N notes) · Related notes (N) (Synthesize) · All notes (N) · This note only
    /// (Analyze): one row, or one per line when the pane is too narrow for the row (a menu on
    /// iPhone and iPad). The counts are read when the controls change, never per streamed piece.
    private var scopePicker: some View {
        // The labels (and their counts) are worked out once per render, not per use of the picker.
        let options = model.analysisScopes(mode).map { (scope: $0, label: label($0)) }
        let picker = Picker("Material", selection: Binding(get: { scope }, set: { chosenScope = $0 })) {
            ForEach(options, id: \.scope) { option in
                Text(verbatim: option.label).tag(option.scope)
            }
        }
        .disabled(model.isAnalyzingOpenNote)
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

    private func label(_ option: AppModel.AnalysisScope) -> String {
        switch option {
        case .project: "Project " + (model.analysisProject.map { model.draftProjectLabel($0.folder) } ?? "")
        case .related: "Related notes (\(model.analysisRelatedPaths().count))"
        case .library: "All notes (\(model.analysisLibraryCount))"
        case .note: "This note only"
        }
    }

    /// An optional focus, then Analyze or Synthesize (⌘↩) or, while this note's result runs, Stop.
    /// Another note's run in flight changes nothing here: the button starts this one instead.
    private var focusSection: some View {
        VStack(alignment: .leading, spacing: theme.space3) {
            TextField(Self.focusPrompt(mode), text: $focusText, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.roundedBorder)
                .focused($fieldFocused)
                .disabled(model.isAnalyzingOpenNote)
                .accessibilityLabel("Focus")
            HStack(spacing: theme.space3) {
                // ⌘↩ and Esc work wherever the focus is on the page; in the note's text they stay its own.
                if model.isAnalyzingOpenNote {
                    Button("Stop") { analysis.cancel() }
                        .secondaryAction()
                        .keyboardShortcut(model.noteEditorFocused ? nil : .cancelAction)
                        .help("Stops the \(mode.title.lowercased()) (Esc)")
                } else {
                    Button(mode.action) { model.analyzeOpenNote(scope: scope, focus: focusText) }
                        .primaryAction(theme)
                        .keyboardShortcut(model.noteEditorFocused ? nil : KeyboardShortcut(.return, modifiers: .command))
                        .disabled(!model.canAnalyzeNote)
                    #if os(macOS)
                    if !model.noteEditorFocused {
                        Text("⌘↩").font(theme.ui(theme.uiSizeSm)).foregroundStyle(theme.textMuted.color)
                    }
                    #endif
                }
            }
        }
    }

    /// The focus field's placeholder for `mode`.
    static func focusPrompt(_ mode: NoteAnalysisMode) -> String {
        mode == .analyze ? "What should Claude look for? Leave empty for the standard analysis"
            : "What should Claude pull together? Leave empty for the standard synthesis"
    }

    /// What Claude is reading while it works, from the scope in effect.
    private var waitingLine: String {
        let path = model.openSheet?.path ?? ""
        let title = model.noteTitle(path)
        switch scope {
        case .project:
            guard let project = model.analysisProject else { return Self.waitingText(title: title, mode: mode) }
            let others = model.projectNotes(in: project.folder).filter { $0.path != path && !model.isExcludedFromAI($0.path) }.count
            return Self.waitingText(title: title, others: others, project: project.name, mode: mode)
        case .related:
            return Self.waitingText(title: title, others: model.analysisRelatedPaths().count, related: true, mode: mode)
        case .library:
            return Self.waitingText(title: title, others: model.analysisLibraryCount, mode: mode)
        case .note:
            return Self.waitingText(title: title, mode: mode)
        }
    }

    /// Analyze: `Reading “Pricing” with 2 notes from “Deal”…`, `Reading “Pricing” with all 3
    /// notes…` or `Reading “Pricing”…` (this note only, or nothing else to read). Synthesize:
    /// `Putting together “Pricing” with 2 notes from “Deal”…`, `… with 3 related notes…`,
    /// `… with all 3 notes…` or `Putting together “Pricing”…`.
    static func waitingText(title: String, others: Int = 0, project: String? = nil, related: Bool = false,
                            mode: NoteAnalysisMode = .analyze) -> String {
        let verb = mode == .analyze ? "Reading" : "Putting together"
        guard others > 0 else { return "\(verb) “\(title)”…" }
        let notes = others == 1 ? "note" : "notes"
        if let project { return "\(verb) “\(title)” with \(others) \(notes) from “\(project)”…" }
        if related { return "\(verb) “\(title)” with \(others) related \(notes)…" }
        return "\(verb) “\(title)” with all \(others) \(notes)…"
    }

    /// What the page says without a Claude key (the home's wording; the link is the home's too).
    static let needsKeyMessage = LibraryAIError.noKey.message(for: .anthropic)

    /// Claude working, or what went wrong (in plain words that name the button above, which tries
    /// again). No credentials are read here: `needsKey` was set when the button found no key.
    @ViewBuilder private var status: some View {
        if model.isAnalyzingOpenNote {
            HStack(spacing: theme.space3) {
                BusySpinner(label: mode.workingLabel)
                Text(verbatim: waitingLine).foregroundStyle(theme.textMuted.color)
                    .lineLimit(2)
            }
        }
        if showing, analysis.needsKey {
            VStack(alignment: .leading, spacing: theme.space2) {
                Text(Self.needsKeyMessage).foregroundStyle(theme.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
                #if os(macOS)
                SettingsLink { Text("Configure Claude in Settings…") }
                #else
                Button("Configure Claude in Settings…") { model.showSettings = true }
                #endif
            }
        } else if showing, let error = analysis.error {
            Text(verbatim: error).foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
        } else if showing, let notice = analysis.notice {
            Text(verbatim: notice).foregroundStyle(theme.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The result as it streams, then as it ended, with its footer once finished. Its own view, so
/// each streamed piece re-renders only this (and the editor only appends, `showAnalysisStream`).
private struct AnalysisResult: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.drawsGlass) private var drawsGlass

    private var analysis: NoteAnalysisController { model.noteWork }

    var body: some View {
        VStack(spacing: 0) {
            theme.mdHr.color.frame(height: theme.notePanelDividerWidth)
            MarkdownEditor(controller: model.analysisEditor)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // The earlier result, muted, until the new one's first piece replaces it.
                .opacity(analysis.isShowingPrevious ? theme.previousResultOpacity : 1)
            if analysis.analysis != nil { footer }
        }
        .onChange(of: analysis.text) { model.showAnalysisStream() }
        .onChange(of: analysis.isWorking) { model.showAnalysisStream() }
        .onAppear { model.showAnalysisStream() }
    }

    /// “Analysis · W words” (or “Synthesis · …”), then Keep as Note and Add to Note (into this
    /// note, replacing an earlier one of the same kind).
    private var footer: some View {
        let words = MarkdownText.stats(analysis.analysis ?? "").words
        let noun = analysis.mode.title.lowercased()
        return HStack(spacing: theme.space4) {
            Text(verbatim: "\(analysis.mode.title) · \(words) \(words == 1 ? "word" : "words")")
                .font(theme.ui(theme.uiSizeSm).monospacedDigit())
                .foregroundStyle(theme.textMuted.color)
                .lineLimit(1)
            Spacer(minLength: theme.space3)
            Button("Keep as Note") { model.keepAnalysisAsNote() }
                .secondaryAction()
                .disabled(!model.canKeepAnalysis)
                .help("Makes the \(noun) a note beside this one, marked as written by Claude")
            Button("Add to Note") { model.addAnalysisToNote() }
                .primaryAction(theme)
                .disabled(!model.canAddAnalysisToNote)
                .help("Puts the \(noun) into this note as its own section, replacing an earlier one")
        }
        .controlSize(.small)
        .padding(.horizontal, theme.space5)
        .padding(.vertical, theme.space2)
        .frame(maxWidth: .infinity, minHeight: theme.statusbarHeight, alignment: .leading)
        .background(drawsGlass ? Color.clear : theme.statusbarBg.color)
    }
}

#if os(iOS)
/// iPhone and iPad: the Analysis or Synthesis page full screen over the note's Claude tab, its
/// title the mode's and Close the way back (a run goes on, as the Mac's “‹ Claude” leaves it).
struct PhoneAnalysisView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            AnalysisPane()
                .navigationTitle(model.analysisMode.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { model.showPhoneAnalysis = false }
                            .accessibilityLabel("Close \(model.analysisMode.title)")
                    }
                }
        }
    }
}
#endif
