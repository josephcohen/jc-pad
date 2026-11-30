import SwiftUI

/// Above a project's Claude Code note in the note editor (2026-11-12): where it came from, and
/// “Claude Code, edited by you” in the edited blue once the writer changed it (2026-11-17). The
/// note itself is the editor's, editable and with Mark Up like any note (`ClaudeCodeNotesAppModel`).
struct ClaudeCodeNoteHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        let title = model.openClaudeCodeNote?.title ?? ""
        let edited = model.openSheet.map { model.isClaudeEdited($0.path) } ?? false
        let source = Self.source(edited: edited)
        let inlineTitleBar = isInlineMacTitleBar
        HStack(alignment: .center, spacing: theme.space2) {
            Image(systemName: "terminal")
                .font(theme.glyph(theme.uiSizeSm))
                .foregroundStyle(theme.cardGlyph(claude: edited ? .edited : .claude).color)
                .accessibilityHidden(true)
            if !title.isEmpty {
                Text(verbatim: title)
                    .font(theme.ui(theme.uiSize, .medium))
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(verbatim: "·")
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                    .accessibilityHidden(true)
            }
            Text(verbatim: source)
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: 0)
        }
        .padding(.leading, inlineTitleBar ? theme.space5 : theme.space6)
        .padding(.trailing, inlineTitleBar ? Self.macControlsClearance : theme.space6)
        .frame(minHeight: inlineTitleBar ? theme.titleBarHeight : nil)
        .padding(.top, inlineTitleBar ? 0 : topInset)
        .padding(.bottom, inlineTitleBar ? 0 : theme.space3)
        .background(theme.mainBg.color)
        .accessibilityElement(children: .combine)
        .accessibilityLabel((title.isEmpty ? "Claude Code note" : "Claude Code note, \(title)") + (edited ? ", edited by you" : ""))
        .accessibilityIdentifier("claude-code-note-header")
    }

    /// Trailing clearance in the Mac title-bar row for `MacNoteControls` (`✦ Claude` + `…`).
    static let macControlsClearance: CGFloat = 136

    private var isInlineMacTitleBar: Bool {
        #if os(macOS)
        model.sidebarVisible && !model.isFocus
        #else
        false
        #endif
    }

    /// Where the note came from: “Claude Code”, “Claude Code, edited by you” once he edited it.
    static func source(edited: Bool) -> String { ClaudeCodeNotes.source + (edited ? ", edited by you" : "") }

    private var topInset: CGFloat {
        #if os(macOS)
        theme.titleBarHeight + theme.space2
        #else
        theme.space3
        #endif
    }
}
