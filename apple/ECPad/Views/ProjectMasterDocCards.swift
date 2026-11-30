import SwiftUI

/// A project page's section header (“Docs”, “Items”): one style for both, 13 pt semibold ink.
struct ProjectSectionTitle: View {
    @Environment(\.theme) private var theme
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(theme.ui(theme.uiSize, .semibold))
            .foregroundStyle(theme.textPrimary.color)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The project's master documents as slim rows in one compact group: My Doc, AI Doc, and
/// Highlights (`ProjectHighlightsPage`, always visible so highlights auto-append and the writer can
/// open it anytime to type or paste excerpts).
struct ProjectMasterDocCards: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.drawsGlass) private var drawsGlass
    @Environment(\.phoneLayout) private var phoneLayout
    @Environment(\.besideAvailable) private var besideAvailable
    let folder: String
    var onOpen: () -> Void = {}
    /// Offscreen snapshots can supply file text when the managed runner blocks coordinated reads.
    var previewAIText: String?
    var showsAIDoc = true
    /// The "Docs" header's 4 pt inset, matching a page header that has it (the project column's);
    /// the overview's title has none, so neither does its "Docs".
    var insetsHeader = true
    @State private var choosingAnyNote = false
    @State private var myDocHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space3) {
            ProjectSectionTitle("Docs")
                .padding(.horizontal, insetsHeader ? theme.space2 : 0)
            let shape = RoundedRectangle(cornerRadius: theme.artifactCardRadius, style: .continuous)
            VStack(spacing: 0) {
                myRow
                if showsAIDoc {
                    divider
                    aiRow
                }
                divider
                debateRow
                divider
                highlightsRow(model.projectHighlightCount(folder))
            }
            .background(shape.fill(drawsGlass && !phoneLayout && insetsHeader ? Color.clear : theme.mainBg.color))
            .clipShape(shape)
            .overlay(shape.strokeBorder(theme.cardBorder.color, lineWidth: theme.artifactBorderWidth))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Docs")
        .sheet(isPresented: $choosingAnyNote) {
            NotePicker(folder: folder, title: "Choose My Doc", includesListed: true, onSelected: { path in
                model.useAsProjectMyDoc(path, folder: folder)
            })
        }
    }

    private var myRow: some View {
        let doc = model.projectMyDoc(folder)
        return row(title: "My Doc", symbol: "doc.text",
                    meta: (doc?.mtime).map { NoteDates.short($0, now: Date(), calendar: .current) },
                    preview: ProjectMasterDocs.preview(doc?.content ?? "", empty: "Start writing your view…"),
                    badge: nil, selected: model.openSheet?.path == doc?.path, menu: .myDoc) {
            // Option-click opens it beside, as a note card does (Mac).
            if ContextActions.optionHeld && besideAvailable { model.openProjectMyDocBeside(folder); return }
            model.openProjectMyDoc(folder)
            onOpen()
        }
    }

    private var divider: some View {
        Rectangle().fill(theme.mdHr.color).frame(height: theme.artifactBorderWidth)
            .padding(.leading, theme.drawerRowPadX + theme.drawerIconSize + theme.space3)
    }

    /// Highlights: how many (else modified date once created), the page's first words; opens in the
    /// note editor (Option-click / context menu: Open Beside) like My Doc.
    private func highlightsRow(_ count: Int) -> some View {
        let page = model.projectHighlightsPage(folder)
        let meta = count > 0 ? String(count) : (page?.mtime).map { NoteDates.short($0, now: Date(), calendar: .current) }
        return row(title: "Highlights", symbol: "highlighter", meta: meta,
                   preview: ProjectMasterDocs.preview(page?.content ?? "", empty: "Highlights appear here, or paste notes…"),
                   badge: nil, selected: model.openSheet?.path == ProjectHighlightsPage.path(folder),
                   menu: (besideAvailable || page != nil) ? .highlights : .none) {
            if ContextActions.optionHeld && besideAvailable { model.openProjectHighlightsPageBeside(folder); return }
            model.openProjectHighlightsPage(folder)
            onOpen()
        }
        .accessibilityIdentifier("project-highlights-row")
    }

    private var debateRow: some View {
        let info = model.projectDebateRowInfo(folder)
        return row(title: "Debate", symbol: "bubble.left.and.bubble.right", meta: nil,
                   preview: info.preview, badge: info.badge,
                   selected: model.projectPreview?.target == ProjectMasterDocs.debatePath(folder), menu: .none) {
            model.openProjectDebate(folder)
            onOpen()
        }
        .accessibilityIdentifier("project-debate-row")
    }

    private var aiRow: some View {
        let text = previewAIText ?? model.projectSynthesisText(folder) ?? ""
        let updated = (model.project(folder)?.synthesisModified).map { NoteDates.short($0, now: Date(), calendar: .current) }
        let count = ProjectMasterDocs.forMyDocCount(text)
        return row(title: "AI Doc", symbol: "doc.richtext", meta: updated,
                    preview: ProjectMasterDocs.preview(ClaudeText.displayQuotes(text), empty: "Claude has not written this yet."),
                    badge: ProjectMasterDocs.suggestionsLabel(count),
                    selected: model.projectPreview?.target == ProjectMasterDocs.aiPath(folder), menu: text.isEmpty ? .none : .aiDoc) {
            if text.isEmpty { model.updateProjectSynthesis(folder) }
            else if ContextActions.optionHeld && besideAvailable { model.openProjectSynthesisBeside(folder) }
            else { model.openProjectSynthesis(folder); onOpen() }
        }
    }

    /// A row's menu: My Doc's (Open Beside, Share PDF…, Choose My Doc…, Use a New My Doc), the AI
    /// Doc's (Open Beside, Share PDF…), Highlights' (Share PDF…), or none.
    private enum RowMenu { case none, myDoc, aiDoc, highlights }

    private func row(title: String, symbol: String, meta: String?, preview: String, badge: String?, selected: Bool,
                      menu: RowMenu,
                      action: @escaping () -> Void) -> some View {
        let showsMyDocMenu = menu == .myDoc
        return HStack(spacing: theme.space3) {
            Image(systemName: symbol)
                .font(theme.glyph(symbol == "bubble.left.and.bubble.right" ? theme.drawerIconSize - 2 : theme.drawerIconSize))
                .foregroundStyle(theme.iconFg.color)
                .frame(width: theme.drawerIconSize, alignment: .center)
            VStack(alignment: .leading, spacing: theme.space1) {
                HStack(spacing: theme.space2) {
                    Text(verbatim: title)
                        .font(theme.ui(theme.uiSize, .semibold))
                        .foregroundStyle(theme.textPrimary.color)
                    if let badge { MutedChip(text: badge, small: true).fixedSize() }
                }
                Text(verbatim: preview)
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                    .lineLimit(1)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Spacer(minLength: theme.space2)
            if let meta { Text(verbatim: meta).font(theme.ui(theme.uiSizeSm)).foregroundStyle(theme.textMuted.color).monospacedDigit() }
            // One fixed trailing slot in every row: the chevron, or on hover My Doc's "…" in its
            // place, so the rows' times end at one x (the hidden "…" took room in one row only).
            ZStack(alignment: .trailing) {
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(theme.textMuted.color)
                    .opacity(showsMyDocMenu && myDocHovering ? 0 : 1)
                #if os(macOS)
                if showsMyDocMenu { myDocMenu.opacity(myDocHovering ? 1 : 0) }
                #endif
            }
            .frame(width: theme.space5, alignment: .trailing)
        }
        .padding(.horizontal, theme.drawerRowPadX)
        .frame(maxWidth: .infinity, minHeight: theme.drawerRowHeightTouch, alignment: .leading)
        .background(selected ? theme.rowHighlight.color : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .contextMenu {
            switch menu {
            case .myDoc: myDocMenuContent
            case .aiDoc: aiDocMenuContent
            case .highlights: highlightsMenuContent
            case .none: EmptyView()
            }
        }
        #if os(macOS)
        .onHover { if showsMyDocMenu { myDocHovering = $0 } }
        #endif
        .accessibilityLabel([title, badge, meta, preview].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
    }

    private var myDocMenu: some View {
        Menu { myDocMenuContent } label: {
            Image(systemName: "ellipsis").foregroundStyle(theme.iconFg.color)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .help("Open Beside, or choose My Doc")
    }

    /// The AI Doc read-only beside whatever is open (where two panes fit) and Share PDF….
    @ViewBuilder private var aiDocMenuContent: some View {
        if besideAvailable {
            Button("Open Beside") { model.openProjectSynthesisBeside(folder) }
                .disabled(model.projectPreview?.target == ProjectMasterDocs.aiPath(folder))
        }
        Button("Share PDF…") { model.shareProjectSynthesisPDF(folder) }
            .disabled(!model.canShareProjectSynthesisPDF(folder) || model.pdfShare.isPreparing)
    }

    @ViewBuilder private var highlightsMenuContent: some View {
        let path = ProjectHighlightsPage.path(folder)
        if besideAvailable {
            Button("Open Beside") { model.openProjectHighlightsPageBeside(folder) }
                .disabled(model.openSheet?.path == path)
        }
        if model.projectHighlightsPage(folder) != nil {
            Button("Share PDF…") { model.shareProjectDocumentPDF(path) }
                .disabled(!model.canShareProjectDocumentPDF(path) || model.pdfShare.isPreparing)
        }
    }

    @ViewBuilder private var myDocMenuContent: some View {
        if let project = model.project(folder) {
            if besideAvailable {
                // First, as on every note card, so it is found where he looks (2026-11-12).
                Button("Open Beside") { model.openProjectMyDocBeside(folder) }
                    .disabled(model.projectMyDoc(folder) == nil || model.openSheet?.path == model.projectMyDoc(folder)?.path)
            }
            if let doc = model.projectMyDoc(folder) {
                Button("Share PDF…") { model.shareNotePDF(doc) }
                    .disabled(!model.canShareNotePDF(doc) || model.pdfShare.isPreparing)
            }
            if besideAvailable || model.projectMyDoc(folder) != nil { Divider() }
            let paths = Set(project.entries.map(\.target))
            Menu("Choose My Doc…") {
                ForEach(model.snapshot.sheets.filter { paths.contains($0.path) && $0.path != model.projectMyDoc(folder)?.path }) { sheet in
                    Button(sheet.title.isEmpty ? "Untitled" : sheet.title) { model.useAsProjectMyDoc(sheet.path, folder: folder) }
                }
                Button("Any Note…") { choosingAnyNote = true }
            }
            Divider()
            Button("Use a New My Doc") { model.useNewProjectMyDoc(folder) }
        }
    }
}
