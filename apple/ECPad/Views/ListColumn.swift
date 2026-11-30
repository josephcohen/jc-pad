import SwiftUI

private struct PhoneLayoutKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// The iPhone's stack (set by `PhoneShell`; offscreen snapshots set it to draw the phone's rows):
    /// two-line note rows, the date in the second line, the list's name in the navigation bar.
    var phoneLayout: Bool {
        get { self[PhoneLayoutKey.self] }
        set { self[PhoneLayoutKey.self] = newValue }
    }
}

/// The middle column: the notes of the sidebar's selection (All Notes, a folder, a
/// theme), or a project (`ProjectColumn`: its header, box, summary, Drafts, items).
struct ListColumn: View {
    @Environment(AppModel.self) private var model
    /// After a note or item is opened (the iPhone pushes the detail).
    var onOpen: () -> Void = {}

    var body: some View {
        Group {
            switch model.listContent {
            case .home:
                PhoneHomeView(compactCapture: true)
            case .project(let folder):
                ProjectColumn(folder: folder, onOpen: onOpen)
            case .notes:
                NotesListView(onOpen: onOpen)
            }
        }
        #if os(iOS)
        .modifier(IPadListPanelSwipeGesture())
        #endif
    }
}

#if os(iOS)
private struct IPadListPanelSwipeGesture: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    func body(content: Content) -> some View {
        content.simultaneousGesture(
            DragGesture(minimumDistance: 20).onEnded { value in
                guard sizeClass == .regular, value.translation.width <= -60,
                      abs(value.translation.width) > abs(value.translation.height) * 1.5 else { return }
                model.setDrawer(open: false)
            }, including: .gesture
        )
    }
}
#endif

/// A scope's notes as cards (`NoteCard`, the project Items card): a sticky name and count, the tag
/// chips (“All 5 · Raw thoughts 4 · …”, from two distinct tags), Pinned, then Apple Notes' date
/// sections (Today, Yesterday, Previous 7 Days, …) without the pinned notes, then “Written by
/// Claude” (collapsed); every note once (`NoteList`, `AppModel.noteCards`). Mac and iPad: a lazy
/// stack; iPhone: a `List` (swipes) with the name in the navigation bar. ↑/↓ open the next note,
/// Return or Tab goes to the note, Shift-Tab back to the sidebar; ⌥-click opens beside.
struct NotesListView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.phoneLayout) private var phoneLayout
    var onOpen: () -> Void = {}
    @FocusState private var focused: Bool
    @State private var keyboardSelection: String?
    @State private var tag: String?

    var body: some View {
        #if DEBUG
        let _ = RenderCounter.drawerBody()
        #endif
        let lists = model.noteCards(tag: tag)
        let order = lists.cards.paths + (model.claudeSectionOpen ? lists.claude.paths : [])
        let selected = selectedPath
        // A folder's PDFs and books, and All's files (no folder, and every project's), are among
        // the cards by date (`AppModel.listedFiles`, 2026-11-18); never while a tag filters the notes.
        let hasFiles = tag == nil && !model.listedFiles.isEmpty
        Group {
            if usesNativeList {
                NotesCardTable(cards: lists.cards, claude: lists.claude, hasFiles: hasFiles, tag: $tag,
                               selectedPath: selected, open: open)
            } else {
                NotesCardStack(cards: lists.cards, claude: lists.claude, hasFiles: hasFiles, tag: $tag, selectedPath: selected,
                               keyboardPath: focused ? keyboardSelection : nil, open: open)
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.upArrow) { step(-1, order) }
        .onKeyPress(.downArrow) { step(1, order) }
        .onKeyPress(.return) { model.focusColumn(.note); return .handled }
        .onKeyPress(keys: [.tab, KeyEquivalent("\u{19}")]) { press in
            let back = press.modifiers.contains(.shift) || press.key == KeyEquivalent("\u{19}")
            model.focusColumn(back ? .sidebar : AppModel.nextColumn(after: .list, hasNote: model.openSheet != nil))
            return .handled
        }
        .onChange(of: model.listFocusRequest) { focused = true }
        .onChange(of: model.scope) { tag = nil }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.scopeTitle)
    }

    private var usesNativeList: Bool {
        #if os(iOS)
        true
        #else
        phoneLayout
        #endif
    }

    static func emptyHint(_ scope: NoteScope) -> String {
        switch scope {
        case .folder: "No notes here. Drag one onto this folder in the sidebar, or start one with New Note."
        case .aiFolder: "No notes in this theme yet."
        default:
            #if os(macOS)
            "No notes yet. ⌘N starts one."
            #else
            "No notes yet. Tap the compose button to start one."
            #endif
        }
    }

    private func open(_ item: NoteCardItem) {
        keyboardSelection = item.path
        let beside = ContextActions.optionHeld
        model.openFromDrawer(item.path, beside: beside)
        if !beside { onOpen() }
    }

    private var selectedPath: String? { model.listSelectedPath }

    private func step(_ delta: Int, _ order: [String]) -> KeyPress.Result {
        guard !order.isEmpty else { return .ignored }
        let current = keyboardSelection ?? model.selectedSheet
        let index = current.flatMap { order.firstIndex(of: $0) } ?? (delta > 0 ? -1 : order.count)
        let next = order[min(max(index + delta, 0), order.count - 1)]
        keyboardSelection = next
        model.openFromDrawer(next)
        return .handled
    }
}

extension AppModel {
    /// The card a list column draws selected: the open note, unless a page, a project or a
    /// project's preview holds the detail (the note list and, on the Mac and iPad, Home).
    var listSelectedPath: String? {
        guard !showsPage, showsProject == nil, projectPreview == nil else { return nil }
        return selectedSheet
    }
}

/// Mac: cards in a lazy stack under the sticky name and count. iPhone and iPad use the native
/// list below so the shared rows expose their swipe actions.
private struct NotesCardStack: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.drawsGlass) private var drawsGlass
    let cards: NoteCardList
    let claude: NoteCardList
    let hasFiles: Bool
    @Binding var tag: String?
    let selectedPath: String?
    let keyboardPath: String?
    let open: (NoteCardItem) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: theme.space3, pinnedViews: [.sectionHeaders]) {
                Section {
                    if FolderFilter.isAllNotes(model.scope) {
                        NotInProjectBar().padding(.bottom, theme.space1)
                    }
                    if cards.showsFilter {
                        NoteTagFilterChips(counts: cards.tagCounts, total: cards.total, selected: tag) { tag = $0 }
                            .padding(.bottom, theme.space1)
                    }
                    if cards.total == 0 && claude.total == 0 && !hasFiles { NotesEmptyHint() }
                    NoteCardSections(cards: cards, selectedPath: selectedPath, keyboardPath: keyboardPath, open: open)
                    if claude.total > 0 {
                        ClaudeNotesHeader(count: claude.total)
                        if model.claudeSectionOpen {
                            NoteCardSections(cards: claude, selectedPath: selectedPath, keyboardPath: keyboardPath, open: open)
                        }
                    }
                } header: {
                    NotesScopeHeader()
                }
            }
            .padding(.horizontal, theme.pageGutter)
            .padding(.bottom, theme.space5)
        }
        .scrollIndicators(.never)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(drawsGlass ? Color.clear : theme.drawerBg.color)
    }
}

/// iPhone: the same cards in a plain `List` (rows only, no sections or dividers), so each keeps its swipes.
private struct NotesCardTable: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let cards: NoteCardList
    let claude: NoteCardList
    let hasFiles: Bool
    @Binding var tag: String?
    let selectedPath: String?
    let open: (NoteCardItem) -> Void

    var body: some View {
        List {
            if FolderFilter.isAllNotes(model.scope) {
                NotInProjectBar()
                    .listRowInsets(EdgeInsets(top: theme.space3, leading: theme.pageGutter,
                                              bottom: theme.space1, trailing: theme.pageGutter))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            if cards.showsFilter {
                NoteTagFilterChips(counts: cards.tagCounts, total: cards.total, selected: tag) { tag = $0 }
                    .listRowInsets(EdgeInsets(top: theme.space3, leading: theme.pageGutter,
                                              bottom: theme.space1, trailing: theme.pageGutter))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            if cards.total == 0 && claude.total == 0 && !hasFiles {
                NotesEmptyHint()
                    .listRowInsets(EdgeInsets(top: theme.space3, leading: theme.pageGutter, bottom: 0, trailing: theme.pageGutter))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            NoteCardSections(cards: cards, selectedPath: selectedPath, open: open)
            if claude.total > 0 {
                ClaudeNotesHeader(count: claude.total)
                    .listRowInsets(EdgeInsets(top: theme.space3, leading: theme.pageGutter, bottom: theme.space1, trailing: theme.pageGutter))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                if model.claudeSectionOpen { NoteCardSections(cards: claude, selectedPath: selectedPath, open: open) }
            }
        }
        .modifier(PhoneCardListStyle())
        .scrollContentBackground(.hidden)
        .scrollIndicators(.never)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(theme.drawerBg.color)
    }
}

/// All's “Not in a project” filter (2026-11-13): one labeled chip with its count (no count while
/// it filters: the header says it); shown only when it would narrow the list (`showsNotInProjectFilter`) or a Sort with
/// Claude run is shown. While it filters: “Sort with Claude”, then the run's line under it.
/// All Notes' filter row: the folder filter (`FolderFilterMenu`, 2026-11-20), then “Not in a
/// project” while no folder is chosen and it would narrow All, and Sort with Claude.
struct NotInProjectBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space2) {
            filterRow
            if let run = model.sortRun { SortRunLine(run: run) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Each control its own element: a List row otherwise lends the whole row the folder
        // menu's name, and a tap on the row's middle opened nothing (2026-11-20).
        .accessibilityElement(children: .contain)
    }

    private var filterRow: some View {
        let on = model.notInProjectActive
        let count = model.notInProjectSheets.count
        return HStack(spacing: theme.space3) {
            FolderFilterMenu(model: model)
            if model.scope == .all && model.showsNotInProjectFilter {
                // While it filters, the header above already says “Not in a project · N notes”: the chip,
                // now the off switch, drops its count (VoiceOver keeps it, 2026-11-14).
                Button { model.setNotInProjectOnly(!on) } label: {
                    MutedChip(text: NotInProject.title, count: on ? nil : count, selected: on)
                }
                .buttonStyle(.plain)
                .help(on ? "Show every note" : "Show only the notes no project lists")
                .accessibilityLabel("\(NotInProject.title), \(count)")
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("not-in-project-filter")
            }
            Spacer(minLength: 0)
            if model.canSortWithClaude {
                Button { model.sortWithClaude() } label: {
                    Label("Sort with Claude", systemImage: "sparkles")
                        .labelStyle(.titleAndIcon)
                        .font(theme.ui(theme.uiSizeSm, .medium))
                        .foregroundStyle(theme.textPrimary.color)
                        .padding(.horizontal, theme.space3)
                        .padding(.vertical, theme.space2)   // the chip's height beside it
                        .background(theme.fieldBg.color, in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Claude files each note it is sure about into its project, and moves one with no folder into the folder it is sure about; Undo takes them back")
                .accessibilityIdentifier("sort-with-claude")
            }
        }
    }
}

/// Sort with Claude's line, in the list's muted status style: “Sorting with Claude · 3 of 12 ·
/// Stop” while it runs; “Filed 5 notes · Undo · Done” after.
private struct SortRunLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let run: SortRun

    var body: some View {
        HStack(spacing: theme.space2) {
            if !run.finished { ProgressView().controlSize(.mini).tint(theme.textMuted.color) }
            Text(verbatim: run.status).lineLimit(1)
            if !run.finished {
                separator
                action("Stop") { model.stopSorting() }
            } else {
                if !run.filed.isEmpty {
                    separator
                    action("Undo") { model.undoSortRun() }
                        .help("Takes every note this run filed off its project and moves every note it moved back")
                }
                separator
                action("Done") { model.dismissSortRun() }
            }
        }
        .font(theme.ui(theme.uiSizeSm))
        .foregroundStyle(theme.textMuted.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sort-run-status")
    }

    private var separator: some View { Text(verbatim: "·").accessibilityHidden(true) }

    private func action(_ title: String, _ perform: @escaping () -> Void) -> some View {
        Button(title, action: perform)
            .buttonStyle(.plain)
            .fontWeight(.medium)
            .foregroundStyle(theme.textPrimary.color)
    }
}

/// The scope's name and its count, sticky while the cards scroll (Mac and iPad).
private struct NotesScopeHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.drawsGlass) private var drawsGlass

    var body: some View {
        HStack(spacing: theme.space3) {
            // The column's title, the size and weight of a project's (17.5 semibold), a level above
            // its day headers (13 semibold), not beside them (2026-11-14).
            Text(verbatim: model.scopeTitle)
                .font(theme.ui(theme.aiWindowTitleSize, .semibold))
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            let count = model.scopedSheets.count
            Text(verbatim: "\(count) \(count == 1 ? "note" : "notes")")
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
        }
        .padding(.top, theme.space3)
        .padding(.bottom, theme.space2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if drawsGlass {
                #if os(macOS)
                SidebarMaterial().padding(.horizontal, -theme.pageGutter)
                #else
                Rectangle().fill(.ultraThinMaterial).padding(.horizontal, -theme.pageGutter)
                #endif
            } else {
                theme.drawerBg.color.padding(.horizontal, -theme.pageGutter)
            }
        }
    }
}

/// A file among a list's notes (`ListedFile`, 2026-11-18): a book's card, or the file's: its glyph,
/// name, kind (“PDF · 3 pages”, “Picture”, “Text”), date and, for a project's file, the project
/// where a note shows its folder; a PDF's first page beside it. It opens in the detail as its
/// project or folder shows it (PDFKit; the pen on iPhone and iPad). Not a note: not counted,
/// searched or read by Library AI.
struct ListedFileRow: View {
    let file: ListedFile

    var body: some View {
        Group {
            if file.kind == .book { FolderBookCard(file: file.file) } else { ListedFileCard(file: file) }
        }
        .modifier(NoteCardListRow())
    }
}

struct ListedFileCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.phoneLayout) private var phoneLayout
    @Environment(\.besideAvailable) private var besideAvailable
    let file: ListedFile
    @State private var hovering = false
    @State private var pdf: PDFThumbnails.Entry?

    /// The card's kind line: “PDF · 3 pages” once the page count is read, else the kind.
    static func preview(_ file: ListedFile, pdfPages: Int?) -> String {
        guard file.file.contentAvailable else { return "In iCloud" }
        guard file.kind == .pdf, let pdfPages else { return file.kind.label }
        return "PDF · \(pdfPages) \(pdfPages == 1 ? "page" : "pages")"
    }

    /// What VoiceOver reads: “PDF: Price list, PDF · 3 pages, 2:14 PM, Olto”.
    static func label(_ file: ListedFile, preview: String, meta: String, project: String?) -> String {
        ([file.kind.label + ": " + file.title, preview, meta] + (project.map { [$0] } ?? [])).joined(separator: ", ")
    }

    var body: some View {
        let preview = Self.preview(file, pdfPages: pdf?.pages)
        let meta = NoteDates.card(file.date, underDayHeader: true)
        let project = file.project.map { model.projectName($0) }
        let selected = model.isListedFileShown(file)
        Button { model.openListedFile(file) } label: {
            NoteCard(glyph: ProjectColumn.symbol(.file), title: file.title, preview: preview, meta: meta,
                     selected: selected, hovering: hovering,
                     titleSize: phoneLayout ? theme.phoneNoteTitleSize : nil, titleWeight: phoneLayout ? .bold : .semibold,
                     thumbnailSide: .trailing) {
                FolderPDFThumbnail(image: pdf?.image)
            } capsules: {
                if let project { MutedChip(text: project, small: true).fixedSize() }
            }
        }
        .buttonStyle(.plain)
        .help(file.file.name)
        .onHover { hovering = $0 }
        .task(id: "\(file.path)|\(file.file.modified?.timeIntervalSinceReferenceDate ?? 0)") {
            guard file.kind == .pdf, file.file.contentAvailable, let url = model.libraryFileURL(file.path) else { return }
            let loaded = await PDFThumbnails.entry(url, modified: file.file.modified, height: theme.artifactThumbHeight)
            guard !Task.isCancelled else { return }
            pdf = loaded
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.label(file, preview: preview, meta: meta, project: project))
        .accessibilityAddTraits(DrawerAccessibility.traits(selected: selected))
        .accessibilityAction { model.openListedFile(file) }
        .contextMenu {
            if besideAvailable && file.kind == .pdf { Button("Open Beside") { model.openBesidePDF(model.listedFileItem(file)) } }
            Button("Send to Notion…") { model.sendProjectFileToNotion(model.listedFileItem(file)) }
            Divider()
            Button("Delete", role: .destructive, action: delete)
        }
        .accessibilityActions {
            Button("Send to Notion…") { model.sendProjectFileToNotion(model.listedFileItem(file)) }
            Button("Delete", role: .destructive, action: delete)
        }
    }

    /// To the Trash with Undo: a project's file as its project deletes it, any other as a folder's PDF.
    private func delete() {
        if let folder = file.project { model.trashProjectFile(folder: folder, target: file.path) }
        else { model.trashFolderPDF(file.path) }
    }
}

private struct FolderPDFThumbnail: View {
    @Environment(\.theme) private var theme
    let image: CGImage?

    var body: some View {
        if let image {
            Image(decorative: image, scale: 2)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(height: theme.artifactThumbHeight)
                .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(theme.mdHr.color, lineWidth: theme.artifactBorderWidth) }
        }
    }
}

/// “Written by Claude (N)”, collapsed until tapped, in the day headers' style (one list, one
/// header style); its cards drop a trailing “[AI]” (display only).
private struct ClaudeNotesHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let count: Int

    var body: some View {
        let open = model.claudeSectionOpen
        Button { model.claudeSectionOpen.toggle() } label: {
            HStack(spacing: theme.space2) {
                Text(verbatim: "\(NoteList.claudeTitle) (\(count))")
                    .font(NoteDateSectionHeader.font(theme))
                    .foregroundStyle(NoteDateSectionHeader.color(theme).color)
                Image(systemName: "chevron.right")
                    .font(theme.glyph(theme.uiSizeSm - 1, .semibold))
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .foregroundStyle(theme.textMuted.color)
                Spacer(minLength: 0)
            }
            .textCase(nil)
            .padding(.top, theme.drawerSectionGap - theme.space3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(NoteList.claudeTitle)
        .accessibilityValue("\(count) notes, " + DrawerAccessibility.value(disclosure: open))
        .accessibilityAddTraits(.isHeader)
    }
}

/// What an empty scope says.
private struct NotesEmptyHint: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        Text(NotesListView.emptyHint(model.scope))
            .font(theme.ui(theme.uiSizeSm))
            .foregroundStyle(theme.textMuted.color)
            .padding(.top, theme.space3)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Card rows keep the native List/Button interaction while their own rounded surface supplies the
/// visual grouping; the same style also supports safe, offscreen phone-layout snapshots on Mac.
struct PhoneCardListStyle: ViewModifier {
    func body(content: Content) -> some View { content.listStyle(.plain) }
}

/// A note row's menu (hover “…”, right-click, long press): Pin, Rename, Duplicate, Add to
/// Project ▸, Move to Folder ▸, Trash; a trashed note's: Restore and Empty Trash.
struct NoteRowMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.besideAvailable) private var besideAvailable
    let sheet: SheetMeta

    var body: some View {
        if sheet.isTrashed {
            Button("Restore") { model.restore(sheet) }
            Divider()
            Button("Empty Trash…", role: .destructive) { model.confirmEmptyTrash = true }
        } else {
            NoteActionsMenu(model: model, sheet: sheet, rowExtras: true, beside: besideAvailable)
        }
    }
}

#if os(macOS)
/// The list column's trailing edge: drag to resize it (within `listMinWidth`…`listMaxWidth`).
struct ListColumnResizer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var start: CGFloat?

    var body: some View {
        Color.clear
            .frame(width: theme.listResizeHandle)
            .contentShape(Rectangle())
            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { value in
                    let base = start ?? model.listWidth
                    if start == nil { start = base }
                    model.listWidth = AppModel.clampListWidth(base + value.translation.width)
                }
                .onEnded { _ in start = nil })
            .accessibilityHidden(true)
    }
}
#endif
