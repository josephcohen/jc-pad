import SwiftUI

/// The read-only generated document. On the Mac this occupies the Draft column; on iPhone it is
/// the second page beside Note. Rendering never starts a request—the controller owns that work.
struct LiveVersionPane: View {
    var phoneStyle = false
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.drawsGlass) private var drawsGlass
    @State private var showGeminiDisclosure = false

    private var live: LiveVersionController { model.live }

    var body: some View {
        VStack(spacing: 0) {
            header
            if live.isWorking {
                ProgressView().progressViewStyle(.linear).tint(theme.accent.color)
                    .accessibilityLabel("Updating Live Version")
            }
            if live.displayedText.isEmpty {
                empty
            } else {
                MarkdownEditor(controller: model.draftEditor)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .font(theme.ui(theme.uiSize))
        .foregroundStyle(theme.textPrimary.color)
        .background(drawsGlass ? Color.clear : theme.mainBg.color)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Live Version")
        .confirmationDialog("Use a Google model?", isPresented: $showGeminiDisclosure, titleVisibility: .visible) {
            Button("Continue") {
                UserDefaults.standard.set(true, forKey: LiveModel.geminiDisclosureKey)
                live.selectModel(pendingGoogleModel ?? .gemini)
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Notes go to Google's Gemini API with your key.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: theme.space2) {
            HStack(spacing: theme.space3) {
                // The model is said once, by the picker.
                Text("Live")
                    .font(theme.ui(theme.aiWindowTitleSize, .semibold))
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: theme.space3)
                Picker("Model", selection: Binding(get: { live.model }, set: choose)) {
                    ForEach(AIProvider.allCases) { provider in
                        Section(provider.rawValue) {
                            ForEach(LiveModel.allCases.filter { $0.provider == provider }) {
                                Text($0.name + (hasKey(provider) ? "" : " (add key)")).tag($0)
                            }
                        }
                    }
                }
                .labelsHidden()
                .fixedSize()
                Button(live.pauseReason == nil ? "Pause" : "Resume") { model.pauseOrResumeLiveVersion() }
                    .buttonStyle(.plain)
                    .font(theme.ui(theme.uiSizeSm, .medium))
                    .foregroundStyle(theme.textMuted.color)
                Menu {
                    Button("Copy") { model.copyLiveVersion() }.disabled(live.displayedText.isEmpty)
                    Button("Keep as Note") { model.keepLiveVersionAsNote() }.disabled(live.text.isEmpty || live.isWorking)
                    #if os(macOS)
                    if !phoneStyle {
                        Button("Write It Up") { model.openLiveVersionInDraft() }.disabled(live.text.isEmpty || live.isWorking)
                    }
                    #endif
                    Divider()
                    Button("Discard", role: .destructive) { model.discardLiveVersion() }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: theme.titleIconSize, height: theme.titleIconSize)
                        .touchTarget()
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .accessibilityLabel("Live Version menu")
            }
            // Under the whole row, so the picker never squeezes it; it moves every 30 s, not every second.
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text(verbatim: Self.statusLine(status: live.status, lastUpdated: live.lastUpdated, now: context.date))
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                    .lineLimit(1)
            }
            .padding(.top, -theme.space1)
            if let error = live.error {
                Text(verbatim: error)
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                    .lineLimit(2)
            }
            if live.pauseReason == .noKey {
                #if os(macOS)
                SettingsLink { Text(live.model.provider == .google ? "Configure Google AI in Settings…" : "Configure Claude in Settings…") }
                    .font(theme.ui(theme.uiSizeSm))
                #else
                Button(live.model.provider == .google ? "Configure Google AI in Settings…" : "Configure Claude in Settings…") { model.showSettings = true }
                    .font(theme.ui(theme.uiSizeSm))
                #endif
            }
        }
        .padding(.horizontal, theme.space5)
        .padding(.bottom, theme.space4)
        #if os(macOS)
        .padding(.top, phoneStyle ? theme.space3 : theme.space4)
        #else
        .padding(.top, theme.space3)
        #endif
    }

    private var empty: some View {
        VStack(spacing: theme.space3) {
            if live.pauseReason == .noKey {
                Text(verbatim: LibraryAIError.noKey.message(for: live.model.provider))
            } else if live.error != nil {
                Text("The next meaningful edit will try again.")
            } else {
                Text("Building the best version of this note…")
            }
        }
        .foregroundStyle(theme.textMuted.color)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(theme.space6)
    }

    /// The muted line under "Live": "Updated just now", "Updated 2 min ago", "Updated 3 hr ago",
    /// else the controller's status ("Updating…", "Live paused", …).
    static func statusLine(status: String, lastUpdated: Date?, now: Date) -> String {
        guard status == "Updated", let lastUpdated else { return status }
        let minutes = max(0, Int(now.timeIntervalSince(lastUpdated))) / 60
        if minutes < 1 { return "Updated just now" }
        if minutes < 60 { return "Updated \(minutes) min ago" }
        return "Updated \(minutes / 60) hr ago"
    }

    private func choose(_ choice: LiveModel) {
        guard choice != live.model else { return }
        if choice.provider == .google, !UserDefaults.standard.bool(forKey: LiveModel.geminiDisclosureKey) {
            pendingGoogleModel = choice
            showGeminiDisclosure = true
        } else {
            live.selectModel(choice)
        }
    }

    @State private var pendingGoogleModel: LiveModel?
    private func hasKey(_ provider: AIProvider) -> Bool {
        (provider == .anthropic ? KeychainItem.libraryAIKey : KeychainItem.googleAIKey).read() != nil
    }
}
