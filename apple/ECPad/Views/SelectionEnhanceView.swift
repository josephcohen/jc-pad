#if os(macOS)
import SwiftUI

/// Edit › Enhance Selection (⇧⌘E, right-click): the popover's content. A preset or a typed
/// instruction sends the passage (with the note as context) to the thinking model; the rewrite
/// streams in below, then Replace or Insert Below puts it into the note as one undo step. Nothing
/// is written before that, and rendering never reads credentials or starts a request.
struct SelectionEnhanceView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.drawsGlass) private var drawsGlass
    let selection: String
    @State private var instruction = ""
    @FocusState private var focused: Bool

    private var enhance: EnhanceController { model.enhance }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space4) {
            HStack(alignment: .firstTextBaseline) {
                Text("Enhance Selection").font(theme.ui(theme.uiSize, .medium))
                    .accessibilityAddTraits(.isHeader)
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
            }
            Text(ClaudeText.formatted(selection, heading: theme.ui(theme.uiSizeSm, .semibold)))
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
                .lineLimit(2)
                .truncationMode(.tail)
            HStack(spacing: theme.space2) {
                ForEach(EnhanceEngine.presets) { preset in
                    Button(preset.title) { run(preset.instruction) }
                        .help(preset.instruction)
                }
            }
            .controlSize(.small)
            .secondaryAction()
            .disabled(enhance.isWorking || !model.isUsable)
            TextField("What should change?", text: $instruction, prompt: Text("Clearer, shorter, turn it into a numbered list…"), axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.plain)
                .padding(theme.space3)
                .ecGlass(.control, in: theme.blockShape, interactive: false, solid: theme.fieldBg)
                .focused($focused)
                .onSubmit { run(instruction) }
                .disabled(enhance.isWorking)
                .accessibilityLabel("What should change?")
            if enhance.result == nil, !enhance.isWorking {
                Button("Enhance") { run(instruction) }
                    .primaryAction(theme)
                    .keyboardShortcut(focused ? KeyboardShortcut(.return, modifiers: .command) : nil)
                    .disabled(!model.isUsable)
            }
            status
            rewrite
            if enhance.result != nil {
                HStack(spacing: theme.space3) {
                    Button("Replace") { model.applyEnhancement(.replace) }
                        .primaryAction(theme)
                        .keyboardShortcut(.return, modifiers: .command)
                    Button("Insert Below") { model.applyEnhancement(.below) }
                        .secondaryAction()
                        .controlSize(.small)
                    Button("Try Again") { enhance.retry() }
                        .secondaryAction()
                        .controlSize(.small)
                }
                .disabled(!model.canFormat)
            }
        }
        .font(theme.ui(theme.uiSize))
        .foregroundStyle(theme.textPrimary.color)
        .padding(theme.space5)
        .frame(width: theme.selectionAskWidth, alignment: .leading)
        // The popover keeps its own glass; solid without glass.
        .background(drawsGlass ? Color.clear : theme.mainBg.color)
        .onAppear { focused = true }
        .onExitCommand { model.dismissSelectionPopover() }
    }

    /// A preset fills the field with its instruction and starts at once.
    private func run(_ text: String) {
        instruction = text
        model.startEnhancement(text)
    }

    /// Claude rewriting (with Stop), or what went wrong.
    @ViewBuilder private var status: some View {
        if enhance.isWorking {
            HStack(spacing: theme.space3) {
                BusySpinner(label: "Claude is rewriting")
                Text("Rewriting the selection…").foregroundStyle(theme.textMuted.color)
                Spacer(minLength: theme.space3)
                Button("Stop") { enhance.cancel() }
                    .secondaryAction()
                    .controlSize(.small)
            }
        }
        if let error = enhance.error {
            VStack(alignment: .leading, spacing: theme.space2) {
                Text(verbatim: error)
                    .font(theme.ui(theme.uiSizeSm))
                    .fixedSize(horizontal: false, vertical: true)
                if enhance.needsKey { SettingsLink { Text("Configure Claude in Settings…") } }
            }
        }
    }

    /// The rewrite: muted while it streams in, ink once it is done.
    @ViewBuilder private var rewrite: some View {
        let text = enhance.result ?? enhance.streamingText
        if !text.isEmpty {
            ScrollView {
                Text(ClaudeText.formatted(text, heading: theme.ui(theme.uiSize, .semibold)))
                    .foregroundStyle(enhance.result == nil ? theme.textMuted.color : theme.textPrimary.color)
                    .tint(theme.textPrimary.color)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(theme.space3)
            }
            .frame(maxHeight: theme.selectionAskAnswerHeight)
            .ecGlass(.panel, in: theme.blockShape, solid: theme.fieldBg)
            .accessibilityLabel(enhance.result == nil ? "Rewrite so far" : "Rewrite")
        }
    }
}
#endif
