import SwiftUI

/// Edit › Ask About Selection (⇧⌘A): the popover's content. Answers come from the open note only
/// (`askNote`, the selection as the focus) with exact, dated quotes that open in context.
struct SelectionAskView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.drawsGlass) private var drawsGlass
    let selection: String
    @State private var question = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space4) {
            HStack(alignment: .firstTextBaseline) {
                Text("Ask About Selection").font(theme.ui(theme.uiSize, .medium))
                    .accessibilityAddTraits(.isHeader)
                #if os(macOS)
                Spacer(minLength: theme.space3)
                // A conversation with Claude in the margin, about this passage, instead.
                Button("Comment") {
                    model.dismissSelectionPopover()
                    model.commentOnSelection()
                }
                .buttonStyle(.plain)
                .font(theme.ui(theme.uiSizeSm, .medium))
                .foregroundStyle(theme.textMuted.color)
                .disabled(!model.canComment)
                .help("Talk about this passage with Claude in the margin (⇧⌘M)")
                #endif
            }
            Text(ClaudeText.formatted(selection, heading: theme.ui(theme.uiSizeSm, .semibold)))
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
                .lineLimit(2)
                .truncationMode(.tail)
            TextField("What does this mean for me?", text: $question, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.plain)
                .padding(theme.space3)
                .ecGlass(.control, in: theme.blockShape, interactive: false, solid: theme.fieldBg)
                .focused($focused)
                .onSubmit(ask)
                .accessibilityLabel("Question about the selection")
            Button(model.libraryAI.isAskingNote ? "Finding an answer…" : "Ask", action: ask)
                .primaryAction(theme)
                .disabled(model.libraryAI.isAskingNote || !model.isUsable)
            if let error = model.libraryAI.noteAnswerError { Text(verbatim: error).font(theme.ui(theme.uiSizeSm)) }
            if !model.libraryAI.noteAnswer.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: theme.space5) {
                        ForEach(model.libraryAI.noteAnswer) { InsightCard(insight: $0, label: "From this note") }
                    }
                }
                .frame(maxHeight: theme.selectionAskAnswerHeight)
            }
        }
        .font(theme.ui(theme.uiSize))
        .foregroundStyle(theme.textPrimary.color)
        .padding(theme.space5)
        .frame(width: theme.selectionAskWidth, alignment: .leading)
        // The popover keeps its own glass; solid without glass.
        .background(drawsGlass ? Color.clear : theme.mainBg.color)
        .onAppear { focused = true }
    }

    /// An empty question asks what the passage means in the note's context.
    private func ask() {
        let typed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        model.askAboutNote(typed.isEmpty ? Self.defaultQuestion : typed, focus: selection)
    }

    static let defaultQuestion = "What does this passage mean in the context of the rest of this note?"
}
