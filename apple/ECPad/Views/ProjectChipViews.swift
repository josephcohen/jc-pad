import SwiftUI

/// A small muted capsule (a project's kind or person, a filter); `selected` inks its text and
/// outlines it in `iconFg` on the same `fieldBg` fill, so the state is more than a text weight.
struct MutedChip: View {
    @Environment(\.theme) private var theme
    let text: String
    var count: Int?
    var selected = false
    /// A row's chip: smaller and quieter than a filter.
    var small = false

    var body: some View {
        // 4 pt between a chip's name and its count: at 2 they read as one word (“project2”).
        HStack(spacing: theme.space2) {
            Text(verbatim: text).lineLimit(1)
            if let count {
                Text(verbatim: "\(count)").monospacedDigit().opacity(selected ? 1 : 0.8)
            }
        }
        .font(theme.ui(small ? theme.chipSize : theme.uiSizeSm, selected ? .medium : .regular))
        .foregroundStyle((selected ? theme.textPrimary : theme.textMuted).color)
        .padding(.horizontal, small ? theme.chipPadX : theme.space3)
        // A filter chip is at least 20 pt tall on the Mac (the control floor): 4 pt above and below.
        // A card's small tag keeps 2 pt of breathing room and a quieter wash so titles lead.
        .padding(.vertical, small ? theme.space1 : theme.space2)
        .background(small ? theme.textPrimary.color.opacity(0.06) : theme.fieldBg.color, in: Capsule())
        .overlay { if selected { Capsule().strokeBorder(theme.iconFg.color, lineWidth: theme.chipSelectedStroke) } }
    }
}

/// Lays its children left to right, wrapping to a new line when the width runs out.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.reduce(0) { $0 + $1.height } + lineSpacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func rows(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = rows[rows.count - 1].indices.isEmpty ? size.width : rows[rows.count - 1].width + spacing + size.width
            if needed > width && !rows[rows.count - 1].indices.isEmpty {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            rows[rows.count - 1] = row
        }
        return rows.filter { !$0.indices.isEmpty }
    }
}

/// The project list's filter row: All · Thinking · Conversations · Research · Data · Drafts, each
/// with its count (a kind with nothing in it is dimmed and does nothing).
struct ProjectKindChips: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let items: [ProjectItem]

    /// The kinds that have items (and the chosen one), in order.
    static func kinds(_ items: [ProjectItem], selected: ProjectKind?) -> [ProjectKind] {
        let counts = ProjectItems.counts(items)
        return ProjectKind.allCases.filter { (counts[$0] ?? 0) > 0 || $0 == selected }
    }

    /// The row shows only with more than one kind (or a filter on): “Conversations 0” never.
    static func shows(_ items: [ProjectItem], selected: ProjectKind?) -> Bool {
        ProjectPagePresentation(items: items, sheets: [], selectedKind: selected).showsKindFilters
    }

    var body: some View {
        let counts = ProjectItems.counts(items)
        FlowLayout(spacing: theme.space2, lineSpacing: theme.space2) {
            chip(nil, "All", counts[nil] ?? 0)
            ForEach(Self.kinds(items, selected: model.projectKindFilter), id: \.self) { kind in
                chip(kind, kind.title, counts[kind] ?? 0)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Filter by kind")
    }

    private func chip(_ kind: ProjectKind?, _ title: String, _ count: Int) -> some View {
        let selected = model.projectKindFilter == kind
        return Button { model.projectKindFilter = selected ? nil : kind } label: {
            MutedChip(text: title, count: count, selected: selected)
        }
        .buttonStyle(.plain)
        .disabled(count == 0 && kind != nil && !selected)
        .opacity(count == 0 && kind != nil ? 0.5 : 1)
        .help(kind == nil ? "Every item" : "Only \(title.lowercased())")
        .accessibilityLabel("\(title), \(count)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Kind ▸ on an item: Automatic (Claude's or the default) or one the writer chooses, stored in `project.md`.
struct ProjectKindMenu: View {
    let model: AppModel
    let folder: String
    let item: ProjectItem

    var body: some View {
        Menu("Kind") {
            Button { model.setProjectItemKind(folder: folder, target: item.target, kind: nil) } label: {
                if item.kindChosen { Text("Automatic") } else { Label("Automatic (\(item.kind.title))", systemImage: "checkmark") }
            }
            Divider()
            ForEach(ProjectKind.allCases, id: \.self) { kind in
                Button { model.setProjectItemKind(folder: folder, target: item.target, kind: kind) } label: {
                    if item.kindChosen && item.kind == kind { Label(kind.title, systemImage: "checkmark") } else { Text(kind.title) }
                }
            }
        }
    }
}

/// All N, then the project's tags by use count. One tag filter at a time.
struct ProjectTagChips: View {
    @Environment(AppModel.self) private var model
    let folder: String
    let items: [ProjectItem]

    var body: some View {
        let counts = ProjectTags.counts(items)
        let people = ProjectPeople.visible(model.project(folder)?.people ?? [])
        let presentation = ProjectPagePresentation(items: items, sheets: [], people: people,
                                                   selectedTag: model.projectTagFilter,
                                                   selectedPerson: model.projectPersonFilter)
        if presentation.showsTagFilters {
            NoteTagFilterChips(counts: counts, total: items.count, selected: model.projectTagFilter, select: { tag in
                model.projectTagFilter = tag
            }, rename: { model.renameProjectTag(folder: folder, tag: $0) }, people: people,
               selectedPerson: model.projectPersonFilter, selectPerson: { model.projectPersonFilter = $0 })
        }
    }
}

/// The one tag-filter row used above project Items and every ordinary note-card list.
/// Callers own the selection so independent lists do not leak filters into one another.
struct NoteTagFilterChips: View {
    @Environment(\.theme) private var theme
    let counts: [ProjectTags.Count]
    let total: Int
    let selected: String?
    let select: (String?) -> Void
    var rename: ((String) -> Void)? = nil
    /// Project Items only: the project's people after the tags. One filter at a time across both.
    var people: [ProjectPerson] = []
    var selectedPerson: String? = nil
    var selectPerson: ((String?) -> Void)? = nil

    var body: some View {
        FlowLayout(spacing: theme.space2, lineSpacing: theme.space2) {
            filterChip(nil, title: "All", count: total)
            ForEach(counts, id: \.tag) { value in
                filterChip(value.tag, title: value.tag, count: value.count)
            }
            ForEach(people, id: \.name) { person in
                personChip(person)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Filter by tag")
    }

    private func personChip(_ person: ProjectPerson) -> some View {
        let active = selectedPerson == person.name
        return Button {
            selectPerson?(active ? nil : person.name)
            if !active { select(nil) }
        } label: {
            HStack(spacing: theme.space1) {
                Image(systemName: "person").imageScale(.small).accessibilityHidden(true)
                Text(verbatim: person.name)
            }
            .modifier(ChipStyle(selected: active))
        }
        .buttonStyle(.plain)
        .help(person.reason.isEmpty ? person.name : person.name + ": " + person.reason)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func filterChip(_ tag: String?, title: String, count: Int) -> some View {
        let active = tag == nil ? selected == nil && selectedPerson == nil : selected?.caseInsensitiveCompare(tag!) == .orderedSame
        return Button {
            select(active ? nil : tag)
            if selectedPerson != nil { selectPerson?(nil) }
        } label: {
            MutedChip(text: title, count: count, selected: active)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let tag, let rename { Button("Rename Tag…") { rename(tag) } }
        }
        .help(tag == nil ? "Every note" : "Only \(title.lowercased())")
        .accessibilityLabel("\(title), \(count)")
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Tags ▸ in a card/row long-press menu: project vocabulary, New Tag and reset.
struct ProjectTagMenu: View {
    let model: AppModel
    let folder: String
    let item: ProjectItem

    var body: some View {
        Menu("Tags") {
            let tags = ProjectTags.counts(model.projectItems(folder)).map(\.tag)
            ForEach(tags, id: \.self) { tag in
                let chosen = item.tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
                Button { model.toggleProjectItemTag(folder: folder, item: item, tag: tag) } label: {
                    if chosen { Label(tag, systemImage: "checkmark") } else { Text(tag) }
                }
                .disabled(!chosen && item.tags.count >= ProjectTags.maxPerItem)
            }
            if !tags.isEmpty { Divider() }
            Button("New Tag…") { model.newProjectItemTag(folder: folder, item: item) }
                .disabled(item.tags.count >= ProjectTags.maxPerItem)
            Button("Reset to Automatic") { model.setProjectItemTags(folder: folder, target: item.target, tags: nil) }
                .disabled(!item.tagsChosen)
        }
    }
}

/// A card's compact tag capsules (plus optional My Doc and first person), wrapped cleanly with
/// `FlowLayout` so narrow columns never clip trailing chips. Clicking filters; each tag can be
/// renamed or removed here.
struct ProjectItemTagChips: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let folder: String
    let item: ProjectItem
    var isMyDoc = false
    var people: [String] = []

    var body: some View {
        if isMyDoc || !item.tags.isEmpty || !people.isEmpty {
            FlowLayout(spacing: theme.space2, lineSpacing: theme.space1) {
                if isMyDoc { MutedChip(text: "My Doc", small: true).fixedSize() }
                ForEach(Array(item.tags.prefix(ProjectTags.maxPerItem)), id: \.self) { tag in
                    Button { model.projectTagFilter = tag } label: { MutedChip(text: tag, small: true) }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .contextMenu {
                            Button("Rename Tag…") { model.renameProjectTag(folder: folder, tag: tag) }
                            Button("Remove from This Item") { model.toggleProjectItemTag(folder: folder, item: item, tag: tag) }
                        }
                        .help("Filter by \(tag)")
                }
                if item.tags.count > ProjectTags.maxPerItem {
                    MutedChip(text: "+\(item.tags.count - ProjectTags.maxPerItem)", small: true).fixedSize()
                }
                ForEach(people.prefix(1), id: \.self) { name in
                    MutedChip(text: name.split(separator: " ").first.map(String.init) ?? name, small: true).fixedSize()
                }
            }
        }
    }
}

/// The project's people under its title: a chip per name (the hover says why they matter); a
/// click filters the list to the items mentioning them, again to clear.
struct ProjectPeopleChips: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let folder: String

    var body: some View {
        let people = ProjectPeople.visible(model.project(folder)?.people ?? [])
        if !people.isEmpty {
            FlowLayout(spacing: theme.space2, lineSpacing: theme.space2) {
                ForEach(people, id: \.name) { person in
                    let selected = model.projectPersonFilter == person.name
                    Button {
                        if model.scope != .project(folder) { model.openProject(folder) }
                        model.projectPersonFilter = selected ? nil : person.name
                    } label: {
                        HStack(spacing: theme.space1) {
                            Image(systemName: "person").imageScale(.small).accessibilityHidden(true)
                            Text(verbatim: person.name)
                        }
                        .modifier(ChipStyle(selected: selected))
                    }
                    .buttonStyle(.plain)
                    .help(person.reason.isEmpty ? person.name : person.name + ": " + person.reason)
                    .accessibilityLabel(person.reason.isEmpty ? person.name : "\(person.name), \(person.reason)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("People")
        }
    }
}

/// `MutedChip`'s look for any label.
struct ChipStyle: ViewModifier {
    @Environment(\.theme) private var theme
    var selected = false

    func body(content: Content) -> some View {
        content
            .lineLimit(1)
            .font(theme.ui(theme.uiSizeSm, selected ? .medium : .regular))
            .foregroundStyle((selected ? theme.textPrimary : theme.textMuted).color)
            .padding(.horizontal, theme.space3)
            .padding(.vertical, theme.space2)
            .background(theme.fieldBg.color, in: Capsule())
            .overlay { if selected { Capsule().strokeBorder(theme.iconFg.color, lineWidth: theme.chipSelectedStroke) } }
    }
}

/// Status ▸ on a project: Idea · Active · On Hold · Done, or None (`Status:` in `project.md`, lowercase).
struct ProjectStatusMenu: View {
    let model: AppModel
    let project: Project

    var body: some View {
        Menu("Status") {
            ForEach(ProjectStatus.allCases, id: \.self) { status in
                Button { model.setProjectStatus(project.folder, status: status) } label: {
                    if project.status == status { Label(status.displayTitle, systemImage: "checkmark") } else { Text(status.displayTitle) }
                }
            }
            Divider()
            Button("None") { model.setProjectStatus(project.folder, status: nil) }
                .disabled(project.status == nil)
        }
    }
}

/// The project's hand-offs (its sidebar row, the overview's “…”): Open in Claude Code (Mac),
/// Export for Claude… (a folder on the Mac, the share sheet on iOS) and Share Project… (a copy
/// for another EC Pad user, `ProjectShareSheet`).
struct ProjectHandoffMenu: View {
    let model: AppModel
    let project: Project

    enum Action: CaseIterable {
        case openInClaudeCode, exportForClaude, share

        var title: String {
            switch self {
            case .openInClaudeCode: "Open in Claude Code"
            case .exportForClaude: "Export for Claude…"
            case .share: "Share Project…"
            }
        }
    }

    /// The items, in order (pure, tested): Open in Claude Code is the Mac's alone.
    static func actions(mac: Bool) -> [Action] {
        mac ? [.openInClaudeCode, .exportForClaude, .share] : [.exportForClaude, .share]
    }

    var body: some View {
        #if os(macOS)
        let mac = true
        #else
        let mac = false
        #endif
        ForEach(Self.actions(mac: mac), id: \.self) { action in
            Button(action.title) { perform(action) }
        }
    }

    private func perform(_ action: Action) {
        switch action {
        case .openInClaudeCode:
            #if os(macOS)
            model.openInClaudeCode(project.folder)
            #endif
        case .exportForClaude:
            #if os(macOS)
            model.chooseExportForClaude(project.folder)
            #else
            model.shareExportForClaude(project.folder)
            #endif
        case .share: model.shareProject(project.folder)
        }
    }
}

/// The project's “…” (the overview's header; the iPhone's list): status, hand-offs, Update.
struct ProjectMoreMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let folder: String

    var body: some View {
        if let project = model.project(folder) {
            Menu {
                Button("Add Files…") { model.chooseFilesForProject(folder) }
                ProjectGranolaFolderMenu(model: model, folder: folder)
                Divider()
                ProjectHandoffMenu(model: model, project: project)
                Button("Print Project…") { model.openProjectPrint(folder) }
                    .accessibilityIdentifier("project-more-print")
                Button("Send AI Doc to Notion…") { model.sendProjectSynthesisToNotion(folder) }
                    .disabled(model.projectSynthesisText(folder) == nil)
                Divider()
                ProjectStatusMenu(model: model, project: project)
                Button("Update AI Doc") { model.updateProjectSynthesis(folder) }
            } label: {
                Image(systemName: "ellipsis")
                    .font(theme.glyph(theme.uiSize, .medium))
                    .foregroundStyle(theme.iconFg.color)
                    .frame(minWidth: theme.space6, minHeight: theme.space6)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Open in Claude Code, Export for Claude, Share Project, Status")
            .accessibilityLabel("Project Actions")
        }
    }
}

#if os(iOS)
/// The system share sheet for one file.
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif
