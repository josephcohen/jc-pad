import SwiftUI

/// Mark Up's Done handed the marks to Claude (2026-11-17): what Claude is doing and did, in the
/// note's footer row, the word count's place, in the same style as Claude's filing line (labeled
/// text buttons), so the editor never changes height. “Claude is reading your marks…”, then
/// “Claude made 3 changes · Undo · Review”, “Couldn't read your marks · Try Again” or “Add a Claude
/// key to carry out marks · Settings”.
struct MarkupCarryLineView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: String
    let line: MarkupCarryLine

    var body: some View {
        HStack(spacing: theme.space3) {
            Image(systemName: "pencil.tip.crop.circle")
                .accessibilityHidden(true)
            Text(verbatim: line.text)
                .lineLimit(1)
                .truncationMode(.tail)
            ForEach(line.actions) { action in
                Text(verbatim: "·").accessibilityHidden(true)
                Button { model.markupCarryAction(action, id: id) } label: { Text(action.title).touchTarget() }
                    .buttonStyle(.plain)
                    .fontWeight(.medium)
                    .foregroundStyle(theme.textPrimary.color)
                    .accessibilityIdentifier("markup-carry-\(action.rawValue)")
            }
        }
        .font(theme.ui(theme.uiSizeSm))
        .foregroundStyle(theme.textMuted.color)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(line.text)
        .accessibilityIdentifier("markup-carry-line")
    }
}
