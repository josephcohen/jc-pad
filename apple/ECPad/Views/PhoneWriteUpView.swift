#if os(iOS)
import SwiftUI

/// Write It Up on iPhone and iPad: the Mac Draft workflow as one full-screen page, opened from the
/// Claude tab of the note's sheet. One field (empty: a clean version of the note), “Write from” only
/// for a note in a project; the document streams into the page's own editor (`AppModel.draftEditor`,
/// kept outside the library by `DraftStore`), then one field revises it, Keep as Note makes it a
/// Claude-written note and Add to Note puts it into the open note. The source note is never changed
/// by Claude. Rendering never reads credentials or starts a request.
struct PhoneWriteUpView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var brief = ""
    @State private var instruction = ""
    @State private var scope: AppModel.DraftScope = .note
    @FocusState private var briefFocused: Bool

    private var draft: DraftController { model.draft }
    /// The document's column shows with its first words, never empty.
    private var hasDocument: Bool { !draft.turns.isEmpty || draft.isWorking || !draft.streamingText.isEmpty }
    private var effectiveScope: AppModel.DraftScope { model.draftProject == nil ? .note : scope }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                if hasDocument {
                    PhoneWriteUpStatus()
                        .padding(.horizontal, theme.space5)
                        .padding(.vertical, theme.space3)
                    MarkdownEditor(controller: model.draftEditor)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if !draft.turns.isEmpty { reviseBar }
                } else {
                    first
                    Spacer(minLength: 0)
                }
            }
            .font(theme.ui(theme.uiSize))
            .foregroundStyle(theme.textPrimary.color)
            .background(theme.mainBg.color)
            .navigationTitle("Write It Up")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { model.closePhoneWriteUp() }
                        .accessibilityLabel("Close Write It Up")
                }
                if !draft.turns.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Button("Keep as Note") { model.keepPhoneWriteUp() }.disabled(!model.canKeepDraft)
                            Button("Add to Note") { model.insertDraftAtCaret(); model.closePhoneWriteUp() }
                                .disabled(!model.canInsertDraft)
                            Divider()
                            Button("Discard", role: .destructive) { model.discardDraft() }.disabled(draft.isWorking)
                        } label: {
                            Text("Finish")
                        }
                        .accessibilityLabel("Write It Up actions")
                    }
                }
            }
        }
        .onChange(of: draft.streamingText) { model.showDraftStream() }
        .onAppear {
            scope = model.draftProject.map { .project($0.folder) } ?? .note
            briefFocused = !hasDocument
        }
    }

    /// Before the first draft: what it should become, and from what.
    private var first: some View {
        VStack(alignment: .leading, spacing: theme.space4) {
            if let project = model.draftProject {
                Picker("Write from", selection: $scope) {
                    Text(verbatim: "Everything in “\(project.name)”").tag(AppModel.DraftScope.project(project.folder))
                    Text("Just this note").tag(AppModel.DraftScope.note)
                }
                .pickerStyle(.segmented)
                .disabled(draft.isPreparing)
            }
            TextField("What should it become? Leave empty for a clean version of this note", text: $brief, axis: .vertical)
                .lineLimit(3...8)
                .textFieldStyle(.plain)
                .focused($briefFocused)
                .padding(theme.space4)
                .background(theme.answerBlockBg.color, in: RoundedRectangle(cornerRadius: theme.radiusLg, style: .continuous))
                .disabled(draft.isPreparing)
                .accessibilityLabel("Brief")
            if draft.isPreparing {
                Button("Stop") { draft.cancel() }.secondaryAction()
            } else {
                Button("Write") {
                    let asked = brief.trimmingCharacters(in: .whitespacesAndNewlines)
                    briefFocused = false
                    model.startDraft(brief: asked.isEmpty ? AppModel.writeUpBrief : asked, scope: effectiveScope)
                }
                .primaryAction(theme, large: true)
                .disabled(!model.canDraft)
            }
            PhoneWriteUpStatus()
        }
        .padding(theme.space5)
    }

    /// After a draft: one field for the next revision.
    private var reviseBar: some View {
        HStack(alignment: .bottom, spacing: theme.space3) {
            TextField("What should change?", text: $instruction, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.plain)
                .disabled(draft.isWorking)
                .accessibilityLabel("Revision")
            if draft.isWorking {
                Button("Stop") { draft.cancel() }
            } else {
                Button("Revise") {
                    model.reviseDraft(instruction)
                    instruction = ""
                }
                .disabled(instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.isUsable)
            }
        }
        .buttonStyle(.plain)
        .padding(theme.space4)
        .ecGlass(.control, in: theme.blockShape, interactive: false, solid: theme.fieldBg)
        .padding(.horizontal, theme.space5)
        .padding(.vertical, theme.space3)
    }
}

/// Reading linked pages, Claude writing, or what went wrong.
private struct PhoneWriteUpStatus: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        let draft = model.draft
        VStack(alignment: .leading, spacing: theme.space2) {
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
                Text(verbatim: error).fixedSize(horizontal: false, vertical: true)
                if draft.streamProvider() == nil {
                    Button("Configure Claude in Settings…") { model.showSettings = true }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
