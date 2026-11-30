import SwiftUI

/// The note panel: Contents (the outline) and Reading (Claude's reading of the note and one field
/// to ask or tell it something, `ClaudeReadingView`; on the Mac only the ✦ Claude pane is called
/// Claude); on iOS, Contents and Claude's margin notes.
/// Rendering never reads credentials; the note's settings (journal, Granola) live in
/// `NoteSettingsView`, Send to Personal OS in the “…” menu.
struct NoteInspector: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.drawsGlass) private var drawsGlass
    var onNavigate: () -> Void = {}
    /// The Contents row ↑ / ↓ stand on while the outline has keyboard focus.
    @State private var keyRow: String?
    @FocusState private var outlineFocused: Bool

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 0) {
            // Mac: Contents alone (Claude's reading is the ✦ Claude pane's home), so no tabs.
            #if os(macOS)
            Text("Contents")
                .font(theme.ui(theme.uiSizeSm, .medium))
                .foregroundStyle(theme.textMuted.color)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, theme.space5)
                .padding(.vertical, theme.space4)
            contents
            #else
            Picker("Note panel", selection: $model.notePanelTab) {
                Text("Contents").tag(NotePanelTab.contents)
                Text("Claude").tag(NotePanelTab.claude)
                Text("Margin Notes").tag(NotePanelTab.margins)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(theme.space4)
            switch model.notePanelTab {
            case .contents: contents
            case .claude: ClaudeReadingView()
            case .margins: margins
            }
            #endif
        }
        .font(theme.ui(theme.uiSize))
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Mac: the sidebar material under the panel (`MacShell`) shows through; solid without glass.
        // iOS: the system sheet's own glass.
        #if os(macOS)
        .background(drawsGlass ? Color.clear : theme.mainBg.color)
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Self.accessibilityName)
    }

    /// The panel's container, to VoiceOver.
    static let accessibilityName = "Note Panel"

    private var contents: some View {
        let rows = model.outlineRows
        return ScrollView {
            if rows.isEmpty {
                VStack(alignment: .leading, spacing: theme.space3) {
                    Text(model.openSheet == nil ? "No note open" : "No headings")
                        .font(theme.ui(theme.uiSizeTitle, .medium))
                    Text(model.openSheet == nil ? "Open a note to see its contents." : Self.addHeadingHint)
                        .foregroundStyle(theme.textMuted.color)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(theme.space5)
            } else {
                LazyVStack(alignment: .leading, spacing: theme.space1) {
                    ForEach(rows) { row in
                        NoteHeadingRow(row: row, keyboardFocused: outlineFocused && keyRow == row.key) {
                            keyRow = row.key
                            model.navigate(to: row.entry.heading)
                            onNavigate()
                        } onDisclose: { allSiblings in
                            model.setOutline(row.key, collapsed: !row.collapsed, siblings: allSiblings)
                        }
                    }
                }
                .padding(.horizontal, theme.drawerInset)
                .padding(.bottom, theme.space5)
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($outlineFocused)
        .onKeyPress(.upArrow) { stepOutline(-1, in: rows) }
        .onKeyPress(.downArrow) { stepOutline(1, in: rows) }
        .onKeyPress(.leftArrow) { discloseOutline(false, in: rows) }
        .onKeyPress(.rightArrow) { discloseOutline(true, in: rows) }
        .onKeyPress(.return) {
            guard let row = rows.first(where: { $0.key == keyRow }) else { return .ignored }
            model.navigate(to: row.entry.heading)
            onNavigate()
            return .handled
        }
    }

    /// ↑ / ↓ move the keyboard row through the visible headings (Return opens it).
    private func stepOutline(_ delta: Int, in rows: [OutlineTree.Row]) -> KeyPress.Result {
        guard !rows.isEmpty else { return .ignored }
        let i = rows.firstIndex { $0.key == keyRow } ?? (delta > 0 ? -1 : rows.count)
        keyRow = rows[min(max(i + delta, 0), rows.count - 1)].key
        return .handled
    }

    /// ← / → collapse or expand the keyboard row.
    private func discloseOutline(_ open: Bool, in rows: [OutlineTree.Row]) -> KeyPress.Result {
        guard let row = rows.first(where: { $0.key == keyRow }), row.hasChildren, row.collapsed == open else { return .ignored }
        model.setOutline(row.key, collapsed: !open)
        return .handled
    }

    /// iOS: Claude's margin notes on this note (written on this device while the list or the margin
    /// column shows), each with Reply and Hide. The Mac shows them beside the text and has no such
    /// tab (a stored choice falls back to Contents).
    @ViewBuilder
    private var margins: some View {
        #if os(iOS)
        MarginNotesPane(emptyMessage: Self.marginsEmptyMessage(libraryAI: model.libraryAI.enabled,
                                                               working: model.margins.isWorking,
                                                               error: model.margins.errorCode))
        #else
        contents
        #endif
    }

    /// The iOS list with nothing in it: what to turn on, Claude at work, what stopped it, or none.
    static func marginsEmptyMessage(libraryAI: Bool, working: Bool, error: String?) -> String {
        if !libraryAI { return "Turn on Library AI in Settings › Claude to see Claude's margin notes here." }
        if working { return "Claude is reading this note…" }
        if error == LibraryAIError.noKey.code { return "Add a Claude API key in Settings › Claude to see margin notes." }
        if error != nil { return "Margin notes couldn't be written. Open this note again to retry." }
        return "No margin notes on this note."
    }

    #if os(macOS)
    static let addHeadingHint = "Add one with ⌥⌘1."
    #else
    static let addHeadingHint = "Start a line with # to add one."
    #endif

}

/// Claude's visible margin threads and comments, shared by the Mac pane and iOS inspector.
struct MarginNotesPane: View {
    enum ActionPlacement { case inline, below }

    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let emptyMessage: String
    var actionPlacement: ActionPlacement = .inline

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: theme.space4) {
                ForEach(model.threads.visible) { thread in MarginThreadCard(id: thread.id, alwaysOpen: true) }
                if let path = model.openSheet?.path {
                    ForEach(model.margins.visibleComments(path), id: \.paragraphID) { comment in
                        MarginCommentRow(comment: comment, actionPlacement: actionPlacement)
                    }
                }
                if model.threads.visible.isEmpty,
                   model.openSheet.map({ model.margins.visibleComments($0.path).isEmpty }) ?? true {
                    Text(verbatim: emptyMessage).foregroundStyle(theme.textMuted.color)
                }
            }
            .padding(theme.space5)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct MarginCommentRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let comment: MarginComment
    let actionPlacement: MarginNotesPane.ActionPlacement

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space1) {
            if actionPlacement == .inline {
                HStack {
                    kind
                    Spacer()
                    actions
                }
                Text(verbatim: ClaudeText.displayQuotes(comment.text)).fixedSize(horizontal: false, vertical: true)
            } else {
                kind
                Text(verbatim: ClaudeText.displayQuotes(comment.text)).fixedSize(horizontal: false, vertical: true)
                HStack { actions }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var kind: some View {
        Text(comment.kind.title).font(theme.ui(theme.uiSizeSm)).foregroundStyle(theme.textMuted.color)
    }

    private var actions: some View {
        Group {
            Button("Reply") { model.replyToMarginComment(comment) }
                .accessibilityLabel("Reply to this comment")
            Button("Hide") { model.hideMarginNote(paragraphID: comment.paragraphID, text: comment.text) }
                .accessibilityLabel("Hide this comment")
        }
        .buttonStyle(.plain)
        .font(theme.ui(theme.uiSizeSm, actionPlacement == .below ? .medium : .regular))
        .foregroundStyle(theme.textMuted.color)
    }
}

private struct NoteHeadingRow: View {
    @Environment(\.theme) private var theme
    let row: OutlineTree.Row
    var keyboardFocused = false
    let action: () -> Void
    /// Called with true on Option-click (every sibling follows).
    let onDisclose: (Bool) -> Void
    @State private var hovering = false

    private var heading: NoteHeading { row.entry.heading }
    private var displayLevel: Int { row.entry.displayLevel }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.drawerRowRadius)
        Button(action: action) {
            // Two lines before it truncates: a long title still reads as itself (2026-11-14).
            Text(MarkdownText.plain(heading.title))
                .font(theme.ui(theme.uiSize, heading.level == 1 ? .medium : .regular))
                .lineLimit(2)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, CGFloat(displayLevel - 1) * theme.notePanelHeadingIndent)
                .padding(.leading, theme.drawerRowPadX)
                .padding(.trailing, row.hasChildren ? theme.space2 + theme.space6 : theme.drawerRowPadX)
                .padding(.vertical, theme.space2)
                .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
                .contentShape(Rectangle())
                .background {
                    if hovering { shape.fill(theme.rowHighlight.color) }
                }
                .overlay {
                    if keyboardFocused { shape.strokeBorder(theme.textPrimary.color, lineWidth: theme.focusRingWidth) }
                }
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .accessibilityLabel("Heading level \(displayLevel), \(MarkdownText.plain(heading.title))")
        .accessibilityValue(DrawerAccessibility.value(disclosure: row.hasChildren ? !row.collapsed : nil))
        .accessibilityHint("Jump to this section")
        // The drawer's disclosure chevron, outside the row's button so a click never navigates.
        .overlay(alignment: .trailing) {
            if row.hasChildren {
                Button { onDisclose(Self.optionHeld) } label: {
                    Image(systemName: "chevron.right")
                        .font(theme.glyph(theme.uiSizeSm - 1, .semibold))
                        .rotationEffect(.degrees(row.collapsed ? 0 : 90))
                        .foregroundStyle(theme.iconFg.color)
                        .frame(minWidth: theme.space6, minHeight: theme.space6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help(row.collapsed ? "Expand (Option-click: all at this level)" : "Collapse (Option-click: all at this level)")
                .accessibilityLabel(row.collapsed ? "Expand" : "Collapse")
                .padding(.trailing, theme.space2)
            }
        }
    }

    private static var optionHeld: Bool {
        #if os(macOS)
        NSEvent.modifierFlags.contains(.option)
        #else
        false
        #endif
    }

    private var rowHeight: CGFloat {
        #if os(iOS)
        theme.drawerRowHeightTouch
        #else
        theme.outlineRowHeight
        #endif
    }
}

#if os(iOS)
/// The labeled iOS note action opens the note's sheet on Claude's read of the note.
struct ClaudePanelButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Button {
            model.notePanelTab = .claude
            model.showNotePanelSheet = true
        } label: {
            NoteBarLabel(title: "Claude", symbol: "sparkles")
        }
        .accessibilityLabel("Claude")
        .disabled(model.openSheet == nil)
        // A conversation begun from a margin note and never sent goes away with the sheet (its box
        // comes back), as a click in the text folds it on the Mac.
        .sheet(isPresented: $model.showNotePanelSheet, onDismiss: { model.threads.collapse() }) {
            NoteInspector(onNavigate: { model.showNotePanelSheet = false })
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }
}
#endif
