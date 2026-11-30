#if os(macOS)
import SwiftUI

/// File › Import from Link… (Mac, ⌃⌘L): one field for a Google Docs or Notion link, focused when
/// the sheet opens. Import (Return) downloads it with Import to Annotate's model code and the note
/// opens where the iPhone and iPad put it (at the root, no folder); Cancel (Esc) stops the download. Progress and
/// errors appear under the field in the iOS sheet's words, and the sheet stays open on an error.
/// The pasteboard is never read: the writer pastes into the field.
struct LinkImportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var link: String
    @State private var working: AnnotateImportSheet.Work?
    @State private var error: String?
    @State private var task: Task<Void, Never>?
    @FocusState private var fieldFocused: Bool

    /// Offscreen previews pin the sheet with a link, mid-import or showing an error.
    init(previewLink: String = "", previewWorking: AnnotateImportSheet.Work? = nil, previewError: String? = nil) {
        _link = State(initialValue: previewLink)
        _working = State(initialValue: previewWorking)
        _error = State(initialValue: previewError)
    }

    static let title = "Import from Link"
    static let prompt = "Google Docs or Notion link"
    static let hint = "A Google Doc or a Notion page becomes a note and opens."

    /// Import is offered once there is a link and nothing is downloading.
    static func canImport(link: String, working: Bool) -> Bool {
        !working && !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space4) {
            Text(Self.title)
                .font(theme.ui(theme.uiSizeTitle, .medium))
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: theme.space3) {
                TextField("Link", text: $link, prompt: Text(Self.prompt))
                    .labelsHidden()
                    .textContentType(.URL)
                    .autocorrectionDisabled()
                    .focused($fieldFocused)
                    .onSubmit(importLink)
                    .accessibilityLabel(Self.prompt)
                    .accessibilityIdentifier("link-import-field")
                LinkImportStatus(working: working, error: error)
            }
            Text(Self.hint)
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: theme.space3) {
                Spacer()
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("link-import-cancel")
                Button("Import", action: importLink)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!Self.canImport(link: link, working: working != nil))
                    .accessibilityIdentifier("link-import-import")
            }
        }
        .padding(theme.space5)
        .frame(width: theme.linkImportWidth)
        .font(theme.ui(theme.uiSize))
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)   // monochrome: a sheet does not inherit the shell's tint
        .background(theme.mainBg.color)
        .onAppear { fieldFocused = true }
        .onChange(of: link) { if working == nil { error = nil } }
        .onDisappear { task?.cancel() }
    }

    /// A Google Doc or a Notion page downloads (the sheet closes onto the new note); a Slides
    /// deck or any other link says so at once, with no network.
    private func importLink() {
        guard Self.canImport(link: link, working: working != nil) else { return }
        error = nil
        let pasted = link
        let kind = AnnotateImport.linkKind(pasted)
        working = kind == .googleSlides ? nil : AnnotateImportSheet.Work(link: kind)
        // Opened while a project is the list: the note joins it.
        let project = model.newNoteProject
        task = Task {
            defer { working = nil }
            do {
                try await model.importLink(pasted, project: project)
                model.showLinkImport = false
            } catch {
                guard !Task.isCancelled else { return }
                self.error = AnnotateImportError.from(error).localizedDescription
            }
        }
    }

    /// Esc or Cancel: the download stops and no note is made.
    private func cancel() {
        task?.cancel()
        model.showLinkImport = false
    }
}

/// Under the field: “Downloading the Doc…” while working, else the last error.
private struct LinkImportStatus: View {
    @Environment(\.theme) private var theme
    let working: AnnotateImportSheet.Work?
    let error: String?

    var body: some View {
        if let working {
            HStack(spacing: theme.space3) {
                BusySpinner(label: "Importing")
                Text(working.progress)
                    .foregroundStyle(theme.textMuted.color)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("link-import-progress")
        } else if let error {
            Label {
                Text(verbatim: error)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.circle")
                    .foregroundStyle(theme.textMuted.color)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("link-import-error")
        }
    }
}
#endif
