import SwiftUI

struct NotionSettingsSection: View {
    @Environment(\.theme) private var theme
    @State private var token = ""
    @State private var status: String?
    @State private var working = false

    var body: some View {
        Section {
            SecureField("Notion integration token", text: $token, prompt: Text(KeychainItem.notionToken.read() == nil ? "Paste token" : "Saved in Keychain"))
                .textContentType(.password)
            Link("Create an integration", destination: URL(string: "https://www.notion.so/profile/integrations")!)
                .foregroundStyle(theme.textPrimary.color)
            Text("Share the Notion pages you want to send to with your integration (••• › Connections).")
                .font(theme.ui(theme.uiSizeSm)).foregroundStyle(theme.textMuted.color)
            HStack {
                Button("Save") { if KeychainItem.notionToken.save(token) { token = ""; status = "Saved" } }
                    .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button(working ? "Testing…" : "Test") { test() }.disabled(working || KeychainItem.notionToken.read() == nil)
                if let status { Text(status).foregroundStyle(theme.textMuted.color) }
            }
        } header: { PaneSectionHeader("Notion") }
    }

    private func test() {
        guard let saved = KeychainItem.notionToken.read() else { return }
        working = true
        Task { @MainActor in
            do { let count = try await NotionClient(token: saved).search().count; status = "\(count) page\(count == 1 ? "" : "s") available" }
            catch { status = error.localizedDescription }
            working = false
        }
    }
}

struct NotionSendSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    let draft: AppModel.NotionDraft
    let ledger: NotionSentLedger
    @State private var pages: [NotionPage] = []
    /// The pages have loaded (an empty list then means the integration sees none).
    @State private var loaded = false
    /// Why the pages couldn't load (the token refused, offline…).
    @State private var loadError: String?
    private let hasToken: Bool
    @State private var query = ""
    @State private var destination = ""
    @State private var title: String
    @State private var update = false
    @State private var working = false
    @State private var status: String?
    @State private var sentURL: URL?

    init(draft: AppModel.NotionDraft, ledger: NotionSentLedger) {
        self.draft = draft; self.ledger = ledger; _title = State(initialValue: draft.title)
        hasToken = KeychainItem.notionToken.read() != nil
        _update = State(initialValue: ledger.record(for: draft.path) != nil)
        _destination = State(initialValue: UserDefaults.standard.string(forKey: "ecpad.notion.lastPage") ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Destination") {
                    TextField("Search pages", text: $query)
                    Picker("Page", selection: $destination) {
                        Text("Choose a page").tag("")
                        ForEach(filtered) { Text($0.title).tag($0.id) }
                    }
                }
                Section("Page") {
                    TextField("Title", text: $title)
                    Picker("Send as", selection: $update) {
                        Text("Create a new page").tag(false)
                        if ledger.record(for: draft.path) != nil { Text("Update the page sent before").tag(true) }
                    }
                    #if os(macOS)
                    .pickerStyle(.radioGroup)
                    #else
                    .pickerStyle(.inline)
                    #endif
                }
                if let sentURL {
                    HStack(spacing: 4) { Text("Sent ·"); Link("Open in Notion", destination: sentURL) }
                } else if let line = working ? status : (blocker ?? status ?? loadError) { Text(line) }
            }
            .navigationTitle("Send to Notion")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(working) }
                ToolbarItem(placement: .confirmationAction) { Button(working ? "Sending…" : "Send") { send() }.disabled(working || blocker != nil) }
            }
        }
        .frame(minWidth: 480, minHeight: 420)
        .task { await load() }
    }

    /// Why Send is off, shown under the form (`NotionSender.blocker`).
    private var blocker: String? {
        NotionSender.blocker(hasToken: hasToken, pages: loaded ? pages.count : nil, loadError: loadError,
                             destination: destination, title: title, update: update)
    }

    private var filtered: [NotionPage] { query.isEmpty ? pages : pages.filter { $0.title.localizedCaseInsensitiveContains(query) } }

    @MainActor private func load() async {
        guard let token = KeychainItem.notionToken.read() else { status = NotionSender.noToken; return }
        do {
            pages = try await NotionSender.pages(client: NotionClient(token: token)); loaded = true
            if destination.isEmpty { destination = pages.first?.id ?? "" }
        } catch { loadError = error.localizedDescription }
    }

    private func send() {
        guard let token = KeychainItem.notionToken.read() else { status = NotionSender.noToken; return }
        working = true; status = nil
        let draft = draft, ledger = ledger, destination = destination, title = title, update = update
        Task { @MainActor in
            do {
                let page = try await NotionSender.send(draft: draft, destination: destination, title: title, update: update,
                                                       client: NotionClient(token: token), ledger: ledger) { sent, total in
                    await MainActor.run { status = NotionSender.progressText(sent: sent, total: total) }
                }
                if !destination.isEmpty { UserDefaults.standard.set(destination, forKey: "ecpad.notion.lastPage") }
                sentURL = URL(string: page.url); status = nil
            } catch { status = error.localizedDescription }
            working = false
        }
    }
}
