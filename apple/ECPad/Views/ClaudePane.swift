import SwiftUI
#if os(macOS)

/// The note's one Claude surface. Its home is one screen with no modes (`ClaudeReadingView`): what
/// Claude sees in the note, questions the writer answers into the note, what their other notes
/// say, one field, and Write It Up. Write It Up, Analyze, Synthesize and View › Live Version open their
/// workflow in the same column under a “‹ Claude” row that leads back; nothing is cancelled by
/// going back.
struct ClaudePane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.drawsGlass) private var drawsGlass

    var body: some View {
        VStack(spacing: 0) {
            ClaudePaneHeader(isHome: model.claudePaneMode == .reading,
                             back: { model.openClaudePane(.reading) },
                             close: { model.closeDraftPane() })
            Group {
                switch model.claudePaneMode {
                case .reading: ClaudeReadingView()
                case .polish, .draft: DraftPane()
                case .analysis, .synthesis: AnalysisPane()
                case .debate: DebatePane()
                case .live: LiveVersionPane()
                case .margins: MarginNotesPane(emptyMessage: "No margin notes", actionPlacement: .below)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .font(theme.ui(theme.uiSize))
        .foregroundStyle(theme.textPrimary.color)
        // Clear over the column's glass (`MacShell`); the solid writing surface without it.
        .background(drawsGlass ? Color.clear : theme.mainBg.color)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Claude")
    }
}

/// The pane's one row of chrome: “Claude” at home, a labeled way back inside a workflow, and the ×.
private struct ClaudePaneHeader: View {
    @Environment(\.theme) private var theme
    let isHome: Bool
    let back: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: theme.space3) {
            if isHome {
                Text("Claude")
                    .font(theme.ui(theme.aiWindowTitleSize, .semibold))
                    .accessibilityAddTraits(.isHeader)
            } else {
                Button(action: back) {
                    HStack(spacing: theme.space2) {
                        Image(systemName: "chevron.left").font(theme.glyph(theme.uiSizeSm, .semibold))
                        Text("Claude").font(theme.ui(theme.uiSize, .medium))
                    }
                    .foregroundStyle(theme.textMuted.color)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Back to Claude's read of this note")
                .accessibilityLabel("Back to Claude")
            }
            Spacer(minLength: theme.space3)
            TitleIcon(symbol: "xmark", label: "Close Claude", help: "Close Claude", action: close)
        }
        .padding(.horizontal, theme.space5)
        .padding(.vertical, theme.space3)
    }
}

#endif
