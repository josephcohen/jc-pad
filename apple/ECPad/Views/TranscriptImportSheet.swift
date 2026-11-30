import SwiftUI

#if os(macOS)
import UniformTypeIdentifiers

/// Note Options › Import Transcript…: one meeting the Granola API cannot list,
/// pasted as plain text and added to the connected note in date order.
struct TranscriptImportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var date: Date
    @State private var title: String
    @State private var link = ""
    @State private var transcript: String

    init(defaultTitle: String, date: Date = Date(), transcript: String = "") {
        _title = State(initialValue: defaultTitle)
        _date = State(initialValue: date)
        _transcript = State(initialValue: transcript)
    }

    /// The note's last `###` meeting title (e.g. "Therapy"), else "Meeting".
    static func defaultTitle(for outline: [NoteHeading]) -> String {
        outline.last(where: { $0.level == 3 })
            .map { MarkdownText.plain($0.title).trimmingCharacters(in: .whitespaces) }?.nilIfEmpty ?? "Meeting"
    }

    /// Empty, or an absolute http(s) link with a host.
    static func isValidLink(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() else { return false }
        return ["http", "https"].contains(scheme) && url.host?.isEmpty == false
    }

    private var canAdd: Bool {
        !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && Self.isValidLink(link)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space5) {
            Text("Import Transcript")
                .font(theme.ui(theme.uiSizeTitle, .medium))
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: theme.space4, verticalSpacing: theme.space4) {
                GridRow {
                    label("Date")
                    DatePicker("Date", selection: $date, displayedComponents: .date)
                        .labelsHidden()
                        .fixedSize()
                }
                GridRow {
                    label("Title")
                    TextField("Title", text: $title)
                        .labelsHidden()
                }
                GridRow {
                    label("Granola link")
                    VStack(alignment: .leading, spacing: theme.space2) {
                        TextField("Granola link", text: $link, prompt: Text("Optional"))
                            .labelsHidden()
                        if !Self.isValidLink(link) {
                            Text("Use an http or https link, or leave it empty.")
                                .font(theme.ui(theme.uiSizeSm))
                                .foregroundStyle(theme.textMuted.color)
                        }
                    }
                }
                GridRow(alignment: .top) {
                    label("Transcript")
                        .padding(.top, theme.space2)
                    VStack(alignment: .leading, spacing: theme.space3) {
                        TextEditor(text: $transcript)
                            .font(theme.ui(theme.uiSize))
                            .scrollContentBackground(.hidden)
                            .padding(theme.space2)
                            .frame(minHeight: theme.transcriptImportHeight)
                            .background(RoundedRectangle(cornerRadius: theme.radiusMd).fill(theme.fieldBg.color))
                            .accessibilityLabel("Transcript")
                        Text("Paste the transcript copied from Granola. It is summarized with your Claude connection when the import style is Summary. To add several sessions at once, start each with a line like “## 2025-09-29 Therapy”, optionally followed by its Granola link, or choose exported files; a file named like 2025-09-29 Therapy.md needs no header.")
                            .font(theme.ui(theme.uiSizeSm))
                            .foregroundStyle(theme.textMuted.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            HStack(spacing: theme.space3) {
                Spacer()
                Button("Choose Files…") { chooseFiles() }
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add to Note") {
                    let link = link.trimmingCharacters(in: .whitespacesAndNewlines)
                    dismiss()
                    model.importTranscriptIntoCurrentNote(title: title, date: date,
                        sourceURL: link.isEmpty ? nil : link, transcript: transcript)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canAdd)
            }
        }
        .padding(theme.space5)
        .frame(width: theme.transcriptImportWidth)
        .font(theme.ui(theme.uiSize))
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .background(theme.mainBg.color)
    }

    /// Appends each chosen file, in the panel's order, one blank line after the
    /// current text; dated file names become `##` session headers.
    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.plainText, .text] + [UTType("net.daringfireball.markdown")].compactMap { $0 }
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            guard let data = try? MaterializedFile.read(url) else { continue }
            let contents = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            let piece = TherapyNotesCollection.batchText(fromFile: url.lastPathComponent, contents: contents, defaultTitle: title)
            guard !piece.isEmpty else { continue }
            var current = transcript
            while current.last?.isWhitespace == true { current.removeLast() }
            transcript = current.isEmpty ? piece : current + "\n\n" + piece
        }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(theme.textMuted.color)
            .gridColumnAlignment(.trailing)
    }
}
#endif
