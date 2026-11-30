import SwiftUI
import SelfDriveKit
import UniformTypeIdentifiers

/// The shared Mac/iPad sidebar and iPhone Library drawer, laid out by the HIG (2026-11-20): one
/// untitled top group (Home, Search, All Notes, Insights, Highlights once there is one, Markup),
/// then the titled groups Projects, Pinned and Recent (“Last 7 Days”), each folding under its
/// header (`SidebarFolds`, remembered per group). All Notes is the sole every-note destination
/// (a note with no folder is only there and on Home; 2026-11-13: no Inbox row). No Folders space
/// (2026-11-20, Eddie on the Projects | Folders switcher: “CONFUSING?”, he chose Projects only):
/// folders and Library AI's Themes are All Notes' filter menu (`FolderFilter`). Exactly one row
/// is highlighted, where the writer is (`SidebarHighlight`); a folded group still shows it.
/// ↑/↓ walk the rows, ←/→ fold and unfold the group of the row they stand on, Tab or Return goes
/// to the list.
struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.drawsGlass) private var drawsGlass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// After a row is chosen (the iPhone pushes the list, or the detail for Insights, Highlights and the journal).
    var onChoose: (AppModel.SidebarSelection) -> Void = { _ in }
    /// iPhone: Home owns the drawer and Search buttons; the drawer omits its duplicate Search row.
    var phone = false
    var onSearch: () -> Void = {}
    /// Offscreen previews can pin a project row's drop treatment.
    var previewDrop: String? = nil

    @State private var keyboardSelection: AppModel.SidebarSelection?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    SidebarFixedRows(keyboardSelection: keyboardSelection, focused: focused,
                                     phone: phone,
                                     choose: choose, onSearch: {
                        model.openGlobalSearch()
                        onSearch()
                    })
                    SidebarProjectsSection(keyboardSelection: keyboardSelection, focused: focused,
                                           previewDrop: previewDrop, choose: choose)
                    SidebarNotesSection(group: .pinned, keyboardSelection: keyboardSelection, focused: focused, choose: choose)
                    SidebarNotesSection(group: .recent, keyboardSelection: keyboardSelection, focused: focused, choose: choose)
                }
                .padding(.horizontal, theme.drawerInset)
                .padding(.bottom, theme.sidebarFooterFade)
            }
            .scrollIndicators(.never)
            // The rows fade into the footer instead of stopping at a hard edge, where half a row
            // showed as a stray mark above Settings (2026-11-15). The last row clears the fade.
            .mask {
                VStack(spacing: 0) {
                    Rectangle()
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: theme.sidebarFooterFade)
                }
            }
            SidebarFooter()
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        // The rows are read when a key arrives, never in this body: folding a group or a new
        // recent note re-renders only the group it touches.
        .onKeyPress(.upArrow) { step(-1, in: keyboardRows) }
        .onKeyPress(.downArrow) { step(1, in: keyboardRows) }
        .onKeyPress(.leftArrow) { fold(true) }
        .onKeyPress(.rightArrow) { fold(false) }
        .onKeyPress(.return) { model.focusColumn(model.listColumnVisible ? .list : .note); return .handled }
        .onKeyPress(.tab) { model.focusColumn(model.listColumnVisible ? .list : .note); return .handled }
        .background(drawsGlass ? Color.clear : theme.drawerBg.color)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(DrawerAccessibility.sidebar)
        .onChange(of: model.drawerFocusRequest) { focused = true }
    }

    // MARK: Selection and keyboard

    private func choose(_ row: AppModel.SidebarSelection) {
        keyboardSelection = row
        open(row)
        onChoose(row)
    }

    private func open(_ row: AppModel.SidebarSelection) {
        switch row {
        case .home: model.showHome()
        case .insights: model.openInsights()
        case .highlights: model.openHighlights()
        case .journal: model.openTodaysJournalEntry()
        case .scope(.project(let folder)): model.openProject(folder)
        case .scope(let scope): model.selectScope(scope)
        case .note(let path): model.openProjectSidebarNote(path, direct: !phone)
        case .showAll: model.showAllFromProjectsSidebar()
        }
    }

    /// Every row ↑/↓ can stand on, top to bottom: the rows on screen (a folded group's highlighted row only).
    private var keyboardRows: [AppModel.SidebarSelection] {
        let notes = model.projectSidebarNotes()
        let highlight = Self.highlight(model, notes: notes)
        var rows: [AppModel.SidebarSelection] = [.home, .showAll, .insights]
        if Self.showsHighlightsRow(count: model.highlights.items.count, selected: highlight == .highlights) { rows.append(.highlights) }
        let folds = model.sidebarFolds
        let projects = SidebarGroup.visible(model.sidebarProjects.map(\.folder), collapsed: folds.isCollapsed(.projects)) { highlight == .project($0) }
        let pinned = SidebarGroup.visible(notes.pinned.map(\.path), collapsed: folds.isCollapsed(.pinned)) { highlight == .pinned($0) }
        let recent = SidebarGroup.visible(notes.recent.map(\.path), collapsed: folds.isCollapsed(.recent)) { highlight == .recent($0) }
        rows += Self.projectKeyboardRows(projectFolders: projects, pinnedPaths: pinned, recentPaths: recent)
            .filter { $0 != .showAll }
        return rows
    }

    private func step(_ delta: Int, in rows: [AppModel.SidebarSelection]) -> KeyPress.Result {
        guard !rows.isEmpty else { return .ignored }
        let current = keyboardSelection ?? model.sidebarSelection
        let index = rows.firstIndex(of: current) ?? (delta > 0 ? -1 : rows.count)
        let next = rows[min(max(index + delta, 0), rows.count - 1)]
        keyboardSelection = next
        open(next)
        return .handled
    }

    /// ← folds, → unfolds the group of the row ↑/↓ stand on (as an outline's arrows do).
    private func fold(_ collapsed: Bool) -> KeyPress.Result {
        let group: SidebarGroup
        switch keyboardSelection ?? model.sidebarSelection {
        case .scope(.project): group = .projects
        case .note(let path): group = model.projectSidebarNotes().pinned.contains { $0.path == path } ? .pinned : .recent
        default: return .ignored
        }
        withAnimation(Motion.animation(.easeInOut(duration: theme.drawerAnimation), reduced: reduceMotion)) {
            model.sidebarFolds.setCollapsed(group, collapsed)
        }
        return .handled
    }

    /// The highlighted row (`SidebarHighlight`), reading the project and note lists only when the
    /// rule needs them; a caller that has them passes them in.
    static func highlight(_ model: AppModel, projects: [String]? = nil, notes: SidebarProjectNotes? = nil) -> SidebarRow {
        var built = notes
        func lists() -> SidebarProjectNotes {
            if let built { return built }
            let made = model.projectSidebarNotes()
            built = made
            return made
        }
        return SidebarHighlight.row(selection: model.sidebarSelection, scope: model.scope, openNotePath: model.selectedSheet,
                                    projects: projects ?? model.sidebarProjects.map(\.folder),
                                    pinned: lists().pinned.map(\.path), recent: lists().recent.map(\.path))
    }

    /// The All Notes row's title (it matches Home's “See All Notes” and the list's title).
    static let allNotesTitle = "All Notes"

    static func primaryRowTitles(phone: Bool, highlights: Bool = false) -> [String] {
        ["Home"] + (phone ? [] : ["Search"]) + [allNotesTitle, "Insights"] + (highlights ? ["Highlights"] : [])
    }

    /// The titled groups below the top group, and the Projects header's +.
    static let sectionTitles = [SidebarGroup.projects.title, "New Project", SidebarGroup.pinned.title, SidebarGroup.recent.title]

    /// The Markup row: on the Mac only while copies wait; on iOS always (2026-11-20), as the screen
    /// it opens is where Import to Annotate is.
    static func showsMarkupRow(waitingCount: Int, always: Bool = alwaysShowsMarkupRow) -> Bool { always || waitingCount > 0 }

    #if os(iOS)
    static let alwaysShowsMarkupRow = true
    #else
    static let alwaysShowsMarkupRow = false
    #endif

    /// The Markup row's symbol: the one every other Markup control uses (`NoteBarButtons`, the
    /// Markup page), so the sidebar names it the same way.
    static let markupSymbol = "pencil.tip.crop.circle"

    /// The Markup row's trailing count (none at 0) and what VoiceOver says of it.
    static func markupCount(_ waiting: Int) -> String? { SidebarCount.text(waiting) }
    static func markupAccessibilityValue(_ waiting: Int) -> String { waiting > 0 ? "\(waiting) waiting" : "" }

    /// Highlights has a row once there is one to show, and while it is the open page.
    static func showsHighlightsRow(count: Int, selected: Bool = false) -> Bool { count > 0 || selected }

    static func projectKeyboardRows(projectFolders: [String], pinnedPaths: [String], recentPaths: [String]) -> [AppModel.SidebarSelection] {
        projectFolders.map { .scope(.project($0)) } + (pinnedPaths + recentPaths).map { .note($0) }
    }
}

/// The untitled top group: Home, Search (not on the phone), All Notes, Insights, Highlights and
/// Markup, with no gaps between them. Kept out of `SidebarView.body` so the iPad's eagerly
/// rendered split-view sidebar has a shallow Debug stack.
private struct SidebarFixedRows: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let keyboardSelection: AppModel.SidebarSelection?
    let focused: Bool
    let phone: Bool
    let choose: (AppModel.SidebarSelection) -> Void
    let onSearch: () -> Void

    var body: some View {
        #if DEBUG
        let _ = RenderCounter.sidebarGroupBody(model, "top")
        #endif
        let highlight = SidebarView.highlight(model)
        VStack(alignment: .leading, spacing: 0) {
            DrawerRow(title: "Home", icon: "house", selected: highlight == .home,
                      keyboardFocused: keyboardFocused(.home)) {
                choose(.home)
            } menu: { EmptyView() }
            if !phone {
                SearchRow(action: onSearch)
            }
            DrawerRow(title: SidebarView.allNotesTitle, icon: "tray.full", selected: highlight == .allNotes,
                      keyboardFocused: keyboardFocused(.showAll), help: "Every note, newest first") {
                choose(.showAll)
            } menu: { EmptyView() }
            DrawerRow(title: "Insights", icon: "lightbulb", selected: highlight == .insights,
                      keyboardFocused: keyboardFocused(.insights),
                      help: "Insights from your notes, by the day they were written") {
                choose(.insights)
            } menu: { EmptyView() }
            if SidebarView.showsHighlightsRow(count: model.highlights.items.count, selected: highlight == .highlights) {
                DrawerRow(title: "Highlights", icon: "highlighter", selected: highlight == .highlights,
                          keyboardFocused: keyboardFocused(.highlights),
                          help: "Passages you marked with the highlighter, with the note or PDF they came from") {
                    choose(.highlights)
                } menu: { EmptyView() }
            }
            if SidebarView.showsMarkupRow(waitingCount: model.markup.waitingCount) {
                DrawerRow(title: "Markup", icon: SidebarView.markupSymbol,
                          trailing: SidebarView.markupCount(model.markup.waitingCount),
                          selected: false, keyboardFocused: false,
                          help: "Copies waiting for Pencil or scanned markup") {
                    model.markup.showInbox = true
                } menu: { EmptyView() }
                .accessibilityValue(SidebarView.markupAccessibilityValue(model.markup.waitingCount))
            }
        }
        .padding(.top, theme.sidebarTopGap)
    }

    private func keyboardFocused(_ row: AppModel.SidebarSelection) -> Bool {
        focused && keyboardSelection == row
    }
}

/// Projects: the header (with its +) and one row per project, or folded only the open project's.
private struct SidebarProjectsSection: View {
    @Environment(AppModel.self) private var model
    let keyboardSelection: AppModel.SidebarSelection?
    let focused: Bool
    let previewDrop: String?
    let choose: (AppModel.SidebarSelection) -> Void

    @ViewBuilder var body: some View {
        #if DEBUG
        let _ = RenderCounter.sidebarGroupBody(model, SidebarGroup.projects.rawValue)
        #endif
        let projects = model.sidebarProjects
        if SidebarGroup.shows(.projects, rows: projects.count) {
            let collapsed = model.sidebarFolds.isCollapsed(.projects)
            let highlight = SidebarView.highlight(model, projects: projects.map(\.folder))
            SidebarGroupHeader(group: .projects, collapsed: collapsed,
                               add: .init(label: "New Project", help: "New Project… (⌥⌘N)") { model.newProject() })
            ForEach(SidebarGroup.visible(projects, collapsed: collapsed) { highlight == .project($0.folder) }) { project in
                let row = AppModel.SidebarSelection.scope(.project(project.folder))
                ProjectSidebarRow(project: project, selected: highlight == .project(project.folder),
                                  keyboardFocused: focused && keyboardSelection == row,
                                  previewTargeted: previewDrop == project.folder) {
                    choose(row)
                }
            }
        }
    }
}

/// Pinned or Recent: the header and the notes, or folded only the open note's row.
private struct SidebarNotesSection: View {
    @Environment(AppModel.self) private var model
    let group: SidebarGroup
    let keyboardSelection: AppModel.SidebarSelection?
    let focused: Bool
    let choose: (AppModel.SidebarSelection) -> Void

    @ViewBuilder var body: some View {
        #if DEBUG
        let _ = RenderCounter.sidebarGroupBody(model, group.rawValue)
        #endif
        let notes = model.projectSidebarNotes()
        let sheets = group == .pinned ? notes.pinned : notes.recent
        if SidebarGroup.shows(group, rows: sheets.count) {
            let collapsed = model.sidebarFolds.isCollapsed(group)
            let highlight = SidebarView.highlight(model, notes: notes)
            SidebarGroupHeader(group: group, collapsed: collapsed)
            ForEach(SidebarGroup.visible(sheets, collapsed: collapsed) { highlight == rowID($0) }) { sheet in
                SidebarProjectNoteRow(sheet: sheet, group: group, selected: highlight == rowID(sheet),
                                      keyboardSelection: keyboardSelection, focused: focused, choose: choose)
            }
        }
    }

    private func rowID(_ sheet: SheetMeta) -> SidebarRow {
        group == .pinned ? .pinned(sheet.path) : .recent(sheet.path)
    }
}

struct SidebarProjectNoteRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let sheet: SheetMeta
    let group: SidebarGroup
    let selected: Bool
    let keyboardSelection: AppModel.SidebarSelection?
    let focused: Bool
    let choose: (AppModel.SidebarSelection) -> Void

    static func dragItem(for sheet: SheetMeta) -> NoteDragItem {
        NoteDragItem(path: sheet.path, title: NoteRowText.title(sheet))
    }

    var body: some View {
        #if DEBUG
        let _ = RenderCounter.sidebarGroupBody(model, group.rawValue)
        #endif
        let row = AppModel.SidebarSelection.note(sheet.path)
        DrawerRow(title: NoteRowText.title(sheet), icon: group == .pinned ? "pin" : "doc.text", truncation: .middle,
                  selected: selected, keyboardFocused: focused && keyboardSelection == row) {
            choose(row)
        } menu: {
            // The note's one menu, the same as its card's anywhere else (2026-11-14).
            NoteRowMenu(sheet: sheet)
        }
        .onDrag { Self.dragItem(for: sheet).itemProvider() } preview: {
            NoteDragPreview(model: model, theme: theme, item: Self.dragItem(for: sheet))
        }
    }
}

/// The sidebar's foot: Settings (every platform since 2026-11-20), the Mac's link download line,
/// then one quiet line: the version, and iCloud's progress on its right while files arrive.
private struct SidebarFooter: View {
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            SidebarFeedbackRow()
            SidebarSettingsRow()
            #if os(macOS)
            SidebarLinkImportRow()
            #endif
            SidebarStatusLine()
        }
    }
}

/// Quick self-driving feedback entry at the foot of the sidebar and phone drawer.
private struct SidebarFeedbackRow: View {
    @Environment(\.theme) private var theme

    static let identifier = "sidebar-feedback"

    var body: some View {
        Button {
            NotificationCenter.default.post(name: .selfDriveOpenFeedback, object: nil)
        } label: {
            SidebarFooterLabel(title: "Send Feedback", systemImage: "bubble.left.and.exclamationmark.bubble.right")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, theme.drawerInset)
        .padding(.vertical, theme.space2)
        .contextMenu {
            Button {
                NotificationCenter.default.post(name: .selfDriveStartRecording, object: nil)
            } label: {
                Label("Record Screen Feedback…", systemImage: "record.circle")
            }
        }
        .accessibilityHint("Leave app feedback or hold to record the screen")
        .accessibilityIdentifier(Self.identifier)
    }
}

/// Settings at the foot of the sidebar and the phone's drawer: the Mac's `SettingsLink` (⌘, and
/// the app menu open it too); on iOS the settings sheet (2026-11-20: off the top-right corner).
private struct SidebarSettingsRow: View {
    @Environment(\.theme) private var theme
    #if os(iOS)
    @Environment(AppModel.self) private var model
    #endif

    static let identifier = "sidebar-settings"

    var body: some View {
        #if os(macOS)
        SettingsLink { SidebarFooterLabel(title: "Settings", systemImage: "gearshape") }
            .buttonStyle(.plain)
            .padding(.horizontal, theme.drawerInset)
            .padding(.vertical, theme.space2)
            .accessibilityIdentifier(Self.identifier)
        #else
        Button { model.showSettings = true } label: { SidebarFooterLabel(title: "Settings", systemImage: "gearshape") }
            .buttonStyle(.plain)
            .padding(.horizontal, theme.drawerInset)
            .padding(.vertical, theme.space2)
            .accessibilityHint("Opens JC Pad settings")
            .accessibilityIdentifier(Self.identifier)
        #endif
    }
}

/// A footer row's label on `DrawerRow`'s geometry: the glyph in the rows' icon frame, the title on
/// their title line, so Settings lines up with every row above it (2026-11-14).
private struct SidebarFooterLabel: View {
    @Environment(\.theme) private var theme
    var scale = SidebarScale()
    let title: String
    let systemImage: String

    var body: some View {
        HStack(spacing: theme.sidebarIconGap) {
            SidebarIcon(name: systemImage)
            Text(title)
                .font(theme.ui(scale.metrics.titleSize))
                .foregroundStyle(theme.textPrimary.color)
        }
        .padding(.horizontal, theme.drawerRowPadX)
        .frame(maxWidth: .infinity, minHeight: scale.metrics.rowHeight, alignment: .leading)
        .contentShape(Rectangle())
    }
}

#if os(macOS)
/// While a dropped link downloads (Mac): “Downloading the Doc…”, like the iCloud line below.
private struct SidebarLinkImportRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        if let status = model.linkImportStatus {
            Text(verbatim: status)
                .font(theme.ui(theme.uiSizeXs))
                .foregroundStyle(theme.textMuted.color)
                .lineLimit(1)
                .padding(.horizontal, theme.drawerInset + theme.drawerRowPadX)
                .padding(.bottom, theme.space1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("link-import-status")
        }
    }
}
#endif

/// The foot's one line (2026-11-20, Eddie on two stacked lines, the iCloud one cut to
/// “iCloud..”: “Improve UI?”): the version leading, and only while the iCloud library is still
/// arriving, “Syncing N” trailing. The version never gives way; a narrow sidebar shows the glyph
/// and the number alone.
private struct SidebarStatusLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.space3) {
            SidebarVersionRow()
                .layoutPriority(1)
            Spacer(minLength: 0)
            if model.cloudDownloadsPending > 0 {
                SidebarCloudDownloads(count: model.cloudDownloadsPending)
            }
        }
        .padding(.horizontal, theme.drawerInset + theme.drawerRowPadX)
        .padding(.bottom, theme.space3)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// While the iCloud library is still arriving on this device: the iCloud glyph and “Syncing N”,
/// or the glyph and N where that does not fit. Read aloud as “Downloading N files from iCloud”.
private struct SidebarCloudDownloads: View {
    @Environment(\.theme) private var theme
    let count: Int

    static let symbol = "icloud.and.arrow.down"
    static func title(_ count: Int) -> String { "Syncing \(count)" }
    static func accessibilityLabel(_ count: Int) -> String { "Downloading \(count) files from iCloud" }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            label(Self.title(count))
            label("\(count)")
            Image(systemName: Self.symbol).font(theme.glyph(theme.uiSizeXs))
        }
        .foregroundStyle(theme.textMuted.color)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.accessibilityLabel(count))
        .accessibilityIdentifier("sidebar-cloud-downloads")
    }

    private func label(_ text: String) -> some View {
        HStack(spacing: theme.space2) {
            Image(systemName: Self.symbol).font(theme.glyph(theme.uiSizeXs))
            Text(verbatim: text).font(theme.ui(theme.uiSizeXs)).monospacedDigit()
        }
        .lineLimit(1)
        .fixedSize()
    }
}

/// The version: only the sidebar and drawer have it, so UI tests read it as “the sidebar is
/// showing” (Settings is in every screen's top-right corner on iOS).
private struct SidebarVersionRow: View {
    static let identifier = "sidebar-version"

    var body: some View {
        AppVersionLabel()
            .fixedSize()
            .accessibilityIdentifier(Self.identifier)
    }
}

/// A project row: selects the project (the list shows its items, the detail its overview).
struct ProjectSidebarRow: View {
    @Environment(AppModel.self) private var model
    let project: Project
    let selected: Bool
    let keyboardFocused: Bool
    var previewTargeted = false
    let action: () -> Void
    @State private var targeted = false

    var body: some View {
        #if DEBUG
        let _ = RenderCounter.sidebarGroupBody(model, SidebarGroup.projects.rawValue)
        #endif
        let count = model.projectItemCount(project.folder)
        DrawerRow(title: model.projectName(project.folder), icon: "square.stack", trailing: SidebarCount.text(count),
                  badge: project.status?.displayTitle, dimmed: project.status?.isResting == true,
                  truncation: .middle, selected: selected,
                  keyboardFocused: keyboardFocused,
                  dropTargeted: previewTargeted || targeted,
                  help: "\(count) \(count == 1 ? "item" : "items")", action: action) {
            Button("Add Files…") { model.chooseFilesForProject(project.folder) }
            Divider()
            Button("New Project…") { model.newProject() }
            Divider()
            ProjectStatusMenu(model: model, project: project)
            ProjectHandoffMenu(model: model, project: project)
            Button("Print Project…") { model.openProjectPrint(project.folder) }
            Divider()
            Button("Rename…") { model.renameProject(project) }
            Button("Move to Trash", role: .destructive) { model.trashProject(project) }
        }
        .projectDropTarget(model, folder: project.folder, target: .sidebarProjectRow, targeted: $targeted)
    }
}

