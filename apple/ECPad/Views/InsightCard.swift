import SwiftUI

/// One grounded AI answer: label, title, body and its exact source passages,
/// each with the day it was written, opening the passage in its note. Library Ask and the note panel share it.
struct InsightCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let insight: AIInsight
    let label: String
    /// Runs after a passage opens (the Library AI sheet dismisses itself).
    var onOpen: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space4) {
            Text(verbatim: label).font(theme.ui(theme.uiSizeSm)).foregroundStyle(theme.textMuted.color)
            Text(verbatim: ClaudeText.displayQuotes(insight.title)).font(theme.ui(theme.uiSize, .medium))
            Text(verbatim: ClaudeText.displayQuotes(insight.body)).textSelection(.enabled)
            ForEach(insight.evidence, id: \.self) { evidence in
                if let source = model.libraryAI.source(for: evidence) {
                    Button {
                        model.openAISource(evidence)
                        onOpen()
                    } label: {
                        QuoteBlock(title: source.title, day: source.day(of: evidence.quote), quote: evidence.quote)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Open this exact passage in its source note")
                }
            }
        }
        // No outer card fill: only the quoted passages sit on a fill (no card inside a card).
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
