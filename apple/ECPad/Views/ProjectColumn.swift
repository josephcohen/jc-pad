import SwiftUI

private struct SnapshotBackToNoteKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Offscreen tests can show the return affordance when their host cannot coordinate a note read.
    var snapshotBackToNoteVisible: Bool {
        get { self[SnapshotBackToNoteKey.self] }
        set { self[SnapshotBackToNoteKey.self] = newValue }
    }
}

/// A project in the list column (Mac ~300 pt, iPad, iPhone): its name and “N items · updated …”,
/// the box (ask Claude, paste a link, add a note or meeting: `ProjectBoxView`), on the iPhone the
/// two master-doc cards and the AI Doc's first blocks, Drafts (saved sessions and Claude-ledger notes, when there are any),
/// then the writer's items (notes from any folder, meetings, links, files, voice notes; the folder or host as
/// the second line, the date) and Claude's Suggested notes. A note opens beside the list; a link or
/// file shows in the detail; with nothing chosen the detail is the overview (`ProjectOverview`).
struct ProjectColumn: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.openURL) private var openURL
    @Environment(\.drawsGlass) private var drawsGlass
    @Environment(\.phoneLayout) private var phoneLayout
    let folder: String
    /// After an item is opened (the iPhone pushes the detail).
    var onOpen: () -> Void = {}
    /// Offscreen previews can pin the drop treatment.
    var previewDrop = false
    /// Offscreen previews can pin the box's suggestions open.
    var previewBoxOpen = false
    /// Offscreen previews can bypass unavailable file coordination for AI Doc text.
    var previewMasterDocAI: String?
    @State private var dropTargeted = false
    /// The artifact cards per row (↑/↓ move by a row).
    @State private var gridColumns = 1
    /// The box's area, and a counter that closes its suggestions on a click anywhere else.
    @State private var boxFrame: CGRect = .zero
    @State private var boxDismissals = 0
    @FocusState private var focused: Bool

    /// The column's coordinate space: the box reports its frame in it, taps are tested in it.
    static let space = "projectColumn"
    static let sectionOrder = ["title", "count", "docs", "items", "ask"]

    private var name: String { model.projectName(folder) }

    var body: some View {
        let native = usesNativeList
        let shown = model.projectListedItems(folder, hidesTrashed: native)
        let presentation = ProjectPagePresentation(items: shown, byPath: model.sheetIndex.live)
        let targeted = previewDrop || (dropTargeted && (model.draggedNote.map { model.projectDropOperation($0, onto: folder, keepBoth: true) != nil } ?? true))
        VStack(spacing: 0) {
            if native {
                ProjectPageList(folder: folder, items: shown, presentation: presentation,
                                previewMasterDocAI: previewMasterDocAI, onOpen: onOpen, open: open)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ProjectPageHeader(folder: folder, items: shown.count, onOpen: onOpen)
                        ProjectMasterDocCards(folder: folder, onOpen: onOpen, previewAIText: previewMasterDocAI,
                                              showsAIDoc: presentation.showsAIDoc)
                            .padding(.top, theme.space4)
                        VStack(alignment: .leading, spacing: theme.space3) {
                            ProjectItemsHeader(folder: folder, showsReadAll: presentation.showsReadAll, onOpen: onOpen)
                            ProjectArtifactGrid(folder: folder, items: shown, people: model.projectMentions(folder, items: shown),
                                                open: open, columns: $gridColumns)
                        }
                        .padding(.top, theme.space6)
                        .padding(.bottom, theme.space2)
                    }
                    .padding(.horizontal, theme.space4)
                    .padding(.top, theme.space3)
                    .padding(.bottom, theme.sidebarFooterFade)
                }
                .scrollIndicators(.never)
                .scrollEdgeEffectStyle(.soft, for: .top)
                // Fade scrolled cards cleanly above the project box, matching the sidebar's footer mask.
                .mask {
                    VStack(spacing: 0) {
                        Rectangle()
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: theme.sidebarFooterFade)
                    }
                }
            }
            ProjectBoxView(folder: folder, previewOpen: previewBoxOpen, dismissals: boxDismissals,
                           showsAnswer: false) { boxFrame = $0 }
                .padding(.horizontal, theme.space4)
                .padding(.top, theme.space2)
                .padding(.bottom, theme.space3)
                .background(drawsGlass ? Color.clear : theme.drawerBg.color)
                .zIndex(1)
        }
        .coordinateSpace(name: Self.space)
        // A click anywhere outside the box (text, rows, empty space) closes its suggestions; the
        // rows' own actions still run.
        .simultaneousGesture(SpatialTapGesture(coordinateSpace: .named(Self.space)).onEnded { tap in
            if Self.dismissesBox(tap: tap.location, box: boxFrame) { boxDismissals += 1 }
        })
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow]) { press in step(press.key, shown) }
        .onKeyPress(keys: [.tab, KeyEquivalent("\u{19}")]) { press in
            let back = press.modifiers.contains(.shift) || press.key == KeyEquivalent("\u{19}")
            model.focusColumn(back ? .sidebar : AppModel.nextColumn(after: .list, hasNote: model.openSheet != nil))
            return .handled
        }
        .onChange(of: model.listFocusRequest) { focused = true }
        .font(theme.ui(theme.uiSize))
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .background(drawsGlass ? Color.clear : theme.drawerBg.color)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Project \(name)")
        .contentShape(Rectangle())
        .projectDropTarget(model, folder: folder, target: .itemsArea, targeted: $dropTargeted)
        .overlay {
            if targeted { ProjectDropOverlay(name: name) }
        }
    }

    /// iPhone and iPad: one `List`, so the cards swipe like every note list; offscreen phone
    /// snapshots on the Mac draw it too. The Mac: a scroll view with the artifact grid.
    private var usesNativeList: Bool {
        #if os(iOS)
        true
        #else
        phoneLayout
        #endif
    }

    /// The Items a page lists (`ProjectItems.listed`).
    static func listedItems(_ items: [ProjectItem], hidesTrashed: Bool, myDocPath: String? = nil,
                            aiDocPath: String? = nil, claudeWritten: (String) -> Bool) -> [ProjectItem] {
        ProjectItems.listed(items, hidesTrashed: hidesTrashed, myDocPath: myDocPath, aiDocPath: aiDocPath,
                            claudeWritten: claudeWritten)
    }

    /// A tap closes the box's suggestions when it lands outside the box.
    static func dismissesBox(tap: CGPoint, box: CGRect) -> Bool { !box.contains(tap) }

    /// "3 items · updated 2 hours ago" (no "updated" part while nothing is known).
    static func countLine(items: Int, updated: Date?, now: Date) -> String {
        let count = "\(items) \(items == 1 ? "item" : "items")"
        guard let updated else { return count }
        let relative = RelativeDateTimeFormatter()
        relative.unitsStyle = .full
        relative.dateTimeStyle = .named
        return count + " · updated " + relative.localizedString(for: min(updated, now), relativeTo: now)
    }

    static func symbol(_ type: ProjectItem.ItemType) -> String {
        switch type {
        case .note: "doc.text"
        case .meeting: "waveform"
        case .claudeCode: "terminal"
        case .link: "link"
        case .file: "doc"
        case .voice: "mic"
        case .passage: "book"
        case .synthesis: "doc.richtext"
        case .debate: "bubble.left.and.bubble.right"
        }
    }

    /// A note opens beside the list; a link opens in the browser and shows its card; a file shows in the detail.
    private func open(_ item: ProjectItem) {
        model.openProjectItem(item)
        if item.type == .link, let url = URL(string: item.target) { openURL(url) }
        onOpen()
    }

    /// ↑/↓/←/→ across the cards (a row of `gridColumns`).
    private func step(_ key: KeyEquivalent, _ items: [ProjectItem]) -> KeyPress.Result {
        guard let next = ProjectArtifact.step(from: items.firstIndex(where: model.isProjectItemSelected), key: key,
                                              columns: gridColumns, count: items.count) else { return .ignored }
        model.openProjectItem(items[next])
        return .handled
    }
}

/// The project's name with its “+” and “…”, then “N items · updated …”.
private struct ProjectPageHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let folder: String
    let items: Int
    var onOpen: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space2) {
            HStack(alignment: .center, spacing: theme.space2) {
                Text(verbatim: model.projectName(folder))
                    .font(theme.ui(theme.aiWindowTitleSize, .semibold))
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: theme.space2)
                ProjectAddButton(folder: folder, onOpen: onOpen)
                ProjectMoreMenu(folder: folder)
            }
            Text(verbatim: ProjectColumn.countLine(items: items, updated: model.projectUpdated(folder), now: Date()))
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
            if model.project(folder)?.granolaFolder?.enabled == true {
                ProjectGranolaFolderStatus(folder: folder)
            }
        }
        .padding(.horizontal, theme.space2)
    }
}

/// “Items”, the order they are listed in (`ProjectSortMenu`) and a right-aligned Read All (from two notes).
private struct ProjectItemsHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let folder: String
    let showsReadAll: Bool
    var onOpen: () -> Void = {}

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: theme.space3) {
            ProjectSectionTitle("Items")
            ProjectSortMenu(folder: folder)
            Spacer()
            if showsReadAll {
                Button {
                    model.openProjectReadAll(folder)
                    onOpen()
                } label: {
                    Text("Read All").touchTarget()
                }
                .buttonStyle(.plain)
                .font(theme.ui(theme.uiSizeSm, .medium))
                .accessibilityLabel("Read All Project Notes")
            }
        }
        .padding(.horizontal, theme.space2)
    }
}

/// The order a project's items are listed in, as a quiet menu beside “Items”: Date Added (the
/// default: an item stays where it is however often it changes), Date Edited, Title.
struct ProjectSortMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let folder: String

    var body: some View {
        let current = model.projectSort(folder)
        Menu {
            ForEach(ProjectItemSort.allCases, id: \.self) { sort in
                Button { model.setProjectSort(folder, sort) } label: {
                    if sort == current { Label(sort.title, systemImage: "checkmark") } else { Text(sort.title) }
                }
            }
        } label: {
            HStack(spacing: theme.space1) {
                Text(verbatim: current.title)
                Image(systemName: "chevron.down")
                    .font(theme.glyph(theme.chipSize, .semibold))
            }
            .font(theme.ui(theme.uiSizeSm))
            .foregroundStyle(theme.textMuted.color)
            .contentShape(Rectangle())
            .touchTarget()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Sort Items")
        .accessibilityLabel("Sort Items")
        .accessibilityValue(current.title)
    }
}

/// The page on iPhone and iPad as one `List`: the header, Docs and the Items header as plain rows,
/// then a row per item (`ProjectArtifactRow`, the note lists' swipes), the drop zone under few.
private struct ProjectPageList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let folder: String
    let items: [ProjectItem]
    let presentation: ProjectPagePresentation
    let previewMasterDocAI: String?
    let onOpen: () -> Void
    let open: (ProjectItem) -> Void

    var body: some View {
        let mentions = model.projectMentions(folder, items: items)
        List {
            ProjectPageHeader(folder: folder, items: items.count, onOpen: onOpen)
                .modifier(ProjectPageRow(top: theme.space3, bottom: 0))
            ProjectMasterDocCards(folder: folder, onOpen: onOpen, previewAIText: previewMasterDocAI,
                                  showsAIDoc: presentation.showsAIDoc)
                .modifier(ProjectPageRow(top: theme.space4, bottom: 0))
            ProjectItemsHeader(folder: folder, showsReadAll: presentation.showsReadAll, onOpen: onOpen)
                .modifier(ProjectPageRow(top: theme.space6, bottom: theme.space1))
            ForEach(items) { item in
                ProjectArtifactRow(item: item, folder: folder, people: mentions[item.target] ?? []) { open(item) }
            }
            if items.count < ProjectArtifactGrid.dropZoneBelow {
                ProjectDropZone(folder: folder)
                    .modifier(ProjectPageRow(top: theme.phoneNoteCardInsetY, bottom: theme.space6))
            }
        }
        .modifier(PhoneCardListStyle())
        .scrollContentBackground(.hidden)
        .scrollIndicators(.never)
        .scrollEdgeEffectStyle(.soft, for: .top)
    }
}

/// A plain row of the project page's `List` on the page gutter: no fill, no separator.
private struct ProjectPageRow: ViewModifier {
    @Environment(\.theme) private var theme
    let top: CGFloat
    let bottom: CGFloat

    func body(content: Content) -> some View {
        content
            .listRowInsets(EdgeInsets(top: top, leading: theme.pageGutter, bottom: bottom, trailing: theme.pageGutter))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

/// A project's items drag like notes (a note row carries where it was dragged from, so dropping
/// it on another project moves it there).
struct ProjectItemDrag: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let item: ProjectItem
    let folder: String

    func body(content: Content) -> some View {
        if item.isNote && item.state == .live {
            let drag = NoteDragItem(path: item.target, title: item.title, project: folder)
            content.onDrag { drag.itemProvider() } preview: { NoteDragPreview(model: model, theme: theme, item: drag) }
        } else {
            content
        }
    }
}

/// The detail with a project selected and nothing in it chosen: its name, count and description,
/// the two master-doc cards, the AI Doc's first blocks and the box's answer (asked from the list column's box).
struct ProjectOverview: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let folder: String
    /// Offscreen previews can pin the drop treatment.
    var previewDrop = false
    /// Offscreen previews can bypass unavailable file coordination for AI Doc text.
    var previewMasterDocAI: String?
    @State private var dropTargeted = false

    private var name: String { model.project(folder)?.name ?? (folder as NSString).lastPathComponent }

    var body: some View {
        let project = model.project(folder)
        let items = model.projectListedItems(folder, hidesTrashed: false)
        let presentation = ProjectPagePresentation(items: items, byPath: model.sheetIndex.live)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                BackToNoteButton()
                HStack(alignment: .firstTextBaseline, spacing: theme.space3) {
                    Text(verbatim: model.projectName(folder))
                        .font(theme.ui(theme.aiWindowTitleSize, .semibold))
                        .accessibilityAddTraits(.isHeader)
                    if let status = project?.status { MutedChip(text: status.displayTitle, small: true).fixedSize() }
                    Spacer()
                    ProjectMoreMenu(folder: folder)
                }
                Text(verbatim: ProjectColumn.countLine(items: presentation.itemCount, updated: model.projectUpdated(folder), now: Date()))
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                    .padding(.top, theme.space3)
                if project?.granolaFolder?.enabled == true {
                    ProjectGranolaFolderStatus(folder: folder)
                        .padding(.top, theme.space2)
                }
                if let status = model.projectFileStatus[folder] {
                    Text(verbatim: status)
                        .font(theme.ui(theme.uiSizeSm))
                        .foregroundStyle(theme.textMuted.color)
                        .lineLimit(1)
                        .padding(.top, theme.space2)
                }
                if let about = project?.description, !about.isEmpty {
                    Text(verbatim: about)
                        .foregroundStyle(theme.textPrimary.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, theme.space4)
                }
                ProjectMasterDocCards(folder: folder, previewAIText: previewMasterDocAI,
                                      showsAIDoc: presentation.showsAIDoc, insetsHeader: false)
                    .padding(.top, theme.space5)
                ProjectAnswerView(folder: folder)
                    .padding(.top, theme.space5)
            }
            .frame(maxWidth: theme.insightsMeasure, alignment: .leading)
            .padding(.horizontal, theme.space6)
            .padding(.top, topInset)
            .padding(.bottom, theme.space8)
            .frame(maxWidth: .infinity)
        }
        .font(theme.ui(theme.uiSize))
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .background(theme.mainBg.color)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Project Overview")
        .contentShape(Rectangle())
        .projectDropTarget(model, folder: folder, target: .itemsArea, targeted: $dropTargeted)
        .overlay {
            if previewDrop || dropTargeted { ProjectDropOverlay(name: name) }
        }
    }

    private var topInset: CGFloat {
        #if os(macOS)
        theme.titleBarHeight + theme.space6
        #else
        theme.space5
        #endif
    }
}

/// The quiet page escape used by both full-page destinations. It is absent when no note is open.
struct BackToNoteButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.snapshotBackToNoteVisible) private var snapshotBackToNoteVisible

    @ViewBuilder
    var body: some View {
        if model.canBackToNote || snapshotBackToNoteVisible {
            Button("‹ Back to Note") { model.backToNote() }
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
                .buttonStyle(.plain)
                .padding(.bottom, theme.space5)
                .accessibilityLabel("Back to Note")
        }
    }
}

/// A one-click picker of the library's notes outside the project (the box's Browse notes…);
/// the one picked is linked from the project note's Material list.
struct NotePicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    var folder: String?
    var title = "Add Note"
    var includesListed = false
    var onSelected: ((String) -> Void)?
    var onPicked: () -> Void = {}
    @State private var query = ""
    @State private var highlighted = 0

    /// Notes the project does not list yet (`listed`; trashed ones never: the snapshot's notes
    /// never are) whose title or path holds `query`, newest first, at most 200.
    static func candidates(_ sheets: [SheetMeta], listed: Set<String>, query: String) -> [SheetMeta] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return Array(sheets.lazy.filter { sheet in
            !sheet.isTrashed && !listed.contains(sheet.path)
                && (q.isEmpty || sheet.title.localizedCaseInsensitiveContains(q) || sheet.path.localizedCaseInsensitiveContains(q))
        }.prefix(200))
    }

    var body: some View {
        let folder = folder ?? model.showsProject ?? ""
        let listed = includesListed ? Set<String>() : Set(model.project(folder)?.entries.map(\.target) ?? [])
        let items = Self.candidates(model.snapshot.sheets, listed: listed, query: query)
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: title)
                .font(theme.ui(theme.uiSizeTitle, .medium))
                .foregroundStyle(theme.textPrimary.color)
                .padding(theme.space5)
            TextField("Filter notes", text: $query)
                .textFieldStyle(.roundedBorder)
                .font(theme.ui(theme.uiSize))
                .padding(.horizontal, theme.space5)
                .padding(.bottom, theme.space3)
                .onChange(of: query) { highlighted = 0 }
                .onSubmit { pick(items, highlighted) }
                .onKeyPress(.downArrow) { highlighted = min(highlighted + 1, max(items.count - 1, 0)); return .handled }
                .onKeyPress(.upArrow) { highlighted = max(highlighted - 1, 0); return .handled }
                .accessibilityLabel("Filter notes")
            if items.isEmpty {
                Text(query.isEmpty ? "Every note is in this project already." : "No notes match.")
                    .font(theme.ui(theme.uiSize))
                    .foregroundStyle(theme.textMuted.color)
                    .padding(.horizontal, theme.space5)
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { i, sheet in
                                row(sheet, highlighted: i == highlighted)
                                    .id(i)
                                    .onHover { if $0 { highlighted = i } }
                                    .onTapGesture { pick(items, i) }
                            }
                        }
                        .padding(.horizontal, theme.drawerInset)
                    }
                    .onChange(of: highlighted) { proxy.scrollTo(highlighted) }
                }
            }
            #if os(iOS)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(theme.space5)
            #endif
        }
        .background(theme.mainBg.color)
        .frame(width: theme.searchWidth, height: theme.searchHeight)
    }

    private func row(_ sheet: SheetMeta, highlighted: Bool) -> some View {
        HStack(spacing: theme.space4) {
            Text(verbatim: sheet.title.isEmpty ? "Untitled" : sheet.title).lineLimit(1)
            Spacer(minLength: theme.space4)
            Text(verbatim: GroupID.displayPath(sheet.group) ?? "")
                .foregroundStyle(theme.textMuted.color)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(theme.ui(theme.uiSize))
        .foregroundStyle(theme.textPrimary.color)
        .padding(.horizontal, theme.drawerRowPadX)
        .frame(height: theme.drawerRowHeight)
        .background {
            if highlighted { RoundedRectangle(cornerRadius: theme.drawerRowRadius).fill(theme.rowHighlight.color) }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(highlighted ? [.isButton, .isSelected] : .isButton)
    }

    private func pick(_ items: [SheetMeta], _ index: Int) {
        guard items.indices.contains(index), let folder = folder ?? model.showsProject else { return }
        if let onSelected { onSelected(items[index].path) }
        else { model.pickNoteForProject(folder: folder, notePath: items[index].path) }
        onPicked()
        dismiss()
    }
}

/// The small “+” in the project title row: the five ways to add an item (`Item`).
struct ProjectAddButton: View {
    /// The menu's rows, top to bottom. Linking a Granola folder is a setting of the project,
    /// not an item: it is in “…” (`ProjectGranolaFolderMenu`).
    enum Item: CaseIterable {
        case newNote, voiceMemo, granolaMeeting, link, files

        var title: String {
            switch self {
            case .newNote: "New Note"
            // The Mac opens the sheet (Record is the next click); the iPhone and iPad record at once.
            case .voiceMemo: AppModel.projectVoiceMemoStartsAtOnce ? "Record Voice Memo" : "Record Voice Memo…"
            case .granolaMeeting: "Add Granola Meeting…"
            case .link: "Add Link…"
            case .files: "Add Files…"
            }
        }

        var symbol: String {
            switch self {
            case .newNote: "square.and.pencil"
            case .voiceMemo: "mic"
            case .granolaMeeting: "waveform"
            case .link: "link"
            case .files: "doc.badge.plus"
            }
        }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let folder: String
    var onOpen: () -> Void = {}

    private func add(_ item: Item) {
        switch item {
        case .newNote: model.newProjectNote(folder); onOpen()
        case .voiceMemo: model.recordProjectVoiceMemo(folder)
        case .granolaMeeting:
            model.granolaPickerTarget = .project(folder)
            model.showGranolaPicker = true
        case .link: model.promptForProjectLink(folder: folder)
        case .files: model.requestAddFiles(toProject: folder)
        }
    }

    var body: some View {
        Menu {
            ForEach(Item.allCases, id: \.self) { item in
                Button { add(item) } label: { Label(item.title, systemImage: item.symbol) }
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: theme.floatingIconSize - 1, weight: .medium))
                .foregroundStyle(theme.textPrimary.color)
                .frame(width: theme.titleIconSize, height: theme.titleIconSize)
                .ecGlass(.control, in: Circle())
                .contentShape(Circle())
                .touchTarget()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(!model.isUsable)
        .help("Add to this project")
        .accessibilityLabel("Add to This Project")
    }
}
