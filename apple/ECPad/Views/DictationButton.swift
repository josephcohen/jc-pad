import SwiftUI

/// The mic inside a field (the project box, the Claude tab's field): press to dictate into it,
/// press again (or pause) to stop. `mic` at rest, `mic.fill` while listening; monochrome.
struct DictationButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let target: DictationController.Target

    var body: some View {
        let listening = model.dictation.isListening(target)
        Button {
            Task { await model.dictation.toggle(target) }
        } label: {
            Image(systemName: listening ? "mic.fill" : "mic")
                .font(theme.glyph(theme.drawerIconSize))
                .foregroundStyle((listening ? theme.textPrimary : theme.iconFg).color)
                .frame(minWidth: theme.titleIconSize, minHeight: theme.titleIconSize)
                .contentShape(Rectangle())
                .touchTarget()
        }
        .buttonStyle(.plain)
        .disabled(!model.isUsable)
        .help(listening ? "Stop dictating" : "Dictate: the words appear as you speak, on this device")
        .accessibilityLabel(listening ? "Stop Dictation" : "Dictate")
    }
}
