import SwiftUI

/// One answer of a `ReadingExchange` as a quiet block (`answerBlockBg`): a seed's caption, the
/// question asked, Claude's answer streaming in (inline Markdown; `ecpad://note/` links open
/// notes), then the caller's actions once it is finished (the Claude tab: Add to Note, Write It
/// Up, Ask Again; the project box: Keep as Note, Write It Up, Ask Again), or what went wrong
/// (an answer that stopped before it finished keeps the words that had arrived, with Try Again).
struct ClaudeAnswerBlock<Actions: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let exchange: ReadingExchange
    /// Try Again under an error: the same question once more (the caller's Ask Again).
    var onRetry: (() -> Void)?
    /// What the block says until the first words arrive (the project box answers from the project).
    var waiting = "Answering from this note…"
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space3) {
            if let caption = exchange.caption {
                Text(verbatim: caption)
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let question = exchange.question {
                Text(verbatim: question)
                    .font(theme.ui(theme.uiSizeSm, .medium))
                    .foregroundStyle(theme.textMuted.color)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("You: \(question)")
            }
            if exchange.isAnswering {
                if exchange.streamingText.isEmpty {
                    HStack(spacing: theme.space3) {
                        BusySpinner(label: "Claude is answering")
                        Text(verbatim: waiting)
                            .font(theme.ui(theme.uiSizeSm))
                            .foregroundStyle(theme.textMuted.color)
                    }
                    .accessibilityElement(children: .combine)
                } else {
                    answerText(exchange.streamingText)
                    BusySpinner(label: "Claude is answering")
                }
            } else if let answer = exchange.answer {
                answerText(answer)
                if exchange.question != nil { actions() }
            } else if let partial = exchange.interruptedText {
                // An answer that never finished (the app quit while it streamed): what had
                // arrived, without the finished answer's actions; the line under it says so.
                answerText(partial)
            }
            if let error = exchange.error {
                Text(verbatim: error)
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                if exchange.needsKey {
                    #if os(macOS)
                    SettingsLink { Text("Configure Claude in Settings…") }.font(theme.ui(theme.uiSizeSm))
                    #else
                    Button("Configure Claude in Settings…") { model.showSettings = true }.font(theme.ui(theme.uiSizeSm))
                    #endif
                } else if let onRetry, exchange.question != nil {
                    PaneTextButton("Try Again", action: onRetry)
                        .font(theme.ui(theme.uiSizeSm, .medium))
                        .foregroundStyle(theme.textMuted.color)
                        .help("Asks the same question again")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(theme.space4)
        .ecGlass(.panel, in: theme.blockShape, solid: theme.answerBlockBg)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Claude's answer")
    }

    /// Claude's Markdown, inline only (bold, italic, code, links; `ecpad://note/` opens the note).
    private func answerText(_ text: String) -> some View {
        Text(Self.markdown(text))
            .foregroundStyle(theme.textPrimary.color)
            .tint(theme.textPrimary.color)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Inline Markdown (links underlined, since the text is ink), else the plain text.
    static func markdown(_ text: String) -> AttributedString {
        let text = ClaudeText.displayQuotes(text)
        guard var styled = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            return AttributedString(text)
        }
        for run in styled.runs where run.link != nil { styled[run.range].underlineStyle = .single }
        return styled
    }
}

/// A plain text button in the Claude pane whose hit area reaches `space2` above and below its text
/// (about 22 pt on the Mac, from about 14), laid out as the text alone so nothing moves.
struct PaneTextButton: View {
    @Environment(\.theme) private var theme
    let title: LocalizedStringKey
    let action: () -> Void

    init(_ title: LocalizedStringKey, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .padding(.vertical, theme.space2)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, -theme.space2)
    }
}

/// The answer block's actions: the one primary, then muted text buttons; one row, or two when narrow.
struct ClaudeAnswerActions: View {
    @Environment(\.theme) private var theme
    let primary: String
    let primaryHelp: String
    let canPrimary: Bool
    let onPrimary: () -> Void
    let canDraft: Bool
    let onDraft: () -> Void
    let onAgain: () -> Void

    var body: some View {
        let add = Button(primary, action: onPrimary)
            .primaryAction(theme)
            .disabled(!canPrimary)
            .help(primaryHelp)
        let others = HStack(spacing: theme.space4) {
            #if os(macOS)
            PaneTextButton("Write It Up", action: onDraft)
                .disabled(!canDraft)
                .help("Opens Write It Up with your question as the brief")
            #endif
            PaneTextButton("Ask Again", action: onAgain)
                .help("Asks the same question again")
        }
        .buttonStyle(.plain)
        .font(theme.ui(theme.uiSizeSm, .medium))
        .foregroundStyle(theme.textMuted.color)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: theme.space4) { add.fixedSize(); others.fixedSize() }
            VStack(alignment: .leading, spacing: theme.space3) { add.fixedSize(); others.fixedSize() }
        }
        .lineLimit(1)
        .controlSize(.small)
    }
}

extension ClaudeText {
    /// Markdown shown as formatted text, never as marks (the app hides Markdown): inline styling as
    /// the answer block has it, a heading line in `heading` (semibold) without its `#`s, and a
    /// bullet's `-`, `*` or `+` as “•”. For short passages (a selection, a rewrite), not documents.
    static func formatted(_ text: String, heading: Font) -> AttributedString {
        var out = AttributedString()
        let lines = text.components(separatedBy: "\n")
        for (i, raw) in lines.enumerated() {
            var line = raw
            var isHeading = false
            if let mark = line.range(of: #"^ {0,3}#{1,6}[ \t]+"#, options: .regularExpression) {
                line.removeSubrange(mark)
                line = line.replacingOccurrences(of: #"[ \t]+#+[ \t]*$"#, with: "", options: .regularExpression)
                isHeading = true
            } else if let mark = line.range(of: #"^[ \t]*[-*+][ \t]+"#, options: .regularExpression) {
                let indent = line[mark].prefix { $0 == " " || $0 == "\t" }
                line.replaceSubrange(mark, with: indent + "• ")
            }
            var piece = ClaudeAnswerBlock<EmptyView>.markdown(line)
            if isHeading { piece.font = heading }
            out += piece
            if i < lines.count - 1 { out += AttributedString("\n") }
        }
        return out
    }
}
