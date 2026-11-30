import SwiftUI

struct ProjectReadAllCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let folder: String
    var onOpen: () -> Void = {}

    var body: some View {
        let count = model.projectReadAll(folder).sections.count
        Button {
            model.openProjectReadAll(folder)
            onOpen()
        } label: {
            HStack(spacing: theme.space3) {
                Image(systemName: "text.document")
                    .foregroundStyle(theme.iconFg.color)
                VStack(alignment: .leading, spacing: theme.space1) {
                    Text("All Notes").font(theme.ui(theme.uiSize, .semibold))
                    Text("\(count) \(count == 1 ? "note" : "notes") · by date")
                        .font(theme.ui(theme.uiSizeSm)).foregroundStyle(theme.textMuted.color)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(theme.textMuted.color)
            }
            .padding(theme.space3)
            .artifactCard(theme, selected: model.projectReadAllFolder == folder)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("All Notes, \(count), by date")
    }
}

struct ProjectReadAllView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let folder: String
    var documentOverride: ProjectReadAllDocument?

    init(folder: String, document: ProjectReadAllDocument? = nil) {
        self.folder = folder
        documentOverride = document
    }

    var body: some View {
        let oldest = documentOverride == nil ? model.projectReadAllOldest(folder) : false
        let document = documentOverride ?? model.projectReadAll(folder)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ProjectReadAllHeader(folder: folder, document: document, oldest: oldest) { path in
                        withAnimation(Motion.animation(.easeOut(duration: theme.drawerAnimation), reduced: reduceMotion)) {
                            proxy.scrollTo(path, anchor: .top)
                        }
                    }
                    ForEach(document.sections) { section in
                        ProjectReadAllSection(section: section)
                            .id(section.path)
                    }
                }
                .frame(maxWidth: theme.editorMeasure)
                .padding(.horizontal, theme.editorPadX)
                .padding(.vertical, theme.editorPadTop)
                .frame(maxWidth: .infinity)
            }
        }
        .background(theme.mainBg.color)
        .accessibilityLabel("All notes in \(model.projectName(folder)), by date")
    }
}

private struct ProjectReadAllHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let folder: String
    let document: ProjectReadAllDocument
    let oldest: Bool
    let jump: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space3) {
            HStack {
                Text("All Notes").font(theme.ui(theme.aiWindowTitleSize, .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(oldest ? "Oldest First" : "Newest First") {
                    model.setProjectReadAllOldest(!oldest, folder: folder)
                }
                .buttonStyle(.borderless)
            }
            FlowLayout(spacing: theme.space2, lineSpacing: theme.space2) {
                ForEach(document.months) { month in
                    Button(month.title) { jump(month.firstPath) }
                        .font(theme.ui(theme.uiSizeSm))
                        .buttonStyle(.bordered)
                }
            }
        }
        .padding(.bottom, theme.space5)
    }
}

private struct ProjectReadAllSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.besideAvailable) private var besideAvailable
    let section: ProjectReadAllDocument.Section

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space3) {
            Button { model.openFromDrawer(section.path) } label: {
                Text(verbatim: section.day + " · " + section.title)
                    .font(theme.ui(theme.uiSizeTitle, .semibold))
                    .foregroundStyle(theme.textPrimary.color)
                    .multilineTextAlignment(.leading)
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("Open Note") { model.openFromDrawer(section.path) }
                if besideAvailable { Button("Open Beside") { model.openBeside(section.path) } }
            }
            ReadOnlyMarkdownText(markdown: section.content)
            Divider().overlay(theme.mdHr.color)
                .padding(.vertical, theme.space5)
        }
    }
}

/// Lightweight block rendering for lazy Read All sections. It has no editor controller, scroll
/// view, selection, undo or save state; the source remains the cached note text. It reads in the
/// editor's typography: the writer's face and size, its line height, its bold heading ladder and
/// its ink-coloured, underlined links.
private struct ReadOnlyMarkdownText: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let markdown: String

    private var column: Theme { theme.with(model.typography) }

    var body: some View {
        let bodyFont = column.editorFont(size: column.editorSize)
        VStack(alignment: .leading, spacing: theme.space3) {
            ForEach(Array(SynthesisMarkdown.blocks(markdown).enumerated()), id: \.offset) { _, block in
                rendered(block)
            }
        }
        .font(Font(bodyFont))
        .foregroundStyle(theme.editorFg.color)
        .lineSpacing(Theme.lineSpacing(bodyFont, multiple: column.editorLineHeight))
        .tint(theme.mdLink.color)
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
        .accessibilityLabel("Note text")
    }

    @ViewBuilder
    private func rendered(_ block: SynthesisMarkdown.Block) -> some View {
        switch block {
        case .heading(let level, let text):
            let font = column.editorFont(size: column.editorSize * column.headingScale(level))
            Text(SynthesisMarkdown.inline(text))
                .font(Font(font).weight(.bold))
                .lineSpacing(Theme.lineSpacing(font, multiple: column.headingLineHeight))
                .accessibilityAddTraits(.isHeader)
        case .item(let text):
            HStack(alignment: .firstTextBaseline, spacing: theme.space3) {
                Text(verbatim: "•").foregroundStyle(theme.textMuted.color).accessibilityHidden(true)
                Text(SynthesisMarkdown.inline(text)).fixedSize(horizontal: false, vertical: true)
            }
        case .paragraph(let text):
            Text(SynthesisMarkdown.inline(text)).fixedSize(horizontal: false, vertical: true)
        case .table(let table):
            SynthesisTableView(table: table)
        }
    }
}
