import SwiftUI

/// Personal OS: one origin shared by dating-journal sync and capture (capture already
/// falls back to the paired origin). Rendering never reads the capture token; only
/// Save Token, Test Connection and sends touch it.
struct PersonalOSSettingsSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var origin = ""
    @State private var code = ""
    @State private var token = ""

    var body: some View {
        let connector = model.datingExport
        let capture = model.personalOSCapture
        Section {
            #if os(macOS)
            TextField("Personal OS HTTPS origin", text: $origin, prompt: Text(verbatim: "your-personal-os.example"))
                .onAppear { origin = capture.origin }
                .onSubmit { if let saved = capture.setOrigin(origin) { origin = saved } }
            // Dating journals
            SecureField("One-time pairing code", text: $code)
            Button(connector.connected ? "Pair Again" : "Pair with Personal OS") {
                connector.pair(origin: origin, code: code); code = ""
            }
            .disabled(!model.isUsable || connector.working || code.isEmpty)
            if !connector.connected {
                Text(Self.automaticUnpairedHint).foregroundStyle(theme.textMuted.color)
            }
            let automatic = connector.automaticSheets
            if !automatic.isEmpty {
                Text(Self.automaticLine(automatic.map { $0.title.isEmpty ? ($0.path as NSString).lastPathComponent : $0.title }))
                    .foregroundStyle(theme.textMuted.color)
            }
            DisclosureGroup("Selected journals (\(connector.selectedCount) notes)") {
                ForEach(physicalFolders(model.snapshot.root.groups), id: \.path) { folder in
                    Toggle("Folder: \(folder.path)", isOn: Binding(
                        get: { connector.state.folders.contains(folder.path) },
                        set: { connector.setSelected(folder.path, folder: true, selected: $0) }))
                }
                ForEach(model.snapshot.sheets.filter { DatingExportState.eligible($0.path) && !model.datingExcludedPaths.contains($0.path)
                                                       && !connector.state.excludedPaths.contains($0.path) && !connector.automatic.contains($0.path) }) { sheet in
                    Toggle(sheet.path, isOn: Binding(
                        get: { connector.state.notes.contains(sheet.path) },
                        set: { connector.setSelected(sheet.path, folder: false, selected: $0) }))
                }
            }
            .disabled(!model.isUsable)
            Text(connector.status).foregroundStyle(theme.textMuted.color)
            if let error = connector.error { Text(error).foregroundStyle(theme.menuDanger.color) }
            if let last = connector.sourceStatus?.lastSuccessAt {
                Text("Personal OS last successful scan: \(last)").foregroundStyle(theme.textMuted.color)
            }
            if connector.connected {
                HStack {
                    Button("Sync Now") { connector.syncNow() }.disabled(connector.working || connector.state.paused)
                    Button(connector.state.paused ? "Resume" : "Pause") { connector.setPaused(!connector.state.paused) }
                    Button("Disconnect") { connector.disconnect() }
                }.disabled(!model.isUsable)
            }
            // Capture
            HStack {
                SecureField("Capture token", text: $token, prompt: Text("Paste key"))
                    .textContentType(.password)
                Button("Save Token") {
                    if let saved = capture.setOrigin(origin) { origin = saved; capture.saveToken(token); token = "" }
                }
                .primaryAction(theme)
                .disabled(token.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            HStack {
                Button("Test Connection") {
                    if let saved = capture.setOrigin(origin) { origin = saved; capture.testConnection() }
                }
                .disabled(capture.isWorking || origin.trimmingCharacters(in: .whitespaces).isEmpty)
                if let status = capture.status {
                    Text(status).foregroundStyle(theme.textMuted.color)
                }
            }
            #else
            Text("Personal OS sync and capture run in EC Pad on your Mac. iPhone changes join after their files sync to the Mac.")
                .foregroundStyle(theme.textMuted.color)
            #endif
        } header: {
            PaneSectionHeader("Personal OS")
        } footer: {
            #if os(macOS)
            Text("Sends selected notes to Personal OS from this Mac, also while EC Pad is locked. Revoke access in Personal OS. ⌥⌘P sends the selection, or the current paragraph, to Personal OS.")
                .foregroundStyle(theme.textMuted.color)
            #endif
        }
    }

    static let automaticUnpairedHint = "When paired, your journal and therapy notes add context to the dating board automatically."

    /// The read-only list of automatic sources, by note title.
    static func automaticLine(_ titles: [String]) -> String { "Automatically included: " + titles.joined(separator: ", ") }

    private func physicalFolders(_ groups: [GroupNode]) -> [GroupNode] {
        groups.flatMap { group in
            DatingExportState.eligible(group.path) ? [group] + physicalFolders(group.groups) : []
        }
    }
}

/// Read Later: Sync Now and one status line (last run and how many articles came in, its
/// error, or that a capture token is needed); nothing shown before the first run. Never reads a
/// credential.
struct ReadLaterSettingsSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        let readLater = model.readLater
        Section {
            #if os(macOS)
            HStack {
                Button(readLater.isSyncing ? "Syncing…" : "Sync Now") { model.syncReadLater(explicit: true) }
                    .disabled(readLater.isSyncing || !model.isUsable)
                if readLater.isSyncing { BusySpinner() }
                Spacer()
                if let line = Self.status(needsToken: readLater.needsToken, error: readLater.lastError,
                                          lastSync: readLater.lastSync, imported: readLater.imported) {
                    Text(line.text).foregroundStyle(line.isError ? theme.menuDanger.color : theme.textMuted.color)
                }
            }
            #else
            Text(Self.phoneLine).foregroundStyle(theme.textMuted.color)
            #endif
        } header: {
            Text("Read Later")
        } footer: {
            #if os(macOS)
            Text(Self.explanation).foregroundStyle(theme.textMuted.color)
            #endif
        }
    }

    static let explanation = "Articles you save to Read Later in Personal OS arrive as notes in the Read Later folder. Highlight, edit or delete them freely: a note is never written again, and a deleted one never comes back."
    static let phoneLine = "Read Later articles come in on your Mac and appear in the Read Later folder."
    static let needsTokenLine = "Save a capture token above to bring in Read Later."

    /// The one status line, or nil before the first run.
    static func status(needsToken: Bool, error: String?, lastSync: Date?, imported: Int, now: Date = Date()) -> (text: String, isError: Bool)? {
        if needsToken { return (needsTokenLine, false) }
        if let error { return (error, true) }
        guard let lastSync else { return nil }
        let count = imported == 1 ? "1 article" : "\(imported) articles"
        return ("Last synced \(MarkdownText.relativeTime(lastSync, now: now).lowercased()) · \(count)", false)
    }
}

/// Activities from notes: plain status lines and Pause. Never reads a credential.
struct PersonalOSActivitiesSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State var reviewExpanded = false

    var body: some View {
        let activities = model.personalOSActivities
        Section {
            #if os(macOS)
            Text(activities.summary).foregroundStyle(theme.textMuted.color)
            Text(activities.status).foregroundStyle(theme.textMuted.color)
            if let hint = activities.callSheetHint { Text(hint).foregroundStyle(theme.textMuted.color) }
            Toggle("Pause", isOn: Binding(get: { activities.state.paused }, set: { activities.setPaused($0) }))
                .disabled(!model.isUsable)
            let review = activities.state.review
            if !review.isEmpty {
                DisclosureGroup("People to add (\(review.count))", isExpanded: $reviewExpanded) {
                    ForEach(review) { item in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(item.name)
                                Text(noteTitle(item.path)).foregroundStyle(theme.textMuted.color)
                            }
                            Spacer()
                            Button("Add") { activities.add(item) }
                                .disabled(!model.isUsable || activities.adding != nil)
                            Button("Dismiss") { activities.dismiss(item) }
                                .disabled(!model.isUsable)
                        }
                    }
                }
            }
            #else
            Text("Activities from notes run in EC Pad on your Mac.").foregroundStyle(theme.textMuted.color)
            #endif
        } header: {
            Text("Activities")
        } footer: {
            #if os(macOS)
            Text(Self.explanation).foregroundStyle(theme.textMuted.color)
            #endif
        }
    }

    private func noteTitle(_ path: String) -> String {
        let title = model.snapshot.sheets.first { $0.path == path }?.title ?? ""
        return title.isEmpty ? ((path as NSString).lastPathComponent as NSString).deletingPathExtension : title
    }

    static let explanation = "Claude reads your notes on this Mac (not Granola meeting notes or Trash) and adds who you saw, and when, to Personal OS and its Call Sheet. People it does not know wait here for you to add or dismiss. Notes are never changed."
}
