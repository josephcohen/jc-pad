import SwiftUI

/// Shared settings section; secret fields stay empty while key presence drives model labels.
struct AISettingsSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var keyDraft = ""
    @State private var googleKeyDraft = ""
    @State private var modelsDraft = AIModels.standard
    /// Roles showing a custom model ID field ("Other…").
    @State private var customRoles: Set<AIModelRole> = []
    @State private var saved = false
    @State private var googleSaved = false
    @State private var hasAnthropicKey = false
    @State private var hasGoogleKey = false
    @State private var showsGoogleNotice = false
    @FocusState private var focusedKey: AIProvider?
    private static let other = "other"
    /// What is sent and what Claude does with the notes (Settings › Claude and the Insights setup):
    /// it edits the writing only where his own marks ask it to (Mark Up's Done, 2026-11-17), and a
    /// note it files says so under the note, with Undo.
    static let whatIsSent = "Sends note text to Claude, billed to your API key. Claude edits what you wrote only where your own Mark Up marks ask it to, with Undo; when it files a note into a project or folder it says so under the note, with Undo."

    var body: some View {
        connection
        googleConnection
        #if os(macOS)
        AIPersonaSection()
        #endif
    }

    private var googleConnection: some View {
        Section {
            SecureField("Google AI key", text: $googleKeyDraft, prompt: Text("Paste key"))
                .textContentType(.password)
                .focused($focusedKey, equals: .google)
            HStack {
                Button("Save Google Key") {
                    googleSaved = KeychainItem.googleAIKey.save(googleKeyDraft)
                    if googleSaved { googleKeyDraft = ""; hasGoogleKey = true }
                }
                .disabled(googleKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.isUsable)
                if googleSaved { Text("Saved").foregroundStyle(theme.textMuted.color) }
                Spacer()
                Link("Get a key", destination: URL(string: "https://aistudio.google.com/apikey")!)
                    .foregroundStyle(theme.textPrimary.color)
            }
            Text("Stored in Keychain. Used when a Google model is selected.")
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
        } header: {
            Text("Google AI")
        }
        .onChange(of: googleKeyDraft) { _, newValue in if !newValue.isEmpty { googleSaved = false } }
        .font(theme.ui(theme.uiSize))
    }

    private var connection: some View {
        Section {
            #if os(macOS)
            SecureField("Claude API key", text: $keyDraft, prompt: Text("Paste key"))
                .textContentType(.password)
                .focused($focusedKey, equals: .anthropic)
            ForEach(AIModelRole.allCases, id: \.self) { role in modelRow(role) }
            if let prices { Text(verbatim: prices).font(theme.ui(theme.uiSizeSm)).foregroundStyle(theme.textMuted.color) }
            HStack {
                Button("Save Connection") {
                    model.libraryAI.configure(key: keyDraft, models: modelsDraft)
                    saved = model.libraryAI.error == nil
                    if saved { keyDraft = ""; hasAnthropicKey = true }
                }
                .primaryAction(theme)
                .disabled(AIModelRole.allCases.contains { modelsDraft[$0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } || !model.isUsable)
                if saved { Text("Saved").foregroundStyle(theme.textMuted.color) }
            }
            Text("Stored in Keychain. Leave blank to keep the current key.")
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
            Toggle("Enable for this library", isOn: Binding(
                get: { model.libraryAI.enabled }, set: { model.libraryAI.setEnabled($0) }))
                .disabled(!model.isUsable)
            if model.libraryAI.enabled { LibraryAIStatus() }
            if let error = model.libraryAI.error { Text(verbatim: error) }
            #else
            SecureField("Claude API key", text: $keyDraft, prompt: Text(KeychainItem.libraryAIKey.read() != nil ? "Saved in Keychain" : "Paste key"))
                .textContentType(.password)
                .focused($focusedKey, equals: .anthropic)
            ForEach(AIModelRole.allCases, id: \.self) { role in modelRow(role) }
            Button("Save Connection") {
                model.libraryAI.configure(key: keyDraft, models: model.libraryAI.models)
                saved = model.libraryAI.error == nil
                if saved { keyDraft = ""; hasAnthropicKey = true }
            }
            .disabled(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.isUsable)
            if saved { Text("Saved").foregroundStyle(theme.textMuted.color) }
            Toggle("Enable for this library", isOn: Binding(
                get: { model.libraryAI.enabled }, set: { model.libraryAI.setEnabled($0) }))
                .disabled(!model.isUsable)
            if let error = model.libraryAI.error { Text(verbatim: error) }
            Text(Self.iOSFootnote)
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
            #endif
            if showsGoogleNotice {
                HStack {
                    Text("Notes go to Google's Gemini API with your key.")
                    Spacer()
                    Button("Continue") {
                        UserDefaults.standard.set(true, forKey: LiveModel.geminiDisclosureKey)
                        showsGoogleNotice = false
                    }
                }
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
            }
        } header: {
            PaneSectionHeader("Claude")
        } footer: {
            #if os(macOS)
            Text(verbatim: Self.whatIsSent)
                .foregroundStyle(theme.textMuted.color)
            #endif
        }
        .onAppear {
            modelsDraft = model.libraryAI.models
            customRoles = Set(AIModelRole.allCases.filter { AIKnownModel.named(modelsDraft[$0]) == nil })
            hasAnthropicKey = KeychainItem.libraryAIKey.read() != nil
            hasGoogleKey = KeychainItem.googleAIKey.read() != nil
        }
        .onChange(of: keyDraft) { _, newValue in if !newValue.isEmpty { saved = false } }
        .onChange(of: modelsDraft) { _, _ in saved = false }
        .font(theme.ui(theme.uiSize))
    }

    #if os(iOS)
    /// What the key and the switch do on this device (folders, Insights and answers stay the Mac's).
    static let iOSFootnote = "Stored in this device's Keychain. Used to write voice memos into your journal and, with the library enabled, Claude's margin notes for the note you're reading when they can show (beside the text on a wide screen, or in Claude). Folders, Insights and answers are written on your Mac."
    #endif

    /// A menu of the known models plus Other…, which shows a field for any model ID.
    @ViewBuilder private func modelRow(_ role: AIModelRole) -> some View {
        Picker(selection: Binding(
            get: { customRoles.contains(role) ? Self.other : modelsDraft[role] },
            set: { id in
                if id == Self.other { customRoles.insert(role) } else {
                    customRoles.remove(role); modelsDraft[role] = id
                    let provider = AIProvider.forModel(id)
                    if !hasKey(provider) { focusedKey = provider }
                    if provider == .google, !UserDefaults.standard.bool(forKey: LiveModel.geminiDisclosureKey) { showsGoogleNotice = true }
                }
            })) {
            ForEach(AIProvider.allCases) { provider in
                Section(provider.rawValue) {
                    ForEach(AIKnownModel.all.filter { $0.provider == provider }) { known in
                        Text(known.name + (hasKey(provider) ? "" : " (add key)")).tag(known.id)
                    }
                }
            }
            Divider()
            Text("Other…").tag(Self.other)
        } label: {
            Text(role.title)
            Text(role.detail)
        }
        if customRoles.contains(role) {
            TextField("Model ID", text: Binding(get: { modelsDraft[role] }, set: { modelsDraft[role] = $0 }), prompt: Text("claude-…"))
        }
    }

    private func hasKey(_ provider: AIProvider) -> Bool { provider == .anthropic ? hasAnthropicKey : hasGoogleKey }

    /// One price line per distinct known model chosen ("Sonnet 5.5: $2 in · $10 out per million tokens").
    private var prices: String? {
        var seen: Set<String> = []
        let lines = AIModelRole.allCases.compactMap { role -> String? in
            guard !customRoles.contains(role), let known = AIKnownModel.named(modelsDraft[role]),
                  let price = known.priceLine, seen.insert(known.id).inserted else { return nil }
            return "\(known.name): \(price)"
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

#if os(macOS)
/// Settings › Claude › How Claude reads: the persona (`AIPersona`), saved half a second after
/// typing stops and when the pane closes. Global, not per library.
struct AIPersonaSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var draft: String?
    private static let saveDelay: Duration = .milliseconds(500)

    var body: some View {
        Section {
            TextEditor(text: Binding(get: { draft ?? model.libraryAI.persona.text },
                                     set: { draft = String($0.prefix(AIPersona.maxCharacters)) }))
                .font(theme.ui(theme.uiSize))
                .scrollContentBackground(.hidden)
                .padding(theme.space2)
                .frame(height: theme.transcriptImportHeight)
                .background(RoundedRectangle(cornerRadius: theme.radiusMd).fill(theme.fieldBg.color))
                .accessibilityLabel("How Claude reads")
                .disabled(!model.isUsable)
            HStack(spacing: theme.space3) {
                Text(verbatim: "\(text.count) of \(AIPersona.maxCharacters)")
                Spacer()
                Button("Reset to Default") { draft = AIPersona.default.text; commit() }
                    .buttonStyle(.borderless)
                    .disabled(text == AIPersona.default.text || !model.isUsable)
            }
            .font(theme.ui(theme.uiSizeSm))
            .foregroundStyle(theme.textMuted.color)
        } header: {
            Text("How Claude reads")
        } footer: {
            Text("Used when Claude comments in its own voice. Summaries and folders do not use it.")
                .foregroundStyle(theme.textMuted.color)
        }
        .task(id: draft) {
            guard draft != nil, (try? await Task.sleep(for: Self.saveDelay)) != nil else { return }
            commit()
        }
        .onDisappear { commit() }
    }

    private var text: String { draft ?? model.libraryAI.persona.text }
    private func commit() {
        guard let draft else { return }
        model.libraryAI.setPersona(AIPersona(text: draft))
    }
}

/// Settings › Claude: what Library AI is doing (status, progress, counts) and its controls:
/// Refresh, Pause and Reorganize. Rendering never starts a request.
struct LibraryAIStatus: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    private var ai: LibraryAIController { model.libraryAI }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space2) {
            HStack(spacing: theme.space3) {
                Text(verbatim: ai.status).font(theme.ui(theme.uiSize, .medium))
                if ai.isWorking { BusySpinner(label: "Analyzing") }
            }
            if let progress = ai.progress {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .tint(theme.accent.color)
                    .accessibilityLabel("Library AI progress")
            }
            Text(verbatim: statsLine)
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
            if ai.isStale && ai.isWorking {
                Text("Notes have changed. Results update as analysis finishes.")
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
            }
            HStack(spacing: theme.space3) {
                Button(ai.paused ? "Resume" : "Refresh") { ai.refresh() }
                    .disabled(ai.isWorking || !model.isUsable)
                    .help("Reads new and changed notes, and retries passages that could not be analyzed")
                Button("Pause") { ai.stop() }
                    .disabled(ai.paused || !model.isUsable)
                Button("Reorganize Folders") { ai.reorganize() }
                    .disabled(ai.isWorking || ai.analyzedPassages == 0 || !model.isUsable)
                    .help("Rebuilds the folders from scratch")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .padding(.top, theme.space2)
        }
    }

    /// "N notes · Updated <date>", plus unreadable / awaiting / failed counts only when there are any.
    private var statsLine: String {
        var parts = ["\(ai.availableNotes) \(ai.availableNotes == 1 ? "note" : "notes")"]
        if let updated = ai.state.updated { parts.append("Updated \(updated.formatted(date: .abbreviated, time: .shortened))") }
        if ai.unreadableCount > 0 { parts.append("\(ai.unreadableCount) unreadable") }
        if ai.pendingNotes > 0 { parts.append("\(ai.pendingNotes) awaiting download") }
        if ai.failedPassages > 0 { parts.append("\(ai.failedPassages) not analyzed") }
        return parts.joined(separator: " · ")
    }
}
#endif
