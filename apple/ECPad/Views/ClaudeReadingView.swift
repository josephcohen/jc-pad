import SwiftUI

/// The ✦ Claude pane's home on the Mac and the Claude tab of the note's sheet on iPhone and iPad
/// (there without Note Settings; Write It Up, Analyze and Synthesize open full-screen pages), one screen with no modes: what Claude sees in the open note (a
/// reflection, with Analyze and Synthesize for the long reads, 2026-11-17), questions the writer answers in their own
/// words (a click opens a field; Add to Note appends the question and the answer to the note),
/// what their other notes say (the project's first; the quoted line opens its note), then one
/// answer block and the "Ask or tell Claude" field pinned at the bottom with Write It Up. Return
/// sends (⌘↩ too); Esc stops an answer in progress, else clears the field. No threads, no recents,
/// no bubbles. Rendering never reads credentials; while it shows, the reading is kept fresh.
struct ClaudeReadingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @FocusState private var fieldFocused: Bool

    private static let bottomID = "claude-bottom"
    /// The reader is at the bottom of the home (the answer streaming in is followed only then).
    @State private var followsBottom = true
    /// The ask field has wrapped past one line.
    @State private var fieldWraps = false

    /// Within a short reach of the end counts as at the bottom (a growing answer adds a line at a time).
    static func isAtBottom(contentHeight: CGFloat, visibleBottom: CGFloat) -> Bool {
        visibleBottom >= contentHeight - Theme.standard.space6
    }
    private var reader: ReadingController { model.libraryAI.reading }
    private var exchange: ReadingExchange { model.libraryAI.exchange }
    private var path: String? { model.openSheet?.path }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: theme.space6) {
                        if let path, let project = model.projectFolder(of: path), !reader.isExcluded(path) {
                            ReadingScopeLine(project: project.name)
                        }
                        readingSection
                        if showsBlock { answerBlock }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(theme.space5)
                    Color.clear.frame(height: 1).id(Self.bottomID)
                }
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    Self.isAtBottom(contentHeight: geometry.contentSize.height, visibleBottom: geometry.visibleRect.maxY)
                } action: { _, atBottom in
                    followsBottom = atBottom
                }
                // A new question shows its block; the answer is followed only while the reader is
                // at the bottom, so scrolling up to the reading while Claude answers stays put.
                .onChange(of: exchange.question) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
                .onChange(of: exchange.streamingText) { if followsBottom { proxy.scrollTo(Self.bottomID, anchor: .bottom) } }
                .onChange(of: exchange.answer) { if followsBottom { proxy.scrollTo(Self.bottomID, anchor: .bottom) } }
            }
            .frame(maxHeight: .infinity)
            if path != nil {
                VStack(alignment: .leading, spacing: theme.space3) {
                    field
                    #if os(macOS)
                    ReadingActions()
                    #else
                    Button("Write It Up") { model.openPhoneWriteUp() }
                        .primaryAction(theme)
                        .disabled(!model.canDraft)
                        .accessibilityHint("Claude writes a document from this note; your note stays as it is")
                    #endif
                }
                .padding(.horizontal, theme.space5)
                .padding(.vertical, theme.space4)
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            guard let note = Self.notePath(url) else { return .systemAction }
            model.openConnection(note)
            return .handled
        })
        .onAppear {
            model.claudePaneShown(true)
            takeFocusIfAsked()
        }
        .onDisappear { model.claudePaneShown(false) }
        #if os(iOS)
        .fullScreenCover(isPresented: Binding(get: { model.showPhoneWriteUp }, set: { if !$0 { model.closePhoneWriteUp() } })) {
            PhoneWriteUpView()
        }
        // Analyze and Synthesize's page; on its own view, as two covers on one view clash.
        .background {
            Color.clear.fullScreenCover(isPresented: Binding(get: { model.showPhoneAnalysis }, set: { model.showPhoneAnalysis = $0 })) {
                PhoneAnalysisView()
            }
        }
        .background {
            Color.clear.fullScreenCover(isPresented: Binding(get: { model.showPhoneDebate }, set: { model.showPhoneDebate = $0 })) {
                PhoneDebateView()
            }
        }
        #endif
        .onChange(of: model.focusClaudeField) { takeFocusIfAsked() }
    }

    private func takeFocusIfAsked() {
        guard model.focusClaudeField else { return }
        fieldFocused = true
        model.focusClaudeField = false
    }

    /// What the tab says on a note Claude wrote (it is not read as the owner's).
    static let claudeWroteMessage = "Claude wrote this note. Mark it as yours to let Claude read it alongside your notes."
    /// What it says on a highlights note (other people's words; never offered as the owner's).
    static let highlightsMessage = "This note holds passages you highlighted, so Claude doesn't read it with your notes."
    /// What it says on a project's Claude Code note (Claude's research; the AI Doc reads it).
    static let claudeCodeMessage = "Claude Code wrote this note for the project, so Claude reads it as research, not with your notes."

    /// `ecpad://note/<path>` (percent-encoded) → the library path; nil for any other link.
    static func notePath(_ url: URL) -> String? {
        guard url.scheme == "ecpad", url.host == "note" else { return nil }
        let path = String(url.path.drop { $0 == "/" })
        return path.isEmpty ? nil : path
    }

    // MARK: Reading

    @ViewBuilder
    private var readingSection: some View {
        if let path {
            if let reading = reader.reading(for: path) {
                VStack(alignment: .leading, spacing: theme.space5) {
                    HStack(alignment: .firstTextBaseline, spacing: theme.space3) {
                        // At full ink while a newer reading is on its way: the spinner says so.
                        Text(verbatim: ClaudeText.displayQuotes(reading.reflection))
                            .foregroundStyle(theme.textPrimary.color)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if reader.isWorking { BusySpinner(label: "Claude is reading") }
                    }
                    NoteAnalysisItems()
                    if !reading.questions.isEmpty { questions(reading.questions) }
                    let connections = reading.connections.filter { model.noteExists($0.path) }
                    if !connections.isEmpty { self.connections(connections) }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Claude's reading")
            } else {
                // No reading to show (Claude's own note, no key, a failure, an empty note, or one
                // on its way): Analyze and Synthesize still lead to their pages.
                VStack(alignment: .leading, spacing: theme.space5) {
                    readingState(path)
                    NoteAnalysisItems()
                }
            }
        } else {
            Text("Open a note and Claude reads it.")
                .foregroundStyle(theme.textMuted.color)
        }
    }

    /// The home without a reading: why there is none, or that it is on its way.
    @ViewBuilder
    private func readingState(_ path: String) -> some View {
        if reader.isExcluded(path) {
            ExcludedReadingNotice(path: path)
        } else if reader.needsKey {
            VStack(alignment: .leading, spacing: theme.space3) {
                Text(verbatim: LibraryAIError.noKey.message(for: .anthropic))
                    .foregroundStyle(theme.textMuted.color)
                #if os(macOS)
                SettingsLink { Text("Configure Claude in Settings…") }
                #else
                Button("Configure Claude in Settings…") { model.showSettings = true }
                #endif
            }
        } else if let error = reader.error, !reader.isWorking {
            VStack(alignment: .leading, spacing: theme.space2) {
                Text(verbatim: error)
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
                PaneTextButton("Try Again") { reader.readAgain() }
                    .font(theme.ui(theme.uiSizeSm, .medium))
                    .foregroundStyle(theme.textMuted.color)
                    .disabled(!model.isUsable)
                    .help("Reads the note again")
            }
        } else if model.stats.words == 0 {
            Text("Write something and Claude reads it.")
                .foregroundStyle(theme.textMuted.color)
        } else {
            HStack(spacing: theme.space3) {
                BusySpinner(label: "Claude is reading")
                Text("Claude is reading…").foregroundStyle(theme.textMuted.color)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title)
            .font(theme.ui(theme.uiSizeSm, .medium))
            .foregroundStyle(theme.textMuted.color)
            .accessibilityAddTraits(.isHeader)
    }

    private func questions(_ questions: [String]) -> some View {
        VStack(alignment: .leading, spacing: theme.space2) {
            sectionLabel("Questions for you")
            VStack(alignment: .leading, spacing: theme.space1) {
                ForEach(questions, id: \.self) { question in ReadingQuestion(question: question) }
            }
            .padding(.horizontal, -theme.space3)
        }
    }

    private func connections(_ connections: [ReadingConnection]) -> some View {
        VStack(alignment: .leading, spacing: theme.space2) {
            sectionLabel("From your other notes")
            VStack(alignment: .leading, spacing: theme.space1) {
                ForEach(connections, id: \.path) { connection in
                    let title = model.noteTitle(connection.path)
                    ReadingRow(hint: "Open this note") {
                        model.openConnection(connection.path)
                    } label: {
                        VStack(alignment: .leading, spacing: theme.space1) {
                            Text(verbatim: title)
                                .font(theme.ui(theme.uiSize, .medium))
                                .foregroundStyle(theme.textPrimary.color)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Text(verbatim: "“\(connection.quote)”")
                                .lineLimit(2)
                                .truncationMode(.tail)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(verbatim: ClaudeText.displayQuotes(connection.why))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(theme.ui(theme.uiSizeSm))
                        .foregroundStyle(theme.textMuted.color)
                    }
                    .accessibilityLabel("Connection: \(title)")
                }
            }
            .padding(.horizontal, -theme.space3)
        }
    }

    // MARK: Answer

    /// The block shows while a question is asked or answered, or a margin note seeded it (also
    /// one brought back from an earlier session, `AppModel.showsClaudeAnswerBlock`).
    private var showsBlock: Bool { model.showsClaudeAnswerBlock }

    private var answerBlock: some View {
        ClaudeAnswerBlock(exchange: exchange, onRetry: { model.askClaudeAgain() }) {
            ClaudeAnswerActions(primary: "Add to Note", primaryHelp: "Inserts the answer at the caret in the note",
                                canPrimary: model.canAddClaudeAnswer, onPrimary: { model.addClaudeAnswerToNote() },
                                canDraft: model.canDraft, onDraft: { model.draftFromClaudeAnswer() },
                                onAgain: { model.askClaudeAgain() })
        }
    }

    /// Inline Markdown (links underlined, since the text is ink), else the plain text.
    static func markdown(_ text: String) -> AttributedString { ClaudeAnswerBlock<EmptyView>.markdown(text) }

    // MARK: Field

    private var field: some View {
        @Bindable var model = model
        // One line: the placeholder, mic and Send centred in the box; wrapped: they keep to the last line.
        return HStack(alignment: fieldWraps ? .bottom : .center, spacing: theme.space3) {
            TextField("Ask about this note…", text: $model.claudeField, axis: .vertical)
                .lineLimit(1...6)
                .textFieldStyle(.plain)
                .focused($fieldFocused)
                .onSubmit(send)
                .onKeyPress(.escape) { escape() }
                .onGeometryChange(for: Bool.self) { $0.size.height > 2 * theme.uiSize } action: { fieldWraps = $0 }
                .accessibilityLabel("Ask or tell Claude about this note")
            DictationButton(target: .claudeField)
            if exchange.isAnswering {
                PaneTextButton("Stop") { exchange.cancel() }
                    .font(theme.ui(theme.uiSizeSm, .medium))
                    .foregroundStyle(theme.textMuted.color)
                    .help("Stops Claude's answer (Esc)")
                    .accessibilityLabel("Stop Answer")
            } else {
                PaneTextButton("Send", action: send)
                    .font(theme.ui(theme.uiSizeSm, .medium))
                    .foregroundStyle((canSend ? theme.textPrimary : theme.textMuted).color)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canSend)
                    .help("Sends it to Claude (Return or ⌘↩)")
                    .accessibilityLabel("Send to Claude")
            }
        }
        .buttonStyle(.plain)
        .padding(theme.space4)
        .ecGlass(.control, in: theme.blockShape, interactive: false, solid: theme.fieldBg)
    }

    private var canSend: Bool {
        model.isUsable && !exchange.isAnswering && !model.claudeField.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send() {
        guard canSend else { return }
        model.askClaude(model.claudeField)
    }

    private func escape() -> KeyPress.Result {
        if model.dictation.isListening(.claudeField) {
            Task { await model.dictation.cancel() }
            return .handled
        }
        if exchange.isAnswering {
            exchange.cancel()
            return .handled
        }
        guard !model.claudeField.isEmpty else { return .ignored }
        model.claudeField = ""
        return .handled
    }
}

/// One question of the reading. A click opens a field under it; Add to Note (⌘↩) appends the
/// question and the writer's answer to the note, and the question shows a check until the next reading.
private struct ReadingQuestion: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let question: String
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var model = model
        let shown = ClaudeText.displayQuotes(question)
        let isOpen = model.answeringQuestion == question
        VStack(alignment: .leading, spacing: theme.space2) {
            ReadingRow(hint: isOpen ? "Closes the answer field" : "Opens a field to answer in your own words") {
                model.pickClaudeQuestion(question)
            } label: {
                // The check sits in the leading gutter, so every question starts on the same edge.
                Text(verbatim: shown).fixedSize(horizontal: false, vertical: true)
                    .overlay(alignment: Alignment(horizontal: .leading, vertical: .firstTextBaseline)) {
                        if model.answeredQuestions.contains(question) {
                            Text(Image(systemName: "checkmark"))
                                .font(theme.glyph(theme.uiSizeSm - 1, .semibold))
                                .foregroundStyle(theme.textMuted.color)
                                .frame(minWidth: theme.uiSizeSm, alignment: .trailing)
                                .offset(x: -(theme.uiSizeSm + theme.space2))
                                .accessibilityLabel("Answered")
                        }
                    }
            }
            .accessibilityLabel("Question: \(shown)")
            if isOpen {
                VStack(alignment: .leading, spacing: theme.space3) {
                    HStack(alignment: .top, spacing: theme.space2) {
                        TextField("Your answer, in your own words", text: $model.questionAnswer, axis: .vertical)
                            .lineLimit(2...8)
                            .textFieldStyle(.plain)
                            .focused($focused)
                            .onKeyPress(keys: [.return], phases: .down) { press in
                                guard press.modifiers.contains(.command) else { return .ignored }
                                model.answerQuestionIntoNote()
                                return .handled
                            }
                            .accessibilityLabel("Your answer")
                        DictationButton(target: .questionAnswer)
                    }
                    .padding(.leading, theme.space4)
                    .padding(.trailing, theme.space2)
                    .padding(.vertical, theme.space3)
                    .frame(minHeight: theme.polishAnswerMinHeight, alignment: .top)
                    .background(theme.answerBlockBg.color, in: RoundedRectangle(cornerRadius: theme.radiusLg, style: .continuous))
                    HStack(spacing: theme.space3) {
                        Button("Add to Note") { model.answerQuestionIntoNote() }
                            .primaryAction(theme)
                            .disabled(!model.canAnswerQuestion)
                            .help("Adds the question and your answer to the end of the note")
                        #if os(macOS)
                        Text("⌘↩").font(theme.ui(theme.uiSizeSm)).foregroundStyle(theme.textMuted.color)
                        #endif
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, theme.space3)
                .padding(.bottom, theme.space3)
                .onAppear { focused = true }
            }
        }
    }
}

/// In a project: what the reading weighs besides the note, and the way to change it.
private struct ReadingScopeLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let project: String

    var body: some View {
        Menu {
            Button("With “\(project)”") { model.readingUsesProject = true }
            Button("This Note Only") { model.readingUsesProject = false }
        } label: {
            Text(verbatim: model.readingUsesProject ? "Reading with “\(project)”" : "Reading this note only")
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .help("Whether Claude reads this note with the other notes of its project")
        .accessibilityLabel("Reading scope")
    }
}

#if os(macOS)
/// Under the field: Write It Up (a document from the note, in the same pane), and the note's options.
private struct ReadingActions: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.space4) {
            Button("Write It Up") { model.openDraftPane() }
                .secondaryAction()
                .controlSize(.small)
                .disabled(!model.canDraft)
                .help("Claude writes a document from this note; your note stays as it is")
            Spacer(minLength: theme.space3)
            Group {
                if let sheet = model.openSheet, let folder = model.projectFolderForMyDoc(sheet.path),
                   model.projectSynthesisText(folder) != nil {
                    PaneTextButton("Open AI Doc Beside") { model.openProjectMasterDocsBeside(folder) }
                }
                PaneTextButton("Note Settings") { model.openNoteSettings() }
            }
            .buttonStyle(.plain)
            .font(theme.ui(theme.uiSizeSm, .medium))
            .foregroundStyle(theme.textMuted.color)
        }
    }
}

#endif

/// The home's two items, whenever a note is open (2026-11-17, Eddie: "I miss the Claude analyze
/// feature. I think it should be Analyze and Synthesize as separate items."): labeled buttons of
/// the pane's own weight, each opening its page (and a result running or kept there).
private struct NoteAnalysisItems: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: theme.space3) { buttons }
            VStack(alignment: .leading, spacing: theme.space2) {
                HStack(spacing: theme.space3) { analysisButtons }
                debateButton
            }
        }
    }

    @ViewBuilder
    private var buttons: some View {
        analysisButtons
        debateButton
    }

    @ViewBuilder
    private var analysisButtons: some View {
        ForEach(NoteAnalysisMode.allCases, id: \.self) { mode in
            Button(mode.action) { model.openNoteAnalysis(mode) }
                .secondaryAction()
                #if os(macOS)
                .controlSize(.small)
                #endif
                .help(Self.help(mode))
                .accessibilityHint(Self.help(mode))
        }
    }

    private var debateButton: some View {
        Button("Debate") { model.openNoteDebate() }
            .secondaryAction()
            #if os(macOS)
            .controlSize(.small)
            #endif
            .help(Self.debateHelp)
            .accessibilityHint(Self.debateHelp)
    }

    static let debateHelp = "Fable 5.2 and Google Neon debate this note: blind opening takes, rebuttal, and the crux"

    /// What each item does, in a line.
    static func help(_ mode: NoteAnalysisMode) -> String {
        mode == .analyze ? "Claude takes this note apart: what it says, its patterns, assumptions, tensions and gaps"
            : "Claude puts this note together with its project or related notes: the through-line, key points with quotes, where they agree and conflict"
    }
}

/// A clickable row of the reading (a question, a connection): the drawer's rounded hover fill.
private struct ReadingRow<Label: View>: View {
    @Environment(\.theme) private var theme
    let hint: String
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            label()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, theme.space3)
                .padding(.vertical, theme.space2)
                .contentShape(Rectangle())
                .background {
                    if hovering { RoundedRectangle(cornerRadius: theme.drawerRowRadius).fill(theme.rowHover.color) }
                }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityHint(hint)
    }
}

/// The Claude tab on a note Claude doesn't read as the owner's: Claude's own (Mark as Mine makes
/// it the owner's), a project's Claude Code note or a highlights note (nothing to undo).
private struct ExcludedReadingNotice: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let path: String

    var body: some View {
        let claudes = model.isClaudeWritten(path)
        VStack(alignment: .leading, spacing: theme.space3) {
            Text(claudes ? ClaudeReadingView.claudeWroteMessage
                 : ClaudeCodeNotes.isNotePath(path) ? ClaudeReadingView.claudeCodeMessage : ClaudeReadingView.highlightsMessage)
                .foregroundStyle(theme.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
            if claudes {
                Button("Mark as Mine") { model.markClaudeWritten(path, false) }
                    .secondaryAction()
                    .controlSize(.small)
                    .disabled(!model.isUsable)
                    .help("Claude reads this note alongside your notes from now on")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Claude's reading")
    }
}
