#if os(macOS)
import SwiftUI

/// Draft with Claude… (File menu, ⇧⌘D, the note's “…”, a project page): a pane to the right of
/// the note. A brief, then Claude (the thinking model) writes a document from everything in the
/// open note and the notes it links to, or from a whole project with its material (linked notes,
/// meetings and web pages, read first). The document streams into the pane's own editor and is
/// kept outside the library (`DraftStore`) until Keep as Note makes it a Claude-written note; the
/// writer edits it there, each revision (from the edited text) replaces it as one undo step, and
/// Insert at Caret puts it into the open note. The source note is never changed by Claude.
/// Rendering never reads credentials or starts a request.
struct DraftPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.drawsGlass) private var drawsGlass
    @State private var brief = ""
    @State private var instruction = ""
    @State private var scope: AppModel.DraftScope = .note
    @State private var turnsHeight: CGFloat = 0
    @State private var headerMenuHovering = false
    @FocusState private var focused: Field?

    private enum Field: Hashable { case brief, instruction, answer(Int) }
    private var draft: DraftController { model.draft }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if draft.isPolish && draft.turns.isEmpty && !draft.isWorking {
                polishStage
            } else {
                VStack(alignment: .leading, spacing: theme.space3) {
                    if draft.isPolish && draft.turns.isEmpty {
                        status
                    } else if draft.turns.isEmpty {
                        if let project = model.draftProject, model.showsProject == nil, model.openSheet != nil { scopePicker(project) }
                        briefSection
                        status
                    } else {
                        session
                        status
                    }
                }
                .padding([.horizontal, .bottom], theme.space5)
                .controlSize(.small)
                // No empty editor: the document's column appears with its first words.
                if !draft.turns.isEmpty || draft.isWorking || !draft.streamingText.isEmpty {
                    theme.mdHr.color.frame(height: theme.notePanelDividerWidth)
                    MarkdownEditor(controller: model.draftEditor)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if !draft.turns.isEmpty { footer }
                } else {
                    Spacer(minLength: 0)
                }
            }
        }
        // Clear over the Claude pane's glass (`MacShell`), solid without it; a hairline from the note.
        .padding(.top, theme.space4)
        .font(theme.ui(theme.uiSize))
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(drawsGlass ? Color.clear : theme.mainBg.color)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(draft.isPolish ? "Polish with Claude" : "Write It Up")
        .onChange(of: draft.streamingText) { model.showDraftStream() }
        .onChange(of: model.focusDraftBrief) {
            brief = ""
            scope = model.draftProject.map { .project($0.folder) } ?? .note
            focused = .brief
        }
        .onAppear {
            focused = draft.isPolish ? nil : draft.turns.isEmpty ? .brief : .instruction
            scope = model.draftProject.map { .project($0.folder) } ?? .note
        }
    }

    /// Title and material, session actions and the close × (which keeps the draft).
    private var header: some View {
        HStack(alignment: .top, spacing: theme.space3) {
            VStack(alignment: .leading, spacing: theme.space1) {
                Text(draft.isPolish ? "Polish with Claude" : "Write It Up").font(theme.ui(theme.aiWindowTitleSize, .semibold))
                    .accessibilityAddTraits(.isHeader)
                // Before the first draft in a project, “Write from” below already names the material.
                if draft.isPolish || !draft.turns.isEmpty || draft.isWorking || model.draftProject == nil || model.showsProject != nil {
                    Text(verbatim: Self.subtitle(material: materialLabel, isProject: readsProject))
                        .font(theme.ui(theme.uiSizeSm))
                        .foregroundStyle(theme.textMuted.color)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: theme.space3)
            if draft.isPolish {
                Menu {
                    if let path = draft.sourcePath {
                        Button("Read Again") { model.startPolish(path) }
                            .disabled(draft.isWorking || draft.isReadingNote)
                    }
                    Divider()
                    Button("Discard", role: .destructive) { model.discardDraft() }
                        .disabled(draft.isWorking || draft.isReadingNote)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(theme.glyph(theme.floatingIconSize - 1))
                        .foregroundStyle(theme.iconFg.color)
                        .frame(minWidth: theme.titleIconSize, minHeight: theme.titleIconSize)
                        .titleGlyphSurface(hovering: headerMenuHovering)
                        .touchTarget()
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .onHover { headerMenuHovering = $0 }
                .help("Read Again or discard this draft")
                .accessibilityLabel("Polish Menu")
            } else if draft.draftURL != nil {
                Button("Discard") { model.discardDraft() }
                    .buttonStyle(.plain)
                    .font(theme.ui(theme.uiSizeSm, .medium))
                    .foregroundStyle(theme.textMuted.color)
                    .frame(height: theme.titleIconSize)
                    .disabled(draft.isWorking)
                    .help("Deletes this draft")
                    .accessibilityLabel("Discard Draft")
            }
        }
        .padding(.leading, draft.isPolish ? theme.space6 : theme.space5)
        .padding(.trailing, draft.isPolish ? theme.space6 : theme.drawerInset)
        .padding(.bottom, theme.space4)
        .frame(maxWidth: draft.isPolish ? theme.polishMeasure + 2 * theme.space6 : .infinity)
        .frame(maxWidth: .infinity)
    }

    /// What the subtitle names: the session's material once started, else the scope chosen.
    private var materialLabel: String {
        if !draft.materialLabel.isEmpty { return draft.materialLabel }
        if case .project(let folder) = effectiveScope { return model.draftProjectLabel(folder) }
        return "“\(model.draftSourceTitle)”"
    }

    /// Whether the material is a whole project: the session's, once started; else the scope chosen.
    private var readsProject: Bool {
        if !draft.materialLabel.isEmpty { return draft.projectPath != nil }
        if case .project = effectiveScope { return true }
        return false
    }

    /// The subtitle says the scope as it is: one note is `From “Garden”`; a project is
    /// `From everything in “Deal” (2 notes)`.
    static func subtitle(material: String, isProject: Bool) -> String {
        (isProject ? "From everything in " : "From ") + material
    }

    /// The scope chosen, or the only one there is (no project: the note).
    private var effectiveScope: AppModel.DraftScope { model.draftProject == nil ? .note : scope }

    /// In a project: draft from the whole project (default) or from this note alone.
    private func scopePicker(_ project: Project) -> some View {
        Picker("Write from", selection: $scope) {
            Text(verbatim: "Everything in “\(project.name)”").tag(AppModel.DraftScope.project(project.folder))
            Text("Just this note").tag(AppModel.DraftScope.note)
        }
        .pickerStyle(.radioGroup)
        .horizontalRadioGroupLayout()
        .disabled(draft.isWorking || draft.isPreparing)
    }

    /// Before the first draft: what the document should become.
    private var briefSection: some View {
        VStack(alignment: .leading, spacing: theme.space3) {
            TextField("What should it become? Leave empty for a clean version of this note", text: $brief, axis: .vertical)
                .lineLimit(2...6)
                .textFieldStyle(.roundedBorder)
                .focused($focused, equals: .brief)
                .disabled(draft.isWorking || draft.isPreparing)
                .accessibilityLabel("Brief")
            HStack(spacing: theme.space3) {
                if draft.isWorking || draft.isPreparing {
                    Button("Stop") { draft.cancel() }
                        .secondaryAction()
                } else {
                    Button("Write") {
                        let asked = brief.trimmingCharacters(in: .whitespacesAndNewlines)
                        model.startDraft(brief: asked.isEmpty ? AppModel.writeUpBrief : asked, scope: effectiveScope)
                    }
                        .primaryAction(theme)
                        .keyboardShortcut(focused == .brief ? KeyboardShortcut(.return, modifiers: .command) : nil)
                        .disabled(!model.canDraft)
                    Text("⌘↩").font(theme.ui(theme.uiSizeSm)).foregroundStyle(theme.textMuted.color)
                }
            }
        }
    }

    /// Polish's interview owns the pane until writing begins: one scroll view, then a sticky footer.
    private var polishStage: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: theme.space6) {
                    if draft.isReadingNote {
                        HStack(spacing: theme.space3) {
                            BusySpinner(label: "Claude is reading the note")
                            Text("Claude is reading the note…").foregroundStyle(theme.textMuted.color)
                            Spacer(minLength: theme.space3)
                            Button("Stop") { draft.cancel() }.secondaryAction()
                        }
                    } else if let polish = draft.polish {
                        claudeRead(polish.read)
                        VStack(alignment: .leading, spacing: theme.space6) {
                            ForEach(polish.questions) { question in questionCard(question) }
                        }
                    } else if let path = draft.sourcePath {
                        Button(draft.error == nil ? "Read the Note" : "Try Again") { model.startPolish(path) }
                            .primaryAction(theme)
                            .disabled(!model.canDraft)
                    }
                    status
                }
                .frame(maxWidth: theme.polishMeasure, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, theme.space6)
                .padding(.bottom, theme.space7)
            }
            if let polish = draft.polish, !draft.isReadingNote {
                polishFooter(polish)
            }
        }
        .controlSize(.small)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Claude's concise reading, separated from the questions by a quiet, borderless surface.
    private func claudeRead(_ read: String) -> some View {
        let shown = ClaudeText.displayQuotes(read)
        return VStack(alignment: .leading, spacing: theme.space3) {
            Text("Claude's read")
                .font(theme.ui(theme.uiSizeSm, .medium))
                .foregroundStyle(theme.textMuted.color)
            Text(verbatim: shown)
                .foregroundStyle(theme.textPrimary.color)
                .lineSpacing(theme.space2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(theme.space5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.answerBlockBg.color, in: theme.blockShape)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Claude's read: \(shown)")
    }

    /// One quiet question card: numbered prompt, answer field with its mic, then Skip / Undo.
    private func questionCard(_ question: PolishQuestion) -> some View {
        let answer = Binding(get: { draft.polish?.questions.first { $0.id == question.id }?.answer ?? "" },
                             set: { draft.setAnswer(question.id, $0) })
        return VStack(alignment: .leading, spacing: theme.space3) {
            HStack(alignment: .top, spacing: theme.space3) {
                Group {
                    if question.isAnswered {
                        Image(systemName: "checkmark")
                            .font(theme.glyph(theme.uiSizeSm - 1, .semibold))
                            .foregroundStyle(theme.textMuted.color)
                            .accessibilityLabel("Answered")
                    } else {
                        Text(verbatim: "\(question.id)")
                            .font(theme.ui(theme.uiSizeSm, .medium))
                            .foregroundStyle(theme.textMuted.color)
                            .monospacedDigit()
                    }
                }
                .frame(width: theme.space6, height: theme.space6)
                .background(theme.rowHover.color, in: Circle())
                Text(verbatim: ClaudeText.displayQuotes(question.question))
                    .foregroundStyle((question.skipped ? theme.textMuted : theme.textPrimary).color)
                    .font(theme.ui(theme.uiSize, .medium))
                    .lineSpacing(theme.space2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Skipped: `textMuted` alone marks it (5.3:1); an opacity on top fell to 2.2:1.
            if !question.skipped {
                HStack(alignment: .top, spacing: theme.space2) {
                    TextField("Your answer (optional)", text: answer, axis: .vertical)
                        .lineLimit(2...6)
                        .textFieldStyle(.plain)
                        .focused($focused, equals: .answer(question.id))
                        .disabled(draft.isWorking)
                        .onKeyPress(keys: [.return], phases: .down) { press in
                            guard press.modifiers.contains(.command) else { return .ignored }
                            focusAfter(question.id)
                            return .handled
                        }
                        .accessibilityLabel("Answer to question \(question.id)")
                    DictationButton(target: .polishAnswer(question.id))
                }
                .padding(.leading, theme.space4)
                .padding(.trailing, theme.space2)
                .padding(.vertical, theme.space3)
                .frame(minHeight: theme.polishAnswerMinHeight, alignment: .top)
                .background(theme.answerBlockBg.color, in: RoundedRectangle(cornerRadius: theme.radiusLg, style: .continuous))
            }
            Button(question.skipped ? "Skipped · Undo" : "Skip") { draft.setSkipped(question.id, !question.skipped) }
                .buttonStyle(.plain)
                .font(theme.ui(theme.uiSizeSm, .medium))
                .foregroundStyle(theme.textMuted.color)
                .disabled(draft.isWorking)
                .accessibilityLabel(question.skipped ? "Undo skip for question \(question.id)" : "Skip question \(question.id)")
                .padding(.leading, theme.space6 + theme.space3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Sticky progress and the interview's one primary action.
    private func polishFooter(_ polish: PolishSession) -> some View {
        let answered = polish.answered.count
        let total = polish.questions.count
        return HStack(spacing: theme.space5) {
            VStack(alignment: .leading, spacing: theme.space2) {
                Text(verbatim: "\(answered) of \(total) answered")
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                    .monospacedDigit()
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(theme.rowHighlight.color)
                        Capsule().fill(theme.accent.color)
                            .frame(width: total == 0 ? 0 : geometry.size.width * CGFloat(answered) / CGFloat(total))
                    }
                }
                .frame(height: theme.polishProgressHeight)
                .accessibilityLabel("Polish progress")
                .accessibilityValue("\(answered) of \(total) answered")
            }
            .frame(maxWidth: theme.polishProgressWidth, alignment: .leading)
            Spacer(minLength: theme.space3)
            Button("Write the polished version") { model.writePolishedVersion() }
                .primaryAction(theme)
                .disabled(draft.isWorking || draft.isReadingNote)
        }
        .frame(maxWidth: theme.polishMeasure)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, theme.space6)
        .padding(.vertical, theme.space4)
        .background(drawsGlass ? Color.clear : theme.mainBg.color)
    }

    /// ⌘↩ in an answer: the next question's field (skipped ones passed over), else the end.
    private func focusAfter(_ id: Int) {
        guard let questions = draft.polish?.questions, let i = questions.firstIndex(where: { $0.id == id }) else { return }
        focused = questions[(i + 1)...].first { !$0.skipped }.map { .answer($0.id) }
    }

    /// After a draft: what was asked so far, and the next revision.
    private var session: some View {
        VStack(alignment: .leading, spacing: theme.space3) {
            ScrollView {
                VStack(alignment: .leading, spacing: theme.space1) {
                    ForEach(Array(draft.turns.enumerated()), id: \.offset) { i, turn in
                        HStack(alignment: .firstTextBaseline, spacing: theme.space3) {
                            Text(verbatim: "\(i + 1).").foregroundStyle(theme.textMuted.color).monospacedDigit()
                            Text(verbatim: turn.instruction).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { turnsHeight = $0 }
            }
            .frame(height: min(turnsHeight, theme.draftTurnsMaxHeight))
            .accessibilityLabel("Instructions so far")
            TextField("What should change? Shorter, lead with the ask", text: $instruction, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.roundedBorder)
                .focused($focused, equals: .instruction)
                .disabled(draft.isWorking)
                .accessibilityLabel("Revision")
            HStack(spacing: theme.space3) {
                if draft.isWorking {
                    Button("Stop") { draft.cancel() }
                        .secondaryAction()
                } else {
                    Button("Revise") {
                        model.reviseDraft(instruction)
                        instruction = ""
                    }
                    .primaryAction(theme)
                    .keyboardShortcut(focused == .instruction ? KeyboardShortcut(.return, modifiers: .command) : nil)
                    .disabled(instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.isUsable)
                    Text("⌘↩").font(theme.ui(theme.uiSizeSm)).foregroundStyle(theme.textMuted.color)
                }
            }
        }
    }

    /// Reading linked pages, Claude writing, or what went wrong.
    @ViewBuilder private var status: some View {
        if draft.isPreparing {
            HStack(spacing: theme.space3) {
                BusySpinner(label: "Reading linked pages")
                Text(verbatim: "Reading \(draft.preparingPages) linked \(draft.preparingPages == 1 ? "page" : "pages")…")
                    .foregroundStyle(theme.textMuted.color)
            }
        }
        if draft.isWorking {
            HStack(spacing: theme.space3) {
                BusySpinner(label: "Claude is writing")
                Text(verbatim: draft.writingLine).foregroundStyle(theme.textMuted.color)
            }
        }
        if let error = draft.error {
            VStack(alignment: .leading, spacing: theme.space2) {
                Text(verbatim: error).foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                if draft.streamProvider() == nil { SettingsLink { Text("Configure Claude in Settings…") } }
            }
        }
    }

    /// “Draft N · W words”, then Insert at Caret and Keep as Note (the draft becomes a note marked as Claude's).
    private var footer: some View {
        let words = model.draftStats.words
        return HStack(spacing: theme.space4) {
            Text(verbatim: "Draft \(draft.turns.count) · \(words) \(words == 1 ? "word" : "words")")
                .font(theme.ui(theme.uiSizeSm).monospacedDigit())
                .foregroundStyle(theme.textMuted.color)
                .lineLimit(1)
            Spacer(minLength: theme.space3)
            Button("Insert at Caret") { model.insertDraftAtCaret() }
                .secondaryAction()
                .disabled(!model.canInsertDraft)
                .help("Inserts the draft into the open note at the caret")
            Button("Keep as Note") { model.keepDraftAsNote() }
                .primaryAction(theme)
                .disabled(!model.canKeepDraft)
                .help("Makes the draft a note, marked as written by Claude")
        }
        .controlSize(.small)
        .padding(.horizontal, theme.space5)
        .padding(.vertical, theme.space2)
        .frame(maxWidth: .infinity, minHeight: theme.statusbarHeight, alignment: .leading)
        .background(drawsGlass ? Color.clear : theme.statusbarBg.color)
    }
}
#endif
