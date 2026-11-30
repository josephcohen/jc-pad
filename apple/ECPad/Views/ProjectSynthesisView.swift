import SwiftUI

/// The table renderer shared by the full AI Doc reader and project read-all document.
struct SynthesisTableView: View {
    @Environment(\.theme) private var theme
    let table: MarkdownTable

    var body: some View {
        ScrollView(.horizontal) {
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                tableRow(table.header, row: 0)
                ForEach(Array(table.rows.enumerated()), id: \.offset) { index, cells in
                    tableRow(cells, row: index + 1)
                }
            }
        }
        .background(theme.tableBg.color)
        .clipShape(RoundedRectangle(cornerRadius: theme.tableRadius))
        .overlay(RoundedRectangle(cornerRadius: theme.tableRadius).stroke(theme.mdHr.color, lineWidth: theme.tableDividerWidth))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TableBlock(table: table, availableWidth: theme.insightsMeasure, theme: theme).spokenLabel)
    }

    @ViewBuilder
    private func tableRow(_ cells: [MarkdownTableCell], row: Int) -> some View {
        GridRow {
            ForEach(Array(cells.enumerated()), id: \.offset) { column, cell in
                Text(SynthesisMarkdown.inline(cell.text))
                    .font(theme.ui(theme.uiSize, row == 0 || column == 0 ? .medium : .regular).monospacedDigit())
                    .foregroundStyle(theme.textPrimary.color)
                    .lineSpacing(theme.space1)
                    .frame(minWidth: theme.tableColumnMinWidth, maxWidth: theme.insightsMeasure * theme.tableColumnMaxFraction,
                           minHeight: theme.tableRowMinHeight,
                           alignment: alignment(table.alignments[safe: column] ?? .left))
                    .padding(.horizontal, theme.tableCellPaddingX)
                    .padding(.vertical, theme.tableCellPaddingY)
                    .background(row == 0 ? theme.tableHeaderBg.color : theme.tableBg.color)
                    .overlay(alignment: .bottom) {
                        if row < table.rows.count {
                            Rectangle().fill(theme.mdHr.color)
                                .frame(height: row == 0 ? theme.tableHeaderDividerWidth : theme.tableDividerWidth)
                        }
                    }
            }
        }
    }

    private func alignment(_ value: TableAlignment) -> Alignment {
        switch value {
        case .left: .leading
        case .center: .center
        case .right: .trailing
        }
    }
}

private extension Array {
    subscript(safe index: Index) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// Open as Note: `AI Doc.md` in the detail, in the editor's own look, read-only.
struct SynthesisPreview: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let item: ProjectItem

    private var folder: String { (item.target as NSString).deletingLastPathComponent }

    var body: some View {
        let text = model.projectSynthesisText(folder) ?? ""
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: theme.space2) {
                Text(verbatim: "AI Doc · " + item.subtitle)
                    .font(theme.ui(theme.uiSize, .medium))
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)
                Text(verbatim: "Written by Claude · read-only")
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                Spacer()
                #if os(macOS)
                Button("Debate") { model.openProjectDebate(folder) }
                    .buttonStyle(.plain)
                    .font(theme.ui(theme.uiSizeSm, .medium))
                    .foregroundStyle(theme.textMuted.color)
                    .help("Open this project's Debate Doc (Fable 5.2 & Google Neon)")
                Button(model.pdfShare.isPreparing ? "Preparing PDF…" : "Share PDF…") { model.shareProjectSynthesisPDF(folder) }
                    .buttonStyle(.plain)
                    .font(theme.ui(theme.uiSizeSm, .medium))
                    .foregroundStyle(theme.textMuted.color)
                    .disabled(!model.canShareProjectSynthesisPDF(folder) || model.pdfShare.isPreparing)
                    .accessibilityIdentifier("synthesis-share-pdf")
                Button("Open My Doc Beside") { model.openProjectMasterDocsBeside(folder) }
                    .buttonStyle(.plain)
                    .font(theme.ui(theme.uiSizeSm, .medium))
                    .foregroundStyle(theme.textMuted.color)
                Button("Back to Project") { model.openProject(folder) }
                    .buttonStyle(.plain)
                    .font(theme.ui(theme.uiSizeSm, .medium))
                    .foregroundStyle(theme.textMuted.color)
                #endif
            }
            .padding(.horizontal, theme.space6)
            .padding(.top, topInset)
            .padding(.bottom, theme.space3)
            MarkdownEditor(controller: model.synthesisEditor)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(theme.mainBg.color)
        .onAppear { model.showSynthesisInEditor(ClaudeText.displayQuotes(text)) }
        .onChange(of: text) { model.showSynthesisInEditor(ClaudeText.displayQuotes(text)) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("AI Doc, read-only")
    }

    private var topInset: CGFloat {
        #if os(macOS)
        theme.titleBarHeight + theme.space2
        #else
        theme.space3
        #endif
    }
}
