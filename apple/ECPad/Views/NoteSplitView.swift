import SwiftUI

struct NoteSplitView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.phoneLayout) private var phoneLayout

    var body: some View {
        if let preview = model.noteSplitPreview {
            VStack(alignment: .leading, spacing: theme.space4) {
                Text("Split into Notes")
                    .font(theme.ui(theme.aiWindowTitleSize, .semibold))
                if model.splitPreviewMakesDailyJournal {
                    Text(model.journalNote?.isDaily == true
                         ? "Each day goes into your journal's note for that day in \(model.splitPreviewDestinationName)."
                         : "Your journal becomes one note per day in \(model.splitPreviewDestinationName).")
                        .font(theme.ui(theme.uiSizeSm))
                        .foregroundStyle(theme.textMuted.color)
                }
                if let plan = preview.plan, !plan.preambleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    VStack(alignment: .leading, spacing: theme.space1) {
                        Text("Before the first entry").font(theme.ui(theme.uiSize, .semibold))
                        Text(verbatim: plan.preambleText.trimmingCharacters(in: .whitespacesAndNewlines))
                            .font(theme.ui(theme.uiSizeSm)).foregroundStyle(theme.textMuted.color).lineLimit(3)
                    }
                    .padding(theme.space3).artifactCard(theme, selected: false)
                }
                if let plan = preview.plan {
                    ScrollView {
                        LazyVStack(spacing: theme.space2) {
                            ForEach(plan.entries) { entry in
                                NoteSplitRow(entry: entry, selected: preview.selected.contains(entry.id)) {
                                    model.setSplitEntry(entry.id, selected: $0)
                                }
                            }
                        }
                    }
                } else {
                    Text("Nothing to split")
                        .foregroundStyle(theme.textMuted.color)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                }
                HStack {
                    Button("Cancel", role: .cancel) { model.noteSplitPreview = nil }
                    Spacer()
                    Button("Split into \(preview.selected.count) Notes") { model.confirmSplit() }
                        .buttonStyle(.borderedProminent).disabled(preview.selected.isEmpty)
                }
            }
            .padding(theme.space5)
            .frame(minWidth: phoneLayout ? 0 : 480, minHeight: 420)
            .background(theme.mainBg.color)
        }
    }
}

private struct NoteSplitRow: View {
    @Environment(\.theme) private var theme
    let entry: NoteSplitPlan.Entry
    let selected: Bool
    let setSelected: (Bool) -> Void

    var body: some View {
        Button { setSelected(!selected) } label: {
            HStack(alignment: .top, spacing: theme.space3) {
                Image(systemName: selected ? "checkmark.square.fill" : "square")
                    .foregroundStyle(theme.iconFg.color)
                VStack(alignment: .leading, spacing: theme.space1) {
                    Text(verbatim: entry.title).font(theme.ui(theme.uiSize, .semibold))
                    Text(verbatim: [entry.firstLine.nilIfEmpty, "\(entry.wordCount) words"].compactMap { $0 }.joined(separator: " · "))
                        .font(theme.ui(theme.uiSizeSm)).foregroundStyle(theme.textMuted.color).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(.plain)
        .padding(theme.space3)
        .artifactCard(theme, selected: selected)
        .accessibilityLabel(entry.title)
        .accessibilityValue(selected ? "Selected" : "Not selected")
    }
}
