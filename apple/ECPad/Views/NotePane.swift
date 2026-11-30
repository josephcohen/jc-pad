import SwiftUI

/// The note: the native Markdown editor on the main surface, word count below.
struct NotePane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        #if os(iOS)
        phoneBody
        #else
        noteBody
        #endif
    }

    private var noteBody: some View {
        VStack(spacing: 0) {
            if let sheet = model.openSheet {
                // Marking up, everything around the text stays put (the note never moves) but
                // can't be used.
                Group {
                    if model.isClaudeCodeNoteOpen { ClaudeCodeNoteHeader() }
                    if sheet.isTrashed { trashBanner(sheet) }
                    if !sheet.isTrashed, let entries = model.splitSuggestionEntryCount { splitSuggestionBanner(entries) }
                }
                .disabled(model.isMarkingUp)
                .zIndex(1)
                if model.isOpenSheetDownloading {
                    // Something moves while iCloud brings the note down (2026-11-14).
                    VStack(spacing: theme.space2) {
                        BusySpinner(label: "Downloading from iCloud")
                            .padding(.bottom, theme.space2)
                        Text("In iCloud").font(theme.ui(theme.uiSize, .medium))
                        Text("Downloading…").font(theme.ui(theme.uiSizeSm))
                    }
                    .foregroundStyle(theme.textMuted.color)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let folder = model.masterDocsSideBySideFolder, sheet.path == model.projectMyDoc(folder)?.path {
                    ProjectMasterDocsSplit(folder: folder)
                } else {
                    MarkdownEditor(controller: model.editor)
                    #if os(macOS)
                    // Full height: the text scrolls up under the transparent title bar unless a
                    // top header occupies that band (Claude Code note header / trash banner).
                    .ignoresSafeArea(.container, edges: (model.isClaudeCodeNoteOpen || sheet.isTrashed) ? [] : .top)
                    // Conversations in the margin: their cards come from here.
                    .onAppear { MarginThreadCard.install(in: model, theme: theme) }
                    #endif
                    .overlay(alignment: .bottom) {
                        if !model.isFocus {
                            // Soft bottom edge so scrolled prose melts cleanly into the footer.
                            LinearGradient(colors: [theme.mainBg.color.opacity(0), theme.mainBg.color],
                                           startPoint: .top, endPoint: .bottom)
                                .frame(height: theme.space5)
                                .allowsHitTesting(false)
                        }
                    }
                }
                if !model.isFocus {
                    // Claude's filing line shows in the footer's own row: the editor never changes height.
                    StatusBar(filingPath: sheet.isTrashed ? nil : sheet.path)
                        .disabled(model.isMarkingUp)
                }
            } else {
                EmptyNote()
            }
        }
        .background(theme.mainBg.color)
        #if os(iOS)
        .overlay(alignment: .top) {
            if model.isMarkingUp { MarkupOverlayNotices() }
        }
        #endif
        #if os(macOS)
        // The title bar is hidden; the title names the window in the Window menu and Mission Control.
        .navigationTitle(windowTitle)
        #endif
    }

    private func splitSuggestionBanner(_ entries: Int) -> some View {
        HStack(spacing: theme.space2) {
            Button("This note holds \(entries) dated entries. Split into Notes…") {
                model.openSplitSuggestion()
            }
            .buttonStyle(.plain)
            Spacer(minLength: theme.space2)
            Button { model.dismissSplitSuggestion() } label: {
                Image(systemName: "xmark").accessibilityLabel("Dismiss split suggestion")
            }
            .buttonStyle(.plain)
        }
        .font(theme.ui(theme.uiSizeSm))
        .foregroundStyle(theme.textMuted.color)
        .padding(.horizontal, theme.space5)
        .padding(.vertical, theme.space2)
        .background(theme.drawerBg.color)
    }

    #if os(iOS)
    @ViewBuilder private var phoneBody: some View {
        if model.openSheet != nil, model.live.isOpen {
            VStack(spacing: 0) {
                phoneSegment
                    .padding(.top, theme.space2)
                    .padding(.bottom, theme.space2)
                    .disabled(model.isMarkingUp)
                TabView(selection: phonePage) {
                    noteBody.tag(false)
                    LiveVersionPane(phoneStyle: true).tag(true)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .scrollDisabled(model.isMarkingUp)
            }
            .background(theme.mainBg.color)
        } else {
            noteBody
        }
    }

    private var phonePage: Binding<Bool> {
        Binding(get: { model.phoneShowsLiveVersion }, set: { live in
            if live { model.openLiveVersion() } else { model.phoneShowsLiveVersion = false }
        })
    }

    private var phoneSegment: some View {
        HStack(spacing: 0) {
            phoneSegmentButton("Note", selected: !model.phoneShowsLiveVersion) { model.phoneShowsLiveVersion = false }
            phoneSegmentButton("Live", selected: model.phoneShowsLiveVersion) { model.openLiveVersion() }
        }
        .padding(theme.space1)
        .ecGlass(.control, in: Capsule())
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Note or Live Version")
    }

    private func phoneSegmentButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(theme.ui(theme.uiSizeSm, .medium))
                .foregroundStyle((selected ? theme.textPrimary : theme.textMuted).color)
                .padding(.horizontal, theme.space4)
                .frame(minHeight: theme.titleIconSize - 4)
                .background(selected ? theme.rowHighlight.color : Color.clear, in: Capsule())
                .touchTarget()
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
    #endif

    private var windowTitle: String {
        guard let meta = model.openSheetMeta ?? model.openClaudeCodeNote else { return "JC Pad" }
        return meta.title.isEmpty ? "Untitled" : meta.title
    }

    private func trashBanner(_ sheet: OpenSheet) -> some View {
        HStack(spacing: theme.space3) {
            Text("This note is in the Trash.")
            Spacer()
            if let meta = model.snapshot.trash.first(where: { $0.path == sheet.path }) {
                Button("Restore") { model.restore(meta) }
            }
        }
        .font(theme.ui(theme.uiSize))
        .foregroundStyle(theme.textMuted.color)
        .padding(.horizontal, theme.space5)
        .padding(.vertical, theme.space3)
        .background(theme.drawerBg.color)
    }
}

#if os(macOS)
/// My Doc editable on the left, AI Doc read-only on the right. Matching Markdown headings anchor
/// the other viewport after each real scroll; unmatched documents retain proportional position.
private struct ProjectMasterDocsSplit: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let folder: String

    var body: some View {
        HSplitView {
            pane(title: "My Doc", detail: "Yours", controller: model.editor, close: true)
            pane(title: "AI Doc", detail: "Written by Claude · read-only", controller: model.synthesisEditor, close: false)
        }
        .onAppear { model.configureProjectMasterDocScrollSync(folder) }
        .onDisappear { model.closeProjectMasterDocsBeside() }
    }

    private func pane(title: String, detail: String, controller: EditorController, close: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: theme.space2) {
                Text(verbatim: title).font(theme.ui(theme.uiSize, .medium))
                Text(verbatim: detail).font(theme.ui(theme.uiSizeSm)).foregroundStyle(theme.textMuted.color)
                Spacer()
                if close {
                    Button("Close side by side") { model.closeProjectMasterDocsBeside() }
                        .buttonStyle(.plain).font(theme.ui(theme.uiSizeSm, .medium)).foregroundStyle(theme.textMuted.color)
                }
            }
            .padding(.horizontal, theme.space5)
            .padding(.top, theme.titleBarHeight + theme.space2)
            .padding(.bottom, theme.space2)
            MarkdownEditor(controller: controller)
        }
        .frame(minWidth: theme.editorMeasure / 2)
        .background(theme.mainBg.color)
    }
}
#else
/// Kept available to the shared view builder; side-by-side mode is only entered on macOS.
private struct ProjectMasterDocsSplit: View {
    @Environment(AppModel.self) private var model
    let folder: String

    var body: some View { MarkdownEditor(controller: model.editor) }
}
#endif

/// Nothing open: a calm prompt, no illustration.
struct EmptyNote: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: theme.space4) {
            Text("No note open")
                .font(theme.ui(theme.uiSizeTitle + 4, .medium))
                .foregroundStyle(theme.textPrimary.color)
            Button("New Note") { model.newSheet() }
                .secondaryAction()
                .keyboardShortcut(.defaultAction)
                .disabled(!model.hasLibrary)
            if let hint = model.journalStatus {
                Text(hint)
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, theme.space5)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.mainBg.color)
    }
}

/// Footer: word count, the note's Created · Edited dates, plus the save state only while it needs attention.
/// While Claude's “Filed in <Project> · Undo” is up for the note it takes the word count's place in
/// the same row, fading in and out, so the editor above never changes height (2026-11-14: a second
/// row added under the footer moved the editor's bottom edge while he typed). Mark Up's Done
/// handing the marks to Claude says so in the same place (`MarkupCarryLineView`, 2026-11-17).
struct StatusBar: View {
    enum Item: Equatable { case wordCount, projects, edited, status }

    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.phoneLayout) private var phoneLayout
    /// Grows with Dynamic Type on iOS (fixed on the Mac).
    @ScaledMetric(relativeTo: .caption) private var height = Theme.standard.statusbarHeight
    /// The note whose filing line may show here (nil: never, as for a note in the Trash).
    var filingPath: String? = nil

    var body: some View {
        #if DEBUG
        let _ = RenderCounter.statusBarBody()
        #endif
        let s = model.stats
        // The text column moves with the writer's line width.
        let column = theme.with(model.typography)
        let margins = model.marginColumn
        GeometryReader { geo in
            // Under the text column, which moves left to make room for margin notes. The editor
            // centres it in its own width, a legacy scroller's narrower than the pane (Mac).
            let scroller = phoneLayout ? 0 : model.editorScrollerWidth
            let pane = max(0, geo.size.width - scroller)
            let inset = column.editorColumnInset(paneWidth: pane)
            let left = column.editorColumnLeft(paneWidth: pane, margins: margins)
            content(s).padding(.leading, left).padding(.trailing, scroller + 2 * inset - left)
        }
        .frame(height: height)
        .background(theme.statusbarBg.color)
    }

    /// Aligned with the text column, not the window edge.
    private func content(_ s: TextStats) -> some View {
        let items = Self.visibleItems(phoneLayout: phoneLayout)
        let filing = filingPath.flatMap { model.autoFileNotice(for: $0) != nil ? $0 : nil }
        // Mark Up's Done handed the marks to Claude: that line first (2026-11-17).
        let carry = filingPath.flatMap { model.markupCarryLine(for: $0) }
        return HStack(spacing: theme.space5) {
            ZStack(alignment: .leading) {
                if let carry {
                    MarkupCarryLineView(id: carry.id, line: carry.line).transition(.opacity)
                } else if let filing {
                    AutoFiledLine(path: filing).transition(.opacity)
                } else {
                    Text("\(s.words) \(s.words == 1 ? "word" : "words")").transition(.opacity)
                }
            }
            .animation(Motion.animation(.easeInOut(duration: theme.statusbarNoticeFade), reduced: Motion.systemReduced),
                       value: filing)
            .animation(Motion.animation(.easeInOut(duration: theme.statusbarNoticeFade), reduced: Motion.systemReduced),
                       value: carry?.line)
            if items.contains(.projects) {
                Spacer(minLength: theme.space3)
                if let meta = model.openSheetMeta {
                    ProjectChips(path: meta.path)
                    // "Edited 5 min ago" stays true: the label is read again every minute (against the
                    // clock, not the timeline's minute boundary, which is up to a minute behind).
                    let claude = model.isClaudeWritten(meta.path), editedByYou = model.isClaudeEdited(meta.path)
                    TimelineView(.everyMinute) { _ in
                        if let edited = NoteDates.footer(created: meta.created, edited: meta.mtime, writtenByClaude: claude,
                                                         editedByWriter: editedByYou) {
                            Button { model.openHistory() } label: { Text(edited).touchTarget() }
                                .buttonStyle(.plain)
                                .help(NoteDates.detail(created: meta.created, edited: meta.mtime))
                                .accessibilityLabel(NoteDates.detail(created: meta.created, edited: meta.mtime))
                                .accessibilityHint("Opens document history")
                        }
                    }
                }
                if model.canRetryMeetingNote, let status = model.meetingNoteStatus {
                    // “Couldn't analyze the session ·”, “Summary unavailable ·”: the status, its Try Again a button.
                    Text(status.replacingOccurrences(of: "Try Again", with: "").trimmingCharacters(in: .whitespaces))
                    Button { model.retryMeetingNote() } label: { Text("Try Again").underline().touchTarget() }
                        .buttonStyle(.plain)
                } else if let hint = model.meetingNoteStatus ?? model.journalStatus {
                    Text(hint).help(hint)
                }
                if model.saveState.label != "Saved" {
                    Text(model.saveState.label)
                        .foregroundStyle(saveColor)
                        .help(saveHelp)
                }
            } else {
                Spacer(minLength: 0)
            }
        }
        .font(theme.ui(theme.uiSizeSm).monospacedDigit())
        .foregroundStyle(theme.statusbarFg.color)
        .lineLimit(1)
        .frame(maxHeight: .infinity)
    }

    static func visibleItems(phoneLayout: Bool) -> [Item] {
        phoneLayout ? [.wordCount] : [.wordCount, .projects, .edited, .status]
    }

    private var saveColor: Color {
        if case .failed = model.saveState { return theme.menuDanger.color }
        return theme.statusbarFg.color
    }

    private var saveHelp: String {
        if case .failed(let message) = model.saveState { return message }
        return "Notes save on their own; ⌘S saves now"
    }
}
