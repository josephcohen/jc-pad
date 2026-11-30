import SwiftUI

/// Print Project… sheet (2026-11-30): lets the writer review or uncheck any printable Doc or file
/// in a project before combining them into a single print-ready PDF for the system print dialog
/// (or Save PDF… / Share PDF…). Monochrome Helvetica Neue over `mainBg`, using `Theme` tokens only.
struct ProjectPrintSheet: View {
    @Environment(\.theme) private var theme
    let model: AppModel
    @Bindable var request: ProjectPrintRequest

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space4) {
            header
            if request.items.isEmpty {
                emptyState
            } else {
                itemList
            }
            if let skipped = request.skippedSummary {
                Text(verbatim: skipped)
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("project-print-skipped")
            }
            if case .preparing(let done, let total) = request.phase {
                progressRow(done: done, total: total)
            }
            footer
        }
        .font(theme.ui(theme.uiSize))
        .padding(theme.space6)
        #if os(macOS)
        .frame(width: 460)
        #else
        .presentationDetents([.medium, .large])
        #endif
        .background(theme.mainBg.color)
        .alert("Couldn't Print Project", isPresented: Binding(
            get: { request.failureMessage != nil },
            set: { if !$0 { request.phase = .selecting } }
        )) {
            Button("OK", role: .cancel) { request.phase = .selecting }
        } message: {
            Text(request.failureMessage ?? "")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Print Project")
        .accessibilityIdentifier("project-print-sheet")
        .onAppear { model.projectPrintSheetMounted = true }
        .onDisappear { model.projectPrintSheetMounted = false }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: theme.space2) {
            Text("Print “\(request.name)”")
                .font(theme.ui(theme.aiWindowTitleSize, .semibold))
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(2)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: theme.space3) {
                Text(verbatim: request.selectionSummary)
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                    .accessibilityIdentifier("project-print-summary")
                Spacer(minLength: 0)
                if !request.readyItems.isEmpty {
                    Button(request.allReadySelected ? "Deselect All" : "Select All") {
                        request.toggleAll()
                    }
                    .buttonStyle(.plain)
                    .font(theme.ui(theme.uiSizeSm, .medium))
                    .foregroundStyle(theme.textPrimary.color)
                    .disabled(request.isPreparing)
                    .accessibilityIdentifier("project-print-toggle-all")
                }
            }
        }
    }

    private var emptyState: some View {
        Text("Add notes, PDFs, or images to this project to print them together.")
            .foregroundStyle(theme.textMuted.color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, theme.space4)
    }

    private var itemList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: theme.space1) {
                ForEach(request.items) { item in
                    row(item)
                }
            }
            .padding(.vertical, theme.space1)
        }
        .frame(maxHeight: listMaxHeight)
        .background(theme.drawerBg.color, in: RoundedRectangle(cornerRadius: theme.radiusMd))
        .overlay {
            RoundedRectangle(cornerRadius: theme.radiusMd)
                .strokeBorder(theme.cardBorder.color, lineWidth: 0.5)
        }
    }

    private func row(_ item: ProjectPrint.Item) -> some View {
        let selected = request.selectedIDs.contains(item.id)
        return Button {
            request.toggle(item.id)
        } label: {
            HStack(spacing: theme.space3) {
                Image(systemName: selected ? "checkmark.square.fill" : "square")
                    .font(theme.glyph(theme.uiSize, .medium))
                    .foregroundStyle((item.isReady ? (selected ? theme.textPrimary : theme.textMuted) : theme.textMuted).color)
                    .accessibilityHidden(true)
                Image(systemName: item.kind.symbol)
                    .font(theme.glyph(theme.uiSizeSm, .regular))
                    .foregroundStyle(theme.textMuted.color)
                    .frame(width: 16)
                    .accessibilityHidden(true)
                Text(verbatim: item.title)
                    .foregroundStyle((item.isReady ? theme.textPrimary : theme.textMuted).color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: theme.space2)
                Text(verbatim: item.isReady ? item.subtitle : "Downloading…")
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                    .lineLimit(1)
            }
            .padding(.horizontal, theme.space3)
            .frame(minHeight: rowMinHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!item.isReady || request.isPreparing)
        .accessibilityLabel("\(item.title), \(item.isReady ? item.subtitle : "Downloading from iCloud")")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("project-print-row-\(item.id)")
    }

    private func progressRow(done: Int, total: Int) -> some View {
        VStack(alignment: .leading, spacing: theme.space2) {
            ProgressView(value: Double(done), total: Double(max(total, 1)))
                .tint(theme.textPrimary.color)
            Text("Preparing \(done) of \(total)…")
                .font(theme.ui(theme.uiSizeSm).monospacedDigit())
                .foregroundStyle(theme.textMuted.color)
        }
    }

    private var footer: some View {
        HStack(spacing: theme.space3) {
            Button("Cancel", role: .cancel) { model.closeProjectPrint() }
                .keyboardShortcut(.cancelAction)
                .secondaryAction()
                .accessibilityIdentifier("project-print-cancel")
            Spacer(minLength: 0)
            #if os(macOS)
            Button("Save PDF…") { model.exportProjectPrintPDF(request) }
                .secondaryAction()
                .disabled(request.selectedItems.isEmpty || request.isPreparing)
                .accessibilityIdentifier("project-print-save-pdf")
            #else
            Button("Share PDF…") { model.exportProjectPrintPDF(request) }
                .secondaryAction()
                .disabled(request.selectedItems.isEmpty || request.isPreparing)
                .accessibilityIdentifier("project-print-save-pdf")
            #endif
            Button("Print…") { model.startProjectPrint(request) }
                .keyboardShortcut(.defaultAction)
                .primaryAction(theme)
                .disabled(request.selectedItems.isEmpty || request.isPreparing)
                .accessibilityIdentifier("project-print-confirm")
        }
        .padding(.top, theme.space2)
    }

    private var listMaxHeight: CGFloat {
        #if os(macOS)
        320
        #else
        360
        #endif
    }

    private var rowMinHeight: CGFloat {
        #if os(macOS)
        30
        #else
        44
        #endif
    }
}
