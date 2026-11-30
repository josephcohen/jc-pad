import SwiftUI

/// Save PDF to…: one small list of the library's projects and folders (the same ones Add to
/// Project and Move to Folder offer). Tapping one saves the annotated PDF there and closes; the
/// place it was last saved to comes first and is replaced, not duplicated.
struct MarkupSavePDFSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    let package: MarkupPackage
    @State private var saving: MarkupPDFDestination?
    @State private var error: String?

    /// Offscreen previews pin an error.
    init(package: MarkupPackage, previewError: String? = nil) {
        self.package = package
        _error = State(initialValue: previewError)
    }

    var body: some View {
        let last = model.lastMarkupDestination(package)
        NavigationStack {
            List {
                if let last {
                    Section {
                        row(last, isLast: true)
                    } header: {
                        Text("Last Saved To")
                    } footer: {
                        Text("Saving there again replaces the PDF saved before.")
                            .font(theme.ui(theme.uiSizeSm))
                            .foregroundStyle(theme.textMuted.color)
                    }
                }
                if !model.projects.isEmpty {
                    Section("Projects") {
                        ForEach(model.projects) { project in
                            let destination = MarkupPDFDestination.project(project.folder)
                            if destination != last { row(destination) }
                        }
                    }
                }
                Section("Folders") {
                    if last != .folder(GroupID.inbox) { row(.folder(GroupID.inbox)) }
                    ForEach(model.moveTargets, id: \.path) { folder in
                        let destination = MarkupPDFDestination.folder(folder.path)
                        if destination != last { row(destination) }
                    }
                }
                if let error {
                    Section {
                        Label {
                            Text(verbatim: error).fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "exclamationmark.circle").foregroundStyle(theme.textMuted.color)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("markup-save-pdf-error")
                    }
                }
            }
            #if os(iOS)
            .listStyle(.insetGrouped)
            #endif
            .navigationTitle("Save PDF To")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("markup-save-pdf-cancel")
                }
            }
        }
        .font(theme.ui(theme.uiSize))
        .tint(theme.accent.color)   // monochrome: a sheet does not inherit the shell's tint
        .frame(minWidth: 340, idealWidth: 400, minHeight: 420)
    }

    private func row(_ destination: MarkupPDFDestination, isLast: Bool = false) -> some View {
        Button { save(destination) } label: {
            HStack(spacing: theme.space3) {
                Label {
                    Text(verbatim: title(destination))
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(2)
                } icon: {
                    Image(systemName: Self.symbol(destination)).foregroundStyle(theme.iconFg.color)
                }
                Spacer(minLength: 0)
                if saving == destination {
                    BusySpinner(label: "Saving")
                } else if isLast {
                    Image(systemName: "checkmark").foregroundStyle(theme.textMuted.color).accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(saving != nil)
        .accessibilityLabel((isLast ? "Last saved to " : "") + model.markupDestinationName(destination))
        .accessibilityIdentifier("markup-save-pdf-" + destination.id.replacingOccurrences(of: "\u{1}", with: ":"))
    }

    /// A project by its name; a folder by its path ("Research › 2026"), “No Folder” for the root.
    private func title(_ destination: MarkupPDFDestination) -> String {
        switch destination {
        case .folder(let path) where !GroupID.isNoFolder(path): GroupID.displayPath(path) ?? path
        default: model.markupDestinationName(destination)
        }
    }

    static func symbol(_ destination: MarkupPDFDestination) -> String {
        switch destination {
        case .folder: "folder"
        case .project: "square.stack.3d.up"
        }
    }

    private func save(_ destination: MarkupPDFDestination) {
        guard saving == nil else { return }
        error = nil
        saving = destination
        Task {
            defer { saving = nil }
            do {
                try await model.saveAnnotatedPDF(package, to: destination)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}

/// "Saved to Research", for a few seconds after a save, beside the package it names.
struct MarkupSavedNotice: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let packageID: String

    var body: some View {
        if let notice = model.markup.notice, notice.packageID == packageID {
            Text(verbatim: notice.text)
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
                .accessibilityIdentifier("markup-saved-notice")
        }
    }
}
