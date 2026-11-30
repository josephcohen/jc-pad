import SwiftUI
import SelfDriveKit
#if os(macOS)
import AppKit
#endif

/// The Settings panes, in order. The Mac shows one at a time and reopens the last one.
enum SettingsPane: String, CaseIterable, Identifiable {
    case general, writing, privacy, claude, notion, granola, personalOS

    static let storageKey = "ecpad.settingsPane"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .writing: "Writing"
        case .privacy: "Privacy"
        case .claude: "Claude"
        case .notion: "Notion"
        case .granola: "Granola"
        case .personalOS: "Personal OS"
        }
    }

    /// Monochrome SF Symbols for the Mac Settings toolbar.
    var symbol: String {
        switch self {
        case .general: "info.circle"
        case .writing: "textformat"
        case .privacy: "lock"
        case .claude: "sparkles"
        case .notion: "doc.text"
        case .granola: "waveform"
        case .personalOS: "person.crop.circle"
        }
    }

    /// Desired full window height. Leave room for the Settings toolbar and menu bar so the
    /// window always starts inside the current screen's visible frame.
    func idealHeight(visibleScreenHeight: CGFloat) -> CGFloat {
        let preferred: CGFloat = switch self {
        case .general: 420
        case .privacy: 520
        case .notion: 560
        case .writing, .claude, .granola, .personalOS: 720
        }
        return min(preferred, max(420, visibleScreenHeight - 100))
    }
}

/// Presentation-only folder rows. Granola's folders endpoint exposes no meeting count or creation
/// date, so duplicate names use a quiet suffix from the stable opaque folder id.
struct GranolaFolderChoices {
    struct Row: Identifiable {
        var folder: GranolaFolder
        var detail: String?
        var id: String { folder.id }
    }

    let rows: [Row]

    init(folders: [GranolaFolder]) {
        let counts = Dictionary(grouping: folders) { Self.searchKey($0.name) }.mapValues(\.count)
        rows = folders.map { folder in
            let duplicate = counts[Self.searchKey(folder.name), default: 0] > 1
            return Row(folder: folder, detail: duplicate ? "ID …\(folder.id.suffix(4))" : nil)
        }
    }

    func filtered(by query: String) -> [Row] {
        let needle = Self.searchKey(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !needle.isEmpty else { return rows }
        return rows.filter { row in
            Self.searchKey(row.folder.name).contains(needle) || Self.searchKey(row.folder.id).contains(needle)
        }
    }

    private static func searchKey(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }
}

/// Settings: General, Writing, Privacy, Claude, Notion, Granola, Personal OS. Mac: the Settings scene (⌘,) as a
/// pane per tab, resizable and scrolling within the visible screen. iOS: one form in a sheet from the
/// drawer's "…" menu with a Done button.
struct SettingsView: View {
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SettingsPane.storageKey) private var pane = SettingsPane.writing
    /// Off in offscreen snapshot tests, which must never touch the Keychain.
    var refreshesKey = true

    var body: some View {
        #if os(macOS)
        let visibleHeight = NSScreen.main?.visibleFrame.height ?? 820
        TabView(selection: $pane) {
            ForEach(SettingsPane.allCases) { pane in
                SettingsForm(panes: [pane], refreshesKey: refreshesKey)
                    .tabItem { Label(pane.title, systemImage: pane.symbol) }
                    .tag(pane)
            }
        }
        .frame(minWidth: theme.settingsWidth, idealWidth: theme.settingsWidth,
               minHeight: theme.settingsMinHeight - 100,
               idealHeight: pane.idealHeight(visibleScreenHeight: visibleHeight) - 100)
        .background(SettingsWindowBounds(
            pane: pane,
            minimumSize: NSSize(width: theme.settingsWidth, height: theme.settingsMinHeight)
        ))
        #else
        NavigationStack {
            SettingsForm(panes: SettingsPane.allCases, refreshesKey: refreshesKey)
                .navigationTitle("Settings")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
        }
        #endif
    }
}

private struct SettingsPaneHeadersKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// Off on the Mac, where each Settings pane is its own tab whose toolbar already names it.
    var settingsPaneHeaders: Bool {
        get { self[SettingsPaneHeadersKey.self] }
        set { self[SettingsPaneHeadersKey.self] = newValue }
    }
}

/// A section header that says its pane's name: shown where every pane shares one form (iOS),
/// left out where the pane is its own tab (Mac), so the name is said once (2026-11-14).
struct PaneSectionHeader: View {
    @Environment(\.settingsPaneHeaders) private var shows
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        if shows { Text(title) }
    }
}

/// The sections of `panes` in one grouped form. Row labels are in sentence case (as System
/// Settings), buttons and menu items in Title Case.
struct SettingsForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var keyDraft = ""
    @State private var folderQuery = ""
    let panes: [SettingsPane]
    var refreshesKey = true

    private var importStyleExplanation: String {
        switch model.granola.importStyle {
        case .summary: "New individual meeting notes contain Claude summaries. Full transcripts are sent to your saved Claude connection."
        case .journal: "Claude writes each new recording as a journal entry in your own words. Full transcripts are sent to your saved Claude connection."
        case .transcript: "New individual meeting notes contain the full transcript."
        }
    }

    #if os(macOS)
    static let privacyFooter = "Locks EC Pad at launch and after \(Int(AppSettings.relockAfter / 60)) minutes away. Sync keeps running while EC Pad is locked."
    #else
    static let privacyFooter = "Locks EC Pad at launch and after \(Int(AppSettings.relockAfter / 60)) minutes away."
    #endif

    #if os(macOS)
    static let writingFooter = "⌃⌘T keeps your line at one height. ⌃⌘P dims all but the line, sentence or paragraph."
    #else
    static let writingFooter = "Typewriter Scrolling keeps your line at one height. Focus On dims all but the line, sentence or paragraph."
    #endif

    var body: some View {
        @Bindable var granola = model.granola
        Form {
            if panes.contains(.general) {
            Section {
                AppVersionLabel()
                LibraryLocationRows()
                AcknowledgementsRow()
            } header: {
                PaneSectionHeader("General")
            }
            SelfDriveSettingsSection(session: ECPadSelfDrive.shared)
            }
            if panes.contains(.writing) {
            Section {
                #if os(macOS)
                LoginItemRows(loginItem: model.loginItem, readsStatus: refreshesKey)
                #endif
                Toggle("Typewriter scrolling", isOn: Binding(get: { model.typewriterScrolling }, set: { model.typewriterScrolling = $0 }))
                Picker("Position", selection: Binding(get: { model.typewriterPosition }, set: { model.typewriterPosition = $0 })) {
                    ForEach(TypewriterPosition.allCases) { Text($0.label).tag($0) }
                }
                .disabled(!model.typewriterScrolling)
                Picker("Focus on", selection: Binding(get: { model.focusUnit }, set: { model.focusUnit = $0 })) {
                    ForEach(FocusUnit.allCases) { Text($0.label).tag($0) }
                }
                Picker("Appearance", selection: Binding(get: { model.themeMode }, set: { model.themeMode = $0 })) {
                    ForEach(ThemeMode.allCases) { Text($0.label).tag($0) }
                }
            } header: {
                PaneSectionHeader("Writing")
            } footer: {
                Text(Self.writingFooter)
                    .foregroundStyle(theme.textMuted.color)
            }
            TextSettingsSection()
            HighlightsSettingsSection()
            }
            if panes.contains(.privacy) {
            Section {
                PrivacyRows(footer: Self.privacyFooter)
            } header: {
                PaneSectionHeader("Privacy")
            }
            VoiceprintSettingsSection()
            }
            if panes.contains(.claude) { AISettingsSection() }
            if panes.contains(.notion) { NotionSettingsSection() }
            if panes.contains(.granola) {
            #if os(macOS)
            Section {
                HStack {
                    SecureField("Granola API key", text: $keyDraft, prompt: Text(granola.hasKey ? "Saved in Keychain" : "Paste key"))
                        .textContentType(.password)
                    Button("Save") { granola.setKey(keyDraft); keyDraft = "" }
                        .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                    if granola.hasKey {
                        Button("Remove") { granola.setKey("") }
                    }
                }
                HStack {
                    Button("Test Connection") { Task { await granola.testConnection() } }
                        .disabled(!granola.hasKey)
                    if let status = granola.connectionStatus {
                        Text(status).foregroundStyle(theme.textMuted.color)
                    }
                }
            } header: {
                PaneSectionHeader("Granola")
            }
            Section {
                if granola.folders.isEmpty {
                    Text(granola.hasKey ? "Test the connection to list your Granola folders." : "Add a key to list your Granola folders.")
                        .foregroundStyle(theme.textMuted.color)
                } else {
                    GranolaFolderList(folders: granola.folders, selection: $granola.allowedFolderIDs,
                                      query: $folderQuery)
                }
            } header: {
                Text("Folders to sync")
            } footer: {
                Text("Choose folders for individual meeting notes. To collect transcripts in any existing note, open its note panel and choose Options.")
                    .foregroundStyle(theme.textMuted.color)
            }
            if !granola.therapyFolderID.isEmpty && model.noteConnections?.records.contains(where: \.usesTherapyLedger) != true {
            Section {
                Picker("Folder", selection: $granola.therapyFolderID) {
                    Text("None").tag("")
                    if !granola.therapyFolderID.isEmpty && !granola.folders.contains(where: { $0.id == granola.therapyFolderID }) {
                        Text("Saved folder").tag(granola.therapyFolderID)
                    }
                    ForEach(granola.folders) { folder in Text(folder.name).tag(folder.id) }
                }
                if let status = granola.therapyStatus {
                    Text(status).foregroundStyle(theme.textMuted.color)
                }
            } header: {
                Text("Existing collection")
            } footer: {
                Text("Your existing folder connection keeps working here. For new connections, open any note’s Options in the note panel; it collects all available transcripts with date and meeting-title headings.")
                    .foregroundStyle(theme.textMuted.color)
            }
            }
            Section {
                Picker("Import style", selection: $granola.importStyle) {
                    ForEach(GranolaImportStyle.allCases) { style in Text(style.rawValue).tag(style) }
                }
                Text(importStyleExplanation)
                    .foregroundStyle(theme.textMuted.color)
                if granola.importStyle.usesClaude {
                    Text("Set up Claude in the Claude section above. Existing notes keep their import style.")
                        .foregroundStyle(theme.textMuted.color)
                }
                HStack {
                    Button(granola.isSyncing ? "Syncing…" : "Sync Now") { model.syncGranola() }
                        .disabled(granola.isSyncing || !granola.hasKey || (granola.allowedFolderIDs.isEmpty && granola.therapyFolderID.isEmpty && model.noteConnections?.active.isEmpty != false) || !model.isUsable)
                    if granola.isSyncing { BusySpinner() }
                    Spacer()
                    if let error = granola.lastError {
                        Text(error).foregroundStyle(theme.menuDanger.color)
                    } else if let last = granola.lastSync {
                        Text("Last synced \(MarkdownText.relativeTime(last).lowercased())").foregroundStyle(theme.textMuted.color)
                    }
                }
            } footer: {
                Text("Individual meetings land in the Granola folder. Notes you edit or delete there are left alone. Connections configured within a note use that note’s import style.")
                    .foregroundStyle(theme.textMuted.color)
            }
            #else
            Section {
                Text("Granola sync runs in EC Pad on your Mac. Synced meetings appear in the Granola folder.")
                    .foregroundStyle(theme.textMuted.color)
            } header: {
                PaneSectionHeader("Granola")
            }
            #endif
            }
            if panes.contains(.personalOS) { PersonalOSSettingsSection(); ReadLaterSettingsSection(); PersonalOSActivitiesSection() }
        }
        .formStyle(.grouped)
        .environment(\.settingsPaneHeaders, panes.count > 1)
        .onAppear { if refreshesKey && panes.contains(.granola) { model.granola.refreshKeyState() } }
        .task { if panes.contains(.general) { await model.refreshOnDeviceLibraryStatus() } }
        .font(theme.ui(theme.uiSize))
        .tint(theme.accent.color)
        .scrollContentBackground(.hidden)
        .background(theme.mainBg.color)
        #if os(macOS)
        .frame(minWidth: theme.settingsWidth, maxWidth: .infinity, maxHeight: .infinity)
        #endif
    }
}

#if os(macOS)
/// Makes the system Settings scene genuinely resizable while retaining familiar per-pane starting
/// heights. The maximum follows the screen containing the window, including smaller laptop screens.
private struct SettingsWindowBounds: NSViewRepresentable {
    let pane: SettingsPane
    let minimumSize: NSSize

    final class Coordinator {
        var pane: SettingsPane?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { [weak view] in
            guard let window = view?.window else { return }
            let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1_440, height: 900)
            window.styleMask.insert(.resizable)
            window.minSize = minimumSize
            window.maxSize = NSSize(width: 10_000, height: visible.height)

            guard context.coordinator.pane != pane else { return }
            context.coordinator.pane = pane
            let height = pane.idealHeight(visibleScreenHeight: visible.height)
            var frame = window.frame
            frame.origin.y += frame.height - height
            frame.size.width = max(frame.width, minimumSize.width)
            frame.size.height = height
            frame.origin.x = min(max(frame.origin.x, visible.minX), visible.maxX - frame.width)
            frame.origin.y = min(max(frame.origin.y, visible.minY), visible.maxY - frame.height)
            window.setFrame(frame, display: true)
        }
    }
}
#endif

#if os(macOS)
/// A bounded folder chooser nested inside the outer scrolling Settings form.
struct GranolaFolderList: View {
    @Environment(\.theme) private var theme
    let folders: [GranolaFolder]
    @Binding var selection: Set<String>
    @Binding var query: String

    private var choices: GranolaFolderChoices { GranolaFolderChoices(folders: folders) }
    private var rows: [GranolaFolderChoices.Row] { choices.filtered(by: query) }
    private var visibleIDs: Set<String> { Set(rows.map(\.folder.id)) }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space2) {
            if folders.count > 10 {
                TextField("Search folders", text: $query)
                    .textFieldStyle(.roundedBorder)
            }
            HStack(spacing: theme.space3) {
                Button("Select All") { selection.formUnion(visibleIDs) }
                    .disabled(visibleIDs.isSubset(of: selection))
                Button("Select None") { selection.subtract(visibleIDs) }
                    .disabled(selection.isDisjoint(with: visibleIDs))
                Spacer()
                if !query.isEmpty {
                    Text("\(rows.count) found")
                        .foregroundStyle(theme.textMuted.color)
                }
            }
            .controlSize(.small)

            if rows.isEmpty {
                Text("No matching folders")
                    .foregroundStyle(theme.textMuted.color)
                    .frame(maxWidth: .infinity, minHeight: theme.drawerRowHeight)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            Toggle(isOn: Binding(
                                get: { selection.contains(row.folder.id) },
                                set: { on in
                                    if on { selection.insert(row.folder.id) } else { selection.remove(row.folder.id) }
                                })) {
                                HStack(spacing: theme.space2) {
                                    Text(row.folder.name).lineLimit(1)
                                    if let detail = row.detail {
                                        Text(detail)
                                            .foregroundStyle(theme.textMuted.color)
                                            .font(theme.ui(theme.uiSizeSm))
                                    }
                                    Spacer(minLength: 0)
                                }
                            }
                            .padding(.horizontal, theme.space3)
                            .frame(minHeight: theme.drawerRowHeight)
                            .accessibilityLabel(row.detail.map { "\(row.folder.name), \($0)" } ?? row.folder.name)
                            if index < rows.count - 1 { Divider().padding(.leading, theme.space3) }
                        }
                    }
                }
                .frame(height: min(theme.settingsFolderListMaxHeight,
                                   CGFloat(rows.count) * theme.drawerRowHeight))
            }
        }
    }
}
#endif

/// ⌃⌘G: pick a synced meeting; a link to it goes in at the caret.
/// "Add Granola Meeting" / "Insert Granola Meeting" (Mac and iPhone/iPad): the account's
/// meetings from the Granola API (`GranolaMeetingBrowser`), newest first, with a title search and
/// Load More. A meeting already in the library is checked and linked or added as it is; any other
/// is brought in by the meeting import first.
struct GranolaPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    var onPicked: () -> Void = {}
    @State private var highlighted = 0
    @State private var query = ""

    private var browser: GranolaMeetingBrowser { model.granola.browser }

    var body: some View {
        let rows = browser.rows(query: query, ledger: model.granola.ledger)
        VStack(alignment: .leading, spacing: 0) {
            Text(model.granolaPickerTarget == .caret ? "Insert Granola Meeting" : "Add Granola Meeting")
                .font(theme.ui(theme.uiSizeTitle, .medium))
                .foregroundStyle(theme.textPrimary.color)
                .padding(theme.space5)
            if browser.state != .noKey {
                TextField("Search meetings", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal, theme.space5)
                    .padding(.bottom, theme.space3)
                    .onChange(of: query) { highlighted = 0 }
                    // The field keeps focus: ↑/↓ walk the list and Return picks.
                    .onKeyPress(.downArrow) { highlighted = min(highlighted + 1, max(rows.count - 1, 0)); return .handled }
                    .onKeyPress(.upArrow) { highlighted = max(highlighted - 1, 0); return .handled }
                    .onSubmit { if rows.indices.contains(highlighted) { pick(rows[highlighted]) } }
            }
            content(rows)
            footer(rows)
        }
        .background(theme.mainBg.color)
        .frame(width: theme.searchWidth, height: theme.searchHeight)
        .task { await model.granola.openMeetingBrowser() }
    }

    @ViewBuilder
    private func content(_ rows: [GranolaMeetingBrowser.Row]) -> some View {
        switch browser.state {
        case .noKey:
            quiet("Add your Granola key in Settings")
            Spacer()
        case .failed(let message):
            VStack(alignment: .leading, spacing: theme.space3) {
                Text(message)
                    .font(theme.ui(theme.uiSize))
                    .foregroundStyle(theme.textMuted.color)
                Button("Retry") { Task { await model.granola.openMeetingBrowser() } }
            }
            .padding(.horizontal, theme.space5)
            Spacer()
        case .idle, .loading:
            HStack(spacing: theme.space3) {
                BusySpinner(label: "Loading meetings")
                Text("Loading meetings…")
                    .font(theme.ui(theme.uiSize))
                    .foregroundStyle(theme.textMuted.color)
            }
            .padding(.horizontal, theme.space5)
            Spacer()
        case .ready where rows.isEmpty && !browser.hasMore:
            quiet(query.isEmpty ? "No meetings in Granola yet." : "No loaded meetings match “\(query)”.")
            Spacer()
        case .ready:
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                        rowView(row, highlighted: i == highlighted)
                            .onHover { if $0 { highlighted = i } }
                            .onTapGesture { pick(row) }
                    }
                    if browser.hasMore {
                        HStack(spacing: theme.space3) {
                            if browser.isLoadingMore {
                                BusySpinner(label: "Loading more meetings")
                            } else {
                                Button("Load More") { Task { await model.granola.loadMoreMeetings() } }
                            }
                            if let error = browser.moreError {
                                Text(error).foregroundStyle(theme.textMuted.color).lineLimit(1)
                            }
                            Spacer()
                        }
                        .font(theme.ui(theme.uiSize))
                        .padding(.horizontal, theme.drawerRowPadX)
                        .frame(height: theme.drawerRowHeight)
                    }
                }
                .padding(.horizontal, theme.drawerInset)
            }
        }
    }

    private func rowView(_ row: GranolaMeetingBrowser.Row, highlighted: Bool) -> some View {
        HStack(spacing: theme.space3) {
            Image(systemName: "checkmark")
                .foregroundStyle(theme.textMuted.color)
                .opacity(row.isImported ? 1 : 0)
                .accessibilityHidden(true)
            Text(row.title).lineLimit(1)
            Spacer()
            Text(verbatim: [row.date.map { GranolaSync.day($0, .current) }, row.folder].compactMap { $0 }.joined(separator: " · "))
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
        .accessibilityLabel(row.isImported ? row.title + ", in your library" : row.title)
        .accessibilityAddTraits(highlighted ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder
    private func footer(_ rows: [GranolaMeetingBrowser.Row]) -> some View {
        if model.granolaPickerTarget == .caret {
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Insert") { if rows.indices.contains(highlighted) { pick(rows[highlighted]) } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(rows.isEmpty)
            }
            .padding(theme.space5)
        } else {
            #if os(iOS)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(theme.space5)
            #endif
        }
    }

    private func quiet(_ text: String) -> some View {
        Text(text)
            .font(theme.ui(theme.uiSize))
            .foregroundStyle(theme.textMuted.color)
            .padding(.horizontal, theme.space5)
    }

    private func pick(_ row: GranolaMeetingBrowser.Row) {
        model.pickGranolaMeeting(id: row.id)
        onPicked()
        dismiss()
    }
}

/// A small indeterminate spinner beside a button while its work runs (gray, never a hue).
struct BusySpinner: View {
    @Environment(\.theme) private var theme
    var label = "Working"

    var body: some View {
        ProgressView()
            .controlSize(.small)
            .tint(theme.textMuted.color)
            .accessibilityLabel(label)
    }
}

#if os(macOS)
/// Settings › Writing (Mac), first rows: Open at Login, with the system's status in plain words and
/// a way to System Settings when it still needs approval there.
struct LoginItemRows: View {
    @Environment(\.theme) private var theme
    let loginItem: LoginItem
    /// Off in offscreen snapshot tests, which must never ask ServiceManagement.
    var readsStatus = true

    var body: some View {
        Toggle("Open at login", isOn: Binding(get: { loginItem.isOn }, set: { loginItem.setOn($0) }))
            .disabled(loginItem.status == .unavailable)
            .onAppear { if readsStatus { loginItem.refresh() } }
            // Back from System Settings: show what was approved or turned off there.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                if readsStatus { loginItem.refresh() }
            }
        if let note = loginItem.note {
            HStack {
                Text(note)
                    .foregroundStyle(theme.textMuted.color)
                    .font(theme.ui(theme.uiSizeSm))
                Spacer()
                if loginItem.status == .needsApproval {
                    Button("Open Login Items…") { loginItem.openLoginItemsSettings() }
                        .controlSize(.small)
                }
            }
        }
    }
}
#endif


/// Settings › Privacy: the lock toggle, how it opens (the system's Touch ID / Face ID or an EC Pad
/// password) and the password fields. Turning the lock off, leaving the password or changing it
/// asks for the password first; the system method asks the system.
/// Settings › Writing › Highlights: every highlight is also saved as Markdown in the library's
/// `Highlights/` folder (on by default; Save All on the Highlights page works either way).
struct HighlightsSettingsSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    static let footer = "Each passage you highlight in Mark Up or in a book is added to a note for its source in the Highlights folder. Library AI, Insights and project synthesis leave these notes out."

    var body: some View {
        Section {
            Toggle("Save highlights to the Highlights folder", isOn: Binding(get: { model.highlightNotes.autoSave },
                                                                             set: { model.highlightNotes.autoSave = $0 }))
        } header: {
            Text("Highlights")
        } footer: {
            Text(Self.footer)
                .foregroundStyle(theme.textMuted.color)
        }
    }
}

struct PrivacyRows: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let footer: String
    @State private var current = ""
    @State private var new = ""
    @State private var verify = ""
    @State private var editingPassword = false
    /// A password prompt for turning the lock off or going back to the system method.
    @State private var confirm: Confirmation?
    @State private var confirmText = ""

    private enum Confirmation: Identifiable {
        case turnOff, useSystem
        var id: Int { self == .turnOff ? 0 : 1 }
        @MainActor var title: String { self == .turnOff ? "Turn Off the Lock" : "Unlock with \(AppLock.biometryName) Instead" }
    }

    private var lock: AppLock { model.lock }

    var body: some View {
        Toggle(lock.label, isOn: Binding(get: { lock.isEnabled }, set: { on in
            if !on && lock.usesPassword { confirm = .turnOff } else { lock.setEnabled(on) }
        }))
        Picker("Unlock with", selection: Binding(get: { lock.method }, set: { choice in
            switch choice {
            case .system: if lock.hasPassword { confirm = .useSystem } else { lock.useSystemUnlock() }
            case .password: editingPassword = true   // the method switches once a password is set
            }
        })) {
            Text(AppLock.biometryName).tag(LockMethod.system)
            Text("EC Pad password").tag(LockMethod.password)
        }
        if lock.usesPassword && !editingPassword {
            Button("Change Password…") { editingPassword = true }
        }
        if editingPassword || (lock.method == .password && !lock.hasPassword) {
            passwordFields
        }
        if let message = lock.message, !lock.isLocked {
            Text(message).foregroundStyle(theme.textMuted.color).font(theme.ui(theme.uiSizeSm))
        }
        Text(footer + (lock.usesPassword ? " Only the EC Pad password opens it; \(AppLock.biometryName) and your account password do not." : ""))
            .foregroundStyle(theme.textMuted.color)
            .font(theme.ui(theme.uiSizeSm))
        .alert(confirm?.title ?? "", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil; confirmText = "" } }),
               presenting: confirm) { which in
            SecureField("EC Pad password", text: $confirmText)
            Button(which == .turnOff ? "Turn Off" : "Switch") {
                switch which {
                case .turnOff: lock.setEnabled(false, password: confirmText)
                case .useSystem: lock.useSystemUnlock(password: confirmText)
                }
                confirmText = ""
            }
            Button("Cancel", role: .cancel) { confirmText = "" }
        } message: { _ in
            Text("Enter your EC Pad password.")
        }
    }

    @ViewBuilder private var passwordFields: some View {
        if lock.hasPassword {
            SecureField("Current password", text: $current).textContentType(.password)
        }
        SecureField(lock.hasPassword ? "New password" : "Password", text: $new).textContentType(.newPassword)
        SecureField("Verify", text: $verify).textContentType(.newPassword)
        HStack {
            Button(lock.hasPassword ? "Change Password" : "Set Password") {
                guard new == verify else { return }
                if lock.setPassword(new, current: lock.hasPassword ? current : nil) { reset() }
            }
            .disabled(new.count < LockPassword.minimumLength || new != verify || (lock.hasPassword && current.isEmpty))
            if lock.hasPassword || editingPassword {
                Button("Cancel") { reset() }
            }
        }
        if !new.isEmpty && !verify.isEmpty && new != verify {
            Text("The passwords don't match.").foregroundStyle(theme.textMuted.color).font(theme.ui(theme.uiSizeSm))
        }
    }

    private func reset() {
        current = ""
        new = ""
        verify = ""
        editingPassword = false
    }
}

/// Where the library lives (iCloud Drive › EC Pad, On My iPhone / iPad, or a picked folder) and the
/// ways to change it: Mac Change… and Move Library to iCloud…; iPhone and iPad the iCloud library,
/// a folder in iCloud Drive or the device's own folder.
private struct LibraryLocationRows: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        LabeledContent("Library") {
            Text(verbatim: label)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        #if os(macOS)
        HStack {
            Button("Change…") { model.chooseLibrary() }
            if model.libraryLocationKind == .folder && !model.showCloudLibraryBanner && !model.cloudLibraryUnavailable {
                Button("Move Library to iCloud…") { model.prepareMoveLibraryToICloud() }
            }
            if model.libraryLocationKind == .folder && model.showCloudLibraryBanner {
                Button("Use iCloud Library") { model.useICloudLibrary() }
            }
        }
        #else
        if model.showsOnDeviceLibraryRecovery {
            VStack(alignment: .leading, spacing: theme.space2) {
                Text(model.onDeviceLibraryStatusText)
                    .foregroundStyle(theme.textMuted.color)
                HStack {
                    Button("Bring Them") { model.bringOnDeviceLibraryIntoICloud() }
                    Button("Delete Them", role: .destructive) { model.requestDeleteOnDeviceLibrary() }
                }
            }
            .accessibilityIdentifier("on-device-library-recovery")
        }
        if model.libraryLocationKind != .iCloud && !model.cloudLibraryUnavailable {
            Button("Use iCloud Library") { model.useICloudLibrary() }
        }
        Button("Use a Folder in iCloud Drive…") {
            // One sheet at a time: Settings closes, then the folder picker opens from the root view.
            model.showSettings = false
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(450))
                model.showFolderPicker = true
            }
        }
        if !model.isUsingAppDocuments {
            Button("Use \(Self.onDevice)") { model.useAppDocuments() }
        }
        #endif
        if model.cloudLibraryUnavailable {
            Text("Turn on iCloud Drive to sync EC Pad")
                .foregroundStyle(theme.textMuted.color)
        }
    }

    private var label: String {
        #if os(iOS)
        if model.libraryLocationKind != .iCloud {
            if model.isUsingAppDocuments { return Self.onDevice }
            return model.libraryURL?.lastPathComponent ?? "None"
        }
        #endif
        return model.libraryLocationLabel
    }

    #if os(iOS)
    private static var onDevice: String { UIDevice.current.userInterfaceIdiom == .pad ? "On My iPad" : "On My iPhone" }
    #endif
}
