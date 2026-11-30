import SwiftUI

/// The note's single labeled Claude button: opens the Claude pane (Polish · Draft · Analysis ·
/// Live · Margin Notes), and closes it again while it shows, when it reads as pressed
/// (`theme.controlOn`, selected to VoiceOver).
struct ClaudeButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        let open = model.isClaudePaneVisible
        Button { model.toggleClaudePane() } label: {
            HStack(spacing: theme.space2) {
                Image(systemName: "sparkles")
                    .font(theme.glyph(theme.uiSizeSm, .medium))
                Text("Claude")
                    .font(theme.ui(theme.uiSize, .medium))
            }
            .padding(.horizontal, theme.space3)
            .frame(height: theme.titleIconSize)
            .background { if open { Capsule().fill(theme.controlOn.color) } }
        }
        .buttonStyle(.plain)
        .disabled(!open && !model.canOpenClaudePane)
        .help(open ? "Close Claude" : "Open Claude")
        .accessibilityLabel("Claude")
        .accessibilityAddTraits(open ? .isSelected : [])
        .foregroundStyle((hovering || open ? theme.textPrimary : theme.iconFg).color)
        .ecGlass(.control, in: Capsule())
        .contentShape(Capsule())
        .onHover { hovering = $0 }
    }
}
