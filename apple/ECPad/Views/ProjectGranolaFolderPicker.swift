import SwiftUI

/// Choose the Granola folder whose existing and future meetings belong in a project.
struct ProjectGranolaFolderPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    let folder: String
    /// Offscreen previews never read credentials or contact Granola.
    var previewState: LoadState? = nil
    var previewFolders: [GranolaFolder]? = nil
    @State private var state: LoadState = .loading
    @State private var query = ""
    @State private var highlighted = 0
    @FocusState private var searchFocused: Bool

    enum LoadState: Equatable {
        case loading, noKey, ready
        case failed(String)
    }

    private var displayedState: LoadState { previewState ?? state }
    private var connection: ProjectGranolaFolder? { model.project(folder)?.granolaFolder }
    private var currentFolderID: String? { connection?.enabled == true ? connection?.folderID : nil }
    private var rows: [GranolaFolder] {
        Self.candidates(previewFolders ?? model.granola.folders, query: query)
    }

    static func candidates(_ folders: [GranolaFolder], query: String) -> [GranolaFolder] {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return folders.filter { value.isEmpty || $0.name.localizedCaseInsensitiveContains(value) }
            .sorted {
                let order = $0.name.localizedStandardCompare($1.name)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: theme.space3) {
                Text(currentFolderID == nil ? "Link Granola Folder" : "Change Granola Folder")
                    .font(theme.ui(theme.uiSizeTitle, .medium))
                    .accessibilityAddTraits(.isHeader)
                Text(currentFolderID == nil
                     ? "Add existing and new meetings to this project."
                     : "Meetings already added will stay in this project.")
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(theme.space5)
            if displayedState == .ready {
                TextField("Search folders", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .focused($searchFocused)
                    .padding(.horizontal, theme.space5)
                    .padding(.bottom, theme.space3)
                    .onChange(of: query) { highlighted = 0 }
                    .onKeyPress(.downArrow) {
                        highlighted = min(highlighted + 1, max(rows.count - 1, 0))
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        highlighted = max(highlighted - 1, 0)
                        return .handled
                    }
                    .onSubmit { pickHighlighted() }
                    .accessibilityLabel("Search Granola folders")
            }
            content
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(theme.space5)
        }
        .font(theme.ui(theme.uiSize))
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .background(theme.mainBg.color)
        #if os(macOS)
        .frame(width: theme.searchWidth, height: theme.searchHeight)
        #else
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
        .task { await loadFolders() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Choose a Granola Folder")
    }

    @ViewBuilder
    private var content: some View {
        switch displayedState {
        case .loading:
            HStack(spacing: theme.space3) {
                BusySpinner(label: "Loading folders")
                Text("Loading folders…").foregroundStyle(theme.textMuted.color)
            }
            .padding(.horizontal, theme.space5)
            Spacer()
        case .noKey:
            VStack(alignment: .leading, spacing: theme.space3) {
                Text("Add your Granola key in Settings to link a folder.")
                    .foregroundStyle(theme.textMuted.color)
                #if os(macOS)
                SettingsLink { Text("Granola Key…") }
                #endif
                Button("Try Again") { reload() }
            }
            .padding(.horizontal, theme.space5)
            Spacer()
        case .failed(let message):
            VStack(alignment: .leading, spacing: theme.space3) {
                Text(verbatim: message).foregroundStyle(theme.textMuted.color)
                Button("Retry") { reload() }
            }
            .padding(.horizontal, theme.space5)
            Spacer()
        case .ready where rows.isEmpty:
            VStack(alignment: .leading, spacing: theme.space3) {
                Text(query.isEmpty ? "No folders in Granola yet." : "No folders match.")
                    .foregroundStyle(theme.textMuted.color)
                if query.isEmpty { Button("Refresh Folders") { reload() } }
            }
            .padding(.horizontal, theme.space5)
            Spacer()
        case .ready:
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, source in
                            row(source, highlighted: index == highlighted)
                                .id(index)
                                .onHover { if $0 { highlighted = index } }
                        }
                    }
                    .padding(.horizontal, theme.drawerInset)
                }
                .onChange(of: highlighted) { proxy.scrollTo(highlighted) }
            }
        }
    }

    private func row(_ source: GranolaFolder, highlighted: Bool) -> some View {
        let current = source.id == currentFolderID
        return Button { pick(source) } label: {
            HStack(spacing: theme.space3) {
                Image(systemName: "folder")
                    .foregroundStyle(theme.textMuted.color)
                    .accessibilityHidden(true)
                Text(verbatim: source.name).lineLimit(1)
                Spacer(minLength: theme.space3)
                if current {
                    Image(systemName: "checkmark")
                        .foregroundStyle(theme.textMuted.color)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, theme.drawerRowPadX)
            .frame(minHeight: theme.drawerRowHeightForDevice)
            .background {
                if highlighted {
                    RoundedRectangle(cornerRadius: theme.drawerRowRadius).fill(theme.rowHighlight.color)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(source.name + (current ? ", current Granola folder" : ""))
        .accessibilityAddTraits(current ? .isSelected : [])
    }

    private func reload() { Task { await loadFolders() } }

    private func loadFolders() async {
        guard previewState == nil else { return }
        model.granola.refreshKeyState()
        guard model.granola.hasKey else { state = .noKey; return }
        state = .loading
        do {
            try await model.granola.loadFolders()
            guard !Task.isCancelled else { return }
            state = .ready
            highlighted = rows.firstIndex(where: { $0.id == currentFolderID }) ?? 0
            #if os(macOS)
            searchFocused = true
            #endif
        } catch {
            guard !Task.isCancelled else { return }
            state = .failed(error.localizedDescription)
        }
    }

    private func pickHighlighted() {
        guard rows.indices.contains(highlighted) else { return }
        pick(rows[highlighted])
    }

    private func pick(_ source: GranolaFolder) {
        guard model.isUsable else { return }
        model.linkProjectToGranolaFolder(folder, source: source)
        dismiss()
    }
}

/// A quiet source and current sync status under the project's item count.
struct ProjectGranolaFolderStatus: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let folder: String

    var body: some View {
        if let connection = model.project(folder)?.granolaFolder, connection.enabled {
            let status = model.projectGranolaFolders.statuses[folder]
                ?? (model.projectGranolaFolders.isSyncing(folder) ? "Syncing…" : "Connected")
            Button { model.requestLinkGranolaFolder(folder) } label: {
                HStack(alignment: .firstTextBaseline, spacing: theme.space2) {
                    Image(systemName: "folder").accessibilityHidden(true)
                    Text(verbatim: "Granola · \(connection.name) · \(status)")
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Change this project's Granola folder")
            .accessibilityLabel("Granola folder \(connection.name), \(status)")
            .accessibilityHint("Choose a different Granola folder")
        }
    }
}

/// The project's Granola folder in “…”: Link Granola Folder… until one is linked, then the
/// connection's actions. Unlinking preserves every added note.
struct ProjectGranolaFolderMenu: View {
    let model: AppModel
    let folder: String

    /// The one row of an unlinked project.
    static let linkTitle = "Link Granola Folder…"

    /// A linked (and enabled) folder offers its actions; anything else offers the link.
    static func offersLink(_ connection: ProjectGranolaFolder?) -> Bool { connection?.enabled != true }

    var body: some View {
        if Self.offersLink(model.project(folder)?.granolaFolder) {
            Button(Self.linkTitle) { model.requestLinkGranolaFolder(folder) }
                .disabled(!model.isUsable)
        } else {
            Menu("Granola Folder") {
                Button("Sync Now") { model.syncProjectGranolaFolders(force: true, only: folder) }
                    .disabled(model.projectGranolaFolders.isSyncing(folder))
                Button("Change Folder…") { model.requestLinkGranolaFolder(folder) }
                Button("Unlink") { model.unlinkProjectGranolaFolder(folder) }
                    .help("Stop future additions and keep all existing notes.")
            }
            .disabled(!model.isUsable)
        }
    }
}
