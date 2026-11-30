import SwiftUI

/// Note Settings (Claude pane › Options): this note's journal switches,
/// its Granola connection and date tools. Opening it never reads credentials or contacts Granola;
/// folder refresh is an explicit action.
struct NoteSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var retitled: JournalEntryTitles.Result?
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var refreshingFolders = false
    /// The Mac sheet's height (snapshots may show it all).
    var height: CGFloat?

    private var importStyleExplanation: String {
        switch model.granolaImportStyle {
        case .summary: "Claude turns each new meeting transcript into a summary in this note."
        case .journal: model.isCurrentNoteJournal
            ? "Claude writes each new recording as a journal entry in your own words, in that day’s journal note."
            : "Claude writes each new recording as a journal entry in your own words, in this note."
        case .transcript: "Each new meeting is added as the full conversation, with speaker names."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: theme.space1) {
                    Text("Note Settings").font(theme.ui(theme.aiWindowTitleSize, .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(verbatim: noteTitle)
                        .font(theme.ui(theme.uiSizeSm))
                        .foregroundStyle(theme.textMuted.color)
                        .lineLimit(1)
                    if let meta = model.openSheetMeta {
                        Text(NoteDates.label(created: meta.created, edited: meta.mtime, writtenByClaude: model.isClaudeWritten(meta.path),
                                             editedByWriter: model.isClaudeEdited(meta.path)))
                            .font(theme.ui(theme.uiSizeSm))
                            .foregroundStyle(theme.textMuted.color)
                            .help(NoteDates.detail(created: meta.created, edited: meta.mtime))
                        ProjectChips(path: meta.path)
                            .padding(.top, theme.space1)
                    }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding([.horizontal, .top], theme.space5)
            content
        }
        .font(theme.ui(theme.uiSize))
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .background(theme.mainBg.color)
        #if os(macOS)
        .frame(width: theme.settingsWidth, height: height ?? theme.noteSettingsHeight)
        #endif
    }

    private var noteTitle: String {
        guard let meta = model.openSheetMeta else { return "No note open" }
        return meta.title.isEmpty ? "Untitled" : meta.title
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: theme.space5) {
                journal
                provenance
                SectionTitle("Granola")
                    .padding(.top, theme.space6 - theme.space5)
                #if os(macOS)
                Text("Import meetings from a Granola folder into this note.")
                    .foregroundStyle(theme.textMuted.color)
                Picker("Import style", selection: Binding(get: { model.granolaImportStyle }, set: { model.setGranolaImportStyle($0) })) {
                    ForEach(GranolaImportStyle.allCases) { style in Text(style.rawValue).tag(style) }
                }
                .disabled(!model.canFormat || !model.isUsable)
                Text(importStyleExplanation + " Applies to new imports.")
                    .foregroundStyle(theme.textMuted.color)
                if model.granolaImportStyle.usesClaude {
                    Text("Sends the imported transcripts to Claude using your saved connection.")
                        .font(theme.ui(theme.uiSizeSm))
                        .foregroundStyle(theme.textMuted.color)
                    SettingsLink { Text("Configure Claude in Settings…") }
                }
                VStack(alignment: .leading, spacing: theme.space3) {
                    Text("Folder").font(theme.ui(theme.uiSizeSm, .medium))
                    Picker("Granola folder", selection: folderSelection) {
                        Text("None").tag("")
                        if let connection = model.currentNoteConnection, !connection.folderID.isEmpty,
                           !model.granola.folders.contains(where: { $0.id == connection.folderID }) {
                            Text("Connected folder").tag(connection.folderID)
                        }
                        ForEach(model.granola.folders) { folder in
                            Text(folder.name).tag(folder.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .disabled(!model.canFormat || !model.isUsable)
                    HStack(spacing: theme.space3) {
                        Button(refreshingFolders ? "Refreshing…" : "Refresh Folders") {
                            refreshingFolders = true
                            model.granola.refreshKeyState()
                            Task {
                                await model.granola.testConnection()
                                refreshingFolders = false
                            }
                        }
                        .disabled(refreshingFolders || !model.canFormat || !model.isUsable)
                        if refreshingFolders { BusySpinner(label: "Refreshing") }
                    }
                    if let status = model.granola.connectionStatus {
                        Text(status).foregroundStyle(theme.textMuted.color)
                    }
                }
                if let connection = model.currentNoteConnection, !connection.folderID.isEmpty {
                    Text("Starts when connected, including older meetings. Checks again every 15 minutes while JC Pad is open and unlocked.")
                        .font(theme.ui(theme.uiSizeSm))
                        .foregroundStyle(theme.textMuted.color)
                    VStack(alignment: .leading, spacing: theme.space3) {
                        Button(model.granola.pendingNotePaths.contains(connection.path) ? "Backfill Queued"
                               : model.granola.isSyncing ? "Queue Backfill" : "Backfill Older Meetings") {
                            model.backfillCurrentNote()
                        }
                        .help("If a sync is running, backfill starts as soon as it finishes.")
                        .disabled(model.granola.pendingNotePaths.contains(connection.path)
                                  || !model.canFormat || !model.isUsable)
                        Button("Import Transcript…") { model.showTranscriptImport = true }
                            .help("Add a meeting Granola cannot list by pasting its transcript.")
                            .disabled(model.granola.pendingNotePaths.contains(connection.path)
                                      || !model.canFormat || !model.isUsable)
                            .sheet(isPresented: Binding(get: { model.showTranscriptImport },
                                                        set: { model.showTranscriptImport = $0 })) {
                                TranscriptImportSheet(defaultTitle: TranscriptImportSheet.defaultTitle(for: model.outline))
                                    .environment(model)
                                    .environment(\.theme, theme)
                            }
                        if !model.isCurrentNoteJournal {
                            Button("Sort Newest First") { model.reorderCurrentNote(newestFirst: true) }
                                .help("Reorders this note's date sections so the latest session is at the top. Text inside sections is not changed.")
                                .disabled(model.granola.pendingNotePaths.contains(connection.path)
                                          || !model.canFormat || !model.isUsable)
                        }
                        Button("Disconnect") { model.disconnectCurrentNote() }
                            .disabled(!model.canFormat || !model.isUsable)
                    }
                    if let path = model.openSheet?.path, let notice = model.connectionNotices[path] {
                        Text(notice).foregroundStyle(theme.textMuted.color)
                    }
                    if let path = model.openSheet?.path, let status = model.granola.noteStatuses[path] {
                        Text(status).foregroundStyle(theme.textMuted.color)
                    }
                    if let path = model.openSheet?.path, let transcripts = model.granola.transcriptStatuses[path] {
                        Text(transcripts).foregroundStyle(theme.textMuted.color)
                    }
                    Text(model.granolaImportStyle == .journal
                         ? "Backfill restores missing meetings using the selected style and rewrites entries that are still exactly Granola's notes as journal entries. Meetings with a date heading still in this note are otherwise kept as they are. Your writing stays intact."
                         : "Backfill restores missing meetings using the selected style. Meetings with a date heading or Granola link still in this note are kept as they are. Your writing stays intact.")
                        .font(theme.ui(theme.uiSizeSm))
                        .foregroundStyle(theme.textMuted.color)
                }
                if let error = model.noteConnectionError ?? model.granola.lastError {
                    Text(error).foregroundStyle(theme.textPrimary.color)
                }
                if !model.canFormat {
                    Text(model.openSheet == nil ? "Open a note to connect a folder." : "Restore this note from Trash to change its connection.")
                        .foregroundStyle(theme.textMuted.color)
                }
                Text("Each meeting is added once, by date. Your text never changes.")
                    .foregroundStyle(theme.textMuted.color)
                SettingsLink { Text("Granola Key…") }
                if model.hiddenMarginNoteCount > 0 {
                    SectionTitle("Margin notes")
                        .padding(.top, theme.space6 - theme.space5)
                    HStack(spacing: theme.space3) {
                        Text("\(model.hiddenMarginNoteCount) hidden on this note.")
                            .foregroundStyle(theme.textMuted.color)
                        Button("Show Again") { model.restoreHiddenMarginNotes() }
                    }
                }
                #else
                Text("Choose this note's Granola folder and import style in JC Pad on your Mac. Imported content appears here as editable text.")
                    .foregroundStyle(theme.textMuted.color)
                #endif
                NoteCommentsSection()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(theme.space5)
            .controlSize(.small)
        }
    }

    /// Library metadata only (no file changes), so both Mac and iOS can set it; retitling the
    /// entries is the one file change here (one title style for the whole journal).
    private var journal: some View {
        VStack(alignment: .leading, spacing: theme.space3) {
            SectionTitle("Journal")
            Toggle("Use this note as my journal", isOn: Binding(get: { model.isCurrentNoteJournal },
                                                               set: { model.setCurrentNoteAsJournal($0) }))
                .disabled(!model.canFormat || !model.isUsable || model.journalNote == nil)
            Text(Self.journalHint)
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
            if model.isCurrentDailyEntry {
                let style = model.currentEntryDateStyle ?? model.journalNote?.dailyDateStyle ?? .iso
                Button(Self.retitleLabel(style)) { retitled = model.unifyJournalTitles(style: style) }
                    .disabled(!model.isUsable)
                    .padding(.top, theme.space2)
                Text(Self.retitleHint(retitled))
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
            }
        }
    }

    /// "Retitle Every Entry as 09.09.26" (today in the style every entry will take).
    static func retitleLabel(_ style: NoteOutline.DateStyle, today: Date = Date()) -> String {
        "Retitle Every Entry as \(style.heading(for: WrittenDate.day(today)))"
    }

    static func retitleHint(_ result: JournalEntryTitles.Result?) -> String {
        guard let result else { return "Every entry's title becomes its date in this style, and new entries follow it. Entries with their own title keep it." }
        return result.retitled == 0 ? "Every entry already has this title style."
            : "\(result.retitled) of \(result.entries) \(result.entries == 1 ? "entry" : "entries") retitled."
    }

    /// Written by Claude: a kept draft is marked; the owner can mark any note, or make one his.
    private var provenance: some View {
        VStack(alignment: .leading, spacing: theme.space3) {
            Toggle(NoteDates.writtenByClaudeLabel, isOn: Binding(get: { model.isCurrentNoteClaudeWritten },
                                                                 set: { model.setCurrentNoteClaudeWritten($0) }))
                .disabled(!model.canFormat || !model.isUsable || model.claudeNotes == nil)
            Text(Self.claudeHint)
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
        }
    }

    static let claudeHint = "Claude's notes are tagged and left out of Library AI, Insights, margin notes and exports."

    #if os(macOS)
    static let journalHint = "⇧⌘J opens today's entry."
    #else
    static let journalHint = "Journal at the top of the sidebar opens today's entry."
    #endif

    private var folderSelection: Binding<String> {
        Binding(get: { model.currentNoteConnection?.folderID ?? "" }, set: { folderID in
            if folderID.isEmpty { model.disconnectCurrentNote() }
            else { model.connectCurrentNote(folderID: folderID) }
        })
    }
}

/// The open note's “…” menu (title bar on the Mac, toolbar on iOS): the ordered note commands.
struct NoteMoreMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        let sheet = model.isUsable ? model.openSheetMeta : nil
        Menu {
            #if os(macOS)
            // The second right-hand drawer, discoverable from the note itself.
            Button(model.isNotePanelShown ? "Hide Note Panel" : "Show Note Panel") { model.toggleNotePanel() }
                .keyboardShortcut(AppShortcut.notePanel)
                .disabled(!model.canToggleNotePanel)
            Divider()
            #else
            // The Mac's View › Show Margin Notes (⌃⌘M), only while Library AI writes them here.
            if model.libraryAI.enabled {
                Button(model.marginsVisible ? "Hide Margin Notes" : "Show Margin Notes") { model.toggleMarginNotes() }
                    .disabled(!model.isUsable || model.isFocus)
                Divider()
            }
            #endif
            NoteActionsMenu(model: model, sheet: sheet, rowExtras: false,
                            claudeCodePath: model.isUsable && model.isClaudeCodeNoteOpen ? model.openSheet?.path : nil,
                            projectDocumentPath: model.isUsable && model.isProjectHighlightsPageOpen ? model.openSheet?.path : nil)
        } label: {
            #if os(macOS)
            Image(systemName: "ellipsis")
                .font(theme.glyph(theme.floatingIconSize - 1))
                .foregroundStyle(theme.iconFg.color)
                .frame(minWidth: theme.titleIconSize, minHeight: theme.titleIconSize)
                .titleGlyphSurface(hovering: hovering)
            #else
            Image(systemName: "ellipsis.circle")
            #endif
        }
        #if os(macOS)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        #endif
        .help("Note Settings and more")
        .accessibilityLabel("Note Menu")
    }
}

enum NoteMenuAction: String, Identifiable {
    case formatVoice, openBeside, pin, addToProject, move, rename, duplicate, split, share, history, trash
    case sharePDF, notion, personalOS, print, markup, export
    var id: Self { self }
}

struct NoteMenuDescriptor: Identifiable, Equatable {
    enum Role: Equatable { case ordinary, destructive }
    enum Platform: Equatable { case all, macOS, iOS }
    let action: NoteMenuAction
    let title: String
    var role: Role = .ordinary
    var platform: Platform = .all
    var id: NoteMenuAction { action }
    var buttonRole: ButtonRole? { role == .destructive ? .destructive : nil }
}

enum NoteMenuPolicy {
    private static let commands = [
        NoteMenuDescriptor(action: .formatVoice, title: "Format Voice Note"),
        NoteMenuDescriptor(action: .openBeside, title: "Open Beside"),
        NoteMenuDescriptor(action: .pin, title: "Pin Note"),
        NoteMenuDescriptor(action: .addToProject, title: "Add to Project"),
        NoteMenuDescriptor(action: .move, title: "Move to Folder"),
        NoteMenuDescriptor(action: .rename, title: "Rename…"),
        NoteMenuDescriptor(action: .duplicate, title: "Duplicate"),
        NoteMenuDescriptor(action: .split, title: "Split into Notes…"),
        NoteMenuDescriptor(action: .share, title: "Share"),
        NoteMenuDescriptor(action: .history, title: "Show History…"),
        NoteMenuDescriptor(action: .trash, title: "Move to Trash", role: .destructive),
    ]
    private static let shareCommands = [
        NoteMenuDescriptor(action: .sharePDF, title: "Share PDF…"),
        NoteMenuDescriptor(action: .notion, title: "Send to Notion…"),
        NoteMenuDescriptor(action: .personalOS, title: "Send to Personal OS"),
        NoteMenuDescriptor(action: .print, title: "Print…"),
        NoteMenuDescriptor(action: .markup, title: "Print for Markup…", platform: .macOS),
        NoteMenuDescriptor(action: .export, title: "Export…"),
    ]

    /// `beside`: two documents fit (the Mac, wide iOS; default: the Mac only), so Open Beside is offered.
    /// `voiceFormat`: the open note holds a voice memo (`AppModel.canFormatVoiceNote`), so its “…”
    /// menu starts with Format Voice Note (one submenu of the four `VoiceFormat`s, so one entry);
    /// hidden otherwise, never in a row's menu.
    static func actions(rowExtras: Bool, mac: Bool, beside: Bool? = nil, voiceFormat: Bool = false) -> [NoteMenuDescriptor] {
        commands.filter { descriptor in
            (descriptor.action != .formatVoice || (voiceFormat && !rowExtras))
                && (rowExtras || ![.openBeside, .duplicate].contains(descriptor.action))
                && (descriptor.action != .openBeside || (beside ?? mac)) && supports(descriptor.platform, mac: mac)
        }
    }

    /// Format Voice Note's submenu: the four formats, then, after a divider, Label Speakers… while
    /// this device keeps a recording that can be the memo's (`AppModel.canLabelSpeakers`). Inside the
    /// submenu, so the “…” menu's own count does not change.
    enum VoiceItem: Hashable, Identifiable {
        case format(VoiceFormat)
        case labelSpeakers
        var id: Self { self }
        var title: String {
            switch self {
            case .format(let format): format.title
            case .labelSpeakers: "Label Speakers…"
            }
        }
    }

    static func voiceItems(labelSpeakers: Bool) -> [VoiceItem] {
        VoiceFormat.allCases.map(VoiceItem.format) + (labelSpeakers ? [.labelSpeakers] : [])
    }

    static func share(mac: Bool) -> [NoteMenuDescriptor] {
        shareCommands.filter { supports($0.platform, mac: mac) }
    }

    private static func supports(_ platform: NoteMenuDescriptor.Platform, mac: Bool) -> Bool {
        platform == .all || (mac && platform == .macOS) || (!mac && platform == .iOS)
    }
}

/// One ordered note command surface, shared by the toolbar and list rows.
struct NoteActionsMenu: View {
    let model: AppModel
    let sheet: SheetMeta?
    var rowExtras: Bool
    /// The open note is a project's Claude Code note (no library entry): only History, Share PDF,
    /// Print, Send to Notion and Mark Up apply to it; Rename, Move, Pin and the rest stay off.
    var claudeCodePath: String? = nil
    /// The open note is a project's Highlights page (no library entry): Share PDF, Print and History.
    var projectDocumentPath: String? = nil

    /// Open Beside fits (a list row's menu passes its `besideAvailable`; the Mac always).
    var beside = false

    private var documentPath: String? { claudeCodePath ?? projectDocumentPath }

    private var editable: Bool { sheet.map { !$0.isTrashed } ?? false }

    private var descriptors: [NoteMenuDescriptor] {
        // The open note's own menu only (its voice memo is looked for once per text edit).
        let voiceFormat = !rowExtras && sheet != nil && sheet?.path == model.openSheet?.path && model.canFormatVoiceNote
        #if os(macOS)
        return NoteMenuPolicy.actions(rowExtras: rowExtras, mac: true, voiceFormat: voiceFormat)
        #else
        return NoteMenuPolicy.actions(rowExtras: rowExtras, mac: false, beside: beside, voiceFormat: voiceFormat)
        #endif
    }

    var body: some View {
        ForEach(descriptors) { descriptor in
            command(descriptor)
            if (descriptor.action == .rename && !rowExtras) || descriptor.action == .duplicate || descriptor.action == .history
                || descriptor.action == .formatVoice { Divider() }
        }
    }

    @ViewBuilder
    private func command(_ descriptor: NoteMenuDescriptor) -> some View {
        switch descriptor.action {
        case .formatVoice:
            Menu(descriptor.title) {
                ForEach(NoteMenuPolicy.voiceItems(labelSpeakers: model.canLabelSpeakers)) { item in
                    switch item {
                    case .format(let format):
                        Button(item.title) { model.formatVoiceNote(format) }
                    case .labelSpeakers:
                        Divider()
                        Button(item.title) { model.openLabelSpeakers() }
                            .disabled(model.speakerLabels != nil)
                    }
                }
            }
            .disabled(model.isFormattingVoiceNote)
        case .openBeside:
            Button(descriptor.title) { if let sheet { model.openBeside(sheet.path) } }
                .disabled(sheet == nil || model.openSheet?.path == sheet?.path)
        case .pin:
            Button(sheet.map(model.isPinned) == true ? "Unpin Note" : descriptor.title) { if let sheet { model.togglePin(sheet) } }
                .disabled(!editable || model.notePins == nil)
        case .addToProject: AddToProjectMenu(model: model, sheet: sheet).disabled(!editable)
        case .move: MoveNoteMenu(model: model, sheet: sheet).disabled(!editable)
        case .rename: Button(descriptor.title) { if let sheet { model.rename(sheet) } }.disabled(!editable)
        case .duplicate: Button(descriptor.title) { if let sheet { model.duplicate(sheet) } }.disabled(!editable)
        case .split: Button(descriptor.title) { if let sheet { model.prepareSplit(sheet) } }.disabled(!editable)
        case .share: shareMenu(descriptor.title)
        case .history: Button(descriptor.title) { withOpenSheet { model.openHistory() } }.disabled(sheet == nil && documentPath == nil)
        case .trash:
            Button(descriptor.title, role: descriptor.buttonRole) { if let sheet { model.moveToTrash(sheet) } }.disabled(!editable)
        case .sharePDF, .notion, .personalOS, .print, .markup, .export: EmptyView()
        }
    }

    private func shareMenu(_ title: String) -> some View {
        Menu(title) {
            #if os(macOS)
            let share = NoteMenuPolicy.share(mac: true)
            #else
            let share = NoteMenuPolicy.share(mac: false)
            #endif
            // Share PDF… and Print… are not offered while marking up (the Mark Up bar keeps its own menu).
            ForEach(share.filter { ($0.action != .print && $0.action != .sharePDF) || !model.isMarkingUp }) { descriptor in
                shareCommand(descriptor)
            }
        }
    }

    /// Share PDF…: any note (ordinary, Claude Code research note, or project Highlights page) with
    /// words or Pencil ink, downloaded, while not preparing another PDF share.
    private var canSharePDF: Bool {
        guard !model.pdfShare.isPreparing else { return false }
        if let sheet { return model.canShareNotePDF(sheet) }
        if let documentPath { return model.canShareProjectDocumentPDF(documentPath) }
        return false
    }

    /// Print…: the open note when it has something in it; another row's note when its text,
    /// downloaded, has.
    private var canPrint: Bool {
        guard let sheet else { return documentPath != nil && model.canPrintCurrentNote }
        guard sheet.path != model.openSheet?.path else { return model.canPrintCurrentNote }
        return model.isUsable && sheet.contentAvailable && sheet.content.contains { !$0.isWhitespace }
    }

    @ViewBuilder
    private func shareCommand(_ descriptor: NoteMenuDescriptor) -> some View {
        switch descriptor.action {
        case .sharePDF:
            Button(descriptor.title) {
                if let sheet { model.shareNotePDF(sheet) }
                else if let documentPath { model.shareProjectDocumentPDF(documentPath) }
            }
            .disabled(!canSharePDF)
        case .notion:
            // A project's Claude Code note too (`AppModel.notionNote`); a note in the Trash never.
            Button(descriptor.title) { withOpenSheet { model.sendCurrentNoteToNotion() } }.disabled(!editable && claudeCodePath == nil)
        case .personalOS:
            Button(descriptor.title) { withOpenSheet { model.sendSelectionToPersonalOS() } }
                .disabled(!editable || sheet?.path != model.openSheet?.path || !model.canSendToPersonalOS)
        case .print:
            Button(descriptor.title) { withOpenSheet { model.printCurrentNote() } }.disabled(!canPrint)
        case .markup:
            // The Mac only: on iOS, Mark Up is the note bar's own button, never a second “Share” entry (2026-11-14).
            #if os(macOS)
            Button(descriptor.title) { withOpenSheet { model.printCurrentNoteForMarkup() } }.disabled(!editable && claudeCodePath == nil)
            #else
            EmptyView()
            #endif
        case .export:
            Button(descriptor.title) { withOpenSheet { model.exportCurrentNote() } }.disabled(!editable)
        default: EmptyView()
        }
    }

    private func withOpenSheet(_ action: () -> Void) {
        if sheet == nil, let documentPath, model.openSheet?.path == documentPath { return action() }
        guard let sheet else { return }
        if model.openSheet?.path != sheet.path { model.openFromDrawer(sheet.path) }
        action()
    }
}


/// Move to Folder: “No Folder” (the library root; disabled for a note that has none) and every
/// folder the owner sees (a note lives in exactly one). One menu for the File menu, the note's “…”
/// and the list's rows. Takes the model directly: the menu bar's commands have no SwiftUI
/// environment, and reading `@Environment(AppModel.self)` there traps at launch (build 60).
struct MoveNoteMenu: View {
    let model: AppModel
    let sheet: SheetMeta?

    var body: some View {
        Menu("Move to Folder") {
            if let sheet {
                Button(GroupID.noFolderName) { model.move(sheet, to: GroupID.inbox) }
                    .disabled(GroupID.isNoFolder(sheet.group))
                ForEach(model.moveTargets, id: \.path) { folder in
                    Button(GroupID.displayPath(folder.path) ?? folder.name) { model.move(sheet, to: folder.path) }
                        .disabled(folder.path == sheet.group)
                }
            }
        }
    }
}
