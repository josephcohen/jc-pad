import SwiftUI

/// Settings › General › Acknowledgements (2026-11-24): the credits and licences the voice model
/// (CC BY 4.0) and FluidAudio (Apache 2.0, with fastcluster's BSD licence) require, read from
/// `Resources/Acknowledgements.txt` (taken from the upstream model card, NOTICE and licence files).
struct AcknowledgementsRow: View {
    @State private var showing = false

    var body: some View {
        Button("Acknowledgements") { showing = true }
            .sheet(isPresented: $showing) { AcknowledgementsView() }
    }
}

struct AcknowledgementsView: View {
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    /// The bundled text (nil outside the app, e.g. the unit-test host).
    var text: String? = Bundle.main.url(forResource: "Acknowledgements", withExtension: "txt")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Acknowledgements").font(theme.ui(theme.aiWindowTitleSize, .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(theme.space5)
            ScrollView {
                Text(verbatim: text ?? "The acknowledgements could not be read.")
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textPrimary.color)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding([.horizontal, .bottom], theme.space5)
            }
        }
        .background(theme.mainBg.color)
        #if os(macOS)
        .frame(width: theme.settingsWidth, height: theme.voiceSheetHeight)
        #endif
    }
}
