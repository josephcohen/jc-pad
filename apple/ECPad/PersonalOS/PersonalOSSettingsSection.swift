import SwiftUI

/// Personal OS: the backend's address (prefilled with the build's default), the app key and
/// Test Connection, used by capture, the capture inbox and Read Later. Rendering never reads the
/// key; only Save Key, Test Connection and sends touch it.
struct PersonalOSSettingsSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var origin = ""
    @State private var token = ""

    /// Read only in the Mac's controls (iPhone and iPad show one line).
    private var capture: PersonalOSCaptureController { model.personalOSCapture }

    var body: some View {
        Section {
            #if os(macOS)
            TextField("Personal OS HTTPS address", text: $origin,
                      prompt: Text(verbatim: "https://your-project.supabase.co/functions/v1/pos"))
                .onAppear { origin = capture.origin }
                .onSubmit { if let saved = capture.setOrigin(origin) { origin = saved } }
            HStack {
                SecureField("App key", text: $token, prompt: Text("Paste key"))
                    .textContentType(.password)
                Button("Save Key") {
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
            Text("Capture and Read Later run in JC Pad on your Mac. Their notes reach this device through iCloud.")
                .foregroundStyle(theme.textMuted.color)
            #endif
        } header: {
            PaneSectionHeader("Personal OS")
        } footer: {
            #if os(macOS)
            Text("⌥⌘P sends the selection, or the current paragraph, to Personal OS. Captures saved elsewhere arrive as notes in the Captures folder.")
                .foregroundStyle(theme.textMuted.color)
            #endif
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
    static let needsTokenLine = "Save an app key above to bring in Read Later."

    /// The one status line, or nil before the first run.
    static func status(needsToken: Bool, error: String?, lastSync: Date?, imported: Int, now: Date = Date()) -> (text: String, isError: Bool)? {
        if needsToken { return (needsTokenLine, false) }
        if let error { return (error, true) }
        guard let lastSync else { return nil }
        let count = imported == 1 ? "1 article" : "\(imported) articles"
        return ("Last synced \(MarkdownText.relativeTime(lastSync, now: now).lowercased()) · \(count)", false)
    }
}

/// Activities from notes: plain status lines and Pause. Never reads a credential. Not shown in
/// JC Pad (note activities never start there); kept for its snapshot test.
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
