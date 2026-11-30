#if os(macOS)
import SwiftUI

/// Mac window, three columns like Apple Notes: sidebar | list | detail (| Draft pane | note panel)
/// under a hidden title bar. The sidebar, the list and the note panel are full-height columns on
/// the system's behind-window sidebar material (`.chrome`), as is the Claude pane; the detail and
/// the other side panes (Open Beside, History, markup) are solid writing surfaces, each column
/// after the sidebar with a 1-pt divider; the list's trailing edge
/// drags to resize it. The sidebar button (left), the mic and compose (right) sit beside the
/// traffic lights as quiet glyphs; with the sidebar and list hidden (⌃⌘S) they float top-left over
/// the note. The note column stays centered and never reflows as the columns slide.
struct MacShell: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let showDrawer = model.sidebarVisible
        let showList = showDrawer && model.listColumnVisible
        let showsDraft = model.draftPaneVisible
        HStack(spacing: 0) {
            if showDrawer {
                SidebarView()
                    // A Google Docs or Notion link dropped here imports as a note at the root (a folder row: there).
                    .modifier(LinkDropTarget(model: model, group: { GroupID.inbox }))
                    .padding(.top, theme.titleBarHeight)
                    .overlay(alignment: .top) { MacTitleRow(inDrawer: true) }
                    .frame(width: theme.sidebarWidth)
                    .ecGlass(.chrome, in: Rectangle())
                    .transition(Motion.transition(.move(.leading), reduced: reduceMotion).any)
                if showList {
                    ListColumn()
                        // …and on the list, into the folder it shows (never a project's list).
                        .modifier(LinkDropTarget(model: model, group: { model.listLinkDropGroup }, showsOverlay: true))
                        .padding(.top, theme.titleBarHeight)
                        .frame(width: model.listWidth)
                        .frame(maxHeight: .infinity)
                        .ecGlass(.chrome, in: Rectangle())
                        .sideDivider(theme)
                        .overlay(alignment: .trailing) { ListColumnResizer() }
                        .transition(Motion.transition(.move(.leading), reduced: reduceMotion).any)
                }
            }
            DetailColumn()
                .sideDivider(theme, visible: showDrawer)
                .overlay(alignment: .topLeading) {
                    if !showDrawer && !model.isFocus { MacTitleRow(inDrawer: false) }
                }
                .overlay(alignment: .topTrailing) {
                    // Beside the Draft pane the note keeps its “…”; the panel toggle has no panel to show.
                    if showsDraft && showsNoteControls {
                        MacNoteControls()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if showsDraft {
                let compact = model.isCompactClaudeInspector
                Group {
                    switch model.sideWritingMode {
                    case .reading, .draft, .analysis, .debate, .live, .margins: ClaudePane()
                    case .beside: BesidePane()
                    case .history: NoteHistoryPane()
                    case .markup: MarkupReviewView()
                    }
                }
                    .padding(.top, theme.titleBarHeight)
                    .frame(width: compact ? model.claudeInspectorWidth : nil)
                    .frame(maxWidth: compact ? nil : .infinity, maxHeight: .infinity)
                    .modifier(SidePaneSurface(glass: model.isClaudePaneVisible))
                    .sideDivider(theme)
                    .overlay(alignment: .leading) { if compact { ClaudeInspectorResizer() } }
            }
            if showsNotePanel {
                NoteInspector()
                    .padding(.top, theme.titleBarHeight)
                    .frame(width: theme.notePanelWidth)
                    .frame(maxHeight: .infinity)
                    .ecGlass(.chrome, in: Rectangle())
                    .sideDivider(theme)
            }
        }
        .overlay(alignment: .topTrailing) {
            if showsNoteControls && !showsDraft {
                // One always-visible, labeled Claude control and one note menu.
                MacNoteControls()
            } else if !model.isFocus, let file = model.penFile {
                HStack(spacing: theme.space2) {
                    if model.isViewingPDF { MacPDFFindButton() }
                    if MacMarkUpButton.isAvailable { MacMarkUpButton(file: file, trailingInset: false) }
                }
                .padding(.trailing, theme.drawerInset)
                .frame(height: theme.titleBarHeight)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .background(theme.mainBg.color)
        .onAppear { model.alignEditorTop() }
        .frame(minWidth: theme.windowMinWidth + (showList ? model.listWidth : 0) + (showsNotePanel ? theme.notePanelWidth : 0)
                   + (showsDraft ? (model.isCompactClaudeInspector ? theme.claudeInspectorMinWidth : theme.draftPaneMinWidth) : 0),
               minHeight: theme.windowMinHeight)
    }

    /// The note's “…” and panel toggle: a note is open in the detail (not in Focus, Insights, a
    /// project's overview or one of its links or files).
    private var showsNoteControls: Bool {
        !model.isFocus && model.openSheet != nil && !model.showsPage && model.showsProject == nil && model.projectPreview == nil
    }

    /// The note panel belongs to the note: hidden in Focus, while Insights or a project page is
    /// shown, and while the Claude pane (or another side pane) takes that side (`isNotePanelShown`).
    private var showsNotePanel: Bool { model.isNotePanelShown }
}

/// The column beside the note. The Claude pane is on the sidebar's see-through glass (Eddie,
/// 2026-11-12: "re transparent, i like this"), its solid fallback (Reduce Transparency) the
/// `mainBg` it had before; Open Beside, History and markup stay solid writing surfaces.
private struct SidePaneSurface: ViewModifier {
    @Environment(\.theme) private var theme
    let glass: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if glass {
            content.ecGlass(.chrome, in: Rectangle(), solid: theme.mainBg)
        } else {
            content.background(theme.mainBg.color)
        }
    }
}

/// Traffic-light gap, then sidebar button … mic, compose (sidebar, mic, compose when the drawer is
/// closed: the same order, nothing swaps): glass circles in one container, so they morph
/// together. Draggable like a title bar.
struct MacTitleRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let inDrawer: Bool

    /// Record Voice Memo (⌃⌘R), beside compose whenever a library is open.
    @ViewBuilder private var recordIcon: some View {
        if model.hasLibrary {
            TitleIcon(symbol: "mic", label: "Record Voice Memo", help: "Record (⌃⌘R)") { model.openVoiceMemo() }
                .disabled(!model.canRecordVoiceMemo)
        }
    }

    var body: some View {
        GlassEffectContainer(spacing: theme.space2) {
            HStack(spacing: theme.space2) {
                Color.clear.frame(width: theme.trafficLightsWidth)
                TitleIcon(symbol: "sidebar.left", label: model.sidebarVisible ? "Hide Sidebar" : "Show Sidebar",
                          help: model.sidebarVisible ? "Hide Sidebar (⌃⌘S)" : "Show Sidebar (⌃⌘S)") { model.toggleSidebar() }
                if inDrawer { Spacer(minLength: 0) }
                recordIcon
                TitleIcon(symbol: "square.and.pencil", label: "New Note", help: "New Note (⌘N)") { model.newSheet() }
            }
        }
        .padding(.trailing, inDrawer ? theme.drawerInset : 0)
        .frame(height: theme.titleBarHeight)
        .frame(maxWidth: inDrawer ? .infinity : nil, alignment: .leading)
        .contentShape(Rectangle())
        .gesture(WindowDragGesture())
    }
}

/// Exactly two trailing note controls: the labeled Claude pane and the note menu.
struct MacNoteControls: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    var body: some View {
        GlassEffectContainer(spacing: theme.space2) {
            HStack(spacing: theme.space2) {
                if model.showsProject == nil { ClaudeButton() }
                NoteMoreMenu()
            }
        }
        .padding(.trailing, theme.drawerInset)
        .frame(height: theme.titleBarHeight)
    }
}

private extension View {
    /// A Mac column after the sidebar (the list, the detail, the note panel, the Draft pane): full
    /// height, a hairline on its leading edge.
    func sideDivider(_ theme: Theme, visible: Bool = true) -> some View {
        overlay(alignment: .leading) { if visible { theme.mdHr.color.frame(width: theme.notePanelDividerWidth) } }
    }
}

/// The compact Claude inspector's leading edge: drag left/right to resize within
/// `claudeInspectorMinWidth`…`claudeInspectorMaxWidth`.
private struct ClaudeInspectorResizer: View {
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
                    let base = start ?? model.claudeInspectorWidth
                    if start == nil { start = base }
                    model.claudeInspectorWidth = AppModel.clampClaudeInspectorWidth(base - value.translation.width)
                }
                .onEnded { _ in start = nil })
            .accessibilityHidden(true)
    }
}

/// A quiet title-bar glyph button: a glass circle (without glass, a soft rounded hover).
struct TitleIcon: View {
    @Environment(\.theme) private var theme
    let symbol: String
    let label: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: theme.floatingIconSize - 1))
                .foregroundStyle(theme.iconFg.color)
                .frame(width: theme.titleIconSize, height: theme.titleIconSize)
                .titleGlyphSurface(hovering: hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(label)
    }
}
#endif
